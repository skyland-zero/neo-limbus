//! neo-aalc native crate.
//!
//! Exports no JS components of its own; on Windows it registers the native
//! component `neo-aalc.session`, a child window hosting the Remote Desktop
//! ActiveX control in child-session mode (1920x1080), embedded in the NSH
//! window through `NativeComponent::window`.

use nsh_core::prelude::*;

#[native_module("neo-aalc-native")]
fn native(_registry: &mut Registry) {}

#[cfg(target_os = "windows")]
mod rdp;
#[cfg(target_os = "windows")]
mod win;

#[cfg(target_os = "windows")]
#[native_components(windows)]
fn components(components: &nsh_platform_windows::Components) {
    rdp::register(components);
}
