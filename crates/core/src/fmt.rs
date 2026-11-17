//! Text formatting shared by the TUI and the macOS app.

use crate::state::{AccountDto, PaceDto, WindowDto};
use chrono::{DateTime, Local, Utc};

pub const SPARK: [char; 8] = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'];

/// One kind of reset grant an account holds (Codex's banked resets,
/// Claude's full or Fable resets), counted, with every grant's own
/// deadline.
#[derive(Clone, Debug, PartialEq)]
pub struct ResetBadge {
    /// "Banked", "Full", "Fable", "5-hour", "Weekly".
    pub kind: String,
    pub count: u64,
    /// The soonest deadline among them, if any is known.
    pub next_expiry: Option<DateTime<Utc>>,
    /// One line per grant: count, state, deadline.
    pub tooltip: String,
}

impl ResetBadge {
    pub fn text(&self) -> String {
        format!("{} {}", self.kind, self.count)
    }
}

/// The reset grants still standing at `now`, one badge per kind. Spent and
/// expired grants are left out.
pub fn reset_badges(a: &AccountDto, now: DateTime<Utc>) -> Vec<ResetBadge> {
    let mut badges: Vec<ResetBadge> = Vec::new();
    for e in &a.extras {
        let Some(g) = &e.reset else { continue };
        if g.count == 0 || g.expires_at.is_some_and(|t| t <= now) {
            continue;
        }
        let kind = e.label.strip_suffix(" resets").unwrap_or(&e.label);
        let state = if g.paused {
            "paused"
        } else if g.starts_at.is_some_and(|t| t > now) {
            "not started"
        } else if g.usable_now {
            "ready"
        } else {
            "held"
        };
        let deadline = match g.expires_at {
            Some(t) => format!(
                "expires {} (in {})",
                t.with_timezone(&Local).format("%a %d %b %H:%M"),
                until(t, now)
            ),
            None if g.no_expiry => "does not expire".into(),
            None => "expiry unavailable".into(),
        };
        let line = format!("{} {kind} · {state} · {deadline}", g.count);
        if let Some(b) = badges.iter_mut().find(|b| b.kind == kind) {
            b.count = b.count.saturating_add(g.count);
            b.next_expiry = match (b.next_expiry, g.expires_at) {
                (Some(a), Some(b)) => Some(a.min(b)),
                (a, b) => a.or(b),
            };
            b.tooltip.push('\n');
            b.tooltip.push_str(&line);
        } else {
            badges.push(ResetBadge {
                kind: kind.into(),
                count: g.count,
                next_expiry: g.expires_at,
                tooltip: line,
            });
        }
    }
    badges
}

/// An account's extras as label and text: reset grants as one line per
/// kind with the soonest deadline, everything else as it came.
pub fn extra_lines(a: &AccountDto, now: DateTime<Utc>) -> Vec<(String, String)> {
    let mut lines: Vec<(String, String)> = a
        .extras
        .iter()
        .filter(|e| e.reset.is_none())
        .map(|e| (e.label.clone(), e.detail.clone()))
        .collect();
    for b in reset_badges(a, now) {
        let detail = match b.next_expiry {
            Some(t) => format!("{} · next expires in {}", b.count, until(t, now)),
            None => b.count.to_string(),
        };
        lines.push((format!("{} resets", b.kind), detail));
    }
    lines
}

pub fn tokens(n: i64) -> String {
    let f = n as f64;
    if n >= 1_000_000_000 {
        format!("{:.1}B", f / 1e9)
    } else if n >= 1_000_000 {
        format!("{:.1}M", f / 1e6)
    } else if n >= 1_000 {
        format!("{:.0}k", f / 1e3)
    } else {
        n.to_string()
    }
}

pub fn clock(t: DateTime<Utc>) -> String {
    let l = t.with_timezone(&Local);
    if l.date_naive() == Local::now().date_naive() {
        l.format("%H:%M").to_string()
    } else {
        l.format("%a %H:%M").to_string()
    }
}

pub fn until(t: DateTime<Utc>, now: DateTime<Utc>) -> String {
    let mins = (t - now).num_minutes().max(0);
    let (d, h, m) = (mins / 1440, (mins % 1440) / 60, mins % 60);
    if d > 0 {
        format!("{d}d {h}h")
    } else if h > 0 {
        format!("{h}h {m}m")
    } else if m > 0 {
        format!("{m}m")
    } else {
        format!("{}s", (t - now).num_seconds().max(0))
    }
}

pub fn ago(t: DateTime<Utc>, now: DateTime<Utc>) -> String {
    let mins = (now - t).num_minutes().max(0);
    if mins < 1 {
        "just now".into()
    } else if mins < 60 {
        format!("{mins}m ago")
    } else if mins < 48 * 60 {
        format!("{}h ago", mins / 60)
    } else {
        format!("{}d ago", mins / 1440)
    }
}

pub fn reset_text(w: &WindowDto, now: DateTime<Utc>) -> String {
    if w.reset_since_check {
        return "reset since last check".into();
    }
    match w.resets_at {
        Some(t) => format!("resets {} · in {}", clock(t), until(t, now)),
        None => "no reset time".into(),
    }
}

pub fn pace_text(p: &PaceDto) -> String {
    let rate = format!("{:.1}%/hour", p.per_hour);
    match (p.lasts_until_reset, p.runs_out_at) {
        (true, _) => format!("{rate} · lasts until reset"),
        (false, Some(t)) => format!("{rate} · runs out at {}", clock(t)),
        (false, None) => rate,
    }
}

pub fn sparkline(values: &[f64], width: usize) -> String {
    if values.is_empty() || width == 0 {
        return String::new();
    }
    let take = &values[values.len().saturating_sub(width)..];
    take.iter()
        .map(|v| SPARK[((v.clamp(0.0, 100.0) / 100.0) * 7.0).round() as usize])
        .collect()
}

pub fn bar(used: f64, width: usize) -> (String, String) {
    let filled = ((used.clamp(0.0, 100.0) / 100.0) * width as f64).round() as usize;
    ("█".repeat(filled), "░".repeat(width - filled))
}

/// Bar cells with a pace marker: `(text, Cell)` runs, so a UI can style each part.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Cell {
    Filled,
    Empty,
    Marker,
}

pub fn bar_cells(used: f64, elapsed: Option<f64>, width: usize) -> Vec<(String, Cell)> {
    let filled = ((used.clamp(0.0, 100.0) / 100.0) * width as f64).round() as usize;
    let marker = elapsed.map(|e| {
        (((e.clamp(0.0, 100.0) / 100.0) * width as f64) as usize).min(width.saturating_sub(1))
    });
    let mut out: Vec<(String, Cell)> = Vec::new();
    for i in 0..width {
        let (ch, kind) = if Some(i) == marker {
            ('│', Cell::Marker)
        } else if i < filled {
            ('█', Cell::Filled)
        } else {
            ('░', Cell::Empty)
        };
        match out.last_mut() {
            Some((s, k)) if *k == kind => s.push(ch),
            _ => out.push((ch.to_string(), kind)),
        }
    }
    out
}

pub fn instance_chips(a: &AccountDto) -> String {
    a.instances
        .iter()
        .map(|c| match (c.known, c.running) {
            (false, _) => format!("{} …", c.label),
            (true, true) => format!("{} ● up", c.label),
            (true, false) => format!("{} ○ off", c.label),
        })
        .collect::<Vec<_>>()
        .join("   ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reset_badges_group_by_kind_and_drop_expired_grants() {
        use crate::limits::claude::parse_resets;
        use serde_json::json;
        let core = crate::Core::new(crate::CoreOptions {
            demo: true,
            ..Default::default()
        })
        .unwrap();
        let mut a = core.state().accounts[0].clone();
        let now = Utc::now();
        let day = now + chrono::Duration::hours(24);
        a.extras = parse_resets(&json!({"grants":[
            {"type":"full", "resets_left":1, "ends_at":day.to_rfc3339(), "usable_now":true},
            {"type":"full", "resets_left":2, "ends_at":(now + chrono::Duration::hours(48)).to_rfc3339(), "paused":true},
            {"type":"full", "resets_left":10, "ends_at":now.to_rfc3339()}
        ]}));
        let badges = reset_badges(&a, now);
        assert_eq!(badges.len(), 1);
        assert_eq!(badges[0].kind, "Full");
        assert_eq!(badges[0].count, 3);
        assert_eq!(
            badges[0].next_expiry.map(|t| t.timestamp()),
            Some(day.timestamp())
        );
        assert_eq!(badges[0].tooltip.lines().count(), 2);
        assert!(badges[0].tooltip.contains("ready") && badges[0].tooltip.contains("paused"));
        assert!(reset_badges(&a, now + chrono::Duration::hours(49)).is_empty());
        let lines = extra_lines(&a, now);
        assert_eq!(lines.len(), 1);
        assert_eq!(lines[0].0, "Full resets");
        assert!(lines[0].1.starts_with("3 · next expires in"));
    }

    #[test]
    fn formats() {
        assert_eq!(tokens(1_234_567), "1.2M");
        assert_eq!(tokens(999), "999");
        assert_eq!(tokens(45_600), "46k");
        assert_eq!(sparkline(&[0.0, 50.0, 100.0], 10), "▁▅█");
        let cells = bar_cells(50.0, Some(75.0), 8);
        assert_eq!(
            cells,
            vec![
                ("████".into(), Cell::Filled),
                ("░░".into(), Cell::Empty),
                ("│".into(), Cell::Marker),
                ("░".into(), Cell::Empty)
            ]
        );
        let (a, b) = bar(25.0, 8);
        assert_eq!((a.chars().count(), b.chars().count()), (2, 6));
        let now = Utc::now();
        assert_eq!(until(now + chrono::Duration::minutes(130), now), "2h 10m");
        assert_eq!(until(now + chrono::Duration::seconds(45), now), "45s");
    }
}
