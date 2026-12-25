#define WIN32_LEAN_AND_MEAN
#include "capture.h"

#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <wchar.h>
#include <objbase.h>
#include <wtsapi32.h>

#define ARRAY_LENGTH(a) (sizeof(a) / sizeof((a)[0]))

static FILE *g_log = NULL;
static CRITICAL_SECTION g_log_lock;
static int g_log_lock_ready = 0;
static WCHAR g_out_dir[MAX_PATH] = L"C:\\Users\\Public\\NeoLimbus\\capture";
static uint8_t *g_pixels = NULL;
static size_t g_pixels_cap = 0;
static uint64_t g_seq = 0;
static CRITICAL_SECTION g_cap_lock;
static INIT_ONCE g_cap_once = INIT_ONCE_STATIC_INIT;

static void log_line(const char *fmt, ...);

typedef int (*PFN_WGC_COPY)(void *hwnd, uint8_t *dst_bgra, size_t dst_cap,
                            int *w_out, int *h_out, uint64_t *seq_out, uint32_t wait_ms);
typedef void (*PFN_WGC_STOP)(void);
static HMODULE g_wgc_mod = NULL;
static PFN_WGC_COPY g_wgc_copy = NULL;
static PFN_WGC_STOP g_wgc_stop = NULL;
static int g_wgc_tried = 0;

static BOOL CALLBACK init_cap_lock_cb(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    (void)once; (void)param; (void)ctx;
    InitializeCriticalSection(&g_cap_lock);
    return TRUE;
}

static void lock_capture(void) {
    InitOnceExecuteOnce(&g_cap_once, init_cap_lock_cb, NULL, NULL);
    EnterCriticalSection(&g_cap_lock);
}

static void unlock_capture(void) {
    LeaveCriticalSection(&g_cap_lock);
}

static void enable_per_monitor_dpi(void) {
    typedef BOOL (WINAPI *set_ctx_fn)(HANDLE);
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        set_ctx_fn fn = (set_ctx_fn)(void *)GetProcAddress(user32, "SetProcessDpiAwarenessContext");
        if (fn && fn((HANDLE)(LONG_PTR)-4)) return; /* PER_MONITOR_AWARE_V2 */
    }
    SetProcessDPIAware();
}

static int ensure_wgc_loaded(void) {
    if (g_wgc_tried) return g_wgc_copy != NULL;
    g_wgc_tried = 1;
    WCHAR exe_path[MAX_PATH];
    DWORD len = GetModuleFileNameW(NULL, exe_path, MAX_PATH);
    if (len > 0 && len < MAX_PATH) {
        WCHAR *slash = wcsrchr(exe_path, L'\\');
        if (slash && (size_t)(slash + 1 - exe_path) + 12 < MAX_PATH) {
            wcscpy(slash + 1, L"nlc_wgc.dll");
            g_wgc_mod = LoadLibraryW(exe_path);
        }
    }
    if (!g_wgc_mod) g_wgc_mod = LoadLibraryW(L"nlc_wgc.dll");
    if (!g_wgc_mod) {
        log_line("wgc shim not loaded (nlc_wgc.dll missing; will use PrintWindow(3))");
        return 0;
    }
    g_wgc_copy = (PFN_WGC_COPY)(void *)GetProcAddress(g_wgc_mod, "nlc_wgc_copy_client_bgra");
    g_wgc_stop = (PFN_WGC_STOP)(void *)GetProcAddress(g_wgc_mod, "nlc_wgc_stop");
    if (!g_wgc_copy) {
        log_line("wgc shim missing nlc_wgc_copy_client_bgra");
        return 0;
    }
    log_line("wgc shim loaded");
    return 1;
}

void nlc_wgc_shutdown(void) {
    lock_capture();
    if (g_wgc_stop) g_wgc_stop();
    unlock_capture();
}

static void log_line(const char *fmt, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    if (g_log_lock_ready) EnterCriticalSection(&g_log_lock);
    OutputDebugStringA("[neo-limbus-agent] ");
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
    if (g_log_lock_ready) LeaveCriticalSection(&g_log_lock);
}

void nlc_logf(const char *fmt, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    log_line("%s", line);
}

void nlc_log_text(const char *msg) {
    log_line("%s", msg ? msg : "");
}

static int utf8_to_wide(const char *s, WCHAR *out, size_t cap) {
    out[0] = 0;
    if (!s || !*s) return 0;
    return MultiByteToWideChar(CP_UTF8, 0, s, -1, out, (int)cap) > 0;
}

static void ensure_dir(const WCHAR *path) {
    WCHAR tmp[MAX_PATH];
    wcsncpy(tmp, path, MAX_PATH - 1);
    tmp[MAX_PATH - 1] = 0;
    for (WCHAR *p = tmp + 3; *p; p++) {
        if (*p == L'\\' || *p == L'/') {
            WCHAR old = *p;
            *p = 0;
            CreateDirectoryW(tmp, NULL);
            *p = old;
        }
    }
    CreateDirectoryW(tmp, NULL);
}

int nlc_init(const char *out_dir_utf8) {
    enable_per_monitor_dpi();
    SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED);
    if (!g_log_lock_ready) {
        InitializeCriticalSection(&g_log_lock);
        g_log_lock_ready = 1;
    }
    if (out_dir_utf8 && *out_dir_utf8) {
        utf8_to_wide(out_dir_utf8, g_out_dir, MAX_PATH);
    }
    ensure_dir(g_out_dir);
    WCHAR log_path[MAX_PATH];
    _snwprintf(log_path, MAX_PATH, L"%s\\agent.log", g_out_dir);
    log_path[MAX_PATH - 1] = 0;
    if (!g_log) g_log = _wfopen(log_path, L"a");
    log_line("agent capture init out=%ls", g_out_dir);
    return 1;
}

void nlc_shutdown(void) {
    log_line("agent capture shutdown");
    nlc_wgc_shutdown();
    SetThreadExecutionState(ES_CONTINUOUS);
    if (g_log) {
        fclose(g_log);
        g_log = NULL;
    }
    lock_capture();
    free(g_pixels);
    g_pixels = NULL;
    g_pixels_cap = 0;
    unlock_capture();
    if (g_log_lock_ready) {
        DeleteCriticalSection(&g_log_lock);
        g_log_lock_ready = 0;
    }
}

void nlc_keep_display(int on) {
    SetThreadExecutionState(on ? (ES_CONTINUOUS | ES_DISPLAY_REQUIRED) : ES_CONTINUOUS);
}

/* ------------------------------------------------------------- BMP writer */

#pragma pack(push, 1)
typedef struct {
    uint16_t bfType;
    uint32_t bfSize;
    uint16_t bfReserved1;
    uint16_t bfReserved2;
    uint32_t bfOffBits;
} BmpFileHeader;
typedef struct {
    uint32_t biSize;
    int32_t biWidth;
    int32_t biHeight;
    uint16_t biPlanes;
    uint16_t biBitCount;
    uint32_t biCompression;
    uint32_t biSizeImage;
    int32_t biXPelsPerMeter;
    int32_t biYPelsPerMeter;
    uint32_t biClrUsed;
    uint32_t biClrImportant;
} BmpInfoHeader;
#pragma pack(pop)

static int write_bmp24(const WCHAR *path, const uint8_t *bgra, int w, int h) {
    if (w <= 0 || h <= 0 || !bgra) return 0;
    uint32_t row = (uint32_t)(((uint64_t)w * 3 + 3) / 4 * 4);
    uint32_t image = row * (uint32_t)h;
    BmpFileHeader fh;
    ZeroMemory(&fh, sizeof fh);
    fh.bfType = 0x4D42;
    fh.bfOffBits = sizeof(BmpFileHeader) + sizeof(BmpInfoHeader);
    fh.bfSize = fh.bfOffBits + image;
    BmpInfoHeader ih;
    ZeroMemory(&ih, sizeof ih);
    ih.biSize = sizeof ih;
    ih.biWidth = w;
    ih.biHeight = h;
    ih.biPlanes = 1;
    ih.biBitCount = 24;
    ih.biCompression = BI_RGB;
    ih.biSizeImage = image;

    FILE *f = _wfopen(path, L"wb");
    if (!f) return 0;
    fwrite(&fh, sizeof fh, 1, f);
    fwrite(&ih, sizeof ih, 1, f);
    uint8_t *line = (uint8_t *)malloc(row);
    if (!line) {
        fclose(f);
        return 0;
    }
    for (int y = h - 1; y >= 0; y--) {
        memset(line, 0, row);
        const uint8_t *src = bgra + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            line[x * 3 + 0] = src[x * 4 + 0];
            line[x * 3 + 1] = src[x * 4 + 1];
            line[x * 3 + 2] = src[x * 4 + 2];
        }
        fwrite(line, row, 1, f);
    }
    free(line);
    fclose(f);
    return 1;
}

int nlc_save_bmp(const char *path_utf8, const NlcFrame *frame) {
    WCHAR path[MAX_PATH];
    if (!frame || !frame->pixels) return 0;
    if (!utf8_to_wide(path_utf8, path, MAX_PATH)) return 0;
    return write_bmp24(path, frame->pixels, frame->width, frame->height);
}

/* ------------------------------------------------------------- captures */

typedef struct {
    HBITMAP bitmap;
    HDC dc;
    uint8_t *bits;
    int w;
    int h;
} Dib;

static int dib_create(HDC screen, int w, int h, Dib *out) {
    ZeroMemory(out, sizeof *out);
    if (w <= 0 || h <= 0) return 0;
    BITMAPINFO bi;
    ZeroMemory(&bi, sizeof bi);
    bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bi.bmiHeader.biWidth = w;
    bi.bmiHeader.biHeight = -h;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;
    void *bits = NULL;
    HBITMAP bmp = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, NULL, 0);
    if (!bmp) return 0;
    HDC dc = CreateCompatibleDC(screen);
    if (!dc) {
        DeleteObject(bmp);
        return 0;
    }
    SelectObject(dc, bmp);
    out->bitmap = bmp;
    out->dc = dc;
    out->bits = (uint8_t *)bits;
    out->w = w;
    out->h = h;
    return 1;
}

static void dib_destroy(Dib *d) {
    if (d->dc) DeleteDC(d->dc);
    if (d->bitmap) DeleteObject(d->bitmap);
    ZeroMemory(d, sizeof *d);
}

static int nonblack_percent(const uint8_t *bgra, int w, int h) {
    uint64_t total = (uint64_t)w * h;
    uint64_t lit = 0, sampled = 0;
    uint64_t step = total > 4000000 ? total / 4000000 : 1;
    for (uint64_t i = 0; i < total; i += step) {
        const uint8_t *p = bgra + i * 4;
        if (p[0] > 16 || p[1] > 16 || p[2] > 16) lit++;
        sampled++;
    }
    return sampled ? (int)(lit * 100 / sampled) : 0;
}

static uint8_t *ensure_pixels(size_t size) {
    if (g_pixels_cap >= size && g_pixels) return g_pixels;
    uint8_t *p = (uint8_t *)realloc(g_pixels, size);
    if (!p) return NULL;
    g_pixels = p;
    g_pixels_cap = size;
    return p;
}

static Dib g_reuse_dib = { 0 };
static int g_reuse_dib_w = 0;
static int g_reuse_dib_h = 0;

static int ensure_reuse_dib(HDC screen, int w, int h) {
    if (g_reuse_dib.dc && g_reuse_dib.bits && g_reuse_dib_w == w && g_reuse_dib_h == h) {
        return 1;
    }
    dib_destroy(&g_reuse_dib);
    if (!dib_create(screen, w, h, &g_reuse_dib)) {
        g_reuse_dib_w = 0;
        g_reuse_dib_h = 0;
        return 0;
    }
    g_reuse_dib_w = w;
    g_reuse_dib_h = h;
    return 1;
}

static int printwindow_client_into(HWND hwnd, uint8_t *dst, int w, int h) {
    if (!hwnd || !dst || w <= 0 || h <= 0) return 0;
    HDC screen = GetDC(NULL);
    if (!screen) return 0;
    int ok = 0;
    if (ensure_reuse_dib(screen, w, h)) {
        /* PW_CLIENTONLY | PW_RENDERFULLCONTENT (3). Never fall back to flag 0,
         * which includes the title bar/borders and shifts coordinates. */
        if (PrintWindow(hwnd, g_reuse_dib.dc, 3)) {
            GdiFlush();
            memcpy(dst, g_reuse_dib.bits, (size_t)w * (size_t)h * 4);
            ok = 1;
        }
    }
    ReleaseDC(NULL, screen);
    return ok;
}

static int bitblt_region_into(const RECT *region, uint8_t *dst, int w, int h) {
    if (!region || !dst || w <= 0 || h <= 0) return 0;
    HDC screen = GetDC(NULL);
    if (!screen) return 0;
    int ok = 0;
    if (ensure_reuse_dib(screen, w, h)) {
        if (BitBlt(g_reuse_dib.dc, 0, 0, w, h, screen, region->left, region->top, SRCCOPY)) {
            GdiFlush();
            memcpy(dst, g_reuse_dib.bits, (size_t)w * (size_t)h * 4);
            ok = 1;
        } else {
            log_line("BitBlt %ld,%ld %dx%d failed: %lu", (long)region->left,
                     (long)region->top, w, h, GetLastError());
        }
    }
    ReleaseDC(NULL, screen);
    return ok;
}

static int nlc_capture_window_client_locked(HWND hwnd, uint8_t *dst_bgra, size_t dst_cap,
                                            int *w_out, int *h_out, int *backend_out) {
    if (!hwnd || !IsWindow(hwnd) || !dst_bgra || !w_out || !h_out) return 0;
    if (IsIconic(hwnd)) {
        ShowWindow(hwnd, SW_RESTORE);
        Sleep(400);
    }
    RECT cr;
    if (!GetClientRect(hwnd, &cr)) return 0;
    int w = cr.right - cr.left;
    int h = cr.bottom - cr.top;
    if (w <= 0 || h <= 0) return 0;
    size_t needed = (size_t)w * (size_t)h * 4;
    if (dst_cap < needed) return 0;

    /* 1. WGC (preferred): low overhead, immune to occlusion, exact DWM client crop. */
    if (ensure_wgc_loaded()) {
        int ww = 0, wh = 0;
        uint64_t wseq = 0;
        if (g_wgc_copy(hwnd, dst_bgra, dst_cap, &ww, &wh, &wseq, 450) && ww == w && wh == h) {
            *w_out = ww;
            *h_out = wh;
            if (backend_out) *backend_out = NLC_BACKEND_WGC;
            return 1;
        }
    }

    /* 2. PrintWindow(3) fallback (AALC-style brief retry): client-only, occlusion-safe. */
    for (int attempt = 0; attempt < 2; attempt++) {
        if (printwindow_client_into(hwnd, dst_bgra, w, h)) {
            *w_out = w;
            *h_out = h;
            if (backend_out) *backend_out = NLC_BACKEND_PRINTWINDOW;
            return 1;
        }
        Sleep(40);
    }

    /* 3. Foreground BitBlt last resort: only when unobstructed in foreground so we
     * never capture an overlapping dialog instead of the game. */
    if (GetForegroundWindow() == hwnd) {
        POINT org = { 0, 0 };
        if (ClientToScreen(hwnd, &org)) {
            RECT region = { org.x, org.y, org.x + w, org.y + h };
            if (bitblt_region_into(&region, dst_bgra, w, h)) {
                *w_out = w;
                *h_out = h;
                if (backend_out) *backend_out = NLC_BACKEND_SCREEN;
                return 1;
            }
        }
    }
    return 0;
}

int nlc_capture_window_client_bgra(void *hwnd_v, uint8_t *dst_bgra, size_t dst_cap,
                                   int *w_out, int *h_out, int *backend_out) {
    lock_capture();
    int ok = nlc_capture_window_client_locked((HWND)hwnd_v, dst_bgra, dst_cap, w_out, h_out, backend_out);
    unlock_capture();
    return ok;
}

int nlc_capture_screen(NlcFrame *out) {
    if (!out) return 0;
    lock_capture();
    RECT vr;
    vr.left = GetSystemMetrics(SM_XVIRTUALSCREEN);
    vr.top = GetSystemMetrics(SM_YVIRTUALSCREEN);
    vr.right = vr.left + GetSystemMetrics(SM_CXVIRTUALSCREEN);
    vr.bottom = vr.top + GetSystemMetrics(SM_CYVIRTUALSCREEN);
    int w = vr.right - vr.left;
    int h = vr.bottom - vr.top;
    int ok = 0;
    if (w > 0 && h > 0 && ensure_pixels((size_t)w * (size_t)h * 4)) {
        if (bitblt_region_into(&vr, g_pixels, w, h)) {
            out->pixels = g_pixels;
            out->width = w;
            out->height = h;
            out->stride = w * 4;
            out->seq = ++g_seq;
            out->timestamp_ms = (int64_t)GetTickCount64();
            out->backend = NLC_BACKEND_SCREEN;
            ok = 1;
            log_line("capture screen seq=%llu %dx%d nonblack=%d%%",
                     (unsigned long long)out->seq, w, h, nonblack_percent(out->pixels, w, h));
        }
    }
    unlock_capture();
    return ok;
}

int nlc_capture_window(void *hwnd_v, NlcFrame *out) {
    HWND hwnd = (HWND)hwnd_v;
    if (!out || !hwnd) return 0;
    lock_capture();
    if (IsIconic(hwnd)) {
        ShowWindow(hwnd, SW_RESTORE);
        Sleep(400);
    }
    RECT cr;
    int ok = 0;
    if (GetClientRect(hwnd, &cr)) {
        int w = cr.right - cr.left;
        int h = cr.bottom - cr.top;
        size_t need = (size_t)w * (size_t)h * 4;
        if (w > 0 && h > 0 && ensure_pixels(need)) {
            int cw = 0, ch = 0, backend = 0;
            if (nlc_capture_window_client_locked(hwnd, g_pixels, g_pixels_cap, &cw, &ch, &backend)) {
                out->pixels = g_pixels;
                out->width = cw;
                out->height = ch;
                out->stride = cw * 4;
                out->seq = ++g_seq;
                out->timestamp_ms = (int64_t)GetTickCount64();
                out->backend = backend;
                ok = 1;
                log_line("capture window seq=%llu %dx%d backend=%d nonblack=%d%%",
                         (unsigned long long)out->seq, cw, ch, backend,
                         nonblack_percent(out->pixels, cw, ch));
            }
        }
    }
    unlock_capture();
    return ok;
}

/* ------------------------------------------------------------- windows */

static const WCHAR *base_name(const WCHAR *path) {
    const WCHAR *base = path;
    for (const WCHAR *p = path; *p; p++) {
        if (*p == L'\\' || *p == L'/') base = p + 1;
    }
    return base;
}

typedef struct {
    const WCHAR *exe;
    HWND best;
    uint64_t best_area;
} FindCtx;

static BOOL CALLBACK find_cb(HWND hwnd, LPARAM lparam) {
    FindCtx *c = (FindCtx *)lparam;
    if (!IsWindowVisible(hwnd)) return TRUE;
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (ex & WS_EX_TOOLWINDOW) return TRUE;
    RECT r;
    if (!GetWindowRect(hwnd, &r)) return TRUE;
    int w = r.right - r.left;
    int h = r.bottom - r.top;
    if (w <= 0 || h <= 0) return TRUE;
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    if (!pid) return TRUE;
    HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!proc) return TRUE;
    WCHAR image[MAX_PATH];
    DWORD len = MAX_PATH;
    BOOL have = QueryFullProcessImageNameW(proc, 0, image, &len);
    CloseHandle(proc);
    if (!have) return TRUE;
    if (_wcsicmp(base_name(image), c->exe) != 0) return TRUE;
    uint64_t area = (uint64_t)w * (uint64_t)h;
    if (area > c->best_area) {
        c->best_area = area;
        c->best = hwnd;
    }
    return TRUE;
}

int nlc_find_process_window(const char *exe_utf8, void **hwnd_out) {
    if (!exe_utf8 || !hwnd_out) return 0;
    WCHAR exe[MAX_PATH];
    if (!utf8_to_wide(exe_utf8, exe, MAX_PATH)) return 0;
    FindCtx c;
    ZeroMemory(&c, sizeof c);
    c.exe = base_name(exe);
    EnumWindows(find_cb, (LPARAM)&c);
    *hwnd_out = c.best;
    return c.best != NULL;
}

static BOOL CALLBACK list_cb(HWND hwnd, LPARAM lparam) {
    (void)lparam;
    if (!IsWindowVisible(hwnd)) return TRUE;
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (ex & WS_EX_TOOLWINDOW) return TRUE;
    RECT r;
    if (!GetWindowRect(hwnd, &r)) return TRUE;
    int w = r.right - r.left;
    int h = r.bottom - r.top;
    if (w <= 0 || h <= 0) return TRUE;
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    WCHAR image[MAX_PATH] = L"?";
    HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (proc) {
        DWORD len = MAX_PATH;
        if (!QueryFullProcessImageNameW(proc, 0, image, &len)) image[0] = 0;
        CloseHandle(proc);
    }
    WCHAR title[256] = { 0 }, cls[128] = { 0 };
    GetWindowTextW(hwnd, title, ARRAY_LENGTH(title));
    GetClassNameW(hwnd, cls, ARRAY_LENGTH(cls));
    log_line("list hwnd=%p pid=%lu exe=%ls class=%ls rect=%ld,%ld,%ld,%ld title=%ls",
             (void *)hwnd, pid, image, cls, (long)r.left, (long)r.top,
             (long)r.right, (long)r.bottom, title[0] ? title : L"(empty)");
    return TRUE;
}

int nlc_list_windows(void) {
    EnumWindows(list_cb, 0);
    return 1;
}

/* ------------------------------------------------------------- service */

int nlc_write_text_file(const char *path_utf8, const char *text_utf8) {
    WCHAR path[MAX_PATH];
    if (!utf8_to_wide(path_utf8, path, MAX_PATH)) return 0;
    FILE *f = _wfopen(path, L"w");
    if (!f) {
        log_line("write %ls failed: %lu", path, GetLastError());
        return 0;
    }
    if (text_utf8 && *text_utf8) fwrite(text_utf8, 1, strlen(text_utf8), f);
    fclose(f);
    return 1;
}

int nlc_session_info(char *user_utf8, int cap, uint32_t *session_out) {
    DWORD sid = 0;
    if (!ProcessIdToSessionId(GetCurrentProcessId(), &sid)) sid = 0;
    if (session_out) *session_out = (uint32_t)sid;
    if (user_utf8 && cap > 0) {
        user_utf8[0] = 0;
        LPWSTR buf = NULL;
        DWORD bytes = 0;
        if (WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, sid, WTSUserName,
                                        &buf, &bytes) && buf) {
            WideCharToMultiByte(CP_UTF8, 0, buf, -1, user_utf8, cap, NULL, NULL);
            WTSFreeMemory(buf);
        }
        user_utf8[cap - 1] = 0;
    }
    return 1;
}

int nlc_make_token(char *out, int cap) {
    if (!out || cap < 33) return 0;
    GUID guid;
    if (CoCreateGuid(&guid) != S_OK) return 0;
    unsigned char raw[16];
    memcpy(raw, &guid, sizeof raw);
    for (int i = 0; i < 16; i++) {
        snprintf(out + i * 2, 3, "%02x", raw[i]);
    }
    out[32] = 0;
    return 1;
}

static int enable_shutdown_privilege(void) {
    HANDLE token = NULL;
    if (!OpenProcessToken(GetCurrentProcess(),
                          TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token)) {
        return 0;
    }
    LUID luid;
    if (!LookupPrivilegeValueW(NULL, SE_SHUTDOWN_NAME, &luid)) {
        CloseHandle(token);
        return 0;
    }
    TOKEN_PRIVILEGES tp;
    ZeroMemory(&tp, sizeof tp);
    tp.PrivilegeCount = 1;
    tp.Privileges[0].Luid = luid;
    tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    BOOL ok = AdjustTokenPrivileges(token, FALSE, &tp, sizeof tp, NULL, NULL);
    DWORD err = GetLastError();
    CloseHandle(token);
    return ok && err == ERROR_SUCCESS;
}

int nlc_logoff_current_session(void) {
    if (ExitWindowsEx(EWX_LOGOFF, 0)) {
        log_line("logoff requested for the current session");
        return 1;
    }
    DWORD first = GetLastError();
    log_line("logoff: ExitWindowsEx failed: %lu; enabling SeShutdownPrivilege", first);
    if (enable_shutdown_privilege()) {
        if (ExitWindowsEx(EWX_LOGOFF, 0)) {
            log_line("logoff requested for the current session (privileged token)");
            return 1;
        }
        log_line("logoff: retry failed: %lu", GetLastError());
    } else {
        log_line("logoff: SeShutdownPrivilege is not available");
    }
    return 0;
}

void nlc_sleep_ms(uint32_t ms) {
    Sleep(ms);
}

uint32_t nlc_pid(void) {
    return (uint32_t)GetCurrentProcessId();
}

uint64_t nlc_ticks_ms(void) {
    return (uint64_t)GetTickCount64();
}
