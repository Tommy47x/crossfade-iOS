import Foundation
import SwiftUI

private struct PersistedLibrarySnapshot: Codable {
    var likedTracks: [Track] = []
    var playlists: [LocalPlaylist] = []
    var savedAlbums: [AlbumPreview] = []
    var savedArtists: [ArtistPreview] = []
    var history: [Track] = []
    var downloadedTracks: [Track] = []
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var likedTracks: [Track] = []
    @Published private(set) var playlists: [LocalPlaylist] = []
    @Published private(set) var savedAlbums: [AlbumPreview] = []
    @Published private(set) var savedArtists: [ArtistPreview] = []
    @Published private(set) var history: [Track] = []
    @Published private(set) var downloadedTracks: [Track] = []
    @Published var isAuthenticated: Bool = false
    @Published var downloadingIds: Set<String> = []

    // Settings
    @AppStorage("cf_crossfade_sec") var crossfadeSeconds: Double = 4.0
    @AppStorage("cf_auto_cache") var autoCacheAudio: Bool = true
    @AppStorage("cf_auto_radio") var autoRadio: Bool = true
    @AppStorage("cf_lyrics_translate") var lyricsTranslationEnabled: Bool = true
    @AppStorage("cf_lyrics_lang") var lyricsTranslationLang: String = "ro"
    @AppStorage("cf_accent_preset") var accentPresetRaw: String = AccentPreset.electricBlue.rawValue

    // Authoritative track durations (seconds) learned from InnerTube, keyed by videoId.
    private var durationCache: [String: Double] = (UserDefaults.standard.dictionary(forKey: "cf_duration_cache") as? [String: Double]) ?? [:]

    func knownDuration(for videoId: String) -> Double? {
        guard let d = durationCache[videoId], d > 1 else { return nil }
        return d
    }

    func rememberDuration(_ seconds: Double, for videoId: String) {
        guard seconds > 1, !videoId.isEmpty else { return }
        durationCache[videoId] = seconds
        UserDefaults.standard.set(durationCache, forKey: "cf_duration_cache")
    }

    var accent: AccentPreset {
        get { AccentPreset(rawValue: accentPresetRaw) ?? .electricBlue }
        set { accentPresetRaw = newValue.rawValue }
    }

    private let libraryFileURL: URL
    let downloadsDirectory: URL
    let streamCacheDirectory: URL

    init() {
        let fm = FileManager.default
        let supportDir = CoreBridge.shared.appSupportDirectory
        self.libraryFileURL = supportDir.appendingPathComponent("ios_library.json")

        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? supportDir
        self.downloadsDirectory = docs.appendingPathComponent("OfflineAudio", isDirectory: true)

        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? supportDir
        self.streamCacheDirectory = caches.appendingPathComponent("StreamAudioCache", isDirectory: true)

        try? fm.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: streamCacheDirectory, withIntermediateDirectories: true)

        self.isAuthenticated = CoreBridge.shared.isAuthenticated
        loadFromDisk()
    }

    func refreshAuthState() {
        isAuthenticated = CoreBridge.shared.isAuthenticated
    }

    func signOut() {
        CoreBridge.shared.signOut()
        isAuthenticated = false
    }

    // MARK: - Likes

    func isLiked(_ track: Track) -> Bool {
        likedTracks.contains(where: { $0.id == track.id })
    }

    func toggleLike(_ track: Track) {
        let currentlyLiked = isLiked(track)
        if currentlyLiked {
            likedTracks.removeAll(where: { $0.id == track.id })
        } else {
            likedTracks.insert(track, at: 0)
        }
        saveToDisk()

        if isAuthenticated {
            let rating = currentlyLiked ? "INDIFFERENT" : "LIKE"
            Task {
                _ = try? await CoreBridge.shared.rateSong(videoId: track.id, rating: rating)
            }
        }
    }

    // MARK: - History

    func recordPlay(_ track: Track) {
        history.removeAll(where: { $0.id == track.id })
        history.insert(track, at: 0)
        if history.count > 150 {
            history = Array(history.prefix(150))
        }
        saveToDisk()
    }

    func clearHistory() {
        history.removeAll()
        saveToDisk()
    }

    // MARK: - Local Playlists

    func createPlaylist(name: String, initialTrack: Track? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var pl = LocalPlaylist(name: trimmed)
        if let t = initialTrack {
            pl.tracks.append(t)
        }
        playlists.insert(pl, at: 0)
        saveToDisk()
    }

    func deletePlaylist(_ playlist: LocalPlaylist) {
        playlists.removeAll(where: { $0.id == playlist.id })
        saveToDisk()
    }

    func addTrack(_ track: Track, to playlistId: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistId }) else { return }
        if !playlists[idx].tracks.contains(where: { $0.id == track.id }) {
            playlists[idx].tracks.append(track)
            saveToDisk()
        }
    }

    func removeTrack(_ track: Track, from playlistId: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistId }) else { return }
        playlists[idx].tracks.removeAll(where: { $0.id == track.id })
        saveToDisk()
    }

    // MARK: - Saved Albums & Artists

    func isAlbumSaved(_ browseId: String) -> Bool {
        savedAlbums.contains(where: { $0.browseId == browseId })
    }

    func toggleSaveAlbum(_ album: AlbumPreview) {
        if isAlbumSaved(album.browseId) {
            savedAlbums.removeAll(where: { $0.browseId == album.browseId })
        } else {
            savedAlbums.insert(album, at: 0)
        }
        saveToDisk()
    }

    func isArtistSaved(_ browseId: String) -> Bool {
        savedArtists.contains(where: { $0.browseId == browseId })
    }

    func toggleSaveArtist(_ artist: ArtistPreview) {
        if isArtistSaved(artist.browseId) {
            savedArtists.removeAll(where: { $0.browseId == artist.browseId })
        } else {
            savedArtists.insert(artist, at: 0)
        }
        saveToDisk()
    }

    // MARK: - Offline Audio & Stream Cache

    func localAudioURL(for videoId: String) -> URL? {
        let fm = FileManager.default
        let offline = downloadsDirectory.appendingPathComponent("\(videoId).m4a")
        if fm.fileExists(atPath: offline.path) {
            return offline
        }
        let cached = streamCacheDirectory.appendingPathComponent("\(videoId).m4a")
        if fm.fileExists(atPath: cached.path) {
            return cached
        }
        return nil
    }

    func isDownloaded(_ track: Track) -> Bool {
        let offline = downloadsDirectory.appendingPathComponent("\(track.id).m4a")
        return FileManager.default.fileExists(atPath: offline.path)
    }

    func downloadTrackOffline(_ track: Track) async {
        guard !track.id.isEmpty, !downloadingIds.contains(track.id) else { return }
        let dest = downloadsDirectory.appendingPathComponent("\(track.id).m4a")
        if FileManager.default.fileExists(atPath: dest.path) {
            if !downloadedTracks.contains(where: { $0.id == track.id }) {
                downloadedTracks.insert(track, at: 0)
                saveToDisk()
            }
            return
        }

        // Fast path: promote already-cached stream file if present.
        let cached = streamCacheDirectory.appendingPathComponent("\(track.id).m4a")
        if FileManager.default.fileExists(atPath: cached.path) {
            try? FileManager.default.copyItem(at: cached, to: dest)
            downloadedTracks.removeAll(where: { $0.id == track.id })
            downloadedTracks.insert(track, at: 0)
            saveToDisk()
            return
        }

        downloadingIds.insert(track.id)
        defer { downloadingIds.remove(track.id) }

        do {
            let stream = try await CoreBridge.shared.resolveAudio(videoId: track.id)
            guard !stream.hls, let remoteURL = URL(string: stream.url) else { return }
            var req = URLRequest(url: remoteURL)
            req.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
            let (tempURL, resp) = try await URLSession.shared.download(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode < 400 {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tempURL, to: dest)
                downloadedTracks.removeAll(where: { $0.id == track.id })
                downloadedTracks.insert(track, at: 0)
                saveToDisk()
            }
        } catch {
            // Ignore transient offline download errors; UI reflects downloadingIds removal.
        }
    }

    func removeDownload(_ track: Track) {
        let dest = downloadsDirectory.appendingPathComponent("\(track.id).m4a")
        try? FileManager.default.removeItem(at: dest)
        downloadedTracks.removeAll(where: { $0.id == track.id })
        saveToDisk()
    }

    func cacheStreamInBackground(videoId: String, stream: StreamInfo) {
        guard autoCacheAudio, !stream.hls, !videoId.isEmpty else { return }
        if localAudioURL(for: videoId) != nil { return }
        guard let remoteURL = URL(string: stream.url) else { return }
        let dest = streamCacheDirectory.appendingPathComponent("\(videoId).m4a")

        Task.detached(priority: .utility) {
            var req = URLRequest(url: remoteURL)
            req.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (tempURL, resp) = try? await URLSession.shared.download(for: req),
                  let http = resp as? HTTPURLResponse,
                  http.statusCode < 400 else { return }
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: tempURL, to: dest)
        }
    }

    func directorySizeBytes(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearStreamAudioCache() {
        let fm = FileManager.default
        try? fm.removeItem(at: streamCacheDirectory)
        try? fm.createDirectory(at: streamCacheDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Disk Persistence

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: libraryFileURL),
              let snap = try? JSONDecoder().decode(PersistedLibrarySnapshot.self, from: data)
        else { return }
        self.likedTracks = snap.likedTracks
        self.playlists = snap.playlists
        self.savedAlbums = snap.savedAlbums
        self.savedArtists = snap.savedArtists
        self.history = snap.history
        self.downloadedTracks = snap.downloadedTracks.filter { track in
            let path = downloadsDirectory.appendingPathComponent("\(track.id).m4a").path
            return FileManager.default.fileExists(atPath: path)
        }
    }

    private func saveToDisk() {
        let snap = PersistedLibrarySnapshot(
            likedTracks: likedTracks,
            playlists: playlists,
            savedAlbums: savedAlbums,
            savedArtists: savedArtists,
            history: history,
            downloadedTracks: downloadedTracks
        )
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: libraryFileURL, options: [.atomic])
    }
}
