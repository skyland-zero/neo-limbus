#pragma once
#include <windows.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    NLC_BACKEND_SCREEN = 1,
    NLC_BACKEND_PRINTWINDOW = 2,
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
int nlc_list_windows(void);

int nlc_capture_screen(NlcFrame *out);
int nlc_capture_window(void *hwnd, NlcFrame *out);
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
