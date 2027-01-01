//! Typed Zig bindings for `framework/platform/win32/{capture,ipc,framering,win_input}.c`.
//!
//! Game-agnostic Windows platform layer providing:
//! - Client-area window capture (WGC -> PrintWindow(3) -> foreground BitBlt)
//! - Parameterized window discovery and configurable SendInput / PostMessage input
//! - Named-pipe JSON IPC and file-backed preview frame ring
//! - Loopback HTTP, process launch/kill, and session/token utilities

pub const supported = @import("builtin").os.tag == .windows;

pub const Frame = extern struct {
    pixels: ?[*]u8,
    width: c_int,
    height: c_int,
    stride: c_int,
    seq: u64,
    timestamp_ms: i64,
    backend: c_int,
};

pub const InputBackend = enum(c_int) {
    send_input = 0,
    post_message = 1,

    pub fn name(self: InputBackend) []const u8 {
        return switch (self) {
            .send_input => "sendinput",
            .post_message => "postmessage",
        };
    }
};

pub const InputPolicy = struct {
    mouse: InputBackend = .send_input,
    key: InputBackend = .send_input,
};

// Capture / session / agent helpers (capture.c)
pub extern fn nlc_init(out_dir_utf8: [*:0]const u8) c_int;
pub extern fn nlc_shutdown() void;
pub extern fn nlc_keep_display(on: c_int) void;
pub extern fn nlc_find_process_window(exe_utf8: [*:0]const u8, hwnd_out: *?*anyopaque) c_int;
pub extern fn nlc_process_running(exe_utf8: [*:0]const u8) c_int;
pub extern fn nlc_list_windows() c_int;
pub extern fn nlc_capture_screen(out: *Frame) c_int;
pub extern fn nlc_capture_window(hwnd: ?*anyopaque, out: *Frame) c_int;
pub extern fn nlc_capture_window_ex(hwnd: ?*anyopaque, known_seq: u64, out: *Frame, seq_out: ?*u64) c_int;
pub extern fn nlc_capture_window_client_bgra_ex(hwnd: ?*anyopaque, dst_bgra: [*]u8, dst_cap: usize, known_seq: u64, w_out: *c_int, h_out: *c_int, backend_out: ?*c_int, seq_out: ?*u64) c_int;
pub extern fn nlc_capture_window_client_bgra_pw(hwnd: ?*anyopaque, dst_bgra: [*]u8, dst_cap: usize, w_out: *c_int, h_out: *c_int) c_int;
pub extern fn nlc_capture_window_client_bgra(hwnd: ?*anyopaque, dst_bgra: [*]u8, dst_cap: usize, w_out: *c_int, h_out: *c_int, backend_out: *c_int) c_int;
pub extern fn nlc_wgc_shutdown() void;
pub extern fn nlc_capture_trim_idle() void;
pub extern fn nlc_trim_working_set() void;
pub extern fn nlc_save_bmp(path_utf8: [*:0]const u8, frame: *const Frame) c_int;
pub extern fn nlc_logf(fmt: [*:0]const u8, ...) void;
pub extern fn nlc_log_text(msg: [*:0]const u8) void;
pub extern fn nlc_write_text_file(path_utf8: [*:0]const u8, text_utf8: [*:0]const u8) c_int;
pub extern fn nlc_session_info(user_utf8: [*]u8, cap: c_int, session_out: *u32) c_int;
pub extern fn nlc_make_token(out: [*]u8, cap: c_int) c_int;
pub extern fn nlc_logoff_current_session() c_int;
pub extern fn nlc_sleep_ms(ms: u32) void;
pub extern fn nlc_pid() u32;
pub extern fn nlc_ticks_ms() u64;

// Named-pipe IPC (ipc.c)
pub extern fn nlc_pipe_create(name_utf8: [*:0]const u8) c_int;
pub extern fn nlc_pipe_accept() c_int;
pub extern fn nlc_pipe_read_line(out: [*]u8, cap: c_int) c_int;
pub extern fn nlc_pipe_write_line(line: [*]const u8, len: c_int) c_int;
pub extern fn nlc_pipe_disconnect() void;
pub extern fn nlc_pipe_shutdown() void;
pub extern fn nlc_pipe_connected() c_int;

// Shared preview frame ring (framering.c)
pub extern fn nlc_framering_create(path_utf8: [*:0]const u8, width: c_int, height: c_int) c_int;
pub extern fn nlc_framering_write(frame: *const Frame) c_int;
pub extern fn nlc_framering_error(message: [*:0]const u8) void;
pub extern fn nlc_framering_seq() u64;
pub extern fn nlc_framering_state() c_int;
pub extern fn nlc_framering_close() void;

// Window discovery & input (win_input.c)
pub extern fn wni_find_window(exe_utf8: [*:0]const u8, class_hint_utf8: ?[*:0]const u8, title_hint_utf8: ?[*:0]const u8, hwnd_out: *?*anyopaque) c_int;
pub extern fn wni_find_game_window(exe_utf8: [*:0]const u8, hwnd_out: *?*anyopaque) c_int;
pub extern fn wni_is_window(hwnd: ?*anyopaque) c_int;
pub extern fn wni_client_size(hwnd: ?*anyopaque, w_out: *c_int, h_out: *c_int) c_int;
pub extern fn wni_ensure_not_minimized(hwnd: ?*anyopaque) c_int;
pub extern fn wni_capture_client_rgba_ex(hwnd: ?*anyopaque, dst_rgba: [*]u8, dst_cap: usize, known_seq: u64, w_out: *c_int, h_out: *c_int, seq_out: ?*u64) c_int;
pub extern fn wni_capture_client_rgba(hwnd: ?*anyopaque, dst_rgba: [*]u8, w_out: *c_int, h_out: *c_int) c_int;
pub extern fn wni_set_mouse_backend(backend: c_int) c_int;
pub extern fn wni_get_mouse_backend() c_int;
pub extern fn wni_set_key_backend(backend: c_int) c_int;
pub extern fn wni_get_key_backend() c_int;
pub extern fn wni_tap(hwnd: ?*anyopaque, x: c_int, y: c_int, times: c_int) c_int;
pub extern fn wni_down(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
pub extern fn wni_move(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
pub extern fn wni_up(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
pub extern fn wni_drag(hwnd: ?*anyopaque, x0: c_int, y0: c_int, x1: c_int, y1: c_int, duration_ms: c_int, hold_ms: c_int) c_int;
pub extern fn wni_scroll(hwnd: ?*anyopaque, x: c_int, y: c_int, delta: c_int) c_int;
pub extern fn wni_sleep_us(us: i64) void;
pub extern fn wni_get_cursor_client(hwnd: ?*anyopaque, x_out: *c_int, y_out: *c_int) c_int;
pub extern fn wni_cursor_screen(x_out: *c_int, y_out: *c_int) c_int;
pub extern fn wni_set_cursor_screen(x: c_int, y: c_int) c_int;
pub extern fn wni_cursor_in_window(hwnd: ?*anyopaque) c_int;
pub extern fn wni_set_cursor_client(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
pub extern fn wni_activate_window(hwnd: ?*anyopaque) c_int;
pub extern fn wni_mouse_move_raw(hwnd: ?*anyopaque, x: c_int, y: c_int, left_down: c_int) c_int;
pub extern fn wni_mouse_down_raw(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
pub extern fn wni_mouse_up_raw(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
pub extern fn wni_wheel_raw(hwnd: ?*anyopaque, x: c_int, y: c_int, delta: c_int) c_int;
pub extern fn wni_key_press(hwnd: ?*anyopaque, vk: c_int, hold_ms: c_int) c_int;
pub extern fn wni_key_down(hwnd: ?*anyopaque, vk: c_int) c_int;
pub extern fn wni_key_up(hwnd: ?*anyopaque, vk: c_int) c_int;
pub extern fn wni_ensure_us_layout() void;
pub extern fn wni_text(hwnd: ?*anyopaque, utf8: [*:0]const u8) c_int;
pub extern fn wni_paste_text(hwnd: ?*anyopaque, utf8: [*:0]const u8) c_int;
pub extern fn wni_launch(path_or_url_utf8: [*:0]const u8) c_int;
pub extern fn wni_kill_process(exe_name_utf8: [*:0]const u8) c_int;
pub extern fn wni_http_local(port: c_int, method: [*:0]const u8, path: [*:0]const u8, body_utf8: [*:0]const u8, out_body: [*]u8, out_cap: c_int) c_int;
pub extern fn wni_window_set_win(hwnd: ?*anyopaque, win_size: c_int, pos_style_utf8: [*:0]const u8, background_click: c_int, reduce_miscontact: c_int) c_int;
pub extern fn wni_window_reset(hwnd: ?*anyopaque, activate: c_int) c_int;
pub extern fn wni_window_set_transparent(hwnd: ?*anyopaque, transparent: c_int) c_int;
pub extern fn wni_monitor_size(hwnd: ?*anyopaque, w_out: *c_int, h_out: *c_int, work_area: c_int) c_int;
pub extern fn wni_list_processes(filter_utf8: ?[*:0]const u8, out_json: [*]u8, cap: c_int) c_int;
pub extern fn wni_process_alive(pid: c_int) c_int;
pub extern fn wni_process_terminate(pid: c_int) c_int;
pub extern fn wni_monitor_hdr_enabled(hwnd: ?*anyopaque) c_int;
pub extern fn wni_reg_read_game_option(out: [*]u8, cap: c_int) c_int;
pub extern fn wni_power_action(action_utf8: [*:0]const u8) c_int;
pub extern fn wni_play_sound(path_utf8: [*:0]const u8) c_int;
pub extern fn wni_keep_awake(enable: c_int, out_prev: ?*c_int, out_cur: ?*c_int) c_int;
pub extern fn wni_window_is_valid(hwnd: ?*anyopaque) c_int;
pub extern fn wni_window_state(hwnd: ?*anyopaque, out_minimized: ?*c_int, out_active: ?*c_int, out_x: ?*c_int, out_y: ?*c_int, out_w: ?*c_int, out_h: ?*c_int) c_int;
pub extern fn wni_window_restore(hwnd: ?*anyopaque) c_int;
pub extern fn wni_window_set_foreground(hwnd: ?*anyopaque) c_int;

pub fn setMouseBackend(backend: InputBackend) InputBackend {
    return if (wni_set_mouse_backend(@intFromEnum(backend)) == @intFromEnum(InputBackend.post_message)) .post_message else .send_input;
}

pub fn getMouseBackend() InputBackend {
    return if (wni_get_mouse_backend() == @intFromEnum(InputBackend.post_message)) .post_message else .send_input;
}

pub fn setKeyBackend(backend: InputBackend) InputBackend {
    return if (wni_set_key_backend(@intFromEnum(backend)) == @intFromEnum(InputBackend.post_message)) .post_message else .send_input;
}

pub fn getKeyBackend() InputBackend {
    return if (wni_get_key_backend() == @intFromEnum(InputBackend.post_message)) .post_message else .send_input;
}

pub fn applyInputPolicy(policy: InputPolicy) void {
    _ = setMouseBackend(policy.mouse);
    _ = setKeyBackend(policy.key);
}
