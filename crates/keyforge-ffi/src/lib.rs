//! Isolated unsafe FFI and read-only `mmap` boundary for KeyForge iOS targets.
//!
//! Every `extern "C"` entry point wraps execution in `catch_unwind` so a Rust panic
//! never aborts the host iOS keyboard extension process.

use std::ffi::{CStr, c_char};
use std::fs::File;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;

use keyforge_core::{AdaptiveHitboxModel, quantize_swipe_template};
use keyforge_lm::{
    SuggestionEngine, kfd1::Kfd1Reader, multilingual::LanguageCode,
    personal_dict::PersonalDictionary, validate_dict_slice,
};
use keyforge_utils::{
    calc::evaluate_inline,
    clipboard::is_likely_otp,
    emoji::{predict_inline_emoji, search_emojis},
    expander::{SnippetsSnapshot, TextExpander},
};
use memmap2::{Mmap, MmapOptions};

pub const KF_OK: i32 = 0;
pub const KF_ERR_INVALID_ARG: i32 = -1;
pub const KF_ERR_PANIC: i32 = -2;
pub const KF_ERR_IO_OR_FORMAT: i32 = -3;
pub const KF_ERR_BUFFER_TOO_SMALL: i32 = -4;
pub const KF_ERR_NOT_FOUND: i32 = -5;

/// Opaque handle owned by Swift (`KeyForgeKeyboard` / `KeyForgeApp`).
pub struct KfEngine {
    hitboxes: AdaptiveHitboxModel,
    suggestions: SuggestionEngine,
    expander: TextExpander,
    dict_mmap: Option<Mmap>,
}

fn write_c_string(src: &str, out_buf: *mut c_char, buf_len: usize) -> i32 {
    if out_buf.is_null() || buf_len == 0 {
        return KF_ERR_INVALID_ARG;
    }
    let bytes = src.as_bytes();
    if bytes.len() + 1 > buf_len {
        return KF_ERR_BUFFER_TOO_SMALL;
    }
    // SAFETY: caller guarantees `out_buf` has at least `buf_len` writable bytes.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out_buf.cast::<u8>(), bytes.len());
        *out_buf.add(bytes.len()) = 0;
    }
    KF_OK
}

/// Create a new KeyForge engine instance. Returns null on panic.
#[unsafe(no_mangle)]
pub extern "C" fn kf_engine_create() -> *mut KfEngine {
    let result = catch_unwind(|| {
        Box::into_raw(Box::new(KfEngine {
            hitboxes: AdaptiveHitboxModel::qwerty_default(),
            suggestions: SuggestionEngine::new(),
            expander: TextExpander::default(),
            dict_mmap: None,
        }))
    });
    result.unwrap_or(std::ptr::null_mut())
}

/// Destroy a KeyForge engine instance created by `kf_engine_create`.
///
/// # Safety
/// `engine` must be a pointer returned by `kf_engine_create` or null, and must not be freed twice.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_destroy(engine: *mut KfEngine) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !engine.is_null() {
            // SAFETY: caller transfers unique ownership back to Rust.
            unsafe {
                drop(Box::from_raw(engine));
            }
        }
    }));
}

/// Open the extension-private SQLite personal dictionary database at `utf8_db_path`.
///
/// # Safety
/// `engine` and `utf8_db_path` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_open_personal_dict(
    engine: *mut KfEngine,
    utf8_db_path: *const c_char,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || utf8_db_path.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string verified above.
        let path_str = match unsafe { CStr::from_ptr(utf8_db_path) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let dict = match PersonalDictionary::open(Path::new(path_str)) {
            Ok(d) => d,
            Err(_) => return KF_ERR_IO_OR_FORMAT,
        };
        // SAFETY: unique main-actor mutable borrow.
        let eng = unsafe { &mut *engine };
        let drift = dict.load_tap_drift();
        if !drift.is_empty() {
            eng.hitboxes.import_drift(&drift);
        }
        eng.suggestions.attach_personal_dict(dict);
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Memory-map an immutable dictionary file read-only (`PROT_READ`) and validate its header.
///
/// # Safety
/// `engine` must be valid, and `utf8_path` must be a valid NUL-terminated UTF-8 C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_load_dict_mmap(
    engine: *mut KfEngine,
    utf8_path: *const c_char,
    out_entry_count: *mut u32,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || utf8_path.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null pointers checked above.
        let path_str = match unsafe { CStr::from_ptr(utf8_path) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let file = match File::open(Path::new(path_str)) {
            Ok(f) => f,
            Err(_) => return KF_ERR_IO_OR_FORMAT,
        };
        // SAFETY: packs are immutable bundle or atomically-renamed files, never modified in place.
        let mmap = match unsafe { MmapOptions::new().map(&file) } {
            Ok(m) => m,
            Err(_) => return KF_ERR_IO_OR_FORMAT,
        };
        let header = match validate_dict_slice(&mmap) {
            Ok(h) => h,
            Err(_) => return KF_ERR_IO_OR_FORMAT,
        };
        if Kfd1Reader::from_bytes(&mmap).is_err() {
            return KF_ERR_IO_OR_FORMAT;
        }
        // SAFETY: unique main-actor mutable borrow.
        let eng = unsafe { &mut *engine };
        eng.dict_mmap = Some(mmap);
        if !out_entry_count.is_null() {
            // SAFETY: caller provided writable out pointer.
            unsafe {
                *out_entry_count = header.entry_count;
            }
        }
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Resolve a normalized tap coordinate (`x`, `y` in `0.0..=1.0`) to a Unicode scalar value.
///
/// # Safety
/// `engine` and `out_codepoint` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_resolve_tap(
    engine: *const KfEngine,
    x: f32,
    y: f32,
    out_codepoint: *mut u32,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || out_codepoint.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        match eng.hitboxes.resolve_tap(x, y) {
            Some(cand) => {
                // SAFETY: valid out pointer.
                unsafe {
                    *out_codepoint = cand.codepoint;
                }
                KF_OK
            }
            None => KF_ERR_INVALID_ARG,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Compute up to 3 tap/next-word suggestions as JSON into caller-owned `out_json_buf`.
///
/// # Safety
/// All non-null pointers must be valid for the call duration.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_suggest_tap(
    engine: *const KfEngine,
    prefix_utf8: *const c_char,
    prev_word_utf8: *const c_char,
    suppress_autocorrect: bool,
    out_json_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || out_json_buf.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        let prefix = if prefix_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prefix_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        let prev = if prev_word_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prev_word_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        let resp = eng.suggestions.suggest_tap_with_dict(
            prefix,
            prev,
            suppress_autocorrect,
            eng.dict_mmap.as_deref(),
        );
        match serde_json::to_string(&resp) {
            Ok(json) => write_c_string(&json, out_json_buf, buf_len),
            Err(_) => KF_ERR_IO_OR_FORMAT,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Decode a normalized swipe path (`xs[0..count]`, `ys[0..count]`) into JSON suggestions.
///
/// # Safety
/// `engine`, `xs`, `ys`, and `out_json_buf` must be valid non-null pointers with `count` elements.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_decode_swipe(
    engine: *const KfEngine,
    xs: *const f32,
    ys: *const f32,
    count: usize,
    prev_word_utf8: *const c_char,
    out_json_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || xs.is_null() || ys.is_null() || count == 0 || count > 2048 {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: caller guarantees `xs` and `ys` each hold `count` floats.
        let x_slice = unsafe { std::slice::from_raw_parts(xs, count) };
        let y_slice = unsafe { std::slice::from_raw_parts(ys, count) };
        let points: Vec<(f32, f32)> = x_slice
            .iter()
            .copied()
            .zip(y_slice.iter().copied())
            .collect();
        let prev = if prev_word_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prev_word_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        let resp = eng.suggestions.decode_swipe_with_dict(
            &eng.hitboxes,
            &points,
            prev,
            eng.dict_mmap.as_deref(),
        );
        match serde_json::to_string(&resp) {
            Ok(json) => write_c_string(&json, out_json_buf, buf_len),
            Err(_) => KF_ERR_IO_OR_FORMAT,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Register a word from Apple `UILexicon` (contacts / Text Replacements) into the session lexicon.
///
/// # Safety
/// `engine` and `word_utf8` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_register_lexicon_word(
    engine: *mut KfEngine,
    word_utf8: *const c_char,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || word_utf8.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let word = match unsafe { CStr::from_ptr(word_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        // SAFETY: unique mutable reference.
        let eng = unsafe { &mut *engine };
        eng.suggestions.register_lexicon_word(word);
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Learn, always-allow, or forget a word in the extension-private SQLite personal dictionary.
/// `action`: `0 = learn`, `1 = always_allow`, `2 = forget`.
///
/// # Safety
/// `engine` and `word_utf8` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_personal_word_action(
    engine: *const KfEngine,
    word_utf8: *const c_char,
    action: i32,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || word_utf8.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let word = match unsafe { CStr::from_ptr(word_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        let Some(pd) = eng.suggestions.personal_dict() else {
            return KF_ERR_IO_OR_FORMAT;
        };
        let res = match action {
            0 => pd.learn_word(word),
            1 => pd.always_allow_word(word),
            2 => pd.forget_word(word),
            _ => return KF_ERR_INVALID_ARG,
        };
        if res.is_ok() {
            KF_OK
        } else {
            KF_ERR_IO_OR_FORMAT
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Permanently ban replacing `raw_utf8` with `bad_utf8`.
///
/// # Safety
/// All pointers must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_ban_replacement(
    engine: *const KfEngine,
    raw_utf8: *const c_char,
    bad_utf8: *const c_char,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || raw_utf8.is_null() || bad_utf8.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C strings.
        let raw = match unsafe { CStr::from_ptr(raw_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let bad = match unsafe { CStr::from_ptr(bad_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        let Some(pd) = eng.suggestions.personal_dict() else {
            return KF_ERR_IO_OR_FORMAT;
        };
        if pd.ban_replacement(raw, bad).is_ok() {
            KF_OK
        } else {
            KF_ERR_IO_OR_FORMAT
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Load custom text-expansion snippets from a versioned JSON snapshot.
///
/// # Safety
/// `engine` and `json_utf8` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_load_snippets_json(
    engine: *mut KfEngine,
    json_utf8: *const c_char,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || json_utf8.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let json_str = match unsafe { CStr::from_ptr(json_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let snapshot: SnippetsSnapshot = serde_json::from_str(json_str).unwrap_or_default();
        // SAFETY: unique main-actor mutable reference.
        let eng = unsafe { &mut *engine };
        eng.expander = TextExpander::from_snapshot(&snapshot);
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Expand a text-expansion trigger (`//iso`, `//date`, `//shrug`, or custom snippet).
///
/// # Safety
/// `engine`, `trigger_utf8`, and `out_buf` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_expand_trigger(
    engine: *const KfEngine,
    trigger_utf8: *const c_char,
    year: i32,
    month: u32,
    day: u32,
    hour: u32,
    minute: u32,
    out_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || trigger_utf8.is_null() || out_buf.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let trigger = match unsafe { CStr::from_ptr(trigger_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        match eng.expander.expand(trigger, year, month, day, hour, minute) {
            Some(expanded) => write_c_string(&expanded, out_buf, buf_len),
            None => KF_ERR_NOT_FOUND,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Evaluate an inline calculator, unit conversion, or time-zone conversion ending in `=`.
///
/// # Safety
/// `expr_utf8` and `out_buf` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_utils_eval_inline(
    expr_utf8: *const c_char,
    out_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if expr_utf8.is_null() || out_buf.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let expr = match unsafe { CStr::from_ptr(expr_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        match evaluate_inline(expr) {
            Some(answer) => write_c_string(&answer, out_buf, buf_len),
            None => KF_ERR_NOT_FOUND,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Search offline CLDR emojis and write a JSON array of `{glyph, name}` into `out_json_buf`.
///
/// # Safety
/// `out_json_buf` must be valid for `buf_len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_utils_search_emojis(
    query_utf8: *const c_char,
    limit: usize,
    out_json_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if out_json_buf.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        let query = if query_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(query_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        let matches = search_emojis(query, limit.min(64));
        match serde_json::to_string(&matches) {
            Ok(json) => write_c_string(&json, out_json_buf, buf_len),
            Err(_) => KF_ERR_IO_OR_FORMAT,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Predict a single inline emoji for a typed word, or return `KF_ERR_NOT_FOUND`.
///
/// # Safety
/// `word_utf8` and `out_buf` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_utils_predict_emoji(
    word_utf8: *const c_char,
    out_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if word_utf8.is_null() || out_buf.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let word = match unsafe { CStr::from_ptr(word_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        match predict_inline_emoji(word) {
            Some(glyph) => write_c_string(glyph, out_buf, buf_len),
            None => KF_ERR_NOT_FOUND,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Return `true` if `text_utf8` resembles a 2FA / OTP verification code.
///
/// # Safety
/// `text_utf8` must be a valid NUL-terminated UTF-8 string or null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_utils_is_likely_otp(text_utf8: *const c_char) -> bool {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if text_utf8.is_null() {
            return false;
        }
        // SAFETY: non-null C string.
        match unsafe { CStr::from_ptr(text_utf8) }.to_str() {
            Ok(s) => is_likely_otp(s),
            Err(_) => false,
        }
    }));
    result.unwrap_or(false)
}

/// Configure simultaneous active languages from a comma-separated tag list (e.g. `"en,es,fr"`).
///
/// # Safety
/// `engine` and `csv_utf8` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_set_languages(
    engine: *mut KfEngine,
    csv_utf8: *const c_char,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || csv_utf8.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let csv = match unsafe { CStr::from_ptr(csv_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let langs: Vec<LanguageCode> = csv.split(',').filter_map(LanguageCode::from_tag).collect();
        // SAFETY: unique main-actor mutable reference.
        let eng = unsafe { &mut *engine };
        eng.suggestions.set_enabled_languages(langs);
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Toggle personal adaptive learning on or off.
///
/// # Safety
/// `engine` must be a valid non-null pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_set_adaptive_learning(
    engine: *mut KfEngine,
    enabled: bool,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: unique main-actor mutable reference.
        let eng = unsafe { &mut *engine };
        eng.suggestions.set_adaptive_learning(enabled);
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Record a confirmed letter tap coordinate to adapt per-key touch-centroid drift.
///
/// # Safety
/// `engine` must be a valid non-null pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_record_tap_confirmed(
    engine: *mut KfEngine,
    codepoint: u32,
    x: f32,
    y: f32,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: unique main-actor mutable reference.
        let eng = unsafe { &mut *engine };
        if eng.suggestions.adaptive_learning_enabled() {
            eng.hitboxes.record_confirmed_tap(codepoint, x, y);
        }
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Record a confirmed word-to-word bigram transition when adaptive learning is enabled.
///
/// # Safety
/// `engine`, `prev_utf8`, and `next_utf8` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_record_bigram(
    engine: *const KfEngine,
    prev_utf8: *const c_char,
    next_utf8: *const c_char,
    now_epoch: u64,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || prev_utf8.is_null() || next_utf8.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C strings.
        let prev = match unsafe { CStr::from_ptr(prev_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let next = match unsafe { CStr::from_ptr(next_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        if !eng.suggestions.adaptive_learning_enabled() {
            return KF_OK;
        }
        let Some(pd) = eng.suggestions.personal_dict() else {
            return KF_ERR_IO_OR_FORMAT;
        };
        if pd.record_bigram(prev, next, now_epoch).is_ok() {
            KF_OK
        } else {
            KF_ERR_IO_OR_FORMAT
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Store a personal quantized 16-point swipe template for a confirmed swiped word.
///
/// # Safety
/// `engine`, `word_utf8`, `xs`, and `ys` must be valid non-null pointers with `count` floats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_record_swipe_confirmed(
    engine: *const KfEngine,
    word_utf8: *const c_char,
    xs: *const f32,
    ys: *const f32,
    count: usize,
    now_epoch: u64,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null()
            || word_utf8.is_null()
            || xs.is_null()
            || ys.is_null()
            || !(2..=2048).contains(&count)
        {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string and float buffers.
        let word = match unsafe { CStr::from_ptr(word_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let x_slice = unsafe { std::slice::from_raw_parts(xs, count) };
        let y_slice = unsafe { std::slice::from_raw_parts(ys, count) };
        let points: Vec<(f32, f32)> = x_slice
            .iter()
            .copied()
            .zip(y_slice.iter().copied())
            .collect();
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        if !eng.suggestions.adaptive_learning_enabled() {
            return KF_OK;
        }
        let Some(pd) = eng.suggestions.personal_dict() else {
            return KF_ERR_IO_OR_FORMAT;
        };
        let Some(template) = quantize_swipe_template(&points) else {
            return KF_ERR_INVALID_ARG;
        };
        if pd.record_swipe_template(word, &template, now_epoch).is_ok() {
            KF_OK
        } else {
            KF_ERR_IO_OR_FORMAT
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Record a mild penalty when the user immediately backspaces a swiped word.
///
/// # Safety
/// `engine` and `word_utf8` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_record_swipe_rejected(
    engine: *const KfEngine,
    word_utf8: *const c_char,
    now_epoch: u64,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || word_utf8.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: non-null C string.
        let word = match unsafe { CStr::from_ptr(word_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        if !eng.suggestions.adaptive_learning_enabled() {
            return KF_OK;
        }
        let Some(pd) = eng.suggestions.personal_dict() else {
            return KF_ERR_IO_OR_FORMAT;
        };
        if pd.record_swipe_rejection(word, now_epoch).is_ok() {
            KF_OK
        } else {
            KF_ERR_IO_OR_FORMAT
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Flush learned per-key tap-centroid drift to extension-private SQLite on keyboard dismiss.
///
/// # Safety
/// `engine` must be a valid non-null pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_flush_habits(engine: *mut KfEngine) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: unique main-actor mutable reference.
        let eng = unsafe { &mut *engine };
        if !eng.suggestions.adaptive_learning_enabled() {
            return KF_OK;
        }
        let drift = eng.hitboxes.export_drift();
        if drift.is_empty() {
            return KF_OK;
        }
        let Some(pd) = eng.suggestions.personal_dict_mut() else {
            return KF_ERR_IO_OR_FORMAT;
        };
        if pd.save_tap_drift(&drift).is_ok() {
            KF_OK
        } else {
            KF_ERR_IO_OR_FORMAT
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Clear all learned habits (bigrams, tap drift, swipe templates, non-pinned words).
///
/// # Safety
/// `engine` must be a valid non-null pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_reset_learned_habits(engine: *mut KfEngine) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: unique main-actor mutable reference.
        let eng = unsafe { &mut *engine };
        eng.hitboxes.reset_drift();
        let Some(pd) = eng.suggestions.personal_dict_mut() else {
            return KF_ERR_IO_OR_FORMAT;
        };
        if pd.reset_learned_habits().is_ok() {
            KF_OK
        } else {
            KF_ERR_IO_OR_FORMAT
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Toggle Phase 8 contextual grammar and retroactive repair on or off.
///
/// # Safety
/// `engine` must be a valid non-null pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_set_contextual_grammar(
    engine: *mut KfEngine,
    enabled: bool,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: unique main-actor mutable reference.
        let eng = unsafe { &mut *engine };
        eng.suggestions.set_contextual_grammar(enabled);
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Compute up to 3 tap/next-word suggestions with 2-word context `(prev2, prev)`.
///
/// # Safety
/// All non-null pointers must be valid for the call duration.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_suggest_tap_ctx(
    engine: *const KfEngine,
    prefix_utf8: *const c_char,
    prev_word_utf8: *const c_char,
    prev2_word_utf8: *const c_char,
    suppress_autocorrect: bool,
    out_json_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || out_json_buf.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        let prefix = if prefix_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prefix_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        let prev = if prev_word_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prev_word_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        let prev2 = if prev2_word_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prev2_word_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        let resp = eng.suggestions.suggest_tap_with_context(
            prefix,
            prev,
            prev2,
            suppress_autocorrect,
            eng.dict_mmap.as_deref(),
        );
        match serde_json::to_string(&resp) {
            Ok(json) => write_c_string(&json, out_json_buf, buf_len),
            Err(_) => KF_ERR_IO_OR_FORMAT,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Decode a normalized swipe path with 2-word context `(prev2, prev)`.
///
/// # Safety
/// `engine`, `xs`, `ys`, and `out_json_buf` must be valid non-null pointers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_decode_swipe_ctx(
    engine: *const KfEngine,
    xs: *const f32,
    ys: *const f32,
    count: usize,
    prev_word_utf8: *const c_char,
    prev2_word_utf8: *const c_char,
    out_json_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() || xs.is_null() || ys.is_null() || count == 0 || count > 2048 {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: caller guarantees `xs` and `ys` hold `count` floats.
        let x_slice = unsafe { std::slice::from_raw_parts(xs, count) };
        let y_slice = unsafe { std::slice::from_raw_parts(ys, count) };
        let points: Vec<(f32, f32)> = x_slice
            .iter()
            .copied()
            .zip(y_slice.iter().copied())
            .collect();
        let prev = if prev_word_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prev_word_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        let prev2 = if prev2_word_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prev2_word_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        let resp = eng.suggestions.decode_swipe_with_context(
            &eng.hitboxes,
            &points,
            prev,
            prev2,
            eng.dict_mmap.as_deref(),
        );
        match serde_json::to_string(&resp) {
            Ok(json) => write_c_string(&json, out_json_buf, buf_len),
            Err(_) => KF_ERR_IO_OR_FORMAT,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Evaluate whether `alt_prev` should retroactively repair `chosen_prev` in `(prev2, word, next_word)`.
///
/// # Safety
/// All non-null pointers must be valid for the call duration.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_check_retroactive_repair(
    engine: *const KfEngine,
    prev2_utf8: *const c_char,
    chosen_prev_utf8: *const c_char,
    alt_prev_utf8: *const c_char,
    next_word_utf8: *const c_char,
    out_buf: *mut c_char,
    buf_len: usize,
) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null()
            || chosen_prev_utf8.is_null()
            || alt_prev_utf8.is_null()
            || next_word_utf8.is_null()
            || out_buf.is_null()
        {
            return KF_ERR_INVALID_ARG;
        }
        let prev2 = if prev2_utf8.is_null() {
            ""
        } else {
            // SAFETY: non-null C string.
            match unsafe { CStr::from_ptr(prev2_utf8) }.to_str() {
                Ok(s) => s,
                Err(_) => return KF_ERR_INVALID_ARG,
            }
        };
        // SAFETY: non-null C strings verified above.
        let chosen = match unsafe { CStr::from_ptr(chosen_prev_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let alt = match unsafe { CStr::from_ptr(alt_prev_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        let next = match unsafe { CStr::from_ptr(next_word_utf8) }.to_str() {
            Ok(s) => s,
            Err(_) => return KF_ERR_INVALID_ARG,
        };
        // SAFETY: valid immutable reference.
        let eng = unsafe { &*engine };
        match eng
            .suggestions
            .check_retroactive_repair(prev2, chosen, alt, next)
        {
            Some(fixed) => write_c_string(&fixed, out_buf, buf_len),
            None => KF_ERR_NOT_FOUND,
        }
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

/// Release excess scratch capacity when the iOS keyboard dismisses or receives a memory warning.
///
/// # Safety
/// `engine` must be a valid pointer returned by `kf_engine_create`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kf_engine_shrink_caches(engine: *mut KfEngine) -> i32 {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if engine.is_null() {
            return KF_ERR_INVALID_ARG;
        }
        // SAFETY: unique mutable access during synchronous FFI call.
        let eng = unsafe { &mut *engine };
        eng.hitboxes.shrink_to_fit();
        eng.suggestions.shrink_to_fit();
        KF_OK
    }));
    result.unwrap_or(KF_ERR_PANIC)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn ffi_create_suggest_shrink_destroy() {
        let eng = kf_engine_create();
        assert!(!eng.is_null());
        let prefix = CString::new("teh").expect("cstr");
        let prev = CString::new("").expect("cstr");
        let mut buf = vec![0 as c_char; 256];
        let rc = unsafe {
            kf_engine_suggest_tap(
                eng,
                prefix.as_ptr(),
                prev.as_ptr(),
                false,
                buf.as_mut_ptr(),
                buf.len(),
            )
        };
        assert_eq!(rc, KF_OK);
        let json = unsafe { CStr::from_ptr(buf.as_ptr()) }
            .to_str()
            .expect("utf8");
        assert!(json.contains("\"the\""));
        assert_eq!(unsafe { kf_engine_shrink_caches(eng) }, KF_OK);
        unsafe { kf_engine_destroy(eng) };
    }

    #[test]
    fn ffi_load_dict_mmap_rejects_truncated_kfd1_offsets() {
        let dir = std::env::temp_dir().join("keyforge_ffi_kfd1_reject_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("mkdir");
        let dict_path = dir.join("bad.kfd1");

        // Header passes validate_dict_slice (payload_bytes = 0) but entry_count = 10 requires 40 offset bytes.
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"KFD1");
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&0u16.to_le_bytes());
        bytes.extend_from_slice(&10u32.to_le_bytes());
        bytes.extend_from_slice(&0u32.to_le_bytes());
        std::fs::write(&dict_path, &bytes).expect("write");

        let eng = kf_engine_create();
        assert!(!eng.is_null());
        let c_path = CString::new(dict_path.to_str().expect("utf8")).expect("cstr");
        let mut count: u32 = 99;
        let rc = unsafe { kf_engine_load_dict_mmap(eng, c_path.as_ptr(), &mut count) };
        assert_eq!(rc, KF_ERR_IO_OR_FORMAT);
        assert_eq!(count, 99);

        unsafe { kf_engine_destroy(eng) };
        let _ = std::fs::remove_dir_all(&dir);
    }
}
