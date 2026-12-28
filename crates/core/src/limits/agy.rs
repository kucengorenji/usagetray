//! Antigravity `agy -p /usage --output-format json`.

use chrono::{DateTime, Utc};
use serde_json::Value;

use crate::model::{Identity, LimitWindow, Provider, Reading, WindowKind};
use crate::util::{num, parse_time, str_of};

pub const ACCOUNT_KEY: &str = "antigravity:default";

pub fn profile_slug(profile: &str) -> String {
    let slug: String = profile
        .trim()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
        .map(|c| c.to_ascii_lowercase())
        .collect();
    if slug.is_empty() {
        "extra".to_string()
    } else {
        slug
    }
}

pub fn parse_usage(output: &str, instance_id: &str, now: DateTime<Utc>) -> Result<Reading, String> {
    parse_usage_with_identity(
        output,
        Identity {
            key: ACCOUNT_KEY.into(),
            provider: Provider::Antigravity,
            title: "Antigravity".into(),
            subtitle: None,
            rank: 3,
        },
        instance_id,
        now,
    )
}

pub fn parse_usage_for(
    output: &str,
    instance_id: &str,
    profile: Option<&str>,
    now: DateTime<Utc>,
) -> Result<Reading, String> {
    let Some(profile) = profile else {
        return parse_usage(output, instance_id, now);
    };
    parse_usage_with_identity(
        output,
        Identity {
            key: format!("antigravity:profile:{}", profile.to_ascii_lowercase()),
            provider: Provider::Antigravity,
            title: crate::util::title_case(profile),
            subtitle: None,
            rank: 3,
        },
        instance_id,
        now,
    )
}

pub fn parse_usage_with_identity(
    output: &str,
    identity: Identity,
    instance_id: &str,
    now: DateTime<Utc>,
) -> Result<Reading, String> {
    let start = output.find('{').ok_or("agy printed no JSON")?;
    let mut de = serde_json::Deserializer::from_str(&output[start..]).into_iter::<Value>();
    let v = de
        .next()
        .ok_or("agy printed no JSON")?
        .map_err(|e| format!("agy JSON: {e}"))?;
    parse_value(&v, identity, instance_id, true, now)
}

/// Parse a shared snapshot file (either a snapshot envelope or raw `agy -p /usage` JSON).
pub fn parse_snapshot(
    raw: &[u8],
    fallback_profile: &str,
    fallback_observed: DateTime<Utc>,
    instance_id: &str,
) -> Result<Reading, String> {
    let body = raw.strip_prefix(b"\xef\xbb\xbf").unwrap_or(raw);
    let v: Value = serde_json::from_slice(body).map_err(|e| format!("agy snapshot JSON: {e}"))?;
    let profile = str_of(&v, "profile")
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| fallback_profile.trim().to_string());
    let slug = profile_slug(&profile);
    let title = str_of(&v, "title")
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| {
            if profile.is_empty() {
                "Antigravity".into()
            } else {
                profile.clone()
            }
        });
    let subtitle = str_of(&v, "subtitle")
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let observed_at = v
        .get("observed_at")
        .and_then(parse_time)
        .filter(|t| t.timestamp() > 0)
        .unwrap_or(fallback_observed);
    let usage = v.get("usage").unwrap_or(&v);
    parse_value(
        usage,
        Identity {
            key: format!("antigravity:snapshot:{slug}"),
            provider: Provider::Antigravity,
            title,
            subtitle,
            rank: 2,
        },
        instance_id,
        false,
        observed_at,
    )
}

fn parse_value(
    v: &Value,
    identity: Identity,
    instance_id: &str,
    live: bool,
    observed_at: DateTime<Utc>,
) -> Result<Reading, String> {
    if str_of(v, "status").as_deref() != Some("SUCCESS") {
        return Err(format!(
            "agy /usage status {}",
            str_of(v, "status").unwrap_or_else(|| "missing".into())
        ));
    }
    let groups = v
        .get("command")
        .and_then(|c| c.get("data"))
        .and_then(|d| d.get("groups"))
        .and_then(Value::as_array)
        .ok_or("agy /usage has no groups")?;
    let names: Vec<String> = groups
        .iter()
        .map(|g| str_of(g, "name").unwrap_or_default())
        .collect();
    let main = main_group(&names);
    let mut windows = Vec::new();
    for (gi, g) in groups.iter().enumerate() {
        let gname = names[gi].clone();
        let is_main = main == Some(gi);
        for b in g
            .get("buckets")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
        {
            let Some(rem) = num(b, "remaining_fraction") else {
                continue;
            };
            let bname = str_of(b, "name").unwrap_or_default();
            let (wlabel, kind, mins) = match str_of(b, "window").as_deref() {
                Some("5h") => ("5-hour".to_string(), WindowKind::FiveHour, Some(300)),
                Some("weekly") => ("Weekly".to_string(), WindowKind::Weekly, Some(10080)),
                Some(o) => (o.to_string(), WindowKind::Other, None),
                None => ("Limit".to_string(), WindowKind::Other, None),
            };
            // Only the shared Gemini quota is the account's own limit. Single-model quotas
            // (Gemini 4 Argon) and partner models (Claude, GPT) stay on the card as side
            // limits, so they never drive its rings or the headline.
            let kind = if is_main { kind } else { WindowKind::Other };
            let label = if !gname.is_empty() && bname.starts_with(&gname) {
                bname.clone()
            } else if gname.is_empty() {
                wlabel
            } else {
                format!("{gname} · {wlabel}")
            };
            // A window opens on the first use after a reset and keeps its reset time; an
            // untouched bucket reports now + the window length (or epoch 0 on partner models).
            windows.push(
                LimitWindow::new(label, kind, (1.0 - rem) * 100.0)
                    .resets(
                        b.get("reset_time")
                            .and_then(parse_time)
                            .filter(|t| t.timestamp() > 0),
                    )
                    .mins(mins),
            );
        }
    }
    Ok(Reading {
        identity,
        instance_id: instance_id.to_string(),
        live,
        observed_at,
        windows,
        extras: Vec::new(),
        note: None,
    })
}

/// The group holding the account's shared quota: "Gemini Models", else the first of
/// Google's own groups. Partner models (Claude, GPT) never qualify.
fn main_group(names: &[String]) -> Option<usize> {
    let lower: Vec<String> = names.iter().map(|n| n.to_ascii_lowercase()).collect();
    lower.iter().position(|g| g == "gemini models").or_else(|| {
        lower
            .iter()
            .position(|g| g.is_empty() || g.contains("gemini") || g.contains("google"))
    })
}

/// Parse an authenticated, enabled Antigravity provider cache written by T3 Code
/// (`~/.t3/caches/antigravity*.json`).
pub fn parse_t3_limits(cache: &Value, instance_id: &str) -> Option<Reading> {
    if !cache.get("enabled")?.as_bool()?
        || cache.get("driver")?.as_str()? != "antigravity"
        || cache.pointer("/auth/status")?.as_str()? != "authenticated"
    {
        return None;
    }
    let limits = cache.get("usageLimits")?;
    let observed_at = parse_time(limits.get("checkedAt")?)?;
    let buckets = limits.get("windows")?.as_array()?;

    let email = cache
        .pointer("/auth/email")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let display = cache
        .get("displayName")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let identity = if let Some(email) = email {
        let subtitle = match display {
            Some(d) if !d.eq_ignore_ascii_case("antigravity") => format!("T3 Code · {d}"),
            _ => "T3 Code".into(),
        };
        Identity {
            key: format!("antigravity:email:{}", email.to_ascii_lowercase()),
            provider: Provider::Antigravity,
            title: email.to_string(),
            subtitle: Some(subtitle),
            rank: 3,
        }
    } else if let Some(display) = display {
        let slug = profile_slug(display);
        Identity {
            key: format!("antigravity:profile:{slug}"),
            provider: Provider::Antigravity,
            title: display.to_string(),
            subtitle: Some("T3 Code".into()),
            rank: 3,
        }
    } else {
        return None;
    };

    let groups: Vec<String> = buckets
        .iter()
        .map(|bucket| {
            let label = bucket.get("label").and_then(Value::as_str).unwrap_or("");
            label
                .split_once(" · ")
                .map_or("", |(group, _)| group)
                .to_string()
        })
        .collect();
    let main = main_group(&groups).map(|index| groups[index].as_str());

    let windows: Vec<_> = buckets
        .iter()
        .zip(&groups)
        .filter_map(|(bucket, group)| {
            let raw_label = bucket.get("label")?.as_str()?.trim();
            let used = bucket.get("usedPercent")?.as_f64()?;
            let raw_kind = bucket.get("kind")?.as_str()?;
            let bucket_id = bucket
                .get("id")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_ascii_lowercase();
            let is_primary = if !bucket_id.is_empty() {
                bucket_id.starts_with("gemini-")
            } else if !group.is_empty() {
                Some(group.as_str()) == main
            } else {
                matches!(
                    raw_label.to_ascii_lowercase().as_str(),
                    "session" | "5-hour" | "five hour" | "weekly"
                )
            };
            let kind = match (raw_kind, is_primary) {
                ("session", true) => WindowKind::FiveHour,
                ("weekly", true) => WindowKind::Weekly,
                _ => WindowKind::Other,
            };
            let label = if is_primary {
                match (kind, raw_label.to_ascii_lowercase().as_str()) {
                    (WindowKind::FiveHour, "session" | "5-hour" | "five hour" | "five hour limit remaining") => {
                        "Gemini Models · 5-hour".to_string()
                    }
                    (WindowKind::Weekly, "weekly" | "weekly limit remaining") => {
                        "Gemini Models · Weekly".to_string()
                    }
                    _ => raw_label.to_string(),
                }
            } else {
                raw_label.to_string()
            };
            Some(
                LimitWindow::new(label, kind, used)
                    .mins(bucket.get("windowDurationMins").and_then(Value::as_i64))
                    .resets(
                        bucket
                            .get("resetsAt")
                            .and_then(parse_time)
                            .filter(|t| t.timestamp() > 0),
                    ),
            )
        })
        .collect();

    if !windows
        .iter()
        .any(|window| matches!(window.kind, WindowKind::FiveHour | WindowKind::Weekly))
    {
        return None;
    }

    Some(Reading {
        identity,
        instance_id: instance_id.into(),
        live: false,
        observed_at,
        windows,
        extras: Vec::new(),
        note: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_t3_cache_with_email_and_bucket_ids() {
        let cache = serde_json::json!({
            "instanceId": "antigravity",
            "driver": "antigravity",
            "enabled": true,
            "displayName": "Antigravity",
            "auth": {"status": "authenticated", "email": "mikaelrisyad@gmail.com"},
            "usageLimits": {
                "checkedAt": "2026-12-28T05:31:16.409Z",
                "windows": [
                    {"id": "gemini-5h", "kind": "session", "label": "Session", "usedPercent": 0, "resetsAt": "2026-12-28T10:31:05.000Z", "windowDurationMins": 300},
                    {"id": "gemini-weekly", "kind": "weekly", "label": "Weekly", "usedPercent": 42.3, "resetsAt": "2026-12-29T15:16:16.000Z", "windowDurationMins": 10080},
                    {"id": "3p-5h", "kind": "session", "label": "Claude and GPT session", "usedPercent": 0, "windowDurationMins": 300},
                    {"id": "3p-weekly", "kind": "weekly", "label": "Claude and GPT weekly", "usedPercent": 0, "windowDurationMins": 10080}
                ]
            }
        });
        let r = parse_t3_limits(&cache, "agy-t3:antigravity").expect("parsed t3 cache");
        assert_eq!(r.identity.key, "antigravity:email:mikaelrisyad@gmail.com");
        assert_eq!(r.identity.title, "mikaelrisyad@gmail.com");
        assert_eq!(r.identity.subtitle.as_deref(), Some("T3 Code"));
        assert!(!r.live);
        assert_eq!(r.windows.len(), 4);
        assert_eq!(r.windows[0].kind, WindowKind::FiveHour);
        assert_eq!(r.windows[0].label, "Gemini Models · 5-hour");
        assert_eq!(r.windows[1].kind, WindowKind::Weekly);
        assert_eq!(r.windows[1].label, "Gemini Models · Weekly");
        assert_eq!(r.windows[1].used_percent, 42.3);
        assert_eq!(r.windows[2].kind, WindowKind::Other);
        assert_eq!(r.windows[3].kind, WindowKind::Other);
    }

    #[test]
    fn skips_disabled_or_unauthenticated_t3_cache() {
        let disabled = serde_json::json!({
            "instanceId": "antigravity_agy_mikael",
            "driver": "antigravity",
            "enabled": false,
            "displayName": "agy2",
            "auth": {"status": "authenticated", "email": "a@b.com"},
            "usageLimits": {"checkedAt": "2026-12-28T05:31:16Z", "windows": [{"id": "gemini-5h", "kind": "session", "label": "Session", "usedPercent": 5}]}
        });
        assert!(parse_t3_limits(&disabled, "agy-t3:antigravity_agy_mikael").is_none());
    }

    #[test]
    fn parses_groups() {
        let out = r#"loading...
{"status":"SUCCESS","command":{"data":{"groups":[
 {"name":"Gemini Models","buckets":[
   {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.75,"reset_time":"2026-11-02T03:35:19Z"},
   {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1}]},
 {"name":"Gemini 4 Argon","buckets":[
   {"id":"argon","name":"Gemini 4 Argon Weekly Limit","window":"weekly","remaining_fraction":0.5}]}
]}}}
trailing"#;
        let r = parse_usage(out, "i", Utc::now()).unwrap();
        let labels: Vec<_> = r.windows.iter().map(|w| w.label.as_str()).collect();
        assert_eq!(
            labels,
            [
                "Gemini Models · Weekly",
                "Gemini Models · 5-hour",
                "Gemini 4 Argon Weekly Limit"
            ]
        );
        assert_eq!(r.windows[0].used_percent, 25.0);
        assert_eq!(r.windows[1].kind, WindowKind::FiveHour);
        // Argon's own weekly quota is a side limit, not the account's weekly.
        assert_eq!(r.windows[2].kind, WindowKind::Other);
    }

    #[test]
    fn partner_models_are_not_primary() {
        let out = r#"{"status":"SUCCESS","command":{"data":{"groups":[
 {"name":"Gemini Models","buckets":[
   {"name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1},
   {"name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.97}]},
 {"name":"Claude and GPT models","buckets":[
   {"name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1},
   {"name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.48}]}
]}}}"#;
        let r = parse_usage(out, "i", Utc::now()).unwrap();
        let kinds: Vec<_> = r.windows.iter().map(|w| w.kind).collect();
        assert_eq!(
            kinds,
            [
                WindowKind::FiveHour,
                WindowKind::Weekly,
                WindowKind::Other,
                WindowKind::Other
            ]
        );
        assert_eq!(r.windows[3].label, "Claude and GPT models · Weekly");
    }

    #[test]
    fn failure_status() {
        assert!(parse_usage(r#"{"status":"ERROR"}"#, "i", Utc::now()).is_err());
        assert!(parse_usage("nothing", "i", Utc::now()).is_err());
    }

    #[test]
    fn ignores_epoch_zero_reset_time() {
        let out = r#"{"status":"SUCCESS","command":{"data":{"groups":[
 {"name":"Gemini Models","buckets":[
   {"name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.67,"reset_time":"2026-12-01T15:19:56Z"}]},
 {"name":"Claude and GPT models","buckets":[
   {"name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}
]}}}"#;
        let r = parse_usage(out, "i", Utc::now()).unwrap();
        assert!(r.windows[0].resets_at.is_some());
        assert_eq!(r.windows[1].resets_at, None);
    }

    #[test]
    fn parses_snapshot_envelope_and_raw_fallback() {
        let envelope = br#"{
            "schema_version": 1,
            "profile": "agy2",
            "title": "agy2",
            "subtitle": "mikael2",
            "observed_at": "2026-11-26T04:04:00Z",
            "usage": {
                "status": "SUCCESS",
                "command": {"data": {"groups": [
                    {"name": "Gemini Models", "buckets": [
                        {"name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.67, "reset_time": "2026-12-01T15:19:56Z"},
                        {"name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 0.70, "reset_time": "2026-11-26T05:53:28Z"}
                    ]},
                    {"name": "Claude and GPT models", "buckets": [
                        {"name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"}
                    ]}
                ]}}
            }
        }"#;
        let fallback = Utc::now();
        let r = parse_snapshot(envelope, "ignored", fallback, "agy-snapshot:x").unwrap();
        assert_eq!(r.identity.key, "antigravity:snapshot:agy2");
        assert_eq!(r.identity.title, "agy2");
        assert_eq!(r.identity.subtitle.as_deref(), Some("mikael2"));
        assert!(!r.live);
        assert_eq!(r.observed_at.to_rfc3339(), "2026-11-26T04:04:00+00:00");
        assert_eq!(r.windows.len(), 3);
        assert_eq!(r.windows[0].kind, WindowKind::Weekly);
        assert_eq!(r.windows[1].kind, WindowKind::FiveHour);
        assert_eq!(r.windows[2].kind, WindowKind::Other);
        assert_eq!(r.windows[2].resets_at, None);

        let raw_with_bom = [
            b"\xef\xbb\xbf".as_slice(),
            br#"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.8}]}]}}}"#,
        ]
        .concat();
        let r2 = parse_snapshot(&raw_with_bom, "Work-2", fallback, "agy-snapshot:y").unwrap();
        assert_eq!(r2.identity.key, "antigravity:snapshot:work-2");
        assert_eq!(r2.identity.title, "Work-2");
        assert_eq!(r2.observed_at, fallback);
    }

    #[test]
    fn parses_usage_with_custom_identity() {
        let out = r#"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.85}]}]}}}"#;
        let id = Identity {
            key: "antigravity:profile:agy2".into(),
            provider: Provider::Antigravity,
            title: "agy2".into(),
            subtitle: Some("mikael2".into()),
            rank: 3,
        };
        let r = parse_usage_with_identity(out, id, "agy-ssh:C:\\agy2.cmd", Utc::now()).unwrap();
        assert_eq!(r.identity.key, "antigravity:profile:agy2");
        assert_eq!(r.identity.title, "agy2");
        assert_eq!(r.identity.subtitle.as_deref(), Some("mikael2"));
        assert!(r.live);
        assert_eq!(r.windows.len(), 1);
    }
    #[test]
    fn named_profile_gets_distinct_identity() {
        let out = r#"{"status":"SUCCESS","command":{"data":{"groups":[
 {"name":"Gemini Models","buckets":[
   {"name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.98}]}
]}}}"#;
        let def = parse_usage(out, "agy-cli", Utc::now()).unwrap();
        let prof = parse_usage_for(
            out,
            "agy-cli:/Users/me/.agy-mikael",
            Some("mikael"),
            Utc::now(),
        )
        .unwrap();
        assert_eq!(def.identity.key, "antigravity:default");
        assert_eq!(def.identity.title, "Antigravity");
        assert_eq!(prof.identity.key, "antigravity:profile:mikael");
        assert_eq!(prof.identity.title, "Mikael");
    }
}
