#define WIN32_LEAN_AND_MEAN
#include "win_input.h"
#include "capture.h"

#include <windows.h>
#include <shellapi.h>
#include <mmsystem.h>
#include <tlhelp32.h>
#include <stdio.h>
#include <string.h>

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
            Sleep(30);
            post_mouse(hwnd, WM_LBUTTONDOWN, x, y, MK_LBUTTON);
            Sleep(120);
            post_mouse(hwnd, WM_LBUTTONUP, x, y, 0);
        } else {
            activate_window(hwnd);
            send_mouse_abs(hwnd, x, y, 0, 0);
            Sleep(40);
            send_mouse_abs(hwnd, x, y, MOUSEEVENTF_LEFTDOWN, 0);
            Sleep(130);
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

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
#define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

static _Thread_local HANDLE g_hr_timer = NULL;
static _Thread_local int g_hr_timer_tried = 0;

static HANDLE get_hr_timer(void) {
    if (!g_hr_timer_tried) {
        g_hr_timer_tried = 1;
        g_hr_timer = CreateWaitableTimerExW(NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
        if (!g_hr_timer) {
            g_hr_timer = CreateWaitableTimerW(NULL, TRUE, NULL);
        }
    }
    return g_hr_timer;
}

void wni_sleep_us(int64_t us) {
    if (us <= 0) return;
    static LARGE_INTEGER s_freq = {0};
    if (s_freq.QuadPart == 0) QueryPerformanceFrequency(&s_freq);
    if (s_freq.QuadPart <= 0) {
        DWORD ms = (DWORD)((us + 999) / 1000);
        if (ms > 0) Sleep(ms);
        return;
    }

    LARGE_INTEGER now, target;
    QueryPerformanceCounter(&now);
    target.QuadPart = now.QuadPart + (us * s_freq.QuadPart) / 1000000LL;

    if (us >= 1000) {
        HANDLE timer = get_hr_timer();
        int64_t wait_us = us - 600;
        if (timer && wait_us > 0) {
            LARGE_INTEGER due;
            due.QuadPart = -(wait_us * 10LL); /* 100ns relative units */
            if (SetWaitableTimer(timer, &due, 0, NULL, NULL, FALSE)) {
                WaitForSingleObject(timer, (DWORD)((wait_us / 1000) + 50));
            } else {
                DWORD ms = (DWORD)((wait_us) / 1000);
                if (ms > 0) Sleep(ms);
            }
        } else if (us >= 2000) {
            Sleep((DWORD)((us - 1000) / 1000));
        }
    }

    for (;;) {
        QueryPerformanceCounter(&now);
        int64_t rem_ticks = target.QuadPart - now.QuadPart;
        if (rem_ticks <= 0) break;
        int64_t rem_us = (rem_ticks * 1000000LL) / s_freq.QuadPart;
        if (rem_us > 200) {
            SwitchToThread();
        } else {
            YieldProcessor();
        }
    }
}

int wni_get_cursor_client(void *hwnd_v, int *x_out, int *y_out) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd) || !x_out || !y_out) return 0;
    int w = 0, h = 0;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    POINT p = {0, 0};
    if (!GetCursorPos(&p)) return 0;
    if (!ScreenToClient(hwnd, &p)) return 0;
    *x_out = p.x;
    *y_out = p.y;
    return (p.x >= 0 && p.y >= 0 && p.x < w && p.y < h) ? 1 : 0;
}

int wni_cursor_screen(int *x_out, int *y_out) {
    POINT p = {0, 0};
    if (!GetCursorPos(&p)) return 0;
    if (x_out) *x_out = p.x;
    if (y_out) *y_out = p.y;
    return 1;
}

int wni_set_cursor_screen(int x, int y) {
    return SetCursorPos(x, y) ? 1 : 0;
}

int wni_cursor_in_window(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    POINT p = {0, 0};
    if (!GetCursorPos(&p)) return 0;
    RECT r;
    if (!GetClientRect(hwnd, &r)) return 0;
    POINT tl = {0, 0};
    if (!ClientToScreen(hwnd, &tl)) return 0;
    return (p.x >= tl.x && p.y >= tl.y && p.x < tl.x + (r.right - r.left) && p.y < tl.y + (r.bottom - r.top)) ? 1 : 0;
}

int wni_set_cursor_client(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    POINT p = { x, y };
    if (!ClientToScreen(hwnd, &p)) return 0;
    return SetCursorPos(p.x, p.y) ? 1 : 0;
}

int wni_activate_window(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        PostMessageW(hwnd, WM_ACTIVATE, WA_ACTIVE, 0);
        return 1;
    }
    activate_window(hwnd);
    return 1;
}

int wni_mouse_move_raw(void *hwnd_v, int x, int y, int left_down) {
    HWND hwnd = (HWND)hwnd_v;
    int w = 0, h = 0;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        return post_mouse(hwnd, WM_MOUSEMOVE, x, y, left_down ? MK_LBUTTON : 0);
    }
    send_mouse_abs(hwnd, x, y, 0, 0);
    return 1;
}

int wni_mouse_down_raw(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w = 0, h = 0;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        return post_mouse(hwnd, WM_LBUTTONDOWN, x, y, MK_LBUTTON);
    }
    send_mouse_abs(hwnd, x, y, MOUSEEVENTF_LEFTDOWN, 0);
    return 1;
}

int wni_mouse_up_raw(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w = 0, h = 0;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        return post_mouse(hwnd, WM_LBUTTONUP, x, y, 0);
    }
    send_mouse_abs(hwnd, x, y, MOUSEEVENTF_LEFTUP, 0);
    return 1;
}

int wni_wheel_raw(void *hwnd_v, int x, int y, int delta) {
    HWND hwnd = (HWND)hwnd_v;
    int w = 0, h = 0;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_mouse_backend == WNI_BACKEND_POST_MESSAGE) {
        int sx = x, sy = y;
        client_to_screen_pt(hwnd, x, y, &sx, &sy);
        return PostMessageW(hwnd, WM_MOUSEWHEEL, (WPARAM)(short)delta, MAKELPARAM(sx & 0xFFFF, sy & 0xFFFF)) ? 1 : 0;
    }
    send_mouse_abs(hwnd, x, y, 0, 0);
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

int wni_paste_text(void *hwnd_v, const char *utf8) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd) || !utf8 || !utf8[0]) return 0;

    int wlen = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
    if (wlen <= 0 || wlen > 65536) return wni_text(hwnd_v, utf8);

    HGLOBAL hmem = GlobalAlloc(GMEM_MOVEABLE, (SIZE_T)wlen * sizeof(WCHAR));
    if (!hmem) return wni_text(hwnd_v, utf8);
    WCHAR *dst = (WCHAR *)GlobalLock(hmem);
    if (!dst) {
        GlobalFree(hmem);
        return wni_text(hwnd_v, utf8);
    }
    MultiByteToWideChar(CP_UTF8, 0, utf8, -1, dst, wlen);
    GlobalUnlock(hmem);

    BOOL opened = FALSE;
    for (int i = 0; i < 5; ++i) {
        if (OpenClipboard(hwnd)) {
            opened = TRUE;
            break;
        }
        Sleep(20);
    }
    if (!opened) {
        GlobalFree(hmem);
        return wni_text(hwnd_v, utf8);
    }

    WCHAR *saved = NULL;
    SIZE_T saved_bytes = 0;
    HANDLE prev = GetClipboardData(CF_UNICODETEXT);
    if (prev) {
        SIZE_T sz = GlobalSize(prev);
        if (sz > 0 && sz <= 65536 * sizeof(WCHAR)) {
            const void *src = GlobalLock(prev);
            if (src) {
                saved = (WCHAR *)HeapAlloc(GetProcessHeap(), 0, sz);
                if (saved) {
                    memcpy(saved, src, sz);
                    saved_bytes = sz;
                }
                GlobalUnlock(prev);
            }
        }
    }

    EmptyClipboard();
    if (!SetClipboardData(CF_UNICODETEXT, hmem)) {
        CloseClipboard();
        GlobalFree(hmem);
        if (saved) HeapFree(GetProcessHeap(), 0, saved);
        return wni_text(hwnd_v, utf8);
    }
    CloseClipboard();

    activate_window(hwnd);
    wni_ensure_us_layout();
    Sleep(30);

    INPUT in[4];
    ZeroMemory(in, sizeof in);
    in[0].type = INPUT_KEYBOARD;
    in[0].ki.wVk = VK_CONTROL;
    in[1].type = INPUT_KEYBOARD;
    in[1].ki.wVk = 'V';
    in[2].type = INPUT_KEYBOARD;
    in[2].ki.wVk = 'V';
    in[2].ki.dwFlags = KEYEVENTF_KEYUP;
    in[3].type = INPUT_KEYBOARD;
    in[3].ki.wVk = VK_CONTROL;
    in[3].ki.dwFlags = KEYEVENTF_KEYUP;
    UINT sent = SendInput(4, in, sizeof(INPUT));
    Sleep(180);

    if (saved) {
        HGLOBAL hrestore = GlobalAlloc(GMEM_MOVEABLE, saved_bytes);
        if (hrestore) {
            void *rdst = GlobalLock(hrestore);
            if (rdst) {
                memcpy(rdst, saved, saved_bytes);
                GlobalUnlock(hrestore);
                for (int i = 0; i < 3; ++i) {
                    if (OpenClipboard(hwnd)) {
                        EmptyClipboard();
                        if (!SetClipboardData(CF_UNICODETEXT, hrestore)) {
                            GlobalFree(hrestore);
                        }
                        CloseClipboard();
                        hrestore = NULL;
                        break;
                    }
                    Sleep(20);
                }
                if (hrestore) GlobalFree(hrestore);
            } else {
                GlobalFree(hrestore);
            }
        }
        HeapFree(GetProcessHeap(), 0, saved);
    }
    return sent == 4 ? 1 : 0;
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

static int run_cmd_wide(const WCHAR *cmdline) {
    WCHAR buf[1024];
    lstrcpynW(buf, cmdline, 1024);
    STARTUPINFOW si;
    ZeroMemory(&si, sizeof si);
    si.cb = sizeof si;
    PROCESS_INFORMATION pi;
    ZeroMemory(&pi, sizeof pi);
    if (!CreateProcessW(NULL, buf, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) {
        return -1;
    }
    WaitForSingleObject(pi.hProcess, 10000);
    DWORD code = 1;
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return (int)code;
}

static int get_monitor_rect(HWND hwnd, int work_area, RECT *out) {
    HMONITOR mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi;
    ZeroMemory(&mi, sizeof mi);
    mi.cbSize = sizeof mi;
    if (!mon || !GetMonitorInfoW(mon, &mi)) return 0;
    *out = work_area ? mi.rcWork : mi.rcMonitor;
    return 1;
}

int wni_monitor_size(void *hwnd_v, int *w_out, int *h_out, int work_area) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd) || !w_out || !h_out) return 0;
    RECT area;
    if (!get_monitor_rect(hwnd, work_area, &area)) return 0;
    *w_out = area.right - area.left;
    *h_out = area.bottom - area.top;
    return 1;
}

static void switch_full_screen_mode(HWND hwnd) {
    if (!hwnd || !IsWindow(hwnd)) return;
    if (IsIconic(hwnd)) {
        ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        Sleep(500);
    }
    PostMessageW(hwnd, WM_SYSKEYDOWN, VK_RETURN, 0x00000001);
    Sleep(50);
    PostMessageW(hwnd, WM_SYSKEYUP, VK_RETURN, (LPARAM)0xC0000001);
}

static void apply_adjust_win_size(HWND hwnd, int client_w, int client_h) {
    RECT wr, cr;
    if (!GetWindowRect(hwnd, &wr) || !GetClientRect(hwnd, &cr)) return;
    POINT p0 = {0, 0};
    ClientToScreen(hwnd, &p0);
    int ww = wr.right - wr.left;
    int wh = wr.bottom - wr.top;
    int cw = cr.right - cr.left;
    int ch = cr.bottom - cr.top;
    int req_w, req_h;
    if (p0.x != wr.left || p0.y != wr.top) {
        req_w = client_w + (ww - cw);
        req_h = client_h + (wh - ch);
    } else {
        req_w = client_w;
        req_h = client_h;
    }
    SetWindowPos(hwnd, NULL, 0, 0, req_w, req_h, SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE);
}

static void apply_adjust_win_position(HWND hwnd, const WCHAR *style, int background_click) {
    if (!style || wcscmp(style, L"free") == 0) return;
    RECT area;
    if (!get_monitor_rect(hwnd, background_click ? 0 : 1, &area)) return;
    RECT cr;
    if (!GetClientRect(hwnd, &cr)) return;
    int width = cr.right - cr.left;
    int height = cr.bottom - cr.top;
    int x, y;
    if (wcscmp(style, L"left_top") == 0) {
        x = area.left; y = area.top;
    } else if (wcscmp(style, L"right_top") == 0) {
        x = area.right - width; y = area.top;
    } else if (wcscmp(style, L"left_bottom") == 0) {
        x = area.left; y = area.bottom - height;
    } else if (wcscmp(style, L"right_bottom") == 0) {
        x = area.right - width; y = area.bottom - height;
    } else if (wcscmp(style, L"center") == 0) {
        x = area.left + (area.right - area.left - width) / 2;
        y = area.top + (area.bottom - area.top - height) / 2;
    } else {
        return;
    }
    SetWindowPos(hwnd, NULL, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

int wni_window_set_win(void *hwnd_v, int win_size, const char *pos_style_utf8,
                       int background_click, int reduce_miscontact) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    if (win_size <= 0) win_size = 1080;
    int target_cw = (int)((long long)win_size * 16 / 9);
    int target_ch = win_size;
    WCHAR style_w[32] = {0};
    if (pos_style_utf8 && *pos_style_utf8) {
        if (!to_wide(pos_style_utf8, style_w, 32)) lstrcpynW(style_w, L"free", 32);
    } else {
        lstrcpynW(style_w, L"free", 32);
    }

    /* check_win_size: monitor/work area must fit the requested client size. */
    RECT mrect = {0};
    int have_mrect = get_monitor_rect(hwnd, 0, &mrect);
    int mw = have_mrect ? (mrect.right - mrect.left) : 0;
    int mh = have_mrect ? (mrect.bottom - mrect.top) : 0;

    RECT area;
    if (get_monitor_rect(hwnd, background_click ? 0 : 1, &area)) {
        int sw = area.right - area.left;
        int sh = area.bottom - area.top;
        if (sw < target_cw || sh < target_ch) return 2;
    }

    /* When target size matches the entire monitor (e.g. 1920x1080 child session),
     * force borderless fullscreen (WS_POPUP | WS_VISIBLE at monitor origin) so the
     * client area matches target_cw x target_ch pixel-for-pixel instead of toggling
     * fullscreen off or keeping a caption bar that shrinks client height to 1057px. */
    if (have_mrect && target_cw == mw && target_ch == mh) {
        for (int attempt = 0; attempt < 20; ++attempt) {
            if (IsIconic(hwnd)) {
                ShowWindow(hwnd, SW_RESTORE);
                Sleep(200);
            }
            LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
            LONG_PTR desired = (style & ~(LONG_PTR)(WS_CAPTION | WS_THICKFRAME | WS_SIZEBOX | WS_BORDER | WS_DLGFRAME | WS_MAXIMIZEBOX | WS_MINIMIZEBOX | WS_SYSMENU)) | WS_POPUP | WS_VISIBLE;
            if (style != desired) SetWindowLongPtrW(hwnd, GWL_STYLE, desired);
            LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
            LONG_PTR desired_ex = ex & ~(LONG_PTR)(WS_EX_DLGMODALFRAME | WS_EX_CLIENTEDGE | WS_EX_STATICEDGE | WS_EX_WINDOWEDGE);
            if (ex != desired_ex) SetWindowLongPtrW(hwnd, GWL_EXSTYLE, desired_ex);
            UINT swp = SWP_FRAMECHANGED | (background_click ? SWP_NOACTIVATE : 0);
            SetWindowPos(hwnd, HWND_TOP, mrect.left, mrect.top, mw, mh, swp);
            int cw = 0, ch = 0;
            RECT wr;
            if (GetWindowRect(hwnd, &wr) && wni_client_size(hwnd, &cw, &ch) &&
                cw == mw && ch == mh && wr.left == mrect.left && wr.top == mrect.top) {
                return 1;
            }
            Sleep(250);
        }
        return 3;
    }

    /* check_win_size: if the window currently covers the whole monitor, toggle
     * fullscreen off with Alt+Enter (retry once), then restore free position. */
    if (have_mrect) {
        RECT wr;
        if (GetWindowRect(hwnd, &wr)) {
            if ((wr.right - wr.left) == mw && (wr.bottom - wr.top) == mh) {
                int saved_x = wr.left, saved_y = wr.top;
                switch_full_screen_mode(hwnd);
                Sleep(500);
                GetWindowRect(hwnd, &wr);
                if ((wr.right - wr.left) == mw && (wr.bottom - wr.top) == mh) {
                    switch_full_screen_mode(hwnd);
                    Sleep(500);
                }
                if (wcscmp(style_w, L"free") == 0) {
                    SetWindowPos(hwnd, NULL, saved_x, saved_y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
                    Sleep(100);
                }
            }
        }
    }

    for (int attempt = 0; attempt < 20; ++attempt) {
        if (IsIconic(hwnd) || (!background_click && GetForegroundWindow() != hwnd)) {
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        }
        if (!background_click) SetForegroundWindow(hwnd);
        if (reduce_miscontact) {
            if (!background_click) {
                SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE);
            }
            LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
            style &= ~(LONG_PTR)(WS_THICKFRAME | WS_SIZEBOX | WS_MAXIMIZEBOX);
            if (wcscmp(style_w, L"free") != 0) style &= ~(LONG_PTR)(WS_CAPTION | WS_BORDER);
            SetWindowLongPtrW(hwnd, GWL_STYLE, style);
            SetWindowPos(hwnd, NULL, 0, 0, 0, 0,
                         SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED | SWP_NOACTIVATE);
            Sleep(100);
        }
        apply_adjust_win_size(hwnd, target_cw, target_ch);
        apply_adjust_win_position(hwnd, style_w, background_click);
        int cw = 0, ch = 0;
        if (wni_client_size(hwnd, &cw, &ch) && cw == target_cw && ch == target_ch) return 1;
        Sleep(300);
    }
    return 3;
}

int wni_window_set_transparent(void *hwnd_v, int transparent) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (transparent) {
        ex |= WS_EX_LAYERED;
        ex |= WS_EX_TRANSPARENT;
        SetLayeredWindowAttributes(hwnd, 0, 0, LWA_ALPHA);
    } else {
        ex &= ~(LONG_PTR)WS_EX_LAYERED;
        ex &= ~(LONG_PTR)WS_EX_TRANSPARENT;
    }
    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex);
    return 1;
}

int wni_window_reset(void *hwnd_v, int activate) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_STYLE);
    RECT mrect, cur_wr;
    int is_borderless_fullscreen = 0;
    if ((style & WS_POPUP) && get_monitor_rect(hwnd, 0, &mrect) && GetWindowRect(hwnd, &cur_wr)) {
        if ((cur_wr.right - cur_wr.left) == (mrect.right - mrect.left) &&
            (cur_wr.bottom - cur_wr.top) == (mrect.bottom - mrect.top)) {
            is_borderless_fullscreen = 1;
        }
    }
    if (!is_borderless_fullscreen) {
        style |= (WS_CAPTION | WS_THICKFRAME | WS_MAXIMIZEBOX);
        SetWindowLongPtrW(hwnd, GWL_STYLE, style);
    }
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    ex &= ~(LONG_PTR)WS_EX_TOPMOST;
    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex);
    /* set_window_transparent(False) */
    ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    ex &= ~(LONG_PTR)(WS_EX_LAYERED | WS_EX_TRANSPARENT);
    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex);

    UINT flags = SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER;
    if (!activate) flags |= SWP_NOACTIVATE;
    SetWindowPos(hwnd, NULL, 0, 0, 0, 0, flags);
    if (is_borderless_fullscreen) {
        UINT pflags = SWP_NOMOVE | SWP_NOSIZE;
        if (!activate) pflags |= SWP_NOACTIVATE;
        SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, pflags);
        return 1;
    }
    ShowWindow(hwnd, activate ? SW_RESTORE : SW_SHOWNOACTIVATE);
    UINT pflags = SWP_NOMOVE | SWP_NOSIZE;
    if (!activate) pflags |= SWP_NOACTIVATE;
    SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, pflags);

    /* Keep the current client area while restoring the frame: upstream expands
     * the outer window by (outer - client) to compensate the newly restored
     * borders. */
    int cw = 0, ch = 0;
    RECT wr;
    if (!wni_client_size(hwnd, &cw, &ch) || !GetWindowRect(hwnd, &wr)) return 0;
    int ww = wr.right - wr.left;
    int wh = wr.bottom - wr.top;
    UINT sflags = SWP_NOMOVE;
    if (!activate) sflags |= SWP_NOACTIVATE;
    SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, ww * 2 - cw, wh * 2 - ch, sflags);
    return 1;
}

int wni_monitor_hdr_enabled(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return -1;
    HMONITOR mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFOEXW mi;
    ZeroMemory(&mi, sizeof mi);
    mi.cbSize = sizeof mi;
    if (!mon || !GetMonitorInfoW(mon, (MONITORINFO *)&mi)) return -1;
    UINT32 path_count = 0, mode_count = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &path_count, &mode_count) != ERROR_SUCCESS) return -1;
    if (path_count == 0 || path_count > 64 || mode_count > 256) return -1;
    DISPLAYCONFIG_PATH_INFO paths[64];
    DISPLAYCONFIG_MODE_INFO modes[256];
    if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &path_count, paths, &mode_count, modes, NULL) != ERROR_SUCCESS) {
        return -1;
    }
    for (UINT32 i = 0; i < path_count; i++) {
        DISPLAYCONFIG_SOURCE_DEVICE_NAME src;
        ZeroMemory(&src, sizeof src);
        src.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
        src.header.size = sizeof src;
        src.header.adapterId = paths[i].sourceInfo.adapterId;
        src.header.id = paths[i].sourceInfo.id;
        if (DisplayConfigGetDeviceInfo(&src.header) != ERROR_SUCCESS) continue;
        if (src.viewGdiDeviceName[0] && wcscmp(src.viewGdiDeviceName, mi.szDevice) == 0) {
            DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO info;
            ZeroMemory(&info, sizeof info);
            info.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_ADVANCED_COLOR_INFO;
            info.header.size = sizeof info;
            info.header.adapterId = paths[i].targetInfo.adapterId;
            info.header.id = paths[i].targetInfo.id;
            if (DisplayConfigGetDeviceInfo(&info.header) == ERROR_SUCCESS) {
                return info.advancedColorEnabled ? 1 : 0;
            }
            return -1;
        }
    }
    return -1;
}

int wni_reg_read_game_option(unsigned char *out, int cap) {
    if (!out || cap <= 0) return -1;
    HKEY hkey;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\ProjectMoon\\LimbusCompany", 0, KEY_READ, &hkey) != ERROR_SUCCESS) {
        return -1;
    }
    DWORD type = 0;
    DWORD size = (DWORD)cap;
    LONG rc = RegQueryValueExW(hkey, L"LocalSave.LocalGameOptionData_h467498167", NULL, &type, out, &size);
    RegCloseKey(hkey);
    if (rc != ERROR_SUCCESS || type != REG_BINARY) return -1;
    while (size > 0 && out[size - 1] == 0) size--;
    return (int)size;
}

int wni_power_action(const char *action_utf8) {
    if (!action_utf8) return 0;
    if (strcmp(action_utf8, "none") == 0) return 0;
    if (strcmp(action_utf8, "lock") == 0) return LockWorkStation() ? 1 : 0;
    if (strcmp(action_utf8, "sleep") == 0) {
        return run_cmd_wide(L"rundll32.exe powrprof.dll,SetSuspendState Sleep") == 0 ? 1 : 0;
    }
    if (strcmp(action_utf8, "hibernate") == 0) {
        return run_cmd_wide(L"rundll32.exe powrprof.dll,SetSuspendState Hibernate") == 0 ? 1 : 0;
    }
    if (strcmp(action_utf8, "shutdown") == 0) {
        return run_cmd_wide(L"shutdown /s /t 30") == 0 ? 1 : 0;
    }
    return 0;
}

int wni_play_sound(const char *path_utf8) {
    WCHAR wbuf[1024];
    if (!to_wide(path_utf8, wbuf, 1024)) return 0;
    return PlaySoundW(wbuf, NULL, SND_FILENAME | SND_ASYNC | SND_NODEFAULT) ? 1 : 0;
}

static __declspec(thread) int g_keep_awake_depth = 0;

int wni_keep_awake(int enable, int *out_prev, int *out_cur) {
    int prev = g_keep_awake_depth;
    int cur = prev;
    if (enable) {
        cur = prev + 1;
        if (prev == 0) {
            if (SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED) == 0) {
                return 0;
            }
        }
        g_keep_awake_depth = cur;
    } else {
        cur = prev > 0 ? prev - 1 : 0;
        if (prev > 0 && cur == 0) {
            if (SetThreadExecutionState(ES_CONTINUOUS) == 0) {
                return 0;
            }
        }
        g_keep_awake_depth = cur;
    }
    if (out_prev) *out_prev = prev;
    if (out_cur) *out_cur = cur;
    return 1;
}

int wni_window_is_valid(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    return (hwnd && IsWindow(hwnd)) ? 1 : 0;
}

int wni_window_state(void *hwnd_v, int *out_minimized, int *out_active, int *out_x, int *out_y, int *out_w, int *out_h) {
    HWND hwnd = (HWND)hwnd_v;
    if (out_minimized) *out_minimized = 0;
    if (out_active) *out_active = 0;
    if (out_x) *out_x = 0;
    if (out_y) *out_y = 0;
    if (out_w) *out_w = 0;
    if (out_h) *out_h = 0;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    if (out_minimized) *out_minimized = IsIconic(hwnd) ? 1 : 0;
    if (out_active) {
        HWND fg = GetForegroundWindow();
        HWND act = GetActiveWindow();
        *out_active = (fg == hwnd || act == hwnd) ? 1 : 0;
    }
    POINT origin = {0, 0};
    ClientToScreen(hwnd, &origin);
    RECT cr;
    GetClientRect(hwnd, &cr);
    if (out_x) *out_x = origin.x;
    if (out_y) *out_y = origin.y;
    if (out_w) *out_w = cr.right - cr.left;
    if (out_h) *out_h = cr.bottom - cr.top;
    return 1;
}

int wni_window_restore(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    ShowWindow(hwnd, SW_RESTORE);
    return 1;
}

int wni_window_set_foreground(void *hwnd_v) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    return SetForegroundWindow(hwnd) ? 1 : 0;
}

static int wcs_contains_ci(const WCHAR *haystack, const WCHAR *needle) {
    if (!needle || !*needle) return 1;
    size_t nlen = wcslen(needle);
    for (const WCHAR *p = haystack; *p; ++p) {
        size_t i = 0;
        while (i < nlen && p[i]) {
            WCHAR a = p[i], b = needle[i];
            if (a >= L'A' && a <= L'Z') a = (WCHAR)(a + 32);
            if (b >= L'A' && b <= L'Z') b = (WCHAR)(b + 32);
            if (a != b) break;
            ++i;
        }
        if (i == nlen) return 1;
    }
    return 0;
}

/* Lists processes whose executable name contains filter_utf8 (case-insensitive,
 * empty filter = all). Writes a JSON array [{"pid":N,"name":"..."},...] to out. */
int wni_list_processes(const char *filter_utf8, char *out, int cap) {
    if (!out || cap <= 0) return -1;
    out[0] = 0;
    WCHAR filter[256] = {0};
    int has_filter = (filter_utf8 && *filter_utf8 && to_wide(filter_utf8, filter, 256));
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) return -1;
    PROCESSENTRY32W pe;
    ZeroMemory(&pe, sizeof pe);
    pe.dwSize = sizeof pe;
    int pos = 0;
    out[pos++] = '[';
    int first = 1;
    if (Process32FirstW(snap, &pe)) {
        do {
            if (has_filter && !wcs_contains_ci(pe.szExeFile, filter)) continue;
            char name_utf8[512];
            int n = WideCharToMultiByte(CP_UTF8, 0, pe.szExeFile, -1, name_utf8, sizeof name_utf8, NULL, NULL);
            if (n <= 0) continue;
            char entry[1200];
            int el = _snprintf_s(entry, sizeof entry, _TRUNCATE, "%s{\"pid\":%lu,\"name\":\"",
                                 first ? "" : ",", (unsigned long)pe.th32ProcessID);
            if (el <= 0) continue;
            for (int i = 0; name_utf8[i] && el < (int)sizeof entry - 8; ++i) {
                unsigned char c = (unsigned char)name_utf8[i];
                if (c == '"' || c == '\\') {
                    entry[el++] = '\\';
                    entry[el++] = (char)c;
                } else if (c < 0x20) {
                    el += _snprintf_s(entry + el, sizeof entry - el, _TRUNCATE, "\\u%04x", c);
                } else {
                    entry[el++] = (char)c;
                }
            }
            el += _snprintf_s(entry + el, sizeof entry - el, _TRUNCATE, "\"}");
            if (pos + el >= cap - 2) break;
            memcpy(out + pos, entry, (size_t)el);
            pos += el;
            first = 0;
        } while (Process32NextW(snap, &pe));
    }
    CloseHandle(snap);
    out[pos++] = ']';
    out[pos] = 0;
    return pos;
}

int wni_process_alive(int pid) {
    if (pid <= 0) return 0;
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
    if (!h) return 0;
    DWORD code = 0;
    int alive = (GetExitCodeProcess(h, &code) && code == STILL_ACTIVE) ? 1 : 0;
    CloseHandle(h);
    return alive;
}

int wni_process_terminate(int pid) {
    if (pid <= 0) return 0;
    HANDLE h = OpenProcess(PROCESS_TERMINATE, FALSE, (DWORD)pid);
    if (!h) return 0;
    int ok = TerminateProcess(h, 1) ? 1 : 0;
    CloseHandle(h);
    return ok;
}
