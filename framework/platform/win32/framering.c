#define WIN32_LEAN_AND_MEAN
#include "framering.h"
#include "capture.h"

#include <windows.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

/* Shared layout (all offsets from the mapping start):
 *
 *   0  u32 magic ('NLRG')
 *   4  u32 version
 *   8  u32 width
 *  12  u32 height
 *  16  u32 stride (width * 4)
 *  20  u32 slot_count (3)
 *  24  i32 latest (index of the most recently published slot, -1 empty)
 *  28  i32 slot_seq[3] (odd while that slot is being written)
 *  40  i64 seq
 *  48  i64 timestamp_ms (GetTickCount64 of the capture)
 *  56  i32 state (0 empty, 1 ok, 2 capture failed)
 *  60  i32 backend (NlcBackend)
 *  64  i32 full_width
 *  68  i32 full_height
 *  72  char error[64]
 * 136  padding to 4096
 * 4096  slot 0 BGRA (width * height * 4)
 * ...   slot 1, slot 2
 *
 * Readers use the per-slot seqlock: read slot_seq, copy, read again; retry
 * when it changed or was odd. The writer never blocks on a reader. */
typedef struct NlcRingHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint32_t slot_count;
    volatile LONG latest;
    volatile LONG slot_seq[NLC_RING_SLOTS];
    volatile LONGLONG seq;
    volatile LONGLONG timestamp_ms;
    volatile LONG state;
    volatile LONG backend;
    volatile LONG full_width;
    volatile LONG full_height;
    char error[64];
    uint8_t pad[NLC_RING_HEADER_SIZE - 136];
} NlcRingHeader;

_Static_assert(sizeof(NlcRingHeader) == NLC_RING_HEADER_SIZE, "ring header layout");

static HANDLE g_file = NULL;
static HANDLE g_map = NULL;
static NlcRingHeader *g_hdr = NULL;
static uint8_t *g_slots = NULL;
static int g_width = 0;
static int g_height = 0;
static int g_write_slot = 0;
static uint64_t g_seq = 0;

static int utf8_to_wide(const char *s, WCHAR *out, int cap) {
    out[0] = 0;
    if (!s || !*s) return 0;
    return MultiByteToWideChar(CP_UTF8, 0, s, -1, out, cap) > 0;
}

static HANDLE open_ring_file(const WCHAR *path, uint64_t total) {
    HANDLE file = CreateFileW(path, GENERIC_READ | GENERIC_WRITE,
                              FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE && GetLastError() == ERROR_SHARING_VIOLATION) {
        file = CreateFileW(path, GENERIC_READ | GENERIC_WRITE,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    }
    if (file == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;

    LARGE_INTEGER size;
    size.QuadPart = (LONGLONG)total;
    if (!SetFilePointerEx(file, size, NULL, FILE_BEGIN) || !SetEndOfFile(file)) {
        CloseHandle(file);
        return INVALID_HANDLE_VALUE;
    }
    return file;
}

int nlc_framering_create(const char *path_utf8, int width, int height) {
    if (width <= 0) width = NLC_PREVIEW_WIDTH;
    if (height <= 0) height = NLC_PREVIEW_HEIGHT;
    g_width = width;
    g_height = height;

    WCHAR path[MAX_PATH];
    if (!utf8_to_wide(path_utf8, path, MAX_PATH)) return 0;

    uint64_t total = (uint64_t)NLC_RING_HEADER_SIZE +
                     (uint64_t)NLC_RING_SLOTS * (uint64_t)width * (uint64_t)height * 4;
    HANDLE file = open_ring_file(path, total);
    if (file == INVALID_HANDLE_VALUE) {
        nlc_logf("ring: create %ls failed: %lu", path, GetLastError());
        return 0;
    }
    HANDLE map = CreateFileMappingW(file, NULL, PAGE_READWRITE, 0, 0, NULL);
    if (!map) {
        nlc_logf("ring: CreateFileMapping failed: %lu", GetLastError());
        CloseHandle(file);
        return 0;
    }
    void *view = MapViewOfFile(map, FILE_MAP_ALL_ACCESS, 0, 0, 0);
    if (!view) {
        nlc_logf("ring: MapViewOfFile failed: %lu", GetLastError());
        CloseHandle(map);
        CloseHandle(file);
        return 0;
    }
    g_file = file;
    g_map = map;
    g_hdr = (NlcRingHeader *)view;
    g_slots = (uint8_t *)view + NLC_RING_HEADER_SIZE;

    ZeroMemory(g_hdr, sizeof(NlcRingHeader));
    g_hdr->magic = NLC_RING_MAGIC;
    g_hdr->version = NLC_RING_VERSION;
    g_hdr->width = (uint32_t)width;
    g_hdr->height = (uint32_t)height;
    g_hdr->stride = (uint32_t)width * 4;
    g_hdr->slot_count = NLC_RING_SLOTS;
    g_hdr->latest = -1;
    for (int i = 0; i < (int)NLC_RING_SLOTS; i++) g_hdr->slot_seq[i] = 0;
    g_hdr->state = 0;
    g_hdr->error[0] = 0;
    g_write_slot = 0;
    g_seq = 0;
    nlc_logf("ring: file-backed preview %dx%d %ls total=%llu",
             width, height, path, (unsigned long long)total);
    return 1;
}

static int g_tab_sw = 0, g_tab_sh = 0, g_tab_dw = 0, g_tab_dh = 0;
static int g_sx0[2048], g_sx1[2048], g_sy0[2048], g_sy1[2048];

static void ensure_scale_tables(int sw, int sh, int dw, int dh) {
    if (g_tab_sw == sw && g_tab_sh == sh && g_tab_dw == dw && g_tab_dh == dh) return;
    g_tab_sw = sw; g_tab_sh = sh; g_tab_dw = dw; g_tab_dh = dh;
    for (int x = 0; x < dw; x++) {
        int s0 = (int)(((int64_t)x * sw) / dw);
        int s1 = (int)(((int64_t)(x + 1) * sw) / dw);
        if (s1 <= s0) s1 = s0 + 1;
        if (s1 > sw) s1 = sw;
        g_sx0[x] = s0;
        g_sx1[x] = s1;
    }
    for (int y = 0; y < dh; y++) {
        int s0 = (int)(((int64_t)y * sh) / dh);
        int s1 = (int)(((int64_t)(y + 1) * sh) / dh);
        if (s1 <= s0) s1 = s0 + 1;
        if (s1 > sh) s1 = sh;
        g_sy0[y] = s0;
        g_sy1[y] = s1;
    }
}

static void downscale(const uint8_t *src, int sw, int sh, int sstride,
                      uint8_t *dst, int dw, int dh) {
    /* Fast path for exact 4x downscale (e.g. 1920x1080 -> 480x270):
     * branchless 4x4 box average with shift (>> 4), no divisions or int64 math. */
    if (sw == dw * 4 && sh == dh * 4) {
        for (int y = 0; y < dh; y++) {
            const uint8_t *r0 = src + (size_t)(y * 4 + 0) * (size_t)sstride;
            const uint8_t *r1 = r0 + sstride;
            const uint8_t *r2 = r1 + sstride;
            const uint8_t *r3 = r2 + sstride;
            uint8_t *q = dst + (size_t)y * (size_t)dw * 4;
            for (int x = 0; x < dw; x++) {
                const uint8_t *rows[4] = { r0 + x * 16, r1 + x * 16, r2 + x * 16, r3 + x * 16 };
                uint32_t b = 0, g = 0, r = 0;
                for (int ry = 0; ry < 4; ry++) {
                    const uint8_t *p = rows[ry];
                    b += p[0] + p[4] + p[8]  + p[12];
                    g += p[1] + p[5] + p[9]  + p[13];
                    r += p[2] + p[6] + p[10] + p[14];
                }
                q[0] = (uint8_t)(b >> 4);
                q[1] = (uint8_t)(g >> 4);
                q[2] = (uint8_t)(r >> 4);
                q[3] = 255;
                q += 4;
            }
        }
        return;
    }

    if (dw <= 2048 && dh <= 2048) {
        ensure_scale_tables(sw, sh, dw, dh);
        for (int y = 0; y < dh; y++) {
            int sy0 = g_sy0[y], sy1 = g_sy1[y];
            int hcnt = sy1 - sy0;
            uint8_t *q = dst + (size_t)y * (size_t)dw * 4;
            for (int x = 0; x < dw; x++) {
                int sx0 = g_sx0[x], sx1 = g_sx1[x];
                uint32_t count = (uint32_t)(hcnt * (sx1 - sx0));
                uint32_t b = 0, g = 0, r = 0;
                for (int sy = sy0; sy < sy1; sy++) {
                    const uint8_t *row = src + (size_t)sy * (size_t)sstride;
                    for (int sx = sx0; sx < sx1; sx++) {
                        const uint8_t *p = row + (size_t)sx * 4;
                        b += p[0];
                        g += p[1];
                        r += p[2];
                    }
                }
                q[0] = (uint8_t)(b / count);
                q[1] = (uint8_t)(g / count);
                q[2] = (uint8_t)(r / count);
                q[3] = 255;
                q += 4;
            }
        }
        return;
    }

    /* Fallback for oversized preview dimensions (> 2048). */
    for (int y = 0; y < dh; y++) {
        int sy = (int)(((int64_t)y * sh) / dh);
        const uint8_t *row = src + (size_t)sy * (size_t)sstride;
        uint8_t *q = dst + (size_t)y * (size_t)dw * 4;
        for (int x = 0; x < dw; x++) {
            int sx = (int)(((int64_t)x * sw) / dw);
            const uint8_t *p = row + (size_t)sx * 4;
            q[0] = p[0];
            q[1] = p[1];
            q[2] = p[2];
            q[3] = 255;
            q += 4;
        }
    }
}

int nlc_framering_write(const NlcFrame *frame) {
    if (!g_hdr || !frame || !frame->pixels || frame->width <= 0 || frame->height <= 0) {
        return 0;
    }
    int slot = g_write_slot;
    g_write_slot = (slot + 1) % (int)NLC_RING_SLOTS;
    uint8_t *dst = g_slots + (size_t)slot * (size_t)g_width * (size_t)g_height * 4;

    InterlockedIncrement(&g_hdr->slot_seq[slot]);
    downscale(frame->pixels, frame->width, frame->height, frame->stride,
              dst, g_width, g_height);
    g_hdr->seq = (LONGLONG)++g_seq;
    g_hdr->timestamp_ms = (LONGLONG)frame->timestamp_ms;
    g_hdr->state = 1;
    g_hdr->backend = frame->backend;
    g_hdr->full_width = frame->width;
    g_hdr->full_height = frame->height;
    g_hdr->error[0] = 0;
    InterlockedIncrement(&g_hdr->slot_seq[slot]);
    MemoryBarrier();
    InterlockedExchange(&g_hdr->latest, slot);
    return 1;
}

void nlc_framering_error(const char *message) {
    if (!g_hdr) return;
    g_hdr->seq = (LONGLONG)++g_seq;
    g_hdr->timestamp_ms = (LONGLONG)GetTickCount64();
    g_hdr->state = 2;
    if (message) {
        strncpy(g_hdr->error, message, sizeof g_hdr->error - 1);
        g_hdr->error[sizeof g_hdr->error - 1] = 0;
    }
}

uint64_t nlc_framering_seq(void) {
    return g_hdr ? (uint64_t)g_hdr->seq : 0;
}

int nlc_framering_state(void) {
    return g_hdr ? (int)g_hdr->state : 0;
}

void nlc_framering_close(void) {
    if (g_hdr) {
        UnmapViewOfFile(g_hdr);
        g_hdr = NULL;
        g_slots = NULL;
    }
    if (g_map) {
        CloseHandle(g_map);
        g_map = NULL;
    }
    if (g_file) {
        CloseHandle(g_file);
        g_file = NULL;
    }
}
