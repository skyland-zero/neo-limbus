#define WIN32_LEAN_AND_MEAN
#include "win_input.h"
#include "capture.h"

#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <string.h>

static int g_bg_mode = 0;

static int to_wide(const char *s, WCHAR *out, int cap) {
    out[0] = 0;
    if (!s || !*s) return 0;
    return MultiByteToWideChar(CP_UTF8, 0, s, -1, out, cap) > 0;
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
    HWND best_exe;
    uint64_t best_exe_area;
    HWND limbus_cls;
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

    WCHAR cls[64] = {0};
    GetClassNameW(hwnd, cls, 64);
    WCHAR title[128] = {0};
    GetWindowTextW(hwnd, title, 128);
    if (wcscmp(cls, L"UnityWndClass") == 0 && wcsstr(title, L"LimbusCompany") != NULL) {
        if (!f->limbus_cls) f->limbus_cls = hwnd;
    }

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

int wni_find_game_window(const char *exe_utf8, void **hwnd_out) {
    if (!hwnd_out) return 0;
    *hwnd_out = NULL;
    WCHAR exe[MAX_PATH];
    if (!to_wide(exe_utf8 && *exe_utf8 ? exe_utf8 : "LimbusCompany.exe", exe, MAX_PATH)) return 0;
    WinFind f;
    ZeroMemory(&f, sizeof f);
    f.exe = base_name_w(exe);
    EnumWindows(find_win_cb, (LPARAM)&f);
    HWND pick = f.best_exe ? f.best_exe : f.limbus_cls;
    if (!pick) return 0;
    *hwnd_out = (void *)pick;
    return 1;
}

static void bgra_to_rgba(const uint8_t *src, int src_stride, int w, int h, uint8_t *dst) {
    for (int y = 0; y < h; ++y) {
        const uint8_t *s = src + (size_t)y * (size_t)src_stride;
        uint8_t *d = dst + (size_t)y * (size_t)(w * 4);
        for (int x = 0; x < w; ++x) {
            d[0] = s[2];
            d[1] = s[1];
            d[2] = s[0];
            d[3] = 255;
            s += 4;
            d += 4;
        }
    }
}

static int count_nonblack(const uint8_t *bgra, int w, int h, int stride) {
    int step_x = w / 128; if (step_x < 1) step_x = 1;
    int step_y = h / 72; if (step_y < 1) step_y = 1;
    int total = 0, on = 0;
    for (int y = 0; y < h; y += step_y) {
        const uint8_t *row = bgra + (size_t)y * (size_t)stride;
        for (int x = 0; x < w; x += step_x) {
            const uint8_t *p = row + x * 4;
            if (p[0] + p[1] + p[2] > 30) on++;
            total++;
        }
    }
    return total > 0 ? (on * 100) / total : 0;
}

static uint8_t *grab_pw(HWND hwnd, int w, int h, uint8_t *bgra, int *out_h) {
    HDC win_dc = GetWindowDC(hwnd);
    if (!win_dc) return NULL;
    HDC mem = CreateCompatibleDC(win_dc);
    HBITMAP bmp = CreateCompatibleBitmap(win_dc, w, h);
    HGDIOBJ old = SelectObject(mem, bmp);
    BOOL ok = PrintWindow(hwnd, mem, 3);
    int stride = w * 4;
    if (!ok) {
        ok = PrintWindow(hwnd, mem, 0);
    }
    if (ok) {
        BITMAPINFO bi;
        ZeroMemory(&bi, sizeof bi);
        bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bi.bmiHeader.biWidth = w;
        bi.bmiHeader.biHeight = -h;
        bi.bmiHeader.biPlanes = 1;
        bi.bmiHeader.biBitCount = 32;
        bi.bmiHeader.biCompression = BI_RGB;
        if (!GetDIBits(mem, bmp, 0, (UINT)h, bgra, &bi, DIB_RGB_COLORS)) ok = FALSE;
    }
    SelectObject(mem, old);
    DeleteObject(bmp);
    DeleteDC(mem);
    ReleaseDC(hwnd, win_dc);
    if (!ok) return NULL;
    *out_h = h;
    return bgra;
}

static uint8_t *grab_screen_region(HWND hwnd, int w, int h, uint8_t *bgra, int *out_h) {
    POINT org = { 0, 0 };
    if (!ClientToScreen(hwnd, &org)) return NULL;
    HDC screen = GetDC(NULL);
    if (!screen) return NULL;
    HDC mem = CreateCompatibleDC(screen);
    HBITMAP bmp = CreateCompatibleBitmap(screen, w, h);
    HGDIOBJ old = SelectObject(mem, bmp);
    BOOL ok = BitBlt(mem, 0, 0, w, h, screen, org.x, org.y, SRCCOPY);
    BITMAPINFO bi;
    ZeroMemory(&bi, sizeof bi);
    bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bi.bmiHeader.biWidth = w;
    bi.bmiHeader.biHeight = -h;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;
    if (ok) ok = (GetDIBits(mem, bmp, 0, (UINT)h, bgra, &bi, DIB_RGB_COLORS) != 0);
    SelectObject(mem, old);
    DeleteObject(bmp);
    DeleteDC(mem);
    ReleaseDC(NULL, screen);
    if (!ok) return NULL;
    *out_h = h;
    return bgra;
}

int wni_capture_client_rgba(void *hwnd_v, uint8_t *dst_rgba, int *w_out, int *h_out) {
    HWND hwnd = (HWND)hwnd_v;
    if (!hwnd || !dst_rgba || !w_out || !h_out) return 0;
    int w = 0, h = 0;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    wni_ensure_not_minimized(hwnd);

    size_t bytes = (size_t)w * (size_t)h * 4;
    uint8_t *buf_a = (uint8_t *)HeapAlloc(GetProcessHeap(), 0, bytes);
    uint8_t *buf_b = (uint8_t *)HeapAlloc(GetProcessHeap(), 0, bytes);
    if (!buf_a || !buf_b) {
        if (buf_a) HeapFree(GetProcessHeap(), 0, buf_a);
        if (buf_b) HeapFree(GetProcessHeap(), 0, buf_b);
        return 0;
    }
    uint8_t *chosen = NULL;
    int hh = 0;
    // Prefer screen BitBlt when the window is foreground and unobstructed (fast & exact),
    // and PrintWindow when occluded or BitBlt comes back blank.
    int fg = (GetForegroundWindow() == hwnd);
    if (fg && grab_screen_region(hwnd, w, h, buf_a, &hh) && count_nonblack(buf_a, w, h, w * 4) >= 3) {
        chosen = buf_a;
    } else {
        if (grab_pw(hwnd, w, h, buf_a, &hh) && count_nonblack(buf_a, w, h, w * 4) >= 3) {
            chosen = buf_a;
        } else if (grab_screen_region(hwnd, w, h, buf_b, &hh)) {
            if (!chosen || count_nonblack(buf_b, w, h, w * 4) > count_nonblack(chosen, w, h, w * 4)) {
                chosen = buf_b;
            }
        }
    }
    if (chosen) {
        bgra_to_rgba(chosen, w * 4, w, h, dst_rgba);
        *w_out = w;
        *h_out = h;
    }
    HeapFree(GetProcessHeap(), 0, buf_a);
    HeapFree(GetProcessHeap(), 0, buf_b);
    return chosen != NULL;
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
        if (g_bg_mode) {
            PostMessageW(hwnd, WM_ACTIVATE, WA_ACTIVE, 0);
            post_mouse(hwnd, WM_MOUSEMOVE, x, y, 0);
            post_mouse(hwnd, WM_LBUTTONDOWN, x, y, MK_LBUTTON);
            Sleep(30);
            post_mouse(hwnd, WM_LBUTTONUP, x, y, 0);
        } else {
            activate_window(hwnd);
            int sx = x, sy = y;
            client_to_screen_pt(hwnd, x, y, &sx, &sy);
            SetCursorPos(sx, sy);
            Sleep(15);
            send_mouse(MOUSEEVENTF_LEFTDOWN, 0, 0, 0);
            Sleep(35);
            send_mouse(MOUSEEVENTF_LEFTUP, 0, 0, 0);
        }
        Sleep(60);
    }
    return 1;
}

int wni_down(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_bg_mode) return post_mouse(hwnd, WM_LBUTTONDOWN, x, y, MK_LBUTTON);
    activate_window(hwnd);
    int sx = x, sy = y;
    client_to_screen_pt(hwnd, x, y, &sx, &sy);
    SetCursorPos(sx, sy);
    Sleep(15);
    send_mouse(MOUSEEVENTF_LEFTDOWN, 0, 0, 0);
    return 1;
}

int wni_move(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_bg_mode) return post_mouse(hwnd, WM_MOUSEMOVE, x, y, MK_LBUTTON);
    int sx = x, sy = y;
    client_to_screen_pt(hwnd, x, y, &sx, &sy);
    SetCursorPos(sx, sy);
    return 1;
}

int wni_up(void *hwnd_v, int x, int y) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    if (g_bg_mode) return post_mouse(hwnd, WM_LBUTTONUP, x, y, 0);
    int sx = x, sy = y;
    client_to_screen_pt(hwnd, x, y, &sx, &sy);
    SetCursorPos(sx, sy);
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
    int steps = duration_ms / 25;
    if (steps < 8) steps = 8;
    if (steps > 100) steps = 100;
    for (int i = 1; i <= steps; ++i) {
        int cx = x0 + (int)((int64_t)(x1 - x0) * i / steps);
        int cy = y0 + (int)((int64_t)(y1 - y0) * i / steps);
        wni_move(hwnd, cx, cy);
        Sleep(20);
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
    if (g_bg_mode) {
        int sx = x, sy = y;
        client_to_screen_pt(hwnd, x, y, &sx, &sy);
        return PostMessageW(hwnd, WM_MOUSEWHEEL, (WPARAM)(short)delta, MAKELPARAM(sx & 0xFFFF, sy & 0xFFFF)) ? 1 : 0;
    }
    int sx = x, sy = y;
    client_to_screen_pt(hwnd, x, y, &sx, &sy);
    SetCursorPos(sx, sy);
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
    if (g_bg_mode) {
        LPARAM lp = 1 | ((LPARAM)(scan & 0xFF) << 16);
        switch (vk) {
            case VK_UP: case VK_DOWN: case VK_LEFT: case VK_RIGHT:
            case VK_HOME: case VK_END: case VK_PRIOR: case VK_NEXT:
            case VK_INSERT: case VK_DELETE: case VK_RCONTROL: case VK_RMENU:
                lp |= (1 << 24);
                break;
            default: break;
        }
        return PostMessageW(hwnd, WM_KEYDOWN, (WPARAM)vk, lp) ? 1 : 0;
    }
    activate_window(hwnd);
    INPUT in;
    ZeroMemory(&in, sizeof in);
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = (WORD)vk;
    in.ki.wScan = (WORD)scan;
    SendInput(1, &in, sizeof(INPUT));
    return 1;
}

int wni_key_up(void *hwnd_v, int vk) {
    HWND hwnd = (HWND)hwnd_v;
    int w, h;
    if (!wni_client_size(hwnd, &w, &h)) return 0;
    UINT scan = MapVirtualKeyW((UINT)vk, MAPVK_VK_TO_VSC);
    if (g_bg_mode) {
        LPARAM lp = 1 | ((LPARAM)(scan & 0xFF) << 16) | (1 << 30) | (1u << 31);
        return PostMessageW(hwnd, WM_KEYUP, (WPARAM)vk, lp) ? 1 : 0;
    }
    INPUT in;
    ZeroMemory(&in, sizeof in);
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = (WORD)vk;
    in.ki.wScan = (WORD)scan;
    in.ki.dwFlags = KEYEVENTF_KEYUP;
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
        if (g_bg_mode) {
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
