//! Menu bar controller: status item, popover and the full window. AppKit runs on the main
//! thread; `Core` runs on a tokio runtime and publishes `StateDto` through a watch channel,
//! which a 1-second main-thread timer picks up.

use std::cell::{Cell, OnceCell, RefCell};
use std::sync::Arc;

use chrono::Utc;
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, NSObject, NSObjectProtocol};
use objc2::{define_class, msg_send, sel, DefinedClass, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{
    NSAppearance, NSAppearanceNameAqua, NSAppearanceNameDarkAqua, NSApplication,
    NSApplicationActivationPolicy, NSBackingStoreType, NSBitmapImageFileType, NSBox, NSBoxType,
    NSButton, NSCellImagePosition, NSColor, NSEventMask, NSImage, NSLayoutConstraint, NSPopover,
    NSPopoverBehavior, NSScrollView, NSSegmentSwitchTracking, NSSegmentedControl, NSStackView,
    NSStatusBar, NSStatusItem, NSTabView, NSTabViewItem, NSTextField, NSTitlePosition, NSView,
    NSViewController, NSWindow, NSWindowStyleMask,
};
use objc2_foundation::{NSArray, NSDictionary, NSPoint, NSRect, NSRectEdge, NSSize, NSTimer};
use tokio::sync::watch;
use usagetray_core::fmt as format;
use usagetray_core::pricing::{format_cost, CostMode, ESTIMATE_LABEL};
use usagetray_core::state::{short_title, AccountDto, Freshness};
use usagetray_core::{Core, CoreOptions, StateDto};

use crate::appkit::{
    button, checkbox, fixed_width, insets, label, mono, ns, separator, spinner, stack,
    tone_for_left, FlippedView, Tone, UsageBar,
};

const POPOVER_W: f64 = 420.0;
const RANGES: [&str; 4] = ["24h", "7d", "30d", "90d"];
const GROUPS: [&str; 3] = ["provider", "model", "agent"];
const MODES: [CostMode; 4] = [
    CostMode::Usd,
    CostMode::Credits,
    CostMode::Idr,
    CostMode::Tokens,
];

pub struct Ivars {
    core: Arc<Core>,
    rt: tokio::runtime::Runtime,
    rx: RefCell<watch::Receiver<StateDto>>,
    state: RefCell<StateDto>,
    item: OnceCell<Retained<NSStatusItem>>,
    popover: OnceCell<Retained<NSPopover>>,
    window: OnceCell<Retained<NSWindow>>,
    tab_docs: OnceCell<[Retained<FlippedView>; 3]>,
    tabs: OnceCell<Retained<NSTabView>>,
    start_ids: RefCell<Vec<String>>,
    range: Cell<usize>,
    group: Cell<usize>,
    popover_dirty: Cell<bool>,
    rendered_at: Cell<std::time::Instant>,
}

define_class!(
    // SAFETY: NSObject has no subclassing requirements; Controller does not implement Drop.
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "UTController"]
    #[ivars = Ivars]
    struct Controller;

    impl Controller {
        #[unsafe(method(togglePopover:))]
        fn toggle_popover(&self, _sender: Option<&AnyObject>) {
            let pop = self.ivars().popover.get().expect("popover");
            if pop.isShown() {
                pop.close();
                return;
            }
            let clicked = std::time::Instant::now();
            // Show the last snapshot right away; a stale one is refreshed in the background
            // and each card updates (with a spinner) as its probe returns.
            if self.ivars().popover_dirty.get() || self.ivars().rendered_at.get().elapsed().as_secs() >= 60 {
                self.render_popover();
            }
            {
                let _rt = self.ivars().rt.enter();
                self.ivars().core.refresh_if_stale(chrono::Duration::seconds(60));
            }
            let item = self.ivars().item.get().expect("item");
            if let Some(button) = item.button(self.mtm()) {
                pop.showRelativeToRect_ofView_preferredEdge(button.bounds(), &button, NSRectEdge::MinY);
            }
            activate(self.mtm());
            self.ivars().core.set_focused(true);
            if std::env::var_os("USAGETRAY_TRACE").is_some() {
                eprintln!("popover shown after {:?}", clicked.elapsed());
            }
        }

        #[unsafe(method(tick:))]
        fn tick(&self, _timer: &NSTimer) {
            let changed = self.ivars().rx.borrow().has_changed().unwrap_or(false);
            let visible = self.popover_shown() || self.window_visible();
            self.ivars().core.set_focused(visible);
            if !changed {
                return;
            }
            let s = self.ivars().rx.borrow_mut().borrow_and_update().clone();
            let meaningful = {
                let old = self.ivars().state.borrow();
                old.accounts != s.accounts
                    || old.refreshing != s.refreshing
                    || old.status != s.status
                    || old.found != s.found
                    || old.lowest != s.lowest
            };
            *self.ivars().state.borrow_mut() = s;
            self.update_status_item();
            // Rebuild on real changes, or once a minute for the "2m ago" labels. A hidden
            // popover is rebuilt too, so a click only has to show a finished view.
            let stale_labels = self.ivars().rendered_at.get().elapsed().as_secs() >= 60;
            if meaningful || stale_labels {
                self.render_popover();
            }
            if self.window_visible() {
                self.render_window();
            }
        }

        #[unsafe(method(refresh:))]
        fn refresh(&self, _sender: Option<&AnyObject>) {
            let core = self.ivars().core.clone();
            self.ivars().rt.spawn(async move {
                core.refresh().await;
                core.scan_usage().await;
            });
        }

        #[unsafe(method(start:))]
        fn start(&self, sender: &NSButton) {
            let idx = sender.tag() as usize;
            let Some(id) = self.ivars().start_ids.borrow().get(idx).cloned() else {
                return;
            };
            let core = self.ivars().core.clone();
            self.ivars().rt.spawn(async move {
                if let Err(e) = core.start_and_refresh(&id).await {
                    core.log(&format!("start {id}: {e}"));
                }
            });
        }

        #[unsafe(method(openWindow:))]
        fn open_window(&self, _sender: Option<&AnyObject>) {
            self.show_window();
        }

        #[unsafe(method(quit:))]
        fn quit(&self, _sender: Option<&AnyObject>) {
            NSApplication::sharedApplication(self.mtm()).terminate(None);
        }

        #[unsafe(method(usageRange:))]
        fn usage_range(&self, sender: &NSSegmentedControl) {
            self.ivars().range.set(sender.selectedSegment().max(0) as usize);
            self.render_window();
        }

        #[unsafe(method(usageGroup:))]
        fn usage_group(&self, sender: &NSSegmentedControl) {
            self.ivars().group.set(sender.selectedSegment().max(0) as usize);
            self.render_window();
        }

        #[unsafe(method(usageMode:))]
        fn usage_mode(&self, sender: &NSSegmentedControl) {
            let mode = MODES[(sender.selectedSegment().max(0) as usize).min(3)];
            let mut s = self.ivars().core.settings();
            s.cost_mode = mode;
            self.ivars().core.set_settings(s);
        }

        #[unsafe(method(toggleNotifications:))]
        fn toggle_notifications(&self, sender: &NSButton) {
            let mut s = self.ivars().core.settings();
            s.notifications = sender.state() != 0;
            self.ivars().core.set_settings(s);
        }

        #[unsafe(method(setIdr:))]
        fn set_idr(&self, sender: &NSTextField) {
            let v = sender.stringValue().to_string();
            let mut s = self.ivars().core.settings();
            s.idr_per_usd = v.trim().replace(['.', ','], "").parse::<f64>().ok().filter(|x| *x > 0.0);
            self.ivars().core.set_settings(s);
        }
    }

    unsafe impl NSObjectProtocol for Controller {}
);

#[allow(deprecated)]
fn activate(mtm: MainThreadMarker) {
    NSApplication::sharedApplication(mtm).activateIgnoringOtherApps(true);
}

impl Controller {
    fn new(mtm: MainThreadMarker, ivars: Ivars) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(ivars);
        // SAFETY: NSObject's designated initializer.
        unsafe { msg_send![super(this), init] }
    }

    fn target(&self) -> &AnyObject {
        let obj: &NSObject = self;
        obj
    }

    fn show_window(&self) {
        if let Some(p) = self.ivars().popover.get() {
            p.close();
        }
        let w = self.window();
        self.render_window();
        w.makeKeyAndOrderFront(None);
        activate(self.mtm());
    }

    fn popover_shown(&self) -> bool {
        self.ivars().popover.get().is_some_and(|p| p.isShown())
    }

    fn window_visible(&self) -> bool {
        self.ivars().window.get().is_some_and(|w| w.isVisible())
    }

    fn setup(&self) {
        let mtm = self.mtm();
        let item = NSStatusBar::systemStatusBar().statusItemWithLength(-1.0);
        if let Some(button) = item.button(mtm) {
            if let Some(img) = NSImage::imageWithSystemSymbolName_accessibilityDescription(
                &ns("gauge.with.needle"),
                Some(&ns("UsageTray")),
            ) {
                img.setTemplate(true);
                button.setImage(Some(&img));
                button.setImagePosition(NSCellImagePosition::ImageLeft);
            }
            // SAFETY: the controller lives for the whole app run.
            unsafe {
                button.setTarget(Some(self.target()));
                button.setAction(Some(sel!(togglePopover:)));
            }
            button.sendActionOn(NSEventMask::LeftMouseUp | NSEventMask::RightMouseUp);
        }
        let _ = self.ivars().item.set(item);

        let pop = NSPopover::new(mtm);
        pop.setBehavior(NSPopoverBehavior::Transient);
        pop.setAnimates(false);
        let _ = self.ivars().popover.set(pop);
        self.update_status_item();
        // Build the popover from the cached snapshot now, so the first click is instant.
        self.render_popover();

        // SAFETY: selector exists on self; the timer retains its target.
        unsafe {
            NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(
                1.0,
                self.target(),
                sel!(tick:),
                None,
                true,
            );
        }
    }

    fn update_status_item(&self) {
        let s = self.ivars().state.borrow();
        let title = match &s.lowest {
            Some(l) => format!(" {:.0}%", l.percent_left),
            None => String::new(),
        };
        if let Some(button) = self.ivars().item.get().and_then(|i| i.button(self.mtm())) {
            button.setTitle(&ns(&title));
            button.setToolTip(Some(&ns(&s.title())));
        }
    }

    /// Account card. `compact` keeps only the 5-hour and weekly windows.
    fn card(&self, a: &AccountDto, compact: bool, width: f64) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let now = Utc::now();
        let card = stack(mtm, true, 3.0);
        let head = stack(mtm, false, 8.0);
        head.addArrangedSubview(&label(mtm, &a.title, 13.0, true, Tone::Primary));
        if a.syncing {
            head.addArrangedSubview(&spinner(mtm));
        }
        let (fresh, tone) = match a.freshness {
            Freshness::Fresh => ("Fresh", Tone::Secondary),
            Freshness::Aging => ("Aging", Tone::Yellow),
            Freshness::Stale => ("Stale", Tone::Red),
        };
        head.addArrangedSubview(&label(
            mtm,
            &format!("{fresh} · {}", format::ago(a.observed_at, now)),
            11.0,
            false,
            tone,
        ));
        card.addArrangedSubview(&head);
        if let Some(sub) = &a.subtitle {
            card.addArrangedSubview(&label(mtm, sub, 11.0, false, Tone::Secondary));
        }
        let chips = stack(mtm, false, 10.0);
        for c in &a.instances {
            let dot = match (c.known, c.running) {
                (false, _) => "…",
                (true, true) => "● up",
                (true, false) => "○ off",
            };
            chips.addArrangedSubview(&label(
                mtm,
                &format!("{} {dot}", c.label),
                11.0,
                false,
                if c.known && c.running {
                    Tone::Green
                } else {
                    Tone::Secondary
                },
            ));
            if c.can_start {
                let mut ids = self.ivars().start_ids.borrow_mut();
                ids.push(c.id.clone());
                let b = button(
                    mtm,
                    "Start",
                    self.target(),
                    sel!(start:),
                    (ids.len() - 1) as isize,
                );
                b.setControlSize(objc2_app_kit::NSControlSize::Small);
                chips.addArrangedSubview(&b);
            }
        }
        card.addArrangedSubview(&chips);
        let label_w = if compact { 128.0 } else { 200.0 };
        const PCT_W: f64 = 74.0;
        let bar_w = (width - label_w - PCT_W - 16.0).clamp(80.0, 300.0);
        let primary = a.windows.iter().any(|w| w.kind.is_primary());
        for w in a
            .windows
            .iter()
            .filter(|w| !compact || !primary || w.kind.is_primary())
        {
            let row = stack(mtm, false, 8.0);
            // Long labels (Antigravity groups) get their own line instead of being cut.
            let long = compact && w.label.chars().count() > 17;
            if long {
                card.addArrangedSubview(&label(mtm, &w.label, 12.0, false, Tone::Primary));
            }
            let l = label(
                mtm,
                if long { "" } else { &w.label },
                12.0,
                false,
                Tone::Primary,
            );
            fixed_width(&l, label_w);
            row.addArrangedSubview(&l);
            let pill = match w.resets_at {
                _ if w.reset_since_check => "↻ reset".to_string(),
                Some(t) => format!("↻ {}", format::until(t, now)),
                None => String::new(),
            };
            let bar = UsageBar::new(
                mtm,
                w.used_percent,
                w.elapsed_percent,
                w.left_percent,
                &pill,
                bar_w,
            );
            if w.elapsed_percent.is_some() {
                bar.setToolTip(Some(&ns(
                    "The line marks how far through this window you are. Fill left of it: the limit lasts.",
                )));
            }
            row.addArrangedSubview(&bar);
            let pct = label(
                mtm,
                &format!("{:.0}% used", w.used_percent),
                12.0,
                false,
                tone_for_left(w.left_percent),
            );
            fixed_width(&pct, PCT_W);
            row.addArrangedSubview(&pct);
            card.addArrangedSubview(&row);
            // The pill inside the bar already shows time to reset.
            let mut parts: Vec<String> = Vec::new();
            match (compact, w.resets_at) {
                (_, _) if w.reset_since_check => parts.push("reset since last check".into()),
                (true, Some(t)) => parts.push(format!("resets {}", format::clock(t))),
                (false, _) => parts.push(format::reset_text(w, now)),
                _ => {}
            }
            if let Some(p) = &w.pace {
                parts.push(if compact {
                    short_pace(p)
                } else {
                    format::pace_text(p)
                });
            }
            let mut detail = parts.join(" · ");
            if !compact && !w.history.is_empty() {
                detail.push_str("   ");
                detail.push_str(&format::sparkline(&w.history, 24));
            }
            let d = label(mtm, &detail, 10.5, false, Tone::Secondary);
            fixed_width(&d, width - label_w - 8.0);
            card.addArrangedSubview(&indent(mtm, &d, label_w + 8.0));
        }
        if !compact {
            for e in &a.extras {
                card.addArrangedSubview(&label(
                    mtm,
                    &format!("{}: {}", e.label, e.detail),
                    11.0,
                    false,
                    Tone::Secondary,
                ));
            }
        }
        if let Some(n) = &a.note {
            card.addArrangedSubview(&label(mtm, n, 11.0, false, Tone::Yellow));
        }
        if let Some(h) = &a.hint {
            card.addArrangedSubview(&label(mtm, h, 11.0, false, Tone::Yellow));
        }
        card
    }

    fn limits_stack(&self, compact: bool, width: f64) -> Retained<NSStackView> {
        let mtm = self.mtm();
        self.ivars().start_ids.borrow_mut().clear();
        let s = self.ivars().state.borrow().clone();
        let root = stack(mtm, true, 10.0);
        if s.demo {
            root.addArrangedSubview(&label(mtm, "Demo data", 12.0, true, Tone::Yellow));
        }
        if s.accounts.is_empty() {
            let msg = if s.last_refresh.is_none() || s.refreshing {
                "Looking for signed-in Claude, Codex and Antigravity instances…"
            } else {
                "No signed-in Claude, Codex or Antigravity instance was found."
            };
            root.addArrangedSubview(&label(mtm, msg, 12.0, false, Tone::Secondary));
        }
        for p in &s.providers {
            let best = match (&p.best_account, p.best_left) {
                (Some(a), Some(l)) => format!("most room: {} {l:.0}% left", short_title(a)),
                _ => String::new(),
            };
            let row = stack(mtm, false, 8.0);
            row.addArrangedSubview(&label(mtm, p.provider.name(), 14.0, true, Tone::Primary));
            row.addArrangedSubview(&label(
                mtm,
                &format!(
                    "{} account{} · {best}",
                    p.accounts,
                    if p.accounts == 1 { "" } else { "s" }
                ),
                11.0,
                false,
                Tone::Secondary,
            ));
            root.addArrangedSubview(&row);
            for a in s.accounts.iter().filter(|a| a.provider == p.provider) {
                root.addArrangedSubview(&indent(mtm, &self.card(a, compact, width - 12.0), 12.0));
            }
        }
        root
    }

    fn status_line(&self) -> String {
        let s = self.ivars().state.borrow();
        let head = match &s.lowest {
            Some(l) => format!(
                "{:.0}% left · {} {}",
                l.percent_left,
                l.provider.name(),
                l.account
            ),
            None => "No limits read yet".into(),
        };
        let when = s
            .last_refresh
            .map(|t| format!(" · refreshed {}", format::clock(t)))
            .unwrap_or_default();
        let status = if s.refreshing {
            "refreshing…".to_string()
        } else {
            s.status.clone()
        };
        format!("{head}{when} · {status}")
    }

    fn popover_root(&self) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let root = stack(mtm, true, 10.0);
        insets(&root, 14.0, 14.0);
        let head = stack(mtm, false, 6.0);
        head.addArrangedSubview(&label(mtm, &self.status_line(), 12.0, true, Tone::Primary));
        if self.ivars().state.borrow().refreshing {
            head.addArrangedSubview(&spinner(mtm));
        }
        root.addArrangedSubview(&head);
        root.addArrangedSubview(&separator(mtm, POPOVER_W - 28.0));
        root.addArrangedSubview(&self.limits_stack(true, POPOVER_W - 28.0));
        root.addArrangedSubview(&separator(mtm, POPOVER_W - 28.0));
        let buttons = stack(mtm, false, 8.0);
        buttons.addArrangedSubview(&button(mtm, "Refresh", self.target(), sel!(refresh:), 0));
        buttons.addArrangedSubview(&button(
            mtm,
            "Open UsageTray",
            self.target(),
            sel!(openWindow:),
            0,
        ));
        buttons.addArrangedSubview(&button(mtm, "Quit", self.target(), sel!(quit:), 0));
        root.addArrangedSubview(&buttons);
        fixed_width(&root, POPOVER_W);
        root
    }

    fn render_popover(&self) {
        let mtm = self.mtm();
        let started = std::time::Instant::now();
        self.ivars().popover_dirty.set(false);
        self.ivars().rendered_at.set(started);
        let root = self.popover_root();
        let max_h = 640.0;
        let fit = root.fittingSize();
        let content: Retained<NSView> = if fit.height > max_h {
            let (scroll, doc) = scroll_container(mtm);
            pin_top(&doc, &root);
            Retained::into_super(scroll)
        } else {
            Retained::into_super(root)
        };
        let vc = NSViewController::new(mtm);
        vc.setView(&content);
        let pop = self.ivars().popover.get().expect("popover");
        pop.setContentViewController(Some(&vc));
        pop.setContentSize(NSSize::new(POPOVER_W, fit.height.min(max_h)));
        if std::env::var_os("USAGETRAY_TRACE").is_some() {
            eprintln!("popover render: {:?}", started.elapsed());
        }
    }

    fn window(&self) -> Retained<NSWindow> {
        if let Some(w) = self.ivars().window.get() {
            return w.clone();
        }
        let mtm = self.mtm();
        let rect = NSRect::new(NSPoint::new(200.0, 200.0), NSSize::new(860.0, 680.0));
        let style = NSWindowStyleMask::Titled
            | NSWindowStyleMask::Closable
            | NSWindowStyleMask::Miniaturizable
            | NSWindowStyleMask::Resizable;
        // SAFETY: standard window initializer; released-when-closed is turned off below.
        let w = unsafe {
            NSWindow::initWithContentRect_styleMask_backing_defer(
                NSWindow::alloc(mtm),
                rect,
                style,
                NSBackingStoreType::Buffered,
                false,
            )
        };
        unsafe { w.setReleasedWhenClosed(false) };
        w.setTitle(&ns("UsageTray"));
        w.setMinSize(NSSize::new(560.0, 400.0));
        let tabs = NSTabView::new(mtm);
        let mut docs = Vec::new();
        for title in ["Limits", "Usage", "Settings"] {
            let item = NSTabViewItem::new();
            item.setLabel(&ns(title));
            let (scroll, doc) = scroll_container(mtm);
            item.setView(Some(&scroll));
            tabs.addTabViewItem(&item);
            docs.push(doc);
        }
        w.setContentView(Some(&filled(mtm, &tabs)));
        w.center();
        let _ = self.ivars().tabs.set(tabs);
        let docs: [Retained<FlippedView>; 3] = docs.try_into().unwrap_or_else(|_| unreachable!());
        let _ = self.ivars().tab_docs.set(docs);
        let _ = self.ivars().window.set(w.clone());
        w
    }

    fn render_window(&self) {
        let Some(docs) = self.ivars().tab_docs.get() else {
            return;
        };
        let mtm = self.mtm();
        let width = self
            .ivars()
            .window
            .get()
            .map(|w| w.contentLayoutRect().size.width - 60.0)
            .unwrap_or(800.0);

        let limits = stack(mtm, true, 12.0);
        insets(&limits, 16.0, 20.0);
        limits.addArrangedSubview(&label(mtm, &self.status_line(), 13.0, true, Tone::Primary));
        let actions = stack(mtm, false, 8.0);
        actions.addArrangedSubview(&button(mtm, "Refresh", self.target(), sel!(refresh:), 0));
        limits.addArrangedSubview(&actions);
        limits.addArrangedSubview(&self.limits_stack(false, width));
        pin_top(&docs[0], &limits);

        pin_top(&docs[1], &self.usage_stack());
        pin_top(&docs[2], &self.settings_stack());
    }

    fn segmented(
        &self,
        labels: &[&str],
        selected: usize,
        action: objc2::runtime::Sel,
    ) -> Retained<NSSegmentedControl> {
        let items: Vec<Retained<objc2_foundation::NSString>> =
            labels.iter().map(|l| ns(l)).collect();
        let arr = NSArray::from_retained_slice(&items);
        // SAFETY: target is the controller, which outlives the control.
        let c = unsafe {
            NSSegmentedControl::segmentedControlWithLabels_trackingMode_target_action(
                &arr,
                NSSegmentSwitchTracking::SelectOne,
                Some(self.target()),
                Some(action),
                self.mtm(),
            )
        };
        c.setSelectedSegment(selected as isize);
        c
    }

    fn usage_stack(&self) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let core = &self.ivars().core;
        let mode = core.settings().cost_mode;
        let r = core.usage_report(
            RANGES[self.ivars().range.get()],
            GROUPS[self.ivars().group.get()],
            mode,
        );
        let root = stack(mtm, true, 12.0);
        insets(&root, 16.0, 20.0);
        root.addArrangedSubview(&label(mtm, "Token usage & cost", 15.0, true, Tone::Primary));
        let controls = stack(mtm, false, 12.0);
        controls.addArrangedSubview(&self.segmented(
            &RANGES,
            self.ivars().range.get(),
            sel!(usageRange:),
        ));
        controls.addArrangedSubview(&self.segmented(
            &["Provider", "Model", "Agent"],
            self.ivars().group.get(),
            sel!(usageGroup:),
        ));
        let mi = MODES.iter().position(|m| *m == mode).unwrap_or(0);
        controls.addArrangedSubview(&self.segmented(
            &["USD", "Credits", "IDR", "Tokens"],
            mi,
            sel!(usageMode:),
        ));
        root.addArrangedSubview(&controls);
        let note = if mode == CostMode::Idr {
            format!("{ESTIMATE_LABEL} · Rp{:.0} per USD", core.idr_rate())
        } else {
            ESTIMATE_LABEL.to_string()
        };
        root.addArrangedSubview(&label(mtm, &note, 11.0, false, Tone::Secondary));
        if r.demo {
            root.addArrangedSubview(&label(mtm, "Demo data", 12.0, true, Tone::Yellow));
        }
        let cost = |c: Option<f64>, partial: bool| match (mode, c) {
            (CostMode::Tokens, _) => String::new(),
            (m, Some(v)) => format_cost(v, m) + if partial { "*" } else { "" },
            (_, None) => "no price".into(),
        };
        let mut t = format!(
            "{:<30} {:>9} {:>11} {:>12} {:>9} {:>9} {:>12}\n",
            "", "Input", "Cache read", "Cache write", "Output", "Total", "Cost"
        );
        for row in r.rows.iter().chain(std::iter::once(&r.total)) {
            let name: String = row.group.chars().take(30).collect();
            t.push_str(&format!(
                "{:<30} {:>9} {:>11} {:>12} {:>9} {:>9} {:>12}\n",
                name,
                format::tokens(row.input),
                format::tokens(row.cache_read),
                format::tokens(row.cache_write),
                format::tokens(row.output),
                format::tokens(row.total),
                cost(row.cost, row.partial_price)
            ));
        }
        root.addArrangedSubview(&mono(mtm, t.trim_end(), 12.0));
        if !r.no_price.is_empty() && mode != CostMode::Tokens {
            root.addArrangedSubview(&label(
                mtm,
                &format!("* no price: {}", r.no_price.join(", ")),
                11.0,
                false,
                Tone::Secondary,
            ));
        }
        // Per-day bars as text: compact and readable in light and dark mode.
        let use_cost = mode != CostMode::Tokens && r.days.iter().any(|d| d.cost.is_some());
        let vals: Vec<f64> = r
            .days
            .iter()
            .map(|d| {
                if use_cost {
                    d.cost.unwrap_or(0.0)
                } else {
                    d.tokens as f64
                }
            })
            .collect();
        let max = vals.iter().cloned().fold(0.0, f64::max).max(1e-9);
        let mut chart = String::new();
        for (d, v) in r.days.iter().zip(&vals) {
            let n = ((v / max) * 40.0).round() as usize;
            let shown = if use_cost {
                format_cost(*v, mode)
            } else {
                format::tokens(*v as i64)
            };
            chart.push_str(&format!("{}  {:<40} {shown}\n", d.day, "█".repeat(n)));
        }
        root.addArrangedSubview(&label(mtm, "Per day", 13.0, true, Tone::Primary));
        root.addArrangedSubview(&mono(mtm, chart.trim_end(), 11.0));
        root
    }

    fn settings_stack(&self) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let s = self.ivars().state.borrow().clone();
        let root = stack(mtm, true, 8.0);
        insets(&root, 16.0, 20.0);
        root.addArrangedSubview(&label(
            mtm,
            "Found on this machine",
            14.0,
            true,
            Tone::Primary,
        ));
        for d in &s.found {
            let row = stack(mtm, false, 10.0);
            let name = label(
                mtm,
                &format!("{} · {}", d.provider.name(), d.label),
                12.0,
                false,
                Tone::Primary,
            );
            fixed_width(&name, 220.0);
            row.addArrangedSubview(&name);
            row.addArrangedSubview(&label(
                mtm,
                if d.running { "● up" } else { "○ off" },
                12.0,
                false,
                if d.running {
                    Tone::Green
                } else {
                    Tone::Secondary
                },
            ));
            row.addArrangedSubview(&label(mtm, &d.path, 11.0, false, Tone::Secondary));
            root.addArrangedSubview(&row);
            if let Some(p) = &d.problem {
                root.addArrangedSubview(&label(mtm, p, 11.0, false, Tone::Yellow));
            }
        }
        root.addArrangedSubview(&label(mtm, "Notifications", 14.0, true, Tone::Primary));
        root.addArrangedSubview(&checkbox(
            mtm,
            "Alert at 80% and 95% used, and when an exhausted limit resets",
            s.settings.notifications,
            self.target(),
            sel!(toggleNotifications:),
        ));
        root.addArrangedSubview(&label(
            mtm,
            "Rupiah per US dollar",
            14.0,
            true,
            Tone::Primary,
        ));
        let field = NSTextField::new(mtm);
        let current = s
            .settings
            .idr_per_usd
            .map(|v| format!("{v:.0}"))
            .unwrap_or_default();
        field.setStringValue(&ns(&current));
        field.setPlaceholderString(Some(&ns(&format!(
            "{:.0} (auto)",
            self.ivars().core.idr_rate()
        ))));
        // SAFETY: target is the controller.
        unsafe {
            field.setTarget(Some(self.target()));
            field.setAction(Some(sel!(setIdr:)));
        }
        fixed_width(&field, 160.0);
        root.addArrangedSubview(&field);
        root.addArrangedSubview(&label(
            mtm,
            "Press Return to save. Empty uses the fetched rate.",
            11.0,
            false,
            Tone::Secondary,
        ));
        root.addArrangedSubview(&label(mtm, "About", 14.0, true, Tone::Primary));
        for line in [
            format!("UsageTray {} · {}", s.version, s.os),
            format!("Data: {}", s.data_dir),
            "Reads limits through the signed-in CLIs. Never reads login tokens or sends prompts."
                .into(),
            "Limit reading follows T3 Code (MIT). Update by rerunning the install script.".into(),
        ] {
            root.addArrangedSubview(&label(mtm, &line, 11.5, false, Tone::Secondary));
        }
        root
    }
}

impl Controller {
    /// Render the popover and every window tab to PNG in light and dark mode, then exit.
    /// Used for layout review without screen-recording permission.
    fn snapshots(&self, dir: &str) {
        let mtm = self.mtm();
        let app = NSApplication::sharedApplication(mtm);
        let _ = std::fs::create_dir_all(dir);
        // SAFETY: reading AppKit's appearance name constants.
        let looks = unsafe {
            [
                ("light", NSAppearanceNameAqua),
                ("dark", NSAppearanceNameDarkAqua),
            ]
        };
        for (name, look) in looks {
            app.setAppearance(NSAppearance::appearanceNamed(look).as_deref());
            let root = self.popover_root();
            let fit = root.fittingSize();
            let boxed = filled(mtm, &root);
            boxed.setFrame(NSRect::new(NSPoint::new(0.0, 0.0), fit));
            let holder = offscreen(mtm, fit);
            holder.setContentView(Some(&boxed));
            write_png(&boxed, &format!("{dir}/popover-{name}.png"));
            let w = self.window();
            self.render_window();
            for (i, tab) in ["limits", "usage", "settings"].iter().enumerate() {
                if let Some(t) = self.ivars().tabs.get() {
                    t.selectTabViewItemAtIndex(i as isize);
                }
                if let Some(v) = w.contentView() {
                    write_png(&v, &format!("{dir}/window-{tab}-{name}.png"));
                }
            }
        }
    }
}

fn offscreen(mtm: MainThreadMarker, size: NSSize) -> Retained<NSWindow> {
    // SAFETY: standard initializer for a window that is never shown.
    let w = unsafe {
        NSWindow::initWithContentRect_styleMask_backing_defer(
            NSWindow::alloc(mtm),
            NSRect::new(NSPoint::new(-10000.0, -10000.0), size),
            NSWindowStyleMask::Borderless,
            NSBackingStoreType::Buffered,
            false,
        )
    };
    unsafe { w.setReleasedWhenClosed(false) };
    w
}

fn write_png(view: &NSView, path: &str) {
    view.layoutSubtreeIfNeeded();
    let rect = view.bounds();
    let Some(rep) = view.bitmapImageRepForCachingDisplayInRect(rect) else {
        return;
    };
    view.cacheDisplayInRect_toBitmapImageRep(rect, &rep);
    // SAFETY: empty properties dictionary is valid for PNG.
    let data = unsafe {
        rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &NSDictionary::new())
    };
    if let Some(d) = data {
        d.writeToFile_atomically(&ns(path), true);
    }
}

/// Opaque window-background container (light/dark aware).
fn filled(mtm: MainThreadMarker, content: &NSView) -> Retained<NSBox> {
    let b = NSBox::new(mtm);
    b.setBoxType(NSBoxType::Custom);
    b.setBorderWidth(0.0);
    b.setFillColor(&NSColor::windowBackgroundColor());
    b.setContentViewMargins(NSSize::new(0.0, 0.0));
    b.setTitlePosition(NSTitlePosition::NoTitle);
    b.setContentView(Some(content));
    b
}

/// `9%/h · out at 01:13` for the narrow popover.
fn short_pace(p: &usagetray_core::state::PaceDto) -> String {
    match (p.lasts_until_reset, p.runs_out_at) {
        (false, Some(t)) => format!("{:.0}%/h, out {}", p.per_hour, format::clock(t)),
        _ => format!("{:.0}%/h, lasts", p.per_hour),
    }
}

fn indent(mtm: MainThreadMarker, v: &NSView, by: f64) -> Retained<NSStackView> {
    let row = stack(mtm, false, 0.0);
    let pad = NSView::new(mtm);
    fixed_width(&pad, by);
    row.addArrangedSubview(&pad);
    row.addArrangedSubview(v);
    row
}

/// A vertical scroll view whose document view is flipped (content starts at the top).
fn scroll_container(mtm: MainThreadMarker) -> (Retained<NSScrollView>, Retained<FlippedView>) {
    let scroll = NSScrollView::new(mtm);
    scroll.setHasVerticalScroller(true);
    scroll.setDrawsBackground(false);
    let doc = FlippedView::new(mtm);
    doc.setTranslatesAutoresizingMaskIntoConstraints(false);
    scroll.setDocumentView(Some(&doc));
    let clip = scroll.contentView();
    NSLayoutConstraint::activateConstraints(&NSArray::from_retained_slice(&[
        doc.leadingAnchor()
            .constraintEqualToAnchor(&clip.leadingAnchor()),
        doc.trailingAnchor()
            .constraintEqualToAnchor(&clip.trailingAnchor()),
        doc.topAnchor().constraintEqualToAnchor(&clip.topAnchor()),
    ]));
    (scroll, doc)
}

/// Replace a document view's content with `v`, pinned to the top edge.
fn pin_top(doc: &NSView, v: &NSView) {
    for sub in doc.subviews().iter() {
        sub.removeFromSuperview();
    }
    v.setTranslatesAutoresizingMaskIntoConstraints(false);
    doc.addSubview(v);
    NSLayoutConstraint::activateConstraints(&NSArray::from_retained_slice(&[
        v.leadingAnchor()
            .constraintEqualToAnchor(&doc.leadingAnchor()),
        v.topAnchor().constraintEqualToAnchor(&doc.topAnchor()),
        v.trailingAnchor()
            .constraintLessThanOrEqualToAnchor(&doc.trailingAnchor()),
        doc.bottomAnchor()
            .constraintEqualToAnchor(&v.bottomAnchor()),
    ]));
}

pub fn main() {
    let mtm = MainThreadMarker::new().expect("must run on the main thread");
    let demo = std::env::args().any(|a| a == "--demo");
    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("tokio runtime");
    let core = match Core::new(CoreOptions {
        demo,
        ..Default::default()
    }) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("UsageTray: cannot open data dir: {e}");
            std::process::exit(1);
        }
    };
    let snapshot = std::env::args().skip_while(|a| a != "--snapshot").nth(1);
    if snapshot.is_none() {
        let _guard = rt.enter();
        core.spawn_scheduler();
    }
    let rx = core.subscribe();
    let state = core.state();
    let app = NSApplication::sharedApplication(mtm);
    app.setActivationPolicy(NSApplicationActivationPolicy::Accessory);
    let controller = Controller::new(
        mtm,
        Ivars {
            core,
            rt,
            rx: RefCell::new(rx),
            state: RefCell::new(state),
            item: OnceCell::new(),
            popover: OnceCell::new(),
            window: OnceCell::new(),
            tab_docs: OnceCell::new(),
            tabs: OnceCell::new(),
            start_ids: RefCell::new(Vec::new()),
            range: Cell::new(1),
            group: Cell::new(1),
            popover_dirty: Cell::new(true),
            rendered_at: Cell::new(std::time::Instant::now()),
        },
    );
    if let Some(dir) = snapshot {
        controller
            .ivars()
            .rt
            .block_on(controller.ivars().core.refresh());
        *controller.ivars().state.borrow_mut() = controller.ivars().core.state();
        controller.snapshots(&dir);
        return;
    }
    controller.setup();
    if std::env::args().any(|a| a == "--window") {
        controller.show_window();
    }
    if std::env::args().any(|a| a == "--popover") {
        // SAFETY: one-shot timer on the main run loop targeting the controller.
        unsafe {
            NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(
                0.8,
                controller.target(),
                sel!(togglePopover:),
                None,
                false,
            );
        }
    }
    app.run();
}
