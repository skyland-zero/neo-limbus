#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    WNI_BACKEND_SEND_INPUT = 0,
    WNI_BACKEND_POST_MESSAGE = 1,
};

/* Locates the largest visible non-tool window of process `exe_utf8`. If no
 * matching process window is found and optional class/title hints are given,
 * falls back to a visible window matching class_hint_utf8 (exact) and/or
 * title_hint_utf8 (substring). Returns 1 and *hwnd_out on success. */
int wni_find_window(const char *exe_utf8, const char *class_hint_utf8,
                    const char *title_hint_utf8, void **hwnd_out);

/* Convenience wrapper for wni_find_window(exe_utf8, NULL, NULL, hwnd_out). */
int wni_find_game_window(const char *exe_utf8, void **hwnd_out);

/* Returns 1 if hwnd is still a valid Win32 window handle. */
int wni_is_window(void *hwnd);

/* Gets client area size of hwnd in pixels. Returns 1 on success. */
int wni_client_size(void *hwnd, int *w_out, int *h_out);

/* Restores a minimized window (needed for capture/input). Returns 1. */
int wni_ensure_not_minimized(void *hwnd);

/* Captures the client area into dst_rgba (tightly packed top-down RGBA).
 * _ex returns 1 on new frame, 2 if WGC frame seq matches known_seq (!= 0)
 * without copying or swizzling, and 0 on failure. */
int wni_capture_client_rgba_ex(void *hwnd, uint8_t *dst_rgba, size_t dst_cap,
                               uint64_t known_seq, int *w_out, int *h_out,
                               uint64_t *seq_out);
int wni_capture_client_rgba(void *hwnd, uint8_t *dst_rgba, int *w_out, int *h_out);

/* Independent input backend selection (WNI_BACKEND_SEND_INPUT or
 * WNI_BACKEND_POST_MESSAGE). Defaults to SendInput for both so callers opt
 * into PostMessage per-game as needed. */
int wni_set_mouse_backend(int backend);
int wni_get_mouse_backend(void);
int wni_set_key_backend(int backend);
int wni_get_key_backend(void);

/* Legacy compatibility flag; does not override explicit mouse/key backends. */
int wni_set_input_mode(int bg_mode);
int wni_get_input_mode(void);

int wni_tap(void *hwnd, int x, int y, int times);
int wni_down(void *hwnd, int x, int y);
int wni_move(void *hwnd, int x, int y);
int wni_up(void *hwnd, int x, int y);
int wni_drag(void *hwnd, int x0, int y0, int x1, int y1, int duration_ms, int hold_ms);
int wni_scroll(void *hwnd, int x, int y, int delta);

/* Virtual-key press/release by VK code. Ensures US English layout for ASCII
 * letters so CJK IMEs cannot swallow keys such as 'p'. */
int wni_key_press(void *hwnd, int vk, int hold_ms);
int wni_key_down(void *hwnd, int vk);
int wni_key_up(void *hwnd, int vk);
void wni_ensure_us_layout(void);
int wni_text(void *hwnd, const char *utf8);

/* Launches a URL or executable path. */
int wni_launch(const char *path_or_url_utf8);
int wni_kill_process(const char *exe_name_utf8);

/* Performs a loopback HTTP/1.0 request to 127.0.0.1:port. Returns response body
 * length (>=0) and writes body bytes to out_body (up to out_cap). */
int wni_http_local(int port, const char *method, const char *path, const char *body_utf8, char *out_body, int out_cap);

#ifdef __cplusplus
}
#endif
