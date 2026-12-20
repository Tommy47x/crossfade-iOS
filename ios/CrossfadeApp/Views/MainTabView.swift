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
                    .tag(0)
                    .toolbar(.hidden, for: .tabBar)

                SearchView()
                    .tag(1)
                    .toolbar(.hidden, for: .tabBar)

                LibraryView()
                    .tag(2)
                    .toolbar(.hidden, for: .tabBar)

                SettingsView()
                    .tag(3)
                    .toolbar(.hidden, for: .tabBar)
            }

            VStack(spacing: 10) {
                if player.currentTrack != nil {
                    MiniPlayerBar(progress: player.progress)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                LiquidGlassTabDock(selectedTab: $selectedTab)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: player.currentTrack?.id)
        }
        .sheet(isPresented: $player.showNowPlayingSheet) {
            NowPlayingView()
                .environmentObject(player)
                .environmentObject(library)
                .presentationDragIndicator(.visible)
        }
    }
}

// MARK: - Floating Liquid Glass Bottom Navigation Dock

private struct LiquidGlassTabDock: View {
    @Binding var selectedTab: Int
    @EnvironmentObject private var library: LibraryStore
    @Namespace private var activePillNamespace

    private struct TabItem: Identifiable {
        let id: Int
        let title: String
        let icon: String
        let activeIcon: String
    }

    private let items: [TabItem] = [
        TabItem(id: 0, title: "Home", icon: "house", activeIcon: "house.fill"),
        TabItem(id: 1, title: "Search", icon: "magnifyingglass", activeIcon: "magnifyingglass"),
        TabItem(id: 2, title: "Library", icon: "square.stack", activeIcon: "square.stack.fill"),
        TabItem(id: 3, title: "Settings", icon: "slider.horizontal.3", activeIcon: "slider.horizontal.3")
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                let isSelected = (selectedTab == item.id)
                Button {
                    guard selectedTab != item.id else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        selectedTab = item.id
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: isSelected ? item.activeIcon : item.icon)
                            .font(.system(size: 18, weight: isSelected ? .semibold : .medium))
                            .symbolRenderingMode(.hierarchical)

                        Text(item.title)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundColor(isSelected ? .white : Color.white.opacity(0.62))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 50)
                    .background {
                        if isSelected {
                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.18),
                                            library.accent.primary.opacity(0.16)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [
                                                    Color.white.opacity(0.32),
                                                    Color.white.opacity(0.08)
                                                ],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            ),
                                            lineWidth: 0.8
                                        )
                                )
                                .matchedGeometryEffect(id: "activeTabCapsule", in: activePillNamespace)
                        }
                    }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(5)
        .background(
            Capsule(style: .continuous)
                .fill(CrossfadeTheme.glassDockTint)
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.34),
                            Color.white.opacity(0.10),
                            Color.white.opacity(0.05)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(0.48), radius: 18, x: 0, y: 10)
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
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 0) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            library.toggleLike(track)
                        } label: {
                            Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(
                                    library.isLiked(track) ? accentPrimary : .white.opacity(0.78)
                                )
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(library.isLiked(track) ? "Unlike \(track.title)" : "Like \(track.title)")

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.playNext(manual: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white.opacity(0.88))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Next track")
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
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
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .glassSurface(cornerRadius: 20, highlightOpacity: 0.20)
            .shadow(color: .black.opacity(0.42), radius: 14, x: 0, y: 8)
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
