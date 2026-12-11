import SwiftUI

enum SearchFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case songs = "Songs"
    case albums = "Albums"
    case artists = "Artists"
    var id: String { rawValue }
}

struct SearchView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    @State private var query: String = ""
    @State private var submittedQuery: String = ""
    @State private var filter: SearchFilter = .all
    @State private var suggestions: SuggestResponse?
    @State private var results: SearchAllResponse?
    @State private var isSearching = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.bgDeep.ignoresSafeArea()

                VStack(spacing: 12) {
                    searchInputBar

                    if results != nil {
                        filterPills
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if isSearching {
                                HStack {
                                    Spacer()
                                    ProgressView("Searching YouTube Music…")
                                        .tint(library.accent.primary)
                                        .foregroundColor(CrossfadeTheme.textSecondary)
                                    Spacer()
                                }
                                .padding(.top, 40)
                            } else if let res = results, submittedQuery == query.trimmingCharacters(in: .whitespacesAndNewlines) {
                                resultsContent(res)
                            } else if let sugg = suggestions, (!sugg.queries.isEmpty || !sugg.items.isEmpty) {
                                suggestionsContent(sugg)
                            } else {
                                emptySearchPrompt
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, player.currentTrack != nil ? 110 : 32)
                    }
                }
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: query) {
                await fetchSuggestionsDebounced(for: query)
            }
        }
    }

    private var searchInputBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(CrossfadeTheme.textSecondary)

            TextField("Songs, artists, albums…", text: $query)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .onSubmit {
                    Task { await performSearch(query) }
                }

            if !query.isEmpty {
                Button {
                    query = ""
                    submittedQuery = ""
                    results = nil
                    suggestions = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(CrossfadeTheme.textMuted)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .glassSurface(cornerRadius: 14)
        .padding(.horizontal, 16)
    }

    private var filterPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases) { item in
                    let active = (filter == item)
                    Button {
                        filter = item
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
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

    private var emptySearchPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 40))
                .foregroundColor(library.accent.primary.opacity(0.75))
            Text("Search the full YouTube Music catalog")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
            Text("Play songs with crossfade, browse albums & artists, or download tracks offline.")
                .font(.system(size: 13))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    @ViewBuilder
    private func suggestionsContent(_ sugg: SuggestResponse) -> some View {
        if !sugg.queries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Suggestions")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(CrossfadeTheme.textMuted)

                ForEach(sugg.queries) { sq in
                    Button {
                        query = sq.text
                        Task { await performSearch(sq.text) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: sq.history ? "clock.arrow.circlepath" : "magnifyingglass")
                                .foregroundColor(CrossfadeTheme.textSecondary)
                            Text(sq.text)
                                .font(.system(size: 15))
                                .foregroundColor(.white)
                            Spacer()
                            Image(systemName: "arrow.up.left")
                                .font(.system(size: 12))
                                .foregroundColor(CrossfadeTheme.textMuted)
                        }
                        .padding(.vertical, 9)
                        .padding(.horizontal, 12)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .glassSurface(cornerRadius: 16)
        }

        if !sugg.items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Direct Matches")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(CrossfadeTheme.textMuted)

                ForEach(sugg.items) { item in
                    suggestionItemRow(item)
                }
            }
            .padding(10)
            .glassSurface(cornerRadius: 16)
        }
    }

    @ViewBuilder
    private func suggestionItemRow(_ item: SuggestItem) -> some View {
        if item.kind == "album" {
            NavigationLink {
                AlbumDetailView(browseId: item.id, initialTitle: item.title)
            } label: {
                suggestionRowBody(item)
            }
            .buttonStyle(.plain)
        } else if item.kind == "artist" {
            NavigationLink {
                ArtistDetailView(browseId: item.id, initialName: item.title)
            } label: {
                suggestionRowBody(item)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                let track = Track(
                    id: item.id,
                    title: item.title,
                    artist: item.artist ?? "",
                    album: item.album ?? "",
                    thumbnailUrl: item.thumbnailUrl ?? ""
                )
                player.play(track: track, presentFullPlayer: true)
            } label: {
                suggestionRowBody(item)
            }
            .buttonStyle(.plain)
        }
    }

    private func suggestionRowBody(_ item: SuggestItem) -> some View {
        HStack(spacing: 12) {
            ArtworkImageView(
                url: URL(string: item.thumbnailUrl ?? ""),
                size: 46,
                cornerRadius: item.kind == "artist" ? 23 : 9
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text("\(item.kind.capitalized) · \(item.subtitle ?? item.artist ?? "")")
                    .font(.system(size: 12))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(CrossfadeTheme.textMuted)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func resultsContent(_ res: SearchAllResponse) -> some View {
        if filter == .all, let top = res.top {
            topResultCard(top, songsContext: res.songs)
        }

        if (filter == .all || filter == .songs), !res.songs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Songs")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                VStack(spacing: 4) {
                    ForEach(res.songs) { song in
                        TrackRowView(track: song) {
                            player.play(track: song, in: res.songs)
                        }
                    }
                }
                .padding(8)
                .glassSurface(cornerRadius: 18)
            }
        }

        if (filter == .all || filter == .albums), !res.albums.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Albums")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                ForEach(res.albums) { album in
                    NavigationLink {
                        AlbumDetailView(browseId: album.browseId, initialTitle: album.title)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkImageView(url: album.highResArtworkURL, size: 56, cornerRadius: 10, fallbackIcon: "opticaldisc")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(album.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text([album.artist, album.year].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.system(size: 13))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(CrossfadeTheme.textMuted)
                        }
                        .padding(10)
                        .glassSurface(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if (filter == .all || filter == .artists), !res.artists.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Artists")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                ForEach(res.artists) { artist in
                    NavigationLink {
                        ArtistDetailView(browseId: artist.browseId, initialName: artist.name)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkImageView(url: artist.highResArtworkURL, size: 54, cornerRadius: 27, fallbackIcon: "person.wave.2")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(artist.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                                if !artist.subscribers.isEmpty {
                                    Text(artist.subscribers)
                                        .font(.system(size: 12))
                                        .foregroundColor(CrossfadeTheme.textSecondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(CrossfadeTheme.textMuted)
                        }
                        .padding(10)
                        .glassSurface(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func topResultCard(_ top: SearchTopCard, songsContext: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Top Result")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)

            if top.kind == "album" {
                NavigationLink {
                    AlbumDetailView(browseId: top.id, initialTitle: top.title)
                } label: {
                    topCardBody(top)
                }
                .buttonStyle(.plain)
            } else if top.kind == "artist" {
                NavigationLink {
                    ArtistDetailView(browseId: top.id, initialName: top.title)
                } label: {
                    topCardBody(top)
                }
                .buttonStyle(.plain)
            } else if let track = top.asTrack() {
                Button {
                    let list = [track] + songsContext.filter { $0.id != track.id }
                    player.play(track: track, in: list, presentFullPlayer: true)
                } label: {
                    topCardBody(top)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func topCardBody(_ top: SearchTopCard) -> some View {
        HStack(spacing: 14) {
            ArtworkImageView(
                url: URL(string: (top.thumbnailUrl ?? "").replacingOccurrences(of: "w120-h120", with: "w544-h544")),
                size: 76,
                cornerRadius: top.kind == "artist" ? 38 : 14
            )
            VStack(alignment: .leading, spacing: 5) {
                Text(top.kind.uppercased())
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(library.accent.primary.opacity(0.22))
                    .foregroundColor(library.accent.primary)
                    .clipShape(Capsule())

                Text(top.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text([top.artist ?? "", top.year ?? "", top.subscribers ?? ""]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: (top.kind == "song" || top.kind == "video") ? "play.circle.fill" : "arrow.right.circle.fill")
                .font(.system(size: 34))
                .foregroundColor(library.accent.primary)
        }
        .padding(14)
        .glassSurface(cornerRadius: 18, highlightOpacity: 0.20)
    }

    private func fetchSuggestionsDebounced(for raw: String) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != submittedQuery else { return }
        try? await Task.sleep(nanoseconds: 240_000_000)
        guard !Task.isCancelled else { return }
        if let resp = try? await CoreBridge.shared.suggest(query: trimmed) {
            suggestions = resp
        }
    }

    private func performSearch(_ raw: String) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submittedQuery = trimmed
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }

        do {
            results = try await CoreBridge.shared.searchAll(query: trimmed, limit: 25)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
