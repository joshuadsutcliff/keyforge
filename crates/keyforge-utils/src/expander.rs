#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Offline prefix-trie text expansion with built-in dynamic date/time tokens
//! and custom user snippets.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

pub const SNIPPETS_SCHEMA_VERSION: u32 = 1;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SnippetEntry {
    pub trigger: String,
    pub expansion: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SnippetsSnapshot {
    #[serde(default = "default_snippets_schema")]
    pub schema_version: u32,
    #[serde(default)]
    pub snippets: Vec<SnippetEntry>,
}

fn default_snippets_schema() -> u32 {
    SNIPPETS_SCHEMA_VERSION
}

impl Default for SnippetsSnapshot {
    fn default() -> Self {
        Self {
            schema_version: SNIPPETS_SCHEMA_VERSION,
            snippets: vec![
                SnippetEntry {
                    trigger: "//shrug".into(),
                    expansion: "¯\\_(ツ)_/¯".into(),
                },
                SnippetEntry {
                    trigger: "//table".into(),
                    expansion: "| Col 1 | Col 2 |\n|---|---|\n|  |  |".into(),
                },
            ],
        }
    }
}

/// Minimal prefix-trie node for microsecond offline snippet lookups.
#[derive(Debug, Default, Clone)]
struct TrieNode {
    children: BTreeMap<char, TrieNode>,
    expansion: Option<String>,
}

/// Offline text expander combining built-in dynamic triggers (`//iso`, `//date`, `//time`)
/// with user-defined snippets.
#[derive(Debug, Clone)]
pub struct TextExpander {
    root: TrieNode,
}

impl Default for TextExpander {
    fn default() -> Self {
        Self::from_snapshot(&SnippetsSnapshot::default())
    }
}

impl TextExpander {
    pub fn from_snapshot(snapshot: &SnippetsSnapshot) -> Self {
        let mut expander = Self {
            root: TrieNode::default(),
        };
        for item in &snapshot.snippets {
            expander.insert(&item.trigger, &item.expansion);
        }
        expander
    }

    pub fn insert(&mut self, trigger: &str, expansion: &str) {
        let key = trigger.trim();
        if key.is_empty() {
            return;
        }
        let mut node = &mut self.root;
        for ch in key.chars() {
            node = node.children.entry(ch).or_default();
        }
        node.expansion = Some(expansion.to_string());
    }

    /// Expand a trigger using caller-supplied local calendar fields so Rust needs zero clock syscalls.
    pub fn expand(
        &self,
        trigger: &str,
        year: i32,
        month: u32,
        day: u32,
        hour: u32,
        minute: u32,
    ) -> Option<String> {
        let key = trigger.trim();
        match key {
            "//iso" | "//date" => {
                return Some(format!("{year:04}-{month:02}-{day:02}"));
            }
            "//time" => {
                return Some(format!("{hour:02}:{minute:02}"));
            }
            "//dt" | "//now" => {
                return Some(format!(
                    "{year:04}-{month:02}-{day:02} {hour:02}:{minute:02}"
                ));
            }
            _ => {}
        }

        let mut node = &self.root;
        for ch in key.chars() {
            node = node.children.get(&ch)?;
        }
        let raw = node.expansion.as_deref()?;
        let expanded = raw
            .replace("{date}", &format!("{year:04}-{month:02}-{day:02}"))
            .replace("{time}", &format!("{hour:02}:{minute:02}"));
        Some(expanded)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expands_dynamic_and_custom_triggers() {
        let mut exp = TextExpander::default();
        exp.insert("//sig", "Best, Josh ({date})");
        assert_eq!(
            exp.expand("//iso", 2026, 12, 17, 13, 30),
            Some("2026-12-17".into())
        );
        assert_eq!(
            exp.expand("//time", 2026, 12, 17, 13, 30),
            Some("13:30".into())
        );
        assert_eq!(
            exp.expand("//sig", 2026, 12, 17, 13, 30),
            Some("Best, Josh (2026-12-17)".into())
        );
        assert_eq!(
            exp.expand("//shrug", 2026, 12, 17, 13, 30),
            Some("¯\\_(ツ)_/¯".into())
        );
        assert_eq!(exp.expand("hello", 2026, 12, 17, 13, 30), None);
    }
}
