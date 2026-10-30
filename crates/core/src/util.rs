use std::path::PathBuf;

use chrono::{DateTime, TimeZone, Utc};
use serde_json::Value;

pub fn str_of(v: &Value, k: &str) -> Option<String> {
    v.get(k).and_then(Value::as_str).map(str::to_string)
}

pub fn num(v: &Value, k: &str) -> Option<f64> {
    v.get(k).and_then(Value::as_f64)
}

/// ISO-8601 string or epoch seconds/millis.
pub fn parse_time(v: &Value) -> Option<DateTime<Utc>> {
    match v {
        Value::String(s) => DateTime::parse_from_rfc3339(s)
            .ok()
            .map(|d| d.with_timezone(&Utc)),
        Value::Number(n) => {
            let f = n.as_f64()?;
            let ms = if f > 1e11 {
                f as i64
            } else {
                (f * 1000.0) as i64
            };
            Utc.timestamp_millis_opt(ms).single()
        }
        _ => None,
    }
}

pub fn title_case(s: &str) -> String {
    s.split(['_', ' ', '-'])
        .filter(|w| !w.is_empty())
        .map(|w| {
            let mut c = w.chars();
            match c.next() {
                Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
                None => String::new(),
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

pub fn home_dir() -> PathBuf {
    // Git Bash sets HOME on Windows; the real profile is USERPROFILE.
    let (first, second) = if cfg!(windows) {
        ("USERPROFILE", "HOME")
    } else {
        ("HOME", "USERPROFILE")
    };
    std::env::var_os(first)
        .or_else(|| std::env::var_os(second))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
}

/// SQLite `file:` URI for a path (forward slashes, drive letters, escaped specials).
pub fn sqlite_uri(path: &std::path::Path, params: &str) -> String {
    let mut p = path.display().to_string().replace('\\', "/");
    if p.as_bytes().get(1) == Some(&b':') {
        p.insert(0, '/');
    }
    let p = p
        .replace('%', "%25")
        .replace('?', "%3f")
        .replace('#', "%23");
    format!("file:{p}?{params}")
}

/// Human label for a window length in minutes.
pub fn window_label(mins: i64) -> String {
    match mins {
        300 => "5-hour".into(),
        10080 => "Weekly".into(),
        m if (40_000..=46_000).contains(&m) => "Monthly".into(),
        m if m % 1440 == 0 => format!("{}-day", m / 1440),
        m if m % 60 == 0 => format!("{}-hour", m / 60),
        m => format!("{m}-minute"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn times() {
        assert!(parse_time(&Value::from("2026-10-30T15:29:59.808085+00:00")).is_some());
        let a = parse_time(&Value::from(1793383598)).unwrap();
        let b = parse_time(&Value::from(1793383598000i64)).unwrap();
        assert_eq!(a, b);
    }

    #[test]
    fn uris() {
        let u = sqlite_uri(std::path::Path::new("/a b/c?.db"), "mode=ro");
        assert_eq!(u, "file:/a b/c%3f.db?mode=ro");
    }

    #[test]
    fn labels() {
        assert_eq!(window_label(300), "5-hour");
        assert_eq!(window_label(10080), "Weekly");
        assert_eq!(window_label(43200), "Monthly");
        assert_eq!(title_case("weekly_all"), "Weekly All");
    }
}
