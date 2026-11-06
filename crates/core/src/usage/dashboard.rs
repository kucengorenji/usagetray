//! Import aggregate history without inventing event-level timestamps or agent identities.
use std::path::Path;

use anyhow::{bail, Context};
use chrono::{DateTime, Duration, NaiveDate, TimeZone};
use serde_json::Value;

pub fn local_device() -> String {
    std::env::var("USAGETRAY_DEVICE")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| {
            if cfg!(windows) || crate::platform::is_wsl() {
                "Windows"
            } else if cfg!(target_os = "macos") {
                "Mac"
            } else {
                "Linux"
            }
            .into()
        })
}

pub struct DailyRow {
    pub device: String,
    pub day: String,
    pub provider: String,
    pub model: String,
    pub start_ms: i64,
    pub end_ms: i64,
    pub observed_ms: i64,
    pub uncached: i64,
    pub cached: i64,
    pub creation: i64,
    pub output: i64,
    pub reasoning: i64,
}

pub fn read(path: &Path, device: &str, mac_before: Option<&str>) -> anyhow::Result<Vec<DailyRow>> {
    let text = std::fs::read_to_string(path)?;
    parse(&text, device, mac_before)
}

fn parse(text: &str, device: &str, mac_before: Option<&str>) -> anyhow::Result<Vec<DailyRow>> {
    let device = match device.to_ascii_lowercase().as_str() {
        "mac" | "macos" => "Mac",
        "windows" | "wsl" => "Windows",
        "linux" => "Linux",
        _ => bail!("device must be mac, windows or linux"),
    };
    let cutoff = mac_before
        .map(|s| NaiveDate::parse_from_str(s, "%Y-%m-%d"))
        .transpose()?;
    let json = if text.trim_start().starts_with('{') {
        text
    } else {
        let marker = text
            .find("id=\"usage-data\"")
            .or_else(|| text.find("id='usage-data'"))
            .context("HTML has no usage-data payload")?;
        let body = &text[marker..];
        let start = body.find('>').context("Missing script body")? + 1;
        let end = body[start..]
            .find("</script>")
            .context("Missing script end")?
            + start;
        &body[start..end]
    };
    let data: Value = serde_json::from_str(json)?;
    anyhow::ensure!(data["schema_version"] == 1, "Unsupported dashboard schema");
    let observed =
        DateTime::parse_from_rfc3339(data["updated_at"].as_str().context("Missing updated_at")?)?;
    let tz = data["timezone"]
        .as_str()
        .context("Missing source timezone")?;
    let offset =
        *DateTime::parse_from_str(&format!("2000-01-01T00:00:00{tz}"), "%Y-%m-%dT%H:%M:%S%z")
            .context("Invalid source timezone")?
            .offset();
    let daily = data["daily"].as_object().context("Missing daily history")?;
    let mut rows = Vec::new();
    for (day, models) in daily {
        let date = NaiveDate::parse_from_str(day, "%Y-%m-%d")?;
        let start = offset
            .from_local_datetime(&date.and_hms_opt(0, 0, 0).unwrap())
            .single()
            .context("Invalid date")?;
        anyhow::ensure!(start <= observed, "History contains a future day");
        for (key, counts) in models.as_object().context("Invalid daily model map")? {
            let (provider, model) = key.split_once('|').context("Invalid provider/model key")?;
            anyhow::ensure!(
                !provider.is_empty() && !model.is_empty(),
                "Empty provider/model"
            );
            let count = |key: &str| -> anyhow::Result<i64> {
                let n = match counts.get(key) {
                    Some(v) => v.as_i64().context("Invalid token count")?,
                    None => 0,
                };
                anyhow::ensure!((0..=i64::MAX / 8).contains(&n), "Token count out of range");
                Ok(n)
            };
            let input = count("input")?;
            let cached = count("cached_input")?;
            let inclusive = matches!(provider, "codex" | "gemini" | "cline");
            rows.push(DailyRow {
                device: if cutoff.is_some_and(|d| date < d) {
                    "Mac"
                } else {
                    device
                }
                .into(),
                day: day.clone(),
                provider: provider.into(),
                model: model.into(),
                start_ms: start.timestamp_millis(),
                end_ms: (start + Duration::days(1)).timestamp_millis(),
                observed_ms: observed.timestamp_millis(),
                uncached: if inclusive {
                    (input - cached).max(0)
                } else {
                    input
                },
                cached,
                creation: count("cache_creation")?,
                output: count("output")?,
                reasoning: count("reasoning")?,
            });
        }
    }
    Ok(rows)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        model::UsageRecord,
        store::{ScanFile, Store},
    };
    use chrono::{TimeZone, Utc};

    fn fixture() -> String {
        serde_json::json!({"schema_version":1,"updated_at":"2026-10-27T12:00:00Z","timezone":"+0700",
            "daily":{
                "2026-10-25":{"codex|gpt-5":{"input":100,"cached_input":40,"output":10,"reasoning":5}},
                "2026-10-27":{"codex|gpt-5":{"input":200,"cached_input":100,"output":20}}
            }}).to_string()
    }

    #[test]
    fn history_devices_overlap_and_repeat_import() {
        let s = Store::memory().unwrap();
        let rows = parse(&fixture(), "windows", Some("2026-10-26")).unwrap();
        assert_eq!(rows[0].device, "Mac");
        assert_eq!(rows[0].uncached, 60);
        assert_eq!(s.import_dashboard(&rows).unwrap(), 2);
        assert_eq!(s.import_dashboard(&rows).unwrap(), 0);
        let records = [UsageRecord {
            key: "overlap".into(),
            provider: "codex".into(),
            model: "gpt-5".into(),
            ts_ms: Utc
                .with_ymd_and_hms(2026, 10, 27, 10, 0, 0)
                .unwrap()
                .timestamp_millis(),
            uncached: 20,
            cached: 10,
            creation: 0,
            output: 5,
            reasoning: 0,
        }];
        s.commit_scan("f", "Codex", &ScanFile::default(), &records, false)
            .unwrap();
        // Explicitly set device for portable tests, including native Linux test hosts.
        s.tag_usage_device("Windows").unwrap();
        let mut after = records[0].clone();
        after.key = "after".into();
        after.ts_ms += 3 * 3600 * 1000;
        s.commit_scan("f", "Codex", &ScanFile::default(), &[after], false)
            .unwrap();
        s.tag_usage_device("Windows").unwrap();
        let linux = parse(&fixture(), "linux", None).unwrap();
        s.import_dashboard(&linux).unwrap();
        let agg = s.usage(DateTime::UNIX_EPOCH, "device").unwrap();
        let tokens = |dev: &str| {
            agg.iter()
                .filter(|r| r.group == dev)
                .map(|r| r.uncached + r.cached + r.creation + r.output)
                .sum::<i64>()
        };
        assert_eq!(tokens("Mac"), 110);
        assert_eq!(tokens("Windows"), 255); // 220 snapshot + 35 after collection
        assert_eq!(tokens("Linux"), 330);
        let daily = s.usage_daily(DateTime::UNIX_EPOCH, 7 * 3600).unwrap();
        assert_eq!(
            daily
                .iter()
                .map(|(_, r)| r.uncached + r.cached + r.output)
                .sum::<i64>(),
            695
        );
    }

    #[test]
    fn validates_before_import_and_reads_html() {
        assert!(parse(&fixture(), "unknown", None).is_err());
        assert!(parse(&fixture(), "windows", Some("bad-date")).is_err());
        let invalid = fixture().replace("\"input\":100", "\"input\":-1");
        assert!(parse(&invalid, "windows", None).is_err());
        let html = format!(
            "<script id=\"usage-data\" type=\"application/json\">{}</script>",
            fixture()
        );
        assert_eq!(parse(&html, "mac", None).unwrap().len(), 2);
        let s = Store::memory().unwrap();
        let fresh = parse(&fixture(), "mac", None).unwrap();
        s.import_dashboard(&fresh).unwrap();
        let older = fixture().replace("2026-10-27T12:00:00Z", "2026-10-27T11:00:00Z");
        assert_eq!(
            s.import_dashboard(&parse(&older, "mac", None).unwrap())
                .unwrap(),
            0
        );
    }
}
