//! Read limits from one instance: live probes for CLIs, passive files otherwise.

use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::Duration;

use chrono::Utc;
use serde_json::{json, Value};

use crate::discovery::{is_default_claude_dir, read_claude_account};
use crate::limits::{agy, claude, codex, grok};
use crate::model::{Identity, Instance, InstanceKind, Provider, Reading};
use crate::probe::{jsonl_exchange, run_capture_until_diagnostic, ProbeCmd};

pub const CLIENT_VERSION: &str = env!("CARGO_PKG_VERSION");

/// Outcome of reading one instance.
#[derive(Debug)]
pub enum InstanceRead {
    Readings(Vec<Reading>),
    /// Instance is reachable but has nothing to show (with the reason).
    Note(String),
    Failed(String),
}

/// The CLI's own path.
fn probe_cmd(inst: &Instance, args: &[&str]) -> Option<ProbeCmd> {
    inst.bin.clone().map(|b| ProbeCmd::new(b, args))
}

fn config_home(inst: &Instance) -> String {
    inst.home.display().to_string()
}

pub async fn read_claude_cli(inst: &Instance) -> InstanceRead {
    const ARGS: &[&str] = &[
        "--output-format",
        "stream-json",
        "--verbose",
        "--input-format",
        "stream-json",
        "--strict-mcp-config",
        "--no-session-persistence",
        "--setting-sources",
        "",
        "--no-chrome",
        "--disable-slash-commands",
    ];
    if crate::limits::claude_resets::blocked(inst) {
        // Keep the last snapshot and let the shared rate limit recover.
        return InstanceRead::Failed("claude: usage endpoint rate limited, waiting".into());
    }
    let Some(mut cmd) = probe_cmd(inst, ARGS) else {
        return InstanceRead::Failed("claude CLI not found".into());
    };
    // CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC must stay unset: with it, get_usage
    // returns `rate_limits: null`. Also strip API keys inherited from a project shell so
    // the probe reads the profile's signed-in subscription rather than an API-key login.
    cmd = cmd
        .env("DISABLE_AUTOUPDATER", "1")
        .env_remove("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC")
        .env_remove("ANTHROPIC_API_KEY")
        .env_remove("CLAUDE_CODE_OAUTH_TOKEN");
    if !is_default_claude_dir(&inst.home) {
        cmd = cmd.env("CLAUDE_CONFIG_DIR", config_home(inst));
    } else {
        // An inherited value would point the probe at another account.
        cmd = cmd.env_remove("CLAUDE_CONFIG_DIR");
    }
    let lines = [
        json!({"type":"control_request","request_id":"init","request":{"subtype":"initialize"}})
            .to_string(),
        json!({"type":"control_request","request_id":"usage","request":{"subtype":"get_usage"}})
            .to_string(),
    ];
    let res = jsonl_exchange(
        cmd,
        &lines,
        Duration::from_secs(45),
        |v| v.get("type").and_then(Value::as_str) == Some("control_response"),
        |got| got.iter().any(|v| response_id(v) == Some("usage")),
    )
    .await;
    let got = match res {
        Ok(g) => g,
        Err(e) => return InstanceRead::Failed(format!("claude: {e}")),
    };
    let find = |id: &str| {
        got.iter()
            .find(|v| response_id(v) == Some(id))
            .and_then(|v| v.get("response"))
    };
    let Some(usage) = find("usage") else {
        return InstanceRead::Failed("claude: no get_usage response".into());
    };
    if usage.get("subtype").and_then(Value::as_str) == Some("error") {
        let msg = usage
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("error");
        return InstanceRead::Failed(format!("claude get_usage: {msg}"));
    }
    let account = read_claude_account(&inst.home).or_else(|| {
        find("init")
            .and_then(|i| i.get("response"))
            .and_then(claude::ClaudeAccount::from_init)
    });
    let Some(account) = account else {
        return InstanceRead::Note("Claude is not signed in here".into());
    };
    let empty = Value::Null;
    let body = usage.get("response").unwrap_or(&empty);
    match claude::parse_usage(body, &account, &inst.id, Utc::now()) {
        // `rate_limits: null` happens now and then; keep the last good snapshot instead.
        // Newer CLIs answer `rate_limits: null` or `rate_limits_available: false` even for
        // a plan login; read the windows and reset grants from the endpoint the CLI uses.
        // No plan at all: the CLI lost its login (e.g. a failed token refresh). Keep the
        // last snapshot rather than storing an empty card.
        Some(r)
            if r.windows.is_empty()
                && body.get("subscription_type").is_none_or(Value::is_null)
                && body.get("rate_limits_available").and_then(Value::as_bool) != Some(true) =>
        {
            InstanceRead::Failed(
                "claude: CLI is signed out here; run `claude` and /login again".into(),
            )
        }
        Some(r) if r.windows.is_empty() => {
            let plan = body.get("subscription_type").cloned().unwrap_or(Value::Null);
            match crate::limits::claude_resets::fetch(inst).await {
                Ok(rl) => {
                    let resp = json!({
                        "subscription_type": plan,
                        "rate_limits_available": true,
                        "rate_limits": rl,
                    });
                    match claude::parse_usage(&resp, &account, &inst.id, Utc::now()) {
                        Some(full) if !full.windows.is_empty() => {
                            InstanceRead::Readings(vec![full])
                        }
                        _ => no_windows(r),
                    }
                }
                Err(e) => match no_windows(r) {
                    InstanceRead::Failed(m) => {
                        InstanceRead::Failed(format!("{m}; usage endpoint: {e}"))
                    }
                    other => other,
                },
            }
        }
        Some(mut r) => {
            if !r.extras.iter().any(|e| e.reset.is_some()) {
                // The CLI leaves reset grants out of get_usage; ask the endpoint it uses.
                if let Ok(resets) = crate::limits::claude_resets::read(inst).await {
                    r.extras.extend(resets);
                }
            }
            InstanceRead::Readings(vec![r])
        }
        None => InstanceRead::Note("Claude account has no id".into()),
    }
}

/// A Claude read without windows from either source. A missing `rate_limits` keeps the
/// last snapshot; a login without plan limits is reported as such.
fn no_windows(r: crate::model::Reading) -> InstanceRead {
    if r.note.as_deref() == Some(claude::NO_LIMITS_RETURNED) {
        InstanceRead::Failed("claude: get_usage returned no limits".into())
    } else {
        InstanceRead::Readings(vec![r])
    }
}

fn response_id(v: &Value) -> Option<&str> {
    v.get("response")?.get("request_id")?.as_str()
}

pub async fn read_codex_cli(inst: &Instance) -> InstanceRead {
    let Some(cmd) = probe_cmd(inst, &["app-server"]) else {
        return passive_codex(inst, "codex CLI not found".into());
    };
    let cmd = cmd
        .env("CODEX_HOME", config_home(inst))
        .env_remove("OPENAI_API_KEY");
    let lines = [
        json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"usage_tray","title":"UsageTray","version":CLIENT_VERSION},"capabilities":{"experimentalApi":true}}}).to_string(),
        json!({"jsonrpc":"2.0","method":"initialized"}).to_string(),
        json!({"jsonrpc":"2.0","id":2,"method":"account/read","params":{}}).to_string(),
        json!({"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read","params":null}).to_string(),
    ];
    let res = jsonl_exchange(
        cmd,
        &lines,
        Duration::from_secs(30),
        |v| matches!(v.get("id").and_then(Value::as_i64), Some(2 | 3)),
        |got| got.len() >= 2,
    )
    .await;
    let got = match res {
        Ok(g) => g,
        Err(e) => return passive_codex(inst, format!("codex app-server: {e}")),
    };
    let by_id = |id: i64| {
        got.iter()
            .find(|v| v.get("id").and_then(Value::as_i64) == Some(id))
            .and_then(|v| v.get("result"))
    };
    match codex::parse_app_server(by_id(2), by_id(3), &inst.id, Utc::now()) {
        codex::CodexOutcome::Reading(r) => InstanceRead::Readings(vec![r]),
        codex::CodexOutcome::NotSignedIn => {
            InstanceRead::Note("Codex is not signed in here".into())
        }
    }
}

/// Newest `sessions/YYYY/MM/DD/rollout-*.jsonl`.
fn newest_rollout(home: &Path) -> Option<PathBuf> {
    fn newest_child(d: &Path, file: bool) -> Option<PathBuf> {
        let mut v: Vec<PathBuf> = std::fs::read_dir(d)
            .ok()?
            .flatten()
            .map(|e| e.path())
            .filter(|p| {
                if file {
                    p.is_file() && p.extension().is_some_and(|x| x == "jsonl")
                } else {
                    p.is_dir()
                }
            })
            .collect();
        v.sort();
        v.pop()
    }
    let mut d = home.join("sessions");
    for _ in 0..3 {
        d = newest_child(&d, false)?;
    }
    newest_child(&d, true)
}

fn read_tail(p: &Path, max: u64) -> Option<String> {
    let mut f = std::fs::File::open(p).ok()?;
    let len = f.metadata().ok()?.len();
    let start = len.saturating_sub(max);
    f.seek(SeekFrom::Start(start)).ok()?;
    let mut buf = Vec::with_capacity((len - start) as usize);
    f.read_to_end(&mut buf).ok()?;
    let s = String::from_utf8_lossy(&buf).into_owned();
    // Drop a partial first line.
    Some(if start > 0 {
        s.split_once('\n')
            .map(|x| x.1.to_string())
            .unwrap_or_default()
    } else {
        s
    })
}

/// Passive Codex windows from the newest rollout. Identity comes from the store.
pub fn passive_codex(inst: &Instance, why: String) -> InstanceRead {
    let Some(tail) = newest_rollout(&inst.home).and_then(|p| read_tail(&p, 512 * 1024)) else {
        return InstanceRead::Failed(why);
    };
    let Some((at, windows)) = codex::parse_rollout_tail(&tail) else {
        return InstanceRead::Failed(why);
    };
    InstanceRead::Readings(vec![Reading {
        identity: Identity {
            key: format!("codex:instance:{}", inst.id),
            provider: Provider::Codex,
            title: format!("Codex {}", inst.label),
            subtitle: None,
            rank: 0,
        },
        instance_id: inst.id.clone(),
        live: false,
        observed_at: at,
        windows,
        extras: Vec::new(),
        note: Some(why),
    }])
}

/// How long after a wake `agy` is left alone: dark wakes last seconds and Wi-Fi joins later.
const AGY_WAKE_GRACE_SECS: u64 = 90;
const AGY_NET_TIMEOUT: Duration = Duration::from_secs(3);

/// Give the network time to recover after waking before refreshing a saved session.
async fn agy_not_ready() -> Option<String> {
    if let Some(s) = crate::platform::secs_since_wake().filter(|s| *s < AGY_WAKE_GRACE_SECS) {
        return Some(format!("skipped: woke {s}s ago, waiting for the network"));
    }
    let reach = tokio::net::TcpStream::connect(("oauth2.googleapis.com", 443));
    match tokio::time::timeout(AGY_NET_TIMEOUT, reach).await {
        Ok(Ok(_)) => None,
        Ok(Err(e)) => Some(format!("skipped: oauth2.googleapis.com unreachable ({e})")),
        Err(_) => Some("skipped: oauth2.googleapis.com did not answer".into()),
    }
}

fn agy_needs_sign_in(line: &str) -> bool {
    let line = line.to_ascii_lowercase();
    line.contains("authorization code")
        || line.contains("authentication required")
        || line.contains("accounts.google.com/o/oauth2/")
}

pub async fn read_agy(inst: &Instance) -> InstanceRead {
    let Some(mut cmd) = probe_cmd(inst, &["-p", "/usage", "--output-format", "json"]) else {
        return InstanceRead::Failed("agy not found".into());
    };
    if let Some(why) = agy_not_ready().await {
        return InstanceRead::Note(why);
    }
    // In an SSH session agy switches to file-based token storage and never refreshes the
    // keyring token the user signed in with, so every probe would demand a new sign-in.
    for k in ["SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY"] {
        cmd = cmd.env_remove(k);
    }
    match run_capture_until_diagnostic(
        cmd,
        Duration::from_secs(30),
        Some(agy_needs_sign_in),
    )
    .await
    {
        Ok(Some(out)) => match agy::parse_usage(&out, &inst.id, Utc::now()) {
            Ok(r) => InstanceRead::Readings(vec![r]),
            Err(e) => InstanceRead::Failed(e),
        },
        Ok(None) => InstanceRead::Note("Antigravity sign-in required; kept saved usage".into()),
        Err(e) => InstanceRead::Failed(format!("agy: {e}")),
    }
}

/// Grok: cached usage from the desktop app or billing log. No CLI is started.
pub fn read_grok(inst: &Instance) -> InstanceRead {
    if inst.kind == InstanceKind::Desktop {
        let Some((scope, path)) = grok::desktop_source(&inst.home) else {
            return InstanceRead::Note("Grok Bot has no usage cache for its active account".into());
        };
        let reading = std::fs::read(path)
            .ok()
            .and_then(|raw| serde_json::from_slice::<Value>(&raw).ok())
            .and_then(|v| grok::desktop_reading(&v, &scope, &inst.id, Utc::now()));
        return match reading {
            Some(r) => InstanceRead::Readings(vec![r]),
            None => InstanceRead::Note("Grok Bot usage cache is unavailable or unsupported".into()),
        };
    }
    let tail = read_tail(&inst.home.join("logs").join("unified.jsonl"), 1024 * 1024);
    let billing = tail.as_deref().and_then(grok::last_billing);
    InstanceRead::Readings(vec![grok::reading(billing, &inst.id, Utc::now())])
}

/// Cursor keeps plan usage on its servers; the card only shows that Cursor is here.
pub fn read_cursor(inst: &Instance) -> InstanceRead {
    InstanceRead::Readings(vec![Reading {
        identity: Identity {
            key: "cursor:default".into(),
            provider: Provider::Cursor,
            title: "Cursor".into(),
            subtitle: None,
            rank: 1,
        },
        instance_id: inst.id.clone(),
        live: true,
        observed_at: Utc::now(),
        windows: Vec::new(),
        extras: Vec::new(),
        note: Some("Cursor keeps plan usage on its servers, so it cannot be read locally".into()),
    }])
}

/// Claude desktop: passive samples, titled with identities already known from the CLI.
pub fn read_claude_desktop(
    inst: &Instance,
    known: &dyn Fn(&str) -> Option<Identity>,
) -> InstanceRead {
    let path = inst.home.join("plan-usage-history.json");
    let Ok(raw) = std::fs::read(&path) else {
        return InstanceRead::Failed("plan-usage-history.json unreadable".into());
    };
    let Ok(v) = serde_json::from_slice::<Value>(&raw) else {
        return InstanceRead::Failed("plan-usage-history.json is not JSON".into());
    };
    let readings: Vec<Reading> = claude::parse_desktop_history(&v)
        .iter()
        .map(|s| {
            let key = format!("claude:{}", s.org);
            claude::desktop_reading(s, known(&key), &inst.id)
        })
        .collect();
    if readings.is_empty() {
        InstanceRead::Note("Desktop has not recorded usage yet".into())
    } else {
        InstanceRead::Readings(readings)
    }
}

pub async fn read_instance(
    inst: &Instance,
    known: &(dyn Fn(&str) -> Option<Identity> + Sync),
) -> InstanceRead {
    match (inst.provider, inst.kind) {
        (Provider::Claude, InstanceKind::Desktop) => read_claude_desktop(inst, known),
        (Provider::Claude, _) => read_claude_cli(inst).await,
        (Provider::Codex, _) if !inst.running => passive_codex(inst, "instance is off".into()),
        (Provider::Codex, _) => read_codex_cli(inst).await,
        (Provider::Antigravity, _) => read_agy(inst).await,
        (Provider::Grok, _) => read_grok(inst),
        (Provider::Cursor, _) => read_cursor(inst),
    }
}
