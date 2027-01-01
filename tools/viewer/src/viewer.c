/*
 * neo-limbus-viewer
 *
 * A plain Win32 top-level window (no WS_EX_NOREDIRECTIONBITMAP, unlike NSH's
 * main window) hosting the Remote Desktop ActiveX control as a real AtlAxWin
 * child. It is the only place a live RDP view exists; NSH draws low-rate
 * preview frames captured from this window with Windows Graphics Capture
 * (the RDP surface is DirectX, so PrintWindow/BitBlt return black).
 *
 * stdin  commands: {"cmd":"connect","user":"...","password":"..."}
 *                  {"cmd":"viewOnly","on":true}
 *                  {"cmd":"focus"} {"cmd":"show"|"restore"} {"cmd":"park"}
 *                  {"cmd":"preview"}  (accepted, no effect: NSH captures)
 *                  {"cmd":"quit"}
 * stdout events:   {"event":"ready"}
 *                  {"event":"window","hwnd":N}
 *                  {"event":"view","view":"shown"|"parked"|"offscreen"}
 *                  {"event":"state","state":"...","reason":N,"detail":null,"session":N}
 *                  {"event":"closed"}
 *
 * Minimize parks the window behind the NSH console (inside its client area, at
 * the bottom of the z-order) instead of hiding it: the RDP session stays
 * connected (the game keeps running), and WGC can still capture the composed
 * window. While NSH is minimized the viewer waits off-screen. Closing the
 * window (X) really ends the viewer: it disconnects RDP and exits, same as the
 * `quit` command from NSH; the child session and the game keep running.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <tlhelp32.h>
#include <objbase.h>
#include <stdio.h>
#include <stdint.h>
#include <stdarg.h>
#include <string.h>
#include <stdlib.h>

#include "rdp_shim.h"

/* Zig's bundled Windows headers omit this declaration. */
WINOLEAPI CoInitializeEx(LPVOID reserved, DWORD coinit);

#define WM_APP_COMMAND (WM_APP + 1)
#define TIMER_STATE 1
#define STATE_INTERVAL_MS 250
#define MIN_CLIENT_WIDTH 480
#define MIN_CLIENT_HEIGHT 270 /* exact 16:9 */

static HWND g_hwnd = NULL;
static HWND g_ax = NULL;
static RdpControl *g_rdp = NULL;
static int g_view_only = 0;
static int g_quit = 0;
static int g_closed_sent = 0;
static int g_parked = 0;
static int g_parking = 0;
static int g_saved_maximized = 0;
static int g_saved_valid = 0;
static RECT g_saved_rect;
static HWND g_cover = NULL;
static int g_park_mode = 0; /* 0 shown, 1 under NSH, 2 off-screen */
static int g_park_shrink = 0;
static FILE *g_log = NULL;
static CRITICAL_SECTION g_io_lock;
static int g_lock_ready = 0;

#define ARRAY_LEN(a) (sizeof(a) / sizeof((a)[0]))

typedef enum {
    STAGE_IDLE,
    STAGE_CONNECTING,
    STAGE_LOGGING_IN,
    STAGE_CONNECTED,
    STAGE_DISCONNECTED,
} Stage;

static Stage g_stage = STAGE_IDLE;
static DWORD g_stage_since = 0;
static int g_seen_nonzero = 0;
static int g_stuck_logged = 0;
static int g_used_creds = 0;
static int g_child_session = -1;
static int g_pending = 0;
static WCHAR g_pending_user[512];
static WCHAR g_pending_password[512];

static WCHAR *copy_wstr(WCHAR *dst, size_t cap, const WCHAR *src) {
    if (cap == 0) return dst;
    size_t i = 0;
    if (src) {
        while (src[i] && i + 1 < cap) {
            dst[i] = src[i];
            i++;
        }
    }
    dst[i] = 0;
    return dst;
}

static char *dup_string(const char *s) {
    size_t n = strlen(s) + 1;
    char *p = (char *)malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

static void log_msg(const char *fmt, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    if (g_lock_ready) EnterCriticalSection(&g_io_lock);
    OutputDebugStringA("[neo-limbus-viewer] ");
    OutputDebugStringA(line);
    OutputDebugStringA("\n");
    if (g_log) {
        SYSTEMTIME st;
        GetLocalTime(&st);
        fprintf(g_log, "%04d-%02d-%02d %02d:%02d:%02d.%03d %s\n",
                st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
                st.wMilliseconds, line);
        fflush(g_log);
    }
    if (g_lock_ready) LeaveCriticalSection(&g_io_lock);
}

static void out_line(const char *line) {
    if (g_lock_ready) EnterCriticalSection(&g_io_lock);
    fwrite(line, 1, strlen(line), stdout);
    fputc('\n', stdout);
    fflush(stdout);
    if (g_lock_ready) LeaveCriticalSection(&g_io_lock);
}

static void json_escape(const char *s, char *out, size_t cap) {
    size_t o = 0;
    if (!s) s = "";
    for (const unsigned char *p = (const unsigned char *)s; *p && o + 2 < cap; p++) {
        unsigned char c = *p;
        if (c == '"' || c == '\\') {
            out[o++] = '\\';
            out[o++] = (char)c;
        } else if (c == '\n') {
            out[o++] = '\\';
            out[o++] = 'n';
        } else if (c == '\r') {
            out[o++] = '\\';
            out[o++] = 'r';
        } else if (c == '\t') {
            out[o++] = '\\';
            out[o++] = 't';
        } else if (c < 0x20) {
            o += (size_t)snprintf(out + o, cap - o, "\\u%04x", c);
        } else {
            out[o++] = (char)c;
        }
    }
    if (cap) out[o < cap ? o : cap - 1] = 0;
}

static void emit_window(void) {
    if (!g_hwnd || g_quit) return;
    char line[128];
    snprintf(line, sizeof line, "{\"event\":\"window\",\"hwnd\":%llu}",
             (unsigned long long)(uintptr_t)g_hwnd);
    out_line(line);
}

static void emit_state(const char *state, const char *detail, long reason) {
    if (!g_hwnd || g_quit) return;
    char esc[1024];
    char session[32];
    char line[1400];
    if (g_child_session >= 0) snprintf(session, sizeof session, "%d", g_child_session);
    else snprintf(session, sizeof session, "null");
    if (detail) {
        json_escape(detail, esc, sizeof esc);
        snprintf(line, sizeof line,
                 "{\"event\":\"state\",\"state\":\"%s\",\"reason\":%ld,\"detail\":\"%s\",\"session\":%s}",
                 state, reason, esc, session);
    } else {
        snprintf(line, sizeof line,
                 "{\"event\":\"state\",\"state\":\"%s\",\"reason\":%ld,\"detail\":null,\"session\":%s}",
                 state, reason, session);
    }
    out_line(line);
}

static void emit_view(const char *view) {
    if (!g_hwnd || g_quit) return;
    char line[96];
    snprintf(line, sizeof line, "{\"event\":\"view\",\"view\":\"%s\"}", view);
    out_line(line);
}

static WCHAR *utf8_to_wstr(const char *s, WCHAR *out, size_t cap) {
    out[0] = 0;
    if (!s || !s[0]) return out;
    if (MultiByteToWideChar(CP_UTF8, 0, s, -1, out, (int)cap) <= 0) out[0] = 0;
    return out;
}

/* --------------------------------------------------------- tiny JSON in */

static int json_get_string(const char *line, const char *key, char *out, size_t cap) {
    char pattern[96];
    snprintf(pattern, sizeof pattern, "\"%s\"", key);
    const char *p = strstr(line, pattern);
    if (!p) return 0;
    p += strlen(pattern);
    while (*p == ' ' || *p == '\t') p++;
    if (*p != ':') return 0;
    p++;
    while (*p == ' ' || *p == '\t') p++;
    if (*p != '"') return 0;
    p++;
    size_t o = 0;
    while (*p && *p != '"') {
        if (*p == '\\' && p[1]) {
            p++;
            switch (*p) {
                case 'n': out[o++] = '\n'; p++; break;
                case 'r': out[o++] = '\r'; p++; break;
                case 't': out[o++] = '\t'; p++; break;
                case 'b': out[o++] = '\b'; p++; break;
                case 'f': out[o++] = '\f'; p++; break;
                case '"': out[o++] = '"'; p++; break;
                case '\\': out[o++] = '\\'; p++; break;
                case '/': out[o++] = '/'; p++; break;
                case 'u': {
                    unsigned code = 0;
                    if (sscanf(p + 1, "%4x", &code) == 1) {
                        p += 5;
                        if (code >= 0xD800 && code <= 0xDBFF && p[0] == '\\' && p[1] == 'u') {
                            unsigned low = 0;
                            if (sscanf(p + 2, "%4x", &low) == 1 && low >= 0xDC00 && low <= 0xDFFF) {
                                code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
                                p += 6;
                            }
                        }
                        if (code < 0x80) {
                            out[o++] = (char)code;
                        } else if (code < 0x800) {
                            out[o++] = (char)(0xC0 | (code >> 6));
                            out[o++] = (char)(0x80 | (code & 0x3F));
                        } else if (code < 0x10000) {
                            out[o++] = (char)(0xE0 | (code >> 12));
                            out[o++] = (char)(0x80 | ((code >> 6) & 0x3F));
                            out[o++] = (char)(0x80 | (code & 0x3F));
                        } else {
                            out[o++] = (char)(0xF0 | (code >> 18));
                            out[o++] = (char)(0x80 | ((code >> 12) & 0x3F));
                            out[o++] = (char)(0x80 | ((code >> 6) & 0x3F));
                            out[o++] = (char)(0x80 | (code & 0x3F));
                        }
                    } else {
                        p++;
                    }
                    break;
                }
                default: out[o++] = *p; p++; break;
            }
        } else {
            out[o++] = *p++;
        }
        if (o + 4 >= cap) break;
    }
    out[o] = 0;
    return 1;
}

static int json_get_bool(const char *line, const char *key, int fallback) {
    char pattern[96];
    snprintf(pattern, sizeof pattern, "\"%s\"", key);
    const char *p = strstr(line, pattern);
    if (!p) return fallback;
    p += strlen(pattern);
    while (*p == ' ' || *p == '\t') p++;
    if (*p != ':') return fallback;
    p++;
    while (*p == ' ' || *p == '\t') p++;
    if (!strncmp(p, "true", 4)) return 1;
    if (!strncmp(p, "false", 5)) return 0;
    return fallback;
}

/* ------------------------------------------------------- 16:9 geometry */

static void adjust_window_rect_for_dpi(HWND hwnd, UINT dpi_override, RECT *rc,
                                       DWORD style, BOOL menu, DWORD ex_style) {
    typedef BOOL (WINAPI *adjust_dpi_fn)(LPRECT, DWORD, BOOL, DWORD, UINT);
    typedef UINT (WINAPI *get_dpi_win_fn)(HWND);
    typedef UINT (WINAPI *get_dpi_sys_fn)(void);
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    adjust_dpi_fn adj = user32
        ? (adjust_dpi_fn)(void *)GetProcAddress(user32, "AdjustWindowRectExForDpi")
        : NULL;
    UINT dpi = dpi_override;
    if (!dpi && user32) {
        if (hwnd) {
            get_dpi_win_fn get_win =
                (get_dpi_win_fn)(void *)GetProcAddress(user32, "GetDpiForWindow");
            if (get_win) dpi = get_win(hwnd);
        }
        if (!dpi) {
            get_dpi_sys_fn get_sys =
                (get_dpi_sys_fn)(void *)GetProcAddress(user32, "GetDpiForSystem");
            if (get_sys) dpi = get_sys();
        }
    }
    if (adj && dpi && adj(rc, style, menu, ex_style, dpi)) return;
    AdjustWindowRectEx(rc, style, menu, ex_style);
}

static void get_nonclient_size(HWND hwnd, UINT dpi_override, DWORD style, BOOL menu,
                               DWORD ex_style, int *out_nc_w, int *out_nc_h) {
    RECT rc = { 0, 0, 0, 0 };
    adjust_window_rect_for_dpi(hwnd, dpi_override, &rc, style, menu, ex_style);
    *out_nc_w = rc.right - rc.left;
    *out_nc_h = rc.bottom - rc.top;
}

static void get_hwnd_nonclient_size(HWND hwnd, UINT dpi_override, int *out_nc_w, int *out_nc_h) {
    DWORD style = hwnd ? (DWORD)GetWindowLongPtrW(hwnd, GWL_STYLE) : 0;
    DWORD ex_style = hwnd ? (DWORD)GetWindowLongPtrW(hwnd, GWL_EXSTYLE) : WS_EX_APPWINDOW;
    BOOL menu = hwnd ? (GetMenu(hwnd) != NULL) : FALSE;
    if (!style) style = WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN;
    get_nonclient_size(hwnd, dpi_override, style, menu, ex_style, out_nc_w, out_nc_h);
}

/*
 * Computes the largest integer rectangle with exact 16:9 ratio that fits
 * within avail_w x avail_h. Using floor division matches preview.rs's
 * `full_w * 9 / 16` crop check so no extra row is trimmed in normal mode.
 */
static void fit_16_9_in_rect(int avail_w, int avail_h, int *out_w, int *out_h) {
    if (avail_w <= 0 || avail_h <= 0) {
        *out_w = 0;
        *out_h = 0;
        return;
    }
    int w, h;
    if ((long long)avail_w * 9 <= (long long)avail_h * 16) {
        w = avail_w;
        h = (int)(((long long)w * 9) / 16);
        if (h < 1) h = 1;
    } else {
        h = avail_h;
        w = (int)(((long long)h * 16) / 9);
        if (w < 1) w = 1;
    }
    *out_w = w;
    *out_h = h;
}

static void layout_ax_child(HWND hwnd) {
    if (!g_ax || !hwnd) return;
    RECT rc;
    if (!GetClientRect(hwnd, &rc)) return;
    int cw = rc.right - rc.left;
    int ch = rc.bottom - rc.top;
    int ax_w = 0, ax_h = 0;
    fit_16_9_in_rect(cw, ch, &ax_w, &ax_h);
    int ax_x = (cw - ax_w) / 2;
    int ax_y = (ch - ax_h) / 2;
    MoveWindow(g_ax, ax_x, ax_y, ax_w, ax_h, TRUE);
    if (ax_w < cw || ax_h < ch) {
        InvalidateRect(hwnd, NULL, TRUE);
    }
}

static void enforce_sizing_aspect_16_9(HWND hwnd, WPARAM edge, RECT *rc) {
    if (!rc || IsZoomed(hwnd) || g_parked) return;
    int nc_w = 0, nc_h = 0;
    get_hwnd_nonclient_size(hwnd, 0, &nc_w, &nc_h);

    int proposed_w = rc->right - rc->left;
    int proposed_h = rc->bottom - rc->top;
    int client_w = proposed_w - nc_w;
    int client_h = proposed_h - nc_h;
    if (client_w < MIN_CLIENT_WIDTH) client_w = MIN_CLIENT_WIDTH;
    if (client_h < MIN_CLIENT_HEIGHT) client_h = MIN_CLIENT_HEIGHT;

    switch (edge) {
        case WMSZ_LEFT:
        case WMSZ_RIGHT:
            client_h = (int)(((long long)client_w * 9) / 16);
            break;
        case WMSZ_TOP:
        case WMSZ_BOTTOM:
            client_w = (int)(((long long)client_h * 16) / 9);
            break;
        case WMSZ_TOPLEFT:
        case WMSZ_TOPRIGHT:
        case WMSZ_BOTTOMLEFT:
        case WMSZ_BOTTOMRIGHT: {
            RECT cur;
            int width_drives = 1;
            if (GetWindowRect(hwnd, &cur)) {
                int dw = abs(proposed_w - (cur.right - cur.left));
                int dh = abs(proposed_h - (cur.bottom - cur.top));
                width_drives = ((long long)dw * 9 >= (long long)dh * 16);
            }
            if (width_drives) {
                client_h = (int)(((long long)client_w * 9) / 16);
            } else {
                client_w = (int)(((long long)client_h * 16) / 9);
            }
            break;
        }
        default:
            return;
    }

    if (client_w < MIN_CLIENT_WIDTH || client_h < MIN_CLIENT_HEIGHT) {
        client_w = MIN_CLIENT_WIDTH;
        client_h = MIN_CLIENT_HEIGHT;
    }

    int win_w = client_w + nc_w;
    int win_h = client_h + nc_h;

    if (edge == WMSZ_LEFT || edge == WMSZ_TOPLEFT || edge == WMSZ_BOTTOMLEFT) {
        rc->left = rc->right - win_w;
    } else {
        rc->right = rc->left + win_w;
    }
    if (edge == WMSZ_TOP || edge == WMSZ_TOPLEFT || edge == WMSZ_TOPRIGHT) {
        rc->top = rc->bottom - win_h;
    } else {
        rc->bottom = rc->top + win_h;
    }
}

/* ------------------------------------------------------- state machine */

static void apply_view_only(void) {
    if (g_hwnd) {
        SetWindowTextW(g_hwnd,
                       g_view_only ? L"Neo Limbus · 子会话（仅观看）" : L"Neo Limbus · 子会话");
    }
    if (!g_ax) return;
    EnableWindow(g_ax, g_view_only ? FALSE : TRUE);
    if (g_view_only) {
        SetFocus(g_hwnd);
    } else {
        SetFocus(g_ax);
    }
}

/* ---------------------------------------------------------- park support */

static DWORD parent_process_id(void) {
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) return 0;
    PROCESSENTRY32W pe;
    ZeroMemory(&pe, sizeof pe);
    pe.dwSize = sizeof pe;
    DWORD me = GetCurrentProcessId();
    DWORD parent = 0;
    if (Process32FirstW(snap, &pe)) {
        do {
            if (pe.th32ProcessID == me) {
                parent = pe.th32ParentProcessID;
                break;
            }
        } while (Process32NextW(snap, &pe));
    }
    CloseHandle(snap);
    return parent;
}

struct CoverSearch {
    DWORD pid;
    HWND found;
};

static BOOL CALLBACK cover_cb(HWND hwnd, LPARAM lparam) {
    struct CoverSearch *s = (struct CoverSearch *)lparam;
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    if (pid != s->pid) return TRUE;
    WCHAR cls[128];
    if (!GetClassNameW(hwnd, cls, ARRAY_LEN(cls))) return TRUE;
    if (wcscmp(cls, L"NshWindow") != 0) return TRUE;
    if (!IsWindowVisible(hwnd)) return TRUE;
    if (GetWindow(hwnd, GW_OWNER) != NULL) return TRUE;
    s->found = hwnd;
    return FALSE;
}

static HWND find_cover_window(void) {
    if (g_cover && IsWindow(g_cover)) return g_cover;
    DWORD parent = parent_process_id();
    if (!parent) return NULL;
    struct CoverSearch s;
    s.pid = parent;
    s.found = NULL;
    EnumWindows(cover_cb, (LPARAM)&s);
    g_cover = s.found;
    if (g_cover) log_msg("park cover: NshWindow hwnd=%p", (void *)g_cover);
    return g_cover;
}

static int cover_usable(void) {
    return g_cover && IsWindow(g_cover) && IsWindowVisible(g_cover) && !IsIconic(g_cover);
}

static void set_park_mode(int mode) {
    if (g_park_mode == mode) return;
    g_park_mode = mode;
    if (mode == 1) emit_view("parked");
    else if (mode == 2) emit_view("offscreen");
}

/*
 * The RDP surface stops updating when the window is entirely off-screen.
 * While the NSH window is visible, tuck the viewer inside its client area and
 * at the bottom of the z-order: fully occluded but composed, so WGC keeps
 * capturing the live child session. If NSH is minimized, move off-screen.
 */
static void place_under_cover(void) {
    RECT cr;
    POINT org = { 0, 0 };
    if (!GetClientRect(g_cover, &cr)) return;
    if (!ClientToScreen(g_cover, &org)) return;
    int margin = 6;
    int avail_w = cr.right - 2 * margin;
    int avail_h = cr.bottom - 2 * margin;
    int nc_w = 0, nc_h = 0;
    get_hwnd_nonclient_size(g_hwnd, 0, &nc_w, &nc_h);
    int cw = 0, ch = 0;
    fit_16_9_in_rect(avail_w - nc_w, avail_h - nc_h, &cw, &ch);
    if (cw < MIN_CLIENT_WIDTH || ch < MIN_CLIENT_HEIGHT) {
        cw = MIN_CLIENT_WIDTH;
        ch = MIN_CLIENT_HEIGHT;
    }
    int w = cw + nc_w;
    int h = ch + nc_h;
    int x = org.x + margin + (avail_w > w ? (avail_w - w) / 2 : 0);
    int y = org.y + margin + (avail_h > h ? (avail_h - h) / 2 : 0);
    RECT cur;
    if (!GetWindowRect(g_hwnd, &cur)) return;
    if (cur.left == x && cur.top == y && cur.right - cur.left == w && cur.bottom - cur.top == h) {
        return;
    }
    if (!SetWindowPos(g_hwnd, HWND_BOTTOM, x, y, w, h, SWP_NOACTIVATE)) {
        log_msg("park under cover: SetWindowPos failed: %lu", GetLastError());
        return;
    }
    log_msg("viewer under NSH at %d,%d %dx%d", x, y, w, h);
}

static void place_offscreen(void) {
    int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
    int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
    int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
    if (vw <= 0) vw = GetSystemMetrics(SM_CXSCREEN);
    RECT cur;
    if (!GetWindowRect(g_hwnd, &cur)) return;
    int w = g_park_shrink ? 320 : (cur.right - cur.left);
    int h = g_park_shrink ? 180 : (cur.bottom - cur.top);
    if (w <= 0 || h <= 0) return;
    int x = vx + vw + 16;
    int y = vy + 16;
    if (cur.left == x && cur.top == y && (cur.right - cur.left) == w && (cur.bottom - cur.top) == h) return;
    if (!SetWindowPos(g_hwnd, HWND_BOTTOM, x, y, w, h, SWP_NOACTIVATE)) {
        log_msg("park off-screen: SetWindowPos failed: %lu", GetLastError());
        return;
    }
    log_msg("viewer off-screen at %d,%d %dx%d (shrink=%d)", x, y, w, h, g_park_shrink);
}

static void follow_park(void) {
    if (!g_parked || g_quit) return;
    if (!g_cover || !IsWindow(g_cover)) g_cover = find_cover_window();
    if (cover_usable()) {
        place_under_cover();
        set_park_mode(1);
    } else {
        place_offscreen();
        set_park_mode(2);
    }
}

static void park_window(int offscreen, int shrink) {
    if (!g_hwnd || g_quit) return;
    g_parking = 1;
    g_park_shrink = (offscreen && shrink) ? 1 : 0;
    if (!g_parked) {
        if (IsIconic(g_hwnd)) ShowWindow(g_hwnd, SW_RESTORE);
        if (IsZoomed(g_hwnd)) {
            g_saved_maximized = 1;
            ShowWindow(g_hwnd, SW_RESTORE);
        } else {
            g_saved_maximized = 0;
        }

        RECT rect;
        if (!GetWindowRect(g_hwnd, &rect)) {
            log_msg("park: GetWindowRect failed: %lu", GetLastError());
            g_parking = 0;
            return;
        }
        int w = rect.right - rect.left;
        int h = rect.bottom - rect.top;
        if (w <= 0 || h <= 0) {
            g_parking = 0;
            return;
        }
        g_saved_rect = rect;
        g_saved_valid = 1;
        g_parked = 1;
        g_cover = find_cover_window();
        if (g_cover) {
            log_msg("viewer parking (saved %ld,%ld,%ld,%ld max=%d)",
                    (long)rect.left, (long)rect.top, (long)rect.right, (long)rect.bottom,
                    g_saved_maximized);
        } else {
            log_msg("viewer parking without an NSH cover (saved %ld,%ld,%ld,%ld max=%d)",
                    (long)rect.left, (long)rect.top, (long)rect.right, (long)rect.bottom,
                    g_saved_maximized);
        }
    }
    if (offscreen || !cover_usable()) {
        place_offscreen();
        set_park_mode(2);
    } else {
        place_under_cover();
        set_park_mode(1);
    }
    g_parking = 0;
}

static void restore_window(void) {
    if (!g_hwnd || g_quit) return;
    int was_parked = g_parked;
    /* Clear parked flags before ShowWindow/SetWindowPos so re-entrant
     * WM_ACTIVATE does not recurse back into restore_window(). */
    g_parked = 0;
    g_park_mode = 0;
    g_park_shrink = 0;
    if (was_parked && g_saved_valid) {
        int w = g_saved_rect.right - g_saved_rect.left;
        int h = g_saved_rect.bottom - g_saved_rect.top;
        SetWindowPos(g_hwnd, NULL, g_saved_rect.left, g_saved_rect.top, w, h,
                     SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW);
        ShowWindow(g_hwnd, g_saved_maximized ? SW_MAXIMIZE : SW_SHOWNORMAL);
    } else {
        ShowWindow(g_hwnd, SW_SHOW);
        if (IsIconic(g_hwnd)) ShowWindow(g_hwnd, SW_RESTORE);
    }
    SetForegroundWindow(g_hwnd);
    if (!g_view_only && g_ax) SetFocus(g_ax);
    log_msg("viewer shown");
    emit_view("shown");
}

static void begin_connect(const WCHAR *user, const WCHAR *password) {
    if (g_stage == STAGE_CONNECTING || g_stage == STAGE_LOGGING_IN || g_stage == STAGE_CONNECTED) {
        log_msg("connect during %d: disconnect and reconnect with the new credentials", (int)g_stage);
        g_pending = 1;
        copy_wstr(g_pending_user, ARRAY_LEN(g_pending_user), user ? user : L"");
        copy_wstr(g_pending_password, ARRAY_LEN(g_pending_password), password ? password : L"");
        rdp_shim_disconnect(g_rdp);
        return;
    }
    if (!g_rdp) {
        emit_state("error", "RDP 控件未创建", -1);
        return;
    }

    {
        char err[256] = { 0 };
        if (FAILED(rdp_shim_trust_localhost_cert(err, sizeof err))) {
            log_msg("localhost certificate trust failed: %s", err);
        }
    }

    g_stage = STAGE_CONNECTING;
    g_stage_since = GetTickCount();
    g_seen_nonzero = 0;
    g_stuck_logged = 0;
    g_child_session = -1;
    g_used_creds = (user && user[0]) || (password && password[0]);

    log_msg("Connect() user=%s password_set=%d", (user && user[0]) ? "<set>" : "<none>",
            password && password[0] ? 1 : 0);
    char err[256] = { 0 };
    HRESULT hr = rdp_shim_connect(g_rdp, user, password, err, sizeof err);
    {
        char info[512] = { 0 };
        rdp_shim_describe_display(g_rdp, info, sizeof info);
        log_msg("display before connect: %s", info);
    }
    if (SUCCEEDED(hr)) {
        emit_state("connecting", NULL, 0);
    } else {
        g_stage = STAGE_DISCONNECTED;
        log_msg("Connect failed: %s", err);
        emit_state("error", err[0] ? err : "Connect() 失败", (long)hr);
    }
}

static void poll_state(void) {
    if (!g_rdp || g_quit) return;
    if (g_stage != STAGE_CONNECTING && g_stage != STAGE_LOGGING_IN && g_stage != STAGE_CONNECTED) {
        return;
    }
    int connected = rdp_shim_connected(g_rdp);
    long reason = rdp_shim_disconnect_reason(g_rdp);
    if (connected < 0) {
        if (!g_stuck_logged) {
            g_stuck_logged = 1;
            log_msg("reading Connected failed");
        }
        return;
    }

    if (connected == 0) {
        if (g_pending) {
            g_pending = 0;
            WCHAR user[512], pass[512];
            copy_wstr(user, ARRAY_LEN(user), g_pending_user);
            copy_wstr(pass, ARRAY_LEN(pass), g_pending_password);
            begin_connect(user, pass);
            return;
        }
        DWORD elapsed = GetTickCount() - g_stage_since;
        if (!g_seen_nonzero && elapsed < 4000) {
            return;
        }
        Stage before = g_stage;
        g_stage = STAGE_DISCONNECTED;
        g_child_session = -1;
        if (!g_seen_nonzero) {
            log_msg("connect stayed disconnected (used_credentials=%d reason=0x%lX)", g_used_creds, reason);
            emit_state("error",
                       g_used_creds
                           ? "RDP 认证被拒绝或握手失败"
                           : "无法自动登录：此账户需要输入密码",
                       reason);
        } else if (before == STAGE_CONNECTED) {
            emit_state("disconnected", "子会话已断开", reason);
        } else {
            emit_state("error", "登录未完成（凭据被拒绝或连接被中断）", reason);
        }
        return;
    }

    if (connected != 1) {
        if (g_stage != STAGE_CONNECTING) {
            g_stage = STAGE_CONNECTING;
            g_stage_since = GetTickCount();
            emit_state("connecting", NULL, reason);
        }
        return;
    }

    g_seen_nonzero = 1;
    int child = rdp_shim_child_session_id();
    if (child >= 0) {
        int changed = (g_stage != STAGE_CONNECTED || g_child_session != child);
        g_child_session = child;
        if (changed) {
            g_stage = STAGE_CONNECTED;
            g_stage_since = GetTickCount();
            {
                char s_err[256] = { 0 };
                HRESULT s_hr = rdp_shim_ensure_smart_sizing(g_rdp, s_err, sizeof s_err);
                if (FAILED(s_hr)) {
                    log_msg("SmartSizing verify on connect failed: %s", s_err);
                }
                char info[512] = { 0 };
                rdp_shim_describe_display(g_rdp, info, sizeof info);
                log_msg("child session %d active (%s)", child, info);
            }
            emit_state("connected", NULL, reason);
            /* The child session may have its display asleep: a click wakes
             * it. The user can click the viewer, or NSH can later drive the
             * agent; nothing to do here. */
        }
    } else {
        if (g_stage != STAGE_LOGGING_IN) {
            g_stage = STAGE_LOGGING_IN;
            g_stage_since = GetTickCount();
            log_msg("RDP connected, waiting for child session logon");
            emit_state("logging_in", NULL, reason);
        }
    }
}

/* --------------------------------------------------------------- commands */

static void request_quit(void) {
    if (g_quit) return;
    g_quit = 1;
    if (g_rdp) {
        rdp_shim_disconnect(g_rdp);
    }
    if (!g_closed_sent) {
        g_closed_sent = 1;
        out_line("{\"event\":\"closed\"}");
    }
    log_msg("quit");
    PostQuitMessage(0);
}

static void handle_command(char *line) {
    char cmd[64];
    if (!json_get_string(line, "cmd", cmd, sizeof cmd)) {
        log_msg("command without cmd: %.200s", line);
        return;
    }
    log_msg("command: %s", cmd);

    if (!strcmp(cmd, "connect")) {
        char user[512] = { 0 }, password[512] = { 0 };
        json_get_string(line, "user", user, sizeof user);
        json_get_string(line, "password", password, sizeof password);
        WCHAR wuser[512], wpassword[512];
        utf8_to_wstr(user, wuser, _countof(wuser));
        utf8_to_wstr(password, wpassword, _countof(wpassword));
        begin_connect(wuser[0] ? wuser : NULL, wpassword[0] ? wpassword : NULL);
    } else if (!strcmp(cmd, "quit")) {
        request_quit();
    } else if (!strcmp(cmd, "viewOnly")) {
        g_view_only = json_get_bool(line, "on", 0);
        log_msg("viewOnly=%d", g_view_only);
        apply_view_only();
    } else if (!strcmp(cmd, "focus")) {
        if (g_parked) {
            log_msg("focus ignored: viewer is parked");
            return;
        }
        SetForegroundWindow(g_hwnd);
        if (!g_view_only && g_ax) SetFocus(g_ax);
    } else if (!strcmp(cmd, "show") || !strcmp(cmd, "restore")) {
        restore_window();
    } else if (!strcmp(cmd, "park") || !strcmp(cmd, "hide")) {
        int offscreen = json_get_bool(line, "offscreen", 0);
        int shrink = json_get_bool(line, "shrink", 0);
        park_window(offscreen, shrink);
    } else if (!strcmp(cmd, "preview")) {
        /* Frames come from NSH's Windows Graphics Capture of this window. */
        log_msg("preview is captured by NSH (WGC); nothing to do");
    } else if (!strcmp(cmd, "disconnect")) {
        if (g_rdp) rdp_shim_disconnect(g_rdp);
        g_stage = STAGE_DISCONNECTED;
        emit_state("disconnected", "手动断开", 0);
    } else {
        log_msg("unknown command: %s", cmd);
    }
}

/* ---------------------------------------------------------------- window */

static LRESULT CALLBACK viewer_wndproc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
    switch (msg) {
        case WM_SIZE:
            layout_ax_child(hwnd);
            return 0;
        case WM_SIZING:
            enforce_sizing_aspect_16_9(hwnd, wparam, (RECT *)lparam);
            return TRUE;
        case WM_DPICHANGED: {
            RECT *suggested = (RECT *)lparam;
            if (suggested && !IsZoomed(hwnd) && !g_parked) {
                UINT new_dpi = HIWORD(wparam);
                int nc_w = 0, nc_h = 0;
                get_hwnd_nonclient_size(hwnd, new_dpi, &nc_w, &nc_h);
                int cw = 0, ch = 0;
                fit_16_9_in_rect((suggested->right - suggested->left) - nc_w,
                                 (suggested->bottom - suggested->top) - nc_h, &cw, &ch);
                if (cw < MIN_CLIENT_WIDTH || ch < MIN_CLIENT_HEIGHT) {
                    cw = MIN_CLIENT_WIDTH;
                    ch = MIN_CLIENT_HEIGHT;
                }
                SetWindowPos(hwnd, NULL, suggested->left, suggested->top,
                             cw + nc_w, ch + nc_h, SWP_NOZORDER | SWP_NOACTIVATE);
                return 0;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        }
        case WM_TIMER:
            if (wparam == TIMER_STATE) {
                poll_state();
                follow_park();
            }
            return 0;
        case WM_CLOSE:
            /* Closing the window really closes the remote desktop view
             * (disconnect RDP + exit viewer, same as NSH's `quit`). The child
             * session and the game keep running; use park/hide to keep the
             * viewer alive behind NSH. */
            request_quit();
            return 0;
        case WM_ACTIVATE:
            /* Clicking the standalone taskbar icon or Alt-Tabbing while parked
             * should restore the saved size/position instead of letting
             * follow_park() push the window back under NSH. */
            if (g_parked && !g_parking && !g_quit && LOWORD(wparam) != WA_INACTIVE) {
                log_msg("viewer activated while parked: restoring");
                restore_window();
                return 0;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        case WM_SYSCOMMAND:
            /* Minimizing would stop WGC frames; park behind NSH instead. */
            if ((wparam & 0xfff0) == SC_MINIMIZE) {
                park_window(0, 0);
                return 0;
            }
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        case WM_APP_COMMAND: {
            char *line = (char *)lparam;
            if (line) {
                handle_command(line);
                free(line);
            }
            return 0;
        }
        case WM_GETMINMAXINFO: {
            MINMAXINFO *mm = (MINMAXINFO *)lparam;
            int nc_w = 0, nc_h = 0;
            get_hwnd_nonclient_size(hwnd, 0, &nc_w, &nc_h);
            if (g_parked && g_park_shrink) {
                mm->ptMinTrackSize.x = 160;
                mm->ptMinTrackSize.y = 90;
            } else {
                mm->ptMinTrackSize.x = MIN_CLIENT_WIDTH + nc_w;
                mm->ptMinTrackSize.y = MIN_CLIENT_HEIGHT + nc_h;
            }
            return 0;
        }
        default:
            return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
}

static DWORD WINAPI stdin_reader(LPVOID param) {
    (void)param;
    char line[4096];
    while (fgets(line, sizeof line, stdin)) {
        size_t len = strlen(line);
        while (len && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = 0;
        if (!len) continue;
        char *copy = dup_string(line);
        if (!copy) break;
        if (!PostMessageW(g_hwnd, WM_APP_COMMAND, 0, (LPARAM)copy)) {
            free(copy);
            break;
        }
    }
    char *quit = dup_string("{\"cmd\":\"quit\"}");
    if (quit) {
        if (!PostMessageW(g_hwnd, WM_APP_COMMAND, 0, (LPARAM)quit)) free(quit);
    }
    return 0;
}

static void enable_per_monitor_dpi(void) {
    typedef BOOL (WINAPI *set_ctx_fn)(HANDLE);
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        set_ctx_fn fn = (set_ctx_fn)(void *)GetProcAddress(user32, "SetProcessDpiAwarenessContext");
        if (fn) {
            fn((HANDLE)(LONG_PTR)-4); /* PER_MONITOR_AWARE_V2 */
        }
    }
}

int main(void) {
    InitializeCriticalSection(&g_io_lock);
    g_lock_ready = 1;

    WCHAR temp_path[MAX_PATH];
    DWORD temp_len = GetTempPathW(MAX_PATH, temp_path);
    if (temp_len && wcslen(temp_path) + 21 < MAX_PATH) {
        wcscat(temp_path, L"neo-limbus-viewer.log");
        g_log = _wfopen(temp_path, L"a");
    }
    log_msg("viewer starting");

    enable_per_monitor_dpi();
    HRESULT co = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);

    char err[256] = { 0 };
    if (FAILED(rdp_shim_init(err, sizeof err))) {
        log_msg("rdp_shim_init failed: %s", err);
        out_line("{\"event\":\"ready\"}");
        out_line("{\"event\":\"state\",\"state\":\"error\",\"reason\":-1,\"detail\":\"RDP 控件初始化失败\",\"session\":null}");
        out_line("{\"event\":\"closed\"}");
        return 1;
    }
    if (FAILED(rdp_shim_trust_localhost_cert(err, sizeof err))) {
        log_msg("localhost certificate trust failed (continuing): %s", err);
    } else {
        log_msg("localhost RDP CertHash trusted");
    }

    HINSTANCE hinst = GetModuleHandleW(NULL);
    WNDCLASSEXW wc;
    ZeroMemory(&wc, sizeof wc);
    wc.cbSize = sizeof wc;
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = viewer_wndproc;
    wc.hInstance = hinst;
    wc.hIcon = (HICON)LoadImageW(
        hinst, MAKEINTRESOURCEW(1), IMAGE_ICON,
        GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_SHARED);
    wc.hIconSm = (HICON)LoadImageW(
        hinst, MAKEINTRESOURCEW(1), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_SHARED);
    wc.hCursor = LoadCursorW(NULL, IDC_ARROW);
    wc.hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH);
    wc.lpszClassName = L"NeoLimbusViewer";
    if (!RegisterClassExW(&wc)) {
        log_msg("RegisterClassExW failed: %lu", GetLastError());
        out_line("{\"event\":\"closed\"}");
        return 1;
    }

    DWORD ex_style = WS_EX_APPWINDOW;
    DWORD style = WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN;
    int nc_w = 0, nc_h = 0;
    get_nonclient_size(NULL, 0, style, FALSE, ex_style, &nc_w, &nc_h);
    RECT work;
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    int max_cw = (work.right - work.left) - nc_w;
    int max_ch = (work.bottom - work.top) - nc_h;
    int init_cw = RDP_DESKTOP_WIDTH;
    int init_ch = RDP_DESKTOP_HEIGHT;
    if (init_cw > max_cw || init_ch > max_ch) {
        fit_16_9_in_rect(max_cw, max_ch, &init_cw, &init_ch);
    }
    if (init_cw < MIN_CLIENT_WIDTH || init_ch < MIN_CLIENT_HEIGHT) {
        init_cw = MIN_CLIENT_WIDTH;
        init_ch = MIN_CLIENT_HEIGHT;
    }
    int win_w = init_cw + nc_w;
    int win_h = init_ch + nc_h;
    int x = work.left + ((work.right - work.left) - win_w) / 2;
    int y = work.top + ((work.bottom - work.top) - win_h) / 2;
    if (x < work.left) x = work.left;
    if (y < work.top) y = work.top;

    g_hwnd = CreateWindowExW(
        ex_style, L"NeoLimbusViewer", L"Neo Limbus · 子会话",
        style,
        x, y, win_w, win_h,
        NULL, NULL, GetModuleHandleW(NULL), NULL);
    if (!g_hwnd) {
        log_msg("CreateWindowExW failed: %lu", GetLastError());
        out_line("{\"event\":\"closed\"}");
        return 1;
    }

    RECT rc;
    GetClientRect(g_hwnd, &rc);
    log_msg("initial client size: %ldx%ld (window %dx%d at %d,%d)",
            (long)rc.right, (long)rc.bottom, win_w, win_h, x, y);
    char create_err[256] = { 0 };
    g_rdp = rdp_shim_create(g_hwnd, rc.right, rc.bottom, create_err, sizeof create_err);
    if (!g_rdp) {
        log_msg("rdp_shim_create failed: %s", create_err);
        out_line("{\"event\":\"ready\"}");
        out_line("{\"event\":\"state\",\"state\":\"error\",\"reason\":-1,\"detail\":\"RDP 控件创建失败\",\"session\":null}");
        out_line("{\"event\":\"closed\"}");
        return 1;
    }
    g_ax = rdp_shim_hwnd(g_rdp);
    layout_ax_child(g_hwnd);
    {
        char info[512] = { 0 };
        rdp_shim_describe_display(g_rdp, info, sizeof info);
        log_msg("initial display config: %s", info);
    }
    g_view_only = 0;
    apply_view_only();

    ShowWindow(g_hwnd, SW_SHOW);
    SetForegroundWindow(g_hwnd);

    SetTimer(g_hwnd, TIMER_STATE, STATE_INTERVAL_MS, NULL);

    out_line("{\"event\":\"ready\"}");
    emit_window();
    emit_view("shown");
    log_msg("ready: hwnd=%p ax=%p", (void *)g_hwnd, (void *)g_ax);

    HANDLE reader = CreateThread(NULL, 0, stdin_reader, NULL, 0, NULL);
    if (!reader) {
        log_msg("CreateThread(stdin) failed: %lu", GetLastError());
    }

    MSG msg;
    while (GetMessageW(&msg, NULL, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    KillTimer(g_hwnd, TIMER_STATE);
    if (g_rdp) {
        rdp_shim_destroy(g_rdp);
        g_rdp = NULL;
        g_ax = NULL;
    }
    if (!g_closed_sent) {
        g_closed_sent = 1;
        out_line("{\"event\":\"closed\"}");
    }

    log_msg("viewer exiting");
    if (g_log) fclose(g_log);
    if (SUCCEEDED(co)) CoUninitialize();
    /* Do not DestroyWindow the ActiveX control (0xc000041d in its RPC
     * thread); process exit reclaims every window. */
    return 0;
}
