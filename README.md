# Crossfade for iOS

Native **SwiftUI + C++17** iOS port of **Crossfade** — an ad-free YouTube Music player with background playback, dual-`AVPlayer` crossfade, Lock Screen / AirPods controls, offline `.m4a` downloads, and full-screen **Immersive Lyrics** with word timings, romanization, and translations.

Designed to be built automatically via **GitHub Actions (`macos-15`)** and sideloaded onto a personal iPhone via **SideStore**, **AltStore**, or **Sideloadly** — **no local Mac and no paid Apple Developer account required**.

---

## Architecture

```text
crossfade-iOS/
├── core/                 # Portable C++17 InnerTube (VISIONOS + WEB_REMIX) & SQLite3 cache
│   ├── http_apple.mm     # Native Apple NSURLSession TLS/cookie client (zero OpenSSL on iOS!)
│   ├── http_httplib.cpp  # Linux HTTP backend for local Phase 0 CTest verification
│   ├── sha1.h            # Dependency-free RFC 3174 SHA-1 for SAPISIDHASH auth
│   ├── innertube.*       # Audio resolver prioritizing AAC (.m4a itag 140/141) & HLS for AVPlayer
│   ├── browse.*          # Home feed, search, suggestions, albums, artists, playlists, radio & lyrics
│   └── cache_db.*        # Thread-safe SQLite3 cache for lyrics & browse metadata
├── bridge/
│   └── cf_bridge.*       # Pure C ABI (`extern "C"`) bridging C++17 core to Swift async/await
├── ios/CrossfadeApp/     # Native SwiftUI iOS 16+ app
│   ├── Models/           # Codable DTOs matching Crossfade native JSON schemas
│   ├── Services/         # CoreBridge, LibraryStore, Dual-AVPlayer Crossfade & MPNowPlayingInfoCenter
│   └── Views/            # Home, Search, Library, NowPlaying, ImmersiveLyrics, Settings, WKWebView Login
├── tests/                # Phase 0 C++ unit & integration test suite
├── project.yml           # Declarative XcodeGen project specification
└── .github/workflows/    # Automated macOS CI producing downloadable Crossfade-iOS.ipa
```

## Key Features
- **Zero Python / Zero OpenSSL on iOS**: Direct C++17 InnerTube resolver (`VISIONOS` + `WEB_REMIX`) over Apple's native `NSURLSession` and hardware-decoded AAC (`.m4a`) via `AVPlayer`.
- **Background Audio & System Media Controls**: Continues playing with the screen locked (`UIBackgroundModes: audio`), complete with Lock Screen, Dynamic Island, Control Center, and AirPods controls.
- **Equal-Power Crossfade (`0–12 s`)**: Dual-`AVPlayer` engine with automatic 16-second lookahead stream prefetching.
- **Offline `.m4a` Downloads & Stream Caching**: Download tracks permanently for offline playback or automatically cache streamed songs on disk.
- **Immersive Lyrics**: Word/line-synced lyrics (Unison TTML/LRC, YouTube timed, LRCLIB, lyrics.ovh) with tap-to-seek and live romanization/translation pills.
- **Optional YouTube Music Sign-In**: Built-in `WKWebView` sign-in (`SAPISIDHASH`) unlocking personal playlists, mixes, and likes while working anonymously out of the box.

---

## Local Phase 0 Verification (Linux / macOS)

You can compile and test the entire C++17 core and C bridge locally on Linux without Xcode:

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j4
ctest --test-dir build --output-on-failure -V
```

---

## Building `.ipa` via GitHub Actions & Sideloading to iPhone

1. **Create a new GitHub repository** (for example `crossfade-iOS`, public or private) and push this folder:
   ```bash
   cd ~/workspace/crossfade-iOS
   git remote add origin https://github.com/<YOUR_USER>/crossfade-iOS.git
   git push -u origin main
   ```
2. **Download `Crossfade-iOS.ipa`**:
   - Open your repository on GitHub -> **Actions** tab -> **Build Crossfade iOS (.ipa)**.
   - Once the workflow turns green (~3–5 minutes), scroll down to **Artifacts** and download **`Crossfade-iOS-IPA`** (unzip it once to get `Crossfade-iOS.ipa`).
   - *(Tip: pushing a tag like `git tag v0.1.0 && git push origin v0.1.0` also attaches `Crossfade-iOS.ipa` directly to a GitHub Release so you can download `.ipa` straight from Safari on your iPhone without unzipping!)*
3. **Install on iPhone (without a Mac)**:
   - **SideStore / AltStore** (on iPhone): Open SideStore -> **My Apps** -> tap **`+`** -> select `Crossfade-iOS.ipa`. Refresh every 7 days over Wi-Fi directly from your phone with SideStore.
   - **Sideloadly / AltServer** (first-time setup from PC if needed): Sign `Crossfade-iOS.ipa` with your free Apple ID, then enable **Settings -> General -> VPN & Device Management -> Trust Developer** and **Developer Mode** on your iPhone.
