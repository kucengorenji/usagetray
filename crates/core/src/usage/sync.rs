//! Cross-device token history. Each device writes its own shard
//! (`mac.json`, `windows.json` or `linux.json`) into a shared folder that a
//! file-sync service carries between machines, such as a `UsageTray` folder in
//! an Obsidian vault on iCloud Drive. Other devices' shards and an optional
//! `usage-history.json` baseline in the same folder are read-only. Nothing is
//! kept in this repository.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::store::Store;

/// Folder name looked for inside each iCloud Obsidian vault.
const VAULT_FOLDER: &str = "UsageTray";
/// File beside the local database that pins the shared folder.
pub const SYNC_DIR_FILE: &str = "sync-dir.txt";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct HourlyRow {
    pub device: String,
    pub hour_ms: i64,
    pub provider: String,
    pub model: String,
    pub agent: String,
    pub uncached: i64,
    pub cached: i64,
    pub creation: i64,
    pub output: i64,
    pub reasoning: i64,
}

#[cfg(test)]
impl HourlyRow {
    fn total_tokens(&self) -> i64 {
        self.uncached + self.cached + self.creation + self.output
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HistoryFile {
    pub schema_version: u32,
    pub rows: Vec<HourlyRow>,
}

pub fn local_device() -> &'static str {
    if cfg!(windows) || crate::platform::is_wsl() {
        "Windows"
    } else if cfg!(target_os = "macos") {
        "Mac"
    } else {
        "Linux"
    }
}

fn read_history(store: &Store, text: &str) -> anyhow::Result<usize> {
    let file: HistoryFile = serde_json::from_str(text)?;
    anyhow::ensure!(file.schema_version == 1, "unsupported usage history schema");
    anyhow::ensure!(
        file.rows.iter().all(|r| {
            matches!(r.device.as_str(), "Mac" | "Windows" | "Linux")
                && r.hour_ms >= 0
                && r.hour_ms % 3_600_000 == 0
                && [r.uncached, r.cached, r.creation, r.output, r.reasoning]
                    .iter()
                    .all(|n| *n >= 0)
        }),
        "invalid usage history bucket"
    );
    store.merge_shared_hourly(&file.rows)
}

/// The shared folder, in order: `USAGETRAY_SYNC_DIR`, the path saved in
/// `sync-dir.txt` beside the local database, then the `UsageTray` folder of
/// the first iCloud Obsidian vault (by name) that has one. `None` keeps the
/// history on this device only.
pub fn sync_dir() -> Option<PathBuf> {
    if let Some(dir) = std::env::var_os("USAGETRAY_SYNC_DIR") {
        return Some(PathBuf::from(dir));
    }
    let saved = crate::platform::data_dir().join(SYNC_DIR_FILE);
    if let Ok(path) = std::fs::read_to_string(saved) {
        let dir = PathBuf::from(path.trim());
        if dir.is_dir() {
            return Some(dir);
        }
    }
    obsidian_containers()
        .iter()
        .find_map(|container| vault_folder(container))
}

/// Where iCloud Drive keeps Obsidian vaults on this machine.
fn obsidian_containers() -> Vec<PathBuf> {
    let home = crate::util::home_dir();
    let mut containers = Vec::new();
    if cfg!(target_os = "macos") {
        containers.push(home.join("Library/Mobile Documents/iCloud~md~obsidian/Documents"));
    }
    if cfg!(windows) {
        containers.push(home.join("iCloudDrive/iCloud~md~obsidian"));
    }
    #[cfg(target_os = "linux")]
    for windows_home in crate::platform::wsl_windows_homes() {
        containers.push(windows_home.join("iCloudDrive/iCloud~md~obsidian"));
    }
    containers
}

fn vault_folder(container: &Path) -> Option<PathBuf> {
    let mut found: Vec<PathBuf> = std::fs::read_dir(container)
        .ok()?
        .flatten()
        .map(|entry| entry.path().join(VAULT_FOLDER))
        .filter(|path| path.is_dir())
        .collect();
    found.sort();
    found.into_iter().next()
}

/// Read the other devices' files without scanning transcripts or exporting.
/// Opening a report remains a local database operation; no quota probe runs.
pub fn import_all(store: &Store) {
    if let Some(dir) = sync_dir() {
        if let Err(error) = import_dir(store, &dir) {
            eprintln!("UsageTray: could not import shared history: {error}");
        }
    }
}

fn file_stamp(path: &Path) -> Option<String> {
    let meta = std::fs::metadata(path).ok()?;
    let modified = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    Some(format!("{}:{modified}", meta.len()))
}

fn import_file_if_changed(store: &Store, path: &Path) -> anyhow::Result<()> {
    let Some(stamp) = file_stamp(path) else {
        return Ok(());
    };
    let key = format!("history_stamp:{}", path.display());
    if store.kv_get(&key).as_deref() == Some(stamp.as_str()) {
        return Ok(());
    }
    read_history(store, &std::fs::read_to_string(path)?)?;
    let _ = store.kv_set(&key, &stamp);
    Ok(())
}

fn import_dir(store: &Store, dir: &Path) -> anyhow::Result<()> {
    for name in ["usage-history", "mac", "windows", "linux"] {
        let path = dir.join(format!("{name}.json"));
        if path.is_file() {
            import_file_if_changed(store, &path)?;
        }
    }
    Ok(())
}

fn sync_dir_with(store: &Store, dir: &Path) -> anyhow::Result<()> {
    import_dir(store, dir)?;
    let rows: Vec<_> = store
        .export_shared_hourly()?
        .into_iter()
        .filter(|r| r.device == local_device())
        .collect();
    if rows.is_empty() {
        return Ok(());
    }
    std::fs::create_dir_all(dir)?;
    let path = dir.join(format!("{}.json", local_device().to_ascii_lowercase()));
    let mut encoded = serde_json::to_string_pretty(&HistoryFile {
        schema_version: 1,
        rows,
    })?;
    encoded.push('\n');
    if std::fs::read_to_string(&path).ok().as_ref() == Some(&encoded) {
        return Ok(());
    }
    // Unique temporary names avoid collisions between the GUI and terminal.
    let mut temporary = tempfile::NamedTempFile::new_in(dir)?;
    use std::io::Write;
    temporary.write_all(encoded.as_bytes())?;
    temporary.as_file().sync_all()?;
    temporary.persist(path)?;
    Ok(())
}

/// Refresh exports this device only. The sync service carries the files;
/// no dashboard, credentials or network service of ours is involved.
pub fn sync_all(store: &Store) {
    if let Some(dir) = sync_dir() {
        if let Err(error) = sync_dir_with(store, &dir) {
            eprintln!("UsageTray: could not write shared history: {error}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::UsageRecord;
    use crate::store::{ScanFile, Store};
    use chrono::{DateTime, TimeZone, Utc};

    #[test]
    fn multi_device_hourly_sync_merges_and_deduplicates_local_records() {
        let store = Store::memory().unwrap();
        let h1 = Utc
            .with_ymd_and_hms(2026, 11, 10, 14, 0, 0)
            .unwrap()
            .timestamp_millis();

        // Local record on this device (1000 tokens total).
        let local = UsageRecord {
            key: "codex:local-1".into(),
            provider: "codex".into(),
            model: "gpt-5".into(),
            ts_ms: h1 + 60_000,
            uncached: 600,
            cached: 200,
            creation: 0,
            output: 200,
            reasoning: 0,
        };
        store
            .commit_scan("f1", "Codex CLI", &ScanFile::default(), &[local], false)
            .unwrap();

        // Import remote Mac record in a different hour and an older snapshot of the local hour.
        let h_mac = h1 - 3_600_000;
        let remote = if local_device() == "Mac" {
            "Windows"
        } else {
            "Mac"
        };
        let rows = vec![
            HourlyRow {
                device: remote.into(),
                hour_ms: h_mac,
                provider: "claude".into(),
                model: "claude-opus-4-6".into(),
                agent: format!("Claude · {remote}"),
                uncached: 500,
                cached: 1000,
                creation: 0,
                output: 100,
                reasoning: 0,
            },
            HourlyRow {
                device: local_device().into(),
                hour_ms: h1,
                provider: "codex".into(),
                model: "gpt-5".into(),
                agent: "Codex".into(),
                uncached: 300,
                cached: 100,
                creation: 0,
                output: 100,
                reasoning: 0,
            },
        ];
        store.merge_shared_hourly(&rows).unwrap();

        // Verify local hour is NOT double-counted and agent name is preserved; Mac hour is added.
        let by_agent = store.usage(DateTime::<Utc>::UNIX_EPOCH, "agent").unwrap();
        let sum_tokens = |group: &str| -> i64 {
            by_agent
                .iter()
                .filter(|a| a.group == group)
                .map(|a| a.uncached + a.cached + a.creation + a.output)
                .sum()
        };
        assert_eq!(sum_tokens("Codex CLI"), 1000);
        assert_eq!(sum_tokens(&format!("Claude · {remote}")), 1600);

        // Export merges both into shared_usage_hourly with 2 rows.
        let exported = store.export_shared_hourly().unwrap();
        assert_eq!(exported.len(), 2);
        let local_bucket = exported
            .iter()
            .find(|r| r.device == local_device() && r.hour_ms == h1)
            .unwrap();
        assert_eq!(local_bucket.total_tokens(), 1000);
        assert_eq!(local_bucket.agent, "Codex CLI");

        // Adding another device via Device grouping keeps all devices distinct.
        let third = ["Mac", "Windows", "Linux"]
            .into_iter()
            .find(|device| *device != local_device() && *device != remote)
            .unwrap();
        let third_row = vec![HourlyRow {
            device: third.into(),
            hour_ms: h1,
            provider: "claude".into(),
            model: "claude-sonnet-4-6".into(),
            agent: format!("Claude · {third}"),
            uncached: 250,
            cached: 0,
            creation: 0,
            output: 50,
            reasoning: 0,
        }];
        store.merge_shared_hourly(&third_row).unwrap();
        let by_device = store.usage(DateTime::<Utc>::UNIX_EPOCH, "device").unwrap();
        let dev_sum = |dev: &str| -> i64 {
            by_device
                .iter()
                .filter(|a| a.group == dev)
                .map(|a| a.uncached + a.cached + a.creation + a.output)
                .sum()
        };
        assert_eq!(dev_sum(local_device()), 1000);
        assert_eq!(dev_sum(remote), 1600);
        assert_eq!(dev_sum(third), 300);
    }

    #[test]
    fn shared_folder_round_trip_preserves_remote_files_and_is_idempotent() {
        let dir = tempfile::tempdir().unwrap();
        let remote = if local_device() == "Mac" {
            "Windows"
        } else {
            "Mac"
        };
        let data = dir.path();
        let row = |device: &str, output| HourlyRow {
            device: device.into(),
            hour_ms: 3_600_000,
            provider: "codex".into(),
            model: "gpt-5".into(),
            agent: "Codex CLI".into(),
            uncached: 0,
            cached: 0,
            creation: 0,
            output,
            reasoning: 0,
        };
        let remote_path = data.join(format!("{}.json", remote.to_ascii_lowercase()));
        let remote_text = serde_json::to_string(&HistoryFile {
            schema_version: 1,
            rows: vec![row(remote, 200)],
        })
        .unwrap();
        std::fs::write(&remote_path, &remote_text).unwrap();
        let source = Store::memory().unwrap();
        source
            .merge_shared_hourly(&[row(local_device(), 100)])
            .unwrap();
        sync_dir_with(&source, data).unwrap();
        let local_path = data.join(format!("{}.json", local_device().to_ascii_lowercase()));
        let first = std::fs::read_to_string(&local_path).unwrap();
        sync_dir_with(&source, data).unwrap();
        assert_eq!(std::fs::read_to_string(&local_path).unwrap(), first);
        assert_eq!(std::fs::read_to_string(remote_path).unwrap(), remote_text);
        let destination = Store::memory().unwrap();
        import_dir(&destination, data).unwrap();
        import_dir(&destination, data).unwrap();
        let totals = destination.export_shared_hourly().unwrap();
        assert_eq!(totals.len(), 2);
        assert_eq!(totals.iter().map(HourlyRow::total_tokens).sum::<i64>(), 300);
        let local: HistoryFile = serde_json::from_str(&first).unwrap();
        assert!(local.rows.iter().all(|r| r.device == local_device()));
    }

    #[test]
    fn invalid_history_is_rejected_without_losing_valid_rows() {
        let store = Store::memory().unwrap();
        assert!(read_history(&store, r#"{"schema_version":2,"rows":[]}"#).is_err());
        let text = r#"{"schema_version":1,"rows":[{"device":"Mac","hour_ms":0,"provider":"codex","model":"gpt-5","agent":"Codex","uncached":-1,"cached":0,"creation":0,"output":0,"reasoning":0}]}"#;
        assert!(read_history(&store, text).is_err());
        assert!(store.export_shared_hourly().unwrap().is_empty());
    }
}

#[cfg(test)]
mod vault_tests {
    use super::*;

    #[test]
    fn first_vault_with_a_usagetray_folder_wins() {
        let container = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(container.path().join("Notes")).unwrap();
        std::fs::create_dir_all(container.path().join("Zeta/UsageTray")).unwrap();
        std::fs::create_dir_all(container.path().join("Beta/UsageTray")).unwrap();
        assert_eq!(
            vault_folder(container.path()),
            Some(container.path().join("Beta/UsageTray"))
        );
        assert_eq!(vault_folder(&container.path().join("missing")), None);
    }
}
