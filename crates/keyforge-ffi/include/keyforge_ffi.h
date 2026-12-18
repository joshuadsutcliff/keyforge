#ifndef KEYFORGE_FFI_H
#define KEYFORGE_FFI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct KfEngine KfEngine;

enum {
    KF_OK = 0,
    KF_ERR_INVALID_ARG = -1,
    KF_ERR_PANIC = -2,
    KF_ERR_IO_OR_FORMAT = -3,
    KF_ERR_BUFFER_TOO_SMALL = -4,
    KF_ERR_NOT_FOUND = -5
};

KfEngine *kf_engine_create(void);
void kf_engine_destroy(KfEngine *engine);
int32_t kf_engine_open_personal_dict(KfEngine *engine, const char *utf8_db_path);
int32_t kf_engine_load_dict_mmap(KfEngine *engine, const char *utf8_path, uint32_t *out_entry_count);
int32_t kf_engine_resolve_tap(const KfEngine *engine, float x, float y, uint32_t *out_codepoint);
int32_t kf_engine_suggest_tap(
    const KfEngine *engine,
    const char *prefix_utf8,
    const char *prev_word_utf8,
    bool suppress_autocorrect,
    char *out_json_buf,
    size_t buf_len
);
int32_t kf_engine_decode_swipe(
    const KfEngine *engine,
    const float *xs,
    const float *ys,
    size_t count,
    const char *prev_word_utf8,
    char *out_json_buf,
    size_t buf_len
);
int32_t kf_engine_register_lexicon_word(KfEngine *engine, const char *word_utf8);
int32_t kf_engine_personal_word_action(const KfEngine *engine, const char *word_utf8, int32_t action);
int32_t kf_engine_ban_replacement(const KfEngine *engine, const char *raw_utf8, const char *bad_utf8);
int32_t kf_engine_load_snippets_json(KfEngine *engine, const char *json_utf8);
int32_t kf_engine_expand_trigger(
    const KfEngine *engine,
    const char *trigger_utf8,
    int32_t year,
    uint32_t month,
    uint32_t day,
    uint32_t hour,
    uint32_t minute,
    char *out_buf,
    size_t buf_len
);
int32_t kf_utils_eval_inline(const char *expr_utf8, char *out_buf, size_t buf_len);
int32_t kf_utils_search_emojis(const char *query_utf8, size_t limit, char *out_json_buf, size_t buf_len);
int32_t kf_utils_predict_emoji(const char *word_utf8, char *out_buf, size_t buf_len);
bool kf_utils_is_likely_otp(const char *text_utf8);
int32_t kf_engine_set_languages(KfEngine *engine, const char *csv_utf8);
int32_t kf_engine_set_adaptive_learning(KfEngine *engine, bool enabled);
int32_t kf_engine_record_tap_confirmed(KfEngine *engine, uint32_t codepoint, float x, float y);
int32_t kf_engine_record_bigram(const KfEngine *engine, const char *prev_utf8, const char *next_utf8, uint64_t now_epoch);
int32_t kf_engine_record_swipe_confirmed(
    const KfEngine *engine,
    const char *word_utf8,
    const float *xs,
    const float *ys,
    size_t count,
    uint64_t now_epoch
);
int32_t kf_engine_record_swipe_rejected(const KfEngine *engine, const char *word_utf8, uint64_t now_epoch);
int32_t kf_engine_flush_habits(KfEngine *engine);
int32_t kf_engine_reset_learned_habits(KfEngine *engine);
int32_t kf_engine_set_contextual_grammar(KfEngine *engine, bool enabled);
int32_t kf_engine_suggest_tap_ctx(
    const KfEngine *engine,
    const char *prefix_utf8,
    const char *prev_word_utf8,
    const char *prev2_word_utf8,
    bool suppress_autocorrect,
    char *out_json_buf,
    size_t buf_len
);
int32_t kf_engine_decode_swipe_ctx(
    const KfEngine *engine,
    const float *xs,
    const float *ys,
    size_t count,
    const char *prev_word_utf8,
    const char *prev2_word_utf8,
    char *out_json_buf,
    size_t buf_len
);
int32_t kf_engine_check_retroactive_repair(
    const KfEngine *engine,
    const char *prev2_utf8,
    const char *chosen_prev_utf8,
    const char *alt_prev_utf8,
    const char *next_word_utf8,
    char *out_buf,
    size_t buf_len
);
int32_t kf_engine_shrink_caches(KfEngine *engine);

#ifdef __cplusplus
}
#endif

#endif /* KEYFORGE_FFI_H */
