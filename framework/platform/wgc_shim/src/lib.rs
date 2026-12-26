//! Native Windows Graphics Capture (WGC) cdylib shim for `neo-limbus-agent`.
//!
//! Built directly on the official `windows` crate using `Direct3D11CaptureFramePool::CreateFreeThreaded`
//! (no `windows-capture` crate, no `DispatcherQueue` message-loop teardown races, no `rayon` thread pool).
//!
//! Stability & performance architecture:
//! - Process-wide singleton `ID3D11Device` + `IDirect3DDevice` with `ID3D10Multithread::SetMultithreadProtected(TRUE)`
//!   and permanent `CoIncrementMTAUsage()` (never tears down COM/WinRT/D3D11 between capture sessions).
//! - `CreateFreeThreaded` delivers frames on the WinRT MTA thread pool with zero Win32 message pump.
//! - Lock-order-safe, race-free teardown: sets `closing` atomic -> `session.Close()` -> removes event tokens ->
//!   `frame_pool.Close()` -> acquires `gpu` lock to release `ID3D11Texture2D` staging texture and RAM buffers.
//! - Reuses a single read-only `D3D11_USAGE_STAGING` texture while active; frees all GPU staging & RAM buffers
//!   immediately upon idle timeout (`IDLE_STOP_MS`) or `nlc_wgc_stop()`.
//! - Transfers frames via recycled `Arc<Vec<u8>>` double-buffering with `Condvar` first-frame wakeup.

#![allow(non_snake_case)]

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

use windows::Foundation::Metadata::ApiInformation;
use windows::Foundation::{TimeSpan, TypedEventHandler};
use windows::Graphics::Capture::{
    Direct3D11CaptureFramePool, GraphicsCaptureItem, GraphicsCaptureSession,
};
use windows::Graphics::DirectX::Direct3D11::IDirect3DDevice;
use windows::Graphics::DirectX::DirectXPixelFormat;
use windows::Graphics::SizeInt32;
use windows::Win32::Foundation::{HMODULE, HWND, POINT, RECT, RPC_E_CHANGED_MODE, S_FALSE};
use windows::Win32::Graphics::Direct3D::{
    D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP, D3D_FEATURE_LEVEL, D3D_FEATURE_LEVEL_11_0,
    D3D_FEATURE_LEVEL_11_1,
};
use windows::Win32::Graphics::Direct3D10::ID3D10Multithread;
use windows::Win32::Graphics::Direct3D11::{
    D3D11_CPU_ACCESS_READ, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAP_READ,
    D3D11_MAPPED_SUBRESOURCE, D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
    D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D,
};
use windows::Win32::Graphics::Dwm::{DWMWA_EXTENDED_FRAME_BOUNDS, DwmGetWindowAttribute};
use windows::Win32::Graphics::Dxgi::Common::{DXGI_FORMAT, DXGI_SAMPLE_DESC};
use windows::Win32::Graphics::Dxgi::IDXGIDevice;
use windows::Win32::Graphics::Gdi::ClientToScreen;
use windows::Win32::System::Com::CoIncrementMTAUsage;
use windows::Win32::System::WinRT::Direct3D11::{
    CreateDirect3D11DeviceFromDXGIDevice, IDirect3DDxgiInterfaceAccess,
};
use windows::Win32::System::WinRT::Graphics::Capture::IGraphicsCaptureItemInterop;
use windows::Win32::System::WinRT::{RO_INIT_MULTITHREADED, RoInitialize};
use windows::Win32::UI::WindowsAndMessaging::{GetClientRect, GetWindowRect, IsIconic, IsWindow};
use windows::core::{HSTRING, IInspectable, Interface};

const MIN_UPDATE_INTERVAL_MS: i64 = 80;
const FIRST_FRAME_WAIT_MS: u64 = 450;
/// Release WGC session, GPU staging texture, and frame buffers after this long without reads.
const IDLE_STOP_MS: u64 = 15_000;

static EPOCH: OnceLock<Instant> = OnceLock::new();
static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);

fn mono_ms() -> u64 {
    EPOCH.get_or_init(Instant::now).elapsed().as_millis() as u64
}

/// Process-wide singleton D3D11 + WinRT device (initialized once, kept alive forever).
struct WgcDevice {
    d3d_device: ID3D11Device,
    d3d_ctx: ID3D11DeviceContext,
    direct3d_device: IDirect3DDevice,
}

// SAFETY: `ID3D10Multithread::SetMultithreadProtected(TRUE)` is enabled at creation,
// and all `d3d_ctx` operations are additionally serialized by per-session `GpuState` mutex.
unsafe impl Send for WgcDevice {}
unsafe impl Sync for WgcDevice {}

static DEVICE: OnceLock<Option<WgcDevice>> = OnceLock::new();

fn ensure_device() -> Option<&'static WgcDevice> {
    DEVICE
        .get_or_init(|| {
            // Keep WinRT MTA alive for the lifetime of the process so FreeThreaded callbacks
            // and COM objects never outlive MTA teardown.
            let _ = unsafe { CoIncrementMTAUsage() };
            if let Err(e) = unsafe { RoInitialize(RO_INIT_MULTITHREADED) } {
                if e.code() != S_FALSE && e.code() != RPC_E_CHANGED_MODE {
                    return None;
                }
            }

            let levels = [D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0];
            let mut d3d_device = None;
            let mut d3d_ctx = None;
            let mut fl = D3D_FEATURE_LEVEL::default();

            let created = unsafe {
                D3D11CreateDevice(
                    None,
                    D3D_DRIVER_TYPE_HARDWARE,
                    HMODULE::default(),
                    D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                    Some(&levels),
                    D3D11_SDK_VERSION,
                    Some(&mut d3d_device),
                    Some(&mut fl),
                    Some(&mut d3d_ctx),
                )
            };
            if created.is_err() {
                let warp = unsafe {
                    D3D11CreateDevice(
                        None,
                        D3D_DRIVER_TYPE_WARP,
                        HMODULE::default(),
                        D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                        Some(&levels),
                        D3D11_SDK_VERSION,
                        Some(&mut d3d_device),
                        Some(&mut fl),
                        Some(&mut d3d_ctx),
                    )
                };
                if warp.is_err() {
                    return None;
                }
            }

            let d3d_device = d3d_device?;
            let d3d_ctx = d3d_ctx?;

            // Enable D3D11 multithread protection so DWM compositor threads and
            // FreeThreaded callbacks can safely share the device.
            if let Ok(mt) = d3d_device.cast::<ID3D10Multithread>() {
                unsafe {
                    let _ = mt.SetMultithreadProtected(true);
                }
            }

            let dxgi_device: IDXGIDevice = d3d_device.cast().ok()?;
            let inspectable = unsafe { CreateDirect3D11DeviceFromDXGIDevice(&dxgi_device).ok()? };
            let direct3d_device: IDirect3DDevice = inspectable.cast().ok()?;

            Some(WgcDevice {
                d3d_device,
                d3d_ctx,
                direct3d_device,
            })
        })
        .as_ref()
}

#[derive(Default)]
struct FrameCache {
    pixels: Option<Arc<Vec<u8>>>,
    spare: Option<Vec<u8>>,
    width: u32,
    height: u32,
    seq: u64,
    closed: bool,
}

struct ReusableStaging {
    tex: ID3D11Texture2D,
    width: u32,
    height: u32,
    format: DXGI_FORMAT,
}

struct GpuState {
    closed: bool,
    pool_size: SizeInt32,
    gpu_staging: Option<ReusableStaging>,
    staging_buf: Vec<u8>,
}

// SAFETY: `ID3D11Texture2D` belongs to the multithread-protected singleton `WgcDevice`
// and is only accessed while holding `SharedState.gpu`.
unsafe impl Send for GpuState {}

struct SharedState {
    id: u64,
    closing: AtomicBool,
    stop_scheduled: AtomicBool,
    last_access_ms: AtomicU64,
    gpu: Mutex<GpuState>,
    cache: Mutex<FrameCache>,
    cvar: Condvar,
}

impl SharedState {
    fn new(id: u64, initial_size: SizeInt32) -> Self {
        Self {
            id,
            closing: AtomicBool::new(false),
            stop_scheduled: AtomicBool::new(false),
            last_access_ms: AtomicU64::new(mono_ms()),
            gpu: Mutex::new(GpuState {
                closed: false,
                pool_size: initial_size,
                gpu_staging: None,
                staging_buf: Vec::new(),
            }),
            cache: Mutex::new(FrameCache::default()),
            cvar: Condvar::new(),
        }
    }

    fn touch(&self) {
        self.last_access_ms.store(mono_ms(), Ordering::Relaxed);
    }

    fn mark_closed_and_schedule_stop(&self) {
        self.closing.store(true, Ordering::Release);
        {
            let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
            cache.closed = true;
            cache.pixels = None;
            cache.spare = None;
            self.cvar.notify_all();
        }
        // Perform WinRT Close() outside the FrameArrived/Closed callback to avoid re-entrancy.
        if !self.stop_scheduled.swap(true, Ordering::AcqRel) {
            let sid = self.id;
            let _ = std::thread::Builder::new()
                .name("wgc-stop".into())
                .stack_size(256 * 1024)
                .spawn(move || stop_session_if_id(sid));
        }
    }
}

struct MapGuard<'a> {
    ctx: &'a ID3D11DeviceContext,
    tex: &'a ID3D11Texture2D,
}

impl Drop for MapGuard<'_> {
    fn drop(&mut self) {
        unsafe {
            self.ctx.Unmap(self.tex, 0);
        }
    }
}

fn ensure_gpu_staging<'a>(
    gpu: &'a mut GpuState,
    device: &ID3D11Device,
    width: u32,
    height: u32,
    format: DXGI_FORMAT,
) -> windows::core::Result<&'a ID3D11Texture2D> {
    let reuse = gpu
        .gpu_staging
        .as_ref()
        .is_some_and(|s| s.width == width && s.height == height && s.format == format);
    if !reuse {
        let desc = D3D11_TEXTURE2D_DESC {
            Width: width,
            Height: height,
            MipLevels: 1,
            ArraySize: 1,
            Format: format,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_STAGING,
            BindFlags: 0,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            MiscFlags: 0,
        };
        let mut tex = None;
        unsafe {
            device.CreateTexture2D(&desc, None, Some(&mut tex))?;
        }
        let tex = tex.expect("CreateTexture2D returned null without error");
        gpu.gpu_staging = Some(ReusableStaging {
            tex,
            width,
            height,
            format,
        });
    }
    Ok(&gpu.gpu_staging.as_ref().unwrap().tex)
}

struct ActiveSession {
    id: u64,
    hwnd: isize,
    state: Arc<SharedState>,
    item: GraphicsCaptureItem,
    frame_pool: Direct3D11CaptureFramePool,
    session: GraphicsCaptureSession,
    frame_token: i64,
    closed_token: i64,
}

// SAFETY: ActiveSession is only ever accessed under `SESSION` mutex; WinRT objects
// are agile / MTA-backed via `CreateFreeThreaded` and `CoIncrementMTAUsage`.
unsafe impl Send for ActiveSession {}

static SESSION: Mutex<Option<ActiveSession>> = Mutex::new(None);

fn teardown_session(old: ActiveSession) {
    // Step 1: Signal callbacks to bail out immediately BEFORE closing WinRT objects
    // (never hold `old.state.gpu` while calling Close() to prevent lock-inversion deadlock).
    old.state.closing.store(true, Ordering::Release);

    // Step 2: Strict Microsoft-documented WGC teardown order:
    // stop session -> detach handlers -> close frame pool.
    let _ = old.session.Close();
    let _ = old.frame_pool.RemoveFrameArrived(old.frame_token);
    let _ = old.item.RemoveClosed(old.closed_token);
    let _ = old.frame_pool.Close();

    // Step 3: Acquire `gpu` lock to synchronize with any callback that entered right before
    // RemoveFrameArrived, then release GPU staging texture and CPU staging buffer immediately.
    {
        let mut gpu = old.state.gpu.lock().unwrap_or_else(|e| e.into_inner());
        gpu.closed = true;
        gpu.gpu_staging = None;
        gpu.staging_buf = Vec::new();
    }

    // Step 4: Wake any waiting consumer and release cached pixel buffers.
    {
        let mut cache = old.state.cache.lock().unwrap_or_else(|e| e.into_inner());
        cache.closed = true;
        cache.pixels = None;
        cache.spare = None;
        old.state.cvar.notify_all();
    }

    drop(old.session);
    drop(old.frame_pool);
    drop(old.item);
}

fn stop_session_slot(slot: &mut Option<ActiveSession>) {
    if let Some(old) = slot.take() {
        teardown_session(old);
    }
}

fn stop_session_if_id(sid: u64) {
    let mut slot = SESSION.lock().unwrap_or_else(|e| e.into_inner());
    if slot.as_ref().is_some_and(|s| s.id == sid) {
        stop_session_slot(&mut slot);
    }
}

fn configure_session_options(session: &GraphicsCaptureSession) {
    let cls = HSTRING::from("Windows.Graphics.Capture.GraphicsCaptureSession");
    if ApiInformation::IsPropertyPresent(&cls, &HSTRING::from("IsCursorCaptureEnabled"))
        .unwrap_or(false)
    {
        let _ = session.SetIsCursorCaptureEnabled(false);
    }
    if ApiInformation::IsPropertyPresent(&cls, &HSTRING::from("IsBorderRequired")).unwrap_or(false)
    {
        let _ = session.SetIsBorderRequired(false);
    }
    if ApiInformation::IsPropertyPresent(&cls, &HSTRING::from("MinUpdateInterval")).unwrap_or(false)
    {
        // TimeSpan is in 100-nanosecond ticks.
        let _ = session.SetMinUpdateInterval(TimeSpan {
            Duration: MIN_UPDATE_INTERVAL_MS * 10_000,
        });
    }
}

fn create_capture_session(hwnd: isize) -> Option<ActiveSession> {
    let dev = ensure_device()?;
    if !GraphicsCaptureSession::IsSupported().unwrap_or(false) {
        return None;
    }

    let interop = windows::core::factory::<GraphicsCaptureItem, IGraphicsCaptureItemInterop>().ok()?;
    let item: GraphicsCaptureItem =
        unsafe { interop.CreateForWindow(HWND(hwnd as *mut c_void)).ok()? };
    let size = item.Size().ok()?;
    if size.Width <= 0 || size.Height <= 0 {
        return None;
    }

    let frame_pool = Direct3D11CaptureFramePool::CreateFreeThreaded(
        &dev.direct3d_device,
        DirectXPixelFormat::B8G8R8A8UIntNormalized,
        1,
        size,
    )
    .ok()?;
    let session = frame_pool.CreateCaptureSession(&item).ok()?;
    configure_session_options(&session);

    let id = NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed);
    let state = Arc::new(SharedState::new(id, size));

    let closed_state = state.clone();
    let closed_token = item
        .Closed(&TypedEventHandler::<GraphicsCaptureItem, IInspectable>::new(
            move |_, _| {
                closed_state.mark_closed_and_schedule_stop();
                Ok(())
            },
        ))
        .ok()?;

    let frame_state = state.clone();
    let frame_token = match frame_pool.FrameArrived(&TypedEventHandler::<
        Direct3D11CaptureFramePool,
        IInspectable,
    >::new(move |pool_opt, _| {
        if frame_state.closing.load(Ordering::Acquire) {
            return Ok(());
        }

        // Check idle timeout before acquiring any GPU frame or performing readbacks.
        let now = mono_ms();
        let last = frame_state.last_access_ms.load(Ordering::Relaxed);
        if now.saturating_sub(last) >= IDLE_STOP_MS {
            frame_state.mark_closed_and_schedule_stop();
            return Ok(());
        }

        let Some(pool) = pool_opt.as_ref() else {
            return Ok(());
        };
        let Some(dev) = ensure_device() else {
            return Ok(());
        };

        let mut gpu = frame_state.gpu.lock().unwrap_or_else(|e| e.into_inner());
        if gpu.closed || frame_state.closing.load(Ordering::Acquire) {
            return Ok(());
        }

        let Ok(frame) = pool.TryGetNextFrame() else {
            return Ok(());
        };
        let Ok(content_size) = frame.ContentSize() else {
            return Ok(());
        };
        if content_size.Width <= 0 || content_size.Height <= 0 {
            return Ok(());
        }

        // Recreate pool on window resize; release old frame first.
        if content_size.Width != gpu.pool_size.Width || content_size.Height != gpu.pool_size.Height
        {
            drop(frame);
            if pool
                .Recreate(
                    &dev.direct3d_device,
                    DirectXPixelFormat::B8G8R8A8UIntNormalized,
                    1,
                    content_size,
                )
                .is_ok()
            {
                gpu.pool_size = content_size;
            }
            return Ok(());
        }

        let Ok(surface) = frame.Surface() else {
            return Ok(());
        };
        let Ok(access) = surface.cast::<IDirect3DDxgiInterfaceAccess>() else {
            return Ok(());
        };
        let Ok(src_tex) = (unsafe { access.GetInterface::<ID3D11Texture2D>() }) else {
            return Ok(());
        };

        let mut desc = D3D11_TEXTURE2D_DESC::default();
        unsafe { src_tex.GetDesc(&mut desc) };
        let w = desc.Width;
        let h = desc.Height;
        if w == 0 || h == 0 {
            return Ok(());
        }
        let row_bytes = (w as usize) * 4;
        let needed = row_bytes * (h as usize);

        let staging_tex = match ensure_gpu_staging(&mut gpu, &dev.d3d_device, w, h, desc.Format) {
            Ok(t) => t.clone(),
            Err(_) => return Ok(()),
        };

        unsafe {
            dev.d3d_ctx.CopyResource(&staging_tex, &src_tex);
        }
        // Release WGC frame texture promptly before CPU memcpy.
        drop(src_tex);
        drop(access);
        drop(surface);
        drop(frame);

        let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
        if unsafe {
            dev.d3d_ctx
                .Map(&staging_tex, 0, D3D11_MAP_READ, 0, Some(&mut mapped))
        }
        .is_err()
        {
            return Ok(());
        }
        let _unmap = MapGuard {
            ctx: &dev.d3d_ctx,
            tex: &staging_tex,
        };

        let pitch = mapped.RowPitch as usize;
        if pitch < row_bytes || mapped.pData.is_null() {
            return Ok(());
        }

        gpu.staging_buf.clear();
        gpu.staging_buf.reserve(needed);
        unsafe {
            gpu.staging_buf.set_len(needed);
            let src_base = mapped.pData as *const u8;
            let dst_base = gpu.staging_buf.as_mut_ptr();
            if pitch == row_bytes {
                std::ptr::copy_nonoverlapping(src_base, dst_base, needed);
            } else {
                for y in 0..h as usize {
                    std::ptr::copy_nonoverlapping(
                        src_base.add(y * pitch),
                        dst_base.add(y * row_bytes),
                        row_bytes,
                    );
                }
            }
        }
        drop(_unmap);

        // Publish into SharedState.cache under nanosecond-length lock.
        let fresh = Arc::new(std::mem::take(&mut gpu.staging_buf));
        let prev = {
            let mut cache = frame_state.cache.lock().unwrap_or_else(|e| e.into_inner());
            if cache.closed {
                return Ok(());
            }
            let prev = cache.pixels.replace(fresh);
            cache.width = w;
            cache.height = h;
            cache.seq = cache.seq.wrapping_add(1);
            if cache.seq == 0 {
                cache.seq = 1;
            }
            if prev.as_ref().is_none_or(|p| Arc::strong_count(p) > 1) {
                if let Some(spare) = cache.spare.take() {
                    gpu.staging_buf = spare;
                }
            }
            frame_state.cvar.notify_all();
            prev
        };
        if gpu.staging_buf.capacity() == 0 {
            if let Some(old_arc) = prev {
                if let Ok(vec) = Arc::try_unwrap(old_arc) {
                    gpu.staging_buf = vec;
                }
            }
        }
        Ok(())
    })) {
        Ok(tok) => tok,
        Err(_) => {
            let _ = item.RemoveClosed(closed_token);
            let _ = frame_pool.Close();
            return None;
        }
    };

    if session.StartCapture().is_err() {
        let _ = session.Close();
        let _ = frame_pool.RemoveFrameArrived(frame_token);
        let _ = item.RemoveClosed(closed_token);
        let _ = frame_pool.Close();
        return None;
    }

    Some(ActiveSession {
        id,
        hwnd,
        state,
        item,
        frame_pool,
        session,
        frame_token,
        closed_token,
    })
}

fn ensure_session(hwnd: isize) -> Option<Arc<SharedState>> {
    if hwnd == 0 || unsafe { !IsWindow(Some(HWND(hwnd as *mut c_void))).as_bool() } {
        return None;
    }
    let mut slot = SESSION.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(existing) = slot.as_ref() {
        if existing.hwnd == hwnd && !existing.state.closing.load(Ordering::Acquire) {
            existing.state.touch();
            return Some(existing.state.clone());
        }
    }
    stop_session_slot(&mut slot);

    let active = create_capture_session(hwnd)?;
    let state = active.state.clone();
    *slot = Some(active);
    Some(state)
}

struct ClientGeometry {
    crop_x: u32,
    crop_y: u32,
    client_w: u32,
    client_h: u32,
}

fn query_client_geometry(hwnd: isize) -> Option<ClientGeometry> {
    let h = HWND(hwnd as *mut c_void);
    let mut client = RECT::default();
    let mut org = POINT::default();
    let mut win = RECT::default();
    let mut dwm = RECT::default();
    unsafe {
        if IsIconic(h).as_bool() {
            return None;
        }
        if GetClientRect(h, &mut client).is_err() || !ClientToScreen(h, &mut org).as_bool() {
            return None;
        }
        if GetWindowRect(h, &mut win).is_err() {
            return None;
        }
        let bounds = if DwmGetWindowAttribute(
            h,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            (&mut dwm as *mut RECT).cast(),
            std::mem::size_of::<RECT>() as u32,
        )
        .is_ok()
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
        Some(ClientGeometry {
            crop_x: (org.x - bounds.left).max(0) as u32,
            crop_y: (org.y - bounds.top).max(0) as u32,
            client_w: cw,
            client_h: ch,
        })
    }
}

fn copy_client_impl(
    hwnd: *mut c_void,
    dst_bgra: *mut u8,
    dst_cap: usize,
    w_out: *mut i32,
    h_out: *mut i32,
    seq_out: *mut u64,
    known_seq: u64,
    wait_ms: u32,
) -> i32 {
    let hwnd_i = hwnd as isize;
    if dst_bgra.is_null() || w_out.is_null() || h_out.is_null() || hwnd_i == 0 {
        return 0;
    }
    let Some(geom) = query_client_geometry(hwnd_i) else {
        return 0;
    };
    let Some(state) = ensure_session(hwnd_i) else {
        return 0;
    };
    state.touch();

    let limit = Duration::from_millis(if wait_ms == 0 {
        FIRST_FRAME_WAIT_MS
    } else {
        wait_ms as u64
    });
    let deadline = Instant::now() + limit;

    let (frame_arc, fw, fh, seq) = {
        let mut guard = state.cache.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if guard.closed {
                return 0;
            }
            if guard.seq > 0 && guard.width > 0 && guard.height > 0 {
                if let Some(ref pix) = guard.pixels {
                    let cw = geom.client_w.min(guard.width.saturating_sub(geom.crop_x));
                    let ch = geom.client_h.min(guard.height.saturating_sub(geom.crop_y));
                    if cw == 0 || ch == 0 {
                        return 0;
                    }
                    if known_seq != 0 && guard.seq == known_seq {
                        unsafe {
                            *w_out = cw as i32;
                            *h_out = ch as i32;
                            if !seq_out.is_null() {
                                *seq_out = guard.seq;
                            }
                        }
                        return 2;
                    }
                    break (pix.clone(), guard.width, guard.height, guard.seq);
                }
            }
            let now = Instant::now();
            if now >= deadline {
                return 0;
            }
            let (next_guard, wait_res) = state
                .cvar
                .wait_timeout(guard, deadline.saturating_duration_since(now))
                .unwrap_or_else(|e| e.into_inner());
            guard = next_guard;
            if wait_res.timed_out() && (guard.seq == 0 || guard.pixels.is_none()) {
                return 0;
            }
        }
    };

    let cw = geom.client_w.min(fw.saturating_sub(geom.crop_x));
    let ch = geom.client_h.min(fh.saturating_sub(geom.crop_y));
    let needed = (cw as usize) * (ch as usize) * 4;
    if cw == 0 || ch == 0 || dst_cap < needed || frame_arc.len() < (fw as usize) * (fh as usize) * 4
    {
        return 0;
    }

    let dst = unsafe { std::slice::from_raw_parts_mut(dst_bgra, needed) };
    let src_stride = (fw as usize) * 4;
    let dst_stride = (cw as usize) * 4;
    if geom.crop_x == 0 && geom.crop_y == 0 && cw == fw && ch == fh {
        dst.copy_from_slice(&frame_arc[..needed]);
    } else {
        for y in 0..ch as usize {
            let s_off = (geom.crop_y as usize + y) * src_stride + (geom.crop_x as usize) * 4;
            let d_off = y * dst_stride;
            dst[d_off..d_off + dst_stride]
                .copy_from_slice(&frame_arc[s_off..s_off + dst_stride]);
        }
    }

    if let Ok(vec) = Arc::try_unwrap(frame_arc) {
        let mut guard = state.cache.lock().unwrap_or_else(|e| e.into_inner());
        if !guard.closed && guard.spare.is_none() {
            guard.spare = Some(vec);
        }
    }

    unsafe {
        *w_out = cw as i32;
        *h_out = ch as i32;
        if !seq_out.is_null() {
            *seq_out = seq;
        }
    }
    1
}

/// Starts or refreshes the persistent WGC session for `hwnd`.
/// Returns 1 on success, 0 on failure.
#[unsafe(no_mangle)]
pub extern "C" fn nlc_wgc_start(hwnd: *mut c_void) -> i32 {
    if query_client_geometry(hwnd as isize).is_none() {
        return 0;
    }
    if ensure_session(hwnd as isize).is_some() {
        1
    } else {
        0
    }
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
    copy_client_impl(hwnd, dst_bgra, dst_cap, w_out, h_out, seq_out, 0, wait_ms)
}

/// Same as `nlc_wgc_copy_client_bgra`, but returns 2 without copying pixels
/// when `known_seq != 0` and the latest cached frame sequence matches it.
#[unsafe(no_mangle)]
pub extern "C" fn nlc_wgc_copy_client_bgra_if_newer(
    hwnd: *mut c_void,
    dst_bgra: *mut u8,
    dst_cap: usize,
    w_out: *mut i32,
    h_out: *mut i32,
    seq_out: *mut u64,
    known_seq: u64,
    wait_ms: u32,
) -> i32 {
    copy_client_impl(
        hwnd, dst_bgra, dst_cap, w_out, h_out, seq_out, known_seq, wait_ms,
    )
}

/// Stops any active WGC capture session and frees GPU staging & RAM frame buffers.
#[unsafe(no_mangle)]
pub extern "C" fn nlc_wgc_stop() {
    let mut slot = SESSION.lock().unwrap_or_else(|e| e.into_inner());
    stop_session_slot(&mut slot);
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetShellWindow};

    #[test]
    fn stress_100_start_capture_stop_cycles() {
        let mut hwnd = unsafe { GetForegroundWindow() };
        if hwnd.0.is_null() || query_client_geometry(hwnd.0 as isize).is_none() {
            hwnd = unsafe { GetShellWindow() };
        }
        assert!(!hwnd.0.is_null(), "need a visible window for WGC stress test");
        let geom = query_client_geometry(hwnd.0 as isize).expect("valid window geometry");
        let mut buf = vec![0u8; (geom.client_w as usize) * (geom.client_h as usize) * 4 + 4096];

        let mut ok_frames = 0usize;
        let mut unchanged_hits = 0usize;
        for _ in 0..100 {
            let mut w = 0i32;
            let mut h = 0i32;
            let mut seq = 0u64;
            let rc = nlc_wgc_copy_client_bgra_if_newer(
                hwnd.0,
                buf.as_mut_ptr(),
                buf.len(),
                &mut w,
                &mut h,
                &mut seq,
                0,
                1000,
            );
            assert_eq!(rc, 1, "expected fresh WGC frame");
            assert!(w > 0 && h > 0 && seq > 0);
            ok_frames += 1;

            // Immediate second call with known_seq should return 2 (unchanged) without copying.
            let mut w2 = 0i32;
            let mut h2 = 0i32;
            let mut seq2 = 0u64;
            let rc2 = nlc_wgc_copy_client_bgra_if_newer(
                hwnd.0,
                buf.as_mut_ptr(),
                buf.len(),
                &mut w2,
                &mut h2,
                &mut seq2,
                seq,
                200,
            );
            if rc2 == 2 {
                unchanged_hits += 1;
            }
            nlc_wgc_stop();
        }
        eprintln!(
            "WGC stress test PASS: {ok_frames}/100 cycles captured, {unchanged_hits} unchanged skips, 0 crashes"
        );
    }
}
