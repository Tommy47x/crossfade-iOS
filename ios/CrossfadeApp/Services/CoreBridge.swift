import Foundation
#if canImport(CrossfadeCore)
import CrossfadeCore
#endif

final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog()

    private let lock = NSLock()
    private var entries: [String] = []
    private let maxEntries = 150
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private init() {}

    func log(_ category: String, _ message: String) {
        let line = "[\(formatter.string(from: Date()))] [\(category)] \(message)"
        lock.lock()
        entries.append(line)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        let copy = entries
        lock.unlock()
        return copy
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

final class CoreBridge {
    static let shared = CoreBridge()

    private let workQueue = DispatchQueue(
        label: "com.crossfade.core.bridge",
        qos: .userInitiated,
        attributes: .concurrent
    )
    let appSupportDirectory: URL

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("crossfade", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.appSupportDirectory = dir
        Self.hardenFileProtection(at: dir)
        let cookieFile = dir.appendingPathComponent("browser.json")
        if fm.fileExists(atPath: cookieFile.path) {
            Self.hardenFileProtection(at: cookieFile)
        }
        _ = cf_init(dir.path, true)

        workQueue.async {
            _ = cf_warm_session()
        }
    }

    private static func hardenFileProtection(at url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        var mutableURL = url
        var vals = URLResourceValues()
        vals.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(vals)
    }

    var isAuthenticated: Bool {
        cf_is_authenticated()
    }

    func saveBrowserCookies(_ cookieHeader: String, userAgent: String) -> Bool {
        let hasControlChars: (String) -> Bool = { s in
            s.unicodeScalars.contains { $0.value == 13 || $0.value == 10 || $0.value == 0 }
        }
        guard !hasControlChars(cookieHeader), !hasControlChars(userAgent) else {
            return false
        }
        let saved = cf_save_browser_cookies(cookieHeader, userAgent)
        if saved {
            Self.hardenFileProtection(at: appSupportDirectory.appendingPathComponent("browser.json"))
        }
        return saved
    }

    func signOut() {
        cf_sign_out()
    }

    func resetSession() {
        cf_reset_session()
    }

    func clearCoreCache() {
        cf_clear_cache()
    }

    var cacheEntryCount: Int {
        Int(cf_cache_entry_count())
    }

    // MARK: - Generic Async Bridge Executor

    private func invoke<T: Decodable>(
        _ call: @escaping () -> UnsafeMutablePointer<CChar>?
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            workQueue.async {
                guard let rawPtr = call() else {
                    continuation.resume(throwing: CoreError.nullResponse)
                    return
                }
                defer { cf_free_string(rawPtr) }

                let jsonString = String(cString: rawPtr)
                guard let jsonData = jsonString.data(using: .utf8) else {
                    continuation.resume(throwing: CoreError.invalidUTF8)
                    return
                }

                do {
                    let envelope = try JSONDecoder().decode(BridgeEnvelope<T>.self, from: jsonData)
                    if envelope.ok, let payload = envelope.data {
                        continuation.resume(returning: payload)
                    } else {
                        continuation.resume(
                            throwing: CoreError.backend(envelope.error ?? "Request failed")
                        )
                    }
                } catch {
                    continuation.resume(
                        throwing: CoreError.decoding(error.localizedDescription)
                    )
                }
            }
        }
    }

    // MARK: - API Endpoints

    func fetchHome(limit: Int = 36) async throws -> HomeFeedResponse {
        try await invoke { cf_home(Int32(limit)) }
    }

    func fetchHomeMore(continuation: String, limit: Int = 30) async throws -> HomeFeedResponse {
        try await invoke { cf_home_more(continuation, Int32(limit)) }
    }

    func searchSongs(query: String, limit: Int = 30) async throws -> [Track] {
        try await invoke { cf_search_songs(query, Int32(limit)) }
    }

    func searchAll(query: String, limit: Int = 25) async throws -> SearchAllResponse {
        try await invoke { cf_search_all(query, Int32(limit)) }
    }

    func suggest(query: String) async throws -> SuggestResponse {
        try await invoke { cf_suggest(query) }
    }

    func resolveAudio(videoId: String) async throws -> StreamInfo {
        try await invoke { cf_resolve_audio(videoId) }
    }

    func fetchRadio(videoId: String, limit: Int = 35) async throws -> [Track] {
        try await invoke { cf_radio(videoId, Int32(limit)) }
    }

    func fetchMeta(videoId: String) async throws -> MetaInfo {
        try await invoke { cf_fetch_meta(videoId) }
    }

    func fetchAlbum(browseId: String) async throws -> AlbumDetail {
        try await invoke { cf_album(browseId) }
    }

    func fetchArtist(browseId: String) async throws -> ArtistDetail {
        try await invoke { cf_artist(browseId) }
    }

    func fetchArtistSongs(browseId: String, offset: Int = 0, count: Int = 50) async throws -> [Track] {
        try await invoke { cf_artist_songs(browseId, Int32(offset), Int32(count)) }
    }

    func fetchPlaylist(playlistId: String) async throws -> PlaylistDetail {
        try await invoke { cf_playlist(playlistId) }
    }

    func fetchLyrics(videoId: String, targetLang: String) async throws -> LyricsPayload {
        try await invoke { cf_lyrics(videoId, targetLang) }
    }

    func fetchLibraryPlaylists() async throws -> [LibraryPlaylist] {
        try await invoke { cf_library_playlists() }
    }

    func rateSong(videoId: String, rating: String) async throws -> [String: String] {
        try await invoke { cf_rate_song(videoId, rating) }
    }

    func diagnostics() async throws -> CoreDiagnostics {
        try await invoke { cf_diagnostics() }
    }
}
