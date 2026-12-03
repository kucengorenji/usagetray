//! Passive Grok billing readings from CLI logs and Grok Bot's active-account cache.

use std::path::{Path, PathBuf};

use chrono::{DateTime, Utc};
use serde_json::Value;

use crate::model::{Extra, Identity, LimitWindow, Provider, Reading, WindowKind};
use crate::util::{num, parse_time, str_of, title_case};

pub const ACCOUNT_KEY: &str = "grok:default";
/// The one card an unreleased build put every xAI source in; see `Core::new`.
pub const LEGACY_SHARED_KEY: &str = "grok:shared";
pub const NO_LIMITS: &str =
    "No usage percentage in the latest Grok billing log; tokens and cost are in Usage";

// Persistence keys are RFC 4648 base32 filenames, lowercase and without padding.
fn blob_name(key: &str) -> String {
    const ALPHABET: &[u8] = b"abcdefghijklmnopqrstuvwxyz234567";
    let (mut bits, mut buffer) = (0, 0u32);
    let mut out = String::new();
    for byte in key.bytes() {
        buffer = (buffer << 8) | u32::from(byte);
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            out.push(ALPHABET[((buffer >> bits) & 31) as usize] as char);
        }
        buffer &= (1 << bits) - 1;
    }
    if bits > 0 {
        out.push(ALPHABET[((buffer << (5 - bits)) & 31) as usize] as char);
    }
    out + ".blob"
}

fn encode_scope(scope: &str) -> String {
    scope.bytes().fold(String::new(), |mut out, b| {
        if b.is_ascii_alphanumeric() || b"-_.!~*'()".contains(&b) {
            out.push(b as char);
        } else {
            use std::fmt::Write;
            let _ = write!(out, "%{b:02X}");
        }
        out
    })
}

/// Select only the signed-in account's quota blob, without opening any other app data.
pub fn desktop_source(home: &Path) -> Option<(String, PathBuf)> {
    let dir = home.join("sand-client-persistence");
    let raw =
        std::fs::read(dir.join(blob_name("sand.client.slice.client-meta.account-slot"))).ok()?;
    let slot: Value = serde_json::from_slice(&raw).ok()?;
    if slot.get("schemaVersion")?.as_u64()? != 1 {
        return None;
    }
    let account = slot.get("value")?.as_str().filter(|s| !s.is_empty())?;
    let scope = encode_scope(account);
    let key = format!("sand.client.slice.account.{scope}.weekly-usage.cache");
    let path = dir.join(blob_name(&key));
    path.is_file().then_some((scope, path))
}

pub fn desktop_reading(
    cache: &Value,
    scope: &str,
    instance_id: &str,
    now: DateTime<Utc>,
) -> Option<Reading> {
    if !matches!(cache.get("schemaVersion")?.as_u64()?, 2 | 3) {
        return None;
    }
    let value = cache.get("value")?;
    if value.get("kind")?.as_str()? != "present" {
        return None;
    }
    let reading = value.get("reading")?;
    let usage = reading.get("usage")?;
    let observed_at = DateTime::from_timestamp_millis(reading.get("readAtMs")?.as_i64()?)?;
    let reset = DateTime::from_timestamp_millis(usage.get("nextResetMs")?.as_i64()?)?;
    let used = num(usage, "percentUsed").filter(|p| p.is_finite() && *p >= 0.0)?;
    let team = match value.get("selectedTeamId") {
        Some(Value::Null) => String::new(),
        Some(Value::String(id)) if !id.is_empty() => format!(":team:{}", encode_scope(id)),
        _ => return None,
    };
    let mut windows = Vec::new();
    let note = if usage.get("hasNonZeroIncludedLimit")?.as_bool()? {
        if reset > now {
            windows.push(
                LimitWindow::new("Weekly", WindowKind::Weekly, used)
                    .resets(Some(reset))
                    .mins(Some(10080)),
            );
            None
        } else {
            Some("Last usage period ended; open Grok Bot to refresh".into())
        }
    } else {
        Some("No included Grok Bot usage limit in this plan".into())
    };
    Some(Reading {
        identity: Identity {
            key: format!("grok:bot:{scope}{team}"),
            provider: Provider::Grok,
            title: "Grok Bot".into(),
            subtitle: str_of(usage, "unifiedPlanName").or_else(|| str_of(usage, "grokPlanLabel")),
            rank: 2,
        },
        instance_id: instance_id.into(),
        live: false,
        observed_at,
        windows,
        extras: vec![Extra::new(
            "Period",
            format!("Weekly, resets {}", reset.format("%-d %b %H:%M UTC")),
        )],
        note,
    })
}

/// The Grok Bot account a Grok CLI reading belongs to. Both read one xAI subscription's
/// weekly quota (the CLI's log says `isUnifiedBillingUser`); the same period ending at the
/// same instant is that subscription. When the CLI log has no active period (for example,
/// after its last logged period ended), it stays attached to the matching Grok Bot account
/// or a sole Grok Bot account instead of creating a duplicate empty card.
pub fn shared_pool<'a>(cli: &Reading, latest: &'a [Reading]) -> Option<&'a Identity> {
    let bots: Vec<&Reading> = latest
        .iter()
        .filter(|r| r.identity.key.starts_with("grok:bot:"))
        .collect();
    if bots.is_empty() {
        return None;
    }
    let ends: Vec<_> = cli.windows.iter().filter_map(|w| w.resets_at).collect();
    if ends.is_empty() {
        if let Some(owned) = bots.iter().find(|r| r.instance_id == cli.instance_id) {
            return Some(&owned.identity);
        }
        let first_key = &bots[0].identity.key;
        if bots.iter().all(|r| &r.identity.key == first_key) {
            return Some(&bots[0].identity);
        }
        return None;
    }
    bots.into_iter()
        .find(|r| {
            r.windows
                .iter()
                .any(|w| w.resets_at.is_some_and(|t| ends.contains(&t)))
        })
        .map(|r| &r.identity)
}

/// Newest `billing: fetched credits config` entry in a log tail: `(logged at, ctx)`.
pub fn last_billing(tail: &str) -> Option<(DateTime<Utc>, Value)> {
    tail.lines().rev().find_map(|l| {
        if !l.contains("fetched credits config") {
            return None;
        }
        let v: Value = serde_json::from_str(l).ok()?;
        let at = v.get("ts").and_then(parse_time)?;
        Some((at, v.get("ctx")?.clone()))
    })
}

fn period_name(t: &str) -> String {
    title_case(
        &t.trim_start_matches("USAGE_PERIOD_TYPE_")
            .to_ascii_lowercase(),
    )
}

pub fn reading(
    billing: Option<(DateTime<Utc>, Value)>,
    instance_id: &str,
    now: DateTime<Utc>,
) -> Reading {
    let mut extras = Vec::new();
    let mut subtitle = None;
    let mut observed_at = now;
    let mut windows = Vec::new();
    if let Some((at, ctx)) = &billing {
        observed_at = *at;
        if let Some(tier) = str_of(ctx, "subscriptionTier").filter(|t| !t.is_empty()) {
            subtitle = Some(format!("{tier} plan"));
        }
        let config = ctx.get("config");
        let period = config.and_then(|c| c.get("currentPeriod"));
        if let Some(p) = period {
            let name = str_of(p, "type")
                .map(|t| period_name(&t))
                .unwrap_or_else(|| "Billing".into());
            let end = p.get("end").and_then(parse_time);
            let detail = match end {
                Some(e) if e > now => format!("{name}, renews {}", e.format("%-d %b %H:%M UTC")),
                Some(e) => format!("{name}, ended {}", e.format("%-d %b")),
                None => name,
            };
            extras.push(Extra::new("Period", detail));
        }
        if let Some(used) = config
            .and_then(|c| num(c, "creditUsagePercent"))
            .filter(|p| p.is_finite() && *p >= 0.0)
        {
            let end = period.and_then(|p| p.get("end")).and_then(parse_time);
            let start = period.and_then(|p| p.get("start")).and_then(parse_time);
            if end.is_none_or(|e| e > now) && start.is_none_or(|s| s <= now) {
                let (label, kind) = match period.and_then(|p| p.get("type")).and_then(Value::as_str)
                {
                    Some("USAGE_PERIOD_TYPE_WEEKLY") => ("Weekly", WindowKind::Weekly),
                    Some("USAGE_PERIOD_TYPE_MONTHLY") => ("Monthly", WindowKind::Monthly),
                    _ => ("Plan", WindowKind::Other),
                };
                let mins = start
                    .zip(end)
                    .map(|(s, e)| (e - s).num_minutes())
                    .filter(|m| *m > 0);
                windows.push(LimitWindow::new(label, kind, used).resets(end).mins(mins));
            }
        }
    }
    Reading {
        identity: Identity {
            key: format!("grok:cli:{instance_id}"),
            provider: Provider::Grok,
            title: "Grok".into(),
            subtitle,
            rank: 1,
        },
        instance_id: instance_id.to_string(),
        live: false,
        observed_at,
        note: windows.is_empty().then(|| NO_LIMITS.into()),
        windows,
        extras,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn bot_cache() -> Value {
        json!({"schemaVersion": 2, "value": {
            "kind": "present", "selectedTeamId": null,
            "reading": {"readAtMs": 1794121838656_i64, "usage": {
                "percentUsed": 51.310942578548214, "nextResetMs": 1794198851707_i64,
                "hasNonZeroIncludedLimit": true, "grokPlanLabel": "Grok Bot Plan",
                "unifiedPlanName": "Premium"
            }}, "expiresAtMs": 1794208239066_i64
        }})
    }

    #[test]
    fn the_cli_joins_the_bot_that_reads_the_same_period() {
        let now: DateTime<Utc> = "2026-11-08T00:00:00Z".parse().unwrap();
        let bot = desktop_reading(&bot_cache(), "user-a", "bot:a", now).unwrap();
        let end = bot.windows[0].resets_at.unwrap();
        let ctx = json!({"subscriptionTier": "SuperGrok", "config": {
            "creditUsagePercent": 2.0,
            "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY",
                "start": (end - chrono::Duration::days(7)).to_rfc3339(), "end": end.to_rfc3339()}}});
        let cli = reading(Some((now, ctx.clone())), "grok-cli:/h/.grok", now);
        let latest = vec![bot.clone()];
        assert_eq!(
            shared_pool(&cli, &latest).map(|i| i.key.as_str()),
            Some(bot.identity.key.as_str())
        );
        // Another period is another subscription, or an old one: no match.
        let mut other = ctx;
        other["config"]["currentPeriod"]["end"] =
            json!((end + chrono::Duration::days(7)).to_rfc3339());
        other["config"]["currentPeriod"]["start"] = json!(end.to_rfc3339());
        let later = end + chrono::Duration::days(1);
        let cli = reading(Some((later, other)), "grok-cli:/h/.grok", later);
        assert!(shared_pool(&cli, &latest).is_none());
    }

    #[test]
    fn bot_percentage_is_already_in_percent_and_keeps_observation_time() {
        let now = "2026-11-08T00:00:00Z".parse().unwrap();
        let cache = bot_cache();
        let r = desktop_reading(&cache, "user-a", "bot:a", now).unwrap();
        assert_eq!(r.windows[0].used_percent, 51.310942578548214);
        assert_eq!(r.windows[0].kind, WindowKind::Weekly);
        assert_eq!(
            r.windows[0].resets_at.unwrap().timestamp_millis(),
            1794198851707
        );
        assert_eq!(r.observed_at.timestamp_millis(), 1794121838656);
        assert!(!r.live && r.note.is_none());
        assert_eq!(r.identity.subtitle.as_deref(), Some("Premium"));

        let store = crate::store::Store::memory().unwrap();
        store.put_reading(&r).unwrap();
        let state = crate::state::build_with(
            &store,
            &crate::discovery::Inventory::default(),
            false,
            &crate::state::Settings::default(),
            r.observed_at + chrono::Duration::hours(1),
        );
        assert_eq!(state.accounts[0].freshness, crate::state::Freshness::Aging);
        assert!((state.accounts[0].windows[0].left_percent - 48.689057421451786).abs() < 1e-9);
        assert_eq!(state.lowest.unwrap().provider, Provider::Grok);

        let mut small = cache.clone();
        small["value"]["reading"]["usage"]["percentUsed"] = json!(0.841014);
        assert_eq!(
            desktop_reading(&small, "user-a", "bot:a", now)
                .unwrap()
                .windows[0]
                .used_percent,
            0.841014
        );

        let other = desktop_reading(&cache, "user-b", "bot:b", now).unwrap();
        assert_ne!(r.identity.key, other.identity.key);
        let mut team = cache;
        team["value"]["selectedTeamId"] = json!("team-1");
        assert_ne!(
            r.identity.key,
            desktop_reading(&team, "user-a", "bot:a", now)
                .unwrap()
                .identity
                .key
        );
    }

    #[test]
    fn bot_expired_period_and_missing_limit_do_not_claim_unused_quota() {
        let after_reset = "2026-11-10T00:00:00Z".parse().unwrap();
        let mut cache = bot_cache();
        let expired = desktop_reading(&cache, "user", "bot", after_reset).unwrap();
        assert!(expired.windows.is_empty() && expired.note.is_some());
        cache["value"]["reading"]["usage"]["hasNonZeroIncludedLimit"] = json!(false);
        let r = desktop_reading(
            &cache,
            "user",
            "bot",
            "2026-11-08T00:00:00Z".parse().unwrap(),
        )
        .unwrap();
        assert!(r.windows.is_empty() && r.note.is_some());
    }

    #[test]
    fn bot_invalid_caches_are_unavailable() {
        let now = "2026-11-08T00:00:00Z".parse().unwrap();
        for pointer in [
            "/schemaVersion",
            "/value/kind",
            "/value/reading/readAtMs",
            "/value/reading/usage/percentUsed",
            "/value/reading/usage/nextResetMs",
        ] {
            let mut cache = bot_cache();
            *cache.pointer_mut(pointer).unwrap() = Value::Null;
            assert!(
                desktop_reading(&cache, "user", "bot", now).is_none(),
                "{pointer}"
            );
        }
    }

    #[test]
    fn bot_selects_only_the_active_account_file() {
        assert_eq!(blob_name("foobar"), "mzxw6ytboi.blob");
        assert_eq!(encode_scope("provider|user"), "provider%7Cuser");
        let dir = std::env::temp_dir().join(format!("ut-grok-bot-{}", std::process::id()));
        let persistence = dir.join("sand-client-persistence");
        std::fs::create_dir_all(&persistence).unwrap();
        let slot = persistence.join(blob_name("sand.client.slice.client-meta.account-slot"));
        let quota = persistence.join(blob_name(
            "sand.client.slice.account.provider%7Cuser.weekly-usage.cache",
        ));
        std::fs::write(&slot, r#"{"schemaVersion":1,"value":"provider|user"}"#).unwrap();
        std::fs::write(&quota, bot_cache().to_string()).unwrap();
        assert_eq!(
            desktop_source(&dir),
            Some(("provider%7Cuser".into(), quota))
        );
        std::fs::write(&slot, r#"{"schemaVersion":1,"value":"other-user"}"#).unwrap();
        assert!(desktop_source(&dir).is_none());
        std::fs::write(&slot, "{partial").unwrap();
        assert!(desktop_source(&dir).is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }

    const LOG: &str = r#"{"ts": "2026-10-20T03:00:00.000Z", "msg": "process resource limits", "ctx": {}}
{"ts": "2026-10-20T03:29:32.529Z", "msg": "billing: fetched credits config", "ctx": {"config": {"currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY", "start": "2026-10-15T00:00:00+00:00", "end": "2026-10-22T00:00:00+00:00"}, "onDemandCap": {"val": 0}}, "subscriptionTier": "Free"}}
{"ts": "2026-10-20T03:30:00.000Z", "msg": "other", "ctx": {}}
"#;

    #[test]
    fn plan_and_period() {
        let b = last_billing(LOG).unwrap();
        let now = "2026-10-21T00:00:00Z".parse().unwrap();
        let r = reading(Some(b), "grok-cli:x", now);
        assert_eq!(r.identity.subtitle.as_deref(), Some("Free plan"));
        assert_eq!(r.observed_at.to_rfc3339(), "2026-10-20T03:29:32.529+00:00");
        assert_eq!(r.extras[0].detail, "Weekly, renews 22 Oct 00:00 UTC");
        assert!(r.windows.is_empty());
    }

    #[test]
    fn cli_credit_percentage_and_reset() {
        let mut billing = last_billing(LOG).unwrap();
        billing.1["config"]["creditUsagePercent"] = json!(41.0);
        let now = "2026-10-21T00:00:00Z".parse().unwrap();
        let r = reading(Some(billing.clone()), "grok-cli:x", now);
        assert_eq!(r.windows[0].used_percent, 41.0);
        assert_eq!(r.windows[0].kind, WindowKind::Weekly);
        assert_eq!(r.windows[0].window_mins, Some(10080));
        assert_eq!(
            r.windows[0].resets_at.unwrap().to_rfc3339(),
            "2026-10-22T00:00:00+00:00"
        );
        assert!(r.note.is_none() && !r.live);
        let expired = reading(
            Some(billing.clone()),
            "grok-cli:x",
            "2026-10-23T00:00:00Z".parse().unwrap(),
        );
        assert!(expired.windows.is_empty());
        billing.1["config"]["creditUsagePercent"] = json!(0.0);
        assert_eq!(
            reading(Some(billing.clone()), "grok-cli:x", now).windows[0].used_percent,
            0.0
        );
        billing.1["config"]["creditUsagePercent"] = json!(-1.0);
        assert!(reading(Some(billing), "grok-cli:x", now).windows.is_empty());
    }

    #[test]
    fn no_billing_line() {
        assert!(last_billing("{\"msg\":\"x\"}\n").is_none());
        let r = reading(None, "grok-cli:x", Utc::now());
        assert!(r.extras.is_empty() && r.note.is_some());
    }

    #[test]
    fn cli_profiles_do_not_share_a_default_account() {
        let now = Utc::now();
        let personal = reading(None, "grok-cli:/home/u/.grok", now);
        let work = reading(None, "grok-cli:/home/u/.grok-work", now);
        assert_ne!(personal.identity.key, work.identity.key);
    }

    #[test]
    fn bot_schema_v3_and_expired_cli_joins_sole_bot() {
        let now: DateTime<Utc> = "2026-11-08T00:00:00Z".parse().unwrap();
        let mut v3 = bot_cache();
        v3["schemaVersion"] = json!(3);
        let bot = desktop_reading(&v3, "user-a", "bot:a", now).unwrap();
        assert_eq!(bot.windows[0].used_percent, 51.310942578548214);

        let expired_cli = reading(None, "grok-cli:/h/.grok", now);
        assert!(expired_cli.windows.is_empty());
        assert_eq!(
            shared_pool(&expired_cli, std::slice::from_ref(&bot)).map(|i| i.key.as_str()),
            Some(bot.identity.key.as_str())
        );

        let bot2 = desktop_reading(&v3, "user-b", "bot:b", now).unwrap();
        assert!(shared_pool(&expired_cli, &[bot, bot2]).is_none());
    }
}
