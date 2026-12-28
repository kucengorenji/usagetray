//! Read limits from one instance: live probes for CLIs, passive files otherwise.

use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::Duration;

use chrono::{DateTime, Utc};
use serde_json::{json, Value};

use crate::discovery::{is_default_claude_dir, read_claude_account};
use crate::limits::{agy, claude, claude_resets, codex, grok};
use crate::model::{Identity, Instance, InstanceKind, Provider, Reading};
use crate::probe::{jsonl_exchange, run_capture_until_diagnostic, ProbeCmd};
use crate::util::str_of;

pub const CLIENT_VERSION: &str = env!("CARGO_PKG_VERSION");

/// Outcome of reading one instance.
#[derive(Debug)]
pub enum InstanceRead {
    Readings(Vec<Reading>),
    /// Instance is reachable but has nothing to show (with the reason).
    Note(String),
    /// Transiently skipped (recent wake or offline); retry after `retry_after_secs`.
    Skipped {
        reason: String,
        retry_after_secs: u64,
        backoff: bool,
    },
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
    if let Some(left) = claude_resets::blocked(inst) {
        // Keep the last snapshot and let the shared rate limit recover.
        return InstanceRead::Failed(format!(
            "claude: usage endpoint rate limited, next try in {}m",
            left.as_secs().div_ceil(60)
        ));
    }
    if let Some(skip) = host_not_ready("api.anthropic.com").await {
        return skip;
    }
    if !claude_resets::claim(inst) {
        // Read a few minutes ago: that snapshot stands.
        return InstanceRead::Readings(Vec::new());
    }
    // One request carries the windows and the reset grants. `get_usage` costs the same
    // request without the grants, so the CLI is only the way to refresh an expired login.
    if let Some(account) = read_claude_account(&inst.home) {
        match claude_resets::fetch(inst).await {
            Ok(usage) => {
                if let Some(r) = endpoint_reading(usage, None, &account, inst) {
                    return InstanceRead::Readings(vec![r]);
                }
            }
            Err(e @ "connection unavailable") => {
                claude_resets::release(inst);
                return InstanceRead::Failed(format!("claude: usage endpoint: {e}"));
            }
            Err(e @ "rate limited") => {
                return InstanceRead::Failed(format!("claude: usage endpoint: {e}"));
            }
            Err(_) => {}
        }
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
            let plan = str_of(body, "subscription_type");
            match claude_resets::fetch(inst).await {
                Ok(usage) => match endpoint_reading(usage, plan, &account, inst) {
                    Some(full) => InstanceRead::Readings(vec![full]),
                    None => no_windows(r),
                },
                Err(e) => {
                    if e == "connection unavailable" {
                        claude_resets::release(inst);
                    }
                    match no_windows(r) {
                        InstanceRead::Failed(m) => {
                            InstanceRead::Failed(format!("{m}; usage endpoint: {e}"))
                        }
                        other => other,
                    }
                }
            }
        }
        Some(mut r) => {
            if !r.extras.iter().any(|e| e.reset.is_some()) {
                // The CLI leaves reset grants out of get_usage; the next endpoint read has them.
                r.extras.extend(claude_resets::known_resets(inst));
            }
            InstanceRead::Readings(vec![r])
        }
        None => InstanceRead::Note("Claude account has no id".into()),
    }
}

/// The usage endpoint's answer as a reading; `None` when it holds no windows.
fn endpoint_reading(
    usage: claude_resets::Usage,
    plan: Option<String>,
    account: &claude::ClaudeAccount,
    inst: &Instance,
) -> Option<Reading> {
    let resp = json!({
        "subscription_type": plan.or(usage.plan),
        "rate_limits_available": true,
        "rate_limits": usage.body,
    });
    claude::parse_usage(&resp, account, &inst.id, Utc::now()).filter(|r| !r.windows.is_empty())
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
    if let Some(skip) = wake_not_ready() {
        return skip;
    }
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

/// How long after a wake network probes are left alone: dark wakes last seconds and
/// Wi-Fi joins later.
const WAKE_GRACE_SECS: u64 = 90;
const WAKE_RETRY_BUFFER_SECS: u64 = 2;
const OFFLINE_RETRY_SECS: u64 = 30;
const NET_TIMEOUT: Duration = Duration::from_secs(3);

fn wake_not_ready() -> Option<InstanceRead> {
    crate::platform::secs_since_wake()
        .filter(|s| *s < WAKE_GRACE_SECS)
        .map(|s| InstanceRead::Skipped {
            reason: format!("skipped: woke {s}s ago, waiting for the network"),
            retry_after_secs: WAKE_GRACE_SECS.saturating_sub(s) + WAKE_RETRY_BUFFER_SECS,
            backoff: false,
        })
}

/// Give the network time to recover after waking before refreshing a saved session.
async fn host_not_ready(host: &str) -> Option<InstanceRead> {
    if let Some(skip) = wake_not_ready() {
        return Some(skip);
    }
    let reach = tokio::net::TcpStream::connect((host, 443));
    match tokio::time::timeout(NET_TIMEOUT, reach).await {
        Ok(Ok(_)) => None,
        Ok(Err(e)) => Some(InstanceRead::Skipped {
            reason: format!("skipped: {host} unreachable ({e})"),
            retry_after_secs: OFFLINE_RETRY_SECS,
            backoff: true,
        }),
        Err(_) => Some(InstanceRead::Skipped {
            reason: format!("skipped: {host} did not answer"),
            retry_after_secs: OFFLINE_RETRY_SECS,
            backoff: true,
        }),
    }
}

async fn agy_not_ready() -> Option<InstanceRead> {
    host_not_ready("oauth2.googleapis.com").await
}

fn agy_needs_sign_in(line: &str) -> bool {
    let line = line.to_ascii_lowercase();
    line.contains("authorization code")
        || line.contains("authentication required")
        || line.contains("accounts.google.com/o/oauth2/")
}

fn agy_probe_cmd(inst: &Instance) -> Option<ProbeCmd> {
    let mut cmd = probe_cmd(inst, &["-p", "/usage", "--output-format", "json"])?;
    // Stop agy's detached --bg-updater from spawning `agy --version` without
    // CREATE_NO_WINDOW every 15 minutes, which flashes a Windows Terminal window.
    cmd = cmd.env("AGY_CLI_DISABLE_AUTO_UPDATE", "true");
    // In an SSH session or ACP host (e.g. T3 Code launching the app), agy can be told to use
    // file-based token storage or a host-specific GEMINI_HOME instead of the user's keyring
    // sign-in, so every probe fails silent auth and opens a browser login page.
    for k in [
        "SSH_CONNECTION",
        "SSH_CLIENT",
        "SSH_TTY",
        "AGY_CLI_FORCE_FILE_TOKEN_STORAGE",
        "AGY_ACP_FORCE_FILE_STORAGE",
        "GEMINI_HOME",
        "ANTIGRAVITY_AGENTAPI_EXE",
    ] {
        cmd = cmd.env_remove(k);
    }
    Some(cmd)
}

/// UTF-16LE Base64 of:
///   $env:AGY_CLI_DISABLE_AUTO_UPDATE='true'
///   $a=Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'
///   if(-not(Test-Path -LiteralPath $a)){$a=Join-Path $env:USERPROFILE '.gemini\bin\agy.exe'}
///   if(-not(Test-Path -LiteralPath $a)){$c=Get-Command agy -ErrorAction SilentlyContinue;if($c){$a=$c.Source}}
///   & $a -p /usage --output-format json
const AGY_SSH_USAGE_ENCODED_CMD: &str = "JABlAG4AdgA6AEEARwBZAF8AQwBMAEkAXwBEAEkAUwBBAEIATABFAF8AQQBVAFQATwBfAFUAUABEAEEAVABFAD0AJwB0AHIAdQBlACcACgAkAGEAPQBKAG8AaQBuAC0AUABhAHQAaAAgACQAZQBuAHYAOgBMAE8AQwBBAEwAQQBQAFAARABBAFQAQQAgACcAYQBnAHkAXABiAGkAbgBcAGEAZwB5AC4AZQB4AGUAJwAKAGkAZgAoAC0AbgBvAHQAKABUAGUAcwB0AC0AUABhAHQAaAAgAC0ATABpAHQAZQByAGEAbABQAGEAdABoACAAJABhACkAKQB7ACQAYQA9AEoAbwBpAG4ALQBQAGEAdABoACAAJABlAG4AdgA6AFUAUwBFAFIAUABSAE8ARgBJAEwARQAgACcALgBnAGUAbQBpAG4AaQBcAGIAaQBuAFwAYQBnAHkALgBlAHgAZQAnAH0ACgBpAGYAKAAtAG4AbwB0ACgAVABlAHMAdAAtAFAAYQB0AGgAIAAtAEwAaQB0AGUAcgBhAGwAUABhAHQAaAAgACQAYQApACkAewAkAGMAPQBHAGUAdAAtAEMAbwBtAG0AYQBuAGQAIABhAGcAeQAgAC0ARQByAHIAbwByAEEAYwB0AGkAbwBuACAAUwBpAGwAZQBuAHQAbAB5AEMAbwBuAHQAaQBuAHUAZQA7AGkAZgAoACQAYwApAHsAJABhAD0AJABjAC4AUwBvAHUAcgBjAGUAfQB9AAoAJgAgACQAYQAgAC0AcAAgAC8AdQBzAGEAZwBlACAALQAtAG8AdQB0AHAAdQB0AC0AZgBvAHIAbQBhAHQAIABqAHMAbwBuAA==";

fn agy_ssh_probe_cmd(inst: &Instance, target: &crate::discovery::AgySshTarget) -> Option<ProbeCmd> {
    let key = target.key_path.display().to_string();
    let dest = format!("{}@{}", target.user, target.host);
    probe_cmd(
        inst,
        &[
            "-i",
            &key,
            "-o",
            "BatchMode=yes",
            "-o",
            "StrictHostKeyChecking=no",
            "-o",
            "ConnectTimeout=5",
            "-o",
            "LogLevel=ERROR",
            "-T",
            &dest,
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-EncodedCommand",
            AGY_SSH_USAGE_ENCODED_CMD,
        ],
    )
}

pub async fn read_agy_ssh(inst: &Instance) -> InstanceRead {
    let Some(target) = crate::discovery::parse_agy_ssh_wrapper(&inst.home) else {
        return InstanceRead::Failed("agy ssh wrapper invalid".into());
    };
    let Some(cmd) = agy_ssh_probe_cmd(inst, &target) else {
        return InstanceRead::Failed("ssh not found".into());
    };
    if let Some(skip) = agy_not_ready().await {
        return skip;
    }
    match run_capture_until_diagnostic(cmd, Duration::from_secs(30), Some(agy_needs_sign_in)).await
    {
        Ok(Some(out)) => {
            let identity = Identity {
                key: format!("antigravity:profile:{}", target.slug),
                provider: Provider::Antigravity,
                title: target.profile.clone(),
                subtitle: Some(target.user),
                rank: 3,
            };
            match agy::parse_usage_with_identity(&out, identity, &inst.id, Utc::now()) {
                Ok(r) => InstanceRead::Readings(vec![r]),
                Err(e) => InstanceRead::Failed(format!("agy ssh ({}): {e}", target.profile)),
            }
        }
        Ok(None) => InstanceRead::Note(format!(
            "Antigravity ({}) sign-in required; kept saved usage",
            target.profile
        )),
        Err(e) => InstanceRead::Failed(format!("agy ssh ({}): {e}", target.profile)),
    }
}

pub fn read_agy_snapshot(inst: &Instance) -> InstanceRead {
    let raw = match std::fs::read(&inst.home) {
        Ok(b) => b,
        Err(e) => return InstanceRead::Failed(format!("agy snapshot unreadable: {e}")),
    };
    let fallback_observed = std::fs::metadata(&inst.home)
        .and_then(|m| m.modified())
        .map(DateTime::<Utc>::from)
        .unwrap_or_else(|_| Utc::now());
    let fallback_profile =
        crate::discovery::agy_snapshot_profile(&inst.home).unwrap_or_else(|| "extra".into());
    match agy::parse_snapshot(&raw, &fallback_profile, fallback_observed, &inst.id) {
        Ok(r) => InstanceRead::Readings(vec![r]),
        Err(e) => InstanceRead::Failed(format!("agy snapshot: {e}")),
    }
}

pub fn read_agy_t3(inst: &Instance) -> InstanceRead {
    let Some(cache) = crate::discovery::read_t3_provider_cache(&inst.home) else {
        return InstanceRead::Note("T3 Code Antigravity cache unreadable".into());
    };
    match agy::parse_t3_limits(&cache, &inst.id) {
        Some(r) => InstanceRead::Readings(vec![r]),
        None => InstanceRead::Note("T3 Code Antigravity limits unavailable".into()),
    }
}

/// Secondary Antigravity profiles live in their own `$HOME` (e.g. `~/.agy-mikael`)
/// and carry an `agy-cli:<path>` instance id; the default profile is plain `agy-cli`.
fn agy_profile_name(inst: &Instance) -> Option<String> {
    if !inst.id.starts_with("agy-cli:") {
        return None;
    }
    if let Some((_, suf)) = inst.label.split_once(" · ") {
        let trimmed = suf.trim();
        if !trimmed.is_empty() {
            return Some(trimmed.to_string());
        }
    }
    crate::discovery::suffix(&inst.home, ".agy").or_else(|| {
        inst.home
            .file_name()
            .map(|n| n.to_string_lossy().trim_start_matches('.').to_string())
            .filter(|s| !s.is_empty())
    })
}

pub async fn read_agy(inst: &Instance) -> InstanceRead {
    let Some(mut cmd) = agy_probe_cmd(inst) else {
        return InstanceRead::Failed("agy not found".into());
    };
    if let Some(skip) = agy_not_ready().await {
        return skip;
    }
    cmd = cmd.env_remove("GEMINI_API_KEY").env_remove("AGY_ADC_AUTH");
    let profile = agy_profile_name(inst);
    if profile.is_some() {
        cmd = cmd.env("HOME", config_home(inst));
        #[cfg(target_os = "macos")]
        {
            let keychain = inst.home.join("Library/Keychains/login.keychain-db");
            if keychain.is_file() {
                let unlock = ProbeCmd::new(
                    "/usr/bin/security",
                    &["unlock-keychain", "-p", "", &keychain.display().to_string()],
                );
                let _ = crate::probe::run_capture(unlock, Duration::from_secs(3)).await;
            }
        }
    }
    match run_capture_until_diagnostic(cmd, Duration::from_secs(30), Some(agy_needs_sign_in)).await
    {
        Ok(Some(out)) => match agy::parse_usage_for(&out, &inst.id, profile.as_deref(), Utc::now())
        {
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
        (Provider::Antigravity, _) if inst.id.starts_with(crate::discovery::AGY_SSH_PREFIX) => {
            read_agy_ssh(inst).await
        }
        (Provider::Antigravity, _) if inst.id.starts_with(crate::discovery::AGY_T3_PREFIX) => {
            read_agy_t3(inst)
        }
        (Provider::Antigravity, _)
            if inst.id.starts_with(crate::discovery::AGY_SNAPSHOT_PREFIX) =>
        {
            read_agy_snapshot(inst)
        }
        (Provider::Antigravity, _) => read_agy(inst).await,
        (Provider::Grok, _) => read_grok(inst),
        (Provider::Cursor, _) => read_cursor(inst),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agy_probe_disables_auto_update_and_strips_ssh_env() {
        let inst = Instance {
            id: "agy-cli".into(),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: "CLI".into(),
            home: PathBuf::from("/tmp/agy"),
            bin: Some(PathBuf::from("/usr/local/bin/agy")),
            launcher: None,
            running: true,
            problem: None,
        };
        let cmd = agy_probe_cmd(&inst).expect("probe command");
        assert!(cmd
            .env
            .iter()
            .any(|(k, v)| k == "AGY_CLI_DISABLE_AUTO_UPDATE" && v == "true"));
        for k in [
            "SSH_CONNECTION",
            "SSH_CLIENT",
            "SSH_TTY",
            "AGY_CLI_FORCE_FILE_TOKEN_STORAGE",
            "AGY_ACP_FORCE_FILE_STORAGE",
            "GEMINI_HOME",
            "ANTIGRAVITY_AGENTAPI_EXE",
        ] {
            assert!(cmd.env_remove.iter().any(|x| x == k));
        }
    }

    #[test]
    fn reads_agy_snapshot_file() {
        let tmp = std::env::temp_dir().join(format!("ut-agylive-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).unwrap();
        let snap = tmp.join("agy-agy2.json");
        std::fs::write(
            &snap,
            r#"{
                "schema_version": 1,
                "profile": "agy2",
                "title": "agy2",
                "subtitle": "mikael2",
                "observed_at": "2026-11-26T04:04:00Z",
                "usage": {
                    "status": "SUCCESS",
                    "command": {"data": {"groups": [
                        {"name": "Gemini Models", "buckets": [
                            {"name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 0.7}
                        ]}
                    ]}}
                }
            }"#,
        )
        .unwrap();
        let inst = Instance {
            id: format!(
                "{}{}",
                crate::discovery::AGY_SNAPSHOT_PREFIX,
                snap.display()
            ),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: "Snapshot · agy2".into(),
            home: snap,
            bin: None,
            launcher: None,
            running: true,
            problem: None,
        };
        match read_agy_snapshot(&inst) {
            InstanceRead::Readings(rs) => {
                assert_eq!(rs.len(), 1);
                assert_eq!(rs[0].identity.key, "antigravity:snapshot:agy2");
                assert!(!rs[0].live);
                assert_eq!(rs[0].windows.len(), 1);
            }
            other => panic!("unexpected read result: {other:?}"),
        }
        std::fs::remove_dir_all(&tmp).unwrap();
    }

    #[test]
    fn agy_ssh_probe_uses_batch_mode_and_encoded_command() {
        let inst = Instance {
            id: "agy-ssh:C:\\Users\\Microsoft\\.local\\bin\\agy2.cmd".into(),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: "SSH · agy2".into(),
            home: PathBuf::from(r"C:\Users\Microsoft\.local\bin\agy2.cmd"),
            bin: Some(PathBuf::from(r"C:\Windows\System32\OpenSSH\ssh.exe")),
            launcher: None,
            running: true,
            problem: None,
        };
        let target = crate::discovery::AgySshTarget {
            profile: "agy2".into(),
            slug: "agy2".into(),
            user: "mikael2".into(),
            host: "127.0.0.1".into(),
            key_path: PathBuf::from(r"C:\Users\Microsoft\.ssh\id_mikael2"),
        };
        let cmd = agy_ssh_probe_cmd(&inst, &target).expect("ssh probe command");
        assert!(cmd.args.contains(&"-i".to_string()));
        assert!(cmd.args.contains(&"BatchMode=yes".to_string()));
        assert!(cmd.args.contains(&"-T".to_string()));
        assert!(cmd.args.contains(&"mikael2@127.0.0.1".to_string()));
        assert!(cmd.args.contains(&"-EncodedCommand".to_string()));
        assert!(cmd.args.contains(&AGY_SSH_USAGE_ENCODED_CMD.to_string()));
    }
    fn agy_inst(id: &str, label: &str, home: &str) -> Instance {
        Instance {
            id: id.into(),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: label.into(),
            home: PathBuf::from(home),
            bin: Some(PathBuf::from("/usr/local/bin/agy")),
            launcher: None,
            running: true,
            problem: None,
        }
    }

    #[test]
    fn agy_profile_name_separates_default_from_named_profiles() {
        assert_eq!(
            agy_profile_name(&agy_inst("agy-cli", "CLI", "/h/.gemini/antigravity-cli")),
            None
        );
        assert_eq!(
            agy_profile_name(&agy_inst("agy-wsl:Ubuntu", "WSL Ubuntu", "/h")),
            None
        );
        assert_eq!(
            agy_profile_name(&agy_inst(
                "agy-cli:/Users/me/.agy-mikael",
                "CLI · mikael",
                "/Users/me/.agy-mikael"
            ))
            .as_deref(),
            Some("mikael")
        );
    }
}
