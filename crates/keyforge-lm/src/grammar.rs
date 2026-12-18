#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Offline zero-allocation contextual grammar, part-of-speech transition scorer,
//! expanded English bigram/trigram glue, and guarded retroactive 2-word repair.

/// Lightweight syntactic role used to break close geometric swipe/tap ties.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WordRole {
    ProperNounOrSingularSubject,
    PluralOrFirstSecondSubject,
    SingularVerb,
    PluralOrBaseVerb,
    ModalVerb,
    ObjectPronoun,
    Preposition,
    InfinitiveTo,
    Determiner,
    TransitiveVerb,
    Other,
}

/// Classify a token into its primary syntactic role without heap allocations.
pub fn classify_role(word: &str, is_known_proper_noun: bool) -> WordRole {
    let trimmed = word.trim();
    if trimmed.is_empty() {
        return WordRole::Other;
    }
    let lower = trimmed.to_ascii_lowercase();
    match lower.as_str() {
        "he" | "she" | "it" | "that" | "this" | "who" | "what" | "everyone" | "someone"
        | "nobody" | "nothing" | "everything" => WordRole::ProperNounOrSingularSubject,
        "i" | "you" | "we" | "they" | "these" | "those" => WordRole::PluralOrFirstSecondSubject,
        "is" | "was" | "has" | "does" | "goes" | "makes" | "says" | "looks" | "feels" | "seems"
        | "wants" | "needs" | "works" | "isn't" | "wasn't" | "doesn't" | "hasn't" => {
            WordRole::SingularVerb
        }
        "are" | "were" | "have" | "do" | "go" | "be" | "make" | "get" | "see" | "know" | "come"
        | "think" | "look" | "want" | "use" | "work" | "try" | "need" | "feel" | "leave"
        | "put" | "aren't" | "weren't" | "don't" | "haven't" => WordRole::PluralOrBaseVerb,
        "tell" | "give" | "let" | "help" | "join" | "ask" | "call" | "show" | "send" | "text"
        | "email" | "meet" | "thank" | "watch" | "find" | "told" | "gave" | "asked" | "called"
        | "bring" | "remind" | "follow" | "message" | "trust" | "buy" | "drive" | "ping"
        | "pass" | "hand" | "owe" | "pay" | "save" | "keep" | "hear" | "hold" | "lead" | "pick"
        | "push" | "pull" | "read" | "teach" | "visit" | "warn" | "wish" | "write" => {
            WordRole::TransitiveVerb
        }
        "will" | "can" | "would" | "could" | "should" | "might" | "must" | "won't" | "can't"
        | "wouldn't" | "couldn't" | "shouldn't" => WordRole::ModalVerb,
        "us" | "me" | "him" | "them" => WordRole::ObjectPronoun,
        "to" => WordRole::InfinitiveTo,
        "in" | "on" | "for" | "of" | "at" | "with" | "from" | "by" | "about" | "into" | "over"
        | "after" | "before" | "under" | "between" | "without" | "through" => WordRole::Preposition,
        "a" | "an" | "the" | "my" | "your" | "his" | "her" | "our" | "their" | "some" | "any"
        | "every" | "each" | "no" => WordRole::Determiner,
        _ => {
            if is_known_proper_noun {
                WordRole::ProperNounOrSingularSubject
            } else {
                // Capitalized non-plural token (e.g. "Josh", "Apple", "Monday") acts as a proper noun.
                // Skip plural-looking words ending in 's' (unless "-ss") so "Friends" / "Users" stay neutral.
                let first_upper = trimmed
                    .chars()
                    .next()
                    .is_some_and(|c| c.is_ascii_uppercase());
                let rest_lower = trimmed.chars().skip(1).any(|c| c.is_ascii_lowercase());
                let looks_plural = lower.ends_with('s') && !lower.ends_with("ss");
                if first_upper && rest_lower && !looks_plural {
                    WordRole::ProperNounOrSingularSubject
                } else {
                    WordRole::Other
                }
            }
        }
    }
}

/// Expanded English bigrams covering everyday sentence glue and confusable pairs.
pub const EXTENDED_BIGRAMS: &[(&str, &str, u32)] = &[
    ("is", "a", 650),
    ("is", "the", 640),
    ("is", "not", 620),
    ("is", "it", 580),
    ("is", "that", 560),
    ("is", "this", 550),
    ("is", "going", 540),
    ("is", "so", 530),
    ("is", "good", 520),
    ("is", "great", 510),
    ("is", "here", 500),
    ("is", "ready", 500),
    ("was", "a", 600),
    ("was", "the", 580),
    ("was", "not", 560),
    ("was", "just", 540),
    ("are", "you", 640),
    ("are", "we", 560),
    ("are", "the", 540),
    ("are", "not", 530),
    ("are", "going", 520),
    ("he", "is", 660),
    ("he", "was", 620),
    ("he", "has", 560),
    ("she", "is", 660),
    ("she", "was", 620),
    ("she", "has", 560),
    ("it", "is", 680),
    ("it", "was", 640),
    ("it", "will", 560),
    ("it", "can", 540),
    ("that", "is", 660),
    ("that", "was", 620),
    ("this", "is", 680),
    ("this", "was", 600),
    ("what", "is", 660),
    ("who", "is", 640),
    ("there", "is", 670),
    ("there", "are", 650),
    ("there", "was", 600),
    ("they", "are", 660),
    ("they", "were", 610),
    ("they", "have", 580),
    ("we", "are", 660),
    ("we", "were", 600),
    ("we", "have", 590),
    ("we", "will", 560),
    ("we", "can", 560),
    ("you", "are", 680),
    ("you", "have", 610),
    ("you", "can", 600),
    ("you", "will", 580),
    ("you", "know", 590),
    ("you", "want", 570),
    ("i", "am", 680),
    ("i", "have", 640),
    ("i", "will", 620),
    ("i", "can", 620),
    ("i", "think", 610),
    ("i", "know", 600),
    ("i", "want", 600),
    ("i", "need", 590),
    ("i", "was", 620),
    ("i", "don't", 630),
    ("for", "us", 650),
    ("with", "us", 650),
    ("tell", "us", 660),
    ("let", "us", 640),
    ("give", "us", 630),
    ("join", "us", 620),
    ("help", "us", 620),
    ("to", "us", 580),
    ("for", "me", 620),
    ("with", "me", 620),
    ("tell", "me", 650),
    ("let", "me", 650),
    ("give", "me", 640),
    ("help", "me", 620),
    ("to", "be", 650),
    ("to", "go", 640),
    ("to", "do", 630),
    ("to", "get", 620),
    ("to", "see", 620),
    ("to", "make", 610),
    ("to", "have", 600),
    ("to", "work", 590),
    ("to", "know", 580),
    ("to", "check", 570),
    ("out", "of", 640),
    ("one", "of", 640),
    ("all", "of", 620),
    ("most", "of", 600),
    ("some", "of", 600),
    ("kind", "of", 610),
    ("sort", "of", 590),
    ("if", "you", 650),
    ("if", "it", 620),
    ("if", "we", 610),
    ("if", "they", 590),
    ("if", "that", 580),
    ("in", "a", 600),
    ("in", "my", 590),
    ("on", "my", 610),
    ("on", "a", 580),
    ("on", "it", 620),
    ("do", "it", 630),
    ("did", "it", 600),
    ("got", "it", 630),
    ("get", "it", 610),
    ("make", "it", 600),
    ("it's", "a", 650),
    ("it's", "not", 640),
    ("it's", "going", 600),
    ("it's", "good", 590),
    ("you're", "right", 620),
    ("you're", "welcome", 620),
    ("we'll", "see", 620),
    ("we'll", "be", 610),
    ("as", "well", 640),
    ("doing", "well", 610),
    ("your", "phone", 590),
    ("your", "home", 570),
    ("your", "time", 580),
    ("their", "own", 600),
    ("their", "home", 570),
    ("its", "own", 600),
    ("any", "time", 610),
    ("you", "and", 590),
    ("me", "and", 580),
];

/// High-frequency 3-word English trigrams `(prev2, prev, next, boost)`.
pub const EXTENDED_TRIGRAMS: &[(&str, &str, &str, u32)] = &[
    ("on", "my", "way", 750),
    ("in", "the", "morning", 700),
    ("in", "the", "office", 650),
    ("want", "to", "go", 720),
    ("want", "to", "see", 700),
    ("want", "to", "know", 680),
    ("going", "to", "be", 720),
    ("going", "to", "go", 680),
    ("have", "to", "go", 700),
    ("need", "to", "go", 700),
    ("need", "to", "check", 680),
    ("let", "me", "know", 760),
    ("let", "us", "know", 740),
    ("sounds", "good", "to", 680),
    ("good", "to", "me", 700),
    ("for", "the", "first", 660),
    ("at", "the", "office", 650),
    ("out", "of", "the", 680),
    ("one", "of", "the", 700),
    ("this", "is", "a", 720),
    ("this", "is", "the", 700),
    ("that", "is", "a", 720),
    ("that", "is", "the", 700),
    ("he", "is", "a", 720),
    ("she", "is", "a", 720),
    ("it", "is", "a", 720),
    ("there", "is", "a", 720),
    ("if", "you", "want", 700),
    ("if", "you", "need", 700),
    ("if", "you", "can", 700),
];

pub fn extended_bigram_boost(prev: &str, candidate: &str) -> u32 {
    if prev.is_empty() {
        return 0;
    }
    let p_l = prev.to_ascii_lowercase();
    let c_l = candidate.to_ascii_lowercase();
    EXTENDED_BIGRAMS
        .iter()
        .find(|(p, n, _)| *p == p_l && *n == c_l)
        .map(|(_, _, b)| *b)
        .unwrap_or(0)
}

pub fn extended_trigram_boost(prev2: &str, prev: &str, candidate: &str) -> u32 {
    if prev2.is_empty() || prev.is_empty() {
        return 0;
    }
    let p2_l = prev2.to_ascii_lowercase();
    let p1_l = prev.to_ascii_lowercase();
    let c_l = candidate.to_ascii_lowercase();
    EXTENDED_TRIGRAMS
        .iter()
        .find(|(p2, p1, n, _)| *p2 == p2_l && *p1 == p1_l && *n == c_l)
        .map(|(_, _, _, b)| *b)
        .unwrap_or(0)
}

fn starts_with_vowel_sound(word: &str) -> bool {
    let lower = word.to_ascii_lowercase();
    if lower.starts_with("hour") || lower.starts_with("honest") || lower.starts_with("heir") {
        return true;
    }
    if lower.starts_with("uni") || lower.starts_with("use") || lower.starts_with("one") {
        return false;
    }
    matches!(
        lower.as_bytes().first().copied(),
        Some(b'a' | b'e' | b'i' | b'o' | b'u')
    )
}

/// Compute a syntactic + n-gram adjustment in swipe-distance units (positive = better fit).
///
/// Typical geometric distance difference between adjacent keys like `is` and `us` is ~0.04 to 0.09,
/// so syntactic boosts (+0.10 to +0.16) and penalties (-0.12 to -0.18) decisively break ties
/// without overriding clear multi-key geometric gestures.
pub fn contextual_grammar_score(
    prev2: &str,
    prev: &str,
    candidate: &str,
    prev_is_proper_noun: bool,
) -> f32 {
    if prev.is_empty() || candidate.is_empty() {
        return 0.0;
    }
    let prev_role = classify_role(prev, prev_is_proper_noun);
    let cand_role = classify_role(candidate, false);
    let prev_lower = prev.to_ascii_lowercase();
    let cand_lower = candidate.to_ascii_lowercase();

    let mut score = 0.0_f32;

    // 1. Part-of-speech transition rules.
    match (prev_role, cand_role) {
        // "Josh is / was / has / will / can" vs "Josh us / are"
        (WordRole::ProperNounOrSingularSubject, WordRole::SingularVerb) => score += 0.14,
        (WordRole::ProperNounOrSingularSubject, WordRole::ModalVerb) => score += 0.11,
        (WordRole::ProperNounOrSingularSubject, WordRole::ObjectPronoun) => score -= 0.16,
        (WordRole::ProperNounOrSingularSubject, WordRole::PluralOrBaseVerb)
            if matches!(cand_lower.as_str(), "are" | "were" | "have" | "do") =>
        {
            score -= 0.12;
        }

        // "they are / we are / you are / I am" vs "they is / we was"
        (WordRole::PluralOrFirstSecondSubject, WordRole::PluralOrBaseVerb) => score += 0.12,
        (WordRole::PluralOrFirstSecondSubject, WordRole::ModalVerb) => score += 0.10,
        (WordRole::PluralOrFirstSecondSubject, WordRole::SingularVerb) => {
            if prev_lower == "i" && cand_lower == "was" {
                score += 0.10;
            } else {
                score -= 0.14;
            }
        }
        (WordRole::PluralOrFirstSecondSubject, WordRole::ObjectPronoun) => score -= 0.14,

        // "for us / with us / tell us / give us" vs "for is / tell is"
        (WordRole::Preposition | WordRole::TransitiveVerb, WordRole::ObjectPronoun) => {
            score += 0.14;
        }
        (WordRole::Preposition | WordRole::TransitiveVerb, WordRole::SingularVerb) => {
            score -= 0.14;
        }

        // Infinitive "to": "to go / to be / to do" vs "to is / to was"
        (WordRole::InfinitiveTo, WordRole::PluralOrBaseVerb | WordRole::TransitiveVerb) => {
            score += 0.14;
        }
        (WordRole::InfinitiveTo, WordRole::ObjectPronoun) => score += 0.06,
        (WordRole::InfinitiveTo, WordRole::SingularVerb) => score -= 0.16,

        // Determiners: "a / an / the / my" -> penalize "is" / "us"
        (WordRole::Determiner, WordRole::SingularVerb | WordRole::ObjectPronoun) => {
            score -= 0.15;
        }

        // "is a / was the"
        (WordRole::SingularVerb | WordRole::PluralOrBaseVerb, WordRole::Determiner) => {
            score += 0.08;
        }

        _ => {}
    }

    // 2. Article a/an phonetic agreement ("a cool" vs "an apple").
    if prev_lower == "a" && cand_lower.len() >= 2 {
        if starts_with_vowel_sound(&cand_lower) {
            score -= 0.09;
        } else if cand_role == WordRole::Other {
            score += 0.03;
        }
    } else if prev_lower == "an" && cand_lower.len() >= 2 {
        if starts_with_vowel_sound(&cand_lower) {
            score += 0.09;
        } else {
            score -= 0.09;
        }
    }

    // 2b. Noun-phrase guard: after "a/an/the/my <adjective>" (e.g. "a cool ___"),
    // penalize object pronouns and linking verbs so nouns like "dude" win cleanly.
    if !prev2.is_empty()
        && classify_role(prev2, false) == WordRole::Determiner
        && prev_role == WordRole::Other
        && matches!(cand_role, WordRole::SingularVerb | WordRole::ObjectPronoun)
    {
        score -= 0.10;
    }

    // 3. Expanded bigram and trigram boosts.
    let bg = extended_bigram_boost(prev, candidate);
    if bg > 0 {
        score += (bg as f32 / 700.0) * 0.12;
    }
    let tg = extended_trigram_boost(prev2, prev, candidate);
    if tg > 0 {
        score += (tg as f32 / 750.0) * 0.14;
    }

    score
}

/// Evaluate whether a runner-up `alt_prev` makes dramatically more grammatical sense than
/// `chosen_prev` inside the 3-word window `(prev2, word, next_word)`.
///
/// Returns `Some(alt_prev)` only when `alt_prev` beats `chosen_prev` by a strict margin (`>= 0.16`).
pub fn check_retroactive_repair(
    prev2: &str,
    chosen_prev: &str,
    alt_prev: &str,
    next_word: &str,
    prev2_is_proper_noun: bool,
) -> Option<String> {
    if chosen_prev.is_empty()
        || alt_prev.is_empty()
        || next_word.is_empty()
        || chosen_prev.eq_ignore_ascii_case(alt_prev)
    {
        return None;
    }
    let chosen_score = contextual_grammar_score("", prev2, chosen_prev, prev2_is_proper_noun)
        + contextual_grammar_score(prev2, chosen_prev, next_word, false);
    let alt_score = contextual_grammar_score("", prev2, alt_prev, prev2_is_proper_noun)
        + contextual_grammar_score(prev2, alt_prev, next_word, false);

    if alt_score - chosen_score >= 0.16 {
        Some(alt_prev.to_string())
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grammar_prefers_is_after_josh_and_us_after_tell() {
        let josh_is = contextual_grammar_score("", "Josh", "is", true);
        let josh_us = contextual_grammar_score("", "Josh", "us", true);
        assert!(
            josh_is > josh_us + 0.20,
            "josh_is={josh_is} josh_us={josh_us}"
        );

        let tell_us = contextual_grammar_score("", "tell", "us", false);
        let tell_is = contextual_grammar_score("", "tell", "is", false);
        assert!(
            tell_us > tell_is + 0.20,
            "tell_us={tell_us} tell_is={tell_is}"
        );
    }

    #[test]
    fn retroactive_repair_fixes_josh_us_a_to_josh_is_a() {
        let fixed = check_retroactive_repair("Josh", "us", "is", "a", true);
        assert_eq!(fixed.as_deref(), Some("is"));
        assert_eq!(
            check_retroactive_repair("tell", "us", "is", "now", false),
            None
        );
    }
}
