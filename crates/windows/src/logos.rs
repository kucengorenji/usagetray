//! Provider logos come from the icons of the apps installed on this PC (Claude, Codex,
//! Antigravity), like the macOS app does; the repository ships no brand artwork. When an app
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
            v.extend(exe(r"Programs\antigravity\Antigravity.exe"));
            v.push(r"shell:AppsFolder\Google.AntigravityIDE".into());
            v.extend(exe(r"Programs\Antigravity IDE\Antigravity IDE.exe"));
        }
        Provider::Cursor => {
            v.push(r"shell:AppsFolder\Anysphere.Cursor".into());
            v.extend(exe(r"Programs\cursor\Cursor.exe"));
        }
        // Grok Bot registers under Anysphere's id, or as a plain Electron app.
        Provider::Grok => {
            v.push(r"shell:AppsFolder\com.anysphere.sand".into());
            v.push(r"shell:AppsFolder\electron.app.Grok Bot".into());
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
        trimmed(f, &conv)
    }
}

/// The icon cropped to what it draws, as a square: app icons come with different amounts
/// of empty margin, so without this one logo looks smaller than the next.
fn trimmed(f: &Factories, src: &IWICBitmapSource) -> Result<IWICBitmapSource> {
    unsafe {
        let (mut w, mut h) = (0u32, 0u32);
        src.GetSize(&mut w, &mut h)?;
        let stride = w * 4;
        let mut px = vec![0u8; (stride * h) as usize];
        src.CopyPixels(std::ptr::null(), stride, &mut px)?;
        let (mut x0, mut y0, mut x1, mut y1) = (w, h, 0u32, 0u32);
        for y in 0..h {
            for x in 0..w {
                if px[(y * stride + x * 4 + 3) as usize] > 24 {
                    x0 = x0.min(x);
                    y0 = y0.min(y);
                    x1 = x1.max(x + 1);
                    y1 = y1.max(y + 1);
                }
            }
        }
        if x1 <= x0 || y1 <= y0 {
            return f
                .wic
                .CreateBitmapFromSource(src, WICBitmapCacheOnLoad)?
                .cast();
        }
        // A square around the drawn part, centred on it, kept inside the image.
        let side = (x1 - x0).max(y1 - y0).min(w).min(h);
        let cx = (x0 + x1) / 2;
        let cy = (y0 + y1) / 2;
        let left = cx.saturating_sub(side / 2).min(w - side);
        let top = cy.saturating_sub(side / 2).min(h - side);
        let mut out = vec![0u8; (side * side * 4) as usize];
        for row in 0..side {
            let from = ((top + row) * stride + left * 4) as usize;
            let to = (row * side * 4) as usize;
            out[to..to + (side * 4) as usize]
                .copy_from_slice(&px[from..from + (side * 4) as usize]);
        }
        f.wic
            .CreateBitmapFromMemory(side, side, &GUID_WICPixelFormat32bppPBGRA, side * 4, &out)?
            .cast()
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
