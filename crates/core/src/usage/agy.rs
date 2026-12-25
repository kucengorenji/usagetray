//! Antigravity conversation DBs. A minimal protobuf walker pulls out token counts, model
//! names and timestamps only. Conversation text is never decoded into a string.

use std::collections::HashMap;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::time::Duration;

use rusqlite::{Connection, OpenFlags};

use crate::model::UsageRecord;
use crate::store::{ScanFile, Store};

#[derive(Clone, Copy)]
enum Field<'a> {
    Varint(u64),
    Bytes(&'a [u8]),
}

fn varint(b: &[u8], i: &mut usize) -> Option<u64> {
    let mut v = 0u64;
    let mut shift = 0;
    loop {
        let x = *b.get(*i)?;
        *i += 1;
        v |= u64::from(x & 0x7f) << shift;
        if x < 0x80 {
            return Some(v);
        }
        shift += 7;
        if shift > 63 {
            return None;
        }
    }
}

/// Top-level fields of a message; `None` if the bytes are not a well-formed message.
fn fields(b: &[u8]) -> Option<Vec<(u32, Field<'_>)>> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < b.len() {
        let key = varint(b, &mut i)?;
        let (num, wire) = ((key >> 3) as u32, key & 7);
        match wire {
            0 => out.push((num, Field::Varint(varint(b, &mut i)?))),
            2 => {
                let n = varint(b, &mut i)? as usize;
                let end = i.checked_add(n).filter(|e| *e <= b.len())?;
                out.push((num, Field::Bytes(&b[i..end])));
                i = end;
            }
            1 => i += 8,
            5 => i += 4,
            _ => return None,
        }
    }
    (i == b.len()).then_some(out)
}

struct Msg<'a>(Vec<(u32, Field<'a>)>);

impl<'a> Msg<'a> {
    fn parse(b: &'a [u8]) -> Option<Self> {
        fields(b).map(Msg)
    }
    fn u(&self, n: u32) -> Option<u64> {
        self.0.iter().find_map(|(f, v)| match v {
            Field::Varint(x) if *f == n => Some(*x),
            _ => None,
        })
    }
    fn i(&self, n: u32) -> i64 {
        self.u(n).unwrap_or(0) as i64
    }
    fn bytes(&self, n: u32) -> Option<&'a [u8]> {
        self.0.iter().find_map(|(f, v)| match v {
            Field::Bytes(x) if *f == n => Some(*x),
            _ => None,
        })
    }
    fn all_bytes(&self, n: u32) -> impl Iterator<Item = &'a [u8]> + '_ {
        self.0.iter().filter_map(move |(f, v)| match v {
            Field::Bytes(x) if *f == n => Some(*x),
            _ => None,
        })
    }
    fn msg(&self, n: u32) -> Option<Msg<'a>> {
        self.bytes(n).and_then(Msg::parse)
    }
    /// Short ASCII identifiers only (model names, response ids).
    fn ident(&self, n: u32) -> Option<String> {
        let b = self.bytes(n)?;
        let ok = !b.is_empty()
            && b.len() <= 80
            && b.iter()
                .all(|c| c.is_ascii_alphanumeric() || b" ._-()/:".contains(c));
        ok.then(|| String::from_utf8_lossy(b).into_owned())
    }
}

/// Normalize `Claude Sonnet 4.5 (Thinking)` → `claude-sonnet-4-5`, `Gemini 3.6 Flash (High)` → `gemini-3.6-flash`.
pub fn normalize_model(name: &str) -> String {
    let base = name.split('(').next().unwrap_or(name).trim().to_lowercase();
    let mut s = base.split_whitespace().collect::<Vec<_>>().join("-");
    for suf in ["-thinking", "-low", "-medium", "-high"] {
        if let Some(x) = s.strip_suffix(suf) {
            s = x.to_string();
        }
    }
    if s.starts_with("claude") {
        s = s.replace('.', "-");
    }
    s
}

#[derive(Default, Clone)]
struct Usage {
    model_id: u64,
    uncached: i64,
    creation: i64,
    cached: i64,
    output: i64,
    reasoning: i64,
    response_id: Option<String>,
}

fn usage(m: &Msg) -> Option<Usage> {
    let output = m.i(3).max(m.i(9) + m.i(10));
    let u = Usage {
        model_id: m.u(1).unwrap_or(0),
        uncached: m.i(2),
        creation: m.i(4),
        cached: m.i(5),
        output,
        reasoning: m.i(9).min(output),
        response_id: m.ident(11).or_else(|| m.ident(12)).or_else(|| m.ident(7)),
    };
    (u.uncached + u.creation + u.cached + u.output > 0).then_some(u)
}

fn timestamp(m: &Msg) -> Option<i64> {
    let secs = m.u(1)? as i64;
    let nanos = m.u(2).unwrap_or(0) as i64;
    Some(secs * 1000 + nanos / 1_000_000)
}

struct Found {
    usage: Usage,
    model: Option<String>,
    ts: Option<i64>,
}

fn from_generation(blob: &[u8]) -> Vec<Found> {
    let Some(data) = Msg::parse(blob).and_then(|r| r.msg(1)) else {
        return Vec::new();
    };
    let model = data.ident(21).or_else(|| data.ident(19));
    let ts = data
        .msg(9)
        .and_then(|t| t.msg(4))
        .and_then(|t| timestamp(&t));
    let mut out = Vec::new();
    if let Some(u) = data.msg(4).as_ref().and_then(usage) {
        out.push(Found {
            usage: u,
            model: model.clone(),
            ts,
        });
    }
    for retry in data.all_bytes(17).filter_map(Msg::parse) {
        if let Some(u) = retry.msg(2).as_ref().and_then(usage) {
            out.push(Found {
                usage: u,
                model: model.clone(),
                ts,
            });
        }
    }
    out
}

fn from_step(blob: &[u8]) -> Vec<Found> {
    let Some(root) = Msg::parse(blob) else {
        return Vec::new();
    };
    let model = root
        .msg(24)
        .and_then(|m| m.ident(12).or_else(|| m.ident(8)));
    let ts = root
        .msg(8)
        .and_then(|t| timestamp(&t))
        .or_else(|| root.msg(1).and_then(|t| timestamp(&t)));
    let mut out = Vec::new();
    if let Some(u) = root.msg(9).as_ref().and_then(usage) {
        out.push(Found {
            usage: u,
            model: model.clone(),
            ts,
        });
    }
    for retry in root.all_bytes(28).filter_map(Msg::parse) {
        if let Some(u) = retry.msg(2).as_ref().and_then(usage) {
            out.push(Found {
                usage: u,
                model: model.clone(),
                ts,
            });
        }
    }
    out
}

fn wal_path(path: &Path) -> PathBuf {
    let mut os: OsString = path.as_os_str().to_os_string();
    os.push("-wal");
    PathBuf::from(os)
}

fn open_ro(path: &Path) -> anyhow::Result<Connection> {
    let has_wal = std::fs::metadata(wal_path(path)).is_ok_and(|m| m.len() > 0);
    if has_wal {
        let uri = crate::util::sqlite_uri(path, "mode=ro");
        if let Ok(conn) = Connection::open_with_flags(
            uri,
            OpenFlags::SQLITE_OPEN_READ_ONLY
                | OpenFlags::SQLITE_OPEN_URI
                | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        ) {
            let _ = conn.busy_timeout(Duration::from_secs(2));
            return Ok(conn);
        }
    }
    let uri = crate::util::sqlite_uri(path, "mode=ro&immutable=1");
    Ok(Connection::open_with_flags(
        uri,
        OpenFlags::SQLITE_OPEN_READ_ONLY
            | OpenFlags::SQLITE_OPEN_URI
            | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?)
}

/// Records from one conversation DB. Generation and step rows describing the same response
/// are merged with `max`.
pub fn read_db(path: &Path, fallback_ts: i64) -> anyhow::Result<Vec<UsageRecord>> {
    let conn = open_ro(path)?;
    let conv = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let mut found = Vec::new();
    let mut names: HashMap<u64, String> = HashMap::new();
    for (sql, gen) in [
        ("SELECT idx, data FROM gen_metadata", true),
        (
            "SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL",
            false,
        ),
    ] {
        let Ok(mut st) = conn.prepare(sql) else {
            continue;
        };
        let rows = st.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, Vec<u8>>(1)?)))?;
        for row in rows.flatten() {
            let (idx, blob) = row;
            for f in if gen {
                from_generation(&blob)
            } else {
                from_step(&blob)
            } {
                if let Some(m) = &f.model {
                    names.entry(f.usage.model_id).or_insert_with(|| m.clone());
                }
                found.push((idx, gen, f));
            }
        }
    }
    let mut by_key: HashMap<String, UsageRecord> = HashMap::new();
    for (idx, gen, f) in found {
        let key = match &f.usage.response_id {
            Some(r) => format!("agy:{conv}:{r}"),
            None => format!("agy:{conv}:{}:{idx}", if gen { "g" } else { "s" }),
        };
        let model = f
            .model
            .or_else(|| names.get(&f.usage.model_id).cloned())
            .map(|m| normalize_model(&m))
            .unwrap_or_else(|| format!("agy-model-{}", f.usage.model_id));
        let rec = UsageRecord {
            key: key.clone(),
            provider: "antigravity".into(),
            model,
            ts_ms: f.ts.unwrap_or(fallback_ts),
            uncached: f.usage.uncached,
            cached: f.usage.cached,
            creation: f.usage.creation,
            output: f.usage.output,
            reasoning: f.usage.reasoning,
        };
        by_key
            .entry(key)
            .and_modify(|e| {
                e.uncached = e.uncached.max(rec.uncached);
                e.cached = e.cached.max(rec.cached);
                e.creation = e.creation.max(rec.creation);
                e.output = e.output.max(rec.output);
                e.reasoning = e.reasoning.max(rec.reasoning);
                if e.model.starts_with("agy-model-") {
                    e.model = rec.model.clone();
                }
            })
            .or_insert(rec);
    }
    Ok(by_key.into_values().collect())
}

/// Re-read a DB when its size or mtime (including an active `-wal`) changed.
pub fn scan_db(store: &Store, path: &Path, agent: &str) -> anyhow::Result<usize> {
    let key = path.display().to_string();
    let meta = std::fs::metadata(path)?;
    let mut mt = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let mut size = meta.len() as i64;
    if let Ok(wal) = std::fs::metadata(wal_path(path)) {
        size += wal.len() as i64;
        if let Ok(wmt) = wal
            .modified()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).map_err(std::io::Error::other))
        {
            mt = mt.max(wmt.as_millis() as i64);
        }
    }
    if let Some(p) = store.scan_file(&key) {
        if p.size == size && p.mtime == mt {
            return Ok(0);
        }
    }
    let recs = read_db(path, mt)?;
    let sf = ScanFile {
        size,
        mtime: mt,
        offset: size,
        state: String::new(),
    };
    store.commit_scan(&key, agent, &sf, &recs, true)?;
    Ok(recs.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vint(mut v: u64, out: &mut Vec<u8>) {
        loop {
            let b = (v & 0x7f) as u8;
            v >>= 7;
            if v == 0 {
                out.push(b);
                return;
            }
            out.push(b | 0x80);
        }
    }
    fn fv(n: u32, v: u64) -> Vec<u8> {
        let mut o = Vec::new();
        vint(u64::from(n) << 3, &mut o);
        vint(v, &mut o);
        o
    }
    fn fb(n: u32, b: &[u8]) -> Vec<u8> {
        let mut o = Vec::new();
        vint((u64::from(n) << 3) | 2, &mut o);
        vint(b.len() as u64, &mut o);
        o.extend_from_slice(b);
        o
    }

    const MARKER: &str = "SECRET-CONVERSATION-MARKER";

    fn usage_msg(resp: &str) -> Vec<u8> {
        [
            fv(1, 1026),
            fv(2, 100),
            fv(3, 50),
            fv(4, 7),
            fv(5, 900),
            fv(9, 30),
            fv(10, 25),
            fb(11, resp.as_bytes()),
        ]
        .concat()
    }

    fn gen_blob() -> Vec<u8> {
        let ts = fb(4, &[fv(1, 1_785_226_607), fv(2, 284_514_000)].concat());
        let data = [
            fv(3, 1026),
            fb(4, &usage_msg("resp-1")),
            fb(9, &ts),
            fb(21, b"Claude Opus 4.6 (Thinking)"),
            fb(30, format!("user said {MARKER} here").as_bytes()),
        ]
        .concat();
        fb(1, &data)
    }

    fn step_blob() -> Vec<u8> {
        let ts = [fv(1, 1_785_226_607)].concat();
        [
            fb(8, &ts),
            fb(9, &usage_msg("resp-1")),
            fb(5, format!("{MARKER} in a step").as_bytes()),
        ]
        .concat()
    }

    #[test]
    fn decodes_and_merges() {
        let g = from_generation(&gen_blob());
        assert_eq!(g.len(), 1);
        assert_eq!(g[0].usage.output, 55);
        assert_eq!(g[0].usage.reasoning, 30);
        assert_eq!(g[0].ts, Some(1_785_226_607_284));
        let s = from_step(&step_blob());
        assert_eq!(s.len(), 1);
        assert!(fields(b"\xff\xff\xff").is_none());
        assert_eq!(
            normalize_model("Claude Sonnet 4.5 (Thinking)"),
            "claude-sonnet-4-5"
        );
        assert_eq!(
            normalize_model("Gemini 3.6 Flash (High)"),
            "gemini-3.6-flash"
        );
        assert_eq!(normalize_model("gemini-3-flash-high"), "gemini-3-flash");
    }

    /// Conversation text placed next to usage must never reach the DB.
    #[test]
    fn conversation_text_never_stored() {
        let dir = std::env::temp_dir().join(format!("ut-agy-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("conv-1.db");
        {
            let c = Connection::open(&db).unwrap();
            c.execute_batch(
                "CREATE TABLE gen_metadata (idx INTEGER, data BLOB);
                 CREATE TABLE steps (idx INTEGER, metadata BLOB);
                 CREATE TABLE trajectory_metadata_blob (data BLOB);",
            )
            .unwrap();
            c.execute("INSERT INTO gen_metadata VALUES (1, ?1)", [gen_blob()])
                .unwrap();
            c.execute("INSERT INTO steps VALUES (1, ?1)", [step_blob()])
                .unwrap();
        }
        let store_path = dir.join("store.db");
        let store = Store::open(&store_path).unwrap();
        assert_eq!(scan_db(&store, &db, "Antigravity").unwrap(), 1);
        let agg = store.usage(chrono::DateTime::UNIX_EPOCH, "model").unwrap();
        assert_eq!(agg[0].model, "claude-opus-4-6");
        assert_eq!(agg[0].output, 55);
        drop(store);
        for f in std::fs::read_dir(&dir).unwrap().flatten() {
            if f.file_name().to_string_lossy().starts_with("store.db") {
                let bytes = std::fs::read(f.path()).unwrap();
                assert!(memchr::memmem::find(&bytes, MARKER.as_bytes()).is_none());
            }
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn reads_uncheckpointed_wal_records() {
        let dir = std::env::temp_dir().join(format!("ut-agy-wal-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("conv-wal.db");
        let writer = Connection::open(&db).unwrap();
        writer.pragma_update(None, "journal_mode", "WAL").unwrap();
        writer.pragma_update(None, "wal_autocheckpoint", 0).unwrap();
        writer
            .execute_batch(
                "CREATE TABLE gen_metadata (idx INTEGER, data BLOB);
                 CREATE TABLE steps (idx INTEGER, metadata BLOB);",
            )
            .unwrap();
        writer
            .execute("INSERT INTO gen_metadata VALUES (1, ?1)", [gen_blob()])
            .unwrap();
        // Keep `writer` open so the new row stays in `-wal` without checkpointing.
        assert!(std::fs::metadata(wal_path(&db)).unwrap().len() > 0);
        let store = Store::open(&dir.join("store.db")).unwrap();
        assert_eq!(scan_db(&store, &db, "Antigravity · T3").unwrap(), 1);
        let agg = store.usage(chrono::DateTime::UNIX_EPOCH, "agent").unwrap();
        assert_eq!(agg.len(), 1);
        assert_eq!(agg[0].group, "Antigravity · T3");
        assert_eq!(agg[0].output, 55);
        drop(writer);
        drop(store);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
