//! `StateDto`: everything a frontend renders. Built from the store and the inventory.

use std::collections::BTreeMap;

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};

use crate::discovery::Inventory;
use crate::model::{Extra, InstanceKind, LimitWindow, Provider, Reading, WindowKind};
use crate::pricing::CostMode;
use crate::store::Store;

/// Above the 15 minutes between two reads of a Claude login.
pub const FRESH_MINS: i64 = 20;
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
    /// Global rule symlink checks for this account's CLI profiles.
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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_key: Option<String>,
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

/// The account's extras, with reset grants from its newest live reading. Only live probes
/// ask for grants (Claude's reset endpoint, Codex's app-server); a newer passive reading,
/// such as Claude Desktop's plan usage history, never carries them and must not hide the
/// grants the last probe read. Grants past their deadline are dropped.
fn account_extras(best: &Reading, readings: &[&Reading], now: DateTime<Utc>) -> Vec<Extra> {
    if best.live {
        return best.extras.clone();
    }
    // A probe whose grant request failed (rate limited, login rejected) carries none, so
    // take the newest probe that did return grants; expired ones are dropped below.
    let has_grants = |r: &&&Reading| r.extras.iter().any(|e| e.reset.is_some());
    let Some(probe) = readings
        .iter()
        .filter(|r| r.live)
        .filter(has_grants)
        .max_by_key(|r| r.observed_at)
        .or_else(|| {
            readings
                .iter()
                .filter(|r| r.live)
                .max_by_key(|r| r.observed_at)
        })
    else {
        return best.extras.clone();
    };
    let mut extras: Vec<Extra> = best
        .extras
        .iter()
        .filter(|e| e.reset.is_none())
        .cloned()
        .collect();
    extras.extend(
        probe
            .extras
            .iter()
            .filter(|e| {
                e.reset
                    .as_ref()
                    .is_some_and(|g| g.expires_at.is_none_or(|t| t > now))
            })
            .cloned(),
    );
    extras
}

/// The best reading's windows, with reset times a passive reading lacks taken from the
/// newest live probe of the same account. Claude Desktop's plan usage history stores only
/// percentages, so when the CLI is signed out or rate limited the card still shows when
/// the 5-hour and weekly windows reset. Only reset times still in the future carry over.
fn with_known_resets(
    best: &Reading,
    readings: &[&Reading],
    now: DateTime<Utc>,
) -> Vec<LimitWindow> {
    let mut windows = best.windows.clone();
    if best.live {
        return windows;
    }
    for w in windows.iter_mut().filter(|w| w.resets_at.is_none()) {
        let known = readings
            .iter()
            .filter(|r| r.live)
            .filter_map(|r| {
                r.windows
                    .iter()
                    .find(|x| x.kind == w.kind && x.label == w.label)
                    .and_then(|x| x.resets_at.map(|t| (r.observed_at, t, x.window_mins)))
            })
            .filter(|(_, t, _)| *t > now)
            .max_by_key(|(at, _, _)| *at);
        if let Some((_, t, mins)) = known {
            w.resets_at = Some(t);
            w.window_mins = w.window_mins.or(mins);
        }
    }
    windows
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
    // Side quotas with a known length (Antigravity's Argon, partner models) get a pace too.
    let limit = window.kind.is_primary() || window.window_mins.is_some();
    if !limit || window.used_percent >= 100.0 {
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
    let bot_accounts: std::collections::HashSet<_> = latest
        .iter()
        .filter(|r| {
            r.instance_id.starts_with("grok-desktop:") && inv.find(&r.instance_id).is_some()
        })
        .map(|r| r.identity.key.as_str())
        .collect();
    // Newest observation per Antigravity profile slug so an older passive snapshot file
    // does not duplicate an account that already has a newer profile reading.
    let mut agy_profile_newest: BTreeMap<&str, DateTime<Utc>> = BTreeMap::new();
    for r in &latest {
        if let Some(slug) = r.identity.key.strip_prefix("antigravity:profile:") {
            agy_profile_newest
                .entry(slug)
                .and_modify(|t| {
                    if r.observed_at > *t {
                        *t = r.observed_at;
                    }
                })
                .or_insert(r.observed_at);
        }
    }
    let mut groups: BTreeMap<String, Vec<&Reading>> = BTreeMap::new();
    // Instance id → the account its newest reading is from, and whether that one is shown.
    // A profile signed in to another account since keeps its old reading, but belongs to
    // the account it is signed in to now.
    let mut newest: BTreeMap<&str, (DateTime<Utc>, String, bool)> = BTreeMap::new();
    for r in latest
        .iter()
        .filter(|r| r.identity.provider != Provider::Cursor)
    {
        let source = r.instance_id.split_once(':').map(|(kind, _)| kind);
        if matches!(
            source,
            Some("codex-cli" | "codex-wsl" | "grok-cli" | "grok-desktop" | "agy-t3")
        ) && inv.find(&r.instance_id).is_none()
        {
            continue;
        }
        // The CLI may have supplied a reading under a desktop account's key.
        if r.identity.key.starts_with("grok:bot:")
            && !bot_accounts.contains(r.identity.key.as_str())
            && (inv_loaded || matches!(source, Some("grok-cli" | "grok-desktop")))
        {
            continue;
        }
        if let Some(slug) = r.identity.key.strip_prefix("antigravity:snapshot:") {
            if agy_profile_newest
                .get(slug)
                .is_some_and(|&profile_at| profile_at >= r.observed_at)
            {
                continue;
            }
        }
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
    for (key, mut rs) in groups {
        // A Codex or T3 Antigravity profile can switch accounts without changing its source path.
        rs.retain(|r| {
            (!r.instance_id.starts_with("codex-cli:") && !r.instance_id.starts_with("agy-t3:"))
                || current(&r.instance_id, &key)
        });
        if rs.is_empty() {
            continue;
        }
        let profile = settings.account_profiles.iter().find(|p| p.key() == key);
        // A client without a percentage must not hide another client's cached quota.
        let measured: Vec<_> = rs
            .iter()
            .copied()
            .filter(|r| {
                r.windows.iter().any(|w| match w.resets_at {
                    Some(reset) => reset > now,
                    None if r.identity.provider == Provider::Claude => w
                        .window_mins
                        .is_none_or(|mins| r.observed_at + Duration::minutes(mins) > now),
                    None => true,
                })
            })
            .collect();
        // Grok CLI logs stay on disk after the last quota period ends.
        if measured.is_empty() && rs.iter().all(|r| r.instance_id.starts_with("grok-cli:")) {
            continue;
        }
        let prefer_measured = profile.is_some() || rs[0].identity.provider == Provider::Claude;
        let candidates = if prefer_measured && !measured.is_empty() {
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
        let mut windows: Vec<WindowDto> = with_known_resets(best, &rs, now)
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
                // WSL is no longer a source; its saved readings stay as history only.
                None if r.instance_id.contains("-wsl:") => continue,
                // Seen before but not found now: a removed profile.
                None => InstanceChip {
                    id: r.instance_id.clone(),
                    label: offline_label(&r.instance_id),
                    kind: if r.instance_id.starts_with("grok-desktop:") {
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
            extras: account_extras(best, &rs, now),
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
    let found: Vec<FoundDto> = inv
        .instances
        .iter()
        .filter(|i| i.provider != Provider::Cursor)
        .map(|i| FoundDto {
            id: i.id.clone(),
            account_key: newest.get(i.id.as_str()).map(|(_, key, _)| key.clone()),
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
        "agy-ssh" => (
            "SSH",
            crate::discovery::agy_ssh_profile(std::path::Path::new(
                path.rsplit(['/', '\\']).next().unwrap_or(path),
            )),
        ),
        "agy-snapshot" => (
            "Snapshot",
            crate::discovery::agy_snapshot_profile(std::path::Path::new(&name)),
        ),
        "agy-t3" => (
            "T3 Code",
            (!path.is_empty() && path != "antigravity").then(|| path.to_string()),
        ),
        "agy-cli" => ("CLI", suffix(".agy")),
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
            offline_label("agy-snapshot:/shared/agy-agy2.json"),
            "Snapshot · agy2"
        );
        assert_eq!(
            offline_label(r"agy-ssh:C:\Users\Microsoft\.local\bin\agy2.cmd"),
            "SSH · agy2"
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
    fn side_quota_with_a_length_has_pace_and_expected_line() {
        let now = Utc::now();
        // Antigravity's Argon: 70% used, opened a day ago, resets in 6 days.
        let win = LimitWindow::new("Gemini 4 Argon Weekly Limit", WindowKind::Other, 70.0)
            .resets(Some(now + Duration::days(6)))
            .mins(Some(10080));
        let dto = window_dto(&win, &[], now);
        assert!((dto.pace.unwrap().per_hour - 70.0 / 24.0).abs() < 0.1);
        assert!((dto.elapsed_percent.unwrap() - 100.0 / 7.0).abs() < 0.1);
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

    #[test]
    fn a_newer_passive_reading_keeps_the_probes_reset_grants() {
        use crate::model::ResetGrant;
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let id = Identity {
            key: "claude:o1".into(),
            provider: Provider::Claude,
            title: "a@b.c".into(),
            subtitle: Some("Pro".into()),
            rank: 3,
        };
        let grant = |label: &str, expires_at| Extra {
            reset: Some(ResetGrant {
                count: 1,
                starts_at: None,
                expires_at: Some(expires_at),
                no_expiry: false,
                paused: false,
                usable_now: true,
            }),
            ..Extra::new(label, "1")
        };
        let probe = Reading {
            identity: id.clone(),
            instance_id: "claude-cli:/home/me/.claude".into(),
            live: true,
            observed_at: now - Duration::hours(2),
            windows: vec![w(WindowKind::Weekly, 60.0, Some(now + Duration::days(4)))],
            extras: vec![
                grant("Full resets", now + Duration::days(22)),
                grant("Fable resets", now - Duration::hours(1)),
            ],
            note: None,
        };
        let desktop = Reading {
            identity: id,
            instance_id: "claude-desktop:/x/Claude".into(),
            live: false,
            observed_at: now,
            windows: vec![w(WindowKind::Weekly, 61.0, Some(now + Duration::days(4)))],
            extras: vec![Extra::new("Weekly mix", "Claude Code 100%")],
            note: None,
        };
        store.put_reading(&probe).unwrap();
        store.put_reading(&desktop).unwrap();
        let s = build(&store, &Inventory::default(), &Settings::default(), now);
        let a = &s.accounts[0];
        assert!(!a.live, "the newer desktop reading supplies the limits");
        assert_eq!(a.windows[0].left_percent, 39.0);
        let labels: Vec<_> = a.extras.iter().map(|e| e.label.as_str()).collect();
        assert_eq!(labels, ["Weekly mix", "Full resets"]);
    }

    #[test]
    fn signed_out_cli_keeps_reset_times_and_grants_under_desktop_readings() {
        use crate::model::ResetGrant;
        let store = Store::memory().unwrap();
        let now = DateTime::from_timestamp_millis(Utc::now().timestamp_millis()).unwrap();
        let id = Identity {
            key: "claude:o1".into(),
            provider: Provider::Claude,
            title: "a@b.c".into(),
            subtitle: Some("Pro".into()),
            rank: 3,
        };
        let full = Extra {
            reset: Some(ResetGrant {
                count: 2,
                starts_at: None,
                expires_at: Some(now + Duration::days(7)),
                no_expiry: false,
                paused: false,
                usable_now: true,
            }),
            ..Extra::new("Full resets", "2")
        };
        let five_reset = now + Duration::minutes(50);
        let week_reset = now + Duration::days(3);
        // An older probe that read the grants.
        let with_grants = Reading {
            identity: id.clone(),
            instance_id: "claude-cli:/home/me/.claude-work".into(),
            live: true,
            observed_at: now - Duration::hours(3),
            windows: vec![
                w(
                    WindowKind::FiveHour,
                    10.0,
                    Some(now - Duration::minutes(10)),
                ),
                w(WindowKind::Weekly, 70.0, Some(week_reset)),
            ],
            extras: vec![full],
            note: None,
        };
        // A newer probe on another profile whose grant request was rate limited.
        let without_grants = Reading {
            identity: id.clone(),
            instance_id: "claude-cli:/home/me/.claude".into(),
            live: true,
            observed_at: now - Duration::hours(1),
            windows: vec![
                w(WindowKind::FiveHour, 4.0, Some(five_reset)),
                w(WindowKind::Weekly, 74.0, Some(week_reset)),
            ],
            extras: vec![Extra::new("Weekly mix", "Claude Code 100%")],
            note: None,
        };
        // The newest reading: Claude Desktop, percentages only.
        let desktop = Reading {
            identity: id,
            instance_id: "claude-desktop:/x/Claude".into(),
            live: false,
            observed_at: now,
            windows: vec![
                w(WindowKind::FiveHour, 6.0, None),
                w(WindowKind::Weekly, 75.0, None),
            ],
            extras: vec![],
            note: None,
        };
        for r in [&with_grants, &without_grants, &desktop] {
            store.put_reading(r).unwrap();
        }
        let s = build(&store, &Inventory::default(), &Settings::default(), now);
        let a = &s.accounts[0];
        assert_eq!(a.observed_at, desktop.observed_at);
        assert_eq!(a.windows[0].used_percent, 6.0);
        assert_eq!(a.windows[0].resets_at, Some(five_reset));
        assert_eq!(a.windows[1].used_percent, 75.0);
        assert_eq!(a.windows[1].resets_at, Some(week_reset));
        let labels: Vec<_> = a.extras.iter().map(|e| e.label.as_str()).collect();
        assert_eq!(labels, ["Full resets"]);

        // Once the known reset has passed, the desktop window shows no stale time.
        let later = build(
            &store,
            &Inventory::default(),
            &Settings::default(),
            now + Duration::hours(1),
        );
        assert_eq!(later.accounts[0].windows[0].resets_at, None);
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
    fn empty_claude_read_does_not_hide_a_measured_window() {
        let store = Store::memory().unwrap();
        let now = DateTime::from_timestamp_millis(Utc::now().timestamp_millis()).unwrap();
        let mut cached = reading("claude:work", Provider::Claude, "Work", None, 58.0);
        cached.instance_id = "claude-desktop:/h/Claude".into();
        cached.observed_at = now - Duration::hours(2);
        let mut empty = cached.clone();
        empty.instance_id = "claude-cli:/h/.claude-work".into();
        empty.live = true;
        empty.observed_at = now;
        empty.windows.clear();
        empty.note = Some("This login has no plan limits".into());
        store.put_reading(&cached).unwrap();
        store.put_reading(&empty).unwrap();

        let state = build(&store, &Inventory::default(), &Settings::default(), now);
        let account = &state.accounts[0];
        assert_eq!(account.windows[0].used_percent, 58.0);
        assert_eq!(account.observed_at, cached.observed_at);
        assert_eq!(account.note, None);

        let later = build(
            &store,
            &Inventory::default(),
            &Settings::default(),
            now + Duration::days(7),
        );
        assert!(later.accounts[0].windows.is_empty());
    }

    #[test]
    fn removed_grok_bot_hides_its_cache_and_previously_merged_cli() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let mut desktop = reading("grok:bot:account", Provider::Grok, "Grok Bot", None, 12.0);
        desktop.instance_id = "grok-desktop:/h/Grok Bot".into();
        let mut merged_cli = desktop.clone();
        merged_cli.instance_id = "grok-cli:/h/.grok".into();
        let mut cli = crate::limits::grok::reading(None, &merged_cli.instance_id, now);
        cli.windows
            .push(w(WindowKind::Weekly, 23.0, Some(now + Duration::hours(1))));
        for r in [&desktop, &merged_cli, &cli] {
            store.put_reading(r).unwrap();
        }
        for inv_loaded in [false, true] {
            let state = build_with(
                &store,
                &Inventory::default(),
                inv_loaded,
                &Settings::default(),
                now,
            );
            assert!(state.accounts.is_empty());
        }
        assert_eq!(store.latest().unwrap().len(), 3);

        let mut installed = Inventory {
            instances: vec![crate::model::Instance {
                id: cli.instance_id,
                provider: Provider::Grok,
                kind: InstanceKind::Cli,
                label: "CLI".into(),
                home: "/h/.grok".into(),
                bin: None,
                launcher: None,
                running: false,
                problem: None,
            }],
            ..Inventory::default()
        };
        let state = build(&store, &installed, &Settings::default(), now);
        assert_eq!(state.accounts.len(), 1);
        assert_eq!(state.accounts[0].title, "Grok");
        let expired = build(
            &store,
            &installed,
            &Settings::default(),
            now + Duration::hours(1),
        );
        assert!(expired.accounts.is_empty());

        installed.instances.push(crate::model::Instance {
            id: desktop.instance_id,
            provider: Provider::Grok,
            kind: InstanceKind::Desktop,
            label: "Desktop".into(),
            home: "/h/Grok Bot".into(),
            bin: None,
            launcher: None,
            running: false,
            problem: None,
        });
        let state = build(&store, &installed, &Settings::default(), now);
        assert!(state.accounts.iter().any(|a| a.title == "Grok Bot"));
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
        let s = build_with(
            &store,
            &Inventory::default(),
            false,
            &Settings::default(),
            now,
        );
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
        let inv = Inventory {
            instances: vec![
                crate::model::Instance {
                    provider: Provider::Grok,
                    label: "CLI".into(),
                    ..instance(&cli.instance_id, InstanceKind::Cli, true, false)
                },
                crate::model::Instance {
                    provider: Provider::Grok,
                    label: "Desktop · 2".into(),
                    ..instance(&desktop.instance_id, InstanceKind::Desktop, true, false)
                },
            ],
            ..Inventory::default()
        };
        let s = build_with(&store, &inv, false, &settings, now);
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
        let hidden = build_with(&store, &inv, false, &hiding, now);
        assert!(hidden.accounts.iter().all(|a| a.title != "Work"));
        assert_eq!(hidden.accounts.len(), s.accounts.len() - 1);

        // Changed usage does not move cards, and aliases never sum their percentages.
        cli.windows[0].used_percent = 2.0;
        cli.observed_at = now;
        store.put_reading(&cli).unwrap();
        let changed = build_with(&store, &inv, false, &settings, now);
        assert_eq!(
            changed.accounts.iter().map(|a| &a.key).collect::<Vec<_>>(),
            s.accounts.iter().map(|a| &a.key).collect::<Vec<_>>()
        );
        assert_eq!(changed.accounts[0].windows[1].used_percent, 2.0);

        cli.windows.clear();
        cli.observed_at = now + Duration::seconds(1);
        store.put_reading(&cli).unwrap();
        let fallback = build_with(&store, &inv, false, &settings, now);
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

        let mut inv = Inventory {
            instances: [&a1, &a2]
                .into_iter()
                .map(|r| crate::model::Instance {
                    id: r.instance_id.clone(),
                    provider: Provider::Codex,
                    kind: InstanceKind::Cli,
                    label: "CLI".into(),
                    home: r.instance_id.split_once(':').unwrap().1.into(),
                    bin: None,
                    launcher: None,
                    running: false,
                    problem: None,
                })
                .collect(),
            ..Inventory::default()
        };
        let s = build(&store, &inv, &Settings::default(), now);
        let names = account_names(&s.accounts);
        assert_eq!(names.short(&s.accounts[0]), "codex");
        assert_eq!(names.short(&s.accounts[1]), "work");
        assert_eq!(names.title(&s.accounts[1]), "work");
        assert_eq!(
            names.subtitle(&s.accounts[1]).as_deref(),
            Some("me@company.com · Team")
        );
        assert_eq!(s.lowest.unwrap().account, "work");

        inv.instances.pop();
        let mut legacy = a2.clone();
        legacy.instance_id = "codex-wsl:Ubuntu:/home/me/.codex-work".into();
        store.put_reading(&legacy).unwrap();
        let s = build(&store, &inv, &Settings::default(), now);
        assert_eq!(s.accounts.len(), 1);
        assert_eq!(s.accounts[0].key, a1.identity.key);
        assert_eq!(store.latest().unwrap().len(), 3);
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
    fn codex_profile_shows_only_its_current_workspace() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        let source = "codex-cli:/h/.codex";
        for (key, observed_at) in [
            ("codex:old", now - Duration::days(1)),
            ("codex:current", now),
        ] {
            let mut r = reading(key, Provider::Codex, key, None, 15.0);
            r.instance_id = source.into();
            r.observed_at = observed_at;
            store.put_reading(&r).unwrap();
        }
        let inventory = Inventory {
            instances: vec![crate::model::Instance {
                provider: Provider::Codex,
                ..instance(source, InstanceKind::Cli, true, false)
            }],
            ..Inventory::default()
        };
        let s = build(&store, &inventory, &Settings::default(), now);
        assert_eq!(s.accounts.len(), 1);
        assert_eq!(s.accounts[0].key, "codex:current");
        assert_eq!(store.latest().unwrap().len(), 2);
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

    #[test]
    fn older_agy_snapshot_does_not_duplicate_newer_profile() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        store
            .put_reading(&Reading {
                identity: Identity {
                    key: "antigravity:profile:agy2".into(),
                    provider: Provider::Antigravity,
                    title: "agy2".into(),
                    subtitle: Some("mikael2".into()),
                    rank: 3,
                },
                instance_id: r"agy-ssh:C:\Users\Microsoft\.local\bin\agy2.cmd".into(),
                live: true,
                observed_at: now - Duration::hours(1),
                windows: vec![LimitWindow::new("Gemini Models · Weekly", WindowKind::Weekly, 42.0)],
                extras: Vec::new(),
                note: None,
            })
            .unwrap();
        store
            .put_reading(&Reading {
                identity: Identity {
                    key: "antigravity:snapshot:agy2".into(),
                    provider: Provider::Antigravity,
                    title: "agy2".into(),
                    subtitle: Some("mikael2".into()),
                    rank: 2,
                },
                instance_id: r"agy-snapshot:C:\ProgramData\UsageTray\snapshots\agy-agy2.json".into(),
                live: false,
                observed_at: now - Duration::days(31),
                windows: vec![LimitWindow::new("Gemini Models · Weekly", WindowKind::Weekly, 40.0)],
                extras: Vec::new(),
                note: None,
            })
            .unwrap();
        let s = build(&store, &Inventory::default(), &Settings::default(), now);
        assert_eq!(s.accounts.len(), 1);
        assert_eq!(s.accounts[0].key, "antigravity:profile:agy2");
    }

    #[test]
    fn agy_t3_keeps_separate_account_and_follows_account_switch() {
        let store = Store::memory().unwrap();
        let now = Utc::now();
        store
            .put_reading(&Reading {
                identity: Identity {
                    key: "antigravity:default".into(),
                    provider: Provider::Antigravity,
                    title: "Antigravity".into(),
                    subtitle: None,
                    rank: 3,
                },
                instance_id: "agy-cli".into(),
                live: true,
                observed_at: now,
                windows: vec![LimitWindow::new("Gemini Models · Weekly", WindowKind::Weekly, 32.0)],
                extras: Vec::new(),
                note: None,
            })
            .unwrap();
        // Earlier T3 Code sign-in
        store
            .put_reading(&Reading {
                identity: Identity {
                    key: "antigravity:email:old@gmail.com".into(),
                    provider: Provider::Antigravity,
                    title: "old@gmail.com".into(),
                    subtitle: Some("T3 Code".into()),
                    rank: 3,
                },
                instance_id: "agy-t3:antigravity".into(),
                live: false,
                observed_at: now - Duration::minutes(15),
                windows: vec![LimitWindow::new("Gemini Models · Weekly", WindowKind::Weekly, 10.0)],
                extras: Vec::new(),
                note: None,
            })
            .unwrap();
        // Current T3 Code sign-in
        store
            .put_reading(&Reading {
                identity: Identity {
                    key: "antigravity:email:mikaelrisyad@gmail.com".into(),
                    provider: Provider::Antigravity,
                    title: "mikaelrisyad@gmail.com".into(),
                    subtitle: Some("T3 Code".into()),
                    rank: 3,
                },
                instance_id: "agy-t3:antigravity".into(),
                live: false,
                observed_at: now,
                windows: vec![LimitWindow::new("Gemini Models · Weekly", WindowKind::Weekly, 42.0)],
                extras: Vec::new(),
                note: None,
            })
            .unwrap();
        let inv = Inventory {
            instances: vec![
                crate::model::Instance {
                    id: "agy-cli".into(),
                    provider: Provider::Antigravity,
                    kind: InstanceKind::Cli,
                    label: "CLI + Desktop".into(),
                    home: std::path::PathBuf::from("/h/.gemini/antigravity"),
                    bin: None,
                    launcher: None,
                    running: true,
                    problem: None,
                },
                crate::model::Instance {
                    id: "agy-t3:antigravity".into(),
                    provider: Provider::Antigravity,
                    kind: InstanceKind::Cli,
                    label: "T3 Code".into(),
                    home: std::path::PathBuf::from("/h/.t3/caches/antigravity.json"),
                    bin: None,
                    launcher: None,
                    running: true,
                    problem: None,
                },
            ],
            ..Inventory::default()
        };
        let s = build(&store, &inv, &Settings::default(), now);
        let keys: Vec<_> = s.accounts.iter().map(|a| a.key.as_str()).collect();
        assert_eq!(
            keys,
            vec!["antigravity:default", "antigravity:email:mikaelrisyad@gmail.com"]
        );
    }
}
