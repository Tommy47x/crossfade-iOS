#include "browse.h"

#include "http.h"
#include "innertube.h"
#include "json_value.h"
#include "native_util.h"
#include "sha1.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <functional>
#include <mutex>
#include <thread>
#include <string>
#include <vector>

// ----------------------------------------------------------------------
// YouTube Music browse/search/suggestion commands, without Python.
//
// The public music.youtube.com endpoints (browse, next, search, suggestions)
// return nested renderer trees. These helpers walk for the renderer they need
// instead of hard-coding a path: YouTube reshuffles shelf nesting regularly,
// and a fixed path then silently parses nothing.
//
// Auth is optional. When browser.json exists (the same file the Python
// backend imports), its cookies are sent and a fresh SAPISIDHASH is computed;
// without it the same endpoints still serve public content anonymously.
// ----------------------------------------------------------------------

namespace native
{
namespace
{
using util::escape;
using util::looks_duration;
using util::parse_duration;
using util::Part;
using util::Row;
using util::runs_parts;
using util::runs_text;
using util::trim;

constexpr const char *kMusicClientVersion = "1.20241104.01.00";
constexpr const char *kMusicOrigin = "https://music.youtube.com";

std::mutex g_config_dir_mutex;
std::string g_override_config_dir;

std::string config_dir()
{
    {
        std::lock_guard<std::mutex> lock(g_config_dir_mutex);
        if (!g_override_config_dir.empty())
            return g_override_config_dir;
    }
    if (const char *env = std::getenv("P100_CONFIG_DIR"))
        if (*env)
            return env;
#ifdef _WIN32
    const char *appdata = std::getenv("APPDATA");
    return std::string(appdata ? appdata : ".") + "/crossfade";
#else
    if (const char *xdg = std::getenv("XDG_CONFIG_HOME"))
        if (*xdg)
            return std::string(xdg) + "/crossfade";
    const char *home = std::getenv("HOME");
    return std::string(home ? home : ".") + "/.config/crossfade";
#endif
}

bool read_file(const std::string &path, std::string &out)
{
    std::ifstream in(path, std::ios::binary);
    if (!in.good())
        return false;
    out.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    return !out.empty();
}

std::string sha1_hex(const std::string &text)
{
    return sha1_hex_portable(text);
}

std::string cookie_value(const std::string &cookies, const std::string &name)
{
    std::size_t pos = 0;
    while (pos < cookies.size())
    {
        const std::size_t end = cookies.find(';', pos);
        std::string pair = cookies.substr(pos, end == std::string::npos ? std::string::npos
                                                                        : end - pos);
        pair = trim(pair);
        const std::size_t eq = pair.find('=');
        if (eq != std::string::npos && pair.substr(0, eq) == name)
            return pair.substr(eq + 1);
        if (end == std::string::npos)
            break;
        pos = end + 1;
    }
    return {};
}

// browser.json: the header map the Python backend uses. The stored
// authorization expires (its timestamp is part of the hash), so recompute it
// from the SAPISID cookies when possible and keep the file's value as a
// fallback for builds without OpenSSL.
struct WebAuth
{
    std::string cookie;
    std::string authorization;
    std::string user_agent;
    std::string authuser = "0";
    std::string language = "en-US,en;q=0.9";
    bool loaded = false;
};

std::string sapisid_hash_for(const std::string &cookies, long long ts)
{
    std::string sapisid = cookie_value(cookies, "SAPISID");
    if (sapisid.empty())
        sapisid = cookie_value(cookies, "__Secure-3PAPISID");
    if (sapisid.empty())
        return {};
    std::string out = "SAPISIDHASH " + std::to_string(ts) + "_" +
                      sha1_hex(std::to_string(ts) + " " + sapisid + " " + kMusicOrigin);
    for (const auto &pair : {std::make_pair("__Secure-1PAPISID", "SAPISID1PHASH"),
                             std::make_pair("__Secure-3PAPISID", "SAPISID3PHASH")})
    {
        const std::string value = cookie_value(cookies, pair.first);
        if (value.empty())
            continue;
        out += " " + std::string(pair.second) + " " + std::to_string(ts) + "_" +
               sha1_hex(std::to_string(ts) + " " + value + " " + kMusicOrigin);
    }
    return out;
}

std::string sapisid_hash(const WebAuth &auth)
{
    return sapisid_hash_for(auth.cookie, (long long)std::time(nullptr));
}

WebAuth load_auth()
{
    WebAuth auth;
    std::string text;
    if (!read_file(config_dir() + "/browser.json", text))
        return auth;
    jsonv::Value root;
    std::string parse_error;
    if (!jsonv::Value::parse(text, root, parse_error) || !root.is_object())
        return auth;
    auth.cookie = root.str("cookie");
    auth.authorization = root.str("authorization");
    auth.user_agent = root.str("user-agent");
    const std::string authuser = root.str("x-goog-authuser");
    if (!authuser.empty())
        auth.authuser = authuser;
    const std::string language = root.str("accept-language");
    if (!language.empty())
        auth.language = language;
    auth.loaded = !auth.cookie.empty();
    const std::string fresh = sapisid_hash(auth);
    if (!fresh.empty())
        auth.authorization = fresh;
    return auth;
}

std::string web_context(const std::string &visitor)
{
    std::string ctx = "\"context\":{\"client\":{\"clientName\":\"WEB_REMIX\","
                      "\"clientVersion\":\"";
    ctx += kMusicClientVersion;
    ctx += "\",\"hl\":\"en\",\"gl\":\"US\"";
    if (!visitor.empty())
        ctx += ",\"visitorData\":\"" + escape(visitor) + "\"";
    ctx += "}}";
    return ctx;
}

struct WebReply
{
    jsonv::Value root;
    ResolveTrace trace;
};

// POST one youtubei/v1/<endpoint> call. `fields` is the body without the
// context, e.g. "\"browseId\":\"MPREb_x\"".
bool web_call(const std::string &endpoint, const std::string &fields, WebReply &reply,
             std::string &error)
{
    if (!http_available())
    {
        error = "native backend needs TLS (OpenSSL)";
        return false;
    }
    reply.trace = ResolveTrace{};
    reply.trace.client = "WEB_REMIX";
    reply.trace.epoch_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                               std::chrono::system_clock::now().time_since_epoch())
                               .count();
    const auto start = std::chrono::steady_clock::now();

    // Browse/search work anonymously (and do not need VISITOR_DATA), so use
    // an already-open watch-page session when there is one and never open a
    // new one just for a browse request: that would add ~1 s to the first
    // search/album click after launch.
    std::string session_cookies, visitor;
    reply.trace.session_hit = peek_session(session_cookies, visitor);
    const WebAuth auth = load_auth();
    std::string cookie_jar = auth.cookie.empty() ? session_cookies : auth.cookie;

    std::vector<HttpHeader> headers = {
        {"User-Agent", auth.user_agent.empty() ? web_user_agent() : auth.user_agent},
        {"X-YouTube-Client-Name", "67"},
        {"X-YouTube-Client-Version", kMusicClientVersion},
        {"Origin", kMusicOrigin},
        {"Referer", std::string(kMusicOrigin) + "/"},
        {"Accept", "*/*"},
        {"Accept-Language", auth.language},
    };
    if (!auth.authorization.empty())
        headers.push_back({"Authorization", auth.authorization});
    if (!auth.authuser.empty())
        headers.push_back({"X-Goog-AuthUser", auth.authuser});
    if (!visitor.empty())
        headers.push_back({"X-Goog-Visitor-Id", visitor});

    const std::string body = "{" + web_context(visitor) +
                             (fields.empty() ? "" : "," + fields) + "}";
    const HttpResult res = http_post_json(
        std::string("https://music.youtube.com/youtubei/v1/") + endpoint +
            "?prettyPrint=false",
        body, headers, cookie_jar);
    reply.trace.player_ms = res.ms;
    reply.trace.player_bytes = res.bytes;
    if (!res.ok)
    {
        reply.trace.error = endpoint + ": " + (res.error.empty() ? std::to_string(res.status)
                                                                : res.error);
        error = reply.trace.error;
        record_trace(reply.trace);
        return false;
    }
    std::string parse_error;
    if (!jsonv::Value::parse(res.body, reply.root, parse_error))
    {
        reply.trace.error = endpoint + " json: " + parse_error;
        error = reply.trace.error;
        record_trace(reply.trace);
        return false;
    }
    reply.trace.total_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                               std::chrono::steady_clock::now() - start)
                               .count();
    return true;
}

void finish_trace(WebReply &reply, const std::string &status, int count)
{
    reply.trace.status = status;
    reply.trace.formats = count;
    record_trace(reply.trace);
}

const jsonv::Value *find_renderer(const jsonv::Value &root, const char *key)
{
    std::vector<const jsonv::Value *> found;
    util::collect_renderer(root, key, found);
    return found.empty() ? nullptr : found.front();
}

void collect_all(const jsonv::Value &root, const char *key,
                 std::vector<const jsonv::Value *> &out)
{
    util::collect_renderer(root, key, out);
}

std::string find_string(const jsonv::Value &value, const char *key, int depth = 0)
{
    if (depth > 32)
        return {};
    if (value.is_object())
    {
        const jsonv::Value &v = value[key];
        if (v.is_string())
            return v.as_string();
        for (const auto &kv : value.members())
        {
            const std::string r = find_string(kv.second, key, depth + 1);
            if (!r.empty())
                return r;
        }
    }
    else if (value.is_array())
    {
        for (std::size_t i = 0; i < value.size(); ++i)
        {
            const std::string r = find_string(value.at(i), key, depth + 1);
            if (!r.empty())
                return r;
        }
    }
    return {};
}

std::string first_int_text(const std::vector<std::string> &parts, const char *word,
                           int *number = nullptr)
{
    for (const std::string &p : parts)
    {
        if (p.find(word) == std::string::npos)
            continue;
        int value = 0;
        for (char c : p)
        {
            if (c >= '0' && c <= '9')
                value = value * 10 + (c - '0');
            else if (value > 0)
                break;
        }
        if (number)
            *number = value;
        return p;
    }
    return {};
}

std::string field_text(const jsonv::Value &section, const char *field)
{
    return trim(runs_text(section.get(field).get("runs")));
}


} // namespace

// Home pagination is section-level: YouTube returns a sectionListRenderer
// token, and each continuation page appends more shelves. find_continuation()
// prefers item-level tokens (a single shelf's "show more"), which is right for
// playlists but would pin the home feed to one carousel, so use this for home.
std::string find_section_continuation(const jsonv::Value &root)
{
    std::string token;
    std::function<void(const jsonv::Value &)> walk = [&](const jsonv::Value &v) {
        if (!token.empty())
            return;
        if (v.is_object())
        {
            for (const char *key : {"sectionListRenderer", "sectionListContinuation"})
            {
                const jsonv::Value &section = v[key];
                if (!section.is_object())
                    continue;
                const jsonv::Value &conts = section["continuations"];
                if (conts.is_array() && conts.size() > 0)
                    token = conts.at(0)["nextContinuationData"].str("continuation");
                if (token.empty())
                    token = section.str("continuation");
            }
            if (!token.empty())
                return;
            for (const auto &kv : v.members())
                walk(kv.second);
        }
        else if (v.is_array())
            for (std::size_t i = 0; i < v.size(); ++i)
                walk(v.at(i));
    };
    walk(root);
    return token;
}

std::string find_continuation(const jsonv::Value &root)
{
    // The track shelf's "load more" lives in a continuationItemRenderer at
    // the end of the shelf; section-level continuations usually point at
    // unrelated carousels, so prefer the item token.
    std::string item_token;
    std::string section_token;
    std::function<void(const jsonv::Value &)> walk = [&](const jsonv::Value &v) {
        if (v.is_object())
        {
            if (item_token.empty())
            {
                const jsonv::Value &item = v["continuationItemRenderer"];
                if (item.is_object())
                    item_token = item["continuationEndpoint"]["continuationCommand"]
                                     .str("token");
                const jsonv::Value &cmd = v["continuationCommand"];
                if (cmd.is_object() && item_token.empty())
                    item_token = cmd.str("token");
            }
            if (section_token.empty())
            {
                const jsonv::Value &c = v["continuation"];
                if (c.is_string())
                    section_token = c.as_string();
            }
            for (const auto &kv : v.members())
                walk(kv.second);
        }
        else if (v.is_array())
            for (std::size_t i = 0; i < v.size(); ++i)
                walk(v.at(i));
    };
    walk(root);
    return !item_token.empty() ? item_token : section_token;
}

// The page's own track list. Playlist and artist-songs pages put it in a
// musicPlaylistShelfRenderer; albums use the first musicShelfRenderer. Related
// carousels and recommendation shelves must not leak into the list.
const jsonv::Value *main_track_shelf(const jsonv::Value &root)
{
    std::vector<const jsonv::Value *> shelves;
    util::collect_renderer(root, "musicPlaylistShelfRenderer", shelves);
    if (shelves.empty())
        util::collect_renderer(root, "musicShelfRenderer", shelves);
    return shelves.empty() ? nullptr : shelves.front();
}

void append_shelf_rows(const jsonv::Value &shelf, std::vector<Row> &rows,
                       std::vector<std::string> &seen, std::size_t cap)
{
    std::vector<const jsonv::Value *> renderers;
    util::collect_renderer(shelf, "musicResponsiveListItemRenderer", renderers);
    for (const jsonv::Value *r : renderers)
    {
        if (rows.size() >= cap)
            return;
        Row t;
        if (!util::parse_row(*r, t))
            continue;
        if (std::find(seen.begin(), seen.end(), t.id) != seen.end())
            continue;
        seen.push_back(t.id);
        rows.push_back(std::move(t));
    }
}

// First browse page plus every continuation page, for the long shelves
// (playlists, an artist's full song list).
bool browse_all_rows(const std::string &browse_id, std::size_t cap,
                     std::vector<Row> &rows, WebReply &reply, std::string &error)
{
    if (!web_call("browse", "\"browseId\":\"" + escape(browse_id) + "\"", reply, error))
        return false;
    std::vector<std::string> seen;
    std::string continuation;
    if (const jsonv::Value *shelf = main_track_shelf(reply.root))
    {
        append_shelf_rows(*shelf, rows, seen, cap);
        // Only the track shelf's continuation continues this list. The page
        // also carries unrelated "start radio"/recommendation continuations
        // that would otherwise append a whole different set of songs (a
        // one-track playlist could grow to hundreds of rows).
        continuation = find_continuation(*shelf);
    }
    int pages = 0;
    while (!continuation.empty() && rows.size() < cap && pages < 20)
    {
        WebReply more;
        std::string more_error;
        if (!web_call("browse",
                      "\"browseId\":\"" + escape(browse_id) +
                          "\",\"continuation\":\"" + escape(continuation) + "\"",
                      more, more_error))
            break;
        // Continuation replies use musicPlaylistShelfContinuation (or another
        // *Continuation renderer), not the shelf renderer of the first page.
        std::vector<const jsonv::Value *> renderers;
        util::collect_renderer(more.root, "musicResponsiveListItemRenderer", renderers);
        for (const jsonv::Value *r : renderers)
        {
            if (rows.size() >= cap)
                break;
            Row t;
            if (!util::parse_row(*r, t))
                continue;
            if (std::find(seen.begin(), seen.end(), t.id) != seen.end())
                continue;
            seen.push_back(t.id);
            rows.push_back(std::move(t));
        }
        const std::string next = find_continuation(more.root);
        if (next == continuation)
            break;
        continuation = next;
        ++pages;
    }
    return true;
}

// ---------------------------------------------------------------- suggestions

bool suggest(const std::string &query, std::string &json, std::string &error)
{
    WebReply reply;
    if (!web_call("music/get_search_suggestions",
                  "\"input\":\"" + escape(query) + "\"", reply, error))
        return false;

    std::string queries = "[";
    std::string items = "[";
    bool first_q = true, first_i = true;
    const jsonv::Value &sections = reply.root["contents"];
    for (std::size_t s = 0; s < sections.size(); ++s)
    {
        const jsonv::Value &contents =
            sections.at(s)["searchSuggestionsSectionRenderer"]["contents"];
        for (std::size_t i = 0; i < contents.size(); ++i)
        {
            const jsonv::Value &entry = contents.at(i);
            const jsonv::Value &sugg = entry["searchSuggestionRenderer"];
            const jsonv::Value &hist = entry["historySuggestionRenderer"];
            const jsonv::Value *renderer = !sugg.is_null() ? &sugg : (!hist.is_null() ? &hist : nullptr);
            if (renderer)
            {
                const std::string text =
                    trim(runs_text((*renderer)["suggestion"]["runs"]));
                if (text.empty())
                    continue;
                if (!first_q)
                    queries += ",";
                first_q = false;
                queries += "{\"text\":\"" + escape(text) + "\",\"history\":" +
                           (hist.is_null() ? "false" : "true") + "}";
                continue;
            }
            const jsonv::Value &row = entry["musicResponsiveListItemRenderer"];
            if (row.is_null())
                continue;
            Row t;
            bool parsed = util::parse_row(row, t);
            const std::string row_title = trim(runs_text(
                row["flexColumns"].at(0)["musicResponsiveListItemFlexColumnRenderer"]["text"]
                    ["runs"]));
            const std::vector<Part> parts = runs_parts(
                row["flexColumns"].at(1)["musicResponsiveListItemFlexColumnRenderer"]["text"]
                    ["runs"]);
            const std::string browse =
                trim(row["navigationEndpoint"]["browseEndpoint"].str("browseId"));
            if (!parsed)
            {
                // Artist/album suggestions have a browse id but no video id.
                if (row_title.empty() || browse.empty())
                    continue;
                t.title = row_title;
                t.thumb = util::renderer_thumb(row);
                for (const Part &p : parts)
                {
                    if (p.browse_id.rfind("UC", 0) == 0 && t.artist.empty())
                    {
                        t.artist = p.browse_id == browse ? p.text : p.text;
                        t.artist_id = p.browse_id;
                    }
                }
                if (browse.rfind("UC", 0) == 0)
                    t.kind = "Artist";
                else if (browse.rfind("MPREb", 0) == 0)
                    t.kind = "Album";
                parsed = true;
            }
            if (!parsed)
                continue;
            std::string id = t.id;
            std::string kind = t.kind;
            if (!browse.empty())
            {
                id = browse;
                if (browse.rfind("MPREb", 0) == 0)
                    kind = "album";
                else if (browse.rfind("UC", 0) == 0)
                    kind = "artist";
            }
            std::string lower = kind;
            for (char &c : lower)
                c = (char)std::tolower((unsigned char)c);
            if (lower.empty())
                lower = "song";
            std::string subtitle;
            if (!t.artist.empty())
                subtitle = t.artist;
            if (!t.album.empty())
                subtitle += (subtitle.empty() ? "" : " \xC2\xB7 ") + t.album;
            if (!first_i)
                items += ",";
            first_i = false;
            items += "{\"kind\":\"" + escape(lower) + "\",\"id\":\"" + escape(id) +
                     "\",\"title\":\"" + escape(t.title) + "\",\"artist\":\"" +
                     escape(t.artist) + "\",\"album\":\"" + escape(t.album) +
                     "\",\"subtitle\":\"" + escape(subtitle) +
                     "\",\"thumbnail_url\":\"" + escape(t.thumb) + "\"}";
        }
    }
    queries += "]";
    items += "]";
    json = "{\"queries\":" + queries + ",\"items\":" + items + "}";
    finish_trace(reply, "SUGGEST", (int)(first_q && first_i ? 0 : 1));
    return true;
}

// ---------------------------------------------------------------------- album

std::string header_title(const jsonv::Value &header)
{
    return trim(runs_text(header["title"]["runs"]));
}

bool album(const std::string &browse_id, std::string &json, std::string &error)
{
    if (browse_id.empty())
    {
        error = "Missing album id";
        return false;
    }
    WebReply reply;
    std::vector<Row> rows;
    if (!browse_all_rows(browse_id, 2000, rows, reply, error))
        return false;

    const jsonv::Value *header = find_renderer(reply.root, "musicResponsiveHeaderRenderer");
    if (!header)
    {
        error = "Album not found";
        return false;
    }
    const std::string title = header_title(*header);
    if (title.empty())
    {
        error = "Album not found";
        return false;
    }
    const std::string artist = field_text(*header, "straplineTextOne");
    // Individual album rows often omit the artist entirely; ytmusicapi fills
    // it from the header, and so must we (otherwise the queue and the lyrics
    // panel show "Unknown artist").
    const std::string artist_id = trim(
        (*header)["straplineTextOne"]["runs"].at(0)["navigationEndpoint"]
            ["browseEndpoint"].str("browseId"));
    std::string year;
    {
        const std::vector<Part> parts = runs_parts((*header)["subtitle"]["runs"]);
        for (const Part &p : parts)
            if (p.text.size() == 4 &&
                std::all_of(p.text.begin(), p.text.end(),
                            [](char c) { return c >= '0' && c <= '9'; }))
                year = p.text;
    }
    const std::vector<Part> second = runs_parts((*header)["secondSubtitle"]["runs"]);
    int track_count = 0;
    std::string duration;
    for (const Part &p : second)
    {
        if (p.text.find("track") != std::string::npos ||
            p.text.find("song") != std::string::npos)
        {
            std::vector<std::string> one{p.text};
            first_int_text(one, "track", &track_count);
            if (track_count == 0)
                first_int_text(one, "song", &track_count);
        }
        else if (p.text.find("hour") != std::string::npos ||
                 p.text.find("minute") != std::string::npos)
            duration = p.text;
    }
    std::string description;
    if (const jsonv::Value *desc = find_renderer(reply.root, "musicDescriptionShelfRenderer"))
        description = trim(runs_text((*desc)["description"]["runs"]));
    if (description.empty())
        description = trim(runs_text((*header)["description"]["runs"]));
    const std::string thumb = util::renderer_thumb(*header);
    const std::string audio_playlist_id = find_string((*header)["buttons"], "playlistId");

    if (rows.empty())
    {
        finish_trace(reply, "BROWSE", 0);
        error = "Album has no playable tracks.";
        return false;
    }

    std::string tracks = "[";
    bool first = true;
    int number = 0;
    for (const Row &row : rows)
    {
        if (!first)
            tracks += ",";
        first = false;
        Row t = row;
        if (t.artist.empty())
        {
            t.artist = artist;
            t.artist_id = artist_id;
        }
        if (t.track_number == 0)
            t.track_number = ++number;
        else
            number = t.track_number;
        tracks += util::track_json(t, title, browse_id);
    }
    tracks += "]";
    if (track_count == 0)
        track_count = (int)rows.size();
    json = "{\"browse_id\":\"" + escape(browse_id) + "\",\"title\":\"" + escape(title) +
           "\",\"artist\":\"" + escape(artist) + "\",\"year\":\"" + escape(year) +
           "\",\"track_count\":" + std::to_string(track_count) + ",\"duration\":\"" +
           escape(duration) + "\",\"description\":\"" + escape(description) +
           "\",\"thumbnail_url\":\"" + escape(thumb) + "\",\"audio_playlist_id\":\"" +
           escape(audio_playlist_id) + "\",\"tracks\":" + tracks + "}";
    finish_trace(reply, "ALBUM", (int)rows.size());
    return true;
}

// --------------------------------------------------------------------- artist

struct TwoRow
{
    std::string browse_id;
    std::string title;
    std::string subtitle;
    std::string thumb;
};

TwoRow parse_two_row(const jsonv::Value &r)
{
    TwoRow out;
    out.browse_id = trim(r["navigationEndpoint"]["browseEndpoint"].str("browseId"));
    out.title = trim(runs_text(r["title"]["runs"]));
    out.subtitle = trim(runs_text(r["subtitle"]["runs"]));
    out.thumb = util::renderer_thumb(r);
    return out;
}

std::string section_title(const jsonv::Value &section)
{
    if (const jsonv::Value *sh = section["musicShelfRenderer"].is_null()
                                     ? nullptr
                                     : &section["musicShelfRenderer"])
        return trim(runs_text((*sh)["title"]["runs"]));
    return trim(runs_text(
        section["musicCarouselShelfRenderer"]["header"]["musicCarouselShelfBasicHeaderRenderer"]
            ["title"]["runs"]));
}

bool artist(const std::string &browse_id, std::string &json, std::string &error)
{
    if (browse_id.empty())
    {
        error = "Missing artist id";
        return false;
    }
    WebReply reply;
    if (!web_call("browse", "\"browseId\":\"" + escape(browse_id) + "\"", reply, error))
        return false;

    const jsonv::Value *header = find_renderer(reply.root, "musicImmersiveHeaderRenderer");
    if (!header)
        header = find_renderer(reply.root, "musicResponsiveHeaderRenderer");
    if (!header)
    {
        error = "Artist not found";
        return false;
    }
    const std::string name = header_title(*header);
    if (name.empty())
    {
        error = "Artist not found";
        return false;
    }
    std::string description = trim(runs_text((*header)["description"]["runs"]));
    std::string subscribers;
    if (const jsonv::Value *sub_button =
            find_renderer((*header)["subscriptionButton"], "subscribeButtonRenderer"))
        subscribers = trim(runs_text((*sub_button)["subscriberCountText"]["runs"]));
    std::string monthly = trim(runs_text((*header)["monthlyListenerCount"]["runs"]));
    const std::string thumb = util::renderer_thumb(*header);

    // The tab content holds the shelves; fall back to the whole reply.
    const jsonv::Value &tabs = reply.root["contents"]["singleColumnBrowseResultsRenderer"]
                                           ["tabs"].at(0)["tabRenderer"]["content"]
                                           ["sectionListRenderer"]["contents"];
    const jsonv::Value &sections = tabs.is_array() ? tabs : reply.root["contents"];

    std::vector<Row> songs;
    std::string songs_browse_id;
    std::vector<TwoRow> albums;
    std::vector<TwoRow> related;
    for (std::size_t i = 0; i < sections.size(); ++i)
    {
        const jsonv::Value &section = sections.at(i);
        const std::string title = section_title(section);
        std::string title_lower = title;
        std::transform(title_lower.begin(), title_lower.end(), title_lower.begin(),
                       [](unsigned char c) { return (char)std::tolower(c); });
        if (title_lower.find("fans might") != std::string::npos ||
            title_lower.find("similar") != std::string::npos ||
            title_lower.find("related") != std::string::npos)
        {
            if (!section["musicCarouselShelfRenderer"].is_null())
            {
                const jsonv::Value &items = section["musicCarouselShelfRenderer"]["contents"];
                for (std::size_t j = 0; j < items.size(); ++j)
                {
                    const jsonv::Value &item = items.at(j)["musicTwoRowItemRenderer"];
                    if (item.is_null())
                        continue;
                    TwoRow row = parse_two_row(item);
                    if (row.browse_id.empty() || row.title.empty() ||
                        row.browse_id == browse_id)
                        continue;
                    bool dup = false;
                    for (const TwoRow &seen : related)
                        if (seen.browse_id == row.browse_id)
                        {
                            dup = true;
                            break;
                        }
                    if (!dup)
                        related.push_back(std::move(row));
                }
            }
            continue;
        }
        if (!section["musicShelfRenderer"].is_null() &&
            title.find("Top songs") != std::string::npos)
        {
            std::vector<const jsonv::Value *> renderers;
            util::collect_renderer(section, "musicResponsiveListItemRenderer", renderers);
            util::append_tracks(renderers, songs, 50);
            songs_browse_id = trim(section["musicShelfRenderer"]["title"]["runs"].at(0)
                                       ["navigationEndpoint"]["browseEndpoint"]
                                       .str("browseId"));
            continue;
        }
        if (section["musicCarouselShelfRenderer"].is_null())
            continue;
        const bool singles = title.find("Singles") != std::string::npos ||
                             title.find("single") != std::string::npos;
        const bool album_shelf = title.find("Albums") != std::string::npos ||
                                 title.find("albums") != std::string::npos;
        if (!singles && !album_shelf)
            continue;
        const jsonv::Value &items = section["musicCarouselShelfRenderer"]["contents"];
        for (std::size_t j = 0; j < items.size(); ++j)
        {
            const jsonv::Value &item = items.at(j)["musicTwoRowItemRenderer"];
            if (item.is_null())
                continue;
            TwoRow row = parse_two_row(item);
            if (row.browse_id.empty() || row.title.empty())
                continue;
            bool dup = false;
            for (const TwoRow &seen : albums)
                if (seen.browse_id == row.browse_id)
                {
                    dup = true;
                    break;
                }
            if (!dup)
                albums.push_back(std::move(row));
        }
    }
    if (description.empty())
        if (const jsonv::Value *desc = find_renderer(reply.root, "musicDescriptionShelfRenderer"))
            description = trim(runs_text((*desc)["description"]["runs"]));

    std::string songs_json = "[";
    for (std::size_t i = 0; i < songs.size(); ++i)
    {
        if (i)
            songs_json += ",";
        Row t = songs[i];
        if (t.artist_id.empty())
            t.artist_id = browse_id;
        if (t.artist.empty())
            t.artist = name;
        songs_json += util::track_json(t);
    }
    songs_json += "]";

    std::string albums_json = "[";
    for (std::size_t i = 0; i < albums.size(); ++i)
    {
        if (i)
            albums_json += ",";
        // Two-row album subtitles are usually just the year; the artist is
        // implied by the page. Mark the type from the shelf title.
        albums_json += "{\"browse_id\":\"" + escape(albums[i].browse_id) + "\",\"title\":\"" +
                       escape(albums[i].title) + "\",\"year\":\"" +
                       escape(albums[i].subtitle) + "\",\"thumbnail_url\":\"" +
                       escape(albums[i].thumb) + "\",\"type\":\"Album\"}";
    }
    albums_json += "]";

    std::string related_json = "[";
    for (std::size_t i = 0; i < related.size(); ++i)
    {
        if (i)
            related_json += ",";
        related_json += "{\"browse_id\":\"" + escape(related[i].browse_id) +
                        "\",\"name\":\"" + escape(related[i].title) +
                        "\",\"subscribers\":\"" + escape(related[i].subtitle) +
                        "\",\"thumbnail_url\":\"" + escape(related[i].thumb) + "\"}";
    }
    related_json += "]";

    json = "{\"browse_id\":\"" + escape(browse_id) + "\",\"name\":\"" + escape(name) +
           "\",\"description\":\"" + escape(description) + "\",\"subscribers\":\"" +
           escape(subscribers) + "\",\"monthly_listeners\":\"" + escape(monthly) +
           "\",\"thumbnail_url\":\"" + escape(thumb) + "\",\"songs\":" + songs_json +
           ",\"songs_browse_id\":\"" + escape(songs_browse_id) + "\",\"albums\":" +
           albums_json + ",\"related\":" + related_json + "}";
    finish_trace(reply, "ARTIST", (int)songs.size());
    return true;
}

bool artist_songs(const std::string &browse_id, int offset, int count,
                  std::string &json, std::string &error)
{
    if (browse_id.empty())
    {
        error = "Missing songs browse id";
        return false;
    }
    std::string id = browse_id;
    if (id.rfind("VL", 0) != 0 && id.rfind("OLA", 0) != 0)
        id = "VL" + id;
    WebReply reply;
    std::vector<Row> rows;
    if (!browse_all_rows(id, 5000, rows, reply, error))
        return false;
    if (rows.empty())
    {
        finish_trace(reply, "BROWSE", 0);
        error = "No songs";
        return false;
    }
    const int from = std::max(0, offset);
    const int to = std::min<int>((int)rows.size(), from + std::max(0, count));
    std::string out = "[";
    for (int i = from; i < to; ++i)
    {
        if (i != from)
            out += ",";
        out += util::track_json(rows[(std::size_t)i]);
    }
    out += "]";
    json = out;
    finish_trace(reply, "BROWSE", to - from);
    return true;
}

// ------------------------------------------------------------------- playlist

bool playlist(const std::string &playlist_id, std::string &json, std::string &error)
{
    if (playlist_id.empty())
    {
        error = "Missing playlist_id";
        return false;
    }
    std::string browse_id = playlist_id;
    if (browse_id.rfind("VL", 0) != 0)
        browse_id = "VL" + browse_id;
    WebReply reply;
    std::vector<Row> rows;
    if (!browse_all_rows(browse_id, 2000, rows, reply, error))
        return false;

    const jsonv::Value *header = find_renderer(reply.root, "musicResponsiveHeaderRenderer");
    if (!header)
    {
        error = "Playlist not found";
        return false;
    }
    const std::string title = header_title(*header);
    if (title.empty())
    {
        error = "Playlist not found";
        return false;
    }
    const std::vector<Part> second = runs_parts((*header)["secondSubtitle"]["runs"]);
    int track_count = 0;
    std::string duration;
    for (const Part &p : second)
    {
        if (p.text.find("track") != std::string::npos)
        {
            std::vector<std::string> one{p.text};
            first_int_text(one, "track", &track_count);
        }
        else if (p.text.find("hour") != std::string::npos ||
                 p.text.find("minute") != std::string::npos)
            duration = p.text;
    }
    std::string description = trim(runs_text((*header)["description"]["runs"]));
    const std::string thumb = util::renderer_thumb(*header);
    std::string author = field_text(*header, "straplineTextOne");
    if (author.empty())
        author = "YouTube Music";
    std::string year;
    for (const Part &p : runs_parts((*header)["subtitle"]["runs"]))
        if (p.text.size() == 4 &&
            std::all_of(p.text.begin(), p.text.end(),
                        [](char c) { return c >= '0' && c <= '9'; }))
            year = p.text;

    if (rows.empty() && track_count > 0)
    {
        finish_trace(reply, "BROWSE", 0);
        error = "Could not read the playlist tracks";
        return false;
    }
    std::string tracks = "[";
    for (std::size_t i = 0; i < rows.size(); ++i)
    {
        if (i)
            tracks += ",";
        tracks += util::track_json(rows[i]);
    }
    tracks += "]";
    if (track_count == 0)
        track_count = (int)rows.size();
    json = "{\"id\":\"" + escape(playlist_id) + "\",\"title\":\"" + escape(title) +
           "\",\"privacy\":\"PUBLIC\",\"description\":\"" + escape(description) +
           "\",\"author\":{\"name\":\"" + escape(author) + "\"},\"year\":\"" +
           escape(year) + "\",\"duration\":\"" + escape(duration) +
           "\",\"trackCount\":" + std::to_string(track_count) +
           ",\"thumbnails\":[{\"url\":\"" + escape(thumb) + "\"}],\"tracks\":" +
           tracks + "}";
    finish_trace(reply, "PLAYLIST", (int)rows.size());
    return true;
}

// ---------------------------------------------------------------------- radio

bool parse_panel(const jsonv::Value &root, std::vector<Row> &rows, std::string &continuation,
                 std::size_t cap)
{
    const jsonv::Value *panel = find_renderer(root, "playlistPanelRenderer");
    const jsonv::Value *cont_panel = find_renderer(root, "playlistPanelContinuation");
    if (!panel && !cont_panel)
        return false;
    const jsonv::Value &contents = panel ? (*panel)["contents"] : (*cont_panel)["contents"];
    for (std::size_t i = 0; i < contents.size() && rows.size() < cap; ++i)
    {
        const jsonv::Value &r = contents.at(i)["playlistPanelVideoRenderer"];
        if (r.is_null())
            continue;
        Row t;
        t.id = r.str("videoId");
        t.title = trim(runs_text(r["title"]["runs"]));
        t.duration = parse_duration(trim(runs_text(r["lengthText"]["runs"])));
        t.thumb = util::thumb_from(r.get("thumbnail"));
        const std::vector<Part> byline = runs_parts(r["longBylineText"]["runs"]);
        if (!byline.empty())
        {
            t.artist = byline[0].text;
            t.artist_id = byline[0].browse_id;
        }
        if (t.id.size() != 11 || t.title.empty())
            continue;
        bool dup = false;
        for (const Row &seen : rows)
            if (seen.id == t.id)
            {
                dup = true;
                break;
            }
        if (!dup)
            rows.push_back(std::move(t));
    }
    continuation = find_string((panel ? (*panel) : (*cont_panel))["continuations"],
                               "continuation");
    return true;
}

bool radio(const std::string &video_id, int limit, std::string &json, std::string &error)
{
    if (!is_valid_video_id(video_id))
    {
        error = "Missing video_id";
        return false;
    }
    const int cap = limit > 0 ? std::min(limit, 100) : 50;
    WebReply reply;
    std::string fields = "\"videoId\":\"" + escape(video_id) +
                         "\",\"playlistId\":\"RDAMVM" + escape(video_id) +
                         "\",\"params\":\"wAEB\",\"enablePersistentPlaylistPanel\":true,"
                         "\"isAudioOnly\":true,\"tunerSettingValue\":\"AUTOMIX_SETTING_NORMAL\"";
    if (!web_call("next", fields, reply, error))
        return false;
    std::vector<Row> rows;
    std::string continuation;
    if (!parse_panel(reply.root, rows, continuation, (std::size_t)cap) || rows.empty())
    {
        finish_trace(reply, "RADIO", 0);
        error = "Radio returned no playable tracks.";
        return false;
    }
    // One continuation request covers the rest of a 50-track station.
    if ((int)rows.size() < cap && !continuation.empty())
    {
        WebReply more;
        std::string more_error;
        if (web_call("next",
                     "\"continuation\":\"" + escape(continuation) +
                         "\",\"enablePersistentPlaylistPanel\":true",
                     more, more_error))
        {
            std::string ignored;
            parse_panel(more.root, rows, ignored, (std::size_t)cap);
        }
    }
    json = util::row_array(rows);
    finish_trace(reply, "RADIO", (int)rows.size());
    return true;
}

// ----------------------------------------------------------------------- home

std::string collect_home_rows(const jsonv::Value &root, std::size_t cap,
                              std::vector<Row> &rows,
                              std::vector<std::string> *card_browses = nullptr)
{
    std::vector<const jsonv::Value *> renderers;
    collect_all(root, "musicResponsiveListItemRenderer", renderers);
    for (const jsonv::Value *r : renderers)
    {
        if (rows.size() >= cap)
            break;
        Row t;
        if (!util::parse_row(*r, t))
            continue;
        // Live radios / station rows have no length; they are not songs.
        if (t.duration <= 0)
            continue;
        bool dup = false;
        for (const Row &seen : rows)
            if (seen.id == t.id)
            {
                dup = true;
                break;
            }
        if (dup)
            continue;
        rows.push_back(std::move(t));
    }
    // Quick picks / Listen again / community cards carry the song id on the
    // card's watchEndpoint. Album and playlist cards have a browseEndpoint
    // instead; remember those so a sparse feed can pull their first songs.
    std::vector<const jsonv::Value *> cards;
    collect_all(root, "musicTwoRowItemRenderer", cards);
    for (const jsonv::Value *card : cards)
    {
        if (rows.size() >= cap)
            break;
        Row t;
        t.id = (*card)["navigationEndpoint"]["watchEndpoint"].str("videoId");
        if (t.id.size() != 11)
        {
            if (card_browses)
            {
                const std::string browse = trim(
                    (*card)["navigationEndpoint"]["browseEndpoint"].str("browseId"));
                if ((browse.rfind("VL", 0) == 0 || browse.rfind("MPRE", 0) == 0) &&
                    std::find(card_browses->begin(), card_browses->end(), browse) ==
                        card_browses->end())
                    card_browses->push_back(browse);
            }
            continue;
        }
        bool dup = false;
        for (const Row &seen : rows)
            if (seen.id == t.id)
            {
                dup = true;
                break;
            }
        if (dup)
            continue;
        // Live stations and podcast episodes appear as regular video cards but
        // are not songs; they show up with a live badge / podcast video type.
        if (find_renderer(*card, "liveBadgeRenderer"))
            continue;
        if ((*card)["navigationEndpoint"]["watchEndpoint"]
                    ["watchEndpointMusicSupportedConfigs"]["watchEndpointMusicConfig"]
                        .str("musicVideoType") == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE")
            continue;
        t.title = trim(runs_text((*card)["title"]["runs"]));
        if (t.title.empty())
            continue;
        // Live stations ("... Radio", "... Station", "... 24/7") are video
        // cards with no duration and never play like a song. Drop them from
        // the home feed instead of leading with a stream.
        {
            std::string lower = t.title;
            for (char &c : lower)
                c = (char)std::tolower((unsigned char)c);
            if (lower.find(" radio") != std::string::npos ||
                lower.find("station") != std::string::npos ||
                lower.find("24/7") != std::string::npos)
                continue;
        }
        const std::vector<Part> parts = runs_parts((*card)["subtitle"]["runs"]);
        for (const Part &p : parts)
        {
            if (p.browse_id.rfind("UC", 0) == 0 && t.artist.empty())
            {
                t.artist = p.text;
                t.artist_id = p.browse_id;
            }
            else if (t.artist.empty() && !util::is_noise(p.text) &&
                     p.text != "Song" && p.text != "Video")
                t.artist = p.text;
        }
        t.thumb = util::renderer_thumb(*card);
        rows.push_back(std::move(t));
    }
    const std::string section_token = find_section_continuation(root);
    return !section_token.empty() ? section_token : find_continuation(root);
}

void dedupe_rows(std::vector<Row> &rows)
{
    std::vector<std::string> seen;
    std::vector<Row> unique;
    unique.reserve(rows.size());
    for (Row &row : rows)
    {
        if (row.id.empty() ||
            std::find(seen.begin(), seen.end(), row.id) != seen.end())
            continue;
        seen.push_back(row.id);
        unique.push_back(std::move(row));
    }
    rows.swap(unique);
}

std::string home_payload(const std::vector<Row> &rows, const std::string &continuation)
{
    return "{\"tracks\":" + util::row_array(rows) + ",\"continuation\":\"" +
           escape(continuation) + "\"}";
}

bool home(int limit, std::string &json, std::string &error)
{
    const int cap = limit > 0 ? std::min(limit, 100) : 40;
    WebReply reply;
    if (!web_call("browse", "\"browseId\":\"FEmusic_home\"", reply, error))
        return false;
    std::vector<Row> rows;
    std::vector<std::string> card_browses;
    std::string continuation =
        collect_home_rows(reply.root, (std::size_t)cap, rows, &card_browses);
    // The first home page is mostly shelves of playlist cards; the actual
    // songs arrive on section continuations. Walk a few pages so a fresh feed
    // is not just the two or three videos that happened to be on page one.
    for (int page = 0; !continuation.empty() && rows.size() < (std::size_t)cap &&
                        page < 8;
         ++page)
    {
        WebReply more;
        std::string more_error;
        if (!web_call("browse",
                      "\"browseId\":\"FEmusic_home\",\"continuation\":\"" +
                          escape(continuation) + "\"",
                      more, more_error))
            break;
        continuation =
            collect_home_rows(more.root, (std::size_t)cap, rows, &card_browses);
    }
    // Some accounts get a feed made almost entirely of playlist/album cards.
    // Pull the first few songs from a handful of them instead of returning a
    // three-row stub.
    if (rows.size() < 10 && rows.size() < (std::size_t)cap)
    {
        int cards = 0;
        for (const std::string &browse : card_browses)
        {
            if (rows.size() >= (std::size_t)cap || cards >= 5)
                break;
            WebReply card_reply;
            std::string card_error;
            const std::size_t want = rows.size() + 3;
            if (!browse_all_rows(browse, std::min<std::size_t>(want, cap), rows,
                                 card_reply, card_error))
                continue;
            ++cards;
        }
        dedupe_rows(rows);
    }
    if (rows.empty())
    {
        finish_trace(reply, "HOME", 0);
        error = "No individual tracks found in the home feed.";
        return false;
    }
    json = home_payload(rows, continuation);
    finish_trace(reply, "HOME", (int)rows.size());
    return true;
}

// Next page of the personalized Home feed. YouTube sometimes answers with a
// shelf that has no playable songs (shows, playlists); walk a few pages until
// there is something to append or the token chain ends.
bool home_more(const std::string &continuation, int limit, std::string &json,
               std::string &error)
{
    if (continuation.empty())
    {
        error = "No home continuation";
        return false;
    }
    const int cap = limit > 0 ? std::min(limit, 100) : 40;
    std::vector<Row> rows;
    std::string token = continuation;
    WebReply last;
    bool any_reply = false;
    for (int page = 0; page < 4; ++page)
    {
        WebReply reply;
        std::string page_error;
        if (!web_call("browse", "\"browseId\":\"FEmusic_home\",\"continuation\":\"" +
                                    escape(token) + "\"",
                      reply, page_error))
        {
            if (!any_reply)
            {
                error = page_error;
                return false;
            }
            break;
        }
        any_reply = true;
        last = reply;
        const std::string next = collect_home_rows(reply.root, (std::size_t)cap, rows);
        if (rows.size() >= (std::size_t)cap)
        {
            token = next;
            break;
        }
        if (next.empty() || next == token)
        {
            token.clear();
            break;
        }
        token = next;
        if (!rows.empty())
            break; // return what this page had; the caller asks again later
    }
    if (rows.empty() && token.empty())
    {
        finish_trace(last, "HOME", 0);
        error = "No more home tracks";
        return false;
    }
    json = home_payload(rows, token);
    if (any_reply)
        finish_trace(last, "HOME", (int)rows.size());
    return true;
}

// --------------------------------------------------------------- album_of etc.

bool next_seed(const std::string &video_id, Row &seed, WebReply &reply,
               std::string &error)
{
    if (!web_call("next", "\"videoId\":\"" + escape(video_id) + "\"", reply, error))
        return false;
    const jsonv::Value *panel = find_renderer(reply.root, "playlistPanelRenderer");
    if (!panel)
    {
        error = "No watch playlist";
        return false;
    }
    const jsonv::Value &contents = (*panel)["contents"];
    for (std::size_t i = 0; i < contents.size(); ++i)
    {
        const jsonv::Value &r = contents.at(i)["playlistPanelVideoRenderer"];
        if (r.is_null())
            continue;
        if (r.str("videoId") != video_id)
            continue;
        seed.id = video_id;
        seed.title = trim(runs_text(r["title"]["runs"]));
        const std::vector<Part> byline = runs_parts(r["longBylineText"]["runs"]);
        if (!byline.empty())
        {
            seed.artist = byline[0].text;
            seed.artist_id = byline[0].browse_id;
        }
        seed.duration = parse_duration(trim(runs_text(r["lengthText"]["runs"])));
        return true;
    }
    // Fall back to the first queue entry (the seed is normally first).
    if (contents.size() > 0)
    {
        const jsonv::Value &r = contents.at(0)["playlistPanelVideoRenderer"];
        seed.id = r.str("videoId");
        seed.title = trim(runs_text(r["title"]["runs"]));
        const std::vector<Part> byline = runs_parts(r["longBylineText"]["runs"]);
        if (!byline.empty())
        {
            seed.artist = byline[0].text;
            seed.artist_id = byline[0].browse_id;
        }
        seed.duration = parse_duration(trim(runs_text(r["lengthText"]["runs"])));
        return !seed.title.empty();
    }
    error = "No watch playlist";
    return false;
}

// Song search used by album_of/artist_of: the subtitle runs of a search row
// carry the album browse id (MPREb...) and the artist browse id (UC...).
bool search_song_rows(const std::string &query, std::vector<Row> &rows,
                      ResolveTrace &trace, std::string &error)
{
    WebReply reply;
    if (!web_call("search",
                  "\"query\":\"" + escape(query) +
                      "\",\"params\":\"EgWKAQIIAWoMEA4QChADEAQQCRAF\"",
                  reply, error))
        return false;
    std::vector<const jsonv::Value *> renderers;
    collect_all(reply.root, "musicResponsiveListItemRenderer", renderers);
    util::append_tracks(renderers, rows, 20);
    trace = reply.trace;
    finish_trace(reply, "SEARCH", (int)rows.size());
    return !rows.empty();
}

bool artist_of(const std::string &video_id, std::string &json, std::string &error)
{
    if (!is_valid_video_id(video_id))
    {
        error = "Missing video_id";
        return false;
    }
    WebReply reply;
    Row seed;
    std::string next_error;
    if (next_seed(video_id, seed, reply, next_error) && !seed.artist_id.empty())
    {
        json = "{\"artist_id\":\"" + escape(seed.artist_id) + "\",\"artist_name\":\"" +
               escape(seed.artist) + "\"}";
        finish_trace(reply, "NEXT", 1);
        return true;
    }
    Row found;
    ResolveTrace trace;
    std::string trace_error;
    const std::string query = trim(seed.title + " " + seed.artist);
    std::vector<Row> rows;
    if (!query.empty() && search_song_rows(query, rows, trace, trace_error))
        for (const Row &row : rows)
            if (row.id == video_id && !row.artist_id.empty())
            {
                json = "{\"artist_id\":\"" + escape(row.artist_id) +
                       "\",\"artist_name\":\"" + escape(row.artist) + "\"}";
                return true;
            }
    error = "No artist found for this track.";
    return false;
}

bool album_of(const std::string &video_id, std::string &json, std::string &error)
{
    if (!is_valid_video_id(video_id))
    {
        error = "Missing video_id";
        return false;
    }
    WebReply reply;
    Row seed;
    std::string next_error;
    next_seed(video_id, seed, reply, next_error);

    Row found;
    ResolveTrace trace;
    std::string trace_error;
    const std::string query = trim(seed.title + " " + seed.artist);
    std::vector<Row> rows;
    if (!query.empty() && search_song_rows(query, rows, trace, trace_error))
    {
        for (const Row &row : rows)
            if (row.id == video_id && !row.album_id.empty())
            {
                json = "{\"album_id\":\"" + escape(row.album_id) +
                       "\",\"album_name\":\"" + escape(row.album) + "\"}";
                return true;
            }
        for (const Row &row : rows)
            if (!row.album_id.empty())
            {
                json = "{\"album_id\":\"" + escape(row.album_id) +
                       "\",\"album_name\":\"" + escape(row.album) + "\"}";
                return true;
            }
    }
    error = "Could not identify the album.";
    return false;
}

// ----------------------------------------------------------------- search_all

std::string search_top(const jsonv::Value &root)
{
    const jsonv::Value *card = find_renderer(root, "musicCardShelfRenderer");
    if (!card)
        return {};
    const std::string title = trim(runs_text((*card)["title"]["runs"]));
    if (title.empty())
        return {};
    const std::vector<Part> parts = runs_parts((*card)["subtitle"]["runs"]);
    std::string kind;
    for (const Part &p : parts)
        if (p.text == "Song" || p.text == "Video" || p.text == "Album" ||
            p.text == "Artist" || p.text == "Playlist" || p.text == "EP" ||
            p.text == "Single")
        {
            kind = p.text;
            break;
        }
    for (char &c : kind)
        c = (char)std::tolower((unsigned char)c);
    if (kind.empty())
        return {};

    const jsonv::Value &title_run = (*card)["title"]["runs"].at(0);
    std::string video_id = title_run["navigationEndpoint"]["watchEndpoint"].str("videoId");
    std::string browse_id = title_run["navigationEndpoint"]["browseEndpoint"].str("browseId");
    if (video_id.empty() && browse_id.empty())
    {
        video_id = (*card)["onTap"]["watchEndpoint"].str("videoId");
        browse_id = (*card)["onTap"]["browseEndpoint"].str("browseId");
    }
    std::string artist, artist_id, duration, year, subscribers;
    int duration_sec = 0;
    for (const Part &p : parts)
    {
        if (p.browse_id.rfind("UC", 0) == 0 && artist.empty())
        {
            artist = p.text;
            artist_id = p.browse_id;
        }
        if (looks_duration(p.text))
        {
            duration = p.text;
            duration_sec = parse_duration(p.text);
        }
        if (p.text.size() == 4 &&
            std::all_of(p.text.begin(), p.text.end(),
                        [](char c) { return c >= '0' && c <= '9'; }))
            year = p.text;
        if (p.text.find("audience") != std::string::npos ||
            p.text.find("subscriber") != std::string::npos)
            subscribers = p.text;
    }
    if ((kind == "song" || kind == "video") && video_id.empty())
        return {};
    if ((kind == "album" || kind == "artist") && browse_id.empty())
        return {};
    const std::string id = video_id.empty() ? browse_id : video_id;
    const std::string thumb = util::renderer_thumb(*card);
    const bool is_artist = kind == "artist";
    const bool is_album = kind == "album";
    return "{\"kind\":\"" + kind + "\",\"video\":" +
           (kind == "video" ? "true" : "false") + ",\"id\":\"" + escape(id) +
           "\",\"title\":\"" + escape(title) + "\",\"artist\":\"" +
           escape(is_artist ? title : artist) + "\",\"artist_id\":\"" +
           escape(is_artist ? id : artist_id) + "\",\"album\":\"" +
           escape(is_album ? title : "") + "\",\"album_id\":\"" +
           escape(is_album ? id : "") + "\",\"year\":\"" + escape(year) +
           "\",\"duration\":\"" + escape(duration) + "\",\"duration_sec\":" +
           std::to_string(duration_sec) + ",\"subscribers\":\"" +
           escape(subscribers) + "\",\"thumbnail_url\":\"" + escape(thumb) + "\"}";
}

bool search_all(const std::string &query, int limit, std::string &json, std::string &error)
{
    if (query.empty())
    {
        error = "Missing query";
        return false;
    }
    // One default search carries the Top result card plus the album/artist
    // shelves; a second, songs-filtered request fills the song list.
    WebReply reply;
    std::string search_error;
    std::string top;
    std::string albums_json = "[]";
    std::string artists_json = "[]";
    if (web_call("search", "\"query\":\"" + escape(query) + "\"", reply, search_error))
    {
        top = search_top(reply.root);
        std::string albums = "[";
        std::string artists = "[";
        bool first_album = true, first_artist = true;
        std::vector<std::string> seen_albums, seen_artists;
        std::vector<const jsonv::Value *> renderers;
        collect_all(reply.root, "musicResponsiveListItemRenderer", renderers);
        for (const jsonv::Value *r : renderers)
        {
            const std::string title = trim(runs_text(
                (*r)["flexColumns"].at(0)["musicResponsiveListItemFlexColumnRenderer"]
                    ["text"]["runs"]));
            if (title.empty())
                continue;
            std::string browse =
                trim((*r)["navigationEndpoint"]["browseEndpoint"].str("browseId"));
            const std::vector<Part> parts = runs_parts(
                (*r)["flexColumns"].at(1)["musicResponsiveListItemFlexColumnRenderer"]
                    ["text"]["runs"]);
            const bool is_album_kind =
                !parts.empty() && (parts[0].text == "Album" || parts[0].text == "Single" ||
                                   parts[0].text == "EP");
            const bool is_artist_kind = !parts.empty() && parts[0].text == "Artist";
            if (browse.empty() || (!is_album_kind && !is_artist_kind))
                continue;
            const std::string thumb = util::renderer_thumb(*r);
            if (browse.rfind("MPREb", 0) == 0)
            {
                if (std::find(seen_albums.begin(), seen_albums.end(), browse) !=
                    seen_albums.end())
                    continue;
                seen_albums.push_back(browse);
                std::string artist, year;
                for (const Part &p : parts)
                {
                    if (p.browse_id.rfind("UC", 0) == 0 && artist.empty())
                        artist = p.text;
                    if (p.text.size() == 4 &&
                        std::all_of(p.text.begin(), p.text.end(),
                                    [](char c) { return c >= '0' && c <= '9'; }))
                        year = p.text;
                }
                if (!first_album)
                    albums += ",";
                first_album = false;
                albums += "{\"browse_id\":\"" + escape(browse) + "\",\"title\":\"" +
                          escape(title) + "\",\"artist\":\"" + escape(artist) +
                          "\",\"year\":\"" + escape(year) + "\",\"thumbnail_url\":\"" +
                          escape(thumb) + "\",\"track_count\":0}";
            }
            else if (browse.rfind("UC", 0) == 0)
            {
                if (std::find(seen_artists.begin(), seen_artists.end(), browse) !=
                    seen_artists.end())
                    continue;
                seen_artists.push_back(browse);
                std::string subscribers;
                if (parts.size() > 1)
                    subscribers = parts[1].text;
                if (!first_artist)
                    artists += ",";
                first_artist = false;
                artists += "{\"browse_id\":\"" + escape(browse) + "\",\"name\":\"" +
                           escape(title) + "\",\"thumbnail_url\":\"" +
                           escape(thumb) + "\",\"subscribers\":\"" +
                           escape(subscribers) + "\"}";
            }
        }
        albums += "]";
        artists += "]";
        albums_json = albums;
        artists_json = artists;
        finish_trace(reply, "SEARCH", (int)renderers.size());
    }

    std::string songs_json;
    std::string songs_error;
    const bool songs_ok = ::native::search(query, limit, songs_json, songs_error);
    if (!songs_ok)
        songs_json = "[]";
    if (top.empty() && !songs_ok && albums_json == "[]" && artists_json == "[]")
    {
        error = "Search failed";
        return false;
    }
    json = "{\"top\":" + (top.empty() ? std::string("null") : top) + ",\"songs\":" +
           songs_json + ",\"albums\":" + albums_json + ",\"artists\":" + artists_json +
           "}";
    return true;
}

// ---------------------------------------------------------- library playlists

bool library_playlists(std::string &json, std::string &error)
{
    if (!load_auth().loaded)
    {
        error = "Sign in to YouTube Music to see your playlists";
        return false;
    }
    WebReply reply;
    if (!web_call("browse", "\"browseId\":\"FEmusic_liked_playlists\"", reply, error))
        return false;

    std::vector<const jsonv::Value *> rows;
    collect_all(reply.root, "musicTwoRowItemRenderer", rows);
    collect_all(reply.root, "musicResponsiveListItemRenderer", rows);

    std::string out = "[";
    bool first = true;
    for (const jsonv::Value *r : rows)
    {
        std::string browse =
            trim((*r)["navigationEndpoint"]["browseEndpoint"].str("browseId"));
        if (browse.rfind("VL", 0) == 0)
            browse = browse.substr(2);
        std::string title = trim(runs_text((*r)["title"]["runs"]));
        if (title.empty())
            title = trim(runs_text((*r)["flexColumns"].at(0)
                                       ["musicResponsiveListItemFlexColumnRenderer"]["text"]
                                       ["runs"]));
        if (browse.empty() || title.empty())
            continue;
        const std::string thumb = util::renderer_thumb(*r);
        std::string count =
            trim(runs_text((*r)["subtitle"]["runs"]));
        if (const jsonv::Value *fixed = &(*r)["fixedColumns"].at(0)["musicResponsiveListItemFixedColumnRenderer"]["text"]["runs"];
            !runs_text(*fixed).empty())
            count = trim(runs_text(*fixed));
        if (!first)
            out += ",";
        first = false;
        out += "{\"title\":\"" + escape(title) + "\",\"playlistId\":\"" + escape(browse) +
               "\",\"count\":\"" + escape(count) + "\",\"thumbnails\":[{\"url\":\"" +
               escape(thumb) + "\"}]}";
    }
    out += "]";
    json = out;
    finish_trace(reply, "LIBRARY", (int)rows.size());
    return true;
}


// --------------------------------------------------------------- account writes

bool parse_payload(const std::string &payload, jsonv::Value &root, std::string &error)
{
    std::string parse_error;
    if (!jsonv::Value::parse(payload.empty() ? "{}" : payload, root, parse_error) ||
        !root.is_object())
    {
        error = "Bad command payload";
        return false;
    }
    return true;
}

std::string id_array(const jsonv::Value &v)
{
    std::string out = "[";
    if (v.is_array())
        for (std::size_t i = 0; i < v.size(); ++i)
        {
            if (i)
                out += ",";
            out += "\"" + escape(v.at(i).as_string()) + "\"";
        }
    out += "]";
    return out;
}

bool write_call(const std::string &endpoint, const std::string &fields,
                std::string &json, std::string &error)
{
    if (!load_auth().loaded)
    {
        error = "Sign in to YouTube Music to change your library";
        return false;
    }
    WebReply reply;
    if (!web_call(endpoint, fields, reply, error))
        return false;
    const std::string status = reply.root.str("status");
    if (!status.empty() && status != "STATUS_SUCCEEDED" && status != "SUCCEEDED")
    {
        finish_trace(reply, "WRITE", 0);
        error = "YouTube rejected the change (" + status + ")";
        return false;
    }
    const std::string playlist_id = reply.root.str("playlistId");
    json = "{\"status\":\"ok\"";
    if (!playlist_id.empty())
        json += ",\"playlistId\":\"" + escape(playlist_id) + "\"";
    json += "}";
    finish_trace(reply, "WRITE", 1);
    return true;
}

bool rate_song(const std::string &payload, std::string &json, std::string &error)
{
    jsonv::Value root;
    if (!parse_payload(payload, root, error))
        return false;
    const std::string video_id = root.str("videoId");
    std::string rating = root.str("rating");
    if (rating.empty())
        rating = "LIKE";
    if (!is_valid_video_id(video_id))
    {
        error = "Missing videoId";
        return false;
    }
    std::string endpoint;
    if (rating == "LIKE")
        endpoint = "like/like";
    else if (rating == "DISLIKE")
        endpoint = "like/dislike";
    else if (rating == "INDIFFERENT")
        endpoint = "like/removelike";
    else
    {
        error = "Invalid rating: " + rating;
        return false;
    }
    return write_call(endpoint, "\"target\":{\"videoId\":\"" + escape(video_id) + "\"}",
                      json, error);
}

bool create_playlist(const std::string &payload, std::string &json, std::string &error)
{
    jsonv::Value root;
    if (!parse_payload(payload, root, error))
        return false;
    const std::string title = root.str("title");
    if (title.empty())
    {
        error = "Missing title";
        return false;
    }
    std::string privacy = root.str("privacyStatus");
    if (privacy.empty())
        privacy = "PRIVATE";
    std::string fields = "\"title\":\"" + escape(title) + "\",\"privacyStatus\":\"" +
                         escape(privacy) + "\"";
    const std::string description = root.str("description");
    if (!description.empty())
        fields += ",\"description\":\"" + escape(description) + "\"";
    const jsonv::Value &ids = root["videoIds"];
    if (ids.is_array() && ids.size() > 0)
        fields += ",\"videoIds\":" + id_array(ids);
    return write_call("playlist/create", fields, json, error);
}

bool delete_playlist(const std::string &payload, std::string &json, std::string &error)
{
    jsonv::Value root;
    if (!parse_payload(payload, root, error))
        return false;
    const std::string id = root.str("playlistId");
    if (id.empty())
    {
        error = "Missing playlistId";
        return false;
    }
    return write_call("playlist/delete", "\"playlistId\":\"" + escape(id) + "\"", json,
                      error);
}

bool edit_playlist(const std::string &payload, std::string &json, std::string &error)
{
    jsonv::Value root;
    if (!parse_payload(payload, root, error))
        return false;
    const std::string id = root.str("playlistId");
    if (id.empty())
    {
        error = "Missing playlistId";
        return false;
    }
    std::string actions;
    auto add_action = [&actions](const std::string &action) {
        if (!actions.empty())
            actions += ",";
        actions += action;
    };
    const std::string title = root.str("title");
    if (!title.empty())
        add_action("{\"action\":\"ACTION_SET_PLAYLIST_NAME\",\"playlistName\":\"" +
                   escape(title) + "\"}");
    const std::string description = root.str("description");
    if (!description.empty())
        add_action("{\"action\":\"ACTION_SET_PLAYLIST_DESCRIPTION\","
                   "\"playlistDescription\":\"" + escape(description) + "\"}");
    const std::string privacy = root.str("privacyStatus");
    if (!privacy.empty())
        add_action("{\"action\":\"ACTION_SET_PLAYLIST_PRIVACY\",\"playlistPrivacy\":\"" +
                   escape(privacy) + "\"}");
    const jsonv::Value &move = root["moveItem"];
    if (move.is_object())
    {
        const std::string set_video_id = move.str("setVideoId");
        const std::string successor = move.get("afterItemId").is_string()
                                          ? move.str("afterItemId")
                                          : std::string();
        if (!set_video_id.empty())
        {
            std::string action =
                "{\"action\":\"ACTION_MOVE_VIDEO_BEFORE\",\"setVideoId\":\"" +
                escape(set_video_id) + "\"";
            if (!successor.empty())
                action += ",\"movedSetVideoIdSuccessor\":\"" + escape(successor) + "\"";
            action += "}";
            add_action(action);
        }
    }
    if (actions.empty())
    {
        error = "Nothing to change";
        return false;
    }
    return write_call("browse/edit_playlist",
                      "\"playlistId\":\"" + escape(id) + "\",\"actions\":[" + actions + "]",
                      json, error);
}

bool add_playlist_items(const std::string &payload, std::string &json, std::string &error)
{
    jsonv::Value root;
    if (!parse_payload(payload, root, error))
        return false;
    const std::string id = root.str("playlistId");
    const jsonv::Value &ids = root["videoIds"];
    if (id.empty() || !ids.is_array() || ids.size() == 0)
    {
        error = "Missing playlistId or videoIds";
        return false;
    }
    std::string actions;
    std::vector<std::string> seen;
    for (std::size_t i = 0; i < ids.size(); ++i)
    {
        const std::string video = ids.at(i).as_string();
        if (video.size() != 11)
            continue;
        if (std::find(seen.begin(), seen.end(), video) != seen.end())
            continue;
        seen.push_back(video);
        if (!actions.empty())
            actions += ",";
        actions += "{\"action\":\"ACTION_ADD_VIDEO\",\"addedVideoId\":\"" +
                   escape(video) + "\"}";
    }
    if (actions.empty())
    {
        error = "No valid video ids";
        return false;
    }
    return write_call("browse/edit_playlist",
                      "\"playlistId\":\"" + escape(id) + "\",\"actions\":[" + actions + "]",
                      json, error);
}

bool remove_playlist_items(const std::string &payload, std::string &json,
                           std::string &error)
{
    jsonv::Value root;
    if (!parse_payload(payload, root, error))
        return false;
    const std::string id = root.str("playlistId");
    const jsonv::Value &videos = root["videos"];
    if (id.empty() || !videos.is_array() || videos.size() == 0)
    {
        error = "Missing playlistId or videos";
        return false;
    }
    std::string actions;
    for (std::size_t i = 0; i < videos.size(); ++i)
    {
        const jsonv::Value &v = videos.at(i);
        const std::string set_video_id = v.str("setVideoId");
        const std::string video = v.str("videoId");
        if (set_video_id.empty() || video.empty())
            continue;
        if (!actions.empty())
            actions += ",";
        actions += "{\"action\":\"ACTION_REMOVE_VIDEO\",\"setVideoId\":\"" +
                   escape(set_video_id) + "\",\"removedVideoId\":\"" + escape(video) +
                   "\"}";
    }
    if (actions.empty())
    {
        error = "No removable items";
        return false;
    }
    return write_call("browse/edit_playlist",
                      "\"playlistId\":\"" + escape(id) + "\",\"actions\":[" + actions + "]",
                      json, error);
}


// ---------------------------------------------------------------------- lyrics
//
// Unison/Better Lyrics word timing, enhanced LRC parsing and the translation
// flow follow ytm-rs (GPL-3.0); the implementation is C++.

namespace
{
std::string url_encode(const std::string &text)
{
    static const char *hex = "0123456789ABCDEF";
    std::string out;
    for (unsigned char c : text)
    {
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~')
            out += (char)c;
        else
        {
            out += '%';
            out += hex[c >> 4];
            out += hex[c & 0xF];
        }
    }
    return out;
}

std::string get_text(const std::string &url, long long *ms = nullptr,
                     const std::string &user_agent = "")
{
    std::string jar;
    std::vector<HttpHeader> headers = {
        {"User-Agent", user_agent.empty() ? std::string(web_user_agent()) : user_agent},
        {"Accept", "application/json,text/plain,*/*"},
    };
    const HttpResult res = http_get(url, headers, jar);
    if (ms)
        *ms = res.ms;
    return res.ok ? res.body : std::string();
}

std::string format_ms_as_sec(int ms)
{
    if (ms <= 0)
        return "0";
    const int sec = ms / 1000;
    const int rem = ms % 1000;
    if (rem == 0)
        return std::to_string(sec);
    char buf[8];
    std::snprintf(buf, sizeof(buf), ".%03d", rem);
    std::string s = std::to_string(sec) + buf;
    while (s.back() == '0')
        s.pop_back();
    return s;
}

// Helper above parse_plain_or_lrc_lines handles LRC and plain text.

std::string ascii_lower(std::string s)
{
    for (char &c : s)
        c = (char)std::tolower((unsigned char)c);
    return s;
}

bool contains_ci(const std::string &haystack, const std::string &needle)
{
    if (needle.empty())
        return true;
    return ascii_lower(haystack).find(ascii_lower(needle)) != std::string::npos;
}

bool contains_word_ci(const std::string &lower_text, const std::string &word)
{
    std::size_t pos = 0;
    while ((pos = lower_text.find(word, pos)) != std::string::npos)
    {
        const bool left_ok = (pos == 0 || !std::isalnum((unsigned char)lower_text[pos - 1]));
        const std::size_t end = pos + word.size();
        const bool right_ok = (end == lower_text.size() || !std::isalnum((unsigned char)lower_text[end]));
        if (left_ok && right_ok)
            return true;
        pos += 1;
    }
    return false;
}

std::string primary_artist(const std::string &artist)
{
    std::string out = clean_artist_name(artist);
    const std::string lower = ascii_lower(out);
    static const char *kSeps[] = {", ", " & ", " / ", " feat. ", " ft. ", " featuring ", " x "};
    std::size_t best = std::string::npos;
    for (const char *sep : kSeps)
    {
        const std::string s(sep);
        const std::size_t p = (s == " x ") ? out.find(s) : lower.find(s);
        if (p != std::string::npos && p > 0 && p < best)
            best = p;
    }
    if (best != std::string::npos)
        out = trim(out.substr(0, best));
    return out;
}

bool extract_dash_artist_title(const std::string &raw_title,
                               std::string &out_artist,
                               std::string &out_title)
{
    const std::size_t dash = raw_title.find(" - ");
    if (dash == std::string::npos || dash == 0)
        return false;
    const std::string lhs = clean_artist_name(raw_title.substr(0, dash));
    const std::string rhs = clean_song_title(raw_title.substr(dash + 3), lhs);
    if (lhs.empty() || rhs.empty())
        return false;
    out_artist = lhs;
    out_title = rhs;
    return true;
}

// `title_artist_score` is defined in `namespace native`.

long long json_ms(const jsonv::Value &v)
{
    if (v.is_number())
        return v.as_int();
    if (v.is_string() && !v.as_string().empty())
        return std::atoll(v.as_string().c_str());
    return 0;
}

struct LyricMatch
{
    std::vector<LyricLine> lines;
    std::string source;
    std::string language;
    bool synced = false;
    bool has_words = false;
    bool low_confidence = false;
};

bool has_any_words(const std::vector<LyricLine> &lines)
{
    return std::any_of(lines.begin(), lines.end(), [](const LyricLine &l) {
        return !l.words.empty() || !l.bg_words.empty();
    });
}

bool has_any_sync(const std::vector<LyricLine> &lines)
{
    return std::any_of(lines.begin(), lines.end(), [](const LyricLine &l) {
        return l.start_ms > 0 || l.end_ms > 0 || !l.words.empty() || !l.bg_words.empty();
    });
}

std::string xml_unescape(const std::string &text);

bool strip_agent_prefix(std::string &text, std::string &out_agent)
{
    std::size_t i = 0;
    while (i < text.size() && std::isspace((unsigned char)text[i]))
        ++i;
    if (i >= text.size())
        return false;

    // Match "[v1]" / "[v2:]" (case-insensitive).
    if (text[i] == '[' && i + 3 < text.size() &&
        (text[i + 1] == 'v' || text[i + 1] == 'V'))
    {
        std::size_t j = i + 2;
        while (j < text.size() && std::isdigit((unsigned char)text[j]))
            ++j;
        const std::size_t dlen = j - (i + 2);
        if (dlen >= 1 && dlen <= 4)
        {
            if (j < text.size() && text[j] == ':')
                ++j;
            if (j < text.size() && text[j] == ']')
            {
                const std::string digits = text.substr(i + 2, dlen);
                if (std::atoi(digits.c_str()) > 0)
                {
                    if (out_agent.empty())
                        out_agent = "v" + digits;
                    std::size_t after = j + 1;
                    while (after < text.size() && text[after] == ' ')
                        ++after;
                    text.erase(0, after);
                    return true;
                }
            }
        }
    }

    // Match "v1:" / "v2 :" (case-insensitive).
    if ((text[i] == 'v' || text[i] == 'V') && i + 2 < text.size() &&
        std::isdigit((unsigned char)text[i + 1]))
    {
        std::size_t j = i + 1;
        while (j < text.size() && std::isdigit((unsigned char)text[j]))
            ++j;
        const std::size_t dlen = j - (i + 1);
        std::size_t k = j;
        while (k < text.size() && text[k] == ' ')
            ++k;
        if (dlen >= 1 && dlen <= 4 && k < text.size() && text[k] == ':')
        {
            const std::string digits = text.substr(i + 1, dlen);
            if (std::atoi(digits.c_str()) > 0)
            {
                if (out_agent.empty())
                    out_agent = "v" + digits;
                std::size_t after = k + 1;
                while (after < text.size() && text[after] == ' ')
                    ++after;
                text.erase(0, after);
                return true;
            }
        }
    }
    return false;
}

bool lyric_text_meaningful(const std::string &text);

bool is_non_vocal_paren(const std::string &inner)
{
    const std::string trimmed = trim(inner);
    if (trimmed.empty() || !lyric_text_meaningful(trimmed))
        return true;
    const std::string low = ascii_lower(trimmed);
    auto all_digits = [](const std::string &s) {
        return !s.empty() && std::all_of(s.begin(), s.end(), [](unsigned char c) {
            return std::isdigit(c);
        });
    };
    if ((low[0] == 'x' && all_digits(low.substr(1))) ||
        (low.back() == 'x' && all_digits(low.substr(0, low.size() - 1))))
        return true;
    if (low == "repeat" || low.rfind("repeat ", 0) == 0 || low.rfind("repeat:", 0) == 0)
        return true;

    static const char *kExact[] = {
        "instrumental", "intro", "outro", "verse", "chorus",
        "pre-chorus", "pre chorus", "post-chorus", "post chorus",
        "bridge", "hook", "interlude", "solo", "break", "breakdown",
        "spoken", "ad-lib", "ad lib", "adlib", "ad-libs", "ad libs",
        "vocalizing", "humming", "laughter", "laughing", "applause",
        "cheering", "music", "pause", "fade out", "fade in", "drop",
        "beat drop"};
    for (const char *tag : kExact)
        if (low == tag)
            return true;

    if (low.rfind("verse ", 0) == 0 || low.rfind("chorus ", 0) == 0 ||
        low.rfind("instrumental ", 0) == 0 || low.rfind("spoken ", 0) == 0 ||
        (low.size() > 5 && low.compare(low.size() - 5, 5, " solo") == 0))
        return true;
    return false;
}

std::size_t find_matching_close_paren(const std::string &s, std::size_t open)
{
    int depth = 0;
    for (std::size_t i = open; i < s.size(); ++i)
    {
        if (s[i] == '(')
            ++depth;
        else if (s[i] == ')')
        {
            --depth;
            if (depth == 0)
                return i;
        }
    }
    return std::string::npos;
}

std::size_t find_matching_open_paren(const std::string &s, std::size_t close)
{
    int depth = 0;
    for (std::size_t i = close + 1; i > 0; --i)
    {
        const std::size_t idx = i - 1;
        if (s[idx] == ')')
            ++depth;
        else if (s[idx] == '(')
        {
            --depth;
            if (depth == 0)
                return idx;
        }
    }
    return std::string::npos;
}

void clean_paren_tokens(std::vector<LyricWord> &words)
{
    std::vector<LyricWord> out;
    out.reserve(words.size());
    for (LyricWord &w : words)
    {
        const bool had_trail = !w.text.empty() && w.text.back() == ' ';
        std::string t;
        t.reserve(w.text.size());
        for (char c : w.text)
            if (c != '(' && c != ')')
                t += c;
        t = trim(t);
        if (t.empty())
            continue;
        if (t == "," || t == ";")
        {
            if (!out.empty())
            {
                while (!out.back().text.empty() && out.back().text.back() == ' ')
                    out.back().text.pop_back();
                out.back().text += t;
                if (had_trail)
                    out.back().text += ' ';
            }
            continue;
        }
        if (had_trail && t.back() != ' ')
            t += ' ';
        w.text = std::move(t);
        out.push_back(std::move(w));
    }
    while (!out.empty() && !out.back().text.empty() && out.back().text.back() == ' ')
        out.back().text.pop_back();
    words = std::move(out);
}

void split_parenthesized_bg(std::vector<LyricLine> &lines)
{
    for (LyricLine &line : lines)
    {
        if (line.is_background || !line.bg_text.empty() || !line.bg_words.empty())
            continue;
        const std::string trimmed = trim(line.text);
        if (trimmed.empty() || trimmed.find('(') == std::string::npos)
            continue;

        // 1. Standalone full-line parenthesized vocal(s): "(A)" or "(A), (B)".
        {
            std::vector<std::string> groups;
            bool standalone = true;
            bool any_vocal = false;
            bool any_non_vocal = false;
            std::size_t i = 0;
            while (i < trimmed.size())
            {
                while (i < trimmed.size() &&
                       (std::isspace((unsigned char)trimmed[i]) ||
                        trimmed[i] == ',' || trimmed[i] == ';'))
                    ++i;
                if (i >= trimmed.size())
                    break;
                if (trimmed[i] != '(')
                {
                    standalone = false;
                    break;
                }
                const std::size_t close = find_matching_close_paren(trimmed, i);
                if (close == std::string::npos)
                {
                    standalone = false;
                    break;
                }
                const std::string inner = trim(trimmed.substr(i + 1, close - i - 1));
                if (is_non_vocal_paren(inner))
                    any_non_vocal = true;
                else if (!inner.empty())
                {
                    any_vocal = true;
                    groups.push_back(inner);
                }
                i = close + 1;
            }
            if (standalone && any_vocal && !any_non_vocal)
            {
                std::string joined;
                for (std::size_t g = 0; g < groups.size(); ++g)
                {
                    if (g)
                        joined += ", ";
                    joined += groups[g];
                }
                line.is_background = true;
                line.text = std::move(joined);
                if (!line.words.empty())
                    clean_paren_tokens(line.words);
                continue;
            }
        }

        // 2. Trailing parenthesized vocal group(s): "Main (bg)" or "Main (bg1), (bg2)".
        auto find_trailing_split = [&](const std::string &src,
                                       std::vector<std::string> &rev_groups,
                                       std::vector<bool> &rev_had_comma,
                                       std::size_t &cut_pos) -> bool {
            rev_groups.clear();
            rev_had_comma.clear();
            std::size_t pos = src.size();
            while (pos > 0 && std::isspace((unsigned char)src[pos - 1]))
                --pos;
            cut_pos = pos;
            while (pos > 0 && src[pos - 1] == ')')
            {
                const std::size_t close = pos - 1;
                const std::size_t open = find_matching_open_paren(src, close);
                if (open == std::string::npos)
                    break;
                const std::string inner = trim(src.substr(open + 1, close - open - 1));
                if (is_non_vocal_paren(inner))
                    break;
                bool comma_sep = false;
                std::size_t prev = open;
                while (prev > 0 && std::isspace((unsigned char)src[prev - 1]))
                    --prev;
                if (prev > 0 && src[prev - 1] == ',')
                {
                    comma_sep = true;
                    --prev;
                    while (prev > 0 && std::isspace((unsigned char)src[prev - 1]))
                        --prev;
                }
                rev_groups.push_back(inner);
                rev_had_comma.push_back(comma_sep);
                cut_pos = open;
                if (prev > 0 && src[prev - 1] == ')')
                {
                    pos = prev;
                    continue;
                }
                break;
            }
            if (rev_groups.empty())
                return false;
            std::string main_check = trim(src.substr(0, cut_pos));
            if (!main_check.empty() && main_check.back() == ',')
                main_check = trim(main_check.substr(0, main_check.size() - 1));
            return !main_check.empty();
        };

        std::vector<std::string> rev_groups;
        std::vector<bool> rev_had_comma;
        std::size_t cut_pos = 0;
        if (!find_trailing_split(trimmed, rev_groups, rev_had_comma, cut_pos))
            continue;

        std::string main_part = trim(trimmed.substr(0, cut_pos));
        if (!main_part.empty() && main_part.back() == ',')
            main_part = trim(main_part.substr(0, main_part.size() - 1));

        std::string bg_joined;
        for (std::size_t idx = rev_groups.size(); idx > 0; --idx)
        {
            const std::size_t k = idx - 1;
            if (!bg_joined.empty())
                bg_joined += rev_had_comma[k] ? ", " : " ";
            bg_joined += rev_groups[k];
        }

        if (!line.words.empty())
        {
            std::string joined_words;
            for (const LyricWord &w : line.words)
                joined_words += w.text;
            std::vector<std::string> w_groups;
            std::vector<bool> w_comma;
            std::size_t w_cut = 0;
            if (find_trailing_split(joined_words, w_groups, w_comma, w_cut))
            {
                std::vector<LyricWord> main_words;
                std::vector<LyricWord> bg_words;
                std::size_t offset = 0;
                for (const LyricWord &w : line.words)
                {
                    const std::size_t w_start = offset;
                    const std::size_t w_end = offset + w.text.size();
                    offset = w_end;
                    if (w_end <= w_cut)
                    {
                        main_words.push_back(w);
                    }
                    else if (w_start >= w_cut)
                    {
                        bg_words.push_back(w);
                    }
                    else
                    {
                        const std::size_t local = w_cut - w_start;
                        const std::string left = trim(w.text.substr(0, local));
                        const std::string right = w.text.substr(local);
                        if (!left.empty())
                            main_words.push_back({w.start_ms, w.end_ms, left});
                        if (!trim(right).empty())
                            bg_words.push_back({w.start_ms, w.end_ms, right});
                    }
                }
                while (!main_words.empty() && !main_words.back().text.empty() &&
                       (main_words.back().text.back() == ' ' ||
                        main_words.back().text.back() == ','))
                    main_words.back().text.pop_back();
                if (!main_words.empty() && main_words.back().text.empty())
                    main_words.pop_back();
                clean_paren_tokens(bg_words);
                if (!main_words.empty() && !bg_words.empty())
                {
                    line.words = std::move(main_words);
                    line.bg_words = std::move(bg_words);
                }
            }
        }
        line.text = std::move(main_part);
        line.bg_text = std::move(bg_joined);
    }
}

std::vector<LyricLine> parse_plain_or_lrc_lines(const std::string &text)
{
    std::vector<LyricLine> lines = parse_rich_lrc(text);
    const bool any_synced = std::any_of(lines.begin(), lines.end(), [](const LyricLine &l) {
        return l.start_ms > 0 || !l.words.empty();
    });
    if (!lines.empty() && any_synced)
        return lines;
    lines.clear();
    std::size_t p = 0;
    while (p < text.size())
    {
        std::size_t e = text.find('\n', p);
        if (e == std::string::npos)
            e = text.size();
        std::string line_text = trim(xml_unescape(text.substr(p, e - p)));
        std::string agent;
        strip_agent_prefix(line_text, agent);
        line_text = trim(line_text);
        if (!line_text.empty())
        {
            LyricLine l;
            l.text = std::move(line_text);
            l.agent = std::move(agent);
            lines.push_back(std::move(l));
        }
        p = e + 1;
    }
    split_parenthesized_bg(lines);
    return lines;
}

bool parse_ytm_lyrics_lines(const std::string &body,
                            std::vector<LyricLine> &out_lines,
                            std::string &out_source,
                            bool &out_synced)
{
    out_lines.clear();
    out_synced = false;
    if (body.empty())
        return false;
    jsonv::Value root;
    std::string parse_error;
    if (!jsonv::Value::parse(body, root, parse_error))
        return false;

    const jsonv::Value *timed = nullptr;
    const jsonv::Value *desc_shelf = nullptr;
    std::function<void(const jsonv::Value &)> walk = [&](const jsonv::Value &v) {
        if (v.is_object())
        {
            const jsonv::Value &t = v["timedLyricsData"];
            if (t.is_array() && t.size() > 0 && !timed)
                timed = &t;
            const jsonv::Value &d = v["musicDescriptionShelfRenderer"];
            if (d.is_object() && !desc_shelf)
                desc_shelf = &d;
            for (const auto &kv : v.members())
                walk(kv.second);
        }
        else if (v.is_array())
        {
            for (std::size_t i = 0; i < v.size(); ++i)
                walk(v.at(i));
        }
    };
    walk(root);

    out_source = find_string(root, "sourceMessage");
    if (out_source.rfind("source:", 0) == 0 || out_source.rfind("Source:", 0) == 0)
        out_source = trim(out_source.substr(7));
    if (out_source.empty() && desc_shelf)
    {
        std::string footer = trim(runs_text((*desc_shelf)["footer"]["runs"]));
        if (footer.rfind("source:", 0) == 0 || footer.rfind("Source:", 0) == 0)
            footer = trim(footer.substr(7));
        if (!footer.empty())
            out_source = std::move(footer);
    }
    if (out_source.empty())
        out_source = "YouTube";

    if (timed && timed->size() > 0)
    {
        for (std::size_t i = 0; i < timed->size(); ++i)
        {
            const jsonv::Value &item = timed->at(i);
            std::string text = trim(xml_unescape(item.str("lyricLine")));
            std::string agent;
            strip_agent_prefix(text, agent);
            text = trim(text);
            if (text.empty())
                continue;
            const jsonv::Value &cue = item["cueRange"];
            LyricLine line;
            line.start_ms = (int)json_ms(cue["startTimeMilliseconds"]);
            line.end_ms = (int)json_ms(cue["endTimeMilliseconds"]);
            line.text = std::move(text);
            line.agent = std::move(agent);
            out_lines.push_back(std::move(line));
        }
        if (!out_lines.empty())
        {
            out_synced = has_any_sync(out_lines);
            if (out_synced)
                std::stable_sort(out_lines.begin(), out_lines.end(),
                                 [](const LyricLine &a, const LyricLine &b) {
                                     return a.start_ms < b.start_ms;
                                 });
            for (std::size_t i = 0; i + 1 < out_lines.size(); ++i)
                if (out_lines[i].end_ms <= out_lines[i].start_ms)
                    out_lines[i].end_ms = out_lines[i + 1].start_ms;
            split_parenthesized_bg(out_lines);
            return true;
        }
    }

    if (desc_shelf)
    {
        const std::string desc = trim(xml_unescape(runs_text((*desc_shelf)["description"]["runs"])));
        if (!desc.empty())
        {
            out_lines = parse_plain_or_lrc_lines(desc);
            out_synced = false;
            return !out_lines.empty();
        }
    }
    return false;
}

// YouTube Music's timed or plain lyrics, served by ANDROID_MUSIC browse.
bool ytm_timed_match(const std::string &browse_id, LyricMatch &out)
{
    if (browse_id.empty())
        return false;
    const std::string body =
        "{\"context\":{\"client\":{\"clientName\":\"ANDROID_MUSIC\","
        "\"clientVersion\":\"7.21.50\",\"androidSdkVersion\":34,"
        "\"osName\":\"Android\",\"osVersion\":\"14\",\"hl\":\"en\",\"gl\":\"US\","
        "\"utcOffsetMinutes\":0}},\"browseId\":\"" + escape(browse_id) + "\"}";
    std::vector<HttpHeader> headers = {
        {"User-Agent", "com.google.android.apps.youtube.music/7.21.50 (Linux; U; "
                       "Android 14) gzip"},
        {"Origin", kMusicOrigin},
    };
    std::string jar;
    const HttpResult res = http_post_json(
        "https://music.youtube.com/youtubei/v1/browse?alt=json", body, headers, jar);
    if (!res.ok)
        return false;
    out = LyricMatch{};
    return parse_ytm_lyrics_lines(res.body, out.lines, out.source, out.synced);
}

bool extract_lrclib_hit(const jsonv::Value &hit, LyricMatch &out)
{
    if (!hit.is_object() || hit.boolean("instrumental"))
        return false;
    if (hit.boolean("hasWordSync"))
    {
        const std::string yaml = hit.str("lyricsfile");
        if (!yaml.empty())
        {
            std::string lang;
            bool instrumental = false;
            std::vector<LyricLine> lines = parse_lrclib_yaml(yaml, lang, instrumental);
            if (!instrumental && !lines.empty() && has_any_words(lines))
            {
                out = LyricMatch{};
                out.lines = std::move(lines);
                out.source = "LRCLIB";
                out.language = std::move(lang);
                out.synced = true;
                out.has_words = true;
                return true;
            }
        }
    }
    const std::string synced = hit.str("syncedLyrics");
    if (!synced.empty())
    {
        std::vector<LyricLine> lines = parse_rich_lrc(synced);
        if (!lines.empty())
        {
            out = LyricMatch{};
            out.lines = std::move(lines);
            out.source = "LRCLIB";
            out.synced = has_any_sync(out.lines);
            out.has_words = has_any_words(out.lines);
            return true;
        }
    }
    const std::string plain = hit.str("plainLyrics");
    if (!plain.empty())
    {
        std::vector<LyricLine> lines = parse_plain_or_lrc_lines(plain);
        if (!lines.empty())
        {
            out = LyricMatch{};
            out.lines = std::move(lines);
            out.source = "LRCLIB";
            out.synced = false;
            return true;
        }
    }
    return false;
}

bool select_lrclib_search_payload(const std::string &body,
                                  const std::string &title,
                                  const std::string &artist,
                                  int duration,
                                  LyricMatch &best)
{
    jsonv::Value root;
    std::string parse_error;
    if (body.empty() || !jsonv::Value::parse(body, root, parse_error) || !root.is_array())
        return false;

    double best_score = -1e9;
    bool found = false;
    for (std::size_t i = 0; i < root.size(); ++i)
    {
        const jsonv::Value &hit = root.at(i);
        if (hit.boolean("instrumental"))
            continue;
        const int hit_dur = (int)(hit["duration"].as_double() + 0.5);
        if (duration > 0 && hit_dur > 0 && std::abs(hit_dur - duration) > 12)
            continue;
        const std::string h_title = hit.str("trackName");
        const std::string h_artist = hit.str("artistName");
        double score = title_artist_score(h_title, h_artist, title, artist);
        if (score < 0.0)
            continue;
        LyricMatch cand;
        if (!extract_lrclib_hit(hit, cand))
            continue;
        if (cand.has_words)
            score += 80.0;
        else if (cand.synced)
            score += 40.0;
        if (duration > 0 && hit_dur > 0)
            score += std::max(0.0, 20.0 - std::abs(hit_dur - duration));
        if (!found || score > best_score)
        {
            best_score = score;
            best = std::move(cand);
            found = true;
        }
    }
    return found;
}

bool pick_lrclib_search(const std::string &url,
                        const std::string &title,
                        const std::string &artist,
                        int duration,
                        LyricMatch &best)
{
    return select_lrclib_search_payload(get_text(url), title, artist, duration, best);
}

bool lrclib_match(const std::string &title, const std::string &artist, int duration,
                  LyricMatch &out)
{
    out = LyricMatch{};
    if (title.empty() || artist.empty())
        return false;
    const std::string ctitle = clean_song_title(title, artist);
    const std::string cartist = clean_artist_name(artist);
    const std::string partist = primary_artist(cartist);

    // 1. Exact /api/get with duration when known.
    std::string get_url = "https://lrclib.net/api/get?artist_name=" +
                          url_encode(cartist) + "&track_name=" + url_encode(ctitle);
    if (duration > 0)
        get_url += "&duration=" + std::to_string(duration);
    {
        const std::string body = get_text(get_url);
        jsonv::Value root;
        std::string parse_error;
        if (!body.empty() && jsonv::Value::parse(body, root, parse_error) &&
            root.is_object() && !root.boolean("instrumental"))
        {
            const int hit_dur = (int)(root["duration"].as_double() + 0.5);
            const std::string h_title = root.str("trackName");
            const std::string h_artist = root.str("artistName");
            const bool meta_ok =
                (h_title.empty() && h_artist.empty()) ||
                title_artist_score(h_title, h_artist, ctitle, cartist) >= 0.0;
            if (meta_ok &&
                (duration <= 0 || hit_dur <= 0 || std::abs(hit_dur - duration) <= 10))
            {
                if (extract_lrclib_hit(root, out) && out.synced)
                    return true;
            }
        }
    }

    // 2. /api/search with cleaned artist_name & track_name (scored by duration + word sync).
    LyricMatch best = out;
    if (pick_lrclib_search("https://lrclib.net/api/search?artist_name=" +
                               url_encode(cartist) + "&track_name=" + url_encode(ctitle),
                           ctitle, cartist, duration, best) &&
        best.has_words)
    {
        out = std::move(best);
        return true;
    }

    // 3. Fallback /api/search?q= with primary artist (catches multi-artist / VEVO mismatches).
    if (!best.synced)
    {
        const std::string q_artist = partist.empty() ? cartist : partist;
        LyricMatch q_best;
        if (pick_lrclib_search("https://lrclib.net/api/search?q=" +
                                   url_encode(ctitle + " " + q_artist),
                               ctitle, q_artist, duration, q_best))
        {
            if (q_best.has_words || (q_best.synced && !best.synced) || best.lines.empty())
                best = std::move(q_best);
        }
    }
    if (!best.lines.empty())
    {
        out = std::move(best);
        return true;
    }
    return false;
}

bool parse_simpmusic_payload(const std::string &body,
                             const std::string &title,
                             const std::string &artist,
                             int duration,
                             LyricMatch &out)
{
    out = LyricMatch{};
    if (body.empty())
        return false;
    jsonv::Value root;
    std::string parse_error;
    if (!jsonv::Value::parse(body, root, parse_error) || !root.is_object())
        return false;
    const jsonv::Value &data = root["data"];
    if (!data.is_array() || data.size() == 0)
        return false;

    auto strip_credit = [](const std::string &raw) {
        std::string out_lrc;
        out_lrc.reserve(raw.size());
        std::size_t p = 0;
        while (p < raw.size())
        {
            std::size_t e = raw.find('\n', p);
            if (e == std::string::npos)
                e = raw.size();
            const std::string line = raw.substr(p, e - p);
            std::string body_part = line;
            const std::size_t rb = line.find(']');
            if (rb != std::string::npos)
                body_part = line.substr(rb + 1);
            const std::string low = ascii_lower(trim(body_part));
            if (low.rfind("synced by noob.exe", 0) != 0 &&
                low.rfind("synced by ", 0) != 0)
            {
                if (!out_lrc.empty())
                    out_lrc += '\n';
                out_lrc += line;
            }
            p = e + 1;
        }
        return out_lrc;
    };

    double best_score = -1e9;
    bool found = false;
    for (std::size_t i = 0; i < data.size(); ++i)
    {
        const jsonv::Value &item = data.at(i);
        const int item_dur = (int)item["durationSeconds"].as_int();
        if (duration > 0 && item_dur > 0 && std::abs(item_dur - duration) > 10)
            continue;
        const long long vote = item["vote"].as_int();
        if (vote < 0)
            continue;

        double ta_score = 0.0;
        const std::string item_title = item.str("songTitle");
        const std::string item_artist = item.str("artistName");
        if (!title.empty())
        {
            if (item_title.empty() && item_artist.empty())
            {
                if (vote <= 0)
                    continue;
            }
            else
            {
                ta_score = title_artist_score(item_title, item_artist, title, artist);
                if (ta_score < (vote <= 0 ? 30.0 : 0.0))
                    continue;
            }
        }

        const std::string rich = item.str("richSyncLyrics");
        const std::string synced = item.str("syncedLyrics");
        const std::string plain = item.str("plainLyric");

        LyricMatch cand;
        double score = ta_score + (vote > 0 ? std::min<double>((double)vote * 5.0, 25.0) : 0.0);
        if (!rich.empty())
        {
            cand.lines = parse_rich_lrc(strip_credit(rich));
            cand.synced = has_any_sync(cand.lines);
            cand.has_words = has_any_words(cand.lines);
            score += cand.has_words ? 100.0 : (cand.synced ? 50.0 : 10.0);
        }
        if (cand.lines.empty() && !synced.empty())
        {
            cand.lines = parse_rich_lrc(strip_credit(synced));
            cand.synced = has_any_sync(cand.lines);
            cand.has_words = has_any_words(cand.lines);
            score += cand.synced ? 50.0 : 10.0;
        }
        if (cand.lines.empty() && !plain.empty())
        {
            cand.lines = parse_plain_or_lrc_lines(strip_credit(plain));
            cand.synced = false;
            score += 5.0;
        }
        if (cand.lines.empty())
            continue;
        if (duration > 0 && item_dur > 0)
            score += std::max(0.0, 20.0 - std::abs(item_dur - duration));
        cand.low_confidence = (vote <= 0);
        if (!found || score > best_score)
        {
            cand.source = "SimpMusic";
            best_score = score;
            out = std::move(cand);
            found = true;
        }
    }
    return found;
}

bool simpmusic_match(const std::string &video_id,
                     const std::string &title,
                     const std::string &artist,
                     int duration,
                     LyricMatch &out)
{
    out = LyricMatch{};
    if (video_id.empty())
        return false;
    const std::string body = get_text(
        "https://api-lyrics.simpmusic.org/v1/" + url_encode(video_id),
        nullptr, "SimpMusicLyrics/1.0");
    return parse_simpmusic_payload(body, title, artist, duration, out);
}

bool lrc_red_match(const std::string &title, const std::string &artist, int duration,
                   LyricMatch &out)
{
    out = LyricMatch{};
    if (title.empty())
        return false;
    const std::string ctitle = clean_song_title(title, artist);
    const std::string partist = primary_artist(artist);
    const std::string query = partist.empty() ? ctitle : (ctitle + " " + partist);
    const std::string body = get_text("https://lrc.red/api/v1?q=" + url_encode(query));
    if (body.empty())
        return false;
    jsonv::Value root;
    std::string parse_error;
    if (!jsonv::Value::parse(body, root, parse_error) || !root.is_object())
        return false;
    const jsonv::Value &results = root["results"];
    if (!results.is_array() || results.size() == 0)
        return false;

    double best_score = -1e9;
    std::string best_url;
    for (std::size_t i = 0; i < results.size(); ++i)
    {
        const jsonv::Value &item = results.at(i);
        std::string safe_url;
        if (!is_valid_lrc_red_url(item.str("lyricsUrl"), safe_url))
            continue;
        const int item_dur = (int)(item["duration"].as_double() + 0.5);
        if (duration > 0 && item_dur > 0 && std::abs(item_dur - duration) > 15)
            continue;
        double score = title_artist_score(item.str("track_name"), item.str("artist_name"),
                                          ctitle, partist);
        if (score < 0.0)
            continue;
        if (item.str("timing_type") == "word")
            score += 50.0;
        if (duration > 0 && item_dur > 0)
            score += std::max(0.0, 20.0 - std::abs(item_dur - duration));
        if (best_url.empty() || score > best_score)
        {
            best_score = score;
            best_url = std::move(safe_url);
        }
    }
    if (best_url.empty())
        return false;
    const std::string ttml = get_text(best_url);
    if (ttml.empty())
        return false;
    std::vector<LyricLine> lines = parse_ttml(ttml);
    if (lines.empty())
        return false;
    out = LyricMatch{};
    out.lines = std::move(lines);
    out.source = "lrc.red";
    out.synced = has_any_sync(out.lines);
    out.has_words = has_any_words(out.lines);
    return true;
}

bool lyrics_ovh_match(const std::string &title, const std::string &artist, LyricMatch &out)
{
    const std::string ctitle = clean_song_title(title, artist);
    const std::string partist = primary_artist(artist);
    if (ctitle.empty() || partist.empty())
        return false;
    const std::string body =
        get_text("https://api.lyrics.ovh/v1/" + url_encode(partist) + "/" +
                 url_encode(ctitle));
    if (body.empty())
        return false;
    jsonv::Value root;
    std::string parse_error;
    if (!jsonv::Value::parse(body, root, parse_error) || !root.is_object())
        return false;
    const std::string text = root.str("lyrics");
    if (text.empty())
        return false;
    out = LyricMatch{};
    out.lines = parse_plain_or_lrc_lines(text);
    out.source = "lyrics.ovh";
    out.synced = false;
    return !out.lines.empty();
}

// ------------------------------------------------------------------ Unison
// Unison (betterlyrics.org) returns TTML or enhanced LRC with word/syllable
// timings, plus a translation/romanization endpoint. This is the same source
// ytm-rs uses for its word-by-word view.

std::string xml_unescape_once(const std::string &text)
{
    std::string out;
    out.reserve(text.size());
    for (std::size_t i = 0; i < text.size();)
    {
        if (text[i] != '&')
        {
            out += text[i++];
            continue;
        }
        const std::size_t semi = text.find(';', i + 1);
        if (semi == std::string::npos || semi - i > 12)
        {
            out += text[i++];
            continue;
        }
        const std::string ent = text.substr(i + 1, semi - i - 1);
        const std::string low = ascii_lower(ent);
        if (low == "amp")
            out += '&';
        else if (low == "lt")
            out += '<';
        else if (low == "gt")
            out += '>';
        else if (low == "quot")
            out += '"';
        else if (low == "apos")
            out += '\'';
        else if (low == "nbsp")
            out += ' ';
        else if (low == "lsquo")
            out += "\xE2\x80\x98";
        else if (low == "rsquo")
            out += "\xE2\x80\x99";
        else if (low == "ldquo")
            out += "\xE2\x80\x9C";
        else if (low == "rdquo")
            out += "\xE2\x80\x9D";
        else if (low == "ndash")
            out += "\xE2\x80\x93";
        else if (low == "mdash")
            out += "\xE2\x80\x94";
        else if (low == "hellip")
            out += "\xE2\x80\xA6";
        else if (low == "copy")
            out += "\xC2\xA9";
        else if (low == "reg")
            out += "\xC2\xAE";
        else if (low == "trade")
            out += "\xE2\x84\xA2";
        else if (ent.size() >= 2 && ent[0] == '#')
        {
            const bool hex = (ent[1] == 'x' || ent[1] == 'X');
            const std::size_t start_idx = hex ? 2 : 1;
            const std::size_t digit_len = ent.size() - start_idx;
            bool valid_digits = digit_len > 0 && digit_len <= (hex ? 7u : 8u);
            for (std::size_t k = start_idx; k < ent.size() && valid_digits; ++k)
            {
                const unsigned char ch = (unsigned char)ent[k];
                if (hex ? !std::isxdigit(ch) : !std::isdigit(ch))
                    valid_digits = false;
            }
            unsigned long cp = 0;
            if (valid_digits)
                cp = std::strtoul(ent.c_str() + start_idx, nullptr, hex ? 16 : 10);
            if (!valid_digits || cp == 0 || cp > 0x10FFFF ||
                (cp >= 0xD800 && cp <= 0xDFFF))
            {
                out += text.substr(i, semi - i + 1);
            }
            else if (cp < 0x80)
            {
                out += (char)cp;
            }
            else if (cp < 0x800)
            {
                out += (char)(0xC0 | (cp >> 6));
                out += (char)(0x80 | (cp & 0x3F));
            }
            else if (cp < 0x10000)
            {
                out += (char)(0xE0 | (cp >> 12));
                out += (char)(0x80 | ((cp >> 6) & 0x3F));
                out += (char)(0x80 | (cp & 0x3F));
            }
            else
            {
                out += (char)(0xF0 | (cp >> 18));
                out += (char)(0x80 | ((cp >> 12) & 0x3F));
                out += (char)(0x80 | ((cp >> 6) & 0x3F));
                out += (char)(0x80 | (cp & 0x3F));
            }
        }
        else
            out += text.substr(i, semi - i + 1);
        i = semi + 1;
    }
    return out;
}

std::string xml_unescape(const std::string &text)
{
    std::string out = xml_unescape_once(text);
    if (out != text && out.find('&') != std::string::npos)
        out = xml_unescape_once(out);
    return out;
}

int ttml_time_ms(const std::string &raw)
{
    const std::string text = trim(raw);
    if (text.empty())
        return 0;
    if (text.find(':') == std::string::npos)
    {
        auto ends_with = [&](const char *suf) {
            const std::size_t len = std::strlen(suf);
            return text.size() > len &&
                   text.compare(text.size() - len, len, suf) == 0;
        };
        if (ends_with("ms"))
            return (int)(std::atof(text.c_str()) + 0.5);
        if (ends_with("s"))
            return (int)(std::atof(text.c_str()) * 1000.0 + 0.5);
        if (ends_with("m"))
            return (int)(std::atof(text.c_str()) * 60000.0 + 0.5);
        if (ends_with("h"))
            return (int)(std::atof(text.c_str()) * 3600000.0 + 0.5);
        return (int)(std::atof(text.c_str()) * 1000.0 + 0.5);
    }
    std::vector<double> parts;
    std::size_t pos = 0;
    while (pos <= text.size())
    {
        const std::size_t dot = text.find(':', pos);
        const std::string bit = text.substr(pos, dot == std::string::npos ? std::string::npos
                                                                         : dot - pos);
        parts.push_back(std::atof(bit.c_str()));
        if (dot == std::string::npos)
            break;
        pos = dot + 1;
    }
    if (parts.size() == 1)
        return (int)(parts[0] * 1000.0 + 0.5);
    if (parts.size() == 2)
        return (int)((parts[0] * 60.0 + parts[1]) * 1000.0 + 0.5);
    return (int)((parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]) * 1000.0 + 0.5);
}

std::string attr_value(const std::string &tag, const std::string &name)
{
    std::size_t pos = 0;
    while (pos < tag.size())
    {
        const std::size_t p = tag.find(name, pos);
        if (p == std::string::npos)
            return {};
        if (p == 0 || !std::isspace((unsigned char)tag[p - 1]))
        {
            pos = p + 1;
            continue;
        }
        std::size_t eq = p + name.size();
        while (eq < tag.size() && std::isspace((unsigned char)tag[eq]))
            ++eq;
        if (eq >= tag.size() || tag[eq] != '=')
        {
            pos = p + 1;
            continue;
        }
        ++eq;
        while (eq < tag.size() && std::isspace((unsigned char)tag[eq]))
            ++eq;
        if (eq >= tag.size() || (tag[eq] != '"' && tag[eq] != '\''))
        {
            pos = p + 1;
            continue;
        }
        const char quote = tag[eq++];
        const std::size_t q = tag.find(quote, eq);
        return q == std::string::npos ? std::string() : tag.substr(eq, q - eq);
    }
    return {};
}

std::string ttml_role(const std::string &tag)
{
    static const char *kRoleAttrs[] = {"ttm:role", "itunes:role", "lrc:role", "role"};
    for (const char *attr : kRoleAttrs)
    {
        const std::string val = attr_value(tag, attr);
        if (!val.empty())
            return val;
    }
    return {};
}

std::string strip_xml(const std::string &text)
{
    std::string out;
    out.reserve(text.size());
    for (std::size_t i = 0; i < text.size();)
    {
        if (text.compare(i, 4, "<!--") == 0)
        {
            const std::size_t end = text.find("-->", i + 4);
            if (end == std::string::npos)
                break;
            i = end + 3;
            continue;
        }
        if (text[i] == '<')
        {
            const std::size_t end = text.find('>', i + 1);
            if (end == std::string::npos)
                break;
            // Treat <br> / <br/> as word separator if needed.
            if (text.compare(i, 3, "<br") == 0 &&
                (i + 3 == end || std::isspace((unsigned char)text[i + 3]) || text[i + 3] == '/'))
                out += ' ';
            i = end + 1;
            continue;
        }
        out += text[i++];
    }
    return xml_unescape(out);
}

std::string collapse_ws(const std::string &text)
{
    std::string out;
    out.reserve(text.size());
    bool in_ws = false;
    for (unsigned char c : text)
    {
        if (std::isspace(c))
        {
            if (!in_ws)
            {
                out += ' ';
                in_ws = true;
            }
        }
        else
        {
            out += (char)c;
            in_ws = false;
        }
    }
    return out;
}

std::string clean_word_text(const std::string &unescaped)
{
    const bool had_trailing_space =
        !unescaped.empty() && unescaped.back() == ' ';
    std::string collapsed = trim(collapse_ws(unescaped));
    if (collapsed.empty())
        return {};
    if (had_trailing_space && collapsed.back() != ' ')
        collapsed += ' ';
    return collapsed;
}

bool is_tag_boundary(char c)
{
    return std::isspace((unsigned char)c) || c == '>' || c == '/';
}

std::size_t find_tag_end(const std::string &s, std::size_t pos, std::size_t limit)
{
    char quote = 0;
    for (std::size_t i = pos; i < limit; ++i)
    {
        const char c = s[i];
        if (quote)
        {
            if (c == quote)
                quote = 0;
        }
        else if (c == '"' || c == '\'')
        {
            quote = c;
        }
        else if (c == '>')
        {
            return i;
        }
    }
    return std::string::npos;
}

bool find_matching_span_close(const std::string &s, std::size_t se, std::size_t limit,
                              std::size_t &close_open, std::size_t &after_close)
{
    int depth = 1;
    std::size_t cur = se + 1;
    while (cur < limit)
    {
        const std::size_t lt = s.find('<', cur);
        if (lt == std::string::npos || lt >= limit)
            return false;
        if (s.compare(lt, 4, "<!--") == 0)
        {
            const std::size_t cend = s.find("-->", lt + 4);
            if (cend == std::string::npos || cend >= limit)
                return false;
            cur = cend + 3;
            continue;
        }
        if (s.compare(lt, 5, "<span") == 0 && lt + 5 < limit && is_tag_boundary(s[lt + 5]))
        {
            const std::size_t te = find_tag_end(s, lt, limit);
            if (te == std::string::npos)
                return false;
            if (te > lt && s[te - 1] != '/')
                ++depth;
            cur = te + 1;
            continue;
        }
        if (s.compare(lt, 6, "</span") == 0 && lt + 6 < limit &&
            (std::isspace((unsigned char)s[lt + 6]) || s[lt + 6] == '>'))
        {
            const std::size_t te = s.find('>', lt + 6);
            if (te == std::string::npos || te >= limit)
                return false;
            --depth;
            if (depth == 0)
            {
                close_open = lt;
                after_close = te + 1;
                return true;
            }
            cur = te + 1;
            continue;
        }
        const std::size_t te = find_tag_end(s, lt, limit);
        if (te == std::string::npos)
            return false;
        cur = te + 1;
    }
    return false;
}

bool has_child_timed_or_role_span(const std::string &s, std::size_t from, std::size_t to)
{
    std::size_t cur = from;
    while (cur < to)
    {
        const std::size_t lt = s.find('<', cur);
        if (lt == std::string::npos || lt >= to)
            break;
        if (s.compare(lt, 4, "<!--") == 0)
        {
            const std::size_t cend = s.find("-->", lt + 4);
            if (cend == std::string::npos || cend >= to)
                break;
            cur = cend + 3;
            continue;
        }
        if (s.compare(lt, 5, "<span") == 0 && lt + 5 < to && is_tag_boundary(s[lt + 5]))
        {
            const std::size_t te = find_tag_end(s, lt, to);
            if (te == std::string::npos)
                break;
            const std::string stag = s.substr(lt, te - lt + 1);
            if (!attr_value(stag, "begin").empty() || !attr_value(stag, "end").empty() ||
                !ttml_role(stag).empty())
                return true;
            cur = te + 1;
            continue;
        }
        const std::size_t te = find_tag_end(s, lt, to);
        if (te == std::string::npos)
            break;
        cur = te + 1;
    }
    return false;
}

bool starts_with_open_paren(const std::string &s, std::size_t &len)
{
    if (!s.empty() && s[0] == '(')
    {
        len = 1;
        return true;
    }
    if (s.size() >= 3 && s.compare(0, 3, "\xEF\xBC\x88") == 0)
    {
        len = 3;
        return true;
    }
    return false;
}

bool ends_with_close_paren(const std::string &s, std::size_t &len)
{
    if (!s.empty() && s.back() == ')')
    {
        len = 1;
        return true;
    }
    if (s.size() >= 3 && s.compare(s.size() - 3, 3, "\xEF\xBC\x89") == 0)
    {
        len = 3;
        return true;
    }
    return false;
}

void strip_outer_parens_segment(std::string &seg_text, std::vector<LyricWord> &words,
                                std::size_t start_idx)
{
    seg_text = trim(seg_text);
    std::size_t open_count = 0, close_count = 0;
    for (std::size_t i = 0; i < seg_text.size();)
    {
        if (seg_text[i] == '(')
        {
            ++open_count;
            ++i;
        }
        else if (seg_text[i] == ')')
        {
            ++close_count;
            ++i;
        }
        else if (seg_text.compare(i, 3, "\xEF\xBC\x88") == 0)
        {
            ++open_count;
            i += 3;
        }
        else if (seg_text.compare(i, 3, "\xEF\xBC\x89") == 0)
        {
            ++close_count;
            i += 3;
        }
        else
        {
            ++i;
        }
    }

    std::size_t plen = 0;
    bool stripped_open = false;
    if (starts_with_open_paren(seg_text, plen) && (open_count > close_count || ends_with_close_paren(seg_text, plen)))
    {
        starts_with_open_paren(seg_text, plen);
        seg_text = trim(seg_text.substr(plen));
        stripped_open = true;
        if (open_count > 0)
            --open_count;
        while (start_idx < words.size())
        {
            std::string w = words[start_idx].text;
            std::size_t wlen = 0;
            std::size_t lead = 0;
            while (lead < w.size() && std::isspace((unsigned char)w[lead]))
                ++lead;
            if (starts_with_open_paren(w.substr(lead), wlen))
            {
                const bool had_trail = !w.empty() && w.back() == ' ';
                w = trim(w.substr(lead + wlen));
                if (w.empty())
                {
                    words.erase(words.begin() + start_idx);
                    continue;
                }
                if (had_trail && w.back() != ' ')
                    w += ' ';
                words[start_idx].text = std::move(w);
            }
            break;
        }
    }

    if (ends_with_close_paren(seg_text, plen) && (stripped_open || close_count > open_count))
    {
        seg_text = trim(seg_text.substr(0, seg_text.size() - plen));
        while (words.size() > start_idx)
        {
            std::string w = words.back().text;
            const bool had_trail = !w.empty() && w.back() == ' ';
            std::string wt = trim(w);
            std::size_t wlen = 0;
            if (ends_with_close_paren(wt, wlen))
            {
                wt = trim(wt.substr(0, wt.size() - wlen));
                if (wt.empty())
                {
                    words.pop_back();
                    continue;
                }
                if (had_trail && wt.back() != ' ')
                    wt += ' ';
                words.back().text = std::move(wt);
            }
            break;
        }
    }
}

void append_pending_space(std::string &dst_text, std::vector<LyricWord> &dst_words,
                          bool &pending_space)
{
    if (!pending_space)
        return;
    pending_space = false;
    if (!dst_words.empty() && !dst_words.back().text.empty() &&
        dst_words.back().text.back() != ' ')
        dst_words.back().text += ' ';
    if (!dst_text.empty() && dst_text.back() != ' ')
        dst_text += ' ';
}

void parse_ttml_range(const std::string &body, std::size_t begin_pos, std::size_t end_pos,
                      bool in_bg, LyricLine &line,
                      std::string &main_text, std::vector<LyricWord> &main_words,
                      bool &pending_space_main,
                      std::string &bg_text, std::vector<LyricWord> &bg_words,
                      bool &pending_space_bg, int depth = 0)
{
    if (depth > 64)
        return;
    std::string &dst_text = in_bg ? bg_text : main_text;
    std::vector<LyricWord> &dst_words = in_bg ? bg_words : main_words;
    bool &pending_space = in_bg ? pending_space_bg : pending_space_main;

    std::size_t pos = begin_pos;
    while (pos < end_pos)
    {
        const std::size_t lt = body.find('<', pos);
        const std::size_t text_end = (lt == std::string::npos || lt > end_pos) ? end_pos : lt;
        if (text_end > pos)
        {
            const std::string raw = xml_unescape(body.substr(pos, text_end - pos));
            const std::string collapsed = collapse_ws(raw);
            if (!collapsed.empty())
            {
                const bool lead_ws = std::isspace((unsigned char)collapsed.front());
                const bool trail_ws = std::isspace((unsigned char)collapsed.back());
                const std::string core = trim(collapsed);
                if (core.empty())
                {
                    if (!dst_text.empty() || !dst_words.empty())
                        pending_space = true;
                }
                else
                {
                    if (lead_ws && (!dst_text.empty() || !dst_words.empty()))
                        pending_space = true;
                    append_pending_space(dst_text, dst_words, pending_space);
                    dst_text += core;
                    if (trail_ws)
                        pending_space = true;
                }
            }
        }
        if (lt == std::string::npos || lt >= end_pos)
            break;

        if (body.compare(lt, 4, "<!--") == 0)
        {
            const std::size_t cend = body.find("-->", lt + 4);
            if (cend == std::string::npos || cend >= end_pos)
                break;
            pos = cend + 3;
            continue;
        }

        if (body.compare(lt, 5, "<span") == 0 && lt + 5 < end_pos &&
            is_tag_boundary(body[lt + 5]))
        {
            const std::size_t se = find_tag_end(body, lt, end_pos);
            if (se == std::string::npos)
                break;
            const std::string stag = body.substr(lt, se - lt + 1);
            const bool self_closing = se > lt && body[se - 1] == '/';
            std::size_t close_open = se + 1;
            std::size_t after_close = se + 1;
            if (!self_closing &&
                !find_matching_span_close(body, se, end_pos, close_open, after_close))
            {
                pos = se + 1;
                continue;
            }
            pos = after_close;
            if (self_closing)
                continue;

            const std::string role = ttml_role(stag);
            if (role == "x-translation")
            {
                const std::string tr = trim(collapse_ws(strip_xml(body.substr(se + 1, close_open - se - 1))));
                if (!tr.empty())
                {
                    std::string &target = in_bg ? line.bg_translation : line.translation;
                    if (!target.empty())
                        target += ' ';
                    target += tr;
                }
                continue;
            }
            if (role == "x-roman")
            {
                const std::string rm = trim(collapse_ws(strip_xml(body.substr(se + 1, close_open - se - 1))));
                if (!rm.empty() && !in_bg && line.romanization.empty())
                    line.romanization = rm;
                continue;
            }
            if (role == "x-bg" && !in_bg)
            {
                // Strip literal parentheses wrapped right outside <span ttm:role="x-bg">...</span>.
                std::size_t open_plen = 0;
                const std::string trimmed_main = trim(main_text);
                bool has_outer_open = false;
                if (!trimmed_main.empty() && trimmed_main.back() == '(')
                {
                    has_outer_open = true;
                    open_plen = 1;
                }
                else if (trimmed_main.size() >= 3 &&
                         trimmed_main.compare(trimmed_main.size() - 3, 3, "\xEF\xBC\x88") == 0)
                {
                    has_outer_open = true;
                    open_plen = 3;
                }
                if (has_outer_open)
                {
                    std::size_t look = after_close;
                    while (look < end_pos && std::isspace((unsigned char)body[look]))
                        ++look;
                    std::size_t close_plen = 0;
                    if (look < end_pos && body[look] == ')')
                        close_plen = 1;
                    else if (look + 3 <= end_pos &&
                             body.compare(look, 3, "\xEF\xBC\x89") == 0)
                        close_plen = 3;
                    if (close_plen > 0)
                    {
                        main_text = trim(trimmed_main.substr(0, trimmed_main.size() - open_plen));
                        pos = look + close_plen;
                    }
                }

                std::string seg_text;
                bool seg_pending = false;
                const std::size_t bg_words_start = bg_words.size();
                if (has_child_timed_or_role_span(body, se + 1, close_open))
                {
                    parse_ttml_range(body, se + 1, close_open, true, line,
                                     main_text, main_words, pending_space_main,
                                     seg_text, bg_words, seg_pending, depth + 1);
                }
                else
                {
                    const std::string clean =
                        clean_word_text(strip_xml(body.substr(se + 1, close_open - se - 1)));
                    if (!clean.empty())
                    {
                        const std::string b_attr = attr_value(stag, "begin");
                        const std::string e_attr = attr_value(stag, "end");
                        if (!b_attr.empty() || !e_attr.empty())
                            bg_words.push_back({ttml_time_ms(b_attr), ttml_time_ms(e_attr), clean});
                        seg_text = clean;
                    }
                }
                strip_outer_parens_segment(seg_text, bg_words, bg_words_start);
                if (!seg_text.empty())
                {
                    if (!bg_text.empty() && bg_text.back() != ' ')
                        bg_text += ' ';
                    bg_text += seg_text;
                    if (bg_words_start > 0 && bg_words_start < bg_words.size() &&
                        !bg_words[bg_words_start - 1].text.empty() &&
                        bg_words[bg_words_start - 1].text.back() != ' ')
                        bg_words[bg_words_start - 1].text += ' ';
                }
                continue;
            }

            if (has_child_timed_or_role_span(body, se + 1, close_open))
            {
                parse_ttml_range(body, se + 1, close_open, in_bg, line,
                                 main_text, main_words, pending_space_main,
                                 bg_text, bg_words, pending_space_bg, depth + 1);
            }
            else
            {
                const std::string clean =
                    clean_word_text(strip_xml(body.substr(se + 1, close_open - se - 1)));
                if (clean.empty())
                {
                    if (!dst_text.empty() || !dst_words.empty())
                        pending_space = true;
                    continue;
                }
                const std::string b_attr = attr_value(stag, "begin");
                const std::string e_attr = attr_value(stag, "end");
                const bool has_timing = !b_attr.empty() || !e_attr.empty();
                append_pending_space(dst_text, dst_words, pending_space);
                if (has_timing)
                {
                    LyricWord w;
                    w.start_ms = ttml_time_ms(b_attr);
                    w.end_ms = ttml_time_ms(e_attr);
                    w.text = clean;
                    dst_words.push_back(std::move(w));
                }
                dst_text += clean;
            }
            continue;
        }

        const std::size_t te = find_tag_end(body, lt, end_pos);
        if (te == std::string::npos)
            break;
        if (body.compare(lt, 3, "<br") == 0 && lt + 3 <= te && is_tag_boundary(body[lt + 3]))
        {
            if (!dst_text.empty() || !dst_words.empty())
                pending_space = true;
        }
        pos = te + 1;
    }
}

void fill_word_end_times(std::vector<LyricWord> &words, int line_end_ms)
{
    if (words.empty())
        return;
    while (!words.back().text.empty() && words.back().text.back() == ' ')
        words.back().text.pop_back();
    for (std::size_t i = 0; i < words.size(); ++i)
    {
        if (words[i].end_ms <= words[i].start_ms)
        {
            if (i + 1 < words.size() && words[i + 1].start_ms > words[i].start_ms)
                words[i].end_ms = words[i + 1].start_ms;
            else if (line_end_ms > words[i].start_ms)
                words[i].end_ms = line_end_ms;
            else
                words[i].end_ms = words[i].start_ms + 400;
        }
    }
}

// `clean_song_title` and `clean_artist_name` are defined in `namespace native`.

// Decode one UTF-8 code point at `i`, advancing it. Invalid bytes are
// returned as their raw value and consumed one byte at a time.
std::uint32_t utf8_next(const std::string &text, std::size_t &i)
{
    const unsigned char lead = (unsigned char)text[i++];
    if (lead < 0x80)
        return lead;
    const int extra = lead >= 0xF0 ? 3 : lead >= 0xE0 ? 2 : lead >= 0xC0 ? 1 : 0;
    std::uint32_t cp = extra == 3   ? (lead & 0x07)
                       : extra == 2 ? (lead & 0x0F)
                       : extra == 1 ? (lead & 0x1F)
                                    : lead;
    for (int k = 0; k < extra && i < text.size(); ++k)
    {
        const unsigned char c = (unsigned char)text[i];
        if ((c & 0xC0) != 0x80)
            break;
        cp = (cp << 6) | (c & 0x3F);
        ++i;
    }
    return cp;
}

bool is_lyric_symbol(std::uint32_t cp)
{
    return (cp >= 0x00A0 && cp <= 0x00BF && cp != 0x00AA && cp != 0x00B5 &&
            cp != 0x00BA) ||
           cp == 0x00D7 || cp == 0x00F7 ||
           (cp >= 0x2000 && cp <= 0x2BFF) ||   // punctuation, symbols, arrows
           (cp >= 0x2E00 && cp <= 0x2E7F) ||   // supplemental punctuation
           (cp >= 0x3000 && cp <= 0x303F) ||   // CJK punctuation
           (cp >= 0xFE00 && cp <= 0xFE6F) ||   // selectors / compatibility
           (cp >= 0x1F000 && cp <= 0x1FAFF) || // emoji
           (cp >= 0xE0000 && cp <= 0xE007F);
}

// True when the line has something a translator can work with. Letters and
// digits count, including non-Latin scripts; punctuation, musical notes and
// emoji do not. A symbol-only line (typically "♪") makes Unison reject the
// entire request with HTTP 400, so a high byte alone cannot mean "letter".
bool lyric_text_meaningful(const std::string &text)
{
    for (std::size_t i = 0; i < text.size();)
    {
        const unsigned char c = (unsigned char)text[i];
        if (c < 0x80)
        {
            if (std::isalnum(c))
                return true;
            ++i;
            continue;
        }
        const std::uint32_t cp = utf8_next(text, i);
        if (!is_lyric_symbol(cp))
            return true;
    }
    return false;
}

// True when text contains non-Latin script characters (CJK, Hangul, Cyrillic,
// Arabic, Greek, etc.) so curly quotes / accented Latin don't trigger a
// translation round-trip when source language == target language.
bool has_non_latin_script(const std::string &text)
{
    for (std::size_t i = 0; i < text.size();)
    {
        const unsigned char c = (unsigned char)text[i];
        if (c < 0x80)
        {
            ++i;
            continue;
        }
        const std::uint32_t cp = utf8_next(text, i);
        if (cp >= 0x0370 && !is_lyric_symbol(cp))
            return true;
    }
    return false;
}

// Returns false only when the request/parse failed. `applied` reports whether
// the service returned any usable translation, which lets callers distinguish
// a failed pass from English lyrics that need no translation.
bool unison_translate(std::vector<LyricLine> &lines,
                      const std::string &language, const std::string &target,
                      bool &applied)
{
    applied = false;
    std::vector<std::string> unique;
    struct TargetRef
    {
        std::size_t line_idx;
        bool is_bg;
    };
    std::vector<std::vector<TargetRef>> indices;
    auto add_candidate = [&](std::size_t line_idx, bool is_bg, const std::string &raw_text) {
        const std::string text = trim(raw_text);
        if (!lyric_text_meaningful(text))
            return;
        std::size_t which = unique.size();
        for (std::size_t u = 0; u < unique.size(); ++u)
            if (unique[u] == text)
            {
                which = u;
                break;
            }
        if (which == unique.size())
        {
            unique.push_back(text);
            indices.push_back({});
        }
        indices[which].push_back({line_idx, is_bg});
    };
    for (std::size_t i = 0; i < lines.size(); ++i)
    {
        if (lines[i].translation.empty())
            add_candidate(i, false, lines[i].text);
        if (!lines[i].bg_text.empty() && lines[i].bg_translation.empty())
            add_candidate(i, true, lines[i].bg_text);
    }
    if (unique.empty())
        // Nothing translatable (blank/symbol-only lyrics): this is a success
        // with no translations, not a failed request.
        return true;

    std::vector<HttpHeader> headers = {
        {"User-Agent", web_user_agent()},
        {"Accept", "application/json"},
        {"Origin", "https://unison.betterlyrics.org"},
    };
    std::string jar;

    auto post = [&](const std::vector<std::string> &chunk, jsonv::Value &root,
                    int &status) -> bool {
        std::string body = "{\"lines\":[";
        for (std::size_t i = 0; i < chunk.size(); ++i)
        {
            if (i)
                body += ",";
            body += "\"" + escape(chunk[i]) + "\"";
        }
        body += "],\"to\":\"" + escape(target.empty() ? std::string("en") : target) + "\"";
        if (!language.empty())
            body += ",\"from\":\"" + escape(language) + "\"";
        body += "}";
        const HttpResult res =
            http_post_json("https://unison.betterlyrics.org/translate", body, headers, jar);
        status = res.status;
        if (!res.ok)
            return false;
        std::string parse_error;
        if (!jsonv::Value::parse(res.body, root, parse_error))
            return false;
        return root["lines"].is_array();
    };

    auto apply_rows = [&](std::size_t offset, const std::vector<std::string> &chunk,
                          const jsonv::Value &rows) {
        for (std::size_t u = 0; u < chunk.size() && u < rows.size(); ++u)
        {
            const jsonv::Value &row = rows.at(u);
            const std::string translation = trim(xml_unescape(row.str("translation")));
            const std::string roman = trim(xml_unescape(row.str("romanization")));
            for (const TargetRef &ref : indices[offset + u])
            {
                if (ref.is_bg)
                {
                    if (!translation.empty())
                    {
                        lines[ref.line_idx].bg_translation = translation;
                        applied = true;
                    }
                    continue;
                }
                if (!translation.empty())
                {
                    lines[ref.line_idx].translation = translation;
                    applied = true;
                }
                if (!roman.empty() && roman != chunk[u] &&
                    lines[ref.line_idx].romanization.empty())
                {
                    lines[ref.line_idx].romanization = roman;
                    applied = true;
                }
            }
        }
    };

    bool any_ok = false;
    int last_status = 0;
    jsonv::Value root;
    if (post(unique, root, last_status))
    {
        any_ok = true;
        apply_rows(0, unique, root["lines"]);
    }
    else if (last_status == 400)
    {
        // The service rejects some whole lists with "Could not detect source
        // language" (homoglyph-heavy lyrics, a handful of very short lines)
        // even though the lines translate fine in smaller groups. Chunk only
        // on a payload error: chunking a network outage would just multiply
        // timeouts.
        constexpr std::size_t kChunk = 8;
        for (std::size_t start = 0; start < unique.size(); start += kChunk)
        {
            const std::size_t end = std::min(unique.size(), start + kChunk);
            const std::vector<std::string> chunk(unique.begin() + start,
                                                 unique.begin() + end);
            jsonv::Value chunk_root;
            int chunk_status = 0;
            bool chunk_ok = false;
            for (int attempt = 0; attempt < 2 && !chunk_ok; ++attempt)
            {
                chunk_ok = post(chunk, chunk_root, chunk_status);
                if (!chunk_ok && chunk_status != 400)
                    break; // transport failure: stop hammering the endpoint
            }
            if (chunk_ok)
            {
                any_ok = true;
                apply_rows(start, chunk, chunk_root["lines"]);
            }
            else
            {
                last_status = chunk_status;
                if (chunk_status != 400)
                    break;
            }
        }
    }
    if (any_ok)
        return true;
    // A 400 means the service could not detect/translate this text; retrying
    // will not help, so treat it as "nothing to translate" instead of leaving
    // the track in a permanent failed/refetch loop.
    return last_status == 400;
}

std::string finalize_lyrics_lines(std::vector<LyricLine> &lines,
                                  const std::string &source,
                                  const std::string &language,
                                  const std::string &target_lang)
{
    if (lines.empty())
        return {};
    const bool synced = has_any_sync(lines);
    const bool non_latin = std::any_of(lines.begin(), lines.end(), [](const LyricLine &l) {
        return has_non_latin_script(l.text) || has_non_latin_script(l.bg_text);
    });
    std::string translation_state = "not_needed";
    const std::string target = target_lang.empty() ? "en" : target_lang;
    const bool skip_translate = (target == "off" || target == "none");
    if (synced && !skip_translate &&
        (language.empty() || language != target || non_latin))
    {
        bool applied = false;
        if (!unison_translate(lines, language, target, applied))
            translation_state = "failed";
        else
            translation_state = applied ? "done" : "not_needed";
    }
    return serialize_lyrics_json(lines, source, language, translation_state,
                                 skip_translate ? std::string() : target, 9);
}

bool parse_unison_reply(const std::string &body, LyricMatch &out)
{
    if (body.empty())
        return false;
    jsonv::Value root;
    std::string parse_error;
    if (!jsonv::Value::parse(body, root, parse_error))
        return false;
    const jsonv::Value &data = root["data"];
    if (!data.is_object())
        return false;
    const std::string format = data.str("format");
    const std::string raw = data.str("lyrics");
    if (raw.empty())
        return false;
    const std::string language = data.str("language");
    std::vector<LyricLine> lines;
    if (format == "ttml")
        lines = parse_ttml(raw);
    else if (format == "lrc")
        lines = parse_rich_lrc(raw);
    else
        lines = parse_plain_or_lrc_lines(raw);
    if (lines.empty())
        return false;
    out = LyricMatch{};
    out.lines = std::move(lines);
    out.source = "Unison";
    out.language = language;
    out.synced = has_any_sync(out.lines);
    out.has_words = has_any_words(out.lines);
    return true;
}

bool unison_match(const std::string &video_id, const std::string &title,
                  const std::string &artist, int duration, LyricMatch &out)
{
    out = LyricMatch{};
    const std::string ctitle = clean_song_title(title, artist);
    const std::string cartist = clean_artist_name(artist);
    const std::string partist = primary_artist(cartist);

    // 1. Query by videoId first (fast path when mapped in Unison).
    if (!video_id.empty())
    {
        std::string url = "https://unison.betterlyrics.org/lyrics?v=" + url_encode(video_id) +
                          "&song=" + url_encode(ctitle) +
                          "&artist=" + url_encode(cartist) +
                          "&duration=" + std::to_string(std::max(0, duration));
        if (parse_unison_reply(get_text(url), out))
            return true;
    }

    // 2. Metadata-only fallback without `v=`: Unison returns 404 when `v=` is
    // unmapped instead of falling back to song+artist.
    if (!ctitle.empty())
    {
        const std::string q_artist = partist.empty() ? cartist : partist;
        std::string url = "https://unison.betterlyrics.org/lyrics?song=" + url_encode(ctitle) +
                          "&artist=" + url_encode(q_artist);
        if (duration > 0)
            url += "&duration=" + std::to_string(duration);
        if (parse_unison_reply(get_text(url), out))
            return true;
    }
    return false;
}

std::string unison_lyrics(const std::string &video_id, const std::string &title,
                          const std::string &artist, int duration,
                          const std::string &target_lang)
{
    if (video_id.empty() && title.empty())
        return {};
    LyricMatch m;
    if (!unison_match(video_id, title, artist, duration, m))
        return {};
    return finalize_lyrics_lines(m.lines, m.source, m.language, target_lang);
}

} // namespace

std::vector<LyricLine> parse_ttml(const std::string &xml)
{
    std::vector<LyricLine> out;
    std::size_t pos = 0;
    std::size_t xml_end = xml.size();
    std::size_t head_end = xml.size();
    std::string body_tag;
    const std::size_t body_open = xml.find("<body");
    if (body_open != std::string::npos && body_open + 5 < xml.size() &&
        is_tag_boundary(xml[body_open + 5]))
    {
        head_end = body_open;
        const std::size_t bte = find_tag_end(xml, body_open, xml.size());
        if (bte != std::string::npos)
        {
            body_tag = xml.substr(body_open, bte - body_open + 1);
            pos = bte + 1;
            const std::size_t body_close = xml.find("</body>", pos);
            if (body_close != std::string::npos)
                xml_end = body_close;
        }
    }

    // Parse <ttm:agent xml:id="..." type="person|group|other"/> declarations.
    std::vector<std::pair<std::string, std::string>> agent_map;
    {
        int person_idx = 0;
        auto is_v_digits = [](const std::string &s) {
            return s.size() >= 2 && (s[0] == 'v' || s[0] == 'V') &&
                   std::all_of(s.begin() + 1, s.end(), [](unsigned char c) {
                       return std::isdigit(c);
                   });
        };
        std::size_t ap = 0;
        while (ap < head_end)
        {
            const std::size_t lt = xml.find('<', ap);
            if (lt == std::string::npos || lt >= head_end)
                break;
            if (xml.compare(lt, 4, "<!--") == 0)
            {
                const std::size_t cend = xml.find("-->", lt + 4);
                if (cend == std::string::npos || cend >= head_end)
                    break;
                ap = cend + 3;
                continue;
            }
            const bool is_ttm_agent =
                xml.compare(lt, 10, "<ttm:agent") == 0 && lt + 10 < head_end &&
                is_tag_boundary(xml[lt + 10]);
            const bool is_bare_agent =
                xml.compare(lt, 6, "<agent") == 0 && lt + 6 < head_end &&
                is_tag_boundary(xml[lt + 6]);
            const std::size_t te = find_tag_end(xml, lt, head_end);
            if (te == std::string::npos)
                break;
            if (is_ttm_agent || is_bare_agent)
            {
                const std::string atag = xml.substr(lt, te - lt + 1);
                std::string id = attr_value(atag, "xml:id");
                if (id.empty())
                    id = attr_value(atag, "id");
                const std::string type = ascii_lower(attr_value(atag, "type"));
                if (!id.empty())
                {
                    std::string mapped;
                    if (type == "group")
                        mapped = "v1000";
                    else if (type == "other")
                        mapped = "v2000";
                    else if (is_v_digits(id))
                    {
                        mapped = "v" + id.substr(1);
                        person_idx = std::max(person_idx, std::atoi(id.substr(1).c_str()));
                    }
                    else
                    {
                        mapped = "v" + std::to_string(++person_idx);
                    }
                    agent_map.emplace_back(id, mapped);
                }
            }
            ap = te + 1;
        }
    }

    auto resolve_agent = [&](const std::string &raw) -> std::string {
        const std::string trimmed = util::trim(raw);
        if (trimmed.empty())
            return {};
        for (const auto &kv : agent_map)
            if (kv.first == trimmed)
                return kv.second;
        return trimmed;
    };
    auto ttml_agent_attr = [](const std::string &tag) -> std::string {
        for (const char *attr : {"ttm:agent", "itunes:agent", "agent"})
        {
            const std::string val = attr_value(tag, attr);
            if (!val.empty())
                return val;
        }
        return {};
    };

    std::vector<std::string> div_agents;
    if (!body_tag.empty())
    {
        const std::string body_agent = resolve_agent(ttml_agent_attr(body_tag));
        if (!body_agent.empty())
            div_agents.push_back(body_agent);
    }
    while (pos < xml_end)
    {
        const std::size_t lt = xml.find('<', pos);
        if (lt == std::string::npos || lt >= xml_end)
            break;
        if (xml.compare(lt, 4, "<!--") == 0)
        {
            const std::size_t cend = xml.find("-->", lt + 4);
            if (cend == std::string::npos || cend >= xml_end)
                break;
            pos = cend + 3;
            continue;
        }
        if (xml.compare(lt, 4, "<div") == 0 && lt + 4 < xml_end &&
            is_tag_boundary(xml[lt + 4]))
        {
            const std::size_t te = find_tag_end(xml, lt, xml_end);
            if (te == std::string::npos)
                break;
            if (te > lt && xml[te - 1] != '/')
            {
                const std::string dtag = xml.substr(lt, te - lt + 1);
                std::string da = resolve_agent(ttml_agent_attr(dtag));
                if (da.empty() && !div_agents.empty())
                    da = div_agents.back();
                div_agents.push_back(std::move(da));
            }
            pos = te + 1;
            continue;
        }
        if (xml.compare(lt, 5, "</div") == 0 && lt + 5 < xml_end &&
            (std::isspace((unsigned char)xml[lt + 5]) || xml[lt + 5] == '>'))
        {
            const std::size_t te = find_tag_end(xml, lt, xml_end);
            if (te == std::string::npos)
                break;
            if (!div_agents.empty())
                div_agents.pop_back();
            pos = te + 1;
            continue;
        }
        if (xml.compare(lt, 2, "<p") != 0 || lt + 2 >= xml_end ||
            !is_tag_boundary(xml[lt + 2]))
        {
            const std::size_t te = find_tag_end(xml, lt, xml_end);
            if (te == std::string::npos)
                break;
            pos = te + 1;
            continue;
        }
        const std::size_t tag_end = find_tag_end(xml, lt, xml_end);
        if (tag_end == std::string::npos)
            break;
        if (xml[tag_end - 1] == '/')
        {
            pos = tag_end + 1;
            continue;
        }
        const std::string tag = xml.substr(lt, tag_end - lt + 1);
        const std::size_t close = xml.find("</p>", tag_end + 1);
        if (close == std::string::npos || close > xml_end)
            break;

        const std::string p_role = ttml_role(tag);
        if (p_role == "x-translation" || p_role == "x-roman")
        {
            pos = close + 4;
            continue;
        }

        LyricLine line;
        line.start_ms = ttml_time_ms(attr_value(tag, "begin"));
        line.end_ms = ttml_time_ms(attr_value(tag, "end"));
        line.agent = resolve_agent(ttml_agent_attr(tag));
        if (line.agent.empty() && !div_agents.empty())
            line.agent = div_agents.back();
        const bool p_is_bg = (p_role == "x-bg");

        std::string main_text;
        std::vector<LyricWord> main_words;
        bool pending_main = false;
        std::string bg_text;
        std::vector<LyricWord> bg_words;
        bool pending_bg = false;

        parse_ttml_range(xml, tag_end + 1, close, p_is_bg, line,
                         main_text, main_words, pending_main,
                         bg_text, bg_words, pending_bg);

        if (p_is_bg)
            strip_outer_parens_segment(bg_text, bg_words, 0);

        main_text = util::trim(main_text);
        bg_text = util::trim(bg_text);

        if (main_text.empty() && !main_words.empty())
        {
            for (const LyricWord &w : main_words)
                main_text += w.text;
            main_text = util::trim(main_text);
        }
        if (bg_text.empty() && !bg_words.empty())
        {
            for (const LyricWord &w : bg_words)
                bg_text += w.text;
            bg_text = util::trim(bg_text);
        }

        if (p_is_bg || (main_text.empty() && main_words.empty() &&
                        (!bg_text.empty() || !bg_words.empty())))
        {
            // Background-only paragraph (or <p> wrapping only <span ttm:role="x-bg">).
            if (!bg_text.empty() || !bg_words.empty())
            {
                if (line.start_ms == 0 && !bg_words.empty())
                    line.start_ms = bg_words.front().start_ms;
                if (line.end_ms == 0 && !bg_words.empty())
                    line.end_ms = bg_words.back().end_ms;
                fill_word_end_times(bg_words, line.end_ms);

                if (!out.empty() && !out.back().is_background && out.back().bg_text.empty() &&
                    (out.back().end_ms == 0 || line.start_ms < out.back().end_ms + 500))
                {
                    out.back().bg_text = std::move(bg_text);
                    out.back().bg_words = std::move(bg_words);
                    if (!line.bg_translation.empty() && out.back().bg_translation.empty())
                        out.back().bg_translation = std::move(line.bg_translation);
                    if (line.end_ms > out.back().end_ms)
                        out.back().end_ms = line.end_ms;
                }
                else
                {
                    line.is_background = true;
                    line.text = std::move(bg_text);
                    line.words = std::move(bg_words);
                    if (line.translation.empty() && !line.bg_translation.empty())
                        line.translation = std::move(line.bg_translation);
                    line.bg_translation.clear();
                    out.push_back(std::move(line));
                }
            }
            pos = close + 4;
            continue;
        }

        line.text = std::move(main_text);
        line.words = std::move(main_words);
        line.bg_text = std::move(bg_text);
        line.bg_words = std::move(bg_words);

        if (line.start_ms == 0 && !line.words.empty())
            line.start_ms = line.words.front().start_ms;
        if (line.end_ms == 0 && !line.words.empty())
            line.end_ms = line.words.back().end_ms;
        if (!line.bg_words.empty() && line.bg_words.back().end_ms > line.end_ms)
            line.end_ms = line.bg_words.back().end_ms;

        if (!line.text.empty() || !line.words.empty())
            out.push_back(std::move(line));
        pos = close + 4;
    }

    for (std::size_t i = 0; i < out.size(); ++i)
    {
        if (i + 1 < out.size() && out[i].end_ms <= out[i].start_ms)
            out[i].end_ms = out[i + 1].start_ms;
        fill_word_end_times(out[i].words, out[i].end_ms);
        fill_word_end_times(out[i].bg_words, out[i].end_ms);
    }
    split_parenthesized_bg(out);

    // Match Metrolist `isMultiAgent = agentMap.size > 1`: drop agent IDs when
    // <= 1 distinct agent is used (e.g. solo artist or single band `type="group"`).
    std::vector<std::string> distinct_agents;
    for (const LyricLine &l : out)
    {
        if (!l.agent.empty() &&
            std::find(distinct_agents.begin(), distinct_agents.end(), l.agent) ==
                distinct_agents.end())
            distinct_agents.push_back(l.agent);
    }
    if (distinct_agents.size() <= 1)
    {
        for (LyricLine &l : out)
            l.agent.clear();
    }
    return out;
}

std::vector<LyricLine> parse_rich_lrc(const std::string &lrc)
{
    std::vector<LyricLine> out;
    std::size_t pos = 0;
    while (pos < lrc.size())
    {
        std::size_t end = lrc.find('\n', pos);
        if (end == std::string::npos)
            end = lrc.size();
        std::string raw = lrc.substr(pos, end - pos);
        if (!raw.empty() && raw.back() == '\r')
            raw.pop_back();
        pos = end + 1;
        if (raw.size() < 4 || raw[0] != '[')
            continue;
        const std::size_t close = raw.find(']');
        if (close == std::string::npos)
            continue;
        const std::string tag = raw.substr(1, close - 1);
        const std::size_t colon = tag.find(':');
        if (colon == std::string::npos || colon == 0 ||
            !std::all_of(tag.begin(), tag.begin() + colon,
                        [](unsigned char c) { return std::isdigit(c); }))
            continue;
        const int minutes = std::atoi(tag.substr(0, colon).c_str());
        const std::string rest = tag.substr(colon + 1);
        const int start = minutes * 60000 + (int)(std::atof(rest.c_str()) * 1000.0 + 0.5);
        std::string text = raw.substr(close + 1);

        LyricLine line;
        line.start_ms = start;
        strip_agent_prefix(text, line.agent);

        const std::size_t first_lt = text.find('<');
        if (first_lt != std::string::npos && first_lt > 0)
        {
            const std::string prefix = xml_unescape(text.substr(0, first_lt));
            if (!util::trim(prefix).empty())
                line.words.push_back({start, 0, prefix});
        }

        std::size_t wp = 0;
        while ((wp = text.find('<', wp)) != std::string::npos)
        {
            const std::size_t wc = text.find('>', wp);
            if (wc == std::string::npos)
                break;
            const std::string stag = text.substr(wp + 1, wc - wp - 1);
            int w_ms = 0;
            bool valid_tag = false;
            const std::size_t colon2 = stag.find(':');
            if (colon2 != std::string::npos && colon2 > 0 &&
                std::all_of(stag.begin(), stag.begin() + colon2,
                            [](unsigned char c) { return std::isdigit(c); }))
            {
                const int wm = std::atoi(stag.substr(0, colon2).c_str());
                const double ws = std::atof(stag.substr(colon2 + 1).c_str());
                w_ms = wm * 60000 + (int)(ws * 1000.0 + 0.5);
                valid_tag = true;
            }
            const std::size_t next = text.find('<', wc + 1);
            const std::string word = xml_unescape(text.substr(
                wc + 1, next == std::string::npos ? std::string::npos : next - wc - 1));
            if (valid_tag)
            {
                if (!util::trim(word).empty())
                {
                    const bool had_lead_ws =
                        !word.empty() && std::isspace((unsigned char)word.front());
                    std::string cleaned_word = word;
                    while (!cleaned_word.empty() &&
                           std::isspace((unsigned char)cleaned_word.front()))
                        cleaned_word.erase(cleaned_word.begin());
                    if (had_lead_ws && !line.words.empty() &&
                        !line.words.back().text.empty() &&
                        line.words.back().text.back() != ' ')
                        line.words.back().text += ' ';
                    line.words.push_back({w_ms, 0, std::move(cleaned_word)});
                }
                else
                {
                    // Whitespace-only gap (e.g. <00:17.97>   <00:17.99>) or trailing end marker.
                    if (!word.empty() && !line.words.empty() &&
                        !line.words.back().text.empty() &&
                        line.words.back().text.back() != ' ')
                        line.words.back().text += ' ';
                    if (!line.words.empty() &&
                        line.words.back().end_ms <= line.words.back().start_ms &&
                        w_ms > line.words.back().start_ms)
                        line.words.back().end_ms = w_ms;
                    if (w_ms > line.end_ms)
                        line.end_ms = w_ms;
                }
            }
            wp = wc + 1;
            if (next == std::string::npos)
                break;
        }
        if (line.words.empty())
        {
            line.text = util::trim(xml_unescape(text));
            strip_agent_prefix(line.text, line.agent);
        }
        else
        {
            if (line.agent.empty() && !line.words.empty() &&
                strip_agent_prefix(line.words[0].text, line.agent))
            {
                if (util::trim(line.words[0].text).empty())
                    line.words.erase(line.words.begin());
            }
            for (const LyricWord &w : line.words)
                line.text += w.text;
            line.text = util::trim(line.text);
            if (line.start_ms == 0 || line.words.front().start_ms < line.start_ms)
                line.start_ms = line.words.front().start_ms;
            for (std::size_t i = 0; i < line.words.size(); ++i)
            {
                if (line.words[i].end_ms <= line.words[i].start_ms)
                {
                    if (i + 1 < line.words.size() && line.words[i + 1].start_ms > line.words[i].start_ms)
                        line.words[i].end_ms = line.words[i + 1].start_ms;
                    else if (line.end_ms > line.words[i].start_ms)
                        line.words[i].end_ms = line.end_ms;
                }
            }
            while (!line.words.back().text.empty() && line.words.back().text.back() == ' ')
                line.words.back().text.pop_back();
        }
        if (!line.text.empty())
            out.push_back(std::move(line));
    }
    for (std::size_t i = 0; i < out.size(); ++i)
    {
        if (i + 1 < out.size() && out[i].end_ms <= out[i].start_ms)
            out[i].end_ms = out[i + 1].start_ms;
        for (std::size_t w = 0; w < out[i].words.size(); ++w)
        {
            if (out[i].words[w].end_ms <= out[i].words[w].start_ms)
            {
                if (out[i].end_ms > out[i].words[w].start_ms)
                    out[i].words[w].end_ms = out[i].end_ms;
                else
                    out[i].words[w].end_ms = out[i].words[w].start_ms + 4000;
            }
        }
    }
    split_parenthesized_bg(out);

    // Match Metrolist `isMultiAgent = agentMap.size > 1`: drop agent IDs when
    // <= 1 distinct agent is used (e.g. solo artist or single band `type="group"`).
    std::vector<std::string> distinct_agents;
    for (const LyricLine &l : out)
    {
        if (!l.agent.empty() &&
            std::find(distinct_agents.begin(), distinct_agents.end(), l.agent) ==
                distinct_agents.end())
            distinct_agents.push_back(l.agent);
    }
    if (distinct_agents.size() <= 1)
    {
        for (LyricLine &l : out)
            l.agent.clear();
    }
    return out;
}

std::string serialize_lyrics_json(const std::vector<LyricLine> &lines,
                                  const std::string &source,
                                  const std::string &language,
                                  const std::string &translation_state,
                                  const std::string &translation_lang,
                                  int version)
{
    const bool synced = std::any_of(lines.begin(), lines.end(), [](const LyricLine &l) {
        return l.start_ms > 0 || l.end_ms > 0 || !l.words.empty() || !l.bg_words.empty();
    });
    auto append_words = [](std::string &out, const char *key,
                           const std::vector<LyricWord> &words) {
        if (words.empty())
            return;
        out += ",\"";
        out += key;
        out += "\":[";
        for (std::size_t w = 0; w < words.size(); ++w)
        {
            if (w)
                out += ",";
            out += "{\"s\":" + std::to_string(words[w].start_ms) + ",\"e\":" +
                   std::to_string(words[w].end_ms) + ",\"text\":\"" +
                   util::escape(words[w].text) + "\"}";
        }
        out += "]";
    };

    std::string out = "{\"version\":" + std::to_string(version) + ",\"synced\":";
    out += synced ? "true" : "false";
    out += ",\"source\":\"" + util::escape(source) + "\",\"language\":\"" +
           util::escape(language) + "\",\"translation_state\":\"" +
           util::escape(translation_state) + "\",\"translation_lang\":\"" +
           util::escape(translation_lang) + "\",\"lines\":[";
    for (std::size_t i = 0; i < lines.size(); ++i)
    {
        if (i)
            out += ",";
        const LyricLine &l = lines[i];
        out += "{\"t\":" + format_ms_as_sec(l.start_ms);
        if (l.end_ms > 0)
            out += ",\"end\":" + format_ms_as_sec(l.end_ms);
        out += ",\"text\":\"" + util::escape(l.text) + "\"";
        if (l.is_background)
            out += ",\"is_background\":true";
        if (!l.agent.empty())
            out += ",\"agent\":\"" + util::escape(l.agent) + "\"";
        if (!l.bg_text.empty())
            out += ",\"bg_text\":\"" + util::escape(l.bg_text) + "\"";
        if (!l.translation.empty())
            out += ",\"translation\":\"" + util::escape(l.translation) + "\"";
        if (!l.bg_translation.empty())
            out += ",\"bg_translation\":\"" + util::escape(l.bg_translation) + "\"";
        if (!l.romanization.empty())
            out += ",\"roman\":\"" + util::escape(l.romanization) + "\"";
        append_words(out, "words", l.words);
        append_words(out, "bg_words", l.bg_words);
        out += "}";
    }
    out += "]}";
    return out;
}

std::string clean_artist_name(const std::string &artist)
{
    std::string out = util::trim(artist);
    if (out.empty())
        return {};
    const std::string lower = ascii_lower(out);
    static const char *kTopic = " - topic";
    if (lower.size() > 8 && lower.compare(lower.size() - 8, 8, kTopic) == 0)
        out = util::trim(out.substr(0, out.size() - 8));
    if (out.size() > 4 &&
        (out.compare(out.size() - 4, 4, "VEVO") == 0 ||
         out.compare(out.size() - 4, 4, "Vevo") == 0))
        out = util::trim(out.substr(0, out.size() - 4));
    return out;
}

std::string clean_song_title(const std::string &title, const std::string &artist)
{
    std::string out = util::trim(title);
    if (out.empty())
        return {};

    // Strip leading "<artist> - " when title embeds the artist name.
    if (!artist.empty())
    {
        const std::string clean_art = clean_artist_name(artist);
        const std::string prim_art = primary_artist(artist);
        const std::string candidates[] = {artist, clean_art, prim_art};
        for (const std::string &name : candidates)
        {
            if (name.empty())
                continue;
            const std::string low_name = ascii_lower(name);
            const std::string low_out = ascii_lower(out);
            for (const char *dash : {" - ", " \xE2\x80\x93 ", " \xE2\x80\x94 "})
            {
                const std::string prefix = low_name + dash;
                if (low_out.size() > prefix.size() &&
                    low_out.compare(0, prefix.size(), prefix) == 0)
                {
                    out = util::trim(out.substr(prefix.size()));
                    break;
                }
            }
        }
    }

    auto is_noise_tag = [](const std::string &inner_raw) {
        const std::string inner = ascii_lower(util::trim(inner_raw));
        if (inner.empty())
            return true;
        static const char *kSubs[] = {
            "official", "audio", "video", "lyric", "visualiz", "feat.", "feat ",
            "ft.", "ft ", "featuring", "with ", "remaster", "radio edit",
            "single version", "album version", "video version", "clean version",
            "explicit version", "videoclip", "clip oficial", "prod.", "prod "};
        for (const char *sub : kSubs)
            if (inner.find(sub) != std::string::npos)
                return true;
        static const char *kWords[] = {
            "hd", "4k", "hq", "mv", "m/v", "explicit", "clean", "feat", "ft"};
        for (const char *w : kWords)
            if (contains_word_ci(inner, w))
                return true;
        return false;
    };

    for (int pass = 0; pass < 6; ++pass)
    {
        bool changed = false;

        // Remove (...) or [...] noise annotations anywhere in title.
        for (std::size_t i = 0; i < out.size(); ++i)
        {
            const char open = out[i];
            if (open != '(' && open != '[')
                continue;
            const char close = (open == '(') ? ')' : ']';
            const std::size_t end = out.find(close, i + 1);
            if (end == std::string::npos)
                continue;
            if (is_noise_tag(out.substr(i + 1, end - i - 1)))
            {
                out.erase(i, end - i + 1);
                out = collapse_ws(util::trim(out));
                changed = true;
                break;
            }
        }
        if (changed)
            continue;

        // Strip trailing unparenthesized "feat. ..." / "ft. ..." / "featuring ...".
        const std::string low = ascii_lower(out);
        for (const char *marker : {" feat. ", " ft. ", " feat ", " ft ", " featuring "})
        {
            const std::size_t p = low.find(marker);
            if (p != std::string::npos && p > 0)
            {
                out = util::trim(out.substr(0, p));
                changed = true;
                break;
            }
        }
        if (changed)
            continue;

        // Strip trailing " - Official ..." / " - Remastered ..." / " - Radio Edit" etc.
        const std::size_t dash = low.rfind(" - ");
        if (dash != std::string::npos && dash > 0 &&
            is_noise_tag(out.substr(dash + 3)))
        {
            out = util::trim(out.substr(0, dash));
            changed = true;
        }
        if (!changed)
            break;
    }
    return util::trim(out);
}

std::vector<LyricLine> parse_lrclib_yaml(const std::string &yaml,
                                         std::string &out_language,
                                         bool &out_instrumental)
{
    out_language.clear();
    out_instrumental = false;
    std::vector<LyricLine> out;
    if (yaml.empty())
        return out;

    auto unquote_yaml = [](const std::string &raw_val) -> std::string {
        std::string v = util::trim(raw_val);
        if (v.size() >= 2 && v.front() == '\'' && v.back() == '\'')
        {
            std::string inner = v.substr(1, v.size() - 2);
            std::string res;
            res.reserve(inner.size());
            for (std::size_t i = 0; i < inner.size(); ++i)
            {
                if (inner[i] == '\'' && i + 1 < inner.size() && inner[i + 1] == '\'')
                {
                    res += '\'';
                    ++i;
                }
                else
                {
                    res += inner[i];
                }
            }
            return res;
        }
        if (v.size() >= 2 && v.front() == '"' && v.back() == '"')
        {
            std::string inner = v.substr(1, v.size() - 2);
            std::string res;
            res.reserve(inner.size());
            for (std::size_t i = 0; i < inner.size(); ++i)
            {
                if (inner[i] == '\\' && i + 1 < inner.size())
                {
                    const char n = inner[++i];
                    if (n == 'n')
                        res += '\n';
                    else if (n == 't')
                        res += '\t';
                    else
                        res += n;
                }
                else
                {
                    res += inner[i];
                }
            }
            return res;
        }
        return v;
    };

    auto split_kv = [](const std::string &s, std::string &key, std::string &val) -> bool {
        const std::size_t colon = s.find(':');
        if (colon == std::string::npos || colon == 0)
            return false;
        key = util::trim(s.substr(0, colon));
        val = util::trim(s.substr(colon + 1));
        return !key.empty();
    };

    enum class Section
    {
        Root,
        Metadata,
        Lines
    };
    Section section = Section::Root;
    std::size_t line_indent = 0;
    std::size_t words_key_indent = 0;
    bool in_words = false;

    std::size_t pos = 0;
    while (pos < yaml.size())
    {
        std::size_t end = yaml.find('\n', pos);
        if (end == std::string::npos)
            end = yaml.size();
        std::string row = yaml.substr(pos, end - pos);
        if (!row.empty() && row.back() == '\r')
            row.pop_back();
        pos = end + 1;

        std::size_t indent = 0;
        while (indent < row.size() && row[indent] == ' ')
            ++indent;
        if (indent == row.size() || row[indent] == '#')
            continue;
        std::string content = row.substr(indent);

        if (indent == 0 && content.compare(0, 2, "- ") != 0)
        {
            std::string k, v;
            if (split_kv(content, k, v))
            {
                if (k == "metadata")
                    section = Section::Metadata;
                else if (k == "lines")
                    section = Section::Lines;
                else
                    section = Section::Root;
                in_words = false;
                continue;
            }
        }

        if (section == Section::Metadata)
        {
            std::string k, v;
            if (split_kv(content, k, v))
            {
                if (k == "instrumental")
                    out_instrumental = (ascii_lower(unquote_yaml(v)) == "true");
                else if (k == "language")
                    out_language = unquote_yaml(v);
            }
            continue;
        }

        if (section != Section::Lines)
            continue;

        const bool is_dash = (content.compare(0, 2, "- ") == 0 || content == "-");
        if (is_dash)
        {
            const std::string after = content.size() > 2 ? content.substr(2) : std::string();
            if (out.empty() || !in_words || indent <= line_indent)
            {
                out.emplace_back();
                line_indent = indent;
                in_words = false;
                std::string k, v;
                if (split_kv(after, k, v))
                {
                    if (k == "text")
                        out.back().text = util::trim(xml_unescape(unquote_yaml(v)));
                    else if (k == "start_ms")
                        out.back().start_ms = std::atoi(unquote_yaml(v).c_str());
                    else if (k == "end_ms")
                        out.back().end_ms = std::atoi(unquote_yaml(v).c_str());
                }
            }
            else
            {
                out.back().words.emplace_back();
                std::string k, v;
                if (split_kv(after, k, v))
                {
                    if (k == "text")
                        out.back().words.back().text = xml_unescape(unquote_yaml(v));
                    else if (k == "start_ms")
                        out.back().words.back().start_ms = std::atoi(unquote_yaml(v).c_str());
                    else if (k == "end_ms")
                        out.back().words.back().end_ms = std::atoi(unquote_yaml(v).c_str());
                }
            }
            continue;
        }

        if (out.empty())
            continue;
        std::string k, v;
        if (!split_kv(content, k, v))
            continue;
        if (k == "words")
        {
            in_words = true;
            words_key_indent = indent;
        }
        else if (in_words && !out.back().words.empty() && indent > words_key_indent)
        {
            if (k == "text")
                out.back().words.back().text = xml_unescape(unquote_yaml(v));
            else if (k == "start_ms")
                out.back().words.back().start_ms = std::atoi(unquote_yaml(v).c_str());
            else if (k == "end_ms")
                out.back().words.back().end_ms = std::atoi(unquote_yaml(v).c_str());
        }
        else
        {
            in_words = false;
            if (k == "text")
                out.back().text = util::trim(xml_unescape(unquote_yaml(v)));
            else if (k == "start_ms")
                out.back().start_ms = std::atoi(unquote_yaml(v).c_str());
            else if (k == "end_ms")
                out.back().end_ms = std::atoi(unquote_yaml(v).c_str());
        }
    }

    if (out_instrumental)
        return {};

    std::vector<LyricLine> cleaned;
    cleaned.reserve(out.size());
    for (LyricLine &l : out)
    {
        strip_agent_prefix(l.text, l.agent);
        if (!l.words.empty() && strip_agent_prefix(l.words[0].text, l.agent))
        {
            if (util::trim(l.words[0].text).empty())
                l.words.erase(l.words.begin());
        }
        if (l.text.empty() && !l.words.empty())
        {
            for (const LyricWord &w : l.words)
                l.text += w.text;
            l.text = util::trim(l.text);
        }
        if (!l.text.empty() || !l.words.empty())
            cleaned.push_back(std::move(l));
    }
    for (std::size_t i = 0; i < cleaned.size(); ++i)
    {
        if (i + 1 < cleaned.size() && cleaned[i].end_ms <= cleaned[i].start_ms)
            cleaned[i].end_ms = cleaned[i + 1].start_ms;
        if (!cleaned[i].words.empty())
        {
            while (!cleaned[i].words.back().text.empty() &&
                   cleaned[i].words.back().text.back() == ' ')
                cleaned[i].words.back().text.pop_back();
            for (std::size_t w = 0; w < cleaned[i].words.size(); ++w)
            {
                if (cleaned[i].words[w].end_ms <= cleaned[i].words[w].start_ms)
                {
                    if (w + 1 < cleaned[i].words.size() &&
                        cleaned[i].words[w + 1].start_ms > cleaned[i].words[w].start_ms)
                        cleaned[i].words[w].end_ms = cleaned[i].words[w + 1].start_ms;
                    else if (cleaned[i].end_ms > cleaned[i].words[w].start_ms)
                        cleaned[i].words[w].end_ms = cleaned[i].end_ms;
                    else
                        cleaned[i].words[w].end_ms = cleaned[i].words[w].start_ms + 500;
                }
            }
        }
    }
    split_parenthesized_bg(cleaned);
    return cleaned;
}

double title_artist_score(const std::string &cand_title,
                          const std::string &cand_artist,
                          const std::string &want_title,
                          const std::string &want_artist)
{
    const std::string ct = ascii_lower(clean_song_title(cand_title, cand_artist));
    const std::string wt = ascii_lower(clean_song_title(want_title, want_artist));
    if (wt.empty())
        return 0.0;
    if (ct.empty())
        return -100.0;

    double score = 0.0;
    if (ct == wt)
        score += 60.0;
    else if (ct.find(wt) != std::string::npos || wt.find(ct) != std::string::npos)
        score += 35.0;
    else
    {
        // Word overlap ratio.
        std::vector<std::string> wwords;
        for (std::size_t i = 0; i < wt.size();)
        {
            while (i < wt.size() && !std::isalnum((unsigned char)wt[i]))
                ++i;
            std::size_t j = i;
            while (j < wt.size() && std::isalnum((unsigned char)wt[j]))
                ++j;
            if (j > i)
                wwords.push_back(wt.substr(i, j - i));
            i = j;
        }
        int matched = 0;
        for (const std::string &w : wwords)
            if (contains_word_ci(ct, w))
                ++matched;
        if (wwords.empty() || matched == 0)
            return -100.0;
        score += 30.0 * ((double)matched / (double)wwords.size());
    }

    // Disqualify mismatched live / remix / acoustic / karaoke edits unless wanted.
    const std::string raw_ct = ascii_lower(cand_title);
    const std::string raw_wt = ascii_lower(want_title);
    static const char *kQualifiers[] = {"live", "remix", "acoustic", "karaoke", "instrumental", "sped up", "slowed"};
    for (const char *q : kQualifiers)
    {
        const bool cand_has = contains_word_ci(raw_ct, q);
        const bool want_has = contains_word_ci(raw_wt, q);
        if (cand_has && !want_has)
            score -= 50.0;
    }

    const std::string ca = ascii_lower(clean_artist_name(cand_artist));
    const std::string wa = ascii_lower(clean_artist_name(want_artist));
    const std::string pa = ascii_lower(primary_artist(want_artist));
    if (!wa.empty() && !ca.empty())
    {
        if (ca == wa || (!pa.empty() && ca == pa))
            score += 40.0;
        else if (ca.find(wa) != std::string::npos || wa.find(ca) != std::string::npos ||
                 (!pa.empty() && ca.find(pa) != std::string::npos))
            score += 25.0;
        else
            score -= 70.0;
    }
    return score;
}

bool is_valid_lrc_red_url(const std::string &url, std::string &normalized_url)
{
    normalized_url.clear();
    if (url.empty())
        return false;
    for (unsigned char c : url)
    {
        if (c <= 0x20 || c == 0x7F)
            return false;
    }
    if (url.front() == '/')
    {
        if (url.size() >= 2 && url[1] == '/')
            return false;
        normalized_url = "https://lrc.red" + url;
        return true;
    }
    if (!is_https_url(url))
        return false;
    const std::size_t host_begin = 8;
    const std::size_t host_end = url.find_first_of("/?#", host_begin);
    std::string host = ascii_lower(
        url.substr(host_begin, host_end == std::string::npos ? std::string::npos
                                                             : host_end - host_begin));
    if (host.find('@') != std::string::npos)
        return false;
    if (host.size() > 4 && host.compare(host.size() - 4, 4, ":443") == 0)
        host.resize(host.size() - 4);
    if (host != "lrc.red" &&
        !(host.size() > 8 && host.compare(host.size() - 8, 8, ".lrc.red") == 0))
        return false;
    normalized_url = url;
    return true;
}

std::string parse_ytm_lyrics_json(const std::string &ytm_response_json)
{
    std::vector<LyricLine> lines;
    std::string source;
    bool synced = false;
    if (!parse_ytm_lyrics_lines(ytm_response_json, lines, source, synced))
        return {};
    return serialize_lyrics_json(lines, source, "", "not_needed", "", 9);
}

std::string parse_simpmusic_lyrics_json(const std::string &simpmusic_response_json,
                                        const std::string &title,
                                        const std::string &artist,
                                        int duration)
{
    LyricMatch m;
    if (!parse_simpmusic_payload(simpmusic_response_json, title, artist, duration, m))
        return {};
    return serialize_lyrics_json(m.lines, m.source, m.language, "not_needed", "", 9);
}

std::string parse_lrclib_search_json(const std::string &lrclib_array_json,
                                     const std::string &title,
                                     const std::string &artist,
                                     int duration)
{
    LyricMatch m;
    if (!select_lrclib_search_payload(lrclib_array_json, title, artist, duration, m))
        return {};
    return serialize_lyrics_json(m.lines, m.source, m.language, "not_needed", "", 9);
}

bool lyrics(const std::string &video_id, const std::string &target_lang,
            std::string &json, std::string &error)
{
    if (!is_valid_video_id(video_id))
    {
        error = "Missing video_id";
        return false;
    }
    // One next call gives the seed metadata and the lyrics browse id.
    // If next has no watch playlist (e.g. non-music or MV upload), fall back
    // to fetch_meta and still run videoId/metadata lyrics providers.
    Row seed;
    WebReply reply;
    std::string next_error;
    std::string lyrics_browse_id;
    if (next_seed(video_id, seed, reply, next_error))
    {
        std::function<void(const jsonv::Value &)> walk = [&](const jsonv::Value &v) {
            if (!lyrics_browse_id.empty())
                return;
            if (v.is_object())
            {
                const jsonv::Value &ep = v["browseEndpoint"];
                if (ep.is_object() &&
                    ep["browseEndpointContextSupportedConfigs"]
                      ["browseEndpointContextMusicConfig"]
                          .str("pageType") == "MUSIC_PAGE_TYPE_TRACK_LYRICS")
                    lyrics_browse_id = ep.str("browseId");
                for (const auto &kv : v.members())
                    walk(kv.second);
            }
            else if (v.is_array())
                for (std::size_t i = 0; i < v.size(); ++i)
                    walk(v.at(i));
        };
        walk(reply.root);
        finish_trace(reply, "NEXT", 1);
    }
    else
    {
        std::string meta_json, meta_error;
        if (fetch_meta(video_id, meta_json, meta_error))
        {
            jsonv::Value meta;
            std::string parse_err;
            if (jsonv::Value::parse(meta_json, meta, parse_err) && meta.is_object())
            {
                seed.id = video_id;
                seed.title = meta.str("title");
                seed.artist = meta.str("artist");
                seed.duration = (int)meta["durationSec"].as_int();
            }
        }
    }

    std::string query_artist = clean_artist_name(seed.artist);
    std::string query_title = clean_song_title(seed.title, query_artist);
    std::string dash_artist, dash_title;
    if (extract_dash_artist_title(seed.title, dash_artist, dash_title) &&
        !contains_ci(dash_artist, query_artist))
    {
        // Channel uploader differed from the "Artist - Title" video title;
        // prefer the extracted artist/title when querying external DBs.
        query_artist = dash_artist;
        query_title = dash_title;
    }

    LyricMatch best_synced;
    LyricMatch best_plain;
    auto consider = [&](LyricMatch &cand) -> bool {
        if (cand.lines.empty())
        {
            cand = LyricMatch{};
            return false;
        }
        bool done = false;
        if (cand.has_words)
        {
            best_synced = std::move(cand);
            done = true;
        }
        else if (cand.synced)
        {
            if (!best_synced.synced)
                best_synced = std::move(cand);
        }
        else if (best_plain.lines.empty())
        {
            best_plain = std::move(cand);
        }
        cand = LyricMatch{};
        return done;
    };

    LyricMatch cand;
    LyricMatch simpmusic_fallback;
    // 1. Unison (?v= then metadata-only fallback without v=)
    if (unison_match(video_id, query_title, query_artist, seed.duration, cand) &&
        consider(cand))
    {
        json = finalize_lyrics_lines(best_synced.lines, best_synced.source,
                                     best_synced.language, target_lang);
        return true;
    }
    // 2. lrc.red (TTML word & line lyrics)
    if (lrc_red_match(query_title, query_artist, seed.duration, cand) &&
        consider(cand))
    {
        json = finalize_lyrics_lines(best_synced.lines, best_synced.source,
                                     best_synced.language, target_lang);
        return true;
    }
    // 3. LRCLIB (duration-matched + lyricsfile word-sync + q= search)
    if (lrclib_match(query_title, query_artist, seed.duration, cand) &&
        consider(cand))
    {
        json = finalize_lyrics_lines(best_synced.lines, best_synced.source,
                                     best_synced.language, target_lang);
        return true;
    }
    // 4. SimpMusic (validated by title/artist/duration; vote <= 0 only used if
    //    neither LRCLIB nor YouTube Music already has synced lyrics)
    if (simpmusic_match(video_id, query_title, query_artist, seed.duration, cand))
    {
        if (!cand.low_confidence)
        {
            if (consider(cand))
            {
                json = finalize_lyrics_lines(best_synced.lines, best_synced.source,
                                             best_synced.language, target_lang);
                return true;
            }
        }
        else if (!best_synced.synced)
        {
            simpmusic_fallback = std::move(cand);
        }
        cand = LyricMatch{};
    }
    // 5. YouTube Music timed / plain lyrics (only if no synced result yet, or no plain yet)
    if (!best_synced.synced && ytm_timed_match(lyrics_browse_id, cand))
    {
        consider(cand);
    }
    // Promote unvoted SimpMusic (vote <= 0) only if neither LRCLIB nor YTM yielded any lyrics.
    if (!best_synced.synced && best_plain.lines.empty() && simpmusic_fallback.synced)
    {
        best_synced = std::move(simpmusic_fallback);
    }
    else if (!best_synced.synced && best_plain.lines.empty() && !simpmusic_fallback.lines.empty())
    {
        best_plain = std::move(simpmusic_fallback);
    }
    // 6. lyrics.ovh plain fallback
    if (!best_synced.synced && best_plain.lines.empty() &&
        lyrics_ovh_match(query_title, query_artist, cand))
    {
        consider(cand);
    }

    if (best_synced.synced)
    {
        json = finalize_lyrics_lines(best_synced.lines, best_synced.source,
                                     best_synced.language, target_lang);
        return true;
    }
    if (!best_plain.lines.empty())
    {
        json = finalize_lyrics_lines(best_plain.lines, best_plain.source,
                                     best_plain.language, target_lang);
        return true;
    }
    json = "{\"none\":true}";
    return true;
}

// Word/syllable-timed lyrics only (Unison TTML). Used to upgrade caches that
// were filled by the line-level providers; returns false when Unison has no
// per-word timing so the caller keeps what it already has.
bool word_lyrics(const std::string &video_id, std::string &json, std::string &error)
{
    if (!is_valid_video_id(video_id))
    {
        error = "Missing video_id";
        return false;
    }
    std::string payload = unison_lyrics(video_id, "", "", 0, "en");
    if (payload.empty() || payload.find("\"words\":") == std::string::npos)
    {
        error = "No word-timed lyrics";
        return false;
    }
    json = std::move(payload);
    return true;
}


// -------------------------------------------------------------------- prefetch

// Song "About" panel data: the player response already carries the video
// details plus the watch microformat (views, publish date, category), so this
// is the existing meta lookup with the extra fields kept.
bool song_about(const std::string &video_id, std::string &json, std::string &error)
{
    if (!is_valid_video_id(video_id))
    {
        error = "Missing video_id";
        return false;
    }
    // Fast path only: title/description/views from the player response. Likes
    // and comments come from the separate yt-dlp extras pass so the card can
    // open immediately.
    return fetch_meta(video_id, json, error);
}

bool prefetch_urls(const std::vector<std::string> &video_ids, std::string &json,
                   std::string &error)
{
    std::vector<std::string> ids;
    for (const std::string &id : video_ids)
        if (is_valid_video_id(id))
            ids.push_back(id);
    if (ids.empty())
    {
        error = "No video ids";
        return false;
    }
    std::mutex mutex;
    std::vector<std::pair<std::string, std::string>> urls;
    std::atomic<std::size_t> next{0};
    const std::size_t workers = std::min<std::size_t>(4, ids.size());
    std::vector<std::thread> threads;
    threads.reserve(workers);
    for (std::size_t w = 0; w < workers; ++w)
        threads.emplace_back([&]() {
            for (;;)
            {
                const std::size_t i = next.fetch_add(1);
                if (i >= ids.size())
                    break;
                const StreamResult result = resolve_audio(ids[i]);
                if (!result.ok || result.url.empty())
                    continue;
                std::lock_guard<std::mutex> lock(mutex);
                urls.emplace_back(ids[i], result.url);
            }
        });
    for (std::thread &t : threads)
        t.join();
    if (urls.empty())
    {
        error = "No streams resolved";
        return false;
    }
    std::string out = "[";
    for (std::size_t i = 0; i < urls.size(); ++i)
    {
        if (i)
            out += ",";
        out += "{\"id\":\"" + escape(urls[i].first) + "\",\"url\":\"" +
               escape(urls[i].second) + "\"}";
    }
    out += "]";
    json = out;
    return true;
}

// ------------------------------------------------------------------ musicvideo

struct VideoMapEntry
{
    long long ts = 0;
    std::string json;
};
std::mutex g_video_map_mutex;
std::vector<std::pair<std::string, VideoMapEntry>> g_video_map;

bool musicvideo(const std::string &video_id, std::string &json, std::string &error)
{
    if (!is_valid_video_id(video_id))
    {
        error = "Invalid video id";
        return false;
    }
    const long long now = (long long)std::time(nullptr);
    {
        std::lock_guard<std::mutex> lock(g_video_map_mutex);
        for (const auto &entry : g_video_map)
            if (entry.first == video_id && now - entry.second.ts < 3600)
            {
                json = entry.second.json;
                return true;
            }
    }

    std::string meta_json, meta_error;
    if (!fetch_meta(video_id, meta_json, meta_error))
    {
        error = meta_error;
        return false;
    }
    jsonv::Value meta;
    std::string parse_error;
    if (!jsonv::Value::parse(meta_json, meta, parse_error))
    {
        error = "meta parse";
        return false;
    }
    std::string title = meta.str("title");
    const std::string artist = meta.str("artist");
    // videoDetails titles are often "Artist - Track (Official Audio)".
    if (!artist.empty() && title.rfind(artist + " - ", 0) == 0)
        title = title.substr(artist.size() + 3);
    const long long duration = meta["durationSec"].as_int();
    const std::string video_type = meta.str("videoType");

    std::string result_id = video_id;
    std::string result_title = title;
    std::string result_artist = artist;
    long long result_duration = duration;
    bool matched = true;
    bool self = true;

    if (!video_type.empty() && video_type != "MUSIC_VIDEO_TYPE_ATV")
    {
        // Already a video (official video, upload, podcast episode).
    }
    else
    {
        // Search the video shelf and score the hits, like the Python matcher.
        WebReply reply;
        std::string search_error;
        std::string query = title;
        if (!artist.empty())
            query = artist + " " + title;
        if (!query.empty() &&
            web_call("search",
                     "\"query\":\"" + escape(query) +
                         "\",\"params\":\"EgWKAQIQAWoMEA4QChADEAQQCRAF\"",
                     reply, search_error))
        {
            std::vector<const jsonv::Value *> renderers;
            collect_all(reply.root, "musicResponsiveListItemRenderer", renderers);
            std::vector<Row> rows;
            util::append_tracks(renderers, rows, 20);
            double best_score = 0.0;
            Row best;
            for (const Row &row : rows)
            {
                if (row.id == video_id || row.title.empty())
                    continue;
                const bool title_exact = row.title == title;
                const bool title_hit = title_exact ||
                                       row.title.find(title) != std::string::npos ||
                                       title.find(row.title) != std::string::npos;
                if (!title_hit)
                    continue;
                const bool artist_hit =
                    artist.empty() || row.artist.empty() ||
                    row.artist.find(artist) != std::string::npos ||
                    artist.find(row.artist) != std::string::npos ||
                    row.title.find(artist) != std::string::npos;
                const bool official =
                    row.title.find("Official") != std::string::npos ||
                    row.title.find("official") != std::string::npos;
                double score = title_exact ? 4.0 : 2.0;
                if (artist_hit)
                    score += 3.0;
                if (official)
                    score += 2.0;
                if (duration > 0 && row.duration > 0)
                {
                    double diff = (double)(row.duration - duration);
                    if (diff < 0)
                        diff = -diff;
                    score += std::max(0.0, 3.0 - diff / 15.0);
                }
                if (score > best_score && (artist_hit || official))
                {
                    best_score = score;
                    best = row;
                }
            }
            if (best_score >= 4.0 && !best.id.empty())
            {
                result_id = best.id;
                result_title = best.title.empty() ? title : best.title;
                result_artist = best.artist.empty() ? artist : best.artist;
                result_duration = best.duration > 0 ? best.duration : duration;
                matched = true;
                self = false;
            }
            else
                matched = false;
            finish_trace(reply, "SEARCH", (int)rows.size());
        }
    }

    json = "{\"ok\":true,\"videoId\":\"" + escape(result_id) + "\",\"title\":\"" +
           escape(result_title) + "\",\"artist\":\"" + escape(result_artist) +
           "\",\"durationSec\":" + std::to_string(result_duration) + ",\"matched\":" +
           (matched ? "true" : "false") + ",\"self\":" + (self ? "true" : "false") + "}";
    {
        std::lock_guard<std::mutex> lock(g_video_map_mutex);
        if (g_video_map.size() >= 64)
            g_video_map.erase(g_video_map.begin());
        g_video_map.emplace_back(video_id, VideoMapEntry{now, json});
    }
    return true;
}


// -------------------------------------------------------------------- podcasts

namespace
{
int parse_span_seconds(const std::string &text)
{
    int total = 0;
    int value = 0;
    bool has = false;
    std::string word;
    auto flush = [&]() {
        if (has)
        {
            if (word.rfind("h", 0) == 0)
                total += value * 3600;
            else if (word.rfind("m", 0) == 0)
                total += value * 60;
            else if (word.rfind("s", 0) == 0)
                total += value;
        }
        value = 0;
        has = false;
        word.clear();
    };
    for (char c : text)
    {
        if (c >= '0' && c <= '9')
        {
            value = value * 10 + (c - '0');
            has = true;
        }
        else if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))
            word += (char)std::tolower((unsigned char)c);
        else if (!word.empty())
            flush();
    }
    flush();
    return total;
}

std::string show_json(const std::string &browse_id, const std::string &title,
                      const std::string &author, const std::string &thumb,
                      const std::string &description, bool saved)
{
    return "{\"browse_id\":\"" + escape(browse_id) + "\",\"title\":\"" + escape(title) +
           "\",\"author\":\"" + escape(author) + "\",\"thumbnail_url\":\"" +
           escape(thumb) + "\",\"description\":\"" + escape(description) +
           "\",\"saved\":" + (saved ? "true" : "false") + "}";
}

std::string episode_json(const std::string &video_id, const std::string &title,
                         const std::string &author, const std::string &thumb,
                         int duration, const std::string &date,
                         const std::string &description)
{
    return "{\"video_id\":\"" + escape(video_id) + "\",\"title\":\"" + escape(title) +
           "\",\"author\":\"" + escape(author) + "\",\"thumbnail_url\":\"" +
           escape(thumb) + "\",\"duration_sec\":" + std::to_string(duration) +
           ",\"date\":\"" + escape(date) + "\",\"description\":\"" +
           escape(description) + "\"}";
}

bool parse_show_row(const jsonv::Value &r, std::string &browse_id, std::string &title,
                    std::string &author, std::string &thumb)
{
    browse_id = trim(r["navigationEndpoint"]["browseEndpoint"].str("browseId"));
    title = trim(runs_text(r["flexColumns"].at(0)
                               ["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]));
    if (title.empty())
        title = trim(runs_text(r["title"]["runs"]));
    author = trim(runs_text(r["flexColumns"].at(1)
                                ["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]));
    if (author.empty())
        author = trim(runs_text(r["straplineTextOne"]["runs"]));
    thumb = util::renderer_thumb(r);
    return !browse_id.empty() && !title.empty();
}
} // namespace

bool podcasts_search(const std::string &query, std::string &json, std::string &error)
{
    if (query.empty())
    {
        error = "Missing query";
        return false;
    }
    WebReply reply;
    if (!web_call("search",
                  "\"query\":\"" + escape(query) +
                      "\",\"params\":\"EgWKAQJQAWoMEA4QChADEAQQCRAF\"",
                  reply, error))
        return false;
    std::vector<const jsonv::Value *> rows;
    collect_all(reply.root, "musicResponsiveListItemRenderer", rows);
    std::string out = "[";
    bool first = true;
    for (const jsonv::Value *r : rows)
    {
        std::string browse_id, title, author, thumb;
        if (!parse_show_row(*r, browse_id, title, author, thumb))
            continue;
        if (browse_id.rfind("MPSP", 0) != 0)
            continue;
        if (!first)
            out += ",";
        first = false;
        out += show_json(browse_id, title, author, thumb, "", false);
    }
    out += "]";
    json = out;
    finish_trace(reply, "PODCASTS", (int)rows.size());
    return true;
}

bool podcast(const std::string &browse_id, std::string &json, std::string &error)
{
    if (browse_id.empty())
    {
        error = "Missing podcast id";
        return false;
    }
    std::string id = browse_id.rfind("MPSP", 0) == 0 ? browse_id : "MPSP" + browse_id;
    WebReply reply;
    if (!web_call("browse", "\"browseId\":\"" + escape(id) + "\"", reply, error))
        return false;

    const jsonv::Value *header = find_renderer(reply.root, "musicResponsiveHeaderRenderer");
    std::string title, author, thumb, description;
    if (header)
    {
        title = header_title(*header);
        author = field_text(*header, "straplineTextOne");
        thumb = util::renderer_thumb(*header);
        description = trim(runs_text((*header)["description"]["runs"]));
    }
    if (const jsonv::Value *desc = find_renderer(reply.root, "musicDescriptionShelfRenderer"))
        description = trim(runs_text((*desc)["description"]["runs"]));

    std::vector<const jsonv::Value *> items;
    collect_all(reply.root, "musicMultiRowListItemRenderer", items);
    std::string episodes = "[";
    bool first = true;
    for (const jsonv::Value *item : items)
    {
        if (episodes.size() > 200000)
            break;
        const std::string video_id = (*item)["onTap"]["watchEndpoint"].str("videoId");
        const std::string ep_title = trim(runs_text((*item)["title"]["runs"]));
        if (video_id.size() != 11 || ep_title.empty())
            continue;
        const std::vector<Part> sub = runs_parts((*item)["subtitle"]["runs"]);
        std::string date;
        for (const Part &p : sub)
            if (p.text.find("ago") != std::string::npos ||
                (p.text.size() > 3 && p.text.find(',') != std::string::npos))
                date = p.text;
        const std::string duration_text = trim(runs_text(
            (*item)["playbackProgress"]["musicPlaybackProgressRenderer"]["durationText"]["runs"]));
        int duration = parse_span_seconds(duration_text);
        if (duration == 0)
            duration = parse_duration(trim(runs_text((*item)["lengthText"]["runs"])));
        const std::string ep_desc = trim(runs_text((*item)["description"]["runs"]));
        if (!first)
            episodes += ",";
        first = false;
        episodes += episode_json(video_id, ep_title, author, util::renderer_thumb(*item),
                                 duration, date, ep_desc);
    }
    episodes += "]";
    json = "{\"show\":" + show_json(id, title, author, thumb, description, false) +
           ",\"episodes\":" + episodes + "}";
    finish_trace(reply, "PODCAST", (int)items.size());
    return true;
}

bool podcasts_library(std::string &json, std::string &error)
{
    if (!load_auth().loaded)
    {
        error = "Sign in to YouTube Music to see your saved podcasts";
        return false;
    }
    WebReply reply;
    if (!web_call("browse", "\"browseId\":\"FEmusic_liked_podcasts\"", reply, error))
        return false;
    std::vector<const jsonv::Value *> rows;
    collect_all(reply.root, "musicResponsiveListItemRenderer", rows);
    std::string out = "[";
    bool first = true;
    for (const jsonv::Value *r : rows)
    {
        std::string browse_id, title, author, thumb;
        if (!parse_show_row(*r, browse_id, title, author, thumb))
            continue;
        if (browse_id.rfind("MPSP", 0) != 0)
            continue;
        if (!first)
            out += ",";
        first = false;
        out += show_json(browse_id, title, author, thumb, "", false);
    }
    out += "]";
    json = out;
    finish_trace(reply, "PODCASTS", (int)rows.size());
    return true;
}

bool episodes_later(std::string &json, std::string &error)
{
    if (!load_auth().loaded)
    {
        error = "Sign in to YouTube Music to see your saved episodes";
        return false;
    }
    WebReply reply;
    if (!web_call("browse", "\"browseId\":\"FEmusic_saved_episodes\"", reply, error))
        return false;
    std::vector<const jsonv::Value *> items;
    collect_all(reply.root, "musicMultiRowListItemRenderer", items);
    std::vector<const jsonv::Value *> rows;
    collect_all(reply.root, "musicResponsiveListItemRenderer", rows);
    std::string out = "[";
    bool first = true;
    for (const jsonv::Value *item : items)
    {
        const std::string video_id = (*item)["onTap"]["watchEndpoint"].str("videoId");
        const std::string title = trim(runs_text((*item)["title"]["runs"]));
        if (video_id.size() != 11 || title.empty())
            continue;
        const std::string duration_text = trim(runs_text(
            (*item)["playbackProgress"]["musicPlaybackProgressRenderer"]["durationText"]["runs"]));
        const std::vector<Part> sub = runs_parts((*item)["subtitle"]["runs"]);
        std::string date, author;
        for (const Part &p : sub)
        {
            if (p.text.find("ago") != std::string::npos)
                date = p.text;
            if (p.browse_id.rfind("UC", 0) == 0)
                author = p.text;
        }
        if (!first)
            out += ",";
        first = false;
        out += episode_json(video_id, title, author, util::renderer_thumb(*item),
                            parse_span_seconds(duration_text), date,
                            trim(runs_text((*item)["description"]["runs"])));
    }
    out += "]";
    json = out;
    finish_trace(reply, "EPISODES", (int)items.size());
    return true;
}

void set_config_dir(const std::string &dir)
{
    std::lock_guard<std::mutex> lock(g_config_dir_mutex);
    g_override_config_dir = dir;
}

std::string get_config_dir()
{
    return config_dir();
}

bool has_saved_auth()
{
    return load_auth().loaded;
}

std::string load_account_cookies()
{
    const WebAuth auth = load_auth();
    if (!auth.loaded || auth.cookie.empty())
        return {};
    return auth.cookie;
}

std::string compute_sapisid_hash(const std::string &cookies, long long timestamp)
{
    return sapisid_hash_for(cookies, timestamp);
}

} // namespace native
