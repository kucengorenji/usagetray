//! Small AppKit helpers. Everything that needs `unsafe` or `msg_send!` lives here.

use objc2::rc::Retained;
use objc2::runtime::{AnyObject, Sel};
use objc2::{define_class, msg_send, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{
    NSBox, NSBoxType, NSButton, NSColor, NSFont, NSFontWeightRegular, NSLayoutAttribute,
    NSLineBreakMode, NSStackView, NSStackViewDistribution, NSTextField,
    NSUserInterfaceLayoutOrientation, NSView,
};
use std::cell::{Cell, RefCell};

use objc2::{AllocAnyThread, DefinedClass};
use objc2_app_kit::{
    NSAttributedStringNSStringDrawing, NSBezierPath, NSFontAttributeName,
    NSForegroundColorAttributeName, NSProgressIndicator, NSProgressIndicatorStyle,
};
use objc2_foundation::{
    NSAttributedString, NSDictionary, NSEdgeInsets, NSPoint, NSRect, NSSize, NSString,
};

define_class!(
    // SAFETY: NSView has no subclassing requirements; FlippedView does not implement Drop.
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "UTFlippedView"]
    pub struct FlippedView;

    impl FlippedView {
        #[unsafe(method(isFlipped))]
        fn is_flipped(&self) -> bool {
            true
        }
    }
);

impl FlippedView {
    pub fn new(mtm: MainThreadMarker) -> Retained<Self> {
        // SAFETY: plain `init` on a fresh NSView subclass.
        unsafe { msg_send![Self::alloc(mtm), init] }
    }
}

pub struct BarIvars {
    used: Cell<f64>,
    /// Elapsed share of the window, or negative for none.
    marker: Cell<f64>,
    tone: Cell<u8>,
    pill: RefCell<String>,
}

define_class!(
    // SAFETY: NSView has no subclassing requirements; UsageBar does not implement Drop.
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "UTUsageBar"]
    #[ivars = BarIvars]
    pub struct UsageBar;

    impl UsageBar {
        #[unsafe(method(drawRect:))]
        fn draw_rect(&self, _dirty: NSRect) {
            self.draw();
        }
    }
);

const BAR_H: f64 = 18.0;

impl UsageBar {
    /// T3-style bar: fill = used, white line = how far through the window we are,
    /// pill on the right = time to reset.
    pub fn new(
        mtm: MainThreadMarker,
        used: f64,
        elapsed: Option<f64>,
        left: f64,
        pill: &str,
        width: f64,
    ) -> Retained<Self> {
        let tone = if left >= 50.0 {
            0
        } else if left >= 20.0 {
            1
        } else {
            2
        };
        let this = Self::alloc(mtm).set_ivars(BarIvars {
            used: Cell::new(used.clamp(0.0, 100.0)),
            marker: Cell::new(elapsed.unwrap_or(-1.0)),
            tone: Cell::new(tone),
            pill: RefCell::new(pill.to_string()),
        });
        // SAFETY: NSView's designated initializer.
        let v: Retained<Self> = unsafe {
            msg_send![super(this), initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(width, BAR_H))]
        };
        v.widthAnchor()
            .constraintEqualToConstant(width)
            .setActive(true);
        v.heightAnchor()
            .constraintEqualToConstant(BAR_H)
            .setActive(true);
        v
    }

    fn draw(&self) {
        let b = self.bounds();
        let w = b.size.width;
        let track = NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(b, 5.0, 5.0);
        NSColor::quaternaryLabelColor().setFill();
        track.fill();
        let iv = self.ivars();
        let fill_w = w * iv.used.get() / 100.0;
        if fill_w > 0.0 {
            let color = match iv.tone.get() {
                0 => NSColor::systemGreenColor(),
                1 => NSColor::systemOrangeColor(),
                _ => NSColor::systemRedColor(),
            };
            color.colorWithAlphaComponent(0.85).setFill();
            let r = NSRect::new(b.origin, NSSize::new(fill_w.min(w), b.size.height));
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(r, 5.0, 5.0).fill();
        }
        let m = iv.marker.get();
        if m >= 0.0 {
            let x = (w * m / 100.0).clamp(1.0, w - 2.0);
            NSColor::labelColor().setFill();
            NSBezierPath::bezierPathWithRect(NSRect::new(
                NSPoint::new(x - 1.0, 0.0),
                NSSize::new(2.0, b.size.height),
            ))
            .fill();
        }
        let pill = iv.pill.borrow();
        if !pill.is_empty() {
            let font = NSFont::monospacedDigitSystemFontOfSize_weight(10.0, unsafe {
                NSFontWeightRegular
            });
            let color = NSColor::labelColor();
            let keys: [&objc2_foundation::NSString; 2] =
                unsafe { [NSFontAttributeName, NSForegroundColorAttributeName] };
            let vals: [&AnyObject; 2] = [&font, &color];
            let attrs = NSDictionary::from_slices(&keys, &vals);
            // SAFETY: attribute values have the types AppKit expects for these keys.
            let text = unsafe {
                NSAttributedString::initWithString_attributes(
                    NSAttributedString::alloc(),
                    &ns(&pill),
                    Some(&attrs),
                )
            };
            let size = text.size();
            let pw = size.width + 10.0;
            let pr = NSRect::new(
                NSPoint::new(w - pw - 2.0, 2.0),
                NSSize::new(pw, b.size.height - 4.0),
            );
            NSColor::windowBackgroundColor()
                .colorWithAlphaComponent(0.75)
                .setFill();
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(pr, 4.0, 4.0).fill();
            text.drawAtPoint(NSPoint::new(
                pr.origin.x + 5.0,
                (b.size.height - size.height) / 2.0,
            ));
        }
    }
}

/// Determinate bar for "n of total" progress.
pub fn progress(
    mtm: MainThreadMarker,
    done: f64,
    total: f64,
    width: f64,
) -> Retained<NSProgressIndicator> {
    let p = NSProgressIndicator::new(mtm);
    p.setStyle(NSProgressIndicatorStyle::Bar);
    p.setIndeterminate(false);
    p.setControlSize(objc2_app_kit::NSControlSize::Small);
    p.setMinValue(0.0);
    p.setMaxValue(total.max(1.0));
    p.setDoubleValue(done);
    fixed_width(&p, width);
    p
}

/// Small spinning indicator shown while an account is syncing.
pub fn spinner(mtm: MainThreadMarker) -> Retained<NSProgressIndicator> {
    let p = NSProgressIndicator::new(mtm);
    p.setStyle(NSProgressIndicatorStyle::Spinning);
    p.setControlSize(objc2_app_kit::NSControlSize::Small);
    p.setDisplayedWhenStopped(false);
    fixed_width(&p, 14.0);
    p.heightAnchor()
        .constraintEqualToConstant(14.0)
        .setActive(true);
    // SAFETY: plain animation start on the main thread.
    unsafe { p.startAnimation(None) };
    p
}

pub fn ns(s: &str) -> Retained<NSString> {
    NSString::from_str(s)
}

pub enum Tone {
    Primary,
    Secondary,
    Green,
    Yellow,
    Red,
    Accent,
}

pub fn label(
    mtm: MainThreadMarker,
    text: &str,
    size: f64,
    bold: bool,
    tone: Tone,
) -> Retained<NSTextField> {
    let l = NSTextField::labelWithString(&ns(text), mtm);
    let font = if bold {
        NSFont::boldSystemFontOfSize(size)
    } else {
        NSFont::monospacedDigitSystemFontOfSize_weight(size, unsafe { NSFontWeightRegular })
    };
    l.setFont(Some(&font));
    let color = match tone {
        Tone::Primary => NSColor::labelColor(),
        Tone::Secondary => NSColor::secondaryLabelColor(),
        Tone::Green => NSColor::systemGreenColor(),
        Tone::Yellow => NSColor::systemOrangeColor(),
        Tone::Red => NSColor::systemRedColor(),
        Tone::Accent => NSColor::controlAccentColor(),
    };
    l.setTextColor(Some(&color));
    l.setLineBreakMode(NSLineBreakMode::ByTruncatingTail);
    l
}

pub fn mono(mtm: MainThreadMarker, text: &str, size: f64) -> Retained<NSTextField> {
    let l = NSTextField::labelWithString(&ns(text), mtm);
    l.setFont(Some(&NSFont::monospacedSystemFontOfSize_weight(
        size,
        unsafe { NSFontWeightRegular },
    )));
    l.setSelectable(true);
    l
}

pub fn tone_for_left(left: f64) -> Tone {
    if left >= 50.0 {
        Tone::Green
    } else if left >= 20.0 {
        Tone::Yellow
    } else {
        Tone::Red
    }
}

/// Horizontal row that keeps each item's own width. `Fill` would squash the last chip.
pub fn flow_row(mtm: MainThreadMarker, spacing: f64) -> Retained<NSStackView> {
    let s = stack(mtm, false, spacing);
    s.setDistribution(NSStackViewDistribution::EqualSpacing);
    s
}

pub fn stack(mtm: MainThreadMarker, vertical: bool, spacing: f64) -> Retained<NSStackView> {
    let s = NSStackView::new(mtm);
    if vertical {
        s.setOrientation(NSUserInterfaceLayoutOrientation::Vertical);
        s.setAlignment(NSLayoutAttribute::Leading);
    } else {
        s.setOrientation(NSUserInterfaceLayoutOrientation::Horizontal);
        s.setAlignment(NSLayoutAttribute::CenterY);
        s.setDistribution(NSStackViewDistribution::Fill);
    }
    s.setSpacing(spacing);
    s
}

pub fn insets(s: &NSStackView, v: f64, h: f64) {
    s.setEdgeInsets(NSEdgeInsets {
        top: v,
        left: h,
        bottom: v,
        right: h,
    });
}

pub fn fixed_width(v: &NSView, w: f64) {
    v.widthAnchor().constraintEqualToConstant(w).setActive(true);
}

pub fn separator(mtm: MainThreadMarker, width: f64) -> Retained<NSBox> {
    let b = NSBox::new(mtm);
    b.setBoxType(NSBoxType::Separator);
    fixed_width(&b, width);
    b
}

pub fn button(
    mtm: MainThreadMarker,
    title: &str,
    target: &AnyObject,
    action: Sel,
    tag: isize,
) -> Retained<NSButton> {
    // SAFETY: target outlives the button (it is the app controller) and `action` exists on it.
    let b = unsafe {
        NSButton::buttonWithTitle_target_action(&ns(title), Some(target), Some(action), mtm)
    };
    b.setTag(tag);
    b
}

pub fn checkbox(
    mtm: MainThreadMarker,
    title: &str,
    on: bool,
    target: &AnyObject,
    action: Sel,
) -> Retained<NSButton> {
    // SAFETY: as in `button`.
    let b = unsafe {
        NSButton::checkboxWithTitle_target_action(&ns(title), Some(target), Some(action), mtm)
    };
    b.setState(if on { 1 } else { 0 });
    b
}

/// Draw `text` at `at` (bottom-left) in the current graphics context.
fn draw_text(text: &str, size: f64, bold: bool, color: &NSColor, at: NSPoint) -> NSSize {
    let font = if bold {
        NSFont::boldSystemFontOfSize(size)
    } else {
        NSFont::monospacedDigitSystemFontOfSize_weight(size, unsafe { NSFontWeightRegular })
    };
    // SAFETY: reading AppKit attribute key constants.
    let keys: [&NSString; 2] = unsafe { [NSFontAttributeName, NSForegroundColorAttributeName] };
    let vals: [&AnyObject; 2] = [&font, color];
    let attrs = NSDictionary::from_slices(&keys, &vals);
    // SAFETY: attribute values have the types AppKit expects for these keys.
    let s = unsafe {
        NSAttributedString::initWithString_attributes(
            NSAttributedString::alloc(),
            &ns(text),
            Some(&attrs),
        )
    };
    s.drawAtPoint(at);
    s.size()
}

define_class!(
    // SAFETY: NSView has no subclassing requirements; Panel does not implement Drop.
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "UTPanel"]
    pub struct Panel;

    impl Panel {
        #[unsafe(method(drawRect:))]
        fn draw_rect(&self, _dirty: NSRect) {
            let b = self.bounds();
            let inset = NSRect::new(
                NSPoint::new(b.origin.x + 0.5, b.origin.y + 0.5),
                NSSize::new(b.size.width - 1.0, b.size.height - 1.0),
            );
            let path = NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(inset, 10.0, 10.0);
            NSColor::labelColor().colorWithAlphaComponent(0.045).setFill();
            path.fill();
            NSColor::separatorColor().setStroke();
            path.setLineWidth(1.0);
            path.stroke();
        }
    }
);

impl Panel {
    /// Rounded card around `content`, with a fixed width and padding.
    pub fn wrap(
        mtm: MainThreadMarker,
        content: &NSStackView,
        width: f64,
        pad: f64,
    ) -> Retained<Self> {
        // Hug the content so a short card next to a tall one does not stretch.
        content.setHuggingPriority_forOrientation(
            999.0,
            objc2_app_kit::NSLayoutConstraintOrientation::Vertical,
        );
        // SAFETY: plain `init` on a fresh NSView subclass.
        let p: Retained<Self> = unsafe { msg_send![Self::alloc(mtm), init] };
        p.setTranslatesAutoresizingMaskIntoConstraints(false);
        content.setTranslatesAutoresizingMaskIntoConstraints(false);
        p.addSubview(content);
        objc2_app_kit::NSLayoutConstraint::activateConstraints(
            &objc2_foundation::NSArray::from_retained_slice(&[
                content
                    .leadingAnchor()
                    .constraintEqualToAnchor_constant(&p.leadingAnchor(), pad),
                content
                    .trailingAnchor()
                    .constraintEqualToAnchor_constant(&p.trailingAnchor(), -pad),
                content
                    .topAnchor()
                    .constraintEqualToAnchor_constant(&p.topAnchor(), pad),
                content
                    .bottomAnchor()
                    .constraintEqualToAnchor_constant(&p.bottomAnchor(), -pad),
                p.widthAnchor().constraintEqualToConstant(width),
            ]),
        );
        // Prefer the shortest height the content allows; beats the stack row's weak
        // equal-height pull so a short card beside a tall one keeps its own height.
        let shortest = p.heightAnchor().constraintEqualToConstant(0.0);
        shortest.setPriority(500.0);
        shortest.setActive(true);
        p
    }
}

/// Rows of `cols` views, top-aligned.
pub fn grid(
    mtm: MainThreadMarker,
    views: Vec<Retained<NSView>>,
    cols: usize,
    gap: f64,
) -> Retained<NSStackView> {
    let col = stack(mtm, true, gap);
    for chunk in views.chunks(cols.max(1)) {
        let row = stack(mtm, false, gap);
        row.setAlignment(NSLayoutAttribute::Top);
        for v in chunk {
            row.addArrangedSubview(v);
        }
        col.addArrangedSubview(&row);
    }
    col
}

/// Button with an SF Symbol and a short title.
pub fn icon_button(
    mtm: MainThreadMarker,
    title: &str,
    symbol: &str,
    tip: &str,
    target: &AnyObject,
    action: Sel,
) -> Retained<NSButton> {
    let img = objc2_app_kit::NSImage::imageWithSystemSymbolName_accessibilityDescription(
        &ns(symbol),
        Some(&ns(title)),
    );
    let b = match img {
        // SAFETY: target outlives the button and implements `action`.
        Some(img) => unsafe {
            NSButton::buttonWithTitle_image_target_action(
                &ns(title),
                &img,
                Some(target),
                Some(action),
                mtm,
            )
        },
        None => unsafe {
            NSButton::buttonWithTitle_target_action(&ns(title), Some(target), Some(action), mtm)
        },
    };
    b.setImagePosition(objc2_app_kit::NSCellImagePosition::ImageLeading);
    b.setControlSize(objc2_app_kit::NSControlSize::Small);
    b.setToolTip(Some(&ns(tip)));
    b
}

pub fn colored(
    mtm: MainThreadMarker,
    text: &str,
    size: f64,
    bold: bool,
    color: &NSColor,
) -> Retained<NSTextField> {
    let l = label(mtm, text, size, bold, Tone::Primary);
    l.setTextColor(Some(color));
    l
}

/// `12.3` → `$12`, `4_200_000` → `4.2M`.
fn compact_value(v: f64, money: bool) -> String {
    if money {
        return if v >= 100.0 {
            format!("{v:.0}")
        } else {
            format!("{v:.1}")
        };
    }
    if v >= 1e9 {
        format!("{:.1}B", v / 1e9)
    } else if v >= 1e6 {
        format!("{:.1}M", v / 1e6)
    } else if v >= 1e3 {
        format!("{:.0}k", v / 1e3)
    } else {
        format!("{v:.0}")
    }
}

pub struct ChartIvars {
    values: RefCell<Vec<f64>>,
    labels: RefCell<Vec<String>>,
    peak: RefCell<String>,
}

define_class!(
    // SAFETY: NSView has no subclassing requirements; DayChart does not implement Drop.
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "UTDayChart"]
    #[ivars = ChartIvars]
    pub struct DayChart;

    impl DayChart {
        #[unsafe(method(drawRect:))]
        fn draw_rect(&self, _dirty: NSRect) {
            self.draw();
        }
    }
);

impl DayChart {
    /// Vertical bars per day with day-of-month labels and the peak value.
    pub fn new(
        mtm: MainThreadMarker,
        values: Vec<f64>,
        labels: Vec<String>,
        peak: String,
        size: NSSize,
    ) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(ChartIvars {
            values: RefCell::new(values),
            labels: RefCell::new(labels),
            peak: RefCell::new(peak),
        });
        // SAFETY: NSView's designated initializer.
        let v: Retained<Self> = unsafe {
            msg_send![super(this), initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), size)]
        };
        v.widthAnchor()
            .constraintEqualToConstant(size.width)
            .setActive(true);
        v.heightAnchor()
            .constraintEqualToConstant(size.height)
            .setActive(true);
        v
    }

    fn draw(&self) {
        let b = self.bounds();
        let iv = self.ivars();
        let values = iv.values.borrow();
        let labels = iv.labels.borrow();
        if values.is_empty() {
            draw_text(
                "No usage in this range",
                11.0,
                false,
                &NSColor::secondaryLabelColor(),
                NSPoint::new(0.0, b.size.height / 2.0),
            );
            return;
        }
        let label_h = 16.0;
        let top_h = 18.0;
        // Room above the tallest bar for its value, below the peak caption.
        let chart_h = b.size.height - label_h - top_h - 16.0;
        let max = values.iter().cloned().fold(0.0, f64::max).max(1e-9);
        let n = values.len() as f64;
        let slot = b.size.width / n;
        let bar_w = (slot * 0.7).clamp(2.0, 28.0);
        draw_text(
            &format!("peak {}", iv.peak.borrow()),
            10.0,
            false,
            &NSColor::secondaryLabelColor(),
            NSPoint::new(0.0, b.size.height - 13.0),
        );
        // Baseline.
        NSColor::separatorColor().setFill();
        NSBezierPath::bezierPathWithRect(NSRect::new(
            NSPoint::new(0.0, label_h),
            NSSize::new(b.size.width, 1.0),
        ))
        .fill();
        let every = ((n / 12.0).ceil() as usize).max(1);
        let color = NSColor::controlAccentColor().colorWithAlphaComponent(0.85);
        for (i, v) in values.iter().enumerate() {
            let h = (v / max * chart_h).max(if *v > 0.0 { 2.0 } else { 0.0 });
            let x = slot * i as f64 + (slot - bar_w) / 2.0;
            color.setFill();
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(
                NSRect::new(NSPoint::new(x, label_h + 1.0), NSSize::new(bar_w, h)),
                2.5,
                2.5,
            )
            .fill();
            // Value on top of each bar when there is room for it.
            if slot >= 44.0 && *v > 0.0 {
                let t = compact_value(*v, iv.peak.borrow().starts_with(['$', 'R']));
                draw_text(
                    &t,
                    9.5,
                    false,
                    &NSColor::secondaryLabelColor(),
                    NSPoint::new(x, label_h + h + 3.0),
                );
            }
            if i % every == 0 || i + 1 == values.len() {
                if let Some(l) = labels.get(i) {
                    draw_text(
                        l,
                        9.5,
                        false,
                        &NSColor::secondaryLabelColor(),
                        NSPoint::new(x, 2.0),
                    );
                }
            }
        }
    }
}

pub struct SparkIvars {
    values: RefCell<Vec<f64>>,
}

define_class!(
    // SAFETY: NSView has no subclassing requirements; Sparkline does not implement Drop.
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "UTSparkline"]
    #[ivars = SparkIvars]
    pub struct Sparkline;

    impl Sparkline {
        #[unsafe(method(drawRect:))]
        fn draw_rect(&self, _dirty: NSRect) {
            let b = self.bounds();
            let v = self.ivars().values.borrow();
            if v.len() < 2 {
                return;
            }
            let path = NSBezierPath::new();
            let step = b.size.width / (v.len() - 1) as f64;
            for (i, y) in v.iter().enumerate() {
                let p = NSPoint::new(step * i as f64, 1.5 + (y.clamp(0.0, 100.0) / 100.0) * (b.size.height - 3.0));
                if i == 0 {
                    path.moveToPoint(p);
                } else {
                    path.lineToPoint(p);
                }
            }
            path.setLineWidth(1.5);
            NSColor::controlAccentColor().setStroke();
            path.stroke();
        }
    }
);

impl Sparkline {
    /// Used-percent trend (0–100), oldest first.
    pub fn new(mtm: MainThreadMarker, values: &[f64], width: f64, height: f64) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(SparkIvars {
            values: RefCell::new(values.to_vec()),
        });
        // SAFETY: NSView's designated initializer.
        let v: Retained<Self> = unsafe {
            msg_send![super(this), initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(width, height))]
        };
        v.widthAnchor()
            .constraintEqualToConstant(width)
            .setActive(true);
        v.heightAnchor()
            .constraintEqualToConstant(height)
            .setActive(true);
        v.setToolTip(Some(&ns("Used % over time")));
        v
    }
}

thread_local! {
    static LOGOS: RefCell<std::collections::HashMap<&'static str, Option<Retained<objc2_app_kit::NSImage>>>> =
        RefCell::new(std::collections::HashMap::new());
}

/// App bundles whose icon stands for each provider, in order of preference. Icons are read
/// from the installed apps at runtime, so no brand artwork ships with UsageTray.
fn logo_candidates(provider: &str) -> &'static [&'static str] {
    match provider {
        "claude" => &["Claude.app"],
        "codex" => &["Codex.app", "ChatGPT.app"],
        "antigravity" => &["Antigravity.app", "Antigravity IDE.app"],
        "grok" => &["Grok Bot.app", "Grok.app"],
        "cursor" => &["Cursor.app"],
        _ => &[],
    }
}

fn logo_image(provider: &'static str) -> Option<Retained<objc2_app_kit::NSImage>> {
    LOGOS.with(|cache| {
        cache
            .borrow_mut()
            .entry(provider)
            .or_insert_with(|| {
                let home = std::env::var("HOME").unwrap_or_default();
                logo_candidates(provider).iter().find_map(|app| {
                    [
                        format!("/Applications/{app}"),
                        format!("{home}/Applications/{app}"),
                    ]
                    .into_iter()
                    .find(|p| std::path::Path::new(p).exists())
                    .map(|p| objc2_app_kit::NSWorkspace::sharedWorkspace().iconForFile(&ns(&p)))
                })
            })
            .clone()
    })
}

/// The provider's app icon at `size` points, or a colored dot when the app is not installed.
pub fn provider_mark(
    mtm: MainThreadMarker,
    provider: &'static str,
    size: f64,
    dot: &NSColor,
) -> Retained<NSView> {
    match logo_image(provider) {
        Some(img) => {
            let v = objc2_app_kit::NSImageView::imageViewWithImage(&img, mtm);
            v.setImageScaling(objc2_app_kit::NSImageScaling::ScaleProportionallyUpOrDown);
            v.widthAnchor()
                .constraintEqualToConstant(size)
                .setActive(true);
            v.heightAnchor()
                .constraintEqualToConstant(size)
                .setActive(true);
            Retained::into_super(Retained::into_super(v))
        }
        None => Retained::into_super(Retained::into_super(colored(
            mtm,
            "●",
            size * 0.6,
            false,
            dot,
        ))),
    }
}
