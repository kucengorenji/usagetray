//! Find every Claude, Codex, Antigravity and Grok instance without configuration.

use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use serde_json::Value;

use crate::limits::claude::ClaudeAccount;
use crate::model::{Instance, InstanceKind, Provider};
use crate::platform;
use crate::util::home_dir;

pub const AGY_SNAPSHOT_PREFIX: &str = "agy-snapshot:";
pub const AGY_SSH_PREFIX: &str = "agy-ssh:";
pub const AGY_T3_PREFIX: &str = "agy-t3:";

pub fn t3_cache_dir() -> PathBuf {
    std::env::var_os("T3CODE_HOME")
        .filter(|p| !p.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| home_dir().join(".t3"))
        .join("caches")
}

pub fn read_t3_provider_cache(path: &Path) -> Option<Value> {
    serde_json::from_reader(std::io::BufReader::new(std::fs::File::open(path).ok()?)).ok()
}

pub fn discover_agy_t3_in(cache_dir: &Path) -> Vec<Instance> {
    let Ok(rd) = std::fs::read_dir(cache_dir) else {
        return Vec::new();
    };
    let mut paths: Vec<PathBuf> = rd
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.is_file()
                && p.extension().is_some_and(|ext| ext == "json")
                && p.file_stem()
                    .and_then(|s| s.to_str())
                    .is_some_and(|s| s.starts_with("antigravity"))
        })
        .collect();
    paths.sort();
    let mut out = Vec::new();
    for path in paths {
        let Some(id) = path.file_stem().and_then(|s| s.to_str()) else {
            continue;
        };
        let Some(cache) = read_t3_provider_cache(&path) else {
            continue;
        };
        if cache.get("instanceId").and_then(Value::as_str) != Some(id) {
            continue;
        }
        let instance_id = format!("{AGY_T3_PREFIX}{id}");
        if crate::limits::agy::parse_t3_limits(&cache, &instance_id).is_none() {
            continue;
        }
        let display = cache
            .get("displayName")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("antigravity"));
        let label = match display {
            Some(name) => format!("T3 Code · {name}"),
            None => "T3 Code".into(),
        };
        out.push(Instance {
            id: instance_id,
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label,
            home: path,
            bin: None,
            launcher: None,
            running: true,
            problem: None,
        });
    }
    out
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AgySshTarget {
    pub profile: String,
    pub slug: String,
    pub user: String,
    pub host: String,
    pub key_path: PathBuf,
}

fn split_cmd_tokens(line: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut cur = String::new();
    let mut in_quotes = false;
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' if in_quotes && chars.peek() == Some(&'"') => {
                cur.push(chars.next().unwrap());
            }
            '"' => {
                in_quotes = !in_quotes;
            }
            c if c.is_whitespace() && !in_quotes => {
                if !cur.is_empty() {
                    tokens.push(std::mem::take(&mut cur));
                }
            }
            _ => cur.push(c),
        }
    }
    if !cur.is_empty() {
        tokens.push(cur);
    }
    tokens
}

pub fn agy_ssh_profile(path: &Path) -> Option<String> {
    let name = path.file_name()?.to_str()?;
    if name.starts_with('.') || name.len() < 5 {
        return None;
    }
    let lower = name.to_ascii_lowercase();
    let stem = lower
        .strip_suffix(".cmd")
        .or_else(|| lower.strip_suffix(".bat"))?;
    let raw_stem = &name[..stem.len()];
    if raw_stem.len() <= 3 || !raw_stem[..3].eq_ignore_ascii_case("agy") {
        return None;
    }
    Some(raw_stem.to_string())
}

pub fn parse_agy_ssh_wrapper_content(profile: &str, content: &str) -> Option<AgySshTarget> {
    const VALUE_FLAGS: &[&str] = &[
        "-o", "-p", "-l", "-F", "-J", "-b", "-c", "-D", "-E", "-I", "-L", "-m", "-O", "-Q", "-R",
        "-S", "-W", "-w",
    ];
    for raw_line in content.lines() {
        let trimmed = raw_line.trim();
        if trimmed.is_empty() || trimmed.starts_with("::") {
            continue;
        }
        let lower = trimmed.to_ascii_lowercase();
        if lower.starts_with("@rem ")
            || lower == "@rem"
            || lower.starts_with("rem ")
            || lower == "rem"
        {
            continue;
        }
        let tokens = split_cmd_tokens(trimmed);
        let Some(first) = tokens.first() else {
            continue;
        };
        let cmd_name = Path::new(first.trim_start_matches('@'))
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let cmd_stem = cmd_name.strip_suffix(".exe").unwrap_or(&cmd_name);
        if cmd_stem != "ssh" {
            continue;
        }
        let mut key_path: Option<PathBuf> = None;
        let mut dest: Option<(String, String)> = None;
        let mut idx = 1;
        while idx < tokens.len() {
            let tok = &tokens[idx];
            if tok == "-i" {
                if let Some(val) = tokens.get(idx + 1) {
                    if !val.is_empty() {
                        key_path = Some(PathBuf::from(val));
                    }
                    idx += 2;
                    continue;
                }
                break;
            }
            if VALUE_FLAGS.contains(&tok.as_str()) {
                idx += 2;
                continue;
            }
            if tok.starts_with('-') {
                idx += 1;
                continue;
            }
            if let Some((user, host)) = tok.split_once('@') {
                let valid_user = !user.is_empty()
                    && user
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'));
                let local_host = host.eq_ignore_ascii_case("127.0.0.1")
                    || host.eq_ignore_ascii_case("localhost");
                if valid_user && local_host {
                    dest = Some((user.to_string(), host.to_string()));
                }
                break;
            }
            idx += 1;
        }
        if let (Some(key_path), Some((user, host))) = (key_path, dest) {
            return Some(AgySshTarget {
                profile: profile.to_string(),
                slug: crate::limits::agy::profile_slug(profile),
                user,
                host,
                key_path,
            });
        }
    }
    None
}

pub fn parse_agy_ssh_wrapper(path: &Path) -> Option<AgySshTarget> {
    let profile = agy_ssh_profile(path)?;
    let meta = std::fs::metadata(path).ok()?;
    if meta.len() > 16 * 1024 {
        return None;
    }
    let content = std::fs::read_to_string(path).ok()?;
    parse_agy_ssh_wrapper_content(&profile, &content)
}

pub fn discover_agy_ssh_in(dir: &Path, ssh_bin: Option<&Path>) -> Vec<Instance> {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut found: Vec<(PathBuf, AgySshTarget)> = rd
        .flatten()
        .filter_map(|e| {
            let p = e.path();
            if !p.is_file() {
                return None;
            }
            let target = parse_agy_ssh_wrapper(&p)?;
            if !target.key_path.is_file() {
                return None;
            }
            Some((p, target))
        })
        .collect();
    found.sort_by(|a, b| a.0.cmp(&b.0));
    found
        .into_iter()
        .map(|(path, target)| Instance {
            id: format!("{AGY_SSH_PREFIX}{}", path.display()),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: format!("SSH · {}", target.profile),
            home: path,
            bin: ssh_bin.map(Path::to_path_buf),
            launcher: None,
            running: ssh_bin.is_some(),
            problem: ssh_bin
                .is_none()
                .then(|| "ssh not found on PATH".to_string()),
        })
        .collect()
}

pub fn agy_snapshot_dirs() -> Vec<PathBuf> {
    if let Some(d) = std::env::var_os("USAGETRAY_SNAPSHOT_DIR").filter(|v| !v.is_empty()) {
        return vec![PathBuf::from(d)];
    }
    #[cfg(windows)]
    {
        let base = std::env::var_os("PROGRAMDATA")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(r"C:\ProgramData"));
        vec![base.join("UsageTray").join("snapshots")]
    }
    #[cfg(target_os = "macos")]
    {
        vec![PathBuf::from("/Users/Shared/UsageTray/snapshots")]
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        Vec::new()
    }
}

/// Profile suffix for a shared Antigravity snapshot (`agy-agy2.json` → `agy2`).
pub fn agy_snapshot_profile(path: &Path) -> Option<String> {
    let name = path.file_name()?.to_str()?;
    if name.starts_with('.')
        || name.len() < 5
        || !name[name.len() - 5..].eq_ignore_ascii_case(".json")
    {
        return None;
    }
    let stem = &name[..name.len() - 5];
    if stem.len() <= 4 || !stem[..4].eq_ignore_ascii_case("agy-") {
        return None;
    }
    let rest = stem[4..].trim_matches(['-', '_', '.', ' ']);
    (!rest.is_empty()).then(|| rest.to_string())
}

pub fn discover_agy_snapshots_in(dir: &Path) -> Vec<Instance> {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut paths: Vec<(PathBuf, String)> = rd
        .flatten()
        .filter_map(|e| {
            let p = e.path();
            if !p.is_file() {
                return None;
            }
            let profile = agy_snapshot_profile(&p)?;
            Some((p, profile))
        })
        .collect();
    paths.sort_by(|a, b| a.0.cmp(&b.0));
    paths
        .into_iter()
        .map(|(path, profile)| Instance {
            id: format!("{AGY_SNAPSHOT_PREFIX}{}", path.display()),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: format!("Snapshot · {profile}"),
            home: path,
            bin: None,
            launcher: None,
            running: true,
            problem: None,
        })
        .collect()
}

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
        if name.contains(".bak") || name.contains(".tmp") || name.ends_with(".lock") {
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
            dirs.push(local.join("agy/bin"));
        }
        let sys_root = std::env::var_os("SystemRoot")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(r"C:\Windows"));
        dirs.push(sys_root.join(r"System32\OpenSSH"));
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

fn push_agy_conversations(
    inv: &mut Inventory,
    seen: &mut std::collections::HashSet<PathBuf>,
    dir: PathBuf,
    agent: String,
) {
    if !dir.is_dir() {
        return;
    }
    let real = std::fs::canonicalize(&dir).unwrap_or_else(|_| dir.clone());
    if seen.insert(real) {
        inv.agy_conversations.push((dir, agent));
    }
}

fn discover_agy_profiles(home: &Path, agy_bin: Option<PathBuf>, inv: &mut Inventory) {
    let mut seen_convs = std::collections::HashSet::new();
    // The IDE writes `antigravity`, the standalone CLI `antigravity-cli`, ACP `antigravity-acp`.
    let mut agy_home = None;
    for dir in ["antigravity", "antigravity-cli", "antigravity-acp"] {
        let d = home.join(".gemini").join(dir);
        let conv = d.join("conversations");
        if conv.is_dir() {
            push_agy_conversations(inv, &mut seen_convs, conv, "Antigravity".into());
            agy_home.get_or_insert(d);
        }
    }
    let agy_launcher = platform::agy_launcher();
    let agy_label = if agy_launcher.is_some() {
        "CLI + Desktop"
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
            bin: agy_bin.clone(),
            launcher: agy_launcher,
        });
    }

    // Secondary profiles run `agy` with a separate `$HOME` (e.g. `~/.agy-mikael`)
    // containing its own `.gemini` directory (and on macOS its own login keychain).
    let home_real = std::fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf());
    for (dir, suf) in merge_profile_dirs(home, ".agy", "agy", "AGY_HOME") {
        let dir_real = std::fs::canonicalize(&dir).unwrap_or_else(|_| dir.clone());
        if dir_real == home_real || !dir.join(".gemini").is_dir() {
            continue;
        }
        for sub in ["antigravity", "antigravity-cli", "antigravity-acp"] {
            let conv = dir.join(".gemini").join(sub).join("conversations");
            push_agy_conversations(
                inv,
                &mut seen_convs,
                conv,
                label("Antigravity", suf.clone()),
            );
        }
        inv.instances.push(Instance {
            id: format!("agy-cli:{}", dir.display()),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: label("CLI", suf),
            home: dir,
            running: agy_bin.is_some(),
            problem: agy_bin
                .is_none()
                .then(|| "agy not found on PATH".to_string()),
            bin: agy_bin.clone(),
            launcher: None,
        });
    }

    // T3 Code runs Antigravity over ACP with per-account userdata folders under
    // `~/.t3/userdata/providers/antigravity/<hash>/antigravity-acp/conversations`.
    let t3_root = home.join(".t3/userdata/providers/antigravity");
    if let Ok(rd) = std::fs::read_dir(&t3_root) {
        let mut provider_dirs: Vec<PathBuf> = rd
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.is_dir())
            .collect();
        provider_dirs.sort();
        for pdir in provider_dirs {
            for sub in ["antigravity-acp", "antigravity", "antigravity-cli"] {
                let conv = pdir.join(sub).join("conversations");
                push_agy_conversations(
                    inv,
                    &mut seen_convs,
                    conv,
                    "Antigravity · T3".into(),
                );
            }
        }
    }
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
        });
    }

    // Codex
    let codex_bin = find_bin("codex").or_else(platform::bundled_codex);
    let codex_app = platform::codex_desktop_installed();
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
            // The desktop app shares the default home, so this source is both.
            label: if codex_app && suf.is_none() {
                "CLI + Desktop".to_string()
            } else {
                label("CLI", suf)
            },
            home: dir,
            bin: codex_bin.clone(),
            launcher: None,
            running: codex_bin.is_some(),
            problem,
        });
    }

    // Antigravity (default $HOME + secondary `~/.agy-*` / `profiles.conf` profiles)
    let agy_bin = find_bin("agy");
    discover_agy_profiles(&home, agy_bin, &mut inv);
    inv.instances.extend(discover_agy_t3_in(&t3_cache_dir()));
    #[cfg(windows)]
    let ssh_slugs: std::collections::HashSet<String> = {
        let ssh_bin = find_bin("ssh");
        let ssh_instances = discover_agy_ssh_in(&home.join(".local/bin"), ssh_bin.as_deref());
        let slugs = ssh_instances
            .iter()
            .filter_map(|i| agy_ssh_profile(&i.home).map(|p| crate::limits::agy::profile_slug(&p)))
            .collect();
        inv.instances.extend(ssh_instances);
        slugs
    };
    #[cfg(not(windows))]
    let ssh_slugs: std::collections::HashSet<String> = std::collections::HashSet::new();

    for dir in agy_snapshot_dirs() {
        inv.instances
            .extend(discover_agy_snapshots_in(&dir).into_iter().filter(|i| {
                agy_snapshot_profile(&i.home)
                    .map(|p| !ssh_slugs.contains(&crate::limits::agy::profile_slug(&p)))
                    .unwrap_or(true)
            }));
    }

    #[cfg(target_os = "macos")]
    if platform::grok_bot_installed(&running) {
        discover_grok_desktops(
            &mut inv,
            &home.join("Library/Application Support"),
            &running,
        );
    }
    #[cfg(windows)]
    if let Some(base) =
        std::env::var_os("APPDATA").filter(|_| platform::grok_bot_installed(&running))
    {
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
        for d in [
            ".codex",
            ".codex-a",
            ".codexx",
            ".claude-b",
            ".claude-b.lock",
        ] {
            std::fs::create_dir_all(tmp.join(d)).unwrap();
        }
        let found: Vec<_> = dirs_with_prefix(&tmp, ".codex")
            .iter()
            .map(|p| p.file_name().unwrap().to_string_lossy().to_string())
            .collect();
        assert_eq!(found, [".codex", ".codex-a"]);
        assert_eq!(dirs_with_prefix(&tmp, ".claude"), [tmp.join(".claude-b")]);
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

    #[test]
    fn discovers_agy_snapshot_files() {
        let tmp = std::env::temp_dir().join(format!("ut-agysnap-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).unwrap();
        std::fs::write(tmp.join("agy-agy2.json"), "{}").unwrap();
        std::fs::write(tmp.join(".agy-hidden.json"), "{}").unwrap();
        std::fs::write(tmp.join("agy-agy2.json.tmp"), "{}").unwrap();
        std::fs::write(tmp.join("other.json"), "{}").unwrap();

        let found = discover_agy_snapshots_in(&tmp);
        assert_eq!(found.len(), 1);
        assert!(found[0].id.starts_with(AGY_SNAPSHOT_PREFIX));
        assert_eq!(found[0].provider, Provider::Antigravity);
        assert_eq!(found[0].label, "Snapshot · agy2");
        assert!(found[0].running);
        std::fs::remove_dir_all(&tmp).unwrap();
    }

    #[test]
    fn parses_agy_ssh_wrapper_and_ignores_non_ssh_scripts() {
        let cmd = r#"@echo off
ssh -t -i "C:\Users\Microsoft\.ssh\id_mikael2" -o StrictHostKeyChecking=no -o LogLevel=ERROR mikael2@127.0.0.1 "powershell.exe -NoLogo -ExecutionPolicy Bypass -File D:\developer\agent-tools\run-agy2.ps1 -WorkDir \"%CD%\" %*"
"#;
        let parsed = parse_agy_ssh_wrapper_content("agy2", cmd).expect("parsed ssh wrapper");
        assert_eq!(parsed.profile, "agy2");
        assert_eq!(parsed.slug, "agy2");
        assert_eq!(parsed.user, "mikael2");
        assert_eq!(parsed.host, "127.0.0.1");
        assert_eq!(
            parsed.key_path,
            PathBuf::from(r"C:\Users\Microsoft\.ssh\id_mikael2")
        );

        let runas = "@echo off\nrunas /user:mikael2 \"powershell.exe\"\n";
        assert!(parse_agy_ssh_wrapper_content("agy2-win", runas).is_none());
        assert_eq!(agy_ssh_profile(Path::new("agy.cmd")), None);
        assert_eq!(
            agy_ssh_profile(Path::new("agy2.cmd")).as_deref(),
            Some("agy2")
        );
    }

    #[test]
    fn discovers_agy_ssh_wrappers_in_dir() {
        let tmp = std::env::temp_dir().join(format!("ut-agyssh-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).unwrap();
        let key = tmp.join("id_mikael2");
        std::fs::write(&key, "dummy-key").unwrap();
        std::fs::write(
            tmp.join("agy2.cmd"),
            format!(
                "@echo off\nssh -t -i \"{}\" -o StrictHostKeyChecking=no mikael2@127.0.0.1 \"powershell.exe\"\n",
                key.display()
            ),
        )
        .unwrap();
        std::fs::write(
            tmp.join("agy.cmd"),
            "@echo off\nssh -i x mikael2@127.0.0.1\n",
        )
        .unwrap();
        std::fs::write(
            tmp.join("agy2-win.cmd"),
            "@echo off\nrunas /user:mikael2 cmd\n",
        )
        .unwrap();

        let found = discover_agy_ssh_in(
            &tmp,
            Some(Path::new(r"C:\Windows\System32\OpenSSH\ssh.exe")),
        );
        assert_eq!(found.len(), 1);
        assert!(found[0].id.starts_with(AGY_SSH_PREFIX));
        assert_eq!(found[0].provider, Provider::Antigravity);
        assert_eq!(found[0].label, "SSH · agy2");
        assert!(found[0].running);
        std::fs::remove_dir_all(&tmp).unwrap();
    }

    #[test]
    fn discovers_default_and_secondary_agy_profiles() {
        let tmp = std::env::temp_dir().join(format!("ut-agy-prof-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(tmp.join(".gemini/antigravity-cli/conversations")).unwrap();
        std::fs::create_dir_all(tmp.join(".agy-mikael/.gemini/antigravity-cli/conversations"))
            .unwrap();
        // Unrelated `.agy-*` directory without `.gemini` is ignored.
        std::fs::create_dir_all(tmp.join(".agy-empty")).unwrap();

        let mut inv = Inventory::default();
        discover_agy_profiles(&tmp, Some(PathBuf::from("/usr/local/bin/agy")), &mut inv);

        assert_eq!(inv.instances.len(), 2);
        assert_eq!(inv.instances[0].id, "agy-cli");
        assert!(inv.instances[0].label.starts_with("CLI"));
        assert_eq!(
            inv.instances[1].id,
            format!("agy-cli:{}", tmp.join(".agy-mikael").display())
        );
        assert_eq!(inv.instances[1].label, "CLI · mikael");
        assert_eq!(inv.instances[1].home, tmp.join(".agy-mikael"));
        assert_eq!(inv.agy_conversations.len(), 2);
        assert_eq!(inv.agy_conversations[1].1, "Antigravity · mikael");
        std::fs::remove_dir_all(tmp).unwrap();
    }

    #[test]
    fn discovers_t3_antigravity_acp_conversations() {
        let tmp = std::env::temp_dir().join(format!("ut-agy-t3-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        let t3_conv = tmp.join(".t3/userdata/providers/antigravity/abc123/antigravity-acp/conversations");
        std::fs::create_dir_all(&t3_conv).unwrap();

        let mut inv = Inventory::default();
        discover_agy_profiles(&tmp, Some(PathBuf::from("/usr/local/bin/agy")), &mut inv);

        assert_eq!(inv.agy_conversations.len(), 1);
        assert_eq!(inv.agy_conversations[0].0, t3_conv);
        assert_eq!(inv.agy_conversations[0].1, "Antigravity · T3");
        std::fs::remove_dir_all(tmp).unwrap();
    }

    #[test]
    fn discovers_enabled_t3_antigravity_caches() {
        let tmp = std::env::temp_dir().join(format!("ut-agy-t3-cache-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).unwrap();
        std::fs::write(
            tmp.join("antigravity.json"),
            r#"{
                "instanceId": "antigravity",
                "driver": "antigravity",
                "enabled": true,
                "displayName": "Antigravity",
                "auth": {"status": "authenticated", "email": "mikaelrisyad@gmail.com"},
                "usageLimits": {
                    "checkedAt": "2026-12-28T05:31:16.409Z",
                    "windows": [
                        {"id": "gemini-5h", "kind": "session", "label": "Session", "usedPercent": 0},
                        {"id": "gemini-weekly", "kind": "weekly", "label": "Weekly", "usedPercent": 42}
                    ]
                }
            }"#,
        )
        .unwrap();
        std::fs::write(
            tmp.join("antigravity_disabled.json"),
            r#"{
                "instanceId": "antigravity_disabled",
                "driver": "antigravity",
                "enabled": false,
                "displayName": "agy2",
                "auth": {"status": "unknown"},
                "usageLimits": null
            }"#,
        )
        .unwrap();

        let found = discover_agy_t3_in(&tmp);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].id, "agy-t3:antigravity");
        assert_eq!(found[0].label, "T3 Code");
        assert!(found[0].running);
        std::fs::remove_dir_all(tmp).unwrap();
    }
}
