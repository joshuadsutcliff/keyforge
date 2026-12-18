#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Explicit-capture clipboard history helpers: 2FA/OTP detection and on-access expiry pruning.

use serde::{Deserialize, Serialize};

pub const CLIPBOARD_SCHEMA_VERSION: u32 = 1;
pub const OTP_TTL_SECONDS: u64 = 120;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClipboardClip {
    pub id: String,
    pub text: String,
    pub captured_at_epoch: u64,
    pub pinned: bool,
    pub expires_at_epoch: Option<u64>,
}

/// Detect likely 2FA / OTP verification codes so they auto-expire quickly.
pub fn is_likely_otp(text: &str) -> bool {
    let trimmed = text.trim();
    if trimmed.is_empty() || trimmed.len() > 64 {
        return false;
    }
    // Pure 4 to 8 digit code (e.g. "482910" or "482-910" or "482 910")
    let compact: String = trimmed
        .chars()
        .filter(|c| !matches!(c, '-' | ' '))
        .collect();
    if (4..=8).contains(&compact.len()) && compact.chars().all(|c| c.is_ascii_digit()) {
        return true;
    }
    // Prefixed Google/SMS code (e.g. "G-482910")
    if let Some(rest) = trimmed
        .strip_prefix("G-")
        .or_else(|| trimmed.strip_prefix("g-"))
        && (4..=8).contains(&rest.len())
        && rest.chars().all(|c| c.is_ascii_digit())
    {
        return true;
    }
    false
}

/// Remove expired non-pinned clips on every access and extension resume.
pub fn prune_expired_clips(clips: &mut Vec<ClipboardClip>, now_epoch: u64) {
    clips.retain(|c| {
        if c.pinned {
            return true;
        }
        match c.expires_at_epoch {
            Some(exp) => now_epoch < exp,
            None => true,
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_otps_and_prunes_on_access() {
        assert!(is_likely_otp("482910"));
        assert!(is_likely_otp("482-910"));
        assert!(is_likely_otp("G-123456"));
        assert!(!is_likely_otp("hello world"));
        assert!(!is_likely_otp("1234567890123456"));

        let mut clips = vec![
            ClipboardClip {
                id: "1".into(),
                text: "482910".into(),
                captured_at_epoch: 1000,
                pinned: false,
                expires_at_epoch: Some(1000 + OTP_TTL_SECONDS),
            },
            ClipboardClip {
                id: "2".into(),
                text: "pinned note".into(),
                captured_at_epoch: 1000,
                pinned: true,
                expires_at_epoch: Some(1050),
            },
        ];
        prune_expired_clips(&mut clips, 1125);
        assert_eq!(clips.len(), 1);
        assert_eq!(clips.first().map(|c| c.id.as_str()), Some("2"));
    }
}
