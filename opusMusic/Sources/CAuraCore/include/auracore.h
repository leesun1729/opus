#ifndef AURACORE_H
#define AURACORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque handle to the Rust core.
typedef struct AuraCore AuraCore;

/// Every function that returns `char *` returns a heap-allocated UTF-8 JSON envelope:
///   {"ok": true,  "data": <payload>, "error": null}
///   {"ok": false, "data": null,      "error": "<message>"}
/// The caller owns the string and must release it with `aura_string_free`.

char *aura_version(void);
void aura_string_free(char *s);

AuraCore *aura_core_new(const char *config_dir);
void aura_core_free(AuraCore *core);

// ── search / resolve / media ──
char *aura_search(AuraCore *core, const char *source, const char *query, int32_t limit);
char *aura_resolve(AuraCore *core, const char *track_json);
char *aura_fetch_cover(AuraCore *core, const char *url, const char *key);
char *aura_fetch_lyrics(AuraCore *core, const char *track_json);
char *aura_waveform(AuraCore *core, const char *path, const char *key);

// ── queue ──
char *aura_queue_state(AuraCore *core);
char *aura_queue_play(AuraCore *core, const char *tracks_json, int32_t start_index);
char *aura_queue_enqueue(AuraCore *core, const char *track_json);
char *aura_queue_play_next(AuraCore *core, const char *track_json);
char *aura_queue_jump(AuraCore *core, int32_t index);
char *aura_queue_remove(AuraCore *core, int32_t index);
char *aura_queue_move_upcoming(AuraCore *core, int32_t from, int32_t to);
char *aura_queue_next(AuraCore *core, int32_t ended);
char *aura_queue_previous(AuraCore *core);
char *aura_queue_set_shuffle(AuraCore *core, int32_t shuffle);
char *aura_queue_set_repeat(AuraCore *core, const char *mode);
char *aura_queue_clear(AuraCore *core);

// ── library ──
char *aura_library_state(AuraCore *core);
char *aura_library_create_playlist(AuraCore *core, const char *name);
char *aura_library_delete_playlist(AuraCore *core, const char *id);
char *aura_library_rename_playlist(AuraCore *core, const char *id, const char *name);
char *aura_library_set_playlist_cover(AuraCore *core, const char *id, const char *cover_url);
char *aura_library_add_tracks(AuraCore *core, const char *playlist_id, const char *tracks_json);
char *aura_library_remove_track(AuraCore *core, const char *playlist_id, const char *track_key);
char *aura_library_move_track(AuraCore *core, const char *playlist_id, int32_t from, int32_t to);
char *aura_library_toggle_favorite(AuraCore *core, const char *track_json);
char *aura_library_record_play(AuraCore *core, const char *track_json);
char *aura_import_playlist(AuraCore *core, const char *request_json);

// ── bootstrap / cache ──
char *aura_bootstrap(AuraCore *core);
char *aura_warmup(AuraCore *core);
char *aura_cache_stats(AuraCore *core);
char *aura_cache_clear(AuraCore *core, const char *what);

// ── accounts & discovery ──
char *aura_accounts_state(AuraCore *core);
char *aura_account_qr_create(AuraCore *core, const char *platform);
char *aura_account_qr_poll(AuraCore *core, const char *platform, const char *key);
char *aura_account_login_cookie(AuraCore *core, const char *platform, const char *raw_cookie);
char *aura_account_logout(AuraCore *core, const char *platform);
char *aura_account_refresh(AuraCore *core, const char *platform);
char *aura_discover_home(AuraCore *core);
char *aura_fetch_remote_playlist(AuraCore *core, const char *source, const char *playlist_id);

#ifdef __cplusplus
}
#endif

#endif
