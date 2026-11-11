//! Provider logos come from the icons of the apps installed on this PC (Claude, Codex,
//! Antigravity, Grok Bot), like the macOS app does; the repository ships no brand artwork. When an app
//! is missing, the painter draws a coloured initial instead.

use std::collections::HashMap;
use std::path::PathBuf;

use usagetray_core::model::Provider;
use windows::core::{Interface, Result, HSTRING};
use windows::Win32::Foundation::SIZE;
use windows::Win32::Graphics::Direct2D::{ID2D1Bitmap, ID2D1DeviceContext};
use windows::Win32::Graphics::Gdi::{DeleteObject, HPALETTE};
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::UI::Shell::{
    IShellItemImageFactory, SHCreateItemFromParsingName, SIIGBF_BIGGERSIZEOK, SIIGBF_ICONONLY,
};

use crate::gfx::Factories;

fn local() -> Option<PathBuf> {
    std::env::var_os("LOCALAPPDATA").map(PathBuf::from)
}

/// `Claude_pzs8sxrjxfjjc` from the MSIX app execution alias folder.
fn package_family(prefix: &str) -> Option<String> {
    std::fs::read_dir(local()?.join(r"Microsoft\WindowsApps"))
        .ok()?
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .find(|n| n.starts_with(prefix))
}

/// Shell parsing names to try, best first.
fn candidates(p: Provider) -> Vec<String> {
    let mut v = Vec::new();
    let exe = |rel: &str| local().map(|l| l.join(rel).display().to_string());
    match p {
        Provider::Claude => {
            if let Some(f) = package_family("Claude_") {
                v.push(format!(r"shell:AppsFolder\{f}!Claude"));
            }
            v.extend(exe(r"AnthropicClaude\claude.exe"));
        }
        Provider::Codex => {
            if let Some(f) = package_family("OpenAI.Codex_") {
                v.push(format!(r"shell:AppsFolder\{f}!App"));
            }
            v.push(r"shell:AppsFolder\com.openai.codex".into());
        }
        Provider::Antigravity => {
            v.push(r"shell:AppsFolder\Google.AntigravityIDE".into());
            v.extend(exe(r"Programs\Antigravity IDE\Antigravity IDE.exe"));
        }
        Provider::Grok => {
            if let Some(pf) = std::env::var_os("ProgramFiles") {
                v.push(
                    PathBuf::from(pf)
                        .join(r"Grok Bot\Grok Bot.exe")
                        .display()
                        .to_string(),
                );
            }
            v.extend(exe(r"Programs\Grok Bot\Grok Bot.exe"));
            if let Some(home) = std::env::var_os("USERPROFILE") {
                v.push(
                    PathBuf::from(home)
                        .join(r".grok\bin\grok.exe")
                        .display()
                        .to_string(),
                );
            }
        }
    }
    v
}

fn icon(f: &Factories, parsing_name: &str, px: i32) -> Result<IWICBitmapSource> {
    unsafe {
        let item: IShellItemImageFactory =
            SHCreateItemFromParsingName(&HSTRING::from(parsing_name), None)?;
        let hbm = item.GetImage(
            SIZE { cx: px, cy: px },
            SIIGBF_ICONONLY | SIIGBF_BIGGERSIZEOK,
        )?;
        let bmp =
            f.wic
                .CreateBitmapFromHBITMAP(hbm, HPALETTE::default(), WICBitmapUsePremultipliedAlpha);
        let _ = DeleteObject(hbm.into());
        let bmp = bmp?;
        let conv = f.wic.CreateFormatConverter()?;
        conv.Initialize(
            &bmp,
            &GUID_WICPixelFormat32bppPBGRA,
            WICBitmapDitherTypeNone,
            None,
            0.0,
            WICBitmapPaletteTypeMedianCut,
        )?;
        // Decode now; the shell item can go away.
        let owned = f.wic.CreateBitmapFromSource(&conv, WICBitmapCacheOnLoad)?;
        owned.cast()
    }
}

/// Device-independent logo images, loaded once.
pub fn load(f: &Factories) -> HashMap<Provider, IWICBitmapSource> {
    let mut out = HashMap::new();
    for p in Provider::ALL {
        if let Some(src) = candidates(p).iter().find_map(|n| icon(f, n, 96).ok()) {
            out.insert(p, src);
        }
    }
    out
}

/// GPU copies for one device context.
pub fn bitmaps(
    dc: &ID2D1DeviceContext,
    sources: &HashMap<Provider, IWICBitmapSource>,
) -> HashMap<Provider, ID2D1Bitmap> {
    sources
        .iter()
        .filter_map(|(p, s)| unsafe {
            dc.CreateBitmapFromWicBitmap(s, None)
                .ok()
                .and_then(|b| b.cast().ok())
                .map(|b| (*p, b))
        })
        .collect()
}
