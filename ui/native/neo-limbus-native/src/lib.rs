//! neo-limbus native crate.
//!
//! On Windows it registers `neo-limbus.preview`, the NSH-side console preview:
//! it starts and drives `neo-limbus-viewer.exe` (a plain Win32 window hosting
//! the RDP ActiveX control) over stdin/stdout JSON, and captures the viewer
//! window with Windows Graphics Capture at a low rate. The RDP surface is
//! DirectX, so PrintWindow/BitBlt cannot see it; WGC can.

use nsh_core::prelude::*;

#[native_module("neo-limbus-native")]
fn native(_registry: &mut Registry) {}

#[cfg(target_os = "windows")]
mod preview;
#[cfg(target_os = "windows")]
mod win;

#[cfg(target_os = "windows")]
#[native_components(windows)]
fn components(components: &nsh_platform_windows::Components) {
    preview::register(components);
}
