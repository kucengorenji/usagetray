//! UsageTray menu bar app for macOS: native AppKit through `objc2`, no webview.

#[cfg(target_os = "macos")]
mod app;
#[cfg(target_os = "macos")]
mod appkit;

#[cfg(target_os = "macos")]
fn main() {
    app::main();
}

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("The UsageTray menu bar app is macOS only. Use `usagetray` in the terminal.");
    std::process::exit(1);
}
