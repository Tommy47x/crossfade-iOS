import Foundation
import Network
import SwiftUI
import WebKit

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
    @Published private(set) var playCounts: [String: Int] = (UserDefaults.standard.dictionary(forKey: "cf_stats_play_counts") as? [String: Int]) ?? [:]
    @Published private(set) var artistPlayCounts: [String: Int] = (UserDefaults.standard.dictionary(forKey: "cf_stats_artist_counts") as? [String: Int]) ?? [:]
    @Published private(set) var totalListeningSeconds: Double = UserDefaults.standard.double(forKey: "cf_stats_total_sec")
    @Published private(set) var statsTracks: [String: Track] = [:]
    private var unsavedListeningDelta: Double = 0
    @Published private(set) var downloadedTracks: [Track] = []
    @Published private(set) var downloadedIds: Set<String> = []
    @Published var isAuthenticated: Bool = false
    @Published var downloadingIds: Set<String> = []
    @Published var downloadError: String?
    @Published private(set) var isOnWiFi: Bool = false

    // Settings
    @AppStorage("cf_crossfade_sec") var crossfadeSeconds: Double = 4.0
    @AppStorage("cf_auto_cache") var autoCacheAudio: Bool = true
    @AppStorage("cf_auto_radio") var autoRadio: Bool = true
    @AppStorage("cf_wifi_auto_download") var wifiAutoDownloadLiked: Bool = false
    @AppStorage("cf_stream_cache_limit_mb") var streamCacheLimitMB: Int = 1024
    @AppStorage("cf_lyrics_translate") var lyricsTranslationEnabled: Bool = true
    @AppStorage("cf_lyrics_lang") var lyricsTranslationLang: String = "ro"
    @AppStorage("cf_lyrics_font_size") var lyricsFontSize: Double = 25.0
    @AppStorage("cf_accent_preset") var accentPresetRaw: String = AccentPreset.electricBlue.rawValue
    @AppStorage("cf_bg_theme") var backgroundThemeRaw: String = BackgroundTheme.darkObsidian.rawValue
    @AppStorage("cf_dynamic_colors") var dynamicArtworkColors: Bool = true

    var accent: AccentPreset {
        get { AccentPreset(rawValue: accentPresetRaw) ?? .electricBlue }
        set { accentPresetRaw = newValue.rawValue }
    }

    var backgroundTheme: BackgroundTheme {
        get { BackgroundTheme(rawValue: backgroundThemeRaw) ?? .darkObsidian }
        set { backgroundThemeRaw = newValue.rawValue }
    }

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

    private let libraryFileURL: URL
    let downloadsDirectory: URL
    let streamCacheDirectory: URL
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.crossfade.network.monitor", qos: .utility)
    private var wifiSyncTask: Task<Void, Never>?

    private static let downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()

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
        if let rawStatsTracks = UserDefaults.standard.data(forKey: "cf_stats_tracks_v1"),
           let decoded = try? JSONDecoder().decode([String: Track].self, from: rawStatsTracks) {
            self.statsTracks = decoded
        }
        loadFromDisk()
        enforceStreamCacheLimitAsync()
        startNetworkMonitor()
    }

    deinit {
        pathMonitor.cancel()
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = (path.status == .satisfied) && !path.isExpensive && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let becameWiFi = wifi && !self.isOnWiFi
                self.isOnWiFi = wifi
                if becameWiFi && self.wifiAutoDownloadLiked {
                    self.syncLikedDownloadsIfNeeded()
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    func syncLikedDownloadsIfNeeded() {
        guard wifiAutoDownloadLiked && isOnWiFi && wifiSyncTask == nil else { return }
        wifiSyncTask = Task {
            defer { self.wifiSyncTask = nil }
            for track in self.likedTracks {
                guard self.wifiAutoDownloadLiked && self.isOnWiFi && !Task.isCancelled else { break }
                if !self.isDownloaded(track) && !self.downloadingIds.contains(track.id) {
                    await self.downloadTrackOffline(track)
                }
            }
        }
    }

    func refreshAuthState() {
        isAuthenticated = CoreBridge.shared.isAuthenticated
    }

    func signOut() {
        CoreBridge.shared.signOut()
        isAuthenticated = false
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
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
            if wifiAutoDownloadLiked && isOnWiFi && !isDownloaded(track) {
                Task { await downloadTrackOffline(track) }
            }
        }
        saveToDisk()

        if isAuthenticated {
            let rating = currentlyLiked ? "INDIFFERENT" : "LIKE"
            Task {
                _ = try? await CoreBridge.shared.rateSong(videoId: track.id, rating: rating)
            }
        }
    }

    // MARK: - History & Accurate Listening Stats

    func recordTrackStarted(_ track: Track) {
        history.removeAll(where: { $0.id == track.id })
        history.insert(track, at: 0)
        if history.count > 150 {
            history = Array(history.prefix(150))
        }
        saveToDisk()
    }

    func addListeningTime(_ deltaSeconds: Double, persistImmediately: Bool = false) {
        guard deltaSeconds.isFinite, deltaSeconds > 0 else { return }
        totalListeningSeconds += deltaSeconds
        unsavedListeningDelta += deltaSeconds
        if persistImmediately || unsavedListeningDelta >= 5.0 {
            unsavedListeningDelta = 0
            UserDefaults.standard.set(totalListeningSeconds, forKey: "cf_stats_total_sec")
        }
    }

    func flushListeningStats() {
        guard unsavedListeningDelta > 0 else { return }
        unsavedListeningDelta = 0
        UserDefaults.standard.set(totalListeningSeconds, forKey: "cf_stats_total_sec")
    }

    func recordQualifiedPlay(_ track: Track) {
        playCounts[track.id, default: 0] += 1
        if !track.artist.isEmpty {
            artistPlayCounts[track.artist, default: 0] += 1
        }
        statsTracks[track.id] = track
        if statsTracks.count > 200 {
            let overflow = statsTracks.count - 200
            let keysToDrop = statsTracks.keys
                .sorted { (playCounts[$0] ?? 0) < (playCounts[$1] ?? 0) }
                .prefix(overflow)
            for key in keysToDrop {
                statsTracks.removeValue(forKey: key)
            }
        }
        UserDefaults.standard.set(playCounts, forKey: "cf_stats_play_counts")
        UserDefaults.standard.set(artistPlayCounts, forKey: "cf_stats_artist_counts")
        if let encoded = try? JSONEncoder().encode(statsTracks) {
            UserDefaults.standard.set(encoded, forKey: "cf_stats_tracks_v1")
        }
    }

    func resetListeningStats() {
        playCounts = [:]
        artistPlayCounts = [:]
        totalListeningSeconds = 0
        statsTracks = [:]
        unsavedListeningDelta = 0
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "cf_stats_play_counts")
        defaults.removeObject(forKey: "cf_stats_artist_counts")
        defaults.removeObject(forKey: "cf_stats_total_sec")
        defaults.removeObject(forKey: "cf_stats_tracks_v1")
    }

    func trackForStats(id: String) -> Track? {
        if let cached = statsTracks[id] { return cached }
        if let t = history.first(where: { $0.id == id }) { return t }
        if let t = likedTracks.first(where: { $0.id == id }) { return t }
        if let t = downloadedTracks.first(where: { $0.id == id }) { return t }
        for pl in playlists {
            if let t = pl.tracks.first(where: { $0.id == id }) { return t }
        }
        return nil
    }

    func artworkURLForArtist(_ artist: String) -> URL? {
        let needle = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        if let saved = savedArtists.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle }),
           let url = saved.highResArtworkURL {
            return url
        }
        if let t = statsTracks.values.first(where: { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle }),
           let url = t.highResArtworkURL {
            return url
        }
        if let t = history.first(where: { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle }),
           let url = t.highResArtworkURL {
            return url
        }
        if let t = likedTracks.first(where: { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle }),
           let url = t.highResArtworkURL {
            return url
        }
        if let t = downloadedTracks.first(where: { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle }),
           let url = t.highResArtworkURL {
            return url
        }
        return nil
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

    // MARK: - Offline Audio & LRU Stream Cache

    nonisolated static func sanitizedVideoId(_ raw: String) -> String? {
        guard raw.count == 11 else { return nil }
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 48 && v <= 57)   // 0-9
                || (v >= 65 && v <= 90)     // A-Z
                || (v >= 97 && v <= 122)    // a-z
                || v == 95 || v == 45       // _ -
            if !ok { return nil }
        }
        return raw
    }

    nonisolated static func safeAudioFileURL(in directory: URL, videoId: String) -> URL? {
        guard let safeId = sanitizedVideoId(videoId) else { return nil }
        let baseDir = directory.standardizedFileURL
        let basePrefix = baseDir.path.hasSuffix("/") ? baseDir.path : (baseDir.path + "/")
        let candidate = baseDir.appendingPathComponent("\(safeId).m4a").standardizedFileURL
        guard candidate.path.hasPrefix(basePrefix) else { return nil }
        return candidate
    }

    func localAudioURL(for videoId: String) -> URL? {
        let fm = FileManager.default
        if let offline = Self.safeAudioFileURL(in: downloadsDirectory, videoId: videoId),
           fm.fileExists(atPath: offline.path) {
            return offline
        }
        if let cached = Self.safeAudioFileURL(in: streamCacheDirectory, videoId: videoId),
           fm.fileExists(atPath: cached.path) {
            // Touch modification date for LRU freshness.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
            return cached
        }
        return nil
    }

    func isDownloaded(_ track: Track) -> Bool {
        downloadedIds.contains(track.id)
    }

    func downloadTrackOffline(_ track: Track) async {
        guard let dest = Self.safeAudioFileURL(in: downloadsDirectory, videoId: track.id),
              !downloadingIds.contains(track.id) else {
            if Self.sanitizedVideoId(track.id) == nil {
                downloadError = "Invalid track identifier."
            }
            return
        }
        downloadError = nil
        let fm = FileManager.default
        try? fm.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)

        if fm.fileExists(atPath: dest.path) {
            downloadedIds.insert(track.id)
            if !downloadedTracks.contains(where: { $0.id == track.id }) {
                downloadedTracks.insert(track, at: 0)
                saveToDisk()
            }
            return
        }

        // Fast path: promote already-cached stream file if valid (> 16 KB).
        if let cached = Self.safeAudioFileURL(in: streamCacheDirectory, videoId: track.id),
           fm.fileExists(atPath: cached.path),
           let attrs = try? fm.attributesOfItem(atPath: cached.path),
           let size = attrs[.size] as? NSNumber, size.int64Value > 16 * 1024 {
            do {
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: cached, to: dest)
                downloadedIds.insert(track.id)
                downloadedTracks.removeAll(where: { $0.id == track.id })
                downloadedTracks.insert(track, at: 0)
                saveToDisk()
                return
            } catch {
                try? fm.removeItem(at: dest)
            }
        }

        downloadingIds.insert(track.id)
        defer { downloadingIds.remove(track.id) }

        do {
            let stream = try await CoreBridge.shared.resolveAudio(videoId: track.id)
            if let dur = stream.durationSec, dur > 1 {
                rememberDuration(dur, for: track.id)
            }
            guard !stream.hls else {
                downloadError = "Track uses HLS stream only; offline .m4a unavailable."
                return
            }
            guard let remoteURL = URL(string: stream.url) else {
                downloadError = "Invalid download URL."
                return
            }
            try await Self.downloadAudioFile(from: remoteURL, userAgent: stream.userAgent, to: dest)
            downloadedIds.insert(track.id)
            downloadedTracks.removeAll(where: { $0.id == track.id })
            downloadedTracks.insert(track, at: 0)
            saveToDisk()
        } catch {
            downloadError = "Download failed: \(error.localizedDescription)"
        }
    }

    func removeDownload(_ track: Track) {
        if let dest = Self.safeAudioFileURL(in: downloadsDirectory, videoId: track.id) {
            try? FileManager.default.removeItem(at: dest)
        }
        downloadedIds.remove(track.id)
        downloadedTracks.removeAll(where: { $0.id == track.id })
        saveToDisk()
    }

    func cacheStreamInBackground(videoId: String, stream: StreamInfo) {
        guard autoCacheAudio, !stream.hls,
              let dest = Self.safeAudioFileURL(in: streamCacheDirectory, videoId: videoId) else { return }
        if localAudioURL(for: videoId) != nil { return }
        guard let remoteURL = URL(string: stream.url) else { return }
        let limitBytes = Int64(max(128, streamCacheLimitMB)) * 1024 * 1024
        let cacheDir = streamCacheDirectory

        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try? await Self.downloadAudioFile(from: remoteURL, userAgent: stream.userAgent, to: dest)
            Self.trimDirectoryLRU(cacheDir, maxBytes: limitBytes)
        }
    }

    private nonisolated static func isYouTubeOrGoogleVideoHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "youtube.com"
            || lower.hasSuffix(".youtube.com")
            || lower == "googlevideo.com"
            || lower.hasSuffix(".googlevideo.com")
    }

    private nonisolated static func downloadAudioFile(from url: URL, userAgent: String, to dest: URL) async throws {
        guard url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else {
            throw CoreError.backend("Blocked insecure audio URL")
        }
        let cleanUA = String(userAgent.unicodeScalars.filter { $0.value != 10 && $0.value != 13 && $0.value != 0 })
        var req = URLRequest(url: url)
        if !cleanUA.isEmpty {
            req.setValue(cleanUA, forHTTPHeaderField: "User-Agent")
        }
        if isYouTubeOrGoogleVideoHost(host) {
            req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        }

        let (tempURL, resp) = try await downloadSession.download(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw CoreError.backend("HTTP \(http.statusCode)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 4096 else {
            throw CoreError.backend("Empty audio payload")
        }

        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        do {
            try fm.moveItem(at: tempURL, to: dest)
        } catch {
            // Fallback across containers/volumes when APFS move across mountpoints fails.
            try fm.copyItem(at: tempURL, to: dest)
            try? fm.removeItem(at: tempURL)
        }
    }

    private func enforceStreamCacheLimitAsync() {
        let limitBytes = Int64(max(128, streamCacheLimitMB)) * 1024 * 1024
        let cacheDir = streamCacheDirectory
        Task.detached(priority: .background) {
            Self.trimDirectoryLRU(cacheDir, maxBytes: limitBytes)
        }
    }

    private nonisolated static func trimDirectoryLRU(_ dir: URL, maxBytes: Int64) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct Entry {
            let url: URL
            let size: Int64
            let date: Date
        }

        var entries: [Entry] = []
        var total: Int64 = 0
        for u in urls {
            guard let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
            let sz = Int64(vals.fileSize ?? 0)
            let dt = vals.contentModificationDate ?? Date.distantPast
            entries.append(Entry(url: u, size: sz, date: dt))
            total += sz
        }

        guard total > maxBytes else { return }
        let sorted = entries.sorted { $0.date < $1.date }
        for item in sorted where total > maxBytes {
            try? fm.removeItem(at: item.url)
            total -= item.size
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
            guard let fileURL = Self.safeAudioFileURL(in: downloadsDirectory, videoId: track.id) else {
                return false
            }
            return FileManager.default.fileExists(atPath: fileURL.path)
        }
        self.downloadedIds = Set(self.downloadedTracks.map(\.id))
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
