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
            CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

            ScrollView {
                if let album = detail {
                    VStack(spacing: 22) {
                        VStack(spacing: 16) {
                            ArtworkImageView(
                                url: URL(string: (album.thumbnailUrl ?? "").replacingOccurrences(of: "w226-h226", with: "w544-h544")),
                                size: 224,
                                cornerRadius: 18,
                                fallbackIcon: "opticaldisc"
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.28), Color.white.opacity(0.05)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1
                                    )
                            )
                            .shadow(color: Color.black.opacity(0.55), radius: 24, x: 0, y: 14)

                            VStack(spacing: 6) {
                                Text(album.title)
                                    .font(.system(size: 24, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)

                                let trackLabel = album.tracks.count == 1 ? "1 track" : "\(album.tracks.count) tracks"
                                Text([album.artist, album.year ?? "", trackLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.horizontal, 8)

                            HStack(spacing: 10) {
                                Button {
                                    player.playAll(album.tracks, shuffled: false)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .font(.system(size: 15, weight: .bold))
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(library.accent.primary)
                                        .foregroundColor(.black)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(album.tracks.isEmpty)

                                Button {
                                    player.playAll(album.tracks, shuffled: true)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .font(.system(size: 15, weight: .bold))
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(Capsule().fill(Color.white.opacity(0.10)))
                                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                                        .foregroundColor(.white)
                                }
                                .buttonStyle(.plain)
                                .disabled(album.tracks.isEmpty)

                                Button {
                                    library.toggleSaveAlbum(album.asPreview)
                                } label: {
                                    Image(systemName: library.isAlbumSaved(album.browseId) ? "bookmark.fill" : "bookmark")
                                        .font(.system(size: 16, weight: .semibold))
                                        .frame(width: 46, height: 46)
                                        .background(Circle().fill(Color.white.opacity(0.10)))
                                        .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                                        .foregroundColor(library.isAlbumSaved(album.browseId) ? library.accent.primary : .white)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(library.isAlbumSaved(album.browseId) ? "Remove saved album" : "Save album")
                            }
                        }
                        .padding(.top, 6)

                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 1)

                        LazyVStack(spacing: 8) {
                            ForEach(Array(album.tracks.enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    indexNumber: track.trackNumber > 0 ? track.trackNumber : (idx + 1)
                                ) {
                                    player.play(track: track, in: album.tracks)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                } else if isLoading {
                    ProgressView("Loading album...")
                        .tint(library.accent.primary)
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .padding(.top, 80)
                } else if let err = errorMessage {
                    VStack(spacing: 12) {
                        Text("Could not load album")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        Text(err)
                            .font(.system(size: 13))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .multilineTextAlignment(.center)
                        Button {
                            Task { await loadAlbum() }
                        } label: {
                            Text("Try Again")
                                .font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 20)
                                .frame(minHeight: 44)
                                .background(library.accent.primary)
                                .foregroundColor(.black)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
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
            CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

            ScrollView {
                if let artist = detail {
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(spacing: 14) {
                            ArtworkImageView(
                                url: URL(string: (artist.thumbnailUrl ?? "").replacingOccurrences(of: "w120-h120", with: "w544-h544")),
                                size: 164,
                                cornerRadius: 82,
                                fallbackIcon: "person.wave.2"
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.30), Color.white.opacity(0.06)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1
                                    )
                            )
                            .shadow(color: Color.black.opacity(0.55), radius: 22, x: 0, y: 12)

                            VStack(spacing: 5) {
                                Text(artist.name)
                                    .font(.system(size: 26, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)

                                let stats = [artist.subscribers ?? "", artist.monthlyListeners ?? ""]
                                    .filter { !$0.isEmpty }
                                    .joined(separator: " · ")
                                if !stats.isEmpty {
                                    Text(stats)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(CrossfadeTheme.textSecondary)
                                        .multilineTextAlignment(.center)
                                }
                            }

                            HStack(spacing: 10) {
                                if !artist.songs.isEmpty {
                                    Button {
                                        player.playAll(artist.songs, shuffled: false)
                                    } label: {
                                        Label("Play", systemImage: "play.fill")
                                            .font(.system(size: 15, weight: .bold))
                                            .frame(maxWidth: .infinity, minHeight: 46)
                                            .background(library.accent.primary)
                                            .foregroundColor(.black)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        player.startRadio(from: artist.songs[0])
                                    } label: {
                                        Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                                            .font(.system(size: 15, weight: .bold))
                                            .frame(maxWidth: .infinity, minHeight: 46)
                                            .background(Capsule().fill(Color.white.opacity(0.10)))
                                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                                            .foregroundColor(.white)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    library.toggleSaveArtist(artist.asPreview)
                                } label: {
                                    Image(systemName: library.isArtistSaved(artist.browseId) ? "star.fill" : "star")
                                        .font(.system(size: 16, weight: .semibold))
                                        .frame(width: 46, height: 46)
                                        .background(Circle().fill(Color.white.opacity(0.10)))
                                        .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                                        .foregroundColor(library.isArtistSaved(artist.browseId) ? library.accent.primary : .white)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(library.isArtistSaved(artist.browseId) ? "Remove saved artist" : "Save artist")
                            }
                            .padding(.top, 2)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 6)

                        if !artist.songs.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Top Songs")
                                    .font(.system(size: 19, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)

                                LazyVStack(spacing: 8) {
                                    ForEach(artist.songs) { track in
                                        TrackRowView(track: track) {
                                            player.play(track: track, in: artist.songs)
                                        }
                                    }
                                }
                            }
                        }

                        if !artist.albums.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Discography")
                                    .font(.system(size: 19, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 14) {
                                        ForEach(artist.albums) { alb in
                                            NavigationLink {
                                                AlbumDetailView(browseId: alb.browseId, initialTitle: alb.title)
                                            } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    ArtworkImageView(url: alb.highResArtworkURL, size: 138, cornerRadius: 14, fallbackIcon: "opticaldisc")
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
                                                        )
                                                    Text(alb.title)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundColor(.white)
                                                        .lineLimit(1)
                                                    if !alb.year.isEmpty {
                                                        Text(alb.year)
                                                            .font(.system(size: 12))
                                                            .foregroundColor(CrossfadeTheme.textSecondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                .frame(width: 138)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                } else if isLoading {
                    ProgressView("Loading artist...")
                        .tint(library.accent.primary)
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .padding(.top, 80)
                } else if let err = errorMessage {
                    VStack(spacing: 12) {
                        Text("Could not load artist")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        Text(err)
                            .font(.system(size: 13))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .multilineTextAlignment(.center)
                        Button {
                            Task { await loadArtist() }
                        } label: {
                            Text("Try Again")
                                .font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 20)
                                .frame(minHeight: 44)
                                .background(library.accent.primary)
                                .foregroundColor(.black)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                }
            }
        }
        .navigationTitle(detail?.name ?? initialName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadArtist()
        }
    }

    private func loadArtist() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await CoreBridge.shared.fetchArtist(browseId: browseId)
        } catch {
            errorMessage = error.localizedDescription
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
            CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

            ScrollView {
                if let pl = detail {
                    VStack(spacing: 22) {
                        VStack(spacing: 16) {
                            ArtworkImageView(url: pl.artworkURL, size: 204, cornerRadius: 18, fallbackIcon: "music.note.list")
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.05)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            lineWidth: 1
                                        )
                                )
                                .shadow(color: Color.black.opacity(0.55), radius: 22, x: 0, y: 12)

                            VStack(spacing: 5) {
                                Text(pl.title)
                                    .font(.system(size: 22, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)
                                Text(pl.tracks.count == 1 ? "1 track" : "\(pl.tracks.count) tracks")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    player.playAll(pl.tracks, shuffled: false)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .font(.system(size: 15, weight: .bold))
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(library.accent.primary)
                                        .foregroundColor(.black)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(pl.tracks.isEmpty)

                                Button {
                                    player.playAll(pl.tracks, shuffled: true)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .font(.system(size: 15, weight: .bold))
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(Capsule().fill(Color.white.opacity(0.10)))
                                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                                        .foregroundColor(.white)
                                }
                                .buttonStyle(.plain)
                                .disabled(pl.tracks.isEmpty)
                            }
                        }
                        .padding(.top, 6)

                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 1)

                        LazyVStack(spacing: 8) {
                            ForEach(Array(pl.tracks.enumerated()), id: \.offset) { _, track in
                                TrackRowView(track: track) {
                                    player.play(track: track, in: pl.tracks)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                } else if isLoading {
                    ProgressView("Loading playlist...")
                        .tint(library.accent.primary)
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .padding(.top, 80)
                } else if let err = errorMessage {
                    VStack(spacing: 12) {
                        Text("Could not load playlist")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        Text(err)
                            .font(.system(size: 13))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .multilineTextAlignment(.center)
                        Button {
                            Task { await loadPlaylist() }
                        } label: {
                            Text("Try Again")
                                .font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 20)
                                .frame(minHeight: 44)
                                .background(library.accent.primary)
                                .foregroundColor(.black)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                }
            }
        }
        .navigationTitle(detail?.title ?? initialTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadPlaylist()
        }
    }

    private func loadPlaylist() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await CoreBridge.shared.fetchPlaylist(playlistId: playlistId)
        } catch {
            errorMessage = error.localizedDescription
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
            CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

            if let pl = playlist {
                ScrollView {
                    VStack(spacing: 20) {
                        HStack(spacing: 10) {
                            Button {
                                player.playAll(pl.tracks, shuffled: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.system(size: 15, weight: .bold))
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .background(pl.tracks.isEmpty ? library.accent.primary.opacity(0.35) : library.accent.primary)
                                    .foregroundColor(.black)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(pl.tracks.isEmpty)

                            Button {
                                player.playAll(pl.tracks, shuffled: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.system(size: 15, weight: .bold))
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .background(Capsule().fill(Color.white.opacity(0.10)))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                                    .foregroundColor(pl.tracks.isEmpty ? CrossfadeTheme.textSecondary : .white)
                            }
                            .buttonStyle(.plain)
                            .disabled(pl.tracks.isEmpty)
                        }

                        if pl.tracks.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "music.note.list")
                                    .font(.system(size: 26, weight: .medium))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                Text("This playlist is empty")
                                    .font(.system(size: 16, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)
                                Text("Open any song's menu and choose Add to Playlist to add tracks here.")
                                    .font(.system(size: 13))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                            .padding(.horizontal, 20)
                            .cardSurface(cornerRadius: 16)
                        } else {
                            LazyVStack(spacing: 8) {
                                ForEach(Array(pl.tracks.enumerated()), id: \.offset) { _, track in
                                    HStack(spacing: 6) {
                                        TrackRowView(track: track) {
                                            player.play(track: track, in: pl.tracks)
                                        }
                                        Button(role: .destructive) {
                                            library.removeTrack(track, from: pl.id)
                                        } label: {
                                            Image(systemName: "minus.circle")
                                                .font(.system(size: 18, weight: .medium))
                                                .foregroundColor(.red.opacity(0.85))
                                                .frame(width: 44, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Remove \(track.title) from playlist")
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                }
                .navigationTitle(pl.name)
            }
        }
    }
}
