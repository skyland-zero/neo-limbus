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
/// `IMsRdpClientNonScriptable3`: `put_PromptForCredentials` is vtable slot 19.
pub const IID_IMSRDP_CLIENT_NON_SCRIPTABLE3: Guid =
    Guid::new(0xB337_8D90, 0x0728, 0x45C7, [0x8E, 0xD7, 0xB6, 0x15, 0x9F, 0xB9, 0x22, 0x19]);
/// `IMsRdpClientNonScriptable5`: `put_AllowPromptingForCredentials` is vtable slot 63.
pub const IID_IMSRDP_CLIENT_NON_SCRIPTABLE5: Guid =
    Guid::new(0x4F69_96D5, 0xD7B1, 0x412C, [0xB0, 0xFF, 0x06, 0x37, 0x18, 0x56, 0x69, 0x07]);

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

/// Query-interfaces `unk` for `iid` and calls the `put_` method taking one
/// `VARIANT_BOOL` at vtable `slot` (0-based, `QueryInterface` = 0).
pub unsafe fn put_interface_bool(unk: *mut c_void, iid: &Guid, slot: usize, value: bool) -> Result<(), Hresult> {
    let p = unsafe { query_interface(unk, iid)? };
    let vt = unsafe { *(p as *const *const *const c_void) };
    let f: unsafe extern "system" fn(*mut c_void, i16) -> Hresult = unsafe { std::mem::transmute(*vt.add(slot)) };
    let hr = unsafe { f(p, if value { -1 } else { 0 }) };
    unsafe { release_com(p) };
    if hr < 0 { Err(hr) } else { Ok(()) }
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

// ---------------------------------------------------------------- localhost RDP certificate trust

#[repr(C)]
struct CertContext {
    dw_cert_encoding_type: u32,
    pb_cert_encoded: *const u8,
    cb_cert_encoded: u32,
    p_cert_info: *const u8,
    h_cert_store: *mut c_void,
}

#[link(name = "crypt32")]
unsafe extern "system" {
    fn CertOpenStore(
        lpsz_store_provider: *const c_void,
        dw_encoding_type: u32,
        h_crypt_prov: usize,
        dw_flags: u32,
        lpsz: *const u16,
    ) -> *mut c_void;
    fn CertEnumCertificatesInStore(h_cert_store: *mut c_void, p_prev: *const CertContext) -> *const CertContext;
    fn CertCloseStore(h_cert_store: *mut c_void, dw_flags: u32) -> i32;
}

#[link(name = "advapi32")]
unsafe extern "system" {
    fn RegCreateKeyExW(
        hkey: isize,
        subkey: *const u16,
        reserved: u32,
        class: *mut c_void,
        options: u32,
        sam: u32,
        sa: *mut c_void,
        out: *mut isize,
        disposition: *mut u32,
    ) -> i32;
    fn RegSetValueExW(hkey: isize, name: *const u16, reserved: u32, typ: u32, data: *const u8, cb: u32) -> i32;
    fn RegCloseKey(hkey: isize) -> i32;
}

#[link(name = "bcrypt")]
unsafe extern "system" {
    fn BCryptOpenAlgorithmProvider(ph_algorithm: *mut *mut c_void, psz_algorithm: *const u16, psz_implementation: *const u16, dw_flags: u32) -> i32;
    fn BCryptGetProperty(h_object: *mut c_void, psz_property: *const u16, pb_output: *mut u8, cb_output: u32, pcb_result: *mut u32, dw_flags: u32) -> i32;
    fn BCryptCreateHash(h_algorithm: *mut c_void, ph_hash: *mut *mut c_void, pb_hash_object: *mut u8, cb_hash_object: u32, pb_secret: *const u8, cb_secret: u32, dw_flags: u32) -> i32;
    fn BCryptHashData(h_hash: *mut c_void, pb_input: *const u8, cb_input: u32, dw_flags: u32) -> i32;
    fn BCryptFinishHash(h_hash: *mut c_void, pb_output: *mut u8, cb_output: u32, dw_flags: u32) -> i32;
    fn BCryptDestroyHash(h_hash: *mut c_void) -> i32;
    fn BCryptCloseAlgorithmProvider(h_algorithm: *mut c_void, dw_flags: u32) -> i32;
}

fn sha256_der(data: &[u8]) -> Option<[u8; 32]> {
    let alg_name = wide("SHA256");
    let prop_name = wide("ObjectLength");
    unsafe {
        let mut alg: *mut c_void = ptr::null_mut();
        if BCryptOpenAlgorithmProvider(&mut alg, alg_name.as_ptr(), ptr::null(), 0) != 0 || alg.is_null() {
            return None;
        }
        let mut obj_len: u32 = 0;
        let mut got: u32 = 0;
        let ok = BCryptGetProperty(alg, prop_name.as_ptr(), &mut obj_len as *mut u32 as *mut u8, 4, &mut got, 0) == 0 && obj_len > 0;
        let mut obj = vec![0u8; obj_len as usize];
        let mut hash: *mut c_void = ptr::null_mut();
        let ok = ok && BCryptCreateHash(alg, &mut hash, obj.as_mut_ptr(), obj_len, ptr::null(), 0, 0) == 0 && !hash.is_null();
        let mut out = [0u8; 32];
        let ok = ok && BCryptHashData(hash, data.as_ptr(), data.len() as u32, 0) == 0 && BCryptFinishHash(hash, out.as_mut_ptr(), 32, 0) == 0;
        if !hash.is_null() {
            BCryptDestroyHash(hash);
        }
        BCryptCloseAlgorithmProvider(alg, 0);
        if ok { Some(out) } else { None }
    }
}

/// Pre-trusts this machine's Remote Desktop certificate for `localhost`, like
/// ok-script does: the newest certificate of the machine's "Remote Desktop"
/// store hashed with SHA-256 goes to
/// `HKCU\Software\Microsoft\Terminal Server Client\Servers\localhost\CertHash`.
/// Without it a loopback child-session sign-in can stop at a certificate prompt.
pub fn ensure_localhost_rdp_cert_trusted() -> Result<[u8; 32], String> {
    const CERT_STORE_PROV_SYSTEM_W: *const c_void = 10 as *const c_void;
    const CERT_SYSTEM_STORE_LOCAL_MACHINE: u32 = 0x0002_0000;
    const CERT_STORE_READONLY_FLAG: u32 = 0x0000_8000;
    const HKEY_CURRENT_USER: isize = 0x8000_0001u32 as i32 as isize;
    const KEY_SET_VALUE: u32 = 0x0002;
    const REG_BINARY: u32 = 3;

    let store_name = wide("Remote Desktop");
    let store = unsafe {
        CertOpenStore(
            CERT_STORE_PROV_SYSTEM_W,
            0,
            0,
            CERT_SYSTEM_STORE_LOCAL_MACHINE | CERT_STORE_READONLY_FLAG,
            store_name.as_ptr(),
        )
    };
    if store.is_null() {
        return Err(format!("CertOpenStore(Remote Desktop) failed: {}", std::io::Error::last_os_error()));
    }

    // Newest certificate by NotAfter (offset 72 in CERT_INFO on x64).
    let mut best: Option<(u64, [u8; 32])> = None;
    let mut count = 0usize;
    let mut ctx = ptr::null::<CertContext>();
    loop {
        ctx = unsafe { CertEnumCertificatesInStore(store, ctx) };
        if ctx.is_null() {
            break;
        }
        count += 1;
        let c = unsafe { &*ctx };
        let not_after = if c.p_cert_info.is_null() {
            0u64
        } else {
            unsafe { ptr::read_unaligned((c.p_cert_info as *const u8).add(72) as *const u64) }
        };
        if c.pb_cert_encoded.is_null() || c.cb_cert_encoded == 0 {
            continue;
        }
        let der = unsafe { std::slice::from_raw_parts(c.pb_cert_encoded, c.cb_cert_encoded as usize) };
        if let Some(hash) = sha256_der(der) {
            if best.map(|(na, _)| not_after > na).unwrap_or(true) {
                best = Some((not_after, hash));
            }
        }
        // CertEnumCertificatesInStore frees the previous context.
    }
    unsafe {
        CertCloseStore(store, 0);
    }
    let (_, digest) = best
        .ok_or_else(|| format!("Remote Desktop store has {count} certificate(s), none hashed"))?;

    let subkey = wide("Software\\Microsoft\\Terminal Server Client\\Servers\\localhost");
    let value_name = wide("CertHash");
    let mut hkey: isize = 0;
    let rc = unsafe { RegCreateKeyExW(HKEY_CURRENT_USER, subkey.as_ptr(), 0, ptr::null_mut(), 0, KEY_SET_VALUE, ptr::null_mut(), &mut hkey, ptr::null_mut()) };
    if rc != 0 {
        return Err(format!("RegCreateKeyExW failed: {rc}"));
    }
    let rc = unsafe { RegSetValueExW(hkey, value_name.as_ptr(), 0, REG_BINARY, digest.as_ptr(), digest.len() as u32) };
    unsafe {
        RegCloseKey(hkey);
    }
    if rc != 0 {
        return Err(format!("RegSetValueExW(CertHash) failed: {rc}"));
    }
    Ok(digest)
}

/// The name to type into a Windows remote-logon prompt, derived like
/// ok-script does: Microsoft accounts become `MicrosoftAccount\<email>`, local
/// accounts `<COMPUTERNAME>\<user>`. Display names (e.g. "jianlin peng") are
/// rejected by RDP.
pub fn sign_in_name() -> String {
    #[repr(C)]
    struct UserInfo24 {
        internet_identity: i32,
        flags: u32,
        internet_provider_name: *const u16,
        internet_principal_name: *const u16,
        user_sid: *mut c_void,
    }
    #[link(name = "netapi32")]
    unsafe extern "system" {
        fn NetUserGetInfo(servername: *const u16, username: *const u16, level: u32, bufptr: *mut *mut c_void) -> u32;
        fn NetApiBufferFree(buffer: *mut c_void) -> u32;
    }
    let user = std::env::var("USERNAME").unwrap_or_default();
    let computer = std::env::var("COMPUTERNAME").unwrap_or_default();
    let fallback = format!("{computer}\\{user}");
    if user.is_empty() {
        return fallback;
    }
    let user_w = wide(&user);
    let mut buf: *mut c_void = ptr::null_mut();
    let rc = unsafe { NetUserGetInfo(ptr::null(), user_w.as_ptr(), 24, &mut buf) };
    if rc != 0 || buf.is_null() {
        return fallback;
    }
    let info = unsafe { &*(buf as *const UserInfo24) };
    let cstr = |p: *const u16| -> String {
        if p.is_null() {
            return String::new();
        }
        let mut n = 0usize;
        while unsafe { *p.add(n) } != 0 {
            n += 1;
        }
        String::from_utf16_lossy(unsafe { std::slice::from_raw_parts(p, n) })
    };
    let provider = cstr(info.internet_provider_name);
    let principal = cstr(info.internet_principal_name);
    unsafe {
        NetApiBufferFree(buf);
    }
    if !provider.is_empty() && !principal.is_empty() {
        format!("{provider}\\{principal}")
    } else {
        fallback
    }
}

/// Visible top-level windows `(class, title)`, for diagnostics.
pub fn visible_top_windows() -> Vec<(String, String)> {
    #[link(name = "user32")]
    unsafe extern "system" {
        fn EnumWindows(cb: unsafe extern "system" fn(isize, isize) -> i32, lparam: isize) -> i32;
        fn IsWindowVisible(hwnd: isize) -> i32;
        fn GetWindowTextW(hwnd: isize, buf: *mut u16, max: i32) -> i32;
        fn GetClassNameW(hwnd: isize, buf: *mut u16, max: i32) -> i32;
    }
    unsafe extern "system" fn cb(hwnd: isize, lparam: isize) -> i32 {
        if unsafe { IsWindowVisible(hwnd) } == 0 {
            return 1;
        }
        let mut title = [0u16; 256];
        let mut class = [0u16; 128];
        let n = unsafe { GetWindowTextW(hwnd, title.as_mut_ptr(), 256) };
        let m = unsafe { GetClassNameW(hwnd, class.as_mut_ptr(), 128) };
        let list = unsafe { &mut *(lparam as *mut Vec<(String, String)>) };
        list.push((
            String::from_utf16_lossy(&class[..m.max(0) as usize]),
            String::from_utf16_lossy(&title[..n.max(0) as usize]),
        ));
        1
    }
    let mut list: Vec<(String, String)> = Vec::new();
    unsafe {
        EnumWindows(cb, &mut list as *mut _ as isize);
    }
    list
}

/// Validates `password` for `user`/`domain` against the local logon verifier
/// (`LOGON32_LOGON_INTERACTIVE`, no profile loaded). Returns `Err(win32)` on
/// failure. The password is never logged. A failed call counts as one
/// bad-password attempt, just like an RDP sign-in attempt would.
pub fn check_logon(user: &str, domain: Option<&str>, password: &str) -> Result<(), u32> {
    #[link(name = "advapi32")]
    unsafe extern "system" {
        fn LogonUserW(
            username: *const u16,
            domain: *const u16,
            password: *const u16,
            logon_type: u32,
            logon_provider: u32,
            token: *mut *mut c_void,
        ) -> i32;
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn CloseHandle(h: *mut c_void) -> i32;
    }
    let user_w = wide(user);
    let domain_w = wide(domain.unwrap_or("."));
    let password_w = wide(password);
    let mut token: *mut c_void = ptr::null_mut();
    // LOGON32_LOGON_INTERACTIVE = 2, LOGON32_PROVIDER_DEFAULT = 0.
    let ok = unsafe {
        LogonUserW(
            user_w.as_ptr(),
            domain_w.as_ptr(),
            password_w.as_ptr(),
            2,
            0,
            &mut token,
        )
    };
    if ok != 0 {
        if !token.is_null() {
            unsafe {
                CloseHandle(token);
            }
        }
        Ok(())
    } else {
        Err(std::io::Error::last_os_error().raw_os_error().unwrap_or(0) as u32)
    }
}

// ---------------------------------------------------------------- Windows Credential Manager

pub const CHILD_SESSION_CRED_TARGET: &str = "Neo Limbus/child-session/localhost";

const CRED_TYPE_GENERIC: u32 = 1;
const CRED_PERSIST_LOCAL_MACHINE: u32 = 2;
const CRED_MAX_CREDENTIAL_BLOB_SIZE: usize = 5 * 512;
const ERROR_NOT_FOUND: u32 = 1168;

#[repr(C)]
struct FileTime {
    dw_low_date_time: u32,
    dw_high_date_time: u32,
}

#[repr(C)]
struct CredentialW {
    flags: u32,
    cred_type: u32,
    target_name: *mut u16,
    comment: *mut u16,
    last_written: FileTime,
    credential_blob_size: u32,
    credential_blob: *mut u8,
    persist: u32,
    attribute_count: u32,
    attributes: *mut c_void,
    target_alias: *mut u16,
    user_name: *mut u16,
}

#[link(name = "advapi32")]
unsafe extern "system" {
    fn CredWriteW(credential: *const CredentialW, flags: u32) -> i32;
    fn CredReadW(
        target_name: *const u16,
        cred_type: u32,
        flags: u32,
        credential: *mut *mut CredentialW,
    ) -> i32;
    fn CredDeleteW(target_name: *const u16, cred_type: u32, flags: u32) -> i32;
    fn CredFree(buffer: *mut c_void);
}

pub struct SavedCredential {
    pub user: String,
    pub password: String,
}

impl Drop for SavedCredential {
    fn drop(&mut self) {
        zero_string(&mut self.password);
    }
}

pub fn zero_string(s: &mut String) {
    // SAFETY: writing ASCII 0 bytes keeps UTF-8 valid.
    unsafe {
        for b in s.as_bytes_mut() {
            ptr::write_volatile(b, 0);
        }
    }
    s.clear();
}

fn zero_bytes(buf: &mut [u8]) {
    for b in buf {
        unsafe {
            ptr::write_volatile(b, 0);
        }
    }
}

unsafe fn read_wide_ptr(p: *const u16) -> String {
    if p.is_null() {
        return String::new();
    }
    let mut n = 0usize;
    while unsafe { *p.add(n) } != 0 {
        n += 1;
    }
    String::from_utf16_lossy(unsafe { std::slice::from_raw_parts(p, n) })
}

pub fn save_credential_at(target: &str, user: &str, password: &str) -> Result<(), u32> {
    let mut target_w = wide(target);
    let mut user_w = wide(user);
    let mut comment_w = wide("Neo Limbus child-session RDP credential");
    let mut blob: Vec<u8> = password
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect();
    if blob.len() > CRED_MAX_CREDENTIAL_BLOB_SIZE {
        zero_bytes(&mut blob);
        return Err(87); // ERROR_INVALID_PARAMETER
    }

    let cred = CredentialW {
        flags: 0,
        cred_type: CRED_TYPE_GENERIC,
        target_name: target_w.as_mut_ptr(),
        comment: comment_w.as_mut_ptr(),
        last_written: FileTime {
            dw_low_date_time: 0,
            dw_high_date_time: 0,
        },
        credential_blob_size: blob.len() as u32,
        credential_blob: if blob.is_empty() {
            ptr::null_mut()
        } else {
            blob.as_mut_ptr()
        },
        persist: CRED_PERSIST_LOCAL_MACHINE,
        attribute_count: 0,
        attributes: ptr::null_mut(),
        target_alias: ptr::null_mut(),
        user_name: user_w.as_mut_ptr(),
    };

    let ok = unsafe { CredWriteW(&cred, 0) };
    let err = if ok != 0 {
        0
    } else {
        std::io::Error::last_os_error().raw_os_error().unwrap_or(0) as u32
    };
    zero_bytes(&mut blob);
    if ok != 0 { Ok(()) } else { Err(err) }
}

pub fn load_credential_at(target: &str) -> Result<Option<SavedCredential>, u32> {
    let target_w = wide(target);
    let mut ptr_cred: *mut CredentialW = ptr::null_mut();
    let ok = unsafe { CredReadW(target_w.as_ptr(), CRED_TYPE_GENERIC, 0, &mut ptr_cred) };
    if ok == 0 {
        let code = std::io::Error::last_os_error().raw_os_error().unwrap_or(0) as u32;
        return if code == ERROR_NOT_FOUND {
            Ok(None)
        } else {
            Err(code)
        };
    }
    if ptr_cred.is_null() {
        return Ok(None);
    }

    let result = unsafe {
        let cred = &*ptr_cred;
        let user = read_wide_ptr(cred.user_name);
        let password = if cred.credential_blob.is_null() || cred.credential_blob_size == 0 {
            String::new()
        } else {
            let bytes = std::slice::from_raw_parts(
                cred.credential_blob,
                cred.credential_blob_size as usize,
            );
            if bytes.len() % 2 == 0 {
                let mut units = Vec::with_capacity(bytes.len() / 2);
                for chunk in bytes.chunks_exact(2) {
                    units.push(u16::from_le_bytes([chunk[0], chunk[1]]));
                }
                let decoded = String::from_utf16(&units)
                    .unwrap_or_else(|_| String::from_utf8_lossy(bytes).into_owned());
                for u in &mut units {
                    ptr::write_volatile(u, 0);
                }
                decoded
            } else {
                String::from_utf8_lossy(bytes).into_owned()
            }
        };
        CredFree(ptr_cred.cast());
        SavedCredential { user, password }
    };

    if result.user.is_empty() || result.password.is_empty() {
        Ok(None)
    } else {
        Ok(Some(result))
    }
}

pub fn delete_credential_at(target: &str) -> Result<(), u32> {
    let target_w = wide(target);
    let ok = unsafe { CredDeleteW(target_w.as_ptr(), CRED_TYPE_GENERIC, 0) };
    if ok != 0 {
        Ok(())
    } else {
        let code = std::io::Error::last_os_error().raw_os_error().unwrap_or(0) as u32;
        if code == ERROR_NOT_FOUND {
            Ok(())
        } else {
            Err(code)
        }
    }
}

pub fn save_credential(user: &str, password: &str) -> Result<(), u32> {
    save_credential_at(CHILD_SESSION_CRED_TARGET, user, password)
}

pub fn load_credential() -> Result<Option<SavedCredential>, u32> {
    load_credential_at(CHILD_SESSION_CRED_TARGET)
}

pub fn delete_credential() -> Result<(), u32> {
    delete_credential_at(CHILD_SESSION_CRED_TARGET)
}

/// Returns the saved username (never the password) for UI display.
pub fn saved_credential_user() -> Option<String> {
    match load_credential() {
        Ok(Some(saved)) => Some(saved.user.clone()),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn credential_roundtrip_and_delete() {
        let target = format!("Neo Limbus/test/cred-roundtrip-{}", std::process::id());
        let _ = delete_credential_at(&target);

        assert!(load_credential_at(&target).unwrap().is_none());

        save_credential_at(&target, r"MicrosoftAccount\test@example.com", "p@ss-w0rd!中文").unwrap();
        let loaded = load_credential_at(&target).unwrap().expect("credential should exist");
        assert_eq!(loaded.user, r"MicrosoftAccount\test@example.com");
        assert_eq!(loaded.password, "p@ss-w0rd!中文");
        drop(loaded);

        save_credential_at(&target, r"DESKTOP-TEST\alice", "updated-secret").unwrap();
        let updated = load_credential_at(&target).unwrap().expect("updated credential should exist");
        assert_eq!(updated.user, r"DESKTOP-TEST\alice");
        assert_eq!(updated.password, "updated-secret");
        drop(updated);

        delete_credential_at(&target).unwrap();
        // Deleting again should be idempotent.
        delete_credential_at(&target).unwrap();
        assert!(load_credential_at(&target).unwrap().is_none());
    }
}
