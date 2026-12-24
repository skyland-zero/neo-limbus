//! `neo-aalc.session`: a native NSH component embedding the Windows Remote
//! Desktop ActiveX control (`MsRdpClient9NotSafeForScripting`) in child-session
//! mode, with the child desktop fixed at 1920x1080.
//!
//! On Windows 11 NSH's main window has `WS_EX_NOREDIRECTIONBITMAP`, so child
//! HWNDs are not composited. `NativeComponent::window` returns a click-through
//! anchor child that NSH lays out; the RDP control is an owned top-level popup
//! positioned and clipped over the anchor's reported placement.

use std::cell::{Cell, RefCell};
use std::ffi::c_void;
use std::io::Write as _;
use std::ptr;
use std::sync::OnceLock;
use std::time::Instant;

use nsh_core::FocusDirection;
use nsh_platform_windows::windows::Win32::Foundation::{COLORREF, HWND, HINSTANCE, LPARAM, LRESULT, POINT, WPARAM};
use nsh_platform_windows::windows::Win32::Graphics::Gdi::{
    ClientToScreen, CreateRoundRectRgn, DeleteObject, HBRUSH, HRGN, SetWindowRgn,
};
use nsh_platform_windows::windows::Win32::System::LibraryLoader::{
    GetModuleHandleW, GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use nsh_platform_windows::windows::Win32::UI::Input::KeyboardAndMouse::{EnableWindow, SetFocus};
use nsh_platform_windows::windows::Win32::UI::Shell::{
    DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass,
};
use nsh_platform_windows::windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, GWLP_HWNDPARENT, GWLP_USERDATA, GetParent, GetWindowLongPtrW,
    HCURSOR, HICON, IsIconic, IsWindowVisible, KillTimer, LWA_ALPHA, RegisterClassExW, SW_HIDE, SW_SHOWNA, SWP_NOACTIVATE,
    SWP_NOZORDER, SWP_SHOWWINDOW, SetLayeredWindowAttributes, SetTimer, SetWindowLongPtrW, SetWindowPos, ShowWindow,
    WM_CLOSE, WM_DESTROY, WM_SHOWWINDOW, WM_SIZE, WM_TIMER, WM_WINDOWPOSCHANGED, WNDCLASSEXW, WNDCLASS_STYLES,
    WS_CLIPCHILDREN, WS_CLIPSIBLINGS,
    WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TRANSPARENT, WS_POPUP,
};
use nsh_platform_windows::windows::core::{PCWSTR, w};
use nsh_platform_windows::{ComponentContext, Components, NativeComponent, WindowPlacement};
use serde_json::{Value as JsonValue, json};

use crate::win::{self, Dispatch, ExtendedSettings, Variant};

pub const COMPONENT_NAME: &str = "neo-aalc.session";

const DESKTOP_WIDTH: i32 = 1920;
const DESKTOP_HEIGHT: i32 = 1080;

/// RDP ActiveX controls, newest first: MsRdpClient9NotSafeForScripting (v10),
/// then MsRdpClient10NotSafeForScripting (v11).
const RDP_CLSIDS: [&str; 2] = [
    "{8B918B82-7985-4C24-89DF-C33AD2BBFBCD}",
    "{A0C63C30-F08D-4AB4-907C-34905D770C7D}",
];
const ATL_WINDOW_CLASS: &str = "AtlAxWin";
const PUMP_TIMER_ID: usize = 1;
const PUMP_INTERVAL_MS: u32 = 250;
const OWNER_SUBCLASS_ID: usize = 0x4e45_4f41;

/// Appends a diagnostic line to `%TEMP%\neo-aalc.log` and stderr.
fn log(msg: &str) {
    eprintln!("[neo-aalc] {msg}");
    let path = std::env::temp_dir().join("neo-aalc.log");
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(f, "{msg}");
    }
}

fn default_child_user() -> String {
    let computer = std::env::var("COMPUTERNAME").unwrap_or_default();
    if computer.is_empty() {
        ".\\aalc".to_owned()
    } else {
        format!("{computer}\\aalc")
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

type AtlAxWinInitFn = unsafe extern "system" fn() -> i32;
type AtlAxGetControlFn = unsafe extern "system" fn(*mut c_void, *mut *mut c_void) -> i32;

#[derive(Clone, Copy)]
struct AtlFns {
    init: AtlAxWinInitFn,
    get_control: AtlAxGetControlFn,
}

fn atl_fns() -> Option<AtlFns> {
    static ATL: OnceLock<Option<AtlFns>> = OnceLock::new();
    *ATL.get_or_init(|| unsafe {
        let lib = LoadLibraryExW(w!("atl.dll"), None, LOAD_LIBRARY_SEARCH_SYSTEM32).ok()?;
        let init = GetProcAddress(lib, nsh_platform_windows::windows::core::s!("AtlAxWinInit"))?;
        let get = GetProcAddress(lib, nsh_platform_windows::windows::core::s!("AtlAxGetControl"))?;
        Some(AtlFns {
            init: std::mem::transmute::<_, AtlAxWinInitFn>(init),
            get_control: std::mem::transmute::<_, AtlAxGetControlFn>(get),
        })
    })
}

fn module_instance() -> HINSTANCE {
    static HINST: OnceLock<isize> = OnceLock::new();
    let raw = *HINST.get_or_init(|| unsafe {
        GetModuleHandleW(None).map(|h| h.0 as isize).unwrap_or(0)
    });
    HINSTANCE(raw as *mut c_void)
}

fn wide_pcwstr(s: &str) -> Vec<u16> {
    win::wide(s)
}

fn register_pump_class() -> bool {
    static REGISTERED: OnceLock<bool> = OnceLock::new();
    *REGISTERED.get_or_init(|| unsafe {
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: WNDCLASS_STYLES(0),
            lpfnWndProc: Some(pump_wndproc),
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: module_instance(),
            hIcon: HICON(ptr::null_mut()),
            hCursor: HCURSOR(ptr::null_mut()),
            hbrBackground: HBRUSH(ptr::null_mut()),
            lpszMenuName: PCWSTR::null(),
            lpszClassName: w!("NeoAalcSessionPump"),
            hIconSm: HICON(ptr::null_mut()),
        };
        RegisterClassExW(&wc) != 0
    })
}

fn create_pump_window() -> Option<HWND> {
    if !register_pump_class() {
        return None;
    }
    unsafe {
        CreateWindowExW(
            WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
            w!("NeoAalcSessionPump"),
            w!("neo-aalc session pump"),
            WS_POPUP,
            0,
            0,
            0,
            0,
            None,
            None,
            Some(module_instance()),
            None,
        )
        .ok()
    }
}

/// A hidden, click-through child window NSH can adopt and lay out. NSH's
/// main window has `WS_EX_NOREDIRECTIONBITMAP` on Windows 11, which means
/// child HWNDs (including the RDP ActiveX control) are never composited.
/// Instead of giving NSH the RDP window, we give it this anchor: NSH moves
/// and clips it with the view and reports its placement (`window_placed`),
/// and the RDP control lives in a top-level popup owned by the NSH window,
/// positioned over the anchor's on-screen rectangle.
unsafe extern "system" fn anchor_wndproc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
}

fn anchor_window() -> Option<HWND> {
    static REGISTERED: OnceLock<bool> = OnceLock::new();
    let registered = *REGISTERED.get_or_init(|| unsafe {
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: WNDCLASS_STYLES(0),
            lpfnWndProc: Some(anchor_wndproc),
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: module_instance(),
            hIcon: HICON(ptr::null_mut()),
            hCursor: HCURSOR(ptr::null_mut()),
            hbrBackground: HBRUSH(ptr::null_mut()),
            lpszMenuName: PCWSTR::null(),
            lpszClassName: w!("NeoAalcStageAnchor"),
            hIconSm: HICON(ptr::null_mut()),
        };
        RegisterClassExW(&wc) != 0
    });
    if !registered {
        return None;
    }
    unsafe {
        let hwnd = CreateWindowExW(
            WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW,
            w!("NeoAalcStageAnchor"),
            w!("neo-aalc stage anchor"),
            WS_POPUP | WS_CLIPSIBLINGS,
            0,
            0,
            4,
            4,
            None,
            None,
            Some(module_instance()),
            None,
        )
        .ok()?;
        let _ = SetLayeredWindowAttributes(hwnd, COLORREF(0), 0, LWA_ALPHA);
        Some(hwnd)
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Stage {
    Idle,
    Connecting,
    LoggingIn,
    Connected,
    Disconnected,
}

struct State {
    view_only: bool,
    suspended: bool,
    stage: Stage,
    stage_since: Instant,
    stuck_logged: bool,
    /// `Connected` became non-zero since `Connect()` was called; before that
    /// `Connected == 0` is the idle value, not a disconnect.
    seen_nonzero: bool,
    /// The in-flight attempt was started with `UserName`/`ClearTextPassword`.
    used_credentials: bool,
    /// Credentials requested while a connection attempt was in flight: the
    /// control is disconnected first, then connected again with these.
    pending_creds: Option<(Option<String>, Option<String>)>,
    child: Option<u32>,
    notes: String,
}

struct SessionView {
    ctx: ComponentContext,
    /// The RDP ActiveX control and its interfaces. Recreated on every
    /// connect attempt: a fresh control auto-unlocks a locked child session
    /// with the given credentials, while a reused control does not.
    control: RefCell<Option<Control>>,
    /// Child of the NSH window, invisible and click-through: NSH lays it out
    /// and reports where the stage is.
    anchor: HWND,
    pump: Option<HWND>,
    /// The NSH top-level window owning the overlay popup (found from the
    /// anchor's parent after adoption); its subclass repositions the overlay
    /// when the NSH window moves.
    owner: Cell<HWND>,
    placed: Cell<Option<WindowPlacement>>,
    overlay_shown: Cell<bool>,
    overlay_last: Cell<Option<(i32, i32, i32, i32, i32)>>,
    state: RefCell<State>,
}

/// One lifetime of the RDP ActiveX control window: everything created for a
/// connect attempt. Dropping it disconnects, releases the COM interfaces and
/// destroys the control window.
struct Control {
    ax: HWND,
    disp: Dispatch,
    ext: ExtendedSettings,
    adv: Option<Dispatch>,
}

impl Drop for Control {
    fn drop(&mut self) {
        let _ = self.disp.call("Disconnect");
        // Never DestroyWindow the ActiveX control window in-process: doing so
        // crashes the NSH host with 0xc000041d inside the RDP control's RPC
        // thread (RPC_S_CALL_CANCELLED). Detach it from its owner and hide it
        // instead; the window is reclaimed when the process exits. This is
        // also why a fresh control is made for each connect attempt.
        unsafe {
            let _ = SetWindowLongPtrW(self.ax, GWLP_HWNDPARENT, 0);
            let _ = ShowWindow(self.ax, SW_HIDE);
        }
        if let Some(mut adv) = self.adv {
            adv.release();
        }
        let mut disp = self.disp;
        disp.release();
        let mut ext = self.ext;
        ext.release();
        log("RDP control retired (window hidden until process exit)");
    }
}

/// What the component shows when the RDP control could not be created: a
/// plain child window with the reason, so the user sees it in the stage area.
struct FailureView {
    hwnd: HWND,
}

impl Drop for FailureView {
    fn drop(&mut self) {
        unsafe {
            let _ = DestroyWindow(self.hwnd);
        }
    }
}

impl NativeComponent for FailureView {
    fn window(&self) -> Option<HWND> {
        Some(self.hwnd)
    }
    fn set_prop(&mut self, _name: &str, _value: Option<&JsonValue>) {}
}

fn failure_view(reason: String) -> Box<dyn NativeComponent> {
    log(&format!("session view unavailable: {reason}"));
    let text = wide_pcwstr(&format!("RDP 视图创建失败:\n{reason}"));
    let hwnd = unsafe {
        CreateWindowExW(
            WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
            w!("STATIC"),
            PCWSTR(text.as_ptr()),
            WS_POPUP,
            0,
            0,
            960,
            540,
            None,
            None,
            Some(module_instance()),
            None,
        )
    };
    match hwnd {
        Ok(h) => Box::new(FailureView { hwnd: h }),
        Err(e) => {
            log(&format!("could not create failure window either: {e}"));
            Box::new(NoopView)
        }
    }
}

struct NoopView;
impl NativeComponent for NoopView {
    fn set_prop(&mut self, _name: &str, _value: Option<&JsonValue>) {}
}

fn put_prop(disp: &Dispatch, name: &str, value: Variant, log: &mut Vec<String>) {
    if let Err(hr) = disp.put(name, value) {
        log.push(format!("{name} hr=0x{:08X}", hr as u32));
    }
}

fn put_bool(disp: &Dispatch, name: &str, value: bool, log: &mut Vec<String>) {
    put_prop(disp, name, Variant::bool(value), log);
}

fn put_i4(disp: &Dispatch, name: &str, value: i32, log: &mut Vec<String>) {
    put_prop(disp, name, Variant::i4(value), log);
}

fn put_bstr(disp: &Dispatch, name: &str, value: &str, log: &mut Vec<String>) {
    put_prop(disp, name, Variant::bstr(value), log);
}

/// Creates a fresh RDP ActiveX control window and applies the static
/// configuration (server, 1920x1080 desktop, child-session mode, no prompts).
/// Returns the control and any non-fatal setup notes.
fn create_control() -> Result<(Control, String), String> {
    let fns = atl_fns().ok_or_else(|| "无法加载 atl.dll 的 AtlAxWinInit / AtlAxGetControl".to_owned())?;
    if unsafe { (fns.init)() } == 0 {
        return Err("AtlAxWinInit() 失败".to_owned());
    }

    let class_w = wide_pcwstr(ATL_WINDOW_CLASS);
    let mut last_err = String::new();
    let mut made: Option<(HWND, *mut c_void)> = None;
    for clsid in RDP_CLSIDS {
        let cls_w = wide_pcwstr(clsid);
        let res = unsafe {
            CreateWindowExW(
                WS_EX_TOOLWINDOW,
                PCWSTR(class_w.as_ptr()),
                PCWSTR(cls_w.as_ptr()),
                WS_POPUP | WS_CLIPCHILDREN,
                0,
                0,
                DESKTOP_WIDTH,
                DESKTOP_HEIGHT,
                None,
                None,
                Some(module_instance()),
                None,
            )
        };
        let ax = match res {
            Ok(h) => h,
            Err(e) => {
                last_err = format!("CreateWindowExW(AtlAxWin {clsid}): {e}");
                continue;
            }
        };
        let mut unk: *mut c_void = ptr::null_mut();
        let hr = unsafe { (fns.get_control)(ax.0, &mut unk) };
        if hr >= 0 && !unk.is_null() {
            log(&format!("RDP control created: {clsid} hwnd=0x{:X}", ax.0 as usize));
            made = Some((ax, unk));
            break;
        }
        last_err = format!("AtlAxGetControl({clsid}) hr=0x{:08X}", hr as u32);
        unsafe {
            let _ = DestroyWindow(ax);
        }
    }
    let (ax, unk) =
        made.ok_or_else(|| if last_err.is_empty() { "RDP ActiveX 创建失败".to_owned() } else { last_err })?;

    let disp = match unsafe { Dispatch::from_unknown(unk) } {
        Ok(d) => d,
        Err(hr) => {
            unsafe {
                win::release_com(unk);
                let _ = DestroyWindow(ax);
            }
            return Err(format!("QueryInterface(IDispatch) hr=0x{:08X}", hr as u32));
        }
    };

    // Non-scriptable interfaces: stop the control from opening the modal
    // Windows Security prompt (it disables the whole NSH window, making our
    // own credential overlay unreachable). We want a clean disconnect
    // instead, so the UI can offer the in-app credential form.
    for (label, iid, slot) in [
        ("IMsRdpClientNonScriptable3.PromptForCredentials", &win::IID_IMSRDP_CLIENT_NON_SCRIPTABLE3, 19usize),
        ("IMsRdpClientNonScriptable5.AllowPromptingForCredentials", &win::IID_IMSRDP_CLIENT_NON_SCRIPTABLE5, 63usize),
    ] {
        match unsafe { win::put_interface_bool(unk, iid, slot, false) } {
            Ok(()) => log(&format!("{label} = false")),
            Err(hr) => log(&format!("{label} failed hr=0x{:08X}", hr as u32)),
        }
    }
    let ext = match unsafe { ExtendedSettings::from_unknown(unk) } {
        Ok(e) => e,
        Err(hr) => {
            unsafe {
                win::release_com(unk);
                let _ = DestroyWindow(ax);
            }
            let mut d = disp;
            d.release();
            return Err(format!("QueryInterface(IMsRdpExtendedSettings) hr=0x{:08X}", hr as u32));
        }
    };
    unsafe { win::release_com(unk) };

    let mut notes: Vec<String> = Vec::new();

    // Control properties (IDispatch by name).
    put_bstr(&disp, "Server", "localhost", &mut notes);
    put_i4(&disp, "DesktopWidth", DESKTOP_WIDTH, &mut notes);
    put_i4(&disp, "DesktopHeight", DESKTOP_HEIGHT, &mut notes);
    put_i4(&disp, "ColorDepth", 32, &mut notes);
    let adv = disp.get_dispatch(&["AdvancedSettings9", "AdvancedSettings8", "AdvancedSettings7"]);
    if let Some(a) = adv {
        put_bool(&a, "EnableCredSspSupport", true, &mut notes);
        put_i4(&a, "AuthenticationLevel", 0, &mut notes);
        put_bool(&a, "SmartSizing", true, &mut notes);
        put_bool(&a, "RedirectDrives", false, &mut notes);
        put_bool(&a, "RedirectPrinters", false, &mut notes);
        put_bool(&a, "RedirectClipboard", false, &mut notes);
        put_bool(&a, "EnableAutoReconnect", false, &mut notes);
        put_i4(&a, "MaxReconnectAttempts", 0, &mut notes);
    } else {
        notes.push("AdvancedSettings? missing".to_owned());
    }

    if let Some(mut sec) = disp.get_dispatch(&["SecuredSettings3", "SecuredSettings2"]) {
        put_i4(&sec, "KeyboardHookMode", 1, &mut notes);
        sec.release();
    } else {
        notes.push("SecuredSettings? missing".to_owned());
    }

    // Extended settings (vtable-only interface).
    let mut ext_put = |name: &str, value: Variant| {
        if let Err(hr) = ext.put(name, value) {
            notes.push(format!("ext {name} hr=0x{:08X}", hr as u32));
        }
    };
    ext_put("ConnectToChildSession", Variant::bool(true));
    ext_put("IgnoreServerGeneratedMouseMoves", Variant::bool(true));
    drop(ext_put);

    // Read back the child-session switch: without it Connect() would dial a
    // remote server at localhost instead of creating a child session.
    match ext.get("ConnectToChildSession") {
        Ok(mut v) => {
            let on = v.as_i32().unwrap_or(0) != 0;
            unsafe { v.clear() };
            log(&format!("ConnectToChildSession read back: {on}"));
            if !on {
                notes.push("ConnectToChildSession=false after put".to_owned());
            }
        }
        Err(hr) => notes.push(format!("get ConnectToChildSession hr=0x{:08X}", hr as u32)),
    }

    if !notes.is_empty() {
        log(&format!("setup notes: {}", notes.join("; ")));
    }

    Ok((
        Control {
            ax,
            disp,
            ext,
            adv,
        },
        notes.join("; "),
    ))
}

impl SessionView {
    fn make(ctx: ComponentContext) -> Result<Box<SessionView>, String> {
        match win::ensure_localhost_rdp_cert_trusted() {
            Ok(digest) => log(&format!("localhost RDP CertHash trusted: {}", hex(&digest))),
            Err(e) => log(&format!("localhost RDP CertHash trust failed: {e}")),
        }
        log(&format!(
            "make: child_sessions_enabled={} child_id={:?}",
            win::child_sessions_enabled(),
            win::child_session_id()
        ));
        // A hidden message-only-ish top-level window: its WM_TIMER runs on the
        // NSH UI thread (the STA the control lives in) and polls RDP state.
        let pump = create_pump_window();
        let anchor = match anchor_window() {
            Some(h) => h,
            None => return Err("无法创建舞台占位窗口（NeoAalcStageAnchor）".to_owned()),
        };

        let (control, notes_text) = create_control()?;
        let ax = control.ax;

        let view = Box::new(SessionView {
            ctx,
            control: RefCell::new(Some(control)),
            anchor,
            pump,
            owner: Cell::new(HWND(ptr::null_mut())),
            placed: Cell::new(None),
            overlay_shown: Cell::new(false),
            overlay_last: Cell::new(None),
            state: RefCell::new(State {
                view_only: true,
                suspended: false,
                stage: Stage::Idle,
                stage_since: Instant::now(),
                stuck_logged: false,
                seen_nonzero: false,
                used_credentials: false,
                pending_creds: None,
                child: None,
                notes: notes_text,
            }),
        });

        if let Some(pump) = pump {
            unsafe {
                SetWindowLongPtrW(pump, GWLP_USERDATA, &*view as *const SessionView as isize);
            }
            let _ = unsafe { SetTimer(Some(pump), PUMP_TIMER_ID, PUMP_INTERVAL_MS, None) };
        }
        // Start view-only: input to the RDP control is disabled until the
        // user turns on manual mode (the prop `viewOnly` confirms this).
        unsafe {
            let _ = EnableWindow(ax, false);
        }
        log(&format!("session view ready: ax=0x{:X} pump={:?}", ax.0 as usize, pump.map(|h| h.0 as usize)));

        Ok(view)
    }

    fn emit_state(&self, state: &str, detail: Option<String>) {
        let payload = {
            let st = self.state.borrow();
            json!({
                "state": state,
                "detail": detail,
                "session": st.child,
                "notes": st.notes,
                "width": DESKTOP_WIDTH,
                "height": DESKTOP_HEIGHT,
                "signInName": default_child_user(),
            })
        };
        self.ctx.emit("state", payload);
    }

    fn ax(&self) -> Option<HWND> {
        self.control.borrow().as_ref().map(|c| c.ax)
    }

    fn ifaces(&self) -> Option<(Dispatch, ExtendedSettings, Option<Dispatch>)> {
        self.control.borrow().as_ref().map(|c| (c.disp, c.ext, c.adv))
    }

    fn apply_view_only(&self) {
        let on = self.state.borrow().view_only;
        if let Some(ax) = self.ax() {
            unsafe {
                let _ = EnableWindow(ax, !on);
            }
        }
    }

    fn apply_suspended(&self) {
        self.sync_overlay();
    }

    /// Before the NSH window is destroyed: un-own and hide the RDP popup so
    /// Windows does not destroy the ActiveX control window along with its
    /// owner (`DestroyWindow` on it crashes the host inside the control's RPC
    /// thread). It is reclaimed at process exit instead.
    fn detach_overlay(&self) {
        if let Some(ax) = self.ax() {
            unsafe {
                let _ = SetWindowLongPtrW(ax, GWLP_HWNDPARENT, 0);
                let _ = ShowWindow(ax, SW_HIDE);
            }
        }
        self.overlay_shown.set(false);
        self.overlay_last.set(None);
    }

    fn hide_overlay(&self) {
        if self.overlay_shown.replace(false) {
            self.overlay_last.set(None);
            if let Some(ax) = self.ax() {
                unsafe {
                    let _ = ShowWindow(ax, SW_HIDE);
                }
            }
        }
    }

    /// Places the RDP popup over the anchor's on-screen rectangle and keeps
    /// its rounded clip. Called from `window_placed`, prop changes, and the
    /// NSH window's subclass (when the NSH window moves, resizes or shows).
    fn sync_overlay(&self) {
        let Some(p) = self.placed.get() else {
            self.hide_overlay();
            return;
        };
        let owner = self.owner.get();
        if owner.0.is_null() || self.state.borrow().suspended {
            self.hide_overlay();
            return;
        }
        let Some(ax) = self.ax() else {
            self.hide_overlay();
            return;
        };
        let w = p.visible.right - p.visible.left;
        let h = p.visible.bottom - p.visible.top;
        if w <= 0 || h <= 0 {
            self.hide_overlay();
            return;
        }
        unsafe {
            if !IsWindowVisible(owner).as_bool() || IsIconic(owner).as_bool() {
                self.hide_overlay();
                return;
            }
            let mut origin = POINT { x: 0, y: 0 };
            if !ClientToScreen(owner, &mut origin).as_bool() {
                self.hide_overlay();
                return;
            }
            let x = origin.x + p.visible.left;
            let y = origin.y + p.visible.top;
            let r = p.radius.max(0).min(w / 2).min(h / 2);
            let key = (x, y, w, h, r);
            let was_shown = self.overlay_shown.get();
            if was_shown && self.overlay_last.get() == Some(key) {
                return;
            }
            let _ = SetWindowPos(
                ax,
                None,
                x,
                y,
                w,
                h,
                SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW,
            );
            if r > 0 {
                let rgn: HRGN = CreateRoundRectRgn(0, 0, w + 1, h + 1, r * 2, r * 2);
                if !rgn.0.is_null() && SetWindowRgn(ax, Some(rgn), true) == 0 {
                    let _ = DeleteObject(rgn.into());
                }
            } else {
                let _ = SetWindowRgn(ax, None, true);
            }
            if !was_shown {
                let _ = ShowWindow(ax, SW_SHOWNA);
            }
            self.overlay_shown.set(true);
            self.overlay_last.set(Some(key));
        }
    }

    fn connect(&self, user: Option<&str>, password: Option<&str>) {
        let stage = self.state.borrow().stage;
        if matches!(stage, Stage::Connecting | Stage::LoggingIn | Stage::Connected) {
            // Already connecting/connected (possibly waiting on the Windows
            // Security prompt): disconnect first, then connect again with
            // these credentials once the control reports it is disconnected.
            log(&format!(
                "connect(credentials={}) while stage={stage:?}: disconnecting first",
                user.is_some() || password.is_some()
            ));
            self.state.borrow_mut().pending_creds = Some((user.map(str::to_owned), password.map(str::to_owned)));
            if let Some((disp, _, _)) = self.ifaces() {
                let hr = disp.call("Disconnect");
                log(&format!("Disconnect() before reconnect hr={hr:?}"));
            }
            return;
        }
        self.begin_connect(user, password);
    }

    fn begin_connect(&self, user: Option<&str>, password: Option<&str>) {
        match win::ensure_localhost_rdp_cert_trusted() {
            Ok(digest) => log(&format!("CertHash trusted (at connect): {}", hex(&digest))),
            Err(e) => log(&format!("CertHash trust failed (at connect): {e}")),
        }
        let mut notes: Vec<String> = Vec::new();
        let user_trim = user.map(str::trim).filter(|s| !s.is_empty());
        let (domain, name) = match user_trim {
            Some(u) => match u.split_once('\\') {
                Some((d, n)) => (Some(d), n),
                None => (None, u),
            },
            None => (None, ""),
        };
        // Preflight: check the password against the local Windows logon
        // verifier before starting RDP. The child-session server checks the same
        // credentials, so this separates "wrong password / local cached
        // Microsoft-account password out of sync" from an RDP-level failure.
        if let (Some(p), false) = (password, name.is_empty()) {
            let chars = p.chars().count();
            log(&format!(
                "password shape: len={chars} ascii={} has_whitespace={}",
                p.is_ascii(),
                p.chars().any(char::is_whitespace)
            ));
            match win::check_logon(name, domain, p) {
                Ok(()) => log("local logon preflight: ok"),
                Err(code) => {
                    log(&format!("local logon preflight failed: win32={code}"));
                    let detail = match code {
                        1326 => "本机 Windows 不接受这组用户名/密码（Win32 1326）：请检查用户名和密码；微软账户需确认这台电脑缓存的密码与当前密码一致（可先用该账户在本机登录一次同步）。".to_owned(),
                        1330 => "账户密码已过期，需要修改密码（Win32 1330）".to_owned(),
                        1909 => "账户已被锁定，请等 10 分钟后再试（Win32 1909）".to_owned(),
                        other => format!("本机 Windows 凭据校验失败（Win32 {other}）"),
                    };
                    {
                        let mut st = self.state.borrow_mut();
                        st.stage = Stage::Disconnected;
                        st.stage_since = Instant::now();
                        st.child = None;
                        st.notes = format!("local logon check: Win32 {code}");
                    }
                    self.emit_state("error", Some(detail));
                    return;
                }
            }
        }
        // Every connect attempt uses a fresh control (see `Control`): one that
        // was disconnected is dropped when disconnecting, so here it is
        // normally `None`. A fresh control also unlocks a locked session.
        let (disp, ext, adv) = match self.ifaces() {
            Some(v) => v,
            None => match create_control() {
                Ok((control, created_notes)) => {
                    let ax = control.ax;
                    let owner = self.owner.get();
                    if !owner.0.is_null() {
                        unsafe {
                            let _ = SetWindowLongPtrW(ax, GWLP_HWNDPARENT, owner.0 as isize);
                        }
                    }
                    let view_only = self.state.borrow().view_only;
                    unsafe {
                        let _ = EnableWindow(ax, !view_only);
                    }
                    self.control.replace(Some(control));
                    self.overlay_last.set(None);
                    self.overlay_shown.set(false);
                    if !created_notes.is_empty() {
                        notes.push(format!("control: {created_notes}"));
                    }
                    self.sync_overlay();
                    let c = self.control.borrow();
                    let c = c.as_ref().expect("control just stored");
                    (c.disp, c.ext, c.adv)
                }
                Err(e) => {
                    log(&format!("create control for connect failed: {e}"));
                    {
                        let mut st = self.state.borrow_mut();
                        st.stage = Stage::Disconnected;
                        st.stage_since = Instant::now();
                        st.child = None;
                        st.notes = format!("RDP control: {e}");
                    }
                    self.emit_state("error", Some(format!("无法创建 RDP 控件：{e}")));
                    return;
                }
            },
        };
        if let Some(u) = user_trim {
            match (domain, name) {
                (Some(d), n) => {
                    put_bstr(&disp, "Domain", d, &mut notes);
                    put_bstr(&disp, "UserName", n, &mut notes);
                }
                (None, _) => put_bstr(&disp, "UserName", u, &mut notes),
            }
        }
        if let Some(p) = password {
            if let Some(adv) = adv {
                put_bstr(&adv, "ClearTextPassword", p, &mut notes);
            }
        }
        if let Err(hr) = ext.put_bool("ConnectToChildSession", true) {
            notes.push(format!("ConnectToChildSession hr=0x{:08X}", hr as u32));
        }
        {
            let mut st = self.state.borrow_mut();
            st.stage = Stage::Connecting;
            st.stage_since = Instant::now();
            st.stuck_logged = false;
            st.seen_nonzero = false;
            st.used_credentials =
                password.is_some() || user.map(|u| !u.trim().is_empty()).unwrap_or(false);
            st.child = None;
            st.notes = notes.join("; ");
        }
        log(&format!(
            "Connect() called (user={:?}, password_set={})",
            user,
            password.is_some()
        ));
        let r = disp.call("Connect");
        log(&format!("Connect() hr={:?}", r));
        match r {
            Ok(()) => self.emit_state("connecting", None),
            Err(hr) => {
                log(&format!("Connect() failed hr=0x{:08X}", hr as u32));
                {
                    let mut st = self.state.borrow_mut();
                    st.stage = Stage::Disconnected;
                    st.notes = format!("Connect() hr=0x{:08X}", hr as u32);
                }
                // Drop the failed control so the next attempt starts clean.
                self.control.borrow_mut().take();
                self.overlay_shown.set(false);
                self.overlay_last.set(None);
                self.emit_state("error", Some(format!("Connect() 失败 hr=0x{:08X}", hr as u32)));
            }
        }
    }

    fn disconnect(&self) {
        // Dropping the control disconnects and destroys its window; the next
        // Connect() builds a fresh one (which reconnects/unlocks reliably).
        self.control.borrow_mut().take();
        self.overlay_shown.set(false);
        self.overlay_last.set(None);
        {
            let mut st = self.state.borrow_mut();
            st.stage = Stage::Disconnected;
            st.pending_creds = None;
            st.child = None;
        }
        self.emit_state("disconnected", Some("manual disconnect".to_owned()));
    }

    fn logoff(&self) {
        let child = self.state.borrow().child.or_else(win::child_session_id);
        let ok = child.is_some_and(win::logoff_session);
        log(&format!("WTSLogoffSession({child:?}) -> {ok}"));
        if !ok {
            // WTSLogoffSession needs an elevated token to end another
            // account's session (Win32 5 / access denied): keep the
            // connection and tell the user how to log off instead.
            let current = match self.state.borrow().stage {
                Stage::Connected => "connected",
                other => {
                    log(&format!("logoff while stage={other:?}"));
                    "connected"
                }
            };
            self.emit_state(
                current,
                Some("注销子会话需要管理员权限（当前进程未提权）：请以管理员身份运行本应用，或在子会话内注销".to_owned()),
            );
            return;
        }
        self.control.borrow_mut().take();
        self.overlay_shown.set(false);
        self.overlay_last.set(None);
        {
            let mut st = self.state.borrow_mut();
            st.stage = Stage::Disconnected;
            st.pending_creds = None;
            st.child = None;
        }
        self.emit_state("disconnected", Some("logged off".to_owned()));
    }

    fn focus_rdp(&self) -> bool {
        if self.state.borrow().suspended {
            return false;
        }
        let Some(ax) = self.ax() else {
            return false;
        };
        unsafe { SetFocus(Some(ax)).is_ok() }
    }

    fn sync_state(&self) {
        let state = match self.state.borrow().stage {
            Stage::Idle => "idle",
            Stage::Connecting => "connecting",
            Stage::LoggingIn => "logging_in",
            Stage::Connected => "connected",
            Stage::Disconnected => "disconnected",
        };
        self.emit_state(state, None);
    }

    /// Runs on the UI thread (pump window WM_TIMER): polls `Connected` and the
    /// child session's WTS state, emitting "state" events on change.
    fn poll(&self) {
        let stage = self.state.borrow().stage;
        if !matches!(stage, Stage::Connecting | Stage::LoggingIn | Stage::Connected) {
            return;
        }
        let Some((disp, _, _)) = self.ifaces() else {
            return;
        };
        let connected = match disp.get("Connected") {
            Ok(mut v) => {
                let x = v.as_i32().unwrap_or(0);
                unsafe { v.clear() };
                x
            }
            Err(hr) => {
                if !self.state.borrow().stuck_logged {
                    self.state.borrow_mut().stuck_logged = true;
                    log(&format!("get Connected failed hr=0x{:08X}", hr as u32));
                }
                return;
            }
        };
        let mut ext_reason: Option<i32> = None;
        if let Ok(mut v) = disp.get("ExtendedDisconnectReason") {
            ext_reason = v.as_i32();
            unsafe { v.clear() };
        }
        match connected {
            0 => {
                let pending = self.state.borrow_mut().pending_creds.take();
                if let Some((u, p)) = pending {
                    log("disconnected; reconnecting with the provided credentials");
                    self.begin_connect(u.as_deref(), p.as_deref());
                    return;
                }
                // `Connect()` was called but the control never reached a live
                // state: with prompting disabled this is what a failed attempt
                // looks like (no credentials / rejected credentials). Give it a
                // few seconds, then report it instead of hanging in "connecting".
                let (failed_before_live, before, used_creds, secs) = {
                    let mut st = self.state.borrow_mut();
                    if matches!(st.stage, Stage::Disconnected | Stage::Idle) {
                        return;
                    }
                    if !st.seen_nonzero {
                        let secs = st.stage_since.elapsed().as_secs();
                        if secs < 4 {
                            return;
                        }
                        let before = st.stage;
                        let used = st.used_credentials;
                        st.stage = Stage::Disconnected;
                        st.stage_since = Instant::now();
                        st.stuck_logged = false;
                        st.child = None;
                        (true, before, used, secs)
                    } else {
                        let before = st.stage;
                        let used = st.used_credentials;
                        st.stage = Stage::Disconnected;
                        st.stage_since = Instant::now();
                        st.stuck_logged = false;
                        st.child = None;
                        (false, before, used, 0)
                    }
                };
                if failed_before_live {
                    log(&format!(
                        "RDP connect attempt stayed disconnected for {secs}s (before={before:?} used_credentials={used_creds} ext_reason={ext_reason:?} raw=0x{:X})",
                        ext_reason.unwrap_or(-1) as u32
                    ));
                    self.emit_state(
                        "error",
                        Some(if used_creds {
                            format!(
                                "本机密码校验已通过，但 RDP 认证被拒绝/握手失败 code=0x{:X}",
                                ext_reason.unwrap_or(-1) as u32
                            )
                        } else {
                            "无法自动登录：此账户需要输入密码".to_owned()
                        }),
                    );
                    return;
                }
                let failed = !matches!(before, Stage::Connected);
                log(&format!(
                    "RDP disconnected: before={before:?} used_credentials={used_creds} ext_reason={ext_reason:?} (raw 0x{:X})",
                    ext_reason.unwrap_or(-1) as u32
                ));
                if failed {
                    self.emit_state(
                        "error",
                        Some(format!(
                            "登录未完成（凭据被拒绝或连接被中断）code=0x{:X}",
                            ext_reason.unwrap_or(-1) as u32
                        )),
                    );
                } else {
                    self.emit_state(
                        "disconnected",
                        ext_reason.map(|r| format!("disconnect reason=0x{r:X}")),
                    );
                }
            }
            1 => {
                // `WTSQuerySessionInformation` cannot see a child session, so
                // the child-session id from `WTSGetChildSessionId` is the
                // signal that the server created (and logged on) the session.
                let child = win::child_session_id();
                let active = child.is_some();
                if active {
                    let changed = {
                        let mut st = self.state.borrow_mut();
                        st.seen_nonzero = true;
                        if st.stage != Stage::Connected || st.child != child {
                            st.stage = Stage::Connected;
                            st.stage_since = Instant::now();
                            st.stuck_logged = false;
                            st.child = child;
                            true
                        } else {
                            false
                        }
                    };
                    if changed {
                        log(&format!("child session active: {child:?} (ext_reason={ext_reason:?})"));
                        self.emit_state("connected", None);
                    }
                } else {
                    let (first, stuck) = {
                        let mut st = self.state.borrow_mut();
                        st.seen_nonzero = true;
                        let first = st.stage != Stage::LoggingIn;
                        if first {
                            st.stage = Stage::LoggingIn;
                            st.stage_since = Instant::now();
                            st.stuck_logged = false;
                        }
                        let stuck = !st.stuck_logged && st.stage_since.elapsed().as_secs() >= 10;
                        if stuck {
                            st.stuck_logged = true;
                        }
                        (first, stuck)
                    };
                    if first {
                        log(&format!(
                            "RDP connected, waiting for child session logon (child={child:?} ext_reason={ext_reason:?})"
                        ));
                        self.emit_state("logging_in", None);
                    }
                    if stuck {
                        log(&format!(
                            "stuck waiting for active child session: child={child:?} connect_state={:?} ext_reason={ext_reason:?}",
                            child.and_then(win::session_connect_state)
                        ));
                        log(&format!("visible top-level windows: {:?}", win::visible_top_windows()));
                    }
                }
            }
            other => {
                let (changed, stuck, secs) = {
                    let mut st = self.state.borrow_mut();
                    st.seen_nonzero = true;
                    let changed = st.stage != Stage::Connecting;
                    if changed {
                        st.stage = Stage::Connecting;
                        st.stage_since = Instant::now();
                        st.stuck_logged = false;
                    }
                    let secs = st.stage_since.elapsed().as_secs();
                    let stuck = !st.stuck_logged && secs >= 10;
                    if stuck {
                        st.stuck_logged = true;
                    }
                    (changed, stuck, secs)
                };
                if changed {
                    log(&format!("RDP state: {other} (ext_reason={ext_reason:?})"));
                    self.emit_state("connecting", None);
                }
                if stuck {
                    log(&format!(
                        "stuck at Connected={other} for {secs}s: ext_reason={ext_reason:?} child={:?}",
                        win::child_session_id()
                    ));
                    log(&format!("visible top-level windows: {:?}", win::visible_top_windows()));
                }
            }
        }
    }
}

impl Drop for SessionView {
    fn drop(&mut self) {
        let owner = self.owner.get();
        if !owner.0.is_null() {
            unsafe {
                let _ = RemoveWindowSubclass(owner, Some(owner_subclass_proc), OWNER_SUBCLASS_ID);
            }
        }
        if let Some(pump) = self.pump {
            unsafe {
                let _ = KillTimer(Some(pump), PUMP_TIMER_ID);
                SetWindowLongPtrW(pump, GWLP_USERDATA, 0);
                let _ = DestroyWindow(pump);
            }
        }
        // Drop the control first so it disconnects and its window goes away.
        self.control.borrow_mut().take();
        unsafe {
            let _ = DestroyWindow(self.anchor);
        }
        log("SessionView dropped");
    }
}

impl NativeComponent for SessionView {
    fn window(&self) -> Option<HWND> {
        // NSH lays out the invisible anchor; the RDP popup follows it.
        Some(self.anchor)
    }

    fn window_placed(&mut self, at: Option<WindowPlacement>) {
        let prev = self.placed.get();
        self.placed.set(at);
        if at.is_some() != prev.is_some() {
            log(&format!(
                "window_placed: {}",
                if at.is_some() { "shown" } else { "hidden" }
            ));
        }
        if at.is_some() && self.owner.get().0.is_null() {
            if let Ok(parent) = unsafe { GetParent(self.anchor) } {
                if !parent.0.is_null() {
                    self.owner.set(parent);
                    unsafe {
                        if let Some(ax) = self.ax() {
                            let _ = SetWindowLongPtrW(ax, GWLP_HWNDPARENT, parent.0 as isize);
                        }
                        let _ = SetWindowSubclass(
                            parent,
                            Some(owner_subclass_proc),
                            OWNER_SUBCLASS_ID,
                            self as *const SessionView as usize,
                        );
                    }
                    log(&format!("overlay owner set: nsh=0x{:X}", parent.0 as usize));
                }
            }
        }
        self.sync_overlay();
    }

    fn set_prop(&mut self, name: &str, value: Option<&JsonValue>) {
        match name {
            "viewOnly" => {
                let on = value.and_then(JsonValue::as_bool).unwrap_or(false);
                self.state.borrow_mut().view_only = on;
                self.apply_view_only();
            }
            "suspended" => {
                let on = value.and_then(JsonValue::as_bool).unwrap_or(false);
                self.state.borrow_mut().suspended = on;
                self.apply_suspended();
            }
            _ => {}
        }
    }

    fn command(&mut self, name: &str, args: &JsonValue) {
        match name {
            "connect" => {
                let user = args.get("user").and_then(JsonValue::as_str);
                let password = args.get("password").and_then(JsonValue::as_str);
                self.connect(user, password);
            }
            "disconnect" => self.disconnect(),
            "logoff" => self.logoff(),
            "focus" => {
                let _ = self.focus_rdp();
            }
            "sync" => self.sync_state(),
            _ => {}
        }
    }

    fn focus(&mut self, _direction: FocusDirection) -> bool {
        self.focus_rdp()
    }
}

/// Subclass of the NSH top-level window: moving, resizing or showing it
/// moves the overlay popup with the anchor's placement.
unsafe extern "system" fn owner_subclass_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _id: usize,
    refdata: usize,
) -> LRESULT {
    if (msg == WM_CLOSE || msg == WM_DESTROY) && refdata != 0 {
        // SAFETY: refdata is the live SessionView pointer installed in
        // `window_placed` and removed in `Drop` before the value is freed.
        unsafe { &*(refdata as *const SessionView) }.detach_overlay();
    }
    let result = unsafe { DefSubclassProc(hwnd, msg, wparam, lparam) };
    if matches!(msg, WM_WINDOWPOSCHANGED | WM_SIZE | WM_SHOWWINDOW) && refdata != 0 {
        // SAFETY: refdata is the live SessionView pointer installed in
        // `window_placed` and removed in `Drop` before the value is freed.
        unsafe { &*(refdata as *const SessionView) }.sync_overlay();
    }
    result
}

/// `WM_TIMER` of the pump window: poll session state on the UI thread.
unsafe extern "system" fn pump_wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if msg == WM_TIMER {
        let p = unsafe { GetWindowLongPtrW(hwnd, GWLP_USERDATA) } as *const SessionView;
        if !p.is_null() {
            // SAFETY: the pointer is set right after the component is boxed and
            // cleared in its Drop; the timer only fires on this UI thread.
            unsafe { &*p }.poll();
        }
        return LRESULT(0);
    }
    unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
}

pub(crate) fn register(components: &Components) {
    components.register(
        COMPONENT_NAME,
        std::rc::Rc::new(|ctx: ComponentContext| -> Box<dyn NativeComponent> {
            match SessionView::make(ctx) {
                Ok(v) => v,
                Err(e) => failure_view(e),
            }
        }),
    );
}
