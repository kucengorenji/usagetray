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
    /// Loaded from profiles.json; display aliases never rewrite stored observations.
    #[serde(skip)]
    pub account_profiles: Vec<crate::profiles::AccountProfile>,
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
}

fn default_refresh_secs() -> u64 {
    DEFAULT_REFRESH_SECS
}

fn deserialize_refresh_secs<'de, D: serde::Deserializer<'de>>(d: D) -> Result<u64, D::Error> {
    u64::deserialize(d).map(normalize_refresh_secs)
}

/// Choices offered in Settings, in seconds.
pub const REFRESH_CHOICES: [u64; 8] = [300, 600, 900, 1800, 2700, 3600, 7200, 10800];

pub const DEFAULT_REFRESH_SECS: u64 = 3600;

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

/// `5m`, `45m`, `1h`: fits eight choices in one segmented control.
pub fn interval_short_label(secs: u64) -> String {
    if secs >= 3600 && secs.is_multiple_of(3600) {
        format!("{}h", secs / 3600)
    } else if secs < 60 {
        format!("{secs}s")
    } else {
        format!("{}m", secs / 60)
    }
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            account_profiles: Vec::new(),
            notifications: true,
            idr_per_usd: None,
            cost_mode: CostMode::Usd,
            refresh_interval_secs: default_refresh_secs(),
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
    /// None of this account's sources is on this machine any more (a removed profile, a
    /// stopped WSL distro). A source whose app is merely closed still counts.
    #[serde(default)]
    pub no_source: bool,
    /// A probe for one of this account's instances is running right now.
    pub syncing: bool,
    /// Lowest percent left over the 5-hour and weekly windows (or all windows).
    pub left_percent: Option<f64>,
    /// Global rule symlink checks for this account's CLI/WSL profiles.
    #[serde(default)]
    pub rules: Vec<crate::rules::RuleCheck>,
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
    /// The instance id, for `Core::start_instance`.
    #[serde(default)]
    pub id: String,
    pub provider: Provider,
    pub label: String,
    pub kind: InstanceKind,
    pub path: String,
    pub running: bool,
    /// Stopped, launchable, and no other source of its account is running.
    #[serde(default)]
    pub can_start: bool,
    /// Every account read from it is hidden in the account list.
    #[serde(default)]
    pub hidden: bool,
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
    #[serde(default)]
    pub global_rules: crate::rules::GlobalRulesDto,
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
            global_rules: crate::rules::GlobalRulesDto::default(),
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
    let newest = |live: bool| {
        readings
            .iter()
            .enumerate()
            .filter(|(_, r)| r.live == live)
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
    // Instance id → the account its newest reading is from, and whether that one is shown.
    // A profile signed in to another account since keeps its old reading, but belongs to
    // the account it is signed in to now.
    let mut newest: BTreeMap<&str, (DateTime<Utc>, String, bool)> = BTreeMap::new();
    for r in latest
        .iter()
        .filter(|r| r.identity.provider != Provider::Cursor)
    {
        let profile = settings
            .account_profiles
            .iter()
            .find(|p| p.matches(r.identity.provider, &r.identity.key));
        let hidden = profile.is_some_and(|p| p.hidden);
        let key = profile
            .map(|p| p.key())
            .unwrap_or_else(|| r.identity.key.clone());
        let seen =
            newest
                .entry(r.instance_id.as_str())
                .or_insert((r.observed_at, key.clone(), !hidden));
        if r.observed_at > seen.0 {
            *seen = (r.observed_at, key.clone(), !hidden);
        }
        if hidden {
            continue;
        }
        groups.entry(key).or_default().push(r);
    }
    let current =
        |instance_id: &str, key: &str| newest.get(instance_id).is_some_and(|(_, k, _)| k == key);
    let mut accounts = Vec::new();
    for (key, rs) in groups {
        let profile = settings.account_profiles.iter().find(|p| p.key() == key);
        // A client without a percentage must not hide another client's cached quota.
        let measured: Vec<_> = rs
            .iter()
            .copied()
            .filter(|r| {
                r.windows
                    .iter()
                    .any(|w| w.resets_at.is_none_or(|t| t > now))
            })
            .collect();
        let candidates = if profile.is_some() && !measured.is_empty() {
            &measured
        } else {
            &rs
        };
        let Some(best) = pick(candidates).map(|i| candidates[i]) else {
            continue;
        };
        let identity = store
            .identity(&best.identity.key)
            .unwrap_or_else(|| best.identity.clone());
        let keys: std::collections::BTreeSet<_> = match profile {
            Some(p) => p.account_keys.iter().collect(),
            None => rs.iter().map(|r| &r.identity.key).collect(),
        };
        let mut snaps: Vec<_> = keys
            .into_iter()
            .flat_map(|k| store.snapshots(k, now - Duration::days(31)))
            .collect();
        snaps.sort_by_key(|(at, _)| *at);
        snaps.dedup_by_key(|(at, _)| *at);
        let mut windows: Vec<WindowDto> = best
            .windows
            .iter()
            .map(|w| window_dto(w, &snaps, now))
            .collect();
        let mut instances: Vec<InstanceChip> = Vec::new();
        let mut present = false;
        for r in &rs {
            if instances.iter().any(|c| c.id == r.instance_id) || !current(&r.instance_id, &key) {
                continue;
            }
            present |= inv.find(&r.instance_id).is_some();
            let chip = match inv.find(&r.instance_id) {
                Some(i) => InstanceChip {
                    id: i.id.clone(),
                    label: i.label.clone(),
                    kind: i.kind,
                    known: true,
                    running: i.running,
                    problem: i.problem.clone(),
                },
                // Seen before but not found now: a stopped WSL distro, a removed profile.
                None => InstanceChip {
                    id: r.instance_id.clone(),
                    label: offline_label(&r.instance_id),
                    kind: if r.instance_id.contains("-wsl:") {
                        InstanceKind::Wsl
                    } else if r.instance_id.starts_with("grok-desktop:") {
                        InstanceKind::Desktop
                    } else {
                        InstanceKind::Cli
                    },
                    known: inv_loaded,
                    running: false,
                    problem: None,
                },
            };
            instances.push(chip);
        }
        instances.sort_by_key(|c| (c.kind as u8, c.label.clone()));
        // Stable: 5-hour stays above weekly, and a provider's own order is kept.
        windows.sort_by_key(|a| a.kind.order());
        let freshness = Freshness::of(best.observed_at, now);
        let instance_ids: Vec<String> = instances.iter().map(|c| c.id.clone()).collect();
        let rules = crate::rules::rules_for_account(&instance_ids, &inv.rules);
        accounts.push(AccountDto {
            key,
            provider: identity.provider,
            title: profile.map(|p| p.title.clone()).unwrap_or(identity.title),
            subtitle: match profile {
                Some(p) => {
                    let parts: Vec<_> = p
                        .subtitle
                        .iter()
                        .chain(identity.subtitle.iter())
                        .cloned()
                        .collect();
                    (!parts.is_empty()).then(|| parts.join(" · "))
                }
                None => identity.subtitle,
            },
            freshness,
            observed_at: best.observed_at,
            live: best.live,
            instances,
            left_percent: left_of(&windows),
            windows,
            extras: best.extras.clone(),
            note: best.note.clone(),
            no_source: inv_loaded && !present,
            syncing: false,
            rules,
        });
    }
    // Keep the list in place while percentages update; explicit profiles follow file order.
    accounts.sort_by(|a, b| {
        let position = |a: &AccountDto| {
            settings
                .account_profiles
                .iter()
                .position(|p| p.key() == a.key)
                .unwrap_or(usize::MAX)
        };
        a.provider
            .cmp(&b.provider)
            .then(position(a).cmp(&position(b)))
            .then(a.title.cmp(&b.title))
            .then(a.key.cmp(&b.key))
    });

    let names = account_names(&accounts);
    let providers: Vec<ProviderDto> = Provider::ALL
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
                best_account: best.map(|a| names.short(a)),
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
            account: names.short(a),
            provider: a.provider,
            window: w.label.clone(),
        });

    // Starting an instance only helps when its account has no other running source.
    let others_running = |id: &str| {
        accounts.iter().any(|a| {
            a.instances.iter().any(|c| c.id == id)
                && a.instances.iter().any(|c| c.id != id && c.running)
        })
    };
    let mut found: Vec<FoundDto> = inv
        .instances
        .iter()
        .filter(|i| i.provider != Provider::Cursor)
        .map(|i| FoundDto {
            id: i.id.clone(),
            provider: i.provider,
            label: i.label.clone(),
            kind: i.kind,
            path: i.home.display().to_string(),
            running: i.running,
            can_start: !i.running && i.launcher.is_some() && !others_running(&i.id),
            hidden: newest
                .get(i.id.as_str())
                .is_some_and(|(_, _, shown)| !shown),
            problem: i.problem.clone(),
        })
        .collect();
    // A WSL distro that is not running is missing from the inventory, but can still be started.
    if inv_loaded {
        for a in &accounts {
            for c in &a.instances {
                if c.kind != InstanceKind::Wsl
                    || inv.find(&c.id).is_some()
                    || found.iter().any(|f| f.id == c.id)
                {
                    continue;
                }
                found.push(FoundDto {
                    id: c.id.clone(),
                    provider: a.provider,
                    label: c.label.clone(),
                    kind: c.kind,
                    path: String::new(),
                    running: false,
                    // Only Windows can boot a distro (`Core::start_instance`).
                    can_start: cfg!(windows) && !others_running(&c.id),
                    hidden: false,
                    problem: Some("Distro is not running".into()),
                });
            }
        }
    }

    StateDto {
        generated_at: now,
        lowest,
        providers,
        accounts,
        found,
        global_rules: inv.rules.clone(),
        settings: settings.clone(),
        ..StateDto::empty()
    }
}

/// Disambiguated display titles for accounts of the same provider that share an email or name
/// (e.g. two Codex workspaces signed in with one address across `~/.codex` and `~/.codex-work`).
#[derive(Clone, Debug, Default)]
pub struct AccountNames {
    profiles: std::collections::HashMap<String, String>,
}

impl AccountNames {
    pub fn profile(&self, a: &AccountDto) -> Option<&str> {
        self.profiles.get(&a.key).map(String::as_str)
    }

    pub fn title(&self, a: &AccountDto) -> String {
        self.profile(a)
            .map(str::to_string)
            .unwrap_or_else(|| a.title.clone())
    }

    pub fn short(&self, a: &AccountDto) -> String {
        self.profile(a)
            .map(str::to_string)
            .unwrap_or_else(|| short_title(&a.title))
    }

    pub fn subtitle(&self, a: &AccountDto) -> Option<String> {
        let mut parts: Vec<String> = self
            .profile(a)
            .map(|_| a.title.clone())
            .into_iter()
            .collect();
        let who = short_title(&a.title);
        if let Some(sub) = &a.subtitle {
            for part in sub.split(" · ") {
                let repeats = part.contains(&a.title) || part.starts_with(&format!("{who}'"));
                if !repeats && !part.starts_with("workspace ") {
                    parts.push(part.to_string());
                }
            }
        }
        (!parts.is_empty()).then(|| parts.join(" · "))
    }
}

pub fn account_names(accounts: &[AccountDto]) -> AccountNames {
    let mut by_title: BTreeMap<String, Vec<&AccountDto>> = BTreeMap::new();
    for a in accounts {
        let k = format!("{}|{}", a.provider.id(), a.title.to_lowercase());
        by_title.entry(k).or_default().push(a);
    }
    let mut profiles = std::collections::HashMap::new();
    for group in by_title.values().filter(|g| g.len() > 1) {
        let candidates: Vec<Vec<String>> = group
            .iter()
            .map(|a| {
                let mut ordered: Vec<&InstanceChip> = a.instances.iter().collect();
                ordered.sort_by_key(|c| if c.kind == InstanceKind::Cli { 0 } else { 1 });
                ordered
                    .into_iter()
                    .filter_map(|c| instance_profile_name(c, a.provider))
                    .collect()
            })
            .collect();
        for (idx, a) in group.iter().enumerate() {
            let others: std::collections::HashSet<String> = candidates
                .iter()
                .enumerate()
                .filter(|(i, _)| *i != idx)
                .flat_map(|(_, cs)| cs.iter().map(|s| s.to_lowercase()))
                .collect();
            let chosen = candidates[idx]
                .iter()
                .find(|c| !others.contains(&c.to_lowercase()))
                .cloned()
                .or_else(|| {
                    a.subtitle.as_ref().and_then(|s| {
                        s.split(" · ")
                            .find(|p| p.starts_with("workspace "))
                            .map(str::to_string)
                    })
                });
            if let Some(p) = chosen {
                profiles.insert(a.key.clone(), p);
            }
        }
    }
    AccountNames { profiles }
}

fn instance_profile_name(inst: &InstanceChip, provider: Provider) -> Option<String> {
    if let Some((_, suffix)) = inst.label.split_once(" · ") {
        let trimmed = suffix.trim();
        if !trimmed.is_empty() {
            return Some(trimmed.to_string());
        }
    }
    let sep = inst.id.rfind(['/', '\\'])?;
    let folder = inst.id[sep + 1..].trim_matches(['.', ' ']);
    if folder.is_empty() {
        return None;
    }
    let prefixes = [
        provider.id(),
        if provider == Provider::Antigravity {
            "agy"
        } else {
            provider.id()
        },
    ];
    for pfx in prefixes {
        if folder.len() > pfx.len() && folder[..pfx.len()].eq_ignore_ascii_case(pfx) {
            let rest = &folder[pfx.len()..];
            if rest.starts_with(['-', '_', '.', ' ']) {
                let s = rest.trim_matches(['-', '_', '.', ' ']);
                if !s.is_empty() {
                    return Some(s.to_string());
                }
            }
        }
    }
    Some(folder.to_string())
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
        "grok-cli" => ("CLI", suffix(".grok")),
        "grok-desktop" => ("Desktop", suffix("Grok Bot")),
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
    fn settings_migrate_old_intervals_and_preserve_offered_choices() {
        let old = r#"{"notifications":true,"idr_per_usd":null,"cost_mode":"usd"}"#;
        let s: Settings = serde_json::from_str(old).unwrap();
        assert_eq!(s.refresh_interval_secs, 3600);
        for secs in [
            0,
            30,
            60,
            120,
            300,
            600,
            900,
            1800,
            2700,
            3600,
            7200,
            10800,
            u64::MAX,
        ] {
            let old = serde_json::json!({"notifications":true,"idr_per_usd":null,"cost_mode":"usd",
                "refresh_background_secs":secs,"refresh_open_secs":30});
            let s: Settings = serde_json::from_value(old).unwrap();
            assert_eq!(s.refresh_interval_secs, normalize_refresh_secs(secs));
            let round_trip: Settings =
                serde_json::from_str(&serde_json::to_string(&s).unwrap()).unwrap();
            assert_eq!(round_trip.refresh_interval_secs, s.refresh_interval_secs);
        }
        assert_eq!(interval_label(3600), "1 hour");
        assert_eq!(interval_label(7200), "2 hours");
        assert_eq!(interval_label(10800), "3 hours");
        assert_eq!(interval_label(30), "30s");
        assert_eq!(interval_label(900), "15 min");
        assert_eq!(interval_label(2700), "45 min");
        let short: Vec<String> = REFRESH_CHOICES
            .iter()
            .map(|c| interval_short_label(*c))
            .collect();
        assert_eq!(short, ["5m", "10m", "15m", "30m", "45m", "1h", "2h", "3h"]);
        // Minute choices are kept, everything else falls back to the default.
        assert_eq!(normalize_refresh_secs(300), 300);
        assert_eq!(normalize_refresh_secs(2700), 2700);
        assert_eq!(normalize_refresh_secs(120), DEFAULT_REFRESH_SECS);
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
        // An empty inventory still counts as loaded, so no instance is present.
        assert!(a.no_source);
    }

    fn reading(
        key: &str,
        provider: Provider,
        title: &str,
        sub: Option<&str>,
        used: f64,
    ) -> Reading {
        Reading {
            identity: Identity {
                key: key.into(),
                provider,
                title: title.into(),
                subtitle: sub.map(str::to_string),
                rank: 1,
            },
            instance_id: format!("{key}:inst"),
            live: false,
            observed_at: Utc::now(),
            windows: vec![w(WindowKind::Weekly, used, None)],
            extras: vec![],
            note: None,
        }
    }

    #[test]
    fn list_order_stays_stable_and_plan_names_do_not_define_accounts() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        for r in [
            reading(
                "claude:a",
                Provider::Claude,
                "ada@x.test",
                Some("Pro plan"),
                10.0,
            ),
            reading(
                "codex:a",
                Provider::Codex,
                "ada@x.test",
                Some("Team · workspace abc"),
                90.0,
            ),
            reading(
                "grok:bot:1",
                Provider::Grok,
                "Grok Bot",
                Some("Premium"),
                52.0,
            ),
            reading(
                "grok:bot:2",
                Provider::Grok,
                "Grok Bot",
                Some("Grok Bot Plan"),
                1.0,
            ),
            reading(
                "grok:default",
                Provider::Grok,
                "Grok",
                Some("SuperGrok plan"),
                41.0,
            ),
            reading("cursor:default", Provider::Cursor, "Cursor", None, 0.0),
        ] {
            // A persisted Cursor row from an older build must never reappear.
            let r = if r.identity.provider == Provider::Cursor {
                Reading {
                    windows: vec![],
                    note: Some("no local quota".into()),
                    ..r
                }
            } else {
                r
            };
            store.put_reading(&r).unwrap();
        }
        let s = build(&store, &Inventory::default(), &Settings::default(), now);
        let names: Vec<_> = s.providers.iter().map(|p| p.provider).collect();
        assert_eq!(
            names,
            vec![Provider::Claude, Provider::Codex, Provider::Grok]
        );
        let grok: Vec<_> = s
            .accounts
            .iter()
            .filter(|a| a.provider == Provider::Grok)
            .map(|a| a.title.as_str())
            .collect();
        assert_eq!(grok, vec!["Grok", "Grok Bot", "Grok Bot"]);
        assert_eq!(s.accounts[0].provider, Provider::Claude);
        assert_eq!(s.lowest.unwrap().provider, Provider::Codex);
        assert!(s.accounts.iter().all(|a| a.provider != Provider::Cursor));
        assert_eq!(Provider::from_id("cursor"), Some(Provider::Cursor));
    }

    #[test]
    fn explicit_profiles_merge_clients_keep_history_and_leave_other_pools_separate() {
        use crate::profiles::AccountProfile;
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let mut cli = reading(
            "grok:cli:personal",
            Provider::Grok,
            "Grok",
            Some("Premium"),
            53.0,
        );
        cli.instance_id = "grok-cli:/h/.grok".into();
        cli.observed_at = now - Duration::minutes(1);
        cli.windows.insert(0, w(WindowKind::FiveHour, 10.0, None));
        cli.windows.reverse();
        let mut desktop = reading(
            "grok:bot:personal",
            Provider::Grok,
            "Grok Bot",
            Some("Premium"),
            52.5,
        );
        desktop.instance_id = "grok-desktop:/h/Grok Bot 2".into();
        desktop.observed_at = now - Duration::minutes(30);
        let work = reading(
            "grok:bot:work",
            Provider::Grok,
            "Grok Bot",
            Some("Team"),
            1.0,
        );
        let team = reading(
            "grok:bot:personal:team:other",
            Provider::Grok,
            "Other team",
            None,
            80.0,
        );
        for r in [&cli, &desktop, &work, &team] {
            store.put_reading(r).unwrap();
        }
        let settings = Settings {
            account_profiles: vec![
                AccountProfile {
                    name: "personal".into(),
                    provider: Provider::Grok,
                    title: "Personal".into(),
                    subtitle: Some("personal@example.com".into()),
                    account_keys: vec![cli.identity.key.clone(), desktop.identity.key.clone()],
                    hidden: false,
                },
                AccountProfile {
                    name: "work".into(),
                    provider: Provider::Grok,
                    title: "Work".into(),
                    subtitle: Some("work@example.com".into()),
                    account_keys: vec![work.identity.key.clone()],
                    hidden: false,
                },
            ],
            ..Settings::default()
        };
        let s = build(&store, &Inventory::default(), &settings, now);
        assert_eq!(s.providers[0].accounts, 3);
        let a = &s.accounts[0];
        assert_eq!(a.title, "Personal");
        assert_eq!(
            a.subtitle.as_deref(),
            Some("personal@example.com · Premium")
        );
        assert_eq!(a.instances.len(), 2);
        assert_eq!(a.instances[1].kind, InstanceKind::Desktop);
        assert_eq!(a.instances[1].label, "Desktop · 2");
        assert_eq!(a.windows[0].kind, WindowKind::FiveHour);
        assert_eq!(a.windows[1].used_percent, 53.0);
        assert_eq!(a.windows[1].history, vec![52.5, 53.0]);
        assert_eq!(s.accounts[1].title, "Work");
        assert_eq!(s.accounts[2].title, "Other team");
        assert_eq!(store.latest().unwrap().len(), 4);

        // A hidden profile drops out of the list; its readings stay stored.
        let mut hiding = settings.clone();
        hiding.account_profiles[1].hidden = true;
        let hidden = build(&store, &Inventory::default(), &hiding, now);
        assert!(hidden.accounts.iter().all(|a| a.title != "Work"));
        assert_eq!(hidden.accounts.len(), s.accounts.len() - 1);

        // Changed usage does not move cards, and aliases never sum their percentages.
        cli.windows[0].used_percent = 2.0;
        cli.observed_at = now;
        store.put_reading(&cli).unwrap();
        let changed = build(&store, &Inventory::default(), &settings, now);
        assert_eq!(
            changed.accounts.iter().map(|a| &a.key).collect::<Vec<_>>(),
            s.accounts.iter().map(|a| &a.key).collect::<Vec<_>>()
        );
        assert_eq!(changed.accounts[0].windows[1].used_percent, 2.0);

        cli.windows.clear();
        cli.observed_at = now + Duration::seconds(1);
        store.put_reading(&cli).unwrap();
        let fallback = build(&store, &Inventory::default(), &settings, now);
        assert_eq!(fallback.accounts[0].windows[0].used_percent, 52.5);
        assert_eq!(
            fallback.accounts[0].observed_at.timestamp_millis(),
            desktop.observed_at.timestamp_millis()
        );
    }

    #[test]
    fn shared_email_across_workspaces_disambiguates_by_profile() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let mut a1 = reading(
            "codex:acc-born",
            Provider::Codex,
            "me@company.com",
            Some("Team · workspace acc-born"),
            20.0,
        );
        a1.instance_id = "codex-cli:/Users/me/.codex".into();
        let mut a2 = reading(
            "codex:acc-work",
            Provider::Codex,
            "me@company.com",
            Some("Team · workspace acc-fris"),
            85.0,
        );
        a2.instance_id = "codex-cli:/Users/me/.codex-work".into();
        store.put_reading(&a1).unwrap();
        store.put_reading(&a2).unwrap();

        let s = build(&store, &Inventory::default(), &Settings::default(), now);
        let names = account_names(&s.accounts);
        assert_eq!(names.short(&s.accounts[0]), "codex");
        assert_eq!(names.short(&s.accounts[1]), "work");
        assert_eq!(names.title(&s.accounts[1]), "work");
        assert_eq!(
            names.subtitle(&s.accounts[1]).as_deref(),
            Some("me@company.com · Team")
        );
        assert_eq!(s.lowest.unwrap().account, "work");
    }

    fn instance(
        id: &str,
        kind: InstanceKind,
        running: bool,
        launchable: bool,
    ) -> crate::model::Instance {
        crate::model::Instance {
            id: id.into(),
            provider: Provider::Claude,
            kind,
            label: id.into(),
            home: std::path::PathBuf::from("/h"),
            bin: None,
            launcher: launchable.then(|| crate::model::Launcher::MacApp {
                app: "Claude".into(),
            }),
            running,
            problem: None,
            wsl: None,
        }
    }

    fn read_from(key: &str, instance_id: &str) -> Reading {
        Reading {
            instance_id: instance_id.into(),
            ..reading(key, Provider::Claude, "ada@x.test", None, 10.0)
        }
    }

    #[test]
    fn a_closed_desktop_still_counts_as_a_source() {
        let store = Store::memory().unwrap();
        store
            .put_reading(&read_from("claude:a", "claude-desktop:/d"))
            .unwrap();
        let inv = Inventory {
            instances: vec![instance(
                "claude-desktop:/d",
                InstanceKind::Desktop,
                false,
                true,
            )],
            ..Inventory::default()
        };
        let s = build(&store, &inv, &Settings::default(), Utc::now());
        assert!(!s.accounts[0].no_source);
        assert!(s.found[0].can_start);
        assert!(!s.found[0].hidden);
    }

    #[test]
    fn start_is_offered_only_when_no_other_source_of_the_account_runs() {
        let store = Store::memory().unwrap();
        store
            .put_reading(&read_from("claude:a", "claude-desktop:/d"))
            .unwrap();
        store
            .put_reading(&read_from("claude:a", "claude-cli:/h/.claude"))
            .unwrap();
        let inv = Inventory {
            instances: vec![
                instance("claude-desktop:/d", InstanceKind::Desktop, false, true),
                instance("claude-cli:/h/.claude", InstanceKind::Cli, true, false),
            ],
            ..Inventory::default()
        };
        let s = build(&store, &inv, &Settings::default(), Utc::now());
        let desktop = s
            .found
            .iter()
            .find(|f| f.id == "claude-desktop:/d")
            .unwrap();
        assert!(!desktop.can_start);
    }

    #[test]
    fn a_stopped_wsl_distro_is_listed_as_a_startable_source() {
        let store = Store::memory().unwrap();
        let id = "claude-wsl:Ubuntu:/home/u/.claude";
        store.put_reading(&read_from("claude:a", id)).unwrap();
        let s = build(
            &store,
            &Inventory::default(),
            &Settings::default(),
            Utc::now(),
        );
        assert!(s.accounts[0].no_source);
        let f = s.found.iter().find(|f| f.id == id).unwrap();
        assert!(!f.running);
        assert_eq!(f.can_start, cfg!(windows));
        assert_eq!(f.label, "WSL Ubuntu");
    }

    #[test]
    fn a_profile_signed_in_to_another_account_since_belongs_to_the_new_one() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let cli = "claude-cli:/h/.claude";
        store
            .put_reading(&Reading {
                observed_at: now - Duration::days(9),
                ..read_from("claude:old", cli)
            })
            .unwrap();
        store
            .put_reading(&read_from("claude:old", "claude-cli:/h/.claude-work"))
            .unwrap();
        store
            .put_reading(&Reading {
                observed_at: now,
                ..read_from("claude:new", cli)
            })
            .unwrap();
        let inv = Inventory {
            instances: vec![
                instance(cli, InstanceKind::Cli, true, false),
                instance("claude-cli:/h/.claude-work", InstanceKind::Cli, true, false),
            ],
            ..Inventory::default()
        };
        let s = build(&store, &inv, &Settings::default(), now);
        let ids = |key: &str| -> Vec<String> {
            s.accounts
                .iter()
                .find(|a| a.key == key)
                .unwrap()
                .instances
                .iter()
                .map(|c| c.id.clone())
                .collect()
        };
        assert_eq!(ids("claude:old"), ["claude-cli:/h/.claude-work"]);
        assert_eq!(ids("claude:new"), [cli]);
    }

    #[test]
    fn an_account_whose_every_profile_moved_on_has_no_source() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let cli = "claude-cli:/h/.claude";
        store
            .put_reading(&Reading {
                observed_at: now - Duration::days(9),
                ..read_from("claude:old", cli)
            })
            .unwrap();
        store
            .put_reading(&Reading {
                observed_at: now,
                ..read_from("claude:new", cli)
            })
            .unwrap();
        let inv = Inventory {
            instances: vec![instance(cli, InstanceKind::Cli, true, false)],
            ..Inventory::default()
        };
        let s = build(&store, &inv, &Settings::default(), now);
        let old = s.accounts.iter().find(|a| a.key == "claude:old").unwrap();
        assert!(old.instances.is_empty());
        assert!(old.no_source);
    }
}
