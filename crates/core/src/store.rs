//! Local SQLite store shared by the GUI and the TUI (WAL mode, safe for two processes).
//! Holds identities, limit readings, snapshots, alert marks and token records only:
//! never auth tokens or conversation text.

use std::path::Path;
use std::sync::Mutex;

use chrono::{DateTime, TimeZone, Utc};
use rusqlite::{params, Connection, OptionalExtension};

use crate::model::{Extra, Identity, LimitWindow, Provider, Reading, UsageRecord};

pub const SNAPSHOT_EVERY_MS: i64 = 15 * 60 * 1000;
const SNAPSHOT_KEEP_MS: i64 = 60 * 24 * 3600 * 1000;

pub struct Store {
    conn: Mutex<Connection>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ScanFile {
    pub size: i64,
    pub mtime: i64,
    pub offset: i64,
    pub state: String,
}

#[derive(serde::Serialize, serde::Deserialize)]
struct Payload {
    windows: Vec<LimitWindow>,
    extras: Vec<Extra>,
    note: Option<String>,
}

fn ms(t: DateTime<Utc>) -> i64 {
    t.timestamp_millis()
}

fn from_ms(v: i64) -> DateTime<Utc> {
    Utc.timestamp_millis_opt(v).single().unwrap_or_default()
}

/// One aggregated usage row.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize)]
pub struct UsageAgg {
    pub group: String,
    pub provider: String,
    pub model: String,
    pub uncached: i64,
    pub cached: i64,
    pub creation: i64,
    pub output: i64,
    pub reasoning: i64,
}

impl Store {
    pub fn open(path: &Path) -> anyhow::Result<Self> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let conn = Connection::open(path)?;
        Self::init(conn)
    }

    pub fn memory() -> anyhow::Result<Self> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(conn: Connection) -> anyhow::Result<Self> {
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS identity (
                 account_key TEXT PRIMARY KEY, provider TEXT NOT NULL, title TEXT NOT NULL,
                 subtitle TEXT, rank INTEGER NOT NULL, updated_at INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS latest (
                 account_key TEXT NOT NULL, instance_id TEXT NOT NULL, live INTEGER NOT NULL,
                 observed_at INTEGER NOT NULL, payload TEXT NOT NULL,
                 PRIMARY KEY (account_key, instance_id));
             CREATE TABLE IF NOT EXISTS snapshot (
                 id INTEGER PRIMARY KEY, account_key TEXT NOT NULL, observed_at INTEGER NOT NULL,
                 payload TEXT NOT NULL);
             CREATE INDEX IF NOT EXISTS snapshot_account ON snapshot (account_key, observed_at);
             CREATE TABLE IF NOT EXISTS notified (
                 account_key TEXT NOT NULL, window TEXT NOT NULL, cycle TEXT NOT NULL,
                 level INTEGER NOT NULL, at INTEGER NOT NULL,
                 PRIMARY KEY (account_key, window, cycle, level));
             CREATE TABLE IF NOT EXISTS scan_file (
                 path TEXT PRIMARY KEY, size INTEGER NOT NULL, mtime INTEGER NOT NULL,
                 offset INTEGER NOT NULL, state TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS usage_record (
                 key TEXT PRIMARY KEY, provider TEXT NOT NULL, model TEXT NOT NULL,
                 agent TEXT NOT NULL, ts INTEGER NOT NULL, uncached INTEGER NOT NULL,
                 cached INTEGER NOT NULL, creation INTEGER NOT NULL, output INTEGER NOT NULL,
                 reasoning INTEGER NOT NULL, file TEXT NOT NULL,
                 device TEXT NOT NULL DEFAULT 'Unknown');
             CREATE INDEX IF NOT EXISTS usage_ts ON usage_record (ts);
             CREATE INDEX IF NOT EXISTS usage_file ON usage_record (file);",
        )?;
        let has_device = conn
            .prepare("PRAGMA table_info(usage_record)")?
            .query_map([], |r| r.get::<_, String>(1))?
            .collect::<Result<Vec<_>, _>>()?
            .iter()
            .any(|c| c == "device");
        if !has_device {
            conn.execute_batch(
                "ALTER TABLE usage_record ADD COLUMN device TEXT NOT NULL DEFAULT 'Unknown';",
            )?;
        }
        conn.execute(
            "UPDATE usage_record SET device = CASE
                WHEN file LIKE '/Users/%' THEN 'Mac'
                WHEN file LIKE '/mnt/%' OR file LIKE '%wsl%' OR substr(file, 2, 1) = ':' THEN 'Windows'
                ELSE ?1
             END
             WHERE device = 'Unknown'",
            [crate::usage::sync::local_device()],
        )?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS shared_usage_hourly (
                 device TEXT NOT NULL,
                 hour_ms INTEGER NOT NULL,
                 provider TEXT NOT NULL,
                 model TEXT NOT NULL,
                 agent TEXT NOT NULL,
                 uncached INTEGER NOT NULL,
                 cached INTEGER NOT NULL,
                 creation INTEGER NOT NULL,
                 output INTEGER NOT NULL,
                 reasoning INTEGER NOT NULL,
                 PRIMARY KEY (device, hour_ms, provider, model)
             );
             CREATE INDEX IF NOT EXISTS shared_usage_hourly_ts ON shared_usage_hourly (hour_ms);
             DROP VIEW IF EXISTS effective_usage;
             CREATE VIEW effective_usage AS
             WITH local_hourly AS (
                 SELECT device, (ts / 3600000) * 3600000 AS hour_ms, provider, model,
                        SUM(uncached + cached + creation + output) AS total_tokens
                 FROM usage_record
                 GROUP BY device, (ts / 3600000) * 3600000, provider, model
             )
             SELECT device, provider, model, agent, ts, uncached, cached, creation, output, reasoning
             FROM usage_record r
             WHERE NOT EXISTS (
                 SELECT 1 FROM shared_usage_hourly s
                 JOIN local_hourly l
                   ON l.device = s.device AND l.hour_ms = s.hour_ms AND l.provider = s.provider AND l.model = s.model
                 WHERE s.device = r.device
                   AND s.hour_ms = (r.ts / 3600000) * 3600000
                   AND s.provider = r.provider
                   AND s.model = r.model
                   AND (s.uncached + s.cached + s.creation + s.output) > l.total_tokens
             )
             UNION ALL
             SELECT s.device, s.provider, s.model, s.agent, s.hour_ms AS ts,
                    s.uncached, s.cached, s.creation, s.output, s.reasoning
             FROM shared_usage_hourly s
             LEFT JOIN local_hourly l
               ON l.device = s.device AND l.hour_ms = s.hour_ms AND l.provider = s.provider AND l.model = s.model
             WHERE l.total_tokens IS NULL
                OR (s.uncached + s.cached + s.creation + s.output) > l.total_tokens;",
        )?;
        Ok(Store {
            conn: Mutex::new(conn),
        })
    }

    fn c(&self) -> std::sync::MutexGuard<'_, Connection> {
        self.conn.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn kv_get(&self, k: &str) -> Option<String> {
        self.c()
            .query_row("SELECT v FROM kv WHERE k = ?1", [k], |r| r.get(0))
            .optional()
            .ok()
            .flatten()
    }

    pub fn kv_set(&self, k: &str, v: &str) -> anyhow::Result<()> {
        self.c().execute(
            "INSERT INTO kv (k, v) VALUES (?1, ?2) ON CONFLICT(k) DO UPDATE SET v = excluded.v",
            [k, v],
        )?;
        Ok(())
    }

    pub fn identity(&self, key: &str) -> Option<Identity> {
        self.c()
            .query_row(
                "SELECT account_key, provider, title, subtitle, rank FROM identity WHERE account_key = ?1",
                [key],
                |r| {
                    Ok(Identity {
                        key: r.get(0)?,
                        provider: Provider::from_id(&r.get::<_, String>(1)?).unwrap_or(Provider::Claude),
                        title: r.get(2)?,
                        subtitle: r.get(3)?,
                        rank: r.get(4)?,
                    })
                },
            )
            .optional()
            .ok()
            .flatten()
    }

    /// Account last seen live on this instance, used to title passive readings.
    pub fn account_for_instance(&self, instance_id: &str) -> Option<String> {
        self.c()
            .query_row(
                "SELECT account_key FROM latest WHERE instance_id = ?1 AND live = 1 ORDER BY observed_at DESC LIMIT 1",
                [instance_id],
                |r| r.get(0),
            )
            .optional()
            .ok()
            .flatten()
    }

    pub fn put_reading(&self, r: &Reading) -> anyhow::Result<()> {
        let mut c = self.c();
        let tx = c.transaction()?;
        let id = &r.identity;
        tx.execute(
            "INSERT INTO identity (account_key, provider, title, subtitle, rank, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(account_key) DO UPDATE SET provider = excluded.provider, title = excluded.title,
                 subtitle = excluded.subtitle, rank = excluded.rank, updated_at = excluded.updated_at
             WHERE excluded.rank >= identity.rank",
            params![id.key, id.provider.id(), id.title, id.subtitle, id.rank, ms(Utc::now())],
        )?;
        let payload = serde_json::to_string(&Payload {
            windows: r.windows.clone(),
            extras: r.extras.clone(),
            note: r.note.clone(),
        })?;
        let at = ms(r.observed_at);
        tx.execute(
            "INSERT INTO latest (account_key, instance_id, live, observed_at, payload) VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(account_key, instance_id) DO UPDATE SET live = excluded.live,
                 observed_at = excluded.observed_at, payload = excluded.payload
             WHERE excluded.observed_at >= latest.observed_at",
            params![id.key, r.instance_id, r.live, at, payload],
        )?;
        if !r.windows.is_empty() {
            let last: Option<i64> = tx
                .query_row(
                    "SELECT MAX(observed_at) FROM snapshot WHERE account_key = ?1",
                    [&id.key],
                    |row| row.get(0),
                )
                .optional()?
                .flatten();
            if last.is_none_or(|l| at - l >= SNAPSHOT_EVERY_MS) {
                tx.execute(
                    "INSERT INTO snapshot (account_key, observed_at, payload) VALUES (?1, ?2, ?3)",
                    params![id.key, at, payload],
                )?;
            }
        }
        tx.execute(
            "DELETE FROM snapshot WHERE observed_at < ?1",
            [ms(Utc::now()) - SNAPSHOT_KEEP_MS],
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Drop a stale `latest` row, e.g. a passive placeholder once the real account is known.
    pub fn forget(&self, account_key: &str, instance_id: &str) -> anyhow::Result<()> {
        self.c().execute(
            "DELETE FROM latest WHERE account_key = ?1 AND instance_id = ?2",
            [account_key, instance_id],
        )?;
        Ok(())
    }

    /// Drop every instance's latest reading for an account, so it leaves the list. Its
    /// snapshots (history) stay.
    pub fn forget_account(&self, account_key: &str) -> anyhow::Result<()> {
        self.c()
            .execute("DELETE FROM latest WHERE account_key = ?1", [account_key])?;
        Ok(())
    }

    pub fn latest(&self) -> anyhow::Result<Vec<Reading>> {
        let c = self.c();
        let mut st = c.prepare(
            "SELECT l.account_key, l.instance_id, l.live, l.observed_at, l.payload,
                    i.provider, i.title, i.subtitle, i.rank
             FROM latest l JOIN identity i ON i.account_key = l.account_key",
        )?;
        let rows = st.query_map([], |r| {
            let payload: String = r.get(4)?;
            Ok((
                Identity {
                    key: r.get(0)?,
                    provider: Provider::from_id(&r.get::<_, String>(5)?)
                        .unwrap_or(Provider::Claude),
                    title: r.get(6)?,
                    subtitle: r.get(7)?,
                    rank: r.get(8)?,
                },
                r.get::<_, String>(1)?,
                r.get::<_, bool>(2)?,
                r.get::<_, i64>(3)?,
                payload,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (identity, instance_id, live, at, payload) = row?;
            let Ok(p) = serde_json::from_str::<Payload>(&payload) else {
                continue;
            };
            out.push(Reading {
                identity,
                instance_id,
                live,
                observed_at: from_ms(at),
                windows: p.windows,
                extras: p.extras,
                note: p.note,
            });
        }
        Ok(out)
    }

    pub fn snapshots(
        &self,
        account_key: &str,
        since: DateTime<Utc>,
    ) -> Vec<(DateTime<Utc>, Vec<LimitWindow>)> {
        let c = self.c();
        let Ok(mut st) = c.prepare(
            "SELECT observed_at, payload FROM snapshot WHERE account_key = ?1 AND observed_at >= ?2 ORDER BY observed_at",
        ) else {
            return Vec::new();
        };
        let Ok(rows) = st.query_map(params![account_key, ms(since)], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
        }) else {
            return Vec::new();
        };
        rows.flatten()
            .filter_map(|(t, p)| {
                let p: Payload = serde_json::from_str(&p).ok()?;
                Some((from_ms(t), p.windows))
            })
            .collect()
    }

    pub fn notified(&self, account: &str, window: &str, cycle: &str, level: i64) -> bool {
        self.c()
            .query_row(
                "SELECT 1 FROM notified WHERE account_key = ?1 AND window = ?2 AND cycle = ?3 AND level = ?4",
                params![account, window, cycle, level],
                |_| Ok(()),
            )
            .optional()
            .ok()
            .flatten()
            .is_some()
    }

    /// Mark a level; returns false when another process already marked it.
    pub fn mark_notified(&self, account: &str, window: &str, cycle: &str, level: i64) -> bool {
        self.c()
            .execute(
                "INSERT OR IGNORE INTO notified (account_key, window, cycle, level, at) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![account, window, cycle, level, ms(Utc::now())],
            )
            .map(|n| n > 0)
            .unwrap_or(false)
    }

    /// Exhausted cycles (level 100) not yet announced as reset.
    pub fn exhausted_cycles(&self) -> Vec<(String, String, String)> {
        let c = self.c();
        let Ok(mut st) = c.prepare(
            "SELECT a.account_key, a.window, a.cycle FROM notified a
             WHERE a.level = 100 AND NOT EXISTS (
               SELECT 1 FROM notified b WHERE b.account_key = a.account_key AND b.window = a.window
                 AND b.cycle = a.cycle AND b.level = -1)",
        ) else {
            return Vec::new();
        };
        st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .map(|rows| rows.flatten().collect())
            .unwrap_or_default()
    }

    pub fn scan_file(&self, path: &str) -> Option<ScanFile> {
        self.c()
            .query_row(
                "SELECT size, mtime, offset, state FROM scan_file WHERE path = ?1",
                [path],
                |r| {
                    Ok(ScanFile {
                        size: r.get(0)?,
                        mtime: r.get(1)?,
                        offset: r.get(2)?,
                        state: r.get(3)?,
                    })
                },
            )
            .optional()
            .ok()
            .flatten()
    }

    /// Store a file's records and its new scan position in one transaction.
    pub fn commit_scan(
        &self,
        path: &str,
        agent: &str,
        sf: &ScanFile,
        records: &[UsageRecord],
        replace: bool,
    ) -> anyhow::Result<()> {
        let mut c = self.c();
        let tx = c.transaction()?;
        if replace {
            tx.execute("DELETE FROM usage_record WHERE file = ?1", [path])?;
        }
        {
            let mut st = tx.prepare_cached(
                "INSERT INTO usage_record (key, provider, model, agent, ts, uncached, cached, creation, output, reasoning, file, device)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
                 ON CONFLICT(key) DO UPDATE SET
                   device = excluded.device,
                   uncached = MAX(uncached, excluded.uncached), cached = MAX(cached, excluded.cached),
                   creation = MAX(creation, excluded.creation), output = MAX(output, excluded.output),
                   reasoning = MAX(reasoning, excluded.reasoning)",
            )?;
            let device = crate::usage::sync::local_device();
            for r in records {
                st.execute(params![
                    r.key,
                    r.provider,
                    r.model,
                    agent,
                    r.ts_ms,
                    r.uncached,
                    r.cached,
                    r.creation,
                    r.output,
                    r.reasoning,
                    path,
                    device
                ])?;
            }
        }
        tx.execute(
            "INSERT INTO scan_file (path, size, mtime, offset, state) VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(path) DO UPDATE SET size = excluded.size, mtime = excluded.mtime,
               offset = excluded.offset, state = excluded.state",
            params![path, sf.size, sf.mtime, sf.offset, sf.state],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn merge_shared_hourly(
        &self,
        rows: &[crate::usage::sync::HourlyRow],
    ) -> anyhow::Result<usize> {
        if rows.is_empty() {
            return Ok(0);
        }
        let mut c = self.c();
        let tx = c.transaction()?;
        let mut changed = 0usize;
        {
            let mut st = tx.prepare_cached(
                "INSERT INTO shared_usage_hourly
                 (device, hour_ms, provider, model, agent, uncached, cached, creation, output, reasoning)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                 ON CONFLICT(device, hour_ms, provider, model) DO UPDATE SET
                   agent = excluded.agent,
                   uncached = excluded.uncached,
                   cached = excluded.cached,
                   creation = excluded.creation,
                   output = excluded.output,
                   reasoning = excluded.reasoning
                 WHERE (excluded.uncached + excluded.cached + excluded.creation + excluded.output)
                     > (shared_usage_hourly.uncached + shared_usage_hourly.cached + shared_usage_hourly.creation + shared_usage_hourly.output)",
            )?;
            for r in rows {
                changed += st.execute(params![
                    r.device,
                    r.hour_ms,
                    r.provider,
                    r.model,
                    r.agent,
                    r.uncached,
                    r.cached,
                    r.creation,
                    r.output,
                    r.reasoning,
                ])?;
            }
        }
        tx.commit()?;
        Ok(changed)
    }

    pub fn export_shared_hourly(&self) -> anyhow::Result<Vec<crate::usage::sync::HourlyRow>> {
        let mut c = self.c();
        let tx = c.transaction()?;
        tx.execute_batch(
            "INSERT INTO shared_usage_hourly
             (device, hour_ms, provider, model, agent, uncached, cached, creation, output, reasoning)
             SELECT device, (ts / 3600000) * 3600000 AS hour_ms, provider, model, MAX(agent),
                    SUM(uncached), SUM(cached), SUM(creation), SUM(output), SUM(reasoning)
             FROM usage_record
             GROUP BY device, (ts / 3600000) * 3600000, provider, model
             ON CONFLICT(device, hour_ms, provider, model) DO UPDATE SET
               agent = excluded.agent,
               uncached = excluded.uncached,
               cached = excluded.cached,
               creation = excluded.creation,
               output = excluded.output,
               reasoning = excluded.reasoning
             WHERE (excluded.uncached + excluded.cached + excluded.creation + excluded.output)
                 >= (shared_usage_hourly.uncached + shared_usage_hourly.cached + shared_usage_hourly.creation + shared_usage_hourly.output);",
        )?;
        let mut rows = Vec::new();
        {
            let mut st = tx.prepare(
                "SELECT device, hour_ms, provider, model, agent, uncached, cached, creation, output, reasoning
                 FROM shared_usage_hourly
                 ORDER BY device, hour_ms, provider, model",
            )?;
            let mapped = st.query_map([], |r| {
                Ok(crate::usage::sync::HourlyRow {
                    device: r.get(0)?,
                    hour_ms: r.get(1)?,
                    provider: r.get(2)?,
                    model: r.get(3)?,
                    agent: r.get(4)?,
                    uncached: r.get(5)?,
                    cached: r.get(6)?,
                    creation: r.get(7)?,
                    output: r.get(8)?,
                    reasoning: r.get(9)?,
                })
            })?;
            for r in mapped.flatten() {
                rows.push(r);
            }
        }
        tx.commit()?;
        Ok(rows)
    }

    /// Token totals since `since`, grouped by `group` (`provider`, `model`, `agent`, or `device`).
    pub fn usage(&self, since: DateTime<Utc>, group: &str) -> anyhow::Result<Vec<UsageAgg>> {
        let col = match group {
            "provider" => "provider",
            "agent" => "agent",
            "device" => "device",
            _ => "model",
        };
        let c = self.c();
        let mut st = c.prepare(&format!(
            "SELECT {col}, provider, model, SUM(uncached), SUM(cached), SUM(creation), SUM(output), SUM(reasoning)
             FROM effective_usage WHERE ts >= ?1 GROUP BY {col}, provider, model"
        ))?;
        let rows = st.query_map([ms(since)], |r| {
            Ok(UsageAgg {
                group: r.get(0)?,
                provider: r.get(1)?,
                model: r.get(2)?,
                uncached: r.get(3)?,
                cached: r.get(4)?,
                creation: r.get(5)?,
                output: r.get(6)?,
                reasoning: r.get(7)?,
            })
        })?;
        Ok(rows.flatten().collect())
    }

    /// Per-day, per-model totals since `since` (UTC days, offset by `tz_offset_secs`).
    pub fn usage_daily(
        &self,
        since: DateTime<Utc>,
        tz_offset_secs: i64,
    ) -> anyhow::Result<Vec<(String, UsageAgg)>> {
        let c = self.c();
        let mut st = c.prepare(
            "SELECT date((ts / 1000) + ?2, 'unixepoch') AS day, provider, model,
                    SUM(uncached), SUM(cached), SUM(creation), SUM(output), SUM(reasoning)
             FROM effective_usage WHERE ts >= ?1 GROUP BY day, provider, model ORDER BY day",
        )?;
        let rows = st.query_map(params![ms(since), tz_offset_secs], |r| {
            Ok((
                r.get::<_, String>(0)?,
                UsageAgg {
                    group: String::new(),
                    provider: r.get(1)?,
                    model: r.get(2)?,
                    uncached: r.get(3)?,
                    cached: r.get(4)?,
                    creation: r.get(5)?,
                    output: r.get(6)?,
                    reasoning: r.get(7)?,
                },
            ))
        })?;
        Ok(rows.flatten().collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::WindowKind;

    fn reading(key: &str, inst: &str, used: f64, at: DateTime<Utc>, rank: u8) -> Reading {
        Reading {
            identity: Identity {
                key: key.into(),
                provider: Provider::Codex,
                title: format!("t{rank}"),
                subtitle: None,
                rank,
            },
            instance_id: inst.into(),
            live: rank > 0,
            observed_at: at,
            windows: vec![LimitWindow::new("5-hour", WindowKind::FiveHour, used)],
            extras: vec![],
            note: None,
        }
    }

    #[test]
    fn readings_identity_and_snapshots() {
        let s = Store::memory().unwrap();
        let t0 = Utc::now() - chrono::Duration::hours(1);
        s.put_reading(&reading("codex:a", "i1", 10.0, t0, 3))
            .unwrap();
        s.put_reading(&reading(
            "codex:a",
            "i1",
            12.0,
            t0 + chrono::Duration::minutes(5),
            1,
        ))
        .unwrap();
        s.put_reading(&reading(
            "codex:a",
            "i1",
            20.0,
            t0 + chrono::Duration::minutes(20),
            3,
        ))
        .unwrap();
        // lower rank never overwrites the title
        assert_eq!(s.identity("codex:a").unwrap().title, "t3");
        let latest = s.latest().unwrap();
        assert_eq!(latest.len(), 1);
        assert_eq!(latest[0].windows[0].used_percent, 20.0);
        // 15-minute snapshot spacing
        assert_eq!(
            s.snapshots("codex:a", t0 - chrono::Duration::hours(1))
                .len(),
            2
        );
        assert_eq!(s.account_for_instance("i1").as_deref(), Some("codex:a"));
    }

    #[test]
    fn forgetting_an_account_drops_every_instance_but_keeps_history() {
        let s = Store::memory().unwrap();
        let t0 = Utc::now() - chrono::Duration::hours(1);
        s.put_reading(&reading("grok:shared", "i1", 10.0, t0, 2))
            .unwrap();
        s.put_reading(&reading("grok:shared", "i2", 10.0, t0, 2))
            .unwrap();
        s.put_reading(&reading("codex:a", "i3", 10.0, t0, 2))
            .unwrap();
        s.forget_account("grok:shared").unwrap();
        let keys: Vec<String> = s
            .latest()
            .unwrap()
            .into_iter()
            .map(|r| r.identity.key)
            .collect();
        assert_eq!(keys, vec!["codex:a"]);
        assert!(!s
            .snapshots("grok:shared", t0 - chrono::Duration::hours(1))
            .is_empty());
    }

    #[test]
    fn notified_once() {
        let s = Store::memory().unwrap();
        assert!(s.mark_notified("a", "w", "c", 95));
        assert!(!s.mark_notified("a", "w", "c", 95));
        assert!(s.notified("a", "w", "c", 95));
        s.mark_notified("a", "w", "c", 100);
        assert_eq!(s.exhausted_cycles().len(), 1);
        s.mark_notified("a", "w", "c", -1);
        assert!(s.exhausted_cycles().is_empty());
    }

    #[test]
    fn usage_merge_and_group() {
        let s = Store::memory().unwrap();
        let r = |out| UsageRecord {
            key: "claude:req1".into(),
            provider: "claude".into(),
            model: "claude-sonnet-4-5".into(),
            ts_ms: Utc::now().timestamp_millis(),
            uncached: 10,
            cached: 5,
            creation: 1,
            output: out,
            reasoning: 0,
        };
        let sf = ScanFile::default();
        s.commit_scan("f", "Claude CLI", &sf, &[r(3), r(9)], false)
            .unwrap();
        s.commit_scan("f", "Claude CLI", &sf, &[r(4)], false)
            .unwrap();
        let agg = s
            .usage(Utc::now() - chrono::Duration::days(1), "agent")
            .unwrap();
        assert_eq!(agg.len(), 1);
        assert_eq!(agg[0].group, "Claude CLI");
        assert_eq!(agg[0].output, 9);
        assert_eq!(
            s.usage_daily(Utc::now() - chrono::Duration::days(1), 0)
                .unwrap()
                .len(),
            1
        );
    }
}
