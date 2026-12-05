//! OS-specific pieces: data dir, process list, desktop app locations, launchers, notifications.

use std::path::PathBuf;

use crate::discovery::Inventory;
use crate::model::Launcher;
#[cfg(any(target_os = "macos", windows))]
use crate::util::home_dir;

/// Seconds since the machine last woke from sleep, dark wakes included. `None` when the OS
/// does not report it or the machine has not slept since boot.
#[cfg(target_os = "macos")]
pub fn secs_since_wake() -> Option<u64> {
    let mut tv = libc::timeval {
        tv_sec: 0,
        tv_usec: 0,
    };
    let mut len = std::mem::size_of::<libc::timeval>();
    // SAFETY: `kern.waketime` is a `struct timeval`; the buffer and its length match it.
    let rc = unsafe {
        libc::sysctlbyname(
            c"kern.waketime".as_ptr(),
            (&mut tv as *mut libc::timeval).cast(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if rc != 0 || tv.tv_sec <= 0 {
        return None;
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()?
        .as_secs() as i64;
    Some((now - tv.tv_sec).max(0) as u64)
}

#[cfg(not(target_os = "macos"))]
pub fn secs_since_wake() -> Option<u64> {
    None
}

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
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        let base = crate::util::home_dir().join(".config");
        if let Ok(rd) = std::fs::read_dir(&base) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().to_string();
                if name.starts_with("Claude") && e.path().is_dir() {
                    out.push(e.path());
                }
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
        // A profile folder `ClaudeProfiles\<name>\UserData` has a Start menu shortcut or
        // a launch script; the default profile opens the installed app.
        if let Some(name) = profile_name(dir) {
            let root = dir.parent()?;
            return start_menu_shortcut(&format!("Claude ({name})"))
                .or_else(|| powershell_script(&root.join("launch.ps1")));
        }
        if let Some(family) = package_family("Claude_") {
            return Some(shell_open(&format!(r"shell:AppsFolder\{family}!Claude")));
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

/// True when the Codex desktop app is installed. It keeps its login and limits in the
/// default `~/.codex`, the same home the CLI uses, so one probe reads both.
pub fn codex_desktop_installed() -> bool {
    #[cfg(windows)]
    {
        package_family("OpenAI.Codex_").is_some()
    }
    #[cfg(target_os = "macos")]
    {
        std::path::Path::new("/Applications/Codex.app").is_dir()
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        false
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
    #[cfg(windows)]
    {
        // The Codex desktop app keeps a full `codex.exe` in the default home; take the newest.
        let home = home_dir().join(".codex");
        [
            home.join(r".sandbox-bin\codex.exe"),
            home.join(r"plugins\.plugin-appserver\codex.exe"),
        ]
        .into_iter()
        .filter_map(|p| Some((std::fs::metadata(&p).ok()?.modified().ok()?, p)))
        .max_by_key(|(t, _)| *t)
        .map(|(_, p)| p)
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        None
    }
}

/// The installed Antigravity app: the agent app first, then the older IDE.
pub fn agy_launcher() -> Option<Launcher> {
    #[cfg(windows)]
    {
        let programs = std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)?
            .join("Programs");
        [
            programs.join(r"antigravity\Antigravity.exe"),
            programs.join(r"Antigravity IDE\Antigravity IDE.exe"),
        ]
        .into_iter()
        .find(|exe| exe.is_file())
        .map(|exe| Launcher::Command {
            program: exe.display().to_string(),
            args: vec![],
        })
    }
    #[cfg(not(windows))]
    {
        None
    }
}

/// The installed Cursor app, if any.
pub fn cursor_launcher() -> Option<Launcher> {
    #[cfg(target_os = "macos")]
    {
        [
            PathBuf::from("/Applications/Cursor.app"),
            home_dir().join("Applications/Cursor.app"),
        ]
        .iter()
        .any(|p| p.is_dir())
        .then(|| Launcher::MacApp {
            app: "Cursor".into(),
        })
    }
    #[cfg(windows)]
    {
        let exe = std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)?
            .join(r"Programs\cursor\Cursor.exe");
        exe.is_file().then(|| Launcher::Command {
            program: exe.display().to_string(),
            args: vec![],
        })
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        None
    }
}

/// Whether the Cursor editor is open (its main process, not a helper).
pub fn cursor_running(cmdlines: &[String]) -> bool {
    cmdlines.iter().any(|c| {
        let c = c.to_lowercase();
        !c.contains("--type=")
            && (c.contains("cursor.app/contents/macos/cursor") || c.contains("\\cursor.exe"))
    })
}

#[cfg(target_os = "macos")]
pub fn grok_bot_installed(cmdlines: &[String]) -> bool {
    cmdlines
        .iter()
        .any(|line| line.contains("/Grok Bot.app/Contents/MacOS/Grok Bot"))
        || [
            PathBuf::from("/Applications/Grok Bot.app"),
            home_dir().join("Applications/Grok Bot.app"),
        ]
        .iter()
        .any(|bundle| bundle.join("Contents/MacOS/Grok Bot").is_file())
}

#[cfg(windows)]
pub fn grok_bot_installed(cmdlines: &[String]) -> bool {
    cmdlines
        .iter()
        .any(|line| line.to_ascii_lowercase().contains(r"\grok bot.exe"))
        || [
            ("LOCALAPPDATA", r"Programs\Grok Bot\Grok Bot.exe"),
            ("ProgramFiles", r"Grok Bot\Grok Bot.exe"),
            ("ProgramFiles(x86)", r"Grok Bot\Grok Bot.exe"),
        ]
        .into_iter()
        .filter_map(|(root, relative)| {
            std::env::var_os(root).map(|p| PathBuf::from(p).join(relative))
        })
        .any(|exe| exe.is_file())
}

/// Profile name for a desktop data dir that lives in a per-profile folder
/// (`ClaudeProfiles\<name>\UserData` on Windows or `/mnt/c/Users/.../ClaudeProfiles/<name>/UserData` in WSL).
pub fn profile_name(dir: &std::path::Path) -> Option<String> {
    if !(cfg!(windows) || is_wsl()) || dir.file_name()? != "UserData" {
        return None;
    }
    Some(dir.parent()?.file_name()?.to_string_lossy().into_owned())
}

/// Whether a desktop app runs with this data dir. Electron helpers carry `--type=`; only the
/// main process identifies a profile. The default profile has no `--user-data-dir` at all.
pub fn desktop_running(dir: &std::path::Path, cmdlines: &[String]) -> bool {
    let norm = |s: &str| {
        let s = s.replace('"', "");
        if cfg!(windows) {
            s.replace('/', "\\").to_lowercase()
        } else {
            s
        }
    };
    let wanted = norm(&format!("--user-data-dir={}", dir.display()));
    let wanted = wanted.trim_end_matches(['\\', '/']);
    let lines: Vec<String> = cmdlines.iter().map(|c| norm(c)).collect();
    if lines.iter().any(|c| c.contains(wanted)) {
        return true;
    }
    if cfg!(windows) && profile_name(dir).is_none() {
        let markers = [r"\windowsapps\claude_", r"\anthropicclaude\"];
        return lines.iter().any(|c| {
            c.contains("claude.exe")
                && markers.iter().any(|m| c.contains(m))
                && !c.contains("--type=")
                && !c.contains("--user-data-dir")
        });
    }
    false
}

#[cfg(windows)]
fn shell_open(target: &str) -> Launcher {
    Launcher::Command {
        program: "explorer.exe".into(),
        args: vec![target.into()],
    }
}

#[cfg(windows)]
fn start_menu_shortcut(name: &str) -> Option<Launcher> {
    let lnk = std::env::var_os("APPDATA")
        .map(PathBuf::from)?
        .join(r"Microsoft\Windows\Start Menu\Programs")
        .join(format!("{name}.lnk"));
    lnk.is_file()
        .then(|| shell_open(&lnk.display().to_string()))
}

#[cfg(windows)]
fn powershell_script(p: &std::path::Path) -> Option<Launcher> {
    p.is_file().then(|| Launcher::Command {
        program: "powershell.exe".into(),
        args: [
            "-NoProfile",
            "-WindowStyle",
            "Hidden",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ]
        .into_iter()
        .map(String::from)
        .chain([p.display().to_string()])
        .collect(),
    })
}

/// `Claude_pzs8sxrjxfjjc` from the app execution alias folder of an MSIX package.
#[cfg(windows)]
fn package_family(prefix: &str) -> Option<String> {
    let aliases = std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)?
        .join(r"Microsoft\WindowsApps");
    std::fs::read_dir(aliases)
        .ok()?
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .find(|n| n.starts_with(prefix))
}

/// Codex desktop profiles made by a `Codex - <Name>` launcher:
/// `Documents\Codex\Profiles\<Name>\{codex-home,user-data}`.
#[cfg(windows)]
fn codex_profiles(inv: &mut Inventory) {
    use crate::model::{Instance, InstanceKind, Provider};
    let bin = crate::discovery::find_bin("codex").or_else(bundled_codex);
    let docs = [
        home_dir().join("Documents"),
        home_dir().join(r"OneDrive\Documents"),
    ];
    let mut roots: Vec<PathBuf> = docs
        .iter()
        .filter_map(|d| std::fs::read_dir(d.join(r"Codex\Profiles")).ok())
        .flat_map(|rd| rd.flatten().map(|e| e.path()))
        .filter(|p| p.is_dir())
        .collect();
    roots.sort();
    for root in roots {
        let home = root.join("codex-home");
        let name = root
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        let label = format!("Desktop · {name}");
        if home.join("sessions").is_dir() {
            inv.codex_homes
                .push((home.clone(), format!("Codex {label}")));
        }
        if !home.join("auth.json").is_file() {
            continue;
        }
        inv.instances.push(Instance {
            id: format!("codex-cli:{}", home.display()),
            provider: Provider::Codex,
            kind: InstanceKind::Cli,
            label,
            launcher: start_menu_shortcut(&format!("Codex - {name}"))
                .or_else(|| powershell_script(&root.join("launch.ps1"))),
            home,
            bin: bin.clone(),
            running: bin.is_some(),
            problem: bin.is_none().then(|| "codex.exe not found".to_string()),
        });
    }
}

/// Process creation flag that keeps a console program from opening a window. A GUI app has
/// no console to share, so without it every `wsl.exe` or `powershell.exe` it starts would
/// pop up a terminal.
#[cfg(windows)]
pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// Start `c` without a console window on Windows; GUI programs still show their windows.
fn quiet(c: &mut std::process::Command) -> &mut std::process::Command {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(CREATE_NO_WINDOW);
    }
    c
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
    quiet(&mut c)
        .stdin(Stdio::null())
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
    let _ = quiet(&mut c)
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

/// Windows user profile folders visible from WSL (`/mnt/c/Users/<name>`), without spawning
/// a Windows process.
pub fn wsl_windows_homes() -> Vec<PathBuf> {
    if !is_wsl() {
        return Vec::new();
    }
    if let Some(explicit) = std::env::var_os("AIDASH_WIN_HOME").map(PathBuf::from) {
        if explicit.is_dir() {
            return vec![explicit];
        }
    }
    let Ok(rd) = std::fs::read_dir("/mnt/c/Users") else {
        return Vec::new();
    };
    let skip = ["All Users", "Default", "Default User", "Public"];
    let mut homes: Vec<PathBuf> = rd
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.is_dir()
                && p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| !n.starts_with('.') && !skip.contains(&n))
        })
        .collect();
    homes.sort();
    homes
}

#[cfg(target_os = "linux")]
fn discover_windows_from_wsl(inv: &mut Inventory) {
    use crate::discovery::{dirs_with_prefix, suffix};
    use crate::model::{Instance, InstanceKind, Provider};

    for win_home in wsl_windows_homes() {
        // Claude Desktop passive histories on Windows.
        let mut desktop_dirs = Vec::new();
        if let Ok(rd) = std::fs::read_dir(win_home.join("AppData/Local/Claude-Data")) {
            for e in rd.flatten() {
                if e.file_name().to_string_lossy().starts_with("claude_") {
                    desktop_dirs.push(e.path());
                }
            }
        }
        desktop_dirs.push(win_home.join("AppData/Roaming/Claude"));
        if let Ok(rd) = std::fs::read_dir(win_home.join("ClaudeProfiles")) {
            for e in rd.flatten() {
                desktop_dirs.push(e.path().join("UserData"));
            }
        }
        desktop_dirs.sort();
        for dir in desktop_dirs {
            if !dir.join("plan-usage-history.json").is_file() {
                continue;
            }
            let lbl = match profile_name(&dir) {
                Some(p) => format!("Windows Desktop · {p}"),
                None => "Windows Desktop".into(),
            };
            inv.instances.push(Instance {
                id: format!("claude-desktop:{}", dir.display()),
                provider: Provider::Claude,
                kind: InstanceKind::Desktop,
                label: lbl,
                launcher: None,
                home: dir,
                bin: None,
                running: false,
                problem: None,
            });
        }

        // Grok Bot desktop caches on Windows.
        if let Ok(rd) = std::fs::read_dir(win_home.join("AppData/Roaming")) {
            let mut dirs: Vec<_> = rd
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
                let lbl = match suffix(&dir, "Grok Bot") {
                    Some(s) => format!("Windows Desktop · {s}"),
                    None => "Windows Desktop".into(),
                };
                inv.instances.push(Instance {
                    id: format!("grok-desktop:{}", dir.display()),
                    provider: Provider::Grok,
                    kind: InstanceKind::Desktop,
                    label: lbl,
                    running: false,
                    home: dir,
                    bin: None,
                    launcher: None,
                    problem: None,
                });
            }
        }

        // Windows Claude CLI transcript folders.
        for dir in dirs_with_prefix(&win_home, ".claude") {
            let lbl = match suffix(&dir, ".claude") {
                Some(s) => format!("Claude Windows · {s}"),
                None => "Claude Windows".into(),
            };
            if dir.join("projects").is_dir() {
                inv.claude_dirs.push((dir, lbl));
            }
        }

        // Windows Codex CLI / Desktop profile homes (passive rollout fallback + token history).
        let mut codex_dirs: Vec<(PathBuf, String)> = dirs_with_prefix(&win_home, ".codex")
            .into_iter()
            .map(|d| {
                let lbl = match suffix(&d, ".codex") {
                    Some(s) => format!("Windows CLI · {s}"),
                    None => "Windows CLI".into(),
                };
                (d, lbl)
            })
            .collect();
        for docs in [
            win_home.join("Documents"),
            win_home.join("OneDrive/Documents"),
        ] {
            if let Ok(rd) = std::fs::read_dir(docs.join("Codex/Profiles")) {
                for e in rd.flatten() {
                    let root = e.path();
                    let home = root.join("codex-home");
                    if home.is_dir() {
                        let name = root
                            .file_name()
                            .map(|n| n.to_string_lossy().into_owned())
                            .unwrap_or_default();
                        codex_dirs.push((home, format!("Windows Desktop · {name}")));
                    }
                }
            }
        }
        for (dir, lbl) in codex_dirs {
            if dir.join("sessions").is_dir() {
                inv.codex_homes.push((dir.clone(), format!("Codex {lbl}")));
            }
            if dir.join("auth.json").is_file() && dir.join("sessions").is_dir() {
                inv.instances.push(Instance {
                    id: format!("codex-cli:{}", dir.display()),
                    provider: Provider::Codex,
                    kind: InstanceKind::Cli,
                    label: lbl,
                    home: dir,
                    bin: None,
                    launcher: None,
                    running: false,
                    problem: None,
                });
            }
        }

        // Windows Grok CLI passive billing logs + sessions.
        for dir in dirs_with_prefix(&win_home, ".grok") {
            let lbl = match suffix(&dir, ".grok") {
                Some(s) => format!("Windows CLI · {s}"),
                None => "Windows CLI".into(),
            };
            if dir.join("sessions").is_dir() {
                inv.grok_homes.push((dir.clone(), format!("Grok {lbl}")));
            }
            if dir.join("auth.json").is_file() || dir.join("logs").is_dir() {
                inv.instances.push(Instance {
                    id: format!("grok-cli:{}", dir.display()),
                    provider: Provider::Grok,
                    kind: InstanceKind::Cli,
                    label: lbl,
                    home: dir,
                    running: false,
                    problem: None,
                    bin: None,
                    launcher: None,
                });
            }
        }
    }
}

/// Platform-only discovery: Codex profiles on Windows, and Windows passive sources from WSL.
#[allow(unused_variables)]
pub fn discover_extra(inv: &mut Inventory, running: &[String]) {
    #[cfg(windows)]
    {
        codex_profiles(inv);
    }
    #[cfg(target_os = "linux")]
    if is_wsl() {
        discover_windows_from_wsl(inv);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[cfg(target_os = "macos")]
    #[test]
    fn wake_time_is_in_the_past() {
        // None is fine on a machine that has not slept since boot; a value is never in the future.
        if let Some(s) = secs_since_wake() {
            assert!(s < 400 * 24 * 3600, "{s}s since wake is implausible");
        }
    }

    #[test]
    fn desktop_running_matches_the_profile_dir() {
        let dir = Path::new("/x/Claude-Blue");
        let lines = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert!(desktop_running(
            dir,
            &lines(&["/Applications/Claude.app/x --user-data-dir=/x/Claude-Blue"])
        ));
        assert!(!desktop_running(dir, &lines(&["/bin/zsh -l"])));
    }

    #[cfg(windows)]
    #[test]
    fn windows_profiles_and_the_default_app() {
        let lines = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let profile = Path::new(r"C:\Users\me\ClaudeProfiles\work\UserData");
        assert_eq!(profile_name(profile).as_deref(), Some("work"));
        // Quotes, forward slashes and case do not matter.
        assert!(desktop_running(
            profile,
            &lines(&[
                r#"C:\Apps\claude.exe "--user-data-dir=c:/users/me/claudeprofiles/work/userdata""#
            ])
        ));
        let default = Path::new(r"C:\Users\me\AppData\Local\Claude-Data\claude_x");
        assert_eq!(profile_name(default), None);
        let main = r"C:\Program Files\WindowsApps\Claude_1.0_x64__x\app\claude.exe";
        assert!(desktop_running(default, &lines(&[main])));
        // Electron helpers and other profiles do not count as the default app.
        assert!(!desktop_running(
            default,
            &lines(&[
                &format!("{main} --type=renderer"),
                &format!("{main} --user-data-dir=C:\\p")
            ])
        ));
    }
}
