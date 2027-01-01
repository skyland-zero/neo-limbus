/*
 * Remote Desktop ActiveX shim for neo-limbus-viewer.
 *
 * Mirrors the configuration proven in the old NSH component
 * (ui/native/neo-limbus-native/src/rdp.rs, removed): MsRdpClient9NotSafeForScripting inside
 * an AtlAxWin child window, ConnectToChildSession=true, credential prompts
 * disabled, localhost certificate trusted, 1920x1080.
 */
#define COBJMACROS
#include <windows.h>
#include <oleauto.h>
#include <wincrypt.h>
#include <bcrypt.h>
#include <wtsapi32.h>
#include <stdio.h>
#include <stdarg.h>

#include "rdp_shim.h"

/* {8B918B82-7985-4C24-89DF-C33AD2BBFBCD} MsRdpClient9NotSafeForScripting */
static const GUID CLSID_MsRdpClient9 = {
    0x8B918B82, 0x7985, 0x4C24, { 0x89, 0xDF, 0xC3, 0x3A, 0xD2, 0xBB, 0xFB, 0xCD }
};
/* {A0C63C30-F08D-4AB4-907C-34905D770C7D} MsRdpClient10NotSafeForScripting */
static const GUID CLSID_MsRdpClient10 = {
    0xA0C63C30, 0xF08D, 0x4AB4, { 0x90, 0x7C, 0x34, 0x90, 0x5D, 0x77, 0x0C, 0x7D }
};
/* {302D8188-0052-4807-806A-362B628F9AC5} IMsRdpExtendedSettings */
static const GUID IID_IMsRdpExtendedSettings = {
    0x302D8188, 0x0052, 0x4807, { 0x80, 0x6A, 0x36, 0x2B, 0x62, 0x8F, 0x9A, 0xC5 }
};
/* {B3378D90-0728-45C7-8ED7-B6159FB92219} IMsRdpClientNonScriptable3 */
static const GUID IID_IMsRdpClientNonScriptable3 = {
    0xB3378D90, 0x0728, 0x45C7, { 0x8E, 0xD7, 0xB6, 0x15, 0x9F, 0xB9, 0x22, 0x19 }
};
/* {4F6996D5-D7B1-412C-B0FF-063718566907} IMsRdpClientNonScriptable5 */
static const GUID IID_IMsRdpClientNonScriptable5 = {
    0x4F6996D5, 0xD7B1, 0x412C, { 0xB0, 0xFF, 0x06, 0x37, 0x18, 0x56, 0x69, 0x07 }
};

typedef struct IMsRdpExtendedSettings IMsRdpExtendedSettings;
struct IMsRdpExtendedSettingsVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(IMsRdpExtendedSettings *, REFIID, void **);
    ULONG   (STDMETHODCALLTYPE *AddRef)(IMsRdpExtendedSettings *);
    ULONG   (STDMETHODCALLTYPE *Release)(IMsRdpExtendedSettings *);
    HRESULT (STDMETHODCALLTYPE *put_Property)(IMsRdpExtendedSettings *, BSTR, VARIANT *);
    HRESULT (STDMETHODCALLTYPE *get_Property)(IMsRdpExtendedSettings *, BSTR, VARIANT *);
};
struct IMsRdpExtendedSettings {
    const struct IMsRdpExtendedSettingsVtbl *lpVtbl;
};

struct RdpControl {
    HWND ax;
    IUnknown *unknown;
    IDispatch *disp;
    IMsRdpExtendedSettings *ext;
};

static BOOL g_atl_ready = FALSE;

static void set_err(char *err, size_t err_len, const char *fmt, ...) {
    if (!err || err_len == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_len, fmt, ap);
    va_end(ap);
}

static BSTR bstr_from_ascii(const char *s) {
    WCHAR w[512];
    if (!s) s = "";
    if (MultiByteToWideChar(CP_UTF8, 0, s, -1, w, (int)(sizeof(w) / sizeof(w[0]))) <= 0) {
        w[0] = 0;
    }
    return SysAllocString(w);
}

static HRESULT disp_dispid(IDispatch *d, const WCHAR *name, DISPID *out) {
    BSTR b = SysAllocString(name);
    if (!b) return E_OUTOFMEMORY;
    HRESULT hr = d->lpVtbl->GetIDsOfNames(d, &IID_NULL, &b, 1, LOCALE_USER_DEFAULT, out);
    SysFreeString(b);
    return hr;
}

static HRESULT disp_get(IDispatch *d, const WCHAR *name, VARIANT *out) {
    DISPID id = 0;
    HRESULT hr = disp_dispid(d, name, &id);
    if (FAILED(hr)) return hr;
    DISPPARAMS dp = { 0 };
    VariantInit(out);
    return d->lpVtbl->Invoke(d, id, &IID_NULL, LOCALE_USER_DEFAULT,
                             DISPATCH_PROPERTYGET, &dp, out, NULL, NULL);
}

static HRESULT disp_put(IDispatch *d, const WCHAR *name, VARIANT *value) {
    DISPID id = 0;
    HRESULT hr = disp_dispid(d, name, &id);
    if (FAILED(hr)) return hr;
    DISPID put_id = DISPID_PROPERTYPUT;
    DISPPARAMS dp;
    dp.rgvarg = value;
    dp.rgdispidNamedArgs = &put_id;
    dp.cArgs = value ? 1 : 0;
    dp.cNamedArgs = value ? 1 : 0;
    return d->lpVtbl->Invoke(d, id, &IID_NULL, LOCALE_USER_DEFAULT,
                             DISPATCH_PROPERTYPUT, &dp, NULL, NULL, NULL);
}

static HRESULT disp_call0(IDispatch *d, const WCHAR *name) {
    DISPID id = 0;
    HRESULT hr = disp_dispid(d, name, &id);
    if (FAILED(hr)) return hr;
    DISPPARAMS dp = { 0 };
    return d->lpVtbl->Invoke(d, id, &IID_NULL, LOCALE_USER_DEFAULT,
                             DISPATCH_METHOD, &dp, NULL, NULL, NULL);
}

static HRESULT disp_put_bool(IDispatch *d, const WCHAR *name, BOOL v) {
    VARIANT var;
    VariantInit(&var);
    var.vt = VT_BOOL;
    var.boolVal = v ? VARIANT_TRUE : VARIANT_FALSE;
    return disp_put(d, name, &var);
}

static HRESULT disp_put_i4(IDispatch *d, const WCHAR *name, LONG v) {
    VARIANT var;
    VariantInit(&var);
    var.vt = VT_I4;
    var.lVal = v;
    return disp_put(d, name, &var);
}

static HRESULT disp_get_i4(IDispatch *d, const WCHAR *name, LONG *out) {
    VARIANT var;
    HRESULT hr = disp_get(d, name, &var);
    if (FAILED(hr)) return hr;
    if (var.vt == VT_I4) *out = var.lVal;
    else if (var.vt == VT_UI4) *out = (LONG)var.ulVal;
    else if (var.vt == VT_I2) *out = (LONG)var.iVal;
    else hr = E_UNEXPECTED;
    VariantClear(&var);
    return hr;
}

static HRESULT disp_get_bool(IDispatch *d, const WCHAR *name, BOOL *out) {
    VARIANT var;
    HRESULT hr = disp_get(d, name, &var);
    if (FAILED(hr)) return hr;
    if (var.vt == VT_BOOL) *out = (var.boolVal != VARIANT_FALSE);
    else hr = E_UNEXPECTED;
    VariantClear(&var);
    return hr;
}

static HRESULT disp_put_wstr(IDispatch *d, const WCHAR *name, const WCHAR *v) {
    VARIANT var;
    VariantInit(&var);
    var.vt = VT_BSTR;
    var.bstrVal = SysAllocString(v ? v : L"");
    if (!var.bstrVal) return E_OUTOFMEMORY;
    return disp_put(d, name, &var);
}

static IDispatch *disp_get_dispatch(IDispatch *d, const WCHAR *const *names, int count) {
    for (int i = 0; i < count; i++) {
        VARIANT v;
        if (SUCCEEDED(disp_get(d, names[i], &v))) {
            if (v.vt == VT_DISPATCH && v.pdispVal) {
                IDispatch *out = v.pdispVal;
                out->lpVtbl->AddRef(out);
                VariantClear(&v);
                return out;
            }
            VariantClear(&v);
        }
    }
    return NULL;
}

/* Calls the put_ method at vtable `slot` that takes one VARIANT_BOOL. */
static HRESULT put_interface_bool(IUnknown *unk, const GUID *iid, int slot, BOOL value) {
    void *p = NULL;
    HRESULT hr = unk->lpVtbl->QueryInterface(unk, iid, &p);
    if (FAILED(hr) || !p) return FAILED(hr) ? hr : E_NOINTERFACE;
    void **vtbl = *(void ***)p;
    typedef HRESULT (STDMETHODCALLTYPE *put_bool_fn)(void *, VARIANT_BOOL);
    put_bool_fn fn = (put_bool_fn)vtbl[slot];
    hr = fn(p, value ? VARIANT_TRUE : VARIANT_FALSE);
    ((IUnknown *)p)->lpVtbl->Release((IUnknown *)p);
    return hr;
}

static HRESULT ext_put(IMsRdpExtendedSettings *ext, const WCHAR *name, VARIANT *value) {
    BSTR b = SysAllocString(name);
    if (!b) return E_OUTOFMEMORY;
    HRESULT hr = ext->lpVtbl->put_Property(ext, b, value);
    SysFreeString(b);
    return hr;
}

static HRESULT ext_put_bool(IMsRdpExtendedSettings *ext, const WCHAR *name, BOOL v) {
    VARIANT var;
    VariantInit(&var);
    var.vt = VT_BOOL;
    var.boolVal = v ? VARIANT_TRUE : VARIANT_FALSE;
    return ext_put(ext, name, &var);
}

static HRESULT ext_get_bool(IMsRdpExtendedSettings *ext, const WCHAR *name, BOOL *out) {
    BSTR b = SysAllocString(name);
    if (!b) return E_OUTOFMEMORY;
    VARIANT var;
    VariantInit(&var);
    HRESULT hr = ext->lpVtbl->get_Property(ext, b, &var);
    SysFreeString(b);
    if (SUCCEEDED(hr)) {
        *out = (var.vt == VT_BOOL && var.boolVal != VARIANT_FALSE);
        VariantClear(&var);
    }
    return hr;
}

static HRESULT ext_get_u4(IMsRdpExtendedSettings *ext, const WCHAR *name, ULONG *out) {
    BSTR b = SysAllocString(name);
    if (!b) return E_OUTOFMEMORY;
    VARIANT var;
    VariantInit(&var);
    HRESULT hr = ext->lpVtbl->get_Property(ext, b, &var);
    SysFreeString(b);
    if (SUCCEEDED(hr)) {
        if (var.vt == VT_UI4) *out = var.ulVal;
        else if (var.vt == VT_I4 && var.lVal >= 0) *out = (ULONG)var.lVal;
        else hr = E_UNEXPECTED;
        VariantClear(&var);
    }
    return hr;
}

static IDispatch *get_advanced_settings(IDispatch *disp) {
    static const WCHAR *const adv_names[] = {
        L"AdvancedSettings9", L"AdvancedSettings8", L"AdvancedSettings7"
    };
    return disp_get_dispatch(disp, adv_names, 3);
}

/*
 * Keeps the child session at a fixed 1920x1080 and enables SmartSizing so any
 * resize of the AtlAxWin child only scales the rendered bitmap client-side.
 * UpdateSessionDisplaySettings / SyncSessionDisplaySettings are never called.
 */
static HRESULT apply_smart_sizing(RdpControl *c, char *err, size_t err_len) {
    IDispatch *adv = get_advanced_settings(c->disp);
    if (!adv) {
        set_err(err, err_len, "AdvancedSettings unavailable for SmartSizing");
        return E_NOINTERFACE;
    }
    HRESULT hr = disp_put_bool(adv, L"SmartSizing", TRUE);
    BOOL on = FALSE;
    HRESULT ghr = SUCCEEDED(hr) ? disp_get_bool(adv, L"SmartSizing", &on) : hr;
    adv->lpVtbl->Release(adv);
    if (FAILED(hr)) {
        set_err(err, err_len, "put SmartSizing=true failed: 0x%08lX", (unsigned long)hr);
        return hr;
    }
    if (FAILED(ghr) || !on) {
        set_err(err, err_len, "SmartSizing did not stick (hr=0x%08lX, on=%d)",
                (unsigned long)ghr, (int)on);
        return FAILED(ghr) ? ghr : E_FAIL;
    }
    return S_OK;
}

static HRESULT enforce_fixed_display(RdpControl *c, char *err, size_t err_len) {
    HRESULT hr = disp_put_i4(c->disp, L"DesktopWidth", RDP_DESKTOP_WIDTH);
    if (FAILED(hr)) {
        set_err(err, err_len, "put DesktopWidth=%d failed: 0x%08lX",
                RDP_DESKTOP_WIDTH, (unsigned long)hr);
        return hr;
    }
    hr = disp_put_i4(c->disp, L"DesktopHeight", RDP_DESKTOP_HEIGHT);
    if (FAILED(hr)) {
        set_err(err, err_len, "put DesktopHeight=%d failed: 0x%08lX",
                RDP_DESKTOP_HEIGHT, (unsigned long)hr);
        return hr;
    }

    LONG w = 0, h = 0;
    HRESULT w_hr = disp_get_i4(c->disp, L"DesktopWidth", &w);
    HRESULT h_hr = disp_get_i4(c->disp, L"DesktopHeight", &h);
    if (FAILED(w_hr) || FAILED(h_hr) || w != RDP_DESKTOP_WIDTH || h != RDP_DESKTOP_HEIGHT) {
        set_err(err, err_len, "Desktop size did not stick (%ldx%ld, hr=0x%08lX/0x%08lX)",
                (long)w, (long)h, (unsigned long)w_hr, (unsigned long)h_hr);
        return E_FAIL;
    }

    return apply_smart_sizing(c, err, err_len);
}

/* --------------------------------------------------------------- ATL */

typedef BOOL (WINAPI *PFN_ATL_AX_WIN_INIT)(void);
typedef HRESULT (WINAPI *PFN_ATL_AX_GET_CONTROL)(HWND, IUnknown **);

static PFN_ATL_AX_WIN_INIT p_atl_init = NULL;
static PFN_ATL_AX_GET_CONTROL p_atl_get_control = NULL;

HRESULT rdp_shim_init(char *err, size_t err_len) {
    if (g_atl_ready) return S_OK;
    HMODULE atl = LoadLibraryExW(L"atl.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!atl) {
        set_err(err, err_len, "LoadLibraryExW(atl.dll) failed: %lu", GetLastError());
        return E_FAIL;
    }
    p_atl_init = (PFN_ATL_AX_WIN_INIT)(void *)GetProcAddress(atl, "AtlAxWinInit");
    p_atl_get_control = (PFN_ATL_AX_GET_CONTROL)(void *)GetProcAddress(atl, "AtlAxGetControl");
    if (!p_atl_init || !p_atl_get_control) {
        set_err(err, err_len, "atl.dll lacks AtlAxWinInit/AtlAxGetControl");
        return E_FAIL;
    }
    if (!p_atl_init()) {
        set_err(err, err_len, "AtlAxWinInit() failed");
        return E_FAIL;
    }
    g_atl_ready = TRUE;
    return S_OK;
}

int rdp_shim_ready(void) {
    return g_atl_ready ? 1 : 0;
}

/* ------------------------------------------------------------- control */

/*
 * Latency / throughput tuning for the loopback child session (see
 * IMsRdpClientAdvancedSettings::PerformanceFlags):
 *   disable wallpaper, full-window drag, menu animations, theming,
 *   cursor shadow and cursor settings; keep font smoothing and desktop
 *   composition (the child session's game renders through DWM).
 */
#define RDP_PERF_FLAGS (0x0001 | 0x0002 | 0x0004 | 0x0008 | 0x0020 | 0x0040 | 0x0080 | 0x0100)
/* Mouse moves are batched to one event per 100 ms by default. */
#define RDP_MIN_INPUT_SEND_INTERVAL_MS 0
/* CONNECTION_TYPE_LAN: the loopback has no bandwidth limit, so do not let
 * the server throttle frames for a WAN/modem link. */
#define RDP_NETWORK_CONNECTION_TYPE 6
/* AUDIO_MODE_REDIRECT: bring the child session's audio to this computer so the
 * game is audible in the parent session (default; keep it on). */
#define RDP_AUDIO_REDIRECTION_MODE 0

RdpControl *rdp_shim_create(HWND parent, int width, int height, char *err, size_t err_len) {
    if (!g_atl_ready) {
        if (FAILED(rdp_shim_init(err, err_len))) return NULL;
    }

    RdpControl *c = (RdpControl *)calloc(1, sizeof(RdpControl));
    if (!c) {
        set_err(err, err_len, "out of memory");
        return NULL;
    }

    for (int attempt = 0; attempt < 2; attempt++) {
        const WCHAR *clsid_text = attempt == 0
            ? L"{8B918B82-7985-4C24-89DF-C33AD2BBFBCD}"
            : L"{A0C63C30-F08D-4AB4-907C-34905D770C7D}";

        c->ax = CreateWindowExW(
            0, L"AtlAxWin", clsid_text,
            WS_CHILD | WS_CLIPCHILDREN | WS_VISIBLE,
            0, 0, width > 0 ? width : RDP_DESKTOP_WIDTH, height > 0 ? height : RDP_DESKTOP_HEIGHT,
            parent, NULL, GetModuleHandleW(NULL), NULL);
        if (!c->ax) {
            set_err(err, err_len, "CreateWindowExW(AtlAxWin) failed: %lu", GetLastError());
            continue;
        }

        IUnknown *unk = NULL;
        HRESULT hr = p_atl_get_control(c->ax, &unk);
        if (FAILED(hr) || !unk) {
            set_err(err, err_len, "AtlAxGetControl failed: 0x%08lX", (unsigned long)hr);
            DestroyWindow(c->ax);
            c->ax = NULL;
            continue;
        }
        c->unknown = unk;

        hr = unk->lpVtbl->QueryInterface(unk, &IID_IDispatch, (void **)&c->disp);
        if (FAILED(hr) || !c->disp) {
            set_err(err, err_len, "QueryInterface(IDispatch) failed: 0x%08lX", (unsigned long)hr);
            goto fail;
        }
        hr = unk->lpVtbl->QueryInterface(unk, &IID_IMsRdpExtendedSettings, (void **)&c->ext);
        if (FAILED(hr) || !c->ext) {
            set_err(err, err_len, "QueryInterface(IMsRdpExtendedSettings) failed: 0x%08lX", (unsigned long)hr);
            goto fail;
        }
        break;
    }

    if (!c->ax || !c->disp || !c->ext) {
        if (err && !err[0]) set_err(err, err_len, "could not create the RDP control");
        goto fail;
    }

    /* No Windows Security prompt: it would disable the whole viewer. */
    {
        HRESULT a = put_interface_bool(c->unknown, &IID_IMsRdpClientNonScriptable3, 19, FALSE);
        HRESULT b = put_interface_bool(c->unknown, &IID_IMsRdpClientNonScriptable5, 63, FALSE);
        (void)a;
        (void)b;
    }

    disp_put_wstr(c->disp, L"Server", L"localhost");
    disp_put_i4(c->disp, L"ColorDepth", 32);

    IDispatch *adv = get_advanced_settings(c->disp);
    if (adv) {
        disp_put_bool(adv, L"EnableCredSspSupport", TRUE);
        disp_put_i4(adv, L"AuthenticationLevel", 0);
        disp_put_bool(adv, L"RedirectDrives", FALSE);
        disp_put_bool(adv, L"RedirectPrinters", FALSE);
        disp_put_bool(adv, L"RedirectClipboard", FALSE);
        disp_put_bool(adv, L"EnableAutoReconnect", FALSE);
        disp_put_i4(adv, L"MaxReconnectAttempts", 0);
        disp_put_i4(adv, L"minInputSendInterval", RDP_MIN_INPUT_SEND_INTERVAL_MS);
        disp_put_i4(adv, L"PerformanceFlags", RDP_PERF_FLAGS);
        disp_put_i4(adv, L"NetworkConnectionType", RDP_NETWORK_CONNECTION_TYPE);
        disp_put_i4(adv, L"AudioRedirectionMode", RDP_AUDIO_REDIRECTION_MODE);
        disp_put_bool(adv, L"AudioCaptureRedirectionMode", FALSE);
        adv->lpVtbl->Release(adv);
    }

    if (FAILED(enforce_fixed_display(c, err, err_len))) {
        goto fail;
    }

    static const WCHAR *const sec_names[] = { L"SecuredSettings3", L"SecuredSettings2" };
    IDispatch *sec = disp_get_dispatch(c->disp, sec_names, 2);
    if (sec) {
        disp_put_i4(sec, L"KeyboardHookMode", 1);
        sec->lpVtbl->Release(sec);
    }

    if (FAILED(ext_put_bool(c->ext, L"ConnectToChildSession", TRUE))) {
        set_err(err, err_len, "IMsRdpExtendedSettings: ConnectToChildSession failed");
        goto fail;
    }
    ext_put_bool(c->ext, L"IgnoreServerGeneratedMouseMoves", TRUE);

    /* Loopback child session: share the frame buffer between the sessions
     * instead of encoding/decoding it, and ask for hardware-assisted
     * decoding. Both only take effect when set before Connect(). */
    ext_put_bool(c->ext, L"EnableFrameBufferRedirection", TRUE);
    ext_put_bool(c->ext, L"EnableHardwareMode", TRUE);

    /* Read back the child-session switch: without it Connect() would dial
     * localhost as a remote server instead of creating a child session. */
    {
        BOOL on = FALSE;
        if (FAILED(ext_get_bool(c->ext, L"ConnectToChildSession", &on)) || !on) {
            set_err(err, err_len, "ConnectToChildSession did not stick");
            goto fail;
        }
    }

    EnableWindow(c->ax, TRUE); /* interactive by default, like Remote Desktop */
    return c;

fail:
    rdp_shim_destroy(c);
    return NULL;
}

HWND rdp_shim_hwnd(RdpControl *control) {
    return control ? control->ax : NULL;
}

HRESULT rdp_shim_ensure_smart_sizing(RdpControl *control, char *err, size_t err_len) {
    if (!control || !control->disp) return E_FAIL;
    return apply_smart_sizing(control, err, err_len);
}

void rdp_shim_describe_display(RdpControl *control, char *out, size_t out_len) {
    if (!out || out_len == 0) return;
    if (!control || !control->disp) {
        snprintf(out, out_len, "control=null");
        return;
    }
    LONG w = -1, h = -1;
    BOOL smart = FALSE;
    HRESULT w_hr = disp_get_i4(control->disp, L"DesktopWidth", &w);
    HRESULT h_hr = disp_get_i4(control->disp, L"DesktopHeight", &h);
    HRESULT s_hr = E_NOINTERFACE;
    IDispatch *adv = get_advanced_settings(control->disp);
    if (adv) {
        s_hr = disp_get_bool(adv, L"SmartSizing", &smart);
    }
    ULONG zoom = 0, desk_scale = 0, dev_scale = 0;
    HRESULT z_hr = control->ext ? ext_get_u4(control->ext, L"ZoomLevel", &zoom) : E_NOINTERFACE;
    HRESULT ds_hr = control->ext ? ext_get_u4(control->ext, L"DesktopScaleFactor", &desk_scale) : E_NOINTERFACE;
    HRESULT dv_hr = control->ext ? ext_get_u4(control->ext, L"DeviceScaleFactor", &dev_scale) : E_NOINTERFACE;

    /* Tuning readback: shows in the viewer log whether each knob stuck. */
    LONG min_input = -1, perf_flags = -1, net_type = -1, audio_mode = -1;
    HRESULT mi_hr = E_NOINTERFACE, pf_hr = E_NOINTERFACE, nt_hr = E_NOINTERFACE, au_hr = E_NOINTERFACE;
    BOOL fbr = FALSE;
    HRESULT fbr_hr = control->ext ? ext_get_bool(control->ext, L"EnableFrameBufferRedirection", &fbr) : E_NOINTERFACE;
    if (adv) {
        mi_hr = disp_get_i4(adv, L"minInputSendInterval", &min_input);
        pf_hr = disp_get_i4(adv, L"PerformanceFlags", &perf_flags);
        nt_hr = disp_get_i4(adv, L"NetworkConnectionType", &net_type);
        au_hr = disp_get_i4(adv, L"AudioRedirectionMode", &audio_mode);
        adv->lpVtbl->Release(adv);
    }
    snprintf(out, out_len,
             "desktop=%ldx%ld(hr=0x%lX/0x%lX) smartSizing=%d(hr=0x%lX) zoom=%lu(hr=0x%lX) scale=%lu/%lu(hr=0x%lX/0x%lX) "
             "inputMs=%ld(hr=0x%lX) perf=0x%lX(hr=0x%lX) net=%ld(hr=0x%lX) audio=%ld(hr=0x%lX) fbr=%d(hr=0x%lX)",
             (long)w, (long)h, (unsigned long)w_hr, (unsigned long)h_hr,
             (int)smart, (unsigned long)s_hr,
             (unsigned long)zoom, (unsigned long)z_hr,
             (unsigned long)desk_scale, (unsigned long)dev_scale,
             (unsigned long)ds_hr, (unsigned long)dv_hr,
             (long)min_input, (unsigned long)mi_hr,
             (unsigned long)perf_flags, (unsigned long)pf_hr,
             (long)net_type, (unsigned long)nt_hr,
             (long)audio_mode, (unsigned long)au_hr,
             (int)fbr, (unsigned long)fbr_hr);
}

HRESULT rdp_shim_connect(RdpControl *control, const WCHAR *user, const WCHAR *password,
                         char *err, size_t err_len) {
    if (!control || !control->disp) return E_FAIL;

    HRESULT hr = ext_put_bool(control->ext, L"ConnectToChildSession", TRUE);
    if (FAILED(hr)) {
        set_err(err, err_len, "ConnectToChildSession put failed: 0x%08lX", (unsigned long)hr);
        return hr;
    }

    hr = enforce_fixed_display(control, err, err_len);
    if (FAILED(hr)) {
        return hr;
    }

    if (user && user[0]) {
        const WCHAR *slash = wcschr(user, L'\\');
        if (slash) {
            WCHAR domain[256];
            size_t n = (size_t)(slash - user);
            if (n >= sizeof(domain) / sizeof(domain[0])) n = sizeof(domain) / sizeof(domain[0]) - 1;
            memcpy(domain, user, n * sizeof(WCHAR));
            domain[n] = 0;
            disp_put_wstr(control->disp, L"Domain", domain);
            disp_put_wstr(control->disp, L"UserName", slash + 1);
        } else {
            disp_put_wstr(control->disp, L"UserName", user);
        }
    }

    if (password && password[0]) {
        static const WCHAR *const adv_names[] = {
            L"AdvancedSettings9", L"AdvancedSettings8", L"AdvancedSettings7"
        };
        IDispatch *adv = disp_get_dispatch(control->disp, adv_names, 3);
        if (adv) {
            disp_put_wstr(adv, L"ClearTextPassword", password);
            adv->lpVtbl->Release(adv);
        }
    }

    hr = disp_call0(control->disp, L"Connect");
    if (FAILED(hr)) {
        set_err(err, err_len, "Connect() failed: 0x%08lX", (unsigned long)hr);
    }
    return hr;
}

HRESULT rdp_shim_disconnect(RdpControl *control) {
    if (!control || !control->disp) return E_FAIL;
    return disp_call0(control->disp, L"Disconnect");
}

int rdp_shim_connected(RdpControl *control) {
    if (!control || !control->disp) return -1;
    VARIANT v;
    if (FAILED(disp_get(control->disp, L"Connected", &v))) return -1;
    int out = -1;
    if (v.vt == VT_I4) out = v.lVal;
    else if (v.vt == VT_I2) out = (int)v.iVal;
    else if (v.vt == VT_BOOL) out = v.boolVal != VARIANT_FALSE;
    VariantClear(&v);
    return out;
}

long rdp_shim_disconnect_reason(RdpControl *control) {
    if (!control || !control->disp) return -1;
    VARIANT v;
    if (FAILED(disp_get(control->disp, L"ExtendedDisconnectReason", &v))) return -1;
    long out = -1;
    if (v.vt == VT_I4) out = v.lVal;
    else if (v.vt == VT_I2) out = (long)v.iVal;
    VariantClear(&v);
    return out;
}

void rdp_shim_destroy(RdpControl *control) {
    if (!control) return;
    if (control->disp) {
        disp_call0(control->disp, L"Disconnect");
    }
    if (control->ext) control->ext->lpVtbl->Release(control->ext);
    if (control->disp) control->disp->lpVtbl->Release(control->disp);
    if (control->unknown) control->unknown->lpVtbl->Release(control->unknown);
    /* Deliberately not DestroyWindow(control->ax): in-process destruction of
     * the ActiveX window can crash the RDP control's RPC thread
     * (0xc000041d). The process exits right after; Windows reclaims it. */
    free(control);
}

/* ------------------------------------------------------- certificate trust */

static int sha256_bytes(const BYTE *data, DWORD len, BYTE out[32]) {
    BCRYPT_ALG_HANDLE alg = NULL;
    BCRYPT_HASH_HANDLE hash = NULL;
    ULONG object_len = 0, got = 0;
    BYTE *object = NULL;
    int ok = 0;

    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, NULL, 0) < 0) goto done;
    if (BCryptGetProperty(alg, BCRYPT_OBJECT_LENGTH, (PUCHAR)&object_len,
                          sizeof object_len, &got, 0) < 0 || object_len == 0) goto done;
    object = (BYTE *)malloc(object_len);
    if (!object) goto done;
    if (BCryptCreateHash(alg, &hash, object, object_len, NULL, 0, 0) < 0) goto done;
    if (BCryptHashData(hash, (PUCHAR)data, len, 0) < 0) goto done;
    if (BCryptFinishHash(hash, out, 32, 0) < 0) goto done;
    ok = 1;

done:
    if (hash) BCryptDestroyHash(hash);
    if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    free(object);
    return ok;
}

HRESULT rdp_shim_trust_localhost_cert(char *err, size_t err_len) {
    static const WCHAR nul[] = L""; /* silence some analyzers */
    (void)nul;

    HCERTSTORE store = CertOpenStore(
        CERT_STORE_PROV_SYSTEM_W, 0, 0,
        CERT_SYSTEM_STORE_LOCAL_MACHINE | CERT_STORE_READONLY_FLAG,
        L"Remote Desktop");
    if (!store) {
        set_err(err, err_len, "CertOpenStore(Remote Desktop) failed: %lu", GetLastError());
        return E_FAIL;
    }

    ULONGLONG best_after = 0;
    BYTE best_hash[64];
    DWORD best_len = 0;
    DWORD count = 0;
    PCCERT_CONTEXT ctx = NULL;
    while ((ctx = CertEnumCertificatesInStore(store, ctx)) != NULL) {
        count++;
        if (!ctx->pbCertEncoded || ctx->cbCertEncoded == 0) continue;
        ULONGLONG after = ctx->pCertInfo
            ? (((ULARGE_INTEGER){ .LowPart = ctx->pCertInfo->NotAfter.dwLowDateTime,
                                  .HighPart = ctx->pCertInfo->NotAfter.dwHighDateTime }).QuadPart)
            : 0;
        BYTE hash[64];
        DWORD hash_len = 0;
        if (sha256_bytes(ctx->pbCertEncoded, ctx->cbCertEncoded, hash)
            && (best_len == 0 || after >= best_after)) {
            best_after = after;
            best_len = 32;
            memcpy(best_hash, hash, 32);
        }
    }
    CertCloseStore(store, 0);

    if (!best_len) {
        set_err(err, err_len, "Remote Desktop store has %lu certificate(s), none hashed", count);
        return E_FAIL;
    }

    HKEY key = NULL;
    LONG rc = RegCreateKeyExW(HKEY_CURRENT_USER,
                              L"Software\\Microsoft\\Terminal Server Client\\Servers\\localhost",
                              0, NULL, 0, KEY_SET_VALUE, NULL, &key, NULL);
    if (rc != ERROR_SUCCESS) {
        set_err(err, err_len, "RegCreateKeyExW failed: %ld", rc);
        return E_FAIL;
    }
    rc = RegSetValueExW(key, L"CertHash", 0, REG_BINARY, best_hash, best_len);
    RegCloseKey(key);
    if (rc != ERROR_SUCCESS) {
        set_err(err, err_len, "RegSetValueExW(CertHash) failed: %ld", rc);
        return E_FAIL;
    }
    return S_OK;
}

// Zig's bundled Windows headers omit WTSGetChildSessionId.
BOOL WINAPI WTSGetChildSessionId(DWORD *session);

int rdp_shim_child_session_id(void) {
    DWORD session = 0;
    if (!WTSGetChildSessionId(&session)) return -1;
    if (session == 0 || session == 0xFFFFFFFFu) return -1;
    return (int)session;
}
