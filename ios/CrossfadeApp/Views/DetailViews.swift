import SwiftUI

// MARK: - Album Detail View

struct AlbumDetailView: View {
    let browseId: String
    var initialTitle: String = "Album"

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var detail: AlbumDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            CrossfadeTheme.bgDeep.ignoresSafeArea()

            ScrollView {
                if let album = detail {
                    VStack(spacing: 18) {
                        ArtworkImageView(
                            url: URL(string: (album.thumbnailUrl ?? "").replacingOccurrences(of: "w226-h226", with: "w544-h544")),
                            size: 210,
                            cornerRadius: 20,
                            fallbackIcon: "opticaldisc"
                        )
                        .shadow(color: library.accent.primary.opacity(0.28), radius: 22, x: 0, y: 12)

                        VStack(spacing: 6) {
                            Text(album.title)
                                .font(.system(size: 22, weight: .heavy, design: .rounded))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)

                            Text([album.artist, album.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }

                        HStack(spacing: 12) {
                            Button {
                                player.playAll(album.tracks, shuffled: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 11)
                                    .background(library.accent.primary)
                                    .foregroundColor(.black)
                                    .clipShape(Capsule())
                            }

                            Button {
                                player.playAll(album.tracks, shuffled: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.system(size: 14, weight: .bold))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 11)
                                    .glassSurface(cornerRadius: 22)
                                    .foregroundColor(.white)
                            }

                            Button {
                                library.toggleSaveAlbum(album.asPreview)
                            } label: {
                                Image(systemName: library.isAlbumSaved(album.browseId) ? "bookmark.fill" : "bookmark")
                                    .font(.system(size: 16, weight: .bold))
                                    .frame(width: 42, height: 42)
                                    .glassSurface(cornerRadius: 21)
                                    .foregroundColor(library.isAlbumSaved(album.browseId) ? library.accent.primary : .white)
                            }
                        }

                        VStack(spacing: 4) {
                            ForEach(Array(album.tracks.enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    indexNumber: track.trackNumber > 0 ? track.trackNumber : (idx + 1)
                                ) {
                                    player.play(track: track, in: album.tracks)
                                }
                            }
                        }
                        .padding(8)
                        .glassSurface(cornerRadius: 18)
                    }
                    .padding(16)
                    .padding(.bottom, player.currentTrack != nil ? 110 : 32)
                } else if isLoading {
                    ProgressView("Loading album…")
                        .tint(library.accent.primary)
                        .padding(.top, 80)
                } else if let err = errorMessage {
                    Text(err)
                        .font(.system(size: 14))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .padding(.top, 80)
                }
            }
        }
        .navigationTitle(detail?.title ?? initialTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadAlbum()
        }
    }

    private func loadAlbum() async {
        isLoading = true
        defer { isLoading = false }
        do {
            detail = try await CoreBridge.shared.fetchAlbum(browseId: browseId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Artist Detail View

struct ArtistDetailView: View {
    let browseId: String
    var initialName: String = "Artist"

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var detail: ArtistDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            CrossfadeTheme.bgDeep.ignoresSafeArea()

            ScrollView {
                if let artist = detail {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(spacing: 12) {
                            ArtworkImageView(
                                url: URL(string: (artist.thumbnailUrl ?? "").replacingOccurrences(of: "w120-h120", with: "w544-h544")),
                                size: 150,
                                cornerRadius: 75,
                                fallbackIcon: "person.wave.2"
                            )
                            .shadow(color: library.accent.primary.opacity(0.3), radius: 18)

                            Text(artist.name)
                                .font(.system(size: 24, weight: .heavy, design: .rounded))
                                .foregroundColor(.white)

                            let stats = [artist.subscribers ?? "", artist.monthlyListeners ?? ""]
                                .filter { !$0.isEmpty }
                                .joined(separator: " · ")
                            if !stats.isEmpty {
                                Text(stats)
                                    .font(.system(size: 13))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                            }

                            HStack(spacing: 12) {
                                if !artist.songs.isEmpty {
                                    Button {
                                        player.playAll(artist.songs, shuffled: false)
                                    } label: {
                                        Label("Top Songs", systemImage: "play.fill")
                                            .font(.system(size: 14, weight: .bold))
                                            .padding(.horizontal, 20)
                                            .padding(.vertical, 10)
                                            .background(library.accent.primary)
                                            .foregroundColor(.black)
                                            .clipShape(Capsule())
                                    }

                                    Button {
                                        player.startRadio(from: artist.songs[0])
                                    } label: {
                                        Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                                            .font(.system(size: 14, weight: .bold))
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 10)
                                            .glassSurface(cornerRadius: 20)
                                            .foregroundColor(.white)
                                    }
                                }

                                Button {
                                    library.toggleSaveArtist(artist.asPreview)
                                } label: {
                                    Image(systemName: library.isArtistSaved(artist.browseId) ? "star.fill" : "star")
                                        .font(.system(size: 16, weight: .bold))
                                        .frame(width: 40, height: 40)
                                        .glassSurface(cornerRadius: 20)
                                        .foregroundColor(library.isArtistSaved(artist.browseId) ? library.accent.primary : .white)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)

                        if !artist.songs.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Top Songs")
                                    .font(.system(size: 18, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)

                                VStack(spacing: 4) {
                                    ForEach(artist.songs) { track in
                                        TrackRowView(track: track) {
                                            player.play(track: track, in: artist.songs)
                                        }
                                    }
                                }
                                .padding(8)
                                .glassSurface(cornerRadius: 18)
                            }
                        }

                        if !artist.albums.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Discography")
                                    .font(.system(size: 18, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 14) {
                                        ForEach(artist.albums) { alb in
                                            NavigationLink {
                                                AlbumDetailView(browseId: alb.browseId, initialTitle: alb.title)
                                            } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    ArtworkImageView(url: alb.highResArtworkURL, size: 132, cornerRadius: 14, fallbackIcon: "opticaldisc")
                                                    Text(alb.title)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundColor(.white)
                                                        .lineLimit(1)
                                                    Text(alb.year)
                                                        .font(.system(size: 11))
                                                        .foregroundColor(CrossfadeTheme.textSecondary)
                                                        .lineLimit(1)
                                                }
                                                .frame(width: 132)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, player.currentTrack != nil ? 110 : 32)
                } else if isLoading {
                    ProgressView("Loading artist…")
                        .tint(library.accent.primary)
                        .padding(.top, 80)
                } else if let err = errorMessage {
                    Text(err)
                        .font(.system(size: 14))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .padding(.top, 80)
                }
            }
        }
        .navigationTitle(detail?.name ?? initialName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            defer { isLoading = false }
            do {
                detail = try await CoreBridge.shared.fetchArtist(browseId: browseId)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Remote YouTube Music Playlist View

struct RemotePlaylistDetailView: View {
    let playlistId: String
    var initialTitle: String = "Playlist"

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var detail: PlaylistDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            CrossfadeTheme.bgDeep.ignoresSafeArea()

            ScrollView {
                if let pl = detail {
                    VStack(spacing: 18) {
                        ArtworkImageView(url: pl.artworkURL, size: 190, cornerRadius: 18, fallbackIcon: "music.note.list")
                            .shadow(color: library.accent.primary.opacity(0.25), radius: 18)

                        VStack(spacing: 4) {
                            Text(pl.title)
                                .font(.system(size: 21, weight: .heavy, design: .rounded))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                            Text("\(pl.tracks.count) tracks")
                                .font(.system(size: 13))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }

                        HStack(spacing: 12) {
                            Button {
                                player.playAll(pl.tracks, shuffled: false)
                            } label: {
                                Label("Play All", systemImage: "play.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(library.accent.primary)
                                    .foregroundColor(.black)
                                    .clipShape(Capsule())
                            }

                            Button {
                                player.playAll(pl.tracks, shuffled: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.system(size: 14, weight: .bold))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .glassSurface(cornerRadius: 20)
                                    .foregroundColor(.white)
                            }
                        }

                        VStack(spacing: 4) {
                            ForEach(pl.tracks) { track in
                                TrackRowView(track: track) {
                                    player.play(track: track, in: pl.tracks)
                                }
                            }
                        }
                        .padding(8)
                        .glassSurface(cornerRadius: 18)
                    }
                    .padding(16)
                    .padding(.bottom, player.currentTrack != nil ? 110 : 32)
                } else if isLoading {
                    ProgressView("Loading playlist…")
                        .tint(library.accent.primary)
                        .padding(.top, 80)
                } else if let err = errorMessage {
                    Text(err)
                        .font(.system(size: 14))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .padding(.top, 80)
                }
            }
        }
        .navigationTitle(detail?.title ?? initialTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            defer { isLoading = false }
            do {
                detail = try await CoreBridge.shared.fetchPlaylist(playlistId: playlistId)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Local Playlist View

struct LocalPlaylistDetailView: View {
    let playlistId: UUID

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    private var playlist: LocalPlaylist? {
        library.playlists.first(where: { $0.id == playlistId })
    }

    var body: some View {
        ZStack {
            CrossfadeTheme.bgDeep.ignoresSafeArea()

            if let pl = playlist {
                ScrollView {
                    VStack(spacing: 16) {
                        HStack(spacing: 12) {
                            Button {
                                player.playAll(pl.tracks, shuffled: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(library.accent.primary)
                                    .foregroundColor(.black)
                                    .clipShape(Capsule())
                            }
                            .disabled(pl.tracks.isEmpty)

                            Button {
                                player.playAll(pl.tracks, shuffled: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.system(size: 14, weight: .bold))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .glassSurface(cornerRadius: 20)
                                    .foregroundColor(.white)
                            }
                            .disabled(pl.tracks.isEmpty)
                        }

                        if pl.tracks.isEmpty {
                            Text("No tracks in this playlist yet.")
                                .font(.system(size: 14))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                                .padding(.top, 40)
                        } else {
                            VStack(spacing: 4) {
                                ForEach(pl.tracks) { track in
                                    HStack {
                                        TrackRowView(track: track) {
                                            player.play(track: track, in: pl.tracks)
                                        }
                                        Button(role: .destructive) {
                                            library.removeTrack(track, from: pl.id)
                                        } label: {
                                            Image(systemName: "minus.circle")
                                                .foregroundColor(.red.opacity(0.8))
                                        }
                                        .padding(.trailing, 6)
                                    }
                                }
                            }
                            .padding(8)
                            .glassSurface(cornerRadius: 18)
                        }
                    }
                    .padding(16)
                    .padding(.bottom, player.currentTrack != nil ? 110 : 32)
                }
                .navigationTitle(pl.name)
            }
        }
    }
}
