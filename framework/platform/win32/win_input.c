#define WIN32_LEAN_AND_MEAN
#include "win_input.h"
#include "capture.h"

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <string.h>

static int g_bg_mode = 0;
static int g_mouse_backend = WNI_BACKEND_SEND_INPUT;
static int g_key_backend = WNI_BACKEND_SEND_INPUT;
static int g_lbutton_down = 0;

static int to_wide(const char *s, WCHAR *out, int cap) {
    out[0] = 0;
    if (!s || !*s) return 0;
    return MultiByteToWideChar(CP_UTF8, 0, s, -1, out, cap) > 0;
}

static int normalize_backend(int backend) {
    return backend == WNI_BACKEND_POST_MESSAGE ? WNI_BACKEND_POST_MESSAGE : WNI_BACKEND_SEND_INPUT;
}

int wni_set_mouse_backend(int backend) {
    g_mouse_backend = normalize_backend(backend);
    return g_mouse_backend;
}

int wni_get_mouse_backend(void) {
    return g_mouse_backend;
}

int wni_set_key_backend(int backend) {
    g_key_backend = normalize_backend(backend);
    return g_key_backend;
}

int wni_get_key_backend(void) {
    return g_key_backend;
}

int wni_set_input_mode(int bg_mode) {
    g_bg_mode = bg_mode ? 1 : 0;
    return g_bg_mode;
}

int wni_get_input_mode(void) {
    return g_bg_mode;
}

int wni_client_size(void *hwnd_v, int *w_out, int *h_out) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    RECT r;
    if (!GetClientRect(hwnd, &r)) return 0;
    *w_out = r.right - r.left;
    *h_out = r.bottom - r.top;
    return (*w_out > 0 && *h_out > 0);
}

int wni_ensure_not_minimized(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    if (IsIconic(hwnd)) {
        ShowWindow(hwnd, SW_RESTORE);
        Sleep(500);
    }
    return !IsIconic(hwnd);
}

typedef struct {
    const WCHAR *exe;
    const WCHAR *class_hint;
    const WCHAR *title_hint;
    HWND best_exe;
    uint64_t best_exe_area;
    HWND best_hint;
} WinFind;

static const WCHAR *base_name_w(const WCHAR *p) {
    const WCHAR *b = p;
    for (const WCHAR *s = p; *s; ++s) if (*s == L'\\' || *s == L'/') b = s + 1;
    return b;
}

static BOOL CALLBACK find_win_cb(HWND hwnd, LPARAM lp) {
    WinFind *f = (WinFind *)lp;
    if (!IsWindowVisible(hwnd)) return TRUE;
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (ex & WS_EX_TOOLWINDOW) return TRUE;

    if ((f->class_hint || f->title_hint) && !f->best_hint) {
        int match = 1;
        if (f->class_hint) {
            WCHAR cls[128] = {0};
            GetClassNameW(hwnd, cls, 128);
            if (wcscmp(cls, f->class_hint) != 0) match = 0;
        }
        if (match && f->title_hint) {
            WCHAR title[256] = {0};
            GetWindowTextW(hwnd, title, 256);
            if (wcsstr(title, f->title_hint) == NULL) match = 0;
        }
        if (match) f->best_hint = hwnd;
    }

    if (!f->exe || !*f->exe) return TRUE;
    RECT r;
    if (!GetWindowRect(hwnd, &r)) return TRUE;
    int w = r.right - r.left, h = r.bottom - r.top;
    if (w <= 0 || h <= 0) return TRUE;
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    if (!pid) return TRUE;
    HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!proc) return TRUE;
    WCHAR image[MAX_PATH];
    DWORD len = MAX_PATH;
    BOOL ok = QueryFullProcessImageNameW(proc, 0, image, &len);
    CloseHandle(proc);
    if (!ok) return TRUE;
    if (_wcsicmp(base_name_w(image), f->exe) == 0) {
        uint64_t area = (uint64_t)w * (uint64_t)h;
        if (area > f->best_exe_area) {
            f->best_exe_area = area;
            f->best_exe = hwnd;
        }
    }
    return TRUE;
}

int wni_find_window(const char *exe_utf8, const char *class_hint_utf8,
                    const char *title_hint_utf8, void **hwnd_out) {
    if (!hwnd_out) return 0;
    *hwnd_out = NULL;
    WCHAR exe[MAX_PATH] = {0};
    WCHAR cls[128] = {0};
    WCHAR title[256] = {0};
    int has_exe = (exe_utf8 && *exe_utf8 && to_wide(exe_utf8, exe, MAX_PATH));
    int has_cls = (class_hint_utf8 && *class_hint_utf8 && to_wide(class_hint_utf8, cls, 128));
    int has_title = (title_hint_utf8 && *title_hint_utf8 && to_wide(title_hint_utf8, title, 256));
    if (!has_exe && !has_cls && !has_title) return 0;
    WinFind f;
    ZeroMemory(&f, sizeof f);
    f.exe = has_exe ? base_name_w(exe) : NULL;
    f.class_hint = has_cls ? cls : NULL;
    f.title_hint = has_title ? title : NULL;
    EnumWindows(find_win_cb, (LPARAM)&f);
    HWND pick = f.best_exe ? f.best_exe : f.best_hint;
    if (!pick) return 0;
    *hwnd_out = (void *)pick;
    return 1;
}

int wni_find_game_window(const char *exe_utf8, void **hwnd_out) {
    return wni_find_window(exe_utf8, NULL, NULL, hwnd_out);
}

int wni_is_window(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    return (hwnd && IsWindow(hwnd)) ? 1 : 0;
}

static void swizzle_bgra_to_rgba_inplace(uint8_t *buf, size_t pixels) {
    /* 32-bit packed channel swap (BGRA -> RGBA, alpha = 255); auto-vectorizes
     * cleanly under -O2/-O3 to SSE2/AVX2. */
    uint32_t *p = (uint32_t *)buf;
    for (size_t i = 0; i < pixels; ++i) {
        uint32_t v = p[i];
        p[i] = (v & 0x0000FF00u) | ((v & 0x000000FFu) << 16) | ((v & 0x00FF0000u) >> 16) | 0xFF000000u;
    }
}

int wni_capture_client_rgba_ex(void *hwnd_v, uint8_t *dst_rgba, size_t dst_cap,
                               uint64_t known_seq, int *w_out, int *h_out,
                               uint64_t *seq_out) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !dst_rgba || !w_out || !h_out) return 0;
    int cw = 0, ch = 0, backend = 0;
    uint64_t wseq = 0;
    /* Capture directly into dst_rgba as BGRA, then swizzle R/B in place to
     * avoid allocating a second 8 MB frame buffer on every call. */
    int rc = nlc_capture_window_client_bgra_ex(hwnd, dst_rgba, dst_cap, known_seq, &cw, &ch, &backend, &wseq);
    if (rc == 2) {
        *w_out = cw;
        *h_out = ch;
        if (seq_out) *seq_out = wseq;
        return 2;
    }
    if (rc != 1 || cw <= 0 || ch <= 0 || (size_t)cw * (size_t)ch * 4 > dst_cap) {
        return 0;
    }
    swizzle_bgra_to_rgba_inplace(dst_rgba, (size_t)cw * (size_t)ch);
    *w_out = cw;
    *h_out = ch;
    if (seq_out) *seq_out = wseq;
    return 1;
}

int wni_capture_client_rgba(void *hwnd_v, uint8_t *dst_rgba, int *w_out, int *h_out) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !dst_rgba || !w_out || !h_out) return 0;
    int w = 0, h = 0;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    size_t cap = (size_t)w * (size_t)h * 4;
    return wni_capture_client_rgba_ex(hwnd, dst_rgba, cap, 0, w_out, h_out, NULL) == 1;
}

static void activate_window(HWND hwnd) {
    if (!hwnd || !IsWindow(hwnd)) return;
    if (GetForegroundWindow() != hwnd) {
        DWORD fg_tid = GetWindowThreadProcessId(GetForegroundWindow(), NULL);
        DWORD my_tid = GetCurrentThreadId();
        if (fg_tid != 0 && fg_tid != my_tid) AttachThreadInput(my_tid, fg_tid, TRUE);
        SetForegroundWindow(hwnd);
        BringWindowToTop(hwnd);
        if (fg_tid != 0 && fg_tid != my_tid) AttachThreadInput(my_tid, fg_tid, FALSE);
        Sleep(30);
    }
}

static int client_to_screen_pt(HWND hwnd, int cx, int cy, int *sx, int *sy) {
    POINT p = { cx, cy };
    if (!ClientToScreen(hwnd, &p)) return 0;
    *sx = p.x;
    *sy = p.y;
    return 1;
}

static void send_mouse(DWORD flags, LONG dx, LONG dy, DWORD data) {
    INPUT in;
    ZeroMemory(&in, sizeof in);
    in.type = INPUT_MOUSE;
    in.mi.dx = dx;
    in.mi.dy = dy;
    in.mi.mouseData = data;
    in.mi.dwFlags = flags;
    SendInput(1, &in, sizeof(INPUT));
}

static void send_mouse_abs(HWND hwnd, int cx, int cy, DWORD extra_flags, DWORD data) {
    int sx = cx, sy = cy;
    client_to_screen_pt(hwnd, cx, cy, &sx, &sy);
    int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
    int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
    int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
    int vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    if (vw <= 1) vw = GetSystemMetrics(SM_CXSCREEN);
    if (vh <= 1) vh = GetSystemMetrics(SM_CYSCREEN);
    if (vw <= 1) vw = 2;
    if (vh <= 1) vh = 2;
    LONG nx = (LONG)(((double)(sx - vx) * 65535.0) / (double)(vw - 1) + 0.5);
    LONG ny = (LONG)(((double)(sy - vy) * 65535.0) / (double)(vh - 1) + 0.5);
    if (nx < 0) nx = 0; if (nx > 65535) nx = 65535;
    if (ny < 0) ny = 0; if (ny > 65535) ny = 65535;
    send_mouse(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK | extra_flags, nx, ny, data);
}

static int is_extended_vk(int vk) {
    switch (vk) {
        case VK_UP: case VK_DOWN: case VK_LEFT: case VK_RIGHT:
        case VK_HOME: case VK_END: case VK_PRIOR: case VK_NEXT:
        case VK_INSERT: case VK_DELETE: case VK_RCONTROL: case VK_RMENU:
            return 1;
        default:
            return 0;
    }
}

static int post_mouse(HWND hwnd, UINT msg, int cx, int cy, WPARAM wp) {
    LPARAM lp = MAKELPARAM(cx & 0xFFFF, cy & 0xFFFF);
    return PostMessageW(hwnd, msg, wp, lp) ? 1 : 0;
}

int wni_tap(void *hwnd_v, int x, int y, int times) {
    HWND hwnd = (HWND)hwnd_v;
    if (!wni_client_size(hwnd, &(int){0}, &(int){0})) return 0;
    if (times <= 0) times = 1;
    if (times > 20) times = 20;
    for (int i = 0; i < times; ++i) {
        if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
            PostMessageW(hwnd, WM_ACTIVATE, WA_ACTIVE, 0);
            post_mouse(hwnd, WM_MOUSEMOVE, x, y, 0);
            Sleep(20);
            post_mouse(hwnd, WM_LBUTTONDOWN, x, y, MK_LBUTTON);
            Sleep(50);
            post_mouse(hwnd, WM_LBUTTONUP, x, y, 0);
        } else {
            activate_window(hwnd);
            send_mouse_abs(hwnd, x, y, 0, 0);
            Sleep(30);
            send_mouse_abs(hwnd, x, y, MOUSEEVENTF_LEFTDOWN, 0);
            Sleep(50);
            send_mouse_abs(hwnd, x, y, MOUSEEVENTF_LEFTUP, 0);
        }
        Sleep(60);
    }
    return 1;
}

int wni_down(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    g_lbutton_down = 1;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        PostMessageW(hwnd, WM_ACTIVATE, WA_ACTIVE, 0);
        return post_mouse(hwnd, WM_LBUTTONDOWN, x, y, MK_LBUTTON);
    }
    activate_window(hwnd);
    send_mouse_abs(hwnd, x, y, 0, 0);
    Sleep(20);
    send_mouse_abs(hwnd, x, y, MOUSEEVENTF_LEFTDOWN, 0);
    return 1;
}

int wni_move(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        return post_mouse(hwnd, WM_MOUSEMOVE, x, y, g_lbutton_down ? MK_LBUTTON : 0);
    }
    send_mouse_abs(hwnd, x, y, 0, 0);
    return 1;
}

int wni_up(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    g_lbutton_down = 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        return post_mouse(hwnd, WM_LBUTTONUP, x, y, 0);
    }
    send_mouse(MOUSEEVENTF_LEFTUP, 0, 0, 0);
    return 1;
}

int wni_drag(void *hwnd_v, int x0, int y0, int x1, int y1, int duration_ms, int hold_ms) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (duration_ms < 0) duration_ms = 0;
    if (duration_ms > 15000) duration_ms = 15000;
    if (hold_ms < 0) hold_ms = 0;
    wni_move(hwnd, x0, y0);
    Sleep(40);
    wni_down(hwnd, x0, y0);
    Sleep(30);
    if (duration_ms == 0) {
        wni_move(hwnd, x1, y1);
    } else {
        int steps = duration_ms / 15;
        if (steps < 2) steps = 2;
        if (steps > 100) steps = 100;
        ULONGLONG start_tick = GetTickCount64();
        for (int i = 1; i <= steps; ++i) {
            int cx = x0 + (int)((int64_t)(x1 - x0) * i / steps);
            int cy = y0 + (int)((int64_t)(y1 - y0) * i / steps);
            wni_move(hwnd, cx, cy);
            ULONGLONG target_tick = start_tick + (ULONGLONG)((int64_t)duration_ms * i / steps);
            ULONGLONG now_tick = GetTickCount64();
            if (target_tick > now_tick) Sleep((DWORD)(target_tick - now_tick));
        }
    }
    if (hold_ms > 0) Sleep((DWORD)hold_ms);
    Sleep(40);
    wni_up(hwnd, x1, y1);
    return 1;
}

int wni_scroll(void *hwnd_v, int x, int y, int delta) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        int sx = x, sy = y;
        client_to_screen_pt(hwnd, x, y, &sx, &sy);
        return PostMessageW(hwnd, WM_MOUSEWHEEL, MAKEWPARAM(0, (WORD)(short)delta), MAKELPARAM(sx & 0xFFFF, sy & 0xFFFF)) ? 1 : 0;
    }
    activate_window(hwnd);
    send_mouse_abs(hwnd, x, y, 0, 0);
    Sleep(15);
    send_mouse(MOUSEEVENTF_WHEEL, 0, 0, (DWORD)(int)delta);
    return 1;
}

void wni_ensure_us_layout(void) {
    HWND fg = GetForegroundWindow();
    DWORD tid = GetWindowThreadProcessId(fg, NULL);
    HKL cur = GetKeyboardLayout(tid);
    if (((ULONG_PTR)cur & 0xFFFF) == 0x0409) return;
    HKL us = LoadKeyboardLayoutW(L"00000409", KLF_ACTIVATE);
    if (us && fg) {
        PostMessageW(fg, WM_INPUTLANGCHANGEREQUEST, 0, (LPARAM)us);
    }
}

int wni_key_down(void *hwnd_v, int vk) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (vk >= 'A' && vk <= 'Z') wni_ensure_us_layout();
    UINT scan = MapVirtualKeyW((UINT)vk, MAPVK_VK_TO_VSC);
    if (g_key_backend == WNI_BACKEND_POST_MESSAGE) {
        PostMessageW(hwnd, WM_ACTIVATE, WA_ACTIVE, 0);
        LPARAM lp = 1 | ((LPARAM)(scan & 0xFF) << 16);
        if (is_extended_vk(vk)) lp |= (1 << 24);
        return PostMessageW(hwnd, WM_KEYDOWN, (WPARAM)vk, lp) ? 1 : 0;
    }
    activate_window(hwnd);
    INPUT in;
    ZeroMemory(&in, sizeof in);
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = (WORD)vk;
    in.ki.wScan = (WORD)scan;
    if (is_extended_vk(vk)) in.ki.dwFlags |= KEYEVENTF_EXTENDEDKEY;
    SendInput(1, &in, sizeof(INPUT));
    return 1;
}

int wni_key_up(void *hwnd_v, int vk) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    UINT scan = MapVirtualKeyW((UINT)vk, MAPVK_VK_TO_VSC);
    if (g_key_backend == WNI_BACKEND_POST_MESSAGE) {
        LPARAM lp = 1 | ((LPARAM)(scan & 0xFF) << 16) | (1 << 30) | (1u << 31);
        if (is_extended_vk(vk)) lp |= (1 << 24);
        return PostMessageW(hwnd, WM_KEYUP, (WPARAM)vk, lp) ? 1 : 0;
    }
    INPUT in;
    ZeroMemory(&in, sizeof in);
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = (WORD)vk;
    in.ki.wScan = (WORD)scan;
    in.ki.dwFlags = KEYEVENTF_KEYUP | (is_extended_vk(vk) ? KEYEVENTF_EXTENDEDKEY : 0);
    SendInput(1, &in, sizeof(INPUT));
    return 1;
}

int wni_key_press(void *hwnd_v, int vk, int hold_ms) {
    if (!wni_key_down(hwnd_v, vk)) return 0;
    if (hold_ms < 20) hold_ms = 20;
    if (hold_ms > 2000) hold_ms = 2000;
    Sleep((DWORD)hold_ms);
    wni_key_up(hwnd_v, vk);
    return 1;
}

int wni_text(void *hwnd_v, const char *utf8) {
    HWND hwnd = (HWND)hwnd_v;
    WCHAR wbuf[512];
    if (!utf8 || !to_wide(utf8, wbuf, 512)) return 0;
    int n = (int)wcslen(wbuf);
    for (int i = 0; i < n; ++i) {
        if (g_key_backend == WNI_BACKEND_POST_MESSAGE) {
            PostMessageW(hwnd, WM_CHAR, wbuf[i], 0);
        } else {
            INPUT in[2];
            ZeroMemory(in, sizeof in);
            in[0].type = INPUT_KEYBOARD;
            in[0].ki.wScan = wbuf[i];
            in[0].ki.dwFlags = KEYEVENTF_UNICODE;
            in[1] = in[0];
            in[1].ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
            SendInput(2, in, sizeof(INPUT));
        }
        Sleep(10);
    }
    return 1;
}

int wni_launch(const char *path_or_url_utf8) {
    WCHAR wbuf[1024];
    if (!to_wide(path_or_url_utf8, wbuf, 1024)) return 0;
    HINSTANCE r = ShellExecuteW(NULL, L"open", wbuf, NULL, NULL, SW_SHOWNORMAL);
    return ((INT_PTR)r > 32) ? 1 : 0;
}

#include <winsock2.h>
#include <ws2tcpip.h>
#pragma comment(lib, "ws2_32.lib")

int wni_http_local(int port, const char *method, const char *path, const char *body_utf8, char *out_body, int out_cap) {
    if (!out_body || out_cap <= 0) return -1;
    out_body[0] = 0;
    static volatile LONG wsa_ready = 0;
    if (InterlockedCompareExchange(&wsa_ready, 1, 0) == 0) {
        WSADATA wd;
        WSAStartup(MAKEWORD(2, 2), &wd);
    }
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) return -2;
    int timeout_ms = 3000;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&timeout_ms, sizeof timeout_ms);
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char *)&timeout_ms, sizeof timeout_ms);

    struct sockaddr_in addr;
    ZeroMemory(&addr, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons((unsigned short)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(s, (struct sockaddr *)&addr, sizeof addr) != 0) {
        closesocket(s);
        return -3;
    }

    const char *body = body_utf8 ? body_utf8 : "";
    size_t blen = strlen(body);
    char hdr[1024];
    int hlen = _snprintf_s(hdr, sizeof hdr, _TRUNCATE,
        "%s %s HTTP/1.0\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: %llu\r\nConnection: close\r\n\r\n",
        method ? method : "GET", path ? path : "/", (unsigned long long)blen);
    if (hlen <= 0 || send(s, hdr, hlen, 0) != hlen) {
        closesocket(s);
        return -4;
    }
    if (blen > 0 && send(s, body, (int)blen, 0) != (int)blen) {
        closesocket(s);
        return -5;
    }

    // Read full response (Connection: close).
    char raw[1024 * 1024];
    size_t total = 0;
    while (total < sizeof raw - 1) {
        int n = recv(s, raw + total, (int)(sizeof raw - 1 - total), 0);
        if (n <= 0) break;
        total += (size_t)n;
    }
    closesocket(s);
    raw[total] = 0;

    char *sep = strstr(raw, "\r\n\r\n");
    if (!sep) return -6;
    char *bstart = sep + 4;
    size_t rlen = total - (size_t)(bstart - raw);
    if (rlen >= (size_t)out_cap) rlen = (size_t)out_cap - 1;
    memcpy(out_body, bstart, rlen);
    out_body[rlen] = 0;
    return (int)rlen;
}

int wni_kill_process(const char *exe_name_utf8) {
    WCHAR exe[MAX_PATH];
    if (!to_wide(exe_name_utf8, exe, MAX_PATH)) return 0;
    WCHAR cmd[MAX_PATH + 64];
    _snwprintf_s(cmd, MAX_PATH + 64, _TRUNCATE, L"taskkill /F /IM %s", base_name_w(exe));
    STARTUPINFOW si;
    ZeroMemory(&si, sizeof si);
    si.cb = sizeof si;
    PROCESS_INFORMATION pi;
    ZeroMemory(&pi, sizeof pi);
    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) {
        return 0;
    }
    WaitForSingleObject(pi.hProcess, 10000);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return 1;
}
