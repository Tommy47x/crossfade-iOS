<div align="center">

<img src="ios/CrossfadeApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Crossfade iOS" width="96" style="border-radius: 22px;"/>

# Crossfade for iOS

### Ad-free YouTube Music on iPhone — powered by SwiftUI & a native C++17 core.

**No Chromium. No Python. No OpenSSL cross-compile.**  
Direct `VISIONOS` + `WEB_REMIX` InnerTube resolution over Apple `NSURLSession`, hardware-decoded AAC (`.m4a`) via dual-`AVPlayer` crossfade, and automated `.ipa` builds via GitHub Actions — **no Mac required**.

[![Release](https://img.shields.io/github/v/release/Tommy47x/crossfade-iOS?include_prereleases&style=flat-square&color=c3148c)](../../releases)
[![Build IPA](https://img.shields.io/github/actions/workflow/status/Tommy47x/crossfade-iOS/ios-build.yml?style=flat-square&label=build%20.ipa)](../../actions)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/iOS-16.0%2B-000000?style=flat-square&logo=apple)](project.yml)
[![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white)](ios/CrossfadeApp)
[![C++17](https://img.shields.io/badge/Core-C%2B%2B17-00599C?style=flat-square)](core)

[**Download v2.5 (.ipa)**](../../releases) · [Features](#features) · [Screenshots](#screenshots) · [Architecture](#architecture) · [Sideload on iPhone](#sideload-on-iphone-no-mac) · [Windows Guide](docs/WINDOWS_INSTALL.md) · [Build Locally](#local-phase-0-verification)

</div>

---

> **Two HTTPS requests. Native `NSURLSession`. Instant `AVPlayer` playback.**  
> Crossfade talks to YouTube Music directly from its C++17 core (`VISIONOS` for direct `.m4a` `itag 140` / HLS streams, `WEB_REMIX` for Home, Search, Albums, Artists, Playlists & Radio) with a lightweight pure-C ABI bridge (`cf_bridge`) consumed cleanly by Swift `async/await`.

---

## Features

- **Real Dual-`AVPlayer` Crossfade (`0–12 s`)**: Pre-buffers the upcoming track inside the idle `AVPlayer` slot before the transition so crossfades and manual skips start immediately with an equal-power volume curve.
- **Zero-OpenSSL Native Networking**: Uses Apple's `NSURLSession` (`http_apple.mm`) and a dependency-free RFC 3174 SHA-1 implementation (`sha1.h`) for `SAPISIDHASH` auth — no heavy OpenSSL static libs to cross-compile.
- **Atmospheric Dark Glassmorphism & *Infinity Blend* Identity**:
  - Custom *Infinity Blend* app icon & theme-adaptive Home logo, borderless *Quick Picks*, grouped *Recommended Tracks* glass card, and **Native iOS 26 Liquid Glass** Tab Bar & MiniPlayer (with `.ultraThinMaterial` fallback on iOS 16–25).
  - **Dynamic Artwork Colors** extracted live from the current cover art, plus selectable **Dark Obsidian** and **Pure Black (OLED)** themes.
  - **Swipeable MiniPlayer & Row Gestures**: Swipe right on any track row for *Play Next*, swipe left for *Like*, or long-press any track/cover art to *Copy Link* or *Share*.
  - **Listening Stats & Personalized Home Radio**: Local play counts & listening minutes across Library tabs, seeding personalized *Recommended Tracks* from your top 5 most-played songs.
  - **5-Band Real-Time Equalizer**: *Flat, Bass Boost, Vocal, Rock, Custom* presets powered by `MTAudioProcessingTap` + `Accelerate` (`vDSP_biquad`).
- **Dynamic Cover-Art Lyrics & Instrumental Wait Ring**: On-demand 30 fps word-by-word highlight tinted dynamically from the current artwork, left/right duet alignment, smaller secondary/echo vocals (`x-bg` + parenthesized lines), a centered reactive clockwise wait ring with shrink-explode finish for intros & 3s+ instrumental breaks, live translations, tap-to-seek, and strict multi-provider cascade (Unison, `lrc.red`, LRCLIB, SimpMusic, YouTube Music).
- **Smart Search Radio Queue & True Shuffle History**: Tapping any song in Search plays it immediately and fills Up Next with YouTube Music Radio recommendations; pressing **Previous** with Shuffle active returns to the exact last track you listened to.
- **Offline `.m4a` Downloads & LRU Stream Cache**: Save tracks permanently for offline listening or auto-cache streamed songs with a configurable storage limit (`512 MB / 1 GB / 2 GB`), backed by a persistent SQLite3 metadata cache (`core_cache.db`).
- **Background Audio & System Controls**: Full Lock Screen, Dynamic Island, Control Center, and AirPods controls via `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
- **Optional YouTube Music Sign-In**: Works anonymously out of the box, or sign in via built-in `WKWebView` to load your personal Liked Songs, playlists, and Home recommendations.

---

## Screenshots

<div align="center">

| Home Feed | Now Playing | Real-Time Synced Lyrics |
|:---:|:---:|:---:|
| <img src="docs/screenshots/home.jpg" alt="Home Feed" width="240"/> | <img src="docs/screenshots/now-playing.jpg" alt="Now Playing" width="240"/> | <img src="docs/screenshots/lyrics.jpg" alt="Real-Time Synced Lyrics" width="240"/> |

| 5-Band Equalizer | Library & Listening Stats | Search |
|:---:|:---:|:---:|
| <img src="docs/screenshots/equalizer.jpg" alt="5-Band Equalizer" width="240"/> | <img src="docs/screenshots/library.jpg" alt="Library and Listening Stats" width="240"/> | <img src="docs/screenshots/search.jpg" alt="Search" width="240"/> |

</div>

---

## Architecture

```text
crossfade-iOS/
├── core/                 # Portable C++17 InnerTube (VISIONOS + WEB_REMIX) & SQLite3 cache
│   ├── http_apple.mm     # Native Apple NSURLSession TLS/cookie client (zero OpenSSL on iOS)
│   ├── http_httplib.cpp  # Linux HTTP backend for local Phase 0 CTest verification
│   ├── sha1.h            # Dependency-free RFC 3174 SHA-1 for SAPISIDHASH auth
│   ├── innertube.*       # Audio resolver prioritizing AAC (.m4a itag 140/141) & HLS for AVPlayer
│   ├── browse.*          # Home feed, search, suggestions, albums, artists, playlists & radio
│   └── cache_db.*        # Thread-safe SQLite3 cache for browse metadata
├── bridge/
│   └── cf_bridge.*       # Pure C ABI (`extern "C"`) bridging C++17 core to Swift async/await
├── ios/CrossfadeApp/     # Native SwiftUI iOS 16+ application
│   ├── Models/           # Codable DTOs & theme presets (Dark Obsidian / Pure Black OLED)
│   ├── Services/         # CoreBridge, LibraryStore, Dual-AVPlayer Crossfade & Palette Extractor
│   └── Views/            # Home, Search, Library, NowPlaying, Settings, WKWebView Login
├── tests/                # Phase 0 C++ unit & integration test suite
├── project.yml           # Declarative XcodeGen project specification
└── .github/workflows/    # Automated macOS CI producing downloadable Crossfade-iOS.ipa
```

---

## Sideload on iPhone (No Mac)

1. **Download `Crossfade-iOS.ipa`**:
   - Go to **Actions → Build Crossfade iOS (.ipa)** on the latest green run, download **`Crossfade-iOS-IPA`**, and unzip it to get `Crossfade-iOS.ipa` *(or download directly from **Releases** if tagged `v*`)*.
2. **Install via SideStore (Windows / Linux)**:
   - **Windows Users:** Follow the dedicated **[Windows Step-by-Step Guide](docs/WINDOWS_INSTALL.md)** (Apple USB drivers → iLoader → SideStore → StosVPN).
   - **Linux Users:** Install **SideStore** once using **[iLoader](https://github.com/nab138/iloader/releases)** over USB-C (with `usbmuxd` installed).
   - On your iPhone, trust your developer certificate (**Settings → General → VPN & Device Management**), enable **Developer Mode**, and connect **StosVPN** / **WireGuard**.
   - Open **SideStore → My Apps → `+`** and select **`Crossfade-iOS.ipa`** *(or tap **Import IPA** directly inside iLoader over USB)*.
   - Refresh with 1 tap inside SideStore every 7 days over Wi-Fi.

---

## Local Phase 0 Verification

Verify the C++17 core and C bridge locally on Linux or macOS without Xcode:

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j4
ctest --test-dir build --output-on-failure -V
```
