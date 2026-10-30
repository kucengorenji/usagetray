//! Small AppKit helpers. Everything that needs `unsafe` or `msg_send!` lives here.

use objc2::rc::Retained;
use objc2::runtime::{AnyObject, Sel};
use objc2::{define_class, msg_send, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{
    NSBox, NSBoxType, NSButton, NSColor, NSFont, NSFontWeightRegular, NSLayoutAttribute,
    NSLevelIndicator, NSLevelIndicatorStyle, NSLineBreakMode, NSStackView, NSStackViewDistribution,
    NSTextField, NSUserInterfaceLayoutOrientation, NSView,
};
use objc2_foundation::{NSEdgeInsets, NSString};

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

/// Continuous capacity bar: green, then yellow past 80% used, red past 95%.
pub fn level(mtm: MainThreadMarker, used: f64, width: f64) -> Retained<NSLevelIndicator> {
    let l = NSLevelIndicator::new(mtm);
    l.setLevelIndicatorStyle(NSLevelIndicatorStyle::ContinuousCapacity);
    l.setMinValue(0.0);
    l.setMaxValue(100.0);
    l.setWarningValue(80.0);
    l.setCriticalValue(95.0);
    l.setDoubleValue(used.clamp(0.0, 100.0));
    l.setEditable(false);
    fixed_width(&l, width);
    l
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
