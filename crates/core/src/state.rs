//! `StateDto`: everything a frontend renders. Built from the store and the inventory.

use std::collections::BTreeMap;

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};

use crate::discovery::Inventory;
use crate::model::{Extra, InstanceKind, LimitWindow, Provider, Reading, WindowKind};
use crate::pricing::CostMode;
use crate::store::Store;

pub const FRESH_MINS: i64 = 15;
pub const AGING_HOURS: i64 = 6;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Freshness {
    Fresh,
    Aging,
    Stale,
}

impl Freshness {
    pub fn of(observed: DateTime<Utc>, now: DateTime<Utc>) -> Self {
        let age = now - observed;
        if age <= Duration::minutes(FRESH_MINS) {
            Freshness::Fresh
        } else if age <= Duration::hours(AGING_HOURS) {
            Freshness::Aging
        } else {
            Freshness::Stale
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Settings {
    pub notifications: bool,
    /// Manual override for "Rupiah per US dollar"; `None` uses the fetched rate.
    pub idr_per_usd: Option<f64>,
    pub cost_mode: CostMode,
    /// Time since the last completed refresh, independent of UI visibility.
    #[serde(
        default = "default_refresh_secs",
        alias = "refresh_background_secs",
        deserialize_with = "deserialize_refresh_secs"
    )]
    pub refresh_interval_secs: u64,
    /// Off: limits are read only when asked, never on a timer.
    #[serde(default = "default_true")]
    pub auto_refresh: bool,
}

fn default_true() -> bool {
    true
}

fn default_refresh_secs() -> u64 {
    REFRESH_CHOICES[0]
}

fn deserialize_refresh_secs<'de, D: serde::Deserializer<'de>>(d: D) -> Result<u64, D::Error> {
    u64::deserialize(d).map(normalize_refresh_secs)
}

/// Choices offered in Settings, in seconds.
pub const REFRESH_CHOICES: [u64; 3] = [3600, 7200, 10800];

pub fn normalize_refresh_secs(secs: u64) -> u64 {
    if REFRESH_CHOICES.contains(&secs) {
        secs
    } else {
        default_refresh_secs()
    }
}

/// `30s`, `1 min`, `15 min`.
pub fn interval_label(secs: u64) -> String {
    if secs >= 3600 && secs.is_multiple_of(3600) {
        format!(
            "{} {}",
            secs / 3600,
            if secs == 3600 { "hour" } else { "hours" }
        )
    } else if secs < 60 {
        format!("{secs}s")
    } else {
        format!("{} min", secs / 60)
    }
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            notifications: true,
            idr_per_usd: None,
            cost_mode: CostMode::Usd,
            refresh_interval_secs: default_refresh_secs(),
            auto_refresh: true,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct PaceDto {
    pub per_hour: f64,
    pub runs_out_at: Option<DateTime<Utc>>,
    pub lasts_until_reset: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct WindowDto {
    pub label: String,
    pub kind: WindowKind,
    pub used_percent: f64,
    pub left_percent: f64,
    pub resets_at: Option<DateTime<Utc>>,
    pub reset_since_check: bool,
    /// How far through the window we are, in percent of its length. Using less than this
    /// means the limit lasts; the bars draw it as a marker line.
    pub elapsed_percent: Option<f64>,
    pub pace: Option<PaceDto>,
    /// Used-percent history for the sparkline, oldest first.
    pub history: Vec<f64>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct InstanceChip {
    pub id: String,
    pub label: String,
    pub kind: InstanceKind,
    /// False until the first inventory after startup; `running` is meaningless then.
    pub known: bool,
    pub running: bool,
    pub can_start: bool,
    pub problem: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AccountDto {
    pub key: String,
    pub provider: Provider,
    pub title: String,
    pub subtitle: Option<String>,
    pub freshness: Freshness,
    pub observed_at: DateTime<Utc>,
    pub live: bool,
    pub instances: Vec<InstanceChip>,
    pub windows: Vec<WindowDto>,
    pub extras: Vec<Extra>,
    pub note: Option<String>,
    pub hint: Option<String>,
    /// A probe for one of this account's instances is running right now.
    pub syncing: bool,
    /// Lowest percent left over the 5-hour and weekly windows (or all windows).
    pub left_percent: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ProviderDto {
    pub provider: Provider,
    pub accounts: usize,
    pub best_account: Option<String>,
    pub best_left: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct LowestDto {
    pub percent_left: f64,
    pub account: String,
    pub provider: Provider,
    pub window: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct FoundDto {
    pub provider: Provider,
    pub label: String,
    pub kind: InstanceKind,
    pub path: String,
    pub running: bool,
    pub problem: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct StateDto {
    pub generated_at: DateTime<Utc>,
    pub last_refresh: Option<DateTime<Utc>>,
    pub last_scan: Option<DateTime<Utc>>,
    pub refreshing: bool,
    pub status: String,
    /// Probes finished / started in the current refresh (both 0 when idle).
    pub sync_done: usize,
    pub sync_total: usize,
    /// When the next automatic refresh is due, at the current (open or background) interval.
    pub next_refresh: Option<DateTime<Utc>>,
    /// The interval in effect right now, in seconds.
    pub refresh_every_secs: u64,
    pub demo: bool,
    pub os: String,
    pub data_dir: String,
    pub version: String,
    pub lowest: Option<LowestDto>,
    pub providers: Vec<ProviderDto>,
    pub accounts: Vec<AccountDto>,
    pub found: Vec<FoundDto>,
    pub settings: Settings,
}

impl StateDto {
    pub fn empty() -> Self {
        StateDto {
            generated_at: Utc::now(),
            last_refresh: None,
            last_scan: None,
            refreshing: false,
            status: "Starting".into(),
            sync_done: 0,
            sync_total: 0,
            next_refresh: None,
            refresh_every_secs: default_refresh_secs(),
            demo: false,
            os: crate::platform::os_label().into(),
            data_dir: String::new(),
            version: env!("CARGO_PKG_VERSION").into(),
            lowest: None,
            providers: Vec::new(),
            accounts: Vec::new(),
            found: Vec::new(),
            settings: Settings::default(),
        }
    }

    /// `UsageTray 23% left · Codex work`
    pub fn title(&self) -> String {
        match &self.lowest {
            Some(l) => format!(
                "UsageTray {:.0}% left · {} {}",
                l.percent_left,
                l.provider.name(),
                l.account
            ),
            None => "UsageTray".into(),
        }
    }
}

/// Live beats passive unless the passive reading is clearly newer.
fn pick(readings: &[&Reading]) -> Option<usize> {
    // A source that only names the account must not hide another source's numbers.
    let with_windows = readings.iter().any(|r| !r.windows.is_empty());
    let newest = |live: bool| {
        readings
            .iter()
            .enumerate()
            .filter(|(_, r)| r.live == live && (!with_windows || !r.windows.is_empty()))
            .max_by_key(|(_, r)| r.observed_at)
            .map(|(i, _)| i)
    };
    match (newest(true), newest(false)) {
        (Some(l), Some(p)) => {
            if readings[l].observed_at + Duration::minutes(FRESH_MINS) >= readings[p].observed_at {
                Some(l)
            } else {
                Some(p)
            }
        }
        (l, p) => l.or(p),
    }
}

fn history_span(kind: WindowKind) -> Duration {
    match kind {
        WindowKind::FiveHour => Duration::hours(24),
        WindowKind::Monthly => Duration::days(30),
        _ => Duration::days(7),
    }
}

/// Usage rate for a window from snapshot points `(time, used)` of the current cycle.
pub fn pace(
    window: &LimitWindow,
    points: &[(DateTime<Utc>, f64)],
    now: DateTime<Utc>,
) -> Option<PaceDto> {
    if !window.kind.is_primary() || window.used_percent >= 100.0 {
        return None;
    }
    let mut rate = None;
    // Points since the last drop, at most 3 hours back.
    if let Some(&(t_end, u_end)) = points.last() {
        let mut start = points.len() - 1;
        while start > 0 {
            let (t, u) = points[start - 1];
            if u > points[start].1 || t_end - t > Duration::hours(3) {
                break;
            }
            start -= 1;
        }
        let (t0, u0) = points[start];
        let span = t_end - t0;
        if span >= Duration::minutes(20) {
            rate = Some((u_end - u0).max(0.0) / (span.num_seconds() as f64 / 3600.0));
        }
    }
    if rate.is_none() {
        let (resets, mins) = (window.resets_at?, window.window_mins?);
        let opened = resets - Duration::minutes(mins);
        let elapsed = now - opened;
        if elapsed >= Duration::minutes(15) {
            rate = Some(window.used_percent / (elapsed.num_seconds() as f64 / 3600.0));
        }
    }
    let per_hour = rate?;
    let runs_out_at = (per_hour > 0.0).then(|| {
        now + Duration::seconds(((100.0 - window.used_percent) / per_hour * 3600.0) as i64)
    });
    let lasts_until_reset = match (runs_out_at, window.resets_at) {
        (None, _) => true,
        (Some(out), Some(reset)) => out >= reset,
        (Some(_), None) => false,
    };
    Some(PaceDto {
        per_hour,
        runs_out_at: if lasts_until_reset { None } else { runs_out_at },
        lasts_until_reset,
    })
}

fn window_dto(
    w: &LimitWindow,
    snaps: &[(DateTime<Utc>, Vec<LimitWindow>)],
    now: DateTime<Utc>,
) -> WindowDto {
    let reset_since_check = w.resets_at.is_some_and(|r| r <= now);
    let used = if reset_since_check {
        0.0
    } else {
        w.used_percent
    };
    let since = now - history_span(w.kind);
    let series: Vec<(DateTime<Utc>, f64, Option<DateTime<Utc>>)> = snaps
        .iter()
        .filter(|(t, _)| *t >= since)
        .filter_map(|(t, ws)| {
            ws.iter()
                .find(|x| x.label == w.label)
                .map(|x| (*t, x.used_percent, x.resets_at))
        })
        .collect();
    let history = series.iter().map(|(_, u, _)| *u).collect();
    let cycle: Vec<(DateTime<Utc>, f64)> = series
        .iter()
        .filter(|(_, _, r)| match (r, w.resets_at) {
            (Some(a), Some(b)) => (*a - b).num_seconds().abs() < 120,
            _ => true,
        })
        .map(|(t, u, _)| (*t, *u))
        .collect();
    let pace = if reset_since_check {
        None
    } else {
        pace(w, &cycle, now)
    };
    WindowDto {
        label: w.label.clone(),
        kind: w.kind,
        used_percent: used,
        left_percent: 100.0 - used,
        resets_at: if reset_since_check { None } else { w.resets_at },
        reset_since_check,
        elapsed_percent: match (w.resets_at, w.window_mins) {
            (Some(r), Some(m)) if !reset_since_check && m > 0 => {
                let opened = r - Duration::minutes(m);
                Some(
                    ((now - opened).num_seconds() as f64 / (m as f64 * 60.0) * 100.0)
                        .clamp(0.0, 100.0),
                )
            }
            _ => None,
        },
        pace,
        history,
    }
}

fn left_of(windows: &[WindowDto]) -> Option<f64> {
    let primary: Vec<f64> = windows
        .iter()
        .filter(|w| w.kind.is_primary())
        .map(|w| w.left_percent)
        .collect();
    let pool = if primary.is_empty() {
        windows.iter().map(|w| w.left_percent).collect()
    } else {
        primary
    };
    pool.into_iter().reduce(f64::min)
}

pub fn build(store: &Store, inv: &Inventory, settings: &Settings, now: DateTime<Utc>) -> StateDto {
    build_with(store, inv, true, settings, now)
}

/// `inv_loaded` is false before the first inventory: chips then carry no up/off state.
pub fn build_with(
    store: &Store,
    inv: &Inventory,
    inv_loaded: bool,
    settings: &Settings,
    now: DateTime<Utc>,
) -> StateDto {
    let latest = store.latest().unwrap_or_default();
    let mut groups: BTreeMap<String, Vec<&Reading>> = BTreeMap::new();
    for r in &latest {
        groups.entry(r.identity.key.clone()).or_default().push(r);
    }
    let mut accounts = Vec::new();
    for (key, rs) in groups {
        let Some(best) = pick(&rs).map(|i| rs[i]) else {
            continue;
        };
        let identity = store
            .identity(&key)
            .unwrap_or_else(|| best.identity.clone());
        let snaps = store.snapshots(&key, now - Duration::days(31));
        let windows: Vec<WindowDto> = best
            .windows
            .iter()
            .filter(|w| {
                !(identity.provider == Provider::Grok && w.resets_at.is_some_and(|r| r <= now))
            })
            .map(|w| window_dto(w, &snaps, now))
            .collect();
        let expired_cache =
            identity.provider == Provider::Grok && windows.len() < best.windows.len();
        let mut instances: Vec<InstanceChip> = Vec::new();
        for r in &rs {
            if instances.iter().any(|c| c.id == r.instance_id) {
                continue;
            }
            let chip = match inv.find(&r.instance_id) {
                Some(i) => InstanceChip {
                    id: i.id.clone(),
                    label: i.label.clone(),
                    kind: i.kind,
                    known: true,
                    running: i.running,
                    can_start: !i.running && i.launcher.is_some(),
                    problem: i.problem.clone(),
                },
                // Seen before but not found now: a stopped WSL distro, a removed profile.
                None => InstanceChip {
                    id: r.instance_id.clone(),
                    label: offline_label(&r.instance_id),
                    kind: if r.instance_id.contains("-wsl:") {
                        InstanceKind::Wsl
                    } else {
                        InstanceKind::Cli
                    },
                    known: inv_loaded,
                    running: false,
                    can_start: inv_loaded && r.instance_id.contains("-wsl:"),
                    problem: None,
                },
            };
            instances.push(chip);
        }
        instances.sort_by_key(|c| (c.kind as u8, c.label.clone()));
        let freshness = Freshness::of(best.observed_at, now);
        let hint =
            (inv_loaded && freshness != Freshness::Fresh && !instances.iter().any(|c| c.running))
                .then(|| {
                    instances
                        .first()
                        .map(|c| format!("Start {} to refresh", c.label))
                })
                .flatten();
        accounts.push(AccountDto {
            key,
            provider: identity.provider,
            title: identity.title,
            subtitle: identity.subtitle,
            freshness,
            observed_at: best.observed_at,
            live: best.live,
            instances,
            left_percent: left_of(&windows),
            windows,
            extras: best.extras.clone(),
            note: if expired_cache {
                Some("Cached quota expired. Open Grok Bot Usage & Billing, then refresh.".into())
            } else {
                best.note.clone()
            },
            hint,
            syncing: false,
        });
    }
    accounts.sort_by(|a, b| (a.provider, &a.title).cmp(&(b.provider, &b.title)));

    let providers = Provider::ALL
        .into_iter()
        .filter_map(|p| {
            let accs: Vec<&AccountDto> = accounts.iter().filter(|a| a.provider == p).collect();
            if accs.is_empty() {
                return None;
            }
            let best = accs
                .iter()
                .filter(|a| a.left_percent.is_some())
                .max_by(|a, b| {
                    a.left_percent
                        .partial_cmp(&b.left_percent)
                        .unwrap_or(std::cmp::Ordering::Equal)
                });
            Some(ProviderDto {
                provider: p,
                accounts: accs.len(),
                best_account: best.map(|a| a.title.clone()),
                best_left: best.and_then(|a| a.left_percent),
            })
        })
        .collect();

    let lowest = accounts
        .iter()
        .flat_map(|a| {
            let primary = a.windows.iter().any(|w| w.kind.is_primary());
            a.windows
                .iter()
                .filter(move |w| !primary || w.kind.is_primary())
                .map(move |w| (a, w))
        })
        .min_by(|x, y| {
            x.1.left_percent
                .partial_cmp(&y.1.left_percent)
                .unwrap_or(std::cmp::Ordering::Equal)
        })
        .map(|(a, w)| LowestDto {
            percent_left: w.left_percent,
            account: short_title(&a.title),
            provider: a.provider,
            window: w.label.clone(),
        });

    let found = inv
        .instances
        .iter()
        .map(|i| FoundDto {
            provider: i.provider,
            label: i.label.clone(),
            kind: i.kind,
            path: i.home.display().to_string(),
            running: i.running,
            problem: i.problem.clone(),
        })
        .collect();

    StateDto {
        generated_at: now,
        lowest,
        providers,
        accounts,
        found,
        settings: settings.clone(),
        ..StateDto::empty()
    }
}

fn offline_label(id: &str) -> String {
    if let Some(rest) = id.split("-wsl:").nth(1) {
        let distro = rest.split(':').next().unwrap_or("WSL");
        return format!("WSL {distro}");
    }
    let (kind, path) = id.split_once(':').unwrap_or(("", id));
    let name = std::path::Path::new(path)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| id.to_string());
    let suffix = |base: &str| {
        name.strip_prefix(base)
            .map(|r| r.trim_start_matches(['-', '_', '.', ' ']).to_string())
    };
    let (label, s) = match kind {
        "claude-cli" => ("CLI", suffix(".claude")),
        "codex-cli" => ("CLI", suffix(".codex")),
        "claude-desktop" => (
            "Desktop",
            crate::platform::profile_name(std::path::Path::new(path)).or_else(|| suffix("Claude")),
        ),
        "agy-cli" | "" if id == "agy-cli" => return "CLI".into(),
        _ => return name,
    };
    match s.filter(|x| !x.is_empty()) {
        Some(x) => format!("{label} · {x}"),
        None => label.into(),
    }
}

/// `ops@work.com` → `ops`, workspace names stay as they are.
pub fn short_title(t: &str) -> String {
    t.split('@').next().unwrap_or(t).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::Identity;

    #[test]
    fn expired_bot_cache_does_not_claim_a_reset_or_affect_lowest() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        store
            .put_reading(&Reading {
                identity: Identity {
                    key: "grok:shared".into(),
                    provider: Provider::Grok,
                    title: "Grok".into(),
                    subtitle: None,
                    rank: 2,
                },
                instance_id: "bot-desktop".into(),
                live: false,
                observed_at: now - Duration::days(1),
                windows: vec![LimitWindow::new("Weekly", WindowKind::Weekly, 70.0)
                    .resets(Some(now - Duration::seconds(1)))],
                extras: vec![],
                note: None,
            })
            .unwrap();
        let state = build(&store, &Inventory::default(), &Settings::default(), now);
        assert_eq!(state.accounts.len(), 1);
        assert!(state.accounts[0].windows.is_empty());
        assert!(state.accounts[0].left_percent.is_none());
        assert!(state.accounts[0]
            .note
            .as_deref()
            .unwrap()
            .contains("expired"));
        assert!(state.lowest.is_none());
    }

    #[test]
    fn shared_grok_pool_is_one_card_with_the_bots_numbers() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let grok = |title: &str, rank: u8| Identity {
            key: "grok:shared".into(),
            provider: Provider::Grok,
            title: title.into(),
            subtitle: Some("Premium".into()),
            rank,
        };
        let reading = |identity, inst: &str, live, at, windows| Reading {
            identity,
            instance_id: inst.into(),
            live,
            observed_at: at,
            windows,
            extras: vec![],
            note: None,
        };
        store
            .put_reading(&reading(
                grok("Grok", 1),
                "grokbot-desktop:x",
                false,
                now - Duration::minutes(30),
                vec![LimitWindow::new("Weekly", WindowKind::Weekly, 34.0)
                    .resets(Some(now + Duration::days(6)))],
            ))
            .unwrap();
        // A newer live reading that only names the account must not hide the quota.
        store
            .put_reading(&reading(
                grok("a@example.test", 2),
                "cursor-cli:x",
                true,
                now,
                vec![],
            ))
            .unwrap();
        let state = build(&store, &Inventory::default(), &Settings::default(), now);
        assert_eq!(state.accounts.len(), 1);
        let card = &state.accounts[0];
        assert_eq!(card.title, "a@example.test");
        assert_eq!(card.left_percent, Some(66.0));
        assert_eq!(card.instances.len(), 2);
    }

    #[test]
    fn settings_migrate_old_intervals_and_preserve_hourly_choices() {
        let old = r#"{"notifications":true,"idr_per_usd":null,"cost_mode":"usd"}"#;
        let s: Settings = serde_json::from_str(old).unwrap();
        assert_eq!(s.refresh_interval_secs, 3600);
        assert!(s.auto_refresh);
        for secs in [0, 30, 60, 300, 1800, 3600, 7200, 10800, u64::MAX] {
            let old = serde_json::json!({"notifications":true,"idr_per_usd":null,"cost_mode":"usd",
                "refresh_background_secs":secs,"refresh_open_secs":30});
            let s: Settings = serde_json::from_value(old).unwrap();
            assert_eq!(s.refresh_interval_secs, normalize_refresh_secs(secs));
            let round_trip: Settings =
                serde_json::from_str(&serde_json::to_string(&s).unwrap()).unwrap();
            assert_eq!(round_trip.refresh_interval_secs, s.refresh_interval_secs);
        }
        let disabled = serde_json::json!({"notifications":false,"idr_per_usd":null,"cost_mode":"tokens",
            "refresh_background_secs":300,"refresh_open_secs":30,"auto_refresh":false});
        let s: Settings = serde_json::from_value(disabled).unwrap();
        assert!(!s.auto_refresh);
        assert!(!s.notifications);
        assert_eq!(s.cost_mode, CostMode::Tokens);
        assert_eq!(s.refresh_interval_secs, 3600);
        assert_eq!(interval_label(3600), "1 hour");
        assert_eq!(interval_label(7200), "2 hours");
        assert_eq!(interval_label(10800), "3 hours");
        assert_eq!(interval_label(30), "30s");
        assert_eq!(interval_label(900), "15 min");
    }

    #[test]
    fn offline_labels() {
        assert_eq!(offline_label("claude-cli:/h/.claude-work"), "CLI · work");
        assert_eq!(
            offline_label("claude-desktop:/x/Claude-Blue"),
            "Desktop · Blue"
        );
        assert_eq!(offline_label("codex-cli:/h/.codex"), "CLI");
        assert_eq!(offline_label("agy-cli"), "CLI");
        assert_eq!(
            offline_label("codex-wsl:Ubuntu:/home/u/.codex"),
            "WSL Ubuntu"
        );
    }

    fn w(kind: WindowKind, used: f64, resets: Option<DateTime<Utc>>) -> LimitWindow {
        LimitWindow::new(
            if kind == WindowKind::FiveHour {
                "5-hour"
            } else {
                "Weekly"
            },
            kind,
            used,
        )
        .resets(resets)
        .mins(Some(if kind == WindowKind::FiveHour {
            300
        } else {
            10080
        }))
    }

    #[test]
    fn pace_from_points_and_fallback() {
        let now = Utc::now();
        let win = w(WindowKind::FiveHour, 40.0, Some(now + Duration::hours(3)));
        let pts = vec![
            (now - Duration::hours(2), 50.0), // before a drop: ignored
            (now - Duration::hours(1), 10.0),
            (now, 40.0),
        ];
        let p = pace(&win, &pts, now).unwrap();
        assert!((p.per_hour - 30.0).abs() < 0.1);
        assert!(!p.lasts_until_reset);
        assert!(p.runs_out_at.is_some());
        // No usable points: average since the window opened (4h ago, 40%) = 10%/h, lasts.
        let win = w(WindowKind::FiveHour, 40.0, Some(now + Duration::hours(1)));
        let p = pace(&win, &[], now).unwrap();
        assert!((p.per_hour - 10.0).abs() < 0.1);
        assert!(p.lasts_until_reset);
        assert!(pace(&w(WindowKind::FiveHour, 100.0, None), &[], now).is_none());
    }

    #[test]
    fn freshness() {
        let now = Utc::now();
        assert_eq!(
            Freshness::of(now - Duration::minutes(10), now),
            Freshness::Fresh
        );
        assert_eq!(
            Freshness::of(now - Duration::hours(2), now),
            Freshness::Aging
        );
        assert_eq!(
            Freshness::of(now - Duration::hours(7), now),
            Freshness::Stale
        );
    }

    #[test]
    fn build_merges_and_flags_reset() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let id = Identity {
            key: "claude:o1".into(),
            provider: Provider::Claude,
            title: "a@b.c".into(),
            subtitle: Some("Pro".into()),
            rank: 3,
        };
        let live = Reading {
            identity: id.clone(),
            instance_id: "claude-cli:/h/.claude".into(),
            live: true,
            observed_at: now - Duration::minutes(5),
            windows: vec![
                w(WindowKind::FiveHour, 90.0, Some(now - Duration::minutes(1))),
                w(WindowKind::Weekly, 70.0, Some(now + Duration::days(2))),
            ],
            extras: vec![],
            note: None,
        };
        let passive = Reading {
            identity: Identity {
                title: "Claude org".into(),
                rank: 1,
                ..id
            },
            instance_id: "claude-desktop:/x/Claude".into(),
            live: false,
            observed_at: now - Duration::minutes(10),
            windows: vec![w(WindowKind::FiveHour, 10.0, None)],
            extras: vec![],
            note: None,
        };
        store.put_reading(&live).unwrap();
        store.put_reading(&passive).unwrap();
        let s = build(&store, &Inventory::default(), &Settings::default(), now);
        assert_eq!(s.accounts.len(), 1);
        let a = &s.accounts[0];
        assert_eq!(a.title, "a@b.c");
        assert!(a.live);
        assert_eq!(a.instances.len(), 2);
        assert!(a.windows[0].reset_since_check);
        assert_eq!(a.windows[0].left_percent, 100.0);
        assert_eq!(a.left_percent, Some(30.0));
        // Weekly resets in 2 days: 5 of 7 days have passed.
        let e = a.windows[1].elapsed_percent.unwrap();
        assert!((e - 500.0 / 7.0).abs() < 0.1, "{e}");
        assert_eq!(a.windows[0].elapsed_percent, None);
        let l = s.lowest.unwrap();
        assert_eq!(
            (l.percent_left, l.window.as_str(), l.account.as_str()),
            (30.0, "Weekly", "a")
        );
        assert_eq!(s.providers[0].best_left, Some(30.0));
        // nothing running in an empty inventory → hint only when not fresh
        assert!(a.hint.is_none());
    }
}
