import SwiftUI

enum CrossfadeTheme {
    static let bgDeep = Color(red: 0.04, green: 0.045, blue: 0.075)
    static let bgElevated = Color(red: 0.085, green: 0.095, blue: 0.145)
    static let glassFill = Color.white.opacity(0.065)
    static let glassBorder = Color.white.opacity(0.13)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.64)
    static let textMuted = Color.white.opacity(0.40)
}

struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    var highlightOpacity: Double = 0.14

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(CrossfadeTheme.glassFill)
                    .background(
                        .ultraThinMaterial,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(highlightOpacity * 1.5),
                                Color.white.opacity(highlightOpacity * 0.35)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
    }
}

extension View {
    func glassSurface(cornerRadius: CGFloat = 18, highlightOpacity: Double = 0.14) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius, highlightOpacity: highlightOpacity))
    }
}

// MARK: - Artwork Thumbnail View

struct ArtworkImageView: View {
    let url: URL?
    var size: CGFloat = 52
    var cornerRadius: CGFloat = 10
    var fallbackIcon: String = "music.note"

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.14, green: 0.16, blue: 0.26),
                            Color(red: 0.08, green: 0.09, blue: 0.15)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: fallbackIcon)
                        .font(.system(size: size * 0.36, weight: .semibold))
                        .foregroundColor(.white.opacity(0.45))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
        )
    }
}

// MARK: - Reusable Track Row

struct TrackRowView: View {
    let track: Track
    var indexNumber: Int? = nil
    let onTap: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var showPlaylistPicker = false

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id
    }

    var body: some View {
        HStack(spacing: 12) {
            if let idx = indexNumber {
                Text("\(idx)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(isCurrent ? library.accent.primary : CrossfadeTheme.textMuted)
                    .frame(width: 24)
            } else {
                ZStack {
                    ArtworkImageView(url: track.highResArtworkURL, size: 50, cornerRadius: 10)
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.48))
                            .frame(width: 50, height: 50)
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(library.accent.primary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 15, weight: isCurrent ? .bold : .medium))
                    .foregroundColor(isCurrent ? library.accent.primary : CrossfadeTheme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if library.isDownloaded(track) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(library.accent.primary)
                    } else if library.downloadingIds.contains(track.id) {
                        ProgressView()
                            .scaleEffect(0.55)
                            .frame(width: 12, height: 12)
                    }

                    Text(subtitleText)
                        .font(.system(size: 13))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if !track.formattedDuration.isEmpty {
                Text(track.formattedDuration)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(CrossfadeTheme.textMuted)
            }

            Menu {
                trackMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isCurrent ? library.accent.primary.opacity(0.12) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .contextMenu {
            trackMenuItems
        }
        .sheet(isPresented: $showPlaylistPicker) {
            AddToPlaylistSheet(track: track)
        }
    }

    private var subtitleText: String {
        if track.album.isEmpty {
            return track.artist
        }
        return "\(track.artist) · \(track.album)"
    }

    @ViewBuilder
    private var trackMenuItems: some View {
        Button {
            player.enqueueNext(track)
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            player.appendToQueue(track)
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }

        Button {
            player.startRadio(from: track)
        } label: {
            Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
        }

        Divider()

        Button {
            library.toggleLike(track)
        } label: {
            Label(
                library.isLiked(track) ? "Remove from Liked" : "Like Song",
                systemImage: library.isLiked(track) ? "heart.slash" : "heart"
            )
        }

        Button {
            showPlaylistPicker = true
        } label: {
            Label("Add to Playlist…", systemImage: "music.note.list")
        }

        if library.isDownloaded(track) {
            Button(role: .destructive) {
                library.removeDownload(track)
            } label: {
                Label("Remove Offline Download", systemImage: "trash")
            }
        } else {
            Button {
                Task { await library.downloadTrackOffline(track) }
            } label: {
                Label("Download Offline (.m4a)", systemImage: "arrow.down.circle")
            }
        }
    }
}

// MARK: - Add to Local Playlist Sheet

struct AddToPlaylistSheet: View {
    let track: Track
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newPlaylistName = ""

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.bgDeep.ignoresSafeArea()
                List {
                    Section("New Playlist") {
                        HStack {
                            TextField("Playlist title", text: $newPlaylistName)
                            Button("Create") {
                                library.createPlaylist(name: newPlaylistName, initialTrack: track)
                                dismiss()
                            }
                            .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if !library.playlists.isEmpty {
                        Section("Your Playlists") {
                            ForEach(library.playlists) { pl in
                                Button {
                                    library.addTrack(track, to: pl.id)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Image(systemName: "music.note.list")
                                            .foregroundColor(library.accent.primary)
                                        Text(pl.name)
                                            .foregroundColor(.white)
                                        Spacer()
                                        Text("\(pl.tracks.count)")
                                            .foregroundColor(CrossfadeTheme.textMuted)
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
