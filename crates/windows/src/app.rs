//! The notch: a borderless, topmost, click-through-where-empty window at the top centre of
//! the primary display. Hover opens it, moving away closes it; a click (or the tray icon)
//! pins it open until you click elsewhere. `Core` runs on a tokio runtime and posts a
//! message whenever its state changes; nothing is drawn while nothing moves.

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
    ID2D1Bitmap, ID2D1Bitmap1, ID2D1DeviceContext, ID2D1Geometry, ID2D1GeometrySink,
    D2D1_COMPATIBLE_RENDER_TARGET_OPTIONS_NONE,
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
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::anim::{ease_out, smoothstep, Fade, Feel, Motion, Spring};
use crate::gfx::{
    v2, Canvas, Color, Device, Factories, Offscreen, Rect, ShadowSprite, Surface, TextCache,
};
use crate::paint::{self, theme, Action, Hit, Page, Peek, View, GROUPS, MODES, RANGES};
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

/// How far a page slides in from the side it comes from, in DIPs.
const PAGE_SLIDE: f32 = 18.0;
/// Page switch length; the curve does the rest.
const PAGE_SWITCH_S: f32 = 0.26;

const T_OPEN: usize = 1;
const T_CLOSE: usize = 2;
const T_PEEK: usize = 3;
const T_FULLSCREEN: usize = 4;

/// Open notch width and the margin kept around it for the shadow (DIPs).
const OPEN_W: f32 = 780.0;
const MARGIN: f32 = 28.0;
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

#[derive(Clone, Copy, Debug, PartialEq)]
enum Mode {
    Closed,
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
    minimal: bool,
}

impl Geo {
    fn x(&self) -> f32 {
        (self.win_w - self.w) / 2.0
    }
    /// Where the open page is drawn: scaled to fit the shape's width while it grows, and
    /// lifted slightly while it fades. Returns (x, y, scale) in window DIPs.
    fn content(&self) -> (f32, f32, f32) {
        let s = (self.w / OPEN_W).min(1.0);
        let x = self.x() + (self.w - OPEN_W * s) / 2.0;
        (x, -10.0 * (1.0 - self.open_a), s)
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

/// Draws the whole notch for one frame and returns its click targets in window DIPs.
/// Prepared images a frame draws instead of re-rendering: the shadow sprite, the open page
/// while the shape moves, and the page being switched away from (with its fade and height).
#[derive(Default)]
struct Layers<'a> {
    shadow: Option<&'a ShadowSprite>,
    cached: Option<&'a ID2D1Bitmap>,
    /// The page being left: image, switch progress 0–1, its height, and the signed slide.
    outgoing: Option<(&'a ID2D1Bitmap, f32, f32, f32)>,
}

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
        c.sprite_shadow(sp, r, 0.55 * g.lift, 6.0);
    }
    c.fill_geometry(&body, theme::BG);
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
        // Closed content keeps its own size and place and fades out there.
        c.opacity = base * g.closed_a;
        c.translate(x0 + (g.w - CLOSED.0) / 2.0, 0.0);
        paint::collapsed(c, v, CLOSED.0, CLOSED.1);
    }
    if let (Some(p), true) = (peek, g.peek_a > 0.01) {
        c.opacity = base * g.peek_a;
        c.translate(x0 + (g.w - PEEK.0) / 2.0, 0.0);
        paint::peek(c, v, p, PEEK.0, PEEK.1);
    }
    if g.open_a > 0.01 {
        let (ox, dy, sc) = g.content();
        c.transform(sc, ox, dy);
        let mut local = Vec::new();
        // Switching pages: the old page slides out toward where it sits in the page order
        // and is gone within the first 40%; the new one slides in from the other side a
        // beat later, so two dense pages are never double-exposed. The header stays put.
        match (layers.outgoing, layers.cached) {
            (Some((old, p, old_h, slide)), Some(new)) => {
                let e = ease_out(p);
                let hh = paint::HEADER_H;
                c.opacity = base * g.open_a;
                c.image_part(
                    new,
                    Rect::new(0.0, 0.0, OPEN_W, hh),
                    Rect::new(0.0, 0.0, OPEN_W, hh),
                );
                c.clip(Rect::new(0.0, hh, OPEN_W, g.open_h.max(old_h) - hh));
                c.transform(sc, ox - slide * e * sc, dy);
                c.opacity = base * g.open_a * (1.0 - ease_out(p * 2.5));
                c.image_part(
                    old,
                    Rect::new(0.0, hh, OPEN_W, old_h - hh),
                    Rect::new(0.0, hh, OPEN_W, old_h - hh),
                );
                c.transform(sc, ox + slide * (1.0 - e) * sc, dy);
                c.opacity = base * g.open_a * ease_out((p - 0.08) / 0.92);
                c.image_part(
                    new,
                    Rect::new(0.0, hh, OPEN_W, g.open_h - hh),
                    Rect::new(0.0, hh, OPEN_W, g.open_h - hh),
                );
                c.unclip();
                c.transform(sc, ox, dy);
            }
            (_, Some(bmp)) => {
                c.opacity = base * g.open_a;
                c.image(bmp, Rect::new(0.0, 0.0, OPEN_W, g.open_h));
            }
            (_, None) => {
                c.opacity = base * g.open_a;
                paint::expanded(c, v, &mut local, OPEN_W, g.open_h);
            }
        }
        // The page bar rides the shape's bottom edge while the height animates.
        c.opacity = base * g.open_a;
        paint::footer(c, v, &mut local, OPEN_W, (g.h - dy) / sc);
        if g.open_a > 0.5 {
            hits.extend(local.into_iter().map(|mut h| {
                h.r = Rect::new(ox + h.r.x * sc, dy + h.r.y * sc, h.r.w * sc, h.r.h * sc);
                h
            }));
        }
    }
    c.reset_transform();
    c.opacity = base;
    c.unclip();
    hits
}

/// The notch's shape and fades for reveal `rv` (closed 0 → open 1) and peek `pv`, with the
/// open notch `height` tall now and laid out for `open_h`.
fn geo_for(
    closed: (f32, f32, f32),
    rv: f32,
    pv: f32,
    height: f32,
    open_h: f32,
    win_w: f32,
    minimal: bool,
) -> Geo {
    let c = closed;
    // Width leads height a little, so the notch spreads before it drops.
    let lead = |t: f32| {
        if t < 1.0 {
            1.0 - (1.0 - t.max(0.0)).powf(1.35)
        } else {
            t
        }
    };
    let w = c.0 + lead(rv) * (OPEN_W - c.0) + lead(pv) * (PEEK.0 - c.0);
    let h = c.1 + rv * (height - c.1) + pv * (PEEK.1 - c.1);
    let r = c.2 + rv.clamp(0.0, 1.0) * (OPEN_R - c.2) + pv.clamp(0.0, 1.0) * (PEEK.2 - c.2);
    Geo {
        win_w,
        w: w.clamp(c.0, win_w - 4.0),
        h: h.max(c.1),
        r,
        // Closed content leaves early in an open and returns late in a close; open content
        // does the reverse, so the two never overlap.
        closed_a: 1.0 - smoothstep(0.0, 0.3, rv.max(pv)),
        peek_a: smoothstep(0.55, 1.0, pv),
        open_a: smoothstep(0.55, 1.0, rv),
        lift: smoothstep(0.0, 1.0, rv.max(pv * 0.6)),
        open_h,
        minimal,
    }
}

struct Monitor {
    /// Work in physical pixels; `scale` converts DIPs.
    rect: RECT,
    dpi: u32,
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
            }
        }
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

struct App {
    hwnd: HWND,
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
    /// Height of the open notch; animates when the page or its content changes.
    height: Spring,
    /// The page being switched away from, fading out: image, fade, its height.
    /// Progress runs 0 → 1; the last value is the signed slide distance.
    outgoing: Option<(ID2D1Bitmap1, Fade, f32, f32)>,
    /// Hover, press and glide values the painter asks for.
    motion: Motion,
    /// Where the page is scrolled to now, chasing `scroll`.
    scroll_pos: Spring,
    /// Whether the previous frame asked for another one (the first frame of a motion
    /// steps one frame's time, not the time since the last motion ended).
    in_motion: bool,
    page: Page,
    scroll: f32,
    content_h: f32,
    open_h: f32,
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
    content_cache: Option<(ID2D1Bitmap1, (Page, i32, i32))>,
    /// Index of the click target under the pointer; hover redraws only when it changes.
    hover: Option<usize>,
    /// Consecutive full-screen checks that found nothing in the way.
    clear_checks: u32,
}

impl App {
    fn scale(&self) -> f32 {
        self.mon.scale()
    }

    fn max_open_h(&self) -> f32 {
        (self.mon.h_dip() * 0.86).min(820.0)
    }

    /// Window size and position for the current monitor: wide enough for the open notch
    /// and its shadow, centred at the top edge.
    fn place(&mut self) {
        self.mon = Monitor::primary();
        let s = self.scale();
        let w = (OPEN_W + 2.0 * MARGIN).min(self.mon.w_dip());
        let h = self.max_open_h() + MARGIN;
        self.win_dip = (w, h);
        let px = ((w * s).ceil() as i32, (h * s).ceil() as i32);
        let x = self.mon.rect.left + ((self.mon.rect.right - self.mon.rect.left) - px.0) / 2;
        let y = self.mon.rect.top;
        unsafe {
            let _ = SetWindowPos(
                self.hwnd,
                Some(HWND_TOPMOST),
                x,
                y,
                px.0,
                px.1,
                SWP_NOACTIVATE,
            );
        }
        if let Err(e) = self
            .surface
            .resize((px.0 as u32, px.1 as u32), self.mon.dpi as f32)
        {
            self.core.log(&format!("resize: {e}"));
            self.recover();
        }
        self.region = None;
        self.shadow = None;
        self.retarget(true);
    }

    fn closed_size(&self) -> (f32, f32, f32) {
        if self.prefs.minimal {
            MINIMAL
        } else {
            CLOSED
        }
    }

    fn view(&self) -> View<'_> {
        let ox = self.win_dip.0 / 2.0 - OPEN_W / 2.0;
        View {
            state: &self.state,
            page: self.page,
            usage: self.usage.as_ref(),
            range: self.range,
            group: self.group,
            prefs: &self.prefs,
            autostart: self.autostart,
            logos: &self.logos,
            mouse: self.mouse.map(|(x, y)| (x - ox, y)),
            pressed: self.pressed.as_ref(),
            time: self.start.elapsed().as_secs_f32(),
            now: Utc::now(),
            scroll: self.scroll_pos.value,
            motion: Some(&self.motion),
        }
    }

    /// Natural height of the open notch, measured with the same painter.
    fn measure_open(&mut self) -> f32 {
        let natural = {
            let v = View {
                state: &self.state,
                page: self.page,
                usage: self.usage.as_ref(),
                range: self.range,
                group: self.group,
                prefs: &self.prefs,
                autostart: self.autostart,
                logos: &self.logos,
                mouse: None,
                pressed: None,
                time: 0.0,
                now: Utc::now(),
                scroll: 0.0,
                motion: None,
            };
            let mut text = std::mem::take(&mut self.text);
            let h = match Canvas::new(&self.surface.dc, &self.f, &mut text, true) {
                Ok(mut c) => paint::expanded_height(&mut c, &v, OPEN_W),
                Err(_) => 300.0,
            };
            self.text = text;
            h
        };
        self.content_h = natural - paint::HEADER_H - paint::FOOTER_H - 6.0;
        natural.clamp(180.0, self.max_open_h())
    }

    /// Point the springs at the current mode.
    fn retarget(&mut self, jump: bool) {
        let open = matches!(self.mode, Mode::Open { .. });
        if open {
            self.open_h = self.measure_open();
            let area = self.open_h - paint::HEADER_H - paint::FOOTER_H;
            self.scroll = self.scroll.clamp(0.0, (self.content_h - area).max(0.0));
        }
        let rv = if open { 1.0 } else { 0.0 };
        let pv = if self.mode == Mode::Peek { 1.0 } else { 0.0 };
        if jump || self.reduced_motion {
            self.reveal.jump(rv);
            self.peek_reveal.jump(pv);
            self.height.jump(self.open_h);
            self.outgoing = None;
        } else {
            let feel = |s: &Spring, t: f32| if t > s.value { Feel::OPEN } else { Feel::CLOSE };
            self.reveal.set(rv, feel(&self.reveal, rv));
            self.peek_reveal.set(pv, feel(&self.peek_reveal, pv));
            if open {
                // Opening grows straight to the right height; once open, height eases.
                if self.reveal.value < 0.05 {
                    self.height.jump(self.open_h);
                } else {
                    self.height.set(self.open_h, Feel::RESIZE);
                }
            }
        }
        self.request_frame();
    }

    fn geo(&self) -> Geo {
        geo_for(
            self.closed_size(),
            self.reveal.value,
            self.peek_reveal.value,
            self.height.value,
            self.open_h,
            self.win_dip.0,
            self.prefs.minimal,
        )
    }

    fn tone(&self) -> Color {
        self.state
            .lowest
            .as_ref()
            .map(|l| paint::tone(l.percent_left))
            .unwrap_or(Color::white(0.5))
    }

    fn animating(&self) -> bool {
        !(self.reveal.settled() && self.peek_reveal.settled() && self.height.settled())
            || self.outgoing.is_some()
            || !self.scroll_pos.settled()
            || !self.motion.settled()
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
        for s in [&mut self.reveal, &mut self.peek_reveal, &mut self.height] {
            s.step(dt);
        }
        if self.reduced_motion {
            self.scroll_pos.jump(self.scroll);
        } else {
            self.scroll_pos.set(self.scroll, Feel::GLIDE);
            self.scroll_pos.step(dt);
        }
        self.motion.instant = self.reduced_motion;
        self.motion.step(dt);
        if let Some((_, fade, _, _)) = &mut self.outgoing {
            fade.step(dt);
            if fade.settled() {
                self.outgoing = None;
            }
        }
        if self.mode == Mode::Closed && self.reveal.value == 0.0 {
            // Back to the first page only once the close has finished, so nothing on
            // screen changes while it shrinks.
            self.page = Page::Overview;
            self.scroll = 0.0;
            self.scroll_pos.jump(0.0);
        }
        if self.mode == Mode::Closed && self.peek_reveal.value == 0.0 {
            self.peek = None;
        }
        let t0 = Instant::now();
        self.render();
        let ms = t0.elapsed().as_secs_f32() * 1000.0;
        self.update_region();
        let st = &mut self.frame_stats;
        *st = (st.0 + 1, st.1 + ms, st.2.max(ms));
        self.in_motion = self.animating() && !self.hidden;
        if self.in_motion {
            // Pace to the compositor: a composition swap chain does not block on vsync.
            unsafe {
                let _ = DwmFlush();
            }
            self.request_frame();
        } else {
            let (n, total, worst) = std::mem::take(&mut self.frame_stats);
            if n > 1 {
                trace(
                    &self.core,
                    &format!(
                        "frames {n}: avg {:.1} ms, worst {worst:.1} ms",
                        total / n as f32
                    ),
                );
            }
        }
    }

    fn render(&mut self) {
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
        let moving = !(self.reveal.settled() && self.height.settled()) || self.outgoing.is_some();
        if !(moving && g.open_a > 0.01) {
            self.content_cache = None;
        }
        let mut cache = self.content_cache.take();
        let result: Result<Vec<Hit>> = (|| {
            let v = View {
                mouse: self.mouse.map(|(x, y)| {
                    let (ox, dy, sc) = g.content();
                    ((x - ox) / sc, (y - dy) / sc)
                }),
                ..self.view()
            };
            let dc = self.surface.dc.clone();
            if moving && g.open_a > 0.01 {
                let key = (
                    self.page,
                    g.open_h.round() as i32,
                    self.scroll_pos.value.round() as i32,
                );
                if cache.as_ref().map(|c| c.1) != Some(key) {
                    let still = View {
                        mouse: None,
                        motion: None,
                        ..self.view()
                    };
                    let bmp = self.surface.render_to_bitmap((OPEN_W, g.open_h), |dc| {
                        let mut c = Canvas::new(dc, &self.f, &mut text, false)?;
                        paint::expanded(&mut c, &still, &mut Vec::new(), OPEN_W, g.open_h);
                        Ok(())
                    })?;
                    cache = Some((bmp, key));
                }
            }
            let cached: Option<ID2D1Bitmap> = match &cache {
                Some((b, _)) => Some(b.cast()?),
                None => None,
            };
            let out: Option<(ID2D1Bitmap, f32, f32, f32)> = match &self.outgoing {
                Some((b, fade, h, slide)) => Some((b.cast()?, fade.value, *h, *slide)),
                None => None,
            };
            let mut c = Canvas::new(&dc, &self.f, &mut text, false)?;
            unsafe { dc.BeginDraw() };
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
                    outgoing: out.as_ref().map(|(b, p, h, d)| (b, *p, *h, *d)),
                },
            );
            unsafe { dc.EndDraw(None, None)? };
            Ok(hits)
        })();
        self.content_cache = cache;
        match result.and_then(|h| self.surface.present().map(|_| h)) {
            Ok(hits) => self.hits = hits,
            Err(e) => {
                self.core.log(&format!("render: {e}"));
                self.recover();
            }
        }
        self.text = text;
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
                self.logos = crate::logos::bitmaps(&self.surface.dc, &self.logo_src);
            }
            Err(e) => self.core.log(&format!("recreate device: {e}")),
        }
    }

    /// Clicks and hover land only on the notch itself (plus its shadow while open), so
    /// the rest of the top edge stays usable.
    fn update_region(&mut self) {
        let g = self.geo();
        let s = self.scale();
        let m = MARGIN * g.lift;
        let x0 = ((g.x() - g.ear() - m) * s).floor() as i32;
        let x1 = ((g.x() + g.w + g.ear() + m) * s).ceil() as i32;
        let y1 = ((g.h + m) * s).ceil() as i32;
        let rr = ((g.r * 2.0 + m) * s) as i32;
        let key = (x0, x1, y1, rr);
        if self.region == Some(key) {
            return;
        }
        self.region = Some(key);
        let mut origin = POINT::default();
        unsafe {
            let _ = ClientToScreen(self.hwnd, &mut origin);
        }
        *SHAPE_PX.lock().unwrap_or_else(|e| e.into_inner()) = (
            origin.x + x0,
            origin.y,
            origin.x + x1,
            origin.y + ((g.h * s).ceil() as i32).max(1),
        );
        unsafe {
            let rgn = CreateRoundRectRgn(x0, -rr, x1 + 1, y1 + 1, rr, rr);
            SetWindowRgn(self.hwnd, Some(rgn), false);
        }
    }

    fn shape_rect(&self) -> Rect {
        let g = self.geo();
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

    fn open(&mut self, pinned: bool) {
        trace(
            &self.core,
            &format!("open pinned={pinned} from {:?}", self.mode),
        );
        let keep_pin = matches!(self.mode, Mode::Open { pinned: true });
        self.mode = Mode::Open {
            pinned: pinned || keep_pin,
        };
        unsafe {
            let _ = KillTimer(Some(self.hwnd), T_CLOSE);
            let _ = KillTimer(Some(self.hwnd), T_PEEK);
        }
        if pinned && !keep_pin {
            // Activate after this handler returns, so `WM_ACTIVATE` is not re-entrant.
            unsafe {
                let _ = PostMessageW(Some(self.hwnd), WM_ACTIVATE_LATER, WPARAM(0), LPARAM(0));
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
        unsafe {
            let _ = KillTimer(Some(self.hwnd), T_CLOSE);
            let _ = KillTimer(Some(self.hwnd), T_PEEK);
        }
        self.retarget(false);
        // A queued alert shows once the notch is closed.
        unsafe {
            let _ = PostMessageW(Some(self.hwnd), WM_PEEK, WPARAM(0), LPARAM(0));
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
        if self.page != p && matches!(self.mode, Mode::Open { .. }) && self.reveal.value > 0.5 {
            // Keep a picture of the page being left, to fade it out over the new one.
            let mut text = std::mem::take(&mut self.text);
            let still = View {
                mouse: None,
                motion: None,
                ..self.view()
            };
            let h = self.open_h;
            let shot = self.surface.render_to_bitmap((OPEN_W, h), |dc| {
                let mut c = Canvas::new(dc, &self.f, &mut text, false)?;
                paint::expanded(&mut c, &still, &mut Vec::new(), OPEN_W, h);
                Ok(())
            });
            self.text = text;
            if let Ok(bmp) = shot {
                let mut progress = Fade::new(0.0, 1.0 / PAGE_SWITCH_S);
                progress.target = 1.0;
                let dir = if p.index() > self.page.index() {
                    1.0
                } else {
                    -1.0
                };
                let slide = if self.reduced_motion {
                    0.0
                } else {
                    dir * PAGE_SLIDE
                };
                self.outgoing = Some((bmp, progress, h, slide));
            }
        }
        if self.page != p {
            self.page = p;
            self.scroll = 0.0;
            self.scroll_pos.jump(0.0);
            self.ensure_usage();
            self.retarget(false);
        }
    }

    fn step_page(&mut self, d: i32) {
        let i = (self.page.index() as i32 + d).clamp(0, Page::ALL.len() as i32 - 1);
        self.set_page(Page::ALL[i as usize]);
    }

    /// The usage report is a database query; run it only when its inputs change.
    fn ensure_usage(&mut self) {
        if self.page != Page::Usage {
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
        self.usage = Some(self.core.usage_report(
            RANGES[self.range],
            GROUPS[self.group],
            MODES[mode],
        ));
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
            SetTimer(Some(self.hwnd), T_PEEK, 6000, None);
        }
    }

    fn perform(&mut self, a: Action) {
        let mut s = self.core.settings();
        match a {
            Action::Hover | Action::Tooltip(_) => {}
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
            Action::Start(id) => {
                let core = self.core.clone();
                self.rt.spawn(async move {
                    if let Err(e) = core.start_and_refresh(&id).await {
                        core.log(&format!("start {id}: {e}"));
                    }
                });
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
            Action::AutoRefresh => {
                s.auto_refresh = !s.auto_refresh;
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
        let why = self
            .prefs
            .hide_in_fullscreen
            .then(|| fullscreen_in_front(self.hwnd, &self.mon))
            .flatten();
        let pinned = matches!(self.mode, Mode::Open { pinned: true });
        // Step aside at once, come back only after two clear checks in a row, so a moment
        // when the game is not detected does not flash the notch over it.
        self.clear_checks = if why.is_some() {
            0
        } else {
            self.clear_checks + 1
        };
        let hide = !pinned && (why.is_some() || (self.hidden && self.clear_checks < 2));
        if hide == self.hidden {
            return;
        }
        self.hidden = hide;
        trace(&self.core, &format!("hidden={hide} {}", why.unwrap_or("")));
        unsafe {
            let _ = ShowWindow(self.hwnd, if hide { SW_HIDE } else { SW_SHOWNOACTIVATE });
        }
        if !hide {
            let _ = SetWindowPos_topmost(self.hwnd);
            self.request_frame();
        }
    }

    fn handle(&mut self, msg: u32, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
        let s = self.scale();
        let dip = |lp: LPARAM| {
            let x = (lp.0 & 0xffff) as i16 as f32 / s;
            let y = ((lp.0 >> 16) & 0xffff) as i16 as f32 / s;
            (x, y)
        };
        match msg {
            WM_STATE => self.on_state(),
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
            WM_MOUSEMOVE => {
                self.mouse = Some(dip(lp));
                if !self.tracking {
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
                let inside = self.mouse_inside();
                match self.mode {
                    Mode::Closed if inside => unsafe {
                        SetTimer(Some(self.hwnd), T_OPEN, 90, None);
                    },
                    Mode::Peek if inside => self.open(false),
                    Mode::Open { pinned: false } => unsafe {
                        if inside {
                            let _ = KillTimer(Some(self.hwnd), T_CLOSE);
                        } else if self.pressed.is_none() {
                            SetTimer(Some(self.hwnd), T_CLOSE, 320, None);
                        }
                    },
                    _ => {}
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
                    return Some(LRESULT(0));
                }
                self.mouse = None;
                unsafe {
                    let _ = KillTimer(Some(self.hwnd), T_OPEN);
                    if self.mode == (Mode::Open { pinned: false }) && self.pressed.is_none() {
                        SetTimer(Some(self.hwnd), T_CLOSE, 320, None);
                    }
                }
                self.request_frame();
            }
            WM_TIMER => match wp.0 {
                T_OPEN => unsafe {
                    let _ = KillTimer(Some(self.hwnd), T_OPEN);
                    if self.mouse_inside() && matches!(self.mode, Mode::Closed | Mode::Peek) {
                        self.open(false);
                    }
                },
                T_CLOSE => unsafe {
                    let _ = KillTimer(Some(self.hwnd), T_CLOSE);
                    if self.mode == (Mode::Open { pinned: false }) && !self.mouse_inside() {
                        self.close();
                    }
                },
                T_PEEK => {
                    unsafe {
                        let _ = KillTimer(Some(self.hwnd), T_PEEK);
                    }
                    if self.mode == Mode::Peek {
                        self.mode = Mode::Open { pinned: false };
                        self.close();
                    }
                }
                T_FULLSCREEN => self.check_fullscreen(),
                _ => {}
            },
            WM_LBUTTONDOWN => {
                let (x, y) = dip(lp);
                trace(&self.core, &format!("down {x},{y} mode={:?}", self.mode));
                self.mouse = Some((x, y));
                unsafe {
                    SetCapture(self.hwnd);
                }
                match self.mode {
                    Mode::Closed | Mode::Peek => {
                        self.open(true);
                    }
                    Mode::Open { .. } if !self.shape_rect().contains(x, y) => self.close(),
                    Mode::Open { pinned } => {
                        // Interacting with the notch keeps it open until you click away.
                        if !pinned {
                            self.open(true);
                        }
                        self.pressed = self.hit_at(x, y);
                        self.request_frame();
                    }
                }
            }
            WM_LBUTTONUP => {
                unsafe {
                    let _ = ReleaseCapture();
                }
                let (x, y) = dip(lp);
                if let Some(a) = self.pressed.take() {
                    if self.hit_at(x, y).as_ref() == Some(&a) {
                        self.perform(a);
                    }
                }
                self.request_frame();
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
                    VK_1 | VK_2 | VK_3 | VK_4 => {
                        self.set_page(Page::ALL[(vk.0 - VK_1.0) as usize]);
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
            WM_DPICHANGED | WM_DISPLAYCHANGE => self.place(),
            WM_SETTINGCHANGE => {
                self.reduced_motion = !client_animations();
                self.tray.add(&self.f, &self.state, self.mon.dpi);
                self.place();
            }
            m if m == self.taskbar_created && m != 0 => {
                self.tray.add(&self.f, &self.state, self.mon.dpi);
            }
            _ => return None,
        }
        Some(LRESULT(0))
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

/// Why the notch should step aside right now, if it should.
fn fullscreen_in_front(own: HWND, mon: &Monitor) -> Option<&'static str> {
    unsafe {
        if let Ok(st) = SHQueryUserNotificationState() {
            if st == QUNS_BUSY || st == QUNS_RUNNING_D3D_FULL_SCREEN || st == QUNS_PRESENTATION_MODE
            {
                return Some("full-screen app");
            }
        }
        let fg = GetForegroundWindow();
        if fg.0.is_null() || fg == own {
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
        slot.as_mut().and_then(|app| app.handle(msg, wp, lp))
    });
    if msg == WM_DESTROY {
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
        let mut app = App {
            hwnd,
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
            win_dip: (OPEN_W + 2.0 * MARGIN, 400.0),
            mode: Mode::Closed,
            reveal: Spring::unit(0.0),
            peek_reveal: Spring::unit(0.0),
            height: Spring::dips(300.0),
            outgoing: None,
            motion: Motion::default(),
            scroll_pos: Spring::dips(0.0),
            in_motion: false,
            page: Page::Overview,
            scroll: 0.0,
            content_h: 0.0,
            open_h: 300.0,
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
        };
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
/// review: `UsageTray --snapshot <dir> [--demo]`.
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
    let usage = core.usage_report("7d", "model", state.settings.cost_mode);
    for scale in [1.0f32, 1.5] {
        let mut text = TextCache::new();
        struct Scene {
            name: &'static str,
            page: Page,
            reveal: f32,
            peek: f32,
            /// Cap on the open height, to show scrolling.
            max_h: f32,
            scroll: f32,
            /// Pointer over the page bar.
            footer_hover: bool,
            reset_hover: Option<usize>,
            /// Mid page switch: the page being left and the switch progress.
            from: Option<(Page, f32)>,
        }
        let scene = |name, page, reveal, peek| Scene {
            name,
            page,
            reveal,
            peek,
            max_h: 900.0,
            scroll: 0.0,
            footer_hover: false,
            reset_hover: None,
            from: None,
        };
        let scenes = vec![
            scene("closed", Page::Overview, 0.0, 0.0),
            scene("peek", Page::Overview, 0.0, 1.0),
            // The open motion as a filmstrip.
            scene("opening-25", Page::Overview, 0.25, 0.0),
            scene("opening-50", Page::Overview, 0.5, 0.0),
            scene("opening-75", Page::Overview, 0.75, 0.0),
            scene("overview", Page::Overview, 1.0, 0.0),
            scene("accounts", Page::Accounts, 1.0, 0.0),
            Scene { reset_hover: Some(0), ..scene("reset-fable", Page::Overview, 1.0, 0.0) },
            Scene { reset_hover: Some(1), ..scene("reset-full", Page::Overview, 1.0, 0.0) },
            Scene { reset_hover: Some(0), ..scene("reset-codex", Page::Overview, 1.0, 0.0) },
            Scene { reset_hover: Some(0), ..scene("reset-account", Page::Accounts, 1.0, 0.0) },
            scene("usage", Page::Usage, 1.0, 0.0),
            scene("settings", Page::Settings, 1.0, 0.0),
            Scene {
                max_h: 600.0,
                scroll: 180.0,
                footer_hover: true,
                ..scene("accounts-scrolled", Page::Accounts, 1.0, 0.0)
            },
            // The page switch as a filmstrip: Overview → Accounts.
            Scene {
                from: Some((Page::Overview, 0.15)),
                ..scene("switch-15", Page::Accounts, 1.0, 0.0)
            },
            Scene {
                from: Some((Page::Overview, 0.35)),
                ..scene("switch-35", Page::Accounts, 1.0, 0.0)
            },
            Scene {
                from: Some((Page::Overview, 0.6)),
                ..scene("switch-60", Page::Accounts, 1.0, 0.0)
            },
        ];
        for sc in scenes {
            let win_w = OPEN_W + 2.0 * MARGIN + 220.0;
            // Measure the open height first.
            let probe = Offscreen::new(&f, (8, 8), 96.0)?;
            let logos = crate::logos::bitmaps(&probe.dc, &logo_src);
            fn view<'a>(
                state: &'a StateDto,
                page: Page,
                usage: &'a UsageReport,
                prefs: &'a Prefs,
                logos: &'a HashMap<Provider, ID2D1Bitmap>,
            ) -> View<'a> {
                View {
                    state,
                    page,
                    usage: Some(usage),
                    range: 1,
                    group: 1,
                    prefs,
                    autostart: false,
                    logos,
                    mouse: None,
                    pressed: None,
                    time: 0.4,
                    now: Utc::now(),
                    scroll: 0.0,
                    motion: None,
                }
            }
            let open_h = {
                let mut c = Canvas::new(&probe.dc, &f, &mut text, true)?;
                paint::expanded_height(
                    &mut c,
                    &view(&state, sc.page, &usage, &prefs, &logos),
                    OPEN_W,
                )
                .min(sc.max_h)
            };
            let reset_mouse = sc.reset_hover.and_then(|index| {
                let mut c = Canvas::new(&probe.dc, &f, &mut text, true).ok()?;
                let mut hits = Vec::new();
                let mut v = view(&state, sc.page, &usage, &prefs, &logos);
                v.scroll = sc.scroll;
                paint::expanded(&mut c, &v, &mut hits, OPEN_W, open_h);
                let mut tips = hits.iter().filter(|h| matches!(h.action, Action::Tooltip(_)));
                let hit = if sc.name == "reset-codex" {
                    tips.find(|h| matches!(&h.action, Action::Tooltip(t) if t.contains("Banked reset")))
                } else { tips.nth(index) };
                hit.map(|h| (h.r.cx(), h.r.cy()))
            });
            let g = geo_for(CLOSED, sc.reveal, sc.peek, open_h, open_h, win_w, false);
            let canvas_h = g.h.max(open_h * sc.reveal) + MARGIN + 60.0;
            let px = (
                (win_w * scale).ceil() as u32,
                (canvas_h * scale).ceil() as u32,
            );
            let off = Offscreen::new(&f, px, 96.0 * scale)?;
            let logos = crate::logos::bitmaps(&off.dc, &logo_src);
            let (name, page) = (sc.name, sc.page);
            let peek = Peek::from_notification("Claude work", "5-hour limit 82% used");
            let sp = ShadowSprite::new(&off.dc, &f, &mut text, OPEN_R, 26.0).ok();
            let switch = match sc.from {
                Some((from, p)) => {
                    let old_h = {
                        let mut c = Canvas::new(&probe.dc, &f, &mut text, true)?;
                        paint::expanded_height(
                            &mut c,
                            &view(&state, from, &usage, &prefs, &logos),
                            OPEN_W,
                        )
                        .min(sc.max_h)
                    };
                    let mut shot = |pg: Page, h: f32| {
                        still(&off.dc, (OPEN_W, h), |dc| {
                            let mut c = Canvas::new(dc, &f, &mut text, false)?;
                            paint::expanded(
                                &mut c,
                                &view(&state, pg, &usage, &prefs, &logos),
                                &mut Vec::new(),
                                OPEN_W,
                                h,
                            );
                            Ok(())
                        })
                    };
                    let old = shot(from, old_h)?;
                    let new = shot(sc.page, open_h)?;
                    Some((old, new, p, old_h))
                }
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
                compose(
                    &mut c,
                    &g,
                    &View {
                        scroll: sc.scroll,
                        motion: None,
                        mouse: sc
                            .footer_hover
                            .then_some((OPEN_W / 2.0 - 20.0, g.h - paint::FOOTER_H / 2.0 - 2.0)).or(reset_mouse),
                        ..view(&state, page, &usage, &prefs, &logos)
                    },
                    Some(&peek),
                    tone,
                    Layers {
                        shadow: sp.as_ref(),
                        cached: switch.as_ref().map(|s| &s.1),
                        outgoing: switch.as_ref().map(|s| (&s.0, s.2, s.3, PAGE_SLIDE)),
                    },
                );
                unsafe { off.dc.EndDraw(None, None)? };
            }
            off.save_png(&f, &dir.join(format!("{name}@{scale}x.png")))?;
        }
    }
    Ok(())
}

/// Draw into a fresh bitmap compatible with `dc`, for snapshot layers.
fn still(
    dc: &ID2D1DeviceContext,
    size: (f32, f32),
    draw: impl FnOnce(&ID2D1DeviceContext) -> Result<()>,
) -> Result<ID2D1Bitmap> {
    unsafe {
        let rt = dc.CreateCompatibleRenderTarget(
            Some(&D2D_SIZE_F {
                width: size.0,
                height: size.1,
            }),
            None,
            None,
            D2D1_COMPATIBLE_RENDER_TARGET_OPTIONS_NONE,
        )?;
        let inner: ID2D1DeviceContext = rt.cast()?;
        inner.BeginDraw();
        inner.Clear(Some(&D2D1_COLOR_F::default()));
        let drawn = draw(&inner);
        inner.EndDraw(None, None)?;
        drawn?;
        rt.GetBitmap()
    }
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
