//! Explicit quota-pool aliases for clients that do not expose a shared account identity.

use std::collections::HashSet;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::model::Provider;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AccountProfile {
    pub name: String,
    pub provider: Provider,
    pub title: String,
    pub subtitle: Option<String>,
    pub account_keys: Vec<String>,
    /// Left out of the account list entirely, e.g. a login kept for history only.
    #[serde(default)]
    pub hidden: bool,
}

impl AccountProfile {
    pub fn key(&self) -> String {
        format!("profile:{}:{}", self.provider.id(), self.name)
    }

    pub fn matches(&self, provider: Provider, key: &str) -> bool {
        self.provider == provider && self.account_keys.iter().any(|k| k == key)
    }
}

pub fn load(path: &Path) -> anyhow::Result<Vec<AccountProfile>> {
    let raw = match std::fs::read(path) {
        Ok(raw) => raw,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(e.into()),
    };
    parse(&raw)
}

fn parse(raw: &[u8]) -> anyhow::Result<Vec<AccountProfile>> {
    let profiles: Vec<AccountProfile> = serde_json::from_slice(raw)?;
    let mut names = HashSet::new();
    let mut aliases = HashSet::new();
    for p in &profiles {
        anyhow::ensure!(
            !p.name.trim().is_empty() && !p.title.trim().is_empty() && !p.account_keys.is_empty(),
            "each profile needs a name, title and account_keys"
        );
        anyhow::ensure!(names.insert(p.key()), "duplicate profile name: {}", p.name);
        for key in &p.account_keys {
            anyhow::ensure!(
                key.starts_with(&format!("{}:", p.provider.id())),
                "account key has the wrong provider: {key}"
            );
            anyhow::ensure!(aliases.insert(key), "account key appears twice: {key}");
        }
    }
    Ok(profiles)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn rejects_ambiguous_and_cross_provider_aliases() {
        let profile = json!({"name":"personal", "provider":"grok", "title":"Personal",
            "account_keys":["grok:bot:a", "grok:cli:a"]});
        assert!(parse(json!([profile.clone()]).to_string().as_bytes()).is_ok());
        assert!(parse(
            json!([profile.clone(), profile.clone()])
                .to_string()
                .as_bytes()
        )
        .is_err());
        for keys in [json!([]), json!(["claude:a"]), json!(["grok:a", "grok:a"])] {
            let mut invalid = profile.clone();
            invalid["account_keys"] = keys;
            assert!(parse(json!([invalid]).to_string().as_bytes()).is_err());
        }
        let mut other = profile.clone();
        other["name"] = json!("work");
        assert!(parse(json!([profile, other]).to_string().as_bytes()).is_err());
        assert!(parse(b"{partial").is_err());
    }
}
