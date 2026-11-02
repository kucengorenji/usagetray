//! Short-lived child processes for live limit reads. Every probe is killed (whole process
//! group on Unix) when it finishes, times out, or is dropped, so no CLI is left orphaned.

use std::path::PathBuf;
use std::process::Stdio;
use std::time::Duration;

use serde_json::Value;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::process::{Child, Command};

#[derive(Clone, Debug, Default)]
pub struct ProbeCmd {
    pub program: PathBuf,
    pub args: Vec<String>,
    pub env: Vec<(String, String)>,
    pub env_remove: Vec<String>,
}

impl ProbeCmd {
    pub fn new(program: impl Into<PathBuf>, args: &[&str]) -> Self {
        ProbeCmd {
            program: program.into(),
            args: args.iter().map(|s| s.to_string()).collect(),
            env: Vec::new(),
            env_remove: Vec::new(),
        }
    }

    pub fn env_remove(mut self, k: &str) -> Self {
        self.env_remove.push(k.to_string());
        self
    }

    pub fn env(mut self, k: &str, v: impl Into<String>) -> Self {
        self.env.push((k.to_string(), v.into()));
        self
    }

    /// Run the same command inside a WSL distro, where `program` is a Linux path.
    ///
    /// Uses `--exec` with `env`, never a shell: `wsl.exe -- <cmd>` re-parses the line with the
    /// user's login shell and breaks quoting. `PATH` starts with the program's own directory,
    /// so a Node CLI installed with nvm finds its `node`.
    pub fn in_wsl(self, distro: &str) -> Self {
        let program = self.program.to_string_lossy().replace('\\', "/");
        let dir = program.rsplit_once('/').map(|(d, _)| d).unwrap_or("");
        let mut args: Vec<String> = ["-d", distro, "--cd", "~", "--exec", "env"]
            .into_iter()
            .map(String::from)
            .collect();
        for k in &self.env_remove {
            args.push("-u".into());
            args.push(k.clone());
        }
        args.push(format!(
            "PATH={dir}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        ));
        for (k, v) in &self.env {
            args.push(format!("{k}={v}"));
        }
        args.push(program);
        args.extend(self.args);
        ProbeCmd {
            program: PathBuf::from("wsl.exe"),
            args,
            ..Default::default()
        }
    }
}

struct Guard(Option<Child>);

impl Guard {
    fn kill(&mut self) {
        if let Some(child) = self.0.as_mut() {
            #[cfg(unix)]
            if let Some(pid) = child.id() {
                // SAFETY: plain syscall on a process group we created for this child.
                unsafe {
                    libc::killpg(pid as i32, libc::SIGKILL);
                }
            }
            #[cfg(windows)]
            if let Some(pid) = child.id() {
                let _ = std::process::Command::new("taskkill")
                    .args(["/PID", &pid.to_string(), "/T", "/F"])
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status();
            }
            let _ = child.start_kill();
        }
    }
}

impl Drop for Guard {
    fn drop(&mut self) {
        self.kill();
    }
}

fn command(cmd: &ProbeCmd) -> Command {
    let mut c = Command::new(&cmd.program);
    c.args(&cmd.args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    for k in &cmd.env_remove {
        c.env_remove(k);
    }
    for (k, v) in &cmd.env {
        c.env(k, v);
    }
    #[cfg(unix)]
    c.process_group(0);
    #[cfg(windows)]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        c.creation_flags(CREATE_NO_WINDOW);
    }
    c
}

/// Write `lines` to stdin, then read JSON lines until `done` returns true or the timeout hits.
/// Returns the JSON values `keep` selected.
pub async fn jsonl_exchange(
    cmd: ProbeCmd,
    lines: &[String],
    timeout: Duration,
    mut keep: impl FnMut(&Value) -> bool,
    mut done: impl FnMut(&[Value]) -> bool,
) -> anyhow::Result<Vec<Value>> {
    let mut child = command(&cmd).spawn()?;
    let mut stdin = child.stdin.take();
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow::anyhow!("no stdout"))?;
    let mut guard = Guard(Some(child));
    if let Some(stdin) = stdin.as_mut() {
        for l in lines {
            stdin.write_all(l.as_bytes()).await?;
            stdin.write_all(b"\n").await?;
        }
        stdin.flush().await?;
    }
    let mut reader = BufReader::new(stdout).lines();
    let mut out = Vec::new();
    let result = tokio::time::timeout(timeout, async {
        while let Some(line) = reader.next_line().await? {
            let Ok(v) = serde_json::from_str::<Value>(&line) else {
                continue;
            };
            if keep(&v) {
                out.push(v);
                if done(&out) {
                    return Ok::<_, anyhow::Error>(true);
                }
            }
        }
        Ok(false)
    })
    .await;
    drop(stdin);
    guard.kill();
    match result {
        Ok(Ok(true)) => Ok(out),
        Ok(Ok(false)) => {
            if out.is_empty() {
                anyhow::bail!("process exited without a response")
            }
            Ok(out)
        }
        Ok(Err(e)) => Err(e),
        Err(_) => {
            if out.is_empty() {
                anyhow::bail!("timed out after {}s", timeout.as_secs())
            }
            Ok(out)
        }
    }
}

/// Run to completion and return stdout, killing the process tree on timeout.
pub async fn run_capture(cmd: ProbeCmd, timeout: Duration) -> anyhow::Result<String> {
    let mut c = command(&cmd);
    c.stdin(Stdio::null());
    let mut child = c.spawn()?;
    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow::anyhow!("no stdout"))?;
    let mut guard = Guard(Some(child));
    let mut buf = Vec::new();
    let read = tokio::time::timeout(timeout, async {
        stdout.read_to_end(&mut buf).await?;
        if let Some(child) = guard.0.as_mut() {
            child.wait().await?;
        }
        Ok::<_, std::io::Error>(())
    })
    .await;
    guard.kill();
    match read {
        Ok(Ok(())) => Ok(String::from_utf8_lossy(&buf).into_owned()),
        Ok(Err(e)) => Err(e.into()),
        Err(_) => anyhow::bail!("timed out after {}s", timeout.as_secs()),
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[tokio::test]
    async fn exchange_echo() {
        let cmd = ProbeCmd::new("/bin/sh", &["-c", "while read l; do echo \"$l\"; done"]);
        let out = jsonl_exchange(
            cmd,
            &["{\"id\":1}".into(), "not json".into(), "{\"id\":2}".into()],
            Duration::from_secs(5),
            |v| v.get("id").is_some(),
            |o| o.len() == 2,
        )
        .await
        .unwrap();
        assert_eq!(out.len(), 2);
    }

    #[tokio::test]
    async fn timeout_kills() {
        let cmd = ProbeCmd::new("/bin/sh", &["-c", "sleep 30"]);
        let start = std::time::Instant::now();
        assert!(run_capture(cmd, Duration::from_millis(300)).await.is_err());
        assert!(start.elapsed() < Duration::from_secs(5));
    }
}

#[cfg(test)]
mod wsl_tests {
    use super::*;

    #[test]
    fn wsl_wrap_execs_without_a_shell() {
        let c = ProbeCmd::new(
            "/home/u/.nvm/versions/node/v24/bin/codex",
            &["--a", "it's", ""],
        )
        .env("CODEX_HOME", "/home/u/.codex-w")
        .env_remove("CLAUDE_CONFIG_DIR")
        .in_wsl("Ubuntu");
        assert_eq!(c.program, PathBuf::from("wsl.exe"));
        assert_eq!(
            c.args,
            [
                "-d",
                "Ubuntu",
                "--cd",
                "~",
                "--exec",
                "env",
                "-u",
                "CLAUDE_CONFIG_DIR",
                "PATH=/home/u/.nvm/versions/node/v24/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
                "CODEX_HOME=/home/u/.codex-w",
                "/home/u/.nvm/versions/node/v24/bin/codex",
                "--a",
                "it's",
                "",
            ]
        );
        assert!(c.env.is_empty() && c.env_remove.is_empty());
    }
}
