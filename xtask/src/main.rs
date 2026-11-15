//! Build helpers: `cargo xtask icon` (regenerates the Windows app icon) and
//! `cargo xtask version`.
//!
//! The macOS app is built by Xcode (`apps/macos/build.sh`), not here.

mod icon;

use std::path::{Path, PathBuf};

fn version() -> String {
    let manifest = std::fs::read_to_string(root().join("Cargo.toml")).unwrap_or_default();
    manifest
        .lines()
        .find_map(|l| l.strip_prefix("version = \""))
        .map(|v| v.trim_end_matches('"').to_string())
        .unwrap_or_else(|| "0.0.0".into())
}

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .to_path_buf()
}

fn main() {
    let task = std::env::args().nth(1).unwrap_or_default();
    let result = match task.as_str() {
        "icon" => {
            let path = root().join("crates/windows/assets/usagetray.ico");
            icon::write(&path).map(|()| println!("{}", path.display()))
        }
        "version" => {
            println!("{}", version());
            Ok(())
        }
        _ => Err("usage: cargo xtask icon | version".to_string()),
    };
    if let Err(e) = result {
        eprintln!("xtask: {e}");
        std::process::exit(1);
    }
}
