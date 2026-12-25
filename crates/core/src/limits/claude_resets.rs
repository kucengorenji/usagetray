//! Read-only reset status using the same profile login as the Claude CLI probe.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::model::{Extra, Instance};
use crate::probe::{run_capture, ProbeCmd};

const STATUS_URL: &str = "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1";

/// How long to leave the endpoint alone after a 429 without `Retry-After`.
const BACKOFF: Duration = Duration::from_secs(15 * 60);

/// Longest wait of our own after repeated 429s.
const MAX_BACKOFF: Duration = Duration::from_secs(4 * 3600);

/// Added to every wait: asking again right as `Retry-After` ends gets another 429.
const BACKOFF_MARGIN: Duration = Duration::from_secs(2 * 60);

/// Least time between two reads of one login. The endpoint allows about one request per
/// 15 minutes; the 5-minute refresh used to run into its 429 every time.
const MIN_GAP_MINS: i64 = 14;

/// The wait after a 429: the server's hint or 15 min doubled per strike, up to 4 h.
fn backoff(strikes: u32, hinted: Duration) -> Duration {
    let ours = (BACKOFF * 2u32.pow(strikes.min(4))).min(MAX_BACKOFF);
    // A bogus hint must not silence the profile for days.
    ours.max(hinted.min(MAX_BACKOFF)) + BACKOFF_MARGIN
}

#[derive(Default)]
struct Cached {
    body: Option<Value>,
    blocked_until: Option<Instant>,
    /// 429s in a row; each doubles the wait.
    strikes: u32,
    /// When the endpoint was last asked, by any UsageTray process.
    asked_at: Option<chrono::DateTime<chrono::Utc>>,
}

/// Per profile: the last good body and the 429 backoff. The endpoint's rate limit is
/// shared with every Claude client on the login, so a probe must not add to it.
static CACHE: Mutex<Option<HashMap<PathBuf, Cached>>> = Mutex::new(None);

/// What survives a restart, per profile: the reset-grant status from the last good answer
/// (`cedar_ember` only, never the windows or any credential) and the end of the 429 wait.
/// Without it a signed-out or rate-limited CLI loses its grants at every app restart and
/// every one-shot `usagetray --json`, and each run asks the endpoint again.
#[derive(Default, serde::Serialize, serde::Deserialize)]
struct Saved {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cedar_ember: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    blocked_until: Option<chrono::DateTime<chrono::Utc>>,
    #[serde(default)]
    strikes: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    asked_at: Option<chrono::DateTime<chrono::Utc>>,
}

fn saved_path() -> PathBuf {
    crate::platform::data_dir().join("claude-resets.json")
}

fn lock_path() -> PathBuf {
    crate::platform::data_dir().join("claude-resets.lock")
}

/// Serializes read-modify-write across UsageTray processes (notch app, TUI).
fn with_file_lock<T>(f: impl FnOnce() -> T) -> T {
    let lock = std::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(lock_path());
    if let Ok(file) = lock {
        let _ = file.lock();
        let out = f();
        let _ = file.unlock();
        out
    } else {
        f()
    }
}

static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

fn load_saved() -> HashMap<PathBuf, Cached> {
    let Ok(raw) = std::fs::read(saved_path()) else {
        return HashMap::new();
    };
    let saved: HashMap<PathBuf, Saved> = serde_json::from_slice(&raw).unwrap_or_default();
    let now = chrono::Utc::now();
    saved
        .into_iter()
        .map(|(home, s)| {
            let blocked_until = s
                .blocked_until
                .and_then(|t| (t - now).to_std().ok())
                .map(|left| Instant::now() + left);
            let body = s
                .cedar_ember
                .map(|c| serde_json::json!({ "cedar_ember": c }));
            (
                home,
                Cached {
                    body,
                    blocked_until,
                    strikes: s.strikes,
                    asked_at: s.asked_at,
                },
            )
        })
        .collect()
}

fn store_saved(all: &HashMap<PathBuf, Cached>) {
    let now = Instant::now();
    let wall = chrono::Utc::now();
    let saved: HashMap<&PathBuf, Saved> = all
        .iter()
        .map(|(home, c)| {
            (
                home,
                Saved {
                    cedar_ember: c.body.as_ref().and_then(|b| b.get("cedar_ember")).cloned(),
                    blocked_until: c
                        .blocked_until
                        .and_then(|t| t.checked_duration_since(now))
                        .and_then(|left| chrono::Duration::from_std(left).ok())
                        .map(|left| wall + left),
                    strikes: c.strikes,
                    asked_at: c.asked_at,
                },
            )
        })
        .collect();
    let Ok(raw) = serde_json::to_vec_pretty(&saved) else {
        return;
    };
    let path = saved_path();
    let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let tmp = path.with_extension(format!("json.{}.{seq}.tmp", std::process::id()));
    if std::fs::write(&tmp, raw).is_ok() {
        let _ = std::fs::rename(&tmp, &path);
    }
}

/// Takes over what another UsageTray process (notch app, TUI) saved since: every change
/// is written to disk, so the file is at least as new as this process's copy.
fn adopt(all: &mut HashMap<PathBuf, Cached>, saved: HashMap<PathBuf, Cached>) {
    for (home, s) in saved {
        let c = all.entry(home).or_default();
        c.blocked_until = s.blocked_until;
        c.strikes = s.strikes;
        c.asked_at = s.asked_at;
        if s.body.is_some() {
            c.body = s.body;
        }
    }
}

fn with_cache<T>(inst: &Instance, f: impl FnOnce(&mut Cached) -> T) -> T {
    let mut g = CACHE.lock().unwrap_or_else(|e| e.into_inner());
    let all = g.get_or_insert_with(HashMap::new);
    adopt(all, load_saved());
    f(all.entry(inst.home.clone()).or_default())
}

/// Like `with_cache`, then writes the cache to disk.
fn update_cache(inst: &Instance, f: impl FnOnce(&mut Cached)) {
    let mut g = CACHE.lock().unwrap_or_else(|e| e.into_inner());
    let all = g.get_or_insert_with(HashMap::new);
    with_file_lock(|| {
        adopt(all, load_saved());
        f(all.entry(inst.home.clone()).or_default());
        store_saved(all);
    });
}

/// Time left while the endpoint answered 429 and its wait has not passed. The CLI's
/// `get_usage` reads the same endpoint, so the probe skips it too.
pub fn blocked(inst: &Instance) -> Option<Duration> {
    with_cache(inst, |c| {
        c.blocked_until
            .and_then(|t| t.checked_duration_since(Instant::now()))
            .filter(|left| !left.is_zero())
    })
}

fn asked_recently(
    asked_at: Option<chrono::DateTime<chrono::Utc>>,
    now: chrono::DateTime<chrono::Utc>,
) -> bool {
    // A time in the future is a changed clock, not a recent read.
    asked_at.is_some_and(|t| t <= now && now - t < chrono::Duration::minutes(MIN_GAP_MINS))
}

/// Reserves this login's next read. False while the last one is too recent.
pub fn claim(inst: &Instance) -> bool {
    let now = chrono::Utc::now();
    let mut ok = false;
    update_cache(inst, |c| {
        ok = !asked_recently(c.asked_at, now);
        if ok {
            c.asked_at = Some(now);
        }
    });
    ok
}

/// Gives the reservation back when nothing reached the endpoint (no network).
pub fn release(inst: &Instance) {
    update_cache(inst, |c| c.asked_at = None);
}

/// The unexpired reset grants from the endpoint's last good answer. Asks nothing.
pub fn known_resets(inst: &Instance) -> Vec<Extra> {
    let now = chrono::Utc::now();
    let Some(body) = with_cache(inst, |c| c.body.clone()) else {
        return Vec::new();
    };
    resets(&body)
        .unwrap_or_default()
        .into_iter()
        .filter(|x| {
            x.reset
                .as_ref()
                .is_some_and(|r| r.expires_at.is_none_or(|t| t > now))
        })
        .collect()
}

fn resets(body: &Value) -> Result<Vec<Extra>, &'static str> {
    let status = body
        .get("cedar_ember")
        .filter(|v| v.is_object())
        .ok_or("status unavailable")?;
    if matches!(
        status.get("ineligible_reason").and_then(Value::as_str),
        Some("unavailable" | "surface" | "cli_version")
    ) {
        return Err("status unavailable");
    }
    Ok(super::claude::parse_resets(status))
}

/// The endpoint's answer and the login's plan name.
pub struct Usage {
    pub body: Value,
    pub plan: Option<String>,
}

fn expired(oauth: &Value, now_ms: i64) -> bool {
    oauth
        .get("expiresAt")
        .and_then(Value::as_i64)
        .is_some_and(|t| t <= now_ms + 60_000)
}

/// The whole usage endpoint body: the plan windows (`five_hour`, `seven_day`, ...) and
/// `cedar_ember`, in one request. An expired login is an error, for the CLI to refresh.
/// Never refresh or write credentials here.
pub async fn fetch(inst: &Instance) -> Result<Usage, &'static str> {
    if blocked(inst).is_some() {
        return Err("rate limited");
    }
    let credentials = credentials(inst).await.ok_or("login unavailable")?;
    let oauth = credentials
        .get("claudeAiOauth")
        .ok_or("login unavailable")?;
    if expired(oauth, chrono::Utc::now().timestamp_millis()) {
        return Err("login expired");
    }
    let plan = crate::util::str_of(oauth, "subscriptionType");
    let token = oauth
        .get("accessToken")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or("login unavailable")?;
    let version_cmd = ProbeCmd::new(inst.bin.as_ref().ok_or("CLI unavailable")?, &["--version"]);
    let version_output = run_capture(version_cmd, Duration::from_secs(5))
        .await
        .map_err(|_| "CLI version unavailable")?;
    let version = version_output
        .split_whitespace()
        .next()
        .filter(|v| !v.is_empty() && v.bytes().all(|c| c.is_ascii_digit() || c == b'.'))
        .ok_or("CLI version unavailable")?;
    let _ = rustls::crypto::ring::default_provider().install_default();
    // Do not forward authorization through redirects, including to another API host.
    let client = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(12))
        .build()
        .map_err(|_| "connection unavailable")?;
    let response = client
        .get(STATUS_URL)
        .bearer_auth(token)
        .header("anthropic-beta", "oauth-2025-04-20")
        .header("x-app", "cli")
        // This endpoint selects its response by CLI version and surface.
        .header(
            reqwest::header::USER_AGENT,
            format!(
                "claude-cli/{version} (external, cli) usagetray/{}",
                env!("CARGO_PKG_VERSION")
            ),
        )
        .send()
        .await
        .map_err(|_| "connection unavailable")?;
    match response.status().as_u16() {
        200..=299 => {}
        401 | 403 => return Err("login rejected"),
        429 => {
            let hinted = response
                .headers()
                .get(reqwest::header::RETRY_AFTER)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.trim().parse::<u64>().ok())
                .map(Duration::from_secs)
                .unwrap_or_default();
            update_cache(inst, |c| {
                c.blocked_until = Some(Instant::now() + backoff(c.strikes, hinted));
                c.strikes = c.strikes.saturating_add(1);
            });
            return Err("rate limited");
        }
        _ => return Err("status unavailable"),
    }
    let body: Value = response.json().await.map_err(|_| "invalid response")?;
    update_cache(inst, |c| {
        c.body = Some(body.clone());
        c.blocked_until = None;
        c.strikes = 0;
    });
    Ok(Usage { body, plan })
}

async fn credentials(inst: &Instance) -> Option<Value> {
    #[cfg(target_os = "macos")]
    {
        use sha2::{Digest, Sha256};
        let suffix = if crate::discovery::is_default_claude_dir(&inst.home) {
            String::new()
        } else {
            format!(
                "-{:x}",
                Sha256::digest(inst.home.to_string_lossy().as_bytes())
            )[..9]
                .to_string()
        };
        // Current and older Claude versions use different service names.
        for base in ["Claude Code", "Claude Code-credentials"] {
            let service = format!("{base}{suffix}");
            let user = std::env::var("USER").ok()?;
            let cmd = ProbeCmd::new(
                "/usr/bin/security",
                &["find-generic-password", "-a", &user, "-w", "-s", &service],
            );
            if let Ok(raw) = run_capture(cmd, Duration::from_secs(3)).await {
                if let Ok(v) = serde_json::from_str::<Value>(raw.trim()) {
                    if v.get("claudeAiOauth").is_some() {
                        return Some(v);
                    }
                }
            }
        }
    }
    let path = inst.home.join(".credentials.json");
    tokio::task::spawn_blocking(move || {
        let raw = std::fs::read(path).ok()?;
        serde_json::from_slice(&raw).ok()
    })
    .await
    .ok()
    .flatten()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backoff_outlasts_the_hint_and_keeps_growing() {
        let mins = |m: u64| Duration::from_secs(m * 60);
        assert_eq!(backoff(0, Duration::ZERO), mins(17));
        assert_eq!(backoff(0, mins(60)), mins(62));
        assert_eq!(backoff(3, mins(60)), mins(122));
        assert_eq!(backoff(50, mins(60)), mins(242));
        assert_eq!(backoff(0, mins(60 * 24 * 30)), mins(242));
    }

    #[test]
    fn adopts_a_block_saved_by_another_process() {
        let home = PathBuf::from("/p");
        let body = serde_json::json!({"cedar_ember": {}, "five_hour": {}});
        let mut all = HashMap::from([(
            home.clone(),
            Cached {
                body: Some(body.clone()),
                ..Default::default()
            },
        )]);
        let until = Instant::now() + BACKOFF;
        let saved = HashMap::from([(
            home.clone(),
            Cached {
                blocked_until: Some(until),
                strikes: 2,
                ..Default::default()
            },
        )]);
        adopt(&mut all, saved);
        let c = &all[&home];
        assert_eq!(c.blocked_until, Some(until));
        assert_eq!(c.strikes, 2);
        assert_eq!(c.body, Some(body));
    }

    #[test]
    fn spaces_reads_and_spots_an_expired_login() {
        let now = chrono::Utc::now();
        let ago = |m| Some(now - chrono::Duration::minutes(m));
        assert!(!asked_recently(None, now));
        assert!(asked_recently(ago(10), now));
        assert!(!asked_recently(ago(15), now));
        assert!(!asked_recently(ago(-5), now));
        assert!(expired(&serde_json::json!({"expiresAt": 1_000}), 1_000));
        assert!(!expired(&serde_json::json!({"expiresAt": 100_000}), 1_000));
        assert!(!expired(&serde_json::json!({}), 1_000));
    }
}
