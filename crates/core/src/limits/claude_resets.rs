//! Read-only reset status using the same profile login as the Claude CLI probe.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::model::{Extra, Instance};
use crate::probe::{run_capture, ProbeCmd};

const STATUS_URL: &str = "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1";

/// How long to leave the endpoint alone after a 429 without `Retry-After`.
const BACKOFF: Duration = Duration::from_secs(15 * 60);

#[derive(Default)]
struct Cached {
    body: Option<Value>,
    blocked_until: Option<Instant>,
    /// 429s in a row; each doubles the wait, up to an hour.
    strikes: u32,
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
}

fn saved_path() -> PathBuf {
    crate::platform::data_dir().join("claude-resets.json")
}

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
                },
            )
        })
        .collect();
    let Ok(raw) = serde_json::to_vec_pretty(&saved) else {
        return;
    };
    let path = saved_path();
    let tmp = path.with_extension("json.tmp");
    if std::fs::write(&tmp, raw).is_ok() {
        let _ = std::fs::rename(&tmp, &path);
    }
}

fn with_cache<T>(inst: &Instance, f: impl FnOnce(&mut Cached) -> T) -> T {
    let mut g = CACHE.lock().unwrap_or_else(|e| e.into_inner());
    f(g.get_or_insert_with(load_saved)
        .entry(inst.home.clone())
        .or_default())
}

/// Like `with_cache`, then writes the cache to disk.
fn update_cache(inst: &Instance, f: impl FnOnce(&mut Cached)) {
    let mut g = CACHE.lock().unwrap_or_else(|e| e.into_inner());
    let all = g.get_or_insert_with(load_saved);
    f(all.entry(inst.home.clone()).or_default());
    store_saved(all);
}

/// True while the endpoint answered 429 and its wait has not passed. The CLI's
/// `get_usage` reads the same endpoint, so the probe skips it too.
pub fn blocked(inst: &Instance) -> bool {
    with_cache(inst, |c| {
        c.blocked_until.is_some_and(|t| t > Instant::now())
    })
}

/// Reset grants from the usage endpoint. While the endpoint is unavailable, the grants
/// from its last good answer that have not expired yet.
pub async fn read(inst: &Instance) -> Result<Vec<Extra>, &'static str> {
    let body = match fetch(inst).await {
        Ok(b) => b,
        Err(e) => {
            let cached = with_cache(inst, |c| c.body.clone()).ok_or(e)?;
            let now = chrono::Utc::now();
            return resets(&cached).map(|v| {
                v.into_iter()
                    .filter(|x| {
                        x.reset
                            .as_ref()
                            .is_some_and(|r| r.expires_at.is_none_or(|t| t > now))
                    })
                    .collect()
            });
        }
    };
    resets(&body)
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

/// The whole usage endpoint body: the plan windows (`five_hour`, `seven_day`, ...) and
/// `cedar_ember`. The CLI refreshes its own login before this runs. Never refresh or
/// write credentials here.
pub async fn fetch(inst: &Instance) -> Result<Value, &'static str> {
    if blocked(inst) {
        return Err("rate limited");
    }
    let credentials = credentials(inst).await.ok_or("login unavailable")?;
    let oauth = credentials
        .get("claudeAiOauth")
        .ok_or("login unavailable")?;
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
                let ours = BACKOFF * 2u32.pow(c.strikes.min(2));
                c.strikes = c.strikes.saturating_add(1);
                let wait = hinted.max(ours).min(Duration::from_secs(3600));
                c.blocked_until = Some(Instant::now() + wait);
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
    Ok(body)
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
