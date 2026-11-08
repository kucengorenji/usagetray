//! Find every Claude, Codex, Antigravity, Grok and Cursor instance on this machine without configuration.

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
}

impl Inventory {
    pub fn find(&self, id: &str) -> Option<&Instance> {
        self.instances.iter().find(|i| i.id == id)
    }
}

/// Suffix label for `~/.claude-work` → `work`.
fn suffix(dir: &Path, base: &str) -> Option<String> {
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

fn dirs_with_prefix(home: &Path, prefix: &str) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let Ok(rd) = std::fs::read_dir(home) else {
        return out;
    };
    for e in rd.flatten() {
        let name = e.file_name().to_string_lossy().to_string();
        if (name == prefix
            || name.starts_with(&format!("{prefix}-"))
            || name.starts_with(&format!("{prefix}_")))
            && e.path().is_dir()
        {
            out.push(e.path());
        }
    }
    out.sort();
    out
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
        home.join(".npm-global/bin"),
        home.join(".bun/bin"),
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
    ]);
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
    for dir in dirs_with_prefix(&home, ".claude") {
        let suf = suffix(&dir, ".claude");
        if dir.join("projects").is_dir() {
            inv.claude_dirs
                .push((dir.clone(), label("Claude CLI", suf.clone())));
        }
        let account = read_claude_account(&dir);
        let creds = dir.join(".credentials.json").exists();
        if account.is_none() && !creds {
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
    for dir in dirs_with_prefix(&home, ".codex") {
        let suf = suffix(&dir, ".codex");
        if dir.join("sessions").is_dir() {
            inv.codex_homes
                .push((dir.clone(), label("Codex CLI", suf.clone())));
        }
        if !dir.join("auth.json").is_file() {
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
    if agy_bin.is_some() || agy_home.is_some() {
        inv.instances.push(Instance {
            id: "agy-cli".into(),
            provider: Provider::Antigravity,
            kind: InstanceKind::Cli,
            label: "CLI".into(),
            home: agy_home.unwrap_or_else(|| home.join(".gemini/antigravity")),
            running: agy_bin.is_some(),
            problem: agy_bin
                .is_none()
                .then(|| "agy not found on PATH".to_string()),
            bin: agy_bin,
            launcher: platform::agy_launcher(),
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
    for dir in dirs_with_prefix(&home, ".grok") {
        let suf = suffix(&dir, ".grok");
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

    // Cursor: detected only; plan usage lives on Cursor's servers.
    let cursor_home = home.join(".cursor");
    let cursor_launcher = platform::cursor_launcher();
    if cursor_launcher.is_some() || cursor_home.is_dir() {
        inv.instances.push(Instance {
            id: "cursor-app".into(),
            provider: Provider::Cursor,
            kind: InstanceKind::Desktop,
            label: "App".into(),
            running: platform::cursor_running(&running),
            home: cursor_home,
            bin: None,
            launcher: cursor_launcher,
            problem: None,
            wsl: None,
        });
    }

    platform::discover_extra(&mut inv, &running);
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
}
