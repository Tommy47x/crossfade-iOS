import SwiftUI

// Full-screen Immersive Lyrics stage inspired by our Crossfade v0.7.5 PC redesign:
// - Stable, non-jittering NOW PLAYING glass pill anchored independently of pulse dot
// - Generous vertical line spacing + frosted translation/romanization pill (zero overlap)
// - Word-timed karaoke glow when Unison TTML/LRC word timings are present
// - Tap any synced lyric line to seek directly
// - Floating liquid-glass control dock at the bottom
struct ImmersiveLyricsView: View {
    var onMinimize: (() -> Void)? = nil

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    private var activeIndex: Int? {
        player.activeLyricIndex(at: player.currentTime)
    }

    var body: some View {
        VStack(spacing: 0) {
            topStageHeader
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 10)

            lyricsStageBody

            floatingGlassDock
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
    }

    // MARK: - Stable Stage Header

    private var topStageHeader: some View {
        HStack(spacing: 10) {
            Button {
                if let onMinimize {
                    onMinimize()
                } else {
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .glassSurface(cornerRadius: 18)
            }

            if let track = player.currentTrack {
                ArtworkImageView(url: track.highResArtworkURL, size: 46, cornerRadius: 12)
                    .shadow(color: library.accent.primary.opacity(0.35), radius: 10)

                VStack(alignment: .leading, spacing: 2) {
                    // Fixed-anchor NOW PLAYING badge (dot pulse never shifts label text!)
                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(library.accent.primary.opacity(player.isPlaying ? 0.35 : 0.1))
                                .frame(width: 12, height: 12)
                                .scaleEffect(player.isPlaying ? 1.15 : 0.85)
                            Circle()
                                .fill(library.accent.primary)
                                .frame(width: 6, height: 6)
                        }
                        .frame(width: 14, height: 14)

                        Text("NOW PLAYING")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .tracking(1.1)
                            .foregroundColor(library.accent.primary)
                    }

                    Text(track.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Text(track.artist)
                        .font(.system(size: 12))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button {
                player.showImmersiveLyrics = false
            } label: {
                Image(systemName: "pip.exit")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .glassSurface(cornerRadius: 19)
            }
        }
    }

    // MARK: - Synced Lyric Lines with Overlap-Proof Spacing

    @ViewBuilder
    private var lyricsStageBody: some View {
        if player.isLoadingLyrics {
            VStack(spacing: 14) {
                Spacer()
                ProgressView()
                    .scaleEffect(1.2)
                    .tint(library.accent.primary)
                Text("Fetching synced lyrics…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                Spacer()
            }
        } else if let payload = player.lyrics, !payload.none, !payload.lines.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if !payload.source.isEmpty {
                            HStack(spacing: 8) {
                                Text(payload.synced ? "SYNCED · \(payload.source.uppercased())" : payload.source.uppercased())
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .glassSurface(cornerRadius: 10)
                                    .foregroundColor(CrossfadeTheme.textSecondary)

                                if library.lyricsTranslationEnabled && payload.translationState == "done" {
                                    Text("TRANSLATED (\(payload.translationLang.uppercased()))")
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(library.accent.primary.opacity(0.20))
                                        .foregroundColor(library.accent.primary)
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.top, 8)
                        }

                        ForEach(payload.lines) { line in
                            let isActive = (activeIndex == line.index)
                            let isPast = (activeIndex != nil && line.index < (activeIndex ?? 0))

                            lyricLineCard(
                                line: line,
                                isSynced: payload.synced,
                                isActive: isActive,
                                isPast: isPast
                            )
                            .id(line.index)
                        }

                        Spacer(minLength: 120)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                }
                .onChange(of: activeIndex) { newIdx in
                    guard let idx = newIdx else { return }
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) {
                        proxy.scrollTo(idx, anchor: .center)
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 38))
                    .foregroundColor(CrossfadeTheme.textMuted)
                Text("No lyrics available for this track")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
                Button("Retry Lookup") {
                    player.loadLyricsForCurrentTrack()
                }
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .glassSurface(cornerRadius: 14)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func lyricLineCard(
        line: LyricLine,
        isSynced: Bool,
        isActive: Bool,
        isPast: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if isActive, let words = line.words, !words.isEmpty {
                wordTimedText(words: words)
            } else {
                Text(line.text)
                    .font(.system(size: isActive ? 25 : 20, weight: isActive ? .heavy : .semibold, design: .rounded))
                    .foregroundColor(
                        isActive
                            ? .white
                            : (isPast ? Color.white.opacity(0.32) : Color.white.opacity(0.50))
                    )
                    .shadow(
                        color: isActive ? library.accent.primary.opacity(0.50) : .clear,
                        radius: 12
                    )
            }

            if library.lyricsTranslationEnabled {
                let roman = (line.roman ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let trans = (line.translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                if !roman.isEmpty || !trans.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        if !roman.isEmpty {
                            Text(roman)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .italic()
                                .foregroundColor(
                                    isActive ? library.accent.primary.opacity(0.95) : Color.white.opacity(0.36)
                                )
                        }
                        if !trans.isEmpty {
                            Text(trans)
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(
                                    isActive ? Color.white.opacity(0.88) : Color.white.opacity(0.40)
                                )
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.white.opacity(isActive ? 0.10 : 0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                isActive ? library.accent.primary.opacity(0.35) : Color.white.opacity(0.06),
                                lineWidth: 0.8
                            )
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSynced {
                player.seek(to: line.startTimeSec)
            }
        }
    }

    private func wordTimedText(words: [LyricWord]) -> Text {
        let nowMs = Int(player.currentTime * 1000.0)
        var combined = Text("")
        for word in words {
            let sung = nowMs >= word.s
            let piece = Text(word.text)
                .font(.system(size: 25, weight: .heavy, design: .rounded))
                .foregroundColor(sung ? library.accent.primary : Color.white.opacity(0.65))
            combined = combined + piece
        }
        return combined
    }

    // MARK: - Floating Liquid-Glass Control Dock

    private var floatingGlassDock: some View {
        HStack(spacing: 22) {
            Button {
                library.lyricsTranslationEnabled.toggle()
                player.loadLyricsForCurrentTrack()
            } label: {
                Image(systemName: "character.bubble.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(library.lyricsTranslationEnabled ? library.accent.primary : .white.opacity(0.55))
            }

            Spacer()

            Button {
                player.playPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
            }

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 46))
                    .foregroundColor(library.accent.primary)
            }

            Button {
                player.playNext(manual: true)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
            }

            Spacer()

            Button {
                player.showImmersiveLyrics = false
            } label: {
                Image(systemName: "opticaldisc.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .glassSurface(cornerRadius: 24, highlightOpacity: 0.20)
    }
}
