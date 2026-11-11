//! Codex `app-server` JSON-RPC results and the passive rollout fallback.

use chrono::{DateTime, Duration, Utc};
use serde_json::Value;

use crate::model::{Extra, Identity, LimitWindow, Provider, Reading, ResetGrant, WindowKind};
use crate::util::{num, parse_time, str_of, title_case, window_label};

pub enum CodexOutcome {
    Reading(Reading),
    NotSignedIn,
}

/// A named CLI profile can identify the workspace when account/read omits its name.
pub fn profile_workspace(home: &str) -> Option<String> {
    // Accept native Windows, UNC and Linux paths regardless of the host running tests.
    let mut parts = home.trim_end_matches(['/', '\\']).rsplit(['/', '\\']);
    let dir = parts.next()?;
    let profile = if dir.eq_ignore_ascii_case("codex-home") {
        let profile = parts.next()?;
        if !parts.next()?.eq_ignore_ascii_case("Profiles") {
            return None;
        }
        profile
    } else {
        dir.strip_prefix(".codex-")?
    };
    let name = profile.replace(['-', '_'], " ");
    let name = match name.to_lowercase().as_str() {
        "borndigital" | "born digital" => "Born Digital".to_string(),
        "work" | "work" => "work".to_string(),
        _ => title_case(&name),
    };
    (!name.trim().is_empty()).then_some(name)
}

fn kind_for(mins: i64) -> WindowKind {
    match mins {
        300 => WindowKind::FiveHour,
        10080 => WindowKind::Weekly,
        m if (40_000..=46_000).contains(&m) => WindowKind::Monthly,
        _ => WindowKind::Other,
    }
}

/// `primary`/`secondary` are positions, not durations.
fn window(
    slot: &Value,
    primary: bool,
    plan: Option<&str>,
    suffix: Option<&str>,
) -> Option<LimitWindow> {
    if !slot.is_object() {
        return None;
    }
    let used = num(slot, "usedPercent").or_else(|| num(slot, "used_percent"))?;
    let mins = num(slot, "windowDurationMins")
        .or_else(|| num(slot, "window_minutes"))
        .map(|m| m as i64)
        .or(Some(match (primary, plan) {
            (true, Some("free" | "go")) => 43200,
            (true, _) => 300,
            (false, _) => 10080,
        }));
    let base = window_label(mins.unwrap_or(300));
    let label = match suffix {
        Some(s) => format!("{base} · {s}"),
        None => base,
    };
    let kind = if suffix.is_some() {
        WindowKind::Other
    } else {
        kind_for(mins.unwrap_or(300))
    };
    let resets = slot
        .get("resetsAt")
        .or_else(|| slot.get("resets_at"))
        .and_then(parse_time);
    Some(
        LimitWindow::new(label, kind, used)
            .resets(resets)
            .mins(mins),
    )
}

pub fn parse_app_server(
    account_result: Option<&Value>,
    limits_result: Option<&Value>,
    instance_id: &str,
    workspace_hint: Option<&str>,
    now: DateTime<Utc>,
) -> CodexOutcome {
    let account = account_result
        .and_then(|r| r.get("account"))
        .filter(|a| a.is_object());
    let snapshot_root = limits_result.filter(|r| r.is_object());
    let snapshot = snapshot_root.and_then(|r| {
        r.get("rateLimitsByLimitId")
            .and_then(|m| m.get("codex"))
            .filter(|v| v.is_object())
            .or_else(|| r.get("rateLimits").filter(|v| v.is_object()))
    });
    if account.is_none() && snapshot.is_none() {
        return CodexOutcome::NotSignedIn;
    }

    let email = account.and_then(|a| str_of(a, "email"));
    let plan = account
        .and_then(|a| str_of(a, "planType"))
        .or_else(|| snapshot.and_then(|s| str_of(s, "planType")));
    let account_id = snapshot_root
        .and_then(|r| str_of(r, "accountId"))
        .or_else(|| {
            account_result
                .and_then(|r| r.get("workspaceRouting"))
                .and_then(|w| str_of(w, "chatgptAccountId"))
        });
    let reported_workspace = account_result
        .and_then(|r| str_of(r, "workspaceName"))
        .filter(|name| !name.trim().is_empty());
    let rank = if reported_workspace.is_some() {
        5
    } else if workspace_hint.is_some() {
        4
    } else {
        3
    };
    let workspace = reported_workspace.or_else(|| workspace_hint.map(str::to_string));
    let key = match (&account_id, &email) {
        (Some(id), _) => format!("codex:{id}"),
        (None, Some(e)) => format!("codex:email:{e}"),
        (None, None) => format!("codex:instance:{instance_id}"),
    };
    let title = workspace
        .clone()
        .or_else(|| email.clone())
        .unwrap_or_else(|| "Codex account".into());
    let mut sub = Vec::new();
    if workspace.is_some() {
        if let Some(e) = &email {
            sub.push(e.clone());
        }
    }
    if let Some(p) = &plan {
        sub.push(title_case(p));
    }
    // Several workspaces can share one email; the account id tells them apart.
    if workspace.is_none() {
        if let Some(id) = &account_id {
            sub.push(format!("workspace {}", &id[..id.len().min(8)]));
        }
    }

    let mut reading = Reading {
        identity: Identity {
            key,
            provider: Provider::Codex,
            title,
            subtitle: (!sub.is_empty()).then(|| sub.join(" · ")),
            rank,
        },
        instance_id: instance_id.to_string(),
        live: true,
        observed_at: now,
        windows: Vec::new(),
        extras: Vec::new(),
        note: None,
    };

    if let Some(s) = snapshot {
        add_snapshot(&mut reading, s, plan.as_deref(), None);
        if let Some(il) = s.get("individualLimit").filter(|v| v.is_object()) {
            if let Some(rem) = num(il, "remainingPercent") {
                reading.windows.push(LimitWindow::new(
                    "Monthly credit limit",
                    WindowKind::Monthly,
                    100.0 - rem,
                ));
            }
        }
        if let Some(c) = s.get("credits").filter(|v| v.is_object()) {
            if c.get("unlimited").and_then(Value::as_bool) == Some(true) {
                reading.extras.push(Extra::new("Credits", "unlimited"));
            } else if c.get("hasCredits").and_then(Value::as_bool) == Some(true) {
                let bal = c
                    .get("balance")
                    .map(|b| match b {
                        Value::String(s) => s.clone(),
                        Value::Number(n) => n.to_string(),
                        _ => "available".into(),
                    })
                    .unwrap_or_else(|| "available".into());
                reading.extras.push(Extra::new("Credits", bal));
            }
        }
    }
    if let Some(by_id) = snapshot_root
        .and_then(|r| r.get("rateLimitsByLimitId"))
        .and_then(Value::as_object)
    {
        for (id, s) in by_id {
            if id == "codex" {
                continue;
            }
            let name = str_of(s, "limitName").unwrap_or_else(|| id.clone());
            add_snapshot(&mut reading, s, plan.as_deref(), Some(&name));
        }
    }
    if let Some(credits) = snapshot_root.and_then(|r| r.get("rateLimitResetCredits")) {
        reading.extras.extend(reset_credits(credits));
    }
    CodexOutcome::Reading(reading)
}

fn reset_credits(summary: &Value) -> Vec<Extra> {
    let count = summary
        .get("availableCount")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let mut extras = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for credit in summary
        .get("credits")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        if extras.len() as u64 >= count {
            break;
        }
        if credit.get("status").and_then(Value::as_str) != Some("available") {
            continue;
        }
        let Some(id) = credit.get("id").and_then(Value::as_str) else {
            continue;
        };
        if !seen.insert(id) {
            continue;
        }
        let mut extra = Extra::new("Banked resets", "1");
        extra.reset = Some(ResetGrant {
            count: 1,
            starts_at: None,
            expires_at: credit.get("expiresAt").and_then(parse_time),
            // The protocol distinguishes a non-expiring credit from absent details.
            no_expiry: credit.get("expiresAt") == Some(&Value::Null),
            paused: false,
            usable_now: true,
        });
        extras.push(extra);
    }
    // Detail lists may be capped; preserve the count without inventing deadlines.
    let unknown = count.saturating_sub(extras.len() as u64);
    if unknown > 0 {
        let mut extra = Extra::new("Banked resets", unknown.to_string());
        extra.reset = Some(ResetGrant {
            count: unknown,
            starts_at: None,
            expires_at: None,
            no_expiry: false,
            paused: false,
            usable_now: true,
        });
        extras.push(extra);
    }
    extras
}

fn add_snapshot(reading: &mut Reading, s: &Value, plan: Option<&str>, suffix: Option<&str>) {
    if let Some(w) = s.get("primary").and_then(|p| window(p, true, plan, suffix)) {
        reading.windows.push(w);
    }
    if let Some(w) = s
        .get("secondary")
        .and_then(|p| window(p, false, plan, suffix))
    {
        reading.windows.push(w);
    }
}

/// Windows from the last `rate_limits` line in a rollout file (passive fallback).
pub fn parse_rollout_tail(tail: &str) -> Option<(DateTime<Utc>, Vec<LimitWindow>)> {
    let line = tail.lines().rev().find(|l| l.contains("\"rate_limits\""))?;
    let v: Value = serde_json::from_str(line).ok()?;
    let at = v.get("timestamp").and_then(parse_time)?;
    let rl = v.get("payload")?.get("rate_limits")?;
    let plan = str_of(rl, "plan_type");
    let mut out = Vec::new();
    for (slot, primary) in [("primary", true), ("secondary", false)] {
        let Some(s) = rl.get(slot).filter(|s| s.is_object()) else {
            continue;
        };
        let Some(mut w) = window(s, primary, plan.as_deref(), None) else {
            continue;
        };
        if w.resets_at.is_none() {
            if let Some(secs) = num(s, "resets_in_seconds") {
                w.resets_at = Some(at + Duration::seconds(secs as i64));
            }
        }
        out.push(w);
    }
    Some((at, out))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn app_server_team() {
        let account = json!({"account": {"type": "chatgpt", "email": "a@b.c", "planType": "team"},
            "workspaceRouting": {"chatgptAccountId": "acc-1"}});
        let limits = json!({
            "rateLimits": {"primary": {"usedPercent": 1}},
            "rateLimitsByLimitId": {
                "codex": {"primary": {"usedPercent": 9, "windowDurationMins": 300, "resetsAt": 1793383598},
                          "secondary": {"usedPercent": 47, "windowDurationMins": 10080, "resetsAt": 1793774577},
                          "credits": {"hasCredits": true, "unlimited": false, "balance": "12.5"},
                          "individualLimit": {"remainingPercent": 80}},
                "gpt-x": {"limitName": "GPT-X", "primary": {"usedPercent": 5, "windowDurationMins": 300}}
            },
            "rateLimitResetCredits": {"availableCount": 2},
            "accountId": "acc-1"
        });
        let CodexOutcome::Reading(r) =
            parse_app_server(Some(&account), Some(&limits), "i", None, Utc::now())
        else {
            panic!("expected reading");
        };
        assert_eq!(r.identity.key, "codex:acc-1");
        assert_eq!(r.identity.title, "a@b.c");
        assert_eq!(
            r.identity.subtitle.as_deref(),
            Some("Team · workspace acc-1")
        );
        let labels: Vec<_> = r.windows.iter().map(|w| w.label.as_str()).collect();
        assert_eq!(
            labels,
            ["5-hour", "Weekly", "Monthly credit limit", "5-hour · GPT-X"]
        );
        assert_eq!(r.windows[1].used_percent, 47.0);
        assert_eq!(r.windows[2].used_percent, 20.0);
        assert!(r.extras.contains(&Extra::new("Credits", "12.5")));
        assert_eq!(
            r.extras
                .iter()
                .find(|e| e.label == "Banked resets")
                .unwrap()
                .reset
                .as_ref()
                .unwrap()
                .count,
            2
        );
    }

    #[test]
    fn reset_expiries_survive_storage_and_reach_hover_text() {
        use crate::{discovery::Inventory, fmt, state, store::Store};
        let now = Utc::now();
        let first = now + Duration::days(3);
        let second = now + Duration::days(4);
        let limits = json!({"accountId":"resets-test", "rateLimits":{},
        "rateLimitResetCredits":{"availableCount":2,"credits":[
            {"id":"one","status":"available","expiresAt":first.timestamp()},
            {"id":"two","status":"available","expiresAt":second.timestamp()}
        ]}});
        let CodexOutcome::Reading(r) = parse_app_server(None, Some(&limits), "cli", None, now)
        else {
            panic!()
        };
        let store = Store::memory().unwrap();
        store.put_reading(&r).unwrap();
        let s = state::build(
            &store,
            &Inventory::default(),
            &state::Settings::default(),
            now,
        );
        let badges = fmt::reset_badges(&s.accounts[0], now);
        assert_eq!(badges.len(), 1);
        assert_eq!(badges[0].text, "2");
        assert_eq!(badges[0].tooltip.lines().count(), 2);
        for t in [first, second] {
            assert!(badges[0].tooltip.contains(
                &t.with_timezone(&chrono::Local)
                    .format("%Y-%m-%d %H:%M")
                    .to_string()
            ));
        }
        let later = fmt::reset_badges(&s.accounts[0], first + Duration::seconds(1));
        assert_eq!(later[0].text, "1");
    }

    #[test]
    fn reset_credit_details_can_be_partial_or_unavailable() {
        let extras = reset_credits(&json!({"availableCount":3,"credits":[
            {"id":"one","status":"available","expiresAt":null},
            {"id":"one","status":"available","expiresAt":null},
            {"id":"spent","status":"redeemed","expiresAt":123}
        ]}));
        assert_eq!(extras.len(), 2);
        assert!(extras[0].reset.as_ref().unwrap().no_expiry);
        assert_eq!(extras[1].reset.as_ref().unwrap().count, 2);
        assert!(!extras[1].reset.as_ref().unwrap().no_expiry);
        assert_eq!(
            reset_credits(&json!({"availableCount":2,"credits":null}))[0]
                .reset
                .as_ref()
                .unwrap()
                .count,
            2
        );
        assert!(reset_credits(&json!({"availableCount":0})).is_empty());
    }

    #[test]
    fn named_profiles_stay_distinct_after_default_profile_refresh() {
        use crate::{discovery::Inventory, state, store::Store};

        let store = Store::memory().unwrap();
        let now = Utc::now();
        let account = json!({"account": {
            "type": "chatgpt", "email": "same@example.com", "planType": "team"
        }});
        for (id, home, expected, used) in [
            (
                "born-account",
                "/home/me/.codex-borndigital",
                "Born Digital",
                82.0,
            ),
            (
                "work-account",
                r"C:\Users\me\Documents\Codex\Profiles\work\codex-home",
                "work",
                16.0,
            ),
        ] {
            let limits = json!({"accountId": id, "rateLimits": {
                "secondary": {"usedPercent": used, "windowDurationMins": 10080}
            }});
            let hint = profile_workspace(home);
            let CodexOutcome::Reading(named) =
                parse_app_server(Some(&account), Some(&limits), home, hint.as_deref(), now)
            else {
                panic!("expected named account");
            };
            assert_eq!(named.identity.title, expected);
            assert_eq!(
                named.identity.subtitle.as_deref(),
                Some("same@example.com · Team")
            );
            store.put_reading(&named).unwrap();

            let CodexOutcome::Reading(unnamed) =
                parse_app_server(Some(&account), Some(&limits), "default-profile", None, now)
            else {
                panic!("expected default account");
            };
            store.put_reading(&unnamed).unwrap();
            assert_eq!(
                store.identity(&format!("codex:{id}")).unwrap().title,
                expected
            );
        }
        let state = state::build(
            &store,
            &Inventory::default(),
            &state::Settings::default(),
            now,
        );
        assert_eq!(state.accounts.len(), 2);
        for (title, used) in [("Born Digital", 82.0), ("work", 16.0)] {
            let account = state.accounts.iter().find(|a| a.title == title).unwrap();
            assert_eq!(account.windows[0].used_percent, used);
        }
    }

    #[test]
    fn server_workspace_name_takes_precedence_over_profile_hint() {
        let account = json!({
            "account": {"email": "same@example.com", "planType": "team"},
            "workspaceName": "Renamed Workspace"
        });
        let CodexOutcome::Reading(r) = parse_app_server(
            Some(&account),
            None,
            "named-profile",
            Some("Born Digital"),
            Utc::now(),
        ) else {
            panic!("expected account");
        };
        assert_eq!(r.identity.title, "Renamed Workspace");
        assert_eq!(r.identity.rank, 5);
    }

    #[test]
    fn profile_paths() {
        for path in [
            "/home/me/.codex-work",
            r"\\wsl.localhost\Ubuntu\home\me\.codex-work",
            r"C:\Users\me\Documents\Codex\Profiles\work\codex-home\",
        ] {
            assert_eq!(profile_workspace(path).as_deref(), Some("work"));
        }
        assert_eq!(
            profile_workspace("/home/me/.codex-borndigital").as_deref(),
            Some("Born Digital")
        );
        assert_eq!(profile_workspace("/home/me/.codex"), None);
        assert_eq!(profile_workspace("/home/me/.codex-"), None);
        assert_eq!(profile_workspace("/unrelated/project/codex-home"), None);
    }

    #[test]
    fn positions_without_duration() {
        let limits = json!({"rateLimits": {"planType": "free", "primary": {"usedPercent": 3}, "secondary": {"usedPercent": 4}}});
        let CodexOutcome::Reading(r) = parse_app_server(None, Some(&limits), "i", None, Utc::now())
        else {
            panic!();
        };
        assert_eq!(r.windows[0].label, "Monthly");
        assert_eq!(r.windows[1].label, "Weekly");
    }

    #[test]
    fn not_signed_in() {
        let account = json!({"account": null, "requiresOpenaiAuth": true});
        assert!(matches!(
            parse_app_server(Some(&account), None, "i", None, Utc::now()),
            CodexOutcome::NotSignedIn
        ));
    }

    #[test]
    fn rollout_fallback() {
        let tail = concat!(
            "{\"timestamp\":\"2026-10-29T01:12:59.668Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_percent\":2.0,\"window_minutes\":300,\"resets_at\":1793254375}}}}\n",
            "{\"timestamp\":\"2026-10-29T02:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_percent\":7.0,\"window_minutes\":300,\"resets_in_seconds\":60},\"secondary\":{\"used_percent\":19.0,\"window_minutes\":10080}}}}\n",
            "{\"type\":\"other\"}\n"
        );
        let (at, w) = parse_rollout_tail(tail).unwrap();
        assert_eq!(w.len(), 2);
        assert_eq!(w[0].used_percent, 7.0);
        assert_eq!(w[0].resets_at.unwrap(), at + Duration::seconds(60));
    }
}
