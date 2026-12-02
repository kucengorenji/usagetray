//! Claude Code `get_usage` control response and Claude desktop `plan-usage-history.json`.

use chrono::{DateTime, TimeZone, Utc};
use serde_json::Value;

use crate::model::{Extra, Identity, LimitWindow, Provider, Reading, ResetGrant, WindowKind};
use crate::util::{num, parse_time, str_of, title_case};

/// Note for a response whose `rate_limits` is missing; transient, so callers may retry.
pub const NO_LIMITS_RETURNED: &str = "Claude did not return limits";

/// Identity fields from `.claude.json` (`oauthAccount`), never from credentials.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ClaudeAccount {
    pub email: Option<String>,
    pub org_uuid: Option<String>,
    pub org_name: Option<String>,
}

impl ClaudeAccount {
    pub fn from_claude_json(v: &Value) -> Option<Self> {
        let oa = v.get("oauthAccount")?;
        if !oa.is_object() {
            return None;
        }
        Some(ClaudeAccount {
            email: str_of(oa, "emailAddress"),
            org_uuid: str_of(oa, "organizationUuid"),
            org_name: str_of(oa, "organizationName"),
        })
    }

    /// Fallback from the `initialize` response's `account` object.
    pub fn from_init(v: &Value) -> Option<Self> {
        let a = v.get("account")?;
        Some(ClaudeAccount {
            email: str_of(a, "email"),
            org_uuid: str_of(a, "organizationUuid")
                .or_else(|| str_of(a, "organization_uuid"))
                .or_else(|| str_of(a, "org_id")),
            org_name: str_of(a, "organization").or_else(|| str_of(a, "organizationName")),
        })
    }

    pub fn key(&self) -> Option<String> {
        if let Some(org) = &self.org_uuid {
            return Some(format!("claude:{org}"));
        }
        if let Some(email) = &self.email {
            if let Some(org_name) = self
                .org_name
                .as_ref()
                .filter(|o| !o.is_empty() && *o != email)
            {
                return Some(format!("claude:email:{email}:org:{org_name}"));
            }
            return Some(format!("claude:email:{email}"));
        }
        self.org_name.as_ref().map(|o| format!("claude:org:{o}"))
    }
}

pub fn identity(account: &ClaudeAccount, plan: Option<&str>, rank: u8) -> Option<Identity> {
    let key = account.key()?;
    let title = account
        .email
        .clone()
        .or_else(|| account.org_name.clone())
        .unwrap_or_else(|| "Claude account".into());
    let mut sub = Vec::new();
    if let Some(p) = plan.filter(|p| !p.is_empty()) {
        sub.push(title_case(p));
    }
    if let Some(org) = account
        .org_name
        .as_ref()
        .filter(|o| Some(*o) != account.email.as_ref())
    {
        sub.push(org.clone());
    }
    Some(Identity {
        key,
        provider: Provider::Claude,
        title,
        subtitle: (!sub.is_empty()).then(|| sub.join(" · ")),
        rank,
    })
}

/// Parse `response.response` of the `get_usage` control request.
pub fn parse_usage(
    resp: &Value,
    account: &ClaudeAccount,
    instance_id: &str,
    now: DateTime<Utc>,
) -> Option<Reading> {
    let plan = str_of(resp, "subscription_type");
    let identity = identity(account, plan.as_deref(), 3)?;
    let mut reading = Reading {
        identity,
        instance_id: instance_id.to_string(),
        live: true,
        observed_at: now,
        windows: Vec::new(),
        extras: Vec::new(),
        note: None,
    };
    if resp.get("rate_limits_available").and_then(Value::as_bool) != Some(true) {
        reading.note = Some("This login has no plan limits".into());
        return Some(reading);
    }
    let rl = resp.get("rate_limits").filter(|v| v.is_object());
    let Some(rl) = rl else {
        reading.note = Some(NO_LIMITS_RETURNED.into());
        return Some(reading);
    };
    // Fields can live either inside `rate_limits` or next to it, depending on CLI version.
    let field = |k: &str| {
        rl.get(k)
            .filter(|v| !v.is_null())
            .or_else(|| resp.get(k).filter(|v| !v.is_null()))
    };

    if let Some(limits) = field("limits")
        .and_then(Value::as_array)
        .filter(|a| !a.is_empty())
    {
        for l in limits {
            let kind_s = str_of(l, "kind").unwrap_or_default();
            let scope = str_of(l, "scope");
            let (label, kind) = match kind_s.as_str() {
                "session" => ("5-hour".to_string(), WindowKind::FiveHour),
                "weekly_all" => ("Weekly".to_string(), WindowKind::Weekly),
                k if k.starts_with("weekly_") => {
                    let s = scope.unwrap_or_else(|| title_case(&k["weekly_".len()..]));
                    (format!("Weekly · {s}"), WindowKind::WeeklyScoped)
                }
                k => (scope.unwrap_or_else(|| title_case(k)), WindowKind::Other),
            };
            let used = num(l, "percent").unwrap_or(0.0);
            let mins = match kind {
                WindowKind::FiveHour => Some(300),
                WindowKind::Weekly | WindowKind::WeeklyScoped => Some(10080),
                _ => None,
            };
            reading.windows.push(
                LimitWindow::new(label, kind, used)
                    .resets(l.get("resets_at").and_then(parse_time))
                    .mins(mins),
            );
        }
    } else {
        if let Some(fh) = field("five_hour") {
            reading.windows.push(
                LimitWindow::new(
                    "5-hour",
                    WindowKind::FiveHour,
                    num(fh, "utilization").unwrap_or(0.0),
                )
                .resets(fh.get("resets_at").and_then(parse_time))
                .mins(Some(300)),
            );
        }
        if let Some(sd) = field("seven_day") {
            reading.windows.push(
                LimitWindow::new(
                    "Weekly",
                    WindowKind::Weekly,
                    num(sd, "utilization").unwrap_or(0.0),
                )
                .resets(sd.get("resets_at").and_then(parse_time))
                .mins(Some(10080)),
            );
        }
        if let Some(ms) = field("model_scoped").and_then(Value::as_array) {
            for m in ms {
                let name = str_of(m, "display_name").unwrap_or_else(|| "model".into());
                reading.windows.push(
                    LimitWindow::new(
                        format!("Weekly · {name}"),
                        WindowKind::WeeklyScoped,
                        num(m, "utilization").unwrap_or(0.0),
                    )
                    .resets(m.get("resets_at").and_then(parse_time))
                    .mins(Some(10080)),
                );
            }
        }
    }

    if let Some(spend) =
        field("spend").filter(|s| s.get("enabled").and_then(Value::as_bool) == Some(true))
    {
        let used = spend.get("used").and_then(money);
        let limit = spend.get("limit").and_then(money);
        let detail = match (used, limit) {
            (Some((u, c)), Some((l, _))) => format!("{u:.2} of {l:.2} {c}"),
            (Some((u, c)), None) => format!("{u:.2} {c} used"),
            _ => "enabled".into(),
        };
        reading.extras.push(Extra::new("Extra usage", detail));
    } else if let Some(eu) =
        field("extra_usage").filter(|e| e.get("is_enabled").and_then(Value::as_bool) == Some(true))
    {
        let used = num(eu, "used_credits");
        let limit = num(eu, "monthly_limit");
        let detail = match (used, limit) {
            (Some(u), Some(l)) => format!("{u:.2} of {l:.2}"),
            (Some(u), None) => format!("{u:.2} used"),
            _ => "enabled".into(),
        };
        reading.extras.push(Extra::new("Extra usage", detail));
    }

    if let Some(rows) = field("seven_day_breakdown")
        .and_then(|b| b.get("rows"))
        .and_then(Value::as_array)
    {
        let parts: Vec<String> = rows
            .iter()
            .filter_map(|r| {
                let p = num(r, "percent")?;
                (p >= 1.0)
                    .then(|| format!("{} {p:.0}%", str_of(r, "display_name").unwrap_or_default()))
            })
            .collect();
        if !parts.is_empty() {
            reading
                .extras
                .push(Extra::new("Weekly mix", parts.join(" · ")));
        }
    }
    if let Some(status) = field("cedar_ember") {
        reading.extras.extend(parse_resets(status));
    }
    Some(reading)
}

/// Reset grants, apart from the windows' own scheduled resets: how many
/// are left of each, and until when.
pub fn parse_resets(status: &Value) -> Vec<Extra> {
    let Some(grants) = status.get("grants").and_then(Value::as_array) else {
        return Vec::new();
    };
    grants
        .iter()
        .filter_map(|g| {
            let count = g.get("resets_left")?.as_u64().filter(|n| *n > 0)?;
            let kind = if g.get("gives_back_weekly").and_then(Value::as_bool) == Some(true) {
                "Fable"
            } else {
                match g.get("type").and_then(Value::as_str) {
                    Some("full") => "Full",
                    Some("session") => "5-hour",
                    Some("weekly") => "Weekly",
                    _ => return None,
                }
            };
            // A malformed deadline must not read as a grant that never expires.
            let time = |key| match g.get(key) {
                None | Some(Value::Null) => Some(None),
                Some(v) => parse_time(v).map(Some),
            };
            let mut e = Extra::new(format!("{kind} resets"), count.to_string());
            e.reset = Some(ResetGrant {
                count,
                starts_at: time("starts_at")?,
                expires_at: time("ends_at")?,
                no_expiry: false,
                paused: g.get("paused").and_then(Value::as_bool).unwrap_or(false),
                usable_now: g
                    .get("usable_now")
                    .and_then(Value::as_bool)
                    .unwrap_or(false),
            });
            Some(e)
        })
        .collect()
}

/// `{amount_minor, currency, exponent}` → (amount, currency).
fn money(v: &Value) -> Option<(f64, String)> {
    let minor = num(v, "amount_minor")?;
    let exp = num(v, "exponent").unwrap_or(2.0) as i32;
    let cur = str_of(v, "currency").unwrap_or_else(|| "USD".into());
    Some((minor / 10f64.powi(exp), cur))
}

/// Latest Claude desktop sample per organization.
#[derive(Clone, Debug, PartialEq)]
pub struct DesktopSample {
    pub org: String,
    pub at: DateTime<Utc>,
    pub five_hour: Option<f64>,
    pub weekly: Option<f64>,
}

pub fn parse_desktop_history(v: &Value) -> Vec<DesktopSample> {
    let mut latest: Vec<DesktopSample> = Vec::new();
    let Some(samples) = v.get("samples").and_then(Value::as_array) else {
        return latest;
    };
    for s in samples {
        let (Some(t), Some(org)) = (num(s, "t"), str_of(s, "org")) else {
            continue;
        };
        let ms = if t > 1e10 {
            t as i64
        } else {
            (t * 1000.0) as i64
        };
        let Some(at) = Utc.timestamp_millis_opt(ms).single() else {
            continue;
        };
        let u = s.get("u");
        let sample = DesktopSample {
            org: org.clone(),
            at,
            five_hour: u.and_then(|u| num(u, "fh")),
            weekly: u.and_then(|u| num(u, "sd")),
        };
        match latest.iter_mut().find(|d| d.org == org) {
            Some(d) if d.at < at => *d = sample,
            Some(_) => {}
            None => latest.push(sample),
        }
    }
    latest
}

pub fn desktop_reading(
    sample: &DesktopSample,
    title: Option<Identity>,
    instance_id: &str,
) -> Reading {
    let identity = title.unwrap_or_else(|| Identity {
        key: format!("claude:{}", sample.org),
        provider: Provider::Claude,
        title: format!("Claude org {}", &sample.org[..sample.org.len().min(8)]),
        subtitle: None,
        rank: 1,
    });
    let mut windows = Vec::new();
    if let Some(fh) = sample.five_hour {
        windows.push(LimitWindow::new("5-hour", WindowKind::FiveHour, fh).mins(Some(300)));
    }
    if let Some(sd) = sample.weekly {
        windows.push(LimitWindow::new("Weekly", WindowKind::Weekly, sd).mins(Some(10080)));
    }
    Reading {
        identity,
        instance_id: instance_id.to_string(),
        live: false,
        observed_at: sample.at,
        windows,
        extras: Vec::new(),
        note: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn acct() -> ClaudeAccount {
        ClaudeAccount {
            email: Some("a@example.com".into()),
            org_uuid: Some("org-1".into()),
            org_name: Some("Acme".into()),
        }
    }

    #[test]
    fn new_shape_limits() {
        let v = json!({
            "subscription_type": "pro",
            "rate_limits_available": true,
            "rate_limits": {
                "five_hour": {"utilization": 1},
                "limits": [
                    {"kind": "session", "percent": 22, "resets_at": "2026-10-30T15:29:59.808085+00:00", "scope": null},
                    {"kind": "weekly_all", "percent": 14, "resets_at": "2026-11-04T09:59:59+00:00"},
                    {"kind": "weekly_opus", "percent": 40, "scope": "Opus"}
                ],
                "spend": {"enabled": true, "used": {"amount_minor": 250, "currency": "USD", "exponent": 2},
                          "limit": {"amount_minor": 1000, "currency": "USD", "exponent": 2}},
                "seven_day_breakdown": {"rows": [
                    {"display_name": "Claude Code", "percent": 99.6},
                    {"display_name": "Chats", "percent": 0.4}
                ]}
            }
        });
        let r = parse_usage(&v, &acct(), "i", Utc::now()).unwrap();
        assert_eq!(r.identity.key, "claude:org-1");
        assert_eq!(r.identity.subtitle.as_deref(), Some("Pro · Acme"));
        let labels: Vec<_> = r.windows.iter().map(|w| w.label.as_str()).collect();
        assert_eq!(labels, ["5-hour", "Weekly", "Weekly · Opus"]);
        assert_eq!(r.windows[0].used_percent, 22.0);
        assert!(r.windows[0].resets_at.is_some());
        assert_eq!(r.extras[0], Extra::new("Extra usage", "2.50 of 10.00 USD"));
        assert_eq!(r.extras[1], Extra::new("Weekly mix", "Claude Code 100%"));
    }

    #[test]
    fn reset_grants_keep_kinds_and_deadlines() {
        let status = json!({"eligible": true, "grants": [
            {"id":"fable", "type":"weekly", "gives_back_weekly":true, "resets_left":2,
             "ends_at":"2026-12-01T00:00:00Z", "usable_now":true},
            {"id":"full", "type":"full", "resets_left":1, "paused":true},
            {"type":"full", "resets_left":0},
            {"type":"full", "resets_left":-1},
            {"type":"full", "resets_left":3, "ends_at":"bad"},
            {"type":"unknown", "resets_left":1}
        ]});
        let extras = parse_resets(&status);
        assert_eq!(extras.len(), 2);
        assert_eq!(extras[0].label, "Fable resets");
        let fable = extras[0].reset.as_ref().unwrap();
        assert_eq!(fable.count, 2);
        assert!(fable.expires_at.is_some());
        assert!(fable.usable_now);
        assert_eq!(extras[1].label, "Full resets");
        assert!(extras[1].reset.as_ref().unwrap().paused);
        let v = json!({"rate_limits_available":true, "rate_limits": {
            "five_hour":{"utilization":10}, "cedar_ember":status
        }});
        let reading = parse_usage(&v, &acct(), "i", Utc::now()).unwrap();
        assert_eq!(reading.extras, extras);
        let old: Extra = serde_json::from_value(json!({"label":"old", "detail":"2"})).unwrap();
        assert!(old.reset.is_none());
    }

    #[test]
    fn usage_endpoint_body_as_rate_limits() {
        let v = json!({"subscription_type":"pro", "rate_limits_available":true, "rate_limits": {
            "five_hour": {"utilization": 6.0, "resets_at": "2026-12-02T14:00:00Z"},
            "seven_day": {"utilization": 70.0, "resets_at": "2026-12-06T13:00:00Z"},
            "cedar_ember": {"grants": [
                {"type":"full", "resets_left":4, "ends_at":"2026-12-10T22:00:00Z", "usable_now":true}
            ]}
        }});
        let r = parse_usage(&v, &acct(), "i", Utc::now()).unwrap();
        assert_eq!(r.windows.len(), 2);
        assert_eq!(r.extras.len(), 1);
        assert_eq!(r.extras[0].label, "Full resets");
        assert_eq!(r.extras[0].reset.as_ref().unwrap().count, 4);
    }

    #[test]
    fn old_shape_limits() {
        let v = json!({
            "rate_limits_available": true,
            "rate_limits": {
                "five_hour": {"utilization": 50.5, "resets_at": "2026-10-30T15:00:00Z"},
                "seven_day": {"utilization": 10},
                "model_scoped": [{"display_name": "Sonnet", "utilization": 3}],
                "extra_usage": {"is_enabled": true, "used_credits": 1.5, "monthly_limit": 20}
            }
        });
        let r = parse_usage(&v, &acct(), "i", Utc::now()).unwrap();
        let labels: Vec<_> = r.windows.iter().map(|w| w.label.as_str()).collect();
        assert_eq!(labels, ["5-hour", "Weekly", "Weekly · Sonnet"]);
        assert_eq!(r.extras[0].detail, "1.50 of 20.00");
    }

    #[test]
    fn no_plan_limits() {
        let v = json!({"rate_limits_available": false});
        let r = parse_usage(&v, &acct(), "i", Utc::now()).unwrap();
        assert!(r.windows.is_empty());
        assert_eq!(r.note.as_deref(), Some("This login has no plan limits"));
    }

    #[test]
    fn identity_fallback_to_email() {
        let a = ClaudeAccount {
            email: Some("x@y.z".into()),
            ..Default::default()
        };
        assert_eq!(a.key().unwrap(), "claude:email:x@y.z");
        let init = json!({"account": {"email": "x@y.z", "organization": "x@y.z"}});
        assert_eq!(
            ClaudeAccount::from_init(&init).unwrap().email.unwrap(),
            "x@y.z"
        );
        // Two different organizations under the same email must not merge when org_uuid is absent.
        let org_a = ClaudeAccount::from_init(
            &json!({"account": {"email": "x@y.z", "organization": "Org A"}}),
        )
        .unwrap();
        let org_b = ClaudeAccount::from_init(
            &json!({"account": {"email": "x@y.z", "organization": "Org B"}}),
        )
        .unwrap();
        assert_ne!(org_a.key(), org_b.key());
    }

    #[test]
    fn desktop_history_seconds_and_millis() {
        let v = json!({"samples": [
            {"t": 1793357193333u64, "org": "o1", "u": {"fh": 5, "sd": 74}},
            {"t": 1793357000, "org": "o1", "u": {"fh": 1, "sd": 70}},
            {"t": 1793000000, "org": "o2", "u": {"fh": 0, "sd": 3}}
        ]});
        let s = parse_desktop_history(&v);
        assert_eq!(s.len(), 2);
        assert_eq!(s[0].weekly, Some(74.0));
        let r = desktop_reading(&s[0], None, "d");
        assert_eq!(r.identity.key, "claude:o1");
        assert!(!r.live);
        assert!(r.windows.iter().all(|w| w.resets_at.is_none()));
    }
}
