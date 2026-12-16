# Crossfade iOS — Future TODOs

## Lyrics Enhancements (Next Iteration)
- [x] **Parenthesized lyrics as secondary / background vocals**: Treat trailing or standalone parenthesized phrases `(...)` from LRC / plain / LRCLIB / SimpMusic providers (e.g., *Summer Bummer* — Lana Del Rey) as `bg_text` / `bg_words` rendered in the smaller secondary vocal style underneath the main line (not just TTML `ttm:role="x-bg"`).
- [x] **Duet / Multi-singer alignment (`v1` / `v2`)**: When lyrics include voice/agent prefixes like `v1:` and `v2:` (e.g., dual-vocal tracks by The Weeknd where every line is tagged `v1` / `v2`), parse the voice identifier (`agent` / `v1` / `v2`), strip the raw `v1`/`v2` prefix from visible text (or keep clean attribution), and align `v1` lines on the **left** and `v2` lines on the **right** (Apple Music / Metrolist duet style).

## Completed in v2.3
- [x] **Strict Lyrics Matching (SimpMusic / LRCLIB)**: Validate track duration (`<= 10s`) and artist name (`-70.0` mismatch penalty, `score >= 0` required), prioritize LRCLIB before SimpMusic, and reject/deprioritize negative/zero-vote SimpMusic hits (`v8` cache).
- [x] **Multi-Band Equalizer (EQ) & Presets**: 5-band EQ (`60 Hz, 230 Hz, 910 Hz, 3.6 kHz, 14 kHz`) with *Flat, Bass Boost, Vocal, Rock, Custom* presets via `AVMutableAudioMix` + `MTAudioProcessingTap` + `Accelerate` (`vDSP_biquad`).
- [x] **Wi-Fi Auto-Download for Liked Songs**: `NWPathMonitor` + Settings toggle to automatically download newly liked tracks offline when on Wi-Fi.
- [x] **Lyrics UX Polish & Word Truncation Fix**: Instant `Sync` jump-to-current scroll trigger, customizable lyrics font size slider (`18–34 pt`) in Settings, and fixed active word truncation (`ba...` -> `babe`) in `WordSyllableView` / `WordFlowLayout`.

*(Skipped per user request: Local Playlists & Import/Export, Interactive Live Activity / Dynamic Island.)*

## Planned Features (v2.4+)
- [x] **Long-Press Context Menu (Copy Link & Share)**: Long-pressing any track row or cover art in Home, Search, Library, and Now Playing opens a context menu with **Copy YouTube Music Link**, **Share**, **Play Next**, and **Go to Artist**.
- [ ] **Haptic Feedback Polish**: Subtle tactile feedback on Play/Pause, Like, EQ preset changes, and lyric tap-to-seek.
- [ ] **Storage Breakdown in Settings**: Display separate disk usage for stream cache vs. offline downloaded tracks, with independent clear buttons.
- [ ] **Playback Speed Control (`0.75x – 1.5x`)**: Quick speed toggle in Now Playing.
- [ ] **AirPlay / Audio Output Route Picker**: Native `AVRoutePickerView` button in Now Playing for instant AirPods / speaker switching.
- [ ] **CarPlay Support** *(Low Priority)*: Native CarPlay interface for Recent, Liked Songs, and Queue controls.
