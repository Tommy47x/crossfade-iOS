# Crossfade iOS — Future TODOs

## Lyrics Enhancements (Next Iteration)
- [x] **Parenthesized lyrics as secondary / background vocals**: Treat trailing or standalone parenthesized phrases `(...)` from LRC / plain / LRCLIB / SimpMusic providers (e.g., *Summer Bummer* — Lana Del Rey) as `bg_text` / `bg_words` rendered in the smaller secondary vocal style underneath the main line (not just TTML `ttm:role="x-bg"`).
- [x] **Duet / Multi-singer alignment (`v1` / `v2`)**: When lyrics include voice/agent prefixes like `v1:` and `v2:` (e.g., dual-vocal tracks by The Weeknd where every line is tagged `v1` / `v2`), parse the voice identifier (`agent` / `v1` / `v2`), strip the raw `v1`/`v2` prefix from visible text (or keep clean attribution), and align `v1` lines on the **left** and `v2` lines on the **right** (Apple Music / Metrolist duet style).
