//! OS-specific pieces: data dir, process list, desktop app locations, launchers, notifications.

use std::path::PathBuf;

use crate::discovery::Inventory;
use crate::model::Launcher;
#[cfg(any(target_os = "macos", windows))]
use crate::util::home_dir;

pub fn data_dir() -> PathBuf {
    if let Some(d) = std::env::var_os("USAGETRAY_DATA_DIR") {
        return PathBuf::from(d);
    }
    #[cfg(target_os = "macos")]
    {
        home_dir().join("Library/Application Support/UsageTray")
    }
    #[cfg(windows)]
    {
        std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)
            .unwrap_or_else(|| home_dir().join("AppData/Local"))
            .join("UsageTray")
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| crate::util::home_dir().join(".local/share"))
            .join("usagetray")
    }
}

pub fn is_wsl() -> bool {
    cfg!(target_os = "linux")
        && std::fs::read_to_string("/proc/sys/kernel/osrelease")
            .map(|s| s.to_lowercase().contains("microsoft"))
            .unwrap_or(false)
}

pub fn os_label() -> &'static str {
    if is_wsl() {
        "WSL"
    } else if cfg!(target_os = "macos") {
        "macOS"
    } else if cfg!(windows) {
        "Windows"
    } else {
        "Linux"
    }
}

/// Command lines of running processes, joined with spaces.
pub fn process_cmdlines() -> Vec<String> {
    use sysinfo::{ProcessRefreshKind, ProcessesToUpdate, System, UpdateKind};
    let Ok(mut sys) = System::new() else {
        return Vec::new();
    };
    sys.refresh_processes_specifics(
        ProcessesToUpdate::All,
        true,
        ProcessRefreshKind::nothing().with_cmd(UpdateKind::Always),
    );
    sys.processes()
        .values()
        .map(|p| {
            p.cmd()
                .iter()
                .map(|s| s.to_string_lossy())
                .collect::<Vec<_>>()
                .join(" ")
        })
        .filter(|s| !s.is_empty())
        .collect()
}

pub fn claude_desktop_dirs() -> Vec<PathBuf> {
    #[allow(unused_mut)]
    let mut out = Vec::new();
    #[cfg(target_os = "macos")]
    {
        let base = home_dir().join("Library/Application Support");
        if let Ok(rd) = std::fs::read_dir(&base) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().to_string();
                if name.starts_with("Claude") && e.path().is_dir() {
                    out.push(e.path());
                }
            }
        }
    }
    #[cfg(windows)]
    {
        let local = std::env::var_os("LOCALAPPDATA").map(PathBuf::from);
        let roaming = std::env::var_os("APPDATA").map(PathBuf::from);
        if let Some(l) = &local {
            if let Ok(rd) = std::fs::read_dir(l.join("Claude-Data")) {
                for e in rd.flatten() {
                    if e.file_name().to_string_lossy().starts_with("claude_") {
                        out.push(e.path());
                    }
                }
            }
        }
        if let Some(r) = &roaming {
            out.push(r.join("Claude"));
        }
        if let Ok(rd) = std::fs::read_dir(home_dir().join("ClaudeProfiles")) {
            for e in rd.flatten() {
                out.push(e.path().join("UserData"));
            }
        }
    }
    out.sort();
    out
}

pub fn claude_desktop_launcher(dir: &std::path::Path) -> Option<Launcher> {
    #[cfg(target_os = "macos")]
    {
        let needle = dir.display().to_string();
        for apps in [
            PathBuf::from("/Applications"),
            home_dir().join("Applications"),
        ] {
            let Ok(rd) = std::fs::read_dir(&apps) else {
                continue;
            };
            for e in rd.flatten() {
                let app = e.path();
                if !app.extension().is_some_and(|x| x == "app")
                    || !e.file_name().to_string_lossy().starts_with("Claude")
                {
                    continue;
                }
                let Ok(bins) = std::fs::read_dir(app.join("Contents/MacOS")) else {
                    continue;
                };
                for b in bins.flatten() {
                    let meta = b.metadata().ok();
                    if meta.is_some_and(|m| m.len() < 64 * 1024) {
                        if let Ok(s) = std::fs::read_to_string(b.path()) {
                            if s.contains(&needle) {
                                return Some(Launcher::MacApp {
                                    app: app.display().to_string(),
                                });
                            }
                        }
                    }
                }
            }
        }
        if dir.file_name().is_some_and(|n| n == "Claude") {
            let app = PathBuf::from("/Applications/Claude.app");
            if app.exists() {
                return Some(Launcher::MacApp {
                    app: app.display().to_string(),
                });
            }
        }
        None
    }
    #[cfg(windows)]
    {
        let parent = dir.parent()?;
        for name in ["launch.ps1", "Launch.ps1"] {
            let p = parent.join(name);
            if p.is_file() {
                return Some(Launcher::Command {
                    program: "powershell.exe".into(),
                    args: vec![
                        "-NoProfile".into(),
                        "-ExecutionPolicy".into(),
                        "Bypass".into(),
                        "-File".into(),
                        p.display().to_string(),
                    ],
                });
            }
        }
        let exe = std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)?
            .join("AnthropicClaude/claude.exe");
        exe.is_file().then(|| Launcher::Command {
            program: exe.display().to_string(),
            args: vec![],
        })
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        let _ = dir;
        None
    }
}

/// Codex CLI shipped inside the desktop app, when it is not on `PATH`.
pub fn bundled_codex() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
        ]
        .into_iter()
        .map(PathBuf::from)
        .find(|p| p.is_file())
    }
    #[cfg(not(target_os = "macos"))]
    {
        None
    }
}

pub fn agy_launcher() -> Option<Launcher> {
    None
}

pub fn launch(l: &Launcher) -> anyhow::Result<()> {
    use std::process::{Command, Stdio};
    let mut c = match l {
        Launcher::MacApp { app } => {
            let mut c = Command::new("open");
            c.arg("-a").arg(app);
            c
        }
        Launcher::Command { program, args } => {
            let mut c = Command::new(program);
            c.args(args);
            c
        }
    };
    c.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    c.spawn()?;
    Ok(())
}

/// Desktop notification. GUI frontends can replace this with a native API.
pub fn notify(title: &str, body: &str) {
    use std::process::{Command, Stdio};
    let mut c;
    if cfg!(target_os = "macos") {
        let esc = |s: &str| s.replace('\\', "\\\\").replace('"', "\\\"");
        c = Command::new("osascript");
        c.arg("-e").arg(format!(
            "display notification \"{}\" with title \"{}\"",
            esc(body),
            esc(title)
        ));
    } else if cfg!(windows) || is_wsl() {
        c = Command::new("powershell.exe");
        c.args([
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            &windows_toast_script(title, body),
        ]);
    } else {
        c = Command::new("notify-send");
        c.args(["-a", "UsageTray", title, body]);
    }
    let _ = c
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
}

fn windows_toast_script(title: &str, body: &str) -> String {
    let q = |s: &str| s.replace('\'', "''");
    format!(
        "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null; \
         $t = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02); \
         $x = $t.GetElementsByTagName('text'); \
         $x.Item(0).AppendChild($t.CreateTextNode('{}')) > $null; \
         $x.Item(1).AppendChild($t.CreateTextNode('{}')) > $null; \
         [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}}\\WindowsPowerShell\\v1.0\\powershell.exe').Show([Windows.UI.Notifications.ToastNotification]::new($t))",
        q(title),
        q(body)
    )
}

/// Platform-only discovery: WSL distros when running on Windows.
#[allow(unused_variables)]
pub fn discover_extra(inv: &mut Inventory, running: &[String]) {
    #[cfg(windows)]
    crate::wsl::discover(inv);
}
