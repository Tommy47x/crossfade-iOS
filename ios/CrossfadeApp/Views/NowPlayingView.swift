import SwiftUI
import UIKit

struct NowPlayingView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0
    @State private var showQueueSheet = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                blurredArtworkBackdrop(size: geo.size)

                Group {
                    if player.showImmersiveLyrics {
                        ImmersiveLyricsView(onMinimize: { dismiss() })
                            .transition(.opacity)
                    } else {
                        standardPlayerStage(width: geo.size.width)
                            .transition(.opacity)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .animation(.easeInOut(duration: 0.22), value: player.showImmersiveLyrics)
        .sheet(isPresented: $showQueueSheet) {
            QueueSheetView()
                .environmentObject(player)
                .environmentObject(library)
        }
    }

    private func blurredArtworkBackdrop(size: CGSize) -> some View {
        ZStack {
            CrossfadeTheme.bgDeep

            if let artURL = player.currentTrack?.highResArtworkURL {
                ArtworkImageView(url: artURL, size: max(size.width, size.height), cornerRadius: 0)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .blur(radius: 58)
                    .scaleEffect(1.18)
                    .opacity(0.45)
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(0.42),
                    CrossfadeTheme.bgDeep.opacity(0.90)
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
                        .fill(library.accent.primary)
                        .frame(width: 6, height: 6)
                    Text(player.isCrossfading ? "CROSSFADING" : "NOW PLAYING")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(1.1)
                        .foregroundColor(.white.opacity(0.9))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassSurface(cornerRadius: 16)

                Spacer()

                Button {
                    showQueueSheet = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .glassSurface(cornerRadius: 20)
                }
            }
            .padding(.top, 14)

            Spacer(minLength: 4)

            if let track = player.currentTrack {
                ArtworkImageView(
                    url: track.highResArtworkURL,
                    size: artSize,
                    cornerRadius: 24
                )
                .shadow(color: library.accent.primary.opacity(0.32), radius: 24, x: 0, y: 12)
                .scaleEffect(player.isPlaying ? 1.0 : 0.94)
                .animation(.spring(response: 0.4, dampingFraction: 0.75), value: player.isPlaying)

                Spacer(minLength: 4)

                // Track info + Like / Offline buttons
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title)
                            .font(.system(size: 21, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Text(track.artist)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        Task { await library.downloadTrackOffline(track) }
                    } label: {
                        Image(systemName: library.isDownloaded(track) ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 22))
                            .foregroundColor(library.isDownloaded(track) ? library.accent.primary : .white.opacity(0.75))
                    }

                    Button {
                        library.toggleLike(track)
                    } label: {
                        Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                            .font(.system(size: 23))
                            .foregroundColor(library.isLiked(track) ? library.accent.primary : .white.opacity(0.8))
                    }
                }

                if let err = player.playbackError {
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.red.opacity(0.9))
                        .lineLimit(2)
                }

                // Timeline Scrubber
                VStack(spacing: 6) {
                    let sliderMax = max(1.0, player.duration)
                    Slider(
                        value: Binding(
                            get: {
                                let raw = isScrubbing ? scrubTime : player.currentTime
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
                                player.seek(to: scrubTime)
                                isScrubbing = false
                            }
                        }
                    )
                    .tint(library.accent.primary)
                    .disabled(player.duration <= 0)

                    HStack {
                        Text(formatSec(isScrubbing ? scrubTime : player.currentTime))
                        Spacer()
                        if library.crossfadeSeconds > 0 {
                            Text("XFADE \(Int(library.crossfadeSeconds))s")
                                .foregroundColor(library.accent.primary.opacity(0.85))
                        }
                        Spacer()
                        Text(formatSec(player.duration))
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(CrossfadeTheme.textMuted)
                }

                // Main transport dock
                HStack(spacing: 26) {
                    Button {
                        player.isShuffleEnabled.toggle()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(player.isShuffleEnabled ? library.accent.primary : .white.opacity(0.6))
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
                                        colors: [library.accent.primary, library.accent.secondary],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 70, height: 70)
                                .shadow(color: library.accent.primary.opacity(0.45), radius: 14, x: 0, y: 6)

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
                            .foregroundColor(player.repeatMode != .off ? library.accent.primary : .white.opacity(0.6))
                    }
                }

                // Bottom quick actions: Immersive Lyrics & Radio
                HStack(spacing: 12) {
                    Button {
                        player.showImmersiveLyrics = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "quote.bubble.fill")
                            Text("Immersive Lyrics")
                                .font(.system(size: 14, weight: .bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .glassSurface(cornerRadius: 16, highlightOpacity: 0.22)
                        .foregroundColor(.white)
                    }

                    Button {
                        player.startRadio(from: track)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                            Text("Radio")
                                .font(.system(size: 14, weight: .bold))
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .glassSurface(cornerRadius: 16)
                        .foregroundColor(.white)
                    }
                }
                .padding(.bottom, 14)
            }
        }
        .padding(.horizontal, 22)
    }

    private func formatSec(_ sec: Double) -> String {
        guard sec.isFinite && sec > 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Up Next Queue Sheet

struct QueueSheetView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.bgDeep.ignoresSafeArea()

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
