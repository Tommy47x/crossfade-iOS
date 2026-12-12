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
} // namespace

int main()
{
    test_sha1_vectors();
    test_sapisid_hash();
    test_aac_format_selection_for_avplayer();
    test_bridge_lifecycle_auth_and_sqlite_cache();

    if (g_failures == 0)
    {
        std::cout << "[PASS] All Crossfade iOS Phase 0 core & bridge tests passed.\n";
        return 0;
    }
    std::cerr << "[FAIL] " << g_failures << " assertion(s) failed.\n";
    return 1;
}
