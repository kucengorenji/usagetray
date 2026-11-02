//! Build helpers: `cargo xtask bundle-macos [--target <triple>]... [--out <dir>]` and
//! `cargo xtask icon` (regenerates the Windows app icon).
//!
//! Builds the menu bar app (and the `usagetray` binary, which is bundled too), merges
//! several targets with `lipo`, writes `UsageTray.app` and signs it. Signing uses
//! `APPLE_SIGN_IDENTITY` (Developer ID, hardened runtime) or falls back to ad-hoc.

mod icon;

use std::path::{Path, PathBuf};
use std::process::Command;

const BUNDLE_ID: &str = "dev.kucengorenji.usagetray";

fn run(cmd: &mut Command) -> Result<(), String> {
    let status = cmd.status().map_err(|e| format!("{cmd:?}: {e}"))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("{cmd:?} failed with {status}"))
    }
}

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

fn info_plist(version: &str) -> String {
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>UsageTray</string>
  <key>CFBundleExecutable</key><string>UsageTray</string>
  <key>CFBundleIdentifier</key><string>{BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>UsageTray</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>{version}</string>
  <key>CFBundleVersion</key><string>{version}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
"#
    )
}

fn build(bin_pkg: &str, target: Option<&str>) -> Result<PathBuf, String> {
    let mut cmd = Command::new(std::env::var("CARGO").unwrap_or_else(|_| "cargo".into()));
    cmd.current_dir(root())
        .args(["build", "--release", "--locked", "-p", bin_pkg]);
    if let Some(t) = target {
        cmd.args(["--target", t]);
    }
    run(&mut cmd)?;
    let dir = match target {
        Some(t) => root().join("target").join(t).join("release"),
        None => root().join("target/release"),
    };
    Ok(dir)
}

fn merged(name: &str, dirs: &[PathBuf], out: &Path) -> Result<(), String> {
    if dirs.len() == 1 {
        std::fs::copy(dirs[0].join(name), out).map_err(|e| e.to_string())?;
        return Ok(());
    }
    let mut cmd = Command::new("lipo");
    cmd.arg("-create").arg("-output").arg(out);
    for d in dirs {
        cmd.arg(d.join(name));
    }
    run(&mut cmd)
}

fn bundle_macos(targets: &[String], out: &Path) -> Result<PathBuf, String> {
    let mut dirs = Vec::new();
    if targets.is_empty() {
        build("usagetray-macos", None)?;
        dirs.push(build("usagetray-tui", None)?);
    } else {
        for t in targets {
            build("usagetray-macos", Some(t))?;
            dirs.push(build("usagetray-tui", Some(t))?);
        }
    }
    let app = out.join("UsageTray.app");
    let _ = std::fs::remove_dir_all(&app);
    let macos = app.join("Contents/MacOS");
    std::fs::create_dir_all(&macos).map_err(|e| e.to_string())?;
    std::fs::create_dir_all(app.join("Contents/Resources")).map_err(|e| e.to_string())?;
    merged("usagetray-macos", &dirs, &macos.join("UsageTray"))?;
    // Case-insensitive filesystems would merge `usagetray` with `UsageTray`, so the CLI goes in Helpers.
    let helpers = app.join("Contents/Helpers");
    std::fs::create_dir_all(&helpers).map_err(|e| e.to_string())?;
    merged("usagetray", &dirs, &helpers.join("usagetray"))?;
    std::fs::write(app.join("Contents/Info.plist"), info_plist(&version()))
        .map_err(|e| e.to_string())?;
    std::fs::write(app.join("Contents/PkgInfo"), "APPL????").map_err(|e| e.to_string())?;
    let identity = std::env::var("APPLE_SIGN_IDENTITY").unwrap_or_default();
    let mut cmd = Command::new("codesign");
    cmd.args(["--force", "--deep", "--timestamp=none"]);
    if identity.is_empty() {
        cmd.args(["--sign", "-"]);
    } else {
        cmd.args(["--options", "runtime", "--timestamp", "--sign", &identity]);
    }
    cmd.arg(&app);
    run(&mut cmd)?;
    Ok(app)
}

fn main() {
    let mut args = std::env::args().skip(1);
    let task = args.next().unwrap_or_default();
    let mut targets = Vec::new();
    let mut out = root().join("dist");
    while let Some(a) = args.next() {
        match a.as_str() {
            "--target" => targets.extend(args.next()),
            "--out" => out = args.next().map(PathBuf::from).unwrap_or(out),
            other => {
                eprintln!("unknown argument {other}");
                std::process::exit(2);
            }
        }
    }
    let result = match task.as_str() {
        "bundle-macos" => bundle_macos(&targets, &out).map(|app| println!("{}", app.display())),
        "icon" => {
            let path = root().join("crates/windows/assets/usagetray.ico");
            icon::write(&path).map(|()| println!("{}", path.display()))
        }
        "version" => {
            println!("{}", version());
            Ok(())
        }
        _ => Err(
            "usage: cargo xtask bundle-macos [--target <triple>]... [--out <dir>] | icon | version"
                .into(),
        ),
    };
    if let Err(e) = result {
        eprintln!("xtask: {e}");
        std::process::exit(1);
    }
}
