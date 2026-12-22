#pragma once

#include <string>
#include <vector>

// Native YouTube Music browse commands. Each returns the exact JSON shape the
// Python backend produces, so the existing C++ parsers in src/net/ytdlp.cpp do
// not change. A false return (or an error string) tells the router to fall
// back to Python.
namespace native
{
// Configure the directory containing browser.json (mobile sandbox safe).
void set_config_dir(const std::string &dir);
std::string get_config_dir();
bool has_saved_auth();
std::string load_account_cookies();
std::string compute_sapisid_hash(const std::string &cookies, long long timestamp);

bool suggest(const std::string &query, std::string &json, std::string &error);
bool album(const std::string &browse_id, std::string &json, std::string &error);
bool artist(const std::string &browse_id, std::string &json, std::string &error);
bool artist_songs(const std::string &browse_id, int offset, int count,
                  std::string &json, std::string &error);
bool playlist(const std::string &playlist_id, std::string &json,
              std::string &error);
bool radio(const std::string &video_id, int limit, std::string &json,
           std::string &error);
bool home(int limit, std::string &json, std::string &error);
// Next page of the personalized Home feed. `json` has the same shape as
// home(): {tracks:[...], continuation:"..."}.
bool home_more(const std::string &continuation, int limit, std::string &json,
               std::string &error);
bool album_of(const std::string &video_id, std::string &json, std::string &error);
bool artist_of(const std::string &video_id, std::string &json, std::string &error);
bool search_all(const std::string &query, int limit, std::string &json,
                std::string &error);
bool library_playlists(std::string &json, std::string &error);
bool lyrics(const std::string &video_id, const std::string &target_lang,
            std::string &json, std::string &error);

struct LyricWord
{
    int start_ms = 0;
    int end_ms = 0;
    std::string text;
};

struct LyricLine
{
    int start_ms = 0;
    int end_ms = 0;
    std::string text;
    std::vector<LyricWord> words;
    std::string bg_text;
    std::vector<LyricWord> bg_words;
    bool is_background = false;
    std::string agent;
    std::string translation;
    std::string bg_translation;
    std::string romanization;
};

bool is_valid_lrc_red_url(const std::string &url, std::string &normalized_url);
std::string clean_artist_name(const std::string &artist);
std::string clean_song_title(const std::string &title, const std::string &artist = "");
double title_artist_score(const std::string &cand_title,
                          const std::string &cand_artist,
                          const std::string &want_title,
                          const std::string &want_artist);
std::vector<LyricLine> parse_ttml(const std::string &xml);
std::vector<LyricLine> parse_rich_lrc(const std::string &lrc);
std::vector<LyricLine> parse_lrclib_yaml(const std::string &yaml,
                                         std::string &out_language,
                                         bool &out_instrumental);
std::string parse_ytm_lyrics_json(const std::string &ytm_response_json);
std::string parse_simpmusic_lyrics_json(const std::string &simpmusic_response_json,
                                        const std::string &title,
                                        const std::string &artist,
                                        int duration);
std::string parse_lrclib_search_json(const std::string &lrclib_array_json,
                                     const std::string &title,
                                     const std::string &artist,
                                     int duration);
std::string serialize_lyrics_json(const std::vector<LyricLine> &lines,
                                  const std::string &source,
                                  const std::string &language,
                                  const std::string &translation_state,
                                  const std::string &translation_lang,
                                  int version = 9);
// Song "About" data: description, view count, publish date and category from
// the same player/microformat response as the meta lookup.
bool song_about(const std::string &video_id, std::string &json, std::string &error);

// Unison-only probe that succeeds only when the payload has word timings.
bool word_lyrics(const std::string &video_id, std::string &json, std::string &error);
// Speculative prefetch: resolve several ids concurrently on the native path.
// Produces the Python reply's bare [{"id","url"}] array.
bool prefetch_urls(const std::vector<std::string> &video_ids, std::string &json,
                   std::string &error);

// Official music video for a song: the song's own upload when it is already a
// video, otherwise the best official match. Produces the Python reply shape
// (ok, videoId, title, artist, durationSec, matched, self).
bool musicvideo(const std::string &video_id, std::string &json, std::string &error);

bool podcasts_search(const std::string &query, std::string &json, std::string &error);
bool podcast(const std::string &browse_id, std::string &json, std::string &error);
bool podcasts_library(std::string &json, std::string &error);
bool episodes_later(std::string &json, std::string &error);

// Account writes. Each takes the raw JSON payload the C++ side already sends
// (the same one the Python backend receives) and returns {"status":"ok"} or
// {"status":"ok","playlistId":"..."} on success.
bool rate_song(const std::string &payload, std::string &json, std::string &error);
bool create_playlist(const std::string &payload, std::string &json,
                     std::string &error);
bool delete_playlist(const std::string &payload, std::string &json,
                     std::string &error);
bool edit_playlist(const std::string &payload, std::string &json,
                   std::string &error);
bool add_playlist_items(const std::string &payload, std::string &json,
                        std::string &error);
bool remove_playlist_items(const std::string &payload, std::string &json,
                           std::string &error);
} // namespace native
