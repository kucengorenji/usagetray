//! WSL instances seen from Windows native. Only running distros are touched, because
//! reading `\\wsl.localhost\<distro>` would boot a stopped one.

use std::path::PathBuf;
use std::process::{Command, Stdio};

use crate::discovery::Inventory;
use crate::model::{Instance, InstanceKind, Launcher, Provider, WslTarget};

fn wsl_text(args: &[&str]) -> Option<String> {
    let out = Command::new("wsl.exe")
        .args(args)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()?;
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

pub fn discover(inv: &mut Inventory) {
    let Some(running) = wsl_text(&["-l", "--running", "-q"]).map(|s| names(&s)) else {
        return;
    };
    for distro in running {
        let Some(home) = wsl_text(&["-d", &distro, "--exec", "sh", "-c", "printf %s \"$HOME\""])
        else {
            continue;
        };
        let home = home.trim().to_string();
        let unc = PathBuf::from(format!(
            r"\\wsl.localhost\{distro}{}",
            home.replace('/', "\\")
        ));
        let Ok(rd) = std::fs::read_dir(&unc) else {
            continue;
        };
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            let path = e.path();
            let (provider, base) = if name == ".claude" || name.starts_with(".claude-") {
                (Provider::Claude, ".claude")
            } else if name == ".codex" || name.starts_with(".codex-") {
                (Provider::Codex, ".codex")
            } else {
                continue;
            };
            if !path.is_dir() {
                continue;
            }
            let suffix = name
                .strip_prefix(base)
                .unwrap_or("")
                .trim_start_matches('-');
            let label = if suffix.is_empty() {
                format!("WSL {distro}")
            } else {
                format!("WSL {distro} · {suffix}")
            };
            let linux_home = format!("{home}/{name}");
            let logged_in = match provider {
                Provider::Claude => {
                    path.join(".credentials.json").exists()
                        && (path.join(".claude.json").exists() || unc.join(".claude.json").exists())
                }
                _ => path.join("auth.json").exists(),
            };
            match provider {
                Provider::Claude if path.join("projects").is_dir() => inv
                    .claude_dirs
                    .push((path.clone(), format!("Claude {label}"))),
                Provider::Codex if path.join("sessions").is_dir() => inv
                    .codex_homes
                    .push((path.clone(), format!("Codex {label}"))),
                _ => {}
            }
            if !logged_in {
                continue;
            }
            inv.instances.push(Instance {
                id: format!("{}-wsl:{distro}:{linux_home}", provider.id()),
                provider,
                kind: InstanceKind::Wsl,
                label,
                home: path,
                bin: None,
                launcher: Some(launcher(&distro)),
                running: true,
                problem: None,
                wsl: Some(WslTarget {
                    distro: distro.clone(),
                    home: linux_home,
                }),
            });
        }
    }
}
