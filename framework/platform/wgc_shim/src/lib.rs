//! Windows Graphics Capture (WGC) cdylib shim for `neo-limbus-agent`.
//!
//! Exports a minimal C ABI so the Zig/C agent keeps a persistent free-threaded
//! WGC session on the game window, caches the latest frame (for static screens),
//! and crops the exact client area via DWM extended frame bounds + ClientToScreen.

#![allow(non_snake_case)]

use std::ffi::c_void;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use windows_capture::capture::{CaptureControl, Context, GraphicsCaptureApiHandler};
use windows_capture::frame::Frame;
use windows_capture::graphics_capture_api::InternalCaptureControl;
use windows_capture::settings::{
    ColorFormat, CursorCaptureSettings, DirtyRegionSettings, DrawBorderSettings,
    MinimumUpdateIntervalSettings, SecondaryWindowSettings, Settings,
};
use windows_capture::window::Window as CaptureWindow;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Rect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Point {
    x: i32,
    y: i32,
}

#[link(name = "user32")]
unsafe extern "system" {
    fn IsWindow(hwnd: isize) -> i32;
    fn IsIconic(hwnd: isize) -> i32;
    fn GetWindowRect(hwnd: isize, r: *mut Rect) -> i32;
    fn GetClientRect(hwnd: isize, r: *mut Rect) -> i32;
    fn ClientToScreen(hwnd: isize, p: *mut Point) -> i32;
}

#[link(name = "dwmapi")]
unsafe extern "system" {
    fn DwmGetWindowAttribute(hwnd: isize, attr: u32, pv: *mut c_void, cb: u32) -> i32;
}

const DWMWA_EXTENDED_FRAME_BOUNDS: u32 = 9;
const MIN_UPDATE_INTERVAL_MS: u64 = 100;
const FIRST_FRAME_WAIT_MS: u64 = 450;

#[derive(Default)]
struct FrameCache {
    pixels: Vec<u8>,
    width: u32,
    height: u32,
    seq: u64,
    closed: bool,
}

struct Handler {
    cache: Arc<Mutex<FrameCache>>,
}

type WgcError = Box<dyn std::error::Error + Send + Sync>;
type WgcControl = CaptureControl<Handler, WgcError>;

impl GraphicsCaptureApiHandler for Handler {
    type Flags = Arc<Mutex<FrameCache>>;
    type Error = WgcError;

    fn new(ctx: Context<Self::Flags>) -> Result<Self, Self::Error> {
        Ok(Self { cache: ctx.flags })
    }

    fn on_frame_arrived(
        &mut self,
        frame: &mut Frame,
        _control: InternalCaptureControl,
    ) -> Result<(), Self::Error> {
        let mut scratch = Vec::new();
        let buffer = frame.buffer()?;
        let w = buffer.width();
        let h = buffer.height();
        if w == 0 || h == 0 {
            return Ok(());
        }
        let needed = (w as usize) * (h as usize) * 4;
        let data = buffer.as_nopadding_buffer(&mut scratch);
        if data.len() < needed {
            return Ok(());
        }
        let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        cache.pixels.resize(needed, 0);
        cache.pixels.copy_from_slice(&data[..needed]);
        cache.width = w;
        cache.height = h;
        cache.seq = cache.seq.wrapping_add(1);
        Ok(())
    }

    fn on_closed(&mut self) -> Result<(), Self::Error> {
        let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        cache.closed = true;
        Ok(())
    }
}

struct Session {
    hwnd: isize,
    cache: Arc<Mutex<FrameCache>>,
    control: WgcControl,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);

fn stop_session(slot: &mut Option<Session>) {
    if let Some(old) = slot.take() {
        let _ = old.control.stop();
    }
}

fn ensure_session(hwnd: isize) -> Option<Arc<Mutex<FrameCache>>> {
    if hwnd == 0 || unsafe { IsWindow(hwnd) } == 0 {
        return None;
    }
    let mut slot = SESSION.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(existing) = slot.as_ref() {
        let closed = existing
            .cache
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .closed;
        if existing.hwnd == hwnd && !closed && !existing.control.is_finished() {
            return Some(existing.cache.clone());
        }
    }
    stop_session(&mut slot);

    let cache = Arc::new(Mutex::new(FrameCache::default()));
    let settings = Settings::new(
        CaptureWindow::from_raw_hwnd(hwnd as *mut c_void),
        CursorCaptureSettings::WithoutCursor,
        DrawBorderSettings::WithoutBorder,
        SecondaryWindowSettings::Default,
        MinimumUpdateIntervalSettings::Custom(Duration::from_millis(MIN_UPDATE_INTERVAL_MS)),
        DirtyRegionSettings::Default,
        ColorFormat::Bgra8,
        cache.clone(),
    );
    let control = Handler::start_free_threaded(settings).ok()?;
    *slot = Some(Session {
        hwnd,
        cache: cache.clone(),
        control,
    });
    Some(cache)
}

fn client_crop_in_frame(hwnd: isize, frame_w: u32, frame_h: u32) -> Option<(u32, u32, u32, u32)> {
    let mut client = Rect::default();
    let mut org = Point::default();
    let mut win = Rect::default();
    let mut dwm = Rect::default();
    unsafe {
        if IsIconic(hwnd) != 0 {
            return None;
        }
        if GetClientRect(hwnd, &mut client) == 0 || ClientToScreen(hwnd, &mut org) == 0 {
            return None;
        }
        if GetWindowRect(hwnd, &mut win) == 0 {
            return None;
        }
        let bounds = if DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            (&mut dwm as *mut Rect).cast(),
            std::mem::size_of::<Rect>() as u32,
        ) == 0
        {
            dwm
        } else {
            win
        };
        let cw = (client.right - client.left).max(0) as u32;
        let ch = (client.bottom - client.top).max(0) as u32;
        if cw == 0 || ch == 0 {
            return None;
        }
        let crop_x = (org.x - bounds.left).max(0) as u32;
        let crop_y = (org.y - bounds.top).max(0) as u32;
        let crop_w = cw.min(frame_w.saturating_sub(crop_x));
        let crop_h = ch.min(frame_h.saturating_sub(crop_y));
        if crop_w == 0 || crop_h == 0 {
            return None;
        }
        Some((crop_x, crop_y, crop_w, crop_h))
    }
}

/// Starts or refreshes the persistent WGC session for `hwnd`.
/// Returns 1 on success, 0 on failure.
#[unsafe(no_mangle)]
pub extern "C" fn nlc_wgc_start(hwnd: *mut c_void) -> i32 {
    if ensure_session(hwnd as isize).is_some() { 1 } else { 0 }
}

/// Copies the latest cached client-area BGRA8 frame into `dst_bgra` (tightly
/// packed, top-down). Waits briefly for the first frame after starting WGC.
/// Returns 1 on success, 0 on failure (or if `dst_cap` is too small).
#[unsafe(no_mangle)]
pub extern "C" fn nlc_wgc_copy_client_bgra(
    hwnd: *mut c_void,
    dst_bgra: *mut u8,
    dst_cap: usize,
    w_out: *mut i32,
    h_out: *mut i32,
    seq_out: *mut u64,
    wait_ms: u32,
) -> i32 {
    let hwnd_i = hwnd as isize;
    if dst_bgra.is_null() || w_out.is_null() || h_out.is_null() || hwnd_i == 0 {
        return 0;
    }
    let Some(cache) = ensure_session(hwnd_i) else {
        return 0;
    };

    let limit = Duration::from_millis(if wait_ms == 0 { FIRST_FRAME_WAIT_MS } else { wait_ms as u64 });
    let deadline = Instant::now() + limit;
    loop {
        {
            let guard = cache.lock().unwrap_or_else(|e| e.into_inner());
            if guard.closed {
                return 0;
            }
            if guard.seq > 0 && guard.width > 0 && guard.height > 0 && !guard.pixels.is_empty() {
                let Some((cx, cy, cw, ch)) =
                    client_crop_in_frame(hwnd_i, guard.width, guard.height)
                else {
                    return 0;
                };
                let needed = (cw as usize) * (ch as usize) * 4;
                if dst_cap < needed {
                    return 0;
                }
                let dst = unsafe { std::slice::from_raw_parts_mut(dst_bgra, needed) };
                let src_stride = (guard.width as usize) * 4;
                let dst_stride = (cw as usize) * 4;
                if cx == 0 && cy == 0 && cw == guard.width && ch == guard.height {
                    dst.copy_from_slice(&guard.pixels[..needed]);
                } else {
                    for y in 0..ch as usize {
                        let s_off = (cy as usize + y) * src_stride + (cx as usize) * 4;
                        let d_off = y * dst_stride;
                        dst[d_off..d_off + dst_stride]
                            .copy_from_slice(&guard.pixels[s_off..s_off + dst_stride]);
                    }
                }
                unsafe {
                    *w_out = cw as i32;
                    *h_out = ch as i32;
                    if !seq_out.is_null() {
                        *seq_out = guard.seq;
                    }
                }
                return 1;
            }
        }
        if Instant::now() >= deadline {
            return 0;
        }
        std::thread::sleep(Duration::from_millis(15));
    }
}

/// Stops any active WGC capture session.
#[unsafe(no_mangle)]
pub extern "C" fn nlc_wgc_stop() {
    let mut slot = SESSION.lock().unwrap_or_else(|e| e.into_inner());
    stop_session(&mut slot);
}
