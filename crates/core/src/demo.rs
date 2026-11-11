//! Labelled demo data for screenshots and UI work (`--demo`). Touches nothing on the machine.

use std::path::PathBuf;

use chrono::{Duration, Utc};

use crate::discovery::Inventory;
use crate::model::{
    Extra, Identity, Instance, InstanceKind, Launcher, LimitWindow, Provider, Reading, UsageRecord,
    WindowKind,
};
use crate::store::{ScanFile, Store};

fn inst(id: &str, provider: Provider, kind: InstanceKind, label: &str, running: bool) -> Instance {
    Instance {
        id: id.into(),
        provider,
        kind,
        label: label.into(),
        home: PathBuf::from(format!("/demo/{id}")),
        bin: None,
        launcher: (!running).then(|| Launcher::Command {
            program: "true".into(),
            args: vec![],
        }),
        running,
        problem: None,
        wsl: None,
    }
}

pub fn inventory() -> Inventory {
    Inventory {
        instances: vec![
            inst(
                "demo-claude-cli",
                Provider::Claude,
                InstanceKind::Cli,
                "CLI",
                true,
            ),
            inst(
                "demo-claude-desktop",
                Provider::Claude,
                InstanceKind::Desktop,
                "Desktop",
                false,
            ),
            inst(
                "demo-claude-work",
                Provider::Claude,
                InstanceKind::Cli,
                "CLI · work",
                true,
            ),
            inst(
                "demo-codex-cli",
                Provider::Codex,
                InstanceKind::Cli,
                "CLI",
                true,
            ),
            inst(
                "demo-codex-wsl",
                Provider::Codex,
                InstanceKind::Wsl,
                "WSL Ubuntu",
                false,
            ),
            inst(
                "demo-agy",
                Provider::Antigravity,
                InstanceKind::Cli,
                "CLI",
                true,
            ),
            inst(
                "grok-cli:demo",
                Provider::Grok,
                InstanceKind::Cli,
                "Grok CLI",
                true,
            ),
            inst(
                "cursor-wsl:demo",
                Provider::Grok,
                InstanceKind::Wsl,
                "Cursor · WSL Ubuntu",
                true,
            ),
            inst(
                "grokbot-desktop:demo",
                Provider::Grok,
                InstanceKind::Desktop,
                "Grok Bot",
                true,
            ),
        ],
        ..Default::default()
    }
}

fn id(key: &str, provider: Provider, title: &str, sub: &str) -> Identity {
    Identity {
        key: key.into(),
        provider,
        title: title.into(),
        subtitle: Some(sub.into()),
        rank: 3,
    }
}

pub fn seed(store: &Store) {
    let now = Utc::now();
    let five = |used: f64, mins_left: i64| {
        LimitWindow::new("5-hour", WindowKind::FiveHour, used)
            .resets(Some(now + Duration::minutes(mins_left)))
            .mins(Some(300))
    };
    let week = |used: f64, hours_left: i64| {
        LimitWindow::new("Weekly", WindowKind::Weekly, used)
            .resets(Some(now + Duration::hours(hours_left)))
            .mins(Some(10080))
    };
    let accounts = vec![
        (
            id(
                "demo:claude:1",
                Provider::Claude,
                "Demo data · alex@example.com",
                "Max · Example Org",
            ),
            "demo-claude-cli",
            vec![
                five(42.0, 130),
                week(61.0, 70),
                LimitWindow::new("Weekly · Opus", WindowKind::WeeklyScoped, 18.0),
            ],
            {
                let mut extras = crate::limits::claude::parse_resets(&serde_json::json!({"grants":[
                    {"type":"weekly", "gives_back_weekly":true, "resets_left":2,
                     "ends_at":(now + Duration::days(5)).to_rfc3339(), "usable_now":true},
                    {"type":"full", "resets_left":1,
                     "ends_at":(now + Duration::days(12)).to_rfc3339(), "usable_now":true}
                ]}));
                extras.push(Extra::new("Weekly mix", "Claude Code 88% · Chats 12%"));
                extras
            },
            0,
        ),
        (
            id(
                "demo:claude:2",
                Provider::Claude,
                "Demo data · sam@example.com",
                "Pro",
            ),
            "demo-claude-work",
            vec![five(8.0, 250), week(23.0, 120)],
            vec![],
            0,
        ),
        (
            id(
                "demo:codex:1",
                Provider::Codex,
                "Demo data · work",
                "ops@example.com · Team",
            ),
            "demo-codex-cli",
            vec![five(77.0, 45), week(91.0, 30)],
            vec![
                Extra::new("Credits", "12.50"),
                Extra::new("Banked resets", "2"),
            ],
            0,
        ),
        (
            id(
                "demo:codex:2",
                Provider::Codex,
                "Demo data · personal",
                "Plus",
            ),
            "demo-codex-wsl",
            vec![five(100.0, 20), week(54.0, 90)],
            vec![],
            200,
        ),
        (
            id(
                "demo:agy",
                Provider::Antigravity,
                "Demo data · Antigravity",
                "Google AI Pro",
            ),
            "demo-agy",
            vec![
                LimitWindow::new("Gemini Models · 5-hour", WindowKind::FiveHour, 12.0)
                    .resets(Some(now + Duration::minutes(200)))
                    .mins(Some(300)),
                LimitWindow::new("Gemini Models · Weekly", WindowKind::Weekly, 34.0)
                    .resets(Some(now + Duration::hours(80)))
                    .mins(Some(10080)),
            ],
            vec![],
            0,
        ),
    ];
    let mut accounts = accounts;
    // One shared pool: only Grok Bot has numbers, the other sources join the same card.
    let grok = id("demo:grok", Provider::Grok, "Demo data · Grok", "Premium");
    accounts.extend([
        (grok.clone(), "grok-cli:demo", vec![], vec![], 0),
        (grok.clone(), "cursor-wsl:demo", vec![], vec![], 0),
        (
            grok,
            "grokbot-desktop:demo",
            vec![week(20.0, 120)],
            vec![Extra::new("Source", "Grok Bot usage cache")],
            30,
        ),
    ]);
    for (identity, inst, windows, extras, age_mins) in accounts {
        // A rising history so sparklines and pace have something to show.
        for step in (1..=12).rev() {
            let at = now - Duration::minutes(age_mins + step * 20);
            let ws = windows
                .iter()
                .map(|w| LimitWindow {
                    used_percent: (w.used_percent - step as f64 * 3.0).max(0.0),
                    ..w.clone()
                })
                .collect();
            let _ = store.put_reading(&Reading {
                identity: identity.clone(),
                instance_id: inst.into(),
                live: true,
                observed_at: at,
                windows: ws,
                extras: extras.clone(),
                note: None,
            });
        }
        let _ = store.put_reading(&Reading {
            identity: identity.clone(),
            instance_id: inst.into(),
            live: true,
            observed_at: now - Duration::minutes(age_mins),
            note: windows
                .is_empty()
                .then(|| "Quota unavailable locally. Open the provider usage screen.".into()),
            windows,
            extras,
        });
    }
    let _ = store.put_reading(&Reading {
        identity: Identity {
            rank: 1,
            ..id("demo:claude:1", Provider::Claude, "Claude org", "")
        },
        instance_id: "demo-claude-desktop".into(),
        live: false,
        observed_at: now - Duration::hours(3),
        windows: vec![five(30.0, 0)],
        extras: vec![],
        note: None,
    });

    let models = [
        ("claude", "claude-sonnet-4-5", "Claude CLI"),
        ("claude", "claude-opus-4-6", "Claude CLI · work"),
        ("codex", "gpt-6.1-sol", "Codex CLI"),
        ("antigravity", "gemini-3.6-flash", "Antigravity"),
    ];
    let mut recs = Vec::new();
    for day in 0..30i64 {
        for (n, (p, m, _)) in models.iter().enumerate() {
            let scale = 1 + ((day * 7 + n as i64 * 3) % 5);
            recs.push((
                models[n].2,
                UsageRecord {
                    key: format!("demo:{day}:{n}"),
                    provider: (*p).into(),
                    model: (*m).into(),
                    ts_ms: (now - Duration::days(day) - Duration::hours(n as i64))
                        .timestamp_millis(),
                    uncached: 40_000 * scale,
                    cached: 900_000 * scale,
                    creation: 30_000 * scale,
                    output: 25_000 * scale,
                    reasoning: 5_000 * scale,
                },
            ));
        }
    }
    for (agent, r) in recs {
        let _ = store.commit_scan(
            "demo",
            agent,
            &ScanFile::default(),
            std::slice::from_ref(&r),
            false,
        );
    }
}
