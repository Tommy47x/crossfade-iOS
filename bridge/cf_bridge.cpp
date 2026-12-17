#include "cf_bridge.h"

#include "browse.h"
#include "cache_db.h"
#include "http.h"
#include "innertube.h"
#include "native_util.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>
#ifndef _WIN32
#include <sys/stat.h>
#endif

namespace
{
constexpr long long kTtlLyricsSec = 7LL * 24 * 3600;
constexpr long long kTtlAlbumSec = 12LL * 3600;
constexpr long long kTtlArtistSec = 6LL * 3600;
constexpr long long kTtlPlaylistSec = 2LL * 3600;

char *dup_string(const std::string &s)
{
    char *buf = static_cast<char *>(std::malloc(s.size() + 1));
    if (!buf)
        return nullptr;
    std::memcpy(buf, s.data(), s.size());
    buf[s.size()] = '\0';
    return buf;
}

char *ok_envelope(const std::string &raw_json)
{
    const std::string payload = raw_json.empty() ? "null" : raw_json;
    return dup_string("{\"ok\":true,\"data\":" + payload + "}");
}

char *err_envelope(const std::string &message)
{
    const std::string msg = message.empty() ? "Unknown backend error" : message;
    return dup_string("{\"ok\":false,\"error\":\"" + native::util::escape(msg) + "\"}");
}

std::string safe_str(const char *s)
{
    return s ? std::string(s) : std::string();
}
} // namespace

extern "C" {

bool cf_init(const char *data_dir, bool prefer_aac)
{
    native::set_prefer_aac(prefer_aac);
    const std::string dir = safe_str(data_dir);
    if (dir.empty())
        return false;

    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    if (ec)
        return false;

    native::set_config_dir(dir);
    std::string db_err;
    return core_cache::init(dir + "/core_cache.db", db_err);
}

void cf_shutdown(void)
{
    core_cache::shutdown();
    native::reset_session();
}

void cf_free_string(char *str)
{
    if (str)
        std::free(str);
}

bool cf_is_authenticated(void)
{
    return native::has_saved_auth();
}

bool cf_save_browser_cookies(const char *cookie_header, const char *user_agent)
{
    const std::string raw_cookies = safe_str(cookie_header);
    const std::string raw_ua = safe_str(user_agent);
    auto has_ctl = [](const std::string &s) {
        for (unsigned char c : s)
        {
            if (c == '\r' || c == '\n' || c == '\0')
                return true;
        }
        return false;
    };
    if (has_ctl(raw_cookies) || has_ctl(raw_ua))
        return false;

    const std::string cookies = native::util::trim(raw_cookies);
    if (cookies.empty())
        return false;

    const std::string dir = native::get_config_dir();
    if (dir.empty())
        return false;

    std::error_code ec;
    std::filesystem::create_directories(dir, ec);

    const std::string ua = native::util::trim(raw_ua).empty()
                               ? std::string(native::web_user_agent())
                               : native::util::trim(raw_ua);

    const std::string json =
        "{\n"
        "  \"cookie\": \"" + native::util::escape(cookies) + "\",\n"
        "  \"user-agent\": \"" + native::util::escape(ua) + "\",\n"
        "  \"x-goog-authuser\": \"0\",\n"
        "  \"accept-language\": \"en-US,en;q=0.9\"\n"
        "}\n";

    const std::string tmp_path = dir + "/browser.json.tmp";
    const std::string final_path = dir + "/browser.json";
    {
        std::ofstream out(tmp_path, std::ios::binary | std::ios::trunc);
        if (!out.good())
            return false;
        out.write(json.data(), static_cast<std::streamsize>(json.size()));
        out.flush();
        if (!out.good())
            return false;
    }
#ifndef _WIN32
    ::chmod(tmp_path.c_str(), 0600);
#endif
    std::filesystem::rename(tmp_path, final_path, ec);
    if (ec)
        return false;
#ifndef _WIN32
    ::chmod(final_path.c_str(), 0600);
#endif

    native::reset_session();
    return native::has_saved_auth();
}

void cf_sign_out(void)
{
    const std::string dir = native::get_config_dir();
    if (!dir.empty())
    {
        std::error_code ec;
        std::filesystem::remove(dir + "/browser.json", ec);
    }
    native::reset_session();
}

void cf_reset_session(void)
{
    native::reset_session();
}

bool cf_warm_session(void)
{
    std::string cookies, visitor, err;
    return native::get_session(cookies, visitor, err);
}

void cf_clear_cache(void)
{
    core_cache::clear_all();
}

long long cf_cache_entry_count(void)
{
    return core_cache::entry_count();
}

char *cf_home(int limit)
{
    std::string json, err;
    if (!native::home(limit, json, err))
    {
        // Offline fallback: return last cached home feed if available.
        std::string cached;
        if (core_cache::get("home", "feed", 0, cached))
            return ok_envelope(cached);
        return err_envelope(err);
    }
    core_cache::put("home", "feed", json);
    return ok_envelope(json);
}

char *cf_home_more(const char *continuation, int limit)
{
    std::string json, err;
    if (!native::home_more(safe_str(continuation), limit, json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_search_songs(const char *query, int limit)
{
    std::string json, err;
    if (!native::search(safe_str(query), limit, json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_search_all(const char *query, int limit)
{
    std::string json, err;
    if (!native::search_all(safe_str(query), limit, json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_suggest(const char *query)
{
    std::string json, err;
    if (!native::suggest(safe_str(query), json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_resolve_audio(const char *video_id)
{
    const std::string vid = safe_str(video_id);
    if (vid.empty())
        return err_envelope("Missing video_id");

    const native::StreamResult res = native::resolve_audio(vid);
    if (!res.ok)
        return err_envelope(res.error.empty() ? res.trace.reason : res.error);

    std::string payload =
        "{\"url\":\"" + native::util::escape(res.url) +
        "\",\"itag\":" + std::to_string(res.itag) +
        ",\"mime\":\"" + native::util::escape(res.mime) +
        "\",\"bitrate\":" + std::to_string(res.bitrate) +
        ",\"duration_sec\":" + std::to_string(res.duration_sec) +
        ",\"hls\":" + (res.hls ? "true" : "false") +
        ",\"user_agent\":\"" + native::util::escape(native::stream_user_agent()) + "\"}";
    return ok_envelope(payload);
}

char *cf_fetch_meta(const char *video_id)
{
    const std::string vid = safe_str(video_id);
    std::string cached;
    if (core_cache::get("meta", vid, kTtlAlbumSec, cached))
        return ok_envelope(cached);

    std::string json, err;
    if (!native::fetch_meta(vid, json, err))
        return err_envelope(err);
    core_cache::put("meta", vid, json);
    return ok_envelope(json);
}

char *cf_radio(const char *video_id, int limit)
{
    std::string json, err;
    if (!native::radio(safe_str(video_id), limit, json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_album(const char *browse_id)
{
    const std::string bid = safe_str(browse_id);
    std::string cached;
    if (core_cache::get("album", bid, kTtlAlbumSec, cached))
        return ok_envelope(cached);

    std::string json, err;
    if (!native::album(bid, json, err))
    {
        if (core_cache::get("album", bid, 0, cached))
            return ok_envelope(cached);
        return err_envelope(err);
    }
    core_cache::put("album", bid, json);
    return ok_envelope(json);
}

char *cf_artist(const char *browse_id)
{
    const std::string bid = safe_str(browse_id);
    std::string cached;
    if (core_cache::get("artist", bid, kTtlArtistSec, cached))
        return ok_envelope(cached);

    std::string json, err;
    if (!native::artist(bid, json, err))
    {
        if (core_cache::get("artist", bid, 0, cached))
            return ok_envelope(cached);
        return err_envelope(err);
    }
    core_cache::put("artist", bid, json);
    return ok_envelope(json);
}

char *cf_artist_songs(const char *browse_id, int offset, int count)
{
    std::string json, err;
    if (!native::artist_songs(safe_str(browse_id), offset, count, json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_playlist(const char *playlist_id)
{
    const std::string pid = safe_str(playlist_id);
    std::string cached;
    if (core_cache::get("playlist", pid, kTtlPlaylistSec, cached))
        return ok_envelope(cached);

    std::string json, err;
    if (!native::playlist(pid, json, err))
    {
        if (core_cache::get("playlist", pid, 0, cached))
            return ok_envelope(cached);
        return err_envelope(err);
    }
    core_cache::put("playlist", pid, json);
    return ok_envelope(json);
}

char *cf_lyrics(const char *video_id, const char *target_lang)
{
    const std::string vid = safe_str(video_id);
    const std::string lang = safe_str(target_lang).empty() ? "en" : safe_str(target_lang);
    const std::string cache_key = vid + ":" + lang;

    auto has_corrupt_markup_or_entities = [](const std::string &payload) {
        if (payload.find("<span") != std::string::npos ||
            payload.find("<\\/span") != std::string::npos ||
            payload.find("\\u003cspan") != std::string::npos ||
            payload.find("\\u003Cspan") != std::string::npos)
            return true;
        static const char *kEntities[] = {
            "&#", "&apos;", "&quot;", "&amp;", "&lt;", "&gt;", "&nbsp;",
            "&rsquo;", "&lsquo;", "&rdquo;", "&ldquo;", "&mdash;", "&ndash;", "&hellip;",
            "\"text\":\"v1:", "\"text\":\"v2:", "\"text\":\"v3:",
            "\"text\":\"V1:", "\"text\":\"V2:", "\"text\":\"[v1]", "\"text\":\"[v2]"};
        for (const char *ent : kEntities)
            if (payload.find(ent) != std::string::npos)
                return true;
        return false;
    };
    auto is_stale_cache = [&](const std::string &payload) {
        if (has_corrupt_markup_or_entities(payload))
            return true;
        // Re-fetch pre-v8 cached lyrics so strict lyrics matching & provider
        // prioritization (LRCLIB before SimpMusic + vote/artist guards) apply.
        if (payload.find("\"version\":2") != std::string::npos ||
            payload.find("\"version\":3") != std::string::npos ||
            payload.find("\"version\":4") != std::string::npos ||
            payload.find("\"version\":5") != std::string::npos ||
            payload.find("\"version\":6") != std::string::npos ||
            payload.find("\"version\":7") != std::string::npos ||
            payload.find("\"version\":8") != std::string::npos)
            return true;
        return false;
    };

    std::string cached;
    if (core_cache::get("lyrics", cache_key, kTtlLyricsSec, cached) &&
        !is_stale_cache(cached))
        return ok_envelope(cached);

    std::string json, err;
    if (!native::lyrics(vid, lang, json, err))
    {
        if (core_cache::get("lyrics", cache_key, 0, cached) &&
            !has_corrupt_markup_or_entities(cached))
            return ok_envelope(cached);
        return err_envelope(err);
    }
    if (json.find("\"none\":true") == std::string::npos)
        core_cache::put("lyrics", cache_key, json);
    return ok_envelope(json);
}

char *cf_library_playlists(void)
{
    std::string json, err;
    if (!native::library_playlists(json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_rate_song(const char *video_id, const char *rating)
{
    const std::string vid = safe_str(video_id);
    const std::string rate = safe_str(rating).empty() ? "LIKE" : safe_str(rating);
    const std::string payload =
        "{\"videoId\":\"" + native::util::escape(vid) +
        "\",\"rating\":\"" + native::util::escape(rate) + "\"}";
    std::string json, err;
    if (!native::rate_song(payload, json, err))
        return err_envelope(err);
    return ok_envelope(json);
}

char *cf_diagnostics(void)
{
    const native::SessionInfo s = native::session_info();
    const auto traces = native::recent_traces();

    std::string tr_json = "[";
    const std::size_t limit = std::min<std::size_t>(traces.size(), 12);
    for (std::size_t i = 0; i < limit; ++i)
    {
        if (i)
            tr_json += ",";
        const auto &t = traces[i];
        tr_json += "{\"client\":\"" + native::util::escape(t.client) +
                   "\",\"video_id\":\"" + native::util::escape(t.video_id) +
                   "\",\"status\":\"" + native::util::escape(t.status) +
                   "\",\"itag\":" + std::to_string(t.itag) +
                   ",\"ms\":" + std::to_string(t.total_ms > 0 ? t.total_ms : t.player_ms) +
                   ",\"error\":\"" + native::util::escape(t.error) + "\"}";
    }
    tr_json += "]";

    std::string payload =
        "{\"http_available\":" + std::string(native::http_available() ? "true" : "false") +
        ",\"prefer_aac\":" + std::string(native::prefer_aac() ? "true" : "false") +
        ",\"authenticated\":" + std::string(native::has_saved_auth() ? "true" : "false") +
        ",\"cache_entries\":" + std::to_string(core_cache::entry_count()) +
        ",\"session_valid\":" + std::string(s.valid ? "true" : "false") +
        ",\"session_cookies\":" + std::to_string(s.cookies) +
        ",\"traces\":" + tr_json + "}";
    return ok_envelope(payload);
}

} // extern "C"
