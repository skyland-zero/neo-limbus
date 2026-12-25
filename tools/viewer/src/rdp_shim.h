#pragma once
#include <windows.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * A Remote Desktop ActiveX control in child-session mode, hosted in an
 * AtlAxWin child window of `parent`.
 *
 * Every viewer process creates one control and connects once. A fresh control
 * (and process) is what auto-unlocks an already locked child session, so the
 * viewer never reuses or destroys a control: it disconnects and exits.
 */
typedef struct RdpControl RdpControl;

/* Loads atl.dll and calls AtlAxWinInit(). Call once before rdp_shim_create. */
HRESULT rdp_shim_init(char *err, size_t err_len);
int rdp_shim_ready(void);

#define RDP_DESKTOP_WIDTH 1920
#define RDP_DESKTOP_HEIGHT 1080

/*
 * Creates the AtlAxWin child and the control, applies the static properties
 * (localhost, fixed 1920x1080 with SmartSizing client-side scaling, child
 * session, no credential prompts, no redirections), and returns it.
 * `ax` is sized and centered as 16:9 by the caller on WM_SIZE.
 */
RdpControl *rdp_shim_create(HWND parent, int width, int height, char *err, size_t err_len);

HWND rdp_shim_hwnd(RdpControl *control);

/* Re-asserts SmartSizing=TRUE (safe while connected) so window resizing only
 * scales the client image and never changes the child session resolution. */
HRESULT rdp_shim_ensure_smart_sizing(RdpControl *control, char *err, size_t err_len);

/* Formats current DesktopWidth/DesktopHeight/SmartSizing/extended scale props. */
void rdp_shim_describe_display(RdpControl *control, char *out, size_t out_len);

/* Sets Domain/UserName/ClearTextPassword, then Connect(). */
HRESULT rdp_shim_connect(RdpControl *control, const wchar_t *user, const wchar_t *password,
                         char *err, size_t err_len);

HRESULT rdp_shim_disconnect(RdpControl *control);

/* 1 connected, 0 not, -1 could not read the property. */
int rdp_shim_connected(RdpControl *control);

/* ExtendedDisconnectReason, or -1. */
long rdp_shim_disconnect_reason(RdpControl *control);

/* Releases interfaces. Does not destroy the control window (see viewer.c). */
void rdp_shim_destroy(RdpControl *control);

/* HKCU CertHash for localhost from the machine's Remote Desktop certificate. */
HRESULT rdp_shim_trust_localhost_cert(char *err, size_t err_len);

/* WTSGetChildSessionId() or -1. */
int rdp_shim_child_session_id(void);

#ifdef __cplusplus
}
#endif
