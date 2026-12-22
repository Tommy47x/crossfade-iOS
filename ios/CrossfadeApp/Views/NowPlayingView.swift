import SwiftUI
import UIKit

struct NowPlayingView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var paletteStore = ArtworkPaletteExtractor.shared
    @ObservedObject private var eq = EQEngine.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showQueueSheet = false
    @State private var showSleepSheet = false
    @State private var showEQSheet = false
    @State private var showLyrics = false
    @State private var showArtistSheet = false

    private var accentPrimary: Color {
        if library.dynamicArtworkColors, let p = paletteStore.currentPalette {
            return p.primary
        }
        return library.accent.primary
    }

    private var accentSecondary: Color {
        if library.dynamicArtworkColors, let p = paletteStore.currentPalette {
            return p.secondary
        }
        return library.accent.secondary
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                blurredArtworkBackdrop(size: geo.size)
                    .ignoresSafeArea()

                standardPlayerStage(size: geo.size, bottomInset: geo.safeAreaInsets.bottom)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .animation(.easeInOut(duration: 0.4), value: accentPrimary)
        .sheet(isPresented: $showQueueSheet) {
            QueueSheetView()
                .environmentObject(player)
                .environmentObject(library)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showEQSheet) {
            EqualizerSheetView()
                .environmentObject(library)
        }
        .sheet(isPresented: $showArtistSheet) {
            if let track = player.currentTrack, !track.artist.isEmpty {
                NavigationStack {
                    ArtistSheetLoaderView(
                        artistId: track.artistId,
                        artistName: track.artist,
                        trackTitle: track.title
                    )
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showArtistSheet = false }
                                .foregroundColor(accentPrimary)
                        }
                    }
                }
                .environmentObject(player)
                .environmentObject(library)
            }
        }
        .confirmationDialog("Sleep Timer", isPresented: $showSleepSheet, titleVisibility: .visible) {
            ForEach(SleepTimerChoice.allCases) { option in
                Button(option.rawValue) {
                    player.setSleepTimer(option)
                }
            }
        }
    }

    private func blurredArtworkBackdrop(size: CGSize) -> some View {
        let baseBg = CrossfadeTheme.background(for: library.backgroundTheme)
        return ZStack {
            baseBg

            if library.backgroundTheme != .pureBlackOLED,
               let artURL = player.currentTrack?.highResArtworkURL {
                ArtworkImageView(url: artURL, size: max(size.width, size.height), cornerRadius: 0)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .blur(radius: 60)
                    .scaleEffect(1.18)
                    .opacity(0.45)
            }

            if library.dynamicArtworkColors && library.backgroundTheme != .pureBlackOLED {
                RadialGradient(
                    colors: [accentPrimary.opacity(0.24), Color.clear],
                    center: .top,
                    startRadius: 20,
                    endRadius: size.height * 0.65
                )
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(library.backgroundTheme == .pureBlackOLED ? 0.92 : 0.38),
                    baseBg.opacity(0.95)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .drawingGroup()
        .ignoresSafeArea()
    }

    private func standardPlayerStage(size: CGSize, bottomInset: CGFloat) -> some View {
        let artSize = min(max(min(size.width - 52, size.height * 0.36), 164), 316)
        let headerTitle = player.isCrossfading ? "Crossfading" : (showLyrics ? "Synced Lyrics" : "Now Playing")
        let headerSubtitle: String = {
            if player.queue.count > 1 && player.currentIndex >= 0 {
                return "Track \(player.currentIndex + 1) of \(player.queue.count)"
            }
            return player.queue.count == 1 ? "Single track" : "Queue ready"
        }()

        return VStack(spacing: 14) {
            // Top bar (matte tonal controls; glass reserved for bottom action dock)
            HStack(spacing: 8) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(0.08))
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.85)
                        )
                        .contentShape(Circle())
                }
                .accessibilityLabel("Close Now Playing")

                Spacer(minLength: 4)

                VStack(spacing: 1) {
                    Text(headerTitle)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.95))
                        .lineLimit(1)
                    Text(headerSubtitle)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    Button {
                        showEQSheet = true
                    } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(eq.isEnabled && eq.preset != .flat ? accentPrimary : .white)
                            .frame(width: 44, height: 44)
                            .background(
                                Circle()
                                    .fill(Color.white.opacity(0.08))
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        eq.isEnabled && eq.preset != .flat
                                            ? accentPrimary.opacity(0.45)
                                            : Color.white.opacity(0.12),
                                        lineWidth: 0.85
                                    )
                            )
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("Open Equalizer")

                    Button {
                        showSleepSheet = true
                    } label: {
                        Image(systemName: player.sleepTimerChoice != .off ? "moon.stars.fill" : "moon.stars")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(player.sleepTimerChoice != .off ? accentPrimary : .white)
                            .frame(width: 44, height: 44)
                            .background(
                                Circle()
                                    .fill(Color.white.opacity(0.08))
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        player.sleepTimerChoice != .off
                                            ? accentPrimary.opacity(0.45)
                                            : Color.white.opacity(0.12),
                                        lineWidth: 0.85
                                    )
                            )
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("Sleep Timer")
                }
            }
            .padding(.top, 12)

            if let rem = player.sleepTimerRemainingSec {
                Text("Sleep timer: \(formatSec(Double(rem)))")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(Color.white.opacity(0.08))
                    )
                    .overlay(
                        Capsule().strokeBorder(accentPrimary.opacity(0.32), lineWidth: 0.8)
                    )
                    .foregroundColor(accentPrimary)
            } else if player.sleepTimerChoice == .endOfTrack {
                Text("Stopping at end of track")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(Color.white.opacity(0.08))
                    )
                    .overlay(
                        Capsule().strokeBorder(accentPrimary.opacity(0.32), lineWidth: 0.8)
                    )
                    .foregroundColor(accentPrimary)
            }

            if let track = player.currentTrack {
                if showLyrics {
                    // Compact header + on-demand synced Lyrics stage
                    HStack(alignment: .center, spacing: 12) {
                        Button {
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                showLyrics = false
                            }
                        } label: {
                            ArtworkImageView(
                                url: track.highResArtworkURL,
                                size: 46,
                                cornerRadius: 10
                            )
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                                .lineLimit(1)

                            artistButton(for: track, font: .system(size: 13, weight: .medium))
                        }

                        Spacer(minLength: 4)

                        trackActionButtons(for: track)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))

                    LyricsView(
                        track: track,
                        accentPrimary: accentPrimary,
                        accentSecondary: accentSecondary
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                } else {
                    Spacer(minLength: 4)

                    ArtworkImageView(
                        url: track.highResArtworkURL,
                        size: artSize,
                        cornerRadius: 24
                    )
                    .shadow(color: accentPrimary.opacity(0.32), radius: 24, x: 0, y: 12)
                    .scaleEffect(player.isPlaying ? 1.0 : 0.94)
                    .animation(.spring(response: 0.4, dampingFraction: 0.75), value: player.isPlaying)
                    .contextMenu {
                        if let url = URL(string: "https://music.youtube.com/watch?v=\(track.id)"), !track.id.isEmpty {
                            Button {
                                UIPasteboard.general.string = url.absoluteString
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Label("Copy Link", systemImage: "doc.on.doc")
                            }

                            ShareLink(item: url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    // Track info + Offline Download / Like buttons
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.title)
                                .font(.system(size: 21, weight: .heavy, design: .rounded))
                                .foregroundColor(.white)
                                .lineLimit(1)

                            artistButton(for: track, font: .system(size: 15, weight: .medium))
                        }

                        Spacer()

                        trackActionButtons(for: track)
                    }
                }

                if let err = player.playbackError ?? library.downloadError {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))

                        Text(err)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if player.playbackError != nil {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.retryCurrentTrack()
                            } label: {
                                Text("Retry")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.white.opacity(0.14))
                                    )
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Retry playback")

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.playNext(manual: true)
                            } label: {
                                Text("Skip")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(accentPrimary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(accentPrimary.opacity(0.16))
                                    )
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Skip to next track")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(red: 0.35, green: 0.08, blue: 0.10).opacity(0.75))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color(red: 1.0, green: 0.45, blue: 0.45).opacity(0.35), lineWidth: 0.9)
                    )
                }

                NowPlayingTimelineView(
                    progress: player.progress,
                    accentColor: accentPrimary,
                    crossfadeSeconds: library.crossfadeSeconds,
                    onSeek: { target in
                        player.seek(to: target)
                    }
                )

                // Main transport dock
                HStack(spacing: 12) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.isShuffleEnabled.toggle()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(player.isShuffleEnabled ? accentPrimary : .white.opacity(0.68))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(player.isShuffleEnabled ? "Disable shuffle" : "Enable shuffle")

                    Spacer(minLength: 2)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.playPrevious()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 52, height: 52)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Previous track")

                    Spacer(minLength: 2)

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.togglePlayPause()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [accentPrimary, accentSecondary],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 70, height: 70)
                                .shadow(color: accentPrimary.opacity(0.45), radius: 14, x: 0, y: 6)

                            if player.isBuffering {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 27, weight: .black))
                                    .foregroundColor(.black)
                            }
                        }
                    }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                    Spacer(minLength: 2)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.playNext(manual: true)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 52, height: 52)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Next track")

                    Spacer(minLength: 2)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        switch player.repeatMode {
                        case .off: player.repeatMode = .all
                        case .all: player.repeatMode = .one
                        case .one: player.repeatMode = .off
                        }
                    } label: {
                        Image(systemName: player.repeatMode.iconName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(player.repeatMode != .off ? accentPrimary : .white.opacity(0.68))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Repeat mode")
                }

                // Single consolidated glass quick-action dock (sole glass surface on NowPlayingView)
                HStack(spacing: 4) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                            showLyrics.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                            Text("Lyrics")
                                .font(.system(size: 13, weight: .bold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(showLyrics ? accentPrimary.opacity(0.20) : Color.clear)
                        )
                        .foregroundColor(showLyrics ? accentPrimary : .white)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(showLyrics ? "Hide lyrics" : "Show lyrics")

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.startRadio(from: track)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                            Text("Radio")
                                .font(.system(size: 13, weight: .bold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundColor(.white)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Start radio from current track")

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showQueueSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "list.bullet")
                            Text("Queue (\(player.queue.count))")
                                .font(.system(size: 13, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundColor(.white)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Open queue with \(player.queue.count) tracks")
                }
                .padding(4)
                .glassSurface(cornerRadius: 18, highlightOpacity: 0.16)
                .padding(.bottom, max(16, bottomInset + 8))
            } else {
                Spacer(minLength: 4)
            }
        }
        .padding(.horizontal, 22)
    }

    @ViewBuilder
    private func artistButton(for track: Track, font: Font) -> some View {
        if !track.artist.isEmpty {
            Button {
                showArtistSheet = true
            } label: {
                HStack(spacing: 4) {
                    Text(track.artist)
                        .font(font)
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textMuted)
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func trackActionButtons(for track: Track) -> some View {
        HStack(spacing: 2) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if library.isDownloaded(track) {
                    library.removeDownload(track)
                } else {
                    Task { await library.downloadTrackOffline(track) }
                }
            } label: {
                Group {
                    if library.downloadingIds.contains(track.id) {
                        ProgressView()
                            .tint(accentPrimary)
                    } else {
                        Image(systemName: library.isDownloaded(track) ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 22))
                            .foregroundColor(library.isDownloaded(track) ? accentPrimary : .white.opacity(0.78))
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(library.isDownloaded(track) ? "Remove offline download" : "Download offline")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                library.toggleLike(track)
            } label: {
                Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                    .font(.system(size: 23))
                    .foregroundColor(library.isLiked(track) ? accentPrimary : .white.opacity(0.82))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(library.isLiked(track) ? "Unlike song" : "Like song")
        }
    }

    private func formatSec(_ sec: Double) -> String {
        guard sec.isFinite && sec > 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Isolated Timeline Scrubber (prevents NowPlayingView full-body redraws 4x/sec)

private struct NowPlayingTimelineView: View {
    @ObservedObject var progress: PlaybackProgressModel
    let accentColor: Color
    let crossfadeSeconds: Double
    let onSeek: (Double) -> Void

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0

    var body: some View {
        let sliderMax = max(1.0, progress.duration)
        VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: {
                        guard progress.duration > 0 else { return 0 }
                        let raw = isScrubbing ? scrubTime : progress.currentTime
                        return min(max(0, raw), sliderMax)
                    },
                    set: { newVal in
                        isScrubbing = true
                        scrubTime = newVal
                    }
                ),
                in: 0...sliderMax,
                onEditingChanged: { editing in
                    if !editing {
                        onSeek(scrubTime)
                        isScrubbing = false
                    }
                }
            )
            .tint(accentColor)
            .disabled(progress.duration <= 0)

            HStack {
                Text(formatSec(isScrubbing ? scrubTime : progress.currentTime))
                Spacer()
                if crossfadeSeconds > 0 {
                    Text("XFADE \(Int(crossfadeSeconds))s")
                        .foregroundColor(accentColor.opacity(0.85))
                }
                Spacer()
                Text(formatSec(progress.duration))
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundColor(CrossfadeTheme.textMuted)
        }
    }

    private func formatSec(_ sec: Double) -> String {
        guard sec.isFinite && sec > 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Up Next Queue Sheet

private struct ArtistSheetLoaderView: View {
    let artistId: String
    let artistName: String
    var trackTitle: String = ""

    @State private var resolvedId: String?
    @State private var isResolving = false

    var body: some View {
        Group {
            if let id = resolvedId ?? (artistId.isEmpty ? nil : artistId) {
                ArtistDetailView(browseId: id, initialName: artistName)
            } else if isResolving {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                    Text("Loading \(artistName)…")
                        .font(.system(size: 13))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CrossfadeTheme.bgDeep.ignoresSafeArea())
            } else {
                Text("Artist page unavailable")
                    .font(.system(size: 14))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(CrossfadeTheme.bgDeep.ignoresSafeArea())
            }
        }
        .task {
            guard artistId.isEmpty, resolvedId == nil else { return }
            isResolving = true
            defer { isResolving = false }
            let primaryArtist = artistName
                .components(separatedBy: CharacterSet(charactersIn: ",&•"))
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? artistName
            let query = primaryArtist.isEmpty ? artistName : primaryArtist
            let norm: (String) -> String = {
                $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let target = norm(query)
            if !trackTitle.isEmpty,
               let songRes = try? await CoreBridge.shared.searchAll(query: "\(query) \(trackTitle)", limit: 10),
               let matchedSong = songRes.songs.first(where: {
                   !$0.artistId.isEmpty && (norm($0.artist) == target || norm($0.artist).contains(target))
               }) {
                resolvedId = matchedSong.artistId
                return
            }
            if let res = try? await CoreBridge.shared.searchAll(query: query, limit: 15) {
                if let top = res.top, top.kind == "artist", !top.id.isEmpty,
                   (norm(top.title) == target || norm(top.title).contains(target) || target.contains(norm(top.title))) {
                    resolvedId = top.id
                } else if let exact = res.artists.first(where: { !$0.browseId.isEmpty && norm($0.name) == target }) {
                    resolvedId = exact.browseId
                } else if let partial = res.artists.first(where: {
                    !$0.browseId.isEmpty && (norm($0.name).contains(target) || target.contains(norm($0.name)))
                }) {
                    resolvedId = partial.browseId
                } else if let top = res.top, let aid = top.artistId, !aid.isEmpty,
                          let ta = top.artist, (norm(ta) == target || norm(ta).contains(target)) {
                    resolvedId = aid
                } else if let song = res.songs.first(where: {
                    !$0.artistId.isEmpty && (norm($0.artist) == target || norm($0.artist).contains(target))
                }) {
                    resolvedId = song.artistId
                } else if let top = res.top, top.kind == "artist", !top.id.isEmpty {
                    resolvedId = top.id
                }
            }
        }
    }
}

struct QueueSheetView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var showEarlierTracks = false

    private var upcomingIndices: Range<Int> {
        guard player.currentIndex >= 0, player.currentIndex + 1 < player.queue.count else {
            return 0..<0
        }
        return (player.currentIndex + 1)..<player.queue.count
    }

    private var earlierIndices: Range<Int> {
        guard player.currentIndex > 0, player.currentIndex < player.queue.count else {
            return 0..<0
        }
        return 0..<player.currentIndex
    }

    private var remainingSeconds: Double {
        upcomingIndices.reduce(0.0) { total, idx in
            let track = player.queue[idx]
            if track.durationSec > 0 {
                return total + Double(track.durationSec)
            }
            return total + (library.knownDuration(for: track.id) ?? 0)
        }
    }

    private var formattedRemaining: String {
        let total = Int(remainingSeconds)
        guard total >= 60 else { return "" }
        if total >= 3600 {
            let h = total / 3600
            let m = (total % 3600) / 60
            return m > 0 ? "\(h)h \(m)m" : "\(h)h"
        }
        return "\(total / 60) min"
    }

    private var repeatLabel: String {
        switch player.repeatMode {
        case .off: return "Repeat"
        case .all: return "All"
        case .one: return "One"
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

                if player.queue.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundColor(CrossfadeTheme.textMuted)
                        Text("Your queue is empty")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(CrossfadeTheme.textPrimary)
                        Text("Start playing a song or radio station to fill Up Next.")
                            .font(.system(size: 13))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button("Close") {
                            dismiss()
                        }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(
                            Capsule().fill(Color.white.opacity(0.10))
                        )
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if let current = player.currentTrack {
                                nowPlayingSection(current)
                                    .padding(.bottom, 8)
                            }

                            queueControlsBar
                                .padding(.bottom, 8)

                            upNextHeader

                            if upcomingIndices.isEmpty {
                                upNextEmptyCard
                            } else {
                                ForEach(Array(upcomingIndices), id: \.self) { idx in
                                    let track = player.queue[idx]
                                    TrackRowView(
                                        track: track,
                                        onRemove: {
                                            withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                                                player.removeFromQueue(at: idx)
                                            }
                                        },
                                        onTap: {
                                            player.jumpToQueueIndex(idx)
                                        }
                                    )
                                }
                            }

                            if !earlierIndices.isEmpty {
                                earlierHeader
                                    .padding(.top, 8)

                                if showEarlierTracks {
                                    ForEach(Array(earlierIndices), id: \.self) { idx in
                                        let track = player.queue[idx]
                                        TrackRowView(
                                            track: track,
                                            onRemove: {
                                                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                                                    player.removeFromQueue(at: idx)
                                                }
                                            },
                                            onTap: {
                                                player.jumpToQueueIndex(idx)
                                            }
                                        )
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 28)
                    }
                }
            }
            .navigationTitle("Queue (\(player.queue.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func nowPlayingSection(_ current: Track) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Now Playing")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Spacer()
                if library.crossfadeSeconds > 0 {
                    Text("Crossfade \(Int(library.crossfadeSeconds))s")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(library.accent.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(library.accent.primary.opacity(0.14))
                        )
                }
            }

            HStack(spacing: 12) {
                ArtworkImageView(
                    url: current.highResArtworkURL,
                    size: 56,
                    cornerRadius: 12
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: player.isBuffering ? "antenna.radiowaves.left.and.right" : (player.isPlaying ? "waveform" : "pause.fill"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(library.accent.primary)
                        Text(player.isBuffering ? "Buffering" : (player.isPlaying ? "Playing" : "Paused"))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(library.accent.primary)
                    }

                    Text(current.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    let subtitle = [current.artist, current.formattedDuration]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.togglePlayPause()
                    } label: {
                        Group {
                            if player.isBuffering {
                                ProgressView()
                                    .tint(.black)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.black)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(library.accent.primary))
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause current track" : "Play current track")

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.playNext(manual: true)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Skip to next track")
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(library.accent.primary.opacity(0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(library.accent.primary.opacity(0.30), lineWidth: 0.9)
            )
        }
    }

    private var queueControlsBar: some View {
        HStack(spacing: 8) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.isShuffleEnabled.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Shuffle")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(player.isShuffleEnabled ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    Capsule()
                        .fill(player.isShuffleEnabled ? library.accent.primary : Color.white.opacity(0.07))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(player.isShuffleEnabled ? Color.clear : Color.white.opacity(0.11), lineWidth: 0.85)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isShuffleEnabled ? "Disable shuffle" : "Enable shuffle")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                switch player.repeatMode {
                case .off: player.repeatMode = .all
                case .all: player.repeatMode = .one
                case .one: player.repeatMode = .off
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: player.repeatMode.iconName)
                        .font(.system(size: 13, weight: .semibold))
                    Text(repeatLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(player.repeatMode != .off ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    Capsule()
                        .fill(player.repeatMode != .off ? library.accent.primary : Color.white.opacity(0.07))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(player.repeatMode != .off ? Color.clear : Color.white.opacity(0.11), lineWidth: 0.85)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cycle repeat mode")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.extendQueueFromCurrentTrack()
            } label: {
                HStack(spacing: 6) {
                    if player.isFetchingRadio {
                        ProgressView()
                            .scaleEffect(0.75)
                            .tint(.white)
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text("+ Radio")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    Capsule()
                        .fill(Color.white.opacity(0.07))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.85)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(player.isFetchingRadio || player.currentTrack == nil)
            .accessibilityLabel("Add related radio tracks to queue")
        }
    }

    private var upNextHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Up Next")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                let countLabel = upcomingIndices.count == 1 ? "1 song" : "\(upcomingIndices.count) songs"
                let meta = formattedRemaining.isEmpty ? countLabel : "\(countLabel) · \(formattedRemaining)"
                Text(meta)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }

            Spacer()

            if !upcomingIndices.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                        player.clearUpcomingQueue()
                    }
                } label: {
                    Text("Clear")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.red.opacity(0.9))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear upcoming queue")
            }
        }
    }

    private var upNextEmptyCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.badge.plus")
                .font(.system(size: 24, weight: .medium))
                .foregroundColor(CrossfadeTheme.textMuted)
            Text("No upcoming tracks")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Text("Pull in similar tracks from Radio to keep listening without interruption.")
                .font(.system(size: 12.5))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.extendQueueFromCurrentTrack()
            } label: {
                HStack(spacing: 6) {
                    if player.isFetchingRadio {
                        ProgressView()
                            .scaleEffect(0.75)
                            .tint(.black)
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .bold))
                    }
                    Text("Add Radio Tracks")
                        .font(.system(size: 13.5, weight: .bold))
                }
                .foregroundColor(.black)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(Capsule().fill(library.accent.primary))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(player.isFetchingRadio || player.currentTrack == nil)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .cardSurface(cornerRadius: 16)
    }

    private var earlierHeader: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                    showEarlierTracks.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Earlier in Queue (\(earlierIndices.count))")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(CrossfadeTheme.textMuted)
                        .rotationEffect(.degrees(showEarlierTracks ? 90 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showEarlierTracks ? "Collapse earlier tracks" : "Expand earlier tracks")

            Spacer()

            if showEarlierTracks {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                        player.clearEarlierQueue()
                    }
                } label: {
                    Text("Clear")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.red.opacity(0.9))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear earlier queue history")
            }
        }
    }
}
