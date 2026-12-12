import SwiftUI
import UIKit

struct MainTabView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var selectedTab: Int = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                HomeView()
                    .tabItem {
                        Label("Home", systemImage: "sparkles")
                    }
                    .tag(0)

                SearchView()
                    .tabItem {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                    .tag(1)

                LibraryView()
                    .tabItem {
                        Label("Library", systemImage: "square.stack.fill")
                    }
                    .tag(2)

                SettingsView()
                    .tabItem {
                        Label("Settings", systemImage: "slider.horizontal.3")
                    }
                    .tag(3)
            }

            if player.currentTrack != nil {
                MiniPlayerBar(progress: player.progress)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 56)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $player.showNowPlayingSheet) {
            NowPlayingView()
                .environmentObject(player)
                .environmentObject(library)
                .presentationDragIndicator(.visible)
        }
    }
}

// MARK: - Floating Liquid-Glass MiniPlayer with Swipe Next/Prev & Dynamic Palette

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var progress: PlaybackProgressModel
    @ObservedObject private var paletteStore = ArtworkPaletteExtractor.shared

    @State private var dragOffsetX: CGFloat = 0

    private var progressFraction: Double {
        guard progress.duration > 0 else { return 0 }
        return min(1.0, max(0.0, progress.currentTime / progress.duration))
    }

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
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkImageView(url: track.highResArtworkURL, size: 44, cornerRadius: 10)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(track.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)

                            if player.isCrossfading {
                                Text("XFADE")
                                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(accentPrimary.opacity(0.25))
                                    .foregroundColor(accentPrimary)
                                    .clipShape(Capsule())
                            }
                        }

                        Text(track.artist)
                            .font(.system(size: 12))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button {
                        library.toggleLike(track)
                    } label: {
                        Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(
                                library.isLiked(track) ? accentPrimary : .white.opacity(0.75)
                            )
                            .frame(width: 34, height: 34)
                    }

                    Button {
                        player.togglePlayPause()
                    } label: {
                        ZStack {
                            if player.isBuffering {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(.white)
                            }
                        }
                        .frame(width: 36, height: 36)
                    }

                    Button {
                        player.playNext(manual: true)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 32, height: 34)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .offset(x: dragOffsetX * 0.35)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [accentPrimary, accentSecondary],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: geo.size.width * progressFraction)
                    }
                }
                .frame(height: 2.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .glassSurface(cornerRadius: 18, highlightOpacity: 0.18)
            .shadow(color: .black.opacity(0.45), radius: 14, x: 0, y: 8)
            .contentShape(Rectangle())
            .onTapGesture {
                player.showNowPlayingSheet = true
            }
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            dragOffsetX = max(-90, min(90, value.translation.width))
                        }
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            dragOffsetX = 0
                        }
                        if dy < -45 && abs(dy) > abs(dx) {
                            player.showNowPlayingSheet = true
                        } else if dx < -55 {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.playNext(manual: true)
                        } else if dx > 55 {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.playPrevious()
                        }
                    }
            )
            .animation(.easeInOut(duration: 0.35), value: accentPrimary)
        }
    }
}
