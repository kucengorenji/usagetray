//! Rendering. 16 ANSI colors only, so the terminal theme decides the palette; `NO_COLOR` drops them.

use chrono::Utc;
use ratatui::layout::{Constraint, Layout, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{
    Bar, BarChart, BarGroup, Block, Borders, Clear, Paragraph, Row, Table, Wrap,
};
use ratatui::Frame;
use usagetray_core::pricing::{format_cost, CostMode, ESTIMATE_LABEL};
use usagetray_core::state::{interval_label, AccountDto, Freshness, WindowDto, REFRESH_CHOICES};

use crate::app::{App, Hit, Tab, GROUPS, RANGES};
use usagetray_core::fmt as format;

struct Theme {
    color: bool,
}

impl Theme {
    fn fg(&self, c: Color) -> Style {
        if self.color {
            Style::default().fg(c)
        } else {
            Style::default()
        }
    }
    fn bold(&self) -> Style {
        Style::default().add_modifier(Modifier::BOLD)
    }
    fn dim(&self) -> Style {
        if self.color {
            Style::default().fg(Color::DarkGray)
        } else {
            Style::default()
        }
    }
    fn level(&self, left: f64) -> Style {
        self.fg(if left >= 50.0 {
            Color::Green
        } else if left >= 20.0 {
            Color::Yellow
        } else {
            Color::Red
        })
    }
}

pub fn draw(f: &mut Frame, app: &mut App) {
    app.hits.clear();
    app.tooltips.clear();
    let t = Theme { color: app.color };
    let [header, tabs, body, footer] = Layout::vertical([
        Constraint::Length(1),
        Constraint::Length(2),
        Constraint::Min(3),
        Constraint::Length(1),
    ])
    .areas(f.area());
    draw_header(f, app, &t, header);
    draw_tabs(f, app, &t, tabs);
    match app.tab {
        Tab::Limits => draw_limits(f, app, &t, body),
        Tab::Usage => draw_usage(f, app, &t, body),
        Tab::Settings => draw_settings(f, app, &t, body),
    }
    draw_footer(f, app, &t, footer);
    if app.help {
        draw_help(f, &t);
    } else if let Some((x, y)) = app.mouse {
        if let Some((_, text)) = app.tooltips.iter().find(|(r, _)| r.contains((x, y).into())) {
            let width = 80.min(f.area().width);
            let content = Paragraph::new(text.as_str()).wrap(Wrap { trim: false });
            let height = (text.lines().map(|line| line.chars().count().max(1).div_ceil(width.saturating_sub(2).max(1) as usize)).sum::<usize>() as u16 + 2).min(f.area().height);
            let area = Rect::new(x.min(f.area().width.saturating_sub(width)), (y + 1).min(f.area().height.saturating_sub(height)), width, height);
            f.render_widget(Clear, area);
            f.render_widget(content.block(Block::bordered().title(" Reset status ")), area);
        }
    }
}

fn draw_header(f: &mut Frame, app: &App, t: &Theme, area: Rect) {
    let s = &app.state;
    let mut left = vec![Span::styled(" UsageTray ", t.bold())];
    if s.demo {
        left.push(Span::styled(
            " DEMO DATA ",
            if t.color {
                Style::default().fg(Color::Black).bg(Color::Yellow)
            } else {
                t.bold()
            },
        ));
        left.push(Span::raw(" "));
    }
    let refreshed = match s.last_refresh {
        Some(r) => format!("refreshed {} ", format::clock(r)),
        None => String::new(),
    };
    let status = if s.refreshing && s.sync_total > 0 {
        let done = s.sync_done.min(s.sync_total);
        let filled = done * 8 / s.sync_total;
        format!(
            "⟳ updating {}/{} {}{}",
            (done + 1).min(s.sync_total),
            s.sync_total,
            "■".repeat(filled),
            "□".repeat(8 - filled)
        )
    } else if s.refreshing {
        "⟳ updating…".to_string()
    } else {
        let next = match s.next_refresh {
            Some(n) if n > Utc::now() => format!("next in {}", format::until(n, Utc::now())),
            _ => "next now".to_string(),
        };
        format!("{} · {next}", s.status)
    };
    let mut right = format!("{refreshed}· {status} ");
    let used: usize = left.iter().map(|s| s.width()).sum();
    let budget = (area.width as usize).saturating_sub(used);
    match &s.lowest {
        Some(l) => {
            let pct = format!("● {:.0}% left", l.percent_left);
            // Drop detail from the right until it fits: window, then status, then account.
            let full = format!(" · {} {} · {}", l.provider.name(), l.account, l.window);
            let short = format!(" · {} {}", l.provider.name(), l.account);
            let w = |x: &str| x.chars().count();
            let mut detail = full;
            if w(&pct) + w(&detail) + w(&right) > budget {
                detail = short;
            }
            if w(&pct) + w(&detail) + w(&right) > budget {
                right = format!("{status} ");
            }
            if w(&pct) + w(&detail) + w(&right) > budget {
                let room = budget.saturating_sub(w(&pct) + w(&right) + 1);
                detail = detail.chars().take(room).collect::<String>() + "…";
            }
            left.push(Span::styled(
                pct,
                t.level(l.percent_left).add_modifier(Modifier::BOLD),
            ));
            left.push(Span::raw(detail));
        }
        None => left.push(Span::styled("no limits read yet", t.dim())),
    }
    let used: usize = left.iter().map(|s| s.width()).sum();
    let pad = (area.width as usize).saturating_sub(used + right.chars().count());
    left.push(Span::raw(" ".repeat(pad)));
    left.push(Span::styled(right, t.dim()));
    f.render_widget(Paragraph::new(Line::from(left)), area);
}

fn draw_tabs(f: &mut Frame, app: &mut App, t: &Theme, area: Rect) {
    let mut spans = vec![Span::raw(" ")];
    let mut x = area.x + 1;
    for (i, tab) in Tab::ALL.iter().enumerate() {
        let label = format!(" {} {} ", i + 1, tab.title());
        let w = label.chars().count() as u16;
        app.hits.push((Rect::new(x, area.y, w, 1), Hit::Tab(*tab)));
        let style = if *tab == app.tab {
            if t.color {
                Style::default()
                    .fg(Color::Black)
                    .bg(Color::Cyan)
                    .add_modifier(Modifier::BOLD)
            } else {
                t.bold().add_modifier(Modifier::REVERSED)
            }
        } else {
            Style::default()
        };
        spans.push(Span::styled(label, style));
        spans.push(Span::raw(" "));
        x += w + 1;
    }
    let lines = vec![
        Line::from(spans),
        Line::styled("─".repeat(area.width as usize), t.dim()),
    ];
    f.render_widget(Paragraph::new(lines), area);
}

fn draw_footer(f: &mut Frame, app: &App, t: &Theme, area: Rect) {
    let keys = match (app.editing_idr.is_some(), app.tab) {
        (true, _) => "type rupiah per US dollar · Enter save (empty = fetched rate) · Esc cancel",
        (_, Tab::Limits) => {
            "Tab/1-3 tabs · ↑↓ jk select · r refresh · s start · c cost · ? help · q quit"
        }
        (_, Tab::Usage) => {
            "t range · g group · c cost mode · ↑↓ scroll · r refresh · ? help · q quit"
        }
        (_, Tab::Settings) => {
            "b refresh interval · n notifications · e IDR rate · r refresh · q quit"
        }
    };
    let line = match &app.message {
        Some(m) => Line::from(vec![
            Span::styled(format!(" {m} "), t.fg(Color::Cyan)),
            Span::styled(keys, t.dim()),
        ]),
        None => Line::styled(format!(" {keys}"), t.dim()),
    };
    f.render_widget(Paragraph::new(line), area);
}

fn freshness_span(a: &AccountDto, t: &Theme) -> Span<'static> {
    let now = Utc::now();
    let (txt, style) = match a.freshness {
        Freshness::Fresh => ("Fresh", t.fg(Color::Green)),
        Freshness::Aging => ("Aging", t.fg(Color::Yellow)),
        Freshness::Stale => ("Stale", t.fg(Color::Red)),
    };
    Span::styled(
        format!(
            "{txt} · {}{}",
            format::ago(a.observed_at, now),
            if a.live { "" } else { " · passive" }
        ),
        style,
    )
}

fn window_lines(w: &WindowDto, width: usize, t: &Theme) -> Vec<Line<'static>> {
    let now = Utc::now();
    let lw = (width / 3).clamp(14, 28);
    // Wide: one line per window with fixed reset/pace/sparkline columns.
    const RESET_W: usize = 30;
    const PACE_W: usize = 40;
    let wide = width >= 130;
    let fixed = lw
        + 5
        + 11
        + if wide {
            RESET_W + PACE_W + 2 + 12 + 2
        } else {
            0
        };
    let bw = width.saturating_sub(fixed).clamp(8, 32);
    let label: String = w.label.chars().take(lw).collect();
    let style = t.level(w.left_percent);
    // `│` marks how far through the window we are; fill past it means burning too fast.
    let mut first = vec![Span::raw(format!("    {label:<lw$} "))];
    for (text, cell) in format::bar_cells(w.used_percent, w.elapsed_percent, bw) {
        first.push(match cell {
            format::Cell::Filled => Span::styled(text, style),
            format::Cell::Empty => Span::styled(text, t.dim()),
            format::Cell::Marker => Span::styled(text, t.bold()),
        });
    }
    first.push(Span::styled(
        format!(" {:>3.0}% used", w.used_percent),
        style,
    ));
    let reset = format::reset_text(w, now);
    let pace = w.pace.as_ref().map(format::pace_text);
    let spark = format::sparkline(&w.history, 12);
    let indent = " ".repeat(lw + 5);
    if wide {
        first.push(Span::styled(format!("  {reset:<RESET_W$}"), t.dim()));
        first.push(Span::raw(format!(" {:<PACE_W$}", pace.unwrap_or_default())));
        if !spark.is_empty() {
            first.push(Span::styled(format!("  {spark}"), t.fg(Color::Cyan)));
        }
        return vec![Line::from(first)];
    }
    let mut out = vec![
        Line::from(first),
        Line::styled(format!("{indent}{reset}"), t.dim()),
    ];
    if pace.is_some() || !spark.is_empty() {
        let mut l = vec![Span::raw(indent)];
        if !spark.is_empty() {
            l.push(Span::styled(format!("{spark} "), t.fg(Color::Cyan)));
        }
        if let Some(p) = pace {
            l.push(Span::raw(p));
        }
        out.push(Line::from(l));
    }
    out
}

fn draw_limits(f: &mut Frame, app: &mut App, t: &Theme, area: Rect) {
    let width = area.width as usize;
    let mut lines: Vec<Line> = Vec::new();
    let mut card_rows: Vec<(usize, usize)> = Vec::new();
    // Start buttons as (line index, column, width, instance id).
    let mut starts: Vec<(usize, u16, u16, String)> = Vec::new();
    let mut tips: Vec<(usize, u16, u16, String)> = Vec::new();
    let s = app.state.clone();
    if s.accounts.is_empty() {
        lines.push(Line::raw(""));
        lines.push(Line::raw(if s.refreshing || s.last_refresh.is_none() {
            "  Looking for supported AI apps and CLIs…"
        } else {
            "  No supported AI app or CLI was found on this machine."
        }));
        lines.push(Line::styled(
            "  See the Settings tab for what was found.",
            t.dim(),
        ));
    }
    for p in &s.providers {
        let best = match (&p.best_account, p.best_left) {
            (Some(a), Some(l)) => vec![
                Span::raw(" · most room: "),
                Span::styled(
                    format!("{} {l:.0}% left", usagetray_core::state::short_title(a)),
                    t.level(l),
                ),
            ],
            _ => vec![],
        };
        let mut head = vec![
            Span::styled(
                format!(" {}", p.provider.name()),
                t.bold().patch(t.fg(Color::Magenta)),
            ),
            Span::styled(
                format!(
                    " · {} account{}",
                    p.accounts,
                    if p.accounts == 1 { "" } else { "s" }
                ),
                t.dim(),
            ),
        ];
        head.extend(best);
        lines.push(Line::from(head));
        for (idx, a) in s
            .accounts
            .iter()
            .enumerate()
            .filter(|(_, a)| a.provider == p.provider)
        {
            let start = lines.len();
            let sel = idx == app.selected;
            let marker = if sel { " ▶ " } else { "   " };
            let mut title = vec![
                Span::styled(marker, t.fg(Color::Cyan)),
                Span::styled(
                    a.title.clone(),
                    if sel {
                        t.bold().add_modifier(Modifier::UNDERLINED)
                    } else {
                        t.bold()
                    },
                ),
            ];
            let badges = format::reset_badges(a, Utc::now());
            for b in &badges {
                let col = title.iter().map(Span::width).sum::<usize>() as u16;
                let badge = Span::styled(format!("  ↻ {}", b.text), t.fg(Color::Cyan));
                tips.push((lines.len(), col, badge.width() as u16, b.tooltip.clone()));
                title.push(badge);
            }
            if let Some(sub) = &a.subtitle {
                title.push(Span::styled(format!("  {sub}"), t.dim()));
            }
            title.push(Span::raw("  "));
            if a.syncing {
                title.push(Span::styled("⟳ syncing  ", t.fg(Color::Cyan)));
            }
            title.push(freshness_span(a, t));
            lines.push(Line::from(title));
            let mut chips = vec![Span::raw("    ")];
            let mut col = 4u16;
            for c in &a.instances {
                let (dot, state, style) = match (c.known, c.running) {
                    (false, _) => ("·", "…", t.dim()),
                    (true, true) => ("●", "up", t.fg(Color::Green)),
                    (true, false) => ("○", "off", t.dim()),
                };
                let txt = format!("{} {dot} {state}", c.label);
                col += txt.chars().count() as u16;
                chips.push(Span::styled(txt, style));
                if c.can_start {
                    let btn = " [Start]";
                    starts.push((lines.len(), col + 1, 7, c.id.clone()));
                    chips.push(Span::styled(
                        btn,
                        t.fg(Color::Cyan).add_modifier(Modifier::BOLD),
                    ));
                    col += btn.chars().count() as u16;
                }
                chips.push(Span::raw("   "));
                col += 3;
            }
            lines.push(Line::from(chips));
            for w in &a.windows {
                lines.extend(window_lines(w, width, t));
            }
            for b in &badges {
                for detail in b.tooltip.lines() {
                    lines.push(Line::styled(format!("    {detail}"), t.dim()));
                }
            }
            for e in a.extras.iter().filter(|e| e.reset.is_none() && e.label != "Banked resets") {
                lines.push(Line::from(vec![
                    Span::styled(format!("    {:<20} ", e.label), t.dim()),
                    Span::raw(e.detail.clone()),
                ]));
            }
            if let Some(n) = &a.note {
                lines.push(Line::styled(format!("    {n}"), t.fg(Color::Yellow)));
            }
            if let Some(h) = &a.hint {
                lines.push(Line::styled(format!("    {h}"), t.fg(Color::Yellow)));
            }
            lines.push(Line::raw(""));
            card_rows.push((idx, start));
        }
    }
    // Keep the selected card on screen.
    let h = area.height as usize;
    if let Some(&(_, start)) = card_rows.iter().find(|(i, _)| *i == app.selected) {
        let end = card_end(&card_rows, &lines, app.selected);
        let mut scroll = app.scroll as usize;
        if start < scroll + 1 {
            scroll = start.saturating_sub(1);
        } else if end > scroll + h {
            scroll = end.saturating_sub(h).min(start.saturating_sub(1));
        }
        app.scroll = scroll as u16;
    }
    let scroll = app.scroll as usize;
    for (line, col, w, text) in tips {
        if line >= scroll && line < scroll + h && col < area.width {
            app.tooltips.push((Rect::new(area.x + col, area.y + (line - scroll) as u16, w.min(area.width - col), 1), text));
        }
    }
    for (line, col, w, id) in starts {
        if line >= scroll && line < scroll + h {
            app.hits.push((
                Rect::new(area.x + col, area.y + (line - scroll) as u16, w, 1),
                Hit::Start(id),
            ));
        }
    }
    for (i, &(idx, start)) in card_rows.iter().enumerate() {
        let end = card_rows.get(i + 1).map(|c| c.1).unwrap_or(lines.len());
        let (a, b) = (start.max(scroll), end.min(scroll + h));
        if a < b {
            app.hits.push((
                Rect::new(area.x, area.y + (a - scroll) as u16, 3, (b - a) as u16),
                Hit::Card(idx),
            ));
        }
    }
    f.render_widget(Paragraph::new(lines).scroll((app.scroll, 0)), area);
}

fn card_end(rows: &[(usize, usize)], lines: &[Line], selected: usize) -> usize {
    let pos = rows.iter().position(|(i, _)| *i == selected).unwrap_or(0);
    rows.get(pos + 1).map(|r| r.1).unwrap_or(lines.len())
}

fn draw_usage(f: &mut Frame, app: &mut App, t: &Theme, area: Rect) {
    let range = RANGES[app.range];
    let group = GROUPS[app.group];
    let mode = app.mode;
    let report = app.report().clone();
    let [controls, table_area, chart_area] = Layout::vertical([
        Constraint::Length(3),
        Constraint::Length(
            (report.rows.len() as u16 + 3)
                .min(area.height.saturating_sub(9))
                .max(4),
        ),
        Constraint::Min(5),
    ])
    .areas(area);

    let seg = |opts: &[&str], cur: &str| -> Vec<Span<'static>> {
        let mut v = Vec::new();
        for o in opts {
            let style = if *o == cur {
                t.bold()
                    .patch(t.fg(Color::Cyan))
                    .add_modifier(Modifier::REVERSED)
            } else {
                t.dim()
            };
            v.push(Span::styled(format!(" {o} "), style));
        }
        v
    };
    let mut l1 = vec![Span::raw(" Range ")];
    l1.extend(seg(&RANGES, range));
    l1.push(Span::raw("   By "));
    l1.extend(seg(&GROUPS, group));
    let mut l2 = vec![Span::raw(" Cost  ")];
    l2.extend(seg(&["USD", "Credits", "IDR", "Tokens"], mode.label()));
    let note = if mode == CostMode::Idr {
        format!("   {ESTIMATE_LABEL} · Rp{:.0}/USD", app.core.idr_rate())
    } else {
        format!("   {ESTIMATE_LABEL}")
    };
    l2.push(Span::styled(note, t.dim()));
    let mut ctl = vec![Line::from(l1), Line::from(l2)];
    if report.demo {
        ctl.push(Line::styled(" Demo data", t.fg(Color::Yellow)));
    } else if !report.no_price.is_empty() && mode != CostMode::Tokens {
        let names: String = report.no_price.join(", ");
        ctl.push(Line::styled(format!(" * no price: {names}"), t.dim()));
    }
    f.render_widget(Paragraph::new(ctl), controls);

    let cost_txt = |c: Option<f64>, partial: bool| match (mode, c) {
        (CostMode::Tokens, _) => String::new(),
        (m, Some(v)) => format_cost(v, m) + if partial { "*" } else { "" },
        (_, None) => "no price".into(),
    };
    let wide = area.width >= 100;
    let mut rows: Vec<Row> = Vec::new();
    for r in report.rows.iter().skip(app.scroll as usize) {
        let mut cells = vec![
            r.group.clone(),
            format::tokens(r.input),
            format::tokens(r.cache_read),
            format::tokens(r.cache_write),
            format::tokens(r.output),
            format::tokens(r.total),
        ];
        cells.push(cost_txt(r.cost, r.partial_price));
        rows.push(Row::new(cells));
    }
    let total = &report.total;
    rows.push(
        Row::new(vec![
            "Total".to_string(),
            format::tokens(total.input),
            format::tokens(total.cache_read),
            format::tokens(total.cache_write),
            format::tokens(total.output),
            format::tokens(total.total),
            cost_txt(total.cost, total.partial_price),
        ])
        .style(t.bold()),
    );
    let num = Constraint::Length(if wide { 11 } else { 7 });
    let table = Table::new(
        rows,
        [
            Constraint::Min(14),
            num,
            num,
            num,
            num,
            num,
            Constraint::Length(12),
        ],
    )
    .header(
        Row::new(if wide {
            vec![
                "",
                "Input",
                "Cache read",
                "Cache write",
                "Output",
                "Total",
                "Cost",
            ]
        } else {
            vec!["", "Input", "C.read", "C.write", "Output", "Total", "Cost"]
        })
        .style(t.dim().add_modifier(Modifier::BOLD)),
    )
    .column_spacing(1);
    f.render_widget(table, table_area);

    // Daily bars: cost when priced, tokens otherwise.
    let use_cost = mode != CostMode::Tokens && report.days.iter().any(|d| d.cost.is_some());
    let max_bars = (chart_area.width as usize / 4).max(1);
    let days = &report.days[report.days.len().saturating_sub(max_bars)..];
    let bar_w =
        ((chart_area.width as usize / days.len().max(1)).saturating_sub(1)).clamp(1, 6) as u16;
    let bars: Vec<Bar> = days
        .iter()
        .map(|d| {
            let v = if use_cost {
                (d.cost.unwrap_or(0.0) * 100.0) as u64
            } else {
                d.tokens as u64
            };
            Bar::default()
                .value(v)
                .text_value(String::new())
                .label(Line::from(d.day.get(8..10).unwrap_or("").to_string()))
                .style(t.fg(Color::Cyan))
        })
        .collect();
    let span = match (days.first(), days.last()) {
        (Some(a), Some(b)) => format!(" · {} – {}", a.day, b.day),
        _ => String::new(),
    };
    let peak = if use_cost {
        days.iter()
            .filter_map(|d| d.cost)
            .fold(0.0, f64::max)
            .max(0.0)
    } else {
        days.iter().map(|d| d.tokens).max().unwrap_or(0) as f64
    };
    let peak = if use_cost {
        format_cost(peak, mode)
    } else {
        format::tokens(peak as i64)
    };
    let unit = if use_cost { mode.label() } else { "tokens" };
    let title = format!(" Per day · {unit}{span} · peak {peak} ");
    let chart = BarChart::default()
        .block(
            Block::default()
                .borders(Borders::TOP)
                .title(title)
                .border_style(t.dim()),
        )
        .data(BarGroup::default().bars(&bars))
        .bar_width(bar_w)
        .bar_gap(1);
    f.render_widget(chart, chart_area);
}

fn draw_settings(f: &mut Frame, app: &mut App, t: &Theme, area: Rect) {
    let s = &app.state;
    let mut lines = vec![Line::styled(" Found on this machine", t.bold())];
    if s.found.is_empty() {
        lines.push(Line::styled("   nothing yet", t.dim()));
    }
    for d in &s.found {
        let (dot, style) = if d.running {
            ("● up ", t.fg(Color::Green))
        } else {
            ("○ off", t.dim())
        };
        lines.push(Line::from(vec![
            Span::raw(format!("   {:<12} {:<16} ", d.provider.name(), d.label)),
            Span::styled(dot, style),
            Span::styled(format!("  {}", d.path), t.dim()),
        ]));
        if let Some(p) = &d.problem {
            lines.push(Line::styled(format!("      {p}"), t.fg(Color::Yellow)));
        }
    }
    lines.push(Line::raw(""));
    lines.push(Line::styled(" Auto-refresh", t.bold()));
    lines.push(Line::raw(format!(
        "   automatically        {:<14} (a to toggle)",
        if s.settings.auto_refresh {
            "on"
        } else {
            "off, r only"
        }
    )));
    lines.push(Line::raw(format!(
        "   every {} since the last refresh (b to change: {})",
        interval_label(s.settings.refresh_interval_secs),
        REFRESH_CHOICES
            .iter()
            .map(|c| interval_label(*c))
            .collect::<Vec<_>>()
            .join(", ")
    )));
    lines.push(Line::styled(
        "   Opening this UI shows saved usage. Press r to refresh manually.",
        t.dim(),
    ));
    if let Some(n) = s.next_refresh.filter(|n| *n > Utc::now()) {
        lines.push(Line::styled(
            format!(
                "   next automatic refresh at {} (in {}); r refreshes now",
                format::clock(n),
                format::until(n, Utc::now())
            ),
            t.dim(),
        ));
    }
    lines.push(Line::raw(""));
    lines.push(Line::styled(" Notifications", t.bold()));
    lines.push(Line::raw(format!(
        "   [{}] alerts at 80% and 95% used, and when an exhausted limit resets   (n)",
        if s.settings.notifications { "x" } else { " " }
    )));
    lines.push(Line::raw(""));
    lines.push(Line::styled(" Rupiah per US dollar", t.bold()));
    let rate = match (&app.editing_idr, s.settings.idr_per_usd) {
        (Some(buf), _) => Line::from(vec![
            Span::raw("   "),
            Span::styled(format!("{buf}▏"), t.fg(Color::Cyan)),
        ]),
        (None, Some(v)) => Line::raw(format!("   {v:.0} (manual)   (e to edit)")),
        (None, None) => Line::raw(format!(
            "   {:.0} (auto, from frankfurter.dev)   (e to set manually)",
            app.core.idr_rate()
        )),
    };
    lines.push(rate);
    lines.push(Line::raw(""));
    lines.push(Line::styled(" About", t.bold()));
    lines.push(Line::raw(format!("   UsageTray {} · {}", s.version, s.os)));
    lines.push(Line::raw(format!("   Data: {}", s.data_dir)));
    lines.push(Line::styled(
        "   Claude reset status uses the existing login; tokens are never saved or logged.",
        t.dim(),
    ));
    lines.push(Line::styled(
        "   Update: rerun the install script. Limit reading follows T3 Code (MIT).",
        t.dim(),
    ));
    f.render_widget(
        Paragraph::new(lines)
            .scroll((app.scroll, 0))
            .wrap(Wrap { trim: false }),
        area,
    );
}

fn draw_help(f: &mut Frame, t: &Theme) {
    let area = f.area();
    let w = 62.min(area.width.saturating_sub(2));
    let h = 17.min(area.height.saturating_sub(2));
    let r = Rect::new(
        area.x + (area.width - w) / 2,
        area.y + (area.height - h) / 2,
        w,
        h,
    );
    let text = vec![
        Line::raw("Tab / 1-3     switch tabs"),
        Line::raw("↑ ↓ / j k     select account (Limits) or scroll"),
        Line::raw("r             refresh now"),
        Line::raw("s             start the selected account's stopped instance"),
        Line::raw("c             cost mode: USD → Credits → IDR → Tokens"),
        Line::raw("t / g         Usage: range / group by"),
        Line::raw("n / e         Settings: notifications / IDR rate"),
        Line::raw("q / Esc       quit"),
        Line::raw(""),
        Line::styled("Mouse: click tabs, cards and [Start].", t.dim()),
        Line::styled(
            "Auto-refresh: 1, 2 or 3 hours since the last refresh.",
            t.dim(),
        ),
        Line::styled("Costs are estimates, not what your plan bills.", t.dim()),
        Line::raw(""),
        Line::styled("Press any key to close", t.dim()),
    ];
    f.render_widget(Clear, r);
    f.render_widget(
        Paragraph::new(text).block(
            Block::default()
                .borders(Borders::ALL)
                .title(" Help ")
                .border_style(t.fg(Color::Cyan)),
        ),
        r,
    );
}
