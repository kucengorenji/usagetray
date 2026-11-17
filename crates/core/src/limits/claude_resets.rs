//! Read-only reset status using the same profile login as the Claude CLI probe.

use std::time::Duration;

use serde_json::Value;

use crate::model::{Extra, Instance};
use crate::probe::{run_capture, ProbeCmd};

const STATUS_URL: &str = "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1";

/// The CLI refreshes its own login before this runs. Never refresh or write credentials here.
pub async fn read(inst: &Instance) -> Result<Vec<Extra>, &'static str> {
    let credentials = credentials(inst).await.ok_or("login unavailable")?;
    let oauth = credentials
        .get("claudeAiOauth")
        .ok_or("login unavailable")?;
    let token = oauth
        .get("accessToken")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or("login unavailable")?;
    let mut version_cmd =
        ProbeCmd::new(inst.bin.as_ref().ok_or("CLI unavailable")?, &["--version"]);
    if let Some(w) = &inst.wsl {
        version_cmd = version_cmd.in_wsl(&w.distro);
    }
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
    if !response.status().is_success() {
        return Err("status unavailable");
    }
    let body: Value = response.json().await.map_err(|_| "invalid response")?;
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

async fn credentials(inst: &Instance) -> Option<Value> {
    #[cfg(target_os = "macos")]
    if inst.wsl.is_none() {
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
    // WSL instances use their UNC home on Windows, keeping named logins separate.
    let path = inst.home.join(".credentials.json");
    tokio::task::spawn_blocking(move || {
        let raw = std::fs::read(path).ok()?;
        serde_json::from_slice(&raw).ok()
    })
    .await
    .ok()
    .flatten()
}
