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
}

/// Owns a probe's process tree. On Unix the child leads its own process group; on Windows
/// it runs in a job object, which takes its children along and closes them with the job.
/// Neither needs a helper process: `taskkill` from a GUI app opened a console window per
/// probe and blocked the runtime while it ran.
struct Guard {
    child: Option<Child>,
    #[cfg(windows)]
    job: Option<job::Job>,
}

impl Guard {
    fn new(child: Child) -> Self {
        Guard {
            #[cfg(windows)]
            job: child.raw_handle().and_then(job::Job::assign),
            child: Some(child),
        }
    }

    fn kill(&mut self) {
        if let Some(child) = self.child.as_mut() {
            #[cfg(unix)]
            if let Some(pid) = child.id() {
                // SAFETY: plain syscall on a process group we created for this child.
                unsafe {
                    libc::killpg(pid as i32, libc::SIGKILL);
                }
            }
            #[cfg(windows)]
            if let Some(job) = &self.job {
                job.terminate();
            }
            let _ = child.start_kill();
        }
    }
}

#[cfg(windows)]
mod job {
    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};
    use windows_sys::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
        SetInformationJobObject, TerminateJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    };

    pub struct Job(HANDLE);

    // SAFETY: a job handle may be used and closed from any thread.
    unsafe impl Send for Job {}
    unsafe impl Sync for Job {}

    impl Job {
        /// A job that kills its processes when closed, holding `process`.
        pub fn assign(process: std::os::windows::io::RawHandle) -> Option<Job> {
            // SAFETY: plain Win32 calls on handles this function owns or borrows; the job
            // handle is closed by `Drop` on every path once wrapped.
            unsafe {
                let h = CreateJobObjectW(std::ptr::null(), std::ptr::null());
                if h.is_null() {
                    return None;
                }
                let job = Job(h);
                let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
                info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
                let ok = SetInformationJobObject(
                    job.0,
                    JobObjectExtendedLimitInformation,
                    &info as *const _ as *const _,
                    std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
                ) != 0
                    && AssignProcessToJobObject(job.0, process as HANDLE) != 0;
                ok.then_some(job)
            }
        }

        pub fn terminate(&self) {
            // SAFETY: valid job handle owned by self.
            unsafe {
                TerminateJobObject(self.0, 1);
            }
        }
    }

    impl Drop for Job {
        fn drop(&mut self) {
            // SAFETY: closing the handle we own; KILL_ON_JOB_CLOSE ends what is left.
            unsafe {
                CloseHandle(self.0);
            }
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
    c.creation_flags(crate::platform::CREATE_NO_WINDOW);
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
    let mut guard = Guard::new(child);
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
    Ok(run_capture_until_diagnostic(cmd, timeout, None)
        .await?
        .unwrap_or_default())
}

/// Return None if stderr indicates the probe needs interactive input.
pub async fn run_capture_until_diagnostic(
    cmd: ProbeCmd,
    timeout: Duration,
    stop: Option<fn(&str) -> bool>,
) -> anyhow::Result<Option<String>> {
    let mut c = command(&cmd);
    c.stdin(Stdio::null());
    if stop.is_some() {
        c.stderr(Stdio::piped());
    }
    let mut child = c.spawn()?;
    let stderr = child.stderr.take();
    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow::anyhow!("no stdout"))?;
    let mut guard = Guard::new(child);
    let mut buf = Vec::new();
    let read = tokio::time::timeout(timeout, async {
        let capture = async {
            stdout.read_to_end(&mut buf).await?;
            if let Some(child) = guard.child.as_mut() {
                child.wait().await?;
            }
            Ok::<_, std::io::Error>(true)
        };
        match (stderr, stop) {
            (Some(stderr), Some(stop)) => {
                let diagnostic = async {
                    let mut reader = BufReader::new(stderr);
                    let mut line = Vec::new();
                    while reader.read_until(b'\n', &mut line).await? != 0 {
                        if stop(&String::from_utf8_lossy(&line)) {
                            return Ok::<_, std::io::Error>(false);
                        }
                        line.clear();
                    }
                    std::future::pending().await
                };
                tokio::select! {
                    biased;
                    result = diagnostic => result,
                    result = capture => result,
                }
            }
            _ => capture.await,
        }
    })
    .await;
    guard.kill();
    match read {
        Ok(Ok(true)) => Ok(Some(String::from_utf8_lossy(&buf).into_owned())),
        Ok(Ok(false)) => Ok(None),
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

    #[tokio::test]
    async fn diagnostic_stops_a_probe_waiting_for_input() {
        let cmd = ProbeCmd::new(
            "/bin/sh",
            &["-c", "echo 'authentication required' >&2; sleep 30"],
        );
        let result = run_capture_until_diagnostic(
            cmd,
            Duration::from_secs(2),
            Some(|line| line.contains("authentication required")),
        )
        .await
        .unwrap();
        assert!(result.is_none());
    }
}

