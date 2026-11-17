//! `usagetray-core` for Swift, through UniFFI.
//!
//! A thin layer: [`UsageCore`] owns a `Core` and the tokio runtime it runs on,
//! and the records below mirror `StateDto` field for field, so Swift gets typed
//! structs and `Date`s instead of JSON. Core itself knows nothing about UniFFI.
//!
//! Everything the app hears from core arrives through one [`CoreObserver`]:
//! `on_state` on every state change and `notify` for limit alerts. Both are
//! called on a tokio worker thread, never the main thread.

use std::path::PathBuf;
use std::sync::Arc;
use std::time::SystemTime;

use chrono::{DateTime, Utc};
use usagetray_core::core::{Core, CoreOptions, Notifier};

uniffi::setup_scaffolding!();

mod records;

pub use records::*;

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum CoreError {
    #[error("{0}")]
    Failed(String),
}

impl From<anyhow::Error> for CoreError {
    fn from(e: anyhow::Error) -> Self {
        // `{:#}` keeps the context chain, which is what says which file was wrong.
        CoreError::Failed(format!("{e:#}"))
    }
}

/// What core tells the app. Implemented in Swift.
#[uniffi::export(with_foreign)]
pub trait CoreObserver: Send + Sync {
    /// The state changed. Called on a background thread.
    fn on_state(&self, state: CoreState);
    /// A limit crossed 80% or 95%, or reset. Called on a background thread.
    fn notify(&self, title: String, body: String);
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct CoreConfig {
    /// `None` uses the platform default (`~/Library/Application Support/UsageTray`).
    pub data_dir: Option<String>,
    /// Seeded demo data in an in-memory store; touches nothing on disk.
    pub demo: bool,
}

#[derive(uniffi::Object)]
pub struct UsageCore {
    core: Arc<Core>,
    rt: Option<tokio::runtime::Runtime>,
}

impl UsageCore {
    fn rt(&self) -> &tokio::runtime::Runtime {
        self.rt.as_ref().expect("runtime lives until drop")
    }
}

#[uniffi::export]
impl UsageCore {
    /// Opens the store and publishes the cached state once; nothing is probed
    /// until [`Self::start_scheduler`] or [`Self::refresh`].
    #[uniffi::constructor]
    pub fn new(
        config: CoreConfig,
        observer: Arc<dyn CoreObserver>,
    ) -> Result<Arc<Self>, CoreError> {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("usagetray-core")
            .enable_all()
            .build()
            .map_err(anyhow::Error::from)?;
        let notifier: Notifier = {
            let observer = observer.clone();
            Arc::new(move |title: &str, body: &str| observer.notify(title.into(), body.into()))
        };
        let mut opts = CoreOptions {
            notifier: Some(notifier),
            demo: config.demo,
            ..Default::default()
        };
        if let Some(dir) = config.data_dir {
            opts.data_dir = PathBuf::from(dir);
        }
        let core = Core::new(opts)?;
        // Forward every published state. `changed` also wakes for the value
        // current at subscribe time, so the app gets a first state without asking.
        let mut rx = core.subscribe();
        rx.mark_changed();
        rt.spawn(async move {
            while rx.changed().await.is_ok() {
                let state = CoreState::from(&*rx.borrow_and_update());
                observer.on_state(state);
            }
        });
        Ok(Arc::new(UsageCore { core, rt: Some(rt) }))
    }

    /// The latest state, without waiting for the observer.
    pub fn state(&self) -> CoreState {
        CoreState::from(&self.core.state())
    }

    /// Runs refreshes on the selected interval and rescans for sources every
    /// 30 minutes, until this object is dropped.
    pub fn start_scheduler(&self) {
        let _guard = self.rt().enter();
        self.core.spawn_scheduler();
    }

    /// Probes every source now. Returns once the refresh has finished; a
    /// refresh already running makes this return at once.
    pub async fn refresh(&self) {
        let core = self.core.clone();
        let _ = self.rt().spawn(async move { core.refresh().await }).await;
    }

    /// Starts a stopped instance, then refreshes.
    pub async fn start_instance(&self, id: String) -> Result<(), CoreError> {
        let core = self.core.clone();
        self.rt()
            .spawn(async move { core.start_and_refresh(&id).await })
            .await
            .map_err(|e| CoreError::Failed(e.to_string()))?
            .map_err(CoreError::from)
    }

    /// Re-check global rule symlinks immediately.
    pub fn refresh_rules(&self) {
        self.core.refresh_rules();
    }

    pub fn settings(&self) -> CoreSettings {
        CoreSettings::from(&self.core.settings())
    }

    /// Saves the settings and publishes. Account profiles come from
    /// `profiles.json` and are kept as they are.
    pub fn set_settings(&self, settings: CoreSettings) {
        let mut s = self.core.settings();
        settings.apply_to(&mut s);
        self.core.set_settings(s);
    }

    /// Rupiah per US dollar in effect: the manual rate if one is set, else
    /// the fetched one, else core's default.
    pub fn idr_rate(&self) -> f64 {
        self.core.idr_rate()
    }

    /// Token usage and estimated cost. `range` is `24h`, `7d`, `30d` or `90d`;
    /// `group` is `provider`, `model` or `agent`. Reads the database, so call
    /// it off the main thread.
    pub fn usage_report(&self, range: String, group: String, mode: CostMode) -> UsageReport {
        UsageReport::from(&self.core.usage_report(&range, &group, mode.into()))
    }
}

/// The refresh intervals Settings offers, in seconds, shortest first.
#[uniffi::export]
pub fn refresh_choices() -> Vec<u64> {
    usagetray_core::state::REFRESH_CHOICES.to_vec()
}

/// `12k`, `3.4M`: tokens as every UsageTray app writes them.
#[uniffi::export]
pub fn format_tokens(tokens: i64) -> String {
    usagetray_core::fmt::tokens(tokens)
}

/// `$1.23`, `Rp20.350`, `1.5 cr`; empty in tokens-only mode.
#[uniffi::export]
pub fn format_cost(value: f64, mode: CostMode) -> String {
    usagetray_core::pricing::format_cost(value, mode.into())
}

impl Drop for UsageCore {
    fn drop(&mut self) {
        // The last reference can go away on a runtime thread (inside a
        // callback), where a blocking shutdown would panic.
        if let Some(rt) = self.rt.take() {
            rt.shutdown_background();
        }
    }
}

pub(crate) fn time(t: DateTime<Utc>) -> SystemTime {
    t.into()
}

pub(crate) fn opt_time(t: Option<DateTime<Utc>>) -> Option<SystemTime> {
    t.map(time)
}
