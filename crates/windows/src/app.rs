//! The notch: a borderless, topmost, click-through-where-empty window at the top centre of
//! every display. Push the pointer upward into the top edge to make it spring out, then click
//! to pin it open; moving away or clicking elsewhere closes it. `Core` runs on a tokio runtime
//! and posts a message whenever its state changes; what is playing comes from `media` the same
//! way. Nothing is drawn while nothing moves, except the visualizer's bars at 30 frames a second
//! while music plays.

use std::cell::RefCell;
use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicIsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use chrono::Utc;
use tokio::sync::watch;
use usagetray_core::model::Provider;
use usagetray_core::state::REFRESH_CHOICES;
use usagetray_core::{Core, CoreOptions, StateDto, UsageReport};
use windows::core::{w, Interface, Result, BOOL, HSTRING};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::{
    ID2D1Bitmap, ID2D1Bitmap1, ID2D1Geometry, ID2D1GeometrySink,
};
use windows::Win32::Graphics::Dwm::{
    DwmFlush, DwmSetWindowAttribute, DWMWA_TRANSITIONS_FORCEDISABLED,
};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::Graphics::Imaging::IWICBitmapSource;
use windows::Win32::System::Com::{CoInitializeEx, COINIT_APARTMENTTHREADED};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Input::{
    GetRawInputData, RegisterRawInputDevices, HRAWINPUT, MOUSE_MOVE_ABSOLUTE, RAWINPUT,
    RAWINPUTDEVICE, RAWINPUTHEADER, RIDEV_INPUTSINK, RIDEV_REMOVE, RID_INPUT, RIM_TYPEMOUSE,
};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::anim::{smoothstep, Feel, Spring};
use crate::audio::{Audio, BARS};
use crate::gfx::{
    v2, Canvas, Color, Device, Factories, Offscreen, Rect, ShadowSprite, Surface, TextCache,
};
use crate::media::{Cmd, Media, NowPlaying, Pixels, QueueItem};
use crate::paint::{
    self, theme, Action, Hit, MediaView, Page, Peek, View, GROUPS, MAX_W, MODES, RANGES,
};
use crate::prefs::{autostart, Prefs};
use crate::tray::{self, Tray};

const CLASS: windows::core::PCWSTR = w!("UsageTrayNotch");

/// Not in the `windows` crate: `NIN_SELECT | NINF_KEY`, and the mouse-leave message.
const NIN_KEYSELECT: u32 = NIN_SELECT | NINF_KEY;
const WM_MOUSELEAVE: u32 = 0x02A3;

const WM_STATE: u32 = WM_APP + 1;
const WM_PEEK: u32 = WM_APP + 2;
const WM_SHOW: u32 = WM_APP + 4;
const WM_ACTIVATE_LATER: u32 = WM_APP + 5;
const WM_CLICK_OUTSIDE: u32 = WM_APP + 6;
const WM_MEDIA: u32 = WM_APP + 7;
const WM_REPORT: u32 = WM_APP + 8;

const T_CLOSE: usize = 2;
const T_PEEK: usize = 3;
const T_FULLSCREEN: usize = 4;
/// The visualizer's frames, while nothing else moves.
const T_VIS: usize = 5;
/// A paused player's cover leaves the closed notch after a while.
const T_MEDIA_IDLE: usize = 6;

const HOVER_SCALE: f32 = 1.075;
const PRESS_SCALE: f32 = 0.94;
const CLOSE_GRACE_MS: u32 = 350;

/// Margin kept around the open notch for the shadow (DIPs).
const MARGIN: f32 = 28.0;
/// How far each music wing reaches out of the closed notch.
const WING_W: f32 = 36.0;
/// How far a page slides as it gives way to the next.
const SLIDE: f32 = 56.0;
/// How long a paused player keeps its place by the closed notch.
const PAUSED_LINGER: u32 = 20_000;
const CLOSED: (f32, f32, f32) = (196.0, 32.0, 13.0);
const MINIMAL: (f32, f32, f32) = (150.0, 7.0, 3.5);
const PEEK: (f32, f32, f32) = (470.0, 76.0, 24.0);
const OPEN_R: f32 = 26.0;

static HWND_RAW: AtomicIsize = AtomicIsize::new(0);

/// `USAGETRAY_TRACE=1` logs notch state changes and frame times to `trace.log` in the data
/// folder (also in demo mode, which keeps no other log).
fn trace(core: &Core, msg: &str) {
    use std::io::Write;
    static FILE: std::sync::OnceLock<Option<Mutex<std::fs::File>>> = std::sync::OnceLock::new();
    let file = FILE.get_or_init(|| {
        std::env::var_os("USAGETRAY_TRACE")?;
        std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(core.data_dir().join("trace.log"))
            .ok()
            .map(Mutex::new)
    });
    if let Some(f) = file {
        let mut f = f.lock().unwrap_or_else(|e| e.into_inner());
        let _ = writeln!(f, "{} {msg}", Utc::now().format("%H:%M:%S%.3f"));
    }
}
static PEEKS: Mutex<VecDeque<(String, String)>> = Mutex::new(VecDeque::new());
/// The open notch in screen pixels (left, top, right, bottom), for the mouse hook.
static SHAPE_PX: Mutex<(i32, i32, i32, i32)> = Mutex::new((0, 0, 0, 0));

/// While the notch is pinned open, any click outside it closes it. Activation alone is not
/// enough: Windows may refuse to bring a tool window to the foreground.
unsafe extern "system" fn mouse_hook(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code >= 0
        && matches!(
            wp.0 as u32,
            WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_NCLBUTTONDOWN
        )
    {
        let info = unsafe { &*(lp.0 as *const MSLLHOOKSTRUCT) };
        let (l, t, r, b) = *SHAPE_PX.lock().unwrap_or_else(|e| e.into_inner());
        let p = info.pt;
        if p.x < l || p.x >= r || p.y < t || p.y >= b {
            let h = HWND(HWND_RAW.load(Ordering::SeqCst) as *mut _);
            unsafe {
                let _ = PostMessageW(Some(h), WM_CLICK_OUTSIDE, WPARAM(0), LPARAM(0));
            }
        }
    }
    unsafe { CallNextHookEx(None, code, wp, lp) }
}

thread_local! {
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
}

static PENDING_REPORT: Mutex<
    Option<(
        (usize, usize, usize, Option<chrono::DateTime<Utc>>),
        UsageReport,
    )>,
> = Mutex::new(None);

/// Raw mouse travel still carries intent when the pointer is clamped to the top screen edge.
/// Sideways motion and ordinary hover never arm the notch.
#[derive(Clone, Copy, Debug, Default)]
struct EdgePush {
    travel: f32,
    armed: bool,
}

impl EdgePush {
    const THRESHOLD: f32 = 10.0;

    fn update(&mut self, point: (f32, f32), delta: (f32, f32), target: Rect) -> bool {
        let inside = point.0 >= target.x
            && point.0 <= target.right()
            && point.1 >= target.y - 1.0
            && point.1 <= target.bottom();
        if !inside {
            self.reset();
            return false;
        }
        if self.armed {
            return false;
        }
        let (dx, dy) = delta;
        // Threshold scales down only when the target itself is shorter than THRESHOLD (minimal mode).
        let threshold = Self::THRESHOLD.min((target.h - 1.0).max(4.0));
        if dy >= 0.0 || -dy <= dx.abs() {
            self.travel = 0.0;
            return false;
        }
        self.travel += -dy;
        if point.1 > target.y + 1.0 || self.travel < threshold {
            return false;
        }
        self.armed = true;
        true
    }

    fn reset(&mut self) {
        self.travel = 0.0;
        self.armed = false;
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Mode {
    Closed,
    Hover,
    Peek,
    Open { pinned: bool },
}

/// Everything about one frame's shape and fades, in DIPs.
struct Geo {
    win_w: f32,
    w: f32,
    h: f32,
    r: f32,
    closed_a: f32,
    peek_a: f32,
    open_a: f32,
    /// 0 when closed, 1 when fully open: drives the shadow.
    lift: f32,
    open_h: f32,
    /// The width the current page is laid out for, and the scale its content is drawn
    /// at: below 1 only while the notch opens or closes, so the page grows with the shape.
    page_w: f32,
    scale: f32,
    /// The closed notch's own width, and how far its music wings are out (0–1).
    closed_w: f32,
    wing: f32,
    hover_scale: f32,
    minimal: bool,
    glass: bool,
}

impl Geo {
    /// The body's colour: black, or see-through black that clears a little as it opens,
    /// like a translucent terminal.
    fn body(&self) -> Color {
        if self.glass {
            Color(0.02, 0.02, 0.03, 0.92 - 0.14 * self.lift)
        } else {
            theme::BG
        }
    }
    fn x(&self) -> f32 {
        (self.win_w - self.w) / 2.0
    }
    /// Where the open page is drawn: centred in the shape, lifted slightly while it
    /// fades. Returns (x, y, scale) in window DIPs.
    fn content(&self) -> (f32, f32, f32) {
        let s = self.scale;
        let x = self.x() + (self.w - self.page_w * s) / 2.0;
        (x, self.dy(), s)
    }
    fn dy(&self) -> f32 {
        -10.0 * (1.0 - self.open_a)
    }
    fn ear(&self) -> f32 {
        (self.r * 0.55).clamp(3.0, 12.0)
    }
}

fn shape(
    c: &Canvas,
    x0: f32,
    w: f32,
    h: f32,
    r: f32,
    ear: f32,
    closed: bool,
) -> Option<ID2D1Geometry> {
    let x1 = x0 + w;
    let r = r.min(w / 2.0).min((h - ear).max(0.0));
    c.path(|s: &ID2D1GeometrySink| unsafe {
        let arc = |s: &ID2D1GeometrySink, x: f32, y: f32, rad: f32, cw: bool| {
            s.AddArc(&windows::Win32::Graphics::Direct2D::D2D1_ARC_SEGMENT {
                point: v2(x, y),
                size: D2D_SIZE_F {
                    width: rad,
                    height: rad,
                },
                rotationAngle: 0.0,
                sweepDirection: if cw {
                    windows::Win32::Graphics::Direct2D::D2D1_SWEEP_DIRECTION_CLOCKWISE
                } else {
                    windows::Win32::Graphics::Direct2D::D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE
                },
                arcSize: windows::Win32::Graphics::Direct2D::D2D1_ARC_SIZE_SMALL,
            })
        };
        s.BeginFigure(
            v2(x0 - ear, if closed { -1.0 } else { 0.0 }),
            if closed {
                D2D1_FIGURE_BEGIN_FILLED
            } else {
                D2D1_FIGURE_BEGIN_HOLLOW
            },
        );
        if closed {
            s.AddLine(v2(x0 - ear, 0.0));
        }
        // Concave ears flare the notch into the top edge, like a display cut-out.
        arc(s, x0, ear, ear, true);
        s.AddLine(v2(x0, h - r));
        arc(s, x0 + r, h, r, false);
        s.AddLine(v2(x1 - r, h));
        arc(s, x1, h - r, r, false);
        s.AddLine(v2(x1, ear));
        arc(s, x1 + ear, 0.0, ear, true);
        if closed {
            s.AddLine(v2(x1 + ear, -1.0));
        }
        s.EndFigure(if closed {
            D2D1_FIGURE_END_CLOSED
        } else {
            D2D1_FIGURE_END_OPEN
        });
    })
}

/// Prepared images a frame draws instead of re-rendering: the shadow sprite, the open page
/// while the shape moves, and the page being switched away from.
#[derive(Default)]
struct Layers<'a> {
    shadow: Option<&'a ShadowSprite>,
    cached: Option<&'a ID2D1Bitmap>,
    outgoing: Option<Outgoing<'a>>,
}

/// A page sliding out: its picture and size, how far the switch has gone (0–1), and the
/// way the pages went (+1 to a later page).
#[derive(Clone, Copy)]
struct Outgoing<'a> {
    bmp: &'a ID2D1Bitmap,
    w: f32,
    h: f32,
    t: f32,
    dir: f32,
}

/// Draws the whole notch for one frame and returns its click targets in window DIPs.
/// `v.mouse` is in window DIPs; each part gets it in its own frame.
fn compose(
    c: &mut Canvas,
    g: &Geo,
    v: &View,
    peek: Option<&Peek>,
    tone: Color,
    layers: Layers,
) -> Vec<Hit> {
    let mut hits = Vec::new();
    let x0 = g.x();
    let ear = g.ear();
    let Some(body) = shape(c, x0, g.w, g.h, g.r, ear, true) else {
        return hits;
    };
    let base = c.opacity;
    if let Some(sp) = layers.shadow {
        // The top corners sit above the screen edge, so the shadow's rounded top is hidden.
        let r = Rect::new(x0, -g.r, g.w, g.h + g.r);
        // Under a see-through body only the shadow outside the shape may show, or the
        // shadow would darken the glass itself.
        let mask = g
            .glass
            .then(|| c.outside(Rect::new(x0 - 80.0, -g.r, g.w + 160.0, g.h + 120.0), &body))
            .flatten();
        if let Some(m) = &mask {
            c.push_mask(m);
        }
        c.sprite_shadow(sp, r, 0.55 * g.lift, 6.0);
        if mask.is_some() {
            c.pop_mask();
        }
    }
    c.fill_geometry(&body, g.body());
    if let Some(rim) = shape(c, x0, g.w, g.h, g.r, ear, false) {
        let a = 0.75 - 0.5 * g.lift;
        let far = tone.mix(theme::ACCENT, 0.55);
        c.stroke_geometry_gradient(
            &rim,
            &[
                (0.0, tone.alpha(0.0)),
                (0.22, tone.alpha(a)),
                (0.78, far.alpha(a)),
                (1.0, far.alpha(0.0)),
            ],
            x0 - ear,
            x0 + g.w + ear,
            1.2,
        );
    }
    // Content is inset from the sides, so a rectangular clip is enough while it reveals.
    c.clip(Rect::new(x0, 0.0, g.w, g.h));
    if g.closed_a > 0.01 && !g.minimal {
        let hs = g.hover_scale.max(0.1);
        // Closed content keeps its own size and place and fades out there, scaling with hover/press.
        if let (Some(m), true) = (v.media.as_ref(), g.wing > 0.01) {
            c.transform(hs, x0, 0.0);
            paint::wings(c, m, 0.0, g.w / hs, g.h / hs, g.wing * g.closed_a);
            c.reset_transform();
        }
        c.opacity = base * g.closed_a;
        c.transform(hs, x0 + (g.w - g.closed_w * hs) / 2.0, 0.0);
        paint::collapsed(c, v, g.closed_w, CLOSED.1);
        c.reset_transform();
    }
    if let (Some(p), true) = (peek, g.peek_a > 0.01) {
        c.opacity = base * g.peek_a;
        c.translate(x0 + (g.w - PEEK.0) / 2.0, 0.0);
        paint::peek(c, v, p, PEEK.0, PEEK.1);
    }
    if g.open_a > 0.01 {
        let (px, dy, sc) = g.content();
        let mid = x0 + g.w / 2.0;
        let mut local = Vec::new();
        // A page switch slides the old page out the way the pages went, and the new one
        // in behind it, each fading as it goes.
        let footer_top = g.h - sc * paint::FOOTER_H;
        c.clip(Rect::new(x0, 0.0, g.w, footer_top));
        let incoming = match layers.outgoing {
            Some(o) => {
                let ox = mid - o.w * sc / 2.0 - o.dir * SLIDE * o.t;
                c.transform(sc, ox, dy);
                c.opacity = base * g.open_a * (1.0 - o.t);
                c.image(o.bmp, Rect::new(0.0, 0.0, o.w, o.h));
                (o.t, o.dir * SLIDE * (1.0 - o.t))
            }
            None => (1.0, 0.0),
        };
        let ix = px + incoming.1;
        c.transform(sc, ix, dy);
        c.opacity = base * g.open_a * incoming.0;
        match layers.cached {
            Some(bmp) => c.image(bmp, Rect::new(0.0, 0.0, g.page_w, g.open_h)),
            None => {
                let pv = v.local(ix, dy, sc);
                let mut page_hits = Vec::new();
                paint::expanded(c, &pv, &mut page_hits, g.page_w, g.open_h);
                local.extend(page_hits.into_iter().map(|h| (h, ix)));
            }
        }
        c.reset_transform();
        c.unclip();
        // The header (with the centered page bar) spans the shape and stays put while pages slide.
        c.opacity = base * g.open_a;
        let cw = g.w / sc;
        c.transform(sc, x0, dy);
        let chrome = v.local(x0, dy, sc);
        let mut chrome_hits = Vec::new();
        paint::header(c, &chrome, &mut chrome_hits, cw);
        local.extend(chrome_hits.into_iter().map(|h| (h, x0)));
        if g.open_a > 0.5 {
            hits.extend(local.into_iter().map(|(mut h, ox)| {
                h.r = Rect::new(ox + h.r.x * sc, dy + h.r.y * sc, h.r.w * sc, h.r.h * sc);
                h
            }));
        }
    }
    c.reset_transform();
    c.opacity = base;
    c.unclip();
    if g.open_a > 0.5 {
        paint::tooltip(c, &hits, v.mouse, Rect::new(x0, 0.0, g.w, g.h));
    }
    hits
}

/// The notch's shape and fades for reveal `rv` (closed 0 → open 1) and peek `pv`, with the
/// open notch `height` × `width` now and its page laid out at `page_w` × `open_h`.
#[allow(clippy::too_many_arguments)]
fn geo_for(
    closed: (f32, f32, f32),
    wing: f32,
    hover_scale: f32,
    rv: f32,
    pv: f32,
    (width, height): (f32, f32),
    (page_w, open_h): (f32, f32),
    win_w: f32,
    (minimal, glass): (bool, bool),
) -> Geo {
    let c = closed;
    let hs = hover_scale;
    let cw = (c.0 + 2.0 * WING_W * wing) * hs;
    let ch = if minimal && hs > 1.0 {
        c.1 + (hs - 1.0) / (HOVER_SCALE - 1.0) * 5.0
    } else {
        c.1 * hs
    };
    let cr = if minimal && hs > 1.0 {
        ch / 2.0
    } else {
        c.2 * hs
    };
    // Width leads height a little, so the notch spreads before it drops.
    let lead = |t: f32| {
        if t < 1.0 {
            1.0 - (1.0 - t.max(0.0)).powf(1.35)
        } else {
            t
        }
    };
    let w = cw + lead(rv) * (width - cw) + lead(pv) * (PEEK.0 - cw);
    let h = ch + rv * (height - ch) + pv * (PEEK.1 - ch);
    let r = cr + rv.clamp(0.0, 1.0) * (OPEN_R - cr) + pv.clamp(0.0, 1.0) * (PEEK.2 - cr);
    let w = w.clamp(cw.min(c.0), win_w - 4.0);
    let hover_lift = ((hs - 1.0) / (HOVER_SCALE - 1.0)).clamp(0.0, 1.0) * 0.45;
    Geo {
        win_w,
        w,
        h: h.max(ch),
        r,
        // Closed content leaves early in an open and returns late in a close; open content
        // does the reverse, so the two never overlap.
        closed_a: 1.0 - smoothstep(0.0, 0.3, rv.max(pv)),
        peek_a: smoothstep(0.55, 1.0, pv),
        open_a: smoothstep(0.55, 1.0, rv),
        lift: smoothstep(0.0, 1.0, rv.max(pv * 0.6)).max(hover_lift),
        open_h,
        page_w,
        scale: if rv < 0.999 {
            (w / page_w).min(1.0)
        } else {
            1.0
        },
        closed_w: c.0,
        wing,
        hover_scale: hs,
        minimal,
        glass,
    }
}

#[derive(Clone, Copy, PartialEq)]
struct Monitor {
    /// Work in physical pixels; `scale` converts DIPs.
    rect: RECT,
    dpi: u32,
    primary: bool,
}

unsafe extern "system" fn collect_monitor(
    hmon: HMONITOR,
    _: HDC,
    _: *mut RECT,
    lp: LPARAM,
) -> BOOL {
    let mut mi = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    if unsafe { GetMonitorInfoW(hmon, &mut mi) }.as_bool() {
        let (mut dx, mut dy) = (96u32, 96u32);
        let _ = unsafe { GetDpiForMonitor(hmon, MDT_EFFECTIVE_DPI, &mut dx, &mut dy) };
        let list = unsafe { &mut *(lp.0 as *mut Vec<Monitor>) };
        list.push(Monitor {
            rect: mi.rcMonitor,
            dpi: dx,
            primary: (mi.dwFlags & 1) != 0,
        });
    }
    BOOL(1)
}

impl Monitor {
    fn primary() -> Self {
        unsafe {
            let hmon = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
            let mut mi = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            let _ = GetMonitorInfoW(hmon, &mut mi);
            let (mut dx, mut dy) = (96u32, 96u32);
            let _ = GetDpiForMonitor(hmon, MDT_EFFECTIVE_DPI, &mut dx, &mut dy);
            Monitor {
                rect: mi.rcMonitor,
                dpi: dx,
                primary: (mi.dwFlags & 1) != 0,
            }
        }
    }
    fn all() -> Vec<Self> {
        let mut list: Vec<Monitor> = Vec::new();
        unsafe {
            let _ = EnumDisplayMonitors(
                None,
                None,
                Some(collect_monitor),
                LPARAM(&mut list as *mut Vec<Monitor> as isize),
            );
        }
        list.sort_by_key(|m| (!m.primary, m.rect.left, m.rect.top));
        if list.is_empty() {
            list.push(Self::primary());
        }
        list
    }
    fn scale(&self) -> f32 {
        self.dpi as f32 / 96.0
    }
    fn w_dip(&self) -> f32 {
        (self.rect.right - self.rect.left) as f32 / self.scale()
    }
    fn h_dip(&self) -> f32 {
        (self.rect.bottom - self.rect.top) as f32 / self.scale()
    }
}

/// Secondary display window: shows the closed notch (with wings, alerts, and peek) and
/// becomes the active notch window if hovered or clicked.
struct Peer {
    hwnd: HWND,
    mon: Monitor,
    win_dip: (f32, f32),
    surface: Surface,
    region: Option<(i32, i32, i32, i32)>,
    hidden: bool,
    clear_checks: u32,
}

struct App {
    hwnd: HWND,
    /// Initial window created in `run()`, kept fixed for timers, background posts, and tray.
    tray_hwnd: HWND,
    peers: Vec<Peer>,
    f: Factories,
    dev: Device,
    surface: Surface,
    text: TextCache,
    logo_src: HashMap<Provider, IWICBitmapSource>,
    logos: HashMap<Provider, ID2D1Bitmap>,
    core: Arc<Core>,
    rt: tokio::runtime::Runtime,
    rx: watch::Receiver<StateDto>,
    state: StateDto,
    prefs: Prefs,
    autostart: bool,
    tray: Tray,
    mon: Monitor,
    win_dip: (f32, f32),
    mode: Mode,
    /// 0 closed → 1 open. Size, fades and shadow all follow it, so they move as one.
    reveal: Spring,
    /// 0 → 1 while a limit alert drops out of the notch.
    peek_reveal: Spring,
    /// Scale of the closed notch when edge-pushed (1.075) or squashed by a press (0.94).
    hover_scale: Spring,
    /// Height and width of the open notch; they animate when the page or its content
    /// changes.
    height: Spring,
    width: Spring,
    /// 0 → 1 as the music wings come out of the closed notch.
    wing: Spring,
    /// Tracks deliberate upward pointer travel at the top edge before arming `Mode::Hover`.
    edge_push: EdgePush,
    /// Left button held down on the hovered/peeking notch, waiting for release inside to open.
    notch_pressed: bool,
    /// Whether raw mouse input is registered to receive clamped upward travel at y = 0.
    raw_mouse: bool,
    /// The page being switched away from, sliding out.
    switching: Option<Switch>,
    /// Whether the previous frame asked for another one (the first frame of a motion
    /// steps one frame's time, not the time since the last motion ended).
    in_motion: bool,
    page: Page,
    pages: Vec<Page>,
    scroll: f32,
    content_h: f32,
    open_h: f32,
    /// The width the current page is laid out for.
    open_w: f32,
    usage: Option<UsageReport>,
    usage_key: Option<(usize, usize, usize, Option<chrono::DateTime<Utc>>)>,
    range: usize,
    group: usize,
    hits: Vec<Hit>,
    mouse: Option<(f32, f32)>,
    pressed: Option<Action>,
    tracking: bool,
    peek: Option<Peek>,
    hidden: bool,
    last_frame: Instant,
    start: Instant,
    frame_pending: bool,
    reduced_motion: bool,
    taskbar_created: u32,
    region: Option<(i32, i32, i32, i32)>,
    hook: Option<HHOOK>,
    closed_at: Instant,
    shadow: Option<ShadowSprite>,
    /// Frames drawn in the current animation: count, total and worst draw time (ms).
    frame_stats: (u32, f32, f32),
    /// The open page drawn once while the notch animates, keyed by page, height and scroll.
    content_cache: Option<(ID2D1Bitmap1, (Page, i32, i32, i32))>,
    /// Index of the click target under the pointer; hover redraws only when it changes.
    hover: Option<usize>,
    /// Consecutive full-screen checks that found nothing in the way.
    clear_checks: u32,
    media: Media,
    audio: Audio,
    playing: Option<NowPlaying>,
    /// Bitmaps for the cover and the app's icon, with the picture they were made from.
    art: Option<(u64, ID2D1Bitmap)>,
    app_icon: Option<(u64, ID2D1Bitmap)>,
    /// When the player was last seen playing; a paused one lingers by the notch a while.
    played_at: Option<Instant>,
    /// The visualizer's bars as drawn.
    bars: [f32; BARS],
    /// The scrubber while it is held: where (0–1), and its rectangle in window DIPs.
    scrub: Option<(f32, Rect)>,
    queue_open: bool,
    /// Each account's rings, gliding to new values.
    ring_springs: HashMap<String, [Spring; 2]>,
    rings: HashMap<String, [f32; 2]>,
    /// Frames drawn in full since the notch last moved; once both buffers hold the same
    /// picture, the bars redraw only the notch itself.
    settled_frames: u32,
}

/// A page sliding out: its picture, its size, the way the pages went, and the progress.
struct Switch {
    bmp: ID2D1Bitmap1,
    w: f32,
    h: f32,
    dir: f32,
    t: Spring,
}

impl App {
    fn scale(&self) -> f32 {
        self.mon.scale()
    }

    fn max_open_h(&self) -> f32 {
        (self.mon.h_dip() * 0.86).min(820.0)
    }

    /// Window size and position for every connected monitor: wide enough for the open notch
    /// and its shadow, centred at each display's top edge.
    fn place(&mut self) {
        let mons = Monitor::all();
        while self.peers.len() + 1 < mons.len() {
            let Ok(hwnd) = create_notch_hwnd() else {
                break;
            };
            let Ok(surface) = Surface::new(&self.dev, hwnd, (1, 1), mons[0].dpi as f32) else {
                unsafe {
                    let _ = DestroyWindow(hwnd);
                }
                break;
            };
            unsafe {
                let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            }
            self.peers.push(Peer {
                hwnd,
                mon: mons[0],
                win_dip: (MAX_W + 2.0 * MARGIN, 400.0),
                surface,
                region: None,
                hidden: false,
                clear_checks: 0,
            });
        }
        while self.peers.len() + 1 > mons.len() {
            if let Some(peer) = self.peers.pop() {
                unsafe {
                    let _ = DestroyWindow(peer.hwnd);
                }
            }
        }
        let active_idx = mons
            .iter()
            .position(|m| m.rect == self.mon.rect)
            .unwrap_or(0);
        self.mon = mons[active_idx];
        let mut rest = mons
            .into_iter()
            .enumerate()
            .filter(|(i, _)| *i != active_idx)
            .map(|(_, m)| m);
        for peer in &mut self.peers {
            if let Some(m) = rest.next() {
                peer.mon = m;
            }
        }

        let place_one = |hwnd: HWND, mon: &Monitor, surface: &mut Surface| -> Option<(f32, f32)> {
            let s = mon.scale();
            let w = (MAX_W + 2.0 * MARGIN).min(mon.w_dip());
            let h = (mon.h_dip() * 0.86).min(820.0) + MARGIN;
            let px = ((w * s).ceil() as i32, (h * s).ceil() as i32);
            let x = mon.rect.left + ((mon.rect.right - mon.rect.left) - px.0) / 2;
            let y = mon.rect.top;
            unsafe {
                let _ = SetWindowPos(hwnd, Some(HWND_TOPMOST), x, y, px.0, px.1, SWP_NOACTIVATE);
            }
            if let Err(e) = surface.resize((px.0 as u32, px.1 as u32), mon.dpi as f32) {
                self.core.log(&format!("resize: {e}"));
                return None;
            }
            Some((w, h))
        };

        if let Some(dip) = place_one(self.hwnd, &self.mon, &mut self.surface) {
            self.win_dip = dip;
        } else {
            self.recover();
            return;
        }
        for peer in &mut self.peers {
            if let Some(dip) = place_one(peer.hwnd, &peer.mon, &mut peer.surface) {
                peer.win_dip = dip;
                peer.region = None;
            }
        }
        self.region = None;
        self.shadow = None;
        self.settled_frames = 0;
        self.retarget(true);
    }

    fn activate_hwnd(&mut self, target: HWND) {
        let Some(idx) = self.peers.iter().position(|p| p.hwnd == target) else {
            return;
        };
        let peer = &mut self.peers[idx];
        std::mem::swap(&mut self.hwnd, &mut peer.hwnd);
        std::mem::swap(&mut self.mon, &mut peer.mon);
        std::mem::swap(&mut self.win_dip, &mut peer.win_dip);
        std::mem::swap(&mut self.surface, &mut peer.surface);
        std::mem::swap(&mut self.region, &mut peer.region);
        std::mem::swap(&mut self.hidden, &mut peer.hidden);
        std::mem::swap(&mut self.clear_checks, &mut peer.clear_checks);
        self.tracking = false;
        self.mouse = None;
        self.hover = None;
        self.pressed = None;
        self.notch_pressed = false;
        self.edge_push.reset();
        self.content_cache = None;
        self.shadow = None;
        self.region = None;
        peer.region = None;
        self.set_raw_mouse(false);
        self.settled_frames = 0;
        self.tray.update(&self.f, &self.state, self.mon.dpi);
        self.retarget(true);
    }

    fn closed_size(&self) -> (f32, f32, f32) {
        if self.prefs.minimal {
            MINIMAL
        } else {
            CLOSED
        }
    }

    /// What is playing, ready to draw, while Now Playing is on.
    fn media_view(&self) -> Option<MediaView<'_>> {
        if !self.prefs.now_playing {
            return None;
        }
        let np = self.playing.as_ref()?;
        Some(MediaView {
            np,
            art: self.art.as_ref().map(|a| &a.1),
            icon: self.app_icon.as_ref().map(|a| &a.1),
            accent: np
                .accent
                .map(|[r, g, b]| Color(r, g, b, 1.0))
                .unwrap_or(Color::white(0.85)),
            bars: self.bars,
            scrub: self.scrub.map(|s| s.0),
        })
    }

    /// The view with the pointer in window DIPs (`compose` maps it into each part).
    fn view(&self) -> View<'_> {
        View {
            state: &self.state,
            page: self.page,
            pages: &self.pages,
            usage: self.usage.as_ref(),
            range: self.range,
            group: self.group,
            prefs: &self.prefs,
            autostart: self.autostart,
            logos: &self.logos,
            media: self.media_view(),
            queue_open: self.queue_open,
            rings: &self.rings,
            mouse: self.mouse,
            pressed: self.pressed.as_ref(),
            time: self.start.elapsed().as_secs_f32(),
            now: Utc::now(),
            scroll: self.scroll,
        }
    }

    /// The page as a still picture, for the frames where the shape moves.
    fn still(&self) -> View<'_> {
        View {
            mouse: None,
            pressed: None,
            ..self.view()
        }
    }

    /// Natural width and height of the open notch, measured with the same painter.
    fn measure_open(&mut self) -> (f32, f32) {
        let (w, natural) = {
            let mut text = std::mem::take(&mut self.text);
            let v = View {
                scroll: 0.0,
                ..self.still()
            };
            let wh = match Canvas::new(&self.surface.dc, &self.f, &mut text, true) {
                Ok(mut c) => {
                    let w = paint::page_width(&mut c, &v);
                    (w, paint::expanded_height(&mut c, &v, w))
                }
                Err(_) => (MAX_W, 300.0),
            };
            self.text = text;
            wh
        };
        self.content_h = natural - paint::HEADER_H - paint::FOOTER_H - 6.0;
        let cap = if self.page == Page::Music {
            430.0
        } else {
            self.max_open_h()
        };
        (w, natural.clamp(180.0, cap))
    }

    /// Point the springs at the current mode.
    fn retarget(&mut self, jump: bool) {
        let open = matches!(self.mode, Mode::Open { .. });
        if open {
            (self.open_w, self.open_h) = self.measure_open();
            let area = self.open_h - paint::HEADER_H - paint::FOOTER_H;
            self.scroll = self.scroll.clamp(0.0, (self.content_h - area).max(0.0));
        }
        let rv = if open { 1.0 } else { 0.0 };
        let pv = if self.mode == Mode::Peek { 1.0 } else { 0.0 };
        let hs_target = if self.notch_pressed && self.mode == Mode::Hover {
            PRESS_SCALE
        } else if self.mode == Mode::Hover {
            HOVER_SCALE
        } else {
            1.0
        };
        if jump || self.reduced_motion {
            self.reveal.jump(rv);
            self.peek_reveal.jump(pv);
            self.hover_scale.jump(hs_target);
            self.height.jump(self.open_h);
            self.width.jump(self.open_w);
            self.wing.jump(self.wing_target());
            self.switching = None;
        } else {
            let feel = |s: &Spring, t: f32| if t > s.value { Feel::OPEN } else { Feel::CLOSE };
            self.reveal.set(rv, feel(&self.reveal, rv));
            self.peek_reveal.set(pv, feel(&self.peek_reveal, pv));
            let hs_feel = if self.notch_pressed {
                Feel::PRESS
            } else if self.mode == Mode::Hover {
                if self.hover_scale.value < 1.0 {
                    Feel::PRESS
                } else {
                    Feel::HOVER
                }
            } else if self.mode == Mode::Closed {
                Feel::UNHOVER
            } else {
                Feel::OPEN
            };
            self.hover_scale.set(hs_target, hs_feel);
            if open {
                // Opening grows straight to the right size; once open, the size eases.
                if self.reveal.value < 0.05 {
                    self.height.jump(self.open_h);
                    self.width.jump(self.open_w);
                } else {
                    self.height.set(self.open_h, Feel::RESIZE);
                    self.width.set(self.open_w, Feel::TAB);
                }
            }
            let wt = self.wing_target();
            if wt != self.wing.target {
                let feel = if wt > self.wing.value {
                    Feel::GROW
                } else {
                    Feel::SHRINK
                };
                self.wing.set(wt, feel);
            }
        }
        self.request_frame();
    }

    /// Whether the music wings show beside the closed notch: while something plays, and
    /// a little while after it pauses.
    fn media_live(&self) -> bool {
        let Some(np) = &self.playing else {
            return false;
        };
        self.prefs.now_playing
            && !self.prefs.minimal
            && (np.playing
                || self
                    .played_at
                    .is_some_and(|t| t.elapsed().as_millis() < PAUSED_LINGER as u128))
    }

    fn wing_target(&self) -> f32 {
        if self.media_live() {
            1.0
        } else {
            0.0
        }
    }

    /// Whether the visualizer's bars are on screen right now.
    fn bars_visible(&self) -> bool {
        let any_visible = !self.hidden || self.peers.iter().any(|p| !p.hidden);
        if !any_visible || !self.playing.as_ref().is_some_and(|n| n.playing) {
            return false;
        }
        let open = matches!(self.mode, Mode::Open { .. });
        (open && matches!(self.page, Page::Music | Page::Home))
            || (!open && self.mode != Mode::Peek && self.wing.value > 0.01)
    }

    fn geo(&self) -> Geo {
        geo_for(
            self.closed_size(),
            self.wing.value,
            self.hover_scale.value,
            self.reveal.value,
            self.peek_reveal.value,
            (self.width.value, self.height.value),
            (self.open_w, self.open_h),
            self.win_dip.0,
            (self.prefs.minimal, self.prefs.glass),
        )
    }

    /// Geometry used for hit testing and window region so a press squash (`0.94`) while
    /// hovered never shrinks the target out from under a stationary pointer.
    fn hit_geo(&self) -> Geo {
        if self.mode == Mode::Hover {
            geo_for(
                self.closed_size(),
                self.wing.value,
                self.hover_scale.value.max(HOVER_SCALE),
                self.reveal.value,
                self.peek_reveal.value,
                (self.width.value, self.height.value),
                (self.open_w, self.open_h),
                self.win_dip.0,
                (self.prefs.minimal, self.prefs.glass),
            )
        } else {
            self.geo()
        }
    }

    fn tone(&self) -> Color {
        self.state
            .lowest
            .as_ref()
            .map(|l| paint::tone(l.percent_left))
            .unwrap_or(Color::white(0.5))
    }

    /// Whether the shape itself is moving (the page is then drawn as a still picture).
    fn moving(&self) -> bool {
        !(self.reveal.settled()
            && self.peek_reveal.settled()
            && self.hover_scale.settled()
            && self.height.settled()
            && self.width.settled()
            && self.wing.settled())
            || self.switching.is_some()
    }

    fn animating(&self) -> bool {
        self.moving()
            || self
                .ring_springs
                .values()
                .any(|[a, b]| !a.settled() || !b.settled())
            || self.state.refreshing
            || (matches!(self.mode, Mode::Open { .. })
                && self.state.accounts.iter().any(|a| a.syncing))
    }

    /// Ask for a frame. The message loop draws it once every queued message is handled:
    /// a posted "draw" message would be served before mouse input and timers, so while
    /// something kept animating (the refresh ripple) hovering could never open the notch.
    fn request_frame(&mut self) {
        self.frame_pending = true;
    }

    fn frame(&mut self) {
        self.frame_pending = false;
        let now = Instant::now();
        let dt = if self.in_motion {
            (now - self.last_frame).as_secs_f32().min(1.0 / 20.0)
        } else {
            1.0 / 60.0
        };
        self.last_frame = now;
        for s in [
            &mut self.reveal,
            &mut self.peek_reveal,
            &mut self.hover_scale,
            &mut self.height,
            &mut self.width,
            &mut self.wing,
        ] {
            s.step(dt);
        }
        if let Some(sw) = &mut self.switching {
            sw.t.step(dt);
            if sw.t.settled() {
                self.switching = None;
            }
        }
        for (k, [a, b]) in &mut self.ring_springs {
            a.step(dt);
            b.step(dt);
            self.rings.insert(k.clone(), [a.value, b.value]);
        }
        self.update_bars();
        if self.mode == Mode::Closed && self.reveal.value == 0.0 {
            // Back to the first page only once the close has finished, so nothing on
            // screen changes while it shrinks.
            self.page = Page::Home;
            self.scroll = 0.0;
        }
        if self.mode == Mode::Closed && self.peek_reveal.value == 0.0 {
            self.peek = None;
        }
        let t0 = Instant::now();
        let partial = self.partial_rect();
        self.render(partial);
        self.render_peers();
        let ms = t0.elapsed().as_secs_f32() * 1000.0;
        self.update_region();
        let st = &mut self.frame_stats;
        *st = (st.0 + 1, st.1 + ms, st.2.max(ms));
        let any_visible = !self.hidden || self.peers.iter().any(|p| !p.hidden);
        self.in_motion = self.animating() && any_visible;
        let vis = self.bars_visible();
        self.audio
            .set_active(vis && self.prefs.live_visualizer && self.prefs.now_playing);
        if self.in_motion {
            self.settled_frames = 0;
            // Pace to the compositor: a composition swap chain does not block on vsync.
            unsafe {
                let _ = DwmFlush();
            }
            self.request_frame();
        } else {
            self.settled_frames = self.settled_frames.saturating_add(1);
            let (n, total, worst) = std::mem::take(&mut self.frame_stats);
            if n > 1 && !vis {
                trace(
                    &self.core,
                    &format!(
                        "frames {n}: avg {:.1} ms, worst {worst:.1} ms",
                        total / n as f32
                    ),
                );
            }
        }
        // The bars (and the scrubber's clock) move at 30 frames a second while nothing
        // else does; while the shape moves, its own frames carry them.
        unsafe {
            if vis && !self.in_motion {
                SetTimer(Some(self.tray_hwnd), T_VIS, 33, None);
            } else {
                let _ = KillTimer(Some(self.tray_hwnd), T_VIS);
            }
        }
    }

    /// The visualizer's bars for this frame: the sound's own levels when the capture has
    /// them, otherwise four bars bouncing on unequal periods (macOS's visualizer).
    fn update_bars(&mut self) {
        let playing = self.playing.as_ref().is_some_and(|n| n.playing);
        self.bars = if !playing {
            [0.0; BARS]
        } else if let Some(l) = self
            .prefs
            .live_visualizer
            .then(|| self.audio.levels())
            .flatten()
        {
            l
        } else {
            let t = self.start.elapsed().as_secs_f32();
            let periods = [0.95f32, 1.46, 0.82, 1.24];
            let mut out = [0.0; BARS];
            for (o, p) in out.iter_mut().zip(periods) {
                *o = 0.5 - 0.5 * (std::f32::consts::TAU * t / p).cos();
            }
            out
        };
    }

    /// The part of the window a frame has to redraw, in physical pixels, when only the
    /// closed notch changes (the bars). `None` redraws everything.
    fn partial_rect(&self) -> Option<(i32, i32, i32, i32)> {
        if self.mode != Mode::Closed || self.peek.is_some() || self.moving() {
            return None;
        }
        // Both swap chain buffers must already hold this same closed notch.
        if self.settled_frames < 3 {
            return None;
        }
        let g = self.geo();
        let s = self.scale();
        Some((
            ((g.x() - g.ear() - 2.0) * s).floor() as i32,
            0,
            ((g.x() + g.w + g.ear() + 2.0) * s).ceil() as i32,
            ((g.h + 2.0) * s).ceil() as i32,
        ))
    }

    fn render(&mut self, partial: Option<(i32, i32, i32, i32)>) {
        if self.hidden {
            return;
        }
        let g = self.geo();
        let tone = self.tone();
        let mut text = std::mem::take(&mut self.text);
        if self.shadow.is_none() {
            self.shadow =
                ShadowSprite::new(&self.surface.dc, &self.f, &mut text, OPEN_R, 26.0).ok();
        }
        // While the shape moves, the open page is a still image: draw it once and blit it,
        // so an animation frame costs the same however much the page shows.
        let moving = self.moving();
        if !(moving && g.open_a > 0.01) {
            self.content_cache = None;
        }
        let mut cache = self.content_cache.take();
        let result: Result<Vec<Hit>> = (|| {
            let v = self.view();
            let dc = self.surface.dc.clone();
            if moving && g.open_a > 0.01 {
                let key = (
                    self.page,
                    g.page_w.round() as i32,
                    g.open_h.round() as i32,
                    self.scroll.round() as i32,
                );
                if cache.as_ref().map(|c| c.1) != Some(key) {
                    let still = self.still();
                    let bmp = self.surface.render_to_bitmap((g.page_w, g.open_h), |dc| {
                        let mut c = Canvas::new(dc, &self.f, &mut text, false)?;
                        paint::expanded(&mut c, &still, &mut Vec::new(), g.page_w, g.open_h);
                        Ok(())
                    })?;
                    cache = Some((bmp, key));
                }
            }
            let cached: Option<ID2D1Bitmap> = match &cache {
                Some((b, _)) => Some(b.cast()?),
                None => None,
            };
            let out: Option<(ID2D1Bitmap, f32, f32, f32, f32)> = match &self.switching {
                Some(sw) => Some((
                    sw.bmp.cast()?,
                    sw.w,
                    sw.h,
                    sw.t.value.clamp(0.0, 1.0),
                    sw.dir,
                )),
                None => None,
            };
            let mut c = Canvas::new(&dc, &self.f, &mut text, false)?;
            unsafe { dc.BeginDraw() };
            let s = self.scale();
            let clip = partial.map(|(l, t, r, b)| {
                Rect::new(
                    l as f32 / s,
                    t as f32 / s,
                    (r - l) as f32 / s,
                    (b - t) as f32 / s,
                )
            });
            if let Some(r) = clip {
                c.clip(r);
            }
            c.clear(Color(0.0, 0.0, 0.0, 0.0));
            let hits = compose(
                &mut c,
                &g,
                &v,
                self.peek.as_ref(),
                tone,
                Layers {
                    shadow: self.shadow.as_ref(),
                    cached: cached.as_ref(),
                    outgoing: out.as_ref().map(|(bmp, w, h, t, dir)| Outgoing {
                        bmp,
                        w: *w,
                        h: *h,
                        t: *t,
                        dir: *dir,
                    }),
                },
            );
            if clip.is_some() {
                c.unclip();
            }
            unsafe { dc.EndDraw(None, None)? };
            Ok(hits)
        })();
        self.content_cache = cache;
        let presented = result.and_then(|h| {
            match partial {
                Some(r) => self.surface.present_dirty(r),
                None => self.surface.present(),
            }
            .map(|_| h)
        });
        match presented {
            Ok(hits) => self.hits = hits,
            Err(e) => {
                self.core.log(&format!("render: {e}"));
                self.recover();
            }
        }
        self.text = text;
    }

    fn render_peers(&mut self) {
        if self.peers.is_empty() {
            return;
        }
        let tone = self.tone();
        let closed = self.closed_size();
        let wing = self.wing.value;
        let peek_reveal = self.peek_reveal.value;
        let minimal = self.prefs.minimal;
        let glass = self.prefs.glass;
        let mut peers = std::mem::take(&mut self.peers);
        let mut text = std::mem::take(&mut self.text);
        {
            let v = self.still();
            for peer in &mut peers {
                if peer.hidden {
                    continue;
                }
                let g = geo_for(
                    closed,
                    wing,
                    1.0,
                    0.0,
                    peek_reveal,
                    (closed.0, closed.1),
                    (MAX_W, 180.0),
                    peer.win_dip.0,
                    (minimal, glass),
                );
                let dc = peer.surface.dc.clone();
                let drawn = (|| -> Result<()> {
                    let mut c = Canvas::new(&dc, &self.f, &mut text, false)?;
                    unsafe { dc.BeginDraw() };
                    c.clear(Color(0.0, 0.0, 0.0, 0.0));
                    compose(&mut c, &g, &v, self.peek.as_ref(), tone, Layers::default());
                    unsafe { dc.EndDraw(None, None)? };
                    Ok(())
                })();
                if drawn.is_ok() && peer.surface.present().is_ok() {
                    update_window_region(peer.hwnd, &mut peer.region, &g, peer.mon.scale(), false);
                }
            }
        }
        self.text = text;
        self.peers = peers;
    }

    /// Rebuild GPU resources after a driver reset or device removal.
    fn recover(&mut self) {
        let rebuilt = Device::new(&self.f).and_then(|dev| {
            let px = self.surface.px;
            let s = Surface::new(&dev, self.hwnd, px, self.mon.dpi as f32)?;
            Ok((dev, s))
        });
        match rebuilt {
            Ok((dev, s)) => {
                self.dev = dev;
                self.surface = s;
                self.shadow = None;
                self.content_cache = None;
                self.switching = None;
                self.logos = crate::logos::bitmaps(&self.surface.dc, &self.logo_src);
                self.art = None;
                self.app_icon = None;
                self.sync_media_bitmaps();
                for peer in &mut self.peers {
                    if let Ok(ps) =
                        Surface::new(&self.dev, peer.hwnd, peer.surface.px, peer.mon.dpi as f32)
                    {
                        peer.surface = ps;
                        peer.region = None;
                    }
                }
            }
            Err(e) => self.core.log(&format!("recreate device: {e}")),
        }
    }

    /// Clicks and hover land only on the notch itself (plus its shadow while open), so
    /// the rest of the top edge stays usable.
    fn update_region(&mut self) {
        let g = self.hit_geo();
        let s = self.scale();
        update_window_region(self.hwnd, &mut self.region, &g, s, true);
    }

    fn shape_rect(&self) -> Rect {
        let g = self.hit_geo();
        Rect::new(g.x() - g.ear(), 0.0, g.w + 2.0 * g.ear(), g.h)
    }

    /// The real cursor position in window DIPs. Capture changes send `WM_MOUSELEAVE` while
    /// the pointer has not moved, so hover decisions never trust the last mouse message.
    fn cursor(&self) -> Option<(f32, f32)> {
        let mut pt = POINT::default();
        unsafe {
            GetCursorPos(&mut pt).ok()?;
            let _ = ScreenToClient(self.hwnd, &mut pt);
        }
        let s = self.scale();
        Some((pt.x as f32 / s, pt.y as f32 / s))
    }

    fn mouse_inside(&self) -> bool {
        self.cursor()
            .is_some_and(|(x, y)| self.shape_rect().contains(x, y))
    }

    fn set_raw_mouse(&mut self, on: bool) {
        if self.raw_mouse == on {
            return;
        }
        let dev = RAWINPUTDEVICE {
            usUsagePage: 0x01,
            usUsage: 0x02,
            dwFlags: if on { RIDEV_INPUTSINK } else { RIDEV_REMOVE },
            hwndTarget: if on { self.tray_hwnd } else { HWND::default() },
        };
        if unsafe { RegisterRawInputDevices(&[dev], std::mem::size_of::<RAWINPUTDEVICE>() as u32) }
            .is_ok()
            || !on
        {
            self.raw_mouse = on;
        }
    }

    fn track_mouse(&mut self) {
        let mut t = TRACKMOUSEEVENT {
            cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
            dwFlags: TME_LEAVE,
            hwndTrack: self.hwnd,
            dwHoverTime: 0,
        };
        unsafe {
            let _ = TrackMouseEvent(&mut t);
        }
        self.tracking = true;
    }

    fn hover_notch(&mut self) {
        trace(&self.core, "edge push -> hover");
        self.mode = Mode::Hover;
        self.notch_pressed = false;
        self.set_raw_mouse(false);
        unsafe {
            let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
        }
        self.retarget(false);
    }

    fn try_edge_push(&mut self, pos: (f32, f32), delta: (f32, f32)) {
        if self.mode == Mode::Closed && self.edge_push.update(pos, delta, self.shape_rect()) {
            self.hover_notch();
        }
    }

    fn open(&mut self, pinned: bool) {
        trace(
            &self.core,
            &format!("open pinned={pinned} from {:?}", self.mode),
        );
        let keep_pin = matches!(self.mode, Mode::Open { pinned: true });
        self.mode = Mode::Open {
            pinned: pinned || keep_pin,
        };
        self.notch_pressed = false;
        self.edge_push.reset();
        self.set_raw_mouse(false);
        unsafe {
            let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
            let _ = KillTimer(Some(self.tray_hwnd), T_PEEK);
        }
        if pinned && !keep_pin {
            // Activate after this handler returns, so `WM_ACTIVATE` is not re-entrant.
            unsafe {
                let _ = PostMessageW(
                    Some(self.tray_hwnd),
                    WM_ACTIVATE_LATER,
                    WPARAM(0),
                    LPARAM(0),
                );
            }
            if self.hook.is_none() {
                let hinst: Option<HINSTANCE> =
                    unsafe { GetModuleHandleW(None).ok().map(Into::into) };
                self.hook =
                    unsafe { SetWindowsHookExW(WH_MOUSE_LL, Some(mouse_hook), hinst, 0).ok() };
            }
        }
        self.ensure_usage();
        self.retarget(false);
    }

    fn close(&mut self) {
        if self.mode == Mode::Closed {
            return;
        }
        trace(&self.core, &format!("close from {:?}", self.mode));
        if let Some(h) = self.hook.take() {
            unsafe {
                let _ = UnhookWindowsHookEx(h);
            }
        }
        if matches!(self.mode, Mode::Open { pinned: true }) {
            self.set_activatable(false);
        }
        self.mode = Mode::Closed;
        self.closed_at = Instant::now();
        self.pressed = None;
        self.notch_pressed = false;
        self.edge_push.reset();
        self.set_raw_mouse(false);
        unsafe {
            let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
            let _ = KillTimer(Some(self.tray_hwnd), T_PEEK);
        }
        self.retarget(false);
        // A queued alert shows once the notch is closed.
        unsafe {
            let _ = PostMessageW(Some(self.tray_hwnd), WM_PEEK, WPARAM(0), LPARAM(0));
        }
    }

    /// Pinned, the notch takes keyboard focus (arrows, Esc, R); otherwise clicks never
    /// steal focus from the app you are working in.
    fn set_activatable(&self, on: bool) {
        unsafe {
            let ex = GetWindowLongPtrW(self.hwnd, GWL_EXSTYLE);
            let na = WS_EX_NOACTIVATE.0 as isize;
            SetWindowLongPtrW(self.hwnd, GWL_EXSTYLE, if on { ex & !na } else { ex | na });
        }
    }

    fn set_page(&mut self, p: Page) {
        if self.page == p {
            return;
        }
        if matches!(self.mode, Mode::Open { .. }) && self.reveal.value > 0.5 {
            // Keep a picture of the page being left, to slide it out as the new one
            // slides in from the side the pages went.
            let mut text = std::mem::take(&mut self.text);
            let still = self.still();
            let (w, h) = (self.open_w, self.open_h);
            let shot = self.surface.render_to_bitmap((w, h), |dc| {
                let mut c = Canvas::new(dc, &self.f, &mut text, false)?;
                paint::expanded(&mut c, &still, &mut Vec::new(), w, h);
                Ok(())
            });
            self.text = text;
            if let Ok(bmp) = shot {
                let index = |q: Page| self.pages.iter().position(|x| *x == q).unwrap_or(0);
                let dir = if index(p) >= index(self.page) {
                    1.0
                } else {
                    -1.0
                };
                let mut t = Spring::unit(0.0);
                t.set(1.0, Feel::TAB);
                if self.reduced_motion {
                    t.jump(1.0);
                }
                self.switching = Some(Switch { bmp, w, h, dir, t });
            }
        }
        self.page = p;
        self.scroll = 0.0;
        if p == Page::Music && self.queue_open {
            self.media.send(Cmd::RefreshQueue);
        }
        self.ensure_usage();
        self.retarget(false);
    }

    fn step_page(&mut self, d: i32) {
        let i = self.pages.iter().position(|x| *x == self.page).unwrap_or(0) as i32;
        let i = (i + d).clamp(0, self.pages.len() as i32 - 1);
        self.set_page(self.pages[i as usize]);
    }

    /// The usage report is a database query; run it off the UI thread so switching to Report
    /// never blocks a frame.
    fn ensure_usage(&mut self) {
        if self.page != Page::Report {
            return;
        }
        let mode = MODES
            .iter()
            .position(|m| *m == self.state.settings.cost_mode)
            .unwrap_or(0);
        let key = (self.range, self.group, mode, self.state.last_scan);
        if self.usage_key == Some(key) {
            return;
        }
        self.usage_key = Some(key);
        let core = self.core.clone();
        let range = RANGES[self.range];
        let group = GROUPS[self.group];
        let cost_mode = MODES[mode];
        let raw = self.tray_hwnd.0 as isize;
        self.rt.spawn_blocking(move || {
            let rep = core.usage_report(range, group, cost_mode);
            *PENDING_REPORT.lock().unwrap_or_else(|e| e.into_inner()) = Some((key, rep));
            unsafe {
                let _ = PostMessageW(Some(HWND(raw as *mut _)), WM_REPORT, WPARAM(0), LPARAM(0));
            }
        });
    }

    fn on_state(&mut self) {
        let s = self.rx.borrow_and_update().clone();
        let changed = s.accounts != self.state.accounts
            || s.lowest != self.state.lowest
            || s.refreshing != self.state.refreshing
            || s.found != self.state.found
            || s.settings != self.state.settings;
        let tray_changed = s.lowest != self.state.lowest || s.refreshing != self.state.refreshing;
        self.state = s;
        self.sync_rings();
        if tray_changed {
            self.tray.update(&self.f, &self.state, self.mon.dpi);
        }
        self.ensure_usage();
        if changed && matches!(self.mode, Mode::Open { .. }) {
            self.retarget(false);
        } else {
            self.request_frame();
        }
    }

    /// Point each account's rings at its current values; a new account starts there.
    fn sync_rings(&mut self) {
        let targets = paint::ring_targets(&self.state.accounts);
        let keep: std::collections::HashSet<&String> = targets.iter().map(|t| &t.0).collect();
        self.ring_springs.retain(|k, _| keep.contains(k));
        self.rings.retain(|k, _| keep.contains(k));
        let mut moved = false;
        for (k, [inner, outer]) in &targets {
            match self.ring_springs.get_mut(k) {
                Some([a, b]) if !self.reduced_motion => {
                    moved |= a.target != *inner || b.target != *outer;
                    a.set(*inner, Feel::VALUE);
                    b.set(*outer, Feel::VALUE);
                }
                _ => {
                    let (mut a, mut b) = (Spring::dips(*inner), Spring::dips(*outer));
                    a.jump(*inner);
                    b.jump(*outer);
                    self.ring_springs.insert(k.clone(), [a, b]);
                    self.rings.insert(k.clone(), [*inner, *outer]);
                }
            }
        }
        if moved {
            self.request_frame();
        }
    }

    /// What is playing has changed: new bitmaps, the wings, and the Home/Music page's size.
    fn on_media(&mut self) {
        let was_live = self.media_live();
        let had = self.playing.is_some();
        let prev_queue = self.playing.as_ref().map(|n| n.queue.len()).unwrap_or(0);
        let prev_ytm = self.playing.as_ref().is_some_and(|n| n.is_youtube_music);
        self.playing = self.media.now();
        if self.playing.as_ref().is_some_and(|n| n.playing) {
            self.played_at = Some(Instant::now());
        } else if self.played_at.is_some() {
            unsafe {
                SetTimer(
                    Some(self.tray_hwnd),
                    T_MEDIA_IDLE,
                    PAUSED_LINGER + 100,
                    None,
                );
            }
        }
        self.sync_media_bitmaps();
        let open = matches!(self.mode, Mode::Open { .. });
        let now_queue = self.playing.as_ref().map(|n| n.queue.len()).unwrap_or(0);
        let now_ytm = self.playing.as_ref().is_some_and(|n| n.is_youtube_music);
        let page_resize = open
            && ((self.page == Page::Home && had != self.playing.is_some())
                || (self.page == Page::Music
                    && (had != self.playing.is_some()
                        || (self.queue_open && (prev_queue != now_queue || prev_ytm != now_ytm)))));
        if page_resize || was_live != self.media_live() {
            self.retarget(false);
        } else {
            self.request_frame();
        }
    }

    fn sync_media_bitmaps(&mut self) {
        fn sync(surface: &Surface, slot: &mut Option<(u64, ID2D1Bitmap)>, px: Option<&Pixels>) {
            match px {
                None => *slot = None,
                Some(p) if slot.as_ref().map(|s| s.0) != Some(p.key) => {
                    *slot = surface.bitmap(p.size, &p.data).ok().map(|b| (p.key, b));
                }
                Some(_) => {}
            }
        }
        let np = self.playing.as_ref();
        sync(
            &self.surface,
            &mut self.art,
            np.and_then(|n| n.art.as_ref()),
        );
        sync(
            &self.surface,
            &mut self.app_icon,
            np.and_then(|n| n.icon.as_ref()),
        );
    }

    fn show_peek(&mut self) {
        if self.mode != Mode::Closed {
            return;
        }
        let Some((title, body)) = PEEKS.lock().unwrap_or_else(|e| e.into_inner()).pop_front()
        else {
            return;
        };
        if self.hidden {
            // Full screen: the notch is away, so use a normal Windows notification.
            usagetray_core::platform::notify(&title, &body);
            return;
        }
        self.peek = Some(Peek::from_notification(&title, &body));
        self.mode = Mode::Peek;
        self.retarget(false);
        unsafe {
            SetTimer(Some(self.tray_hwnd), T_PEEK, 6000, None);
        }
    }

    fn perform(&mut self, a: Action) {
        let mut s = self.core.settings();
        match a {
            Action::Hover => {}
            Action::Page(p) => self.set_page(p),
            Action::Refresh => {
                self.state.refreshing = true;
                let core = self.core.clone();
                self.rt.spawn(async move {
                    core.refresh().await;
                    core.scan_usage().await;
                });
                self.request_frame();
            }
            Action::Range(i) => {
                self.range = i;
                self.ensure_usage();
                self.retarget(false);
            }
            Action::Group(i) => {
                self.group = i;
                self.ensure_usage();
                self.retarget(false);
            }
            Action::Mode(i) => {
                s.cost_mode = MODES[i.min(MODES.len() - 1)];
                self.core.set_settings(s);
            }
            Action::Notifications => {
                s.notifications = !s.notifications;
                self.core.set_settings(s);
            }
            Action::RefreshInterval(i) => {
                s.refresh_interval_secs = REFRESH_CHOICES[i.min(REFRESH_CHOICES.len() - 1)];
                self.core.set_settings(s);
            }
            Action::Autostart => {
                if let Err(e) = autostart::set(!self.autostart) {
                    self.core.log(&format!("autostart: {e}"));
                }
                self.autostart = autostart::enabled();
                self.request_frame();
            }
            Action::HideFullscreen => {
                self.prefs.hide_in_fullscreen = !self.prefs.hide_in_fullscreen;
                self.prefs.save(self.core.data_dir());
                self.check_fullscreen();
                self.request_frame();
            }
            Action::Minimal => {
                self.prefs.minimal = !self.prefs.minimal;
                self.prefs.save(self.core.data_dir());
                self.retarget(false);
            }
            Action::Glass => {
                self.prefs.glass = !self.prefs.glass;
                self.prefs.save(self.core.data_dir());
                self.request_frame();
            }
            Action::NowPlaying => {
                self.prefs.now_playing = !self.prefs.now_playing;
                self.prefs.save(self.core.data_dir());
                self.pages = paint::pages(self.prefs.now_playing);
                self.retarget(false);
            }
            Action::LiveVisualizer => {
                self.prefs.live_visualizer = !self.prefs.live_visualizer;
                self.prefs.save(self.core.data_dir());
                self.request_frame();
            }
            Action::PlayPause => {
                self.media.send(Cmd::Toggle);
                // Show it at once; the player confirms a moment later.
                if let Some(np) = &mut self.playing {
                    np.position = np.position_now();
                    np.at = Instant::now();
                    np.playing = !np.playing;
                    if np.playing {
                        self.played_at = Some(Instant::now());
                    }
                }
                self.request_frame();
            }
            Action::Next => self.media.send(Cmd::Next),
            Action::Prev => self.media.send(Cmd::Prev),
            Action::Shuffle => self.media.send(Cmd::Shuffle),
            Action::Repeat => self.media.send(Cmd::Repeat),
            Action::ToggleQueue => {
                self.queue_open = !self.queue_open;
                if self.queue_open {
                    self.media.send(Cmd::RefreshQueue);
                }
                self.retarget(false);
            }
            Action::PlayQueue(index) => self.media.send(Cmd::PlayQueue(index)),
            Action::Seek | Action::Tooltip(_) => {}
            Action::OpenFile { path, .. } => {
                self.core.refresh_rules();
                unsafe {
                    ShellExecuteW(
                        None,
                        w!("open"),
                        &HSTRING::from(path),
                        None,
                        None,
                        SW_SHOWNORMAL,
                    );
                }
            }
            Action::OpenPlayer => {
                if let Some(np) = &self.playing {
                    let target = HSTRING::from(format!(r"shell:AppsFolder\{}", np.app_id));
                    unsafe {
                        ShellExecuteW(None, w!("open"), &target, None, None, SW_SHOWNORMAL);
                    }
                }
            }
            Action::OpenDataDir => unsafe {
                ShellExecuteW(
                    None,
                    w!("open"),
                    &HSTRING::from(self.core.data_dir().as_os_str()),
                    None,
                    None,
                    SW_SHOWNORMAL,
                );
            },
            Action::Quit => unsafe { PostQuitMessage(0) },
        }
    }

    fn hit_at(&self, x: f32, y: f32) -> Option<Action> {
        self.hits
            .iter()
            .rev()
            .find(|h| h.r.contains(x, y))
            .map(|h| h.action.clone())
    }

    /// Full-screen apps (games, video, slides) get the top edge to themselves.
    fn check_fullscreen(&mut self) {
        let mut own = vec![self.hwnd];
        own.extend(self.peers.iter().map(|p| p.hwnd));

        let was_hidden = self.hidden;
        let enabled = self.prefs.hide_in_fullscreen;
        let pinned = matches!(self.mode, Mode::Open { pinned: true });
        let mut show = sync_fullscreen_window(
            self.hwnd,
            &self.mon,
            &own,
            enabled,
            pinned,
            &mut self.clear_checks,
            &mut self.hidden,
            &self.core,
            true,
        );
        if self.hidden && !was_hidden {
            self.notch_pressed = false;
            self.edge_push.reset();
            self.set_raw_mouse(false);
            if matches!(self.mode, Mode::Hover | Mode::Peek) {
                self.close();
            }
        }
        for peer in &mut self.peers {
            show |= sync_fullscreen_window(
                peer.hwnd,
                &peer.mon,
                &own,
                enabled,
                false,
                &mut peer.clear_checks,
                &mut peer.hidden,
                &self.core,
                false,
            );
        }
        if show {
            self.request_frame();
        }
    }

    fn handle(&mut self, hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
        if hwnd != self.hwnd {
            match msg {
                WM_MOUSEMOVE => {
                    if matches!(self.mode, Mode::Closed | Mode::Hover | Mode::Peek) {
                        if self.mode == Mode::Hover {
                            self.close();
                        } else {
                            self.notch_pressed = false;
                            self.edge_push.reset();
                        }
                        self.activate_hwnd(hwnd);
                    } else {
                        return Some(LRESULT(0));
                    }
                }
                WM_LBUTTONDOWN => {
                    if self.mode != Mode::Closed {
                        self.close();
                    }
                    self.activate_hwnd(hwnd);
                }
                WM_MOUSELEAVE => return Some(LRESULT(0)),
                WM_TIMER if hwnd != self.tray_hwnd => return Some(LRESULT(0)),
                _ => {}
            }
        }
        let s = self.scale();
        let dip = |lp: LPARAM| {
            let x = (lp.0 & 0xffff) as i16 as f32 / s;
            let y = ((lp.0 >> 16) & 0xffff) as i16 as f32 / s;
            (x, y)
        };
        match msg {
            WM_STATE => self.on_state(),
            WM_MEDIA => self.on_media(),
            WM_REPORT => {
                if let Some((key, rep)) = PENDING_REPORT
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .take()
                {
                    if self.usage_key == Some(key) {
                        self.usage = Some(rep);
                        if matches!(self.mode, Mode::Open { .. }) && self.page == Page::Report {
                            self.retarget(false);
                        } else {
                            self.request_frame();
                        }
                    }
                }
            }
            WM_PEEK => self.show_peek(),
            WM_SHOW => self.open(true),
            WM_ACTIVATE_LATER => {
                if matches!(self.mode, Mode::Open { pinned: true }) {
                    self.set_activatable(true);
                    unsafe {
                        let _ = SetForegroundWindow(self.hwnd);
                        let _ = SetFocus(Some(self.hwnd));
                    }
                }
            }
            WM_CLICK_OUTSIDE => {
                if matches!(self.mode, Mode::Open { pinned: true }) {
                    self.close();
                }
            }
            WM_INPUT => {
                if self.mode == Mode::Closed && !self.hidden {
                    let mut raw = RAWINPUT::default();
                    let mut size = std::mem::size_of::<RAWINPUT>() as u32;
                    let header_size = std::mem::size_of::<RAWINPUTHEADER>() as u32;
                    let got = unsafe {
                        GetRawInputData(
                            HRAWINPUT(lp.0 as *mut _),
                            RID_INPUT,
                            Some(&mut raw as *mut RAWINPUT as *mut _),
                            &mut size,
                            header_size,
                        )
                    };
                    if got != u32::MAX && got >= header_size && raw.header.dwType == RIM_TYPEMOUSE.0
                    {
                        let mouse = unsafe { raw.data.mouse };
                        if (mouse.usFlags.0 & MOUSE_MOVE_ABSOLUTE.0) == 0
                            && (mouse.lLastX != 0 || mouse.lLastY != 0)
                        {
                            if let Some((x, y)) = self.cursor() {
                                if y <= 1.0 {
                                    let delta = (mouse.lLastX as f32 / s, mouse.lLastY as f32 / s);
                                    self.try_edge_push((x, y), delta);
                                }
                            }
                        }
                    }
                }
                return None;
            }
            WM_MOUSEMOVE => {
                let prev = self.mouse;
                let pos = dip(lp);
                self.mouse = Some(pos);
                if let Some((_, r)) = self.scrub {
                    let x = self.mouse.map(|m| m.0).unwrap_or(r.x);
                    self.scrub = Some((((x - r.x) / r.w).clamp(0.0, 1.0), r));
                    self.request_frame();
                }
                if !self.tracking {
                    self.track_mouse();
                }
                let inside = self.mouse_inside();
                match self.mode {
                    Mode::Closed => {
                        if let Some((px, py)) = prev {
                            let delta = (pos.0 - px, pos.1 - py);
                            if (delta.0 != 0.0 || delta.1 != 0.0)
                                && (pos.1 > 1.0 || py > 1.0 || pos.1 < py || !self.raw_mouse)
                            {
                                self.try_edge_push(pos, delta);
                            }
                        }
                        if !inside {
                            self.edge_push.reset();
                        }
                        self.set_raw_mouse(inside && self.mode == Mode::Closed);
                    }
                    Mode::Hover => unsafe {
                        if inside || self.notch_pressed {
                            let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
                        } else {
                            SetTimer(Some(self.tray_hwnd), T_CLOSE, CLOSE_GRACE_MS, None);
                        }
                    },
                    Mode::Peek => unsafe {
                        if inside {
                            let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
                            let _ = KillTimer(Some(self.tray_hwnd), T_PEEK);
                        } else if !self.notch_pressed {
                            SetTimer(Some(self.tray_hwnd), T_CLOSE, CLOSE_GRACE_MS, None);
                        }
                    },
                    Mode::Open { .. } => unsafe {
                        if inside || self.pressed.is_some() || self.scrub.is_some() {
                            let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
                        } else {
                            SetTimer(Some(self.tray_hwnd), T_CLOSE, CLOSE_GRACE_MS, None);
                        }
                    },
                }
                if matches!(self.mode, Mode::Open { .. }) {
                    let (x, y) = self.mouse.unwrap_or_default();
                    let hover = self.hits.iter().rposition(|h| h.r.contains(x, y));
                    if hover != self.hover {
                        self.hover = hover;
                        self.request_frame();
                    }
                }
            }
            WM_MOUSELEAVE => {
                trace(&self.core, &format!("leave inside={}", self.mouse_inside()));
                self.tracking = false;
                if self.mouse_inside() {
                    self.track_mouse();
                    return Some(LRESULT(0));
                }
                self.mouse = None;
                self.edge_push.reset();
                self.set_raw_mouse(false);
                if matches!(self.mode, Mode::Hover | Mode::Peek | Mode::Open { .. })
                    && !self.notch_pressed
                    && self.pressed.is_none()
                    && self.scrub.is_none()
                {
                    unsafe {
                        SetTimer(Some(self.tray_hwnd), T_CLOSE, CLOSE_GRACE_MS, None);
                    }
                }
                self.request_frame();
            }
            WM_TIMER => match wp.0 {
                T_CLOSE => unsafe {
                    let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
                    if self.mode != Mode::Closed
                        && !self.mouse_inside()
                        && !self.notch_pressed
                        && self.pressed.is_none()
                        && self.scrub.is_none()
                    {
                        self.close();
                    }
                },
                T_PEEK => {
                    unsafe {
                        let _ = KillTimer(Some(self.tray_hwnd), T_PEEK);
                    }
                    if self.mode == Mode::Peek {
                        self.mode = Mode::Open { pinned: false };
                        self.close();
                    }
                }
                T_FULLSCREEN => self.check_fullscreen(),
                T_VIS => self.request_frame(),
                T_MEDIA_IDLE => {
                    unsafe {
                        let _ = KillTimer(Some(self.tray_hwnd), T_MEDIA_IDLE);
                    }
                    self.retarget(false);
                }
                _ => {}
            },
            WM_LBUTTONDOWN => {
                let (x, y) = dip(lp);
                trace(&self.core, &format!("down {x},{y} mode={:?}", self.mode));
                self.mouse = Some((x, y));
                match self.mode {
                    Mode::Closed => {}
                    Mode::Hover => {
                        if self.shape_rect().contains(x, y) {
                            unsafe {
                                SetCapture(self.hwnd);
                                let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
                            }
                            self.notch_pressed = true;
                            self.retarget(false);
                        } else {
                            self.close();
                        }
                    }
                    Mode::Peek => {
                        if self.shape_rect().contains(x, y) {
                            unsafe {
                                SetCapture(self.hwnd);
                                let _ = KillTimer(Some(self.tray_hwnd), T_CLOSE);
                            }
                            self.notch_pressed = true;
                        } else {
                            self.close();
                        }
                    }
                    Mode::Open { .. } if !self.shape_rect().contains(x, y) => self.close(),
                    Mode::Open { pinned } => {
                        unsafe {
                            SetCapture(self.hwnd);
                        }
                        // Interacting with the notch keeps it open until you click away.
                        if !pinned {
                            self.open(true);
                        }
                        self.pressed = self.hit_at(x, y);
                        if self.pressed == Some(Action::Seek) {
                            // The scrubber follows the pointer until it is let go.
                            if let Some(h) = self
                                .hits
                                .iter()
                                .rev()
                                .find(|h| h.action == Action::Seek && h.r.contains(x, y))
                            {
                                let r = h.r;
                                self.scrub = Some((((x - r.x) / r.w).clamp(0.0, 1.0), r));
                            }
                        }
                        self.request_frame();
                    }
                }
            }
            WM_LBUTTONUP => {
                if unsafe { GetCapture() } == self.hwnd {
                    unsafe {
                        let _ = ReleaseCapture();
                    }
                }
                let (x, y) = dip(lp);
                if self.notch_pressed {
                    self.notch_pressed = false;
                    if matches!(self.mode, Mode::Hover | Mode::Peek)
                        && self.shape_rect().contains(x, y)
                    {
                        self.open(true);
                    } else {
                        self.retarget(false);
                        if !self.mouse_inside() {
                            unsafe {
                                SetTimer(Some(self.tray_hwnd), T_CLOSE, CLOSE_GRACE_MS, None);
                            }
                        }
                    }
                    return Some(LRESULT(0));
                }
                if let Some((frac, _)) = self.scrub.take() {
                    self.pressed = None;
                    if let Some(np) = &mut self.playing {
                        let secs = frac as f64 * np.duration;
                        self.media.send(Cmd::Seek(secs));
                        np.position = secs;
                        np.at = Instant::now();
                    }
                }
                if let Some(a) = self.pressed.take() {
                    if self.hit_at(x, y).as_ref() == Some(&a) {
                        self.perform(a);
                    }
                }
                self.request_frame();
            }
            WM_CAPTURECHANGED => {
                if hwnd == self.hwnd && lp.0 as isize != self.hwnd.0 as isize {
                    let was = self.notch_pressed || self.pressed.is_some() || self.scrub.is_some();
                    self.notch_pressed = false;
                    self.pressed = None;
                    self.scrub = None;
                    if was {
                        self.retarget(false);
                    }
                }
            }
            WM_MOUSEWHEEL | WM_MOUSEHWHEEL => {
                if matches!(self.mode, Mode::Open { .. }) {
                    let delta = ((wp.0 >> 16) & 0xffff) as i16 as f32 / 120.0;
                    let shift = unsafe { GetKeyState(VK_SHIFT.0 as i32) } < 0;
                    if msg == WM_MOUSEHWHEEL || shift {
                        let d = if msg == WM_MOUSEHWHEEL { delta } else { -delta };
                        self.step_page(if d > 0.0 { 1 } else { -1 });
                    } else {
                        let area = self.open_h - paint::HEADER_H - paint::FOOTER_H;
                        let max = (self.content_h - area).max(0.0);
                        self.scroll = (self.scroll - delta * 56.0).clamp(0.0, max);
                        self.request_frame();
                    }
                }
            }
            WM_KEYDOWN => {
                let vk = VIRTUAL_KEY(wp.0 as u16);
                match vk {
                    VK_ESCAPE => self.close(),
                    VK_LEFT => self.step_page(-1),
                    VK_RIGHT | VK_TAB => self.step_page(1),
                    VK_R => self.perform(Action::Refresh),
                    VK_SPACE if self.playing.is_some() && self.prefs.now_playing => {
                        self.perform(Action::PlayPause)
                    }
                    VK_1 | VK_2 | VK_3 | VK_4 | VK_5 => {
                        if let Some(p) = self.pages.get((vk.0 - VK_1.0) as usize) {
                            self.set_page(*p);
                        }
                    }
                    _ => {}
                }
            }
            WM_ACTIVATE => {
                trace(&self.core, &format!("activate {}", wp.0 & 0xffff));
                if (wp.0 & 0xffff) as u32 == WA_INACTIVE
                    && matches!(self.mode, Mode::Open { pinned: true })
                {
                    self.close();
                }
            }
            WM_MOUSEACTIVATE => {
                let pinned = matches!(self.mode, Mode::Open { pinned: true });
                return Some(LRESULT(
                    if pinned { MA_ACTIVATE } else { MA_NOACTIVATE } as isize
                ));
            }
            tray::WM_TRAY => {
                let ev = (lp.0 & 0xffff) as u32;
                match ev {
                    WM_LBUTTONUP | NIN_SELECT | NIN_KEYSELECT => {
                        // The click that reached the tray icon may already have closed the
                        // notch through the outside-click hook; then it stays closed.
                        let just_closed = self.closed_at.elapsed().as_millis() < 400;
                        if matches!(self.mode, Mode::Open { pinned: true }) {
                            self.close();
                        } else if !just_closed {
                            self.open(true);
                        }
                    }
                    WM_CONTEXTMENU | WM_RBUTTONUP => {
                        let cmd = self.tray.menu(
                            self.autostart,
                            self.prefs.hide_in_fullscreen,
                            self.prefs.minimal,
                        );
                        match cmd {
                            tray::CMD_OPEN => self.open(true),
                            tray::CMD_REFRESH => self.perform(Action::Refresh),
                            tray::CMD_SETTINGS => {
                                self.page = Page::Settings;
                                self.open(true);
                            }
                            tray::CMD_AUTOSTART => self.perform(Action::Autostart),
                            tray::CMD_FULLSCREEN => self.perform(Action::HideFullscreen),
                            tray::CMD_MINIMAL => self.perform(Action::Minimal),
                            tray::CMD_QUIT => self.perform(Action::Quit),
                            _ => {}
                        }
                    }
                    _ => {}
                }
            }
            WM_DPICHANGED => self.place(),
            WM_DISPLAYCHANGE if hwnd == self.tray_hwnd => self.place(),
            WM_SETTINGCHANGE if hwnd == self.tray_hwnd => {
                self.reduced_motion = !client_animations();
                self.tray.add(&self.f, &self.state, self.mon.dpi);
                self.place();
            }
            m if m == self.taskbar_created && m != 0 && hwnd == self.tray_hwnd => {
                self.tray.add(&self.f, &self.state, self.mon.dpi);
            }
            _ => return None,
        }
        Some(LRESULT(0))
    }
}

fn update_window_region(
    hwnd: HWND,
    region: &mut Option<(i32, i32, i32, i32)>,
    g: &Geo,
    s: f32,
    save_shape: bool,
) {
    let m = MARGIN * g.lift;
    let x0 = ((g.x() - g.ear() - m) * s).floor() as i32;
    let x1 = ((g.x() + g.w + g.ear() + m) * s).ceil() as i32;
    let y1 = ((g.h + m) * s).ceil() as i32;
    let rr = ((g.r * 2.0 + m) * s) as i32;
    let key = (x0, x1, y1, rr);
    if *region == Some(key) {
        return;
    }
    *region = Some(key);
    if save_shape {
        let mut origin = POINT::default();
        unsafe {
            let _ = ClientToScreen(hwnd, &mut origin);
        }
        *SHAPE_PX.lock().unwrap_or_else(|e| e.into_inner()) = (
            origin.x + x0,
            origin.y,
            origin.x + x1,
            origin.y + ((g.h * s).ceil() as i32).max(1),
        );
    }
    unsafe {
        let rgn = CreateRoundRectRgn(x0, -rr, x1 + 1, y1 + 1, rr, rr);
        SetWindowRgn(hwnd, Some(rgn), false);
    }
}

fn create_notch_hwnd() -> Result<HWND> {
    unsafe {
        let hinst: HINSTANCE = GetModuleHandleW(None)?.into();
        let hwnd = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_NOREDIRECTIONBITMAP,
            CLASS,
            w!("UsageTray"),
            WS_POPUP,
            0,
            0,
            1,
            1,
            None,
            None,
            Some(hinst),
            None,
        )?;
        let off = BOOL(1);
        let _ = DwmSetWindowAttribute(
            hwnd,
            DWMWA_TRANSITIONS_FORCEDISABLED,
            &off as *const BOOL as *const _,
            std::mem::size_of::<BOOL>() as u32,
        );
        Ok(hwnd)
    }
}

#[allow(non_snake_case)]
fn SetWindowPos_topmost(hwnd: HWND) -> Result<()> {
    unsafe {
        SetWindowPos(
            hwnd,
            Some(HWND_TOPMOST),
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
        )
    }
}

fn client_animations() -> bool {
    let mut on = BOOL(1);
    unsafe {
        let _ = SystemParametersInfoW(
            SPI_GETCLIENTAREAANIMATION,
            0,
            Some(&mut on as *mut BOOL as *mut _),
            SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
        );
    }
    on.as_bool()
}

#[allow(clippy::too_many_arguments)]
fn sync_fullscreen_window(
    hwnd: HWND,
    mon: &Monitor,
    own: &[HWND],
    enabled: bool,
    pinned: bool,
    clear_checks: &mut u32,
    hidden: &mut bool,
    core: &Core,
    log_trace: bool,
) -> bool {
    let why = enabled.then(|| fullscreen_in_front(own, mon)).flatten();
    *clear_checks = if why.is_some() { 0 } else { *clear_checks + 1 };
    let hide = !pinned && (why.is_some() || (*hidden && *clear_checks < 2));
    if hide == *hidden {
        return false;
    }
    *hidden = hide;
    if log_trace {
        trace(core, &format!("hidden={hide} {}", why.unwrap_or("")));
    }
    unsafe {
        let _ = ShowWindow(hwnd, if hide { SW_HIDE } else { SW_SHOWNOACTIVATE });
    }
    if !hide {
        let _ = SetWindowPos_topmost(hwnd);
        return true;
    }
    false
}

/// Why the notch should step aside right now, if it should.
fn fullscreen_in_front(own: &[HWND], mon: &Monitor) -> Option<&'static str> {
    unsafe {
        if let Ok(st) = SHQueryUserNotificationState() {
            if st == QUNS_BUSY || st == QUNS_RUNNING_D3D_FULL_SCREEN || st == QUNS_PRESENTATION_MODE
            {
                return Some("full-screen app");
            }
        }
        let fg = GetForegroundWindow();
        if fg.0.is_null() || own.contains(&fg) {
            return None;
        }
        // A game in a window that locks the pointer (browser pointer lock, ClipCursor) keeps
        // the cursor away from the top edge: the notch cannot be reached, so it steps aside
        // as it does for full screen.
        let mut clip = RECT::default();
        if GetClipCursor(&mut clip).is_ok() {
            let top = POINT {
                x: (mon.rect.left + mon.rect.right) / 2,
                y: mon.rect.top,
            };
            let reachable = top.x >= clip.left
                && top.x < clip.right
                && top.y >= clip.top
                && top.y < clip.bottom;
            if !reachable {
                return Some("cursor confined");
            }
        }
        let mut class = [0u16; 64];
        let n = GetClassNameW(fg, &mut class) as usize;
        let class = String::from_utf16_lossy(&class[..n]);
        if matches!(
            class.as_str(),
            "Progman" | "WorkerW" | "Shell_TrayWnd" | "Shell_SecondaryTrayWnd"
        ) {
            return None;
        }
        let mut r = RECT::default();
        if GetWindowRect(fg, &mut r).is_err() {
            return None;
        }
        let m = mon.rect;
        (r.left <= m.left && r.top <= m.top && r.right >= m.right && r.bottom >= m.bottom)
            .then_some("window covers the display")
    }
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    let handled = APP.with(|cell| {
        // Re-entrant messages (sent while a handler runs) fall through to the default.
        let Ok(mut slot) = cell.try_borrow_mut() else {
            return None;
        };
        slot.as_mut().and_then(|app| app.handle(hwnd, msg, wp, lp))
    });
    if msg == WM_DESTROY && hwnd.0 as isize == HWND_RAW.load(Ordering::SeqCst) {
        unsafe { PostQuitMessage(0) };
    }
    match handled {
        Some(r) => r,
        None => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

struct Args {
    demo: bool,
    open: bool,
    snapshot: Option<std::path::PathBuf>,
}

fn parse_args() -> Args {
    let mut a = Args {
        demo: false,
        open: false,
        snapshot: None,
    };
    let mut it = std::env::args().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--demo" => a.demo = true,
            "--open" => a.open = true,
            "--snapshot" => a.snapshot = it.next().map(Into::into),
            _ => {}
        }
    }
    a
}

pub fn main() {
    let args = parse_args();
    unsafe {
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
    }
    if let Some(dir) = args.snapshot {
        if let Err(e) = snapshot(&dir, args.demo) {
            eprintln!("snapshot failed: {e}");
            std::process::exit(1);
        }
        return;
    }
    if let Err(e) = run(args) {
        let msg = HSTRING::from(format!("UsageTray could not start: {e}"));
        unsafe {
            MessageBoxW(None, &msg, w!("UsageTray"), MB_ICONERROR);
        }
        std::process::exit(1);
    }
}

fn run(args: Args) -> Result<()> {
    unsafe {
        // One notch per session: a second launch opens the running one instead.
        let name = if args.demo {
            w!("Local\\UsageTray.Notch.Demo")
        } else {
            w!("Local\\UsageTray.Notch")
        };
        // The handle stays open for the life of the process.
        let _mutex = CreateMutexW(None, true, name)?;
        if GetLastError() == ERROR_ALREADY_EXISTS {
            if let Ok(other) = FindWindowW(CLASS, None) {
                let _ = PostMessageW(Some(other), WM_SHOW, WPARAM(0), LPARAM(0));
            }
            return Ok(());
        }

        let hinst: HINSTANCE = GetModuleHandleW(None)?.into();
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(wndproc),
            hInstance: hinst,
            hCursor: LoadCursorW(None, IDC_ARROW)?,
            hIcon: LoadIconW(Some(hinst), windows::core::PCWSTR(1 as _)).unwrap_or_default(),
            lpszClassName: CLASS,
            ..Default::default()
        };
        RegisterClassExW(&wc);
        let hwnd = create_notch_hwnd()?;
        HWND_RAW.store(hwnd.0 as isize, Ordering::SeqCst);

        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(werr)?;
        let notifier: usagetray_core::core::Notifier = Arc::new(|title: &str, body: &str| {
            PEEKS
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .push_back((title.to_string(), body.to_string()));
            let h = HWND(HWND_RAW.load(Ordering::SeqCst) as *mut _);
            let _ = PostMessageW(Some(h), WM_PEEK, WPARAM(0), LPARAM(0));
        });
        let core = Core::new(CoreOptions {
            notifier: Some(notifier),
            demo: args.demo,
            ..Default::default()
        })
        .map_err(werr)?;
        let mut rx = core.subscribe();
        {
            let _g = rt.enter();
            core.spawn_scheduler();
            let raw = hwnd.0 as isize;
            let mut fwd = core.subscribe();
            rt.spawn(async move {
                while fwd.changed().await.is_ok() {
                    let _ = PostMessageW(Some(HWND(raw as *mut _)), WM_STATE, WPARAM(0), LPARAM(0));
                }
            });
        }

        let f = Factories::new()?;
        let dev = Device::new(&f)?;
        let mon = Monitor::primary();
        let surface = Surface::new(&dev, hwnd, (1, 1), mon.dpi as f32)?;
        let logo_src = crate::logos::load(&f);
        let logos = crate::logos::bitmaps(&surface.dc, &logo_src);
        let state = rx.borrow_and_update().clone();
        let prefs = Prefs::load(core.data_dir());
        let data_dir = core.data_dir().to_path_buf();
        let pages = paint::pages(prefs.now_playing);
        let mut app = App {
            hwnd,
            tray_hwnd: hwnd,
            peers: Vec::new(),
            f,
            dev,
            surface,
            text: TextCache::new(),
            logo_src,
            logos,
            core,
            rt,
            rx,
            state,
            prefs,
            autostart: autostart::enabled(),
            tray: Tray::new(hwnd),
            mon,
            win_dip: (MAX_W + 2.0 * MARGIN, 400.0),
            mode: Mode::Closed,
            reveal: Spring::unit(0.0),
            peek_reveal: Spring::unit(0.0),
            hover_scale: Spring::unit(1.0),
            height: Spring::dips(300.0),
            width: Spring::dips(MAX_W),
            wing: Spring::unit(0.0),
            edge_push: EdgePush::default(),
            notch_pressed: false,
            raw_mouse: false,
            switching: None,
            in_motion: false,
            page: Page::Home,
            pages,
            scroll: 0.0,
            content_h: 0.0,
            open_h: 300.0,
            open_w: MAX_W,
            usage: None,
            usage_key: None,
            range: 1,
            group: 1,
            hits: Vec::new(),
            mouse: None,
            pressed: None,
            tracking: false,
            peek: None,
            hidden: false,
            last_frame: Instant::now(),
            start: Instant::now(),
            frame_pending: false,
            reduced_motion: !client_animations(),
            taskbar_created: RegisterWindowMessageW(w!("TaskbarCreated")),
            region: None,
            hook: None,
            closed_at: Instant::now(),
            shadow: None,
            frame_stats: (0, 0.0, 0.0),
            content_cache: None,
            hover: None,
            clear_checks: 0,
            media: crate::media::Media::start(hwnd, WM_MEDIA, data_dir),
            audio: Audio::start(),
            playing: None,
            art: None,
            app_icon: None,
            played_at: None,
            bars: [0.0; BARS],
            scrub: None,
            queue_open: true,
            ring_springs: HashMap::new(),
            rings: HashMap::new(),
            settled_frames: 0,
        };
        app.sync_rings();
        app.place();
        app.tray.add(&app.f, &app.state, app.mon.dpi);
        let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        SetTimer(Some(hwnd), T_FULLSCREEN, 2000, None);
        if args.open {
            app.open(true);
        }
        app.request_frame();
        APP.with(|c| *c.borrow_mut() = Some(app));

        // Input and timers first, then at most one frame, paced by `DwmFlush` in `frame`.
        let mut msg = MSG::default();
        'run: loop {
            while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                if msg.message == WM_QUIT {
                    break 'run;
                }
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            let drew = APP.with(|c| match c.try_borrow_mut() {
                Ok(mut slot) => match slot.as_mut() {
                    Some(app) if app.frame_pending => {
                        app.frame();
                        true
                    }
                    _ => false,
                },
                Err(_) => false,
            });
            if !drew {
                let _ = WaitMessage();
            }
        }
        let app = APP.with(|c| c.borrow_mut().take());
        if let Some(mut app) = app {
            app.tray.remove();
            let rt = std::mem::replace(
                &mut app.rt,
                tokio::runtime::Builder::new_current_thread()
                    .build()
                    .map_err(werr)?,
            );
            rt.shutdown_background();
        }
    }
    Ok(())
}

/// Render every notch state to PNG over a sample wallpaper, then exit. Used for design
/// review: `UsageTrayNotch --snapshot <dir> [--demo]`.
fn snapshot(dir: &std::path::Path, demo: bool) -> Result<()> {
    std::fs::create_dir_all(dir).map_err(werr)?;
    let core = Core::new(CoreOptions {
        demo,
        ..Default::default()
    })
    .map_err(werr)?;
    let state = core.state();
    let f = Factories::new()?;
    let logo_src = crate::logos::load(&f);
    let prefs = Prefs::default();
    let pages = paint::pages(true);
    let usage = core.usage_report("7d", "model", state.settings.cost_mode);
    // A made-up track, with a cover drawn as a two-colour gradient.
    let cover: Vec<u8> = (0..64 * 64)
        .flat_map(|i| {
            let (x, y) = ((i % 64) as f32 / 63.0, (i / 64) as f32 / 63.0);
            let t = (x + y) / 2.0;
            let (r, g, b) = (0.95 - 0.6 * t, 0.35 + 0.2 * t, 0.45 + 0.45 * t);
            [(b * 255.0) as u8, (g * 255.0) as u8, (r * 255.0) as u8, 255]
        })
        .collect();
    let np = NowPlaying {
        title: "Midnight Drive (Extended Mix)".into(),
        artist: "Nova Lane".into(),
        app: "Spotify".into(),
        app_id: "Spotify.exe".into(),
        playing: true,
        position: 83.0,
        duration: 245.0,
        at: Instant::now(),
        can_seek: true,
        can_prev: true,
        can_next: true,
        shuffle: Some(true),
        repeat: Some(crate::media::Repeat::Off),
        art: None,
        icon: None,
        accent: Some([0.95, 0.45, 0.62]),
        is_youtube_music: true,
        queue: vec![
            QueueItem {
                index: 0,
                title: "Midnight Drive (Extended Mix)".into(),
                artist: "Nova Lane".into(),
                duration: "4:05".into(),
                is_current: true,
            },
            QueueItem {
                index: 1,
                title: "Neon Rain".into(),
                artist: "Kaito".into(),
                duration: "3:28".into(),
                is_current: false,
            },
            QueueItem {
                index: 2,
                title: "Starlight Echoes".into(),
                artist: "Mina Sato".into(),
                duration: "3:51".into(),
                is_current: false,
            },
        ],
    };
    let rings: HashMap<String, [f32; 2]> = HashMap::new();
    for scale in [1.0f32, 1.5] {
        let mut text = TextCache::new();
        struct Scene {
            name: &'static str,
            page: Page,
            reveal: f32,
            peek: f32,
            wing: f32,
            hover_scale: f32,
            /// Cap on the open height, to show scrolling.
            max_h: f32,
            scroll: f32,
            /// A page switch from Home, this far along.
            switch: Option<f32>,
        }
        let scene = |name, page, reveal, peek| Scene {
            name,
            page,
            reveal,
            peek,
            wing: 0.0,
            hover_scale: 1.0,
            max_h: 900.0,
            scroll: 0.0,
            switch: None,
        };
        let scenes = vec![
            scene("closed", Page::Home, 0.0, 0.0),
            Scene {
                hover_scale: HOVER_SCALE,
                ..scene("hover", Page::Home, 0.0, 0.0)
            },
            Scene {
                wing: 1.0,
                ..scene("closed-music", Page::Home, 0.0, 0.0)
            },
            scene("peek", Page::Home, 0.0, 1.0),
            scene("opening-50", Page::Home, 0.5, 0.0),
            scene("home", Page::Home, 1.0, 0.0),
            Scene {
                max_h: 430.0,
                ..scene("music", Page::Music, 1.0, 0.0)
            },
            scene("usage", Page::Usage, 1.0, 0.0),
            scene("report", Page::Report, 1.0, 0.0),
            scene("settings", Page::Settings, 1.0, 0.0),
            Scene {
                switch: Some(0.4),
                ..scene("home-to-usage", Page::Usage, 1.0, 0.0)
            },
            scene("usage-tooltip", Page::Usage, 1.0, 0.0),
            Scene {
                max_h: 420.0,
                scroll: 160.0,
                ..scene("usage-scrolled", Page::Usage, 1.0, 0.0)
            },
        ];
        for sc in scenes {
            let win_w = MAX_W + 2.0 * MARGIN + 220.0;
            let probe = Offscreen::new(&f, (8, 8), 96.0)?;
            let logos = crate::logos::bitmaps(&probe.dc, &logo_src);
            #[allow(clippy::too_many_arguments)]
            fn view<'a>(
                state: &'a StateDto,
                page: Page,
                pages: &'a [Page],
                usage: &'a UsageReport,
                prefs: &'a Prefs,
                logos: &'a HashMap<Provider, ID2D1Bitmap>,
                media: Option<MediaView<'a>>,
                rings: &'a HashMap<String, [f32; 2]>,
            ) -> View<'a> {
                View {
                    state,
                    page,
                    pages,
                    usage: Some(usage),
                    range: 1,
                    group: 1,
                    prefs,
                    autostart: false,
                    logos,
                    media,
                    queue_open: true,
                    rings,
                    mouse: None,
                    pressed: None,
                    time: 0.4,
                    now: Utc::now(),
                    scroll: 0.0,
                }
            }
            fn mv<'a>(np: &'a NowPlaying, art: Option<&'a ID2D1Bitmap>) -> MediaView<'a> {
                MediaView {
                    np,
                    art,
                    icon: None,
                    accent: Color(0.95, 0.45, 0.62, 1.0),
                    bars: [0.55, 0.9, 0.4, 0.7],
                    scrub: None,
                }
            }
            let measure = |page: Page, text: &mut TextCache| -> Result<(f32, f32)> {
                let mut c = Canvas::new(&probe.dc, &f, text, true)?;
                let v = view(
                    &state,
                    page,
                    &pages,
                    &usage,
                    &prefs,
                    &logos,
                    Some(mv(&np, None)),
                    &rings,
                );
                let w = paint::page_width(&mut c, &v);
                Ok((w, paint::expanded_height(&mut c, &v, w).min(sc.max_h)))
            };
            let (page_w, open_h) = measure(sc.page, &mut text)?;
            let g = geo_for(
                CLOSED,
                sc.wing,
                sc.hover_scale,
                sc.reveal,
                sc.peek,
                (page_w, open_h),
                (page_w, open_h),
                win_w,
                (false, prefs.glass),
            );
            let canvas_h = g.h.max(open_h * sc.reveal) + MARGIN + 60.0;
            let px = (
                (win_w * scale).ceil() as u32,
                (canvas_h * scale).ceil() as u32,
            );
            let off = Offscreen::new(&f, px, 96.0 * scale)?;
            let logos = crate::logos::bitmaps(&off.dc, &logo_src);
            let art = crate::gfx::bitmap(&off.dc, (64, 64), &cover).ok();
            let peek = Peek::from_notification("Claude work", "5-hour limit 82% used");
            let sp = ShadowSprite::new(&off.dc, &f, &mut text, OPEN_R, 26.0).ok();
            // The page being left, for the switch scene.
            let outgoing = match sc.switch {
                Some(_) => {
                    let (hw, hh) = measure(Page::Home, &mut text)?;
                    let o = Offscreen::new(
                        &f,
                        ((hw * scale).ceil() as u32, (hh * scale).ceil() as u32),
                        96.0 * scale,
                    )?;
                    {
                        let ologos = crate::logos::bitmaps(&o.dc, &logo_src);
                        let mut c = Canvas::new(&o.dc, &f, &mut text, false)?;
                        unsafe { o.dc.BeginDraw() };
                        c.clear(Color(0.0, 0.0, 0.0, 0.0));
                        let v = view(
                            &state,
                            Page::Home,
                            &pages,
                            &usage,
                            &prefs,
                            &ologos,
                            None,
                            &rings,
                        );
                        paint::expanded(&mut c, &v, &mut Vec::new(), hw, hh);
                        unsafe { o.dc.EndDraw(None, None)? };
                    }
                    let bmp = unsafe { off.dc.CreateBitmapFromWicBitmap(&o.bitmap, None)? };
                    Some((bmp, hw, hh))
                }
                None => None,
            };
            let out_bmp: Option<ID2D1Bitmap> = match &outgoing {
                Some((b, _, _)) => Some(b.cast()?),
                None => None,
            };
            {
                let mut c = Canvas::new(&off.dc, &f, &mut text, false)?;
                unsafe { off.dc.BeginDraw() };
                wallpaper(&mut c, win_w, canvas_h);
                let tone = state
                    .lowest
                    .as_ref()
                    .map(|l| paint::tone(l.percent_left))
                    .unwrap_or(Color::white(0.5));
                let v = View {
                    scroll: sc.scroll,
                    ..view(
                        &state,
                        sc.page,
                        &pages,
                        &usage,
                        &prefs,
                        &logos,
                        Some(mv(&np, art.as_ref())),
                        &rings,
                    )
                };
                let layers = || Layers {
                    shadow: sp.as_ref(),
                    outgoing: match (&out_bmp, &outgoing, sc.switch) {
                        (Some(b), Some((_, w, h)), Some(t)) => Some(Outgoing {
                            bmp: b,
                            w: *w,
                            h: *h,
                            t,
                            dir: 1.0,
                        }),
                        _ => None,
                    },
                    ..Default::default()
                };
                let hits = compose(&mut c, &g, &v, Some(&peek), tone, layers());
                // The tooltip scene: draw again with the pointer on the first badge.
                if sc.name.ends_with("tooltip") {
                    if let Some(h) = hits.iter().find(|h| matches!(h.action, Action::Tooltip(_))) {
                        wallpaper(&mut c, win_w, canvas_h);
                        let v = View {
                            mouse: Some((h.r.cx(), h.r.cy())),
                            ..v.clone()
                        };
                        compose(&mut c, &g, &v, Some(&peek), tone, layers());
                    }
                }
                unsafe { off.dc.EndDraw(None, None)? };
            }
            off.save_png(&f, &dir.join(format!("{}@{scale}x.png", sc.name)))?;
        }
    }
    Ok(())
}

fn werr(e: impl std::fmt::Display) -> windows::core::Error {
    windows::core::Error::new(E_FAIL, e.to_string())
}

/// A soft wallpaper so the black notch reads the way it does on a desktop.
fn wallpaper(c: &mut Canvas, w: f32, h: f32) {
    let steps = 24;
    for i in 0..steps {
        let t = i as f32 / (steps - 1) as f32;
        let top = Color::hex(0xC9D6FF).mix(Color::hex(0x8E9EEA), t);
        c.fill_rect(
            Rect::new(0.0, h * i as f32 / steps as f32, w, h / steps as f32 + 1.0),
            top,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edge_push_requires_upward_intent_and_resets_after_leaving() {
        let target = Rect::new(100.0, 0.0, 200.0, 32.0);
        let edge = (150.0, 0.0);
        let mut push = EdgePush::default();
        assert!(!push.update(edge, (0.0, 0.0), target));
        assert!(!push.update(edge, (20.0, -1.0), target));
        assert!(!push.update(edge, (0.0, -4.0), target));
        assert!(push.update(edge, (0.0, -6.0), target));
        assert!(!push.update(edge, (0.0, -20.0), target));
        assert!(!push.update((50.0, 0.0), (0.0, -10.0), target));
        assert!(push.update(edge, (0.0, -10.0), target));
    }

    #[test]
    fn edge_push_below_top_edge_never_arms_until_edge() {
        let target = Rect::new(100.0, 0.0, 200.0, 32.0);
        let mut push = EdgePush::default();
        assert!(!push.update((150.0, 18.0), (0.0, -50.0), target));
        assert!(!push.update((150.0, 0.0), (0.0, 20.0), target));
        assert!(push.update((150.0, 0.0), (0.0, -10.0), target));
    }

    #[test]
    fn slow_approach_arms_on_reaching_top_edge() {
        let target = Rect::new(100.0, 0.0, 200.0, 32.0);
        let mut push = EdgePush::default();
        for y in [20.0, 15.0, 10.0, 5.0] {
            assert!(!push.update((150.0, y), (0.0, -5.0), target));
        }
        assert!(push.update((150.0, 0.0), (0.0, -5.0), target));
    }

    #[test]
    fn minimal_notch_uses_scaled_threshold() {
        let target = Rect::new(100.0, 0.0, 150.0, 7.0);
        let mut push = EdgePush::default();
        assert!(!push.update((150.0, 3.0), (0.0, -3.0), target));
        assert!(push.update((150.0, 0.0), (0.0, -3.0), target));
    }

    #[test]
    fn geo_for_hover_swells_and_press_squashes() {
        let closed = geo_for(
            CLOSED,
            0.0,
            1.0,
            0.0,
            0.0,
            (500.0, 300.0),
            (500.0, 300.0),
            1000.0,
            (false, true),
        );
        let hovered = geo_for(
            CLOSED,
            0.0,
            HOVER_SCALE,
            0.0,
            0.0,
            (500.0, 300.0),
            (500.0, 300.0),
            1000.0,
            (false, true),
        );
        let pressed = geo_for(
            CLOSED,
            0.0,
            PRESS_SCALE,
            0.0,
            0.0,
            (500.0, 300.0),
            (500.0, 300.0),
            1000.0,
            (false, true),
        );
        assert!((hovered.w - CLOSED.0 * HOVER_SCALE).abs() < 0.01);
        assert!((hovered.h - CLOSED.1 * HOVER_SCALE).abs() < 0.01);
        assert!((hovered.lift - 0.45).abs() < 0.01);
        assert!((pressed.w - CLOSED.0 * PRESS_SCALE).abs() < 0.01);
        assert!((pressed.h - CLOSED.1 * PRESS_SCALE).abs() < 0.01);
        assert_eq!(closed.lift, 0.0);

        let min_hover = geo_for(
            MINIMAL,
            0.0,
            HOVER_SCALE,
            0.0,
            0.0,
            (500.0, 300.0),
            (500.0, 300.0),
            1000.0,
            (true, true),
        );
        assert!((min_hover.h - 12.0).abs() < 0.01);
        assert!((min_hover.r - 6.0).abs() < 0.01);
        assert!((min_hover.lift - 0.45).abs() < 0.01);
    }
}
