#![forbid(unsafe_code)]

//! Offline utilities: versioned settings snapshots, CLDR emoji search,
//! prefix-trie text expansion, inline calc/units/TZ parser, and clipboard OTP expiry.

pub mod calc;
pub mod clipboard;
pub mod emoji;
pub mod expander;

use serde::{Deserialize, Serialize};

pub const SETTINGS_SCHEMA_VERSION: u32 = 1;

/// Atomic-rename JSON snapshot exchanged between KeyForgeApp and KeyForgeKeyboard.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SettingsSnapshot {
    #[serde(default = "default_schema_version")]
    pub schema_version: u32,
    #[serde(default = "default_true")]
    pub show_number_row: bool,
    #[serde(default = "default_height_scale")]
    pub height_scale: f32,
    #[serde(default = "default_theme_id")]
    pub theme_id: String,
    #[serde(default = "default_haptic_strength")]
    pub haptic_strength: String,
    #[serde(default = "default_one_handed_mode")]
    pub one_handed_mode: String,
    #[serde(default)]
    pub ai_enabled: bool,
    #[serde(default)]
    pub clipboard_capture_enabled: bool,
}

fn default_schema_version() -> u32 {
    SETTINGS_SCHEMA_VERSION
}

fn default_true() -> bool {
    true
}

fn default_height_scale() -> f32 {
    1.0
}

fn default_theme_id() -> String {
    "system".to_string()
}

fn default_haptic_strength() -> String {
    "light".to_string()
}

fn default_one_handed_mode() -> String {
    "off".to_string()
}

impl Default for SettingsSnapshot {
    fn default() -> Self {
        Self {
            schema_version: SETTINGS_SCHEMA_VERSION,
            show_number_row: true,
            height_scale: 1.0,
            theme_id: default_theme_id(),
            haptic_strength: default_haptic_strength(),
            one_handed_mode: default_one_handed_mode(),
            ai_enabled: false,
            clipboard_capture_enabled: false,
        }
    }
}

impl SettingsSnapshot {
    pub fn from_json_or_default(json: &str) -> Self {
        serde_json::from_str(json).unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn corrupt_json_recovers_to_default() {
        let s = SettingsSnapshot::from_json_or_default("{corrupt");
        assert_eq!(s.schema_version, SETTINGS_SCHEMA_VERSION);
        assert!(s.show_number_row);
        assert!(!s.ai_enabled);
    }
}
