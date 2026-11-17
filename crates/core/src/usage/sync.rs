//! Cross-device AI token history sync via repo-tracked `usage-history.json`
//! and optional `AgentMemoryBank/devices/*/usage/*.json` shards.

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::model::Provider;
use crate::store::Store;

const EMBEDDED: &str = include_str!("../../data/usage-history.json");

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

#[derive(Deserialize)]
struct BankShard {
    schema_version: u32,
    device_id: String,
    records: Vec<BankRecord>,
}

#[derive(Deserialize)]
struct BankRecord {
    provider: String,
    model: String,
    ts: i64,
    uncached: i64,
    cached: i64,
    creation: i64,
    output: i64,
    reasoning: i64,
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

fn device_label(device_id: &str) -> &'static str {
    let lower = device_id.to_ascii_lowercase();
    if lower.contains("mac") {
        "Mac"
    } else if lower.contains("pc") || lower.contains("win") {
        "Windows"
    } else {
        "Linux"
    }
}

fn default_agent(provider: &str, device: &str) -> String {
    let name = Provider::from_id(provider)
        .map(|p| p.name())
        .unwrap_or(provider);
    format!("{name} · {device}")
}

/// Seed the local database from the bundled cross-device history snapshot.
pub fn seed_embedded(store: &Store) -> anyhow::Result<usize> {
    let file: HistoryFile = serde_json::from_str(EMBEDDED)?;
    anyhow::ensure!(file.schema_version == 1, "unsupported usage history schema");
    store.merge_shared_hourly(&file.rows)
}

#[cfg(windows)]
fn running_wsl_homes() -> Vec<PathBuf> {
    use std::os::windows::process::CommandExt;
    use std::process::{Command, Stdio};

    let Ok(out) = Command::new("wsl.exe")
        .args(["-l", "--running", "-q"])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .creation_flags(crate::platform::CREATE_NO_WINDOW)
        .output()
    else {
        return Vec::new();
    };
    if !out.status.success() {
        return Vec::new();
    }
    let b = &out.stdout;
    let decoded = if b.len() >= 2 && b.iter().skip(1).step_by(2).take(8).all(|&x| x == 0) {
        let u: Vec<u16> = b
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .collect();
        String::from_utf16_lossy(&u)
    } else {
        String::from_utf8_lossy(b).into_owned()
    };
    let mut homes = Vec::new();
    for distro in decoded
        .lines()
        .map(|l| l.trim_matches(|c: char| c.is_whitespace() || c == '\0'))
        .filter(|l| !l.is_empty())
    {
        let Ok(h_out) = Command::new("wsl.exe")
            .args(["-d", distro, "--exec", "sh", "-c", "printf '%s' \"$HOME\""])
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .creation_flags(crate::platform::CREATE_NO_WINDOW)
            .output()
        else {
            continue;
        };
        if !h_out.status.success() {
            continue;
        }
        let home = String::from_utf8_lossy(&h_out.stdout).trim().to_string();
        if !home.is_empty() {
            homes.push(crate::wsl::unc(distro, &home));
        }
    }
    homes
}

fn dev_roots() -> Vec<PathBuf> {
    let mut roots = BTreeSet::new();
    let home = crate::util::home_dir();
    roots.insert(home.join("Developer"));
    if let Ok(cwd) = std::env::current_dir() {
        for anc in cwd.ancestors() {
            if anc.join("crates/core/data/usage-history.json").is_file() {
                roots.insert(anc.to_path_buf());
                if let Some(p) = anc.parent() {
                    roots.insert(p.to_path_buf());
                }
            }
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        for anc in exe.ancestors() {
            if anc.join("crates/core/data/usage-history.json").is_file() {
                roots.insert(anc.to_path_buf());
            }
        }
    }
    #[cfg(windows)]
    {
        for wsl_home in running_wsl_homes() {
            roots.insert(wsl_home.join("Developer"));
        }
    }
    roots.into_iter().collect()
}

fn candidate_history_files() -> Vec<PathBuf> {
    let mut files = BTreeSet::new();
    if let Some(p) = std::env::var_os("USAGETRAY_USAGE_HISTORY").map(PathBuf::from) {
        files.insert(p);
    }
    for root in dev_roots() {
        for cand in [
            root.join("usagetray/crates/core/data/usage-history.json"),
            root.join("crates/core/data/usage-history.json"),
        ] {
            if cand.is_file() {
                files.insert(cand);
            }
        }
    }
    files.into_iter().collect()
}

fn candidate_bank_dirs() -> Vec<PathBuf> {
    let mut dirs = BTreeSet::new();
    if let Some(b) = std::env::var_os("AIDASH_BANK").map(PathBuf::from) {
        let d = b.join("devices");
        if d.is_dir() {
            dirs.insert(d);
        }
    }
    for root in dev_roots() {
        let d = root.join("AgentMemoryBank/devices");
        if d.is_dir() {
            dirs.insert(d);
        }
    }
    dirs.into_iter().collect()
}

fn load_bank_devices(devices_dir: &Path) -> Vec<HourlyRow> {
    let Ok(devs) = std::fs::read_dir(devices_dir) else {
        return Vec::new();
    };
    let mut buckets: BTreeMap<(String, i64, String, String), HourlyRow> = BTreeMap::new();
    for entry in devs.flatten() {
        let usage_dir = entry.path().join("usage");
        let Ok(shards) = std::fs::read_dir(&usage_dir) else {
            continue;
        };
        for shard_entry in shards.flatten() {
            let path = shard_entry.path();
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if !name.starts_with("20") || !name.ends_with(".json") {
                continue;
            }
            let Ok(text) = std::fs::read_to_string(&path) else {
                continue;
            };
            let Ok(shard) = serde_json::from_str::<BankShard>(&text) else {
                continue;
            };
            if shard.schema_version != 1 {
                continue;
            }
            let dev = device_label(&shard.device_id).to_string();
            for r in shard.records {
                let hour_ms = r.ts.div_euclid(3_600_000) * 3_600_000;
                let key = (dev.clone(), hour_ms, r.provider.clone(), r.model.clone());
                let row = buckets.entry(key).or_insert_with(|| HourlyRow {
                    device: dev.clone(),
                    hour_ms,
                    provider: r.provider.clone(),
                    model: r.model.clone(),
                    agent: default_agent(&r.provider, &dev),
                    uncached: 0,
                    cached: 0,
                    creation: 0,
                    output: 0,
                    reasoning: 0,
                });
                row.uncached += r.uncached;
                row.cached += r.cached;
                row.creation += r.creation;
                row.output += r.output;
                row.reasoning += r.reasoning;
            }
        }
    }
    buckets.into_values().collect()
}

/// Merge bundled history, repo `usage-history.json`, and `AgentMemoryBank` shards into
/// `store`, then export the combined hourly totals back to any local repo checkouts.
pub fn sync_all(store: &Store) {
    let _ = seed_embedded(store);

    let history_files = candidate_history_files();
    for path in &history_files {
        if let Ok(text) = std::fs::read_to_string(path) {
            if let Ok(file) = serde_json::from_str::<HistoryFile>(&text) {
                if file.schema_version == 1 {
                    let _ = store.merge_shared_hourly(&file.rows);
                }
            }
        }
    }

    for dir in candidate_bank_dirs() {
        let rows = load_bank_devices(&dir);
        if !rows.is_empty() {
            let _ = store.merge_shared_hourly(&rows);
        }
    }

    if history_files.is_empty() {
        return;
    }

    let Ok(mut all) = store.export_shared_hourly() else {
        return;
    };
    if all.is_empty() {
        return;
    }
    all.sort_by(|a, b| {
        (&a.device, a.hour_ms, &a.provider, &a.model).cmp(&(
            &b.device,
            b.hour_ms,
            &b.provider,
            &b.model,
        ))
    });
    let payload = HistoryFile {
        schema_version: 1,
        rows: all,
    };
    let Ok(mut encoded) = serde_json::to_string(&payload) else {
        return;
    };
    encoded.push('\n');
    for path in history_files {
        if let Ok(existing) = std::fs::read_to_string(&path) {
            if existing == encoded {
                continue;
            }
            if let Ok(parsed) = serde_json::from_str::<HistoryFile>(&existing) {
                let old_total: i64 = parsed.rows.iter().map(HourlyRow::total_tokens).sum();
                let new_total: i64 = payload.rows.iter().map(HourlyRow::total_tokens).sum();
                if parsed.rows.len() > payload.rows.len() && old_total > new_total {
                    continue;
                }
            }
        }
        let tmp = path.with_extension("json.tmp");
        if std::fs::write(&tmp, &encoded).is_ok() {
            let _ = std::fs::rename(&tmp, &path);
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
        let rows = vec![
            HourlyRow {
                device: "Mac".into(),
                hour_ms: h_mac,
                provider: "claude".into(),
                model: "claude-opus-4-6".into(),
                agent: "Claude · Mac".into(),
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
        assert_eq!(sum_tokens("Claude · Mac"), 1600);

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
        let linux_row = vec![HourlyRow {
            device: "Linux".into(),
            hour_ms: h1,
            provider: "claude".into(),
            model: "claude-sonnet-4-6".into(),
            agent: "Claude · Linux".into(),
            uncached: 250,
            cached: 0,
            creation: 0,
            output: 50,
            reasoning: 0,
        }];
        store.merge_shared_hourly(&linux_row).unwrap();
        let by_device = store.usage(DateTime::<Utc>::UNIX_EPOCH, "device").unwrap();
        let dev_sum = |dev: &str| -> i64 {
            by_device
                .iter()
                .filter(|a| a.group == dev)
                .map(|a| a.uncached + a.cached + a.creation + a.output)
                .sum()
        };
        assert_eq!(dev_sum(local_device()), 1000);
        assert_eq!(dev_sum("Mac"), 1600);
        assert_eq!(dev_sum("Linux"), 300);
    }
}
