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

    @FocusState private var isSearchFocused: Bool
    @State private var query: String = ""
    @State private var submittedQuery: String = ""
    @State private var filter: SearchFilter = .all
    @State private var suggestions: SuggestResponse?
    @State private var results: SearchAllResponse?
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var searchHistory: [String] = SearchView.loadHistory()

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

                VStack(spacing: 12) {
                    searchInputBar

                    if results != nil && errorMessage == nil && !isSearching {
                        filterPills
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if isSearching {
                                loadingState
                            } else if let error = errorMessage {
                                errorState(error)
                            } else if let res = results, submittedQuery == trimmedQuery, !submittedQuery.isEmpty {
                                resultsContent(res)
                            } else if let sugg = suggestions, !trimmedQuery.isEmpty, (!sugg.queries.isEmpty || !sugg.items.isEmpty) {
                                suggestionsContent(sugg)
                            } else {
                                emptySearchPrompt
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
                .padding(.top, 6)
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: query) {
                await fetchSuggestionsDebounced(for: query)
            }
        }
    }

    // MARK: - Search Input Bar

    private var searchInputBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(isSearchFocused ? library.accent.primary : CrossfadeTheme.textSecondary)
                    .accessibilityHidden(true)

                TextField("Songs, artists, albums", text: $query)
                    .focused($isSearchFocused)
                    .font(.system(size: 16))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                    .tint(library.accent.primary)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .submitLabel(.search)
                    .onSubmit {
                        isSearchFocused = false
                        Task { await performSearch(query) }
                    }

                if !query.isEmpty {
                    Button {
                        clearSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, query.isEmpty ? 16 : 4)
            .frame(minHeight: 46)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(isSearchFocused ? 0.11 : 0.075))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isSearchFocused ? library.accent.primary.opacity(0.85) : Color.white.opacity(0.14),
                        lineWidth: isSearchFocused ? 1.5 : 1
                    )
            )

            if isSearchFocused {
                Button("Cancel") {
                    isSearchFocused = false
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(library.accent.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: isSearchFocused)
        .padding(.horizontal, 16)
    }

    // MARK: - Filter Pills

    private var filterPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases) { item in
                    let active = (filter == item)
                    Button {
                        isSearchFocused = false
                        filter = item
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 36)
                            .background(
                                active
                                    ? AnyShapeStyle(library.accent.primary)
                                    : AnyShapeStyle(Color.white.opacity(0.09))
                            )
                            .foregroundColor(active ? .black : CrossfadeTheme.textPrimary)
                            .clipShape(Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Loading, Error & Empty States

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
                .tint(library.accent.primary)
            Text("Searching for \"\(submittedQuery)\"...")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 32, weight: .medium))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .accessibilityHidden(true)

            Text("Search failed")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(CrossfadeTheme.textPrimary)

            Text(message)
                .font(.system(size: 14))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)

            Button {
                Task { await performSearch(submittedQuery.isEmpty ? query : submittedQuery) }
            } label: {
                Text("Try Again")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 22)
                    .frame(minHeight: 44)
                    .background(library.accent.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    private var emptySearchPrompt: some View {
        Group {
            if searchHistory.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .accessibilityHidden(true)

                    Text("Search YouTube Music")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textPrimary)

                    Text("Find songs, albums, and artists to play with crossfade or save offline.")
                        .font(.system(size: 14))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 64)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Recent Searches")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                        Spacer()
                        Button("Clear All") {
                            searchHistory = []
                            Self.saveHistory([])
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(library.accent.primary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }

                    SearchChipFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(searchHistory, id: \.self) { item in
                            recentSearchChip(item)
                        }
                    }
                }
            }
        }
    }

    private func recentSearchChip(_ item: String) -> some View {
        HStack(spacing: 0) {
            Button {
                query = item
                isSearchFocused = false
                Task { await performSearch(item) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .accessibilityHidden(true)
                    Text(item)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                searchHistory.removeAll { $0 == item }
                Self.saveHistory(searchHistory)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item) from recent searches")
        }
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.08))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        )
    }

    // MARK: - Suggestions (Direct Matches above Suggestions)

    @ViewBuilder
    private func suggestionsContent(_ sugg: SuggestResponse) -> some View {
        if !sugg.items.isEmpty {
            Text("Direct Matches")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .padding(.top, 2)

            VStack(spacing: 0) {
                ForEach(Array(sugg.items.enumerated()), id: \.element.id) { idx, item in
                    suggestionItemRow(item)
                    if idx < sugg.items.count - 1 {
                        Divider()
                            .overlay(Color.white.opacity(0.08))
                            .padding(.leading, 72)
                    }
                }
            }
            .cardSurface(cornerRadius: 16)
        }

        if !sugg.queries.isEmpty {
            Text("Suggestions")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .padding(.top, sugg.items.isEmpty ? 2 : 6)

            VStack(spacing: 0) {
                ForEach(Array(sugg.queries.enumerated()), id: \.element.id) { idx, sq in
                    Button {
                        query = sq.text
                        isSearchFocused = false
                        Task { await performSearch(sq.text) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: sq.history ? "clock.arrow.circlepath" : "magnifyingglass")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                                .frame(width: 20)
                                .accessibilityHidden(true)

                            Text(sq.text)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(CrossfadeTheme.textPrimary)
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            Image(systemName: "arrow.up.left")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < sugg.queries.count - 1 {
                        Divider()
                            .overlay(Color.white.opacity(0.08))
                            .padding(.leading, 46)
                    }
                }
            }
            .cardSurface(cornerRadius: 16)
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
                isSearchFocused = false
                let track = Track(
                    id: item.id,
                    title: item.title,
                    artist: item.artist ?? "",
                    album: item.album ?? "",
                    thumbnailUrl: item.thumbnailUrl ?? ""
                )
                player.startRadio(from: track, presentFullPlayer: true)
            } label: {
                suggestionRowBody(item)
            }
            .buttonStyle(.plain)
        }
    }

    private func suggestionRowBody(_ item: SuggestItem) -> some View {
        let detail = [item.kind.capitalized, item.subtitle ?? item.artist ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return HStack(spacing: 12) {
            ArtworkImageView(
                url: URL(string: item.thumbnailUrl ?? ""),
                size: 48,
                cornerRadius: item.kind == "artist" ? 24 : 10,
                fallbackIcon: item.kind == "artist" ? "person.wave.2" : (item.kind == "album" ? "opticaldisc" : "music.note")
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                    .lineLimit(1)

                Text(detail)
                    .font(.system(size: 13))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: (item.kind == "album" || item.kind == "artist") ? "chevron.right" : "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 64)
        .contentShape(Rectangle())
    }

    // MARK: - Search Results

    private func hasVisibleResults(in res: SearchAllResponse) -> Bool {
        switch filter {
        case .all:
            return res.top != nil || !res.songs.isEmpty || !res.albums.isEmpty || !res.artists.isEmpty
        case .songs:
            return !res.songs.isEmpty
        case .albums:
            return !res.albums.isEmpty
        case .artists:
            return !res.artists.isEmpty
        }
    }

    private func hasAnyResults(in res: SearchAllResponse) -> Bool {
        res.top != nil || !res.songs.isEmpty || !res.albums.isEmpty || !res.artists.isEmpty
    }

    @ViewBuilder
    private func resultsContent(_ res: SearchAllResponse) -> some View {
        if !hasVisibleResults(in: res) {
            noResultsState(canShowAll: filter != .all && hasAnyResults(in: res))
        } else {
            if filter == .all, let top = res.top {
                topResultCard(top)
            }

            if (filter == .all || filter == .songs), !res.songs.isEmpty {
                Text("Songs")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                    .padding(.top, 4)

                ForEach(res.songs) { song in
                    TrackRowView(track: song) {
                        isSearchFocused = false
                        player.play(track: song, in: res.songs, presentFullPlayer: false)
                    }
                }
            }

            if (filter == .all || filter == .albums), !res.albums.isEmpty {
                Text("Albums")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                    .padding(.top, 6)

                VStack(spacing: 0) {
                    ForEach(Array(res.albums.enumerated()), id: \.element.id) { idx, album in
                        NavigationLink {
                            AlbumDetailView(browseId: album.browseId, initialTitle: album.title)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkImageView(url: album.highResArtworkURL, size: 54, cornerRadius: 10, fallbackIcon: "opticaldisc")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(album.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(CrossfadeTheme.textPrimary)
                                        .lineLimit(1)
                                    Text([album.artist, album.year].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.system(size: 13))
                                        .foregroundColor(CrossfadeTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(minHeight: 72)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < res.albums.count - 1 {
                            Divider()
                                .overlay(Color.white.opacity(0.08))
                                .padding(.leading, 78)
                        }
                    }
                }
                .cardSurface(cornerRadius: 16)
            }

            if (filter == .all || filter == .artists), !res.artists.isEmpty {
                Text("Artists")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                    .padding(.top, 6)

                VStack(spacing: 0) {
                    ForEach(Array(res.artists.enumerated()), id: \.element.id) { idx, artist in
                        NavigationLink {
                            ArtistDetailView(browseId: artist.browseId, initialName: artist.name)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkImageView(url: artist.highResArtworkURL, size: 52, cornerRadius: 26, fallbackIcon: "person.wave.2")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(artist.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(CrossfadeTheme.textPrimary)
                                        .lineLimit(1)
                                    if !artist.subscribers.isEmpty {
                                        Text(artist.subscribers)
                                            .font(.system(size: 13))
                                            .foregroundColor(CrossfadeTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(minHeight: 70)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < res.artists.count - 1 {
                            Divider()
                                .overlay(Color.white.opacity(0.08))
                                .padding(.leading, 76)
                        }
                    }
                }
                .cardSurface(cornerRadius: 16)
            }
        }
    }

    private func noResultsState(canShowAll: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 32, weight: .medium))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .accessibilityHidden(true)

            Text(canShowAll ? "No \(filter.rawValue.lowercased()) found" : "No results for \"\(submittedQuery)\"")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(CrossfadeTheme.textPrimary)
                .multilineTextAlignment(.center)

            Text(canShowAll
                 ? "Try switching to All to see other matches for \"\(submittedQuery)\"."
                 : "Check the spelling or try a different song, album, or artist name.")
                .font(.system(size: 14))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if canShowAll {
                Button {
                    filter = .all
                } label: {
                    Text("Show All Results")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(library.accent.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            } else {
                Button {
                    clearSearch()
                    isSearchFocused = true
                } label: {
                    Text("Clear Search")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(library.accent.primary)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(Color.white.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 52)
    }

    @ViewBuilder
    private func topResultCard(_ top: SearchTopCard) -> some View {
        Text("Top Result")
            .font(.system(size: 18, weight: .bold, design: .rounded))
            .foregroundColor(CrossfadeTheme.textPrimary)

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
                isSearchFocused = false
                let related = (results?.songs ?? []).filter { $0.id != track.id }
                let queue = [track] + related
                if queue.count > 1 {
                    player.play(track: track, in: queue, presentFullPlayer: true)
                } else {
                    player.startRadio(from: track, presentFullPlayer: true)
                }
            } label: {
                topCardBody(top)
            }
            .buttonStyle(.plain)
        }
    }

    private func topCardBody(_ top: SearchTopCard) -> some View {
        let subtitle = [top.artist ?? "", top.year ?? "", top.subscribers ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return HStack(spacing: 14) {
            ArtworkImageView(
                url: URL(string: (top.thumbnailUrl ?? "").replacingOccurrences(of: "w120-h120", with: "w544-h544")),
                size: 72,
                cornerRadius: top.kind == "artist" ? 36 : 12,
                fallbackIcon: top.kind == "artist" ? "person.wave.2" : (top.kind == "album" ? "opticaldisc" : "music.note")
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(top.kind.capitalized)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(library.accent.primary)

                Text(top.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(CrossfadeTheme.textPrimary)
                    .lineLimit(1)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Image(systemName: (top.kind == "song" || top.kind == "video") ? "play.circle.fill" : "chevron.right.circle.fill")
                .font(.system(size: 32))
                .foregroundColor(library.accent.primary)
                .accessibilityHidden(true)
        }
        .padding(14)
        .frame(minHeight: 96)
        .contentShape(Rectangle())
        .cardSurface(cornerRadius: 18)
    }

    // MARK: - Actions & Data

    private func clearSearch() {
        query = ""
        submittedQuery = ""
        results = nil
        suggestions = nil
        errorMessage = nil
        filter = .all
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
        recordHistory(trimmed)
        submittedQuery = trimmed
        filter = .all
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }

        do {
            results = try await CoreBridge.shared.searchAll(query: trimmed, limit: 25)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func recordHistory(_ term: String) {
        var updated = searchHistory.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        updated.insert(term, at: 0)
        if updated.count > 15 { updated = Array(updated.prefix(15)) }
        searchHistory = updated
        Self.saveHistory(updated)
    }

    private static let historyKey = "crossfade_search_history"

    private static func loadHistory() -> [String] {
        UserDefaults.standard.stringArray(forKey: historyKey) ?? []
    }

    private static func saveHistory(_ items: [String]) {
        UserDefaults.standard.set(items, forKey: historyKey)
    }
}

// MARK: - Wrapping Chip Layout (iOS 16+)

private struct SearchChipFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            lineHeight = max(lineHeight, size.height)
            currentX += size.width + horizontalSpacing
        }

        return CGSize(
            width: proposal.width ?? currentX,
            height: currentY + lineHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            lineHeight = max(lineHeight, size.height)
            currentX += size.width + horizontalSpacing
        }
    }
}
