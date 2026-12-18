#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Offline Unicode CLDR emoji keyword search and inline emoji prediction.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EmojiEntry {
    pub glyph: &'static str,
    pub name: &'static str,
    pub keywords: &'static [&'static str],
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EmojiMatch {
    pub glyph: String,
    pub name: String,
}

/// Curated offline CLDR emoji catalog covering high-frequency daily and developer concepts.
pub const CLDR_EMOJIS: &[EmojiEntry] = &[
    EmojiEntry {
        glyph: "😀",
        name: "grinning face",
        keywords: &["smile", "happy", "grin", "joy"],
    },
    EmojiEntry {
        glyph: "😂",
        name: "face with tears of joy",
        keywords: &["laugh", "lol", "haha", "funny", "tears"],
    },
    EmojiEntry {
        glyph: "🥹",
        name: "face holding back tears",
        keywords: &["touched", "aww", "proud", "cry"],
    },
    EmojiEntry {
        glyph: "😊",
        name: "smiling face",
        keywords: &["blush", "smile", "warm", "happy"],
    },
    EmojiEntry {
        glyph: "😍",
        name: "heart eyes",
        keywords: &["love", "adore", "crush", "heart"],
    },
    EmojiEntry {
        glyph: "🤔",
        name: "thinking face",
        keywords: &["think", "hmm", "wonder", "question"],
    },
    EmojiEntry {
        glyph: "😎",
        name: "smiling face with sunglasses",
        keywords: &["cool", "sunglasses", "chill"],
    },
    EmojiEntry {
        glyph: "🥳",
        name: "partying face",
        keywords: &["party", "celebrate", "birthday", "yay"],
    },
    EmojiEntry {
        glyph: "😭",
        name: "loudly crying face",
        keywords: &["cry", "sad", "sob"],
    },
    EmojiEntry {
        glyph: "🤯",
        name: "exploding head",
        keywords: &["mindblown", "wow", "shock", "boom"],
    },
    EmojiEntry {
        glyph: "👍",
        name: "thumbs up",
        keywords: &["yes", "ok", "good", "approve", "like", "sounds"],
    },
    EmojiEntry {
        glyph: "👎",
        name: "thumbs down",
        keywords: &["no", "bad", "dislike"],
    },
    EmojiEntry {
        glyph: "🙌",
        name: "raising hands",
        keywords: &["hooray", "praise", "celebrate", "yay"],
    },
    EmojiEntry {
        glyph: "🙏",
        name: "folded hands",
        keywords: &["please", "thanks", "thank", "pray"],
    },
    EmojiEntry {
        glyph: "👏",
        name: "clapping hands",
        keywords: &["clap", "bravo", "congrats"],
    },
    EmojiEntry {
        glyph: "🔥",
        name: "fire",
        keywords: &["fire", "lit", "hot", "awesome", "flame"],
    },
    EmojiEntry {
        glyph: "✨",
        name: "sparkles",
        keywords: &["sparkle", "magic", "clean", "shiny", "new"],
    },
    EmojiEntry {
        glyph: "🚀",
        name: "rocket",
        keywords: &["rocket", "launch", "ship", "fast", "deploy"],
    },
    EmojiEntry {
        glyph: "⚡",
        name: "high voltage",
        keywords: &["fast", "lightning", "zap", "power", "energy"],
    },
    EmojiEntry {
        glyph: "💡",
        name: "light bulb",
        keywords: &["idea", "tip", "bright", "think"],
    },
    EmojiEntry {
        glyph: "❤️",
        name: "red heart",
        keywords: &["heart", "love", "favorite"],
    },
    EmojiEntry {
        glyph: "💯",
        name: "hundred points",
        keywords: &["100", "perfect", "agree", "exact"],
    },
    EmojiEntry {
        glyph: "✅",
        name: "check mark button",
        keywords: &["check", "done", "pass", "ok", "yes", "verified"],
    },
    EmojiEntry {
        glyph: "❌",
        name: "cross mark",
        keywords: &["no", "fail", "wrong", "error", "cancel"],
    },
    EmojiEntry {
        glyph: "⚠️",
        name: "warning",
        keywords: &["warn", "warning", "caution", "alert"],
    },
    EmojiEntry {
        glyph: "🐛",
        name: "bug",
        keywords: &["bug", "debug", "issue", "fix"],
    },
    EmojiEntry {
        glyph: "🔧",
        name: "wrench",
        keywords: &["tool", "fix", "config", "settings", "build"],
    },
    EmojiEntry {
        glyph: "🔒",
        name: "locked",
        keywords: &["lock", "secure", "privacy", "security", "key"],
    },
    EmojiEntry {
        glyph: "💻",
        name: "laptop",
        keywords: &["code", "dev", "computer", "work", "mac"],
    },
    EmojiEntry {
        glyph: "📱",
        name: "mobile phone",
        keywords: &["phone", "iphone", "ios", "mobile"],
    },
    EmojiEntry {
        glyph: "☕",
        name: "hot beverage",
        keywords: &["coffee", "tea", "morning", "cafe"],
    },
    EmojiEntry {
        glyph: "🍕",
        name: "pizza",
        keywords: &["pizza", "food", "lunch", "dinner"],
    },
    EmojiEntry {
        glyph: "🎉",
        name: "party popper",
        keywords: &["party", "congrats", "celebrate", "tada"],
    },
    EmojiEntry {
        glyph: "📅",
        name: "calendar",
        keywords: &["date", "meeting", "schedule", "calendar"],
    },
    EmojiEntry {
        glyph: "⏰",
        name: "alarm clock",
        keywords: &["time", "clock", "late", "alarm", "soon"],
    },
    EmojiEntry {
        glyph: "🏠",
        name: "house",
        keywords: &["home", "house", "family"],
    },
    EmojiEntry {
        glyph: "🚗",
        name: "automobile",
        keywords: &["car", "drive", "commute", "omw"],
    },
    EmojiEntry {
        glyph: "✈️",
        name: "airplane",
        keywords: &["flight", "travel", "plane", "trip"],
    },
    EmojiEntry {
        glyph: "🦀",
        name: "crab",
        keywords: &["rust", "crab", "ferris"],
    },
    EmojiEntry {
        glyph: "👀",
        name: "eyes",
        keywords: &["look", "see", "watch", "review", "eyes"],
    },
];

/// Search offline CLDR emojis by keyword or name prefix. Empty query returns top defaults.
pub fn search_emojis(query: &str, limit: usize) -> Vec<EmojiMatch> {
    let q = query.trim().to_ascii_lowercase();
    if q.is_empty() {
        return CLDR_EMOJIS
            .iter()
            .take(limit)
            .map(|e| EmojiMatch {
                glyph: e.glyph.to_string(),
                name: e.name.to_string(),
            })
            .collect();
    }

    let mut scored: Vec<(&EmojiEntry, u8)> = Vec::new();
    for entry in CLDR_EMOJIS {
        if entry.keywords.contains(&q.as_str()) {
            scored.push((entry, 3));
        } else if entry.keywords.iter().any(|k| k.starts_with(&q)) || entry.name.starts_with(&q) {
            scored.push((entry, 2));
        } else if entry.name.contains(&q) {
            scored.push((entry, 1));
        }
    }
    scored.sort_by_key(|(_, rank)| std::cmp::Reverse(*rank));
    scored
        .into_iter()
        .take(limit)
        .map(|(e, _)| EmojiMatch {
            glyph: e.glyph.to_string(),
            name: e.name.to_string(),
        })
        .collect()
}

/// Return a single inline emoji prediction if `word` strongly matches a CLDR keyword.
pub fn predict_inline_emoji(word: &str) -> Option<&'static str> {
    let w = word.trim().to_ascii_lowercase();
    if w.len() < 3 {
        return None;
    }
    CLDR_EMOJIS
        .iter()
        .find(|e| e.keywords.contains(&w.as_str()))
        .map(|e| e.glyph)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn searches_and_predicts_cldr_emojis() {
        let hits = search_emojis("rust", 5);
        assert_eq!(hits.first().map(|m| m.glyph.as_str()), Some("🦀"));
        assert_eq!(predict_inline_emoji("fire"), Some("🔥"));
        assert_eq!(predict_inline_emoji("coffee"), Some("☕"));
        assert_eq!(predict_inline_emoji("a"), None);
    }
}
