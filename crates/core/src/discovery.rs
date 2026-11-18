//! Find every Claude, Codex, Antigravity and Grok instance without configuration.

use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use serde_json::Value;

use crate::limits::claude::ClaudeAccount;
use crate::model::{Instance, InstanceKind, Provider};
use crate::platform;
use crate::util::home_dir;

#[derive(Clone, Debug, Default)]
pub struct Inventory {
    pub instances: Vec<Instance>,
    /// Every `~/.claude*` dir with transcripts, logged in or not (for token history).
    pub claude_dirs: Vec<(PathBuf, String)>,
    /// Every `~/.codex*` home with sessions (for token history).
    pub codex_homes: Vec<(PathBuf, String)>,
    /// Antigravity conversation DB folders, with the agent label for token history.
    pub agy_conversations: Vec<(PathBuf, String)>,
    /// Every `~/.grok*` home with sessions (for token history).
    pub grok_homes: Vec<(PathBuf, String)>,
    /// Global rules (`AGENTS.md`) and per-agent symlink checks.
    pub rules: crate::rules::GlobalRulesDto,
}

impl Inventory {
    pub fn find(&self, id: &str) -> Option<&Instance> {
        self.instances.iter().find(|i| i.id == id)
    }
}

/// Suffix label for `~/.claude-work` → `work`.
pub fn suffix(dir: &Path, base: &str) -> Option<String> {
    let name = dir.file_name()?.to_string_lossy().to_string();
    let rest = name.strip_prefix(base)?;
    let rest = rest.trim_start_matches(['-', '_', '.', ' ']);
    (!rest.is_empty()).then(|| rest.to_string())
}

fn label(kind: &str, suffix: Option<String>) -> String {
    match suffix {
        Some(s) => format!("{kind} · {s}"),
        None => kind.to_string(),
    }
}

pub fn dirs_with_prefix(home: &Path, prefix: &str) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let Ok(rd) = std::fs::read_dir(home) else {
        return out;
    };
    for e in rd.flatten() {
        let name = e.file_name().to_string_lossy().to_string();
        if name.contains(".bak") || name.contains(".tmp") {
            continue;
        }
        if (name == prefix
            || name.starts_with(&format!("{prefix}-"))
            || name.starts_with(&format!("{prefix}_"))
            || name.starts_with(&format!("{prefix}.")))
            && e.path().is_dir()
        {
            out.push(e.path());
        }
    }
    out.sort();
    out
}

/// Extra profile directories configured in `profiles.conf` or shell env vars (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GROK_HOME`).
fn configured_profile_dirs(
    home: &Path,
    tool: &str,
    env_var: &str,
) -> Vec<(PathBuf, Option<String>)> {
    let mut out: Vec<(PathBuf, Option<String>)> = Vec::new();
    let mut add = |path: PathBuf, alias: Option<String>| {
        if !path.is_dir() {
            return;
        }
        let norm = std::fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
        if out
            .iter()
            .any(|(p, _)| std::fs::canonicalize(p).unwrap_or_else(|_| p.clone()) == norm)
        {
            return;
        }
        out.push((path, alias));
    };

    if let Some(env_dir) = std::env::var_os(env_var).filter(|v| !v.is_empty()) {
        let p = PathBuf::from(env_dir);
        let alias = p
            .file_name()
            .map(|n| n.to_string_lossy().trim_start_matches('.').to_string())
            .filter(|n| !n.is_empty() && n != tool);
        add(p, alias);
    }

    let mut conf_paths = Vec::new();
    if let Some(kit) = std::env::var_os("AI_KIT_DIR") {
        conf_paths.push(PathBuf::from(kit).join("profiles.conf"));
    }
    conf_paths.push(home.join("Developer/AgentMemoryBank/kit/profiles.conf"));
    for conf in conf_paths {
        let Ok(text) = std::fs::read_to_string(&conf) else {
            continue;
        };
        for line in text.lines() {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let mut parts = line.split_whitespace();
            let (Some(name), Some(kind), Some(raw_dir)) =
                (parts.next(), parts.next(), parts.next())
            else {
                continue;
            };
            if kind != tool {
                continue;
            }
            let expanded = if let Some(rest) = raw_dir
                .strip_prefix("~/")
                .or_else(|| raw_dir.strip_prefix("~\\"))
            {
                home.join(rest)
            } else if raw_dir == "~" {
                home.to_path_buf()
            } else {
                PathBuf::from(raw_dir)
            };
            let alias = name
                .strip_prefix(&format!("{tool}-"))
                .or_else(|| (name != tool).then_some(name))
                .map(str::to_string);
            add(expanded, alias);
        }
    }
    out
}

fn merge_profile_dirs(
    home: &Path,
    prefix: &str,
    tool: &str,
    env_var: &str,
) -> Vec<(PathBuf, Option<String>)> {
    let configured = configured_profile_dirs(home, tool, env_var);
    let mut out: Vec<(PathBuf, Option<String>)> = dirs_with_prefix(home, prefix)
        .into_iter()
        .map(|d| {
            let suf = suffix(&d, prefix).or_else(|| {
                let norm = std::fs::canonicalize(&d).unwrap_or_else(|_| d.clone());
                configured
                    .iter()
                    .find(|(cp, _)| {
                        std::fs::canonicalize(cp).unwrap_or_else(|_| cp.clone()) == norm
                    })
                    .and_then(|(_, a)| a.clone())
                    .filter(|a| d != home.join(prefix) || a != "personal")
            });
            (d, suf)
        })
        .collect();
    for (dir, alias) in configured {
        let norm = std::fs::canonicalize(&dir).unwrap_or_else(|_| dir.clone());
        if !out
            .iter()
            .any(|(d, _)| std::fs::canonicalize(d).unwrap_or_else(|_| d.clone()) == norm)
        {
            out.push((dir, alias));
        }
    }
    out
}

/// Codex stores OAuth credentials in `auth.json` by default, or in the OS keychain when
/// `cli_auth_credentials_store` is `"keychain"` / `"auto"`.
pub fn codex_signed_in(dir: &Path) -> bool {
    if dir.join("auth.json").is_file() {
        return true;
    }
    let has_activity = dir.join("sessions").is_dir() || dir.join("history.jsonl").is_file();
    if !has_activity {
        return false;
    }
    std::fs::read_to_string(dir.join("config.toml"))
        .map(|cfg| cfg.contains("cli_auth_credentials_store"))
        .unwrap_or(false)
}

#[cfg(any(target_os = "macos", windows))]
fn discover_grok_desktops(inv: &mut Inventory, base: &Path, running: &[String]) {
    let Ok(entries) = std::fs::read_dir(base) else {
        return;
    };
    let mut dirs: Vec<_> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n == "Grok Bot" || n.starts_with("Grok Bot "))
                && crate::limits::grok::desktop_source(p).is_some()
        })
        .collect();
    dirs.sort();
    for dir in dirs {
        inv.instances.push(Instance {
            id: format!("grok-desktop:{}", dir.display()),
            provider: Provider::Grok,
            kind: InstanceKind::Desktop,
            label: label("Desktop", suffix(&dir, "Grok Bot")),
            running: platform::desktop_running(&dir, running),
            home: dir,
            bin: None,
            launcher: None,
            problem: None,
            wsl: None,
        });
    }
}

/// `.claude.json` candidates for a config dir. The default `~/.claude` keeps its live copy
/// in `$HOME`; a stale one may also sit inside the dir. Matching on the name also covers
/// a WSL home seen from Windows.
pub fn claude_json_paths(dir: &Path) -> Vec<PathBuf> {
    let mut v = Vec::new();
    if dir.file_name().is_some_and(|n| n == ".claude") {
        if let Some(home) = dir.parent() {
            v.push(home.join(".claude.json"));
        }
    }
    v.push(dir.join(".claude.json"));
    v
}

pub fn is_default_claude_dir(dir: &Path) -> bool {
    dir == home_dir().join(".claude")
}

pub fn read_claude_account(dir: &Path) -> Option<ClaudeAccount> {
    claude_json_paths(dir).iter().find_map(|p| {
        let raw = std::fs::read(p).ok()?;
        let v: Value = serde_json::from_slice(&raw).ok()?;
        ClaudeAccount::from_claude_json(&v)
    })
}

fn login_shell_path() -> &'static Vec<PathBuf> {
    static P: OnceLock<Vec<PathBuf>> = OnceLock::new();
    P.get_or_init(|| {
        #[cfg(unix)]
        {
            let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/sh".into());
            let out = std::process::Command::new(shell)
                .args(["-lic", "printf '__UT__%s__UT__' \"$PATH\""])
                .stdin(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .output();
            if let Ok(o) = out {
                let s = String::from_utf8_lossy(&o.stdout);
                if let Some(p) = s.split("__UT__").nth(1) {
                    return std::env::split_paths(&std::ffi::OsString::from(p)).collect();
                }
            }
        }
        Vec::new()
    })
}

/// Locate a CLI even when launched from Finder, where `PATH` is minimal.
pub fn find_bin(name: &str) -> Option<PathBuf> {
    let home = home_dir();
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).collect())
        .unwrap_or_default();
    dirs.extend([
        home.join(".local/bin"),
        home.join(".codex/packages/standalone/current/bin"),
        home.join(".claude/local"),
        // The Antigravity app installs and updates `agy` here, without touching PATH.
        home.join(".gemini/bin"),
        home.join(".npm-global/bin"),
        home.join(".bun/bin"),
        home.join(".volta/bin"),
        home.join(".asdf/shims"),
        home.join(".local/share/mise/shims"),
        home.join(".local/share/pnpm"),
        home.join(".cargo/bin"),
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
        PathBuf::from("/home/linuxbrew/.linuxbrew/bin"),
    ]);
    #[cfg(windows)]
    {
        if let Some(appdata) = std::env::var_os("APPDATA").map(PathBuf::from) {
            dirs.push(appdata.join("npm"));
        }
        if let Some(local) = std::env::var_os("LOCALAPPDATA").map(PathBuf::from) {
            dirs.push(local.join("AnthropicClaude"));
            dirs.push(local.join("Programs/claude"));
            dirs.push(local.join("Programs/claude-code"));
        }
    }
    let exts: &[&str] = if cfg!(windows) {
        &[".exe", ".cmd", ".bat"]
    } else {
        &[""]
    };
    let search = |dirs: &[PathBuf]| {
        for d in dirs {
            for ext in exts {
                let p = d.join(format!("{name}{ext}"));
                if p.is_file() {
                    return Some(p);
                }
            }
        }
        None
    };
    search(&dirs).or_else(|| search(login_shell_path()))
}

pub fn discover() -> Inventory {
    let home = home_dir();
    let mut inv = Inventory::default();
    let running = platform::process_cmdlines();

    // Claude CLI
    let claude_bin = find_bin("claude");
    for (dir, suf) in merge_profile_dirs(&home, ".claude", "claude", "CLAUDE_CONFIG_DIR") {
        if dir.join("projects").is_dir() {
            inv.claude_dirs
                .push((dir.clone(), label("Claude CLI", suf.clone())));
        }
        let account = read_claude_account(&dir);
        let creds = dir.join(".credentials.json").exists();
        if account.is_none() && !creds {
            continue;
        }
        // On Windows the Claude desktop app's Code tab signs `~/.claude` in without any
        // `claude` on disk. That dir is not a CLI source: the desktop app and WSL already
        // cover the account, and its transcripts still count toward token history above.
        if cfg!(windows) && claude_bin.is_none() {
            continue;
        }
        let problem = claude_bin
            .is_none()
            .then(|| "claude CLI not found on PATH".to_string());
        inv.instances.push(Instance {
            id: format!("claude-cli:{}", dir.display()),
            provider: Provider::Claude,
            kind: InstanceKind::Cli,
            label: label("CLI", suf),
            home: dir,
            bin: claude_bin.clone(),
            launcher: None,
            running: claude_bin.is_some(),
            problem,
            wsl: None,
        });
    }

    // Claude desktop (passive history)
    for dir in platform::claude_desktop_dirs() {
        if !dir.join("plan-usage-history.json").is_file() {
            continue;
        }
        let suf = platform::profile_name(&dir).or_else(|| suffix(&dir, "Claude"));
        let is_running = platform::desktop_running(&dir, &running);
        inv.instances.push(Instance {
            id: format!("claude-desktop:{}", dir.display()),
            provider: Provider::Claude,
            kind: InstanceKind::Desktop,
            label: label("Desktop", suf),
            launcher: platform::claude_desktop_launcher(&dir),
            home: dir,
            bin: None,
            running: is_running,
            problem: None,
            wsl: None,
        });
    }

    // Codex
    let codex_bin = find_bin("codex").or_else(platform::bundled_codex);
    for (dir, suf) in merge_profile_dirs(&home, ".codex", "codex", "CODEX_HOME") {
        if dir.join("sessions").is_dir() {
            inv.codex_homes
                .push((dir.clone(), label("Codex CLI", suf.clone())));
        }
        if !codex_signed_in(&dir) {
            continue;
        }
        let problem = codex_bin
            .is_none()
            .then(|| "codex CLI not found on PATH".to_string());
        inv.instances.push(Instance {
            id: format!("codex-cli:{}", dir.display()),
            provider: Provider::Codex,
            kind: InstanceKind::Cli,
            label: label("CLI", suf),
            home: dir,
            bin: codex_bin.clone(),
            launcher: None,
            running: codex_bin.is_some(),
            problem,
            wsl: None,
        });
    }

    // Antigravity
    let agy_bin = find_bin("agy");
    // The IDE writes `antigravity`, the standalone CLI `antigravity-cli`.
    let mut agy_home = None;
    for dir in ["antigravity", "antigravity-cli"] {
        let d = home.join(".gemini").join(dir);
        if d.join("conversations").is_dir() {
            inv.agy_conversations
                .push((d.join("conversations"), "Antigravity".into()));
            agy_home.get_or_insert(d);
        }
    }
    // With the Antigravity app installed, `agy` is the copy that app keeps up to date, so
    // the source is named after the app. The probe is the same `agy -p /usage` either way.
    let agy_launcher = platform::agy_launcher();
    let agy_label = if agy_launcher.is_some() {
        "Desktop"
    } else {
        "CLI"
    };
    if agy_bin.is_some() || agy_home.is_some() {
        inv.instances.push(Instance {
            id: "agy-cli".into(),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: agy_label.into(),
            home: agy_home.unwrap_or_else(|| home.join(".gemini/antigravity")),
            running: agy_bin.is_some(),
            problem: agy_bin
                .is_none()
                .then(|| "agy not found on PATH".to_string()),
            bin: agy_bin,
            launcher: agy_launcher,
            wsl: None,
        });
    }

    #[cfg(target_os = "macos")]
    discover_grok_desktops(
        &mut inv,
        &home.join("Library/Application Support"),
        &running,
    );
    #[cfg(windows)]
    if let Some(base) = std::env::var_os("APPDATA") {
        discover_grok_desktops(&mut inv, &PathBuf::from(base), &running);
    }

    // Grok: token history and billing from the CLI's own logs.
    let grok_bin = find_bin("grok");
    for (dir, suf) in merge_profile_dirs(&home, ".grok", "grok", "GROK_HOME") {
        if dir.join("sessions").is_dir() {
            inv.grok_homes
                .push((dir.clone(), label("Grok CLI", suf.clone())));
        }
        if !dir.join("auth.json").is_file() && !dir.join("logs").is_dir() {
            continue;
        }
        let bin = grok_bin.clone().or_else(|| {
            let b = dir
                .join("bin")
                .join(if cfg!(windows) { "grok.exe" } else { "grok" });
            b.is_file().then_some(b)
        });
        inv.instances.push(Instance {
            id: format!("grok-cli:{}", dir.display()),
            provider: Provider::Grok,
            kind: InstanceKind::Cli,
            label: label("CLI", suf),
            home: dir,
            running: bin.is_some(),
            problem: None,
            bin,
            launcher: None,
            wsl: None,
        });
    }

    platform::discover_extra(&mut inv, &running);
    inv.rules = crate::rules::collect(&home, &inv);
    inv
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn suffixes() {
        assert_eq!(
            suffix(Path::new("/h/.claude-work"), ".claude").as_deref(),
            Some("work")
        );
        assert_eq!(suffix(Path::new("/h/.claude"), ".claude"), None);
        assert_eq!(
            suffix(Path::new("/x/Claude-Blue"), "Claude").as_deref(),
            Some("Blue")
        );
        assert_eq!(label("CLI", Some("work".into())), "CLI · work");
    }

    #[test]
    fn prefix_dirs() {
        let tmp = std::env::temp_dir().join(format!("ut-disc-{}", std::process::id()));
        for d in [".codex", ".codex-a", ".codexx", ".claude-b"] {
            std::fs::create_dir_all(tmp.join(d)).unwrap();
        }
        let found: Vec<_> = dirs_with_prefix(&tmp, ".codex")
            .iter()
            .map(|p| p.file_name().unwrap().to_string_lossy().to_string())
            .collect();
        assert_eq!(found, [".codex", ".codex-a"]);
        std::fs::remove_dir_all(tmp).unwrap();
    }

    #[test]
    fn profiles_conf_discovers_custom_dirs_and_aliases() {
        let tmp = std::env::temp_dir().join(format!("ut-profconf-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        let kit = tmp.join("Developer/AgentMemoryBank/kit");
        let codex_primary = tmp.join(".codex");
        let codex_custom = tmp.join("custom-codex-client");
        std::fs::create_dir_all(&kit).unwrap();
        std::fs::create_dir_all(&codex_primary).unwrap();
        std::fs::create_dir_all(&codex_custom).unwrap();
        std::fs::write(
            kit.join("profiles.conf"),
            format!(
                "codex-borndigital  codex  ~/.codex  Born Digital\ncodex-client  codex  {}  Client\n",
                codex_custom.display()
            ),
        )
        .unwrap();

        let merged = merge_profile_dirs(&tmp, ".codex", "codex", "UT_TEST_EMPTY_ENV");
        assert_eq!(merged.len(), 2);
        assert_eq!(merged[0].1.as_deref(), Some("borndigital"));
        assert_eq!(merged[1].0, codex_custom);
        assert_eq!(merged[1].1.as_deref(), Some("client"));
        std::fs::remove_dir_all(tmp).unwrap();
    }
}
