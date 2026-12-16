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

                standardPlayerStage(width: geo.size.width)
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
        .ignoresSafeArea()
    }

    private func standardPlayerStage(width: CGFloat) -> some View {
        let artSize = min(max(width - 68, 180), 310)
        return VStack(spacing: 18) {
            // Top bar
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .glassSurface(cornerRadius: 20)
                }

                Spacer()

                HStack(spacing: 6) {
                    Circle()
                        .fill(accentPrimary)
                        .frame(width: 6, height: 6)
                    Text(player.isCrossfading ? "CROSSFADING" : (showLyrics ? "LYRICS" : "NOW PLAYING"))
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(1.1)
                        .foregroundColor(.white.opacity(0.9))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassSurface(cornerRadius: 16)

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        showEQSheet = true
                    } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(eq.isEnabled && eq.preset != .flat ? accentPrimary : .white)
                            .frame(width: 40, height: 40)
                            .glassSurface(cornerRadius: 20)
                    }

                    Button {
                        showSleepSheet = true
                    } label: {
                        Image(systemName: player.sleepTimerChoice != .off ? "moon.stars.fill" : "moon.stars")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(player.sleepTimerChoice != .off ? accentPrimary : .white)
                            .frame(width: 40, height: 40)
                            .glassSurface(cornerRadius: 20)
                    }
                }
            }
            .padding(.top, 14)

            if let rem = player.sleepTimerRemainingSec {
                Text("Sleep timer: \(formatSec(Double(rem)))")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .glassSurface(cornerRadius: 10)
                    .foregroundColor(accentPrimary)
            } else if player.sleepTimerChoice == .endOfTrack {
                Text("Stopping at end of track")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .glassSurface(cornerRadius: 10)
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
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.red.opacity(0.9))
                        .lineLimit(2)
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
                HStack(spacing: 26) {
                    Button {
                        player.isShuffleEnabled.toggle()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(player.isShuffleEnabled ? accentPrimary : .white.opacity(0.6))
                    }

                    Button {
                        player.playPrevious()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(.white)
                    }

                    Button {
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

                    Button {
                        player.playNext(manual: true)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(.white)
                    }

                    Button {
                        switch player.repeatMode {
                        case .off: player.repeatMode = .all
                        case .all: player.repeatMode = .one
                        case .one: player.repeatMode = .off
                        }
                    } label: {
                        Image(systemName: player.repeatMode.iconName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(player.repeatMode != .off ? accentPrimary : .white.opacity(0.6))
                    }
                }

                // Bottom quick actions: Lyrics, Radio & Up Next Queue
                HStack(spacing: 10) {
                    Button {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                            showLyrics.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                            Text("Lyrics")
                                .font(.system(size: 14, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .glassSurface(cornerRadius: 16, highlightOpacity: showLyrics ? 0.32 : 0.14)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(
                                    showLyrics ? accentPrimary.opacity(0.7) : Color.clear,
                                    lineWidth: 1.2
                                )
                        )
                        .foregroundColor(showLyrics ? accentPrimary : .white)
                    }

                    Button {
                        player.startRadio(from: track)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                            Text("Radio")
                                .font(.system(size: 14, weight: .bold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .glassSurface(cornerRadius: 16, highlightOpacity: 0.20)
                        .foregroundColor(.white)
                    }

                    Button {
                        showQueueSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "list.bullet")
                            Text("Queue (\(player.queue.count))")
                                .font(.system(size: 14, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                        .glassSurface(cornerRadius: 16)
                        .foregroundColor(.white)
                    }
                }
                .padding(.bottom, 6)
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
        Button {
            if library.isDownloaded(track) {
                library.removeDownload(track)
            } else {
                Task { await library.downloadTrackOffline(track) }
            }
        } label: {
            if library.downloadingIds.contains(track.id) {
                ProgressView()
                    .tint(accentPrimary)
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: library.isDownloaded(track) ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 22))
                    .foregroundColor(library.isDownloaded(track) ? accentPrimary : .white.opacity(0.75))
            }
        }

        Button {
            library.toggleLike(track)
        } label: {
            Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                .font(.system(size: 23))
                .foregroundColor(library.isLiked(track) ? accentPrimary : .white.opacity(0.8))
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

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { idx, track in
                            HStack {
                                TrackRowView(track: track, indexNumber: idx + 1) {
                                    player.play(track: track, in: player.queue)
                                }
                                if idx != player.currentIndex {
                                    Button {
                                        player.removeFromQueue(at: idx)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(CrossfadeTheme.textMuted)
                                            .frame(width: 28, height: 28)
                                    }
                                }
                            }
                        }
                    }
                    .padding(14)
                }
            }
            .navigationTitle("Up Next (\(player.queue.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
