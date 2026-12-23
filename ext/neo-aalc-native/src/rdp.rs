//! `neo-aalc.session`: a native NSH component embedding the Windows Remote
//! Desktop ActiveX control (`MsRdpClient9NotSafeForScripting`) in child-session
//! mode, with the child desktop fixed at 1920x1080.
//!
//! NSH adopts the component's window (`NativeComponent::window`) as a child of
//! the surface window, moves/clips/hides it with the view, and this component
//! drives the control through IDispatch and `IMsRdpExtendedSettings`.

use std::cell::RefCell;
use std::ffi::c_void;
use std::ptr;
use std::sync::OnceLock;

use nsh_core::FocusDirection;
use nsh_platform_windows::windows::Win32::Foundation::{HWND, HINSTANCE, LPARAM, LRESULT, WPARAM};
use nsh_platform_windows::windows::Win32::Graphics::Gdi::HBRUSH;
use nsh_platform_windows::windows::Win32::System::LibraryLoader::{
    GetModuleHandleW, GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use nsh_platform_windows::windows::Win32::UI::Input::KeyboardAndMouse::{EnableWindow, SetFocus};
use nsh_platform_windows::windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, GetWindowLongPtrW, GWLP_USERDATA, HCURSOR, HICON, KillTimer,
    RegisterClassExW, SetTimer, SetWindowLongPtrW, ShowWindow, SW_HIDE, SW_SHOWNA, WM_TIMER, WNDCLASSEXW,
    WNDCLASS_STYLES, WS_CLIPCHILDREN, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_POPUP,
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
    child: Option<u32>,
    notes: String,
}

struct SessionView {
    ctx: ComponentContext,
    ax: HWND,
    pump: Option<HWND>,
    disp: Dispatch,
    ext: ExtendedSettings,
    adv: Option<Dispatch>,
    state: RefCell<State>,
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
    eprintln!("[neo-aalc] session view unavailable: {reason}");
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
            eprintln!("[neo-aalc] could not create failure window either: {e}");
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

impl SessionView {
    fn make(ctx: ComponentContext) -> Result<Box<SessionView>, String> {
        let fns = atl_fns().ok_or_else(|| "无法加载 atl.dll 的 AtlAxWinInit / AtlAxGetControl".to_owned())?;
        if unsafe { (fns.init)() } == 0 {
            return Err("AtlAxWinInit() 失败".to_owned());
        }

        // A hidden message-only-ish top-level window: its WM_TIMER runs on the
        // NSH UI thread (the STA the control lives in) and polls RDP state.
        let pump = create_pump_window();

        let class_w = wide_pcwstr(ATL_WINDOW_CLASS);
        let mut last_err = String::new();
        let mut made: Option<(HWND, *mut c_void)> = None;
        for clsid in RDP_CLSIDS {
            let cls_w = wide_pcwstr(clsid);
            let res = unsafe {
                CreateWindowExW(
                    WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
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
                eprintln!("[neo-aalc] RDP control created: {clsid} hwnd=0x{:X}", ax.0 as usize);
                made = Some((ax, unk));
                break;
            }
            last_err = format!("AtlAxGetControl({clsid}) hr=0x{:08X}", hr as u32);
            unsafe {
                let _ = DestroyWindow(ax);
            }
        }
        let (ax, unk) = made.ok_or_else(|| if last_err.is_empty() { "RDP ActiveX 创建失败".to_owned() } else { last_err })?;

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
        put_bool(&disp, "PromptForCredentials", false, &mut notes);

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
        ext_put("EnableHardwareMode", Variant::bool(true));
        ext_put("EnableFrameBufferRedirection", Variant::bool(true));
        ext_put("DesktopScaleFactor", Variant::i4(100));
        ext_put("DeviceScaleFactor", Variant::i4(100));
        drop(ext_put);

        // Read back the child-session switch: without it Connect() would dial a
        // remote server at localhost instead of creating a child session.
        match ext.get("ConnectToChildSession") {
            Ok(mut v) => {
                let on = v.as_i32().unwrap_or(0) != 0;
                unsafe { v.clear() };
                eprintln!("[neo-aalc] ConnectToChildSession read back: {on}");
                if !on {
                    notes.push("ConnectToChildSession=false after put".to_owned());
                }
            }
            Err(hr) => notes.push(format!("get ConnectToChildSession hr=0x{:08X}", hr as u32)),
        }

        if !notes.is_empty() {
            eprintln!("[neo-aalc] setup notes: {}", notes.join("; "));
        }

        let view = Box::new(SessionView {
            ctx,
            ax,
            pump,
            disp,
            ext,
            adv,
            state: RefCell::new(State {
                view_only: true,
                suspended: false,
                stage: Stage::Idle,
                child: None,
                notes: notes.join("; "),
            }),
        });

        if let Some(pump) = pump {
            unsafe {
                SetWindowLongPtrW(pump, GWLP_USERDATA, &*view as *const SessionView as isize);
            }
            let _ = unsafe { SetTimer(Some(pump), PUMP_TIMER_ID, PUMP_INTERVAL_MS, None) };
        }

        eprintln!(
            "[neo-aalc] session view ready: ax=0x{:X} pump={:?} child_sessions_enabled={} child_id={:?}",
            ax.0 as usize,
            pump.map(|h| h.0 as usize),
            win::child_sessions_enabled(),
            win::child_session_id()
        );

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
            })
        };
        self.ctx.emit("state", payload);
    }

    fn apply_view_only(&self) {
        let on = self.state.borrow().view_only;
        unsafe {
            let _ = EnableWindow(self.ax, !on);
        }
    }

    fn apply_suspended(&self) {
        let on = self.state.borrow().suspended;
        unsafe {
            let _ = ShowWindow(self.ax, if on { SW_HIDE } else { SW_SHOWNA });
        }
    }

    fn connect(&self, user: Option<&str>, password: Option<&str>) {
        {
            let st = self.state.borrow();
            if matches!(st.stage, Stage::Connecting | Stage::LoggingIn | Stage::Connected) {
                return;
            }
        }
        let mut notes: Vec<String> = Vec::new();
        if let Some(u) = user.map(str::trim).filter(|s| !s.is_empty()) {
            match u.split_once('\\') {
                Some((domain, name)) => {
                    put_bstr(&self.disp, "Domain", domain, &mut notes);
                    put_bstr(&self.disp, "UserName", name, &mut notes);
                }
                None => put_bstr(&self.disp, "UserName", u, &mut notes),
            }
        }
        if let Some(p) = password {
            if let Some(adv) = self.adv {
                put_bstr(&adv, "ClearTextPassword", p, &mut notes);
            }
        }
        if let Err(hr) = self.ext.put_bool("ConnectToChildSession", true) {
            notes.push(format!("ConnectToChildSession hr=0x{:08X}", hr as u32));
        }
        {
            let mut st = self.state.borrow_mut();
            st.stage = Stage::Connecting;
            st.child = None;
            st.notes = notes.join("; ");
        }
        eprintln!("[neo-aalc] Connect() called (credentials={})", user.is_some() || password.is_some());
        match self.disp.call("Connect") {
            Ok(()) => self.emit_state("connecting", None),
            Err(hr) => {
                {
                    let mut st = self.state.borrow_mut();
                    st.stage = Stage::Disconnected;
                    st.notes = format!("Connect() hr=0x{:08X}", hr as u32);
                }
                self.emit_state("error", Some(format!("Connect() 失败 hr=0x{:08X}", hr as u32)));
            }
        }
    }

    fn disconnect(&self) {
        let _ = self.disp.call("Disconnect");
        {
            let mut st = self.state.borrow_mut();
            st.stage = Stage::Disconnected;
            st.child = None;
        }
        self.emit_state("disconnected", Some("manual disconnect".to_owned()));
    }

    fn logoff(&self) {
        let child = self.state.borrow().child;
        let _ = self.disp.call("Disconnect");
        if let Some(sid) = child.or_else(win::child_session_id) {
            let ok = win::logoff_session(sid);
            eprintln!("[neo-aalc] WTSLogoffSession({sid}) -> {ok}");
        }
        {
            let mut st = self.state.borrow_mut();
            st.stage = Stage::Disconnected;
            st.child = None;
        }
        self.emit_state("disconnected", Some("logged off".to_owned()));
    }

    fn focus_rdp(&self) -> bool {
        if self.state.borrow().suspended {
            return false;
        }
        unsafe { SetFocus(Some(self.ax)).is_ok() }
    }

    /// Runs on the UI thread (pump window WM_TIMER): polls `Connected` and the
    /// child session's WTS state, emitting "state" events on change.
    fn poll(&self) {
        let stage = self.state.borrow().stage;
        if !matches!(stage, Stage::Connecting | Stage::LoggingIn | Stage::Connected) {
            return;
        }
        let connected = match self.disp.get("Connected") {
            Ok(mut v) => {
                let x = v.as_i32().unwrap_or(0);
                unsafe { v.clear() };
                x
            }
            Err(_) => return,
        };
        match connected {
            0 => {
                let mut reason: Option<i32> = None;
                if let Ok(mut v) = self.disp.get("ExtendedDisconnectReason") {
                    reason = v.as_i32();
                    unsafe { v.clear() };
                }
                {
                    let mut st = self.state.borrow_mut();
                    if matches!(st.stage, Stage::Disconnected | Stage::Idle) {
                        return;
                    }
                    st.stage = Stage::Disconnected;
                    st.child = None;
                }
                eprintln!("[neo-aalc] RDP disconnected: reason={reason:?}");
                self.emit_state("disconnected", reason.map(|r| format!("disconnect reason=0x{r:X}")));
            }
            1 => {
                let child = win::child_session_id();
                if child.map(win::is_session_active).unwrap_or(false) {
                    let changed = {
                        let mut st = self.state.borrow_mut();
                        if st.stage != Stage::Connected || st.child != child {
                            st.stage = Stage::Connected;
                            st.child = child;
                            true
                        } else {
                            false
                        }
                    };
                    if changed {
                        eprintln!("[neo-aalc] child session active: {child:?}");
                        self.emit_state("connected", None);
                    }
                } else {
                    let changed = {
                        let mut st = self.state.borrow_mut();
                        if st.stage != Stage::LoggingIn {
                            st.stage = Stage::LoggingIn;
                            true
                        } else {
                            false
                        }
                    };
                    if changed {
                        self.emit_state("logging_in", None);
                    }
                }
            }
            _ => {
                let changed = {
                    let mut st = self.state.borrow_mut();
                    if st.stage != Stage::Connecting {
                        st.stage = Stage::Connecting;
                        true
                    } else {
                        false
                    }
                };
                if changed {
                    self.emit_state("connecting", None);
                }
            }
        }
    }
}

impl Drop for SessionView {
    fn drop(&mut self) {
        eprintln!("[neo-aalc] SessionView dropped");
        if let Some(pump) = self.pump {
            unsafe {
                let _ = KillTimer(Some(pump), PUMP_TIMER_ID);
                SetWindowLongPtrW(pump, GWLP_USERDATA, 0);
                let _ = DestroyWindow(pump);
            }
        }
        let _ = self.disp.call("Disconnect");
        if let Some(mut adv) = self.adv {
            adv.release();
        }
        self.disp.release();
        self.ext.release();
        unsafe {
            let _ = DestroyWindow(self.ax);
        }
    }
}

impl NativeComponent for SessionView {
    fn window(&self) -> Option<HWND> {
        Some(self.ax)
    }

    fn window_placed(&mut self, at: Option<WindowPlacement>) {
        if at.is_none() {
            eprintln!("[neo-aalc] view not drawn (window placed: none)");
        }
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
            _ => {}
        }
    }

    fn focus(&mut self, _direction: FocusDirection) -> bool {
        self.focus_rdp()
    }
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
