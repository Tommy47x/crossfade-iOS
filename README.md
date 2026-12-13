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

[**Download v2.0-beta (.ipa)**](../../releases) · [Features](#features) · [Screenshots](#screenshots) · [Architecture](#architecture) · [Sideload on iPhone (No Mac)](#sideload-on-iphone-no-mac) · [Build Locally](#local-phase-0-verification)

</div>

---

> **Two HTTPS requests. Native `NSURLSession`. Instant `AVPlayer` playback.**  
> Crossfade talks to YouTube Music directly from its C++17 core (`VISIONOS` for direct `.m4a` `itag 140` / HLS streams, `WEB_REMIX` for Home, Search, Albums, Artists, Playlists & Radio) with a lightweight pure-C ABI bridge (`cf_bridge`) consumed cleanly by Swift `async/await`.

---

## Features

- **Real Dual-`AVPlayer` Crossfade (`0–12 s`)**: Pre-buffers the upcoming track inside the idle `AVPlayer` slot before the transition so crossfades and manual skips start immediately with an equal-power volume curve.
- **Zero-OpenSSL Native Networking**: Uses Apple's `NSURLSession` (`http_apple.mm`) and a dependency-free RFC 3174 SHA-1 implementation (`sha1.h`) for `SAPISIDHASH` auth — no heavy OpenSSL static libs to cross-compile.
- **120Hz Smooth SwiftUI Interface**:
  - **Dynamic Artwork Colors** extracted live from the current cover art, plus selectable **Dark Obsidian** and **Pure Black (OLED)** themes.
  - **Swipeable MiniPlayer**: Swipe left/right for Next/Previous track with haptic feedback, or swipe up to expand.
  - **Quick Picks & Jump Back In** on Home, live search suggestions, and **Sleep Timer** (`15 / 30 / 45 / 60 min` or `End of Track`).
- **Real-Time Word-Synced Lyrics & Background Echo Vocals**: On-demand 30 fps word-by-word highlight with smaller secondary/echo vocals (`x-bg`), live translations, tap-to-seek, and zero impact on playback startup speed — backed by a multi-provider cascade (Unison, `lrc.red`, SimpMusic, LRCLIB, YouTube Music timed lyrics) with automatic HTML entity decoding.
- **Smart Search Radio Queue**: Tapping any song in Search plays it immediately and fills Up Next with YouTube Music Radio recommendations instead of queuing duplicate search hits.
- **Offline `.m4a` Downloads & LRU Stream Cache**: Save tracks permanently for offline listening or auto-cache streamed songs with a configurable storage limit (`512 MB / 1 GB / 2 GB`), backed by a persistent SQLite3 metadata cache (`core_cache.db`).
- **Background Audio & System Controls**: Full Lock Screen, Dynamic Island, Control Center, and AirPods controls via `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
- **Optional YouTube Music Sign-In**: Works anonymously out of the box, or sign in via built-in `WKWebView` to load your personal Liked Songs, playlists, and Home recommendations.

---

## Screenshots

<div align="center">

| Home Feed | Now Playing | Real-Time Synced Lyrics |
|:---:|:---:|:---:|
| <img src="docs/screenshots/home.jpg" alt="Home Feed" width="240"/> | <img src="docs/screenshots/now-playing.jpg" alt="Now Playing" width="240"/> | <img src="docs/screenshots/lyrics.jpg" alt="Real-Time Synced Lyrics" width="240"/> |

| Library & MiniPlayer | Settings | Core Diagnostics |
|:---:|:---:|:---:|
| <img src="docs/screenshots/library.jpg" alt="Library and MiniPlayer" width="240"/> | <img src="docs/screenshots/settings.jpg" alt="Settings" width="240"/> | <img src="docs/screenshots/core-diagnostics.jpg" alt="Core Diagnostics" width="240"/> |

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
2. **Install via SideStore (Recommended for Linux / Windows)**:
   - Install **SideStore** once using **[iLoader](https://github.com/nab138/iloader/releases)** over USB-C (with `usbmuxd` installed on Linux).
   - On your iPhone, trust your developer certificate (**Settings → General → VPN & Device Management**), enable **Developer Mode**, and connect the local loopback VPN (**StosVPN** / **WireGuard**).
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
