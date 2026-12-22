import SwiftUI

enum HomeMood: String, CaseIterable, Identifiable {
    case all = "All"
    case chill = "Chill"
    case energize = "Energize"
    case rockMetal = "Rock & Metal"
    case focus = "Focus"
    case workout = "Workout"
    case feelGood = "Feel Good"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "waveform"
        case .chill: return "moon.stars.fill"
        case .energize: return "bolt.fill"
        case .rockMetal: return "guitars.fill"
        case .focus: return "headphones"
        case .workout: return "flame.fill"
        case .feelGood: return "sun.max.fill"
        }
    }

    var searchQuery: String {
        switch self {
        case .all: return ""
        case .chill: return "chill lofi ambient music"
        case .energize: return "energetic hype electronic hits"
        case .rockMetal: return "rock metal grunge hits"
        case .focus: return "focus instrumental study music"
        case .workout: return "workout gym motivation music"
        case .feelGood: return "feel good upbeat pop hits"
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    @State private var tracks: [Track] = []
    @State private var continuation: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var showLoginSheet = false
    @State private var selectedMood: HomeMood = .all

    var body: some View {
        NavigationStack {
            ZStack {
                ambientBackdrop

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        headerHero
                            .padding(.horizontal, 16)
                            .padding(.top, 10)

                        moodChipsStrip
                            .padding(.top, 16)

                        if !library.isAuthenticated {
                            guestAuthBanner
                                .padding(.horizontal, 16)
                                .padding(.top, 18)
                        }

                        if !library.history.isEmpty {
                            recentQuickStrip
                                .padding(.top, 24)
                        }

                        if tracks.count >= 6 {
                            quickPicksShelf
                                .padding(.top, 26)
                        }

                        feedHeader
                            .padding(.horizontal, 16)
                            .padding(.top, 26)
                            .padding(.bottom, 10)

                        LazyVStack(spacing: 8) {
                            feedRows
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                    }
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
                if selectedMood == .all {
                    Task { await loadHomeFeed(force: true) }
                }
            }
            .sheet(isPresented: $showLoginSheet) {
                YouTubeLoginSheet {
                    library.refreshAuthState()
                    Task { await loadHomeFeed(force: true) }
                }
            }
        }
    }

    // MARK: - Backdrop

    private var ambientBackdrop: some View {
        ZStack {
            CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()
            if library.backgroundTheme != .pureBlackOLED {
                LinearGradient(
                    colors: [
                        library.accent.primary.opacity(0.11),
                        library.accent.secondary.opacity(0.03),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
                .ignoresSafeArea()
            }
        }
    }

    // MARK: - Header

    private var headerHero: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 11) {
                CrossfadeLogoMark(
                    primary: library.accent.primary,
                    secondary: library.accent.secondary
                )
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Crossfade")
                        .font(.system(size: 26, weight: .bold, design: .default))
                        .tracking(-0.5)
                        .foregroundColor(CrossfadeTheme.textPrimary)

                    Text("Free. Like it should be.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                }
            }

            Spacer(minLength: 8)

            if !tracks.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.playAll(tracks, shuffled: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 12, weight: .bold))
                        Text("Mix")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 38)
                    .background(
                        Capsule()
                            .fill(library.accent.primary)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Shuffle and play mix")
            }
        }
    }

    // MARK: - Mood Filter Pills

    private var moodChipsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(HomeMood.allCases) { mood in
                    let isSelected = selectedMood == mood
                    Button {
                        guard selectedMood != mood else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        selectedMood = mood
                        Task { await loadHomeFeed(force: true) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: mood.icon)
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(mood.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .foregroundColor(isSelected ? Color.black : CrossfadeTheme.textPrimary)
                        .background(
                            Capsule()
                                .fill(
                                    isSelected
                                        ? Color.white
                                        : CrossfadeTheme.cardBackground(for: library.backgroundTheme)
                                )
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? Color.clear : Color.white.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
    }

    // MARK: - Guest Auth Banner

    private var guestAuthBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(CrossfadeTheme.textPrimary)

            VStack(alignment: .leading, spacing: 2) {
                Text("Connect YouTube Music")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                Text("Sync your personal mixes, playlists, and likes.")
                    .font(.system(size: 12))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            Button {
                showLoginSheet = true
            } label: {
                Text("Sign In")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .cardSurface(cornerRadius: 14)
    }

    // MARK: - Jump Back In (Artwork Shelf)

    private var recentQuickStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Jump Back In")
                    .font(.system(size: 19, weight: .bold))
                    .tracking(-0.3)
                    .foregroundColor(CrossfadeTheme.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(library.history.prefix(10))) { item in
                        let isCurrent = player.currentTrack?.id == item.id
                        Button {
                            player.play(track: item, in: Array(library.history.prefix(25)))
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                ZStack(alignment: .bottomTrailing) {
                                    ArtworkImageView(url: item.highResArtworkURL, size: 110, cornerRadius: 14)
                                        .overlay(specularRim(cornerRadius: 14))

                                    if isCurrent {
                                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundColor(.white)
                                            .frame(width: 26, height: 26)
                                            .background(
                                                Circle()
                                                    .fill(library.accent.primary)
                                            )
                                            .padding(7)
                                    }
                                }
                                .padding(.bottom, 4)

                                Text(item.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(isCurrent ? library.accent.primary : CrossfadeTheme.textPrimary)
                                    .lineLimit(1)

                                Text(item.artist)
                                    .font(.system(size: 12))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 110, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Quick Picks (3-Row Horizontal Columns)

    private var quickPicksShelf: some View {
        let pickSlices = stride(from: 0, to: min(tracks.count, 9), by: 3).map {
            Array(tracks[$0..<min($0 + 3, min(tracks.count, 9))])
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("Quick Picks")
                    .font(.system(size: 19, weight: .bold))
                    .tracking(-0.3)
                    .foregroundColor(CrossfadeTheme.textPrimary)

                Spacer()

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.playAll(Array(tracks.prefix(15)), shuffled: false)
                } label: {
                    Text("Play All")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.08))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(pickSlices.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 10) {
                            ForEach(group) { track in
                                let isCurrent = player.currentTrack?.id == track.id
                                Button {
                                    player.play(track: track, in: tracks)
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkImageView(url: track.highResArtworkURL, size: 50, cornerRadius: 9)
                                            .overlay(specularRim(cornerRadius: 9))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.title)
                                                .font(.system(size: 14, weight: isCurrent ? .bold : .semibold))
                                                .foregroundColor(isCurrent ? library.accent.primary : CrossfadeTheme.textPrimary)
                                                .lineLimit(1)

                                            Text(track.artist)
                                                .font(.system(size: 12.5))
                                                .foregroundColor(CrossfadeTheme.textSecondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 4)
                                    }
                                    .frame(width: 272, alignment: .leading)
                                    .frame(minHeight: 50)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Recommended Tracks Header

    private var feedHeader: some View {
        HStack(alignment: .center) {
            Text(selectedMood == .all ? "Recommended Tracks" : "\(selectedMood.rawValue) Picks")
                .font(.system(size: 19, weight: .bold))
                .tracking(-0.3)
                .foregroundColor(CrossfadeTheme.textPrimary)

            Spacer()

            if isLoading && !tracks.isEmpty {
                ProgressView()
                    .tint(CrossfadeTheme.textSecondary)
                    .scaleEffect(0.85)
            }
        }
    }

    // MARK: - Feed Rows & States

    @ViewBuilder
    private var feedRows: some View {
        if let err = errorMessage, tracks.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textSecondary)

                Text("Couldn't load your feed")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textPrimary)

                Text(err)
                    .font(.system(size: 13))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                HStack(spacing: 10) {
                    Button {
                        Task { await loadHomeFeed(force: true) }
                    } label: {
                        Text("Try Again")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .frame(minHeight: 40)
                            .background(
                                Capsule()
                                    .fill(library.accent.primary)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    if selectedMood != .all {
                        Button {
                            selectedMood = .all
                            Task { await loadHomeFeed(force: true) }
                        } label: {
                            Text("Reset to All")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(CrossfadeTheme.textPrimary)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 40)
                                .background(
                                    Capsule()
                                        .fill(Color.white.opacity(0.10))
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .padding(.horizontal, 16)
            .cardSurface(cornerRadius: 16)
        } else if tracks.isEmpty && isLoading {
            VStack(spacing: 12) {
                ProgressView()
                    .scaleEffect(1.05)
                    .tint(CrossfadeTheme.textPrimary)

                Text(selectedMood == .all ? "Loading recommendations..." : "Loading \(selectedMood.rawValue) tracks...")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
        } else if tracks.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textSecondary)

                Text(selectedMood == .all ? "No recommendations yet" : "No \(selectedMood.rawValue) tracks found")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textPrimary)

                Text(
                    selectedMood == .all
                        ? "Refresh to fetch tracks, or play a song to personalize your feed."
                        : "Try refreshing or switch back to All to see your main feed."
                )
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

                HStack(spacing: 10) {
                    Button {
                        Task { await loadHomeFeed(force: true) }
                    } label: {
                        Text("Refresh")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .frame(minHeight: 40)
                            .background(
                                Capsule()
                                    .fill(library.accent.primary)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    if selectedMood != .all {
                        Button {
                            selectedMood = .all
                            Task { await loadHomeFeed(force: true) }
                        } label: {
                            Text("Show All")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(CrossfadeTheme.textPrimary)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 40)
                                .background(
                                    Capsule()
                                        .fill(Color.white.opacity(0.10))
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .padding(.horizontal, 16)
            .cardSurface(cornerRadius: 16)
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
                            ProgressView()
                                .tint(CrossfadeTheme.textPrimary)
                        } else {
                            Text("Load More Tracks")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(CrossfadeTheme.textPrimary)
                        }
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .cardSurface(cornerRadius: 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isLoadingMore)
                .padding(.top, 6)
            }
        }
    }

    // MARK: - Helpers

    private func specularRim(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.22),
                        Color.white.opacity(0.05)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
    }

    // MARK: - Data Loading

    private func loadHomeFeed(force: Bool) async {
        if isLoading && !force { return }
        let moodAtStart = selectedMood
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            if moodAtStart != .all {
                let res = try await CoreBridge.shared.searchAll(query: moodAtStart.searchQuery, limit: 25)
                guard selectedMood == moodAtStart else { return }
                tracks = res.songs
                continuation = nil
                return
            }

            async let homeTask = CoreBridge.shared.fetchHome(limit: 36)

            // Prioritize recent listening taste (unique artists from last 15 tracks)
            var seenArtists = Set<String>()
            var recentSeeds: [Track] = []
            for item in library.history.prefix(15) where !item.id.isEmpty {
                let key = item.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if key.isEmpty || seenArtists.insert(key).inserted {
                    recentSeeds.append(item)
                    if recentSeeds.count >= 5 { break }
                }
            }

            let perSeedBatches: [[Track]] = await withTaskGroup(of: (Int, [Track]).self) { group in
                for (idx, seed) in recentSeeds.enumerated() {
                    group.addTask {
                        let batch = (try? await CoreBridge.shared.fetchRadio(videoId: seed.id)) ?? []
                        return (idx, Array(batch.prefix(3)))
                    }
                }
                var ordered = Array(repeating: [Track](), count: recentSeeds.count)
                for await (idx, batch) in group {
                    ordered[idx] = batch
                }
                return ordered
            }

            var radioTracks: [Track] = []
            for round in 0..<3 {
                for batch in perSeedBatches where round < batch.count {
                    radioTracks.append(batch[round])
                }
            }

            let feed = try await homeTask
            guard selectedMood == moodAtStart else { return }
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

            infinityPath(scaleX: 1.04, scaleY: 1.12)
                .stroke(
                    LinearGradient(
                        colors: [primary.opacity(0.50), secondary.opacity(0.50)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
                )

            infinityPath(scaleX: 0.96, scaleY: 0.88)
                .stroke(
                    LinearGradient(
                        colors: [primary.opacity(0.35), secondary.opacity(0.35)],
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
