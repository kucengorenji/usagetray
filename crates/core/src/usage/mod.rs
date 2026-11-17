//! Token history from local transcripts, scanned incrementally into the store.

pub mod agy;
pub mod jsonl;
pub mod sync;

use std::path::{Path, PathBuf};

use rayon::prelude::*;

use crate::discovery::Inventory;
use crate::store::Store;

fn walk(dir: &Path, ext: &str, out: &mut Vec<PathBuf>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    for e in rd.flatten() {
        let Ok(ft) = e.file_type() else {
            continue;
        };
        let p = e.path();
        if ft.is_dir() {
            walk(&p, ext, out);
        } else if ft.is_file() && p.extension().is_some_and(|x| x == ext) {
            out.push(p);
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ScanStats {
    pub files: usize,
    pub records: usize,
    pub errors: usize,
}

enum Job {
    Claude(PathBuf, String),
    Codex(PathBuf, String),
    Agy(PathBuf, String),
    Grok(PathBuf, String),
}

/// Scan every transcript source in the inventory. Files are parsed in parallel.
pub fn scan_all(store: &Store, inv: &Inventory) -> ScanStats {
    let mut jobs = Vec::new();
    for (dir, agent) in &inv.claude_dirs {
        let mut files = Vec::new();
        walk(&dir.join("projects"), "jsonl", &mut files);
        jobs.extend(files.into_iter().map(|f| Job::Claude(f, agent.clone())));
    }
    for (home, agent) in &inv.codex_homes {
        let mut files = Vec::new();
        walk(&home.join("sessions"), "jsonl", &mut files);
        jobs.extend(files.into_iter().map(|f| Job::Codex(f, agent.clone())));
    }
    for (conv, agent) in &inv.agy_conversations {
        if let Ok(rd) = std::fs::read_dir(conv) {
            jobs.extend(
                rd.flatten()
                    .map(|e| e.path())
                    .filter(|p| p.extension().is_some_and(|x| x == "db"))
                    .map(|p| Job::Agy(p, agent.clone())),
            );
        }
    }
    for (home, agent) in &inv.grok_homes {
        let mut files = Vec::new();
        walk(&home.join("sessions"), "jsonl", &mut files);
        files.retain(|f| f.file_name().is_some_and(|n| n == "updates.jsonl"));
        jobs.extend(files.into_iter().map(|f| Job::Grok(f, agent.clone())));
    }
    let results: Vec<anyhow::Result<usize>> = jobs
        .par_iter()
        .map(|j| match j {
            Job::Claude(p, a) => jsonl::scan_file::<jsonl::ClaudeParser>(store, p, a),
            Job::Codex(p, a) => jsonl::scan_file::<jsonl::CodexParser>(store, p, a),
            Job::Agy(p, a) => agy::scan_db(store, p, a),
            Job::Grok(p, a) => jsonl::scan_file::<jsonl::GrokParser>(store, p, a),
        })
        .collect();
    let mut s = ScanStats {
        files: results.len(),
        ..Default::default()
    };
    for r in results {
        match r {
            Ok(n) => s.records += n,
            Err(_) => s.errors += 1,
        }
    }
    #[cfg(not(test))]
    sync::sync_all(store);
    s
}
