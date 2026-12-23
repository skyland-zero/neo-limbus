//! Minimal raw COM / WTS helpers for driving the Remote Desktop ActiveX
//! control without extra crates.
#![allow(non_snake_case, dead_code)]

use std::ffi::c_void;
use std::ptr;

pub type Hresult = i32;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Guid {
    pub data1: u32,
    pub data2: u16,
    pub data3: u16,
    pub data4: [u8; 8],
}

impl Guid {
    pub const fn new(data1: u32, data2: u16, data3: u16, data4: [u8; 8]) -> Self {
        Self { data1, data2, data3, data4 }
    }
}

pub const IID_NULL: Guid = Guid::new(0, 0, 0, [0; 8]);
pub const IID_IDISPATCH: Guid = Guid::new(0x0002_0400, 0, 0, [0xC0, 0, 0, 0, 0, 0, 0, 0x46]);
/// `IMsRdpExtendedSettings` (mstscax type library).
pub const IID_IMSRDP_EXTENDED_SETTINGS: Guid =
    Guid::new(0x302D_8188, 0x0052, 0x4807, [0x80, 0x6A, 0x36, 0x2B, 0x62, 0x8F, 0x9A, 0xC5]);

pub const DISPID_PROPERTYPUT: i32 = -3;
pub const DISPATCH_METHOD: u16 = 1;
pub const DISPATCH_PROPERTYGET: u16 = 2;
pub const DISPATCH_PROPERTYPUT: u16 = 4;
pub const LOCALE_USER_DEFAULT: u32 = 0x0400;

pub const VT_EMPTY: u16 = 0;
pub const VT_I2: u16 = 2;
pub const VT_I4: u16 = 3;
pub const VT_BSTR: u16 = 8;
pub const VT_DISPATCH: u16 = 9;
pub const VT_BOOL: u16 = 11;

/// `VARIANT` (24 bytes on x64: 8-byte header + 16-byte union).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Variant {
    pub vt: u16,
    pub r1: u16,
    pub r2: u16,
    pub r3: u16,
    pub data: [u64; 2],
}

impl Default for Variant {
    fn default() -> Self {
        Self::empty()
    }
}

impl Variant {
    pub const fn empty() -> Self {
        Self { vt: VT_EMPTY, r1: 0, r2: 0, r3: 0, data: [0, 0] }
    }

    pub fn bool(v: bool) -> Self {
        let mut x = Self::empty();
        x.vt = VT_BOOL;
        x.data[0] = if v { 0xFFFF } else { 0 };
        x
    }

    pub fn i4(v: i32) -> Self {
        let mut x = Self::empty();
        x.vt = VT_I4;
        x.data[0] = v as u32 as u64;
        x
    }

    pub fn bstr(s: &str) -> Self {
        let mut x = Self::empty();
        x.vt = VT_BSTR;
        x.data[0] = unsafe { sys_alloc_string(s) } as u64;
        x
    }

    pub fn as_i32(&self) -> Option<i32> {
        match self.vt {
            VT_I4 => Some(self.data[0] as u32 as i32),
            VT_I2 => Some(self.data[0] as u16 as i16 as i32),
            VT_BOOL => Some((self.data[0] as u16 != 0) as i32),
            _ => None,
        }
    }

    pub fn as_dispatch(&self) -> Option<Dispatch> {
        if self.vt == VT_DISPATCH && self.data[0] != 0 {
            Some(Dispatch(self.data[0] as *mut c_void))
        } else {
            None
        }
    }

    /// Frees a BSTR / interface pointer held by this variant.
    ///
    /// # Safety
    /// `self` must not be used afterwards.
    pub unsafe fn clear(&mut self) {
        if self.vt != VT_EMPTY {
            unsafe { VariantClear(self) };
            self.vt = VT_EMPTY;
        }
    }
}

/// UTF-16, NUL-terminated.
pub fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

#[link(name = "oleaut32")]
unsafe extern "system" {
    fn SysAllocString(psz: *const u16) -> *mut u16;
    fn SysFreeString(bstr: *mut u16);
    fn VariantClear(pvarg: *mut Variant) -> Hresult;
}

pub unsafe fn sys_alloc_string(s: &str) -> *mut u16 {
    let w = wide(s);
    unsafe { SysAllocString(w.as_ptr()) }
}

pub unsafe fn sys_free_string(b: *mut u16) {
    if !b.is_null() {
        unsafe { SysFreeString(b) };
    }
}

// ---------------------------------------------------------------- COM vtables

#[repr(C)]
struct IUnknownVtbl {
    query_interface: unsafe extern "system" fn(*mut c_void, *const Guid, *mut *mut c_void) -> Hresult,
    add_ref: unsafe extern "system" fn(*mut c_void) -> u32,
    release: unsafe extern "system" fn(*mut c_void) -> u32,
}

pub unsafe fn query_interface(obj: *mut c_void, iid: &Guid) -> Result<*mut c_void, Hresult> {
    if obj.is_null() {
        return Err(-2147467261); // E_POINTER
    }
    let vt = unsafe { *(obj as *const *const IUnknownVtbl) };
    let mut out: *mut c_void = ptr::null_mut();
    let hr = unsafe { ((*vt).query_interface)(obj, iid, &mut out) };
    if hr < 0 || out.is_null() { Err(hr) } else { Ok(out) }
}

pub unsafe fn release_com(obj: *mut c_void) {
    if obj.is_null() {
        return;
    }
    let vt = unsafe { *(obj as *const *const IUnknownVtbl) };
    unsafe {
        ((*vt).release)(obj);
    }
}

#[repr(C)]
pub struct DispParams {
    pub rgvarg: *const Variant,
    pub rgdispidnamedargs: *const i32,
    pub c_args: u32,
    pub c_named_args: u32,
}

#[repr(C)]
struct IDispatchVtbl {
    query_interface: unsafe extern "system" fn(*mut c_void, *const Guid, *mut *mut c_void) -> Hresult,
    add_ref: unsafe extern "system" fn(*mut c_void) -> u32,
    release: unsafe extern "system" fn(*mut c_void) -> u32,
    get_type_info_count: unsafe extern "system" fn(*mut c_void, *mut u32) -> Hresult,
    get_type_info: unsafe extern "system" fn(*mut c_void, u32, u32, *mut *mut c_void) -> Hresult,
    get_ids_of_names:
        unsafe extern "system" fn(*mut c_void, *const Guid, *const *const u16, u32, u32, *mut i32) -> Hresult,
    invoke: unsafe extern "system" fn(
        *mut c_void,
        i32,
        *const Guid,
        u32,
        u16,
        *const DispParams,
        *mut Variant,
        *mut c_void,
        *mut u32,
    ) -> Hresult,
}

/// A raw `IDispatch*` (the RDP ActiveX control and its `AdvancedSettings` /
/// `SecuredSettings` sub-objects speak IDispatch).
#[derive(Clone, Copy)]
pub struct Dispatch(pub *mut c_void);

impl Dispatch {
    /// # Safety
    /// `unk` must be a valid COM interface pointer.
    pub unsafe fn from_unknown(unk: *mut c_void) -> Result<Self, Hresult> {
        let p = unsafe { query_interface(unk, &IID_IDISPATCH)? };
        Ok(Self(p))
    }

    fn vtable(&self) -> *const IDispatchVtbl {
        unsafe { *(self.0 as *const *const IDispatchVtbl) }
    }

    pub fn dispid(&self, name: &str) -> Result<i32, Hresult> {
        let w = wide(name);
        let names: [*const u16; 1] = [w.as_ptr()];
        let mut id: i32 = 0;
        let hr = unsafe {
            ((*self.vtable()).get_ids_of_names)(self.0, &IID_NULL, names.as_ptr(), 1, LOCALE_USER_DEFAULT, &mut id)
        };
        if hr < 0 { Err(hr) } else { Ok(id) }
    }

    pub fn get(&self, name: &str) -> Result<Variant, Hresult> {
        let id = self.dispid(name)?;
        let mut out = Variant::empty();
        let params = DispParams {
            rgvarg: ptr::null(),
            rgdispidnamedargs: ptr::null(),
            c_args: 0,
            c_named_args: 0,
        };
        let hr = unsafe {
            ((*self.vtable()).invoke)(
                self.0,
                id,
                &IID_NULL,
                LOCALE_USER_DEFAULT,
                DISPATCH_PROPERTYGET,
                &params,
                &mut out,
                ptr::null_mut(),
                ptr::null_mut(),
            )
        };
        if hr < 0 { Err(hr) } else { Ok(out) }
    }

    /// `put` (property set); takes ownership of `value` and clears it.
    pub fn put(&self, name: &str, mut value: Variant) -> Result<(), Hresult> {
        let r = (|| {
            let id = self.dispid(name)?;
            let named = DISPID_PROPERTYPUT;
            let params = DispParams {
                rgvarg: &value,
                rgdispidnamedargs: &named,
                c_args: 1,
                c_named_args: 1,
            };
            let hr = unsafe {
                ((*self.vtable()).invoke)(
                    self.0,
                    id,
                    &IID_NULL,
                    LOCALE_USER_DEFAULT,
                    DISPATCH_PROPERTYPUT,
                    &params,
                    ptr::null_mut(),
                    ptr::null_mut(),
                    ptr::null_mut(),
                )
            };
            if hr < 0 { Err(hr) } else { Ok(()) }
        })();
        unsafe { value.clear() };
        r
    }

    /// Calls a method that takes no arguments and whose result is ignored.
    pub fn call(&self, name: &str) -> Result<(), Hresult> {
        let id = self.dispid(name)?;
        let params = DispParams {
            rgvarg: ptr::null(),
            rgdispidnamedargs: ptr::null(),
            c_args: 0,
            c_named_args: 0,
        };
        let hr = unsafe {
            ((*self.vtable()).invoke)(
                self.0,
                id,
                &IID_NULL,
                LOCALE_USER_DEFAULT,
                DISPATCH_METHOD,
                &params,
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut(),
            )
        };
        if hr < 0 { Err(hr) } else { Ok(()) }
    }

    /// First property of `names` that yields a `VT_DISPATCH` object.
    pub fn get_dispatch(&self, names: &[&str]) -> Option<Dispatch> {
        for n in names {
            if let Ok(mut v) = self.get(n) {
                let d = v.as_dispatch();
                unsafe { v.clear() };
                if d.is_some() {
                    return d;
                }
            }
        }
        None
    }

    pub fn release(&mut self) {
        if !self.0.is_null() {
            unsafe { release_com(self.0) };
            self.0 = ptr::null_mut();
        }
    }
}

#[repr(C)]
struct IMsRdpExtendedSettingsVtbl {
    query_interface: unsafe extern "system" fn(*mut c_void, *const Guid, *mut *mut c_void) -> Hresult,
    add_ref: unsafe extern "system" fn(*mut c_void) -> u32,
    release: unsafe extern "system" fn(*mut c_void) -> u32,
    put_property: unsafe extern "system" fn(*mut c_void, *mut u16, *const Variant) -> Hresult,
    get_property: unsafe extern "system" fn(*mut c_void, *mut u16, *mut Variant) -> Hresult,
}

/// `IMsRdpExtendedSettings` (vtable-only interface; `put_Property` is slot 3).
#[derive(Clone, Copy)]
pub struct ExtendedSettings(pub *mut c_void);

impl ExtendedSettings {
    /// # Safety
    /// `unk` must be a valid COM interface pointer of the RDP control.
    pub unsafe fn from_unknown(unk: *mut c_void) -> Result<Self, Hresult> {
        let p = unsafe { query_interface(unk, &IID_IMSRDP_EXTENDED_SETTINGS)? };
        Ok(Self(p))
    }

    fn vtable(&self) -> *const IMsRdpExtendedSettingsVtbl {
        unsafe { *(self.0 as *const *const IMsRdpExtendedSettingsVtbl) }
    }

    pub fn put(&self, name: &str, mut value: Variant) -> Result<(), Hresult> {
        let b = unsafe { sys_alloc_string(name) };
        let hr = unsafe { ((*self.vtable()).put_property)(self.0, b, &value) };
        unsafe {
            sys_free_string(b);
            value.clear();
        }
        if hr < 0 { Err(hr) } else { Ok(()) }
    }

    pub fn get(&self, name: &str) -> Result<Variant, Hresult> {
        let b = unsafe { sys_alloc_string(name) };
        let mut out = Variant::empty();
        let hr = unsafe { ((*self.vtable()).get_property)(self.0, b, &mut out) };
        unsafe { sys_free_string(b) };
        if hr < 0 { Err(hr) } else { Ok(out) }
    }

    pub fn put_bool(&self, name: &str, v: bool) -> Result<(), Hresult> {
        self.put(name, Variant::bool(v))
    }

    pub fn put_i4(&self, name: &str, v: i32) -> Result<(), Hresult> {
        self.put(name, Variant::i4(v))
    }

    pub fn release(&mut self) {
        if !self.0.is_null() {
            unsafe { release_com(self.0) };
            self.0 = ptr::null_mut();
        }
    }
}

// ---------------------------------------------------------------- WTS API

#[link(name = "wtsapi32")]
unsafe extern "system" {
    fn WTSIsChildSessionsEnabled(enabled: *mut i32) -> i32;
    fn WTSEnableChildSessions(enable: i32) -> i32;
    fn WTSGetChildSessionId(session: *mut u32) -> i32;
    fn WTSQuerySessionInformationW(
        server: *mut c_void,
        session: u32,
        info_class: i32,
        buffer: *mut *mut u16,
        bytes: *mut u32,
    ) -> i32;
    fn WTSFreeMemory(ptr: *mut c_void);
    fn WTSLogoffSession(server: *mut c_void, session: u32, wait: i32) -> i32;
}

const WTS_CURRENT_SERVER_HANDLE: *mut c_void = ptr::null_mut();
const WTS_CONNECT_STATE: i32 = 8;
const WTS_ACTIVE: i32 = 0;
const NO_SESSION: u32 = 0xFFFF_FFFF;

pub fn child_sessions_enabled() -> bool {
    let mut enabled: i32 = 0;
    let ok = unsafe { WTSIsChildSessionsEnabled(&mut enabled) };
    ok != 0 && enabled != 0
}

pub fn enable_child_sessions() -> bool {
    unsafe { WTSEnableChildSessions(1) != 0 }
}

/// The current user's child session id, if a child session exists.
pub fn child_session_id() -> Option<u32> {
    let mut s: u32 = NO_SESSION;
    let ok = unsafe { WTSGetChildSessionId(&mut s) } != 0;
    if ok && s != NO_SESSION && s != 0 { Some(s) } else { None }
}

/// `WTS_CONNECTSTATE_CLASS` of `session` (0 = WTSActive).
pub fn session_connect_state(session: u32) -> Option<i32> {
    let mut buf: *mut u16 = ptr::null_mut();
    let mut bytes: u32 = 0;
    let ok = unsafe { WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, session, WTS_CONNECT_STATE, &mut buf, &mut bytes) };
    if ok == 0 || buf.is_null() || bytes < 4 {
        if !buf.is_null() {
            unsafe { WTSFreeMemory(buf as *mut c_void) };
        }
        return None;
    }
    let state = unsafe { *(buf as *const i32) };
    unsafe { WTSFreeMemory(buf as *mut c_void) };
    Some(state)
}

pub fn is_session_active(session: u32) -> bool {
    session_connect_state(session) == Some(WTS_ACTIVE)
}

pub fn logoff_session(session: u32) -> bool {
    unsafe { WTSLogoffSession(WTS_CURRENT_SERVER_HANDLE, session, 0) != 0 }
}
