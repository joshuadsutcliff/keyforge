#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Zero-copy reader for sorted `KFD1` v1 binary dictionary packs over immutable `&[u8]` slices.

use crate::{DICT_HEADER_LEN, DictError, validate_dict_slice};

/// Safe, zero-allocation view over a memory-mapped `KFD1` binary dictionary.
#[derive(Debug, Clone, Copy)]
pub struct Kfd1Reader<'a> {
    entry_count: usize,
    offsets_bytes: &'a [u8],
    pool: &'a [u8],
}

impl<'a> Kfd1Reader<'a> {
    /// Validate header and slice bounds, returning a zero-copy reader.
    pub fn from_bytes(bytes: &'a [u8]) -> Result<Self, DictError> {
        let header = validate_dict_slice(bytes)?;
        let count = header.entry_count as usize;
        let offset_table_len = count.checked_mul(4).ok_or(DictError::TruncatedPayload)?;
        let pool_start = DICT_HEADER_LEN
            .checked_add(offset_table_len)
            .ok_or(DictError::TruncatedPayload)?;
        let offsets_bytes = bytes
            .get(DICT_HEADER_LEN..pool_start)
            .ok_or(DictError::TruncatedPayload)?;
        let pool = bytes.get(pool_start..).ok_or(DictError::TruncatedPayload)?;
        Ok(Self {
            entry_count: count,
            offsets_bytes,
            pool,
        })
    }

    pub fn len(&self) -> usize {
        self.entry_count
    }

    pub fn is_empty(&self) -> bool {
        self.entry_count == 0
    }

    /// Read `(word, freq)` at sorted index `idx`.
    pub fn get(&self, idx: usize) -> Option<(&'a str, u32)> {
        if idx >= self.entry_count {
            return None;
        }
        let pos = idx.checked_mul(4)?;
        let off_bytes: [u8; 4] = self.offsets_bytes.get(pos..pos + 4)?.try_into().ok()?;
        let pool_off = u32::from_le_bytes(off_bytes) as usize;
        let freq_bytes: [u8; 2] = self.pool.get(pool_off..pool_off + 2)?.try_into().ok()?;
        let freq = u16::from_le_bytes(freq_bytes) as u32;
        let word_len = self.pool.get(pool_off + 2).copied()? as usize;
        let word_bytes = self.pool.get(pool_off + 3..pool_off + 3 + word_len)?;
        let word = std::str::from_utf8(word_bytes).ok()?;
        Some((word, freq))
    }

    /// Binary-search lower bound for `target` (first index where `word >= target`).
    pub fn lower_bound(&self, target: &str) -> usize {
        let mut lo = 0usize;
        let mut hi = self.entry_count;
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            match self.get(mid) {
                Some((w, _)) if w < target => lo = mid + 1,
                _ => hi = mid,
            }
        }
        lo
    }

    /// O(log N) exact lowercase word lookup.
    pub fn lookup_exact(&self, lower_word: &str) -> Option<u32> {
        let idx = self.lower_bound(lower_word);
        let (w, freq) = self.get(idx)?;
        if w == lower_word { Some(freq) } else { None }
    }

    /// Iterate over all words starting with `prefix` (O(log N + K)).
    pub fn for_each_prefix<F>(&self, lower_prefix: &str, mut f: F)
    where
        F: FnMut(&'a str, u32),
    {
        if lower_prefix.is_empty() {
            return;
        }
        let mut idx = self.lower_bound(lower_prefix);
        while idx < self.entry_count {
            let Some((w, freq)) = self.get(idx) else {
                break;
            };
            if !w.starts_with(lower_prefix) {
                break;
            }
            f(w, freq);
            idx += 1;
        }
    }
}
