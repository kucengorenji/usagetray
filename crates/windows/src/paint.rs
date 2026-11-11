//! Everything the notch shows, drawn immediate-mode: each frame lays out, draws, and
//! records click targets in one pass. Coordinates are DIPs from the panel's top-left.

use std::collections::HashMap;
use std::hash::{Hash, Hasher};

use chrono::{DateTime, Utc};
use usagetray_core::fmt as format;
use usagetray_core::model::{Provider, WindowKind};
use usagetray_core::pricing::{format_cost, CostMode, ESTIMATE_LABEL};
use usagetray_core::state::{
    interval_label, short_title, AccountDto, Freshness, WindowDto, REFRESH_CHOICES,
};
use usagetray_core::{StateDto, UsageReport};
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap;

use crate::anim::{Feel, Motion, MotionKey};
use crate::gfx::{v2, Align, Canvas, Color, Font, Rect};
use crate::prefs::Prefs;
use windows::Win32::Graphics::Direct2D::Common::{
    D2D1_FIGURE_BEGIN_FILLED, D2D1_FIGURE_END_CLOSED,
};

pub mod theme {
    use crate::gfx::Color;
    pub const BG: Color = Color(0.0, 0.0, 0.0, 1.0);
    pub const TEXT: Color = Color(0.961, 0.961, 0.969, 1.0);
    pub const TEXT2: Color = Color(0.922, 0.922, 0.961, 0.62);
    pub const TEXT3: Color = Color(0.922, 0.922, 0.961, 0.40);
    pub const CARD: Color = Color(1.0, 1.0, 1.0, 0.065);
    pub const HOVER: Color = Color(1.0, 1.0, 1.0, 0.10);
    pub const TRACK: Color = Color(1.0, 1.0, 1.0, 0.13);
    pub const SEP: Color = Color(1.0, 1.0, 1.0, 0.08);
    pub const GREEN: Color = Color::hex(0x30D158);
    pub const ORANGE: Color = Color::hex(0xFF9F0A);
    pub const RED: Color = Color::hex(0xFF453A);
    pub const ACCENT: Color = Color::hex(0x0A84FF);
}

use theme::*;

pub const PAD: f32 = 20.0;
pub const HEADER_H: f32 = 50.0;
pub const FOOTER_H: f32 = 34.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Page {
    Overview,
    Accounts,
    Usage,
    Settings,
}

impl Page {
    pub const ALL: [Page; 4] = [Page::Overview, Page::Accounts, Page::Usage, Page::Settings];

    pub fn index(self) -> usize {
        Page::ALL.iter().position(|p| *p == self).unwrap_or(0)
    }

    fn icon(self) -> &'static str {
        match self {
            Page::Overview => "\u{EC4A}",
            Page::Accounts => "\u{E716}",
            Page::Usage => "\u{E9D2}",
            Page::Settings => "\u{E713}",
        }
    }

    fn name(self) -> &'static str {
        match self {
            Page::Overview => "Overview",
            Page::Accounts => "Accounts",
            Page::Usage => "Usage",
            Page::Settings => "Settings",
        }
    }
}

pub const RANGES: [&str; 4] = ["24h", "7d", "30d", "90d"];
pub const GROUPS: [&str; 4] = ["provider", "model", "agent", "device"];
pub const MODES: [CostMode; 4] = [
    CostMode::Usd,
    CostMode::Credits,
    CostMode::Idr,
    CostMode::Tokens,
];

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Action {
    /// A region that only highlights under the pointer.
    Hover,
    Tooltip(String),
    Page(Page),
    Refresh,
    Start(String),
    Range(usize),
    Group(usize),
    Mode(usize),
    Notifications,
    Autostart,
    HideFullscreen,
    Minimal,
    AutoRefresh,
    RefreshInterval(usize),
    OpenDataDir,
    Quit,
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
            .filter(|p| title.starts_with(p.name()))
            .max_by_key(|p| p.name().len());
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

pub struct View<'a> {
    pub state: &'a StateDto,
    pub page: Page,
    pub usage: Option<&'a UsageReport>,
    pub range: usize,
    pub group: usize,
    pub prefs: &'a Prefs,
    pub autostart: bool,
    pub logos: &'a HashMap<Provider, ID2D1Bitmap>,
    /// Pointer position in panel coordinates.
    pub mouse: Option<(f32, f32)>,
    pub pressed: Option<&'a Action>,
    pub time: f32,
    pub now: DateTime<Utc>,
    pub scroll: f32,
    /// Live animated values; `None` paints every state at rest (stills, snapshots).
    pub motion: Option<&'a Motion>,
}

impl View<'_> {
    fn over(&self, r: Rect) -> bool {
        self.mouse.is_some_and(|(x, y)| r.contains(x, y))
    }

    /// `target`, reached by a spring when painting live.
    fn ease(&self, key: MotionKey, target: f32, feel: Feel) -> f32 {
        match self.motion {
            Some(m) => m.to(key, target, feel),
            None => target,
        }
    }

    /// How hovered the control `id` at `r` is, 0–1: quick in, softer out.
    fn hot(&self, tag: &'static str, id: u64, r: Rect) -> f32 {
        let on = self.over(r);
        let (t, feel) = if on {
            (1.0, Feel::HOVER_IN)
        } else {
            (0.0, Feel::HOVER_OUT)
        };
        self.ease((tag, id), t, feel)
    }

    /// How pressed the control is, 0–1: snaps down, eases back.
    fn down(&self, action: &Action, r: Rect) -> f32 {
        let on = self.pressed == Some(action) && self.over(r);
        let (t, feel) = if on {
            (1.0, Feel::PRESS)
        } else {
            (0.0, Feel::HOVER_OUT)
        };
        self.ease(("down", id(action)), t, feel)
    }
}

fn id(x: impl Hash) -> u64 {
    let mut h = std::collections::hash_map::DefaultHasher::new();
    x.hash(&mut h);
    h.finish()
}

/// A hover wash at strength `t`; nothing at rest.
fn wash(c: &mut Canvas, r: Rect, radius: f32, col: Color, t: f32) {
    if t > 0.004 {
        c.fill_rrect(r, radius, col.alpha(t));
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
        Provider::Grok => Color::hex(0xD6D6D6),
    }
}

fn logo(c: &mut Canvas, v: &View, p: Provider, cx: f32, cy: f32, size: f32) {
    match v.logos.get(&p) {
        Some(b) => c.image(b, Rect::new(cx - size / 2.0, cy - size / 2.0, size, size)),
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

/// How close an account is to running dry: red under 20% left, orange when a window
/// under half left is on pace to run out before it resets. `None` while it lasts.
fn risk(a: &AccountDto) -> Option<Color> {
    if a.left_percent.is_some_and(|l| l < 20.0) {
        return Some(RED);
    }
    a.windows
        .iter()
        .any(|w| w.left_percent < 50.0 && w.pace.as_ref().is_some_and(|p| p.runs_out_at.is_some()))
        .then_some(ORANGE)
}

/// Accounts about to run dry, the most urgent first.
fn at_risk(s: &StateDto) -> Vec<(&AccountDto, Color)> {
    let mut v: Vec<(&AccountDto, Color)> = s
        .accounts
        .iter()
        .filter_map(|a| risk(a).map(|c| (a, c)))
        .collect();
    v.sort_by(|(a, ca), (b, cb)| {
        (*cb == RED).cmp(&(*ca == RED)).then(
            a.left_percent
                .unwrap_or(100.0)
                .partial_cmp(&b.left_percent.unwrap_or(100.0))
                .unwrap_or(std::cmp::Ordering::Equal),
        )
    });
    v
}

/// A filled warning triangle with a dark `!`, centred on (`cx`, `cy`).
fn warn_sign(c: &mut Canvas, cx: f32, cy: f32, size: f32, col: Color) {
    if c.dry {
        return;
    }
    let (hw, h) = (size * 0.5, size * 0.88);
    let top = cy - h / 2.0;
    let tri = c.path(|s| unsafe {
        s.BeginFigure(v2(cx, top), D2D1_FIGURE_BEGIN_FILLED);
        s.AddLine(v2(cx + hw, top + h));
        s.AddLine(v2(cx - hw, top + h));
        s.EndFigure(D2D1_FIGURE_END_CLOSED);
    });
    if let Some(g) = tri {
        c.fill_geometry(&g, col);
    }
    c.text(
        "!",
        Font::display(size * 0.62, 800),
        cx - hw,
        cy + h * 0.12,
        size,
        BG,
        Align::Center,
    );
}

/// Width of one `risk_chips` chip with a logo of `size`.
fn risk_chip_w(size: f32) -> f32 {
    size + 2.0 + size * 0.7
}

/// Provider logos, each with a warning sign in its urgency colour, from `x` while they fit
/// in `room`; the rest become `+N`. Returns the width used.
fn risk_chips(
    c: &mut Canvas,
    v: &View,
    risks: &[(&AccountDto, Color)],
    x: f32,
    cy: f32,
    size: f32,
    room: f32,
) -> f32 {
    let (gap, chip) = (size * 0.45, risk_chip_w(size));
    let more_w = size * 1.4;
    let mut cx = x;
    for (i, (a, col)) in risks.iter().enumerate() {
        let rest = risks.len() - i;
        let need = chip + if rest > 1 { gap + more_w } else { 0.0 };
        if cx + need - x > room {
            c.text(
                &format!("+{rest}"),
                Font::semibold(size * 0.68).num(),
                cx,
                cy,
                more_w,
                TEXT2,
                Align::Left,
            );
            return cx + more_w - x;
        }
        logo(c, v, a.provider, cx + size / 2.0, cy, size);
        warn_sign(c, cx + size + 2.0 + size * 0.35, cy, size * 0.7, *col);
        cx += chip + gap;
    }
    (cx - gap - x).max(0.0)
}

fn banked_badge_w(c: &mut Canvas, n: &str) -> f32 {
    let (tw, _) = c.measure(n, Font::semibold(11.0).num());
    6.0 + 12.0 + 3.0 + tw + 7.0
}

/// A small pill with a reset clock and the banked count. Returns its width.
fn banked_badge(c: &mut Canvas, x: f32, cy: f32, n: &str) -> f32 {
    let w = banked_badge_w(c, n);
    let r = Rect::new(x, cy - 9.0, w, 18.0);
    c.fill_rrect(r, 9.0, ACCENT.alpha(0.18));
    c.text(
        "\u{E81C}",
        Font::icons(11.0),
        r.x + 6.0,
        cy,
        12.0,
        ACCENT,
        Align::Center,
    );
    c.text(
        n,
        Font::semibold(11.0).num(),
        r.x + 6.0 + 12.0 + 3.0,
        cy,
        w,
        ACCENT,
        Align::Left,
    );
    w
}

fn reset_badges(c: &mut Canvas, hits: &mut Vec<Hit>, badges: &[format::ResetBadge], mut x: f32, cy: f32) {
    for b in badges {
        let width = banked_badge(c, x, cy, &b.text);
        hits.push(Hit { r: Rect::new(x, cy - 9.0, width, 18.0), action: Action::Tooltip(b.tooltip.clone()) });
        x += width + 6.0;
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
    let t = v.hot("icon", id(&action), r);
    let down = v.down(&action, r);
    c.scaled(1.0 - 0.08 * down, r.cx(), r.cy(), |c| {
        wash(c, r, r.h / 2.0, HOVER, t);
        if spin {
            spinner(c, v, r.cx(), r.cy(), r.h * 0.26, TEXT);
        } else {
            c.text(
                glyph,
                Font::icons(r.h * 0.46),
                r.x,
                r.cy(),
                r.w,
                TEXT2.mix(TEXT, t),
                Align::Center,
            );
        }
    });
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
    let t = v.hot("pill", id(&action), r);
    let down = v.down(&action, r);
    let base = if accent { ACCENT } else { Color::white(0.12) };
    let fill = base
        .mix(Color::white(1.0), 0.12 * t)
        .alpha(1.0 - 0.3 * down);
    c.scaled(1.0 - 0.04 * down, r.cx(), r.cy(), |c| {
        c.fill_rrect(r, 11.0, fill);
        c.text(label, font, r.x, cy, r.w, TEXT, Align::Center);
    });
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
    let group = id(action(0));
    // The selection is one thumb that glides to the chosen segment.
    let at = v.ease(("seg", group), selected as f32, Feel::GLIDE);
    for (i, _) in labels.iter().enumerate() {
        let seg = Rect::new(r.x + 2.0 + i as f32 * w, r.y + 2.0, w, r.h - 4.0);
        let t = v.hot("seg-hot", id((group, i)), seg);
        wash(c, seg, 6.0, Color::white(0.06), t);
    }
    c.fill_rrect(
        Rect::new(r.x + 2.0 + at * w, r.y + 2.0, w, r.h - 4.0),
        6.0,
        Color::white(0.17),
    );
    for (i, l) in labels.iter().enumerate() {
        let seg = Rect::new(r.x + 2.0 + i as f32 * w, r.y + 2.0, w, r.h - 4.0);
        let near = 1.0 - (at - i as f32).abs().min(1.0);
        let col = TEXT2.mix(TEXT, near);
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

fn switch(c: &mut Canvas, v: &View, key: u64, x: f32, cy: f32, on: bool) {
    let r = Rect::new(x, cy - 10.0, 34.0, 20.0);
    let t = v.ease(("switch", key), if on { 1.0 } else { 0.0 }, Feel::GLIDE);
    c.fill_rrect(r, 10.0, Color::white(0.18).mix(GREEN, t));
    let kx = r.x + 10.0 + t * (r.w - 20.0);
    c.circle(kx, cy, 8.0, Color::white(1.0));
}

/// Usage bar: fill is used, a white tick marks how far through the window we are, and an
/// optional pill on the right shows time to reset. Same reading as the macOS bar.
fn usage_bar(c: &mut Canvas, r: Rect, w: &WindowDto, pill: Option<&str>) {
    let rad = (r.h / 2.0).min(5.0);
    c.fill_rrect(r, rad, TRACK);
    let used = (w.used_percent.clamp(0.0, 100.0) / 100.0) as f32;
    if used > 0.0 {
        let fw = (r.w * used).max(r.h.min(6.0));
        c.fill_rrect(
            Rect::new(r.x, r.y, fw.min(r.w), r.h),
            rad,
            tone(w.left_percent).alpha(0.9),
        );
    }
    let marker = w
        .elapsed_percent
        .map(|e| (r.x + r.w * (e / 100.0) as f32).clamp(r.x + 1.0, r.right() - 1.0));
    if let Some(x) = marker {
        c.fill_rect(Rect::new(x - 1.0, r.y - 2.0, 2.0, r.h + 4.0), TEXT);
    }
    if let Some(p) = pill.filter(|p| !p.is_empty()) {
        let font = Font::text(10.0).num();
        let (tw, _) = c.measure(p, font);
        let pw = tw + 10.0;
        let mut px = r.right() - pw - 2.0;
        // Keep the pace marker readable: slide the pill to its left instead of over it.
        if let Some(m) = marker {
            if m + 3.0 > px && m - 3.0 - pw >= r.x + 2.0 {
                px = m - 3.0 - pw;
            }
        }
        let pr = Rect::new(px, r.y + 2.0, pw, r.h - 4.0);
        c.fill_rrect(pr, 4.0, Color(0.0, 0.0, 0.0, 0.62));
        c.text(p, font, pr.x, pr.cy(), pr.w, TEXT, Align::Center);
    }
}

fn reset_pill(w: &WindowDto, now: DateTime<Utc>) -> String {
    match w.resets_at {
        _ if w.reset_since_check => "↻ reset".into(),
        Some(t) => format!("↻ {}", format::until(t, now)),
        None => String::new(),
    }
}

/// `9%/h · lasts` or `9%/h · out 13:21`.
fn pace_short(w: &WindowDto) -> Option<(String, bool)> {
    let p = w.pace.as_ref()?;
    Some(match (p.lasts_until_reset, p.runs_out_at) {
        (false, Some(t)) => (
            format!("{:.0}%/h · out {}", p.per_hour, format::clock(t)),
            true,
        ),
        _ => (format!("{:.0}%/h · lasts", p.per_hour), false),
    })
}

/// The two windows a compact row shows: the 5-hour and weekly ones, else the two tightest.
fn compact_windows(a: &AccountDto) -> (Vec<&WindowDto>, usize) {
    let primary: Vec<&WindowDto> = a.windows.iter().filter(|w| w.kind.is_primary()).collect();
    let mut pool = if primary.is_empty() {
        a.windows.iter().collect()
    } else {
        primary
    };
    if pool.len() > 2 {
        pool.sort_by(|x, y| {
            x.left_percent
                .partial_cmp(&y.left_percent)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        pool.truncate(2);
        let order = |w: &WindowDto| a.windows.iter().position(|x| x.label == w.label);
        pool.sort_by_key(|w| order(w));
    }
    let hidden = a.windows.len() - pool.len();
    (pool, hidden)
}

fn freshness(a: &AccountDto, now: DateTime<Utc>) -> (String, Color) {
    match a.freshness {
        _ if a.syncing => ("Updating…".into(), ACCENT),
        Freshness::Fresh => (format::ago(a.observed_at, now), TEXT3),
        Freshness::Aging => (
            format!("Aging · {}", format::ago(a.observed_at, now)),
            ORANGE,
        ),
        Freshness::Stale => (format!("Stale · {}", format::ago(a.observed_at, now)), RED),
    }
}

// ---------------------------------------------------------------------------------------
// Closed notch, peek, minimal line.

pub fn collapsed(c: &mut Canvas, v: &View, w: f32, h: f32) {
    let s = v.state;
    let cy = h / 2.0;
    let left = s.lowest.as_ref().map(|l| l.percent_left);
    gauge(c, 22.0, cy, 7.0, left, 2.4);
    let label = match left {
        Some(l) => format!("{l:.0}%"),
        None if s.refreshing || s.last_refresh.is_none() => "…".into(),
        None => "—".into(),
    };
    c.text(
        &label,
        Font::display(14.0, 600),
        36.0,
        cy,
        60.0,
        TEXT,
        Align::Left,
    );
    // Accounts about to run dry, as logos with a warning sign, right-aligned.
    let risks = at_risk(s);
    if !s.refreshing && !risks.is_empty() {
        let size = 14.0;
        let room = 3.0 * risk_chip_w(size) + 2.0 * size * 0.45;
        let dry = std::mem::replace(&mut c.dry, true);
        let used = risk_chips(c, v, &risks, 0.0, cy, size, room);
        c.dry = dry;
        risk_chips(c, v, &risks, w - 16.0 - used, cy, size, room);
        return;
    }
    // Otherwise one bar per account, height = percent left; they ripple while a refresh runs.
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

// ---------------------------------------------------------------------------------------
// Open notch: header, page, footer.

/// Natural height of the open notch for this view, for the open animation's target.
pub fn expanded_height(c: &mut Canvas, v: &View, w: f32) -> f32 {
    let dry = c.dry;
    c.dry = true;
    let mut hits = Vec::new();
    let content = page(c, v, &mut hits, w, 0.0);
    c.dry = dry;
    HEADER_H + content + FOOTER_H + 6.0
}

/// Header and page of the open notch, laid out for height `h`; the footer is drawn
/// separately (see `footer`) so it can ride the bottom edge while the height animates.
/// Returns the content height of the current page (for scrolling).
pub fn expanded(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, w: f32, h: f32) -> f32 {
    header(c, v, hits, w);
    let area = Rect::new(0.0, HEADER_H, w, h - HEADER_H - FOOTER_H);
    c.clip(area);
    let content = page(c, v, hits, w, area.y - v.scroll);
    c.unclip();
    // Hits scrolled out of view must not fire.
    hits.retain(|hit| {
        hit.r.y >= area.y - 1.0 && hit.r.y < area.bottom() || hit.r.bottom() <= area.y
    });
    // Content scrolled under the header fades out instead of being cut.
    if v.scroll > 0.5 {
        let faded = std::mem::replace(&mut c.opacity, 1.0);
        c.fill_vgradient(Rect::new(0.0, area.y, w, 14.0), BG, BG.alpha(0.0));
        c.opacity = faded;
    }
    if content > area.h + 1.0 {
        let frac = area.h / content;
        let th = (area.h * frac).max(24.0);
        let ty = area.y + (area.h - th) * (v.scroll / (content - area.h)).clamp(0.0, 1.0);
        c.fill_rrect(Rect::new(w - 6.0, ty, 3.0, th), 1.5, Color::white(0.22));
    }
    if let Some(hit) = hits.iter().rev().find(|hit| v.over(hit.r) && matches!(hit.action, Action::Tooltip(_))) {
        if let Action::Tooltip(text) = &hit.action {
            let lines: Vec<_> = text.lines().collect();
            let tw = lines.iter().map(|line| c.measure(line, Font::text(11.0)).0).fold(0.0f32, f32::max);
            let width = (tw + 20.0).min(w - 20.0);
            let height = lines.len() as f32 * 17.0 + 14.0;
            let x = hit.r.x.min(w - width - 10.0).max(10.0);
            let y = (hit.r.bottom() + 5.0).min(h - FOOTER_H - height).max(HEADER_H);
            let r = Rect::new(x, y, width, height);
            c.fill_rrect(r, 7.0, Color::hex(0x242424));
            for (i, line) in lines.iter().enumerate() {
                c.text(line, Font::text(11.0), x + 10.0, y + 15.0 + i as f32 * 17.0, width - 20.0, TEXT, Align::Left);
            }
        }
    }
    content
}

fn header(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, w: f32) {
    let s = v.state;
    let cy = 25.0;
    let mut x = PAD;
    match &s.lowest {
        Some(l) => {
            gauge(c, x + 10.0, cy, 9.0, Some(l.percent_left), 2.8);
            x += 28.0;
            x += c.text(
                &format!("{:.0}%", l.percent_left),
                Font::display(19.0, 600),
                x,
                cy,
                80.0,
                tone(l.percent_left),
                Align::Left,
            );
            let risks = at_risk(s);
            if !risks.is_empty() {
                x += 12.0;
                c.fill_rect(Rect::new(x, cy - 8.0, 1.0, 16.0), SEP);
                x += 12.0;
                risk_chips(c, v, &risks, x, cy, 18.0, w * 0.55 - x);
            }
        }
        None => {
            gauge(c, x + 10.0, cy, 9.0, None, 2.8);
            x += 28.0;
            let msg = if s.refreshing || s.last_refresh.is_none() {
                "Reading your accounts…"
            } else {
                "No limits read yet"
            };
            c.text(
                msg,
                Font::semibold(13.0),
                x,
                cy,
                w * 0.5 - x,
                TEXT,
                Align::Left,
            );
        }
    }

    let btn = Rect::new(w - PAD - 30.0, cy - 15.0, 30.0, 30.0);
    icon_button(c, v, hits, btn, "\u{E72C}", Action::Refresh, s.refreshing);
    let mut right = btn.x - 8.0;
    if s.refreshing {
        if s.sync_total > 0 {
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
        c.text(
            &msg,
            Font::text(12.5).num(),
            right - 220.0,
            cy,
            220.0,
            ACCENT,
            Align::Right,
        );
    } else {
        let mut parts = Vec::new();
        if let Some(t) = s.last_refresh {
            parts.push(format!("Updated {}", format::clock(t)));
        }
        if let Some(n) = s.next_refresh {
            parts.push(if n <= v.now {
                "next now".into()
            } else {
                format!("next in {}", format::until(n, v.now))
            });
        }
        let quiet = ["Up to date", "Refreshing", "Demo data", "Starting", ""];
        if !quiet.contains(&s.status.as_str()) {
            parts.push(s.status.clone());
        }
        let tw = c.text(
            &parts.join(" · "),
            Font::text(12.5).num(),
            right - 300.0,
            cy,
            300.0,
            TEXT3,
            Align::Right,
        );
        right -= tw + 10.0;
    }
    if s.demo {
        let font = Font::semibold(10.5);
        let (tw, _) = c.measure("DEMO DATA", font);
        let r = Rect::new(right - tw - 14.0, cy - 9.0, tw + 14.0, 18.0);
        c.fill_rrect(r, 9.0, ORANGE.alpha(0.2));
        c.text("DEMO DATA", font, r.x, cy, r.w, ORANGE, Align::Center);
    }
}

/// The page bar along the bottom edge `h`. It has its own background, with a fade above
/// it, so scrolled content passes under it instead of overlapping the dots.
pub fn footer(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, w: f32, h: f32) {
    let top = h - FOOTER_H - 2.0;
    // Painted opaque even while the notch fades: it sits on the black body, so it can
    // only hide what scrolls beneath, never show as a band.
    let faded = std::mem::replace(&mut c.opacity, 1.0);
    c.fill_vgradient(Rect::new(0.0, top - 18.0, w, 18.0), BG.alpha(0.0), BG);
    c.fill_rect(Rect::new(0.0, top, w, h - top), BG);
    c.opacity = faded;
    let cy = h - FOOTER_H / 2.0 - 2.0;
    let band = Rect::new(PAD, top, w - 2.0 * PAD, FOOTER_H);
    let idx = v.page.index();
    let n = Page::ALL.len();
    // Hovering the dots turns them into page icons; the one under the pointer (or the
    // current one) widens to show its name, inside the bar.
    let icon_font = Font::icons(12.0);
    let name_font = Font::text(11.5);
    let base = Rect::new(w / 2.0 - 90.0, cy - 13.0, 180.0, 26.0);
    let showing = v
        .mouse
        .is_some_and(|(x, y)| y >= base.y - 2.0 && y < h && (x - w / 2.0).abs() < 130.0);
    // Dots and icons are one bar in two states: crossfade between them, never swap.
    let shown = v.ease(
        ("bar", 0),
        if showing { 1.0 } else { 0.0 },
        if showing {
            Feel::HOVER_IN
        } else {
            Feel::HOVER_OUT
        },
    );
    if showing {
        // The bar's hover region goes first: later hits win, and the pills sit on top.
        hits.push(Hit {
            r: Rect::new(w / 2.0 - 130.0, base.y - 2.0, 260.0, h - base.y + 2.0),
            action: Action::Hover,
        });
    } else {
        hits.push(Hit {
            r: base,
            action: Action::Hover,
        });
    }
    let faded = c.opacity;
    if shown > 0.004 {
        // Which pill is named depends on the layout it changes, so settle it in two passes.
        let label_of = |c: &mut Canvas, i: usize| c.measure(Page::ALL[i].name(), name_font).0;
        let mut widths: Vec<f32> = vec![30.0; n];
        let pointer_x = v.mouse.filter(|_| showing).map(|m| m.0).unwrap_or(-1.0);
        let mut named = idx;
        let total = |ws: &[f32]| ws.iter().sum::<f32>() + (n - 1) as f32 * 4.0;
        for _ in 0..2 {
            widths = (0..n)
                .map(|i| {
                    if i == named {
                        30.0 + label_of(c, i) + 8.0
                    } else {
                        30.0
                    }
                })
                .collect();
            let mut x = w / 2.0 - total(&widths) / 2.0;
            for (i, wd) in widths.iter().enumerate() {
                if pointer_x >= x && pointer_x < x + wd {
                    named = i;
                }
                x += wd + 4.0;
            }
        }
        // Pills widen and narrow in place as the name moves between them.
        let widths: Vec<f32> = widths
            .iter()
            .enumerate()
            .map(|(i, &t)| v.ease(("bar-w", i as u64), t, Feel::GLIDE))
            .collect();
        c.opacity = faded * shown;
        let mut x = w / 2.0 - total(&widths) / 2.0;
        for (i, p) in Page::ALL.iter().enumerate() {
            let r = Rect::new(x, cy - 11.0, widths[i], 22.0);
            let t = v.hot("bar-pill", i as u64, r);
            let sel = v.ease(
                ("bar-sel", i as u64),
                if i == idx { 1.0 } else { 0.0 },
                Feel::GLIDE,
            );
            wash(c, r, 8.0, Color::white(0.09), t * (1.0 - sel));
            wash(c, r, 8.0, Color::white(0.18), sel);
            let col = TEXT2.mix(TEXT, t.max(sel));
            c.text(p.icon(), icon_font, r.x, r.cy(), 30.0, col, Align::Center);
            let room = r.w - 30.0;
            if room > 4.0 {
                // The name is revealed by its pill growing, not squeezed into it.
                let full = label_of(c, i) + 8.0;
                c.clip(Rect::new(r.x + 26.0, r.y, room, r.h));
                c.text(
                    p.name(),
                    name_font,
                    r.x + 28.0,
                    r.cy(),
                    full,
                    col.alpha((room / full).clamp(0.0, 1.0)),
                    Align::Left,
                );
                c.unclip();
            }
            if showing {
                hits.push(Hit {
                    r,
                    action: Action::Page(*p),
                });
            }
            x += widths[i] + 4.0;
        }
    }
    if shown < 0.996 {
        c.opacity = faded * (1.0 - shown);
        // The current page's dot stretches; neighbours hand the width over as pages change.
        let dws: Vec<f32> = (0..n)
            .map(|i| {
                v.ease(
                    ("dot", i as u64),
                    if i == idx { 18.0 } else { 6.0 },
                    Feel::GLIDE,
                )
            })
            .collect();
        let dots_w = dws.iter().sum::<f32>() + (n - 1) as f32 * 6.0;
        let mut x = w / 2.0 - dots_w / 2.0;
        for dw in dws {
            let on = ((dw - 6.0) / 12.0).clamp(0.0, 1.0);
            c.fill_rrect(
                Rect::new(x, cy - 3.0, dw, 6.0),
                3.0,
                Color::white(0.32 + 0.58 * on),
            );
            x += dw + 6.0;
        }
    }
    c.opacity = faded;
    for (dir, glyph, x) in [
        (-1i32, "\u{E76B}", band.x),
        (1, "\u{E76C}", band.right() - 26.0),
    ] {
        let target = idx as i32 + dir;
        if target < 0 || target >= n as i32 {
            continue;
        }
        let r = Rect::new(x, cy - 12.0, 26.0, 24.0);
        let action = Action::Page(Page::ALL[target as usize]);
        let t = v.hot("arrow", dir as u64, r);
        let down = v.down(&action, r);
        c.scaled(1.0 - 0.1 * down, r.cx(), r.cy(), |c| {
            wash(c, r, 12.0, HOVER, t);
            c.text(
                glyph,
                Font::icons(11.0),
                r.x + 2.0 * dir as f32 * down,
                r.cy(),
                r.w,
                TEXT2.mix(TEXT, t),
                Align::Center,
            );
        });
        hits.push(Hit { r, action });
    }
}

fn page(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, w: f32, top: f32) -> f32 {
    let area = Rect::new(PAD, top, w - 2.0 * PAD, 0.0);
    match v.page {
        Page::Overview => overview(c, v, hits, area),
        Page::Accounts => accounts(c, v, hits, area),
        Page::Usage => usage(c, v, hits, area),
        Page::Settings => settings(c, v, hits, area),
    }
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
            "No supported AI app or CLI was found.",
            "Sign in to your AI app (on Windows or in WSL), then press Refresh.",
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
// Overview: one dense row per account, the two windows that matter.

const ROW_H: f32 = 58.0;

fn overview(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let s = v.state;
    if s.accounts.is_empty() {
        return empty_state(c, v, area);
    }
    let mut y = area.y + 2.0;
    let name_w = (area.w * 0.33).floor();
    let meter_w = ((area.w - name_w - 12.0 - 2.0 * 14.0) / 2.0).floor();
    let mut last: Option<Provider> = None;
    for a in &s.accounts {
        if last.is_some() && last != Some(a.provider) {
            c.fill_rect(Rect::new(area.x + 10.0, y + 2.0, area.w - 20.0, 1.0), SEP);
            y += 5.0;
        }
        last = Some(a.provider);
        let row = Rect::new(area.x, y, area.w, ROW_H);
        let t = v.hot("row", id((&a.provider, &a.title, &a.subtitle)), row);
        wash(c, row, 12.0, Color::white(0.05), t);
        hits.push(Hit {
            r: row,
            action: Action::Page(Page::Accounts),
        });
        logo(c, v, a.provider, row.x + 22.0, row.cy(), 24.0);
        let nx = row.x + 44.0;
        let nw = name_w - 44.0;
        let badges = format::reset_badges(a, v.now);
        let bw: f32 = badges.iter().map(|b| banked_badge_w(c, &b.text) + 6.0).sum();
        let tw = c.text(
            &a.title,
            Font::semibold(14.0),
            nx,
            row.y + 19.0,
            nw - bw,
            TEXT,
            Align::Left,
        );
        reset_badges(c, hits, &badges, nx + tw + 6.0, row.y + 19.0);
        let (shown, hidden) = compact_windows(a);
        // Second line: what tells accounts apart (plan, workspace), plus freshness when it
        // matters. Parts that repeat the title, like "a@b.c's Organization", are dropped.
        let mut sub: Vec<(String, Color)> = Vec::new();
        let who = short_title(&a.title);
        for part in a.subtitle.iter().flat_map(|s| s.split(" · ")) {
            if !part.contains(&a.title) && !part.starts_with(&format!("{who}'")) {
                sub.push((part.to_string(), TEXT3));
            }
        }
        if hidden > 0 {
            let plural = if hidden == 1 { "" } else { "s" };
            sub.push((format!("+{hidden} limit{plural}"), TEXT3));
        }
        // Age goes last and short; its colour already says aging or stale.
        match a.freshness {
            _ if a.syncing => sub.push(("Updating…".into(), ACCENT)),
            Freshness::Fresh => {}
            Freshness::Aging => sub.push((format::ago(a.observed_at, v.now), ORANGE)),
            Freshness::Stale => sub.push((format::ago(a.observed_at, v.now), RED)),
        }
        let mut sx = nx;
        if a.syncing {
            spinner(c, v, sx + 5.0, row.y + 40.0, 4.5, ACCENT);
            sx += 14.0;
        }
        for (i, (t, col)) in sub.iter().enumerate() {
            let t = if i > 0 { format!(" · {t}") } else { t.clone() };
            let room = nw - (sx - nx);
            if room <= 8.0 {
                break;
            }
            sx += c.text(
                &t,
                Font::text(12.0),
                sx,
                row.y + 40.0,
                room,
                *col,
                Align::Left,
            );
        }
        let mut mx = row.x + name_w + 12.0;
        // A lone weekly limit (Grok) lines up under the other rows' Weekly column.
        if let [w] = shown.as_slice() {
            if matches!(w.kind, WindowKind::Weekly | WindowKind::WeeklyScoped) {
                mx += meter_w + 14.0;
            }
        }
        for w in shown.iter().take(2) {
            meter(c, v, Rect::new(mx, row.y, meter_w, ROW_H), w);
            mx += meter_w + 14.0;
        }
        if shown.is_empty() {
            let msg = a
                .note
                .as_deref()
                .or(a.hint.as_deref())
                .unwrap_or("No limits reported");
            c.text(
                msg,
                Font::text(12.5),
                mx,
                row.cy(),
                meter_w * 2.0,
                TEXT3,
                Align::Left,
            );
        }
        y += ROW_H + 2.0;
    }
    y - area.y + 4.0
}

/// Label and percent over a slim bar, reset and pace under it.
fn meter(c: &mut Canvas, v: &View, r: Rect, w: &WindowDto) {
    let top = r.y + 15.0;
    let pct = format!("{:.0}%", w.used_percent);
    let pw = c.text(
        &pct,
        Font::semibold(13.0).num(),
        r.right() - 60.0,
        top,
        60.0,
        tone(w.left_percent),
        Align::Right,
    );
    c.text(
        &w.label,
        Font::text(12.5),
        r.x,
        top,
        r.w - pw - 8.0,
        TEXT2,
        Align::Left,
    );
    let bar = Rect::new(r.x, r.y + 26.0, r.w, 7.0);
    usage_bar(c, bar, w, None);
    let by = r.y + 45.0;
    let reset = reset_pill(w, v.now);
    let rw = c.text(
        &reset,
        Font::text(11.5).num(),
        r.x,
        by,
        r.w * 0.5,
        TEXT3,
        Align::Left,
    );
    if let Some((p, bad)) = pace_short(w) {
        c.text(
            &p,
            Font::text(11.5).num(),
            r.x + rw + 6.0,
            by,
            r.w - rw - 6.0,
            if bad { RED } else { TEXT3 },
            Align::Right,
        );
    }
}

// ---------------------------------------------------------------------------------------
// Accounts: the macOS card, every window, instances and Start buttons.

fn accounts(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let s = v.state;
    if s.accounts.is_empty() {
        return empty_state(c, v, area);
    }
    const GAP: f32 = 10.0;
    let card_w = ((area.w - GAP) / 2.0).floor();
    let mut y = area.y + 2.0;
    for p in &s.providers {
        let cy = y + 11.0;
        logo(c, v, p.provider, area.x + 9.0, cy, 18.0);
        let nw = c.text(
            p.provider.name(),
            Font::semibold(14.5),
            area.x + 26.0,
            cy,
            200.0,
            TEXT,
            Align::Left,
        );
        let mut summary = format!(
            "{} account{}",
            p.accounts,
            if p.accounts == 1 { "" } else { "s" }
        );
        if let (Some(a), Some(l)) = (&p.best_account, p.best_left) {
            summary.push_str(&format!(" · most room: {} ({l:.0}% left)", short_title(a)));
        }
        c.text(
            &summary,
            Font::text(12.5),
            area.x + 34.0 + nw,
            cy + 0.5,
            area.w - nw - 40.0,
            TEXT3,
            Align::Left,
        );
        y += 26.0;
        let list: Vec<&AccountDto> = s
            .accounts
            .iter()
            .filter(|a| a.provider == p.provider)
            .collect();
        for pair in list.chunks(2) {
            let dry = c.dry;
            c.dry = true;
            let mut scratch = Vec::new();
            let h = pair
                .iter()
                .map(|a| card(c, v, &mut scratch, a, Rect::new(0.0, 0.0, card_w, 0.0)))
                .fold(0.0f32, f32::max);
            c.dry = dry;
            for (i, a) in pair.iter().enumerate() {
                let r = Rect::new(area.x + i as f32 * (card_w + GAP), y, card_w, h);
                c.fill_rrect(r, 14.0, CARD);
                card(c, v, hits, a, r);
            }
            y += h + GAP;
        }
        y += 6.0;
    }
    y - area.y
}

/// Draws one account card's content inside `r` and returns the height it needs.
fn card(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, a: &AccountDto, r: Rect) -> f32 {
    const P: f32 = 14.0;
    let inner = r.w - 2.0 * P;
    let x = r.x + P;
    let mut y = r.y + P;

    let (fresh, fcol) = freshness(a, v.now);
    let fw = c.measure(&fresh, Font::text(12.0)).0;
    let mut tx = x;
    if a.syncing {
        spinner(c, v, r.right() - P - fw - 12.0, y + 9.0, 5.0, ACCENT);
    }
    c.text(
        &fresh,
        Font::text(12.0),
        r.right() - P - fw,
        y + 9.0,
        fw + 1.0,
        fcol,
        Align::Left,
    );
    let badges = format::reset_badges(a, v.now);
    let bw: f32 = badges.iter().map(|b| banked_badge_w(c, &b.text) + 6.0).sum();
    let tw_max = inner - fw - bw - if a.syncing { 26.0 } else { 10.0 };
    tx += c.text(
        &a.title,
        Font::semibold(14.0),
        tx,
        y + 9.0,
        tw_max,
        TEXT,
        Align::Left,
    );
    reset_badges(c, hits, &badges, tx + 6.0, y + 9.0);
    y += 21.0;
    if let Some(sub) = &a.subtitle {
        c.text(sub, Font::text(12.5), x, y + 8.0, inner, TEXT2, Align::Left);
        y += 19.0;
    }

    // Instance chips flow onto more lines when they do not fit.
    let mut cx = x;
    let chip_h = 20.0;
    y += 4.0;
    for chip in &a.instances {
        let (dot, dcol) = match (chip.known, chip.running) {
            (false, _) => ("◌", TEXT3),
            (true, true) => ("●", GREEN),
            (true, false) => ("○", TEXT3),
        };
        let lw = c.measure(&chip.label, Font::text(12.0)).0;
        let start_w = if chip.can_start {
            c.measure("Start", Font::semibold(11.0)).0 + 26.0
        } else {
            0.0
        };
        let need = 14.0 + lw + start_w + 12.0;
        if cx > x && cx + need > x + inner {
            cx = x;
            y += chip_h + 4.0;
        }
        let cyy = y + chip_h / 2.0;
        c.text(dot, Font::text(9.0), cx, cyy, 12.0, dcol, Align::Left);
        c.text(
            &chip.label,
            Font::text(12.0),
            cx + 13.0,
            cyy,
            lw + 1.0,
            TEXT2,
            Align::Left,
        );
        cx += 13.0 + lw + 6.0;
        if chip.can_start {
            cx += pill_button(
                c,
                v,
                hits,
                cx,
                cyy,
                "Start",
                Action::Start(chip.id.clone()),
                true,
            ) + 6.0;
        }
        cx += 6.0;
    }
    y += chip_h + 8.0;

    const LABEL_W: f32 = 92.0;
    const PCT_W: f32 = 66.0;
    for w in &a.windows {
        let long = c.measure(&w.label, Font::text(12.5)).0 > LABEL_W;
        let mut bx = x + LABEL_W + 8.0;
        if long {
            c.text(
                &w.label,
                Font::text(12.5),
                x,
                y + 7.0,
                inner,
                TEXT,
                Align::Left,
            );
            y += 18.0;
            bx = x;
        } else {
            c.text(
                &w.label,
                Font::text(12.5),
                x,
                y + 9.0,
                LABEL_W,
                TEXT,
                Align::Left,
            );
        }
        let bar = Rect::new(bx, y + 1.0, x + inner - PCT_W - 6.0 - bx, 16.0);
        usage_bar(c, bar, w, Some(&reset_pill(w, v.now)));
        c.text(
            &format!("{:.0}% used", w.used_percent),
            Font::semibold(12.5).num(),
            x + inner - PCT_W,
            y + 9.0,
            PCT_W,
            tone(w.left_percent),
            Align::Right,
        );
        y += 21.0;
        let mut parts: Vec<(String, Color)> = Vec::new();
        if w.reset_since_check {
            parts.push(("reset since last check".into(), TEXT3));
        } else if let Some(t) = w.resets_at {
            parts.push((format!("resets {}", format::clock(t)), TEXT3));
        }
        if let Some((p, bad)) = pace_short(w) {
            parts.push((p, if bad { RED } else { TEXT3 }));
        }
        if !parts.is_empty() {
            let mut px = bx;
            for (i, (t, col)) in parts.iter().enumerate() {
                let t = if i > 0 {
                    format!("  ·  {t}")
                } else {
                    t.clone()
                };
                px += c.text(
                    &t,
                    Font::text(11.5).num(),
                    px,
                    y + 7.0,
                    x + inner - px,
                    *col,
                    Align::Left,
                );
            }
            y += 17.0;
        }
        y += 5.0;
    }
    for e in a.extras.iter().filter(|e| e.reset.is_none()) {
        c.text(
            &format!("{}: {}", e.label, e.detail),
            Font::text(12.0),
            x,
            y + 8.0,
            inner,
            TEXT2,
            Align::Left,
        );
        y += 18.0;
    }
    for t in [&a.note, &a.hint].into_iter().flatten() {
        c.text(t, Font::text(12.0), x, y + 8.0, inner, ORANGE, Align::Left);
        y += 18.0;
    }
    y - r.y + P - 5.0
}

// ---------------------------------------------------------------------------------------
// Usage: tokens and estimated cost.

fn usage(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let mut y = area.y + 4.0;
    let mode_i = MODES
        .iter()
        .position(|m| *m == v.state.settings.cost_mode)
        .unwrap_or(0);
    let ranges: Vec<String> = RANGES.iter().map(|s| s.to_string()).collect();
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
            let t = v.hot("bar", id(&d.day), slot_r);
            c.fill_rrect(br, (bw / 2.0).min(3.0), ACCENT.alpha(0.85).mix(TEXT, t));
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
        let t = v.hot("usage-row", id((&row.provider, &row.group)), rr);
        wash(c, rr, 8.0, Color::white(0.05), t);
        let mut nx = area.x + 10.0;
        if let Some(p) = Provider::from_id(&row.provider) {
            logo(c, v, p, nx + 7.0, rr.cy(), 14.0);
            nx += 22.0;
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

fn settings(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, area: Rect) -> f32 {
    let s = v.state;
    let col_w = ((area.w - 16.0) / 2.0).floor();
    let left = Rect::new(area.x, area.y + 2.0, col_w, 0.0);
    let right = Rect::new(area.x + col_w + 16.0, area.y + 2.0, col_w, 0.0);

    // Left column: behaviour.
    let mut y = left.y;
    let toggles: [(&str, &str, bool, Action); 5] = [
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
            "Refresh automatically",
            "Off: limits update only from the refresh button",
            s.settings.auto_refresh,
            Action::AutoRefresh,
        ),
    ];
    let box_h = toggles.len() as f32 * 48.0;
    c.fill_rrect(Rect::new(left.x, y, left.w, box_h), 14.0, CARD);
    for (i, (title, sub, on, action)) in toggles.into_iter().enumerate() {
        let r = Rect::new(left.x, y, left.w, 48.0);
        let t = v.hot("toggle", id(&action), r);
        wash(c, r.inset(3.0, 3.0), 11.0, Color::white(0.04), t);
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
        switch(c, v, id(&action), r.right() - 48.0, r.cy(), on);
        if i > 0 {
            c.fill_rect(Rect::new(r.x + 14.0, r.y, r.w - 28.0, 1.0), SEP);
        }
        hits.push(Hit { r, action });
        y += 48.0;
    }
    if !s.settings.auto_refresh {
        return (y - area.y).max(settings_right(c, v, hits, right, area)) + 6.0;
    }
    y += 14.0;
    let labels: Vec<String> = REFRESH_CHOICES.iter().map(|s| interval_label(*s)).collect();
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
    left_h.max(settings_right(c, v, hits, right, area)) + 6.0
}

/// Right column of Settings: what was found, and about. Returns its height.
fn settings_right(c: &mut Canvas, v: &View, hits: &mut Vec<Hit>, right: Rect, area: Rect) -> f32 {
    let s = v.state;
    let mut y = right.y;
    let found_h = (s.found.len().max(1) as f32) * 34.0 + 34.0;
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
    for f in &s.found {
        let r = Rect::new(right.x, y, right.w, 34.0);
        logo(c, v, f.provider, r.x + 22.0, r.cy(), 16.0);
        let dot = if f.running { GREEN } else { Color::white(0.25) };
        c.circle(r.right() - 20.0, r.y + 11.0, 3.5, dot);
        let title = format!("{} {}", f.provider.name(), f.label);
        c.text(
            &title,
            Font::text(12.5),
            r.x + 38.0,
            r.y + 11.0,
            r.w - 70.0,
            TEXT,
            Align::Left,
        );
        let detail = f.problem.clone().unwrap_or_else(|| f.path.clone());
        let dcol = if f.problem.is_some() { ORANGE } else { TEXT3 };
        c.text(
            &detail,
            Font::text(11.0),
            r.x + 38.0,
            r.y + 25.0,
            r.w - 52.0,
            dcol,
            Align::Left,
        );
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
    y - area.y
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
        let p = Peek::from_notification("Grok mikel", "Weekly limit 82% used");
        assert_eq!(p.provider, Some(Provider::Grok));
        let p = Peek::from_notification("Something", "else");
        assert_eq!((p.provider, p.left), (None, None));
    }

    fn account(windows: &[(f64, bool)]) -> AccountDto {
        let windows: Vec<WindowDto> = windows
            .iter()
            .map(|&(left, runs_out)| WindowDto {
                label: "Weekly".into(),
                kind: WindowKind::Weekly,
                used_percent: 100.0 - left,
                left_percent: left,
                resets_at: None,
                reset_since_check: false,
                elapsed_percent: None,
                pace: Some(usagetray_core::state::PaceDto {
                    per_hour: 1.0,
                    runs_out_at: runs_out.then(Utc::now),
                    lasts_until_reset: !runs_out,
                }),
                history: vec![],
            })
            .collect();
        AccountDto {
            key: "k".into(),
            provider: Provider::Codex,
            title: "t".into(),
            subtitle: None,
            freshness: Freshness::Fresh,
            observed_at: Utc::now(),
            live: true,
            instances: vec![],
            left_percent: windows.iter().map(|w| w.left_percent).reduce(f64::min),
            windows,
            extras: vec![],
            note: None,
            hint: None,
            syncing: false,
        }
    }

    #[test]
    fn risk_flags_only_what_is_about_to_run_dry() {
        assert_eq!(risk(&account(&[(17.0, false)])), Some(RED));
        assert_eq!(risk(&account(&[(80.0, false), (40.0, true)])), Some(ORANGE));
        // On pace to run out, but most of it is still there.
        assert_eq!(risk(&account(&[(73.0, true)])), None);
        assert_eq!(risk(&account(&[(30.0, false)])), None);
    }

    #[test]
    fn tones() {
        assert_eq!(tone(80.0), GREEN);
        assert_eq!(tone(30.0), ORANGE);
        assert_eq!(tone(5.0), RED);
    }
}
