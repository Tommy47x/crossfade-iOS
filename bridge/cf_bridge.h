#ifndef CF_BRIDGE_H
#define CF_BRIDGE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Initialize Crossfade portable core.
// `data_dir`: writable app directory (e.g. Application Support/crossfade on iOS)
//             where browser.json and core_cache.db are stored.
// `prefer_aac`: true on iOS/macOS so AVPlayer receives AAC (.m4a) or HLS streams.
bool cf_init(const char *data_dir, bool prefer_aac);

// Cleanly close SQLite cache and reset session state.
void cf_shutdown(void);

// Free any heap-allocated UTF-8 JSON string returned by cf_* functions.
void cf_free_string(char *str);

// Authentication management (backed by browser.json + SAPISIDHASH).
bool cf_is_authenticated(void);
bool cf_save_browser_cookies(const char *cookie_header, const char *user_agent);
void cf_sign_out(void);
void cf_reset_session(void);
bool cf_warm_session(void);

// SQLite metadata & lyrics cache controls.
void cf_clear_cache(void);
long long cf_cache_entry_count(void);

// All functions below return a heap-allocated UTF-8 JSON envelope:
//   Success: {"ok":true,"data":<payload>}
//   Failure: {"ok":false,"error":"<message>"}
// Callers MUST release the returned pointer with cf_free_string().

char *cf_home(int limit);
char *cf_home_more(const char *continuation, int limit);

char *cf_search_songs(const char *query, int limit);
char *cf_search_all(const char *query, int limit);
char *cf_suggest(const char *query);

char *cf_resolve_audio(const char *video_id);
char *cf_fetch_meta(const char *video_id);
char *cf_radio(const char *video_id, int limit);

char *cf_album(const char *browse_id);
char *cf_artist(const char *browse_id);
char *cf_artist_songs(const char *browse_id, int offset, int count);
char *cf_playlist(const char *playlist_id);

char *cf_lyrics(const char *video_id, const char *target_lang);

char *cf_library_playlists(void);
char *cf_rate_song(const char *video_id, const char *rating);

char *cf_diagnostics(void);

#ifdef __cplusplus
}
#endif

#endif // CF_BRIDGE_H
