/*
 * neo-limbus-agent capture probe (first milestone)
 *
 * Runs inside the child session as the same user as the game. It captures:
 *   - the whole virtual desktop with GDI BitBlt;
 *   - the client area of a target window with screen BitBlt;
 *   - the same client area with PrintWindow(flags=0) and
 *     PrintWindow(flags=PW_RENDERFULLCONTENT=3).
 *
 * It writes BMPs plus probe.log (sizes, non-black pixel ratio, errors), so we
 * can compare which backend works for the game before wiring WGC into the
 * agent.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <wchar.h>

#define ARRAY_LENGTH(a) (sizeof(a) / sizeof((a)[0]))

static FILE *g_log = NULL;
static WCHAR g_out_dir[MAX_PATH] = L"C:\\Users\\Public\\NeoLimbus\\capture";

static void log_line(const char *fmt, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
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

static int utf8_to_wide(const char *s, WCHAR *out, size_t cap) {
    out[0] = 0;
    if (!s || !*s) return 0;
    return MultiByteToWideChar(CP_UTF8, 0, s, -1, out, (int)cap) > 0;
}

static void path_join(WCHAR *out, size_t cap, const WCHAR *dir, const WCHAR *name) {
    _snwprintf(out, cap, L"%s\\%s", dir, name);
    out[cap - 1] = 0;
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
            line[x * 3 + 0] = src[x * 4 + 0]; /* B */
            line[x * 3 + 1] = src[x * 4 + 1]; /* G */
            line[x * 3 + 2] = src[x * 4 + 2]; /* R */
        }
        fwrite(line, row, 1, f);
    }
    free(line);
    fclose(f);
    return 1;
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
    bi.bmiHeader.biHeight = -h; /* top-down */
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
    uint64_t lit = 0;
    uint64_t step = total > 4000000 ? total / 4000000 : 1;
    uint64_t sampled = 0;
    for (uint64_t i = 0; i < total; i += step) {
        const uint8_t *p = bgra + i * 4;
        if (p[0] > 16 || p[1] > 16 || p[2] > 16) lit++;
        sampled++;
    }
    if (!sampled) return 0;
    return (int)(lit * 100 / sampled);
}

static int save_dib(const WCHAR *name, const Dib *d, const char *label) {
    WCHAR path[MAX_PATH];
    path_join(path, MAX_PATH, g_out_dir, name);
    int ratio = nonblack_percent(d->bits, d->w, d->h);
    int ok = write_bmp24(path, d->bits, d->w, d->h);
    log_line("%s: %dx%d nonblack=%d%% bmp=%s ok=%d", label, d->w, d->h, ratio,
             name, ok);
    return ok;
}

static int capture_screen_region(const RECT *region, const WCHAR *name, const char *label) {
    int w = region->right - region->left;
    int h = region->bottom - region->top;
    if (w <= 0 || h <= 0) return 0;
    HDC screen = GetDC(NULL);
    if (!screen) return 0;
    Dib d;
    int ok = 0;
    if (dib_create(screen, w, h, &d)) {
        if (BitBlt(d.dc, 0, 0, w, h, screen, region->left, region->top,
                   SRCCOPY | CAPTUREBLT)) {
            ok = save_dib(name, &d, label);
        } else {
            log_line("%s: BitBlt failed: %lu", label, GetLastError());
        }
        dib_destroy(&d);
    }
    ReleaseDC(NULL, screen);
    return ok;
}

static int capture_printwindow(HWND hwnd, UINT flags, const WCHAR *name, const char *label) {
    RECT rc;
    if (!GetClientRect(hwnd, &rc)) return 0;
    int w = rc.right;
    int h = rc.bottom;
    if (w <= 0 || h <= 0) return 0;
    HDC screen = GetDC(NULL);
    if (!screen) return 0;
    Dib d;
    int ok = 0;
    if (dib_create(screen, w, h, &d)) {
        if (PrintWindow(hwnd, d.dc, flags)) {
            ok = save_dib(name, &d, label);
        } else {
            log_line("%s: PrintWindow(0x%x) failed: %lu", label, flags, GetLastError());
        }
        dib_destroy(&d);
    }
    ReleaseDC(NULL, screen);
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
    DWORD best_pid;
} FindCtx;

static BOOL list_cb(HWND hwnd, LPARAM lparam) {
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

static BOOL CALLBACK find_proc_cb(HWND hwnd, LPARAM lparam) {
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
        c->best_pid = pid;
        log_line("candidate %p %dx%d pid=%lu", (void *)hwnd, w, h, pid);
    }
    return TRUE;
}

static void describe_window(HWND hwnd) {
    if (!hwnd) {
        log_line("target: none");
        return;
    }
    RECT wr, cr;
    GetWindowRect(hwnd, &wr);
    GetClientRect(hwnd, &cr);
    POINT org = { 0, 0 };
    ClientToScreen(hwnd, &org);
    WCHAR title[256] = { 0 }, cls[128] = { 0 };
    GetWindowTextW(hwnd, title, ARRAY_LENGTH(title));
    GetClassNameW(hwnd, cls, ARRAY_LENGTH(cls));
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    log_line("target hwnd=%p pid=%lu title=%ls class=%ls window=%ld,%ld,%ld,%ld client=%ld,%ld %ldx%ld",
             (void *)hwnd, pid, title[0] ? title : L"(empty)", cls,
             (long)wr.left, (long)wr.top, (long)wr.right, (long)wr.bottom,
             (long)org.x, (long)org.y, (long)cr.right, (long)cr.bottom);
}

/* --------------------------------------------------------------- main */

int main(int argc, char **argv) {
    const char *process_arg = NULL;
    int desktop_only = 0;
    int list_only = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--process") && i + 1 < argc) {
            process_arg = argv[++i];
        } else if (!strcmp(argv[i], "--out") && i + 1 < argc) {
            utf8_to_wide(argv[++i], g_out_dir, MAX_PATH);
        } else if (!strcmp(argv[i], "--desktop")) {
            desktop_only = 1;
        } else if (!strcmp(argv[i], "--list")) {
            list_only = 1;
        } else {
            log_line("ignoring argument: %s", argv[i]);
        }
    }

    SetProcessDPIAware();
    SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED);

    ensure_dir(g_out_dir);
    WCHAR log_path[MAX_PATH];
    path_join(log_path, MAX_PATH, g_out_dir, L"probe.log");
    g_log = _wfopen(log_path, L"a");
    log_line("probe start: out=%ls desktop_only=%d list=%d process=%s", g_out_dir,
             desktop_only, list_only, process_arg ? process_arg : "(none)");

    if (list_only) {
        EnumWindows(list_cb, 0);
        log_line("probe done (list)");
        SetThreadExecutionState(ES_CONTINUOUS);
        if (g_log) fclose(g_log);
        return 0;
    }

    RECT virtual_rect;
    virtual_rect.left = GetSystemMetrics(SM_XVIRTUALSCREEN);
    virtual_rect.top = GetSystemMetrics(SM_YVIRTUALSCREEN);
    virtual_rect.right = virtual_rect.left + GetSystemMetrics(SM_CXVIRTUALSCREEN);
    virtual_rect.bottom = virtual_rect.top + GetSystemMetrics(SM_CYVIRTUALSCREEN);
    log_line("virtual screen %ld,%ld %ldx%ld", (long)virtual_rect.left,
             (long)virtual_rect.top, (long)(virtual_rect.right - virtual_rect.left),
             (long)(virtual_rect.bottom - virtual_rect.top));

    WCHAR process_w[MAX_PATH] = { 0 };
    HWND target = NULL;
    if (process_arg && utf8_to_wide(process_arg, process_w, MAX_PATH)) {
        FindCtx c;
        ZeroMemory(&c, sizeof c);
        c.exe = base_name(process_w);
        EnumWindows(find_proc_cb, (LPARAM)&c);
        target = c.best;
    } else if (!desktop_only) {
        target = GetForegroundWindow();
    }
    describe_window(target);

    /* Desktop first: proves that GDI sees the child session at all. */
    capture_screen_region(&virtual_rect, L"desktop.bmp", "desktop");

    if (target) {
        RECT wr, cr;
        GetWindowRect(target, &wr);
        GetClientRect(target, &cr);
        POINT org = { 0, 0 };
        ClientToScreen(target, &org);
        RECT client_screen = { org.x, org.y, org.x + cr.right, org.y + cr.bottom };
        log_line("client screen rect %ld,%ld %ldx%ld", (long)client_screen.left,
                 (long)client_screen.top, (long)cr.right, (long)cr.bottom);
        capture_screen_region(&client_screen, L"window_screen.bmp", "window_screen");
        capture_printwindow(target, 0, L"window_pw0.bmp", "window_printwindow_flags0");
        capture_printwindow(target, 3, L"window_pw3.bmp", "window_printwindow_flags3");
    }

    log_line("probe done");
    SetThreadExecutionState(ES_CONTINUOUS);
    if (g_log) fclose(g_log);
    return 0;
}
