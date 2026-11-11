use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Provider {
    Claude,
    Codex,
    Antigravity,
    /// One xAI plan quota shared by Grok Bot, Cursor and the Grok CLI.
    Grok,
}

impl Provider {
    pub const ALL: [Provider; 4] = [
        Provider::Claude,
        Provider::Codex,
        Provider::Antigravity,
        Provider::Grok,
    ];

    pub fn name(self) -> &'static str {
        match self {
            Provider::Claude => "Claude",
            Provider::Codex => "Codex",
            Provider::Antigravity => "Antigravity",
            Provider::Grok => "Grok",
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            Provider::Claude => "claude",
            Provider::Codex => "codex",
            Provider::Antigravity => "antigravity",
            Provider::Grok => "grok",
        }
    }

    pub fn from_id(s: &str) -> Option<Self> {
        // Earlier builds stored the shared Grok pool's sources as separate providers.
        if matches!(s, "cursor" | "grokbot") {
            return Some(Provider::Grok);
        }
        Provider::ALL.into_iter().find(|p| p.id() == s)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WindowKind {
    FiveHour,
    Weekly,
    WeeklyScoped,
    Monthly,
    Other,
}

impl WindowKind {
    /// Windows that get pace estimates and drive the "lowest left" indicator first.
    pub fn is_primary(self) -> bool {
        matches!(self, WindowKind::FiveHour | WindowKind::Weekly)
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct LimitWindow {
    pub label: String,
    pub kind: WindowKind,
    pub used_percent: f64,
    pub resets_at: Option<DateTime<Utc>>,
    pub window_mins: Option<i64>,
}

impl LimitWindow {
    pub fn new(label: impl Into<String>, kind: WindowKind, used: f64) -> Self {
        LimitWindow {
            label: label.into(),
            kind,
            used_percent: used.clamp(0.0, 100.0),
            resets_at: None,
            window_mins: None,
        }
    }

    pub fn resets(mut self, at: Option<DateTime<Utc>>) -> Self {
        self.resets_at = at;
        self
    }

    pub fn mins(mut self, mins: Option<i64>) -> Self {
        self.window_mins = mins;
        self
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Extra {
    pub label: String,
    pub detail: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reset: Option<ResetGrant>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ResetGrant {
    pub count: u64,
    pub starts_at: Option<DateTime<Utc>>,
    pub expires_at: Option<DateTime<Utc>>,
    #[serde(default)]
    pub no_expiry: bool,
    pub paused: bool,
    pub usable_now: bool,
}

impl Extra {
    pub fn new(label: impl Into<String>, detail: impl Into<String>) -> Self {
        Extra {
            label: label.into(),
            detail: detail.into(),
            reset: None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Identity {
    pub key: String,
    pub provider: Provider,
    pub title: String,
    pub subtitle: Option<String>,
    /// Higher wins when several instances describe the same account.
    pub rank: u8,
}

/// One observation of an account's limits from one instance.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Reading {
    pub identity: Identity,
    pub instance_id: String,
    pub live: bool,
    pub observed_at: DateTime<Utc>,
    pub windows: Vec<LimitWindow>,
    pub extras: Vec<Extra>,
    pub note: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InstanceKind {
    Cli,
    Desktop,
    Wsl,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Launcher {
    /// `open -a <app>` on macOS.
    MacApp { app: String },
    /// Run a program with arguments.
    Command { program: String, args: Vec<String> },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Instance {
    pub id: String,
    pub provider: Provider,
    pub kind: InstanceKind,
    pub label: String,
    pub home: std::path::PathBuf,
    pub bin: Option<std::path::PathBuf>,
    pub launcher: Option<Launcher>,
    pub running: bool,
    /// Why this instance cannot be read, if it cannot.
    pub problem: Option<String>,
    /// Set when the instance lives in a WSL distro; probes then run through `wsl.exe`.
    #[serde(default)]
    pub wsl: Option<WslTarget>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WslTarget {
    pub distro: String,
    /// Config dir as a Linux path inside the distro.
    pub home: String,
}

/// One token-usage record parsed from a local transcript.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct UsageRecord {
    pub key: String,
    pub provider: String,
    pub model: String,
    pub ts_ms: i64,
    pub uncached: i64,
    pub cached: i64,
    pub creation: i64,
    pub output: i64,
    pub reasoning: i64,
}

impl UsageRecord {
    pub fn total(&self) -> i64 {
        self.uncached + self.cached + self.creation + self.output
    }
}
