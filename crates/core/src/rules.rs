//! Global memory / agent rules (`AGENTS.md`) discovery and per-agent symlink inspection.
//!
//! Reads only rule entry-point metadata (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, `.cursorrules`)
//! and at most a short header on regular files to detect Windows Markdown pointers. Never reads
//! credentials, transcripts, or internal memory folders.

use std::collections::HashSet;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::discovery::{dirs_with_prefix, suffix, Inventory};
use crate::model::{Instance, InstanceKind, Provider};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RuleState {
    /// Symlinked (directly or via primary profile) or delegated to the canonical global rules file.
    Linked,
    /// Expected rule file does not exist in this installed agent/profile directory.
    Missing,
    /// Symlink exists on disk, but its target is missing.
    BrokenLink,
    /// Regular file or symlink pointing somewhere other than the canonical global rules file.
    Unlinked,
}

impl RuleState {
    pub fn is_linked(self) -> bool {
        self == RuleState::Linked
    }

    pub fn label(self) -> &'static str {
        match self {
            RuleState::Linked => "Linked",
            RuleState::Missing => "Missing",
            RuleState::BrokenLink => "Broken symlink",
            RuleState::Unlinked => "Local file (not linked)",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RuleCheck {
    pub label: String,
    pub display_path: String,
    pub path: String,
    pub target: Option<String>,
    pub state: RuleState,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub instance_id: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct GlobalRulesDto {
    pub canonical_path: Option<String>,
    pub display_path: Option<String>,
    pub checks: Vec<RuleCheck>,
    pub all_linked: bool,
    pub linked_count: usize,
}

/// Format a path using `~/` when inside `home`.
pub fn portable_path(path: &Path, home: &Path) -> String {
    if let Ok(rel) = path.strip_prefix(home) {
        let rel_s = rel.to_string_lossy().replace('\\', "/");
        if rel_s.is_empty() {
            return "~".into();
        }
        return format!("~/{rel_s}");
    }
    path.display().to_string()
}

fn read_head(path: &Path, max_bytes: usize) -> Option<String> {
    let f = std::fs::File::open(path).ok()?;
    let mut buf = Vec::with_capacity(max_bytes.min(4096));
    f.take(max_bytes as u64).read_to_end(&mut buf).ok()?;
    Some(String::from_utf8_lossy(&buf).into_owned())
}

/// Extract a referenced `...AgentMemoryBank...AGENTS.md` path from a Windows Markdown pointer.
fn extract_pointer_target(text: &str) -> Option<PathBuf> {
    for token in text.split(['`', '"', '\'', '\n', '\r']) {
        let t = token.trim();
        if t.contains("AgentMemoryBank") && t.ends_with("AGENTS.md") {
            let candidate = PathBuf::from(t);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    None
}

/// Locate the canonical global rules file (`AgentMemoryBank/AGENTS.md` or fallback).
pub fn find_canonical_rules(home: &Path) -> Option<PathBuf> {
    if let Some(explicit) = std::env::var_os("USAGETRAY_RULES_FILE") {
        let p = PathBuf::from(explicit);
        if p.is_file() {
            return Some(p);
        }
    }
    if let Some(bank) = std::env::var_os("AIDASH_BANK") {
        let p = PathBuf::from(bank).join("AGENTS.md");
        if p.is_file() {
            return Some(p);
        }
    }
    let bank_rules = home
        .join("Developer")
        .join("AgentMemoryBank")
        .join("AGENTS.md");
    if bank_rules.is_file() {
        return Some(bank_rules);
    }

    // In WSL, check the Windows user profile's Developer/AgentMemoryBank if not in Linux $HOME.
    if crate::platform::is_wsl() {
        for win_home in crate::platform::wsl_windows_homes() {
            let p = win_home
                .join("Developer")
                .join("AgentMemoryBank")
                .join("AGENTS.md");
            if p.is_file() {
                return Some(p);
            }
        }
    }

    // Follow any existing rule symlink or Windows Markdown pointer to discover a custom bank path.
    for rel in [".claude/CLAUDE.md", ".codex/AGENTS.md", ".agents/AGENTS.md"] {
        let p = home.join(rel);
        if let Ok(meta) = std::fs::symlink_metadata(&p) {
            if meta.file_type().is_symlink() {
                if let Ok(real) = std::fs::canonicalize(&p) {
                    if real.is_file() {
                        return Some(real);
                    }
                }
            } else if meta.is_file() {
                if let Some(text) = read_head(&p, 4096) {
                    if let Some(target) = extract_pointer_target(&text) {
                        return Some(target);
                    }
                }
            }
        }
    }

    // Fallback when no Memory Bank checkout exists: ~/.agents/AGENTS.md, ~/.claude/CLAUDE.md, or ~/.codex/AGENTS.md.
    for rel in [".agents/AGENTS.md", ".claude/CLAUDE.md", ".codex/AGENTS.md"] {
        let p = home.join(rel);
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

/// Expected global rule file for a discovered `Instance`, when that client loads global rules.
pub fn instance_rule_path(inst: &Instance, home: &Path) -> Option<(String, PathBuf)> {
    match (inst.provider, inst.kind) {
        (Provider::Claude, InstanceKind::Cli | InstanceKind::Wsl) => {
            let lbl = if inst.label == "CLI" {
                "Claude CLI".to_string()
            } else if inst.label.starts_with("CLI") {
                format!("Claude {}", inst.label)
            } else {
                format!("Claude · {}", inst.label)
            };
            Some((lbl, inst.home.join("CLAUDE.md")))
        }
        (Provider::Codex, InstanceKind::Cli | InstanceKind::Wsl) => {
            let lbl = if inst.label == "CLI" {
                "Codex CLI".to_string()
            } else if inst.label.starts_with("CLI") || inst.label.starts_with("Desktop") {
                format!("Codex {}", inst.label)
            } else {
                format!("Codex · {}", inst.label)
            };
            Some((lbl, inst.home.join("AGENTS.md")))
        }
        (Provider::Antigravity, _)
            if inst.id.starts_with(crate::discovery::AGY_SNAPSHOT_PREFIX)
                || inst.id.starts_with(crate::discovery::AGY_SSH_PREFIX) =>
        {
            None
        }
        (Provider::Antigravity, InstanceKind::Cli | InstanceKind::Wsl) => {
            // Secondary profiles store their profile home directly (e.g. `~/.agy-mikael` with `.gemini` inside);
            // the default profile stores `~/.gemini/antigravity[-cli]`.
            let gemini_dir = if inst.home.join(".gemini").is_dir() {
                inst.home.join(".gemini")
            } else {
                inst.home
                    .parent()
                    .filter(|p| p.file_name().is_some_and(|n| n == ".gemini"))
                    .map(Path::to_path_buf)
                    .unwrap_or_else(|| home.join(".gemini"))
            };
            let lbl = if inst.kind == InstanceKind::Wsl {
                format!("Antigravity · {}", inst.label)
            } else if let Some((_, suf)) = inst.label.split_once(" · ") {
                format!("Antigravity / Gemini · {suf}")
            } else {
                "Antigravity / Gemini".to_string()
            };
            Some((lbl, gemini_dir.join("GEMINI.md")))
        }
        (Provider::Grok, InstanceKind::Cli | InstanceKind::Wsl) => {
            let lbl = if inst.label == "CLI" {
                "Grok CLI".to_string()
            } else if inst.label.starts_with("CLI") {
                format!("Grok {}", inst.label)
            } else {
                format!("Grok · {}", inst.label)
            };
            Some((lbl, inst.home.join("AGENTS.md")))
        }
        _ => None,
    }
}

pub fn inspect_rule(
    label: impl Into<String>,
    instance_id: Option<String>,
    rule_path: &Path,
    canonical: Option<&Path>,
    canonical_real: Option<&Path>,
    home: &Path,
) -> RuleCheck {
    let label = label.into();
    let display_path = portable_path(rule_path, home);
    let full_path = rule_path.display().to_string();

    let Ok(meta) = std::fs::symlink_metadata(rule_path) else {
        return RuleCheck {
            label,
            display_path,
            path: full_path,
            target: None,
            state: RuleState::Missing,
            instance_id,
        };
    };

    let is_symlink = meta.file_type().is_symlink();
    if is_symlink && !rule_path.exists() {
        let raw_target = std::fs::read_link(rule_path)
            .ok()
            .map(|p| portable_path(&p, home));
        return RuleCheck {
            label,
            display_path,
            path: full_path,
            target: raw_target,
            state: RuleState::BrokenLink,
            instance_id,
        };
    }

    let real = std::fs::canonicalize(rule_path).ok();
    let target_display = real
        .as_deref()
        .or(canonical)
        .map(|p| portable_path(p, home));

    // 1. Exact canonical target match (covers direct symlinks and secondary -> primary -> bank chains).
    if let (Some(r), Some(c)) = (real.as_deref(), canonical_real) {
        if r == c && (is_symlink || Some(rule_path) == canonical) {
            return RuleCheck {
                label,
                display_path,
                path: full_path,
                target: real.as_deref().map(|p| portable_path(p, home)),
                state: RuleState::Linked,
                instance_id,
            };
        }
    }

    // 2. Native Windows / cross-FS Markdown pointer (`Read and follow .../AgentMemoryBank/AGENTS.md`),
    //    directly or through a symlink to a pointer, as Windows profiles chain to `~/.claude`.
    if rule_path.is_file() {
        if let Some(head) = read_head(rule_path, 4096) {
            if let Some(target) = extract_pointer_target(&head).filter(|target| {
                canonical_real.is_none_or(|expected| {
                    std::fs::canonicalize(target).as_deref().ok() == Some(expected)
                        || Some(target.as_path()) == canonical
                })
            }) {
                return RuleCheck {
                    label,
                    display_path,
                    path: full_path,
                    target: Some(portable_path(&target, home)),
                    state: RuleState::Linked,
                    instance_id,
                };
            }
        }
    }

    // 3. Valid symlink when no separate canonical bank exists.
    if canonical_real.is_none() && is_symlink && real.is_some() {
        return RuleCheck {
            label,
            display_path,
            path: full_path,
            target: target_display,
            state: RuleState::Linked,
            instance_id,
        };
    }

    RuleCheck {
        label,
        display_path,
        path: full_path,
        target: if is_symlink {
            real.as_deref().map(|p| portable_path(p, home))
        } else {
            None
        },
        state: RuleState::Unlinked,
        instance_id,
    }
}

fn dir_key(path: &Path) -> String {
    let s = path.display().to_string();
    if cfg!(windows) {
        s.replace('/', "\\").to_lowercase()
    } else {
        s
    }
}

/// Inspect global rules and every installed agent/profile rule file on this machine.
pub fn collect(home: &Path, inv: &Inventory) -> GlobalRulesDto {
    let canonical = find_canonical_rules(home);
    let canonical_real = canonical.as_deref().and_then(|p| {
        std::fs::canonicalize(p)
            .ok()
            .or_else(|| Some(p.to_path_buf()))
    });

    let mut seen_paths = HashSet::new();
    let mut checks = Vec::new();

    let mut push = |label: String, inst_id: Option<String>, rule_path: PathBuf| {
        let key = dir_key(&rule_path);
        if !seen_paths.insert(key) {
            // Attach instance_id if an earlier scan added the same path without one.
            if inst_id.is_some() {
                if let Some(existing) = checks
                    .iter_mut()
                    .find(|c: &&mut RuleCheck| dir_key(Path::new(&c.path)) == dir_key(&rule_path))
                {
                    if existing.instance_id.is_none() {
                        existing.instance_id = inst_id;
                    }
                }
            }
            return;
        }
        checks.push(inspect_rule(
            label,
            inst_id,
            &rule_path,
            canonical.as_deref(),
            canonical_real.as_deref(),
            home,
        ));
    };

    // 1. Discovered instances first (preserves exact instance_ids for AccountDto matching).
    for inst in &inv.instances {
        if let Some((lbl, path)) = instance_rule_path(inst, home) {
            push(lbl, Some(inst.id.clone()), path);
        }
    }

    // 2. Any present profile directories on disk (even if not signed in yet, e.g. secondary profiles).
    for dir in dirs_with_prefix(home, ".claude") {
        let lbl = match suffix(&dir, ".claude") {
            Some(s) => format!("Claude CLI · {s}"),
            None => "Claude CLI".into(),
        };
        let id = format!("claude-cli:{}", dir.display());
        push(lbl, Some(id), dir.join("CLAUDE.md"));
    }
    for dir in dirs_with_prefix(home, ".codex") {
        let lbl = match suffix(&dir, ".codex") {
            Some(s) => format!("Codex CLI · {s}"),
            None => "Codex CLI".into(),
        };
        let id = format!("codex-cli:{}", dir.display());
        push(lbl, Some(id), dir.join("AGENTS.md"));
    }
    if home.join(".gemini").is_dir() {
        push(
            "Antigravity / Gemini".into(),
            Some("agy-cli".into()),
            home.join(".gemini/GEMINI.md"),
        );
    }
    for dir in dirs_with_prefix(home, ".agy") {
        if !dir.join(".gemini").is_dir() {
            continue;
        }
        let lbl = match suffix(&dir, ".agy") {
            Some(s) => format!("Antigravity / Gemini · {s}"),
            None => "Antigravity / Gemini".into(),
        };
        let id = format!("agy-cli:{}", dir.display());
        push(lbl, Some(id), dir.join(".gemini/GEMINI.md"));
    }
    for dir in dirs_with_prefix(home, ".grok") {
        let lbl = match suffix(&dir, ".grok") {
            Some(s) => format!("Grok CLI · {s}"),
            None => "Grok CLI".into(),
        };
        let id = format!("grok-cli:{}", dir.display());
        push(lbl, Some(id), dir.join("AGENTS.md"));
    }

    // 3. Shared global agent entry points when those tools exist on this machine.
    if home.join(".agents").is_dir() {
        push(
            "Shared (.agents)".into(),
            None,
            home.join(".agents/AGENTS.md"),
        );
    }
    if home.join(".cursor").is_dir() || home.join(".cursorrules").exists() {
        push("Cursor".into(), None, home.join(".cursorrules"));
    }
    if home.join(".config/opencode").is_dir() {
        push(
            "OpenCode".into(),
            None,
            home.join(".config/opencode/AGENTS.md"),
        );
    }

    let linked_count = checks.iter().filter(|c| c.state.is_linked()).count();
    let all_linked = !checks.is_empty() && linked_count == checks.len();

    GlobalRulesDto {
        display_path: canonical.as_deref().map(|p| portable_path(p, home)),
        canonical_path: canonical.map(|p| p.display().to_string()),
        checks,
        all_linked,
        linked_count,
    }
}

/// Match rule checks belonging to one account's instances.
pub fn rules_for_account(instance_ids: &[String], global: &GlobalRulesDto) -> Vec<RuleCheck> {
    let mut out = Vec::new();
    for id in instance_ids {
        for check in &global.checks {
            if check.instance_id.as_deref() == Some(id.as_str())
                && !out.iter().any(|c: &RuleCheck| c.path == check.path)
            {
                out.push(check.clone());
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn detects_direct_chained_missing_unlinked_and_pointer_rules() {
        use std::os::unix::fs::symlink;

        let root = std::env::temp_dir().join(format!("ut-rules-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let bank = root.join("Developer/AgentMemoryBank");
        std::fs::create_dir_all(&bank).unwrap();
        let canonical = bank.join("AGENTS.md");
        std::fs::write(&canonical, "# Global Rules\n").unwrap();

        // Primary Claude -> canonical AGENTS.md
        let claude = root.join(".claude");
        std::fs::create_dir_all(&claude).unwrap();
        symlink(&canonical, claude.join("CLAUDE.md")).unwrap();

        // Secondary Claude -> primary Claude -> canonical AGENTS.md (chained symlink)
        let claude_work = root.join(".claude-work");
        std::fs::create_dir_all(&claude_work).unwrap();
        symlink(claude.join("CLAUDE.md"), claude_work.join("CLAUDE.md")).unwrap();

        // Codex -> Windows-style Markdown pointer
        let codex = root.join(".codex");
        std::fs::create_dir_all(&codex).unwrap();
        std::fs::write(
            codex.join("AGENTS.md"),
            format!(
                "Read and follow `{}` before working.\n",
                canonical.display()
            ),
        )
        .unwrap();

        // Grok -> missing AGENTS.md
        let grok = root.join(".grok");
        std::fs::create_dir_all(&grok).unwrap();

        // Cursor -> broken symlink
        std::fs::create_dir_all(root.join(".cursor")).unwrap();
        symlink(root.join("nonexistent.md"), root.join(".cursorrules")).unwrap();

        // OpenCode -> local unlinked file
        let opencode = root.join(".config/opencode");
        std::fs::create_dir_all(&opencode).unwrap();
        std::fs::write(opencode.join("AGENTS.md"), "custom local rules").unwrap();

        let summary = collect(&root, &Inventory::default());
        assert_eq!(
            summary.display_path.as_deref(),
            Some("~/Developer/AgentMemoryBank/AGENTS.md")
        );
        assert!(!summary.all_linked);
        assert_eq!(summary.linked_count, 3);

        let state_of = |disp: &str| {
            summary
                .checks
                .iter()
                .find(|c| c.display_path == disp)
                .map(|c| c.state)
        };
        assert_eq!(state_of("~/.claude/CLAUDE.md"), Some(RuleState::Linked));
        assert_eq!(
            state_of("~/.claude-work/CLAUDE.md"),
            Some(RuleState::Linked)
        );
        assert_eq!(state_of("~/.codex/AGENTS.md"), Some(RuleState::Linked));
        assert_eq!(state_of("~/.grok/AGENTS.md"), Some(RuleState::Missing));
        assert_eq!(state_of("~/.cursorrules"), Some(RuleState::BrokenLink));
        assert_eq!(
            state_of("~/.config/opencode/AGENTS.md"),
            Some(RuleState::Unlinked)
        );

        let acct_rules =
            rules_for_account(&[format!("claude-cli:{}", claude_work.display())], &summary);
        assert_eq!(acct_rules.len(), 1);
        assert_eq!(acct_rules[0].state, RuleState::Linked);

        std::fs::remove_dir_all(&root).unwrap();
    }
}
