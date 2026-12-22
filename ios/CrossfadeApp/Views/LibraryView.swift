import SwiftUI

enum LibrarySectionTab: String, CaseIterable, Identifiable {
    case liked = "Liked"
    case offline = "Offline"
    case playlists = "Playlists"
    case saved = "Saved"
    case history = "History"
    var id: String { rawValue }
}

private enum StatsBreakdownMode: String, CaseIterable, Identifiable {
    case artists = "Top Artists"
    case songs = "Top Songs"
    var id: String { rawValue }
}

struct LibraryView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    @State private var section: LibrarySectionTab = .liked
    @State private var accountPlaylists: [LibraryPlaylist] = []
    @State private var ytLikedTracks: [Track] = []
    @State private var isLoadingAccountPlaylists = false
    @State private var isLoadingYtLiked = false
    @State private var showCreatePlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var statsBreakdown: StatsBreakdownMode = .artists
    @State private var showResetStatsAlert = false

    private var mergedLikedTracks: [Track] {
        var seen = Set<String>()
        var merged: [Track] = []
        for t in library.likedTracks {
            if seen.insert(t.id).inserted {
                merged.append(t)
            }
        }
        for t in ytLikedTracks {
            if seen.insert(t.id).inserted {
                merged.append(t)
            }
        }
        return merged
    }

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

                VStack(spacing: 10) {
                    sectionSelector

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            listeningStatsCard

                            switch section {
                            case .liked:
                                likedSectionContent
                            case .offline:
                                trackCollectionContent(
                                    title: "Offline Downloads",
                                    emptyIcon: "arrow.down.circle",
                                    emptyTitle: "No offline downloads",
                                    emptyText: "Open any song's menu and choose Download Offline to listen without an internet connection.",
                                    tracks: library.downloadedTracks
                                )
                            case .playlists:
                                playlistsSection
                            case .saved:
                                savedAlbumsAndArtistsSection
                            case .history:
                                historySection
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .refreshable {
                        if section == .liked && library.isAuthenticated {
                            await fetchYouTubeLikedSongs()
                        } else if section == .playlists && library.isAuthenticated {
                            await fetchAccountPlaylists()
                        }
                    }
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .alert("New Local Playlist", isPresented: $showCreatePlaylistAlert) {
                TextField("Playlist name", text: $newPlaylistName)
                Button("Create") {
                    library.createPlaylist(name: newPlaylistName)
                    newPlaylistName = ""
                }
                Button("Cancel", role: .cancel) {
                    newPlaylistName = ""
                }
            }
            .alert("Reset Listening Stats?", isPresented: $showResetStatsAlert) {
                Button("Reset", role: .destructive) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    library.resetListeningStats()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This clears your tracked listening time, play counts, and top artists or songs. Your history and playlists stay untouched.")
            }
            .task(id: section) {
                if section == .liked && library.isAuthenticated && ytLikedTracks.isEmpty {
                    await fetchYouTubeLikedSongs()
                }
                if section == .playlists && library.isAuthenticated && accountPlaylists.isEmpty {
                    await fetchAccountPlaylists()
                }
            }
        }
    }

    private var sectionSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibrarySectionTab.allCases) { item in
                    let active = (section == item)
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            section = item
                        }
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: active ? .bold : .semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(
                                Capsule()
                                    .fill(active ? library.accent.primary : Color.white.opacity(0.08))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        active ? Color.clear : Color.white.opacity(0.12),
                                        lineWidth: 0.8
                                    )
                            )
                            .foregroundColor(active ? .black : Color.white.opacity(0.9))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var likedSectionContent: some View {
        let allLiked = mergedLikedTracks
        HStack(spacing: 8) {
            Text("Liked Songs")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            if !allLiked.isEmpty {
                Text("\(allLiked.count)")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }
            if isLoadingYtLiked {
                ProgressView()
                    .scaleEffect(0.8)
                    .tint(library.accent.primary)
            }
            Spacer()
            if !allLiked.isEmpty {
                Button {
                    player.playAll(allLiked, shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 13, weight: .bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(library.accent.primary)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }

        if allLiked.isEmpty && !isLoadingYtLiked {
            libraryEmptyState(
                icon: "heart",
                title: "No liked songs yet",
                message: "Tap the heart on any song while listening, or sign in to YouTube Music to sync your favorites.",
                actionTitle: library.isAuthenticated ? "Sync Liked Songs" : nil,
                action: library.isAuthenticated ? { Task { await fetchYouTubeLikedSongs() } } : nil
            )
        } else {
            LazyVStack(spacing: 8) {
                ForEach(allLiked) { track in
                    TrackRowView(track: track) {
                        player.play(track: track, in: allLiked)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func trackCollectionContent(
        title: String,
        emptyIcon: String,
        emptyTitle: String,
        emptyText: String,
        tracks: [Track]
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            if !tracks.isEmpty {
                Text("\(tracks.count)")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }
            Spacer()
            if !tracks.isEmpty {
                Button {
                    player.playAll(tracks, shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 13, weight: .bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(library.accent.primary)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }

        if tracks.isEmpty {
            libraryEmptyState(
                icon: emptyIcon,
                title: emptyTitle,
                message: emptyText
            )
        } else {
            LazyVStack(spacing: 8) {
                ForEach(tracks) { track in
                    TrackRowView(track: track) {
                        player.play(track: track, in: tracks)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        HStack {
            Text("Local Playlists")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            Button {
                showCreatePlaylistAlert = true
            } label: {
                Label("New", systemImage: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(library.accent.primary)
                    .foregroundColor(.black)
                    .clipShape(Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        if library.playlists.isEmpty {
            libraryEmptyState(
                icon: "music.note.list",
                title: "No local playlists yet",
                message: "Create a custom playlist on this device to organize your favorite tracks.",
                actionTitle: "Create Playlist",
                action: { showCreatePlaylistAlert = true }
            )
        } else {
            LazyVStack(spacing: 8) {
                ForEach(library.playlists) { pl in
                    NavigationLink {
                        LocalPlaylistDetailView(playlistId: pl.id)
                    } label: {
                        HStack(spacing: 14) {
                            ArtworkImageView(
                                url: pl.tracks.first?.highResArtworkURL,
                                size: 56,
                                cornerRadius: 12,
                                fallbackIcon: "music.note.list"
                            )
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pl.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(pl.tracks.count == 1 ? "1 track" : "\(pl.tracks.count) tracks")
                                    .font(.system(size: 13))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color.white.opacity(0.55))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: 68)
                        .cardSurface(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            library.deletePlaylist(pl)
                        } label: {
                            Label("Delete Playlist", systemImage: "trash")
                        }
                    }
                }
            }
        }

        if library.isAuthenticated {
            HStack {
                Text("YouTube Music Playlists")
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Spacer()
                if isLoadingAccountPlaylists {
                    ProgressView()
                        .tint(library.accent.primary)
                        .frame(width: 44, height: 44)
                } else {
                    Button {
                        Task { await fetchAccountPlaylists() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(library.accent.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh YouTube Music Playlists")
                }
            }
            .padding(.top, 6)

            if accountPlaylists.isEmpty && !isLoadingAccountPlaylists {
                libraryEmptyState(
                    icon: "play.square.stack",
                    title: "No YouTube playlists found",
                    message: "Pull to refresh or tap below to sync playlists from your account.",
                    actionTitle: "Refresh Playlists",
                    action: { Task { await fetchAccountPlaylists() } }
                )
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(accountPlaylists) { ytpl in
                        NavigationLink {
                            RemotePlaylistDetailView(playlistId: ytpl.playlistId, initialTitle: ytpl.title)
                        } label: {
                            HStack(spacing: 14) {
                                ArtworkImageView(url: ytpl.artworkURL, size: 56, cornerRadius: 12, fallbackIcon: "play.square.stack")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(ytpl.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    if !ytpl.count.isEmpty {
                                        Text(ytpl.count)
                                            .font(.system(size: 13))
                                            .foregroundColor(CrossfadeTheme.textSecondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(Color.white.opacity(0.55))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(minHeight: 68)
                            .cardSurface(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var savedAlbumsAndArtistsSection: some View {
        HStack(spacing: 8) {
            Text("Saved Albums")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            if !library.savedAlbums.isEmpty {
                Text("\(library.savedAlbums.count)")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }
        }

        if library.savedAlbums.isEmpty {
            libraryEmptyState(
                icon: "opticaldisc",
                title: "No saved albums",
                message: "Tap the bookmark icon on any album page to keep it here for quick access."
            )
        } else {
            LazyVStack(spacing: 8) {
                ForEach(library.savedAlbums) { album in
                    NavigationLink {
                        AlbumDetailView(browseId: album.browseId, initialTitle: album.title)
                    } label: {
                        HStack(spacing: 14) {
                            ArtworkImageView(url: album.highResArtworkURL, size: 56, cornerRadius: 12, fallbackIcon: "opticaldisc")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(album.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(album.artist)
                                    .font(.system(size: 13))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color.white.opacity(0.55))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: 68)
                        .cardSurface(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        HStack(spacing: 8) {
            Text("Saved Artists")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            if !library.savedArtists.isEmpty {
                Text("\(library.savedArtists.count)")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }
        }
        .padding(.top, 6)

        if library.savedArtists.isEmpty {
            libraryEmptyState(
                icon: "person.wave.2",
                title: "No saved artists",
                message: "Star any artist on their profile page to pin them here."
            )
        } else {
            LazyVStack(spacing: 8) {
                ForEach(library.savedArtists) { artist in
                    NavigationLink {
                        ArtistDetailView(browseId: artist.browseId, initialName: artist.name)
                    } label: {
                        HStack(spacing: 14) {
                            ArtworkImageView(url: artist.highResArtworkURL, size: 56, cornerRadius: 28, fallbackIcon: "person.wave.2")
                            Text(artist.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color.white.opacity(0.55))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: 68)
                        .cardSurface(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var listeningStatsCard: some View {
        let totalSec = max(0, Int(library.totalListeningSeconds))
        let formattedTime: String = {
            if totalSec <= 0 {
                return "0m"
            } else if totalSec < 60 {
                return "\(totalSec)s"
            } else if totalSec < 600 {
                let mins = totalSec / 60
                let remSec = totalSec % 60
                return remSec > 0 ? "\(mins)m \(remSec)s" : "\(mins)m"
            } else if totalSec < 3600 {
                return "\(totalSec / 60) min"
            } else {
                let hours = totalSec / 3600
                let remMin = (totalSec % 3600) / 60
                return remMin > 0 ? "\(hours)h \(remMin)m" : "\(hours)h"
            }
        }()

        let songPlaysTotal = library.playCounts.values.reduce(0, +)
        let artistPlaysTotal = library.artistPlayCounts.values.reduce(0, +)
        let totalPlays = max(songPlaysTotal, artistPlaysTotal)
        let hasAnyStats = library.totalListeningSeconds > 0
            || !library.playCounts.isEmpty
            || !library.artistPlayCounts.isEmpty

        let topArtists = Array(
            library.artistPlayCounts
                .sorted { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value > rhs.value }
                    return lhs.key < rhs.key
                }
                .prefix(3)
        )
        let maxArtistCount = max(1, topArtists.first?.value ?? 1)

        let topSongs: [(track: Track, count: Int)] = Array(
            library.playCounts
                .sorted { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value > rhs.value }
                    return lhs.key < rhs.key
                }
                .compactMap { id, count in
                    guard let track = library.trackForStats(id: id) else { return nil }
                    return (track: track, count: count)
                }
                .prefix(3)
        )

        return VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(library.accent.primary.opacity(0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(library.accent.primary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Listening Stats")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(.white)

                        if player.isPlaying {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(library.accent.primary)
                                    .frame(width: 6, height: 6)
                                Text("Active")
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .foregroundColor(library.accent.primary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(library.accent.primary.opacity(0.14))
                            )
                        }
                    }

                    Text("Real playback time tracked while playing")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                }

                Spacer(minLength: 4)

                if hasAnyStats {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showResetStatsAlert = true
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .frame(width: 44, height: 44)
                            .background(
                                Circle()
                                    .fill(Color.white.opacity(0.06))
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset listening stats")
                }
            }

            // Primary metric + supporting stat tiles
            VStack(spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Time Listened")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                        Text(formattedTime)
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white)
                    }
                    Spacer()
                    Image(systemName: "clock.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(library.accent.primary.opacity(0.85))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    library.accent.primary.opacity(0.14),
                                    library.accent.secondary.opacity(0.04)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(library.accent.primary.opacity(0.24), lineWidth: 0.85)
                )

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Qualified Plays")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                        Text("\(totalPlays)")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Artists · Songs")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                        Text("\(library.artistPlayCounts.count) · \(library.playCounts.count)")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
                    )
                }
            }

            // Top Artists / Top Songs breakdown
            if topArtists.isEmpty && topSongs.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "chart.bar")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textMuted)
                    Text("Listen to a song for 15 seconds to rank your top artists and tracks.")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.035))
                )
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)

                HStack(spacing: 6) {
                    ForEach(StatsBreakdownMode.allCases) { mode in
                        let isActive = statsBreakdown == mode
                        Button {
                            guard statsBreakdown != mode else { return }
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.easeInOut(duration: 0.18)) {
                                statsBreakdown = mode
                            }
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 12.5, weight: isActive ? .bold : .semibold))
                                .foregroundColor(isActive ? .black : Color.white.opacity(0.86))
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(
                                    Capsule()
                                        .fill(isActive ? library.accent.primary : Color.clear)
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 4)
                .background(
                    Capsule()
                        .fill(Color.white.opacity(0.055))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                )

                if statsBreakdown == .artists {
                    if topArtists.isEmpty {
                        Text("No artist plays recorded yet.")
                            .font(.system(size: 12.5))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .padding(.vertical, 4)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(Array(topArtists.enumerated()), id: \.offset) { idx, item in
                                let ratio = CGFloat(item.value) / CGFloat(maxArtistCount)
                                HStack(spacing: 10) {
                                    Text(String(format: "%02d", idx + 1))
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundColor(idx == 0 ? library.accent.primary : CrossfadeTheme.textMuted)
                                        .frame(width: 22, alignment: .leading)

                                    ArtworkImageView(
                                        url: library.artworkURLForArtist(item.key),
                                        size: 36,
                                        cornerRadius: 18,
                                        fallbackIcon: "music.mic"
                                    )

                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 6) {
                                            Text(item.key)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text(item.value == 1 ? "1 play" : "\(item.value) plays")
                                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                                .monospacedDigit()
                                                .foregroundColor(CrossfadeTheme.textSecondary)
                                        }

                                        GeometryReader { barGeo in
                                            ZStack(alignment: .leading) {
                                                Capsule()
                                                    .fill(Color.white.opacity(0.08))
                                                Capsule()
                                                    .fill(
                                                        idx == 0
                                                            ? library.accent.primary
                                                            : library.accent.primary.opacity(0.55)
                                                    )
                                                    .frame(width: max(8, barGeo.size.width * ratio))
                                            }
                                        }
                                        .frame(height: 5)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    if topSongs.isEmpty {
                        Text("No top songs recorded yet.")
                            .font(.system(size: 12.5))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .padding(.vertical, 4)
                    } else {
                        let topTracksList = topSongs.map(\.track)
                        VStack(spacing: 8) {
                            ForEach(Array(topSongs.enumerated()), id: \.element.track.id) { idx, item in
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    player.play(track: item.track, in: topTracksList)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(String(format: "%02d", idx + 1))
                                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                                            .foregroundColor(idx == 0 ? library.accent.primary : CrossfadeTheme.textMuted)
                                            .frame(width: 22, alignment: .leading)

                                        ArtworkImageView(
                                            url: item.track.highResArtworkURL,
                                            size: 38,
                                            cornerRadius: 9
                                        )

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.track.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                            Text(item.track.artist)
                                                .font(.system(size: 12))
                                                .foregroundColor(CrossfadeTheme.textSecondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 4)

                                        Text(item.count == 1 ? "1 play" : "\(item.count) plays")
                                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundColor(CrossfadeTheme.textSecondary)
                                    }
                                    .frame(minHeight: 46)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Play \(item.track.title) by \(item.track.artist)")
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .cardSurface(cornerRadius: 18)
    }

    @ViewBuilder
    private var historySection: some View {
        HStack {
            Text("Recently Played")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            if !library.history.isEmpty {
                Button("Clear") {
                    library.clearHistory()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.red.opacity(0.9))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
        }

        if library.history.isEmpty {
            libraryEmptyState(
                icon: "clock",
                title: "No listening history",
                message: "Tracks you play will appear here so you can jump back in."
            )
        } else {
            LazyVStack(spacing: 8) {
                ForEach(library.history) { track in
                    TrackRowView(track: track) {
                        player.play(track: track, in: library.history)
                    }
                }
            }
        }
    }

    private func libraryEmptyState(
        icon: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .medium))
                .foregroundColor(CrossfadeTheme.textSecondary)

            Text(title)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(.white)

            Text(message)
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 14, weight: .bold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(library.accent.primary)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
        .cardSurface(cornerRadius: 16)
    }

    private func fetchAccountPlaylists() async {
        guard !isLoadingAccountPlaylists else { return }
        isLoadingAccountPlaylists = true
        defer { isLoadingAccountPlaylists = false }
        if let lists = try? await CoreBridge.shared.fetchLibraryPlaylists() {
            accountPlaylists = lists
        }
    }

    private func fetchYouTubeLikedSongs() async {
        guard !isLoadingYtLiked else { return }
        isLoadingYtLiked = true
        defer { isLoadingYtLiked = false }
        if let liked = try? await CoreBridge.shared.fetchPlaylist(playlistId: "LM") {
            ytLikedTracks = liked.tracks
        }
    }
}
