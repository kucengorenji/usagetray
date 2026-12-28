//! Everything the notch shows, drawn immediate-mode: each frame lays out, draws, and
//! records click targets in one pass. Coordinates are DIPs from the panel's top-left.
//!
//! The pages follow the macOS notch (`apps/macos/UsageTray/Notch`): Home is a ring per
//! account, Music is what plays, Usage is every account and limit as cards packed into
//! columns. Report (tokens and cost) and Settings are the Windows app's own.

use std::collections::HashMap;

use chrono::{DateTime, Local, Utc};
use usagetray_core::fmt as format;
use usagetray_core::model::{Provider, WindowKind};
use usagetray_core::pricing::{format_cost, CostMode, ESTIMATE_LABEL};
use usagetray_core::state::{
    account_names, interval_short_label, AccountDto, AccountNames, FoundDto, Freshness, WindowDto,
    REFRESH_CHOICES,
};
use usagetray_core::{StateDto, UsageReport};
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap;

use crate::gfx::{Align, Canvas, Color, Font, Rect};
use crate::media::{self, NowPlaying, Repeat};
use crate::prefs::Prefs;

pub mod theme {
    use crate::gfx::Color;
    pub const BG: Color = Color(0.0, 0.0, 0.0, 1.0);
    pub const TEXT: Color = Color(0.961, 0.961, 0.969, 1.0);
    pub const TEXT2: Color = Color(0.922, 0.922, 0.961, 0.62);
    pub const TEXT3: Color = Color(0.922, 0.922, 0.961, 0.40);
    pub const CARD: Color = Color(1.0, 1.0, 1.0, 0.065);
    pub const HOVER: Color = Color(1.0, 1.0, 1.0, 0.10);
    pub const SEP: Color = Color(1.0, 1.0, 1.0, 0.08);
    pub const GREEN: Color = Color::hex(0x30D158);
    pub const ORANGE: Color = Color::hex(0xFF9F0A);
    pub const RED: Color = Color::hex(0xFF453A);
    pub const ACCENT: Color = Color::hex(0x0A84FF);
    pub const RESET: Color = Color::hex(0xBF5AF2);
}

use theme::*;

pub const PAD: f32 = 20.0;
pub const HEADER_H: f32 = 50.0;
pub const FOOTER_H: f32 = 14.0;
/// The widest page; the window is sized for it.
pub const MAX_W: f32 = 780.0;
/// No page is narrower: the header and the page bar need the room.
pub const MIN_W: f32 = 460.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Page {
    Home,
    Music,
    Usage,
    Report,
    Settings,
}

impl Page {
    pub const ALL: [Page; 5] = [
        Page::Home,
        Page::Music,
        Page::Usage,
        Page::Report,
        Page::Settings,
    ];

    fn icon(self) -> &'static str {
        match self {
            Page::Home => "\u{E80F}",
            Page::Music => "\u{EC4F}",
            Page::Usage => "\u{EC4A}",
            Page::Report => "\u{E9D2}",
            Page::Settings => "\u{E713}",
        }
    }

    fn name(self) -> &'static str {
        match self {
            Page::Home => "Home",
            Page::Music => "Music",
            Page::Usage => "Usage",
            Page::Report => "Report",
            Page::Settings => "Settings",
        }
    }
}

/// The pages in the page bar: Music only while Now Playing is on.
pub fn pages(now_playing: bool) -> Vec<Page> {
    Page::ALL
        .into_iter()
        .filter(|p| now_playing || *p != Page::Music)
        .collect()
}

pub const RANGES: [&str; 5] = ["24h", "7d", "30d", "90d", "all"];
pub const GROUPS: [&str; 4] = ["provider", "model", "agent", "device"];
pub const MODES: [CostMode; 4] = [
    CostMode::Usd,
    CostMode::Credits,
    CostMode::Idr,
    CostMode::Tokens,
];

#[derive(Clone, Debug, PartialEq)]
pub enum Action {
    /// A region that only highlights under the pointer.
    Hover,
    Page(Page),
    Refresh,
    Range(usize),
    Group(usize),
    Mode(usize),
    Notifications,
    Autostart,
    HideFullscreen,
    Minimal,
    Glass,
    NowPlaying,
    LiveVisualizer,
    RefreshInterval(usize),
    OpenDataDir,
    Quit,
    PlayPause,
    Next,
    Prev,
    /// The scrubber: where along it is read from the pointer while it is held.
    Seek,
    Shuffle,
    Repeat,
    ToggleQueue,
    PlayQueue(usize),
    /// Bring the app that plays to the front.
    OpenPlayer,
    /// Open a local file (global rules / agent rules) and show a tooltip on hover.
    OpenFile {
        path: String,
        tooltip: String,
    },
    /// Shows its text in a tooltip under the pointer; a click does nothing.
    Tooltip(String),
}

#[derive(Clone, Debug)]
pub struct Hit {
    pub r: Rect,
    pub action: Action,
}

/// A short message that drops out of the notch: a limit crossing 80% or 95%, or a reset.
#[derive(Clone, Debug, PartialEq)]
pub struct Peek {
    pub provider: Option<Provider>,
    pub title: String,
    pub body: String,
    pub left: Option<f64>,
}

impl Peek {
    /// Core notifications read `Claude ops` / `5-hour limit 82% used` or `… limit has reset`.
    pub fn from_notification(title: &str, body: &str) -> Self {
        let provider = Provider::ALL
            .into_iter()
            .find(|p| title.starts_with(p.name()));
        let left = body
            .split_whitespace()
            .find_map(|w| w.strip_suffix('%').and_then(|n| n.parse::<f64>().ok()))
            .map(|used| 100.0 - used)
            .or_else(|| body.ends_with("has reset").then_some(100.0));
        Peek {
            provider,
            title: title.into(),
            body: body.into(),
            left,
        }
    }
}

/// What is playing, ready to draw.
#[derive(Clone)]
pub struct MediaView<'a> {
    pub np: &'a NowPlaying,
    pub art: Option<&'a ID2D1Bitmap>,
    pub icon: Option<&'a ID2D1Bitmap>,
    pub accent: Color,
    /// The visualizer's bars, 0–1.
    pub bars: [f32; crate::audio::BARS],
    /// Where the scrubber is held, 0–1, while it is dragged.
    pub scrub: Option<f32>,
}

#[derive(Clone)]
pub struct View<'a> {
    pub state: &'a StateDto,
    pub page: Page,
    pub pages: &'a [Page],
    pub usage: Option<&'a UsageReport>,
    pub range: usize,
    pub group: usize,
    pub prefs: &'a Prefs,
    pub autostart: bool,
    pub logos: &'a HashMap<Provider, ID2D1Bitmap>,
    pub media: Option<MediaView<'a>>,
    pub queue_open: bool,
    /// Each account's rings as drawn right now (percent left, inner and outer), so they
    /// glide to a new value instead of jumping.
    pub rings: &'a HashMap<String, [f32; 2]>,
    /// Pointer position in panel coordinates.
    pub mouse: Option<(f32, f32)>,
    pub pressed: Option<&'a Action>,
    pub time: f32,
    pub now: DateTime<Utc>,
    pub scroll: f32,
}

impl View<'_> {
    fn over(&self, r: Rect) -> bool {
        self.mouse.is_some_and(|(x, y)| r.contains(x, y))
    }

    /// The same view with the pointer in a frame that starts at (`ox`, `oy`), scaled `s`.
    pub fn local(&self, ox: f32, oy: f32, s: f32) -> Self {
        View {
            mouse: self.mouse.map(|(x, y)| ((x - ox) / s, (y - oy) / s)),
            ..self.clone()
        }
    }
}

pub fn tone(left: f64) -> Color {
    if left >= 50.0 {
        GREEN
    } else if left >= 20.0 {
        ORANGE
    } else {
        RED
    }
}

pub fn provider_color(p: Provider) -> Color {
    match p {
        Provider::Claude => Color::hex(0xD97757),
        Provider::Codex => Color::hex(0x64D2FF),
        Provider::Antigravity => Color::hex(0xBF5AF2),
        Provider::Grok => Color::hex(0x5E5CE6),
        Provider::Cursor => Color::hex(0x98989D),
    }
}

fn logo(c: &mut Canvas, v: &View, p: Provider, cx: f32, cy: f32, size: f32) {
    match v.logos.get(&p) {
        // Trimmed to what they draw (see `logos`), on one rounded square, so every
        // provider's mark has the same size and corners.
        Some(b) => c.image_rrect(
            b,
            Rect::new(cx - size / 2.0, cy - size / 2.0, size, size),
            size * 0.24,
        ),
        None => {
            c.fill_rrect(
                Rect::new(cx - size / 2.0, cy - size / 2.0, size, size),
                size * 0.28,
                provider_color(p).alpha(0.22),
            );
            let letter = &p.name()[..1];
            c.text(
                letter,
                Font::semibold(size * 0.55),
                cx - size / 2.0,
                cy,
                size,
                provider_color(p),
                Align::Center,
            );
        }
    }
}

fn spinner(c: &mut Canvas, v: &View, cx: f32, cy: f32, r: f32, col: Color) {
    c.ring(cx, cy, r, col.alpha(0.18), 1.8);
    let start = (v.time * 1.15).fract();
    c.arc(cx, cy, r, start, 0.3, col, 1.8);
}

/// Left-percent gauge: a track ring and an arc of what is left.
fn gauge(c: &mut Canvas, cx: f32, cy: f32, r: f32, left: Option<f64>, width: f32) {
    c.ring(cx, cy, r, Color::white(0.16), width);
    if let Some(l) = left {
        c.arc(cx, cy, r, 0.0, (l / 100.0) as f32, tone(l), width);
    }
}

fn icon_button(
    c: &mut Canvas,
    v: &View,
    hits: &mut Vec<Hit>,
    r: Rect,
    glyph: &str,
    action: Action,
    spin: bool,
) {
    let hot = v.over(r);
    if hot {
        c.fill_rrect(r, r.h / 2.0, HOVER);
    }
    if spin {
        spinner(c, v, r.cx(), r.cy(), r.h * 0.26, TEXT);
    } else {
        c.text(
            glyph,
            Font::icons(r.h * 0.46),
            r.x,
            r.cy(),
            r.w,
            if hot { TEXT } else { TEXT2 },
            Align::Center,
        );
    }
    hits.push(Hit { r, action });
}

#[allow(clippy::too_many_arguments)]
fn pill_button(
    c: &mut Canvas,
    v: &View,
    hits: &mut Vec<Hit>,
    x: f32,
    cy: f32,
    label: &str,
    action: Action,
    accent: bool,
) -> f32 {
    let font = Font::semibold(11.0);
    let (tw, _) = c.measure(label, font);
    let r = Rect::new(x, cy - 11.0, tw + 20.0, 22.0);
    let hot = v.over(r);
    let pressed = v.pressed == Some(&action) && hot;
    let base = if accent { ACCENT } else { Color::white(0.12) };
    c.fill_rrect(
        r,
        11.0,
        if pressed {
            base.alpha(0.7)
        } else if hot {
            base.mix(Color::white(1.0), 0.12)
        } else {
            base
        },
    );
    c.text(label, font, r.x, cy, r.w, TEXT, Align::Center);
    hits.push(Hit { r, action });
    r.w
}

fn segmented(
    c: &mut Canvas,
    v: &View,
    hits: &mut Vec<Hit>,
    r: Rect,
    labels: &[String],
    selected: usize,
    action: impl Fn(usize) -> Action,
) {
    c.fill_rrect(r, 8.0, Color::white(0.07));
    let n = labels.len().max(1) as f32;
    let w = (r.w - 4.0) / n;
    for (i, l) in labels.iter().enumerate() {
        let seg = Rect::new(r.x + 2.0 + i as f32 * w, r.y + 2.0, w, r.h - 4.0);
        if i == selected {
            c.fill_rrect(seg, 6.0, Color::white(0.17));
        } else if v.over(seg) {
            c.fill_rrect(seg, 6.0, Color::white(0.06));
        }
        let col = if i == selected { TEXT } else { TEXT2 };
        c.text(
            l,
            Font::text(12.5),
            seg.x + 4.0,
            seg.cy(),
            seg.w - 8.0,
            col,
            Align::Center,
        );
        hits.push(Hit {
            r: seg,
            action: action(i),
        });
    }
}

fn switch(c: &mut Canvas, x: f32, cy: f32, on: bool) {
    let r = Rect::new(x, cy - 10.0, 34.0, 20.0);
    c.fill_rrect(r, 10.0, if on { GREEN } else { Color::white(0.18) });
    let kx = if on { r.right() - 10.0 } else { r.x + 10.0 };
    c.circle(kx, cy, 8.0, Color::white(1.0));
}

// ---------------------------------------------------------------------------------------
// Closed notch, peek, minimal line.

pub fn collapsed(c: &mut Canvas, v: &View, w: f32, h: f32) {
    let s = v.state;
    let cy = h / 2.0;
    let alerts = alerting_accounts(&s.accounts);
    if !alerts.is_empty() {
        let mut x = 16.0;
        for (acc, _, alert) in alerts.iter().take(2) {
            logo(c, v, acc.provider, x + 7.0, cy, 14.0);
            draw_alert_badge(c, x + 14.5, cy + 4.0, 5.5, *alert);
            x += 24.0;
        }
        if alerts.len() > 2 {
            c.text(
                &format!("+{}", alerts.len() - 2),
                Font::display(11.0, 600),
                x,
                cy,
                24.0,
                TEXT2,
                Align::Left,
            );
        }
    } else if s.refreshing || s.last_refresh.is_none() {
        spinner(c, v, 22.0, cy, 6.5, TEXT2);
    } else {
        let left = s.lowest.as_ref().map(|l| l.percent_left);
        gauge(c, 22.0, cy, 7.0, left, 2.4);
    }
    // One bar per account, height = percent left; they ripple while a refresh runs.
    let accounts: Vec<&AccountDto> = s.accounts.iter().take(7).collect();
    let n = accounts.len().max(if s.refreshing { 5 } else { 0 });
    let (bw, gap, bh) = (3.0, 3.5, 14.0);
    let mut x = w - 18.0 - n as f32 * (bw + gap) + gap;
    for i in 0..n {
        let track = Rect::new(x, cy - bh / 2.0, bw, bh);
        c.fill_rrect(track, 1.5, Color::white(0.14));
        let (frac, col) = match accounts.get(i) {
            _ if s.refreshing => {
                let t = v.time * 5.2 + i as f32 * 0.85;
                (0.3 + 0.7 * t.sin().abs(), Color::white(0.85))
            }
            Some(a) => {
                let l = a.left_percent.unwrap_or(0.0);
                ((l / 100.0).clamp(0.08, 1.0) as f32, tone(l))
            }
            None => (0.0, Color::white(0.0)),
        };
        let fh = bh * frac;
        c.fill_rrect(Rect::new(x, track.bottom() - fh, bw, fh), 1.5, col);
        x += bw + gap;
    }
}

pub fn peek(c: &mut Canvas, v: &View, p: &Peek, w: f32, h: f32) {
    let cy = h / 2.0 + 2.0;
    match p.provider {
        Some(pr) => logo(c, v, pr, 36.0, cy, 30.0),
        None => gauge(c, 36.0, cy, 12.0, p.left, 3.0),
    }
    let text_w = w - 60.0 - 120.0;
    c.text(
        &p.title,
        Font::semibold(13.5),
        62.0,
        cy - 9.0,
        text_w,
        TEXT,
        Align::Left,
    );
    c.text(
        &p.body,
        Font::text(12.0),
        62.0,
        cy + 10.0,
        text_w,
        TEXT2,
        Align::Left,
    );
    if let Some(l) = p.left {
        let right = w - 22.0;
        c.text(
            &format!("{l:.0}%"),
            Font::display(26.0, 600),
            right - 110.0,
            cy - 7.0,
            110.0,
            tone(l),
            Align::Right,
        );
        c.text(
            "left",
            Font::text(11.0),
            right - 110.0,
            cy + 16.0,
            110.0,
            TEXT3,
            Align::Right,
        );
    }
}

/// What plays, either side of the closed notch: the cover on the left, the bars on the
/// right (macOS's music wings). `x0` and `w` are the whole shape; `a` fades them.
pub fn wings(c: &mut Canvas, m: &MediaView, x0: f32, w: f32, h: f32, a: f32) {
    let base = c.opacity;
    c.opacity = base * a;
    let cy = h / 2.0;
    let side = 22.0;
    // Paused, the cover steps back: smaller and dimmer.
    let (k, dim) = if m.np.playing {
        (1.0, 1.0)
    } else {
        (0.85, 0.6)
    };
    let s = side * k;
    let r = Rect::new(x0 + 9.0 + (side - s) / 2.0, cy - s / 2.0, s, s);
    c.opacity = base * a * dim;
    match m.art {
        Some(b) => c.image_rrect(b, r, 6.0 * k),
        None => {
            c.fill_rrect(r, 6.0 * k, Color::white(0.12));
            c.text(
                "\u{EC4F}",
                Font::icons(11.0),
                r.x,
                r.cy(),
                r.w,
                TEXT2,
                Align::Center,
            );
        }
    }
    c.opacity = base * a;
    bars(c, m, x0 + w - 9.0 - bars_w(2.5, 2.0), cy, 2.5, 2.0, 14.0);
    c.opacity = base;
}

fn bars_w(bw: f32, gap: f32) -> f32 {
    let n = crate::audio::BARS as f32;
    n * bw + (n - 1.0) * gap
}

/// The visualizer: bars standing on a common middle line, in the cover's colour,
/// lighter toward their tips. Flat while paused.
fn bars(c: &mut Canvas, m: &MediaView, x: f32, cy: f32, bw: f32, gap: f32, max_h: f32) {
    let top = m.accent.mix(Color::white(1.0), 0.45);
    for (i, v) in m.bars.iter().enumerate() {
        let h = if m.np.playing {
            (max_h * 0.22 + max_h * 0.78 * v.clamp(0.0, 1.0)).max(2.0)
        } else {
            2.0
        };
        let r = Rect::new(x + i as f32 * (bw + gap), cy - h / 2.0, bw, h);
        c.fill_rrect_vgradient(r, bw / 2.0, top, m.accent);
    }
}

// ---------------------------------------------------------------------------------------
// Open notch: header, page, footer.

/// How wide the open notch is on this view's page.
pub fn page_width(c: &mut Canvas, v: &View) -> f32 {
    let w = match v.page {
        Page::Home => home_width(gauges(&v.state.accounts).len()),
        Page::Music => 520.0,
        Page::Usage => {
            let cols = usage_plan(c, v, MAX_W - 2.0 * PAD).1.max(1);
            cols as f32 * CARD_W + (cols - 1) as f32 * CARD_GAP + 2.0 * PAD
        }
        Page::Report | Page::Settings => MAX_W,
    };
    w.clamp(MIN_W, MAX_W)
}

/// Natural height of the open notch for this view, for the open animation's target.
pub fn expanded_height(c: &mut Canvas, v: &View, w: f32) -> f32 {
    let dry = c.dry;
    c.dry = true;
    let mut hits = Vec::new();
    let content = page(c, v, &mut hits, w, 0.0);
    c.dry = dry;
    HEADER_H + content + FOOTER_H + 6.0
}

/// The page of the open notch, laid out for height `h`, below the header's band. The
/// header (including the centered page bar) is drawn separately so it stays put while
/// pages slide past. Returns the content height of the current page (for scrolling).
pub fn expanded(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, w: f32, h: f32) -> f32 {
    let area = Rect::new(0.0, HEADER_H, w, h - HEADER_H - FOOTER_H);
    c.clip(area);
    let content = page(c, v, hits, w, area.y - v.scroll);
    c.unclip();
    // Hits scrolled out of view must not fire.
    hits.retain(|hit| hit.r.y >= area.y - 1.0 && hit.r.y < area.bottom());
    // Content scrolled under the header or below the view fades out instead of being cut.
    if v.scroll > 0.5 && !v.prefs.glass {
        let faded = std::mem::replace(&mut c.opacity, 1.0);
        c.fill_vgradient(Rect::new(0.0, area.y, w, 14.0), BG, BG.alpha(0.0));
        c.opacity = faded;
    }
    if content > area.h + v.scroll + 0.5 && !v.prefs.glass {
        let faded = std::mem::replace(&mut c.opacity, 1.0);
        c.fill_vgradient(
            Rect::new(0.0, area.bottom() - 14.0, w, 14.0),
            BG.alpha(0.0),
            BG,
        );
        c.opacity = faded;
    }
    if content > area.h + 1.0 {
        let frac = area.h / content;
        let th = (area.h * frac).max(24.0);
        let ty = area.y + (area.h - th) * (v.scroll / (content - area.h)).clamp(0.0, 1.0);
        c.fill_rrect(Rect::new(w - 6.0, ty, 3.0, th), 1.5, Color::white(0.22));
    }
    content
}

/// The tooltip of the target under the pointer, if it has one, kept inside `bounds`.
/// `hits` and the pointer are in the same coordinates as `bounds`.
pub fn tooltip(c: &mut Canvas, hits: &[Hit], mouse: Option<(f32, f32)>, bounds: Rect) {
    let Some((mx, my)) = mouse else { return };
    let Some(text) = hits.iter().rev().find_map(|h| match &h.action {
        Action::Tooltip(t) if h.r.contains(mx, my) => Some((t.as_str(), h.r)),
        Action::OpenFile { tooltip, .. } if !tooltip.is_empty() && h.r.contains(mx, my) => {
            Some((tooltip.as_str(), h.r))
        }
        _ => None,
    }) else {
        return;
    };
    let (text, anchor) = text;
    let font = Font::text(11.5).num();
    let lines: Vec<&str> = text.lines().collect();
    let w = (lines
        .iter()
        .map(|l| c.measure(l, font).0)
        .fold(0.0, f32::max)
        + 20.0)
        .min(bounds.w - 16.0);
    let lh = 17.0;
    let h = lines.len() as f32 * lh + 12.0;
    let mut x = (anchor.right() - w).max(bounds.x + 8.0);
    x = x.min(bounds.right() - w - 8.0);
    let mut y = anchor.bottom() + 6.0;
    if y + h > bounds.bottom() - 4.0 {
        y = anchor.y - h - 6.0;
    }
    let r = Rect::new(x, y, w, h);
    c.fill_rrect(r.inset(-1.0, -1.0), 9.0, Color(0.0, 0.0, 0.0, 0.55));
    c.fill_rrect(r, 8.0, Color::hex(0x2C2C30));
    c.stroke_rrect(r, 8.0, Color::white(0.12), 0.75);
    for (i, l) in lines.iter().enumerate() {
        c.text(
            l,
            font,
            r.x + 10.0,
            r.y + 6.0 + lh * (i as f32 + 0.5),
            w - 20.0,
            TEXT,
            Align::Left,
        );
    }
}

pub fn header(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, w: f32) {
    let s = v.state;
    let cy = 25.0;

    // Centered icon-only page switcher pinned at the top-center of the notch.
    let idx = v.pages.iter().position(|p| *p == v.page).unwrap_or(0);
    let n = v.pages.len();
    let (btn_w, btn_h, gap, pad) = (32.0, 24.0, 3.0, 3.0);
    let track_w = n as f32 * btn_w + n.saturating_sub(1) as f32 * gap + 2.0 * pad;
    let track = Rect::new(
        (w - track_w) / 2.0,
        cy - (btn_h + 2.0 * pad) / 2.0,
        track_w,
        btn_h + 2.0 * pad,
    );
    c.fill_rrect(track, track.h / 2.0, Color::white(0.06));
    c.stroke_rrect(track, track.h / 2.0, Color::white(0.08), 0.75);
    let icon_font = Font::icons(13.0);
    for (i, p) in v.pages.iter().enumerate() {
        let r = Rect::new(
            track.x + pad + i as f32 * (btn_w + gap),
            cy - btn_h / 2.0,
            btn_w,
            btn_h,
        );
        let hot = v.over(r);
        let action = Action::Page(*p);
        let pressed = hot && v.pressed == Some(&action);
        if i == idx {
            c.fill_rrect(
                r,
                r.h / 2.0,
                Color::white(if pressed { 0.24 } else { 0.20 }),
            );
            c.stroke_rrect(r, r.h / 2.0, Color::white(0.14), 0.75);
        } else if hot {
            c.fill_rrect(
                r,
                r.h / 2.0,
                Color::white(if pressed { 0.14 } else { 0.10 }),
            );
        }
        let col = if i == idx || hot { TEXT } else { TEXT2 };
        c.text(p.icon(), icon_font, r.x, r.cy(), r.w, col, Align::Center);
        hits.push(Hit { r, action });
    }

    let nav_left = track.x - 10.0;
    let nav_right = track.right() + 10.0;

    let names = account_names(&s.accounts);
    let mut x = PAD;
    let alerts = alerting_accounts(&s.accounts);
    if !alerts.is_empty() {
        let max_x = nav_left;
        let show_name = (nav_left - PAD) >= 140.0 && alerts.len() == 1;
        for (acc, win, alert) in &alerts {
            let name = names.short(acc);
            let name_w = if show_name {
                c.measure(&name, Font::semibold(11.5)).0.min(92.0)
            } else {
                0.0
            };
            let pill_w = if show_name {
                40.0 + name_w + 10.0
            } else {
                42.0
            };
            if x + pill_w > max_x && x > PAD {
                let rem = alerts.len()
                    - alerts
                        .iter()
                        .position(|(a, _, _)| a.key == acc.key)
                        .unwrap_or(0);
                let more = format!("+{rem}");
                let mw = c.measure(&more, Font::semibold(11.0)).0 + 12.0;
                if x + mw <= max_x {
                    let r = Rect::new(x, cy - 11.0, mw, 22.0);
                    c.fill_rrect(r, 11.0, Color::white(0.08));
                    c.text(
                        &more,
                        Font::semibold(11.0),
                        r.x,
                        cy,
                        r.w,
                        TEXT2,
                        Align::Center,
                    );
                }
                break;
            }
            let pill = Rect::new(x, cy - 12.0, pill_w, 24.0);
            let hot = v.over(pill);
            c.fill_rrect(
                pill,
                12.0,
                alert.color().alpha(if hot { 0.22 } else { 0.14 }),
            );
            c.stroke_rrect(pill, 12.0, alert.color().alpha(0.36), 0.75);
            logo(c, v, acc.provider, pill.x + 13.0, cy, 14.0);
            c.text(
                alert.glyph(),
                Font::icons(12.0),
                pill.x + 22.0,
                cy,
                14.0,
                alert.color(),
                Align::Center,
            );
            if show_name {
                c.text(
                    &name,
                    Font::semibold(11.5),
                    pill.x + 38.0,
                    cy,
                    name_w + 2.0,
                    TEXT,
                    Align::Left,
                );
            }
            hits.push(Hit {
                r: pill,
                action: Action::Tooltip(format!(
                    "{} {} · {}: {:.0}% left ({})",
                    acc.provider.name(),
                    name,
                    win.label,
                    win.left_percent,
                    alert.label()
                )),
            });
            x += pill.w + 6.0;
        }
    } else if s.accounts.is_empty() && (s.refreshing || s.last_refresh.is_none()) {
        spinner(c, v, x + 8.0, cy, 7.0, ACCENT);
        x += 24.0;
        c.text(
            "Reading your accounts…",
            Font::semibold(13.0),
            x,
            cy,
            (nav_left - x).max(0.0),
            TEXT,
            Align::Left,
        );
    } else {
        c.text(
            v.page.icon(),
            Font::icons(13.0),
            x,
            cy,
            18.0,
            TEXT2,
            Align::Left,
        );
        x += 22.0;
        c.text(
            v.page.name(),
            Font::semibold(13.5),
            x,
            cy,
            (nav_left - x).max(0.0),
            TEXT,
            Align::Left,
        );
    }

    let btn = Rect::new(w - PAD - 30.0, cy - 15.0, 30.0, 30.0);
    icon_button(c, v, hits, btn, "\u{E72C}", Action::Refresh, s.refreshing);
    let mut right = btn.x - 4.0;
    if v.page == Page::Usage
        && (!s.global_rules.checks.is_empty() || s.global_rules.canonical_path.is_some())
    {
        let rbtn = Rect::new(right - 30.0, cy - 15.0, 30.0, 30.0);
        let hot = v.over(rbtn);
        if hot {
            c.fill_rrect(rbtn, rbtn.h / 2.0, HOVER);
        }
        let col = if s.global_rules.all_linked {
            if hot {
                TEXT
            } else {
                TEXT2
            }
        } else {
            ORANGE
        };
        c.text(
            "\u{E71B}",
            Font::icons(13.5),
            rbtn.x,
            rbtn.cy(),
            rbtn.w,
            col,
            Align::Center,
        );
        let dot_col = if s.global_rules.all_linked {
            GREEN
        } else {
            ORANGE
        };
        c.circle(rbtn.right() - 7.0, rbtn.bottom() - 7.0, 3.0, dot_col);
        let tip = global_rules_tooltip(&s.global_rules);
        let action = match &s.global_rules.canonical_path {
            Some(path) => Action::OpenFile {
                path: path.clone(),
                tooltip: tip,
            },
            None => Action::Tooltip(tip),
        };
        hits.push(Hit { r: rbtn, action });
        right = rbtn.x - 8.0;
    } else {
        right -= 4.0;
    }
    let room = (right - nav_right).max(0.0);
    let narrow = room < 150.0;
    if s.refreshing {
        if s.sync_total > 0 && !narrow {
            let pr = Rect::new(right - 56.0, cy - 1.5, 56.0, 3.0);
            c.fill_rrect(pr, 1.5, Color::white(0.14));
            let f = s.sync_done as f32 / s.sync_total as f32;
            c.fill_rrect(
                Rect::new(pr.x, pr.y, (pr.w * f).max(3.0), pr.h),
                1.5,
                ACCENT,
            );
            right = pr.x - 8.0;
        }
        let msg = if s.sync_total > 0 {
            format!(
                "Updating {} of {}",
                (s.sync_done + 1).min(s.sync_total),
                s.sync_total
            )
        } else {
            "Checking which apps run…".into()
        };
        let msg_room = (right - nav_right).max(0.0);
        c.text(
            &msg,
            Font::text(12.5).num(),
            right - msg_room,
            cy,
            msg_room,
            ACCENT,
            Align::Right,
        );
    } else {
        let mut parts = Vec::new();
        if let Some(t) = s.last_refresh {
            parts.push(format!("Updated {}", format::clock(t)));
        }
        if let Some(n) = s.next_refresh {
            if !narrow {
                parts.push(if n <= v.now {
                    "next now".into()
                } else {
                    format!("next in {}", format::until(n, v.now))
                });
            }
        }
        let quiet = ["Up to date", "Refreshing", "Demo data", "Starting", ""];
        if !quiet.contains(&s.status.as_str()) && !narrow {
            parts.push(s.status.clone());
        }
        let status_font = Font::text(12.5).num();
        let mut text = parts.join(" · ");
        if parts.len() > 1 && c.measure(&text, status_font).0 > room {
            parts.truncate(1);
            text = parts.join(" · ");
        }
        if !parts.is_empty() && c.measure(&text, status_font).0 > room {
            if let Some(t) = s.last_refresh {
                text = format::clock(t);
            }
        }
        let tw = c.text(
            &text,
            status_font,
            right - room,
            cy,
            room,
            TEXT3,
            Align::Right,
        );
        right -= tw + 10.0;
    }
    if s.demo && right - nav_right > 90.0 {
        let font = Font::semibold(10.5);
        let (tw, _) = c.measure("DEMO DATA", font);
        let r = Rect::new(right - tw - 14.0, cy - 9.0, tw + 14.0, 18.0);
        c.fill_rrect(r, 9.0, ORANGE.alpha(0.2));
        c.text("DEMO DATA", font, r.x, cy, r.w, ORANGE, Align::Center);
    }
}

fn page(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, w: f32, top: f32) -> f32 {
    let area = Rect::new(PAD, top, w - 2.0 * PAD, 0.0);
    match v.page {
        Page::Home => home(c, v, hits, area),
        Page::Music => music(c, v, hits, area),
        Page::Usage => usage_cards(c, v, hits, area),
        Page::Report => report(c, v, hits, area),
        Page::Settings => settings(c, v, hits, area),
    }
}

/// A card inside the open notch: one step lighter than the black it sits on, lit a
/// little from above, with a hairline edge (macOS `NotchCard`).
fn card_bg(c: &mut Canvas, r: Rect, radius: f32) {
    c.fill_rrect_vgradient(r, radius, Color::white(0.12), Color::white(0.05));
    let edge = Color::white(0.10);
    c.stroke_rrect(r, radius, edge, 0.75);
}

// ---------------------------------------------------------------------------------------
// Home: a ring per account.

/// A limit nearly gone (20% or less left) or used up.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Alert {
    Low,
    Exhausted,
}

impl Alert {
    fn of(left: f64) -> Option<Alert> {
        if left < 0.5 {
            Some(Alert::Exhausted)
        } else if left <= 20.0 {
            Some(Alert::Low)
        } else {
            None
        }
    }

    fn color(self) -> Color {
        match self {
            Alert::Low => ORANGE,
            Alert::Exhausted => RED,
        }
    }

    fn glyph(self) -> &'static str {
        match self {
            Alert::Low => "\u{E7BA}",
            Alert::Exhausted => "\u{EA39}",
        }
    }

    fn label(self) -> &'static str {
        match self {
            Alert::Low => "warning",
            Alert::Exhausted => "exhausted",
        }
    }
}

fn draw_alert_badge(c: &mut Canvas, cx: f32, cy: f32, radius: f32, alert: Alert) {
    c.circle(cx, cy, radius, BG);
    c.text(
        alert.glyph(),
        Font::icons(radius * 1.5),
        cx - radius,
        cy,
        radius * 2.0,
        alert.color(),
        Align::Center,
    );
}

pub fn alerting_accounts(accounts: &[AccountDto]) -> Vec<(&AccountDto, &WindowDto, Alert)> {
    let mut out: Vec<_> = accounts
        .iter()
        .filter_map(|a| {
            let win = tightest(
                a.windows
                    .iter()
                    .filter(|w| w.kind.is_primary() || is_weekly(w.kind)),
            )
            .or_else(|| tightest(a.windows.iter()))?;
            let alert = Alert::of(win.left_percent)?;
            Some((a, win, alert))
        })
        .collect();
    out.sort_by(|x, y| {
        (x.2 != Alert::Exhausted)
            .cmp(&(y.2 != Alert::Exhausted))
            .then(x.1.left_percent.total_cmp(&y.1.left_percent))
    });
    out
}

/// One account on Home: its 5-hour limit as the inner ring (the tightest limit when it
/// has none) and its tightest weekly limit as the outer one.
pub struct Gauge<'a> {
    pub account: &'a AccountDto,
    pub inner: &'a WindowDto,
    pub outer: Option<&'a WindowDto>,
    pub alert: Option<Alert>,
    /// Side limits the rings don't show (Antigravity's Argon or partner-model quotas) that
    /// are low or used up, tightest first.
    pub side: Vec<(&'a WindowDto, Alert)>,
}

impl Gauge<'_> {
    fn side_alert(&self) -> Option<Alert> {
        self.side.first().map(|(_, a)| *a)
    }

    /// Tightest of the displayed limits: what is actually left to use right now
    /// (what is left of five hours cannot outlast what remains of the week).
    #[cfg(test)]
    pub fn percent_left(&self) -> f64 {
        match self.outer {
            Some(outer) => self.inner.left_percent.min(outer.left_percent),
            None => self.inner.left_percent,
        }
    }

    /// Short age label for stale readings ("7h", "2d"), matching the macOS notch.
    pub fn stale_age(&self, now: DateTime<Utc>) -> Option<String> {
        if self.account.freshness != Freshness::Stale {
            return None;
        }
        let hours = (now - self.account.observed_at).num_hours().max(0);
        Some(if hours < 24 {
            format!("{hours}h")
        } else {
            format!("{}d", hours / 24)
        })
    }
}

/// "Gemini 4 Argon Weekly Limit: 70% used · resets in 5d 23h".
fn side_tooltip(side: &[(&WindowDto, Alert)], now: DateTime<Utc>) -> String {
    side.iter()
        .map(|(w, alert)| {
            let mut s = format!(
                "{}: {:.0}% used ({})",
                w.label,
                w.used_percent,
                alert.label()
            );
            if let Some(t) = w.resets_at.filter(|t| *t > now) {
                s.push_str(&format!(
                    " · resets in {} ({})",
                    format::until(t, now),
                    when(t, now)
                ));
            } else if w.reset_since_check {
                s.push_str(" · reset since last check");
            }
            s
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn is_weekly(k: WindowKind) -> bool {
    matches!(k, WindowKind::Weekly | WindowKind::WeeklyScoped)
}

fn tightest<'a>(it: impl Iterator<Item = &'a WindowDto>) -> Option<&'a WindowDto> {
    it.min_by(|a, b| a.left_percent.total_cmp(&b.left_percent))
}

/// Every account with a limit, in core's order.
pub fn gauges(accounts: &[AccountDto]) -> Vec<Gauge<'_>> {
    accounts
        .iter()
        .filter_map(|a| {
            let inner = tightest(a.windows.iter().filter(|w| w.kind == WindowKind::FiveHour))
                .or_else(|| tightest(a.windows.iter()))?;
            let weekly = tightest(a.windows.iter().filter(|w| is_weekly(w.kind)));
            let tightest_left = weekly
                .map(|w| w.left_percent.min(inner.left_percent))
                .unwrap_or(inner.left_percent);
            let mut side: Vec<_> = a
                .windows
                .iter()
                .filter(|w| w.kind == WindowKind::Other && !std::ptr::eq(*w, inner))
                .filter_map(|w| Some((w, Alert::of(w.left_percent)?)))
                .collect();
            side.sort_by(|x, y| x.0.left_percent.total_cmp(&y.0.left_percent));
            Some(Gauge {
                account: a,
                inner,
                outer: weekly.filter(|w| !std::ptr::eq(*w, inner)),
                alert: Alert::of(tightest_left),
                side,
            })
        })
        .collect()
}

/// What each account's rings should show, for the animation that glides them there.
pub fn ring_targets(accounts: &[AccountDto]) -> Vec<(String, [f32; 2])> {
    gauges(accounts)
        .into_iter()
        .map(|g| {
            (
                g.account.key.clone(),
                [
                    g.inner.left_percent as f32,
                    g.outer.map(|o| o.left_percent as f32).unwrap_or(0.0),
                ],
            )
        })
        .collect()
}

const CELL_W: f32 = 86.0;
const CELL_GAP: f32 = 4.0;
const CELL_H: f32 = 122.0;
const RING_D: f32 = 56.0;
const HOME_PAD: f32 = 12.0;

fn rings_per_row(n: usize) -> usize {
    let room = MAX_W - 2.0 * PAD - 2.0 * HOME_PAD + CELL_GAP;
    n.min((room / (CELL_W + CELL_GAP)) as usize).max(1)
}

fn home_width(n: usize) -> f32 {
    let per = rings_per_row(n) as f32;
    per * CELL_W + (per - 1.0) * CELL_GAP + 2.0 * HOME_PAD + 2.0 * PAD
}

fn home(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let gs = gauges(&v.state.accounts);
    let names = account_names(&v.state.accounts);
    let mut h = if gs.is_empty() {
        empty_state(c, v, area)
    } else {
        let per = rings_per_row(gs.len());
        let rows = gs.len().div_ceil(per);
        let card = Rect::new(
            area.x,
            area.y + 4.0,
            area.w,
            rows as f32 * CELL_H + 2.0 * HOME_PAD - 8.0,
        );
        card_bg(c, card, 18.0);
        for (row, chunk) in gs.chunks(per).enumerate() {
            let n = chunk.len() as f32;
            let total = n * CELL_W + (n - 1.0) * CELL_GAP;
            let mut x = card.x + (card.w - total) / 2.0;
            let y = card.y + HOME_PAD - 4.0 + row as f32 * CELL_H;
            for g in chunk {
                ring_cell(c, v, hits, g, &names, Rect::new(x, y, CELL_W, CELL_H));
                x += CELL_W + CELL_GAP;
            }
        }
        card.bottom() - area.y + 4.0
    };
    if v.prefs.now_playing {
        if let Some(m) = v.media.as_ref() {
            let bar = Rect::new(area.x, area.y + h + 4.0, area.w, 48.0);
            home_media_bar(c, v, hits, m, bar);
            h = bar.bottom() - area.y + 4.0;
        }
    }
    h
}

fn home_media_bar(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, m: &MediaView, bar: Rect) {
    card_bg(c, bar, 14.0);
    let np = m.np;
    let art = Rect::new(bar.x + 8.0, bar.y + 8.0, 32.0, 32.0);
    match m.art {
        Some(b) => c.image_rrect(b, art, 7.0),
        None => {
            c.fill_rrect(art, 7.0, Color::white(0.10));
            c.text(
                "\u{EC4F}",
                Font::icons(14.0),
                art.x,
                art.cy(),
                art.w,
                TEXT3,
                Align::Center,
            );
        }
    }
    let next_cx = bar.right() - 22.0;
    let play_cx = next_cx - 32.0;
    let prev_cx = play_cx - 32.0;
    let cy = bar.cy();
    let vis_w = bars_w(2.0, 2.0);
    let vis_x = prev_cx - 18.0 - vis_w - 8.0;
    let info_r = Rect::new(bar.x, bar.y, prev_cx - 16.0 - bar.x, bar.h);
    if v.over(info_r) {
        c.fill_rrect(info_r.inset(2.0, 2.0), 12.0, Color::white(0.04));
    }
    hits.push(Hit {
        r: info_r,
        action: Action::Page(Page::Music),
    });
    let tx = art.right() + 10.0;
    let tw = (vis_x - tx - 10.0).max(40.0);
    c.text(
        &np.title,
        Font::semibold(12.5),
        tx,
        bar.y + 16.0,
        tw,
        TEXT,
        Align::Left,
    );
    let sub = if !np.artist.is_empty() {
        np.artist.as_str()
    } else {
        np.app.as_str()
    };
    c.text(
        sub,
        Font::text(11.0),
        tx,
        bar.y + 33.0,
        tw,
        TEXT2,
        Align::Left,
    );
    bars(c, m, vis_x, cy, 2.0, 2.0, 14.0);
    media_button(
        c,
        v,
        hits,
        prev_cx,
        cy,
        14.0,
        "\u{E892}",
        Action::Prev,
        np.can_prev,
    );
    let play = if np.playing { "\u{E769}" } else { "\u{E768}" };
    media_button(c, v, hits, play_cx, cy, 16.0, play, Action::PlayPause, true);
    media_button(
        c,
        v,
        hits,
        next_cx,
        cy,
        14.0,
        "\u{E893}",
        Action::Next,
        np.can_next,
    );
}

fn ring_cell(
    c: &mut Canvas,
    v: &View,
    hits: &mut Vec<Hit>,
    g: &Gauge,
    names: &AccountNames,
    r: Rect,
) {
    let hot = v.over(r);
    if hot {
        c.fill_rrect(r.inset(2.0, 2.0), 14.0, Color::white(0.06));
    }
    hits.push(Hit {
        r,
        action: Action::Page(Page::Usage),
    });
    let shown = v.rings.get(&g.account.key).copied().unwrap_or([
        g.inner.left_percent as f32,
        g.outer.map(|o| o.left_percent as f32).unwrap_or(0.0),
    ]);
    let (cx, cy) = (r.cx(), r.y + 8.0 + RING_D / 2.0);
    let stale_age = g.stale_age(v.now);
    let is_stale = stale_age.is_some();
    let displayed_left = g.outer.map_or(shown[0], |_| shown[0].min(shown[1]));
    // The inner ring's colour is its own level, but red whenever the week is: what is
    // left of five hours can't be used past what is left of the week.
    let week_red = g.outer.is_some_and(|o| o.left_percent < 20.0);
    let dim_ring = Color::white(0.35);
    let inner_col = if is_stale {
        dim_ring
    } else if week_red {
        RED
    } else {
        tone(shown[0] as f64)
    };
    let outer_col = if is_stale {
        dim_ring
    } else {
        tone(shown[1] as f64)
    };
    let pct_col = if is_stale {
        Color::white(0.50)
    } else {
        tone(displayed_left as f64)
    };
    let logo_size = if g.outer.is_some() { 19.0 } else { 22.0 };
    match g.outer {
        Some(_) => {
            let (ow, iw, gap) = (4.0, 5.0, 3.0);
            let ro = RING_D / 2.0 - ow / 2.0;
            ring(c, cx, cy, ro, shown[1], outer_col, ow);
            let ri = ro - ow / 2.0 - gap - iw / 2.0;
            ring(c, cx, cy, ri, shown[0], inner_col, iw);
        }
        None => ring(c, cx, cy, RING_D / 2.0 - 3.0, shown[0], inner_col, 6.0),
    }
    logo(c, v, g.account.provider, cx, cy, logo_size);
    let badges = format::reset_badges(g.account, v.now);
    let grant_count: u64 = badges.iter().map(|b| b.count).sum();
    if grant_count > 0 {
        let br = Rect::new(cx - RING_D / 2.0 - 4.0, cy - RING_D / 2.0 - 2.0, 24.0, 15.0);
        c.fill_rrect(br.inset(-1.0, -1.0), 8.5, BG);
        c.fill_rrect(br, 7.5, RESET.alpha(0.28));
        c.stroke_rrect(br, 7.5, RESET.alpha(0.55), 0.75);
        c.text(
            &format!("↻{grant_count}"),
            Font::semibold(9.5).num(),
            br.x,
            br.cy(),
            br.w,
            RESET.mix(TEXT, 0.65),
            Align::Center,
        );
        let tip = badges
            .iter()
            .map(|b| b.tooltip.as_str())
            .collect::<Vec<_>>()
            .join("\n");
        hits.push(Hit {
            r: br,
            action: Action::Tooltip(tip),
        });
    }
    if let Some(alert) = g.alert {
        let (ax, ay) = (cx + RING_D / 2.0 - 2.0, cy - RING_D / 2.0 + 3.0);
        draw_alert_badge(c, ax, ay, 8.0, alert);
    }
    if let Some(alert) = g.side_alert() {
        let (ax, ay) = (cx + RING_D / 2.0 - 2.0, cy + RING_D / 2.0 - 3.0);
        draw_alert_badge(c, ax, ay, 7.0, alert);
        hits.push(Hit {
            r: Rect::new(ax - 9.0, ay - 9.0, 18.0, 18.0),
            action: Action::Tooltip(side_tooltip(&g.side, v.now)),
        });
    }
    let ty = cy + RING_D / 2.0 + 13.0;
    let pct = format!("{:.0}%", displayed_left.round());
    let pct_font = Font::display(15.0, 700);
    if let Some(age) = &stale_age {
        let age_font = Font::semibold(9.5).num();
        let pw = c.measure(&pct, pct_font).0;
        let aw = c.measure(age, age_font).0;
        let gap = 3.0;
        let x0 = r.cx() - (pw + gap + aw) / 2.0;
        c.text(&pct, pct_font, x0, ty, pw + 2.0, pct_col, Align::Left);
        c.text(
            age,
            age_font,
            x0 + pw + gap,
            ty + 1.5,
            aw + 2.0,
            ORANGE,
            Align::Left,
        );
    } else {
        c.text(&pct, pct_font, r.x, ty, r.w, pct_col, Align::Center);
    }
    c.text(
        &names.short(g.account),
        Font::text(11.0),
        r.x + 4.0,
        ty + 17.0,
        r.w - 8.0,
        if hot { TEXT2 } else { TEXT3 },
        Align::Center,
    );
    if let Some(cd) = countdown(g.inner, v.now) {
        let font = Font::semibold(9.5).num();
        let pw = (c.measure(&cd, font).0 + 10.0).min(r.w - 6.0);
        let pill = Rect::new(r.cx() - pw / 2.0, ty + 26.0, pw, 15.0);
        if g.inner.reset_since_check {
            c.fill_rrect(pill, 7.5, RESET.alpha(0.24));
            c.text(
                &cd,
                font,
                pill.x,
                pill.cy(),
                pill.w,
                RESET.mix(TEXT, 0.6),
                Align::Center,
            );
        } else {
            c.fill_rrect(pill, 7.5, Color::white(0.08));
            c.text(&cd, font, pill.x, pill.cy(), pill.w, TEXT2, Align::Center);
        }
    }
}

/// What is left, filled clockwise from the top over a dim track, with a soft glow.
fn ring(c: &mut Canvas, cx: f32, cy: f32, r: f32, left: f32, col: Color, width: f32) {
    let frac = (left / 100.0).clamp(0.0, 1.0);
    c.ring(cx, cy, r, Color::white(0.10), width);
    c.arc(cx, cy, r, 0.0, frac, col.alpha(0.22), width + 4.0);
    c.arc(cx, cy, r, 0.0, frac, col, width);
}

// ---------------------------------------------------------------------------------------
// Music: what plays, and its controls.

fn music(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let Some(m) = v.media.as_ref() else {
        let r = Rect::new(area.x, area.y + 6.0, area.w, 84.0);
        let tile = Rect::new(r.x + 10.0, r.y + 10.0, 64.0, 64.0);
        c.fill_rrect(tile, 12.0, Color::white(0.08));
        c.text(
            "\u{EC4F}",
            Font::icons(24.0),
            tile.x,
            tile.cy(),
            tile.w,
            TEXT3,
            Align::Center,
        );
        c.text(
            "Nothing playing",
            Font::semibold(14.0),
            tile.right() + 14.0,
            r.cy() - 9.0,
            r.right() - tile.right() - 14.0,
            TEXT,
            Align::Left,
        );
        c.text(
            "Music and video from Spotify, your browser or Media Player show up here.",
            Font::text(11.5),
            tile.right() + 14.0,
            r.cy() + 10.0,
            r.right() - tile.right() - 14.0,
            TEXT3,
            Align::Left,
        );
        return 96.0;
    };
    let np = m.np;
    let y0 = area.y + 6.0;
    let art = Rect::new(area.x, y0, 68.0, 68.0);
    // The cover's colour glowing under it, softly.
    if m.art.is_some() {
        for (grow, a) in [(9.0, 0.035), (6.0, 0.05), (3.0, 0.07)] {
            let g = Rect::new(
                art.x - grow,
                art.y - grow + 3.0,
                art.w + 2.0 * grow,
                art.h + 2.0 * grow,
            );
            c.fill_rrect(g, 12.0 + grow, m.accent.alpha(a));
        }
    }
    match m.art {
        Some(b) => c.image_rrect(b, art, 12.0),
        None => {
            c.fill_rrect(art, 12.0, Color::white(0.1));
            c.text(
                "\u{EC4F}",
                Font::icons(22.0),
                art.x,
                art.cy(),
                art.w,
                TEXT3,
                Align::Center,
            );
        }
    }
    if let Some(icon) = m.icon {
        let s = 22.0;
        c.image(
            icon,
            Rect::new(art.right() - s + 6.0, art.bottom() - s + 6.0, s, s),
        );
    }
    hits.push(Hit {
        r: art,
        action: Action::OpenPlayer,
    });
    let tx = art.right() + 14.0;
    let vis_w = bars_w(3.0, 2.5);
    let tw = area.right() - tx - vis_w - 14.0;
    c.text(
        &np.title,
        Font::semibold(15.5),
        tx,
        y0 + 22.0,
        tw,
        TEXT,
        Align::Left,
    );
    let sub: Vec<&str> = [np.artist.as_str(), np.app.as_str()]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect();
    c.text(
        &sub.join(" · "),
        Font::text(12.0),
        tx,
        y0 + 44.0,
        tw,
        TEXT2,
        Align::Left,
    );
    bars(c, m, area.right() - vis_w, y0 + 32.0, 3.0, 2.5, 20.0);

    // The scrubber: elapsed and remaining either side of it, on one line.
    let sy = art.bottom() + 20.0;
    let pos = np.position_now();
    let dur = np.duration;
    let frac = match m.scrub {
        Some(f) => f,
        None if dur > 0.0 => (pos / dur) as f32,
        None => 0.0,
    };
    let shown_pos = if m.scrub.is_some() {
        frac as f64 * dur
    } else {
        pos
    };
    let time_w = 44.0;
    let bar = Rect::new(
        area.x + time_w + 8.0,
        sy - 2.0,
        area.w - 2.0 * (time_w + 8.0),
        4.0,
    );
    if dur > 0.0 {
        c.text(
            &media::clock(shown_pos),
            Font::text(11.0).num(),
            area.x,
            sy,
            time_w,
            TEXT3,
            Align::Right,
        );
        c.text(
            &format!("-{}", media::clock(dur - shown_pos)),
            Font::text(11.0).num(),
            bar.right() + 8.0,
            sy,
            time_w,
            TEXT3,
            Align::Left,
        );
    }
    let held = m.scrub.is_some();
    let grab = Rect::new(bar.x, sy - 8.0, bar.w, 16.0);
    let hot = np.can_seek && v.over(grab);
    let bh = if held || hot { 6.0 } else { 4.0 };
    let b = Rect::new(bar.x, sy - bh / 2.0, bar.w, bh);
    c.fill_rrect(b, bh / 2.0, Color::white(0.18));
    if dur > 0.0 {
        c.fill_rrect(
            Rect::new(b.x, b.y, (b.w * frac.clamp(0.0, 1.0)).max(bh), bh),
            bh / 2.0,
            m.accent,
        );
    }
    if np.can_seek {
        hits.push(Hit {
            r: grab,
            action: Action::Seek,
        });
    }

    // Controls.
    let cy = sy + 34.0;
    let mid = area.cx();
    let play = if np.playing { "\u{E769}" } else { "\u{E768}" };
    media_button(c, v, hits, mid, cy, 20.0, play, Action::PlayPause, true);
    media_button(
        c,
        v,
        hits,
        mid - 56.0,
        cy,
        16.0,
        "\u{E892}",
        Action::Prev,
        np.can_prev,
    );
    media_button(
        c,
        v,
        hits,
        mid + 56.0,
        cy,
        16.0,
        "\u{E893}",
        Action::Next,
        np.can_next,
    );
    if let Some(on) = np.shuffle {
        toggle_button(c, v, hits, mid - 120.0, cy, "\u{E8B1}", Action::Shuffle, on);
    }
    if let Some(rep) = np.repeat {
        let glyph = if rep == Repeat::One {
            "\u{E8ED}"
        } else {
            "\u{E8EE}"
        };
        toggle_button(
            c,
            v,
            hits,
            mid + 120.0,
            cy,
            glyph,
            Action::Repeat,
            rep != Repeat::Off,
        );
    }
    let has_queue = np.is_youtube_music || !np.queue.is_empty();
    if has_queue {
        toggle_button(
            c,
            v,
            hits,
            area.right() - 16.0,
            cy,
            "\u{E8FD}",
            Action::ToggleQueue,
            v.queue_open,
        );
    }
    let mut y = cy + 24.0;
    if has_queue && v.queue_open {
        c.fill_rect(Rect::new(area.x, y + 2.0, area.w, 1.0), SEP);
        y += 12.0;
        c.text(
            "Up Next",
            Font::semibold(11.5),
            area.x + 6.0,
            y + 7.0,
            120.0,
            TEXT2,
            Align::Left,
        );
        if !np.queue.is_empty() {
            c.text(
                &format!("{} tracks", np.queue.len()),
                Font::text(10.5).num(),
                area.right() - 106.0,
                y + 7.0,
                100.0,
                TEXT3,
                Align::Right,
            );
        }
        y += 18.0;
        if np.queue.is_empty() {
            c.text(
                "Open the queue or a playlist in YouTube Music to see tracks here.",
                Font::text(11.5),
                area.x + 6.0,
                y + 14.0,
                area.w - 12.0,
                TEXT3,
                Align::Left,
            );
            y += 28.0;
        } else {
            for (pos, item) in np.queue.iter().enumerate() {
                let row = Rect::new(area.x, y, area.w, 34.0);
                let hot = !item.is_current && v.over(row);
                if item.is_current {
                    c.fill_rrect(row, 8.0, m.accent.alpha(0.16));
                } else if hot {
                    c.fill_rrect(row, 8.0, Color::white(0.07));
                }
                if item.is_current {
                    c.text(
                        "\u{EC4F}",
                        Font::icons(12.0),
                        row.x + 6.0,
                        row.cy(),
                        22.0,
                        m.accent,
                        Align::Center,
                    );
                } else if hot {
                    c.text(
                        "\u{E768}",
                        Font::icons(10.0),
                        row.x + 6.0,
                        row.cy(),
                        22.0,
                        TEXT,
                        Align::Center,
                    );
                } else {
                    c.text(
                        &format!("{}", pos + 1),
                        Font::text(11.0).num(),
                        row.x + 6.0,
                        row.cy(),
                        22.0,
                        TEXT3,
                        Align::Center,
                    );
                }
                let tx = row.x + 34.0;
                let dur_w = 46.0;
                let tw = (row.right() - dur_w - 8.0 - tx).max(40.0);
                c.text(
                    &item.title,
                    if item.is_current {
                        Font::semibold(12.0)
                    } else {
                        Font::text(12.0)
                    },
                    tx,
                    row.y + 11.0,
                    tw,
                    if item.is_current {
                        TEXT
                    } else {
                        Color::white(0.88)
                    },
                    Align::Left,
                );
                if !item.artist.is_empty() {
                    c.text(
                        &item.artist,
                        Font::text(10.5),
                        tx,
                        row.y + 24.5,
                        tw,
                        TEXT2,
                        Align::Left,
                    );
                }
                if !item.duration.is_empty() {
                    c.text(
                        &item.duration,
                        Font::text(10.5).num(),
                        row.right() - dur_w - 6.0,
                        row.cy(),
                        dur_w,
                        TEXT3,
                        Align::Right,
                    );
                }
                if !item.is_current {
                    hits.push(Hit {
                        r: row,
                        action: Action::PlayQueue(item.index),
                    });
                }
                y += 36.0;
            }
        }
    }
    y - area.y
}

#[allow(clippy::too_many_arguments)]
fn media_button(
    c: &mut Canvas,
    v: &View,
    hits: &mut Vec<Hit>,
    cx: f32,
    cy: f32,
    r: f32,
    glyph: &str,
    action: Action,
    enabled: bool,
) {
    let rect = Rect::new(cx - r, cy - r, 2.0 * r, 2.0 * r);
    let hot = enabled && v.over(rect);
    let pressed = hot && v.pressed == Some(&action);
    if hot {
        c.circle(cx, cy, r, Color::white(if pressed { 0.16 } else { 0.10 }));
    }
    let size = r * if pressed { 0.78 } else { 0.88 };
    let col = if !enabled {
        Color::white(0.25)
    } else if hot {
        TEXT
    } else {
        Color::white(0.88)
    };
    c.text(
        glyph,
        Font::icons(size),
        rect.x,
        cy,
        rect.w,
        col,
        Align::Center,
    );
    if enabled {
        hits.push(Hit { r: rect, action });
    }
}

#[allow(clippy::too_many_arguments)]
fn toggle_button(
    c: &mut Canvas,
    v: &View,
    hits: &mut Vec<Hit>,
    cx: f32,
    cy: f32,
    glyph: &str,
    action: Action,
    on: bool,
) {
    let rect = Rect::new(cx - 14.0, cy - 14.0, 28.0, 28.0);
    let hot = v.over(rect);
    if hot {
        c.circle(cx, cy, 14.0, Color::white(0.08));
    }
    let col = if on {
        ACCENT
    } else if hot {
        TEXT
    } else {
        TEXT3
    };
    c.text(
        glyph,
        Font::icons(13.0),
        rect.x,
        cy,
        rect.w,
        col,
        Align::Center,
    );
    if on {
        c.circle(cx, cy + 11.0, 1.6, ACCENT);
    }
    hits.push(Hit { r: rect, action });
}

// ---------------------------------------------------------------------------------------
// Usage: every account and limit at once, a card each, packed into columns.

pub const CARD_W: f32 = 360.0;
pub const CARD_GAP: f32 = 12.0;
/// Taller than this and a second column is used, while there is room for one.
const PREFERRED_H: f32 = 430.0;
/// A provider's cards stay in one column up to this tall.
const GROUP_H: f32 = 600.0;

/// Splitting a provider's cards across columns must lower the tallest column by at least
/// this much; otherwise its cards stay together.
const SPLIT_GAIN: f32 = 64.0;

/// Height of a column holding these blocks.
fn stack_h(col: &[usize], heights: &[f32]) -> f32 {
    col.iter().map(|i| heights[*i]).sum::<f32>() + col.len().saturating_sub(1) as f32 * CARD_GAP
}

fn column_height(cols: &[Vec<usize>], heights: &[f32]) -> f32 {
    cols.iter().map(|c| stack_h(c, heights)).fold(0.0, f32::max)
}

/// Spread blocks over at most `count` columns so the tallest column is as short as
/// possible, then the columns as even as possible. Blocks keep their order inside a
/// column and columns are ordered by their first block, so the page still reads in order.
fn pack(heights: &[f32], count: usize) -> Vec<Vec<usize>> {
    let n = heights.len();
    if count == 0 || n == 0 {
        return Vec::new();
    }
    let count = count.min(n);
    let score = |cols: &[Vec<usize>]| {
        let hs: Vec<f32> = cols.iter().map(|c| stack_h(c, heights)).collect();
        let max = hs.iter().copied().fold(0.0, f32::max);
        let min = hs.iter().copied().fold(f32::MAX, f32::min);
        (max, max - min)
    };
    let better = |a: (f32, f32), b: (f32, f32)| {
        a.0 < b.0 - 0.5 || ((a.0 - b.0).abs() <= 0.5 && a.1 < b.1 - 0.5)
    };
    let mut best: Option<(Vec<Vec<usize>>, (f32, f32))> = None;
    // Every assignment while that stays small (a few accounts), else largest first.
    let tries = (count as f64).powi(n as i32 - 1);
    if tries <= 200_000.0 {
        let mut assign = vec![0usize; n];
        loop {
            let mut cols = vec![Vec::new(); count];
            for (i, c) in assign.iter().enumerate() {
                cols[*c].push(i);
            }
            if cols.iter().all(|c| !c.is_empty()) {
                let sc = score(&cols);
                if best.as_ref().is_none_or(|(_, b)| better(sc, *b)) {
                    best = Some((cols, sc));
                }
            }
            // Next assignment; block 0 always starts column 0.
            let mut k = n - 1;
            loop {
                if k == 0 {
                    break;
                }
                assign[k] += 1;
                if assign[k] < count {
                    break;
                }
                assign[k] = 0;
                k -= 1;
            }
            if k == 0 {
                break;
            }
        }
    }
    let mut cols = match best {
        Some((cols, _)) => cols,
        None => {
            let mut order: Vec<usize> = (0..n).collect();
            order.sort_by(|a, b| heights[*b].total_cmp(&heights[*a]));
            let mut cols = vec![Vec::new(); count];
            let mut filled = vec![0f32; count];
            for i in order {
                let c = (0..count)
                    .min_by(|a, b| filled[*a].total_cmp(&filled[*b]))
                    .unwrap_or(0);
                filled[c] += heights[i] + if cols[c].is_empty() { 0.0 } else { CARD_GAP };
                cols[c].push(i);
            }
            cols
        }
    };
    for c in &mut cols {
        c.sort_unstable();
    }
    cols.retain(|c| !c.is_empty());
    cols.sort_by_key(|c| c[0]);
    cols
}

/// The cards (by index) in each column. A provider's cards stay in one column unless
/// together they are taller than `GROUP_H`, or splitting them evens the columns out by
/// `SPLIT_GAIN`; the fewest columns that keep the page under `PREFERRED_H` win, up to as
/// many as fit in `max_w`.
pub fn plan(groups: &[Vec<f32>], max_w: f32) -> Vec<Vec<usize>> {
    let heights: Vec<f32> = groups.iter().flatten().copied().collect();
    let mut units: Vec<Vec<usize>> = Vec::new();
    let mut next = 0;
    for g in groups {
        let mut run: Vec<usize> = Vec::new();
        let mut h = 0.0;
        for _ in g {
            let i = next;
            next += 1;
            let added = if run.is_empty() { 0.0 } else { CARD_GAP } + heights[i];
            if !run.is_empty() && h + added > GROUP_H {
                units.push(std::mem::take(&mut run));
                h = 0.0;
            }
            h += if run.is_empty() { heights[i] } else { added };
            run.push(i);
        }
        if !run.is_empty() {
            units.push(run);
        }
    }
    let unit_h: Vec<f32> = units.iter().map(|u| stack_h(u, &heights)).collect();
    let fitting = ((max_w + CARD_GAP) / (CARD_W + CARD_GAP)) as usize;
    let limit = fitting.min(heights.len()).max(1);
    let arrange = |count: usize| -> Vec<Vec<usize>> {
        let grouped: Vec<Vec<usize>> = pack(&unit_h, count)
            .into_iter()
            .map(|col| col.into_iter().flat_map(|u| units[u].clone()).collect())
            .collect();
        let single = pack(&heights, count);
        if column_height(&single, &heights) + SPLIT_GAIN <= column_height(&grouped, &heights) {
            single
        } else {
            grouped
        }
    };
    let mut chosen = arrange(limit);
    for count in 1..limit {
        let cols = arrange(count);
        if column_height(&cols, &heights) <= PREFERRED_H {
            chosen = cols;
            break;
        }
    }
    chosen
}

/// Card heights and the plan for them, plus how many columns it uses.
fn usage_plan(c: &mut Canvas, v: &View, max_w: f32) -> (Vec<Vec<usize>>, usize, Vec<f32>) {
    let names = account_names(&v.state.accounts);
    let dry = c.dry;
    c.dry = true;
    let mut scratch = Vec::new();
    let heights: Vec<f32> = v
        .state
        .accounts
        .iter()
        .map(|a| {
            usage_card(
                c,
                v,
                &mut scratch,
                a,
                &names,
                Rect::new(0.0, 0.0, CARD_W, 0.0),
            )
        })
        .collect();
    c.dry = dry;
    let mut groups: Vec<Vec<f32>> = Vec::new();
    let mut last = None;
    for (a, h) in v.state.accounts.iter().zip(&heights) {
        if last != Some(a.provider) {
            groups.push(Vec::new());
            last = Some(a.provider);
        }
        if let Some(g) = groups.last_mut() {
            g.push(*h);
        }
    }
    let cols = plan(&groups, max_w);
    let n = cols.len();
    (cols, n, heights)
}

fn usage_cards(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    if v.state.accounts.is_empty() {
        return empty_state(c, v, area);
    }
    let names = account_names(&v.state.accounts);
    let (cols, n, heights) = usage_plan(c, v, area.w);
    let total = n as f32 * CARD_W + n.saturating_sub(1) as f32 * CARD_GAP;
    let mut x = area.x + ((area.w - total) / 2.0).max(0.0);
    let mut bottom = area.y;
    for col in cols {
        let mut y = area.y + 4.0;
        for i in col {
            let a = &v.state.accounts[i];
            let r = Rect::new(x, y, CARD_W, heights[i]);
            card_bg(c, r, 16.0);
            // A stripe in the provider's colour.
            c.fill_rrect(
                Rect::new(r.x + 4.0, r.y + 14.0, 3.0, (r.h - 28.0).max(4.0)),
                1.5,
                provider_color(a.provider),
            );
            usage_card(c, v, hits, a, &names, r);
            y += heights[i] + CARD_GAP;
        }
        bottom = bottom.max(y - CARD_GAP);
        x += CARD_W + CARD_GAP;
    }
    bottom - area.y + 6.0
}

/// "↻ 4h 38m" to the reset, or "↻ reset" when it reset since the last read.
fn countdown(w: &WindowDto, now: DateTime<Utc>) -> Option<String> {
    if w.reset_since_check {
        return Some("↻ reset".into());
    }
    w.resets_at
        .filter(|t| *t > now)
        .map(|t| format!("↻ {}", format::until(t, now)))
}

/// "14:30" today, "Thu 14:30" within a week, "21 Nov" after that.
fn when(t: DateTime<Utc>, now: DateTime<Utc>) -> String {
    let (l, n) = (t.with_timezone(&Local), now.with_timezone(&Local));
    if l.date_naive() == n.date_naive() {
        l.format("%H:%M").to_string()
    } else if t - now < chrono::Duration::days(6) {
        l.format("%a %H:%M").to_string()
    } else {
        l.format("%-d %b").to_string()
    }
}

/// "3% used · Resets 14:30 · 9%/h · Lasts until reset"; the colour is red when the pace
/// runs out before the reset.
fn details(w: &WindowDto, now: DateTime<Utc>) -> (String, bool) {
    let mut parts = vec![format!("{:.0}% used", w.used_percent)];
    if w.reset_since_check {
        parts.push("Reset since last check".into());
    } else if let Some(t) = w.resets_at.filter(|t| *t > now) {
        parts.push(format!("Resets {}", when(t, now)));
    }
    let mut bad = false;
    if let Some(p) = &w.pace {
        if p.per_hour.round() > 0.0 {
            parts.push(format!("{:.0}%/h", p.per_hour));
        }
        if p.lasts_until_reset {
            parts.push("Lasts until reset".into());
        } else if let Some(t) = p.runs_out_at.filter(|t| *t > now) {
            parts.push(format!("Runs out {}", when(t, now)));
            bad = true;
        }
    }
    (parts.join(" · "), bad)
}

const CARD_PAD: f32 = 14.0;
const LIMIT_H: f32 = 46.0;
const LIMIT_GAP: f32 = 8.0;

fn global_rules_tooltip(rules: &usagetray_core::rules::GlobalRulesDto) -> String {
    let mut lines = Vec::new();
    match &rules.display_path {
        Some(p) => lines.push(format!("Global rules: {p}")),
        None => lines.push("Global rules: not found".into()),
    }
    if rules.checks.is_empty() {
        lines.push("No CLI agent profiles detected".into());
    } else if rules.all_linked {
        lines.push(format!(
            "All {} agent profiles linked · click to open",
            rules.checks.len()
        ));
    } else {
        lines.push(format!(
            "{} of {} linked · not connected:",
            rules.linked_count,
            rules.checks.len()
        ));
        for check in rules.checks.iter().filter(|c| !c.state.is_linked()) {
            lines.push(format!(
                "• {} ({}) — {}",
                check.label,
                check.display_path,
                check.state.label()
            ));
        }
        if rules.canonical_path.is_some() {
            lines.push("Click to open global rules".into());
        }
    }
    lines.join("\n")
}

fn account_rules_tooltip(
    checks: &[usagetray_core::rules::RuleCheck],
    canonical: Option<&str>,
) -> String {
    let mut lines = Vec::new();
    for check in checks {
        lines.push(format!(
            "{} ({}): {}",
            check.label,
            check.display_path,
            check.state.label()
        ));
    }
    if canonical.is_some()
        || checks
            .iter()
            .any(|c| c.state != usagetray_core::rules::RuleState::Missing)
    {
        lines.push("Click to open global rules".into());
    }
    lines.join("\n")
}

/// One account, all of it: its name, how old a stale reading is, every limit
/// with its bar, what is left, when it resets and how the pace looks, and core's extras.
/// Draws inside `r` and returns the height it needs.
fn usage_card(
    c: &mut Canvas,
    v: &View,
    hits: &mut Vec<Hit>,
    a: &AccountDto,
    names: &AccountNames,
    r: Rect,
) -> f32 {
    let x = r.x + CARD_PAD + 4.0;
    let inner = r.right() - CARD_PAD - x;
    let mut y = r.y + CARD_PAD;

    // Header.
    let hy = y + 10.0;
    logo(c, v, a.provider, x + 8.0, hy, 16.0);
    let mut right = x + inner;
    // Resets the account can spend, one badge per kind; hovering one lists each grant
    // with its own deadline.
    for b in format::reset_badges(a, v.now).iter().rev() {
        let font = Font::semibold(10.5).num();
        let text = format!("↻ {}", b.text());
        let tw = c.measure(&text, font).0;
        let r = Rect::new(right - tw - 12.0, hy - 8.5, tw + 12.0, 17.0);
        if r.x < x + 120.0 {
            break;
        }
        let hot = v.over(r);
        c.fill_rrect(r, 8.5, RESET.alpha(if hot { 0.34 } else { 0.22 }));
        c.text(
            &text,
            font,
            r.x,
            hy,
            r.w,
            RESET.mix(TEXT, 0.55),
            Align::Center,
        );
        hits.push(Hit {
            r,
            action: Action::Tooltip(b.tooltip.clone()),
        });
        right = r.x - 5.0;
    }
    // No Start button: whether each source runs is shown under Settings, Sources on this PC.
    if a.freshness != Freshness::Fresh {
        let (t, col) = match a.freshness {
            Freshness::Aging => (
                format!("Read {}", format::ago(a.observed_at, v.now)),
                ORANGE,
            ),
            _ => (format!("Read {}", format::ago(a.observed_at, v.now)), RED),
        };
        let tw = c.measure(&t, Font::text(11.0)).0;
        right -= tw;
        c.text(&t, Font::text(11.0), right, hy, tw + 1.0, col, Align::Left);
        right -= 8.0;
    }
    if a.syncing {
        spinner(c, v, right - 6.0, hy, 5.0, ACCENT);
        right -= 18.0;
    }
    let tx = x + 22.0;
    let display_title = names.title(a);
    let title_w = c.text(
        &display_title,
        Font::semibold(13.0),
        tx,
        hy,
        (right - tx).max(0.0),
        TEXT,
        Align::Left,
    );
    let sx = tx + title_w + 6.0;
    if let Some(sub) = names.subtitle(a) {
        if right - sx > 30.0 {
            c.text(
                &sub,
                Font::text(11.0),
                sx,
                hy + 0.5,
                right - sx,
                TEXT3,
                Align::Left,
            );
        }
    }
    y += 22.0 + 8.0;

    if a.windows.is_empty() {
        c.text(
            "No limits reported",
            Font::text(11.5),
            x,
            y + 8.0,
            inner,
            TEXT3,
            Align::Left,
        );
        y += 16.0;
    }
    for (i, w) in a.windows.iter().enumerate() {
        if i > 0 {
            y += LIMIT_GAP;
        }
        limit_row(c, v, w, Rect::new(x, y, inner, LIMIT_H));
        y += LIMIT_H;
    }
    // Reset grants are the badges in the header.
    let extras: Vec<_> = a.extras.iter().filter(|e| e.reset.is_none()).collect();
    if !extras.is_empty() {
        y += LIMIT_GAP;
        for e in extras {
            c.text(
                &format!("{}: {}", e.label, e.detail),
                Font::text(11.5),
                x,
                y + 8.0,
                inner,
                TEXT2,
                Align::Left,
            );
            y += 17.0;
        }
    }
    // Starting a source lives in Settings; the card only links there.
    let line = if a.no_source {
        Some(("No active source on this PC · Settings", true))
    } else {
        a.note.as_deref().map(|n| (n, false))
    };
    if let Some((t, link)) = line {
        y += 6.0;
        let w = (inner - if a.rules.is_empty() { 0.0 } else { 26.0 }).max(40.0);
        let tw = c.text(t, Font::text(11.5), x, y + 8.0, w, ORANGE, Align::Left);
        if link {
            hits.push(Hit {
                r: Rect::new(x, y, tw, 17.0),
                action: Action::Page(Page::Settings),
            });
        }
        y += 17.0;
    }
    let needed = y + CARD_PAD - r.y;
    if !c.dry && !a.rules.is_empty() && r.h > 0.0 {
        let all_ok = a.rules.iter().all(|rc| rc.state.is_linked());
        let badge = Rect::new(r.right() - 28.0, r.bottom() - 24.0, 20.0, 18.0);
        let hot = v.over(badge);
        let col = if all_ok { GREEN } else { ORANGE };
        c.fill_rrect(badge, 9.0, col.alpha(if hot { 0.28 } else { 0.16 }));
        c.stroke_rrect(badge, 9.0, col.alpha(0.45), 0.75);
        c.text(
            if all_ok { "\u{E73E}" } else { "\u{E7BA}" },
            Font::icons(10.0),
            badge.x,
            badge.cy(),
            badge.w,
            col,
            Align::Center,
        );
        let tip = account_rules_tooltip(&a.rules, v.state.global_rules.display_path.as_deref());
        let open_target = a
            .rules
            .iter()
            .find(|rc| rc.state == usagetray_core::rules::RuleState::Unlinked)
            .map(|rc| rc.path.clone())
            .or_else(|| v.state.global_rules.canonical_path.clone())
            .or_else(|| {
                a.rules
                    .iter()
                    .find(|rc| rc.state.is_linked())
                    .map(|rc| rc.path.clone())
            });
        let action = match open_target {
            Some(path) => Action::OpenFile { path, tooltip: tip },
            None => Action::Tooltip(tip),
        };
        hits.push(Hit { r: badge, action });
    }
    needed
}

/// One limit: its name, the countdown to its reset and what is left; the bar; then how
/// much is used, when it resets and the pace.
fn limit_row(c: &mut Canvas, v: &View, w: &WindowDto, r: Rect) {
    let col = tone(w.left_percent);
    let ly = r.y + 8.0;
    let pct = format!("{:.0}%", w.left_percent);
    let pw = c.text(
        &pct,
        Font::display(13.0, 700),
        r.right() - 44.0,
        ly,
        44.0,
        col,
        Align::Right,
    );
    let mut right = r.right() - pw - 8.0;
    if let Some(cd) = countdown(w, v.now) {
        let font = Font::semibold(10.5).num();
        let tw = c.measure(&cd, font).0;
        let pill = Rect::new(right - tw - 12.0, ly - 8.0, tw + 12.0, 16.0);
        c.fill_rrect(pill, 8.0, Color::white(0.10));
        c.text(
            &cd,
            font,
            pill.x,
            ly,
            pill.w,
            Color::white(0.78),
            Align::Center,
        );
        right = pill.x - 8.0;
    }
    c.text(
        &w.label,
        Font::text(12.0),
        r.x,
        ly,
        (right - r.x).max(0.0),
        Color::white(0.85),
        Align::Left,
    );

    // The bar: used so far, and a mark for how far through the window you are.
    let bar = Rect::new(r.x, r.y + 20.0, r.w, 6.0);
    c.fill_rrect(bar, 3.0, Color::white(0.12));
    let used = (w.used_percent.clamp(0.0, 100.0) / 100.0) as f32;
    if used > 0.0 {
        let fill = Rect::new(bar.x, bar.y, (bar.w * used).max(bar.h), bar.h);
        c.fill_rrect(fill.inset(-1.5, -1.5), 4.5, col.alpha(0.18));
        c.fill_rrect(fill, 3.0, col);
    }
    if let Some(e) = w.elapsed_percent {
        let ex = (bar.x + bar.w * (e / 100.0) as f32).clamp(bar.x + 1.0, bar.right() - 1.0);
        c.fill_rect(
            Rect::new(ex - 0.75, bar.cy() - 5.0, 1.5, 10.0),
            Color::white(0.85),
        );
    }
    let (d, bad) = details(w, v.now);
    c.text(
        &d,
        Font::text(11.0).num(),
        r.x,
        r.y + 38.0,
        r.w,
        if bad { RED.alpha(0.9) } else { TEXT3 },
        Align::Left,
    );
}

fn empty_state(c: &mut Canvas, v: &View, area: Rect) -> f32 {
    let s = v.state;
    let loading = s.last_refresh.is_none() || s.refreshing;
    let r = Rect::new(area.x, area.y + 6.0, area.w, 74.0);
    c.fill_rrect(r, 14.0, CARD);
    let mut x = r.x + 20.0;
    if loading {
        spinner(c, v, x + 8.0, r.cy(), 8.0, ACCENT);
        x += 28.0;
    }
    let (title, sub) = if loading {
        (
            "Reading your accounts…",
            "The first load asks each CLI for its limits and can take about 10 seconds.",
        )
    } else {
        (
            "No signed-in Claude, Codex or Antigravity instance was found.",
            "Sign in with claude, codex or agy (on Windows or in WSL), then press Refresh.",
        )
    };
    c.text(
        title,
        Font::semibold(13.0),
        x,
        r.cy() - 9.0,
        r.right() - x - 16.0,
        TEXT,
        Align::Left,
    );
    c.text(
        sub,
        Font::text(11.5),
        x,
        r.cy() + 10.0,
        r.right() - x - 16.0,
        TEXT2,
        Align::Left,
    );
    86.0
}

// ---------------------------------------------------------------------------------------
// Report: tokens and estimated cost.

fn report(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let mut y = area.y + 4.0;
    let mode_i = MODES
        .iter()
        .position(|m| *m == v.state.settings.cost_mode)
        .unwrap_or(0);
    let ranges: Vec<String> = ["24h", "7d", "30d", "90d", "All"]
        .iter()
        .map(|s| s.to_string())
        .collect();
    let groups: Vec<String> = ["Provider", "Model", "Agent", "Device"]
        .iter()
        .map(|s| s.to_string())
        .collect();
    let modes: Vec<String> = ["USD", "Credits", "IDR", "Tokens"]
        .iter()
        .map(|s| s.to_string())
        .collect();
    let gap = 14.0;
    let seg_w = (area.w - 2.0 * gap) / 3.0;
    segmented(
        c,
        v,
        hits,
        Rect::new(area.x, y, seg_w, 28.0),
        &ranges,
        v.range,
        Action::Range,
    );
    segmented(
        c,
        v,
        hits,
        Rect::new(area.x + seg_w + gap, y, seg_w, 28.0),
        &groups,
        v.group,
        Action::Group,
    );
    segmented(
        c,
        v,
        hits,
        Rect::new(area.x + 2.0 * (seg_w + gap), y, seg_w, 28.0),
        &modes,
        mode_i,
        Action::Mode,
    );
    y += 40.0;

    let Some(rep) = v.usage else {
        c.text(
            "Loading usage…",
            Font::text(12.0),
            area.x,
            y + 10.0,
            area.w,
            TEXT2,
            Align::Left,
        );
        return y + 24.0 - area.y;
    };
    let tile_h = 84.0;
    let tw = (area.w - 2.0 * 10.0) / 4.0;
    let t1 = Rect::new(area.x, y, tw, tile_h);
    let t2 = Rect::new(t1.right() + 10.0, y, tw, tile_h);
    let t3 = Rect::new(t2.right() + 10.0, y, area.w - 2.0 * tw - 20.0, tile_h);
    for t in [t1, t2, t3] {
        c.fill_rrect(t, 14.0, CARD);
    }
    c.text(
        "Tokens",
        Font::text(12.5),
        t1.x + 14.0,
        t1.y + 18.0,
        t1.w - 28.0,
        TEXT2,
        Align::Left,
    );
    c.text(
        &format::tokens(rep.total.total),
        Font::display(26.0, 600),
        t1.x + 14.0,
        t1.y + 46.0,
        t1.w - 28.0,
        TEXT,
        Align::Left,
    );
    c.text(
        &format!(
            "{} out · {} cached",
            format::tokens(rep.total.output),
            format::tokens(rep.total.cache_read)
        ),
        Font::text(10.5).num(),
        t1.x + 14.0,
        t1.y + 70.0,
        t1.w - 28.0,
        TEXT3,
        Align::Left,
    );
    let mode = rep.mode;
    let cost_title = match mode {
        CostMode::Credits => "Codex credits",
        CostMode::Tokens => "Cost",
        CostMode::Idr => "Estimated (IDR)",
        CostMode::Usd => "Estimated cost",
    };
    c.text(
        cost_title,
        Font::text(12.5),
        t2.x + 14.0,
        t2.y + 18.0,
        t2.w - 28.0,
        TEXT2,
        Align::Left,
    );
    let cost = match (mode, rep.total.cost) {
        (CostMode::Tokens, _) => "—".to_string(),
        (_, Some(v)) => format!(
            "{}{}",
            format_cost(v, mode),
            if rep.total.partial_price { "*" } else { "" }
        ),
        (_, None) => "no price".into(),
    };
    c.text(
        &cost,
        Font::display(26.0, 600),
        t2.x + 14.0,
        t2.y + 46.0,
        t2.w - 28.0,
        TEXT,
        Align::Left,
    );
    c.text(
        "at API prices, not your bill",
        Font::text(10.5),
        t2.x + 14.0,
        t2.y + 70.0,
        t2.w - 28.0,
        TEXT3,
        Align::Left,
    );

    // Daily bars.
    c.text(
        "Per day",
        Font::text(12.5),
        t3.x + 14.0,
        t3.y + 18.0,
        120.0,
        TEXT2,
        Align::Left,
    );
    let days = &rep.days;
    if let Some(max) = days.iter().map(|d| d.tokens).max().filter(|m| *m > 0) {
        c.text(
            &format!("peak {}", format::tokens(max)),
            Font::text(10.5).num(),
            t3.right() - 134.0,
            t3.y + 18.0,
            120.0,
            TEXT3,
            Align::Right,
        );
        let chart = Rect::new(t3.x + 14.0, t3.y + 32.0, t3.w - 28.0, tile_h - 44.0);
        let n = days.len().max(1);
        let slot = chart.w / n as f32;
        let bw = (slot * 0.68).clamp(2.0, 18.0);
        for (i, d) in days.iter().enumerate() {
            let hh = (chart.h * d.tokens as f32 / max as f32).max(2.0);
            let bx = chart.x + i as f32 * slot + (slot - bw) / 2.0;
            let br = Rect::new(bx, chart.bottom() - hh, bw, hh);
            let slot_r = Rect::new(chart.x + i as f32 * slot, chart.y, slot, chart.h);
            hits.push(Hit {
                r: slot_r,
                action: Action::Hover,
            });
            let hot = v.over(slot_r);
            c.fill_rrect(
                br,
                (bw / 2.0).min(3.0),
                if hot { TEXT } else { ACCENT.alpha(0.85) },
            );
            if hot {
                let label = format!("{} · {}", d.day, format::tokens(d.tokens));
                c.text(
                    &label,
                    Font::text(10.5).num(),
                    t3.x + 14.0,
                    t3.y + 18.0,
                    t3.w - 28.0,
                    TEXT,
                    Align::Right,
                );
            }
        }
    } else {
        c.text(
            "No tokens in this range",
            Font::text(11.5),
            t3.x + 14.0,
            t3.cy() + 6.0,
            t3.w - 28.0,
            TEXT3,
            Align::Left,
        );
    }
    y += tile_h + 14.0;

    // Breakdown table.
    let cols: [(&str, f32); 6] = [
        ("Input", 0.0),
        ("Cache read", 0.0),
        ("Cache write", 0.0),
        ("Output", 0.0),
        ("Total", 0.0),
        (if mode == CostMode::Tokens { "" } else { "Cost" }, 0.0),
    ];
    let num_w = 84.0;
    let name_w = area.w - num_w * cols.len() as f32;
    let head_y = y + 9.0;
    let group_title = match v.group {
        0 => "Provider",
        1 => "Model",
        2 => "Agent",
        _ => "Device",
    };
    c.text(
        group_title,
        Font::semibold(11.5),
        area.x + 10.0,
        head_y,
        name_w,
        TEXT3,
        Align::Left,
    );
    for (i, (t, _)) in cols.iter().enumerate() {
        let cx = area.x + name_w + i as f32 * num_w;
        c.text(
            t,
            Font::semibold(11.5),
            cx,
            head_y,
            num_w - 10.0,
            TEXT3,
            Align::Right,
        );
    }
    y += 20.0;
    c.fill_rect(Rect::new(area.x, y, area.w, 1.0), SEP);
    y += 2.0;
    if rep.rows.is_empty() {
        c.text(
            "No token usage in this range yet.",
            Font::text(12.0),
            area.x + 10.0,
            y + 16.0,
            area.w,
            TEXT2,
            Align::Left,
        );
        y += 32.0;
    }
    for row in &rep.rows {
        let rr = Rect::new(area.x, y, area.w, 30.0);
        hits.push(Hit {
            r: rr,
            action: Action::Hover,
        });
        if v.over(rr) {
            c.fill_rrect(rr, 8.0, Color::white(0.05));
        }
        let mut nx = area.x + 10.0;
        if v.group != 3 {
            if let Some(p) = Provider::from_id(&row.provider) {
                logo(c, v, p, nx + 7.0, rr.cy(), 14.0);
                nx += 22.0;
            }
        }
        c.text(
            &row.group,
            Font::text(12.5),
            nx,
            rr.cy(),
            name_w - (nx - area.x) - 8.0,
            TEXT,
            Align::Left,
        );
        let cost = match (mode, row.cost) {
            (CostMode::Tokens, _) => String::new(),
            (_, Some(v)) => format!(
                "{}{}",
                format_cost(v, mode),
                if row.partial_price { "*" } else { "" }
            ),
            (_, None) => "—".into(),
        };
        let vals = [
            format::tokens(row.input),
            format::tokens(row.cache_read),
            format::tokens(row.cache_write),
            format::tokens(row.output),
            format::tokens(row.total),
            cost,
        ];
        for (i, val) in vals.iter().enumerate() {
            let cx = area.x + name_w + i as f32 * num_w;
            let col = if i == 4 || i == 5 { TEXT } else { TEXT2 };
            c.text(
                val,
                Font::text(12.5).num(),
                cx,
                rr.cy(),
                num_w - 10.0,
                col,
                Align::Right,
            );
        }
        y += 30.0;
    }
    y += 6.0;
    let mut note = ESTIMATE_LABEL.to_string();
    if !rep.no_price.is_empty() {
        note.push_str(&format!(" · * no price for {}", rep.no_price.join(", ")));
    }
    c.text(
        &note,
        Font::text(10.5),
        area.x + 10.0,
        y + 8.0,
        area.w - 20.0,
        TEXT3,
        Align::Left,
    );
    y + 20.0 - area.y
}

// ---------------------------------------------------------------------------------------
// Settings.

fn source_profiles(state: &StateDto) -> Vec<(String, Vec<&FoundDto>)> {
    let mut groups = std::collections::BTreeMap::<_, Vec<_>>::new();
    for source in &state.found {
        let key = match &source.account_key {
            Some(account) => (source.provider, Some(account.as_str()), ""),
            None => (source.provider, None, source.label.as_str()),
        };
        groups.entry(key).or_default().push(source);
    }
    let mut profiles: Vec<_> = groups
        .into_iter()
        .map(|((provider, account, _), sources)| {
            let named_profile = sources
                .iter()
                .filter_map(|source| source.label.split_once(" · "))
                .min_by_key(|(client, _)| !client.starts_with("WSL "));
            let title = match named_profile {
                Some((_, name)) => {
                    let name = match name {
                        "work" => "Work",
                        "borndigital" => "Born Digital",
                        name => name,
                    };
                    format!("{} · {name}", provider.name())
                }
                None if provider == Provider::Grok
                    && sources.iter().any(|s| s.label == "Desktop") =>
                {
                    "Grok Bot".into()
                }
                None if account.is_some() => provider.name().into(),
                None => format!("{} {}", provider.name(), sources[0].label),
            };
            (title, sources)
        })
        .collect();
    let mut title_counts = HashMap::new();
    for (title, _) in &profiles {
        *title_counts.entry(title.clone()).or_insert(0) += 1;
    }
    let names = account_names(&state.accounts);
    for (title, sources) in &mut profiles {
        if title_counts[title] > 1 {
            if let Some(account) = state
                .accounts
                .iter()
                .find(|account| Some(account.key.as_str()) == sources[0].account_key.as_deref())
            {
                *title = format!("{title} · {}", names.title(account));
            }
        }
    }
    profiles.sort_by_key(|(title, sources)| (sources[0].provider, title.clone()));
    profiles
}

fn settings(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let s = v.state;
    let col_w = ((area.w - 16.0) / 2.0).floor();
    let left = Rect::new(area.x, area.y + 2.0, col_w, 0.0);
    let right = Rect::new(area.x + col_w + 16.0, area.y + 2.0, col_w, 0.0);

    // Left column: behaviour.
    let mut y = left.y;
    let toggles: [(&str, &str, bool, Action); 7] = [
        (
            "Notifications",
            "At 80% and 95% used, and when a limit resets",
            s.settings.notifications,
            Action::Notifications,
        ),
        (
            "Start with Windows",
            "Open UsageTray when you sign in",
            v.autostart,
            Action::Autostart,
        ),
        (
            "Hide in full screen",
            "Step aside for games, videos and slides",
            v.prefs.hide_in_fullscreen,
            Action::HideFullscreen,
        ),
        (
            "Minimal notch",
            "A thin line while closed, for a busy top edge",
            v.prefs.minimal,
            Action::Minimal,
        ),
        (
            "Glass",
            "See-through black, like a translucent terminal",
            v.prefs.glass,
            Action::Glass,
        ),
        (
            "Now playing",
            "The Music page, and the cover and bars by the notch",
            v.prefs.now_playing,
            Action::NowPlaying,
        ),
        (
            "Live visualizer",
            "Bars follow the sound itself, not a steady bounce",
            v.prefs.live_visualizer,
            Action::LiveVisualizer,
        ),
    ];
    let box_h = toggles.len() as f32 * 48.0;
    c.fill_rrect(Rect::new(left.x, y, left.w, box_h), 14.0, CARD);
    for (i, (title, sub, on, action)) in toggles.into_iter().enumerate() {
        let r = Rect::new(left.x, y, left.w, 48.0);
        if v.over(r) {
            c.fill_rrect(r.inset(3.0, 3.0), 11.0, Color::white(0.04));
        }
        c.text(
            title,
            Font::text(13.5),
            r.x + 14.0,
            r.y + 16.0,
            r.w - 70.0,
            TEXT,
            Align::Left,
        );
        c.text(
            sub,
            Font::text(11.5),
            r.x + 14.0,
            r.y + 33.0,
            r.w - 70.0,
            TEXT3,
            Align::Left,
        );
        switch(c, r.right() - 48.0, r.cy(), on);
        if i > 0 {
            c.fill_rect(Rect::new(r.x + 14.0, r.y, r.w - 28.0, 1.0), SEP);
        }
        hits.push(Hit { r, action });
        y += 48.0;
    }
    y += 14.0;
    let labels: Vec<String> = REFRESH_CHOICES
        .iter()
        .map(|s| interval_short_label(*s))
        .collect();
    let pick = |choices: &[u64], cur: u64| choices.iter().position(|x| *x == cur).unwrap_or(0);
    c.text(
        "Auto-refresh since the last refresh",
        Font::text(12.5),
        left.x + 2.0,
        y + 7.0,
        left.w,
        TEXT2,
        Align::Left,
    );
    y += 16.0;
    segmented(
        c,
        v,
        hits,
        Rect::new(left.x, y, left.w, 28.0),
        &labels,
        pick(&REFRESH_CHOICES, s.settings.refresh_interval_secs),
        Action::RefreshInterval,
    );
    y += 38.0;
    c.text(
        "Opening shows saved usage. Refresh manually anytime.",
        Font::text(11.5),
        left.x + 2.0,
        y + 7.0,
        left.w,
        TEXT2,
        Align::Left,
    );
    y += 30.0;
    let left_h = y - area.y;

    // Right column: what was found, and about.
    let mut y = right.y;
    let profiles = source_profiles(s);
    let found_h = (profiles.len().max(1) as f32) * 34.0 + 34.0;
    c.fill_rrect(Rect::new(right.x, y, right.w, found_h), 14.0, CARD);
    c.text(
        "Sources on this PC",
        Font::semibold(13.0),
        right.x + 14.0,
        y + 17.0,
        right.w - 28.0,
        TEXT,
        Align::Left,
    );
    y += 32.0;
    if s.found.is_empty() {
        c.text(
            "Nothing found yet",
            Font::text(11.5),
            right.x + 14.0,
            y + 14.0,
            right.w - 28.0,
            TEXT3,
            Align::Left,
        );
        y += 34.0;
    }
    for (title, sources) in profiles {
        let r = Rect::new(right.x, y, right.w, 34.0);
        logo(c, v, sources[0].provider, r.x + 22.0, r.cy(), 16.0);
        let running = sources.iter().filter(|source| source.running).count();
        let dot = match running {
            0 => Color::white(0.25),
            n if n == sources.len() => GREEN,
            _ => ORANGE,
        };
        c.circle(r.right() - 20.0, r.y + 11.0, 3.5, dot);
        c.text(
            &title,
            Font::text(12.5),
            r.x + 38.0,
            r.y + 11.0,
            r.w - 70.0,
            if sources.iter().all(|source| source.hidden) {
                TEXT3
            } else {
                TEXT
            },
            Align::Left,
        );
        let detail = format!("{running} of {} sources available", sources.len());
        c.text(
            &detail,
            Font::text(11.0),
            r.x + 38.0,
            r.y + 25.0,
            r.w - 52.0,
            TEXT2,
            Align::Left,
        );
        let tooltip = sources
            .iter()
            .map(|source| {
                let status = source.problem.as_deref().unwrap_or(if source.running {
                    "Available"
                } else {
                    "Unavailable"
                });
                format!("{} · {status}\n{}", source.label, source.path)
            })
            .collect::<Vec<_>>()
            .join("\n");
        hits.push(Hit {
            r,
            action: Action::Tooltip(tooltip),
        });
        y += 34.0;
    }
    y += 2.0 + 12.0;
    let about = format!("UsageTray {} · {}", s.version, s.os);
    c.text(
        &about,
        Font::text(12.5),
        right.x + 2.0,
        y + 8.0,
        right.w,
        TEXT2,
        Align::Left,
    );
    y += 18.0;
    c.text(
        &s.data_dir,
        Font::text(11.5),
        right.x + 2.0,
        y + 8.0,
        right.w,
        TEXT3,
        Align::Left,
    );
    y += 26.0;
    let bw = pill_button(
        c,
        v,
        hits,
        right.x,
        y + 11.0,
        "Open data folder",
        Action::OpenDataDir,
        false,
    );
    pill_button(
        c,
        v,
        hits,
        right.x + bw + 8.0,
        y + 11.0,
        "Quit UsageTray",
        Action::Quit,
        false,
    );
    y += 24.0;
    let right_h = y - area.y;
    left_h.max(right_h) + 6.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peeks_from_core_notifications() {
        let p = Peek::from_notification("Claude ops", "5-hour limit 82% used");
        assert_eq!(p.provider, Some(Provider::Claude));
        assert_eq!(p.left, Some(18.0));
        let p = Peek::from_notification("Codex work", "Weekly limit has reset");
        assert_eq!(p.provider, Some(Provider::Codex));
        assert_eq!(p.left, Some(100.0));
        let p = Peek::from_notification("Something", "else");
        assert_eq!((p.provider, p.left), (None, None));
    }

    fn window(kind: WindowKind, left: f64) -> WindowDto {
        WindowDto {
            label: format!("{kind:?}"),
            kind,
            used_percent: 100.0 - left,
            left_percent: left,
            resets_at: None,
            reset_since_check: false,
            elapsed_percent: None,
            pace: None,
            history: Vec::new(),
        }
    }

    fn account(key: &str, windows: Vec<WindowDto>) -> AccountDto {
        AccountDto {
            key: key.into(),
            provider: Provider::Codex,
            title: format!("{key}@example.com"),
            subtitle: None,
            freshness: Freshness::Fresh,
            observed_at: Utc::now(),
            live: true,
            instances: Vec::new(),
            windows,
            extras: Vec::new(),
            note: None,
            no_source: false,
            syncing: false,
            left_percent: None,
            rules: Vec::new(),
        }
    }

    #[test]
    fn gauges_put_five_hours_inside_and_the_week_around_it() {
        let accounts = vec![
            account(
                "a",
                vec![
                    window(WindowKind::Weekly, 4.0),
                    window(WindowKind::FiveHour, 70.0),
                ],
            ),
            account("b", vec![window(WindowKind::Weekly, 60.0)]),
            account("c", vec![]),
        ];
        let g = gauges(&accounts);
        assert_eq!(g.len(), 2);
        assert_eq!(g[0].inner.left_percent, 70.0);
        assert_eq!(g[0].outer.map(|w| w.left_percent), Some(4.0));
        assert_eq!(g[0].percent_left(), 4.0);
        assert_eq!(g[0].alert, Some(Alert::Low));
        // Only a weekly limit: one ring, and it is not drawn twice.
        assert_eq!(g[1].inner.left_percent, 60.0);
        assert!(g[1].outer.is_none());
        assert_eq!(g[1].percent_left(), 60.0);
        assert_eq!(g[1].alert, None);
        assert_eq!(Alert::of(0.2), Some(Alert::Exhausted));
    }

    #[test]
    fn gauge_stale_age_formats_hours_and_days() {
        let now = Utc::now();
        let mut fresh = account("fresh", vec![window(WindowKind::FiveHour, 80.0)]);
        fresh.observed_at = now - chrono::Duration::hours(10);
        let mut stale_h = account("stale_h", vec![window(WindowKind::FiveHour, 80.0)]);
        stale_h.freshness = Freshness::Stale;
        stale_h.observed_at = now - chrono::Duration::hours(7);
        let mut stale_d = account("stale_d", vec![window(WindowKind::FiveHour, 80.0)]);
        stale_d.freshness = Freshness::Stale;
        stale_d.observed_at = now - chrono::Duration::days(9);

        let accounts = vec![fresh, stale_h, stale_d];
        let g = gauges(&accounts);
        assert_eq!(g[0].stale_age(now), None);
        assert_eq!(g[1].stale_age(now).as_deref(), Some("7h"));
        assert_eq!(g[2].stale_age(now).as_deref(), Some("9d"));
    }

    #[test]
    fn usage_cards_take_a_second_column_only_when_tall() {
        // Short: one column.
        assert_eq!(plan(&[vec![120.0], vec![100.0]], 740.0).len(), 1);
        // Tall: two, and a provider's cards stay together.
        let cols = plan(&[vec![200.0, 200.0], vec![150.0, 150.0]], 740.0);
        assert_eq!(cols, vec![vec![0, 1], vec![2, 3]]);
        // No room for two.
        assert_eq!(plan(&[vec![300.0], vec![300.0]], 400.0).len(), 1);
    }

    #[test]
    fn usage_cards_balance_columns_instead_of_stacking_one_side() {
        // Claude, Codex, then two Antigravity cards: the old greedy packing put all three
        // others under Codex and left Claude alone in a short column.
        let groups = [vec![182.0], vec![157.0], vec![265.0, 265.0]];
        let cols = plan(&groups, 740.0);
        assert_eq!(cols, vec![vec![0, 2], vec![1, 3]]);
        let heights: Vec<f32> = groups.iter().flatten().copied().collect();
        let hs: Vec<f32> = cols.iter().map(|c| stack_h(c, &heights)).collect();
        assert!((hs[0] - hs[1]).abs() < 40.0, "{hs:?}");
        // A small gain keeps a provider's cards together.
        let cols = plan(&[vec![200.0], vec![180.0], vec![150.0, 150.0]], 740.0);
        assert_eq!(cols, vec![vec![0, 1], vec![2, 3]]);
    }

    #[test]
    fn music_shows_only_while_on() {
        assert!(pages(true).contains(&Page::Music));
        assert!(!pages(false).contains(&Page::Music));
    }

    #[test]
    fn tones() {
        assert_eq!(tone(80.0), GREEN);
        assert_eq!(tone(30.0), ORANGE);
        assert_eq!(tone(5.0), RED);
    }

    #[test]
    fn alerts_distinguish_warning_and_exhausted_and_prioritize_exhausted() {
        assert_eq!(Alert::of(21.0), None);
        assert_eq!(Alert::of(20.0), Some(Alert::Low));
        assert_eq!(Alert::of(0.2), Some(Alert::Exhausted));
        assert_ne!(Alert::Low.glyph(), Alert::Exhausted.glyph());
        assert_ne!(Alert::Low.color(), Alert::Exhausted.color());

        let warn = account("warn", vec![window(WindowKind::FiveHour, 12.0)]);
        let dead = account("dead", vec![window(WindowKind::FiveHour, 0.0)]);
        let ok = account("ok", vec![window(WindowKind::FiveHour, 85.0)]);
        let accounts = [warn, ok, dead];
        let list = alerting_accounts(&accounts);
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].0.key, "dead");
        assert_eq!(list[0].2, Alert::Exhausted);
        assert_eq!(list[1].0.key, "warn");
        assert_eq!(list[1].2, Alert::Low);
    }
}
