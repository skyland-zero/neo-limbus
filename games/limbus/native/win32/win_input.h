#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Locates the target game window: prefers class UnityWndClass titled
 * "LimbusCompany" when exe_utf8 is default, otherwise largest visible window
 * of the process exe_utf8. Returns 1 and *hwnd_out on success. */
int wni_find_game_window(const char *exe_utf8, void **hwnd_out);

/* Gets client area size of hwnd in pixels. Returns 1 on success. */
int wni_client_size(void *hwnd, int *w_out, int *h_out);

/* Restores a minimized window (needed for capture/input). Returns 1. */
int wni_ensure_not_minimized(void *hwnd);

/* Captures the client area into dst_rgba (tightly packed top-down RGBA,
 * capacity dst_cap bytes, expected w*h*4). Uses caller-provided src_rgba
 * scratch buffer of the same capacity. Swizzles BGRA->RGBA.
 * Returns 1 on success, 0 on failure. */
int wni_capture_client_rgba(void *hwnd, uint8_t *dst_rgba, int *w_out, int *h_out);

/* Hybrid input policy: mouse input always uses foreground SendInput (absolute
 * virtual-desktop coords); keyboard and text input always use PostMessage
 * (WM_KEYDOWN/WM_KEYUP/WM_CHAR). wni_set_input_mode/wni_get_input_mode are
 * kept for API/Lua compatibility and do not switch the backend. */
int wni_set_input_mode(int bg_mode);
int wni_get_input_mode(void);

int wni_tap(void *hwnd, int x, int y, int times);
int wni_down(void *hwnd, int x, int y);
int wni_move(void *hwnd, int x, int y);
int wni_up(void *hwnd, int x, int y);
int wni_drag(void *hwnd, int x0, int y0, int x1, int y1, int duration_ms, int hold_ms);
int wni_scroll(void *hwnd, int x, int y, int delta);

/* Virtual-key press/release by VK code. Ensures US English layout for ASCII
 * letters so CJK IMEs cannot swallow 'p'. */
int wni_key_press(void *hwnd, int vk, int hold_ms);
int wni_key_down(void *hwnd, int vk);
int wni_key_up(void *hwnd, int vk);
void wni_ensure_us_layout(void);
int wni_text(void *hwnd, const char *utf8);

/* Launches a URL or executable path (e.g. steam://rungameid/1973530). */
int wni_launch(const char *path_or_url_utf8);
int wni_kill_process(const char *exe_name_utf8);

/* Performs a loopback HTTP/1.0 request to 127.0.0.1:port. Returns response body
 * length (>=0) and writes body bytes to out_body (up to out_cap). */
int wni_http_local(int port, const char *method, const char *path, const char *body_utf8, char *out_body, int out_cap);

#ifdef __cplusplus
}
#endif
