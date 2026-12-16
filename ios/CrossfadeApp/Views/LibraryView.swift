import SwiftUI

enum LibrarySectionTab: String, CaseIterable, Identifiable {
    case liked = "Liked"
    case offline = "Offline"
    case playlists = "Playlists"
    case saved = "Saved"
    case history = "History"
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

                VStack(spacing: 12) {
                    sectionSelector

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            switch section {
                            case .liked:
                                likedSectionContent
                            case .offline:
                                trackCollectionContent(
                                    title: "Offline Downloads (.m4a)",
                                    emptyText: "Open a song's menu (⋯) and choose Download Offline to listen without internet.",
                                    tracks: library.downloadedTracks
                                )
                            case .playlists:
                                playlistsSection
                            case .saved:
                                savedAlbumsAndArtistsSection
                            case .history:
                                listeningStatsCard
                                historySection
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, player.currentTrack != nil ? 110 : 32)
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
                        section = item
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                active
                                    ? AnyShapeStyle(library.accent.primary)
                                    : AnyShapeStyle(Color.white.opacity(0.08))
                            )
                            .foregroundColor(active ? .black : .white)
                            .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var likedSectionContent: some View {
        let allLiked = mergedLikedTracks
        HStack {
            Text("Liked Songs (\(allLiked.count))")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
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
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(library.accent.primary)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.bottom, 4)

        if allLiked.isEmpty && !isLoadingYtLiked {
            Text("Tap the heart on any song or sign in to YouTube Music to see your favorites.")
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 42)
                .padding(.horizontal, 18)
                .cardSurface()
        } else {
            ForEach(allLiked) { track in
                TrackRowView(track: track) {
                    player.play(track: track, in: allLiked)
                }
            }
        }
    }

    @ViewBuilder
    private func trackCollectionContent(title: String, emptyText: String, tracks: [Track]) -> some View {
        HStack {
            Text("\(title) (\(tracks.count))")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            if !tracks.isEmpty {
                Button {
                    player.playAll(tracks, shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(library.accent.primary)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.bottom, 4)

        if tracks.isEmpty {
            Text(emptyText)
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 42)
                .padding(.horizontal, 18)
                .cardSurface()
        } else {
            ForEach(tracks) { track in
                TrackRowView(track: track) {
                    player.play(track: track, in: tracks)
                }
            }
        }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        HStack {
            Text("Local Playlists")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            Button {
                showCreatePlaylistAlert = true
            } label: {
                Label("New", systemImage: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(library.accent.primary)
                    .foregroundColor(.black)
                    .clipShape(Capsule())
            }
        }
        .padding(.bottom, 4)

        if library.playlists.isEmpty {
            Text("Create a custom local playlist or sign in to access your YouTube Music playlists.")
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .padding(20)
                .frame(maxWidth: .infinity)
                .cardSurface()
        } else {
            ForEach(library.playlists) { pl in
                NavigationLink {
                    LocalPlaylistDetailView(playlistId: pl.id)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkImageView(
                            url: pl.tracks.first?.highResArtworkURL,
                            size: 52,
                            cornerRadius: 10,
                            fallbackIcon: "music.note.list"
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pl.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                            Text("\(pl.tracks.count) tracks")
                                .font(.system(size: 12))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(CrossfadeTheme.textMuted)
                    }
                    .padding(10)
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

        if library.isAuthenticated {
            HStack {
                Text("YouTube Music Playlists")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Spacer()
                if isLoadingAccountPlaylists {
                    ProgressView().tint(library.accent.primary)
                } else {
                    Button {
                        Task { await fetchAccountPlaylists() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundColor(library.accent.primary)
                    }
                }
            }
            .padding(.top, 10)

            ForEach(accountPlaylists) { ytpl in
                NavigationLink {
                    RemotePlaylistDetailView(playlistId: ytpl.playlistId, initialTitle: ytpl.title)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkImageView(url: ytpl.artworkURL, size: 52, cornerRadius: 10, fallbackIcon: "play.square.stack")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ytpl.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            if !ytpl.count.isEmpty {
                                Text(ytpl.count)
                                    .font(.system(size: 12))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(CrossfadeTheme.textMuted)
                    }
                    .padding(10)
                    .cardSurface(cornerRadius: 14)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var savedAlbumsAndArtistsSection: some View {
        Text("Saved Albums (\(library.savedAlbums.count))")
            .font(.system(size: 18, weight: .bold, design: .rounded))
            .foregroundColor(.white)

        if library.savedAlbums.isEmpty {
            Text("Bookmark albums to find them quickly here.")
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .padding(18)
                .frame(maxWidth: .infinity)
                .cardSurface()
        } else {
            ForEach(library.savedAlbums) { album in
                NavigationLink {
                    AlbumDetailView(browseId: album.browseId, initialTitle: album.title)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkImageView(url: album.highResArtworkURL, size: 52, cornerRadius: 10, fallbackIcon: "opticaldisc")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(album.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                            Text(album.artist)
                                .font(.system(size: 12))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(CrossfadeTheme.textMuted)
                    }
                    .padding(10)
                    .cardSurface(cornerRadius: 14)
                }
                .buttonStyle(.plain)
            }
        }

        Text("Saved Artists (\(library.savedArtists.count))")
            .font(.system(size: 18, weight: .bold, design: .rounded))
            .foregroundColor(.white)
            .padding(.top, 8)

        if library.savedArtists.isEmpty {
            Text("Star artists to pin them here.")
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .padding(18)
                .frame(maxWidth: .infinity)
                .cardSurface()
        } else {
            ForEach(library.savedArtists) { artist in
                NavigationLink {
                    ArtistDetailView(browseId: artist.browseId, initialName: artist.name)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkImageView(url: artist.highResArtworkURL, size: 52, cornerRadius: 26, fallbackIcon: "person.wave.2")
                        Text(artist.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(CrossfadeTheme.textMuted)
                    }
                    .padding(10)
                    .cardSurface(cornerRadius: 14)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var listeningStatsCard: some View {
        let mins = Int(library.totalListeningSeconds / 60)
        let topArtists = library.artistPlayCounts
            .sorted { $0.value > $1.value }
            .prefix(3)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Listening Stats", systemImage: "chart.bar.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(library.accent.primary)
                Spacer()
                Text("\(mins) min")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }

            if !topArtists.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(topArtists.enumerated()), id: \.offset) { idx, item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("#\(idx + 1) \(item.key)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("\(item.value) plays")
                                .font(.system(size: 10))
                                .foregroundColor(CrossfadeTheme.textMuted)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .cardSurface(cornerRadius: 16)
    }

    @ViewBuilder
    private var historySection: some View {
        HStack {
            Text("Recently Played")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            if !library.history.isEmpty {
                Button("Clear") {
                    library.clearHistory()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.red.opacity(0.85))
            }
        }
        .padding(.bottom, 4)

        if library.history.isEmpty {
            Text("Tracks you play will appear here.")
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .padding(24)
                .frame(maxWidth: .infinity)
                .cardSurface()
        } else {
            ForEach(library.history) { track in
                TrackRowView(track: track) {
                    player.play(track: track, in: library.history)
                }
            }
        }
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
