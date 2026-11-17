//! UsageTray for Windows: a notch at the top of the screen that opens on hover to show every
//! AI plan's limits, token usage and cost, and what is playing. Native Win32 with Direct2D and DirectComposition,
//! no webview.

#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
mod anim;
#[cfg(windows)]
mod app;
#[cfg(windows)]
mod audio;
#[cfg(windows)]
mod gfx;
#[cfg(windows)]
mod logos;
#[cfg(windows)]
mod media;
#[cfg(windows)]
mod paint;
#[cfg(windows)]
mod prefs;
#[cfg(windows)]
mod tray;

#[cfg(windows)]
fn main() {
    app::main();
}

#[cfg(not(windows))]
fn main() {
    eprintln!("The UsageTray notch app is Windows only. Use `usagetray` in the terminal.");
    std::process::exit(1);
}
