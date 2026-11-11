//! The shared xAI plan quota behind Grok Bot, Cursor and the Grok CLI.
//! Provider-owned quota metadata only; never read auth stores or conversation blobs.

use std::path::Path;

use chrono::{DateTime, Duration, Utc};
use serde_json::Value;

use crate::model::{Extra, Identity, Instance, LimitWindow, Reading, WindowKind};
use crate::util::{parse_time, str_of};

/// Every source reads into one card: the plan quota is shared, so separate cards would
/// show the same pool several times, most of them without numbers.
pub const SHARED_KEY: &str = "grok:shared";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    Bot,
    Cursor,
    Cli,
}

impl Source {
    pub fn of(inst: &Instance) -> Source {
        if inst.id.starts_with("grokbot-") {
            Source::Bot
        } else if inst.id.starts_with("cursor-") {
            Source::Cursor
        } else {
            Source::Cli
        }
    }
}

pub fn unavailable(inst: &Instance, now: DateTime<Utc>, note: &str) -> Reading {
    Reading {
        identity: Identity {
            key: SHARED_KEY.into(),
            provider: inst.provider,
            title: inst.provider.name().into(),
            subtitle: None,
            rank: 0,
        },
        instance_id: inst.id.clone(),
        live: false,
        observed_at: now,
        windows: Vec::new(),
        extras: Vec::new(),
        note: Some(note.into()),
    }
}

/// Cursor names the signed-in account and plan; the card takes its title from here.
pub fn cursor_about(v: &Value, inst: &Instance, now: DateTime<Utc>) -> Reading {
    let mut reading = unavailable(
        inst,
        now,
        "Open Grok Bot Usage & Billing to read the shared quota.",
    );
    if let Some(email) = str_of(v, "userEmail").filter(|s| !s.trim().is_empty()) {
        reading.identity.title = email;
        reading.identity.subtitle = str_of(v, "subscriptionTier").filter(|s| !s.is_empty());
        reading.identity.rank = 2;
    } else {
        reading.note = Some("Sign in with cursor-agent login, then refresh.".into());
    }
    reading
}

/// Base32 persistence names encode the storage key, not the contents of the file.
fn storage_key(name: &str) -> Option<String> {
    let stem = name.strip_suffix(".blob")?;
    if stem.len() > 1024 {
        return None;
    }
    let mut bits = 0u32;
    let mut count = 0;
    let mut bytes = Vec::new();
    for ch in stem.bytes() {
        let n = match ch.to_ascii_uppercase() {
            b'A'..=b'Z' => ch.to_ascii_uppercase() - b'A',
            b'2'..=b'7' => ch - b'2' + 26,
            _ => return None,
        };
        bits = (bits << 5) | u32::from(n);
        count += 5;
        if count >= 8 {
            count -= 8;
            bytes.push((bits >> count) as u8);
            bits &= (1 << count) - 1;
        }
    }
    if bits != 0 {
        return None;
    }
    String::from_utf8(bytes).ok()
}

pub fn bot_account_key(name: &str) -> Option<String> {
    bot_account_key_of(&storage_key(name)?)
}

fn bot_account_key_of(key: &str) -> Option<String> {
    let account = key
        .strip_prefix("sand.client.slice.account.")?
        .strip_suffix(".weekly-usage.cache")?;
    (!account.is_empty()).then(|| percent_decode(account))
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        let hex = (b[i] == b'%' && i + 2 < b.len())
            .then(|| s.get(i + 1..i + 3))
            .flatten()
            .and_then(|h| u8::from_str_radix(h, 16).ok());
        match hex {
            Some(byte) => {
                out.push(byte);
                i += 3;
            }
            None => {
                out.push(b[i]);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// The account Grok Bot is signed in to, so a previous account's cache is never shown.
fn bot_active_account(names: &[(String, std::path::PathBuf)]) -> Option<String> {
    let (_, path) = names
        .iter()
        .find(|(key, _)| key == "sand.client.slice.client-meta.account-slot")?;
    if std::fs::metadata(path).ok()?.len() > 4096 {
        return None;
    }
    let v: Value = serde_json::from_slice(&std::fs::read(path).ok()?).ok()?;
    v.get("value")?.as_str().map(String::from)
}

pub fn bot_cache(v: &Value, inst: &Instance, now: DateTime<Utc>) -> Option<Reading> {
    if v.get("schemaVersion")?.as_u64()? != 2 {
        return None;
    }
    let value = v.get("value")?;
    if value.get("kind")?.as_str()? != "present" {
        return None;
    }
    let cached = value.get("reading")?;
    let usage = cached.get("usage")?;
    let observed = cached.get("readAtMs").and_then(parse_time)?;
    if observed > now + Duration::minutes(5) {
        return None;
    }
    let mut reading = unavailable(inst, observed, "");
    reading.note = None;
    reading.identity.rank = 1;
    reading.identity.subtitle = str_of(usage, "unifiedPlanName")
        .or_else(|| str_of(usage, "grokPlanLabel"))
        .filter(|s| !s.is_empty());
    reading
        .extras
        .push(Extra::new("Source", "Grok Bot usage cache"));
    if usage
        .get("hasNonZeroIncludedLimit")
        .and_then(Value::as_bool)
        != Some(true)
    {
        reading.note = Some("No included quota reported for this plan.".into());
        return Some(reading);
    }
    let used = usage.get("percentUsed")?.as_f64()?;
    if !used.is_finite() || !(0.0..=100.0).contains(&used) {
        return None;
    }
    let resets = usage.get("nextResetMs").and_then(parse_time)?;
    // Once expired, a cached sample cannot tell us this cycle's usage is zero.
    if resets <= now || resets <= observed {
        return None;
    }
    reading.windows.push(
        LimitWindow::new("Weekly", WindowKind::Weekly, used)
            .resets(Some(resets))
            .mins(Some(10080)),
    );
    Some(reading)
}

pub fn read_bot(inst: &Instance, now: DateTime<Utc>) -> Vec<Reading> {
    let signed_out = std::fs::read(inst.home.join("desktop-status.json"))
        .ok()
        .and_then(|b| serde_json::from_slice::<Value>(&b).ok())
        .is_some_and(|v| v.get("signedIn").and_then(Value::as_bool) == Some(false));
    if signed_out {
        return vec![unavailable(
            inst,
            now,
            "Sign in to Grok Bot, open Usage & Billing, then refresh.",
        )];
    }
    let mut names = Vec::new();
    if let Ok(files) = std::fs::read_dir(inst.home.join("sand-client-persistence")) {
        for file in files.flatten() {
            if let Some(key) = storage_key(&file.file_name().to_string_lossy()) {
                names.push((key, file.path()));
            }
        }
    }
    let active = bot_active_account(&names);
    let reading = names
        .iter()
        .filter_map(|(key, path)| {
            let account = bot_account_key_of(key)?;
            if active.as_ref().is_some_and(|a| *a != account) {
                return None;
            }
            // Never open unrelated persistence blobs: they may contain conversations.
            if !std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.len() <= 64 * 1024) {
                return None;
            }
            read_cache_file(path, inst, now)
        })
        .max_by_key(|r| r.observed_at);
    vec![reading.unwrap_or_else(|| {
        unavailable(
            inst,
            now,
            "Open Grok Bot Usage & Billing, then refresh to read the shared quota.",
        )
    })]
}

fn read_cache_file(path: &Path, inst: &Instance, now: DateTime<Utc>) -> Option<Reading> {
    let raw = std::fs::read(path).ok()?;
    let value = serde_json::from_slice(&raw).ok()?;
    bot_cache(&value, inst, now)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{InstanceKind, Provider};
    use serde_json::json;

    const CACHE_A: &str = "onqw4zbomnwgszlooqxhg3djmnss4yldmnxxk3tufztw633hnrss233bov2gqmrfg5bxk43fojpucltxmvsww3dzfv2xgylhmuxggyldnbsq.blob";
    const CACHE_B: &str = "onqw4zbomnwgszlooqxhg3djmnss4yldmnxxk3tufztw633hnrss233bov2gqmrfg5bxk43fojpueltxmvsww3dzfv2xgylhmuxggyldnbsq.blob";
    const SLOT: &str = "onqw4zbomnwgszlooqxhg3djmnss4y3mnfsw45bnnvsxiyjomfrwg33vnz2c243mn52a.blob";
    const TRANSCRIPT: &str = "onqw4zbomnwgszlooqxhg3djmnss4yldmnxxk3tufztw633hnrss233bov2gqmrfg5bxk43fojpucltuojqw443dojuxa5boojsxa3djmnqxglty.blob";

    fn instance(id: &str) -> Instance {
        Instance {
            id: id.into(),
            provider: Provider::Grok,
            kind: InstanceKind::Desktop,
            label: "Grok Bot".into(),
            home: "/unused".into(),
            bin: None,
            launcher: None,
            running: false,
            problem: None,
            wsl: None,
        }
    }

    fn cache(now: DateTime<Utc>, used: f64) -> Value {
        json!({"schemaVersion":2,"value":{"kind":"present","selectedTeamId":null,
            "reading":{"usage":{"percentUsed":used,"nextResetMs":(now+Duration::days(6)).timestamp_millis(),
                "hasNonZeroIncludedLimit":true,"unifiedPlanName":"Premium"},
                "readAtMs":(now-Duration::minutes(3)).timestamp_millis()}}})
    }

    #[test]
    fn every_source_reads_into_the_one_shared_card() {
        let now = Utc::now();
        let bot = bot_cache(&cache(now, 20.065), &instance("grokbot-desktop:x"), now).unwrap();
        let cursor = cursor_about(
            &json!({"userEmail":"a@example.test","subscriptionTier":"Premium"}),
            &instance("cursor-wsl:x"),
            now,
        );
        let cli = unavailable(&instance("grok-cli:x"), now, "n");
        for r in [&bot, &cursor, &cli] {
            assert_eq!(r.identity.key, SHARED_KEY);
            assert_eq!(r.identity.provider, Provider::Grok);
        }
        assert_eq!(bot.windows[0].used_percent, 20.065);
        assert_eq!(bot.identity.subtitle.as_deref(), Some("Premium"));
        assert_eq!(
            bot.observed_at.timestamp_millis(),
            (now - Duration::minutes(3)).timestamp_millis()
        );
        assert!(!bot.live);
        // Cursor names the account above the bot's anonymous reading, but has no numbers.
        assert_eq!(cursor.identity.title, "a@example.test");
        assert!(cursor.identity.rank > bot.identity.rank);
        assert!(cursor.windows.is_empty());
        assert_eq!(Source::of(&instance("grokbot-desktop:x")), Source::Bot);
        assert_eq!(Source::of(&instance("cursor-desktop:x")), Source::Cursor);
        assert_eq!(Source::of(&instance("grok-wsl:Ubuntu:/h")), Source::Cli);
    }

    #[test]
    fn missing_malformed_and_expired_usage_never_becomes_zero() {
        let now = Utc::now();
        let inst = instance("grokbot-desktop:x");
        for used in [Value::Null, json!(-1), json!(101), json!("20")] {
            let mut v = cache(now, 1.0);
            v["value"]["reading"]["usage"]["percentUsed"] = used;
            assert!(bot_cache(&v, &inst, now).is_none());
        }
        let mut v = cache(now, 1.0);
        v["value"]["reading"]["usage"]["nextResetMs"] =
            json!((now - Duration::seconds(1)).timestamp_millis());
        assert!(bot_cache(&v, &inst, now).is_none());
        let mut v = cache(now, 1.0);
        v["schemaVersion"] = json!(99);
        assert!(bot_cache(&v, &inst, now).is_none());
        let mut v = cache(now, 1.0);
        v["value"]["reading"]["usage"]["hasNonZeroIncludedLimit"] = json!(false);
        assert!(bot_cache(&v, &inst, now).unwrap().windows.is_empty());
    }

    #[test]
    fn only_quota_cache_filenames_are_accepted() {
        assert_eq!(
            bot_account_key(CACHE_A).as_deref(),
            Some("google-oauth2|user_A")
        );
        assert!(bot_account_key(TRANSCRIPT).is_none());
        assert!(bot_account_key(SLOT).is_none());
        assert!(bot_account_key("transcript.blob").is_none());
        assert!(bot_account_key("sand-secrets.json").is_none());
    }

    #[test]
    fn reads_only_the_active_accounts_quota_and_discards_signed_out_cache() {
        let now = Utc::now();
        let root = std::env::temp_dir().join(format!(
            "ut-bot-{}-{}",
            std::process::id(),
            now.timestamp_nanos_opt().unwrap()
        ));
        let dir = root.join("sand-client-persistence");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join(CACHE_A),
            serde_json::to_vec(&cache(now, 20.0)).unwrap(),
        )
        .unwrap();
        std::fs::write(
            dir.join(CACHE_B),
            serde_json::to_vec(&cache(now, 70.0)).unwrap(),
        )
        .unwrap();
        std::fs::write(dir.join(TRANSCRIPT), b"not quota data").unwrap();
        std::fs::write(root.join("sand-secrets.json"), b"do not read").unwrap();
        let slot = |who: &str| {
            let v = json!({"schemaVersion":1,"value":format!("google-oauth2|user_{who}")});
            std::fs::write(dir.join(SLOT), serde_json::to_vec(&v).unwrap()).unwrap();
        };
        let mut inst = instance("grokbot-desktop:x");
        inst.home = root.clone();
        slot("A");
        let readings = read_bot(&inst, now);
        assert_eq!(readings.len(), 1);
        assert_eq!(readings[0].windows[0].used_percent, 20.0);
        slot("B");
        assert_eq!(read_bot(&inst, now)[0].windows[0].used_percent, 70.0);
        std::fs::write(root.join("desktop-status.json"), br#"{"signedIn":false}"#).unwrap();
        let readings = read_bot(&inst, now);
        assert_eq!(readings.len(), 1);
        assert!(readings[0].windows.is_empty());
        assert!(readings[0].note.as_deref().unwrap().contains("Sign in"));
        std::fs::remove_dir_all(root).unwrap();
    }
}
