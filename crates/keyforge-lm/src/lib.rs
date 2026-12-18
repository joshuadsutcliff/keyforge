#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Safe immutable-slice dictionary reader, suggestion/swipe ranker, and
//! extension-private SQLite personal dictionary.

pub mod grammar;
pub mod kfd1;
pub mod multilingual;
pub mod personal_dict;
pub mod wordlist;

use std::collections::HashSet;

use grammar::{
    EXTENDED_BIGRAMS, EXTENDED_TRIGRAMS, check_retroactive_repair, contextual_grammar_score,
    extended_bigram_boost, extended_trigram_boost,
};
use keyforge_core::{
    AdaptiveHitboxModel, resample_path, score_quantized_template, score_swipe_word,
    should_suppress_autocorrect,
};
use kfd1::Kfd1Reader;
use multilingual::{CORE_FRENCH_WORDS, CORE_SPANISH_WORDS, LanguageCode};
use personal_dict::PersonalDictionary;
use serde::{Deserialize, Serialize};
use wordlist::{CORE_BIGRAMS, CORE_ENGLISH_WORDS};

pub const DICT_MAGIC: [u8; 4] = *b"KFD1";
pub const DICT_HEADER_LEN: usize = 16;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DictError {
    TooShort,
    InvalidMagic,
    UnsupportedVersion(u16),
    TruncatedPayload,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DictHeader {
    pub version: u16,
    pub flags: u16,
    pub entry_count: u32,
    pub payload_bytes: u32,
}

/// Validate a memory-mapped dictionary header and payload bounds without unsafe code.
pub fn validate_dict_slice(bytes: &[u8]) -> Result<DictHeader, DictError> {
    if bytes.len() < DICT_HEADER_LEN {
        return Err(DictError::TooShort);
    }
    let magic = bytes.get(0..4).ok_or(DictError::TooShort)?;
    if magic != DICT_MAGIC {
        return Err(DictError::InvalidMagic);
    }
    let ver_bytes: [u8; 2] = bytes
        .get(4..6)
        .and_then(|s| s.try_into().ok())
        .ok_or(DictError::TooShort)?;
    let version = u16::from_le_bytes(ver_bytes);
    if version != 1 {
        return Err(DictError::UnsupportedVersion(version));
    }
    let flag_bytes: [u8; 2] = bytes
        .get(6..8)
        .and_then(|s| s.try_into().ok())
        .ok_or(DictError::TooShort)?;
    let count_bytes: [u8; 4] = bytes
        .get(8..12)
        .and_then(|s| s.try_into().ok())
        .ok_or(DictError::TooShort)?;
    let payload_bytes_arr: [u8; 4] = bytes
        .get(12..16)
        .and_then(|s| s.try_into().ok())
        .ok_or(DictError::TooShort)?;

    let payload_bytes = u32::from_le_bytes(payload_bytes_arr);
    let expected_total = DICT_HEADER_LEN.saturating_add(payload_bytes as usize);
    if bytes.len() < expected_total {
        return Err(DictError::TruncatedPayload);
    }

    Ok(DictHeader {
        version,
        flags: u16::from_le_bytes(flag_bytes),
        entry_count: u32::from_le_bytes(count_bytes),
        payload_bytes,
    })
}

/// Ranked suggestion returned to Swift for the 3-slot suggestion bar.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SuggestionResponse {
    pub candidates: Vec<String>,
    pub should_autocorrect: bool,
}

/// Bounded Damerau-Levenshtein edit distance (optimal string alignment, returns `None` if > 2).
pub fn edit_distance_max2(a: &str, b: &str) -> Option<u8> {
    let a_chars: Vec<char> = a.chars().collect();
    let b_chars: Vec<char> = b.chars().collect();
    let n = a_chars.len();
    let m = b_chars.len();
    if n.abs_diff(m) > 2 {
        return None;
    }
    let cols = m + 1;
    let mut dp = vec![0u8; (n + 1) * cols];
    for i in 0..=n {
        if let Some(slot) = dp.get_mut(i * cols) {
            *slot = i.min(255) as u8;
        }
    }
    for j in 0..=m {
        if let Some(slot) = dp.get_mut(j) {
            *slot = j.min(255) as u8;
        }
    }
    for i in 1..=n {
        for j in 1..=m {
            let ca = a_chars.get(i - 1).copied();
            let cb = b_chars.get(j - 1).copied();
            let cost: u8 = if ca == cb { 0 } else { 1 };
            let del = dp
                .get((i - 1) * cols + j)
                .copied()
                .unwrap_or(255)
                .saturating_add(1);
            let ins = dp
                .get(i * cols + (j - 1))
                .copied()
                .unwrap_or(255)
                .saturating_add(1);
            let sub = dp
                .get((i - 1) * cols + (j - 1))
                .copied()
                .unwrap_or(255)
                .saturating_add(cost);
            let mut best = del.min(ins).min(sub);
            if i > 1 && j > 1 {
                let ca_prev = a_chars.get(i - 2).copied();
                let cb_prev = b_chars.get(j - 2).copied();
                if ca == cb_prev && ca_prev == cb {
                    let trans = dp
                        .get((i - 2) * cols + (j - 2))
                        .copied()
                        .unwrap_or(255)
                        .saturating_add(1);
                    best = best.min(trans);
                }
            }
            if let Some(slot) = dp.get_mut(i * cols + j) {
                *slot = best;
            }
        }
    }
    let dist = dp.get(n * cols + m).copied().unwrap_or(255);
    if dist <= 2 { Some(dist) } else { None }
}

/// Core offline suggestion and swipe decoding engine combining the base lexicon,
/// Apple `UILexicon` session words, and the extension-private SQLite personal dictionary.
pub struct SuggestionEngine {
    lexicon_words: HashSet<String>,
    enabled_languages: Vec<LanguageCode>,
    adaptive_learning_enabled: bool,
    contextual_grammar_enabled: bool,
    personal_dict: Option<PersonalDictionary>,
}

impl Default for SuggestionEngine {
    fn default() -> Self {
        Self::new()
    }
}

impl SuggestionEngine {
    pub fn new() -> Self {
        Self {
            lexicon_words: HashSet::new(),
            enabled_languages: vec![LanguageCode::English],
            adaptive_learning_enabled: true,
            contextual_grammar_enabled: true,
            personal_dict: None,
        }
    }

    pub fn set_contextual_grammar(&mut self, enabled: bool) {
        self.contextual_grammar_enabled = enabled;
    }

    pub fn contextual_grammar_enabled(&self) -> bool {
        self.contextual_grammar_enabled
    }

    fn is_lexicon_proper_noun(&self, word: &str) -> bool {
        !word.is_empty()
            && self
                .lexicon_words
                .iter()
                .any(|w| w.eq_ignore_ascii_case(word))
    }

    /// Evaluate whether `alt_prev` should retroactively replace `chosen_prev` in `(prev2, word, next_word)`.
    pub fn check_retroactive_repair(
        &self,
        prev2: &str,
        chosen_prev: &str,
        alt_prev: &str,
        next_word: &str,
    ) -> Option<String> {
        if !self.contextual_grammar_enabled {
            return None;
        }
        if let Some(pd) = &self.personal_dict
            && pd.is_replacement_banned(chosen_prev, alt_prev)
        {
            return None;
        }
        let prev2_proper = self.is_lexicon_proper_noun(prev2);
        check_retroactive_repair(prev2, chosen_prev, alt_prev, next_word, prev2_proper)
    }

    pub fn set_adaptive_learning(&mut self, enabled: bool) {
        self.adaptive_learning_enabled = enabled;
    }

    pub fn adaptive_learning_enabled(&self) -> bool {
        self.adaptive_learning_enabled
    }

    pub fn personal_dict_mut(&mut self) -> Option<&mut PersonalDictionary> {
        self.personal_dict.as_mut()
    }

    pub fn set_enabled_languages(&mut self, langs: Vec<LanguageCode>) {
        if langs.is_empty() {
            self.enabled_languages = vec![LanguageCode::English];
        } else {
            self.enabled_languages = langs;
        }
    }

    fn active_wordlists(&self) -> Vec<&'static [(&'static str, u32)]> {
        let mut lists = Vec::with_capacity(self.enabled_languages.len());
        for lang in &self.enabled_languages {
            match lang {
                LanguageCode::English => lists.push(CORE_ENGLISH_WORDS),
                LanguageCode::Spanish => lists.push(CORE_SPANISH_WORDS),
                LanguageCode::French => lists.push(CORE_FRENCH_WORDS),
            }
        }
        lists
    }

    pub fn attach_personal_dict(&mut self, dict: PersonalDictionary) {
        self.personal_dict = Some(dict);
    }

    pub fn personal_dict(&self) -> Option<&PersonalDictionary> {
        self.personal_dict.as_ref()
    }

    pub fn register_lexicon_word(&mut self, word: &str) {
        let trimmed = word.trim();
        if !trimmed.is_empty() && self.lexicon_words.len() < 4096 {
            self.lexicon_words.insert(trimmed.to_string());
        }
    }

    pub fn shrink_to_fit(&mut self) {
        self.lexicon_words.shrink_to_fit();
    }

    fn is_known_valid_word(&self, word: &str, kfd1: Option<&Kfd1Reader<'_>>) -> bool {
        let lower = word.to_ascii_lowercase();
        if let Some(reader) = kfd1
            && reader.lookup_exact(&lower).is_some()
        {
            return true;
        }
        for list in self.active_wordlists() {
            if list.iter().any(|(w, _)| *w == lower) {
                return true;
            }
        }
        if self
            .lexicon_words
            .iter()
            .any(|w| w.eq_ignore_ascii_case(word))
        {
            return true;
        }
        if let Some(pd) = &self.personal_dict
            && pd.contains_word(word)
        {
            return true;
        }
        false
    }

    fn bigram_boost(prev_word: &str, candidate: &str) -> u32 {
        if prev_word.is_empty() {
            return 0;
        }
        let prev_l = prev_word.to_ascii_lowercase();
        let cand_l = candidate.to_ascii_lowercase();
        let base = CORE_BIGRAMS
            .iter()
            .find(|(p, n, _)| *p == prev_l && *n == cand_l)
            .map(|(_, _, b)| *b)
            .unwrap_or(0);
        base.max(extended_bigram_boost(prev_word, candidate))
    }

    /// Generate up to 3 tap/next-word suggestions.
    ///
    /// Guarantees: never auto-replaces a valid dictionary word, a personal-dictionary word,
    /// a `UILexicon` word, a banned replacement, or a URL/email/code token.
    pub fn suggest_tap(
        &self,
        prefix: &str,
        prev_word: &str,
        suppress_autocorrect: bool,
    ) -> SuggestionResponse {
        self.suggest_tap_with_context(prefix, prev_word, "", suppress_autocorrect, None)
    }

    /// Generate up to 3 tap/next-word suggestions using an optional memory-mapped `KFD1` dictionary.
    pub fn suggest_tap_with_dict(
        &self,
        prefix: &str,
        prev_word: &str,
        suppress_autocorrect: bool,
        dict_bytes: Option<&[u8]>,
    ) -> SuggestionResponse {
        self.suggest_tap_with_context(prefix, prev_word, "", suppress_autocorrect, dict_bytes)
    }

    fn canonical_casing(lower: &str) -> Option<&'static str> {
        match lower {
            "ios" => Some("iOS"),
            "iphone" => Some("iPhone"),
            "ipad" => Some("iPad"),
            "ipados" => Some("iPadOS"),
            "macos" => Some("macOS"),
            "watchos" => Some("watchOS"),
            "tvos" => Some("tvOS"),
            "visionos" => Some("visionOS"),
            "imac" => Some("iMac"),
            "icloud" => Some("iCloud"),
            "imessage" => Some("iMessage"),
            "airpods" => Some("AirPods"),
            "facetime" => Some("FaceTime"),
            "xcode" => Some("Xcode"),
            "github" => Some("GitHub"),
            "gitlab" => Some("GitLab"),
            "youtube" => Some("YouTube"),
            "whatsapp" => Some("WhatsApp"),
            "chatgpt" => Some("ChatGPT"),
            "openai" => Some("OpenAI"),
            "linkedin" => Some("LinkedIn"),
            "tiktok" => Some("TikTok"),
            "wifi" => Some("Wi-Fi"),
            "usa" => Some("USA"),
            "pdf" => Some("PDF"),
            "url" => Some("URL"),
            "api" => Some("API"),
            "usb" => Some("USB"),
            "tv" => Some("TV"),
            "ceo" => Some("CEO"),
            "diy" => Some("DIY"),
            "faq" => Some("FAQ"),
            "gps" => Some("GPS"),
            "hdmi" => Some("HDMI"),
            "html" => Some("HTML"),
            "http" => Some("HTTP"),
            "https" => Some("HTTPS"),
            "json" => Some("JSON"),
            "sql" => Some("SQL"),
            "ssh" => Some("SSH"),
            "vpn" => Some("VPN"),
            _ => None,
        }
    }

    fn contraction_suggestion(lower: &str) -> Option<&'static str> {
        match lower {
            "i" => Some("I"),
            "im" => Some("I'm"),
            "ive" => Some("I've"),
            "dont" => Some("don't"),
            "cant" => Some("can't"),
            "wont" => Some("won't"),
            "didnt" => Some("didn't"),
            "doesnt" => Some("doesn't"),
            "isnt" => Some("isn't"),
            "arent" => Some("aren't"),
            "wasnt" => Some("wasn't"),
            "werent" => Some("weren't"),
            "havent" => Some("haven't"),
            "hasnt" => Some("hasn't"),
            "hadnt" => Some("hadn't"),
            "wouldnt" => Some("wouldn't"),
            "couldnt" => Some("couldn't"),
            "shouldnt" => Some("shouldn't"),
            "thats" => Some("that's"),
            "whats" => Some("what's"),
            "theres" => Some("there's"),
            "youre" => Some("you're"),
            "youve" => Some("you've"),
            "youll" => Some("you'll"),
            "theyre" => Some("they're"),
            "theyve" => Some("they've"),
            "weve" => Some("we've"),
            _ => None,
        }
    }

    /// Generate up to 3 tap/next-word suggestions with 2-word context `(prev2_word, prev_word)`.
    pub fn suggest_tap_with_context(
        &self,
        prefix: &str,
        prev_word: &str,
        prev2_word: &str,
        suppress_autocorrect: bool,
        dict_bytes: Option<&[u8]>,
    ) -> SuggestionResponse {
        let kfd1 = dict_bytes.and_then(|b| Kfd1Reader::from_bytes(b).ok());
        let prev_proper = self.is_lexicon_proper_noun(prev_word);
        if prefix.is_empty() {
            let mut candidates: Vec<String> = Vec::with_capacity(3);
            // 1. Learned personal bigrams first when adaptive learning is enabled.
            if self.adaptive_learning_enabled
                && let Some(pd) = &self.personal_dict
            {
                for (w, _) in pd.user_next_words(prev_word, 3) {
                    if !candidates.iter().any(|c| c.eq_ignore_ascii_case(&w)) {
                        candidates.push(w);
                    }
                }
            }
            // 2. Matching trigrams when contextual grammar is enabled.
            if self.contextual_grammar_enabled && !prev2_word.is_empty() {
                let mut tri: Vec<(&str, u32)> = EXTENDED_TRIGRAMS
                    .iter()
                    .filter(|(p2, p1, _, _)| {
                        p2.eq_ignore_ascii_case(prev2_word) && p1.eq_ignore_ascii_case(prev_word)
                    })
                    .map(|(_, _, n, b)| (*n, *b))
                    .collect();
                tri.sort_by_key(|a| std::cmp::Reverse(a.1));
                for (w, _) in tri {
                    if candidates.len() >= 3 {
                        break;
                    }
                    if !candidates.iter().any(|c| c.eq_ignore_ascii_case(w)) {
                        candidates.push(w.to_string());
                    }
                }
            }
            // 3. Fill remaining slots from built-in + extended bigrams.
            let mut next_words: Vec<(&str, u32)> = CORE_BIGRAMS
                .iter()
                .chain(EXTENDED_BIGRAMS.iter())
                .filter(|(p, _, _)| p.eq_ignore_ascii_case(prev_word))
                .map(|(_, n, b)| (*n, *b))
                .collect();
            next_words.sort_by_key(|a| std::cmp::Reverse(a.1));
            for (w, _) in next_words {
                if candidates.len() >= 3 {
                    break;
                }
                if !candidates.iter().any(|c| c.eq_ignore_ascii_case(w)) {
                    candidates.push(w.to_string());
                }
            }
            if candidates.is_empty() {
                candidates = vec!["the".into(), "I".into(), "to".into()];
            }
            return SuggestionResponse {
                candidates,
                should_autocorrect: false,
            };
        }

        if suppress_autocorrect || should_suppress_autocorrect(prefix) {
            return SuggestionResponse {
                candidates: vec![prefix.to_string()],
                should_autocorrect: false,
            };
        }

        let lower = prefix.to_ascii_lowercase();
        let banned = self
            .personal_dict
            .as_ref()
            .map(|pd| pd.banned_replacements_for(prefix))
            .unwrap_or_default();

        let user_allowed = self
            .personal_dict
            .as_ref()
            .is_some_and(|pd| pd.contains_word(prefix));

        // Fast-path apostrophe-free contractions ("dont" -> "don't", "im" -> "I'm", "i" -> "I").
        if !user_allowed
            && let Some(contracted) = Self::contraction_suggestion(&lower)
            && !banned.contains(&contracted.to_ascii_lowercase())
            && prefix != contracted
        {
            return SuggestionResponse {
                candidates: vec![contracted.to_string(), prefix.to_string()],
                should_autocorrect: true,
            };
        }

        // Fast-path canonical brand/tech/acronym casing ("ios" -> "iOS", "iphone" -> "iPhone").
        if !user_allowed
            && let Some(canonical) = Self::canonical_casing(&lower)
            && !banned.contains(&canonical.to_ascii_lowercase())
            && prefix != canonical
        {
            return SuggestionResponse {
                candidates: vec![canonical.to_string(), prefix.to_string()],
                should_autocorrect: true,
            };
        }

        let exact_valid = self.is_known_valid_word(prefix, kfd1.as_ref());
        let mut scored: Vec<(String, i64)> = Vec::new();

        // 1. Personal dictionary prefix matches (only boosted when adaptive learning is enabled).
        if self.adaptive_learning_enabled
            && let Some(pd) = &self.personal_dict
        {
            for (w, freq) in pd.prefix_matches(prefix, 6) {
                let boost = i64::from(freq) * 40 + i64::from(Self::bigram_boost(prev_word, &w)) * 5;
                scored.push((w, 12_000 + boost));
            }
        }

        // 2. UILexicon matches.
        for w in &self.lexicon_words {
            if w.to_ascii_lowercase().starts_with(&lower) {
                scored.push((w.clone(), 11_000));
            }
        }

        // 3. Base lexicon + memory-mapped KFD1 prefix and edit-distance <= 2 matches.

        if let Some(reader) = &kfd1 {
            // 3a. Exact and prefix matches via O(log N) binary search.
            let mut prefix_hits = 0usize;
            reader.for_each_prefix(&lower, |word, freq| {
                if banned.contains(word) || prefix_hits >= 24 {
                    return;
                }
                prefix_hits += 1;
                let bg = i64::from(Self::bigram_boost(prev_word, word)) * 12;
                if word == lower {
                    scored.push((word.to_string(), 20_000 + i64::from(freq) + bg));
                } else {
                    scored.push((word.to_string(), 10_000 + i64::from(freq) + bg));
                }
            });

            // 3b. Typo correction only when `prefix` is not already an exact valid word.
            if !exact_valid && lower.len() >= 2 {
                let mut start_buckets: Vec<char> = Vec::with_capacity(4);
                let mut chars = lower.chars();
                if let Some(c0) = chars.next() {
                    start_buckets.push(c0);
                }
                if let Some(c1) = chars.next()
                    && !start_buckets.contains(&c1)
                {
                    start_buckets.push(c1);
                }
                let mut buf = [0u8; 4];
                for ch in start_buckets {
                    let s = ch.encode_utf8(&mut buf);
                    reader.for_each_prefix(s, |word, freq| {
                        if freq < 200
                            || banned.contains(word)
                            || word.len().abs_diff(lower.len()) > 2
                        {
                            return;
                        }
                        if let Some(dist) = edit_distance_max2(&lower, word) {
                            let bg = i64::from(Self::bigram_boost(prev_word, word)) * 12;
                            let penalty = i64::from(dist) * 12_000;
                            scored
                                .push((word.to_string(), 19_000 - penalty + i64::from(freq) + bg));
                        }
                    });
                }
            }
        }

        for list in self.active_wordlists() {
            for &(word, freq) in list {
                if banned.contains(word) {
                    continue;
                }
                let bg = i64::from(Self::bigram_boost(prev_word, word)) * 12;
                if word == lower {
                    scored.push((word.to_string(), 20_000 + i64::from(freq) + bg));
                } else if word.starts_with(&lower) {
                    scored.push((word.to_string(), 10_000 + i64::from(freq) + bg));
                } else if !exact_valid && let Some(dist) = edit_distance_max2(&lower, word) {
                    let penalty = i64::from(dist) * 12_000;
                    scored.push((word.to_string(), 19_000 - penalty + i64::from(freq) + bg));
                }
            }
        }

        // Apply contextual grammar adjustment across all tap candidates when enabled.
        if self.contextual_grammar_enabled && !prev_word.is_empty() {
            for (cand, score) in &mut scored {
                let gram = contextual_grammar_score(prev2_word, prev_word, cand, prev_proper);
                let tg = i64::from(extended_trigram_boost(prev2_word, prev_word, cand)) * 10;
                *score += (gram * 18_000.0) as i64 + tg;
            }
        }

        scored.sort_by_key(|a| std::cmp::Reverse(a.1));

        let mut deduped: Vec<String> = Vec::with_capacity(3);
        for (w, _) in scored {
            if !deduped
                .iter()
                .any(|existing| existing.eq_ignore_ascii_case(&w))
            {
                deduped.push(w);
                if deduped.len() == 3 {
                    break;
                }
            }
        }

        let should_autocorrect = if exact_valid {
            false
        } else if let Some(top) = deduped.first() {
            !top.eq_ignore_ascii_case(prefix) && edit_distance_max2(&lower, top).is_some()
        } else {
            false
        };

        if deduped.is_empty() {
            deduped.push(prefix.to_string());
        }

        SuggestionResponse {
            candidates: deduped,
            should_autocorrect,
        }
    }

    /// Decode a normalized swipe gesture into up to 3 ranked word candidates.
    pub fn decode_swipe(
        &self,
        model: &AdaptiveHitboxModel,
        points: &[(f32, f32)],
        prev_word: &str,
    ) -> SuggestionResponse {
        self.decode_swipe_with_context(model, points, prev_word, "", None)
    }

    /// Decode a normalized swipe gesture across the optional 45k-word `KFD1` dictionary,
    /// `UILexicon`, and personal dictionary in < 3 ms.
    pub fn decode_swipe_with_dict(
        &self,
        model: &AdaptiveHitboxModel,
        points: &[(f32, f32)],
        prev_word: &str,
        dict_bytes: Option<&[u8]>,
    ) -> SuggestionResponse {
        self.decode_swipe_with_context(model, points, prev_word, "", dict_bytes)
    }

    /// Decode a normalized swipe gesture with 2-word contextual grammar reranking.
    pub fn decode_swipe_with_context(
        &self,
        model: &AdaptiveHitboxModel,
        points: &[(f32, f32)],
        prev_word: &str,
        prev2_word: &str,
        dict_bytes: Option<&[u8]>,
    ) -> SuggestionResponse {
        let sampled = resample_path(points, 32);
        if sampled.len() < 2 {
            return SuggestionResponse {
                candidates: Vec::new(),
                should_autocorrect: false,
            };
        }
        let prev_proper = self.is_lexicon_proper_noun(prev_word);

        let mut scored: Vec<(String, f32)> = Vec::new();
        if let (Some(bytes), Some(&(sx, sy)), Some(&(ex, ey))) =
            (dict_bytes, sampled.first(), sampled.last())
            && let Ok(reader) = Kfd1Reader::from_bytes(bytes)
        {
            let start_keys = model.resolve_tap_top_k(sx, sy, 3);
            let end_keys = model.resolve_tap_top_k(ex, ey, 4);
            let end_chars: Vec<char> = end_keys
                .iter()
                .filter_map(|k| char::from_u32(k.codepoint))
                .collect();
            let mut buf = [0u8; 4];
            for sk in start_keys {
                let Some(start_ch) = char::from_u32(sk.codepoint) else {
                    continue;
                };
                let s = start_ch.encode_utf8(&mut buf);
                reader.for_each_prefix(s, |word, freq| {
                    if freq < 200 || word.len() < 2 {
                        return;
                    }
                    let Some(last_ch) = word.chars().last() else {
                        return;
                    };
                    if !end_chars.contains(&last_ch) {
                        return;
                    }
                    if let Some(geo) = score_swipe_word(model, &sampled, word) {
                        let freq_bonus = (freq.min(10_000) as f32 / 10_000.0) * 0.11;
                        let bg_bonus = (Self::bigram_boost(prev_word, word) as f32 / 500.0) * 0.08;
                        scored.push((word.to_string(), geo - freq_bonus - bg_bonus));
                    }
                });
            }
        }

        for list in self.active_wordlists() {
            for &(word, freq) in list {
                if word.len() < 2 {
                    continue;
                }
                if let Some(geo) = score_swipe_word(model, &sampled, word) {
                    let freq_bonus = (freq as f32 / 10_000.0) * 0.06;
                    let bg_bonus = (Self::bigram_boost(prev_word, word) as f32 / 500.0) * 0.08;
                    scored.push((word.to_string(), geo - freq_bonus - bg_bonus));
                }
            }
        }
        // Score Apple UILexicon words (contacts/names like "Josh") in swipe decoding.
        for word in &self.lexicon_words {
            if word.len() < 2 {
                continue;
            }
            if let Some(geo) = score_swipe_word(model, &sampled, word) {
                scored.push((word.clone(), geo - 0.04));
            }
        }
        // Score extension-private personal dictionary words + personal swipe templates when enabled.
        if self.adaptive_learning_enabled
            && let Some(pd) = &self.personal_dict
        {
            let user_next = pd.user_next_words(prev_word, 6);
            for (word, freq) in pd.all_words() {
                if word.len() < 2 {
                    continue;
                }
                if let Some(geo) = score_swipe_word(model, &sampled, &word) {
                    let bonus = ((freq.min(50) as f32) / 50.0) * 0.05;
                    let bigram_bonus =
                        if user_next.iter().any(|(w, _)| w.eq_ignore_ascii_case(&word)) {
                            0.06
                        } else {
                            0.0
                        };
                    scored.push((word, geo - bonus - bigram_bonus));
                }
            }

            let sampled_16 = resample_path(points, 16);
            let templates = pd.all_swipe_templates();
            for rec in &templates {
                if rec.template.len() == 32
                    && let Some(tmpl_dist) = score_quantized_template(&sampled_16, &rec.template)
                    && tmpl_dist < 0.15
                {
                    let freq_bonus = ((rec.frequency.min(20) as f32) / 20.0) * 0.05;
                    let rej_penalty = (rec.reject_count.min(5) as f32) * 0.03;
                    scored.push((
                        rec.word.clone(),
                        tmpl_dist * 0.85 - freq_bonus + rej_penalty,
                    ));
                }
            }
            // Apply mild rejection penalty against any previously rejected swipe candidate.
            for (cand, score) in &mut scored {
                if let Some(rec) = templates
                    .iter()
                    .find(|t| t.reject_count > 0 && t.word.eq_ignore_ascii_case(cand))
                {
                    *score += (rec.reject_count.min(5) as f32) * 0.03;
                }
            }
        }

        // Apply Phase 8 contextual grammar and trigram reranking across all swipe candidates.
        if self.contextual_grammar_enabled && !prev_word.is_empty() {
            for (cand, score) in &mut scored {
                let gram = contextual_grammar_score(prev2_word, prev_word, cand, prev_proper);
                *score -= gram;
            }
        }

        scored.sort_by(|a, b| a.1.total_cmp(&b.1));
        let mut candidates: Vec<String> = Vec::with_capacity(3);
        for (w, _) in scored {
            let display = Self::canonical_casing(&w.to_ascii_lowercase())
                .map(str::to_string)
                .unwrap_or(w);
            if !candidates.iter().any(|c| c.eq_ignore_ascii_case(&display)) {
                candidates.push(display);
                if candidates.len() == 3 {
                    break;
                }
            }
        }
        let has_hit = !candidates.is_empty();
        SuggestionResponse {
            candidates,
            should_autocorrect: has_hit,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use keyforge_core::{quantize_swipe_template, word_ideal_path};
    use std::time::Instant;

    #[test]
    fn validates_well_formed_header() {
        let mut buf = Vec::new();
        buf.extend_from_slice(&DICT_MAGIC);
        buf.extend_from_slice(&1u16.to_le_bytes());
        buf.extend_from_slice(&0u16.to_le_bytes());
        buf.extend_from_slice(&42u32.to_le_bytes());
        buf.extend_from_slice(&4u32.to_le_bytes());
        buf.extend_from_slice(b"test");

        let hdr = validate_dict_slice(&buf).expect("valid header");
        assert_eq!(hdr.version, 1);
        assert_eq!(hdr.entry_count, 42);
        assert_eq!(hdr.payload_bytes, 4);
    }

    #[test]
    fn rejects_truncated_payload() {
        let mut buf = Vec::new();
        buf.extend_from_slice(&DICT_MAGIC);
        buf.extend_from_slice(&1u16.to_le_bytes());
        buf.extend_from_slice(&0u16.to_le_bytes());
        buf.extend_from_slice(&1u32.to_le_bytes());
        buf.extend_from_slice(&100u32.to_le_bytes());
        assert_eq!(validate_dict_slice(&buf), Err(DictError::TruncatedPayload));
    }

    #[test]
    fn phase1_typing_quality_and_latency_benchmark() {
        let mut engine = SuggestionEngine::new();
        let pd = PersonalDictionary::open_in_memory().expect("pd");
        pd.always_allow_word("sigmamini").expect("allow");
        pd.ban_replacement("teh", "tea").expect("ban");
        engine.attach_personal_dict(pd);
        engine.register_lexicon_word("Sutcliff");

        // 1. Tap correction precision: common typos correct cleanly.
        let t0 = Instant::now();
        let r1 = engine.suggest_tap("teh", "", false);
        let tap_us = t0.elapsed().as_micros();
        assert_eq!(r1.candidates.first().map(String::as_str), Some("the"));
        assert!(r1.should_autocorrect);
        assert!(tap_us < 2_000, "tap suggestion exceeded 2 ms: {tap_us}us");

        let r2 = engine.suggest_tap("helo", "", false);
        assert_eq!(r2.candidates.first().map(String::as_str), Some("hello"));
        assert!(r2.should_autocorrect);

        // 2. Zero unwanted replacements on valid words, personal words, lexicon, and code/URLs.
        assert!(
            !engine
                .suggest_tap("sigmamini", "", false)
                .should_autocorrect
        );
        assert!(!engine.suggest_tap("Sutcliff", "", false).should_autocorrect);
        assert!(!engine.suggest_tap("foo_bar", "", false).should_autocorrect);
        assert!(
            !engine
                .suggest_tap("localhost:8080", "", false)
                .should_autocorrect
        );
        assert!(!engine.suggest_tap("book", "", false).should_autocorrect);

        // 3. Swipe accuracy + bigram tie-breaking + latency < 15 ms.
        let model = AdaptiveHitboxModel::qwerty_default();
        for target in ["hello", "world", "keyboard", "book", "tomorrow"] {
            let path = word_ideal_path(&model, target);
            let s0 = Instant::now();
            let decoded = engine.decode_swipe(&model, &path, "");
            let swipe_us = s0.elapsed().as_micros();
            assert_eq!(
                decoded.candidates.first().map(String::as_str),
                Some(target),
                "swipe failed for {target}: {:?}",
                decoded.candidates
            );
            assert!(
                swipe_us < 15_000,
                "swipe decode exceeded 15 ms for {target}: {swipe_us}us"
            );
        }
        // 4. Simultaneous multilingual scoring without layout switching.
        engine.set_enabled_languages(vec![
            LanguageCode::English,
            LanguageCode::Spanish,
            LanguageCode::French,
        ]);
        assert!(!engine.suggest_tap("gracias", "", false).should_autocorrect);
        assert!(!engine.suggest_tap("bonjour", "", false).should_autocorrect);
        let es_fix = engine.suggest_tap("gracas", "", false);
        assert_eq!(
            es_fix.candidates.first().map(String::as_str),
            Some("gracias")
        );
    }

    #[test]
    fn kfd1_45k_dict_never_autocorrects_is_and_swipes_josh() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../ios/KeyForgeKeyboard/Resources/en_core.kfd1");
        let bytes = std::fs::read(&path).expect("en_core.kfd1 exists");
        let engine = SuggestionEngine::new();
        let r_is = engine.suggest_tap_with_dict("is", "", false, Some(&bytes));
        assert!(
            !r_is.should_autocorrect,
            "is must never autocorrect: {r_is:?}"
        );
        assert_eq!(r_is.candidates.first().map(String::as_str), Some("is"));

        let model = AdaptiveHitboxModel::qwerty_default();
        let josh_path = word_ideal_path(&model, "josh");
        let decoded = engine.decode_swipe_with_dict(&model, &josh_path, "", Some(&bytes));
        assert_eq!(
            decoded.candidates.first().map(String::as_str),
            Some("josh"),
            "josh swipe candidates: {:?}",
            decoded.candidates
        );
    }

    #[test]
    fn adaptive_learning_bigrams_swipe_templates_and_opt_out() {
        let mut engine = SuggestionEngine::new();
        let pd = PersonalDictionary::open_in_memory().expect("pd");
        pd.record_bigram("check", "sigmamini", 2000).expect("bg");

        let model = AdaptiveHitboxModel::qwerty_default();
        let custom_path = vec![(0.15, 0.50), (0.35, 0.25), (0.65, 0.50), (0.85, 0.80)];
        let quantized = quantize_swipe_template(&custom_path).expect("quantize");
        pd.record_swipe_template("sigmamini", &quantized, 2000)
            .expect("tmpl");
        engine.attach_personal_dict(pd);

        // Adaptive ON: personal bigram and personal swipe template win.
        engine.set_adaptive_learning(true);
        let next = engine.suggest_tap("", "check", false);
        assert_eq!(
            next.candidates.first().map(String::as_str),
            Some("sigmamini")
        );

        let swiped = engine.decode_swipe(&model, &custom_path, "");
        assert_eq!(
            swiped.candidates.first().map(String::as_str),
            Some("sigmamini")
        );

        // Adaptive OFF: personal habits are suppressed.
        engine.set_adaptive_learning(false);
        let next_off = engine.suggest_tap("", "check", false);
        assert_ne!(
            next_off.candidates.first().map(String::as_str),
            Some("sigmamini")
        );
        let swiped_off = engine.decode_swipe(&model, &custom_path, "");
        assert_ne!(
            swiped_off.candidates.first().map(String::as_str),
            Some("sigmamini")
        );
    }

    #[test]
    fn phase8_common_sense_contextual_swipe_benchmark() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../ios/KeyForgeKeyboard/Resources/en_core.kfd1");
        let bytes = std::fs::read(&path).expect("en_core.kfd1 exists");
        let mut engine = SuggestionEngine::new();
        engine.register_lexicon_word("Josh");
        let model = AdaptiveHitboxModel::qwerty_default();

        // 1. Ambiguous swipe between `u` and `i` -> `s`:
        // After "Josh", grammar must pick "is" (not "us").
        let u_pos = model.key_center('u').expect("u");
        let i_pos = model.key_center('i').expect("i");
        let s_pos = model.key_center('s').expect("s");
        // Biased slightly toward `u` (60% u, 40% i) to simulate sloppy thumb start!
        let ambiguous_u_i = (u_pos.0 * 0.6 + i_pos.0 * 0.4, u_pos.1 * 0.6 + i_pos.1 * 0.4);
        let swipe_path = vec![ambiguous_u_i, s_pos];

        let after_josh =
            engine.decode_swipe_with_context(&model, &swipe_path, "Josh", "", Some(&bytes));
        assert_eq!(
            after_josh.candidates.first().map(String::as_str),
            Some("is"),
            "Expected 'is' after 'Josh', got {:?}",
            after_josh.candidates
        );

        // 2. Same ambiguous swipe biased slightly toward `i` after "tell" / "with" / "for" -> "us".
        let biased_i = (u_pos.0 * 0.4 + i_pos.0 * 0.6, u_pos.1 * 0.4 + i_pos.1 * 0.6);
        let swipe_us = vec![biased_i, s_pos];
        for ctx in ["tell", "with", "for"] {
            let res = engine.decode_swipe_with_context(&model, &swipe_us, ctx, "", Some(&bytes));
            assert_eq!(
                res.candidates.first().map(String::as_str),
                Some("us"),
                "Expected 'us' after '{ctx}', got {:?}",
                res.candidates
            );
        }

        // 3. Subject-verb agreement and infinitive `to`.
        let are_path = word_ideal_path(&model, "are");
        assert_eq!(
            engine
                .decode_swipe_with_context(&model, &are_path, "they", "", Some(&bytes))
                .candidates
                .first()
                .map(String::as_str),
            Some("are")
        );
        let go_path = word_ideal_path(&model, "go");
        assert_eq!(
            engine
                .decode_swipe_with_context(&model, &go_path, "to", "want", Some(&bytes))
                .candidates
                .first()
                .map(String::as_str),
            Some("go")
        );

        // 4. Regression: "Josh is a cool dude" with a stored personal swipe template for "is"
        // must never let the "is" template hijack swiping "dude".
        let pd = PersonalDictionary::open_in_memory().expect("pd");
        let is_tmpl = quantize_swipe_template(&swipe_path).expect("is tmpl");
        pd.record_swipe_template("is", &is_tmpl, 3000)
            .expect("save is tmpl");
        engine.attach_personal_dict(pd);
        let dude_path = word_ideal_path(&model, "dude");
        let after_cool =
            engine.decode_swipe_with_context(&model, &dude_path, "cool", "a", Some(&bytes));
        assert_eq!(
            after_cool.candidates.first().map(String::as_str),
            Some("dude"),
            "Expected 'dude' after 'a cool', got {:?}",
            after_cool.candidates
        );

        // 5. Guarded retroactive repair: "Josh us a" -> repairs "us" to "is".
        assert_eq!(
            engine
                .check_retroactive_repair("Josh", "us", "is", "a")
                .as_deref(),
            Some("is")
        );
        // Opt-out disables retroactive repair cleanly.
        engine.set_contextual_grammar(false);
        assert_eq!(
            engine.check_retroactive_repair("Josh", "us", "is", "a"),
            None
        );

        // 6. Apostrophe-free contractions and standalone "i" -> "I".
        let c1 = engine.suggest_tap("dont", "", false);
        assert_eq!(c1.candidates.first().map(String::as_str), Some("don't"));
        assert!(c1.should_autocorrect);
        let c2 = engine.suggest_tap("im", "", false);
        assert_eq!(c2.candidates.first().map(String::as_str), Some("I'm"));
        assert!(c2.should_autocorrect);
        let c3 = engine.suggest_tap("i", "", false);
        assert_eq!(c3.candidates.first().map(String::as_str), Some("I"));
        assert!(c3.should_autocorrect);

        // 7. Canonical brand/tech/acronym casing ("ios" -> "iOS", "iphone" -> "iPhone").
        let c4 = engine.suggest_tap("ios", "", false);
        assert_eq!(c4.candidates.first().map(String::as_str), Some("iOS"));
        assert!(c4.should_autocorrect);
        let c5 = engine.suggest_tap("iphone", "", false);
        assert_eq!(c5.candidates.first().map(String::as_str), Some("iPhone"));
        assert!(c5.should_autocorrect);

        // 8. Sprint A pre-mortem regressions: never delete trailing period, never hijack "id"/"lets"/"yo",
        //    and never rewrite "Bring us the" to "Bring is the".
        let p1 = engine.suggest_tap_with_context("hello.", "", "", false, Some(&bytes));
        assert!(
            !p1.should_autocorrect,
            "hello. must not autocorrect: {:?}",
            p1
        );
        let p2 = engine.suggest_tap_with_context("id", "", "", false, Some(&bytes));
        assert!(
            !p2.should_autocorrect,
            "id must not hijack to I'd: {:?}",
            p2
        );
        let p3 = engine.suggest_tap_with_context("lets", "", "", false, Some(&bytes));
        assert!(
            !p3.should_autocorrect,
            "lets must not hijack to let's: {:?}",
            p3
        );
        let p4 = engine.suggest_tap_with_context("yo", "", "", false, Some(&bytes));
        assert!(!p4.should_autocorrect, "yo must not autocorrect: {:?}", p4);
        assert_eq!(
            engine.check_retroactive_repair("Bring", "us", "is", "the"),
            None,
            "Sentence-initial transitive verb 'Bring us the' must not rewrite to 'is'"
        );
    }
}
