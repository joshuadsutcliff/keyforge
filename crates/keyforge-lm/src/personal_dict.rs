#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Extension-private SQLite personal dictionary (`schema_version = 2`) with
//! Online Backup pre-migration safety, bounded LRU personal bigrams, persisted
//! tap-centroid drift, personal swipe templates, and one-tap word blocking.

use std::collections::HashSet;
use std::path::Path;
use std::time::Duration;

use rusqlite::{Connection, OpenFlags, backup::Backup, params};
use serde::{Deserialize, Serialize};

pub const PERSONAL_DICT_SCHEMA_VERSION: u32 = 2;
pub const MAX_WORDS: usize = 5_000;
pub const MAX_USER_BIGRAMS: i64 = 2000;
pub const MAX_SWIPE_TEMPLATES: i64 = 500;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonalDictExport {
    pub schema_version: u32,
    pub words: Vec<PersonalWordRecord>,
    pub bans: Vec<ReplacementBan>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonalWordRecord {
    pub word: String,
    pub frequency: u32,
    pub always_allow: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReplacementBan {
    pub raw_word: String,
    pub banned_replacement: String,
}

#[derive(Debug, Clone)]
pub struct SwipeTemplateRecord {
    pub word: String,
    pub template: Vec<u8>,
    pub frequency: u32,
    pub reject_count: u32,
}

#[derive(Debug)]
pub enum PersonalDictError {
    Sqlite(rusqlite::Error),
    Json(serde_json::Error),
}

impl From<rusqlite::Error> for PersonalDictError {
    fn from(e: rusqlite::Error) -> Self {
        Self::Sqlite(e)
    }
}

impl From<serde_json::Error> for PersonalDictError {
    fn from(e: serde_json::Error) -> Self {
        Self::Json(e)
    }
}

/// Extension-private SQLite personal dictionary and adaptive habit store.
///
/// Always lives in the extension's private `Library/Application Support/` container,
/// never in the shared App Group container, preventing `0xdead10cc` shared-lock kills.
pub struct PersonalDictionary {
    conn: Connection,
}

impl PersonalDictionary {
    /// Open or create the personal dictionary database at `path` with transactional v1 -> v2 migration.
    pub fn open(path: &Path) -> Result<Self, PersonalDictError> {
        let flags = OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let conn = Connection::open_with_flags(path, flags)?;
        Self::configure_and_migrate(conn, Some(path))
    }

    /// Create an in-memory dictionary for unit tests and benchmarks.
    pub fn open_in_memory() -> Result<Self, PersonalDictError> {
        let conn = Connection::open_in_memory()?;
        Self::configure_and_migrate(conn, None)
    }

    fn current_schema_version(conn: &Connection) -> u32 {
        conn.query_row(
            "SELECT value FROM meta WHERE key = 'schema_version' LIMIT 1",
            [],
            |row| row.get::<_, String>(0),
        )
        .ok()
        .and_then(|s| s.parse::<u32>().ok())
        .unwrap_or(0)
    }

    fn configure_and_migrate(
        mut conn: Connection,
        file_path: Option<&Path>,
    ) -> Result<Self, PersonalDictError> {
        conn.busy_timeout(Duration::from_millis(250))?;
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = NORMAL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE IF NOT EXISTS meta (
                 key TEXT PRIMARY KEY,
                 value TEXT NOT NULL
             );
             CREATE TABLE IF NOT EXISTS words (
                 word TEXT PRIMARY KEY COLLATE NOCASE,
                 frequency INTEGER NOT NULL DEFAULT 1,
                 always_allow INTEGER NOT NULL DEFAULT 0,
                 last_used INTEGER NOT NULL DEFAULT 0
             );
             CREATE TABLE IF NOT EXISTS replacement_bans (
                 raw_word TEXT NOT NULL COLLATE NOCASE,
                 banned_replacement TEXT NOT NULL COLLATE NOCASE,
                 PRIMARY KEY (raw_word, banned_replacement)
             );",
        )?;

        let existing_ver = Self::current_schema_version(&conn);
        if existing_ver > 0 && existing_ver < PERSONAL_DICT_SCHEMA_VERSION {
            // Take a consistent pre-migration backup via SQLite Online Backup API before altering schema.
            if let Some(path) = file_path {
                let bak = path.with_extension(format!("v{existing_ver}.bak"));
                if let Ok(mut dst) = Connection::open(&bak)
                    && let Ok(backup) = Backup::new(&conn, &mut dst)
                {
                    let _ = backup.run_to_completion(64, Duration::from_millis(5), None);
                }
            }
        }

        let tx = conn.transaction()?;
        if existing_ver == 1 {
            let has_last_used = {
                let mut stmt = tx.prepare("PRAGMA table_info(words)")?;
                let cols = stmt.query_map([], |row| row.get::<_, String>(1))?;
                let mut found = false;
                for col in cols {
                    if col?.eq_ignore_ascii_case("last_used") {
                        found = true;
                        break;
                    }
                }
                found
            };
            if !has_last_used {
                // Safe additive column migration from v1 to v2.
                tx.execute(
                    "ALTER TABLE words ADD COLUMN last_used INTEGER NOT NULL DEFAULT 0",
                    [],
                )?;
            }
        }
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS user_bigrams (
                 prev_word TEXT NOT NULL COLLATE NOCASE,
                 next_word TEXT NOT NULL COLLATE NOCASE,
                 frequency INTEGER NOT NULL DEFAULT 1,
                 last_used INTEGER NOT NULL DEFAULT 0,
                 PRIMARY KEY (prev_word, next_word)
             );
             CREATE TABLE IF NOT EXISTS tap_drift (
                 codepoint INTEGER PRIMARY KEY,
                 dx REAL NOT NULL,
                 dy REAL NOT NULL
             );
             CREATE TABLE IF NOT EXISTS swipe_templates (
                 word TEXT PRIMARY KEY COLLATE NOCASE,
                 template BLOB NOT NULL,
                 frequency INTEGER NOT NULL DEFAULT 1,
                 reject_count INTEGER NOT NULL DEFAULT 0,
                 last_used INTEGER NOT NULL DEFAULT 0
             );",
        )?;
        tx.execute(
            "INSERT OR REPLACE INTO meta (key, value) VALUES ('schema_version', ?1)",
            params![PERSONAL_DICT_SCHEMA_VERSION.to_string()],
        )?;
        tx.commit()?;

        Ok(Self { conn })
    }

    pub fn schema_version(&self) -> u32 {
        Self::current_schema_version(&self.conn)
    }

    /// Record or increment a user-typed word with recency timestamp.
    pub fn learn_word(&self, word: &str) -> Result<(), PersonalDictError> {
        self.learn_word_at(word, 0)
    }

    pub fn learn_word_at(&self, word: &str, now_epoch: u64) -> Result<(), PersonalDictError> {
        let trimmed = word.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        self.conn.execute(
            "INSERT INTO words (word, frequency, always_allow, last_used) VALUES (?1, 1, 0, ?2)
             ON CONFLICT(word) DO UPDATE SET frequency = frequency + 1, last_used = MAX(last_used, ?2)",
            params![trimmed, now_epoch as i64],
        )?;
        self.conn.execute(
            "DELETE FROM words WHERE always_allow = 0 AND word IN (
                 SELECT word FROM words WHERE always_allow = 0
                 ORDER BY last_used DESC, frequency DESC LIMIT -1 OFFSET ?1
             )",
            params![MAX_WORDS as i64],
        )?;
        Ok(())
    }

    /// Lock a word as always valid (never overridden by autocorrect).
    pub fn always_allow_word(&self, word: &str) -> Result<(), PersonalDictError> {
        let trimmed = word.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        self.conn.execute(
            "INSERT INTO words (word, frequency, always_allow, last_used) VALUES (?1, 5, 1, 0)
             ON CONFLICT(word) DO UPDATE SET always_allow = 1, frequency = MAX(frequency, 5)",
            params![trimmed],
        )?;
        Ok(())
    }

    /// Delete a learned typo or unwanted word immediately (including its swipe template).
    pub fn forget_word(&self, word: &str) -> Result<(), PersonalDictError> {
        let w = word.trim();
        self.conn
            .execute("DELETE FROM words WHERE word = ?1", params![w])?;
        self.conn
            .execute("DELETE FROM swipe_templates WHERE word = ?1", params![w])?;
        Ok(())
    }

    /// Permanently ban replacing `raw_word` with `banned_replacement`.
    pub fn ban_replacement(
        &self,
        raw_word: &str,
        banned_replacement: &str,
    ) -> Result<(), PersonalDictError> {
        let raw = raw_word.trim();
        let bad = banned_replacement.trim();
        if raw.is_empty() || bad.is_empty() {
            return Ok(());
        }
        self.conn.execute(
            "INSERT OR IGNORE INTO replacement_bans (raw_word, banned_replacement) VALUES (?1, ?2)",
            params![raw, bad],
        )?;
        Ok(())
    }

    /// Check if `word` exists in the user's personal dictionary.
    pub fn contains_word(&self, word: &str) -> bool {
        self.conn
            .query_row(
                "SELECT 1 FROM words WHERE word = ?1 LIMIT 1",
                params![word],
                |_| Ok(()),
            )
            .is_ok()
    }

    /// Check if replacing `raw_word` with `candidate` is explicitly banned.
    pub fn is_replacement_banned(&self, raw_word: &str, candidate: &str) -> bool {
        self.conn
            .query_row(
                "SELECT 1 FROM replacement_bans WHERE raw_word = ?1 AND banned_replacement = ?2 LIMIT 1",
                params![raw_word, candidate],
                |_| Ok(()),
            )
            .is_ok()
    }

    /// Return all banned replacements for `raw_word` in one query (hot-path friendly).
    pub fn banned_replacements_for(&self, raw_word: &str) -> HashSet<String> {
        let mut stmt = match self
            .conn
            .prepare("SELECT banned_replacement FROM replacement_bans WHERE raw_word = ?1")
        {
            Ok(s) => s,
            Err(_) => return HashSet::new(),
        };
        let rows = match stmt.query_map(params![raw_word], |row| row.get::<_, String>(0)) {
            Ok(r) => r,
            Err(_) => return HashSet::new(),
        };
        rows.flatten().map(|s| s.to_ascii_lowercase()).collect()
    }

    /// Return user words matching `prefix` ordered by always_allow, recency, and frequency.
    pub fn prefix_matches(&self, prefix: &str, limit: usize) -> Vec<(String, u32)> {
        let pattern = format!("{}%", prefix.replace(['%', '_'], ""));
        let mut stmt = match self.conn.prepare(
            "SELECT word, frequency FROM words WHERE word LIKE ?1
             ORDER BY always_allow DESC, frequency DESC, last_used DESC LIMIT ?2",
        ) {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        let rows = match stmt.query_map(params![pattern, limit as i64], |row| {
            let word: String = row.get(0)?;
            let freq: i64 = row.get(1)?;
            Ok((word, freq.max(0) as u32))
        }) {
            Ok(r) => r,
            Err(_) => return Vec::new(),
        };
        rows.flatten().collect()
    }

    /// Return all personal dictionary words (capped at 1024) for swipe decoding.
    pub fn all_words(&self) -> Vec<(String, u32)> {
        let mut stmt = match self.conn.prepare(
            "SELECT word, frequency FROM words ORDER BY always_allow DESC, frequency DESC, last_used DESC LIMIT 1024",
        ) {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        let rows = match stmt.query_map([], |row| {
            let word: String = row.get(0)?;
            let freq: i64 = row.get(1)?;
            Ok((word, freq.max(0) as u32))
        }) {
            Ok(r) => r,
            Err(_) => return Vec::new(),
        };
        rows.flatten().collect()
    }

    // MARK: - Phase 6 Adaptive Learning (Bigrams, Tap Drift, Swipe Templates)

    /// Record a user word-to-word transition and enforce the 2,000-row LRU cap.
    pub fn record_bigram(
        &self,
        prev_word: &str,
        next_word: &str,
        now_epoch: u64,
    ) -> Result<(), PersonalDictError> {
        let p = prev_word.trim();
        let n = next_word.trim();
        if p.is_empty() || n.is_empty() {
            return Ok(());
        }
        self.conn.execute(
            "INSERT INTO user_bigrams (prev_word, next_word, frequency, last_used) VALUES (?1, ?2, 1, ?3)
             ON CONFLICT(prev_word, next_word) DO UPDATE SET frequency = frequency + 1, last_used = MAX(last_used, ?3)",
            params![p, n, now_epoch as i64],
        )?;
        self.conn.execute(
            "DELETE FROM user_bigrams WHERE rowid IN (
                 SELECT rowid FROM user_bigrams ORDER BY last_used DESC, frequency DESC LIMIT -1 OFFSET ?1
             )",
            params![MAX_USER_BIGRAMS],
        )?;
        Ok(())
    }

    /// Return user's top learned next words after `prev_word`.
    pub fn user_next_words(&self, prev_word: &str, limit: usize) -> Vec<(String, u32)> {
        if prev_word.trim().is_empty() {
            return Vec::new();
        }
        let mut stmt = match self.conn.prepare(
            "SELECT next_word, frequency FROM user_bigrams WHERE prev_word = ?1
             ORDER BY frequency DESC, last_used DESC LIMIT ?2",
        ) {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        let rows = match stmt.query_map(params![prev_word.trim(), limit as i64], |row| {
            let word: String = row.get(0)?;
            let freq: i64 = row.get(1)?;
            Ok((word, freq.max(0) as u32))
        }) {
            Ok(r) => r,
            Err(_) => return Vec::new(),
        };
        rows.flatten().collect()
    }

    /// Persist per-key touch-centroid drift offsets cleanly in one short transaction.
    pub fn save_tap_drift(&mut self, entries: &[(u32, f32, f32)]) -> Result<(), PersonalDictError> {
        let tx = self.conn.transaction()?;
        for &(cp, dx, dy) in entries {
            tx.execute(
                "INSERT OR REPLACE INTO tap_drift (codepoint, dx, dy) VALUES (?1, ?2, ?3)",
                params![i64::from(cp), f64::from(dx), f64::from(dy)],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    /// Load all persisted per-key touch-centroid drift offsets.
    pub fn load_tap_drift(&self) -> Vec<(u32, f32, f32)> {
        let mut stmt = match self.conn.prepare("SELECT codepoint, dx, dy FROM tap_drift") {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        let rows = match stmt.query_map([], |row| {
            let cp: i64 = row.get(0)?;
            let dx: f64 = row.get(1)?;
            let dy: f64 = row.get(2)?;
            Ok((cp.max(0) as u32, dx as f32, dy as f32))
        }) {
            Ok(r) => r,
            Err(_) => return Vec::new(),
        };
        rows.flatten().collect()
    }

    /// Store or update a personal quantized 32-byte swipe template (capped at 500 rows LRU).
    pub fn record_swipe_template(
        &self,
        word: &str,
        template: &[u8; 32],
        now_epoch: u64,
    ) -> Result<(), PersonalDictError> {
        let w = word.trim();
        if w.len() < 2 {
            return Ok(());
        }
        self.conn.execute(
            "INSERT INTO swipe_templates (word, template, frequency, reject_count, last_used)
             VALUES (?1, ?2, 1, 0, ?3)
             ON CONFLICT(word) DO UPDATE SET
                 template = ?2,
                 frequency = frequency + 1,
                 reject_count = MAX(0, reject_count - 1),
                 last_used = MAX(last_used, ?3)",
            params![w, template.as_slice(), now_epoch as i64],
        )?;
        self.conn.execute(
            "DELETE FROM swipe_templates WHERE rowid IN (
                 SELECT rowid FROM swipe_templates ORDER BY last_used DESC, frequency DESC LIMIT -1 OFFSET ?1
             )",
            params![MAX_SWIPE_TEMPLATES],
        )?;
        Ok(())
    }

    /// Record a mild rejection penalty when the user immediately backspaces a swiped word.
    pub fn record_swipe_rejection(
        &self,
        word: &str,
        now_epoch: u64,
    ) -> Result<(), PersonalDictError> {
        let w = word.trim();
        if w.len() < 2 {
            return Ok(());
        }
        let empty_blob: [u8; 0] = [];
        self.conn.execute(
            "INSERT INTO swipe_templates (word, template, frequency, reject_count, last_used)
             VALUES (?1, ?2, 0, 1, ?3)
             ON CONFLICT(word) DO UPDATE SET
                 reject_count = MIN(10, reject_count + 1),
                 last_used = MAX(last_used, ?3)",
            params![w, empty_blob.as_slice(), now_epoch as i64],
        )?;
        Ok(())
    }

    /// Load all stored personal swipe templates and rejection counts (bounded <= 500).
    pub fn all_swipe_templates(&self) -> Vec<SwipeTemplateRecord> {
        let mut stmt = match self
            .conn
            .prepare("SELECT word, template, frequency, reject_count FROM swipe_templates LIMIT ?1")
        {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        let rows = match stmt.query_map(params![MAX_SWIPE_TEMPLATES], |row| {
            let word: String = row.get(0)?;
            let template: Vec<u8> = row.get(1)?;
            let freq: i64 = row.get(2)?;
            let rej: i64 = row.get(3)?;
            Ok(SwipeTemplateRecord {
                word,
                template,
                frequency: freq.max(0) as u32,
                reject_count: rej.max(0) as u32,
            })
        }) {
            Ok(r) => r,
            Err(_) => return Vec::new(),
        };
        rows.flatten().collect()
    }

    /// Clear all learned habits (bigrams, tap drift, swipe templates, and non-pinned word counts).
    pub fn reset_learned_habits(&mut self) -> Result<(), PersonalDictError> {
        let tx = self.conn.transaction()?;
        tx.execute_batch(
            "DELETE FROM user_bigrams;
             DELETE FROM tap_drift;
             DELETE FROM swipe_templates;
             DELETE FROM words WHERE always_allow = 0;",
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Create a consistent pre-migration backup using SQLite's Online Backup API.
    pub fn backup_to_path(&self, dest: &Path) -> Result<(), PersonalDictError> {
        let mut dst = Connection::open(dest)?;
        let backup = Backup::new(&self.conn, &mut dst)?;
        backup.run_to_completion(64, Duration::from_millis(5), None)?;
        Ok(())
    }

    /// Export all personal words and bans as a versioned JSON snapshot.
    pub fn export_json(&self) -> Result<String, PersonalDictError> {
        let mut words = Vec::new();
        {
            let mut stmt = self
                .conn
                .prepare("SELECT word, frequency, always_allow FROM words ORDER BY word ASC")?;
            let rows = stmt.query_map([], |row| {
                let word: String = row.get(0)?;
                let freq: i64 = row.get(1)?;
                let allow: i64 = row.get(2)?;
                Ok(PersonalWordRecord {
                    word,
                    frequency: freq.max(0) as u32,
                    always_allow: allow != 0,
                })
            })?;
            for item in rows.flatten() {
                words.push(item);
            }
        }
        let mut bans = Vec::new();
        {
            let mut stmt = self.conn.prepare(
                "SELECT raw_word, banned_replacement FROM replacement_bans ORDER BY raw_word ASC",
            )?;
            let rows = stmt.query_map([], |row| {
                Ok(ReplacementBan {
                    raw_word: row.get(0)?,
                    banned_replacement: row.get(1)?,
                })
            })?;
            for item in rows.flatten() {
                bans.push(item);
            }
        }
        let export = PersonalDictExport {
            schema_version: PERSONAL_DICT_SCHEMA_VERSION,
            words,
            bans,
        };
        Ok(serde_json::to_string_pretty(&export)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn learn_forget_allow_and_ban_round_trip() {
        let dict = PersonalDictionary::open_in_memory().expect("open");
        assert_eq!(dict.schema_version(), 2);
        dict.learn_word("keyforge").expect("learn");
        assert!(dict.contains_word("keyforge"));
        dict.forget_word("keyforge").expect("forget");
        assert!(!dict.contains_word("keyforge"));

        dict.always_allow_word("sigmamini").expect("allow");
        assert!(dict.contains_word("sigmamini"));

        dict.ban_replacement("teh", "tea").expect("ban");
        assert!(dict.is_replacement_banned("teh", "tea"));
        assert!(!dict.is_replacement_banned("teh", "the"));

        let json = dict.export_json().expect("export");
        assert!(json.contains("sigmamini"));
        assert!(json.contains("\"banned_replacement\": \"tea\""));
    }

    #[test]
    fn migrates_v1_database_to_v2_with_backup() {
        let dir = std::env::temp_dir().join("keyforge_v1_migrate_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("mkdir");
        let db_path = dir.join("user_dict.sqlite");

        // Create a real schema_version = 1 database first.
        {
            let conn = Connection::open(&db_path).expect("v1 open");
            conn.execute_batch(
                "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                 CREATE TABLE words (word TEXT PRIMARY KEY COLLATE NOCASE, frequency INTEGER NOT NULL DEFAULT 1, always_allow INTEGER NOT NULL DEFAULT 0);
                 CREATE TABLE replacement_bans (raw_word TEXT NOT NULL COLLATE NOCASE, banned_replacement TEXT NOT NULL COLLATE NOCASE, PRIMARY KEY (raw_word, banned_replacement));
                 INSERT INTO meta (key, value) VALUES ('schema_version', '1');
                 INSERT INTO words (word, frequency, always_allow) VALUES ('sigmamini', 3, 1);",
            )
            .expect("v1 seed");
        }

        let mut dict = PersonalDictionary::open(&db_path).expect("migrate to v2");
        assert_eq!(dict.schema_version(), 2);
        assert!(dict.contains_word("sigmamini"));
        assert!(db_path.with_extension("v1.bak").exists());

        dict.record_bigram("sounds", "great", 1000).expect("bigram");
        assert_eq!(
            dict.user_next_words("sounds", 3)
                .first()
                .map(|(w, _)| w.as_str()),
            Some("great")
        );

        dict.save_tap_drift(&[('a' as u32, 0.02, -0.01)])
            .expect("drift");
        let loaded = dict.load_tap_drift();
        assert_eq!(loaded.len(), 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn prunes_non_always_allow_words_beyond_max_words() {
        let dict = PersonalDictionary::open_in_memory().expect("open");
        dict.always_allow_word("pinnedone").expect("pin 1");
        dict.always_allow_word("pinnedtwo").expect("pin 2");

        let total = MAX_WORDS + 10;
        for i in 0..total {
            let w = format!("word{i:05}");
            dict.learn_word_at(&w, (i as u64) + 1).expect("learn");
        }

        assert!(dict.contains_word("pinnedone"));
        assert!(dict.contains_word("pinnedtwo"));
        for i in 0..10 {
            assert!(!dict.contains_word(&format!("word{i:05}")));
        }
        for i in 10..total {
            assert!(dict.contains_word(&format!("word{i:05}")));
        }
    }

    #[test]
    fn migrates_v1_database_when_last_used_already_exists() {
        let dir = std::env::temp_dir().join("keyforge_v1_migrate_idempotent_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("mkdir");
        let db_path = dir.join("user_dict.sqlite");

        {
            let conn = Connection::open(&db_path).expect("v1 open");
            conn.execute_batch(
                "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                 CREATE TABLE words (word TEXT PRIMARY KEY COLLATE NOCASE, frequency INTEGER NOT NULL DEFAULT 1, always_allow INTEGER NOT NULL DEFAULT 0, last_used INTEGER NOT NULL DEFAULT 0);
                 CREATE TABLE replacement_bans (raw_word TEXT NOT NULL COLLATE NOCASE, banned_replacement TEXT NOT NULL COLLATE NOCASE, PRIMARY KEY (raw_word, banned_replacement));
                 INSERT INTO meta (key, value) VALUES ('schema_version', '1');
                 INSERT INTO words (word, frequency, always_allow, last_used) VALUES ('sigmamini', 3, 1, 42);",
            )
            .expect("v1 seed");
        }

        let dict = PersonalDictionary::open(&db_path).expect("migrate to v2");
        assert_eq!(dict.schema_version(), 2);
        assert!(dict.contains_word("sigmamini"));

        let _ = std::fs::remove_dir_all(&dir);
    }
}
