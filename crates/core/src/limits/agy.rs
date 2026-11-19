//! Antigravity `agy -p /usage --output-format json`.

use chrono::{DateTime, Utc};
use serde_json::Value;

use crate::model::{Identity, LimitWindow, Provider, Reading, WindowKind};
use crate::util::{num, parse_time, str_of};

pub const ACCOUNT_KEY: &str = "antigravity:default";

pub fn parse_usage(output: &str, instance_id: &str, now: DateTime<Utc>) -> Result<Reading, String> {
    let start = output.find('{').ok_or("agy printed no JSON")?;
    let mut de = serde_json::Deserializer::from_str(&output[start..]).into_iter::<Value>();
    let v = de
        .next()
        .ok_or("agy printed no JSON")?
        .map_err(|e| format!("agy JSON: {e}"))?;
    if str_of(&v, "status").as_deref() != Some("SUCCESS") {
        return Err(format!(
            "agy /usage status {}",
            str_of(&v, "status").unwrap_or_else(|| "missing".into())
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
            // untouched bucket reports now + the window length.
            windows.push(
                LimitWindow::new(label, kind, (1.0 - rem) * 100.0)
                    .resets(b.get("reset_time").and_then(parse_time))
                    .mins(mins),
            );
        }
    }
    Ok(Reading {
        identity: Identity {
            key: ACCOUNT_KEY.into(),
            provider: Provider::Antigravity,
            title: "Antigravity".into(),
            subtitle: None,
            rank: 3,
        },
        instance_id: instance_id.to_string(),
        live: true,
        observed_at: now,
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

#[cfg(test)]
mod tests {
    use super::*;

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
}
