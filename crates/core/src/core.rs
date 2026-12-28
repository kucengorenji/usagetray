//! `Core`: owns the store and inventory, runs refreshes and scans, publishes `StateDto`.
//! Frontends render the state and call `refresh`, `start_instance` and `set_settings`.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration as StdDuration, Instant, SystemTime};

use chrono::{DateTime, Duration, Utc};
use serde::Serialize;
use tokio::sync::{watch, Semaphore};

use crate::discovery::{discover, Inventory};
use crate::live::{read_instance, InstanceRead};
use crate::model::{Identity, Provider};
use crate::platform;
use crate::pricing::{CostMode, Pricing, ESTIMATE_LABEL};
use crate::state::{self, Freshness, Settings, StateDto};
use crate::store::Store;

pub type Notifier = Arc<dyn Fn(&str, &str) + Send + Sync>;

pub const INVENTORY_EVERY: StdDuration = StdDuration::from_secs(30 * 60);
pub const PRICES_EVERY: StdDuration = StdDuration::from_secs(24 * 3600);

pub struct CoreOptions {
    pub data_dir: PathBuf,
    pub notifier: Option<Notifier>,
    pub demo: bool,
}

impl Default for CoreOptions {
    fn default() -> Self {
        CoreOptions {
            data_dir: platform::data_dir(),
            notifier: None,
            demo: false,
        }
    }
}

pub struct Core {
    store: Store,
    data_dir: PathBuf,
    inventory: RwLock<(Inventory, Option<Instant>)>,
    settings: RwLock<Settings>,
    pricing: RwLock<Pricing>,
    tx: watch::Sender<StateDto>,
    refreshing: AtomicBool,
    /// Instances with a probe in flight; their cards show a sync indicator.
    syncing: Mutex<HashSet<String>>,
    snapshot_mtimes: Mutex<HashMap<PathBuf, SystemTime>>,
    sync_done: AtomicUsize,
    sync_total: AtomicUsize,
    last_refresh: Mutex<Option<DateTime<Utc>>>,
    /// Scheduled retry when one or more probes were transiently skipped (wake / offline).
    retry_at: Mutex<Option<DateTime<Utc>>>,
    offline_streak: AtomicUsize,
    last_scan: Mutex<Option<DateTime<Utc>>>,
    status: Mutex<String>,
    notifier: Notifier,
    demo: bool,
    log: Mutex<Option<std::fs::File>>,
}

#[derive(Clone, Debug, Serialize)]
pub struct UsageRow {
    pub group: String,
    pub provider: String,
    pub input: i64,
    pub cache_read: i64,
    pub cache_write: i64,
    pub output: i64,
    pub total: i64,
    pub cost: Option<f64>,
    /// Some models in this row have no price.
    pub partial_price: bool,
}

#[derive(Clone, Debug, Serialize)]
pub struct UsageDay {
    pub day: String,
    pub tokens: i64,
    pub cost: Option<f64>,
}

#[derive(Clone, Debug, Serialize)]
pub struct UsageReport {
    pub range: String,
    pub group: String,
    pub mode: CostMode,
    pub label: &'static str,
    pub rows: Vec<UsageRow>,
    pub total: UsageRow,
    pub days: Vec<UsageDay>,
    pub no_price: Vec<String>,
    pub demo: bool,
}

pub fn range_duration(range: &str) -> Duration {
    match range {
        "24h" => Duration::hours(24),
        "30d" => Duration::days(30),
        "90d" => Duration::days(90),
        "all" => Duration::days(36500),
        _ => Duration::days(7),
    }
}

fn merge_grok_cli_into_bot(store: &Store, inv: &Inventory) {
    let Ok(latest) = store.latest() else {
        return;
    };
    let bots = discovered_grok_bots(&latest, inv);
    for cli in latest
        .iter()
        .filter(|r| r.identity.key.starts_with("grok:cli:"))
    {
        if let Some(bot) = crate::limits::grok::shared_pool(cli, &bots) {
            let _ = store.forget(&cli.identity.key, &cli.instance_id);
            let merged = crate::model::Reading {
                identity: Identity {
                    rank: 0,
                    ..bot.clone()
                },
                ..cli.clone()
            };
            let _ = store.put_reading(&merged);
        }
    }
}

fn discovered_grok_bots(
    latest: &[crate::model::Reading],
    inv: &Inventory,
) -> Vec<crate::model::Reading> {
    latest
        .iter()
        .filter(|r| {
            r.instance_id.starts_with("grok-desktop:") && inv.find(&r.instance_id).is_some()
        })
        .cloned()
        .collect()
}

impl Core {
    pub fn new(opts: CoreOptions) -> anyhow::Result<Arc<Self>> {
        std::fs::create_dir_all(&opts.data_dir)?;
        let store = if opts.demo {
            Store::memory()?
        } else {
            let s = Store::open(&opts.data_dir.join("usage-tray.db"))?;
            #[cfg(not(test))]
            {
                crate::usage::sync::import_all(&s);
            }
            s
        };
        // An unreleased build kept every xAI source in one `grok:shared` card. Nothing reads
        // into it any more, so its last readings would stay on screen for good, without
        // numbers; the Grok Bot and Grok CLI cards carry the quota now. History stays.
        let _ = store.forget_account(crate::limits::grok::LEGACY_SHARED_KEY);
        let mut settings: Settings = store
            .kv_get("settings")
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        if !opts.demo {
            use anyhow::Context;
            let path = opts.data_dir.join("profiles.json");
            settings.account_profiles = crate::profiles::load(&path)
                .with_context(|| format!("Cannot read account profiles from {}", path.display()))?;
        }
        let idr = settings
            .idr_per_usd
            .or_else(|| store.kv_get("idr_rate").and_then(|s| s.parse().ok()));
        let pricing = Pricing::load(&opts.data_dir, idr);
        let log = (!opts.demo)
            .then(|| {
                std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(opts.data_dir.join("usage-tray.log"))
                    .ok()
            })
            .flatten();
        let core = Arc::new(Core {
            store,
            data_dir: opts.data_dir,
            inventory: RwLock::new((Inventory::default(), None)),
            settings: RwLock::new(settings),
            pricing: RwLock::new(pricing),
            tx: watch::channel(StateDto::empty()).0,
            refreshing: AtomicBool::new(false),
            syncing: Mutex::new(HashSet::new()),
            snapshot_mtimes: Mutex::new(HashMap::new()),
            sync_done: AtomicUsize::new(0),
            sync_total: AtomicUsize::new(0),
            last_refresh: Mutex::new(None),
            retry_at: Mutex::new(None),
            offline_streak: AtomicUsize::new(0),
            last_scan: Mutex::new(None),
            status: Mutex::new(String::new()),
            notifier: opts.notifier.unwrap_or_else(|| Arc::new(platform::notify)),
            demo: opts.demo,
            log: Mutex::new(log),
        });
        if core.demo {
            crate::demo::seed(&core.store);
            *core.status.lock().unwrap_or_else(|e| e.into_inner()) = "Demo data".into();
        }
        core.last_refresh_from_store();
        core.publish();
        Ok(core)
    }

    fn last_refresh_from_store(&self) {
        let t = self
            .store
            .kv_get("last_refresh")
            .and_then(|s| DateTime::parse_from_rfc3339(&s).ok())
            .map(|d| d.with_timezone(&Utc));
        let mut guard = self.last_refresh.lock().unwrap_or_else(|e| e.into_inner());
        let advanced = match (t, *guard) {
            (Some(new), Some(old)) => new > old,
            (Some(_), None) => true,
            _ => false,
        };
        *guard = t;
        drop(guard);
        if advanced {
            *self.retry_at.lock().unwrap_or_else(|e| e.into_inner()) = None;
            self.offline_streak.store(0, Ordering::Relaxed);
        }
    }

    /// Append one line to the log. Callers pass error summaries only, never transcript text.
    pub fn log(&self, msg: &str) {
        use std::io::Write;
        if let Some(f) = self.log.lock().unwrap_or_else(|e| e.into_inner()).as_mut() {
            let _ = writeln!(f, "{} {msg}", Utc::now().to_rfc3339());
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<StateDto> {
        self.tx.subscribe()
    }

    pub fn state(&self) -> StateDto {
        self.tx.borrow().clone()
    }

    pub fn is_demo(&self) -> bool {
        self.demo
    }

    pub fn data_dir(&self) -> &std::path::Path {
        &self.data_dir
    }

    fn set_status(&self, s: impl Into<String>) {
        *self.status.lock().unwrap_or_else(|e| e.into_inner()) = s.into();
        self.publish();
    }

    pub fn publish(&self) {
        let settings = self
            .settings
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        let inv = self.inventory.read().unwrap_or_else(|e| e.into_inner());
        let mut s = state::build_with(&self.store, &inv.0, inv.1.is_some(), &settings, Utc::now());
        s.refreshing = self.refreshing.load(Ordering::Relaxed);
        s.sync_done = self.sync_done.load(Ordering::Relaxed);
        s.sync_total = self.sync_total.load(Ordering::Relaxed);
        s.refresh_every_secs = self.refresh_every().as_secs();
        {
            let syncing = self.syncing.lock().unwrap_or_else(|e| e.into_inner());
            for a in s.accounts.iter_mut() {
                a.syncing = a.instances.iter().any(|c| syncing.contains(&c.id));
            }
        }
        s.last_refresh = *self.last_refresh.lock().unwrap_or_else(|e| e.into_inner());
        s.last_scan = *self.last_scan.lock().unwrap_or_else(|e| e.into_inner());
        let retry_at = *self.retry_at.lock().unwrap_or_else(|e| e.into_inner());
        let regular_next = s
            .last_refresh
            .map(|t| t + Duration::seconds(s.refresh_every_secs as i64));
        s.next_refresh = match (retry_at, regular_next) {
            (Some(r), Some(n)) => Some(r.min(n)),
            (Some(r), None) => Some(r),
            (None, n) => n,
        };
        s.status = self
            .status
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        s.demo = self.demo;
        s.data_dir = self.data_dir.display().to_string();
        self.tx.send_replace(s);
    }

    pub fn inventory(&self, force: bool) -> Inventory {
        {
            let inv = self.inventory.read().unwrap_or_else(|e| e.into_inner());
            if !force && inv.1.is_some_and(|t| t.elapsed() < INVENTORY_EVERY) {
                return inv.0.clone();
            }
        }
        let fresh = if self.demo {
            crate::demo::inventory()
        } else {
            discover()
        };
        *self.inventory.write().unwrap_or_else(|e| e.into_inner()) =
            (fresh.clone(), Some(Instant::now()));
        fresh
    }

    /// Re-check global rule symlinks immediately without running a full CLI probe.
    pub fn refresh_rules(&self) {
        if self.demo {
            return;
        }
        let changed = {
            let mut inv = self.inventory.write().unwrap_or_else(|e| e.into_inner());
            let next = crate::rules::collect(&crate::util::home_dir(), &inv.0);
            if inv.0.rules == next {
                false
            } else {
                inv.0.rules = next;
                true
            }
        };
        if changed {
            self.publish();
        }
    }

    /// Re-check which instances are running (cheap), without re-reading every folder.
    pub fn update_liveness(&self) {
        if self.demo {
            return;
        }
        let running = platform::process_cmdlines();
        let mut inv = self.inventory.write().unwrap_or_else(|e| e.into_inner());
        for i in inv.0.instances.iter_mut() {
            if i.provider == Provider::Cursor {
                i.running = platform::cursor_running(&running);
            } else if i.kind == crate::model::InstanceKind::Desktop {
                i.running = platform::desktop_running(&i.home, &running);
            }
        }
    }

    /// Refresh every running instance in parallel (at most 4 probes at once).
    pub async fn refresh(self: &Arc<Self>) {
        if self.demo {
            self.inventory(false);
            self.publish();
            return;
        }
        if self.refreshing.swap(true, Ordering::SeqCst) {
            return;
        }
        self.set_status("Refreshing");
        let inv = tokio::task::spawn_blocking({
            let core = self.clone();
            move || {
                core.update_liveness();
                let inv = core.inventory(true);
                // Rule files are cheap to stat and change outside the 30-minute inventory.
                core.refresh_rules();
                inv
            }
        })
        .await
        .unwrap_or_default();
        self.publish();
        let sem = Arc::new(Semaphore::new(4));
        let mut set = tokio::task::JoinSet::new();
        for inst in inv.instances.clone() {
            // Passive sources are always read; CLIs only when they can run.
            if !inst.running
                && inst.kind != crate::model::InstanceKind::Desktop
                && !matches!(inst.provider, Provider::Codex | Provider::Grok)
            {
                continue;
            }
            self.syncing
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .insert(inst.id.clone());
            let sem = sem.clone();
            let core = self.clone();
            set.spawn(async move {
                let _permit = sem.acquire_owned().await;
                let known = |key: &str| core.store.identity(key);
                let res = read_instance(&inst, &known).await;
                (inst, res)
            });
        }
        self.sync_done.store(0, Ordering::Relaxed);
        self.sync_total.store(set.len(), Ordering::Relaxed);
        // Cards keep showing the last snapshot; each one updates as soon as its probe returns.
        self.publish();
        let mut failures = 0;
        let mut skipped = 0;
        let mut updated = 0;
        let mut soonest_retry: Option<(u64, bool)> = None;
        while let Some(joined) = set.join_next().await {
            let Ok((inst, res)) = joined else {
                failures += 1;
                continue;
            };
            self.syncing
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .remove(&inst.id);
            self.sync_done.fetch_add(1, Ordering::Relaxed);
            match res {
                InstanceRead::Readings(rs) => {
                    if !rs.is_empty() {
                        updated += 1;
                    }
                    if inst.id.starts_with(crate::discovery::AGY_SNAPSHOT_PREFIX)
                        || inst.id.starts_with(crate::discovery::AGY_T3_PREFIX)
                    {
                        if let Ok(mt) = std::fs::metadata(&inst.home).and_then(|m| m.modified()) {
                            self.snapshot_mtimes
                                .lock()
                                .unwrap_or_else(|e| e.into_inner())
                                .insert(inst.home.clone(), mt);
                        }
                    }
                    for mut r in rs {
                        self.attach_identity(&mut r);
                        if r.identity.provider == Provider::Grok
                            && r.identity.key.starts_with("grok:cli:")
                        {
                            // Retire this instance's old shared placeholder; history stays intact.
                            let _ = self
                                .store
                                .forget(crate::limits::grok::ACCOUNT_KEY, &r.instance_id);
                            // Same subscription as a Grok Bot account: one card for one pool.
                            let latest = self.store.latest().unwrap_or_default();
                            let bots = discovered_grok_bots(&latest, &inv);
                            if let Some(bot) = crate::limits::grok::shared_pool(&r, &bots) {
                                let _ = self.store.forget(&r.identity.key, &r.instance_id);
                                r.identity = Identity {
                                    rank: 0,
                                    ..bot.clone()
                                };
                            }
                        }
                        // A live read names the account, so the instance's placeholder card
                        // from earlier passive reads is obsolete.
                        if r.live && !r.identity.key.starts_with("codex:instance:") {
                            let placeholder = format!("codex:instance:{}", r.instance_id);
                            let _ = self.store.forget(&placeholder, &r.instance_id);
                        }
                        // A live SSH Antigravity profile supersedes an earlier passive snapshot for the same slug.
                        if r.live {
                            if let Some(slug) = r.identity.key.strip_prefix("antigravity:profile:")
                            {
                                let _ = self
                                    .store
                                    .forget_account(&format!("antigravity:snapshot:{slug}"));
                            }
                        }
                        if let Err(e) = self.store.put_reading(&r) {
                            self.log(&format!("store {}: {e}", inst.id));
                        }
                        if r.identity.key.starts_with("grok:bot:") {
                            merge_grok_cli_into_bot(&self.store, &inv);
                        }
                    }
                }
                InstanceRead::Note(n) => self.log(&format!("{}: {n}", inst.id)),
                InstanceRead::Skipped {
                    reason,
                    retry_after_secs,
                    backoff,
                } => {
                    skipped += 1;
                    soonest_retry = Some(match soonest_retry {
                        Some((cur_secs, cur_backoff)) if cur_secs <= retry_after_secs => {
                            (cur_secs, cur_backoff && backoff)
                        }
                        _ => (retry_after_secs, backoff),
                    });
                    self.log(&format!("{}: {reason}", inst.id));
                }
                InstanceRead::Failed(e) => {
                    failures += 1;
                    self.log(&format!("{}: {e}", inst.id));
                }
            }
            self.publish();
        }
        self.syncing
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clear();
        self.sync_done.store(0, Ordering::Relaxed);
        self.sync_total.store(0, Ordering::Relaxed);
        let now = Utc::now();
        let status = self.finish_refresh_outcome(now, updated, skipped, failures, soonest_retry);
        self.refreshing.store(false, Ordering::SeqCst);
        self.check_alerts();
        self.set_status(status);
    }

    /// Update `last_refresh` and `retry_at` from one completed refresh pass.
    fn finish_refresh_outcome(
        &self,
        now: DateTime<Utc>,
        updated: usize,
        skipped: usize,
        failures: usize,
        soonest_retry: Option<(u64, bool)>,
    ) -> String {
        if skipped == 0 || updated > 0 {
            *self.last_refresh.lock().unwrap_or_else(|e| e.into_inner()) = Some(now);
            let _ = self.store.kv_set("last_refresh", &now.to_rfc3339());
        }
        if skipped > 0 {
            let (base_secs, backoff) = soonest_retry.unwrap_or((30, true));
            let delay = if backoff {
                let streak = self.offline_streak.fetch_add(1, Ordering::Relaxed).min(4) as u32;
                base_secs.saturating_mul(1u64 << streak)
            } else {
                self.offline_streak.store(0, Ordering::Relaxed);
                base_secs
            }
            .min(self.refresh_every().as_secs());
            *self.retry_at.lock().unwrap_or_else(|e| e.into_inner()) =
                Some(now + Duration::seconds(delay as i64));
        } else {
            *self.retry_at.lock().unwrap_or_else(|e| e.into_inner()) = None;
            self.offline_streak.store(0, Ordering::Relaxed);
        }
        if failures > 0 {
            format!("{failures} source(s) failed, see log")
        } else if skipped > 0 {
            format!("{skipped} source(s) waiting for network")
        } else {
            "Up to date".to_string()
        }
    }

    /// One schedule for every frontend, whether its UI is open or closed.
    pub fn refresh_every(&self) -> StdDuration {
        let s = self.settings.read().unwrap_or_else(|e| e.into_inner());
        StdDuration::from_secs(state::normalize_refresh_secs(s.refresh_interval_secs))
    }

    fn refresh_due(&self, now: DateTime<Utc>) -> bool {
        if self.refreshing.load(Ordering::Relaxed) {
            return false;
        }
        if let Some(retry) = *self.retry_at.lock().unwrap_or_else(|e| e.into_inner()) {
            return now >= retry;
        }
        let last = *self.last_refresh.lock().unwrap_or_else(|e| e.into_inner());
        last.is_none_or(|t| (now - t).to_std().unwrap_or_default() >= self.refresh_every())
    }

    async fn refresh_scheduled(self: &Arc<Self>) {
        self.last_refresh_from_store();
        if self.refresh_due(Utc::now()) {
            self.refresh().await;
            self.scan_usage().await;
        }
    }

    /// Passive readings carry a placeholder key until a live read ties the instance to an account.
    fn attach_identity(&self, r: &mut crate::model::Reading) {
        if !r.identity.key.starts_with("codex:instance:") {
            return;
        }
        if let Some(key) = self.store.account_for_instance(&r.instance_id) {
            let _ = self.store.forget(&r.identity.key, &r.instance_id);
            if let Some(id) = self.store.identity(&key) {
                r.identity = Identity { rank: 0, ..id };
            }
        }
    }

    pub fn start_instance(&self, id: &str) -> anyhow::Result<()> {
        let inv = self.inventory(false);
        let Some(launcher) = inv.find(id).and_then(|i| i.launcher.clone()) else {
            anyhow::bail!("no launcher for {id}")
        };
        platform::launch(&launcher)
    }

    /// Start an instance, then re-inventory and refresh once it is up.
    pub async fn start_and_refresh(self: &Arc<Self>, id: &str) -> anyhow::Result<()> {
        self.start_instance(id)?;
        self.set_status("Starting instance");
        for _ in 0..20 {
            tokio::time::sleep(StdDuration::from_secs(3)).await;
            let inv = tokio::task::spawn_blocking({
                let core = self.clone();
                move || core.inventory(true)
            })
            .await
            .unwrap_or_default();
            if inv.find(id).is_some_and(|i| i.running) {
                break;
            }
        }
        self.refresh().await;
        Ok(())
    }

    pub fn settings(&self) -> Settings {
        self.settings
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    pub fn set_settings(&self, mut s: Settings) {
        s.refresh_interval_secs = state::normalize_refresh_secs(s.refresh_interval_secs);
        if let Ok(j) = serde_json::to_string(&s) {
            let _ = self.store.kv_set("settings", &j);
        }
        if let Some(r) = s
            .idr_per_usd
            .or_else(|| self.store.kv_get("idr_rate").and_then(|x| x.parse().ok()))
        {
            self.pricing
                .write()
                .unwrap_or_else(|e| e.into_inner())
                .idr_per_usd = r;
        }
        *self.settings.write().unwrap_or_else(|e| e.into_inner()) = s;
        let max_retry = Utc::now() + Duration::seconds(self.refresh_every().as_secs() as i64);
        let mut retry = self.retry_at.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(r) = *retry {
            if r > max_retry {
                *retry = Some(max_retry);
            }
        }
        drop(retry);
        self.publish();
    }

    fn check_alerts(&self) {
        if self.demo {
            return;
        }
        let s = self.tx.borrow().clone();
        let state = state::build(&self.store, &self.inventory(false), &s.settings, Utc::now());
        let enabled = state.settings.notifications;
        let now = Utc::now();
        for a in &state.accounts {
            for w in &a.windows {
                let cycle = w
                    .resets_at
                    .map(|t| t.timestamp().to_string())
                    .unwrap_or_else(|| "none".into());
                if w.used_percent >= 100.0 {
                    self.store.mark_notified(&a.key, &w.label, &cycle, 100);
                }
                if a.freshness != Freshness::Fresh {
                    continue;
                }
                let name = format!("{} {}", a.provider.name(), state::short_title(&a.title));
                if w.used_percent >= 95.0 {
                    let first = self.store.mark_notified(&a.key, &w.label, &cycle, 95);
                    self.store.mark_notified(&a.key, &w.label, &cycle, 80);
                    if first && enabled {
                        (self.notifier)(
                            &name,
                            &format!("{} limit {:.0}% used", w.label, w.used_percent),
                        );
                    }
                } else if w.used_percent >= 80.0
                    && self.store.mark_notified(&a.key, &w.label, &cycle, 80)
                    && enabled
                {
                    (self.notifier)(
                        &name,
                        &format!("{} limit {:.0}% used", w.label, w.used_percent),
                    );
                }
            }
        }
        for (key, window, cycle) in self.store.exhausted_cycles() {
            let Ok(ts) = cycle.parse::<i64>() else {
                continue;
            };
            if now.timestamp() < ts {
                continue;
            }
            if self.store.mark_notified(&key, &window, &cycle, -1) && enabled {
                let title = state
                    .accounts
                    .iter()
                    .find(|a| a.key == key)
                    .map(|a| format!("{} {}", a.provider.name(), state::short_title(&a.title)))
                    .or_else(|| {
                        self.store.identity(&key).map(|i| {
                            format!("{} {}", i.provider.name(), state::short_title(&i.title))
                        })
                    })
                    .unwrap_or(key);
                (self.notifier)(&title, &format!("{window} limit has reset"));
            }
        }
    }

    /// Incremental token scan (blocking work runs off the async runtime).
    pub async fn scan_usage(self: &Arc<Self>) -> crate::usage::ScanStats {
        if self.demo {
            return Default::default();
        }
        let core = self.clone();
        let stats = tokio::task::spawn_blocking(move || {
            let inv = core.inventory(false);
            crate::usage::scan_all(&core.store, &inv)
        })
        .await
        .unwrap_or_default();
        if stats.errors > 0 {
            self.log(&format!("token scan: {} file(s) unreadable", stats.errors));
        }
        *self.last_scan.lock().unwrap_or_else(|e| e.into_inner()) = Some(Utc::now());
        self.publish();
        stats
    }

    /// Refresh the price catalog and IDR rate (the app's only network requests).
    pub async fn refresh_prices(&self) {
        if self.demo {
            return;
        }
        if let Err(e) = Pricing::refresh_catalog(&self.data_dir).await {
            self.log(&format!("price catalog: {e}"));
        }
        if let Ok(rate) = Pricing::fetch_idr_rate().await {
            let _ = self.store.kv_set("idr_rate", &rate.to_string());
        }
        let manual = self.settings().idr_per_usd;
        let idr = manual.or_else(|| self.store.kv_get("idr_rate").and_then(|s| s.parse().ok()));
        *self.pricing.write().unwrap_or_else(|e| e.into_inner()) =
            Pricing::load(&self.data_dir, idr);
    }

    pub fn idr_rate(&self) -> f64 {
        self.pricing
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .idr_per_usd
    }

    pub fn usage_report(&self, range: &str, group: &str, mode: CostMode) -> UsageReport {
        #[cfg(not(test))]
        if !self.demo {
            crate::usage::sync::import_all(&self.store);
        }
        let now = Utc::now();
        let since = now - range_duration(range);
        let pricing = self.pricing.read().unwrap_or_else(|e| e.into_inner());
        let aggs = self.store.usage(since, group).unwrap_or_default();
        let mut rows: Vec<UsageRow> = Vec::new();
        let mut no_price: Vec<String> = Vec::new();
        for a in &aggs {
            let cost = pricing.cost(a, mode);
            if cost.is_none() && mode != CostMode::Tokens && !no_price.contains(&a.model) {
                no_price.push(a.model.clone());
            }
            let label = if group == "provider" {
                Provider::from_id(&a.provider)
                    .map(|p| p.name().to_string())
                    .unwrap_or(a.group.clone())
            } else {
                a.group.clone()
            };
            let row = match rows.iter_mut().find(|r| r.group == label) {
                Some(r) => r,
                None => {
                    rows.push(UsageRow {
                        group: label,
                        provider: a.provider.clone(),
                        input: 0,
                        cache_read: 0,
                        cache_write: 0,
                        output: 0,
                        total: 0,
                        cost: None,
                        partial_price: false,
                    });
                    rows.last_mut().expect("just pushed")
                }
            };
            row.input += a.uncached;
            row.cache_read += a.cached;
            row.cache_write += a.creation;
            row.output += a.output;
            row.total += a.uncached + a.cached + a.creation + a.output;
            match cost {
                Some(c) => row.cost = Some(row.cost.unwrap_or(0.0) + c),
                None => row.partial_price = true,
            }
        }
        rows.sort_by_key(|r| std::cmp::Reverse(r.total));
        let mut total = UsageRow {
            group: "Total".into(),
            provider: String::new(),
            input: 0,
            cache_read: 0,
            cache_write: 0,
            output: 0,
            total: 0,
            cost: None,
            partial_price: false,
        };
        for r in &rows {
            total.input += r.input;
            total.cache_read += r.cache_read;
            total.cache_write += r.cache_write;
            total.output += r.output;
            total.total += r.total;
            if let Some(c) = r.cost {
                total.cost = Some(total.cost.unwrap_or(0.0) + c);
            }
            total.partial_price |= r.partial_price;
        }
        let offset = chrono::Local::now().offset().local_minus_utc() as i64;
        let mut days: Vec<UsageDay> = Vec::new();
        for (day, a) in self.store.usage_daily(since, offset).unwrap_or_default() {
            let tokens = a.uncached + a.cached + a.creation + a.output;
            let cost = pricing.cost(&a, mode);
            match days.last_mut().filter(|d| d.day == day) {
                Some(d) => {
                    d.tokens += tokens;
                    if let Some(c) = cost {
                        d.cost = Some(d.cost.unwrap_or(0.0) + c);
                    }
                }
                None => days.push(UsageDay { day, tokens, cost }),
            }
        }
        no_price.sort();
        UsageReport {
            range: range.into(),
            group: group.into(),
            mode,
            label: ESTIMATE_LABEL,
            rows,
            total,
            days,
            no_price,
            demo: self.demo,
        }
    }

    /// Reload passive Antigravity snapshot files whose modified time changed.
    pub fn refresh_agy_snapshots(&self) {
        if self.demo {
            return;
        }
        let ssh_slugs: HashSet<String> = {
            let inv = self.inventory.read().unwrap_or_else(|e| e.into_inner());
            inv.0
                .instances
                .iter()
                .filter(|i| i.id.starts_with(crate::discovery::AGY_SSH_PREFIX))
                .filter_map(|i| {
                    crate::discovery::agy_ssh_profile(&i.home)
                        .map(|p| crate::limits::agy::profile_slug(&p))
                })
                .collect()
        };
        let mut changed = false;
        for dir in crate::discovery::agy_snapshot_dirs() {
            for inst in crate::discovery::discover_agy_snapshots_in(&dir) {
                let covered_by_ssh = crate::discovery::agy_snapshot_profile(&inst.home)
                    .is_some_and(|p| ssh_slugs.contains(&crate::limits::agy::profile_slug(&p)));
                if covered_by_ssh {
                    continue;
                }
                let Ok(mt) = std::fs::metadata(&inst.home).and_then(|m| m.modified()) else {
                    continue;
                };
                let unchanged = self
                    .snapshot_mtimes
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .get(&inst.home)
                    .is_some_and(|prev| *prev == mt);
                if unchanged {
                    continue;
                }
                match crate::live::read_agy_snapshot(&inst) {
                    InstanceRead::Readings(rs) => {
                        let mut stored = false;
                        for r in rs {
                            if let Err(e) = self.store.put_reading(&r) {
                                self.log(&format!("store {}: {e}", inst.id));
                            } else {
                                stored = true;
                            }
                        }
                        if stored {
                            self.snapshot_mtimes
                                .lock()
                                .unwrap_or_else(|e| e.into_inner())
                                .insert(inst.home, mt);
                            changed = true;
                        }
                    }
                    InstanceRead::Note(n) => self.log(&format!("{}: {n}", inst.id)),
                    InstanceRead::Skipped { reason, .. } => {
                        self.log(&format!("{}: {reason}", inst.id))
                    }
                    InstanceRead::Failed(e) => self.log(&format!("{}: {e}", inst.id)),
                }
            }
        }
        let mut t3_needs_inv = false;
        for inst in crate::discovery::discover_agy_t3_in(&crate::discovery::t3_cache_dir()) {
            let Ok(mt) = std::fs::metadata(&inst.home).and_then(|m| m.modified()) else {
                continue;
            };
            let unchanged = self
                .snapshot_mtimes
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .get(&inst.home)
                .is_some_and(|prev| *prev == mt);
            if unchanged {
                continue;
            }
            match crate::live::read_agy_t3(&inst) {
                InstanceRead::Readings(rs) => {
                    let mut stored = false;
                    for r in rs {
                        if let Err(e) = self.store.put_reading(&r) {
                            self.log(&format!("store {}: {e}", inst.id));
                        } else {
                            stored = true;
                        }
                    }
                    if stored {
                        self.snapshot_mtimes
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .insert(inst.home, mt);
                        let in_inv = self
                            .inventory
                            .read()
                            .unwrap_or_else(|e| e.into_inner())
                            .0
                            .find(&inst.id)
                            .is_some();
                        if !in_inv {
                            t3_needs_inv = true;
                        }
                        changed = true;
                    }
                }
                InstanceRead::Note(n) => self.log(&format!("{}: {n}", inst.id)),
                InstanceRead::Skipped { reason, .. } => {
                    self.log(&format!("{}: {reason}", inst.id))
                }
                InstanceRead::Failed(e) => self.log(&format!("{}: {e}", inst.id)),
            }
        }
        if t3_needs_inv {
            self.inventory(true);
        }
        if changed {
            self.publish();
        }
    }

    /// Limits and tokens refresh together only when the selected interval is due.
    pub fn spawn_scheduler(self: &Arc<Self>) {
        let core = self.clone();
        tokio::spawn(async move {
            let mut ticks = 0u32;
            loop {
                // Reopening the app uses the stored timestamp rather than forcing a refresh.
                core.refresh_scheduled().await;
                if ticks.is_multiple_of(6) && !core.refreshing.load(Ordering::Relaxed) {
                    let c = core.clone();
                    let _ = tokio::task::spawn_blocking(move || c.refresh_agy_snapshots()).await;
                }
                if ticks.is_multiple_of(3) {
                    // Keeps "2m ago", "next in 3m" and reset flags current.
                    core.publish();
                }
                tokio::time::sleep(StdDuration::from_secs(5)).await;
                ticks = ticks.wrapping_add(1);
            }
        });
        let core = self.clone();
        tokio::spawn(async move {
            loop {
                let c = core.clone();
                let _ = tokio::task::spawn_blocking(move || c.inventory(true)).await;
                core.publish();
                tokio::time::sleep(INVENTORY_EVERY).await;
            }
        });
        let core = self.clone();
        tokio::spawn(async move {
            loop {
                core.refresh_prices().await;
                tokio::time::sleep(PRICES_EVERY).await;
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_core(name: &str) -> Arc<Core> {
        let dir = std::env::temp_dir().join(format!("ut-refresh-{}-{name}", std::process::id()));
        let core = Core::new(CoreOptions {
            data_dir: dir,
            notifier: Some(Arc::new(|_, _| {})),
            demo: false,
        })
        .unwrap();
        // An explicitly empty inventory keeps scheduler tests away from real clients.
        *core.inventory.write().unwrap() = (Inventory::default(), Some(Instant::now()));
        core
    }

    #[test]
    fn refresh_deadlines_follow_last_completion_and_interval_changes() {
        let core = test_core("deadlines");
        let last = Utc::now();
        *core.last_refresh.lock().unwrap() = Some(last);
        for secs in state::REFRESH_CHOICES {
            let mut settings = core.settings();
            settings.refresh_interval_secs = secs;
            core.set_settings(settings);
            assert!(!core.refresh_due(last + Duration::seconds(secs as i64 - 1)));
            assert!(core.refresh_due(last + Duration::seconds(secs as i64)));
            assert_eq!(
                core.state().next_refresh,
                Some(last + Duration::seconds(secs as i64))
            );
        }
        core.refreshing.store(true, Ordering::Relaxed);
        assert!(!core.refresh_due(last + Duration::hours(4)));
        core.refreshing.store(false, Ordering::Relaxed);
        *core.last_refresh.lock().unwrap() = None;
        assert!(core.refresh_due(last));
        let dir = core.data_dir.clone();
        drop(core);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[tokio::test]
    async fn startup_uses_cached_timestamp_and_manual_refresh_resets_the_schedule() {
        let core = test_core("startup");
        let recent = Utc::now() - Duration::minutes(20);
        core.store
            .kv_set("last_refresh", &recent.to_rfc3339())
            .unwrap();
        core.refresh_scheduled().await;
        assert_eq!(*core.last_refresh.lock().unwrap(), Some(recent));
        assert!(core.last_scan.lock().unwrap().is_none());

        // A manual request runs even before the scheduled deadline.
        core.refresh().await;
        let completed = core.state().last_refresh.unwrap();
        assert!(completed > recent);
        assert_eq!(
            core.state().next_refresh,
            Some(completed + Duration::hours(1))
        );
        core.refresh_scheduled().await;
        assert_eq!(core.state().last_refresh, Some(completed));

        // Another process's completed refresh postpones this instance's deadline too.
        let external = completed + Duration::seconds(1);
        core.store
            .kv_set("last_refresh", &external.to_rfc3339())
            .unwrap();
        core.refresh_scheduled().await;
        assert_eq!(*core.last_refresh.lock().unwrap(), Some(external));

        let old = Utc::now() - Duration::hours(2);
        core.store
            .kv_set("last_refresh", &old.to_rfc3339())
            .unwrap();
        core.refresh_scheduled().await;
        assert!(core.state().last_refresh.unwrap() > old);
        assert!(core.state().last_scan.is_some());
        let dir = core.data_dir.clone();
        drop(core);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn skipped_refresh_schedules_retry_without_faking_up_to_date() {
        let core = test_core("skipped");
        let prev = Utc::now() - Duration::minutes(40);
        *core.last_refresh.lock().unwrap() = Some(prev);

        // Wake skip: keeps old last_refresh and schedules retry right after grace period.
        let t0 = Utc::now();
        let status = core.finish_refresh_outcome(t0, 0, 2, 0, Some((85, false)));
        assert_eq!(status, "2 source(s) waiting for network");
        assert_eq!(*core.last_refresh.lock().unwrap(), Some(prev));
        assert!(!core.refresh_due(t0 + Duration::seconds(84)));
        assert!(core.refresh_due(t0 + Duration::seconds(85)));

        // Offline skip backs off 30s -> 60s -> 120s (capped by refresh_every).
        let status = core.finish_refresh_outcome(t0, 0, 1, 0, Some((30, true)));
        assert_eq!(status, "1 source(s) waiting for network");
        assert!(!core.refresh_due(t0 + Duration::seconds(29)));
        assert!(core.refresh_due(t0 + Duration::seconds(30)));

        core.finish_refresh_outcome(t0, 0, 1, 0, Some((30, true)));
        assert!(!core.refresh_due(t0 + Duration::seconds(59)));
        assert!(core.refresh_due(t0 + Duration::seconds(60)));

        // A clean refresh clears retry_at and updates last_refresh.
        let t1 = t0 + Duration::seconds(65);
        let status = core.finish_refresh_outcome(t1, 2, 0, 0, None);
        assert_eq!(status, "Up to date");
        assert_eq!(*core.last_refresh.lock().unwrap(), Some(t1));
        assert!(core.retry_at.lock().unwrap().is_none());
        assert!(!core.refresh_due(t1 + Duration::minutes(30)));

        let dir = core.data_dir.clone();
        drop(core);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
