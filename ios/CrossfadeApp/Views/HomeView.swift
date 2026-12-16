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
            .onChange(of: player.currentTrack?.id) { _ in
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
                HStack(spacing: 10) {
                    CrossfadeLogoMark(
                        primary: library.accent.primary,
                        secondary: library.accent.secondary
                    )
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(library.accent.primary.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    )

                    Text("Crossfade")
                        .font(.system(size: 27, weight: .bold, design: .default))
                        .tracking(-0.6)
                        .foregroundColor(.white)
                }

                Text("Free. Like it should be.")
                    .font(.system(size: 12, weight: .medium))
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
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)
                    )
                    .shadow(color: library.accent.secondary.opacity(0.30), radius: 12, x: 0, y: 4)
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
                            VStack(alignment: .leading, spacing: 2) {
                                ArtworkImageView(url: item.highResArtworkURL, size: 96, cornerRadius: 14)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                                    )
                                    .padding(.bottom, 6)
                                Text(item.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(item.artist)
                                    .font(.system(size: 12))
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
                .foregroundColor(Color(red: 0.753, green: 0.518, blue: 0.988))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(red: 0.659, green: 0.333, blue: 0.969).opacity(0.12))
                .clipShape(Capsule())
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(pickSlices.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 8) {
                            ForEach(group) { track in
                                Button {
                                    player.play(track: track, in: tracks)
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkImageView(url: track.highResArtworkURL, size: 48, cornerRadius: 8)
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
                                    .padding(.vertical, 4)
                                    .frame(width: 268)
                                    .contentShape(Rectangle())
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
            LazyVStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track) {
                        player.play(track: track, in: tracks)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                    if idx < tracks.count - 1 {
                        Divider()
                            .background(Color.white.opacity(0.05))
                            .padding(.leading, 72)
                    }
                }
            }
            .padding(.vertical, 6)
            .cardSurface(cornerRadius: 16)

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
            async let homeTask = CoreBridge.shared.fetchHome(limit: 36)
            let topSeeds = Array(
                library.history
                    .sorted { (library.playCounts[$0.id] ?? 0) > (library.playCounts[$1.id] ?? 0) }
                    .prefix(5)
            )
            let radioTracks: [Track] = await withTaskGroup(of: [Track].self) { group in
                for seed in topSeeds where !seed.id.isEmpty {
                    group.addTask {
                        (try? await CoreBridge.shared.fetchRadio(videoId: seed.id)) ?? []
                    }
                }
                var collected: [Track] = []
                for await batch in group {
                    collected.append(contentsOf: batch.prefix(3))
                }
                return collected
            }
            let feed = try await homeTask
            var seen = Set<String>()
            var combined: [Track] = []
            for t in radioTracks + feed.tracks where seen.insert(t.id).inserted {
                combined.append(t)
            }
            tracks = combined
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

private struct CrossfadeLogoMark: View {
    let primary: Color
    let secondary: Color

    var body: some View {
        ZStack {
            infinityPath(scaleX: 1.0, scaleY: 1.0)
                .stroke(
                    LinearGradient(
                        colors: [primary, secondary],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                )
                .shadow(color: primary.opacity(0.45), radius: 3)

            infinityPath(scaleX: 1.04, scaleY: 1.12)
                .stroke(
                    LinearGradient(
                        colors: [primary.opacity(0.55), secondary.opacity(0.55)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
                )

            infinityPath(scaleX: 0.96, scaleY: 0.88)
                .stroke(
                    LinearGradient(
                        colors: [primary.opacity(0.40), secondary.opacity(0.40)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 0.9, lineCap: .round)
                )
        }
    }

    private func infinityPath(scaleX: CGFloat, scaleY: CGFloat) -> Path {
        Path { path in
            let cx: CGFloat = 17
            let cy: CGFloat = 17
            let a: CGFloat = 11.5 * scaleX
            let steps = 64
            for i in 0...steps {
                let t = (CGFloat(i) / CGFloat(steps)) * 2 * .pi
                let denom = 1 + sin(t) * sin(t)
                let x = cx + a * cos(t) / denom
                let y = cy + (a * 1.12 * scaleY) * sin(t) * cos(t) / denom
                if i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
        }
    }
}
