//! Text formatting shared by the TUI and the macOS app.

use crate::state::{AccountDto, PaceDto, WindowDto};
use chrono::{DateTime, Local, Utc};

pub const SPARK: [char; 8] = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'];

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
