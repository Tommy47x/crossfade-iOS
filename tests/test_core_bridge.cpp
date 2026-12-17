#include "browse.h"
#include "cache_db.h"
#include "cf_bridge.h"
#include "http.h"
#include "innertube.h"
#include "json_value.h"
#include "sha1.h"

#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string>
#ifndef _WIN32
#include <sys/stat.h>
#endif

namespace
{
int g_failures = 0;

void check(bool cond, const char *expr, int line)
{
    if (!cond)
    {
        std::cerr << "[FAIL] line " << line << ": " << expr << "\n";
        ++g_failures;
    }
}

#define CHECK(cond) check((cond), #cond, __LINE__)

void test_sha1_vectors()
{
    // Standard FIPS 180-2 / RFC 3174 test vectors.
    CHECK(native::sha1_hex_portable("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709");
    CHECK(native::sha1_hex_portable("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d");
    CHECK(native::sha1_hex_portable(
              "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") ==
          "84983e441c3bd26ebaae4aa1f95129e5e54670f1");
    // Multi-block (>64 bytes) boundary check.
    const std::string hundred_a(100, 'a');
    CHECK(native::sha1_hex_portable(hundred_a).size() == 40);
}

void test_sapisid_hash()
{
    const std::string cookies =
        "VISITOR_INFO1_LIVE=xyz; SAPISID=test_sapisid_123; __Secure-3PAPISID=test_3p_456";
    const long long ts = 1700000000LL;
    const std::string header = native::compute_sapisid_hash(cookies, ts);
    CHECK(!header.empty());
    const std::string expected_primary =
        "SAPISIDHASH 1700000000_" +
        native::sha1_hex_portable("1700000000 test_sapisid_123 https://music.youtube.com");
    const std::string expected_3p =
        "SAPISID3PHASH 1700000000_" +
        native::sha1_hex_portable("1700000000 test_3p_456 https://music.youtube.com");
    CHECK(header.find(expected_primary) == 0);
    CHECK(header.find(expected_3p) != std::string::npos);

    // Fallback when only __Secure-3PAPISID is present (common in modern Safari/WKWebView).
    const std::string wk_only = "__Secure-3PAPISID=only_3p_token; YSC=abc";
    const std::string wk_hash = native::compute_sapisid_hash(wk_only, ts);
    CHECK(wk_hash.find("SAPISIDHASH 1700000000_") == 0);
    CHECK(wk_hash.find("SAPISID3PHASH 1700000000_") != std::string::npos);
}

void test_aac_format_selection_for_avplayer()
{
    const std::string mock_player_json = R"({
        "playabilityStatus": {"status": "OK"},
        "videoDetails": {"lengthSeconds": "192"},
        "streamingData": {
            "adaptiveFormats": [
                {
                    "itag": 251,
                    "mimeType": "audio/webm; codecs=\"opus\"",
                    "bitrate": 165000,
                    "approxDurationMs": "192150",
                    "url": "https://example.googlevideo.com/opus251.webm"
                },
                {
                    "itag": 250,
                    "mimeType": "audio/webm; codecs=\"opus\"",
                    "bitrate": 75000,
                    "url": "https://example.googlevideo.com/opus250.webm"
                },
                {
                    "itag": 140,
                    "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                    "bitrate": 130800,
                    "approxDurationMs": "192120",
                    "url": "https://example.googlevideo.com/aac140.m4a"
                }
            ]
        }
    })";

    // Desktop mode prefers Opus 251.
    native::set_prefer_aac(false);
    native::StreamResult desktop_res;
    CHECK(native::select_audio_format(mock_player_json, desktop_res));
    CHECK(desktop_res.ok);
    CHECK(desktop_res.itag == 251);

    // iOS AVPlayer mode MUST select AAC itag 140 and reject WebM/Opus.
    native::set_prefer_aac(true);
    native::StreamResult ios_res;
    CHECK(native::select_audio_format(mock_player_json, ios_res));
    CHECK(ios_res.ok);
    CHECK(ios_res.itag == 140);
    CHECK(ios_res.duration_sec > 192.0 && ios_res.duration_sec < 192.5);
    CHECK(ios_res.url == "https://example.googlevideo.com/aac140.m4a");

    // When ONLY WebM adaptive streams exist + HLS manifest, iOS mode must reject WebM
    // and pick Apple HLS (.m3u8) instead of handing an unplayable WebM URL to AVPlayer!
    const std::string webm_plus_hls = R"({
        "streamingData": {
            "hlsManifestUrl": "https://manifest.googlevideo.com/api/manifest/hls_variant/master.m3u8",
            "adaptiveFormats": [
                {
                    "itag": 251,
                    "mimeType": "audio/webm; codecs=\"opus\"",
                    "bitrate": 160000,
                    "url": "https://example.googlevideo.com/only_opus.webm"
                }
            ]
        }
    })";
    native::StreamResult hls_res;
    CHECK(native::select_audio_format(webm_plus_hls, hls_res));
    CHECK(hls_res.ok);
    CHECK(hls_res.hls);
    CHECK(hls_res.mime == "application/vnd.apple.mpegurl");
}

void test_bridge_lifecycle_auth_and_sqlite_cache()
{
    const std::filesystem::path tmp_dir =
        std::filesystem::temp_directory_path() / "crossfade_ios_phase0_test";
    std::error_code ec;
    std::filesystem::remove_all(tmp_dir, ec);

    CHECK(cf_init(tmp_dir.string().c_str(), true));
    CHECK(native::prefer_aac());
    CHECK(!cf_is_authenticated());
    CHECK(cf_cache_entry_count() == 0);

    // Verify SQLite cache read/write/TTL.
    CHECK(core_cache::put("lyrics", "dQw4w9WgXcQ:en", "{\"synced\":true,\"lines\":[]}"));
    CHECK(cf_cache_entry_count() == 1);

    // cf_lyrics should immediately hit the SQLite cache without needing network!
    char *lyrics_raw = cf_lyrics("dQw4w9WgXcQ", "en");
    CHECK(lyrics_raw != nullptr);
    if (lyrics_raw)
    {
        jsonv::Value env;
        std::string err;
        CHECK(jsonv::Value::parse(lyrics_raw, env, err));
        CHECK(env.boolean("ok"));
        CHECK(env["data"].boolean("synced"));
        cf_free_string(lyrics_raw);
    }

    // Verify WKWebView cookie persistence -> browser.json -> authenticated state.
    CHECK(cf_save_browser_cookies("SAPISID=abc123xyz; __Secure-3PAPISID=def456; SID=789",
                                  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)"));
    CHECK(cf_is_authenticated());
    CHECK(std::filesystem::exists(tmp_dir / "browser.json"));

    // Verify diagnostics JSON envelope.
    char *diag_raw = cf_diagnostics();
    CHECK(diag_raw != nullptr);
    if (diag_raw)
    {
        jsonv::Value env;
        std::string err;
        CHECK(jsonv::Value::parse(diag_raw, env, err));
        CHECK(env.boolean("ok"));
        CHECK(env["data"].boolean("prefer_aac"));
        CHECK(env["data"].boolean("authenticated"));
        CHECK(env["data"]["cache_entries"].as_int() == 1);
        cf_free_string(diag_raw);
    }

    cf_clear_cache();
    CHECK(cf_cache_entry_count() == 0);

    cf_sign_out();
    CHECK(!cf_is_authenticated());

    cf_shutdown();
    std::filesystem::remove_all(tmp_dir, ec);
}

void test_ttml_nested_spans_and_bg_vocals()
{
    const std::string ttml = R"(
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
  <head><metadata><p>ignored header paragraph</p></metadata></head>
  <body>
    <div>
      <p begin="1000ms" end="4.5s" ttm:role="x-bg">
        <span begin="1000ms" end="2.5s">(Intro</span>
        <span begin="2.5s" end="4.5s">ooh)</span>
      </p>
      <p begin="00:10.250" end="00:15.750">
        <!-- inline comment -->
        <span begin="00:10.250" end="00:10.600"><span>Hel</span><span>lo</span></span>
        <span begin="00:10.600" end="00:11.500">world &amp; sky</span>
        <span ttm:role="x-bg" begin="00:12.000" end="00:15.500">
          (<span begin="00:12.000" end="00:13.500">echo</span>
          <span begin="00:13.500" end="00:15.500">vocals</span>)
        </span>
        <span ttm:role="x-translation">Hola mundo y cielo</span>
        <span ttm:role="x-roman">Hello roman</span>
      </p>
      <p begin="00:16.000" end="00:20.000">
        <span begin="00:16.000" end="00:17.200">Main</span>
        <span begin="00:17.200" end="00:18.500">line</span>
        (<span itunes:role="x-bg"><span><span begin="00:18.600" end="00:20.000">deep</span></span></span>)
      </p>
      <p begin="00:21.000" end="00:23.000">
        <span begin="00:21.000" end="00:23.000">Call</span>
      </p>
      <p begin="00:22.200" end="00:24.500" ttm:role="x-bg">
        <span begin="00:22.200" end="00:24.500">(Response)</span>
      </p>
    </div>
  </body>
</tt>
)";

    const std::vector<native::LyricLine> lines = native::parse_ttml(ttml);
    CHECK(lines.size() == 4);
    if (lines.size() != 4)
        return;

    // Line 0: standalone background vocal at start of song.
    CHECK(lines[0].is_background);
    CHECK(lines[0].start_ms == 1000);
    CHECK(lines[0].end_ms == 4500);
    CHECK(lines[0].text == "Intro ooh");
    CHECK(lines[0].words.size() == 2);
    if (lines[0].words.size() == 2)
    {
        CHECK(lines[0].words[0].text == "Intro ");
        CHECK(lines[0].words[0].start_ms == 1000);
        CHECK(lines[0].words[0].end_ms == 2500);
        CHECK(lines[0].words[1].text == "ooh");
        CHECK(lines[0].words[1].start_ms == 2500);
        CHECK(lines[0].words[1].end_ms == 4500);
    }

    // Line 1: nested spans + x-bg + x-translation + x-roman, zero leaked <span tags.
    CHECK(!lines[1].is_background);
    CHECK(lines[1].start_ms == 10250);
    CHECK(lines[1].end_ms == 15750);
    CHECK(lines[1].text == "Hello world & sky");
    CHECK(lines[1].text.find("<span") == std::string::npos);
    CHECK(lines[1].bg_text == "echo vocals");
    CHECK(lines[1].bg_text.find("<span") == std::string::npos);
    CHECK(lines[1].translation == "Hola mundo y cielo");
    CHECK(lines[1].romanization == "Hello roman");
    CHECK(lines[1].words.size() == 2);
    if (lines[1].words.size() == 2)
    {
        CHECK(lines[1].words[0].text == "Hello ");
        CHECK(lines[1].words[1].text == "world & sky");
    }
    CHECK(lines[1].bg_words.size() == 2);
    if (lines[1].bg_words.size() == 2)
    {
        CHECK(lines[1].bg_words[0].text == "echo ");
        CHECK(lines[1].bg_words[0].start_ms == 12000);
        CHECK(lines[1].bg_words[0].end_ms == 13500);
        CHECK(lines[1].bg_words[1].text == "vocals");
        CHECK(lines[1].bg_words[1].start_ms == 13500);
        CHECK(lines[1].bg_words[1].end_ms == 15500);
    }

    // Line 2: literal parentheses outside (<span itunes:role="x-bg"><span><span...></span></span>).
    CHECK(lines[2].text == "Main line");
    CHECK(lines[2].bg_text == "deep");
    CHECK(lines[2].bg_words.size() == 1);
    if (lines[2].bg_words.size() == 1)
    {
        CHECK(lines[2].bg_words[0].text == "deep");
        CHECK(lines[2].bg_words[0].start_ms == 18600);
        CHECK(lines[2].bg_words[0].end_ms == 20000);
    }

    // Line 3: overlapping <p ttm:role="x-bg"> merged into preceding parent line.
    CHECK(!lines[3].is_background);
    CHECK(lines[3].text == "Call");
    CHECK(lines[3].bg_text == "Response");
    CHECK(lines[3].end_ms == 24500);
    CHECK(lines[3].bg_words.size() == 1);
    if (lines[3].bg_words.size() == 1)
        CHECK(lines[3].bg_words[0].text == "Response");

    // Verify JSON serialization preserves sub-second t/end, words, bg_text, bg_words, is_background.
    const std::string json =
        native::serialize_lyrics_json(lines, "Unison", "en", "not_needed", "en");
    CHECK(json.find("<span") == std::string::npos);
    jsonv::Value root;
    std::string err;
    CHECK(jsonv::Value::parse(json, root, err));
    CHECK(root["version"].as_int() == 9);
    CHECK(root.boolean("synced"));
    CHECK(root["lines"].size() == 4);
    CHECK(root["lines"].at(0).boolean("is_background"));
    const double t1 = root["lines"].at(1)["t"].as_double();
    const double e1 = root["lines"].at(1)["end"].as_double();
    CHECK(t1 > 10.24 && t1 < 10.26);
    CHECK(e1 > 15.74 && e1 < 15.76);
    CHECK(root["lines"].at(1).str("bg_text") == "echo vocals");
    CHECK(root["lines"].at(1)["bg_words"].size() == 2);
}

void test_rich_lrc_subsecond_and_prefix()
{
    const std::string lrc =
        "[ti:Demo Track]\n"
        "[ar:Demo Artist]\n"
        "[00:10.50]<00:10.50>Hel<00:10.85>lo <00:11.25>world<00:12.10>\n"
        "[00:12.50]Plain <00:13.25>suffix\n"
        "[00:15.75]Simple synced line\n";

    const std::vector<native::LyricLine> lines = native::parse_rich_lrc(lrc);
    CHECK(lines.size() == 3);
    if (lines.size() != 3)
        return;

    CHECK(lines[0].start_ms == 10500);
    CHECK(lines[0].end_ms == 12100);
    CHECK(lines[0].text == "Hello world");
    CHECK(lines[0].words.size() == 3);
    if (lines[0].words.size() == 3)
    {
        CHECK(lines[0].words[0].start_ms == 10500);
        CHECK(lines[0].words[0].end_ms == 10850);
        CHECK(lines[0].words[0].text == "Hel");
        CHECK(lines[0].words[1].start_ms == 10850);
        CHECK(lines[0].words[1].end_ms == 11250);
        CHECK(lines[0].words[1].text == "lo ");
        CHECK(lines[0].words[2].start_ms == 11250);
        CHECK(lines[0].words[2].end_ms == 12100);
        CHECK(lines[0].words[2].text == "world");
    }

    CHECK(lines[1].start_ms == 12500);
    CHECK(lines[1].text == "Plain suffix");
    CHECK(lines[1].words.size() == 2);
    if (lines[1].words.size() == 2)
    {
        CHECK(lines[1].words[0].start_ms == 12500);
        CHECK(lines[1].words[0].end_ms == 13250);
        CHECK(lines[1].words[0].text == "Plain ");
        CHECK(lines[1].words[1].start_ms == 13250);
        CHECK(lines[1].words[1].end_ms == 15750);
        CHECK(lines[1].words[1].text == "suffix");
    }

    CHECK(lines[2].start_ms == 15750);
    CHECK(lines[2].text == "Simple synced line");
    CHECK(lines[2].words.empty());
}

void test_lyrics_cache_invalidation_for_leaked_spans()
{
    const std::filesystem::path tmp_dir =
        std::filesystem::temp_directory_path() / "crossfade_ios_lyrics_cache_test";
    std::error_code ec;
    std::filesystem::remove_all(tmp_dir, ec);

    CHECK(cf_init(tmp_dir.string().c_str(), true));

    // Seed a corrupted cached entry containing raw <span...>; cf_lyrics must NOT serve it.
    CHECK(core_cache::put(
        "lyrics", "badSpan1234:en",
        R"json({"version":2,"synced":true,"source":"Unison","lines":[{"t":10,"text":"Main (<span begin=\"11\">echo)"}]})json"));
    char *corrupt_res = cf_lyrics("badSpan1234", "en");
    CHECK(corrupt_res != nullptr);
    if (corrupt_res)
    {
        const std::string payload(corrupt_res);
        CHECK(payload.find("<span") == std::string::npos);
        cf_free_string(corrupt_res);
    }

    // Seed a corrupted cached entry containing HTML entities; cf_lyrics must NOT serve it.
    CHECK(core_cache::put(
        "lyrics", "badEnt12345:en",
        R"({"version":4,"synced":true,"source":"SimpMusic","lines":[{"t":36,"text":"you&#x27;d be well"}]})"));
    char *ent_res = cf_lyrics("badEnt12345", "en");
    CHECK(ent_res != nullptr);
    if (ent_res)
    {
        const std::string payload(ent_res);
        CHECK(payload.find("&#x27;") == std::string::npos);
        cf_free_string(ent_res);
    }

    // Seed a corrupted cached entry containing raw "v1:" prefix; cf_lyrics must NOT serve it.
    CHECK(core_cache::put(
        "lyrics", "badAgent123:en",
        R"({"version":5,"synced":true,"source":"SimpMusic","lines":[{"t":18.9,"text":"v1:XO"}]})"));
    char *agent_res = cf_lyrics("badAgent123", "en");
    CHECK(agent_res != nullptr);
    if (agent_res)
    {
        const std::string payload(agent_res);
        CHECK(payload.find("\"text\":\"v1:") == std::string::npos);
        cf_free_string(agent_res);
    }

    // Seed a clean v8 Unison entry with bg_text/bg_words/agent; cf_lyrics must serve it from cache.
    const std::string clean_v8 =
        R"({"version":9,"synced":true,"source":"Unison","language":"en","translation_state":"not_needed","translation_lang":"en","lines":[{"t":10.25,"end":14.5,"text":"Main","agent":"v1","bg_text":"echo","words":[{"s":10250,"e":12000,"text":"Main"}],"bg_words":[{"s":12200,"e":14500,"text":"echo"}]}]})";
    CHECK(core_cache::put("lyrics", "v8Clean1234:en", clean_v8));
    char *clean_res = cf_lyrics("v8Clean1234", "en");
    CHECK(clean_res != nullptr);
    if (clean_res)
    {
        jsonv::Value env;
        std::string err;
        CHECK(jsonv::Value::parse(clean_res, env, err));
        CHECK(env.boolean("ok"));
        CHECK(env["data"]["version"].as_int() == 9);
        CHECK(env["data"]["lines"].at(0).str("agent") == "v1");
        CHECK(env["data"]["lines"].at(0).str("bg_text") == "echo");
        CHECK(env["data"]["lines"].at(0)["bg_words"].size() == 1);
        cf_free_string(clean_res);
    }

    cf_shutdown();
    std::filesystem::remove_all(tmp_dir, ec);
}

void test_title_and_artist_cleaning()
{
    CHECK(native::clean_artist_name("Irina Rimes - Topic") == "Irina Rimes");
    CHECK(native::clean_artist_name("LinkinParkVEVO") == "LinkinPark");
    CHECK(native::clean_song_title("How You Love Me (feat. Bright Lights)") == "How You Love Me");
    CHECK(native::clean_song_title("Linkin Park - In The End [Official HD Music Video]",
                                   "Linkin Park") == "In The End");
    CHECK(native::clean_song_title("Visele (Videoclip Oficial)") == "Visele");
    CHECK(native::clean_song_title("Track ft. Guest (2020 Remastered) (Explicit)") == "Track");
    CHECK(native::clean_song_title("Creep (Acoustic)") == "Creep (Acoustic)");
}

void test_ytm_string_cue_and_description_fallback()
{
    const std::string ytm_timed_json = R"({
        "contents": {
            "sectionListRenderer": {
                "contents": [{
                    "musicTimedLyricsRenderer": {
                        "timedLyricsData": [
                            {"lyricLine": "It starts with", "cueRange": {"startTimeMilliseconds": "17860", "endTimeMilliseconds": "19500"}},
                            {"lyricLine": "One thing", "cueRange": {"startTimeMilliseconds": "19500", "endTimeMilliseconds": "21500"}}
                        ],
                        "sourceMessage": "Source: LyricFind"
                    }
                }]
            }
        }
    })";
    const std::string parsed = native::parse_ytm_lyrics_json(ytm_timed_json);
    CHECK(!parsed.empty());
    jsonv::Value root;
    std::string err;
    CHECK(jsonv::Value::parse(parsed, root, err));
    CHECK(root["version"].as_int() == 9);
    CHECK(root.boolean("synced"));
    CHECK(root.str("source") == "LyricFind");
    CHECK(root["lines"].size() == 2);
    CHECK(root["lines"].at(0)["t"].as_double() > 17.85 &&
          root["lines"].at(0)["t"].as_double() < 17.87);
    CHECK(root["lines"].at(0)["end"].as_double() > 19.49 &&
          root["lines"].at(0)["end"].as_double() < 19.51);

    const std::string ytm_plain_json = R"({
        "contents": {
            "sectionListRenderer": {
                "contents": [{
                    "musicDescriptionShelfRenderer": {
                        "description": {"runs": [{"text": "Line one\nLine two"}]},
                        "footer": {"runs": [{"text": "Source: Musixmatch"}]}
                    }
                }]
            }
        }
    })";
    const std::string plain_parsed = native::parse_ytm_lyrics_json(ytm_plain_json);
    CHECK(!plain_parsed.empty());
    jsonv::Value plain_root;
    CHECK(jsonv::Value::parse(plain_parsed, plain_root, err));
    CHECK(!plain_root.boolean("synced"));
    CHECK(plain_root.str("source") == "Musixmatch");
    CHECK(plain_root["lines"].size() == 2);
    CHECK(plain_root["lines"].at(0).str("text") == "Line one");
}

void test_lrclib_yaml_word_sync()
{
    const std::string yaml =
        "version: '1.0'\n"
        "metadata:\n"
        "  title: In the End\n"
        "  instrumental: false\n"
        "  language: en\n"
        "lines:\n"
        "- text: It don't matter\n"
        "  start_ms: 17920\n"
        "  end_ms: 19288\n"
        "  words:\n"
        "  - text: 'It '\n"
        "    start_ms: 17920\n"
        "  - text: 'don''t '\n"
        "    start_ms: 18400\n"
        "  - text: 'matter '\n"
        "    start_ms: 18800\n"
        "- text: Next line\n"
        "  start_ms: 20000\n"
        "  end_ms: 22000\n";

    std::string lang;
    bool instrumental = true;
    const std::vector<native::LyricLine> lines =
        native::parse_lrclib_yaml(yaml, lang, instrumental);
    CHECK(!instrumental);
    CHECK(lang == "en");
    CHECK(lines.size() == 2);
    if (lines.size() == 2)
    {
        CHECK(lines[0].start_ms == 17920);
        CHECK(lines[0].end_ms == 19288);
        CHECK(lines[0].words.size() == 3);
        if (lines[0].words.size() == 3)
        {
            CHECK(lines[0].words[0].text == "It ");
            CHECK(lines[0].words[0].end_ms == 18400);
            CHECK(lines[0].words[1].text == "don't ");
            CHECK(lines[0].words[1].end_ms == 18800);
            CHECK(lines[0].words[2].text == "matter");
            CHECK(lines[0].words[2].end_ms == 19288);
        }
    }

    const std::string inst_yaml =
        "version: '1.0'\n"
        "metadata:\n"
        "  instrumental: true\n"
        "lines:\n"
        "- text: la\n"
        "  start_ms: 1000\n";
    CHECK(native::parse_lrclib_yaml(inst_yaml, lang, instrumental).empty());
    CHECK(instrumental);
}

void test_simpmusic_rich_lrc_spacing()
{
    const std::string simp =
        "[00:17.91] <00:17.91> It <00:17.97>   <00:17.99> starts<00:18.50>\n"
        "[00:18.50]<00:18.50> with<00:19.00> one<00:19.50>\n";
    const std::vector<native::LyricLine> lines = native::parse_rich_lrc(simp);
    CHECK(lines.size() == 2);
    if (lines.size() == 2)
    {
        CHECK(lines[0].text == "It starts");
        CHECK(lines[0].words.size() == 2);
        if (lines[0].words.size() == 2)
        {
            CHECK(lines[0].words[0].text == "It ");
            CHECK(lines[0].words[0].start_ms == 17910);
            CHECK(lines[0].words[0].end_ms == 17970);
            CHECK(lines[0].words[1].text == "starts");
            CHECK(lines[0].words[1].start_ms == 17990);
            CHECK(lines[0].words[1].end_ms == 18500);
        }
        CHECK(lines[1].text == "with one");
        CHECK(lines[1].words.size() == 2);
        if (lines[1].words.size() == 2)
        {
            CHECK(lines[1].words[0].text == "with ");
            CHECK(lines[1].words[1].text == "one");
        }
    }
}
void test_html_entity_decoding_across_all_lyrics_paths()
{
    // 1. SimpMusic richSyncLyrics & plain LRC lines with numeric hex, decimal, named & invalid entities.
    const std::string rich =
        "[00:36.04] <00:36.04>you&#x27;d <00:36.38>be <00:36.64>well\n"
        "[00:37.12] <00:37.12>I&#39;m <00:37.72>the <00:38.84>man&nbsp;now\n"
        "[00:40.00]Plain &amp; &quot;quoted&quot; &ndash; &mdash; &hellip; &lsquo;ok&rsquo; &#foo;\n";
    const std::vector<native::LyricLine> rich_lines = native::parse_rich_lrc(rich);
    CHECK(rich_lines.size() == 3);
    if (rich_lines.size() == 3)
    {
        CHECK(rich_lines[0].text == "you'd be well");
        CHECK(rich_lines[0].words.size() == 3);
        if (rich_lines[0].words.size() == 3)
            CHECK(rich_lines[0].words[0].text == "you'd ");

        CHECK(rich_lines[1].text == "I'm the man now");
        CHECK(rich_lines[1].words.size() == 3);
        if (rich_lines[1].words.size() == 3)
        {
            CHECK(rich_lines[1].words[0].text == "I'm ");
            CHECK(rich_lines[1].words[2].text == "man now");
        }

        CHECK(rich_lines[2].text ==
              "Plain & \"quoted\" \xE2\x80\x93 \xE2\x80\x94 \xE2\x80\xA6 "
              "\xE2\x80\x98ok\xE2\x80\x99 &#foo;");
        CHECK(rich_lines[2].text.find('\0') == std::string::npos);
    }

    // 2. YTM timed + description shelf entities.
    const std::string ytm_json = R"({
        "contents": {"sectionListRenderer": {"contents": [{
            "musicTimedLyricsRenderer": {
                "timedLyricsData": [
                    {"lyricLine": "you&#x27;d be &quot;fine&quot;", "cueRange": {"startTimeMilliseconds": "1000", "endTimeMilliseconds": "2000"}}
                ],
                "sourceMessage": "Source: LyricFind"
            }
        }]}}
    })";
    const std::string ytm_out = native::parse_ytm_lyrics_json(ytm_json);
    jsonv::Value ytm_root;
    std::string err;
    CHECK(jsonv::Value::parse(ytm_out, ytm_root, err));
    CHECK(ytm_root["lines"].at(0).str("text") == "you'd be \"fine\"");

    // 3. LRCLIB YAML entities.
    const std::string yaml =
        "version: '1.0'\n"
        "metadata:\n"
        "  instrumental: false\n"
        "  language: en\n"
        "lines:\n"
        "- text: 'you&#x27;d know'\n"
        "  start_ms: 1000\n"
        "  end_ms: 2000\n"
        "  words:\n"
        "  - text: 'you&#x27;d '\n"
        "    start_ms: 1000\n"
        "  - text: 'know'\n"
        "    start_ms: 1500\n";
    std::string lang;
    bool inst = false;
    const std::vector<native::LyricLine> yaml_lines =
        native::parse_lrclib_yaml(yaml, lang, inst);
    CHECK(yaml_lines.size() == 1);
    if (yaml_lines.size() == 1)
    {
        CHECK(yaml_lines[0].text == "you'd know");
        CHECK(yaml_lines[0].words.size() == 2);
        if (yaml_lines[0].words.size() == 2)
            CHECK(yaml_lines[0].words[0].text == "you'd ");
    }

    // 4. TTML double-encoded HTML entity + escaped angle brackets + curly quotes.
    const std::string ttml =
        "<p begin=\"1s\" end=\"3s\"><span begin=\"1s\" end=\"2s\">you&amp;#x27;d</span> "
        "<span begin=\"2s\" end=\"3s\">&ldquo;run&rdquo; &lt;fast&gt;</span></p>";
    const std::vector<native::LyricLine> ttml_lines = native::parse_ttml(ttml);
    CHECK(ttml_lines.size() == 1);
    if (ttml_lines.size() == 1)
        CHECK(ttml_lines[0].text == "you'd \xE2\x80\x9Crun\xE2\x80\x9D <fast>");
}
void test_parenthesized_bg_vocals()
{
    const std::string lrc =
        "[00:05.74] <00:05.74> Ooh <00:06.07> <00:06.25> (ooh) <00:06.50>\n"
        "[00:07.05] (Swimmin' in my safe)\n"
        "[00:11.47] (Tattoo on my face), (Swimmin' in my safe)\n"
        "[00:15.00] To leave if you wanna leave (Better not)\n"
        "[00:20.00] And I shouldn't cry, but I love it (I love it), star boy\n"
        "[00:25.00] (Instrumental)\n"
        "[00:30.00] Yeah we ride tonight (x2)\n"
        "[00:35.00] (Guitar Solo)\n"
        "[00:40.00] (\xE2\x99\xAA)\n";
    const std::vector<native::LyricLine> lines = native::parse_rich_lrc(lrc);
    CHECK(lines.size() == 9);
    if (lines.size() != 9)
        return;

    // Word-timed trailing (ooh).
    CHECK(!lines[0].is_background);
    CHECK(lines[0].text == "Ooh");
    CHECK(lines[0].bg_text == "ooh");
    CHECK(lines[0].words.size() == 1);
    CHECK(lines[0].bg_words.size() == 1);
    if (lines[0].words.size() == 1 && lines[0].bg_words.size() == 1)
    {
        CHECK(lines[0].words[0].text == "Ooh");
        CHECK(lines[0].words[0].start_ms == 5740);
        CHECK(lines[0].words[0].end_ms == 6070);
        CHECK(lines[0].bg_words[0].text == "ooh");
        CHECK(lines[0].bg_words[0].start_ms == 6250);
        CHECK(lines[0].bg_words[0].end_ms == 6500);
    }

    // Standalone single & multi paren lines keep text non-empty + is_background = true.
    CHECK(lines[1].is_background);
    CHECK(lines[1].text == "Swimmin' in my safe");
    CHECK(lines[1].bg_text.empty());

    CHECK(lines[2].is_background);
    CHECK(lines[2].text == "Tattoo on my face, Swimmin' in my safe");
    CHECK(lines[2].bg_text.empty());

    // Line-level trailing echo.
    CHECK(!lines[3].is_background);
    CHECK(lines[3].text == "To leave if you wanna leave");
    CHECK(lines[3].bg_text == "Better not");

    // Mid-line paren followed by main text stays untouched.
    CHECK(!lines[4].is_background);
    CHECK(lines[4].text == "And I shouldn't cry, but I love it (I love it), star boy");
    CHECK(lines[4].bg_text.empty());

    // Non-vocal / structural parens stay untouched.
    CHECK(!lines[5].is_background);
    CHECK(lines[5].text == "(Instrumental)");
    CHECK(lines[6].bg_text.empty());
    CHECK(lines[6].text == "Yeah we ride tonight (x2)");
    CHECK(!lines[7].is_background);
    CHECK(lines[7].text == "(Guitar Solo)");
    CHECK(!lines[8].is_background);

    // LRCLIB YAML word-level trailing paren split.
    const std::string yaml =
        "version: '1.0'\n"
        "metadata:\n"
        "  instrumental: false\n"
        "  language: en\n"
        "lines:\n"
        "- text: 'But, baby (Yeah)'\n"
        "  start_ms: 1000\n"
        "  end_ms: 4000\n"
        "  words:\n"
        "  - text: 'But, '\n"
        "    start_ms: 1000\n"
        "  - text: 'baby '\n"
        "    start_ms: 1800\n"
        "  - text: '(Yeah)'\n"
        "    start_ms: 2800\n";
    std::string lang;
    bool inst = false;
    const std::vector<native::LyricLine> ylines = native::parse_lrclib_yaml(yaml, lang, inst);
    CHECK(ylines.size() == 1);
    if (ylines.size() == 1)
    {
        CHECK(ylines[0].text == "But, baby");
        CHECK(ylines[0].bg_text == "Yeah");
        CHECK(ylines[0].words.size() == 2);
        CHECK(ylines[0].bg_words.size() == 1);
        if (ylines[0].words.size() == 2 && ylines[0].bg_words.size() == 1)
        {
            CHECK(ylines[0].words[1].text == "baby");
            CHECK(ylines[0].bg_words[0].text == "Yeah");
            CHECK(ylines[0].bg_words[0].start_ms == 2800);
        }
    }
}

void test_duet_agents_ttml_and_lrc()
{
    const std::string ttml = R"(
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <head>
    <metadata>
      <ttm:agent xml:id="v1" type="person"/>
      <ttm:agent xml:id="singerB" type="person"/>
      <ttm:agent xml:id="v3" type="group"/>
      <ttm:agent xml:id="v2000" type="other"/>
    </metadata>
  </head>
  <body>
    <div ttm:agent="v1">
      <p begin="1s" end="3s"><span begin="1s" end="3s">Lead part</span></p>
      <p begin="3s" end="5s" ttm:agent="singerB"><span begin="3s" end="5s">Guest part</span></p>
    </div>
    <div ttm:agent="v3">
      <p begin="5s" end="7s"><span begin="5s" end="7s">Together</span></p>
      <p begin="7s" end="9s" ttm:agent="v2000"><span begin="7s" end="9s">Other voice</span></p>
    </div>
  </body>
</tt>
)";
    const std::vector<native::LyricLine> tlines = native::parse_ttml(ttml);
    CHECK(tlines.size() == 4);
    if (tlines.size() == 4)
    {
        CHECK(tlines[0].agent == "v1");
        CHECK(tlines[1].agent == "v2");
        CHECK(tlines[2].agent == "v1000");
        CHECK(tlines[3].agent == "v2000");
    }

    const std::string json =
        native::serialize_lyrics_json(tlines, "Unison", "en", "not_needed", "en");
    jsonv::Value root;
    std::string err;
    CHECK(jsonv::Value::parse(json, root, err));
    CHECK(root["version"].as_int() == 9);
    CHECK(root["lines"].at(0).str("agent") == "v1");
    CHECK(root["lines"].at(1).str("agent") == "v2");
    CHECK(root["lines"].at(2).str("agent") == "v1000");
    CHECK(root["lines"].at(3).str("agent") == "v2000");

    // SimpMusic richSyncLyrics v1:/v2: and [v2] prefixes.
    const std::string simp_duet =
        "[00:18.900]v1:<00:18.900>X<00:19.966>O <00:24.375>\n"
        "[00:33.906]v2:<00:33.906>Ever <00:34.232>since <00:35.000>\n"
        "[00:40.000][v2] Plain duet (echo)\n";
    const std::vector<native::LyricLine> slines = native::parse_rich_lrc(simp_duet);
    CHECK(slines.size() == 3);
    if (slines.size() == 3)
    {
        CHECK(slines[0].agent == "v1");
        CHECK(slines[0].text == "XO");
        CHECK(slines[0].words.size() == 2);
        if (slines[0].words.size() == 2)
        {
            CHECK(slines[0].words[0].text == "X");
            CHECK(slines[0].words[1].text == "O");
        }

        CHECK(slines[1].agent == "v2");
        CHECK(slines[1].text == "Ever since");
        CHECK(slines[1].words.size() == 2);

        CHECK(slines[2].agent == "v2");
        CHECK(slines[2].text == "Plain duet");
        CHECK(slines[2].bg_text == "echo");
    }

    // <body ttm:agent="v2"> inheritance across multi-singer track.
    const std::string body_agent_ttml = R"(
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <head><metadata>
    <ttm:agent xml:id="v1" type="person"/>
    <ttm:agent xml:id="v2" type="person"/>
  </metadata></head>
  <body dur="3:36.941" ttm:agent="v2">
    <div>
      <p begin="1s" end="3s"><span begin="1s" end="3s">Inherited from body</span></p>
      <p begin="3s" end="5s" ttm:agent="v1"><span begin="3s" end="5s">Explicit v1</span></p>
    </div>
  </body>
</tt>
)";
    const std::vector<native::LyricLine> blines = native::parse_ttml(body_agent_ttml);
    CHECK(blines.size() == 2);
    if (blines.size() == 2)
    {
        CHECK(blines[0].agent == "v2");
        CHECK(blines[1].agent == "v1");
    }

    // Single-agent `type="group"` track must clear agent so band tracks stay left-aligned.
    const std::string single_group_ttml = R"(
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <head><metadata>
    <ttm:agent xml:id="v1" type="group"/>
  </metadata></head>
  <body ttm:agent="v1">
    <div>
      <p begin="1s" end="3s"><span begin="1s" end="3s">Band line one</span></p>
      <p begin="3s" end="5s" ttm:agent="v1"><span begin="3s" end="5s">Band line two</span></p>
    </div>
  </body>
</tt>
)";
    const std::vector<native::LyricLine> glines = native::parse_ttml(single_group_ttml);
    CHECK(glines.size() == 2);
    if (glines.size() == 2)
    {
        CHECK(glines[0].agent.empty());
        CHECK(glines[1].agent.empty());
    }
}
void test_strict_lyrics_matching_and_simpmusic_guards()
{
    // Mismatched non-empty artist must score < 0 even on exact title match.
    CHECK(native::title_artist_score("Wild for the Night", "Wrong Artist",
                                     "Wild for the Night", "A$AP Rocky") < 0.0);
    CHECK(native::title_artist_score("Wild for the Night (feat. Skrillex & Birdy Nam Nam)",
                                     "A$AP Rocky",
                                     "Wild for the Night", "A$AP Rocky") > 50.0);

    // SimpMusic: reject vote < 0, wrong artist, or duration diff > 10s; accept valid match.
    const std::string simp_bad = R"({
        "type": "success",
        "data": [
            {
                "songTitle": "Wild for the Night",
                "artistName": "A$AP Rocky",
                "durationSeconds": 213,
                "vote": -1,
                "richSyncLyrics": "[00:01.00]<00:01.00>Downvoted<00:02.00>"
            },
            {
                "songTitle": "Wild for the Night",
                "artistName": "Some Other Artist",
                "durationSeconds": 213,
                "vote": 5,
                "richSyncLyrics": "[00:01.00]<00:01.00>Wrong<00:02.00>"
            },
            {
                "songTitle": "Wild for the Night",
                "artistName": "A$AP Rocky",
                "durationSeconds": 180,
                "vote": 2,
                "richSyncLyrics": "[00:01.00]<00:01.00>WrongDur<00:02.00>"
            }
        ]
    })";
    CHECK(native::parse_simpmusic_lyrics_json(
              simp_bad, "Wild for the Night", "A$AP Rocky", 213)
              .empty());

    const std::string simp_good = R"json({
        "type": "success",
        "data": [
            {
                "songTitle": "Wild for the Night (feat. Skrillex)",
                "artistName": "A$AP Rocky",
                "durationSeconds": 212,
                "vote": 2,
                "richSyncLyrics": "[00:10.00]<00:10.00>Wake <00:10.50>up<00:11.00>"
            }
        ]
    })json";
    const std::string simp_ok = native::parse_simpmusic_lyrics_json(
        simp_good, "Wild for the Night", "A$AP Rocky", 213);
    CHECK(!simp_ok.empty());
    jsonv::Value sroot;
    std::string err;
    CHECK(jsonv::Value::parse(simp_ok, sroot, err));
    CHECK(sroot["version"].as_int() == 9);
    CHECK(sroot["lines"].at(0).str("text") == "Wake up");

    // LRCLIB search: reject wrong-artist hit even with hasWordSync, select matching hit.
    const std::string lrclib_hits = R"([
        {
            "trackName": "Wild for the Night",
            "artistName": "Impostor Artist",
            "duration": 213,
            "instrumental": false,
            "hasWordSync": true,
            "lyricsfile": "version: '1.0'\nlines:\n- text: Wrong lyrics\n  start_ms: 1000\n  end_ms: 2000\n  words:\n  - text: 'Wrong '\n    start_ms: 1000\n  - text: 'lyrics'\n    start_ms: 1500\n"
        },
        {
            "trackName": "Wild for the Night",
            "artistName": "A$AP Rocky",
            "duration": 213,
            "instrumental": false,
            "syncedLyrics": "[00:10.00]Wake up feeling blessed up"
        }
    ])";
    const std::string lrc_ok = native::parse_lrclib_search_json(
        lrclib_hits, "Wild for the Night", "A$AP Rocky", 213);
    CHECK(!lrc_ok.empty());
    jsonv::Value lroot;
    CHECK(jsonv::Value::parse(lrc_ok, lroot, err));
    CHECK(lroot["lines"].at(0).str("text") == "Wake up feeling blessed up");
}
void test_security_hardening_guards()
{
    // 1. Video ID validation rejects traversal/quotes/control chars.
    CHECK(native::is_valid_video_id("dQw4w9WgXcQ"));
    CHECK(native::is_valid_video_id("_-012345678"));
    CHECK(!native::is_valid_video_id("../etc/pass"));
    CHECK(!native::is_valid_video_id("dQw4w9WgXc!"));
    CHECK(!native::is_valid_video_id("dQw4w9WgXc\n"));
    CHECK(!native::is_valid_video_id("short"));
    CHECK(!native::is_valid_video_id("123456789012"));

    std::string out, err;
    CHECK(!native::watch_next("../etc/pass", out, err));
    CHECK(!native::fetch_meta("dQw4w9WgXc!", out, err));
    CHECK(!native::lyrics("dQw4w9WgXc\"", "en", out, err));
    CHECK(!native::resolve_audio("bad/id/1234").ok);

    // 2. select_audio_format enforces https:// on streams and HLS manifests.
    native::set_prefer_aac(true);
    const std::string mixed_scheme_player = R"({
        "streamingData": {
            "hlsManifestUrl": "http://insecure.example.com/master.m3u8",
            "adaptiveFormats": [
                {
                    "itag": 141,
                    "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                    "bitrate": 256000,
                    "url": "http://insecure.googlevideo.com/aac256.m4a"
                },
                {
                    "itag": 140,
                    "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                    "bitrate": 128000,
                    "url": "https://secure.googlevideo.com/aac140.m4a"
                }
            ]
        }
    })";
    native::StreamResult sec_res;
    CHECK(native::select_audio_format(mixed_scheme_player, sec_res));
    CHECK(sec_res.ok);
    CHECK(sec_res.itag == 140);
    CHECK(sec_res.url == "https://secure.googlevideo.com/aac140.m4a");

    const std::string only_insecure_hls = R"({
        "streamingData": {
            "hlsManifestUrl": "file:///etc/passwd",
            "adaptiveFormats": []
        }
    })";
    native::StreamResult bad_hls;
    CHECK(!native::select_audio_format(only_insecure_hls, bad_hls));

    // 3. lrc_red_match URL allowlist rejects non-https / off-domain / userinfo / CRLF.
    std::string norm;
    CHECK(native::is_valid_lrc_red_url("/s/USWB11201118.ttml", norm));
    CHECK(norm == "https://lrc.red/s/USWB11201118.ttml");
    CHECK(native::is_valid_lrc_red_url("https://lrc.red/s/1.ttml", norm));
    CHECK(native::is_valid_lrc_red_url("https://cdn.lrc.red/s/1.ttml", norm));
    CHECK(!native::is_valid_lrc_red_url("http://lrc.red/s/1.ttml", norm));
    CHECK(!native::is_valid_lrc_red_url("//evil.com/1.ttml", norm));
    CHECK(!native::is_valid_lrc_red_url("https://evil.com/1.ttml", norm));
    CHECK(!native::is_valid_lrc_red_url("https://notlrc.red/1.ttml", norm));
    CHECK(!native::is_valid_lrc_red_url("https://lrc.red@evil.com/1.ttml", norm));
    CHECK(!native::is_valid_lrc_red_url("https://lrc.red/1.ttml\r\n", norm));

    // 4. HTTP CRLF header & cookie injection rejection.
    std::string jar;
    const native::HttpResult bad_hdr =
        native::http_get("https://example.com/", {{"X-Test", "ok\r\nEvil: 1"}}, jar);
    CHECK(!bad_hdr.ok);
    CHECK(bad_hdr.error == "invalid header");
    jar = "SID=123\nInjected=1";
    const native::HttpResult bad_cookie =
        native::http_get("https://example.com/", {{"User-Agent", "Test"}}, jar);
    CHECK(!bad_cookie.ok);
    CHECK(bad_cookie.error == "invalid cookie");

    // 5. cf_save_browser_cookies rejects CRLF and sets 0600 permissions on browser.json.
    const std::filesystem::path tmp_dir =
        std::filesystem::temp_directory_path() / "crossfade_ios_sec_test";
    std::error_code ec;
    std::filesystem::remove_all(tmp_dir, ec);
    CHECK(cf_init(tmp_dir.string().c_str(), true));
    CHECK(!cf_save_browser_cookies("SAPISID=abc\r\nX-Evil: 1", "Mozilla/5.0"));
    CHECK(!cf_save_browser_cookies("SAPISID=abc", "Mozilla/5.0\nX-Evil: 1"));
    CHECK(!std::filesystem::exists(tmp_dir / "browser.json"));
    CHECK(cf_save_browser_cookies("SAPISID=abc123; __Secure-3PAPISID=def456", "Mozilla/5.0"));
#ifndef _WIN32
    struct stat st {};
    CHECK(::stat((tmp_dir / "browser.json").string().c_str(), &st) == 0);
    CHECK((st.st_mode & 0777) == 0600);
#endif
    cf_shutdown();
    std::filesystem::remove_all(tmp_dir, ec);

    // 6. Deeply nested TTML (>64 spans) does not crash or overflow stack.
    std::string deep_ttml = "<p begin=\"1s\" end=\"2s\">";
    for (int i = 0; i < 80; ++i)
        deep_ttml += "<span ttm:role=\"wrapper\" begin=\"1s\" end=\"2s\">";
    deep_ttml += "deep";
    for (int i = 0; i < 80; ++i)
        deep_ttml += "</span>";
    deep_ttml += "</p>";
    const std::vector<native::LyricLine> deep_lines = native::parse_ttml(deep_ttml);
    CHECK(deep_lines.empty() || deep_lines[0].text.find("<span") == std::string::npos);
}
} // namespace

int main()
{
    test_sha1_vectors();
    test_sapisid_hash();
    test_aac_format_selection_for_avplayer();
    test_bridge_lifecycle_auth_and_sqlite_cache();
    test_ttml_nested_spans_and_bg_vocals();
    test_rich_lrc_subsecond_and_prefix();
    test_lyrics_cache_invalidation_for_leaked_spans();
    test_title_and_artist_cleaning();
    test_ytm_string_cue_and_description_fallback();
    test_lrclib_yaml_word_sync();
    test_simpmusic_rich_lrc_spacing();
    test_html_entity_decoding_across_all_lyrics_paths();
    test_parenthesized_bg_vocals();
    test_duet_agents_ttml_and_lrc();
    test_strict_lyrics_matching_and_simpmusic_guards();
    test_security_hardening_guards();

    if (g_failures == 0)
    {
        std::cout << "[PASS] All Crossfade iOS Phase 0 core & bridge tests passed.\n";
        return 0;
    }
    std::cerr << "[FAIL] " << g_failures << " assertion(s) failed.\n";
    return 1;
}
