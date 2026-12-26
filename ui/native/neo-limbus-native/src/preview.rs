//! `neo-limbus.preview`: NSH console preview for the remote child session.
//!
//! The RDP ActiveX control lives in `neo-limbus-viewer.exe`, a plain Win32
//! window (AtlAxWin child, child-session mode, 1920x1080). This component:
//!
//! - starts the viewer and speaks JSON lines over its stdin/stdout;
//! - receives the viewer's top-level HWND (`window` event) and captures it
//!   with Windows Graphics Capture (WGC) at a low rate -- the RDP surface is
//!   DirectX, so PrintWindow/BitBlt see black;
//! - draws the latest frame with Direct2D, letterboxed in the stage;
//! - forwards viewer state to TSX and implements open/close, view-only,
//!   focus, logoff and the credential preflight.
//!
//! Every viewer process connects once and exits on `quit` (a fresh control is
//! what auto-unlocks an already locked child session; destroying one in
//! process crashes its RPC thread).

use std::cell::RefCell;
use std::ffi::c_void;
use std::io::{BufRead, BufReader, Write};
use std::mem::ManuallyDrop;
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicIsize, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::Duration;

use nsh_platform_windows::windows::Win32::Graphics::{
    Direct2D::{
        Common::{
            D2D1_ALPHA_MODE_IGNORE, D2D1_COLOR_F, D2D1_PIXEL_FORMAT, D2D_RECT_F, D2D_SIZE_U,
        },
        D2D1_BITMAP_OPTIONS_NONE, D2D1_BITMAP_PROPERTIES1, D2D1_INTERPOLATION_MODE_LINEAR,
        ID2D1Bitmap1, ID2D1DeviceContext,
    },
    Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM,
};
use nsh_platform_windows::windows::core::Interface;
use nsh_platform_windows::{ComponentContext, NativeComponent};
use serde_json::{Value as JsonValue, json};
use windows_capture::capture::{CaptureControl, Context, GraphicsCaptureApiHandler};
use windows_capture::frame::Frame;
use windows_capture::graphics_capture_api::InternalCaptureControl;
use windows_capture::settings::{
    ColorFormat, CursorCaptureSettings, DirtyRegionSettings, DrawBorderSettings,
    MinimumUpdateIntervalSettings, SecondaryWindowSettings, Settings,
};
use windows_capture::window::Window as CaptureWindow;

use crate::win;

pub const COMPONENT_NAME: &str = "neo-limbus.preview";

const PREVIEW_WIDTH: u32 = 480;
const WGC_INTERVAL_MS: u64 = 2000;
const DESKTOP_WIDTH: i32 = 1920;
const DESKTOP_HEIGHT: i32 = 1080;

fn log(msg: &str) {
    eprintln!("[neo-limbus] {msg}");
    let path = std::env::temp_dir().join("neo-limbus-native.log");
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(f, "{msg}");
    }
}

fn viewer_path() -> PathBuf {
    if let Ok(p) = std::env::var("NEO_LIMBUS_VIEWER") {
        if !p.trim().is_empty() {
            return PathBuf::from(p);
        }
    }
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let exe_name = "zig-out/bin/neo-limbus-viewer.exe";
    // Direct crate checkout: <repo>/ui/native/neo-limbus-native -> <repo>/zig-out.
    let direct = manifest.join("../../..").join(exe_name);
    // nsh's generated app crate:
    // <repo>/ui/.nsh/rust/app-crates/neo-limbus-native -> <repo>/zig-out.
    let generated = manifest.join("../../../../..").join(exe_name);
    if direct.exists() {
        return direct;
    }
    if generated.exists() {
        return generated;
    }
    if let Ok(exe) = std::env::current_exe() {
        let mut dir = exe.parent().map(PathBuf::from);
        for _ in 0..6 {
            let Some(d) = dir else { break };
            let beside = d.join("neo-limbus-viewer.exe");
            if beside.exists() {
                return beside;
            }
            let in_bin = d.join("bin/neo-limbus-viewer.exe");
            if in_bin.exists() {
                return in_bin;
            }
            let built = d.join(exe_name);
            if built.exists() {
                return built;
            }
            dir = d.parent().map(PathBuf::from);
        }
    }
    if let Ok(cwd) = std::env::current_dir() {
        for candidate in [cwd.join("..").join(exe_name), cwd.join(exe_name)] {
            if candidate.exists() {
                return candidate;
            }
        }
    }
    generated
}

/* ------------------------------------------------------------- frame slot */

#[derive(Default)]
struct FrameSlot {
    pixels: Vec<u8>,
    width: u32,
    height: u32,
    seq: u64,
}

/* ---------------------------------------------------------- WGC capture */

struct CaptureFlags {
    frames: Arc<Mutex<FrameSlot>>,
    ctx: ComponentContext,
    interval: Duration,
}

struct WgcCapture {
    flags: CaptureFlags,
    last: Option<std::time::Instant>,
    downscale_buf: Vec<u8>,
}

type WgcError = Box<dyn std::error::Error + Send + Sync>;
type WgcControl = CaptureControl<WgcCapture, WgcError>;

impl GraphicsCaptureApiHandler for WgcCapture {
    type Flags = CaptureFlags;
    type Error = WgcError;

    fn new(ctx: Context<Self::Flags>) -> Result<Self, Self::Error> {
        Ok(Self {
            flags: ctx.flags,
            last: None,
            downscale_buf: Vec::new(),
        })
    }

    fn on_frame_arrived(
        &mut self,
        frame: &mut Frame,
        _control: InternalCaptureControl,
    ) -> Result<(), Self::Error> {
        let interval = self.flags.interval;
        if let Some(last) = self.last {
            if last.elapsed() < interval {
                return Ok(());
            }
        }

        // The RDP viewer is 16:9 client + Win32 title bar. WGC frames the
        // whole window; trim the bar by keeping a 16:9 crop from the top.
        let full_w = frame.width();
        let full_h = frame.height();
        let cropped_h = (full_w * 9 / 16).min(full_h);
        let crop_top = if full_h > cropped_h && full_h - cropped_h < full_h / 4 {
            full_h - cropped_h
        } else {
            0
        };
        let mut buffer = frame.buffer_crop(0, crop_top, full_w, full_h)?;
        let width = buffer.width();
        let height = buffer.height();
        let row_pitch = buffer.row_pitch() as usize;
        let raw = buffer.as_raw_buffer();
        if width == 0 || height == 0 || row_pitch < (width as usize * 4) || raw.len() < row_pitch * (height as usize) {
            return Ok(());
        }

        // Downscale directly from mapped DXGI rows into reusable downscale_buf (zero 8 MB copy).
        let target_width = PREVIEW_WIDTH.min(width);
        let target_height = ((height as u64 * target_width as u64 / width as u64) as u32).max(1);
        downscale_bgra_into(
            raw,
            width,
            height,
            row_pitch,
            target_width,
            target_height,
            &mut self.downscale_buf,
        );

        let seq = {
            let mut slot = self.flags.frames.lock().unwrap_or_else(|e| e.into_inner());
            slot.width = target_width;
            slot.height = target_height;
            std::mem::swap(&mut slot.pixels, &mut self.downscale_buf);
            slot.seq = slot.seq.wrapping_add(1);
            slot.seq
        };
        if seq == 1 || seq % 60 == 0 {
            log(&format!(
                "preview frame seq={seq} {target_width}x{target_height} (source {width}x{height})"
            ));
        }
        self.last = Some(std::time::Instant::now());
        self.flags.ctx.redraw();
        Ok(())
    }

    fn on_closed(&mut self) -> Result<(), Self::Error> {
        log("WGC capture closed");
        Ok(())
    }
}

/// Box-filter BGRA downscale directly from pitched source into reusable `out` buffer.
fn downscale_bgra_into(
    src: &[u8],
    sw: u32,
    sh: u32,
    src_stride: usize,
    dw: u32,
    dh: u32,
    out: &mut Vec<u8>,
) {
    let needed = (dw as usize) * (dh as usize) * 4;
    out.resize(needed, 0);

    // Fast path for exact 4x downscale (e.g. 1920x1080 -> 480x270): branchless shift >> 4.
    if sw == dw * 4 && sh == dh * 4 {
        let dw_u = dw as usize;
        let dh_u = dh as usize;
        for dy in 0..dh_u {
            let r0 = (dy * 4) * src_stride;
            let r1 = r0 + src_stride;
            let r2 = r1 + src_stride;
            let r3 = r2 + src_stride;
            let dst_row = dy * dw_u * 4;
            for dx in 0..dw_u {
                let xoff = dx * 16;
                let mut b = 0u32;
                let mut g = 0u32;
                let mut r = 0u32;
                for row_base in [r0 + xoff, r1 + xoff, r2 + xoff, r3 + xoff] {
                    let s = &src[row_base..row_base + 16];
                    b += s[0] as u32 + s[4] as u32 + s[8] as u32 + s[12] as u32;
                    g += s[1] as u32 + s[5] as u32 + s[9] as u32 + s[13] as u32;
                    r += s[2] as u32 + s[6] as u32 + s[10] as u32 + s[14] as u32;
                }
                let o = dst_row + dx * 4;
                out[o] = (b >> 4) as u8;
                out[o + 1] = (g >> 4) as u8;
                out[o + 2] = (r >> 4) as u8;
                out[o + 3] = 0xff;
            }
        }
        return;
    }

    let dw_u = dw as usize;
    let dh_u = dh as usize;
    let mut x_ranges = [(0usize, 0usize); 512];
    let use_lut = dw_u <= x_ranges.len();
    if use_lut {
        for dx in 0..dw_u {
            let x0 = (dx as u64 * sw as u64 / dw as u64) as usize;
            let x1 = (((dx + 1) as u64 * sw as u64 / dw as u64) as usize)
                .max(x0 + 1)
                .min(sw as usize);
            x_ranges[dx] = (x0, x1);
        }
    }
    for dy in 0..dh_u {
        let y0 = (dy as u64 * sh as u64 / dh as u64) as usize;
        let y1 = (((dy + 1) as u64 * sh as u64 / dh as u64) as usize)
            .max(y0 + 1)
            .min(sh as usize);
        let hcnt = (y1 - y0) as u32;
        let dst_row = dy * dw_u * 4;
        for dx in 0..dw_u {
            let (x0, x1) = if use_lut {
                x_ranges[dx]
            } else {
                let a = (dx as u64 * sw as u64 / dw as u64) as usize;
                let b = (((dx + 1) as u64 * sw as u64 / dw as u64) as usize)
                    .max(a + 1)
                    .min(sw as usize);
                (a, b)
            };
            let count = (hcnt * (x1 - x0) as u32).max(1);
            let mut b = 0u32;
            let mut g = 0u32;
            let mut r = 0u32;
            for y in y0..y1 {
                let row = y * src_stride;
                for x in x0..x1 {
                    let p = row + x * 4;
                    b += src[p] as u32;
                    g += src[p + 1] as u32;
                    r += src[p + 2] as u32;
                }
            }
            let o = dst_row + dx * 4;
            out[o] = (b / count) as u8;
            out[o + 1] = (g / count) as u8;
            out[o + 2] = (r / count) as u8;
            out[o + 3] = 0xff;
        }
    }
}

fn start_wgc(
    hwnd: isize,
    flags: CaptureFlags,
    holder: &Arc<Mutex<Option<WgcControl>>>,
) -> Result<(), String> {
    let settings = Settings::new(
        CaptureWindow::from_raw_hwnd(hwnd as *mut c_void),
        CursorCaptureSettings::WithoutCursor,
        DrawBorderSettings::WithoutBorder,
        SecondaryWindowSettings::Include,
        MinimumUpdateIntervalSettings::Custom(Duration::from_millis(1000)),
        DirtyRegionSettings::Default,
        ColorFormat::Bgra8,
        flags,
    );
    let control = WgcCapture::start_free_threaded(settings).map_err(|e| format!("{e}"))?;
    let mut slot = holder.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(old) = slot.take() {
        let _ = old.stop();
    }
    *slot = Some(control);
    log("WGC capture started");
    Ok(())
}

/* -------------------------------------------------------------- component */

struct PendingCred {
    user: String,
    password: String,
}

impl Drop for PendingCred {
    fn drop(&mut self) {
        win::zero_string(&mut self.password);
    }
}

fn state_payload(
    session: i64,
    state: &str,
    detail: Option<&str>,
    reason: Option<i64>,
    notes: &str,
) -> JsonValue {
    let saved_user = win::saved_credential_user();
    json!({
        "state": state,
        "detail": detail,
        "reason": reason,
        "session": if session >= 0 { JsonValue::from(session) } else { JsonValue::Null },
        "notes": notes,
        "signInName": win::sign_in_name(),
        "hasSavedCred": saved_user.is_some(),
        "savedUser": saved_user,
        "width": DESKTOP_WIDTH,
        "height": DESKTOP_HEIGHT,
    })
}

fn logon_error_detail(code: u32, using_saved: bool) -> String {
    match (code, using_saved) {
        (1326, true) => "已保存的 Windows 凭据校验失败（Win32 1326）：密码可能已变更，请重新输入新密码或清除已保存凭据。".to_owned(),
        (1326, false) => "本机 Windows 不接受这组用户名/密码（Win32 1326）：请检查用户名和密码；微软账户需确认这台电脑缓存的密码与当前密码一致（可先用该账户在本机登录一次同步）。".to_owned(),
        (1330, true) => "已保存账户的密码已过期，需要修改密码后重新保存（Win32 1330）。".to_owned(),
        (1330, false) => "账户密码已过期，需要修改密码（Win32 1330）。".to_owned(),
        (1909, _) => "账户已被锁定，请等 10 分钟后再试（Win32 1909）。".to_owned(),
        (other, true) => format!("已保存的凭据校验失败（Win32 {other}），请重新输入或清除已保存凭据。"),
        (other, false) => format!("本机 Windows 凭据校验失败（Win32 {other}）"),
    }
}

type LastState = (String, Option<String>, Option<i64>, String);

struct ViewerRuntime {
    child: Mutex<Option<Child>>,
    stdin: Mutex<Option<ChildStdin>>,
    frames: Arc<Mutex<FrameSlot>>,
    capture: Arc<Mutex<Option<WgcControl>>>,
    pending_save: Arc<Mutex<Option<PendingCred>>>,
    alive: Arc<AtomicBool>,
    generation: Arc<AtomicU64>,
    session: Arc<AtomicI64>,
    viewer_hwnd: Arc<AtomicIsize>,
    preview_active: Arc<AtomicBool>,
    view_only: AtomicBool,
    active_ctx: Arc<Mutex<Option<(u64, ComponentContext)>>>,
    last_state: Arc<Mutex<Option<LastState>>>,
    next_owner_id: AtomicU64,
}

impl ViewerRuntime {
    fn new() -> Self {
        Self {
            child: Mutex::new(None),
            stdin: Mutex::new(None),
            frames: Arc::new(Mutex::new(FrameSlot::default())),
            capture: Arc::new(Mutex::new(None)),
            pending_save: Arc::new(Mutex::new(None)),
            alive: Arc::new(AtomicBool::new(false)),
            generation: Arc::new(AtomicU64::new(0)),
            session: Arc::new(AtomicI64::new(-1)),
            viewer_hwnd: Arc::new(AtomicIsize::new(0)),
            preview_active: Arc::new(AtomicBool::new(false)),
            view_only: AtomicBool::new(false),
            active_ctx: Arc::new(Mutex::new(None)),
            last_state: Arc::new(Mutex::new(None)),
            next_owner_id: AtomicU64::new(1),
        }
    }
}

fn shared_runtime() -> Arc<ViewerRuntime> {
    static RT: OnceLock<Arc<ViewerRuntime>> = OnceLock::new();
    RT.get_or_init(|| Arc::new(ViewerRuntime::new())).clone()
}

fn emit_to_active(active_ctx: &Arc<Mutex<Option<(u64, ComponentContext)>>>, name: &str, payload: JsonValue) {
    let ctx_opt = active_ctx
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_ref()
        .map(|(_, c)| c.clone());
    if let Some(ctx) = ctx_opt {
        ctx.emit(name, payload);
    }
}

fn stop_wgc(capture: &Arc<Mutex<Option<WgcControl>>>, reason: &str) {
    if let Some(control) = capture.lock().unwrap_or_else(|e| e.into_inner()).take() {
        let _ = control.stop();
        log(reason);
    }
}

fn start_wgc_if_ready(rt: &Arc<ViewerRuntime>, reason: &str) {
    if !rt.preview_active.load(Ordering::Acquire) {
        return;
    }
    let hwnd = rt.viewer_hwnd.load(Ordering::SeqCst);
    if hwnd <= 0 {
        return;
    }
    if rt.capture.lock().unwrap_or_else(|e| e.into_inner()).is_some() {
        return;
    }
    let ctx_opt = rt
        .active_ctx
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_ref()
        .map(|(_, c)| c.clone());
    let Some(ctx) = ctx_opt else {
        return;
    };
    let flags = CaptureFlags {
        frames: rt.frames.clone(),
        ctx,
        interval: Duration::from_millis(WGC_INTERVAL_MS),
    };
    if let Err(e) = start_wgc(hwnd as isize, flags, &rt.capture) {
        log(&format!("WGC start failed ({reason}): {e}"));
        let session_id = rt.session.load(Ordering::Relaxed);
        let detail = format!("预览抓帧启动失败：{e}");
        emit_to_active(
            &rt.active_ctx,
            "state",
            state_payload(
                session_id,
                if session_id >= 0 { "connected" } else { "error" },
                Some(&detail),
                None,
                "WGC capture failed",
            ),
        );
    } else {
        log(reason);
    }
}

struct PreviewView {
    rt: Arc<ViewerRuntime>,
    owner_id: u64,
    bitmap: RefCell<Option<(u64, usize, ID2D1Bitmap1)>>,
}

impl PreviewView {
    fn make(ctx: ComponentContext) -> Self {
        let rt = shared_runtime();
        let owner_id = rt.next_owner_id.fetch_add(1, Ordering::SeqCst);
        *rt.active_ctx.lock().unwrap_or_else(|e| e.into_inner()) = Some((owner_id, ctx));
        rt.preview_active.store(true, Ordering::SeqCst);
        let view = Self {
            rt,
            owner_id,
            bitmap: RefCell::new(None),
        };
        if view.viewer_running() {
            start_wgc_if_ready(&view.rt, "WGC capture resumed (preview mounted)");
        }
        view
    }

    fn set_preview_active(&self, active: bool) {
        let prev = self.rt.preview_active.swap(active, Ordering::SeqCst);
        if !active {
            stop_wgc(&self.rt.capture, "WGC capture paused");
        } else if !prev || self.rt.capture.lock().unwrap_or_else(|e| e.into_inner()).is_none() {
            if self.viewer_running() {
                start_wgc_if_ready(&self.rt, "WGC capture resumed");
            }
        }
    }

    fn emit(&self, state: &str, detail: Option<&str>, reason: Option<i64>) {
        let session = self.rt.session.load(Ordering::Relaxed);
        let notes = if self.rt.child.lock().unwrap_or_else(|e| e.into_inner()).is_some() {
            if self.rt.preview_active.load(Ordering::Relaxed) {
                "viewer running, WGC preview"
            } else {
                "viewer running, WGC paused"
            }
        } else {
            "viewer not running"
        };
        *self.rt.last_state.lock().unwrap_or_else(|e| e.into_inner()) = Some((
            state.to_owned(),
            detail.map(str::to_owned),
            reason,
            notes.to_owned(),
        ));
        emit_to_active(
            &self.rt.active_ctx,
            "state",
            state_payload(session, state, detail, reason, notes),
        );
    }

    fn emit_creds(&self) {
        let saved_user = win::saved_credential_user();
        emit_to_active(
            &self.rt.active_ctx,
            "creds",
            json!({
                "hasSavedCred": saved_user.is_some(),
                "savedUser": saved_user,
            }),
        );
    }

    fn clear_pending_save(&self) {
        *self.rt.pending_save.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }

    fn send(&self, value: JsonValue) -> bool {
        let Ok(line) = serde_json::to_string(&value) else {
            return false;
        };
        let mut guard = self.rt.stdin.lock().unwrap_or_else(|e| e.into_inner());
        let Some(stdin) = guard.as_mut() else {
            return false;
        };
        if let Err(e) = stdin.write_all(line.as_bytes()).and_then(|_| stdin.write_all(b"\n").and_then(|_| stdin.flush())) {
            log(&format!("write to viewer failed: {e}"));
            return false;
        }
        true
    }

    fn spawn_viewer(&mut self) -> Result<(), String> {
        let path = viewer_path();
        if !path.exists() {
            return Err(format!("找不到远程窗口程序：{}", path.display()));
        }
        let generation_id = self.rt.generation.fetch_add(1, Ordering::SeqCst) + 1;
        self.rt.alive.store(true, Ordering::SeqCst);
        self.rt.viewer_hwnd.store(0, Ordering::SeqCst);

        let mut command = Command::new(&path);
        command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        #[cfg(target_os = "windows")]
        {
            use std::os::windows::process::CommandExt;
            command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW (GUI window stays)
        }
        let mut child = command
            .spawn()
            .map_err(|e| format!("启动远程窗口失败：{e}"))?;
        let stdin = child.stdin.take();
        let stdout = child.stdout.take();
        *self.rt.child.lock().unwrap_or_else(|e| e.into_inner()) = Some(child);
        *self.rt.stdin.lock().unwrap_or_else(|e| e.into_inner()) = stdin;
        self.rt.session.store(-1, Ordering::SeqCst);
        log(&format!("viewer started: {} (generation {generation_id})", path.display()));

        if let Some(stdout) = stdout {
            let rt = self.rt.clone();
            thread::spawn(move || {
                read_viewer(stdout, rt, generation_id);
            });
        } else {
            return Err("远程窗口没有 stdout".to_owned());
        }

        self.send(json!({"cmd":"preview","intervalMs": WGC_INTERVAL_MS, "width": PREVIEW_WIDTH, "height": 270 }));
        self.send(json!({"cmd":"viewOnly","on": self.rt.view_only.load(Ordering::Relaxed)}));
        Ok(())
    }

    /// Stops the viewer process and WGC capture. The child session is left
    /// running: closing the viewer only disconnects RDP, and the game goes on.
    fn stop_viewer(&mut self) -> bool {
        let had_viewer = self.rt.child.lock().unwrap_or_else(|e| e.into_inner()).is_some();
        self.clear_pending_save();
        self.rt.generation.fetch_add(1, Ordering::SeqCst);
        self.rt.alive.store(false, Ordering::SeqCst);
        self.rt.viewer_hwnd.store(0, Ordering::SeqCst);
        if had_viewer {
            self.send(json!({"cmd":"quit"}));
        }
        self.rt.stdin.lock().unwrap_or_else(|e| e.into_inner()).take();
        if let Some(mut child) = self.rt.child.lock().unwrap_or_else(|e| e.into_inner()).take() {
            thread::spawn(move || {
                for _ in 0..20 {
                    if let Ok(Some(_)) = child.try_wait() {
                        return;
                    }
                    thread::sleep(Duration::from_millis(100));
                }
                let _ = child.kill();
                let _ = child.wait();
            });
        }
        stop_wgc(&self.rt.capture, "WGC capture stopped (viewer stopped)");
        had_viewer
    }

    fn close_viewer(&mut self) {
        if self.stop_viewer() {
            self.emit("closed", Some("远程窗口已退出；游戏仍在子会话中运行，预览暂停"), None);
        }
    }

    fn viewer_running(&self) -> bool {
        let mut child_guard = self.rt.child.lock().unwrap_or_else(|e| e.into_inner());
        let exited = match child_guard.as_mut() {
            Some(child) => matches!(child.try_wait(), Ok(Some(_))),
            None => false,
        };
        if exited {
            child_guard.take();
            drop(child_guard);
            self.rt.stdin.lock().unwrap_or_else(|e| e.into_inner()).take();
            self.rt.viewer_hwnd.store(0, Ordering::SeqCst);
            return false;
        }
        child_guard.is_some()
    }

    fn connect(&mut self, user: Option<&str>, password: Option<&str>, remember: bool, silent: bool) {
        let user = user.map(str::trim).filter(|s| !s.is_empty());
        let password = password.filter(|s| !s.is_empty());

        let mut saved_cred: Option<win::SavedCredential> = None;
        let (eff_user, eff_password, using_saved) = if let Some(pw) = password {
            (user, Some(pw), false)
        } else {
            match win::load_credential() {
                Ok(Some(saved)) => {
                    let matches_user = user.is_none() || user == Some(saved.user.as_str());
                    if matches_user {
                        saved_cred = Some(saved);
                        let s = saved_cred.as_ref().unwrap();
                        (Some(s.user.as_str()), Some(s.password.as_str()), true)
                    } else {
                        (user, None, false)
                    }
                }
                Ok(None) => (user, None, false),
                Err(code) => {
                    self.clear_pending_save();
                    log(&format!("load saved credential failed: Win32 {code}"));
                    let detail = format!("读取 Windows 凭据管理器失败（Win32 {code}）");
                    self.emit("error", Some(&detail), Some(-1));
                    return;
                }
            }
        };

        if let (Some(u), Some(pw)) = (eff_user, eff_password) {
            let (domain, name) = match u.split_once('\\') {
                Some((domain, name)) => (Some(domain), name),
                None => (None, u),
            };
            match win::check_logon(name, domain, pw) {
                Ok(()) => {
                    if !using_saved && remember {
                        *self.rt.pending_save.lock().unwrap_or_else(|e| e.into_inner()) =
                            Some(PendingCred {
                                user: u.to_owned(),
                                password: pw.to_owned(),
                            });
                    } else {
                        self.clear_pending_save();
                    }
                    if using_saved {
                        log("connecting with saved credential from Windows Credential Manager");
                    }
                }
                Err(code) => {
                    self.clear_pending_save();
                    let detail = logon_error_detail(code, using_saved);
                    self.emit("error", Some(&detail), Some(-1));
                    return;
                }
            }
        } else {
            self.clear_pending_save();
        }

        if !self.viewer_running() {
            if let Err(e) = self.spawn_viewer() {
                self.clear_pending_save();
                log(&format!("spawn viewer: {e}"));
                return self.emit("error", Some(e.as_str()), Some(-1));
            }
            self.emit("starting", None, None);
        }

        self.send(json!({
            "cmd": "connect",
            "user": eff_user,
            "password": eff_password,
        }));
        drop(saved_cred);
        if silent {
            self.send(json!({"cmd":"park", "offscreen": true, "shrink": true}));
        } else {
            self.send(json!({"cmd":"show"}));
        }
    }

    fn clear_saved_cred(&self) {
        self.clear_pending_save();
        match win::delete_credential() {
            Ok(()) => {
                log("cleared saved child-session credential");
                self.emit_creds();
            }
            Err(code) => {
                log(&format!("clear saved credential failed: Win32 {code}"));
                self.emit_creds();
                let detail = format!("清除已保存凭据失败（Win32 {code}）");
                self.emit("error", Some(&detail), Some(-1));
            }
        }
    }

    fn view_only(&self, on: bool) {
        self.rt.view_only.store(on, Ordering::SeqCst);
        self.send(json!({"cmd":"viewOnly","on":on}));
    }

    fn logoff(&mut self) {
        let child = match self.rt.session.load(Ordering::Relaxed) {
            id if id >= 0 => id as u32,
            _ => win::child_session_id().unwrap_or(0),
        };
        if child == 0 {
            self.rt.session.store(-1, Ordering::SeqCst);
            self.stop_viewer();
            self.emit("logged_off", Some("没有活动的子会话，已退出"), None);
        } else if win::logoff_session(child) {
            log(&format!("WTSLogoffSession({child}) ok"));
            self.rt.session.store(-1, Ordering::SeqCst);
            self.stop_viewer();
            self.emit("logged_off", Some("子会话已注销"), None);
        } else {
            self.emit(
                "logoff_failed",
                Some("注销子会话需要管理员权限（当前进程未提权）：请以管理员身份运行本应用，或在子会话内注销。"),
                None,
            );
        }
    }

    fn draw_bitmap(&self, dc: &ID2D1DeviceContext, slot: &FrameSlot) -> Option<ID2D1Bitmap1> {
        let dc_raw = dc.as_raw() as usize;
        if let Some((seq, cached_dc, bitmap)) = self.bitmap.borrow().as_ref() {
            if *seq == slot.seq && *cached_dc == dc_raw {
                return Some(bitmap.clone());
            }
        }
        let props = D2D1_BITMAP_PROPERTIES1 {
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_IGNORE,
            },
            dpiX: 96.0,
            dpiY: 96.0,
            bitmapOptions: D2D1_BITMAP_OPTIONS_NONE,
            colorContext: ManuallyDrop::new(None),
        };
        let size = D2D_SIZE_U {
            width: slot.width,
            height: slot.height,
        };
        let made = unsafe {
            dc.CreateBitmap(
                size,
                Some(slot.pixels.as_ptr().cast()),
                slot.width * 4,
                &props,
            )
        };
        match made {
            Ok(bitmap) => {
                *self.bitmap.borrow_mut() = Some((slot.seq, dc_raw, bitmap.clone()));
                Some(bitmap)
            }
            Err(e) => {
                log(&format!("CreateBitmap failed: {e}"));
                None
            }
        }
    }
}

fn read_viewer(
    stdout: std::process::ChildStdout,
    rt: Arc<ViewerRuntime>,
    my_generation: u64,
) {
    let reader = BufReader::new(stdout);
    let mut saw_closed = false;
    for line in reader.lines() {
        let Ok(line) = line else { break };
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let Ok(event) = serde_json::from_str::<JsonValue>(line) else {
            log(&format!("bad viewer line: {}", &line[..line.len().min(200)]));
            continue;
        };
        if !rt.alive.load(Ordering::Relaxed) || rt.generation.load(Ordering::Relaxed) != my_generation {
            continue;
        }
        match event.get("event").and_then(JsonValue::as_str) {
            Some("ready") => log("viewer ready"),
            Some("window") => {
                let hwnd = event.get("hwnd").and_then(JsonValue::as_i64).unwrap_or(-1);
                if hwnd <= 0 {
                    continue;
                }
                log(&format!("viewer window hwnd={hwnd}"));
                rt.viewer_hwnd.store(hwnd as isize, Ordering::SeqCst);
                if rt.preview_active.load(Ordering::Acquire) {
                    start_wgc_if_ready(&rt, "WGC capture active");
                } else {
                    log("viewer window recorded; WGC deferred until preview active");
                }
            }
            Some("view") => {
                let view = event.get("view").and_then(JsonValue::as_str).unwrap_or("shown");
                emit_to_active(&rt.active_ctx, "view", json!({"view": view}));
            }
            Some("state") => {
                let state = event.get("state").and_then(JsonValue::as_str).unwrap_or("error");
                let detail = event.get("detail").and_then(JsonValue::as_str);
                let reason = event.get("reason").and_then(JsonValue::as_i64);
                let child = event.get("session").and_then(JsonValue::as_i64).unwrap_or(-1);
                rt.session.store(child, Ordering::SeqCst);
                if child < 0 {
                    rt.session.store(-1, Ordering::SeqCst);
                }

                let mut detail_override: Option<String> = None;
                let mut notes = if rt.preview_active.load(Ordering::Relaxed) {
                    "viewer running, WGC preview"
                } else {
                    "viewer running, WGC paused"
                };
                if state == "connected" {
                    let pending = rt
                        .pending_save
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .take();
                    if let Some(cred) = pending {
                        match win::save_credential(&cred.user, &cred.password) {
                            Ok(()) => log("saved child-session credential to Windows Credential Manager"),
                            Err(code) => {
                                log(&format!("save credential failed: Win32 {code}"));
                                detail_override = Some(format!(
                                    "已连接，但保存到 Windows 凭据管理器失败（Win32 {code}）"
                                ));
                                notes = "credential save failed";
                            }
                        }
                    }
                } else if matches!(state, "error" | "disconnected") {
                    *rt.pending_save.lock().unwrap_or_else(|e| e.into_inner()) = None;
                }

                let final_detail = detail_override.as_deref().or(detail);
                *rt.last_state.lock().unwrap_or_else(|e| e.into_inner()) = Some((
                    state.to_owned(),
                    final_detail.map(str::to_owned),
                    reason,
                    notes.to_owned(),
                ));
                emit_to_active(
                    &rt.active_ctx,
                    "state",
                    state_payload(child, state, final_detail, reason, notes),
                );
            }
            Some("closed") => {
                saw_closed = true;
                *rt.pending_save.lock().unwrap_or_else(|e| e.into_inner()) = None;
                rt.viewer_hwnd.store(0, Ordering::SeqCst);
                log("viewer closed");
                stop_wgc(&rt.capture, "WGC capture stopped (viewer closed)");
                let child = rt.session.load(Ordering::Relaxed);
                let msg = "远程窗口已退出；游戏仍在子会话中运行，预览暂停";
                *rt.last_state.lock().unwrap_or_else(|e| e.into_inner()) = Some((
                    "closed".to_owned(),
                    Some(msg.to_owned()),
                    None,
                    "viewer not running".to_owned(),
                ));
                emit_to_active(
                    &rt.active_ctx,
                    "state",
                    state_payload(child, "closed", Some(msg), None, "viewer not running"),
                );
                break;
            }
            _ => {}
        }
    }
    log("viewer stdout closed");
    if !saw_closed
        && rt.alive.load(Ordering::Relaxed)
        && rt.generation.load(Ordering::Relaxed) == my_generation
    {
        *rt.pending_save.lock().unwrap_or_else(|e| e.into_inner()) = None;
        rt.viewer_hwnd.store(0, Ordering::SeqCst);
        stop_wgc(&rt.capture, "WGC capture stopped (viewer stdout closed)");
        let child = rt.session.load(Ordering::Relaxed);
        let msg = "远程窗口进程已退出；游戏仍在子会话中运行，预览暂停";
        *rt.last_state.lock().unwrap_or_else(|e| e.into_inner()) = Some((
            "closed".to_owned(),
            Some(msg.to_owned()),
            None,
            "viewer not running".to_owned(),
        ));
        emit_to_active(
            &rt.active_ctx,
            "state",
            state_payload(child, "closed", Some(msg), None, "viewer not running"),
        );
    }
}

impl NativeComponent for PreviewView {
    fn draw(&self, dc: &ID2D1DeviceContext, size: (f32, f32)) {
        let background = D2D1_COLOR_F {
            r: 2.0 / 255.0,
            g: 6.0 / 255.0,
            b: 23.0 / 255.0,
            a: 1.0,
        };
        let bounds = D2D_RECT_F {
            left: 0.0,
            top: 0.0,
            right: size.0.max(1.0),
            bottom: size.1.max(1.0),
        };
        unsafe {
            if let Ok(brush) = dc.CreateSolidColorBrush(&background, None) {
                let _ = dc.FillRectangle(&bounds, &brush);
            }
        }

        let slot = self.rt.frames.lock().unwrap_or_else(|e| e.into_inner());
        if slot.pixels.is_empty() || slot.width == 0 || slot.height == 0 {
            return;
        }
        let Some(bitmap) = self.draw_bitmap(dc, &slot) else {
            return;
        };

        let sw = size.0.max(1.0);
        let sh = size.1.max(1.0);
        let frame_aspect = slot.width as f32 / slot.height as f32;
        let target_aspect = sw / sh;
        let (dw, dh) = if frame_aspect >= target_aspect {
            (sw, sw / frame_aspect)
        } else {
            (sh * frame_aspect, sh)
        };
        let left = (sw - dw) / 2.0;
        let top = (sh - dh) / 2.0;
        let dest = D2D_RECT_F {
            left,
            top,
            right: left + dw,
            bottom: top + dh,
        };
        unsafe {
            let _ = dc.DrawBitmap(
                &bitmap,
                Some(&dest),
                1.0,
                D2D1_INTERPOLATION_MODE_LINEAR,
                None,
                None,
            );
        }
    }

    fn set_prop(&mut self, name: &str, value: Option<&JsonValue>) {
        if name == "viewOnly" {
            let on = value.and_then(JsonValue::as_bool).unwrap_or(false);
            self.view_only(on);
        } else if name == "previewActive" {
            let on = value.and_then(JsonValue::as_bool).unwrap_or(true);
            self.set_preview_active(on);
        }
    }

    fn command(&mut self, name: &str, args: &JsonValue) {
        match name {
            "connect" => {
                let user = args.get("user").and_then(JsonValue::as_str);
                let password = args.get("password").and_then(JsonValue::as_str);
                let remember = args
                    .get("remember")
                    .and_then(JsonValue::as_bool)
                    .unwrap_or(false);
                let silent = args
                    .get("silent")
                    .and_then(JsonValue::as_bool)
                    .unwrap_or(false);
                self.connect(user, password, remember, silent);
            }
            "clearSavedCred" => self.clear_saved_cred(),
            "close" | "disconnect" => self.close_viewer(),
            "park" => {
                let offscreen = args.get("offscreen").and_then(JsonValue::as_bool).unwrap_or(false);
                let shrink = args.get("shrink").and_then(JsonValue::as_bool).unwrap_or(false);
                self.send(json!({"cmd":"park", "offscreen": offscreen, "shrink": shrink}));
            }
            "viewOnly" => {
                let on = args.get("on").and_then(JsonValue::as_bool).unwrap_or(false);
                self.view_only(on);
            }
            "setPreviewActive" => {
                let active = args.get("active").and_then(JsonValue::as_bool).unwrap_or(true);
                self.set_preview_active(active);
            }
            "pausePreview" => self.set_preview_active(false),
            "resumePreview" => self.set_preview_active(true),
            "focus" => {
                self.send(json!({"cmd":"focus"}));
            }
            "show" | "restore" => {
                self.send(json!({"cmd":"restore"}));
            }
            "logoff" => self.logoff(),
            "sync" => {
                if self.viewer_running() {
                    let cached = self
                        .rt
                        .last_state
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .clone();
                    if let Some((st, detail, reason, notes)) = cached {
                        let child = self.rt.session.load(Ordering::Relaxed);
                        emit_to_active(
                            &self.rt.active_ctx,
                            "state",
                            state_payload(child, &st, detail.as_deref(), reason, &notes),
                        );
                    }
                    start_wgc_if_ready(&self.rt, "WGC capture resumed (sync)");
                } else {
                    match win::child_session_id() {
                        Some(child) => {
                            self.rt.session.store(child as i64, Ordering::SeqCst);
                            self.emit("closed", Some("远程窗口未打开；子会话仍在运行"), None);
                        }
                        None => self.emit("idle", None, None),
                    }
                }
            }
            _ => {}
        }
    }
}

impl Drop for PreviewView {
    fn drop(&mut self) {
        // Keep neo-limbus-viewer alive across page navigation so the child
        // session stays Active and audio keeps playing; only pause WGC while
        // the preview component is unmounted.
        let mut active = self.rt.active_ctx.lock().unwrap_or_else(|e| e.into_inner());
        let is_owner = active
            .as_ref()
            .map(|(id, _)| *id == self.owner_id)
            .unwrap_or(false);
        if is_owner {
            *active = None;
            drop(active);
            self.rt.preview_active.store(false, Ordering::SeqCst);
            stop_wgc(&self.rt.capture, "WGC capture paused (preview unmounted)");
        }
        log("preview component unmounted (viewer kept alive)");
    }
}

pub(crate) fn register(components: &nsh_platform_windows::Components) {
    components.register(
        COMPONENT_NAME,
        std::rc::Rc::new(|ctx: ComponentContext| -> Box<dyn NativeComponent> {
            Box::new(PreviewView::make(ctx))
        }),
    );
}
