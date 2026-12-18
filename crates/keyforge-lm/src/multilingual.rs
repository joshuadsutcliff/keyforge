#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Secondary language lexicons for simultaneous multilingual scoring without layout switching.

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum LanguageCode {
    English,
    Spanish,
    French,
}

impl LanguageCode {
    pub fn from_tag(tag: &str) -> Option<Self> {
        match tag.trim().to_ascii_lowercase().as_str() {
            "en" | "en-us" => Some(Self::English),
            "es" | "es-es" => Some(Self::Spanish),
            "fr" | "fr-fr" => Some(Self::French),
            _ => None,
        }
    }
}

/// Curated high-frequency Spanish lexicon for bilingual code-switching.
pub const CORE_SPANISH_WORDS: &[(&str, u32)] = &[
    ("hola", 9000),
    ("gracias", 8800),
    ("buenos", 8600),
    ("dias", 8500),
    ("noches", 8400),
    ("por", 8300),
    ("favor", 8200),
    ("como", 8100),
    ("estas", 8000),
    ("bien", 7900),
    ("mucho", 7800),
    ("siempre", 7700),
    ("tambien", 7600),
    ("ahora", 7500),
    ("despues", 7400),
    ("manana", 7300),
    ("trabajo", 7200),
    ("casa", 7100),
    ("amigo", 7000),
    ("tiempo", 6900),
    ("donde", 6800),
    ("cuando", 6700),
    ("porque", 6600),
    ("pero", 6500),
    ("todo", 6400),
    ("nada", 6300),
];

/// Curated high-frequency French lexicon for bilingual code-switching.
pub const CORE_FRENCH_WORDS: &[(&str, u32)] = &[
    ("bonjour", 9000),
    ("merci", 8800),
    ("salut", 8600),
    ("oui", 8500),
    ("non", 8400),
    ("beaucoup", 8300),
    ("toujours", 8200),
    ("demain", 8100),
    ("travail", 8000),
    ("maison", 7900),
    ("temps", 7800),
    ("avec", 7700),
    ("pour", 7600),
    ("dans", 7500),
    ("mais", 7400),
    ("aussi", 7300),
    ("maintenant", 7200),
    ("bien", 7100),
    ("bonsoir", 7000),
    ("comment", 6900),
];
