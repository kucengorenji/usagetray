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
    NSAnimatablePropertyContainer, NSAnimationContext, NSLayoutAttribute, NSStackViewGravity,
};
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
use usagetray_core::state::{
    interval_label, short_title, AccountDto, Freshness, BACKGROUND_CHOICES, OPEN_CHOICES,
};
use usagetray_core::{Core, CoreOptions, StateDto};

use crate::appkit::{
    button, checkbox, fixed_width, flow_row, grid, icon_button, insets, label, mono, ns, progress,
    provider_mark, separator, spinner, stack, tone_for_left, DayChart, FlippedView, Panel,
    Sparkline, Tone, UsageBar,
};

const POPOVER_W: f64 = 740.0;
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
    /// The popover's fixed content: a scroll view whose document view gets each render.
    pop_view: OnceCell<(
        Retained<NSViewController>,
        Retained<NSScrollView>,
        Retained<FlippedView>,
    )>,
    window: OnceCell<Retained<NSWindow>>,
    tab_docs: OnceCell<[Retained<FlippedView>; 3]>,
    tabs: OnceCell<Retained<NSTabView>>,
    start_ids: RefCell<Vec<String>>,
    range: Cell<usize>,
    group: Cell<usize>,
    popover_dirty: Cell<bool>,
    rendered_at: Cell<std::time::Instant>,
    /// Whether the status icon currently shows the "refreshing" symbol.
    icon: Cell<Option<bool>>,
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
                let open = self.ivars().core.settings().refresh_open_secs as i64;
                self.ivars().core.refresh_if_stale(chrono::Duration::seconds(open));
            }
            let item = self.ivars().item.get().expect("item");
            if let Some(button) = item.button(self.mtm()) {
                pop.showRelativeToRect_ofView_preferredEdge(button.bounds(), &button, NSRectEdge::MinY);
            }
            activate(self.mtm());
            self.ivars().core.set_focused(true);
            if std::env::var_os("USAGETRAY_TRACE").is_some() {
                let size = pop.contentSize();
                eprintln!(
                    "popover shown after {:?} at {:.0}x{:.0}",
                    clicked.elapsed(),
                    size.width,
                    size.height
                );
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
                    || old.sync_done != s.sync_done
                    || old.sync_total != s.sync_total
                    || old.refresh_every_secs != s.refresh_every_secs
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
            // Show the loading state at once instead of waiting for the first update.
            self.ivars().state.borrow_mut().refreshing = true;
            self.update_status_item();
            self.render_popover();
            if self.window_visible() {
                self.render_window();
            }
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
            self.render_window_with(true);
        }

        #[unsafe(method(usageGroup:))]
        fn usage_group(&self, sender: &NSSegmentedControl) {
            self.ivars().group.set(sender.selectedSegment().max(0) as usize);
            self.render_window_with(true);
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

        #[unsafe(method(setBackgroundInterval:))]
        fn set_background_interval(&self, sender: &NSSegmentedControl) {
            let i = (sender.selectedSegment().max(0) as usize).min(BACKGROUND_CHOICES.len() - 1);
            let mut s = self.ivars().core.settings();
            s.refresh_background_secs = BACKGROUND_CHOICES[i];
            self.ivars().core.set_settings(s);
        }

        #[unsafe(method(setOpenInterval:))]
        fn set_open_interval(&self, sender: &NSSegmentedControl) {
            let i = (sender.selectedSegment().max(0) as usize).min(OPEN_CHOICES.len() - 1);
            let mut s = self.ivars().core.settings();
            s.refresh_open_secs = OPEN_CHOICES[i];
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
        self.render_window_with(true);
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
        // Native open/close and resize animation.
        pop.setAnimates(true);
        let (scroll, doc) = scroll_container(mtm);
        scroll.setFrameSize(NSSize::new(POPOVER_W, 200.0));
        let vc = NSViewController::new(mtm);
        vc.setView(&scroll);
        pop.setContentViewController(Some(&vc));
        let _ = self.ivars().pop_view.set((vc, scroll, doc));
        let _ = self.ivars().popover.set(pop);
        self.update_status_item();
        // Build the popover from the cached snapshot now, so the first click is instant.
        self.render_popover();

        // SAFETY: selector exists on self; the timer retains its target.
        unsafe {
            NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(
                0.25,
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
            let tip = if s.refreshing {
                format!("{} · updating…", s.title())
            } else {
                s.title()
            };
            button.setToolTip(Some(&ns(&tip)));
            // The menu bar icon turns into a sync arrow while a refresh runs.
            let symbol = if s.refreshing {
                "arrow.triangle.2.circlepath"
            } else {
                "gauge.with.needle"
            };
            if self.ivars().icon.get() != Some(s.refreshing) {
                if let Some(img) = NSImage::imageWithSystemSymbolName_accessibilityDescription(
                    &ns(symbol),
                    Some(&ns("UsageTray")),
                ) {
                    img.setTemplate(true);
                    button.setImage(Some(&img));
                }
                self.ivars().icon.set(Some(s.refreshing));
            }
        }
    }

    /// Account card. `compact` keeps only the 5-hour and weekly windows.
    /// One account as a rounded card. `full` adds every window, extras and history.
    fn card(&self, a: &AccountDto, full: bool, width: f64) -> Retained<Panel> {
        let mtm = self.mtm();
        let now = Utc::now();
        const PAD: f64 = 12.0;
        let inner = width - 2.0 * PAD;
        let body = stack(mtm, true, 6.0);

        let head = stack(mtm, false, 6.0);
        let title = label(mtm, &a.title, 13.0, true, Tone::Primary);
        title.setToolTip(Some(&ns(&a.title)));
        title.setContentCompressionResistancePriority_forOrientation(
            250.0,
            objc2_app_kit::NSLayoutConstraintOrientation::Horizontal,
        );
        head.addArrangedSubview(&title);
        if a.syncing {
            head.addArrangedSubview(&spinner(mtm));
        }
        let (fresh, tone) = match a.freshness {
            _ if a.syncing => ("Updating…".to_string(), Tone::Accent),
            Freshness::Fresh => (format::ago(a.observed_at, now), Tone::Secondary),
            Freshness::Aging => (
                format!("Aging · {}", format::ago(a.observed_at, now)),
                Tone::Yellow,
            ),
            Freshness::Stale => (
                format!("Stale · {}", format::ago(a.observed_at, now)),
                Tone::Red,
            ),
        };
        head.addView_inGravity(
            &label(mtm, &fresh, 10.5, false, tone),
            NSStackViewGravity::Trailing,
        );
        fixed_width(&head, inner);
        body.addArrangedSubview(&head);

        let mut meta: Vec<String> = Vec::new();
        if let Some(sub) = &a.subtitle {
            meta.push(sub.clone());
        }
        if !meta.is_empty() {
            let m = label(mtm, &meta.join(" · "), 11.0, false, Tone::Secondary);
            m.setLineBreakMode(objc2_app_kit::NSLineBreakMode::ByWordWrapping);
            m.setMaximumNumberOfLines(2);
            m.setToolTip(Some(&ns(&meta.join(" · "))));
            fixed_width(&m, inner);
            body.addArrangedSubview(&m);
        }

        if !a.instances.is_empty() {
            body.addArrangedSubview(&self.instance_chips(a, inner));
        }

        let label_w: f64 = if full { 92.0 } else { 58.0 };
        const PCT_W: f64 = 66.0;
        let primary = a.windows.iter().any(|w| w.kind.is_primary());
        let mut shown: Vec<&usagetray_core::state::WindowDto> = a
            .windows
            .iter()
            .filter(|w| full || !primary || w.kind.is_primary())
            .collect();
        // The popover keeps the two tightest windows; the dashboard shows all of them.
        let hidden = if full || shown.len() <= 2 {
            0
        } else {
            let mut by_left = shown.clone();
            by_left.sort_by(|x, y| {
                x.left_percent
                    .partial_cmp(&y.left_percent)
                    .unwrap_or(std::cmp::Ordering::Equal)
            });
            let keep: Vec<_> = by_left.into_iter().take(2).collect();
            let n = shown.len() - 2;
            shown.retain(|w| keep.iter().any(|k| std::ptr::eq(*k, *w)));
            n
        };
        for w in shown {
            // Long labels (Antigravity groups) sit above a full-width bar.
            let long = w.label.chars().count() > if full { 15 } else { 9 };
            if long {
                let name = label(mtm, &w.label, 11.0, false, Tone::Primary);
                fixed_width(&name, inner);
                name.setToolTip(Some(&ns(&w.label)));
                body.addArrangedSubview(&name);
            }
            let lead = if long { 0.0 } else { label_w + 6.0 };
            let bar_w = inner - lead - PCT_W - 6.0;
            let row = stack(mtm, false, 6.0);
            if !long {
                let l = label(mtm, &w.label, 11.0, false, Tone::Primary);
                fixed_width(&l, label_w);
                row.addArrangedSubview(&l);
            }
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
                    "Fill: used. Line: how far through this window you are. Fill left of the line means the limit lasts until reset.",
                )));
            }
            row.addArrangedSubview(&bar);
            let pct = label(
                mtm,
                &format!("{:.0}% used", w.used_percent),
                11.5,
                true,
                tone_for_left(w.left_percent),
            );
            fixed_width(&pct, PCT_W);
            row.addArrangedSubview(&pct);
            body.addArrangedSubview(&row);

            let mut parts: Vec<String> = Vec::new();
            if w.reset_since_check {
                parts.push("reset since last check".into());
            } else if let Some(t) = w.resets_at {
                parts.push(format!("resets {}", format::clock(t)));
            }
            if let Some(p) = &w.pace {
                parts.push(short_pace(p));
            }
            let spark = full && w.history.len() >= 2;
            if !parts.is_empty() || spark {
                const SPARK_W: f64 = 72.0;
                let room = inner - lead - if spark { SPARK_W + 8.0 } else { 0.0 };
                let line = stack(mtm, false, 8.0);
                let d = label(mtm, &parts.join("  ·  "), 10.0, false, Tone::Secondary);
                fixed_width(&d, room);
                line.addArrangedSubview(&d);
                if spark {
                    line.addArrangedSubview(&Sparkline::new(mtm, &w.history, SPARK_W, 14.0));
                }
                if lead > 0.0 {
                    body.addArrangedSubview(&indent(mtm, &line, lead));
                } else {
                    body.addArrangedSubview(&line);
                }
            }
        }
        if hidden > 0 {
            body.addArrangedSubview(&label(
                mtm,
                &format!(
                    "+{hidden} more limit{} in the dashboard",
                    if hidden == 1 { "" } else { "s" }
                ),
                10.5,
                false,
                Tone::Secondary,
            ));
        }
        if full {
            for e in &a.extras {
                let x = label(
                    mtm,
                    &format!("{}: {}", e.label, e.detail),
                    10.5,
                    false,
                    Tone::Secondary,
                );
                fixed_width(&x, inner);
                body.addArrangedSubview(&x);
            }
        }
        for (text, tone) in [(&a.note, Tone::Yellow), (&a.hint, Tone::Yellow)] {
            if let Some(t) = text {
                let x = label(mtm, t, 10.5, false, tone);
                x.setLineBreakMode(objc2_app_kit::NSLineBreakMode::ByWordWrapping);
                x.setMaximumNumberOfLines(3);
                fixed_width(&x, inner);
                body.addArrangedSubview(&x);
            }
        }
        Panel::wrap(mtm, &body, width, PAD)
    }

    /// Instance chips, wrapped so a Start button is never clipped to "St…".
    fn instance_chips(&self, a: &AccountDto, inner: f64) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let rows = stack(mtm, true, 4.0);
        let mut row = flow_row(mtm, 8.0);
        let mut used = 0.0;
        for c in &a.instances {
            let (dot, tone) = match (c.known, c.running) {
                (false, _) => ("◌", Tone::Secondary),
                (true, true) => ("●", Tone::Green),
                (true, false) => ("○", Tone::Secondary),
            };
            let chip = stack(mtm, false, 3.0);
            chip.addArrangedSubview(&label(mtm, dot, 9.0, false, tone));
            chip.addArrangedSubview(&label(mtm, &c.label, 11.0, false, Tone::Secondary));
            let mut extra = 0.0;
            let start = if c.can_start {
                let mut ids = self.ivars().start_ids.borrow_mut();
                ids.push(c.id.clone());
                let b = button(
                    mtm,
                    "Start",
                    self.target(),
                    sel!(start:),
                    (ids.len() - 1) as isize,
                );
                b.setControlSize(objc2_app_kit::NSControlSize::Mini);
                extra = 58.0;
                Some(b)
            } else {
                None
            };
            // 11pt label, plus the dot. Wrap before the row runs past the card.
            let need = 18.0 + c.label.chars().count() as f64 * 6.6 + extra;
            if used > 0.0 && used + 8.0 + need > inner {
                rows.addArrangedSubview(&row);
                row = flow_row(mtm, 8.0);
                used = 0.0;
            }
            used += if used > 0.0 { 8.0 } else { 0.0 } + need;
            row.addArrangedSubview(&chip);
            if let Some(b) = start {
                row.addArrangedSubview(&b);
            }
        }
        rows.addArrangedSubview(&row);
        rows
    }

    /// Provider sections, each a heading plus a grid of account cards.
    fn limits_sections(&self, full: bool, width: f64, cols: usize) -> Retained<NSStackView> {
        let mtm = self.mtm();
        self.ivars().start_ids.borrow_mut().clear();
        let s = self.ivars().state.borrow().clone();
        let root = stack(mtm, true, 14.0);
        if s.demo {
            root.addArrangedSubview(&label(mtm, "Demo data", 12.0, true, Tone::Yellow));
        }
        if s.accounts.is_empty() {
            let loading = s.last_refresh.is_none() || s.refreshing;
            let body = stack(mtm, false, 10.0);
            if loading {
                body.addArrangedSubview(&spinner(mtm));
            }
            let text = stack(mtm, true, 3.0);
            text.addArrangedSubview(&label(
                mtm,
                if loading {
                    "Reading your accounts…"
                } else {
                    "No signed-in Claude, Codex, Antigravity or Grok instance was found."
                },
                13.0,
                true,
                Tone::Primary,
            ));
            text.addArrangedSubview(&label(
                mtm,
                if loading {
                    "The first load asks each CLI for its limits and can take about 10 seconds."
                } else {
                    "Sign in with claude, codex or agy, then press Refresh."
                },
                11.0,
                false,
                Tone::Secondary,
            ));
            body.addArrangedSubview(&text);
            root.addArrangedSubview(&Panel::wrap(mtm, &body, width, 16.0));
        }
        const GAP: f64 = 10.0;
        for p in &s.providers {
            let section_cols = cols.min(p.accounts).max(1);
            let card_w =
                ((width - GAP * (section_cols as f64 - 1.0)) / section_cols as f64).floor();
            let section = stack(mtm, true, 8.0);
            let head = stack(mtm, false, 6.0);
            head.addArrangedSubview(&provider_mark(
                mtm,
                p.provider.id(),
                20.0,
                &provider_color(p.provider),
            ));
            head.addArrangedSubview(&label(mtm, p.provider.name(), 14.0, true, Tone::Primary));
            let mut summary = format!(
                "{} account{}",
                p.accounts,
                if p.accounts == 1 { "" } else { "s" }
            );
            if let (Some(a), Some(l)) = (&p.best_account, p.best_left) {
                summary.push_str(&format!(" · most room: {} ({l:.0}% left)", short_title(a)));
            }
            let summary_label = label(mtm, &summary, 11.0, false, Tone::Secondary);
            summary_label.setToolTip(Some(&ns(&summary)));
            summary_label.setContentCompressionResistancePriority_forOrientation(
                250.0,
                objc2_app_kit::NSLayoutConstraintOrientation::Horizontal,
            );
            head.addArrangedSubview(&summary_label);
            fixed_width(&head, width);
            section.addArrangedSubview(&head);
            let cards: Vec<Retained<NSView>> = s
                .accounts
                .iter()
                .filter(|a| a.provider == p.provider)
                .map(|a| Retained::into_super(self.card(a, full, card_w)))
                .collect();
            section.addArrangedSubview(&grid(mtm, cards, section_cols, GAP));
            root.addArrangedSubview(&section);
        }
        root
    }

    /// Big "lowest left" figure, status, spinner, then `actions` on the trailing edge.
    fn header(&self, width: f64, actions: &[Retained<NSButton>]) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let s = self.ivars().state.borrow().clone();
        let head = stack(mtm, false, 10.0);
        let (big, tone, line1) = match &s.lowest {
            Some(l) => (
                format!("{:.0}%", l.percent_left),
                tone_for_left(l.percent_left),
                format!("left · {} {} · {}", l.provider.name(), l.account, l.window),
            ),
            None => ("—".into(), Tone::Secondary, "No limits read yet".into()),
        };
        if let Some(l) = &s.lowest {
            head.addArrangedSubview(&provider_mark(
                mtm,
                l.provider.id(),
                26.0,
                &provider_color(l.provider),
            ));
        }
        head.addArrangedSubview(&label(mtm, &big, 26.0, true, tone));
        let text = stack(mtm, true, 2.0);
        text.addArrangedSubview(&label(mtm, &line1, 12.5, true, Tone::Primary));
        let line2 = stack(mtm, false, 6.0);
        if s.refreshing {
            // Loading: spinner, "Updating 3 of 7 sources", and a progress bar.
            line2.addArrangedSubview(&spinner(mtm));
            let msg = if s.sync_total > 0 {
                format!(
                    "Updating {} of {} sources…",
                    (s.sync_done + 1).min(s.sync_total),
                    s.sync_total
                )
            } else {
                "Checking which apps are running…".to_string()
            };
            line2.addArrangedSubview(&label(mtm, &msg, 11.0, true, Tone::Accent));
            if s.sync_total > 0 {
                line2.addArrangedSubview(&progress(
                    mtm,
                    s.sync_done as f64,
                    s.sync_total as f64,
                    110.0,
                ));
            }
        } else {
            let now = Utc::now();
            let mut parts = Vec::new();
            if let Some(t) = s.last_refresh {
                parts.push(format!("refreshed {}", format::clock(t)));
            }
            if let Some(n) = s.next_refresh {
                parts.push(if n <= now {
                    "next refresh now".into()
                } else {
                    format!("next in {}", format::until(n, now))
                });
            }
            parts.push(format!(
                "auto every {}",
                interval_label(s.refresh_every_secs)
            ));
            if s.status != "Up to date" && !s.status.is_empty() {
                parts.push(s.status.clone());
            }
            line2.addArrangedSubview(&label(
                mtm,
                &parts.join(" · "),
                11.0,
                false,
                Tone::Secondary,
            ));
        }
        text.addArrangedSubview(&line2);
        head.addArrangedSubview(&text);
        for b in actions {
            // Refresh is pointless while one is running; say so on the button.
            if s.refreshing && b.action() == Some(sel!(refresh:)) {
                b.setEnabled(false);
                b.setTitle(&ns("Updating…"));
            }
            head.addView_inGravity(b, NSStackViewGravity::Trailing);
        }
        fixed_width(&head, width);
        head
    }

    fn popover_root(&self) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let inner = POPOVER_W - 32.0;
        let root = stack(mtm, true, 12.0);
        insets(&root, 14.0, 16.0);
        let t = self.target();
        let actions = [
            icon_button(
                mtm,
                "Refresh",
                "arrow.clockwise",
                "Refresh every account now",
                t,
                sel!(refresh:),
            ),
            icon_button(
                mtm,
                "Dashboard",
                "macwindow",
                "Open the full dashboard",
                t,
                sel!(openWindow:),
            ),
            icon_button(mtm, "Quit", "power", "Quit UsageTray", t, sel!(quit:)),
        ];
        root.addArrangedSubview(&self.header(inner, &actions));
        root.addArrangedSubview(&separator(mtm, inner));
        root.addArrangedSubview(&self.limits_sections(false, inner, 2));
        fixed_width(&root, POPOVER_W);
        root
    }

    fn render_popover(&self) {
        let started = std::time::Instant::now();
        self.ivars().popover_dirty.set(false);
        self.ivars().rendered_at.set(started);
        let Some((vc, scroll, doc)) = self.ivars().pop_view.get() else {
            return;
        };
        let pop = self.ivars().popover.get().expect("popover");
        let root = self.popover_root();
        let fit = root.fittingSize();
        // Live updates swap in place (no flicker); a fresh open fades the content in.
        swap_content(doc, &root, !pop.isShown());
        // Size everything explicitly: a hidden popover ignores setContentSize, and a
        // zero-sized view is what made it open as an empty strip.
        let size = NSSize::new(POPOVER_W, fit.height.clamp(120.0, 720.0));
        scroll.setFrameSize(size);
        vc.setPreferredContentSize(size);
        pop.setContentSize(size);
        if std::env::var_os("USAGETRAY_TRACE").is_some() {
            eprintln!("popover render: {:?}", started.elapsed());
        }
    }

    fn window(&self) -> Retained<NSWindow> {
        if let Some(w) = self.ivars().window.get() {
            return w.clone();
        }
        let mtm = self.mtm();
        let rect = NSRect::new(NSPoint::new(200.0, 200.0), NSSize::new(1040.0, 760.0));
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
        w.setMinSize(NSSize::new(640.0, 480.0));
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
        // Zoom-in on open like a document window, and remember size and position.
        w.setAnimationBehavior(objc2_app_kit::NSWindowAnimationBehavior::DocumentWindow);
        w.setFrameAutosaveName(&ns("UsageTrayDashboard"));
        let _ = self.ivars().tabs.set(tabs);
        let docs: [Retained<FlippedView>; 3] = docs.try_into().unwrap_or_else(|_| unreachable!());
        let _ = self.ivars().tab_docs.set(docs);
        let _ = self.ivars().window.set(w.clone());
        w
    }

    /// Usable content width of the dashboard tabs.
    fn dash_width(&self) -> f64 {
        self.ivars()
            .window
            .get()
            .map(|w| w.contentLayoutRect().size.width - 76.0)
            .unwrap_or(960.0)
            .max(560.0)
    }

    /// Live data update: swap in place.
    fn render_window(&self) {
        self.render_window_with(false);
    }

    fn render_window_with(&self, fade: bool) {
        let Some(docs) = self.ivars().tab_docs.get() else {
            return;
        };
        let mtm = self.mtm();
        let width = self.dash_width();

        let limits = stack(mtm, true, 18.0);
        insets(&limits, 18.0, 24.0);
        let refresh = icon_button(
            mtm,
            "Refresh",
            "arrow.clockwise",
            "Refresh every account now",
            self.target(),
            sel!(refresh:),
        );
        limits.addArrangedSubview(&self.header(width, &[refresh]));
        limits.addArrangedSubview(&self.provider_tiles(width));
        let cols = (((width + 12.0) / 372.0).floor() as usize).clamp(1, 4);
        limits.addArrangedSubview(&self.limits_sections(true, width, cols));
        swap_content(&docs[0], &limits, fade);

        swap_content(&docs[1], &self.usage_stack(width), fade);
        swap_content(&docs[2], &self.settings_stack(width), fade);
    }

    /// One tile per provider: the account with the most room left.
    fn provider_tiles(&self, width: f64) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let s = self.ivars().state.borrow().clone();
        let cols = (((width + 12.0) / 212.0).floor() as usize).clamp(1, s.providers.len().max(1));
        let tile_w = ((width - 12.0 * (cols as f64 - 1.0)) / cols as f64).floor();
        let mut tiles = Vec::new();
        for p in &s.providers {
            let body = stack(mtm, true, 4.0);
            let head = stack(mtm, false, 6.0);
            head.addArrangedSubview(&provider_mark(
                mtm,
                p.provider.id(),
                22.0,
                &provider_color(p.provider),
            ));
            head.addArrangedSubview(&label(mtm, p.provider.name(), 13.0, true, Tone::Primary));
            body.addArrangedSubview(&head);
            let (big, tone) = match p.best_left {
                Some(l) => (format!("{l:.0}% left"), tone_for_left(l)),
                None => ("—".into(), Tone::Secondary),
            };
            body.addArrangedSubview(&label(mtm, &big, 22.0, true, tone));
            let who = p
                .best_account
                .as_deref()
                .map(short_title)
                .unwrap_or_default();
            body.addArrangedSubview(&label(
                mtm,
                &format!(
                    "most room: {who} · {} account{}",
                    p.accounts,
                    if p.accounts == 1 { "" } else { "s" }
                ),
                11.0,
                false,
                Tone::Secondary,
            ));
            tiles.push(Retained::into_super(Panel::wrap(mtm, &body, tile_w, 14.0)));
        }
        grid(mtm, tiles, cols, 12.0)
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

    fn usage_stack(&self, width: f64) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let core = &self.ivars().core;
        let mode = core.settings().cost_mode;
        let r = core.usage_report(
            RANGES[self.ivars().range.get()],
            GROUPS[self.ivars().group.get()],
            mode,
        );
        let root = stack(mtm, true, 16.0);
        insets(&root, 18.0, 24.0);

        let controls = stack(mtm, false, 12.0);
        controls.addArrangedSubview(&label(mtm, "Token usage & cost", 16.0, true, Tone::Primary));
        controls.addView_inGravity(
            &self.segmented(&RANGES, self.ivars().range.get(), sel!(usageRange:)),
            NSStackViewGravity::Trailing,
        );
        controls.addView_inGravity(
            &self.segmented(
                &["Provider", "Model", "Agent"],
                self.ivars().group.get(),
                sel!(usageGroup:),
            ),
            NSStackViewGravity::Trailing,
        );
        let mi = MODES.iter().position(|m| *m == mode).unwrap_or(0);
        controls.addView_inGravity(
            &self.segmented(&["USD", "Credits", "IDR", "Tokens"], mi, sel!(usageMode:)),
            NSStackViewGravity::Trailing,
        );
        fixed_width(&controls, width);
        root.addArrangedSubview(&controls);

        let cost_text = |c: Option<f64>, partial: bool| match (mode, c) {
            (CostMode::Tokens, _) => "—".to_string(),
            (m, Some(v)) => format_cost(v, m) + if partial { "*" } else { "" },
            (_, None) => "no price".into(),
        };
        // Summary tiles.
        let top = r
            .rows
            .first()
            .map(|t| t.group.clone())
            .unwrap_or_else(|| "—".into());
        let tiles = [
            (
                "Total tokens",
                format::tokens(r.total.total),
                format!("last {}", r.range),
            ),
            (
                "Estimated cost",
                cost_text(r.total.cost, r.total.partial_price),
                if mode == CostMode::Idr {
                    format!("Rp{:.0} per USD", core.idr_rate())
                } else {
                    mode.label().to_string()
                },
            ),
            (
                "Input · Output",
                format!(
                    "{} · {}",
                    format::tokens(r.total.input + r.total.cache_read + r.total.cache_write),
                    format::tokens(r.total.output)
                ),
                format!("{} cache read", format::tokens(r.total.cache_read)),
            ),
            ("Largest", top, format!("by {}", r.group)),
        ];
        let tile_w = ((width - 36.0) / 4.0).floor();
        let row = stack(mtm, false, 12.0);
        row.setAlignment(NSLayoutAttribute::Top);
        for (title, value, sub) in tiles {
            let b = stack(mtm, true, 3.0);
            b.addArrangedSubview(&label(mtm, title, 11.0, false, Tone::Secondary));
            let v = label(mtm, &value, 20.0, true, Tone::Primary);
            fixed_width(&v, tile_w - 28.0);
            b.addArrangedSubview(&v);
            b.addArrangedSubview(&label(mtm, &sub, 10.5, false, Tone::Secondary));
            row.addArrangedSubview(&Panel::wrap(mtm, &b, tile_w, 14.0));
        }
        root.addArrangedSubview(&row);

        // Per-day chart.
        let use_cost = mode != CostMode::Tokens && r.days.iter().any(|d| d.cost.is_some());
        let values: Vec<f64> = r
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
        let peak = values.iter().cloned().fold(0.0, f64::max);
        let peak = if use_cost {
            format_cost(peak, mode)
        } else {
            format::tokens(peak as i64)
        };
        let labels: Vec<String> = r
            .days
            .iter()
            .map(|d| d.day.get(5..).unwrap_or(&d.day).replace('-', "/"))
            .collect();
        let chart_box = stack(mtm, true, 8.0);
        chart_box.addArrangedSubview(&label(
            mtm,
            &format!(
                "Per day · {}",
                if use_cost { mode.label() } else { "tokens" }
            ),
            12.0,
            true,
            Tone::Primary,
        ));
        chart_box.addArrangedSubview(&DayChart::new(
            mtm,
            values,
            labels,
            peak,
            NSSize::new(width - 28.0, 170.0),
        ));
        root.addArrangedSubview(&Panel::wrap(mtm, &chart_box, width, 14.0));

        // Table.
        let mut t = format!(
            "{:<34} {:>9} {:>11} {:>12} {:>9} {:>9} {:>12}\n",
            "", "Input", "Cache read", "Cache write", "Output", "Total", "Cost"
        );
        for row in r.rows.iter().chain(std::iter::once(&r.total)) {
            let name: String = row.group.chars().take(34).collect();
            t.push_str(&format!(
                "{:<34} {:>9} {:>11} {:>12} {:>9} {:>9} {:>12}\n",
                name,
                format::tokens(row.input),
                format::tokens(row.cache_read),
                format::tokens(row.cache_write),
                format::tokens(row.output),
                format::tokens(row.total),
                cost_text(row.cost, row.partial_price)
            ));
        }
        let table = stack(mtm, true, 8.0);
        table.addArrangedSubview(&label(mtm, "Breakdown", 12.0, true, Tone::Primary));
        table.addArrangedSubview(&mono(mtm, t.trim_end(), 11.5));
        root.addArrangedSubview(&Panel::wrap(mtm, &table, width, 14.0));

        let mut notes = vec![ESTIMATE_LABEL.to_string()];
        if r.demo {
            notes.push("demo data".into());
        }
        if !r.no_price.is_empty() && mode != CostMode::Tokens {
            notes.push(format!("* no price: {}", r.no_price.join(", ")));
        }
        let n = label(mtm, &notes.join("  ·  "), 10.5, false, Tone::Secondary);
        fixed_width(&n, width);
        root.addArrangedSubview(&n);
        root
    }

    fn settings_stack(&self, width: f64) -> Retained<NSStackView> {
        let mtm = self.mtm();
        let s = self.ivars().state.borrow().clone();
        let root = stack(mtm, true, 16.0);
        insets(&root, 18.0, 24.0);
        let section = |title: &str, body: &NSStackView| {
            let b = stack(mtm, true, 10.0);
            b.addArrangedSubview(&label(mtm, title, 13.0, true, Tone::Primary));
            b.addArrangedSubview(body);
            Panel::wrap(mtm, &b, width, 16.0)
        };

        let found = stack(mtm, true, 6.0);
        for d in &s.found {
            let row = stack(mtm, false, 10.0);
            row.addArrangedSubview(&provider_mark(
                mtm,
                d.provider.id(),
                16.0,
                &provider_color(d.provider),
            ));
            let name = label(
                mtm,
                &format!("{} · {}", d.provider.name(), d.label),
                12.0,
                false,
                Tone::Primary,
            );
            fixed_width(&name, 220.0);
            row.addArrangedSubview(&name);
            let st = label(
                mtm,
                if d.running { "up" } else { "off" },
                11.0,
                true,
                if d.running {
                    Tone::Green
                } else {
                    Tone::Secondary
                },
            );
            fixed_width(&st, 36.0);
            row.addArrangedSubview(&st);
            let path = label(mtm, &d.path, 11.0, false, Tone::Secondary);
            fixed_width(&path, width - 340.0);
            row.addArrangedSubview(&path);
            found.addArrangedSubview(&row);
            if let Some(p) = &d.problem {
                found.addArrangedSubview(&indent(
                    mtm,
                    &label(mtm, p, 11.0, false, Tone::Yellow),
                    30.0,
                ));
            }
        }
        if s.found.is_empty() {
            found.addArrangedSubview(&label(
                mtm,
                "Nothing found yet.",
                11.0,
                false,
                Tone::Secondary,
            ));
        }
        root.addArrangedSubview(&section("Found on this machine", &found));

        let notif = stack(mtm, true, 6.0);
        notif.addArrangedSubview(&checkbox(
            mtm,
            "Alert at 80% and 95% used, and when an exhausted limit resets",
            s.settings.notifications,
            self.target(),
            sel!(toggleNotifications:),
        ));
        root.addArrangedSubview(&section("Notifications", &notif));

        let refresh = stack(mtm, true, 8.0);
        let pick =
            |choices: &[u64], current: u64| choices.iter().position(|c| *c == current).unwrap_or(0);
        for (title, choices, current, action) in [
            (
                "In the background",
                &BACKGROUND_CHOICES[..],
                s.settings.refresh_background_secs,
                sel!(setBackgroundInterval:),
            ),
            (
                "While the menu or dashboard is open",
                &OPEN_CHOICES[..],
                s.settings.refresh_open_secs,
                sel!(setOpenInterval:),
            ),
        ] {
            let row = stack(mtm, false, 10.0);
            let l = label(mtm, title, 12.0, false, Tone::Primary);
            fixed_width(&l, 260.0);
            row.addArrangedSubview(&l);
            let names: Vec<String> = choices.iter().map(|c| interval_label(*c)).collect();
            let names: Vec<&str> = names.iter().map(String::as_str).collect();
            row.addArrangedSubview(&self.segmented(&names, pick(choices, current), action));
            refresh.addArrangedSubview(&row);
        }
        let next = match s.next_refresh {
            Some(n) if n > Utc::now() => format!(
                "Next automatic refresh at {} (in {}). Refresh in the menu updates right away.",
                format::clock(n),
                format::until(n, Utc::now())
            ),
            _ => "Refresh in the menu updates right away.".to_string(),
        };
        refresh.addArrangedSubview(&label(mtm, &next, 11.0, false, Tone::Secondary));
        root.addArrangedSubview(&section("Refresh", &refresh));

        let fx = stack(mtm, true, 6.0);
        let field_row = stack(mtm, false, 8.0);
        field_row.addArrangedSubview(&label(
            mtm,
            "Rupiah per US dollar",
            12.0,
            false,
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
        fixed_width(&field, 140.0);
        field_row.addArrangedSubview(&field);
        fx.addArrangedSubview(&field_row);
        fx.addArrangedSubview(&label(
            mtm,
            "Press Return to save. Leave empty to use the fetched rate.",
            11.0,
            false,
            Tone::Secondary,
        ));
        root.addArrangedSubview(&section("Currency", &fx));

        let about = stack(mtm, true, 4.0);
        for line in [
            format!("UsageTray {} · {}", s.version, s.os),
            format!("Data: {}", s.data_dir),
            "Reads limits through the signed-in CLIs. Never reads login tokens or sends prompts."
                .into(),
            "Limit reading follows T3 Code (MIT). Update with: git pull && ./install.sh --app"
                .into(),
        ] {
            about.addArrangedSubview(&label(mtm, &line, 11.0, false, Tone::Secondary));
        }
        root.addArrangedSubview(&section("About", &about));
        root
    }
}

fn provider_color(p: usagetray_core::model::Provider) -> Retained<objc2_app_kit::NSColor> {
    use usagetray_core::model::Provider;
    match p {
        Provider::Claude => objc2_app_kit::NSColor::systemOrangeColor(),
        Provider::Codex => objc2_app_kit::NSColor::systemTealColor(),
        Provider::Antigravity => objc2_app_kit::NSColor::systemPurpleColor(),
        Provider::Grok => objc2_app_kit::NSColor::systemIndigoColor(),
        Provider::Cursor => objc2_app_kit::NSColor::systemGrayColor(),
    }
}

impl Controller {
    /// Render the popover and every window tab to PNG in light and dark mode, then exit.
    /// Used for layout review without screen-recording permission.
    fn snapshot_popover(&self, dir: &str, tag: &str) {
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
            write_png(&boxed, &format!("{dir}/popover-{tag}-{name}.png"));
        }
    }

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

/// Replace a document view's content, fading the new one in when `fade` is set.
fn swap_content(doc: &NSView, v: &NSView, fade: bool) {
    pin_top(doc, v);
    if fade {
        v.setAlphaValue(0.0);
        NSAnimationContext::beginGrouping();
        let ctx = NSAnimationContext::currentContext();
        ctx.setDuration(0.18);
        v.animator().setAlphaValue(1.0);
        NSAnimationContext::endGrouping();
    }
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
            pop_view: OnceCell::new(),
            window: OnceCell::new(),
            tab_docs: OnceCell::new(),
            tabs: OnceCell::new(),
            start_ids: RefCell::new(Vec::new()),
            range: Cell::new(1),
            group: Cell::new(1),
            popover_dirty: Cell::new(true),
            rendered_at: Cell::new(std::time::Instant::now()),
            icon: Cell::new(None),
        },
    );
    if let Some(dir) = snapshot {
        let core = controller.ivars().core.clone();
        // Capture the loading state mid-refresh, then everything once it is done.
        let job = controller.ivars().rt.spawn({
            let core = core.clone();
            async move { core.refresh().await }
        });
        std::thread::sleep(std::time::Duration::from_millis(1500));
        *controller.ivars().state.borrow_mut() = core.state();
        controller.snapshot_popover(&dir, "loading");
        let _ = controller.ivars().rt.block_on(job);
        *controller.ivars().state.borrow_mut() = core.state();
        controller.snapshots(&dir);
        return;
    }
    controller.setup();
    if std::env::args().any(|a| a == "--window") {
        controller.show_window();
    }
    if std::env::args().any(|a| a == "--popover") {
        // With USAGETRAY_TRACE, also close and reopen to time a repeat click.
        let times: &[f64] = if std::env::var_os("USAGETRAY_TRACE").is_some() {
            &[0.8, 2.0, 3.0]
        } else {
            &[0.8]
        };
        for t in times {
            // SAFETY: one-shot timer on the main run loop targeting the controller.
            unsafe {
                NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(
                    *t,
                    controller.target(),
                    sel!(togglePopover:),
                    None,
                    false,
                );
            }
        }
    }
    app.run();
}
