//! Direct2D drawing on the GPU, presented through DirectComposition so the notch has real
//! per-pixel transparency. Text is DirectWrite. Coordinates are DIPs everywhere; the device
//! context's DPI does the scaling.

use std::collections::HashMap;
use std::mem::ManuallyDrop;

use windows::core::{Interface, Result, HSTRING};
use windows::Win32::Foundation::{HMODULE, HWND};
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::Direct3D::*;
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::DirectComposition::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Graphics::Dxgi::*;
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::System::Com::{CoCreateInstance, CLSCTX_INPROC_SERVER};
use windows_numerics::{Matrix3x2, Vector2};

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Rect {
    pub const fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        Rect { x, y, w, h }
    }
    pub fn right(&self) -> f32 {
        self.x + self.w
    }
    pub fn bottom(&self) -> f32 {
        self.y + self.h
    }
    pub fn cy(&self) -> f32 {
        self.y + self.h / 2.0
    }
    pub fn cx(&self) -> f32 {
        self.x + self.w / 2.0
    }
    pub fn contains(&self, x: f32, y: f32) -> bool {
        x >= self.x && x < self.right() && y >= self.y && y < self.bottom()
    }
    pub fn inset(&self, dx: f32, dy: f32) -> Rect {
        Rect::new(
            self.x + dx,
            self.y + dy,
            self.w - 2.0 * dx,
            self.h - 2.0 * dy,
        )
    }
    pub fn d2d(&self) -> D2D_RECT_F {
        D2D_RECT_F {
            left: self.x,
            top: self.y,
            right: self.right(),
            bottom: self.bottom(),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Color(pub f32, pub f32, pub f32, pub f32);

impl Color {
    pub const fn hex(rgb: u32) -> Self {
        Color(
            ((rgb >> 16) & 0xff) as f32 / 255.0,
            ((rgb >> 8) & 0xff) as f32 / 255.0,
            (rgb & 0xff) as f32 / 255.0,
            1.0,
        )
    }
    pub const fn white(a: f32) -> Self {
        Color(1.0, 1.0, 1.0, a)
    }
    pub fn alpha(self, a: f32) -> Self {
        Color(self.0, self.1, self.2, self.3 * a)
    }
    pub fn mix(self, o: Color, t: f32) -> Self {
        let l = |a: f32, b: f32| a + (b - a) * t;
        Color(
            l(self.0, o.0),
            l(self.1, o.1),
            l(self.2, o.2),
            l(self.3, o.3),
        )
    }
    fn d2d(self) -> D2D1_COLOR_F {
        D2D1_COLOR_F {
            r: self.0,
            g: self.1,
            b: self.2,
            a: self.3,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Family {
    Text,
    Display,
    Icons,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Align {
    Left,
    Center,
    Right,
}

/// A text style. Sizes are DIPs; `tabular` lines digits up so changing numbers do not jiggle.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Font {
    pub family: Family,
    pub size: f32,
    pub weight: i32,
    pub tabular: bool,
}

impl Font {
    pub const fn text(size: f32) -> Self {
        Font {
            family: Family::Text,
            size,
            weight: 400,
            tabular: false,
        }
    }
    pub const fn semibold(size: f32) -> Self {
        Font {
            family: Family::Text,
            size,
            weight: 600,
            tabular: false,
        }
    }
    pub const fn display(size: f32, weight: i32) -> Self {
        Font {
            family: Family::Display,
            size,
            weight,
            tabular: true,
        }
    }
    pub const fn icons(size: f32) -> Self {
        Font {
            family: Family::Icons,
            size,
            weight: 400,
            tabular: false,
        }
    }
    pub const fn num(self) -> Self {
        Font {
            tabular: true,
            ..self
        }
    }
    fn key(&self) -> FontKey {
        (
            self.family,
            (self.size * 100.0) as u32,
            self.weight,
            self.tabular,
        )
    }
}

/// Device-independent resources, created once per process.
pub struct Factories {
    pub d2d: ID2D1Factory1,
    pub dwrite: IDWriteFactory,
    pub wic: IWICImagingFactory,
    families: [String; 3],
}

impl Factories {
    pub fn new() -> Result<Self> {
        unsafe {
            let d2d: ID2D1Factory1 = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            let dwrite: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let wic: IWICImagingFactory =
                CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER)?;
            let families = [
                pick_family(&dwrite, &["Segoe UI Variable Text", "Segoe UI"]),
                pick_family(&dwrite, &["Segoe UI Variable Display", "Segoe UI"]),
                pick_family(&dwrite, &["Segoe Fluent Icons", "Segoe MDL2 Assets"]),
            ];
            Ok(Factories {
                d2d,
                dwrite,
                wic,
                families,
            })
        }
    }
}

fn pick_family(dw: &IDWriteFactory, names: &[&str]) -> String {
    unsafe {
        let mut coll = None;
        if dw.GetSystemFontCollection(&mut coll, false).is_ok() {
            if let Some(coll) = coll {
                for n in names {
                    let mut idx = 0u32;
                    let mut exists = windows::core::BOOL(0);
                    if coll
                        .FindFamilyName(&HSTRING::from(*n), &mut idx, &mut exists)
                        .is_ok()
                        && exists.as_bool()
                    {
                        return n.to_string();
                    }
                }
            }
        }
    }
    names.last().map(|s| s.to_string()).unwrap_or_default()
}

type FontKey = (Family, u32, i32, bool);
/// A layout with its measured width and height.
type Laid = (IDWriteTextLayout, f32, f32);

/// Laid-out text, cached: the same strings are drawn every animation frame.
#[derive(Default)]
pub struct TextCache {
    formats: HashMap<FontKey, IDWriteTextFormat>,
    layouts: HashMap<(String, FontKey, u32), Laid>,
    typography: Option<IDWriteTypography>,
}

impl TextCache {
    pub fn new() -> Self {
        TextCache {
            formats: HashMap::new(),
            layouts: HashMap::new(),
            typography: None,
        }
    }

    fn format(&mut self, f: &Factories, font: Font) -> Result<IDWriteTextFormat> {
        if let Some(t) = self.formats.get(&font.key()) {
            return Ok(t.clone());
        }
        let family = &f.families[match font.family {
            Family::Text => 0,
            Family::Display => 1,
            Family::Icons => 2,
        }];
        let fmt = unsafe {
            f.dwrite.CreateTextFormat(
                &HSTRING::from(family.as_str()),
                None,
                DWRITE_FONT_WEIGHT(font.weight),
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                font.size,
                &HSTRING::from("en-us"),
            )?
        };
        unsafe {
            fmt.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)?;
            let sign = f.dwrite.CreateEllipsisTrimmingSign(&fmt)?;
            let trim = DWRITE_TRIMMING {
                granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
                delimiter: 0,
                delimiterCount: 0,
            };
            fmt.SetTrimming(&trim, &sign)?;
        }
        self.formats.insert(font.key(), fmt.clone());
        Ok(fmt)
    }

    /// Layout plus its width and height. `max_w` truncates with an ellipsis.
    pub fn layout(&mut self, f: &Factories, s: &str, font: Font, max_w: f32) -> Result<Laid> {
        let max_key = if max_w.is_finite() {
            max_w.max(0.0) as u32
        } else {
            u32::MAX
        };
        let key = (s.to_string(), font.key(), max_key);
        if let Some(l) = self.layouts.get(&key) {
            return Ok(l.clone());
        }
        if self.layouts.len() > 4000 {
            self.layouts.clear();
        }
        let fmt = self.format(f, font)?;
        let wide: Vec<u16> = s.encode_utf16().collect();
        let w = if max_w.is_finite() {
            max_w.max(0.0)
        } else {
            100_000.0
        };
        let layout = unsafe { f.dwrite.CreateTextLayout(&wide, &fmt, w, font.size * 3.0)? };
        if font.tabular && !wide.is_empty() {
            if self.typography.is_none() {
                let t = unsafe { f.dwrite.CreateTypography()? };
                unsafe {
                    t.AddFontFeature(DWRITE_FONT_FEATURE {
                        nameTag: DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES,
                        parameter: 1,
                    })?;
                }
                self.typography = Some(t);
            }
            if let Some(t) = &self.typography {
                unsafe {
                    layout.SetTypography(
                        t,
                        DWRITE_TEXT_RANGE {
                            startPosition: 0,
                            length: wide.len() as u32,
                        },
                    )?;
                }
            }
        }
        let mut m = DWRITE_TEXT_METRICS::default();
        unsafe { layout.GetMetrics(&mut m)? };
        let width = m.widthIncludingTrailingWhitespace.min(w);
        let out = (layout, width, m.height);
        self.layouts.insert(key, out.clone());
        Ok(out)
    }
}

/// A Direct2D device on the GPU (WARP if there is none), shared by every surface.
pub struct Device {
    pub d2d: ID2D1Device,
    dxgi: IDXGIDevice,
}

impl Device {
    pub fn new(f: &Factories) -> Result<Self> {
        let mut dev = None;
        let flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
        unsafe {
            // Software rendering by default: the notch is small and draws only while
            // something moves, and a GPU driver in the process costs about 45 MB of memory.
            // `USAGETRAY_RENDERER=gpu` uses the graphics card instead.
            let gpu =
                std::env::var("USAGETRAY_RENDERER").is_ok_and(|v| v.eq_ignore_ascii_case("gpu"));
            let hw = D3D11CreateDevice(
                None,
                if gpu {
                    D3D_DRIVER_TYPE_HARDWARE
                } else {
                    D3D_DRIVER_TYPE_WARP
                },
                HMODULE::default(),
                flags,
                None,
                D3D11_SDK_VERSION,
                Some(&mut dev),
                None,
                None,
            );
            if hw.is_err() {
                D3D11CreateDevice(
                    None,
                    D3D_DRIVER_TYPE_WARP,
                    HMODULE::default(),
                    flags,
                    None,
                    D3D11_SDK_VERSION,
                    Some(&mut dev),
                    None,
                    None,
                )?;
            }
            let d3d: ID3D11Device = dev.ok_or_else(windows::core::Error::empty)?;
            let dxgi: IDXGIDevice = d3d.cast()?;
            let d2d = f.d2d.CreateDevice(&dxgi)?;
            Ok(Device { d2d, dxgi })
        }
    }
}

/// The notch window's swap chain and composition tree.
pub struct Surface {
    pub dc: ID2D1DeviceContext,
    swap: IDXGISwapChain1,
    _dcomp: IDCompositionDevice,
    _target: IDCompositionTarget,
    _visual: IDCompositionVisual,
    pub px: (u32, u32),
    dpi: f32,
}

impl Surface {
    pub fn new(dev: &Device, hwnd: HWND, px: (u32, u32), dpi: f32) -> Result<Self> {
        unsafe {
            let dc = dev
                .d2d
                .CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE)?;
            let factory: IDXGIFactory2 = CreateDXGIFactory2(DXGI_CREATE_FACTORY_FLAGS(0))?;
            let desc = DXGI_SWAP_CHAIN_DESC1 {
                Width: px.0.max(1),
                Height: px.1.max(1),
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                BufferCount: 2,
                SwapEffect: DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL,
                AlphaMode: DXGI_ALPHA_MODE_PREMULTIPLIED,
                Scaling: DXGI_SCALING_STRETCH,
                ..Default::default()
            };
            let swap = factory.CreateSwapChainForComposition(&dev.dxgi, &desc, None)?;
            let dcomp: IDCompositionDevice = DCompositionCreateDevice(&dev.dxgi)?;
            let target = dcomp.CreateTargetForHwnd(hwnd, true)?;
            let visual = dcomp.CreateVisual()?;
            visual.SetContent(&swap)?;
            target.SetRoot(&visual)?;
            dcomp.Commit()?;
            let s = Surface {
                dc,
                swap,
                _dcomp: dcomp,
                _target: target,
                _visual: visual,
                px,
                dpi,
            };
            s.bind()?;
            Ok(s)
        }
    }

    fn bind(&self) -> Result<()> {
        unsafe {
            let surface: IDXGISurface = self.swap.GetBuffer(0)?;
            let props = D2D1_BITMAP_PROPERTIES1 {
                pixelFormat: D2D1_PIXEL_FORMAT {
                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
                },
                dpiX: self.dpi,
                dpiY: self.dpi,
                bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                colorContext: ManuallyDrop::new(None),
            };
            let bmp = self
                .dc
                .CreateBitmapFromDxgiSurface(&surface, Some(&props))?;
            self.dc.SetTarget(&bmp);
            self.dc.SetDpi(self.dpi, self.dpi);
            self.dc
                .SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
        }
        Ok(())
    }

    pub fn resize(&mut self, px: (u32, u32), dpi: f32) -> Result<()> {
        if px == self.px && dpi == self.dpi {
            return Ok(());
        }
        unsafe {
            self.dc.SetTarget(None);
            self.swap.ResizeBuffers(
                0,
                px.0.max(1),
                px.1.max(1),
                DXGI_FORMAT_UNKNOWN,
                DXGI_SWAP_CHAIN_FLAG(0),
            )?;
        }
        self.px = px;
        self.dpi = dpi;
        self.bind()
    }

    /// Draw into a new transparent bitmap of `size` DIPs at this surface's DPI. Must be
    /// called outside the surface's own `BeginDraw` / `EndDraw`.
    pub fn render_to_bitmap(
        &self,
        size: (f32, f32),
        draw: impl FnOnce(&ID2D1DeviceContext) -> Result<()>,
    ) -> Result<ID2D1Bitmap1> {
        let scale = self.dpi / 96.0;
        let props = D2D1_BITMAP_PROPERTIES1 {
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
            },
            dpiX: self.dpi,
            dpiY: self.dpi,
            bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET,
            colorContext: ManuallyDrop::new(None),
        };
        unsafe {
            let bmp = self.dc.CreateBitmap(
                D2D_SIZE_U {
                    width: (size.0 * scale).ceil().max(1.0) as u32,
                    height: (size.1 * scale).ceil().max(1.0) as u32,
                },
                None,
                0,
                &props,
            )?;
            let old = self.dc.GetTarget()?;
            self.dc.SetTarget(&bmp);
            self.dc.BeginDraw();
            self.dc.Clear(Some(&Color(0.0, 0.0, 0.0, 0.0).d2d()));
            let drawn = draw(&self.dc);
            let ended = self.dc.EndDraw(None, None);
            self.dc.SetTarget(&old);
            drawn?;
            ended?;
            Ok(bmp)
        }
    }

    /// Waits for the next vertical blank when frames are queued, which paces animations.
    pub fn present(&self) -> Result<()> {
        unsafe { self.swap.Present(1, DXGI_PRESENT(0)).ok() }
    }

    /// Present a frame that changed only inside `dirty` (physical pixels). The flip model
    /// carries the rest over from the previous frame, so a small change costs only its
    /// own pixels in the compositor.
    pub fn present_dirty(&self, dirty: (i32, i32, i32, i32)) -> Result<()> {
        let (l, t, r, b) = dirty;
        let mut rect = windows::Win32::Foundation::RECT {
            left: l.max(0),
            top: t.max(0),
            right: r.min(self.px.0 as i32),
            bottom: b.min(self.px.1 as i32),
        };
        if rect.right <= rect.left || rect.bottom <= rect.top {
            return self.present();
        }
        let params = DXGI_PRESENT_PARAMETERS {
            DirtyRectsCount: 1,
            pDirtyRects: &mut rect,
            pScrollRect: std::ptr::null_mut(),
            pScrollOffset: std::ptr::null_mut(),
        };
        unsafe { self.swap.Present1(1, DXGI_PRESENT(0), &params).ok() }
    }

    /// Premultiplied BGRA pixels as a bitmap for this device.
    pub fn bitmap(&self, size: (u32, u32), data: &[u8]) -> Result<ID2D1Bitmap> {
        bitmap(&self.dc, size, data)
    }
}

/// An offscreen render target backed by a WIC bitmap, for `--snapshot` and the tray icon.
pub struct Offscreen {
    pub dc: ID2D1DeviceContext,
    pub bitmap: IWICBitmap,
    pub px: (u32, u32),
}

impl Offscreen {
    pub fn new(f: &Factories, px: (u32, u32), dpi: f32) -> Result<Self> {
        unsafe {
            let bitmap = f.wic.CreateBitmap(
                px.0,
                px.1,
                &GUID_WICPixelFormat32bppPBGRA,
                WICBitmapCacheOnLoad,
            )?;
            let props = D2D1_RENDER_TARGET_PROPERTIES {
                r#type: D2D1_RENDER_TARGET_TYPE_DEFAULT,
                pixelFormat: D2D1_PIXEL_FORMAT {
                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
                },
                dpiX: dpi,
                dpiY: dpi,
                usage: D2D1_RENDER_TARGET_USAGE_NONE,
                minLevel: D2D1_FEATURE_LEVEL_DEFAULT,
            };
            let rt = f.d2d.CreateWicBitmapRenderTarget(&bitmap, &props)?;
            let dc: ID2D1DeviceContext = rt.cast()?;
            dc.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
            Ok(Offscreen { dc, bitmap, px })
        }
    }

    /// Premultiplied BGRA rows, top to bottom.
    pub fn pixels(&self) -> Result<Vec<u8>> {
        let mut buf = vec![0u8; (self.px.0 * self.px.1 * 4) as usize];
        unsafe {
            self.bitmap
                .CopyPixels(std::ptr::null(), self.px.0 * 4, &mut buf)?;
        }
        Ok(buf)
    }

    pub fn save_png(&self, f: &Factories, path: &std::path::Path) -> Result<()> {
        unsafe {
            let stream = f.wic.CreateStream()?;
            stream.InitializeFromFilename(
                &HSTRING::from(path.as_os_str()),
                windows::Win32::Foundation::GENERIC_WRITE.0,
            )?;
            let enc = f
                .wic
                .CreateEncoder(&GUID_ContainerFormatPng, std::ptr::null())?;
            enc.Initialize(&stream, WICBitmapEncoderNoCache)?;
            let mut frame = None;
            enc.CreateNewFrame(&mut frame, std::ptr::null_mut())?;
            let frame = frame.ok_or_else(windows::core::Error::empty)?;
            frame.Initialize(None)?;
            frame.SetSize(self.px.0, self.px.1)?;
            let mut fmt = GUID_WICPixelFormat32bppPBGRA;
            frame.SetPixelFormat(&mut fmt)?;
            frame.WriteSource(&self.bitmap, std::ptr::null())?;
            frame.Commit()?;
            enc.Commit()?;
        }
        Ok(())
    }
}

/// A soft rounded-rect shadow, blurred once into a small bitmap and then drawn as nine
/// stretched slices, so animating the notch never runs a blur per frame.
pub struct ShadowSprite {
    bmp: ID2D1Bitmap,
    /// Blur extent around the shape, and the corner radius, in DIPs.
    pad: f32,
    radius: f32,
}

impl ShadowSprite {
    pub fn new(
        dc: &ID2D1DeviceContext,
        f: &Factories,
        text: &mut TextCache,
        radius: f32,
        blur: f32,
    ) -> Result<Self> {
        let pad = (blur * 1.5).ceil();
        let side = 2.0 * (pad + radius) + 2.0;
        let (mut dpi_x, mut dpi_y) = (96.0f32, 96.0f32);
        unsafe { dc.GetDpi(&mut dpi_x, &mut dpi_y) };
        let px = (side * dpi_x / 96.0).ceil() as u32;
        let props = D2D1_BITMAP_PROPERTIES1 {
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
            },
            dpiX: dpi_x,
            dpiY: dpi_y,
            bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET,
            colorContext: ManuallyDrop::new(None),
        };
        unsafe {
            let bmp = dc.CreateBitmap(
                D2D_SIZE_U {
                    width: px,
                    height: px,
                },
                None,
                0,
                &props,
            )?;
            let old = dc.GetTarget()?;
            dc.SetTarget(&bmp);
            dc.BeginDraw();
            {
                let c = Canvas::new(dc, f, text, false)?;
                c.clear(Color(0.0, 0.0, 0.0, 0.0));
                let shape = Rect::new(pad, pad, side - 2.0 * pad, side - 2.0 * pad);
                if let Some(g) = c.path(|sink| rounded_rect_figure(sink, shape, radius)) {
                    c.shadow(&g, blur, Color(0.0, 0.0, 0.0, 1.0), 0.0);
                }
            }
            let done = dc.EndDraw(None, None);
            dc.SetTarget(&old);
            done?;
            Ok(ShadowSprite {
                bmp: bmp.cast()?,
                pad,
                radius,
            })
        }
    }
}

fn rounded_rect_figure(sink: &ID2D1GeometrySink, r: Rect, rad: f32) {
    let arc = |x: f32, y: f32| D2D1_ARC_SEGMENT {
        point: v2(x, y),
        size: D2D_SIZE_F {
            width: rad,
            height: rad,
        },
        rotationAngle: 0.0,
        sweepDirection: D2D1_SWEEP_DIRECTION_CLOCKWISE,
        arcSize: D2D1_ARC_SIZE_SMALL,
    };
    unsafe {
        sink.BeginFigure(v2(r.x + rad, r.y), D2D1_FIGURE_BEGIN_FILLED);
        sink.AddLine(v2(r.right() - rad, r.y));
        sink.AddArc(&arc(r.right(), r.y + rad));
        sink.AddLine(v2(r.right(), r.bottom() - rad));
        sink.AddArc(&arc(r.right() - rad, r.bottom()));
        sink.AddLine(v2(r.x + rad, r.bottom()));
        sink.AddArc(&arc(r.x, r.bottom() - rad));
        sink.AddLine(v2(r.x, r.y + rad));
        sink.AddArc(&arc(r.x + rad, r.y));
        sink.EndFigure(D2D1_FIGURE_END_CLOSED);
    }
}

/// Immediate-mode drawing on one device context. With `dry` set nothing is drawn, but text
/// is still measured, so the same code computes layout height before the first frame.
pub struct Canvas<'a> {
    pub dc: &'a ID2D1DeviceContext,
    pub f: &'a Factories,
    pub text: &'a mut TextCache,
    brush: ID2D1SolidColorBrush,
    pub dry: bool,
    /// Global opacity multiplier for everything drawn (content fades).
    pub opacity: f32,
}

impl<'a> Canvas<'a> {
    pub fn new(
        dc: &'a ID2D1DeviceContext,
        f: &'a Factories,
        text: &'a mut TextCache,
        dry: bool,
    ) -> Result<Self> {
        let brush = unsafe { dc.CreateSolidColorBrush(&Color::white(1.0).d2d(), None)? };
        Ok(Canvas {
            dc,
            f,
            text,
            brush,
            dry,
            opacity: 1.0,
        })
    }

    fn brush(&self, c: Color) -> &ID2D1SolidColorBrush {
        unsafe { self.brush.SetColor(&c.alpha(self.opacity).d2d()) };
        &self.brush
    }

    pub fn clear(&self, c: Color) {
        if !self.dry {
            unsafe { self.dc.Clear(Some(&c.d2d())) };
        }
    }

    pub fn fill_rect(&self, r: Rect, c: Color) {
        if self.dry || c.3 <= 0.0 {
            return;
        }
        unsafe { self.dc.FillRectangle(&r.d2d(), self.brush(c)) };
    }

    pub fn fill_rrect(&self, r: Rect, radius: f32, c: Color) {
        if self.dry || c.3 <= 0.0 || r.w <= 0.0 || r.h <= 0.0 {
            return;
        }
        let rr = D2D1_ROUNDED_RECT {
            rect: r.d2d(),
            radiusX: radius.min(r.w / 2.0).min(r.h / 2.0),
            radiusY: radius.min(r.w / 2.0).min(r.h / 2.0),
        };
        unsafe { self.dc.FillRoundedRectangle(&rr, self.brush(c)) };
    }

    pub fn circle(&self, cx: f32, cy: f32, r: f32, c: Color) {
        if self.dry {
            return;
        }
        let e = D2D1_ELLIPSE {
            point: Vector2 { X: cx, Y: cy },
            radiusX: r,
            radiusY: r,
        };
        unsafe { self.dc.FillEllipse(&e, self.brush(c)) };
    }

    pub fn ring(&self, cx: f32, cy: f32, r: f32, c: Color, width: f32) {
        if self.dry {
            return;
        }
        let e = D2D1_ELLIPSE {
            point: Vector2 { X: cx, Y: cy },
            radiusX: r,
            radiusY: r,
        };
        unsafe { self.dc.DrawEllipse(&e, self.brush(c), width, None) };
    }

    /// Arc from 12 o'clock, clockwise, over `frac` of a circle, with round caps.
    #[allow(clippy::too_many_arguments)]
    pub fn arc(&self, cx: f32, cy: f32, r: f32, start: f32, frac: f32, c: Color, width: f32) {
        if self.dry || frac <= 0.001 {
            return;
        }
        if frac >= 0.999 {
            self.ring(cx, cy, r, c, width);
            return;
        }
        let pt = |t: f32| {
            let a = (t * 360.0 - 90.0).to_radians();
            Vector2 {
                X: cx + r * a.cos(),
                Y: cy + r * a.sin(),
            }
        };
        let result: Result<()> = (|| unsafe {
            let g = self.f.d2d.CreatePathGeometry()?;
            let sink = g.Open()?;
            sink.BeginFigure(pt(start), D2D1_FIGURE_BEGIN_HOLLOW);
            sink.AddArc(&D2D1_ARC_SEGMENT {
                point: pt(start + frac),
                size: D2D_SIZE_F {
                    width: r,
                    height: r,
                },
                rotationAngle: 0.0,
                sweepDirection: D2D1_SWEEP_DIRECTION_CLOCKWISE,
                arcSize: if frac > 0.5 {
                    D2D1_ARC_SIZE_LARGE
                } else {
                    D2D1_ARC_SIZE_SMALL
                },
            });
            sink.EndFigure(D2D1_FIGURE_END_OPEN);
            sink.Close()?;
            let style = self.f.d2d.CreateStrokeStyle(
                &D2D1_STROKE_STYLE_PROPERTIES1 {
                    startCap: D2D1_CAP_STYLE_ROUND,
                    endCap: D2D1_CAP_STYLE_ROUND,
                    ..Default::default()
                },
                None,
            )?;
            self.dc.DrawGeometry(&g, self.brush(c), width, &style);
            Ok(())
        })();
        let _ = result;
    }

    pub fn fill_geometry(&self, g: &ID2D1Geometry, c: Color) {
        if self.dry {
            return;
        }
        unsafe { self.dc.FillGeometry(g, self.brush(c), None) };
    }

    pub fn stroke_geometry_gradient(
        &self,
        g: &ID2D1Geometry,
        stops: &[(f32, Color)],
        x0: f32,
        x1: f32,
        width: f32,
    ) {
        if self.dry {
            return;
        }
        let result: Result<()> = (|| unsafe {
            let st: Vec<D2D1_GRADIENT_STOP> = stops
                .iter()
                .map(|(p, c)| D2D1_GRADIENT_STOP {
                    position: *p,
                    color: c.alpha(self.opacity).d2d(),
                })
                .collect();
            let rt: &ID2D1RenderTarget = self.dc;
            let coll =
                rt.CreateGradientStopCollection(&st, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP)?;
            let b = self.dc.CreateLinearGradientBrush(
                &D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
                    startPoint: Vector2 { X: x0, Y: 0.0 },
                    endPoint: Vector2 { X: x1, Y: 0.0 },
                },
                None,
                &coll,
            )?;
            self.dc.DrawGeometry(g, &b, width, None);
            Ok(())
        })();
        let _ = result;
    }

    /// A hairline (or thicker) outline of a rounded rect, drawn inside `r`.
    pub fn stroke_rrect(&self, r: Rect, radius: f32, c: Color, width: f32) {
        if self.dry || c.3 <= 0.0 || r.w <= width || r.h <= width {
            return;
        }
        let i = r.inset(width / 2.0, width / 2.0);
        let rad = (radius - width / 2.0)
            .max(0.0)
            .min(i.w / 2.0)
            .min(i.h / 2.0);
        let rr = D2D1_ROUNDED_RECT {
            rect: i.d2d(),
            radiusX: rad,
            radiusY: rad,
        };
        unsafe {
            self.dc
                .DrawRoundedRectangle(&rr, self.brush(c), width, None)
        };
    }

    /// A rounded rect filled top to bottom from `top` to `bottom`.
    pub fn fill_rrect_vgradient(&self, r: Rect, radius: f32, top: Color, bottom: Color) {
        if self.dry || r.w <= 0.0 || r.h <= 0.0 {
            return;
        }
        let result: Result<()> = (|| unsafe {
            let b = self.vbrush(r, top, bottom)?;
            let rad = radius.min(r.w / 2.0).min(r.h / 2.0);
            let rr = D2D1_ROUNDED_RECT {
                rect: r.d2d(),
                radiusX: rad,
                radiusY: rad,
            };
            self.dc.FillRoundedRectangle(&rr, &b);
            Ok(())
        })();
        let _ = result;
    }

    fn vbrush(&self, r: Rect, top: Color, bottom: Color) -> Result<ID2D1LinearGradientBrush> {
        unsafe {
            let st = [
                D2D1_GRADIENT_STOP {
                    position: 0.0,
                    color: top.alpha(self.opacity).d2d(),
                },
                D2D1_GRADIENT_STOP {
                    position: 1.0,
                    color: bottom.alpha(self.opacity).d2d(),
                },
            ];
            let rt: &ID2D1RenderTarget = self.dc;
            let coll =
                rt.CreateGradientStopCollection(&st, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP)?;
            self.dc.CreateLinearGradientBrush(
                &D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
                    startPoint: Vector2 { X: 0.0, Y: r.y },
                    endPoint: Vector2 {
                        X: 0.0,
                        Y: r.bottom(),
                    },
                },
                None,
                &coll,
            )
        }
    }

    /// A bitmap stretched over `r` with rounded corners.
    pub fn image_rrect(&self, bmp: &ID2D1Bitmap, r: Rect, radius: f32) {
        if self.dry || r.w <= 0.0 || r.h <= 0.0 {
            return;
        }
        let result: Result<()> = (|| unsafe {
            let size = bmp.GetSize();
            let rt: &ID2D1RenderTarget = self.dc;
            let brush = rt.CreateBitmapBrush(
                bmp,
                Some(&D2D1_BITMAP_BRUSH_PROPERTIES {
                    extendModeX: D2D1_EXTEND_MODE_CLAMP,
                    extendModeY: D2D1_EXTEND_MODE_CLAMP,
                    interpolationMode: D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
                }),
                Some(&D2D1_BRUSH_PROPERTIES {
                    opacity: self.opacity,
                    transform: Matrix3x2 {
                        M11: r.w / size.width.max(1.0),
                        M12: 0.0,
                        M21: 0.0,
                        M22: r.h / size.height.max(1.0),
                        M31: r.x,
                        M32: r.y,
                    },
                }),
            )?;
            let rad = radius.min(r.w / 2.0).min(r.h / 2.0);
            let rr = D2D1_ROUNDED_RECT {
                rect: r.d2d(),
                radiusX: rad,
                radiusY: rad,
            };
            self.dc.FillRoundedRectangle(&rr, &brush);
            Ok(())
        })();
        let _ = result;
    }

    /// Vertical gradient from `top` to `bottom` colour over `r`.
    pub fn fill_vgradient(&self, r: Rect, top: Color, bottom: Color) {
        if self.dry || r.h <= 0.0 {
            return;
        }
        let result: Result<()> = (|| unsafe {
            let st = [
                D2D1_GRADIENT_STOP {
                    position: 0.0,
                    color: top.alpha(self.opacity).d2d(),
                },
                D2D1_GRADIENT_STOP {
                    position: 1.0,
                    color: bottom.alpha(self.opacity).d2d(),
                },
            ];
            let rt: &ID2D1RenderTarget = self.dc;
            let coll =
                rt.CreateGradientStopCollection(&st, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP)?;
            let b = self.dc.CreateLinearGradientBrush(
                &D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
                    startPoint: Vector2 { X: 0.0, Y: r.y },
                    endPoint: Vector2 {
                        X: 0.0,
                        Y: r.bottom(),
                    },
                },
                None,
                &coll,
            )?;
            self.dc.FillRectangle(&r.d2d(), &b);
            Ok(())
        })();
        let _ = result;
    }

    /// Soft shadow under a geometry, drawn with the GPU shadow effect.
    pub fn shadow(&self, g: &ID2D1Geometry, blur: f32, c: Color, dy: f32) {
        if self.dry || c.3 * self.opacity <= 0.003 {
            return;
        }
        let result: Result<()> = (|| unsafe {
            let list = self.dc.CreateCommandList()?;
            let old = self.dc.GetTarget()?;
            self.dc.SetTarget(&list);
            self.dc.FillGeometry(g, self.brush(Color::white(1.0)), None);
            self.dc.SetTarget(&old);
            list.Close()?;
            let fx = self.dc.CreateEffect(&CLSID_D2D1Shadow)?;
            fx.SetInput(0, &list, true);
            let sd = blur / 2.0;
            fx.SetValue(
                D2D1_SHADOW_PROP_BLUR_STANDARD_DEVIATION.0 as u32,
                D2D1_PROPERTY_TYPE_FLOAT,
                &sd.to_le_bytes(),
            )?;
            let a = c.3 * self.opacity;
            let mut col = Vec::with_capacity(16);
            for v in [c.0, c.1, c.2, a] {
                col.extend_from_slice(&v.to_le_bytes());
            }
            fx.SetValue(
                D2D1_SHADOW_PROP_COLOR.0 as u32,
                D2D1_PROPERTY_TYPE_VECTOR4,
                &col,
            )?;
            let out = fx.GetOutput()?;
            self.dc.DrawImage(
                &out,
                Some(&Vector2 { X: 0.0, Y: dy }),
                None,
                D2D1_INTERPOLATION_MODE_LINEAR,
                D2D1_COMPOSITE_MODE_SOURCE_OVER,
            );
            Ok(())
        })();
        let _ = result;
    }

    /// Shadow of a rounded rect `r`, from a prepared sprite. Corners keep their size; the
    /// edges and middle stretch.
    pub fn sprite_shadow(&self, sp: &ShadowSprite, r: Rect, alpha: f32, dy: f32) {
        let a = alpha * self.opacity;
        if self.dry || a <= 0.003 {
            return;
        }
        let k = sp.pad + sp.radius;
        let side = 2.0 * k + 2.0;
        let out = Rect::new(
            r.x - sp.pad,
            r.y - sp.pad + dy,
            r.w + 2.0 * sp.pad,
            r.h + 2.0 * sp.pad,
        );
        if out.w < 2.0 * k || out.h < 2.0 * k {
            return;
        }
        // Source and destination splits: corner, 2-DIP middle strip, corner.
        let src = [0.0, k, k + 2.0, side];
        let dx = [out.x, out.x + k, out.right() - k, out.right()];
        let dyy = [out.y, out.y + k, out.bottom() - k, out.bottom()];
        let rt: &ID2D1RenderTarget = self.dc;
        for row in 0..3 {
            for col in 0..3 {
                let d = D2D_RECT_F {
                    left: dx[col],
                    top: dyy[row],
                    right: dx[col + 1],
                    bottom: dyy[row + 1],
                };
                let s = D2D_RECT_F {
                    left: src[col],
                    top: src[row],
                    right: src[col + 1],
                    bottom: src[row + 1],
                };
                unsafe {
                    rt.DrawBitmap(
                        &sp.bmp,
                        Some(&d),
                        a,
                        D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
                        Some(&s),
                    )
                };
            }
        }
    }

    pub fn measure(&mut self, s: &str, font: Font) -> (f32, f32) {
        match self.text.layout(self.f, s, font, f32::INFINITY) {
            Ok((_, w, h)) => (w, h),
            Err(_) => (0.0, font.size * 1.3),
        }
    }

    /// Draw text vertically centred on `cy`. Returns the drawn width.
    #[allow(clippy::too_many_arguments)]
    pub fn text(
        &mut self,
        s: &str,
        font: Font,
        x: f32,
        cy: f32,
        max_w: f32,
        c: Color,
        align: Align,
    ) -> f32 {
        if s.is_empty() {
            return 0.0;
        }
        let Ok((layout, w, h)) = self.text.layout(self.f, s, font, max_w) else {
            return 0.0;
        };
        if !self.dry && c.3 > 0.0 {
            let room = if max_w.is_finite() { max_w } else { w };
            let left = match align {
                Align::Left => x,
                Align::Center => x + (room - w) / 2.0,
                Align::Right => x + room - w,
            };
            unsafe {
                self.dc.DrawTextLayout(
                    Vector2 {
                        X: left.round(),
                        Y: (cy - h / 2.0).round(),
                    },
                    &layout,
                    self.brush(c),
                    D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT,
                );
            }
        }
        w
    }

    pub fn image(&self, bmp: &ID2D1Bitmap, r: Rect) {
        if self.dry {
            return;
        }
        let rt: &ID2D1RenderTarget = self.dc;
        unsafe {
            rt.DrawBitmap(
                bmp,
                Some(&r.d2d()),
                self.opacity,
                D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
                None,
            )
        };
    }

    pub fn clip(&self, r: Rect) {
        if !self.dry {
            unsafe {
                self.dc
                    .PushAxisAlignedClip(&r.d2d(), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE)
            };
        }
    }

    pub fn unclip(&self) {
        if !self.dry {
            unsafe { self.dc.PopAxisAlignedClip() };
        }
    }

    pub fn translate(&self, dx: f32, dy: f32) {
        if !self.dry {
            unsafe { self.dc.SetTransform(&Matrix3x2::translation(dx, dy)) };
        }
    }

    /// Scale by `s` about the origin, then move by (`dx`, `dy`).
    pub fn transform(&self, s: f32, dx: f32, dy: f32) {
        if !self.dry {
            let m = Matrix3x2 {
                M11: s,
                M12: 0.0,
                M21: 0.0,
                M22: s,
                M31: dx,
                M32: dy,
            };
            unsafe { self.dc.SetTransform(&m) };
        }
    }

    pub fn reset_transform(&self) {
        if !self.dry {
            unsafe { self.dc.SetTransform(&Matrix3x2::identity()) };
        }
    }

    /// `outer` with `hole` cut out of it.
    pub fn outside(&self, outer: Rect, hole: &ID2D1Geometry) -> Option<ID2D1Geometry> {
        unsafe {
            let rect = self.f.d2d.CreateRectangleGeometry(&outer.d2d()).ok()?;
            let path = self.f.d2d.CreatePathGeometry().ok()?;
            let sink = path.Open().ok()?;
            rect.CombineWithGeometry(hole, D2D1_COMBINE_MODE_EXCLUDE, None, 0.25, &sink)
                .ok()?;
            sink.Close().ok()?;
            path.cast().ok()
        }
    }

    /// Draw only inside `mask` until `pop_mask`.
    pub fn push_mask(&self, mask: &ID2D1Geometry) {
        if self.dry {
            return;
        }
        let params = D2D1_LAYER_PARAMETERS1 {
            contentBounds: D2D_RECT_F {
                left: f32::MIN,
                top: f32::MIN,
                right: f32::MAX,
                bottom: f32::MAX,
            },
            geometricMask: ManuallyDrop::new(Some(mask.clone())),
            maskAntialiasMode: D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
            maskTransform: Matrix3x2::identity(),
            opacity: 1.0,
            opacityBrush: ManuallyDrop::new(None),
            layerOptions: D2D1_LAYER_OPTIONS1_NONE,
        };
        unsafe { self.dc.PushLayer(&params, None) };
        // The struct holds its own reference; give it back.
        let _ = ManuallyDrop::into_inner(params.geometricMask);
    }

    pub fn pop_mask(&self) {
        if !self.dry {
            unsafe { self.dc.PopLayer() };
        }
    }

    pub fn path(&self, build: impl FnOnce(&ID2D1GeometrySink)) -> Option<ID2D1Geometry> {
        unsafe {
            let g = self.f.d2d.CreatePathGeometry().ok()?;
            let sink = g.Open().ok()?;
            build(&sink);
            sink.Close().ok()?;
            g.cast().ok()
        }
    }
}

pub fn v2(x: f32, y: f32) -> Vector2 {
    Vector2 { X: x, Y: y }
}

/// Premultiplied BGRA pixels as a bitmap for `dc`.
pub fn bitmap(dc: &ID2D1DeviceContext, size: (u32, u32), data: &[u8]) -> Result<ID2D1Bitmap> {
    let props = D2D1_BITMAP_PROPERTIES1 {
        pixelFormat: D2D1_PIXEL_FORMAT {
            format: DXGI_FORMAT_B8G8R8A8_UNORM,
            alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
        },
        dpiX: 96.0,
        dpiY: 96.0,
        bitmapOptions: D2D1_BITMAP_OPTIONS_NONE,
        colorContext: ManuallyDrop::new(None),
    };
    unsafe {
        let b = dc.CreateBitmap(
            D2D_SIZE_U {
                width: size.0,
                height: size.1,
            },
            Some(data.as_ptr() as *const _),
            size.0 * 4,
            &props,
        )?;
        b.cast()
    }
}
