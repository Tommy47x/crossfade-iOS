# Crossfade iOS — Future TODOs

## Lyrics Enhancements (Next Iteration)
- [x] **Parenthesized lyrics as secondary / background vocals**: Treat trailing or standalone parenthesized phrases `(...)` from LRC / plain / LRCLIB / SimpMusic providers (e.g., *Summer Bummer* — Lana Del Rey) as `bg_text` / `bg_words` rendered in the smaller secondary vocal style underneath the main line (not just TTML `ttm:role="x-bg"`).
- [x] **Duet / Multi-singer alignment (`v1` / `v2`)**: When lyrics include voice/agent prefixes like `v1:` and `v2:` (e.g., dual-vocal tracks by The Weeknd where every line is tagged `v1` / `v2`), parse the voice identifier (`agent` / `v1` / `v2`), strip the raw `v1`/`v2` prefix from visible text (or keep clean attribution), and align `v1` lines on the **left** and `v2` lines on the **right** (Apple Music / Metrolist duet style).

## Planned Features (v2.3+)
- [ ] **Strict Lyrics Matching (SimpMusic / LRCLIB)**: Validate track duration and artist name before accepting crowd-sourced/title-matched lyrics so wrong songs (e.g. *Wild for the Night*) fall through cleanly to the next provider.
- [ ] **Multi-Band Equalizer (EQ) & Presets**: Add *Bass Boost, Vocal, Rock, Flat* presets and custom frequency bands via `AVAudioEngine` / `AVAudioUnitEQ`.
- [ ] **Local Playlists & Import/Export**: Create and edit local playlists in Library, add tracks via "Add to Playlist" from Now Playing / rows, and support local JSON/M3U backup export/import.
- [ ] **Interactive Live Activity / Dynamic Island**: Display current track artwork, real-time progress bar, and Play/Pause controls on the Lock Screen and Dynamic Island.
- [ ] **Wi-Fi Auto-Download for Liked Songs**: Optional Settings toggle to automatically cache/download newly liked tracks offline when connected to Wi-Fi.
- [ ] **Lyrics UX Polish**: Faster "Jump to Current Lyric" button when manually scrolling plus customizable lyrics font size in Settings.
