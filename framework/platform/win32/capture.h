#pragma once
#include <windows.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    NLC_BACKEND_SCREEN = 1,
    NLC_BACKEND_PRINTWINDOW = 2,
    NLC_BACKEND_WGC = 3,
};

/* BGRA8, top-down, stride = width * 4. pixels points into the capture buffer
 * owned by capture.c and stays valid until the next capture. */
typedef struct NlcFrame {
    uint8_t *pixels;
    int width;
    int height;
    int stride;
    uint64_t seq;
    int64_t timestamp_ms;
    int backend;
} NlcFrame;

int nlc_init(const char *out_dir_utf8);
void nlc_shutdown(void);
void nlc_keep_display(int on);

/* Finds the largest visible top-level window of `exe_utf8` (e.g.
 * "notepad.exe"), excluding tool windows. Returns 1 and *hwnd_out. */
int nlc_find_process_window(const char *exe_utf8, void **hwnd_out);
/* Returns 1 when any process with the image base name `exe_utf8` exists,
 * regardless of whether it currently owns a visible window (AALC semantics). */
int nlc_process_running(const char *exe_utf8);
int nlc_list_windows(void);

int nlc_capture_screen(NlcFrame *out);
int nlc_capture_window(void *hwnd, NlcFrame *out);
/* Same as nlc_capture_window, but returns 2 without copying or re-logging when
 * WGC frame sequence matches known_seq (!= 0). */
int nlc_capture_window_ex(void *hwnd, uint64_t known_seq, NlcFrame *out, uint64_t *seq_out);
/* Thread-safe client-area capture (WGC -> PrintWindow(3) with retries ->
 * foreground BitBlt). Writes tightly packed top-down BGRA8 into dst_bgra.
 * _ex returns 1 on new frame, 2 when unchanged since known_seq, 0 on failure. */
int nlc_capture_window_client_bgra_ex(void *hwnd, uint8_t *dst_bgra, size_t dst_cap,
                                      uint64_t known_seq, int *w_out, int *h_out,
                                      int *backend_out, uint64_t *seq_out);
int nlc_capture_window_client_bgra(void *hwnd, uint8_t *dst_bgra, size_t dst_cap,
                                   int *w_out, int *h_out, int *backend_out);
void nlc_wgc_shutdown(void);
void nlc_capture_trim_idle(void);
void nlc_trim_working_set(void);
int nlc_save_bmp(const char *path_utf8, const NlcFrame *frame);

void nlc_logf(const char *fmt, ...);
void nlc_log_text(const char *msg);

/* Agent service helpers (Win32 only, no capture state). */
int nlc_write_text_file(const char *path_utf8, const char *text_utf8);
int nlc_session_info(char *user_utf8, int cap, uint32_t *session_out);
int nlc_make_token(char *out, int cap);
int nlc_logoff_current_session(void);
void nlc_sleep_ms(uint32_t ms);
uint32_t nlc_pid(void);
uint64_t nlc_ticks_ms(void);

#ifdef __cplusplus
}
#endif
