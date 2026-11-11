//! `usagetray`: terminal UI and non-interactive output for UsageTray.

mod app;
use usagetray_core::fmt as format;
mod ui;

use std::process::ExitCode;

use usagetray_core::pricing::{format_cost, CostMode};
use usagetray_core::{Core, CoreOptions, StateDto};

const HELP: &str =
    "usagetray: AI plan limits and token usage for Claude, Codex, Antigravity and Grok

USAGE:
  usagetray                 interactive terminal UI
  usagetray --once          print a text summary and exit
  usagetray --json          print the full state as JSON
  usagetray --usage [--range 24h|7d|30d|90d] [--group provider|model|agent|device]
                    [--mode usd|credits|idr|tokens] [--json]
                            print token usage and estimated cost
  usagetray --import-dashboard PATH --device mac|windows|linux [--mac-before YYYY-MM-DD]
                            import daily history from dashboard HTML or JSON
  usagetray --demo          use labelled demo data (no machine access)
  usagetray --version

Exit code is non-zero when no account could be read.";

struct Args {
    once: bool,
    json: bool,
    usage: bool,
    demo: bool,
    range: String,
    group: String,
    mode: Option<CostMode>,
    import: Option<String>,
    device: Option<String>,
    mac_before: Option<String>,
}

fn parse_args() -> Result<Option<Args>, String> {
    let mut a = Args {
        once: false,
        json: false,
        usage: false,
        demo: false,
        range: "7d".into(),
        group: "model".into(),
        mode: None,
        import: None,
        device: None,
        mac_before: None,
    };
    let mut it = std::env::args().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--once" => a.once = true,
            "--json" => a.json = true,
            "--usage" => a.usage = true,
            "--import-dashboard" => {
                a.import = Some(it.next().ok_or("--import-dashboard needs a path")?)
            }
            "--device" => a.device = Some(it.next().ok_or("--device needs a value")?),
            "--mac-before" => a.mac_before = Some(it.next().ok_or("--mac-before needs a date")?),
            "--demo" => a.demo = true,
            "--range" => a.range = it.next().ok_or("--range needs a value")?,
            "--group" => a.group = it.next().ok_or("--group needs a value")?,
            "--mode" => {
                let v = it.next().ok_or("--mode needs a value")?;
                a.mode = Some(CostMode::parse(&v).ok_or(format!("unknown mode {v}"))?);
            }
            "-V" | "--version" => {
                println!("usagetray {}", env!("CARGO_PKG_VERSION"));
                return Ok(None);
            }
            "-h" | "--help" => {
                println!("{HELP}");
                return Ok(None);
            }
            other => return Err(format!("unknown argument {other}\n\n{HELP}")),
        }
    }
    if !["24h", "7d", "30d", "90d", "all"].contains(&a.range.as_str()) {
        return Err(format!("unknown range {}", a.range));
    }
    if !["provider", "model", "agent", "device"].contains(&a.group.as_str()) {
        return Err(format!("unknown group {}", a.group));
    }
    if a.import.is_some() && (a.device.is_none() || a.demo) {
        return Err("Import requires --device and cannot use --demo".into());
    }
    if a.import.is_none() && (a.device.is_some() || a.mac_before.is_some()) {
        return Err("--device and --mac-before require --import-dashboard".into());
    }
    Ok(Some(a))
}

fn readable(s: &StateDto) -> bool {
    s.accounts.iter().any(|a| !a.windows.is_empty())
}

fn print_once(s: &StateDto) {
    let now = chrono::Utc::now();
    let head = match &s.lowest {
        Some(l) => format!(
            "{:.0}% left · {} {} · {}",
            l.percent_left,
            l.provider.name(),
            l.account,
            l.window
        ),
        None => "no limits read".into(),
    };
    println!(
        "UsageTray {} — {head}{}",
        s.version,
        if s.demo { " (demo data)" } else { "" }
    );
    for p in &s.providers {
        let best = match (&p.best_account, p.best_left) {
            (Some(a), Some(l)) => format!("most room: {a} ({l:.0}% left)"),
            _ => "no data".into(),
        };
        println!(
            "\n{} · {} account(s) · {best}",
            p.provider.name(),
            p.accounts
        );
        for a in s.accounts.iter().filter(|a| a.provider == p.provider) {
            let sub = a
                .subtitle
                .as_deref()
                .map(|x| format!(" ({x})"))
                .unwrap_or_default();
            println!(
                "  {}{sub} · {:?} · {}",
                a.title,
                a.freshness,
                format::ago(a.observed_at, now)
            );
            println!("    {}", format::instance_chips(a));
            for w in &a.windows {
                let pace = w
                    .pace
                    .as_ref()
                    .map(|p| format!(" · {}", format::pace_text(p)))
                    .unwrap_or_default();
                println!(
                    "    {:<32} {:>5.1}% used · {}{pace}",
                    w.label,
                    w.used_percent,
                    format::reset_text(w, now)
                );
            }
            for badge in format::reset_badges(a, now) {
                println!("    ↻ {}", badge.text);
                for line in badge.tooltip.lines() { println!("      {line}"); }
            }
            for e in a.extras.iter().filter(|e| e.reset.is_none() && e.label != "Banked resets") {
                println!("    {:<32} {}", e.label, e.detail);
            }
            if let Some(n) = &a.note {
                println!("    note: {n}");
            }
            if let Some(h) = &a.hint {
                println!("    {h}");
            }
        }
    }
    if s.accounts.is_empty() {
        println!("\nNo signed-in Claude, Codex or Antigravity instance was found.");
    }
}

fn print_usage(r: &usagetray_core::UsageReport) {
    println!(
        "Token usage · last {} · by {} · {} ({})",
        r.range,
        r.group,
        r.mode.label(),
        r.label
    );
    println!(
        "{:<32} {:>9} {:>10} {:>11} {:>9} {:>9} {:>12}",
        "", "Input", "Cache read", "Cache write", "Output", "Total", "Cost"
    );
    for row in r.rows.iter().chain(std::iter::once(&r.total)) {
        let cost = match (r.mode, row.cost) {
            (CostMode::Tokens, _) => String::new(),
            (m, Some(c)) => format_cost(c, m) + if row.partial_price { "*" } else { "" },
            (_, None) => "no price".into(),
        };
        let name: String = row.group.chars().take(28).collect();
        println!(
            "{:<32} {:>9} {:>10} {:>11} {:>9} {:>9} {:>12}",
            name,
            format::tokens(row.input),
            format::tokens(row.cache_read),
            format::tokens(row.cache_write),
            format::tokens(row.output),
            format::tokens(row.total),
            cost
        );
    }
    if !r.no_price.is_empty() {
        println!("* no price for: {}", r.no_price.join(", "));
    }
}

#[tokio::main]
async fn main() -> ExitCode {
    let args = match parse_args() {
        Ok(Some(a)) => a,
        Ok(None) => return ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            return ExitCode::from(2);
        }
    };
    let core = match Core::new(CoreOptions {
        demo: args.demo,
        ..Default::default()
    }) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("usagetray: cannot open data dir: {e}");
            return ExitCode::FAILURE;
        }
    };

    if let Some(path) = &args.import {
        match core.import_dashboard(
            std::path::Path::new(path),
            args.device.as_deref().unwrap(),
            args.mac_before.as_deref(),
        ) {
            Ok(count) => println!("Imported {count} daily model/device rows"),
            Err(e) => {
                eprintln!("Import failed: {e}");
                return ExitCode::FAILURE;
            }
        }
        return ExitCode::SUCCESS;
    }
    if args.usage {
        core.scan_usage().await;
        let mode = args.mode.unwrap_or(core.settings().cost_mode);
        let report = core.usage_report(&args.range, &args.group, mode);
        if args.json {
            println!(
                "{}",
                serde_json::to_string_pretty(&report).unwrap_or_default()
            );
        } else {
            print_usage(&report);
        }
        return if report.rows.is_empty() {
            ExitCode::FAILURE
        } else {
            ExitCode::SUCCESS
        };
    }
    if args.once || args.json {
        core.refresh().await;
        let s = core.state();
        if args.json {
            println!("{}", serde_json::to_string_pretty(&s).unwrap_or_default());
        } else {
            print_once(&s);
        }
        return if readable(&s) {
            ExitCode::SUCCESS
        } else {
            ExitCode::FAILURE
        };
    }
    match app::run(core).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("usagetray: {e}");
            ExitCode::FAILURE
        }
    }
}
