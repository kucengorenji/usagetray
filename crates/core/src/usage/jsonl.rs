//! Incremental JSONL scanning plus the Claude and Codex transcript parsers.

use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

use chrono::DateTime;
use memchr::memmem;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::model::UsageRecord;
use crate::store::{ScanFile, Store};

pub trait LineParser: Default + Serialize + for<'de> Deserialize<'de> {
    /// `offset` is the line's byte offset in the file, useful as a stable key.
    fn line(&mut self, path: &str, offset: u64, line: &[u8], out: &mut Vec<UsageRecord>);
}

fn mtime(meta: &std::fs::Metadata) -> i64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Scan bytes appended since the last run. Returns the number of new records.
pub fn scan_file<P: LineParser>(store: &Store, path: &Path, agent: &str) -> anyhow::Result<usize> {
    let key = path.display().to_string();
    let meta = std::fs::metadata(path)?;
    let size = meta.len() as i64;
    let mt = mtime(&meta);
    let prev = store.scan_file(&key);
    let (mut parser, start, replace) = match &prev {
        Some(p) if p.size == size && p.mtime == mt => return Ok(0),
        Some(p) if size >= p.offset => (
            serde_json::from_str::<P>(&p.state).unwrap_or_default(),
            p.offset,
            false,
        ),
        _ => (P::default(), 0, prev.is_some()),
    };
    let mut f = std::fs::File::open(path)?;
    f.seek(SeekFrom::Start(start as u64))?;
    let mut buf = Vec::with_capacity((size - start).max(0) as usize);
    f.read_to_end(&mut buf)?;
    // Only complete lines; a partial last line is picked up next time.
    let end = memchr::memrchr(b'\n', &buf).map(|i| i + 1).unwrap_or(0);
    let mut out = Vec::new();
    let mut pos = 0usize;
    while pos < end {
        let nl = memchr::memchr(b'\n', &buf[pos..end])
            .map(|i| pos + i)
            .unwrap_or(end);
        let line = &buf[pos..nl];
        if !line.is_empty() {
            parser.line(&key, start as u64 + pos as u64, line, &mut out);
        }
        pos = nl + 1;
    }
    let sf = ScanFile {
        size,
        mtime: mt,
        offset: start + end as i64,
        state: serde_json::to_string(&parser)?,
    };
    store.commit_scan(&key, agent, &sf, &out, replace)?;
    Ok(out.len())
}

fn ts_ms(v: &Value) -> Option<i64> {
    let s = v.get("timestamp")?.as_str()?;
    DateTime::parse_from_rfc3339(s)
        .ok()
        .map(|d| d.timestamp_millis())
}

fn i(v: &Value, k: &str) -> i64 {
    v.get(k).and_then(Value::as_i64).unwrap_or(0)
}

#[derive(Default, Serialize, Deserialize)]
pub struct ClaudeParser;

impl LineParser for ClaudeParser {
    fn line(&mut self, _path: &str, _offset: u64, line: &[u8], out: &mut Vec<UsageRecord>) {
        if memmem::find(line, b"\"usage\"").is_none() {
            return;
        }
        let Ok(v) = serde_json::from_slice::<Value>(line) else {
            return;
        };
        let Some(msg) = v.get("message") else {
            return;
        };
        let Some(u) = msg.get("usage").filter(|u| u.is_object()) else {
            return;
        };
        let model = msg
            .get("model")
            .and_then(Value::as_str)
            .unwrap_or("unknown");
        if model == "<synthetic>" {
            return;
        }
        let id = v
            .get("requestId")
            .and_then(Value::as_str)
            .or_else(|| msg.get("id").and_then(Value::as_str))
            .or_else(|| v.get("uuid").and_then(Value::as_str));
        let (Some(id), Some(ts)) = (id, ts_ms(&v)) else {
            return;
        };
        out.push(UsageRecord {
            key: format!("claude:{id}"),
            provider: "claude".into(),
            model: model.to_string(),
            ts_ms: ts,
            uncached: i(u, "input_tokens"),
            cached: i(u, "cache_read_input_tokens"),
            creation: i(u, "cache_creation_input_tokens"),
            output: i(u, "output_tokens"),
            reasoning: 0,
        });
    }
}

#[derive(Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
struct CodexTotals {
    input: i64,
    cached: i64,
    write: i64,
    output: i64,
    reasoning: i64,
}

impl CodexTotals {
    fn from(v: &Value) -> Self {
        CodexTotals {
            input: i(v, "input_tokens"),
            cached: i(v, "cached_input_tokens"),
            write: i(v, "cache_write_input_tokens"),
            output: i(v, "output_tokens"),
            reasoning: i(v, "reasoning_output_tokens"),
        }
    }

    fn minus(self, o: CodexTotals) -> Option<CodexTotals> {
        let d = CodexTotals {
            input: self.input - o.input,
            cached: self.cached - o.cached,
            write: self.write - o.write,
            output: self.output - o.output,
            reasoning: self.reasoning - o.reasoning,
        };
        (d.input >= 0 && d.cached >= 0 && d.write >= 0 && d.output >= 0 && d.reasoning >= 0)
            .then_some(d)
    }
}

#[derive(Default, Serialize, Deserialize)]
pub struct CodexParser {
    model: Option<String>,
    last: Option<CodexTotals>,
}

impl LineParser for CodexParser {
    fn line(&mut self, path: &str, offset: u64, line: &[u8], out: &mut Vec<UsageRecord>) {
        let is_ctx = memmem::find(line, b"\"turn_context\"").is_some();
        let is_tok = memmem::find(line, b"\"token_count\"").is_some();
        if !is_ctx && !is_tok {
            return;
        }
        let Ok(v) = serde_json::from_slice::<Value>(line) else {
            return;
        };
        let payload = v.get("payload");
        if v.get("type").and_then(Value::as_str) == Some("turn_context") {
            if let Some(m) = payload.and_then(|p| p.get("model")).and_then(Value::as_str) {
                self.model = Some(m.to_string());
            }
            return;
        }
        let Some(info) = payload
            .filter(|p| p.get("type").and_then(Value::as_str) == Some("token_count"))
            .and_then(|p| p.get("info"))
            .filter(|i| i.is_object())
        else {
            return;
        };
        let delta = match info.get("total_token_usage").filter(|t| t.is_object()) {
            Some(t) => {
                let total = CodexTotals::from(t);
                let d = match self.last {
                    Some(last) => total.minus(last).unwrap_or(total),
                    None => total,
                };
                self.last = Some(total);
                d
            }
            None => match info.get("last_token_usage").filter(|t| t.is_object()) {
                Some(l) => CodexTotals::from(l),
                None => return,
            },
        };
        if delta == CodexTotals::default() {
            return;
        }
        let Some(ts) = ts_ms(&v) else {
            return;
        };
        // Input already includes cached; output already includes reasoning.
        out.push(UsageRecord {
            key: format!("codex:{path}:{offset}"),
            provider: "codex".into(),
            model: self.model.clone().unwrap_or_else(|| "unknown".into()),
            ts_ms: ts,
            uncached: (delta.input - delta.cached - delta.write).max(0),
            cached: delta.cached,
            creation: delta.write,
            output: delta.output,
            reasoning: delta.reasoning.min(delta.output),
        });
    }
}

/// Grok CLI `updates.jsonl`: one `turn_completed` usage block per turn, split per model.
#[derive(Default, Serialize, Deserialize)]
pub struct GrokParser;

impl LineParser for GrokParser {
    fn line(&mut self, path: &str, offset: u64, line: &[u8], out: &mut Vec<UsageRecord>) {
        if memmem::find(line, b"\"turn_completed\"").is_none() {
            return;
        }
        let Ok(v) = serde_json::from_slice::<Value>(line) else {
            return;
        };
        let Some(params) = v.get("params") else {
            return;
        };
        let Some(usage) = params
            .get("update")
            .filter(|u| u.get("sessionUpdate").and_then(Value::as_str) == Some("turn_completed"))
            .and_then(|u| u.get("usage"))
            .filter(|u| u.is_object())
        else {
            return;
        };
        let meta = params.get("_meta");
        let Some(ts) = meta
            .and_then(|m| m.get("agentTimestampMs"))
            .and_then(Value::as_i64)
            .or_else(|| {
                v.get("timestamp")
                    .and_then(Value::as_f64)
                    .map(|s| (s * 1000.0) as i64)
            })
        else {
            return;
        };
        let event = meta
            .and_then(|m| m.get("eventId"))
            .and_then(Value::as_str)
            .map(str::to_string)
            .unwrap_or_else(|| format!("{path}:{offset}"));
        let parts: Vec<(&str, &Value)> = match usage.get("modelUsage").and_then(Value::as_object) {
            Some(m) if !m.is_empty() => m.iter().map(|(k, v)| (k.as_str(), v)).collect(),
            _ => vec![("unknown", usage)],
        };
        for (model, u) in parts {
            // Input already includes cache reads and writes; output already includes reasoning.
            let (input, cached, write, output) = (
                i(u, "inputTokens"),
                i(u, "cachedReadTokens"),
                i(u, "cacheCreationTokens"),
                i(u, "outputTokens"),
            );
            if input + output == 0 {
                continue;
            }
            out.push(UsageRecord {
                key: format!("grok:{event}:{model}"),
                provider: "grok".into(),
                model: model.to_string(),
                ts_ms: ts,
                uncached: (input - cached - write).max(0),
                cached,
                creation: write,
                output,
                reasoning: i(u, "reasoningTokens").min(output),
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn grok_turns() {
        let p = tmp("updates.jsonl");
        let turn = |id: &str| {
            format!(
                "{{\"timestamp\":1792467039,\"method\":\"_x.ai/session/update\",\"params\":{{\"sessionId\":\"s\",\"update\":{{\"sessionUpdate\":\"turn_completed\",\"usage\":{{\"inputTokens\":27334,\"outputTokens\":47,\"cachedReadTokens\":1152,\"cacheCreationTokens\":0,\"reasoningTokens\":34,\"modelUsage\":{{\"grok-4.7\":{{\"inputTokens\":27334,\"outputTokens\":47,\"cachedReadTokens\":1152,\"cacheCreationTokens\":0,\"reasoningTokens\":34}}}}}}}},\"_meta\":{{\"eventId\":\"{id}\",\"agentTimestampMs\":1792467039479}}}}}}\n"
            )
        };
        let chunk = "{\"timestamp\":1792467000,\"params\":{\"update\":{\"sessionUpdate\":\"agent_message_chunk\"}}}\n";
        std::fs::write(&p, format!("{chunk}{}{}", turn("e-1"), turn("e-1"))).unwrap();
        let s = Store::memory().unwrap();
        // The repeated event id is stored once.
        scan_file::<GrokParser>(&s, &p, "Grok CLI").unwrap();
        let agg = s.usage(chrono::DateTime::UNIX_EPOCH, "model").unwrap();
        assert_eq!(agg.len(), 1);
        assert_eq!(agg[0].model, "grok-4.7");
        assert_eq!(agg[0].provider, "grok");
        assert_eq!(
            (
                agg[0].uncached,
                agg[0].cached,
                agg[0].output,
                agg[0].reasoning
            ),
            (26182, 1152, 47, 34)
        );
        std::fs::remove_file(p).unwrap();
    }

    fn tmp(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!("ut-{}-{name}", std::process::id()))
    }

    #[test]
    fn claude_incremental_and_dedupe() {
        let p = tmp("claude.jsonl");
        let line = |out: i64| {
            format!(
                "{{\"type\":\"assistant\",\"requestId\":\"req_1\",\"timestamp\":\"2026-10-30T10:00:00Z\",\"message\":{{\"id\":\"m1\",\"model\":\"claude-sonnet-4-5\",\"usage\":{{\"input_tokens\":3,\"cache_read_input_tokens\":100,\"cache_creation_input_tokens\":20,\"output_tokens\":{out}}}}}}}\n"
            )
        };
        let synthetic = "{\"type\":\"assistant\",\"uuid\":\"u\",\"timestamp\":\"2026-10-30T10:00:00Z\",\"message\":{\"model\":\"<synthetic>\",\"usage\":{\"input_tokens\":1}}}\n";
        std::fs::write(&p, format!("{}{}{}", line(5), synthetic, line(40))).unwrap();
        let s = Store::memory().unwrap();
        assert_eq!(scan_file::<ClaudeParser>(&s, &p, "Claude CLI").unwrap(), 2);
        // nothing changed
        assert_eq!(scan_file::<ClaudeParser>(&s, &p, "Claude CLI").unwrap(), 0);
        // append, including a partial line
        let mut f = std::fs::OpenOptions::new().append(true).open(&p).unwrap();
        write!(f, "{}{{\"partial", line(41)).unwrap();
        drop(f);
        assert_eq!(scan_file::<ClaudeParser>(&s, &p, "Claude CLI").unwrap(), 1);
        let agg = s.usage(chrono::DateTime::UNIX_EPOCH, "model").unwrap();
        assert_eq!(agg.len(), 1);
        assert_eq!(
            (
                agg[0].uncached,
                agg[0].cached,
                agg[0].creation,
                agg[0].output
            ),
            (3, 100, 20, 41)
        );
        std::fs::remove_file(p).unwrap();
    }

    #[test]
    fn codex_deltas() {
        let p = tmp("codex.jsonl");
        let tok = |inp: i64, cached: i64, out: i64, reas: i64| {
            format!(
                "{{\"timestamp\":\"2026-10-29T01:12:59.668Z\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":{{\"total_token_usage\":{{\"input_tokens\":{inp},\"cached_input_tokens\":{cached},\"output_tokens\":{out},\"reasoning_output_tokens\":{reas}}}}}}}}}\n"
            )
        };
        let ctx = "{\"timestamp\":\"2026-10-29T01:00:00Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5.1-codex\"}}\n";
        let null_info = "{\"timestamp\":\"2026-10-29T01:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null}}\n";
        std::fs::write(
            &p,
            format!(
                "{ctx}{null_info}{}{}{}{}",
                tok(100, 40, 10, 4),
                tok(100, 40, 10, 4),
                tok(250, 140, 30, 10),
                tok(50, 0, 5, 0)
            ),
        )
        .unwrap();
        let s = Store::memory().unwrap();
        assert_eq!(scan_file::<CodexParser>(&s, &p, "Codex CLI").unwrap(), 3);
        let agg = s.usage(chrono::DateTime::UNIX_EPOCH, "model").unwrap();
        assert_eq!(agg[0].model, "gpt-5.1-codex");
        // 100 + 150 + 50 input; cached 40 + 100 + 0
        assert_eq!(agg[0].uncached + agg[0].cached, 300);
        assert_eq!(agg[0].cached, 140);
        assert_eq!(agg[0].output, 35);
        assert_eq!(agg[0].reasoning, 10);
        std::fs::remove_file(p).unwrap();
    }
}
