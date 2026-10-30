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
