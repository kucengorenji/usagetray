//! Embeds the app icon, the manifest (per-monitor DPI, modern controls) and version info.

use std::path::PathBuf;

fn main() {
    println!("cargo:rerun-if-changed=assets");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let assets =
        PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").expect("manifest dir")).join("assets");
    let out = PathBuf::from(std::env::var("OUT_DIR").expect("out dir"));
    let version = std::env::var("CARGO_PKG_VERSION").expect("version");
    let mut nums: Vec<u16> = version
        .split(['.', '-'])
        .take(3)
        .map(|p| p.parse().unwrap_or(0))
        .collect();
    nums.resize(4, 0);
    let commas = nums
        .iter()
        .map(u16::to_string)
        .collect::<Vec<_>>()
        .join(",");
    let path = |name: &str| {
        assets
            .join(name)
            .display()
            .to_string()
            .replace('\\', "\\\\")
    };
    let rc = format!(
        r#"1 ICON "{icon}"
1 24 "{manifest}"
1 VERSIONINFO
FILEVERSION {commas}
PRODUCTVERSION {commas}
FILEOS 0x40004
FILETYPE 0x1
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "040904B0"
    BEGIN
      VALUE "CompanyName", "UsageTray"
      VALUE "FileDescription", "UsageTray"
      VALUE "FileVersion", "{version}"
      VALUE "InternalName", "UsageTray"
      VALUE "OriginalFilename", "UsageTrayNotch.exe"
      VALUE "ProductName", "UsageTray"
      VALUE "ProductVersion", "{version}"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x409, 1200
  END
END
"#,
        icon = path("usagetray.ico"),
        manifest = path("usagetray.manifest"),
    );
    let rc_path = out.join("usagetray.rc");
    std::fs::write(&rc_path, rc).expect("write rc");
    embed_resource::compile(&rc_path, embed_resource::NONE)
        .manifest_required()
        .expect("compile resources");
}
