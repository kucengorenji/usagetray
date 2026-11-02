//! `cargo xtask icon`: draws the Windows app icon and writes `crates/windows/assets/usagetray.ico`.
//!
//! The icon is plain geometry (a dark tile, the notch hanging from its top edge, and a gauge
//! arc), rasterised here from signed distances so the file is reproducible without an image
//! editor. Every size is drawn on its own, so small sizes stay sharp instead of being scaled.

use std::f32::consts::{PI, TAU};
use std::path::Path;

const SIZES: [u32; 8] = [16, 20, 24, 32, 40, 48, 64, 256];

#[derive(Clone, Copy)]
struct Rgba(f32, f32, f32, f32);

impl Rgba {
    fn hex(rgb: u32, a: f32) -> Self {
        Rgba(
            ((rgb >> 16) & 0xff) as f32 / 255.0,
            ((rgb >> 8) & 0xff) as f32 / 255.0,
            (rgb & 0xff) as f32 / 255.0,
            a,
        )
    }
    fn lerp(self, o: Rgba, t: f32) -> Self {
        let l = |a: f32, b: f32| a + (b - a) * t;
        Rgba(
            l(self.0, o.0),
            l(self.1, o.1),
            l(self.2, o.2),
            l(self.3, o.3),
        )
    }
}

/// Distance to a rounded rectangle centred at `c` with half size `h` and corner radius `r`.
fn rounded_rect(p: (f32, f32), c: (f32, f32), h: (f32, f32), r: f32) -> f32 {
    let qx = (p.0 - c.0).abs() - h.0 + r;
    let qy = (p.1 - c.1).abs() - h.1 + r;
    let outside = (qx.max(0.0).powi(2) + qy.max(0.0).powi(2)).sqrt();
    outside + qx.max(qy).min(0.0) - r
}

/// Coverage from a signed distance in pixels (negative inside).
fn cover(d_px: f32) -> f32 {
    (0.5 - d_px).clamp(0.0, 1.0)
}

/// Source-over in premultiplied space.
fn over(dst: &mut Rgba, src: Rgba, coverage: f32) {
    let a = src.3 * coverage;
    dst.0 = src.0 * a + dst.0 * (1.0 - a);
    dst.1 = src.1 * a + dst.1 * (1.0 - a);
    dst.2 = src.2 * a + dst.2 * (1.0 - a);
    dst.3 = a + dst.3 * (1.0 - a);
}

/// Premultiplied RGBA for one pixel centre `p` in unit coordinates.
fn shade(p: (f32, f32), px: f32) -> Rgba {
    let mut out = Rgba(0.0, 0.0, 0.0, 0.0);
    let inset = if px < 32.0 { 0.0 } else { 0.03 };
    let half = 0.5 - inset;
    // Tile: soft vertical gradient.
    let tile = rounded_rect(p, (0.5, 0.5), (half, half), 0.23 * half * 2.0);
    let top = Rgba::hex(0x2C2C30, 1.0);
    let bottom = Rgba::hex(0x09090B, 1.0);
    over(&mut out, top.lerp(bottom, p.1), cover(tile * px));
    // The notch, flush with the tile's top edge.
    let ny = inset;
    let notch = rounded_rect(p, (0.5, ny), (0.24, 0.13), 0.075);
    over(
        &mut out,
        Rgba::hex(0x000000, 1.0),
        cover(notch * px) * cover(tile * px),
    );
    // Gauge: track ring plus a green-to-teal arc of what is left.
    let c = (0.5, 0.585);
    let (r, w) = (0.245, if px <= 20.0 { 0.12 } else { 0.095 });
    let (dx, dy) = (p.0 - c.0, p.1 - c.1);
    let dist = (dx * dx + dy * dy).sqrt();
    let ring = (dist - r).abs() - w / 2.0;
    over(&mut out, Rgba(1.0, 1.0, 1.0, 0.16), cover(ring * px));
    // Angle from 12 o'clock, clockwise, 0..1.
    let ang = ((dx.atan2(-dy) + TAU) % TAU) / TAU;
    let span = 0.72;
    // Round caps at both ends of the arc take the colour of their end.
    let cap = |t: f32| {
        let a = t * TAU - PI / 2.0;
        let (cx, cy) = (c.0 + r * a.cos(), c.1 + r * a.sin());
        ((p.0 - cx).powi(2) + (p.1 - cy).powi(2)).sqrt() - w / 2.0
    };
    let (in_arc, t) = if ang <= span {
        (ring, ang / span)
    } else if cap(0.0) < cap(span) {
        (cap(0.0), 0.0)
    } else {
        (cap(span), 1.0)
    };
    let green = Rgba::hex(0x30D158, 1.0);
    let teal = Rgba::hex(0x64D2FF, 1.0);
    over(&mut out, green.lerp(teal, t), cover(in_arc * px));
    out
}

/// BGRA rows, bottom-up, straight alpha, 4x4 supersampled.
fn render(size: u32) -> Vec<u8> {
    let px = size as f32;
    let mut rows = Vec::with_capacity((size * size * 4) as usize);
    for y in (0..size).rev() {
        for x in 0..size {
            let mut acc = Rgba(0.0, 0.0, 0.0, 0.0);
            for sy in 0..4 {
                for sx in 0..4 {
                    let p = (
                        (x as f32 + (sx as f32 + 0.5) / 4.0) / px,
                        (y as f32 + (sy as f32 + 0.5) / 4.0) / px,
                    );
                    let c = shade(p, px);
                    acc = Rgba(acc.0 + c.0, acc.1 + c.1, acc.2 + c.2, acc.3 + c.3);
                }
            }
            let a = acc.3 / 16.0;
            let un = |v: f32| {
                if a > 0.0 {
                    ((v / 16.0) / a * 255.0).round().clamp(0.0, 255.0) as u8
                } else {
                    0
                }
            };
            rows.extend_from_slice(&[un(acc.2), un(acc.1), un(acc.0), (a * 255.0).round() as u8]);
        }
    }
    rows
}

/// One ICO entry as a 32-bit DIB (header, BGRA pixels, empty AND mask).
fn dib(size: u32) -> Vec<u8> {
    let mut v = Vec::new();
    let le32 = |v: &mut Vec<u8>, x: u32| v.extend_from_slice(&x.to_le_bytes());
    le32(&mut v, 40);
    le32(&mut v, size);
    le32(&mut v, size * 2);
    v.extend_from_slice(&1u16.to_le_bytes());
    v.extend_from_slice(&32u16.to_le_bytes());
    for _ in 0..6 {
        le32(&mut v, 0);
    }
    v.extend(render(size));
    let mask_row = size.div_ceil(32) * 4;
    v.extend(std::iter::repeat_n(0u8, (mask_row * size) as usize));
    v
}

pub fn write(path: &Path) -> Result<(), String> {
    let images: Vec<(u32, Vec<u8>)> = SIZES.iter().map(|&s| (s, dib(s))).collect();
    let mut out = Vec::new();
    out.extend_from_slice(&[0, 0, 1, 0]);
    out.extend_from_slice(&(images.len() as u16).to_le_bytes());
    let mut offset = 6 + 16 * images.len() as u32;
    for (s, data) in &images {
        let dim = if *s >= 256 { 0 } else { *s as u8 };
        out.extend_from_slice(&[dim, dim, 0, 0]);
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&32u16.to_le_bytes());
        out.extend_from_slice(&(data.len() as u32).to_le_bytes());
        out.extend_from_slice(&offset.to_le_bytes());
        offset += data.len() as u32;
    }
    for (_, data) in &images {
        out.extend_from_slice(data);
    }
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    std::fs::write(path, out).map_err(|e| e.to_string())
}
