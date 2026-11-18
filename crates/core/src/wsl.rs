//! WSL instances seen from Windows native. Only running distros are touched, because
//! reading `\\wsl.localhost\<distro>` or running a command would boot a stopped one.
//!
//! Probes run with `wsl.exe --exec`, never through a shell: `wsl.exe -- <cmd>` re-parses the
//! command line with the user's login shell, which breaks quoting, and a login `bash` does
//! not load what `.zshrc` adds to `PATH` (nvm, for example). So one `sh` script finds each
//! CLI's absolute path first, and probes call that path directly.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::discovery::Inventory;
use crate::model::{Instance, InstanceKind, Launcher, Provider, WslTarget};

fn wsl_text(args: &[&str]) -> Option<String> {
    let mut c = Command::new("wsl.exe");
    c.args(args).stdin(Stdio::null()).stderr(Stdio::null());
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(crate::platform::CREATE_NO_WINDOW);
    }
    let out = c.output().ok()?;
    if !out.status.success() {
        return None;
    }
    Some(decode(&out.stdout))
}

/// `wsl.exe -l` prints UTF-16LE; commands run inside a distro print UTF-8.
fn decode(b: &[u8]) -> String {
    if b.len() >= 2 && b.iter().skip(1).step_by(2).take(8).all(|&x| x == 0) {
        let u: Vec<u16> = b
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .collect();
        String::from_utf16_lossy(&u)
    } else {
        String::from_utf8_lossy(b).into_owned()
    }
}

fn names(s: &str) -> Vec<String> {
    s.lines()
        .map(|l| {
            l.trim_matches(|c: char| c.is_whitespace() || c == '\0')
                .to_string()
        })
        .filter(|l| !l.is_empty())
        .collect()
}

pub fn launcher(distro: &str) -> Launcher {
    Launcher::Command {
        program: "wsl.exe".into(),
        args: vec!["-d".into(), distro.into(), "--exec".into(), "true".into()],
    }
}

/// `\\wsl.localhost\<distro>\home\me\.claude` for `/home/me/.claude`.
pub fn unc(distro: &str, linux_path: &str) -> PathBuf {
    let mut p = format!(r"\\wsl.localhost\{distro}");
    for part in linux_path.split('/').filter(|s| !s.is_empty()) {
        p.push('\\');
        p.push_str(part);
    }
    PathBuf::from(p)
}

/// Resolve WSL symlinks with Linux semantics, in one call per running distro.
pub fn resolve_rule_links(paths: &[&Path]) -> Vec<(usize, PathBuf)> {
    let mut by_distro = std::collections::BTreeMap::<&str, Vec<(usize, String)>>::new();
    let path_names: Vec<_> = paths.iter().map(|path| path.to_string_lossy()).collect();
    for (index, path) in path_names.iter().enumerate() {
        let Some((distro, path)) = path
            .strip_prefix(r"\\wsl.localhost\")
            .and_then(|path| path.split_once('\\'))
        else {
            continue;
        };
        by_distro
            .entry(distro)
            .or_default()
            .push((index, format!("/{}", path.replace('\\', "/"))));
    }
    if by_distro.is_empty() {
        return Vec::new();
    }
    let running = wsl_text(&["-l", "--running", "-q"])
        .map(|output| names(&output))
        .unwrap_or_default();
    let script = r#"
for path do
    windows_target=
    if [ -L "$path" ] && [ -f "$path" ]; then
        target=$(readlink -e -- "$path")
        [ -z "$target" ] || windows_target=$(wslpath -w "$target")
    fi
    printf '%s\n' "$windows_target"
done
"#;
    let mut resolved = Vec::new();
    for (distro, paths) in by_distro {
        if !running.iter().any(|name| name == distro) {
            continue;
        }
        let mut args = vec!["-d", distro, "--exec", "sh", "-c", script, "rules"];
        args.extend(paths.iter().map(|(_, path)| path.as_str()));
        if let Some(output) = wsl_text(&args) {
            for ((index, _), target) in paths.into_iter().zip(output.lines()) {
                if !target.is_empty() {
                    resolved.push((index, PathBuf::from(target)));
                }
            }
        }
    }
    resolved
}

/// Finds `$HOME`, every config dir, and each CLI's absolute path in one round trip.
const INVENTORY_SCRIPT: &str = r#"
first_exe() { for c in "$@"; do [ -n "$c" ] && [ -x "$c" ] && { echo "$c"; return; }; done; }
echo "home=$HOME"
echo "claude_bin=$(first_exe "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" "$HOME/.npm-global/bin/claude" "$HOME/.volta/bin/claude" "$HOME/.local/share/mise/shims/claude" "$HOME/.asdf/shims/claude" /home/linuxbrew/.linuxbrew/bin/claude /usr/local/bin/claude /usr/bin/claude)"
echo "codex_bin=$(first_exe "$HOME/.codex/packages/standalone/current/bin/codex" $(ls -1d "$HOME"/.nvm/versions/node/*/bin/codex 2>/dev/null | sort -V -r) "$HOME/.local/bin/codex" "$HOME/.npm-global/bin/codex" "$HOME/.bun/bin/codex" "$HOME/.volta/bin/codex" "$HOME/.local/share/mise/shims/codex" "$HOME/.asdf/shims/codex" /home/linuxbrew/.linuxbrew/bin/codex /usr/local/bin/codex /usr/bin/codex)"
echo "agy_bin=$(first_exe "$HOME/.local/bin/agy" "$HOME/.gemini/bin/agy" /home/linuxbrew/.linuxbrew/bin/agy /usr/local/bin/agy)"
for d in "$HOME"/.claude "$HOME"/.claude-* "$HOME"/.claude_* "$HOME"/.claude.*; do [ -d "$d" ] && echo "claude_dir=$d"; done
for d in "$HOME"/.codex "$HOME"/.codex-* "$HOME"/.codex_* "$HOME"/.codex.*; do [ -d "$d" ] && echo "codex_dir=$d"; done
for d in "$HOME"/.grok "$HOME"/.grok-* "$HOME"/.grok_* "$HOME"/.grok.*; do [ -d "$d" ] && echo "grok_dir=$d"; done
for d in "$HOME"/.gemini/antigravity-cli "$HOME"/.gemini/antigravity; do [ -d "$d/conversations" ] && echo "agy_dir=$d"; done
exit 0
"#;

#[derive(Debug, Default, PartialEq)]
struct DistroInventory {
    home: String,
    claude_bin: Option<String>,
    codex_bin: Option<String>,
    agy_bin: Option<String>,
    claude_dirs: Vec<String>,
    codex_dirs: Vec<String>,
    grok_dirs: Vec<String>,
    agy_dirs: Vec<String>,
}

fn parse_inventory(text: &str) -> Option<DistroInventory> {
    let mut inv = DistroInventory::default();
    for line in text.lines() {
        let Some((k, v)) = line.trim().split_once('=') else {
            continue;
        };
        let v = v.trim().to_string();
        if v.is_empty() {
            continue;
        }
        match k {
            "home" => inv.home = v,
            "claude_bin" => inv.claude_bin = Some(v),
            "codex_bin" => inv.codex_bin = Some(v),
            "agy_bin" => inv.agy_bin = Some(v),
            "claude_dir" => inv.claude_dirs.push(v),
            "codex_dir" => inv.codex_dirs.push(v),
            "grok_dir" => inv.grok_dirs.push(v),
            "agy_dir" => inv.agy_dirs.push(v),
            _ => {}
        }
    }
    (!inv.home.is_empty()).then_some(inv)
}

/// `WSL Ubuntu` or `WSL Ubuntu · work` for `~/.claude-work`.
fn label(distro: &str, dir: &str, base: &str) -> String {
    let name = dir.rsplit('/').next().unwrap_or(dir);
    let suffix = name
        .strip_prefix(base)
        .unwrap_or("")
        .trim_start_matches(['-', '_', '.']);
    if suffix.is_empty() {
        format!("WSL {distro}")
    } else {
        format!("WSL {distro} · {suffix}")
    }
}

pub fn discover(inv: &mut Inventory) {
    let Some(running) = wsl_text(&["-l", "--running", "-q"]).map(|s| names(&s)) else {
        return;
    };
    for distro in running {
        let Some(d) = wsl_text(&["-d", &distro, "--exec", "sh", "-c", INVENTORY_SCRIPT])
            .and_then(|t| parse_inventory(&t))
        else {
            continue;
        };
        add_distro(inv, &distro, &d);
    }
}

fn add_distro(inv: &mut Inventory, distro: &str, d: &DistroInventory) {
    let target = |home: &str| WslTarget {
        distro: distro.to_string(),
        home: home.to_string(),
    };
    for dir in &d.claude_dirs {
        let path = unc(distro, dir);
        let label = label(distro, dir, ".claude");
        if path.join("projects").is_dir() {
            inv.claude_dirs
                .push((path.clone(), format!("Claude {label}")));
        }
        // The default dir keeps its account in `$HOME/.claude.json`, custom ones inside.
        let signed_in = path.join(".credentials.json").exists()
            || crate::discovery::read_claude_account(&path).is_some();
        if !signed_in {
            continue;
        }
        inv.instances.push(Instance {
            id: format!("claude-wsl:{distro}:{dir}"),
            provider: Provider::Claude,
            kind: InstanceKind::Wsl,
            label,
            home: path,
            bin: d.claude_bin.as_ref().map(PathBuf::from),
            launcher: Some(launcher(distro)),
            running: d.claude_bin.is_some(),
            problem: d
                .claude_bin
                .is_none()
                .then(|| format!("claude CLI not found in {distro}")),
            wsl: Some(target(dir)),
        });
    }
    for dir in &d.codex_dirs {
        let path = unc(distro, dir);
        let label = label(distro, dir, ".codex");
        if path.join("sessions").is_dir() {
            inv.codex_homes
                .push((path.clone(), format!("Codex {label}")));
        }
        if !crate::discovery::codex_signed_in(&path) {
            continue;
        }
        inv.instances.push(Instance {
            id: format!("codex-wsl:{distro}:{dir}"),
            provider: Provider::Codex,
            kind: InstanceKind::Wsl,
            label,
            home: path,
            bin: d.codex_bin.as_ref().map(PathBuf::from),
            launcher: Some(launcher(distro)),
            running: d.codex_bin.is_some(),
            problem: d
                .codex_bin
                .is_none()
                .then(|| format!("codex CLI not found in {distro}")),
            wsl: Some(target(dir)),
        });
    }
    for dir in &d.grok_dirs {
        let path = unc(distro, dir);
        let label = label(distro, dir, ".grok");
        if path.join("sessions").is_dir() {
            inv.grok_homes.push((path.clone(), format!("Grok {label}")));
        }
        if !path.join("auth.json").is_file() && !path.join("logs").is_dir() {
            continue;
        }
        inv.instances.push(Instance {
            id: format!("grok-wsl:{distro}:{dir}"),
            provider: Provider::Grok,
            kind: InstanceKind::Wsl,
            label,
            home: path,
            bin: None,
            launcher: Some(launcher(distro)),
            running: true,
            problem: None,
            wsl: Some(target(dir)),
        });
    }
    for dir in &d.agy_dirs {
        inv.agy_conversations.push((
            unc(distro, &format!("{dir}/conversations")),
            format!("Antigravity WSL {distro}"),
        ));
    }
    if let Some(bin) = &d.agy_bin {
        let home = d
            .agy_dirs
            .first()
            .cloned()
            .unwrap_or_else(|| format!("{}/.gemini/antigravity-cli", d.home));
        inv.instances.push(Instance {
            id: format!("agy-wsl:{distro}"),
            provider: Provider::Antigravity,
            kind: InstanceKind::Wsl,
            label: format!("WSL {distro}"),
            home: unc(distro, &home),
            bin: Some(PathBuf::from(bin)),
            launcher: Some(launcher(distro)),
            running: true,
            problem: None,
            wsl: Some(target(&home)),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unc_paths() {
        assert_eq!(
            unc("Ubuntu", "/home/me/.claude"),
            PathBuf::from(r"\\wsl.localhost\Ubuntu\home\me\.claude")
        );
    }

    #[test]
    fn inventory_lines() {
        let text = "home=/home/me\nclaude_bin=/home/me/.local/bin/claude\ncodex_bin=\n\
                    claude_dir=/home/me/.claude\nclaude_dir=/home/me/.claude-work\n\
                    agy_dir=/home/me/.gemini/antigravity-cli\n";
        let inv = parse_inventory(text).unwrap();
        assert_eq!(inv.home, "/home/me");
        assert_eq!(
            inv.claude_bin.as_deref(),
            Some("/home/me/.local/bin/claude")
        );
        assert_eq!(inv.codex_bin, None);
        assert_eq!(inv.claude_dirs.len(), 2);
        assert_eq!(inv.agy_dirs, ["/home/me/.gemini/antigravity-cli"]);
        assert!(parse_inventory("claude_bin=/x\n").is_none());
    }

    #[test]
    fn labels() {
        assert_eq!(label("Ubuntu", "/home/me/.claude", ".claude"), "WSL Ubuntu");
        assert_eq!(
            label("Ubuntu", "/home/me/.codex-work", ".codex"),
            "WSL Ubuntu · work"
        );
    }
}
