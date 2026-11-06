//! Grok plan details from the CLI's own log (`~/.grok/logs/unified.jsonl`). The CLI logs its
//! billing config but no usage percentage, so a Grok card carries the plan and period only.

use chrono::{DateTime, Utc};
use serde_json::Value;

use crate::model::{Extra, Identity, Provider, Reading};
use crate::util::{parse_time, str_of, title_case};

pub const ACCOUNT_KEY: &str = "grok:default";
pub const NO_LIMITS: &str =
    "Grok does not report plan limits locally; tokens and cost are in Usage";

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
    if let Some((at, ctx)) = &billing {
        observed_at = *at;
        if let Some(tier) = str_of(ctx, "subscriptionTier").filter(|t| !t.is_empty()) {
            subtitle = Some(format!("{tier} plan"));
        }
        let period = ctx.get("config").and_then(|c| c.get("currentPeriod"));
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
    }
    Reading {
        identity: Identity {
            key: ACCOUNT_KEY.into(),
            provider: Provider::Grok,
            title: "Grok".into(),
            subtitle,
            rank: 1,
        },
        instance_id: instance_id.to_string(),
        live: false,
        observed_at,
        windows: Vec::new(),
        extras,
        note: Some(NO_LIMITS.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn no_billing_line() {
        assert!(last_billing("{\"msg\":\"x\"}\n").is_none());
        let r = reading(None, "grok-cli:x", Utc::now());
        assert!(r.extras.is_empty() && r.note.is_some());
    }
}
