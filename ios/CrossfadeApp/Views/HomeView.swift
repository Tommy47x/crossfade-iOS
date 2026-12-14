import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    @State private var tracks: [Track] = []
    @State private var continuation: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var showLoginSheet = false

    var body: some View {
        NavigationStack {
            ZStack {
                ambientBackdrop

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        headerHero

                        if !library.isAuthenticated {
                            guestAuthBanner
                        }

                        if !library.history.isEmpty {
                            recentQuickStrip
                        }

                        if tracks.count >= 6 {
                            quickPicksShelf
                        }

                        feedHeader
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    LazyVStack(spacing: 6) {
                        feedRows
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, player.currentTrack != nil ? 110 : 32)
                }
                .refreshable {
                    await loadHomeFeed(force: true)
                }
            }
            .navigationBarHidden(true)
            .task {
                if tracks.isEmpty {
                    await loadHomeFeed(force: false)
                }
            }
            .onChange(of: library.recentTracks.first?.id) { _, _ in
                Task { await loadHomeFeed(force: true) }
            }
            .sheet(isPresented: $showLoginSheet) {
                YouTubeLoginSheet {
                    library.refreshAuthState()
                    Task { await loadHomeFeed(force: true) }
                }
            }
        }
    }

    private var ambientBackdrop: some View {
        ZStack {
            CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()
            if library.backgroundTheme != .pureBlackOLED {
                RadialGradient(
                    colors: [
                        library.accent.primary.opacity(0.20),
                        library.accent.secondary.opacity(0.08),
                        Color.clear
                    ],
                    center: .topLeading,
                    startRadius: 10,
                    endRadius: 420
                )
                .ignoresSafeArea()
            }
        }
    }

    private var headerHero: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [library.accent.primary, library.accent.secondary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Text("Crossfade")
                        .font(.system(size: 28, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                }
                Text(library.isAuthenticated ? "Personalized YouTube Music Feed" : "Explore & Stream Ad-Free")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }

            Spacer()

            if !tracks.isEmpty {
                Button {
                    player.playAll(tracks, shuffled: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 13, weight: .bold))
                        Text("Mix")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        LinearGradient(
                            colors: [library.accent.primary, library.accent.secondary],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .foregroundColor(.black.opacity(0.9))
                    .clipShape(Capsule())
                }
            }
        }
        .padding(.top, 8)
    }

    private var guestAuthBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: 24))
                .foregroundColor(library.accent.primary)

            VStack(alignment: .leading, spacing: 2) {
                Text("Connect YouTube Music")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                Text("Unlock your personal mixes, playlists & likes.")
                    .font(.system(size: 12))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }

            Spacer()

            Button("Sign In") {
                showLoginSheet = true
            }
            .font(.system(size: 13, weight: .bold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(library.accent.primary.opacity(0.22))
            .foregroundColor(library.accent.primary)
            .clipShape(Capsule())
        }
        .padding(14)
        .glassSurface(cornerRadius: 16)
    }

    private var recentQuickStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Jump Back In")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(library.history.prefix(10))) { item in
                        Button {
                            player.play(track: item, in: Array(library.history.prefix(25)))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkImageView(url: item.highResArtworkURL, size: 96, cornerRadius: 12)
                                Text(item.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(item.artist)
                                    .font(.system(size: 11))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 96)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var quickPicksShelf: some View {
        let pickSlices = stride(from: 0, to: min(tracks.count, 9), by: 3).map {
            Array(tracks[$0..<min($0 + 3, min(tracks.count, 9))])
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Quick Picks")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Spacer()
                Button("Play All") {
                    player.playAll(Array(tracks.prefix(15)), shuffled: false)
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(library.accent.primary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(pickSlices.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 8) {
                            ForEach(group) { track in
                                Button {
                                    player.play(track: track, in: tracks)
                                } label: {
                                    HStack(spacing: 10) {
                                        ArtworkImageView(url: track.highResArtworkURL, size: 46, cornerRadius: 9)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                            Text(track.artist)
                                                .font(.system(size: 12))
                                                .foregroundColor(CrossfadeTheme.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(8)
                                    .frame(width: 268)
                                    .cardSurface(cornerRadius: 12)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private var feedHeader: some View {
        HStack {
            Text("Recommended Tracks")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            if isLoading {
                ProgressView().tint(library.accent.primary)
            }
        }
    }

    @ViewBuilder
    private var feedRows: some View {
        if let err = errorMessage, tracks.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 28))
                    .foregroundColor(CrossfadeTheme.textMuted)
                Text(err)
                    .font(.system(size: 13))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    Task { await loadHomeFeed(force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
            .cardSurface()
        } else if tracks.isEmpty && isLoading {
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.1)
                    .tint(library.accent.primary)
                Text("Loading your music stage…")
                    .font(.system(size: 13))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            ForEach(tracks) { track in
                TrackRowView(track: track) {
                    player.play(track: track, in: tracks)
                }
            }

            if let token = continuation, !token.isEmpty {
                Button {
                    Task { await loadMore(token: token) }
                } label: {
                    HStack {
                        Spacer()
                        if isLoadingMore {
                            ProgressView().tint(library.accent.primary)
                        } else {
                            Text("Load More Recommendations")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(library.accent.primary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 14)
                    .cardSurface(cornerRadius: 14)
                }
                .disabled(isLoadingMore)
                .padding(.top, 6)
            }
        }
    }

    private func loadHomeFeed(force: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let feed = try await CoreBridge.shared.fetchHome(limit: 36)
            tracks = feed.tracks
            continuation = feed.continuation
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore(token: String) async {
        guard !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        if let more = try? await CoreBridge.shared.fetchHomeMore(continuation: token, limit: 28) {
            let existing = Set(tracks.map(\.id))
            let fresh = more.tracks.filter { !existing.contains($0.id) }
            tracks.append(contentsOf: fresh)
            continuation = more.continuation
        } else {
            continuation = nil
        }
    }
}
