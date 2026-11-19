//! Swift-facing copies of core's state types, one `From` each.
//!
//! Field names and meanings match `usagetray_core::state`; read the docs there.
//! `usize` counts become `u64`, and timestamps become `SystemTime` (`Date` in Swift).

use std::time::SystemTime;

use usagetray_core::core as c;
use usagetray_core::model as m;
use usagetray_core::pricing as p;
use usagetray_core::rules as r;
use usagetray_core::state as s;

use crate::{opt_time, time};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum Provider {
    Claude,
    Codex,
    Antigravity,
    Grok,
    Cursor,
}

impl From<m::Provider> for Provider {
    fn from(v: m::Provider) -> Self {
        match v {
            m::Provider::Claude => Provider::Claude,
            m::Provider::Codex => Provider::Codex,
            m::Provider::Antigravity => Provider::Antigravity,
            m::Provider::Grok => Provider::Grok,
            m::Provider::Cursor => Provider::Cursor,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum WindowKind {
    FiveHour,
    Weekly,
    WeeklyScoped,
    Monthly,
    Other,
}

impl From<m::WindowKind> for WindowKind {
    fn from(v: m::WindowKind) -> Self {
        match v {
            m::WindowKind::FiveHour => WindowKind::FiveHour,
            m::WindowKind::Weekly => WindowKind::Weekly,
            m::WindowKind::WeeklyScoped => WindowKind::WeeklyScoped,
            m::WindowKind::Monthly => WindowKind::Monthly,
            m::WindowKind::Other => WindowKind::Other,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum InstanceKind {
    Cli,
    Desktop,
    Wsl,
}

impl From<m::InstanceKind> for InstanceKind {
    fn from(v: m::InstanceKind) -> Self {
        match v {
            m::InstanceKind::Cli => InstanceKind::Cli,
            m::InstanceKind::Desktop => InstanceKind::Desktop,
            m::InstanceKind::Wsl => InstanceKind::Wsl,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum Freshness {
    Fresh,
    Aging,
    Stale,
}

impl From<s::Freshness> for Freshness {
    fn from(v: s::Freshness) -> Self {
        match v {
            s::Freshness::Fresh => Freshness::Fresh,
            s::Freshness::Aging => Freshness::Aging,
            s::Freshness::Stale => Freshness::Stale,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CostMode {
    Usd,
    Credits,
    Idr,
    Tokens,
}

impl From<p::CostMode> for CostMode {
    fn from(v: p::CostMode) -> Self {
        match v {
            p::CostMode::Usd => CostMode::Usd,
            p::CostMode::Credits => CostMode::Credits,
            p::CostMode::Idr => CostMode::Idr,
            p::CostMode::Tokens => CostMode::Tokens,
        }
    }
}

impl From<CostMode> for p::CostMode {
    fn from(v: CostMode) -> Self {
        match v {
            CostMode::Usd => p::CostMode::Usd,
            CostMode::Credits => p::CostMode::Credits,
            CostMode::Idr => p::CostMode::Idr,
            CostMode::Tokens => p::CostMode::Tokens,
        }
    }
}

/// The settings the app can change. Account profiles stay in `profiles.json`.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct CoreSettings {
    pub notifications: bool,
    pub idr_per_usd: Option<f64>,
    pub cost_mode: CostMode,
    pub refresh_interval_secs: u64,
}

impl From<&s::Settings> for CoreSettings {
    fn from(v: &s::Settings) -> Self {
        CoreSettings {
            notifications: v.notifications,
            idr_per_usd: v.idr_per_usd,
            cost_mode: v.cost_mode.into(),
            refresh_interval_secs: v.refresh_interval_secs,
        }
    }
}

impl CoreSettings {
    pub(crate) fn apply_to(self, s: &mut s::Settings) {
        s.notifications = self.notifications;
        s.idr_per_usd = self.idr_per_usd;
        s.cost_mode = self.cost_mode.into();
        s.refresh_interval_secs = self.refresh_interval_secs;
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Pace {
    pub per_hour: f64,
    pub runs_out_at: Option<SystemTime>,
    pub lasts_until_reset: bool,
}

impl From<&s::PaceDto> for Pace {
    fn from(v: &s::PaceDto) -> Self {
        Pace {
            per_hour: v.per_hour,
            runs_out_at: opt_time(v.runs_out_at),
            lasts_until_reset: v.lasts_until_reset,
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct LimitWindow {
    pub label: String,
    pub kind: WindowKind,
    pub used_percent: f64,
    pub left_percent: f64,
    pub resets_at: Option<SystemTime>,
    pub reset_since_check: bool,
    pub elapsed_percent: Option<f64>,
    pub pace: Option<Pace>,
    pub history: Vec<f64>,
}

impl From<&s::WindowDto> for LimitWindow {
    fn from(v: &s::WindowDto) -> Self {
        LimitWindow {
            label: v.label.clone(),
            kind: v.kind.into(),
            used_percent: v.used_percent,
            left_percent: v.left_percent,
            resets_at: opt_time(v.resets_at),
            reset_since_check: v.reset_since_check,
            elapsed_percent: v.elapsed_percent,
            pace: v.pace.as_ref().map(Pace::from),
            history: v.history.clone(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Instance {
    pub id: String,
    pub label: String,
    pub kind: InstanceKind,
    pub known: bool,
    pub running: bool,
    pub problem: Option<String>,
}

impl From<&s::InstanceChip> for Instance {
    fn from(v: &s::InstanceChip) -> Self {
        Instance {
            id: v.id.clone(),
            label: v.label.clone(),
            kind: v.kind.into(),
            known: v.known,
            running: v.running,
            problem: v.problem.clone(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Extra {
    pub label: String,
    pub detail: String,
}

/// Resets an account holds apart from its windows' own (Codex's banked
/// resets, Claude's reset grants), each with its own deadline.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ResetGrant {
    /// "Banked", "Full", "Fable", "5-hour", "Weekly".
    pub kind: String,
    pub count: u64,
    pub starts_at: Option<SystemTime>,
    pub expires_at: Option<SystemTime>,
    /// The source said it never expires, as opposed to not saying.
    pub no_expiry: bool,
    pub paused: bool,
    pub usable_now: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum RuleState {
    Linked,
    Missing,
    BrokenLink,
    Unlinked,
}

impl From<r::RuleState> for RuleState {
    fn from(v: r::RuleState) -> Self {
        match v {
            r::RuleState::Linked => RuleState::Linked,
            r::RuleState::Missing => RuleState::Missing,
            r::RuleState::BrokenLink => RuleState::BrokenLink,
            r::RuleState::Unlinked => RuleState::Unlinked,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RuleCheck {
    pub label: String,
    pub display_path: String,
    pub path: String,
    pub target: Option<String>,
    pub state: RuleState,
    pub instance_id: Option<String>,
}

impl From<&r::RuleCheck> for RuleCheck {
    fn from(v: &r::RuleCheck) -> Self {
        RuleCheck {
            label: v.label.clone(),
            display_path: v.display_path.clone(),
            path: v.path.clone(),
            target: v.target.clone(),
            state: v.state.into(),
            instance_id: v.instance_id.clone(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GlobalRules {
    pub canonical_path: Option<String>,
    pub display_path: Option<String>,
    pub checks: Vec<RuleCheck>,
    pub all_linked: bool,
    pub linked_count: u64,
}

impl From<&r::GlobalRulesDto> for GlobalRules {
    fn from(v: &r::GlobalRulesDto) -> Self {
        GlobalRules {
            canonical_path: v.canonical_path.clone(),
            display_path: v.display_path.clone(),
            checks: v.checks.iter().map(RuleCheck::from).collect(),
            all_linked: v.all_linked,
            linked_count: v.linked_count as u64,
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Account {
    pub key: String,
    pub provider: Provider,
    pub title: String,
    pub subtitle: Option<String>,
    pub freshness: Freshness,
    pub observed_at: SystemTime,
    pub live: bool,
    pub instances: Vec<Instance>,
    pub windows: Vec<LimitWindow>,
    /// Everything core says besides the windows, reset grants aside.
    pub extras: Vec<Extra>,
    pub resets: Vec<ResetGrant>,
    pub note: Option<String>,
    /// None of this account's sources is on this machine any more.
    pub no_source: bool,
    pub syncing: bool,
    pub left_percent: Option<f64>,
    pub rules: Vec<RuleCheck>,
}

impl From<&s::AccountDto> for Account {
    fn from(v: &s::AccountDto) -> Self {
        Account {
            key: v.key.clone(),
            provider: v.provider.into(),
            title: v.title.clone(),
            subtitle: v.subtitle.clone(),
            freshness: v.freshness.into(),
            observed_at: time(v.observed_at),
            live: v.live,
            instances: v.instances.iter().map(Instance::from).collect(),
            windows: v.windows.iter().map(LimitWindow::from).collect(),
            extras: v
                .extras
                .iter()
                .filter(|e| e.reset.is_none())
                .map(|e| Extra {
                    label: e.label.clone(),
                    detail: e.detail.clone(),
                })
                .collect(),
            resets: v
                .extras
                .iter()
                .filter_map(|e| {
                    let g = e.reset.as_ref()?;
                    Some(ResetGrant {
                        kind: e
                            .label
                            .strip_suffix(" resets")
                            .unwrap_or(&e.label)
                            .to_string(),
                        count: g.count,
                        starts_at: opt_time(g.starts_at),
                        expires_at: opt_time(g.expires_at),
                        no_expiry: g.no_expiry,
                        paused: g.paused,
                        usable_now: g.usable_now,
                    })
                })
                .collect(),
            note: v.note.clone(),
            no_source: v.no_source,
            syncing: v.syncing,
            left_percent: v.left_percent,
            rules: v.rules.iter().map(RuleCheck::from).collect(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ProviderSummary {
    pub provider: Provider,
    pub accounts: u64,
    pub best_account: Option<String>,
    pub best_left: Option<f64>,
}

impl From<&s::ProviderDto> for ProviderSummary {
    fn from(v: &s::ProviderDto) -> Self {
        ProviderSummary {
            provider: v.provider.into(),
            accounts: v.accounts as u64,
            best_account: v.best_account.clone(),
            best_left: v.best_left,
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Lowest {
    pub percent_left: f64,
    pub account: String,
    pub provider: Provider,
    pub window: String,
}

impl From<&s::LowestDto> for Lowest {
    fn from(v: &s::LowestDto) -> Self {
        Lowest {
            percent_left: v.percent_left,
            account: v.account.clone(),
            provider: v.provider.into(),
            window: v.window.clone(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct FoundSource {
    pub id: String,
    pub provider: Provider,
    pub label: String,
    pub kind: InstanceKind,
    pub path: String,
    pub running: bool,
    /// Stopped, launchable, and no other source of its account is running.
    pub can_start: bool,
    /// Every account read from it is hidden in the account list.
    pub hidden: bool,
    pub problem: Option<String>,
}

impl From<&s::FoundDto> for FoundSource {
    fn from(v: &s::FoundDto) -> Self {
        FoundSource {
            id: v.id.clone(),
            provider: v.provider.into(),
            label: v.label.clone(),
            kind: v.kind.into(),
            path: v.path.clone(),
            running: v.running,
            can_start: v.can_start,
            hidden: v.hidden,
            problem: v.problem.clone(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct CoreState {
    pub generated_at: SystemTime,
    pub last_refresh: Option<SystemTime>,
    pub last_scan: Option<SystemTime>,
    pub refreshing: bool,
    pub status: String,
    pub sync_done: u64,
    pub sync_total: u64,
    pub next_refresh: Option<SystemTime>,
    pub refresh_every_secs: u64,
    pub demo: bool,
    pub os: String,
    pub data_dir: String,
    pub version: String,
    pub lowest: Option<Lowest>,
    pub providers: Vec<ProviderSummary>,
    pub accounts: Vec<Account>,
    pub found: Vec<FoundSource>,
    pub global_rules: GlobalRules,
    pub settings: CoreSettings,
}

impl From<&s::StateDto> for CoreState {
    fn from(v: &s::StateDto) -> Self {
        CoreState {
            generated_at: time(v.generated_at),
            last_refresh: opt_time(v.last_refresh),
            last_scan: opt_time(v.last_scan),
            refreshing: v.refreshing,
            status: v.status.clone(),
            sync_done: v.sync_done as u64,
            sync_total: v.sync_total as u64,
            next_refresh: opt_time(v.next_refresh),
            refresh_every_secs: v.refresh_every_secs,
            demo: v.demo,
            os: v.os.clone(),
            data_dir: v.data_dir.clone(),
            version: v.version.clone(),
            lowest: v.lowest.as_ref().map(Lowest::from),
            providers: v.providers.iter().map(ProviderSummary::from).collect(),
            accounts: v.accounts.iter().map(Account::from).collect(),
            found: v.found.iter().map(FoundSource::from).collect(),
            global_rules: GlobalRules::from(&v.global_rules),
            settings: CoreSettings::from(&v.settings),
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct UsageRow {
    pub group: String,
    pub provider: String,
    pub input: i64,
    pub cache_read: i64,
    pub cache_write: i64,
    pub output: i64,
    pub total: i64,
    pub cost: Option<f64>,
    pub partial_price: bool,
}

impl From<&c::UsageRow> for UsageRow {
    fn from(v: &c::UsageRow) -> Self {
        UsageRow {
            group: v.group.clone(),
            provider: v.provider.clone(),
            input: v.input,
            cache_read: v.cache_read,
            cache_write: v.cache_write,
            output: v.output,
            total: v.total,
            cost: v.cost,
            partial_price: v.partial_price,
        }
    }
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct UsageDay {
    pub day: String,
    pub tokens: i64,
    pub cost: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct UsageReport {
    pub range: String,
    pub group: String,
    pub mode: CostMode,
    pub label: String,
    pub rows: Vec<UsageRow>,
    pub total: UsageRow,
    pub days: Vec<UsageDay>,
    pub no_price: Vec<String>,
    pub demo: bool,
}

impl From<&c::UsageReport> for UsageReport {
    fn from(v: &c::UsageReport) -> Self {
        UsageReport {
            range: v.range.clone(),
            group: v.group.clone(),
            mode: v.mode.into(),
            label: v.label.to_owned(),
            rows: v.rows.iter().map(UsageRow::from).collect(),
            total: UsageRow::from(&v.total),
            days: v
                .days
                .iter()
                .map(|d| UsageDay {
                    day: d.day.clone(),
                    tokens: d.tokens,
                    cost: d.cost,
                })
                .collect(),
            no_price: v.no_price.clone(),
            demo: v.demo,
        }
    }
}
