//! Cost estimates: USD from LiteLLM (first-party providers, xAI included), Codex credits, IDR.
//! Always an estimate, not what a plan bills.

use std::collections::HashMap;
use std::path::Path;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::store::UsageAgg;

pub const ESTIMATE_LABEL: &str = "estimate, not what your plan bills";
const BUNDLED_PRICES: &str = include_str!("../data/litellm-prices.json");
const CODEX_CREDITS: &str = include_str!("../data/codex-credit-rates.json");
const LITELLM_URL: &str =
    "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json";
const FX_URL: &str = "https://api.frankfurter.dev/v1/latest?base=USD&symbols=IDR";
const PROVIDERS: [&str; 5] = [
    "anthropic",
    "openai",
    "gemini",
    "vertex_ai-language-models",
    "xai",
];
pub const DEFAULT_IDR_PER_USD: f64 = 16_500.0;

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Price {
    #[serde(rename = "i")]
    pub input: f64,
    #[serde(rename = "o")]
    pub output: f64,
    #[serde(rename = "cr", default)]
    pub cache_read: Option<f64>,
    #[serde(rename = "cw", default)]
    pub cache_write: Option<f64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum CostMode {
    Usd,
    Credits,
    Idr,
    Tokens,
}

impl CostMode {
    pub fn next(self) -> Self {
        match self {
            CostMode::Usd => CostMode::Credits,
            CostMode::Credits => CostMode::Idr,
            CostMode::Idr => CostMode::Tokens,
            CostMode::Tokens => CostMode::Usd,
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            CostMode::Usd => "USD",
            CostMode::Credits => "Credits",
            CostMode::Idr => "IDR",
            CostMode::Tokens => "Tokens",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s.to_ascii_lowercase().as_str() {
            "usd" => Some(CostMode::Usd),
            "credits" => Some(CostMode::Credits),
            "idr" => Some(CostMode::Idr),
            "tokens" => Some(CostMode::Tokens),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, Deserialize)]
struct CreditRate {
    input: f64,
    cached: f64,
    output: f64,
}

/// `ring` keeps cross builds (musl, Windows ARM) free of a C/CMake crypto toolchain.
fn install_crypto() {
    let _ = rustls::crypto::ring::default_provider().install_default();
}

pub struct Pricing {
    prices: HashMap<String, Price>,
    credits: HashMap<String, CreditRate>,
    pub idr_per_usd: f64,
}

/// Keep only first-party entries in the compact `{i, o, cr, cw}` form.
fn compact_catalog(v: &Value) -> HashMap<String, Price> {
    let mut out = HashMap::new();
    let Some(obj) = v.as_object() else {
        return out;
    };
    for (k, e) in obj {
        let provider = e
            .get("litellm_provider")
            .and_then(Value::as_str)
            .unwrap_or("");
        if !PROVIDERS.contains(&provider) {
            continue;
        }
        let f = |n: &str| e.get(n).and_then(Value::as_f64);
        if let (Some(i), Some(o)) = (f("input_cost_per_token"), f("output_cost_per_token")) {
            out.insert(
                k.clone(),
                Price {
                    input: i,
                    output: o,
                    cache_read: f("cache_read_input_token_cost"),
                    cache_write: f("cache_creation_input_token_cost"),
                },
            );
        }
    }
    out
}

impl Pricing {
    /// Cached catalog in the data dir, falling back to the bundled snapshot.
    pub fn load(data_dir: &Path, idr_per_usd: Option<f64>) -> Self {
        let prices = std::fs::read(data_dir.join("litellm-prices.json"))
            .ok()
            .and_then(|b| serde_json::from_slice::<HashMap<String, Price>>(&b).ok())
            .filter(|m| !m.is_empty())
            .unwrap_or_else(|| serde_json::from_str(BUNDLED_PRICES).unwrap_or_default());
        let credits = serde_json::from_str::<Value>(CODEX_CREDITS)
            .ok()
            .and_then(|v| v.get("models").cloned())
            .and_then(|m| serde_json::from_value(m).ok())
            .unwrap_or_default();
        Pricing {
            prices,
            credits,
            idr_per_usd: idr_per_usd.unwrap_or(DEFAULT_IDR_PER_USD),
        }
    }

    /// Refresh the LiteLLM catalog into the data dir. The only other request is the FX rate.
    pub async fn refresh_catalog(data_dir: &Path) -> anyhow::Result<usize> {
        install_crypto();
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(30))
            .build()?;
        let v: Value = client
            .get(LITELLM_URL)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        let compact = compact_catalog(&v);
        anyhow::ensure!(compact.len() > 20, "catalog looks empty");
        std::fs::create_dir_all(data_dir)?;
        let tmp = data_dir.join("litellm-prices.json.tmp");
        std::fs::write(&tmp, serde_json::to_vec(&compact)?)?;
        std::fs::rename(&tmp, data_dir.join("litellm-prices.json"))?;
        Ok(compact.len())
    }

    pub async fn fetch_idr_rate() -> anyhow::Result<f64> {
        install_crypto();
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(15))
            .build()?;
        let v: Value = client
            .get(FX_URL)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        v.get("rates")
            .and_then(|r| r.get("IDR"))
            .and_then(Value::as_f64)
            .ok_or_else(|| anyhow::anyhow!("no IDR rate"))
    }

    pub fn price(&self, model: &str) -> Option<Price> {
        let m = model.to_lowercase();
        let strip_date = |s: &str| -> String {
            // claude-sonnet-4-5-20250929 → claude-sonnet-4-5
            match s.rsplit_once('-') {
                Some((head, tail))
                    if tail.len() == 8 && tail.chars().all(|c| c.is_ascii_digit()) =>
                {
                    head.to_string()
                }
                _ => s.to_string(),
            }
        };
        let mut candidates = vec![m.clone(), strip_date(&m)];
        if let Some((_, rest)) = m.split_once('/') {
            candidates.push(rest.to_string());
        }
        for c in candidates.clone() {
            for p in ["gemini/", "anthropic/", "openai/", "xai/"] {
                candidates.push(format!("{p}{c}"));
            }
        }
        candidates.iter().find_map(|c| self.prices.get(c).copied())
    }

    pub fn usd(&self, a: &UsageAgg) -> Option<f64> {
        let p = self.price(&a.model)?;
        Some(
            a.uncached as f64 * p.input
                + a.cached as f64 * p.cache_read.unwrap_or(p.input)
                + a.creation as f64 * p.cache_write.unwrap_or(p.input)
                + a.output as f64 * p.output,
        )
    }

    pub fn credits(&self, a: &UsageAgg) -> Option<f64> {
        let r = self.credits.get(&a.model.to_lowercase())?;
        Some(
            ((a.uncached + a.creation) as f64 * r.input
                + a.cached as f64 * r.cached
                + a.output as f64 * r.output)
                / 1e6,
        )
    }

    /// Cost in the given mode; `None` means "no price" for this model.
    pub fn cost(&self, a: &UsageAgg, mode: CostMode) -> Option<f64> {
        match mode {
            CostMode::Usd => self.usd(a),
            CostMode::Idr => self.usd(a).map(|u| u * self.idr_per_usd),
            CostMode::Credits => self.credits(a),
            CostMode::Tokens => None,
        }
    }
}

pub fn format_cost(v: f64, mode: CostMode) -> String {
    match mode {
        CostMode::Usd => format!("${v:.2}"),
        CostMode::Idr => format!("Rp{}", group_thousands(v.round() as i64)),
        CostMode::Credits => format!("{v:.1} cr"),
        CostMode::Tokens => String::new(),
    }
}

pub fn group_thousands(n: i64) -> String {
    let s = n.abs().to_string();
    let mut out = String::new();
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i).is_multiple_of(3) {
            out.push('.');
        }
        out.push(c);
    }
    if n < 0 {
        format!("-{out}")
    } else {
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn agg(model: &str) -> UsageAgg {
        UsageAgg {
            model: model.into(),
            uncached: 1_000_000,
            cached: 1_000_000,
            creation: 0,
            output: 1_000_000,
            ..Default::default()
        }
    }

    #[test]
    fn lookups() {
        let p = Pricing::load(Path::new("/nonexistent"), Some(16000.0));
        assert!(p.price("claude-sonnet-4-5-20250929").is_some());
        assert!(p.price("gemini-3.6-flash").is_some());
        assert!(p.price("totally-unknown-model").is_none());
        let usd = p.usd(&agg("claude-sonnet-4-5")).unwrap();
        assert!(usd > 1.0, "{usd}");
        assert_eq!(p.cost(&agg("x"), CostMode::Usd), None);
        let cr = p.credits(&agg("gpt-6.1-sol")).unwrap();
        assert!((cr - (50.0 + 2.5 + 250.0)).abs() < 1e-9);
        let idr = p.cost(&agg("claude-sonnet-4-5"), CostMode::Idr).unwrap();
        assert!((idr - usd * 16000.0).abs() < 1e-6);
    }

    #[test]
    fn formatting() {
        assert_eq!(group_thousands(1234567), "1.234.567");
        assert_eq!(format_cost(12.345, CostMode::Usd), "$12.35");
        assert_eq!(format_cost(16500.4, CostMode::Idr), "Rp16.500");
        assert_eq!(CostMode::Tokens.next(), CostMode::Usd);
    }

    #[test]
    fn compacts_first_party_only() {
        let v = serde_json::json!({
            "a": {"litellm_provider": "anthropic", "input_cost_per_token": 1e-6, "output_cost_per_token": 2e-6},
            "b": {"litellm_provider": "openrouter", "input_cost_per_token": 1e-6, "output_cost_per_token": 2e-6},
            "c": {"litellm_provider": "openai"}
        });
        let c = compact_catalog(&v);
        assert_eq!(c.len(), 1);
        assert!(c.contains_key("a"));
    }
}
