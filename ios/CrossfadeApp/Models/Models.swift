import Foundation
import SwiftUI

// MARK: - Bridge Envelope

struct BridgeEnvelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: String?
}

enum CoreError: LocalizedError {
    case nullResponse
    case invalidUTF8
    case backend(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .nullResponse:
            return "Empty response from Crossfade core."
        case .invalidUTF8:
            return "Malformed UTF-8 payload from Crossfade core."
        case .backend(let msg):
            return msg
        case .decoding(let msg):
            return "Failed to decode response: \(msg)"
        }
    }
}

// MARK: - Core Music Models

struct Track: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artistId: String
    let album: String
    let albumId: String
    let trackNumber: Int
    let thumbnailUrl: String
    let durationSec: Int
    let url: String

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case artistId = "artist_id"
        case album
        case albumId = "album_id"
        case trackNumber = "track_number"
        case thumbnailUrl = "thumbnail_url"
        case durationSec = "duration_sec"
        case url
    }

    init(
        id: String,
        title: String,
        artist: String,
        artistId: String = "",
        album: String = "",
        albumId: String = "",
        trackNumber: Int = 0,
        thumbnailUrl: String = "",
        durationSec: Int = 0,
        url: String = ""
    ) {
        self.id = id
        self.title = title
        self.artist = artist.isEmpty ? "Unknown Artist" : artist
        self.artistId = artistId
        self.album = album
        self.albumId = albumId
        self.trackNumber = trackNumber
        self.thumbnailUrl = thumbnailUrl
        self.durationSec = durationSec
        self.url = url.isEmpty ? "https://www.youtube.com/watch?v=\(id)" : url
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = (try? c.decode(String.self, forKey: .id)) ?? ""
        let title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        let rawArtist = (try? c.decode(String.self, forKey: .artist)) ?? ""
        self.id = id
        self.title = title
        self.artist = rawArtist.isEmpty ? "Unknown Artist" : rawArtist
        self.artistId = (try? c.decode(String.self, forKey: .artistId)) ?? ""
        self.album = (try? c.decode(String.self, forKey: .album)) ?? ""
        self.albumId = (try? c.decode(String.self, forKey: .albumId)) ?? ""
        self.trackNumber = (try? c.decode(Int.self, forKey: .trackNumber)) ?? 0
        self.thumbnailUrl = (try? c.decode(String.self, forKey: .thumbnailUrl)) ?? ""
        self.durationSec = (try? c.decode(Int.self, forKey: .durationSec)) ?? 0
        self.url = (try? c.decode(String.self, forKey: .url)) ?? "https://www.youtube.com/watch?v=\(id)"
    }

    var highResArtworkURL: URL? {
        if !thumbnailUrl.isEmpty {
            let upgraded = thumbnailUrl
                .replacingOccurrences(of: "w60-h60", with: "w544-h544")
                .replacingOccurrences(of: "w120-h120", with: "w544-h544")
                .replacingOccurrences(of: "w180-h180", with: "w544-h544")
                .replacingOccurrences(of: "w226-h226", with: "w544-h544")
            if let u = URL(string: upgraded) {
                return u
            }
        }
        guard !id.isEmpty else { return nil }
        return URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
    }

    var formattedDuration: String {
        guard durationSec > 0 else { return "" }
        let mins = durationSec / 60
        let secs = durationSec % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

struct HomeFeedResponse: Codable {
    let tracks: [Track]
    let continuation: String?
}

struct SearchTopCard: Codable, Equatable {
    let kind: String
    let video: Bool?
    let id: String
    let title: String
    let artist: String?
    let artistId: String?
    let album: String?
    let albumId: String?
    let year: String?
    let duration: String?
    let durationSec: Int?
    let subscribers: String?
    let thumbnailUrl: String?

    enum CodingKeys: String, CodingKey {
        case kind, video, id, title, artist, album, year, duration, subscribers
        case artistId = "artist_id"
        case albumId = "album_id"
        case durationSec = "duration_sec"
        case thumbnailUrl = "thumbnail_url"
    }

    func asTrack() -> Track? {
        guard kind == "song" || kind == "video" else { return nil }
        return Track(
            id: id,
            title: title,
            artist: artist ?? "",
            artistId: artistId ?? "",
            album: album ?? "",
            albumId: albumId ?? "",
            thumbnailUrl: thumbnailUrl ?? "",
            durationSec: durationSec ?? 0
        )
    }
}

struct AlbumPreview: Identifiable, Codable, Equatable, Hashable {
    let browseId: String
    let title: String
    let artist: String
    let year: String
    let thumbnailUrl: String
    let trackCount: Int
    let type: String

    var id: String { browseId }

    enum CodingKeys: String, CodingKey {
        case browseId = "browse_id"
        case title
        case artist
        case year
        case thumbnailUrl = "thumbnail_url"
        case trackCount = "track_count"
        case type
    }

    init(
        browseId: String,
        title: String,
        artist: String = "",
        year: String = "",
        thumbnailUrl: String = "",
        trackCount: Int = 0,
        type: String = "Album"
    ) {
        self.browseId = browseId
        self.title = title
        self.artist = artist
        self.year = year
        self.thumbnailUrl = thumbnailUrl
        self.trackCount = trackCount
        self.type = type
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.browseId = (try? c.decode(String.self, forKey: .browseId)) ?? ""
        self.title = (try? c.decode(String.self, forKey: .title)) ?? "Album"
        self.artist = (try? c.decode(String.self, forKey: .artist)) ?? ""
        self.year = (try? c.decode(String.self, forKey: .year)) ?? ""
        self.thumbnailUrl = (try? c.decode(String.self, forKey: .thumbnailUrl)) ?? ""
        self.trackCount = (try? c.decode(Int.self, forKey: .trackCount)) ?? 0
        self.type = (try? c.decode(String.self, forKey: .type)) ?? "Album"
    }

    var highResArtworkURL: URL? {
        let upgraded = thumbnailUrl
            .replacingOccurrences(of: "w120-h120", with: "w544-h544")
            .replacingOccurrences(of: "w226-h226", with: "w544-h544")
        return URL(string: upgraded)
    }
}

struct ArtistPreview: Identifiable, Codable, Equatable, Hashable {
    let browseId: String
    let name: String
    let thumbnailUrl: String
    let subscribers: String

    var id: String { browseId }

    enum CodingKeys: String, CodingKey {
        case browseId = "browse_id"
        case name
        case thumbnailUrl = "thumbnail_url"
        case subscribers
    }

    init(browseId: String, name: String, thumbnailUrl: String = "", subscribers: String = "") {
        self.browseId = browseId
        self.name = name
        self.thumbnailUrl = thumbnailUrl
        self.subscribers = subscribers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.browseId = (try? c.decode(String.self, forKey: .browseId)) ?? ""
        self.name = (try? c.decode(String.self, forKey: .name)) ?? "Artist"
        self.thumbnailUrl = (try? c.decode(String.self, forKey: .thumbnailUrl)) ?? ""
        self.subscribers = (try? c.decode(String.self, forKey: .subscribers)) ?? ""
    }

    var highResArtworkURL: URL? {
        let upgraded = thumbnailUrl.replacingOccurrences(of: "w120-h120", with: "w544-h544")
        return URL(string: upgraded)
    }
}

struct SearchAllResponse: Codable {
    let top: SearchTopCard?
    let songs: [Track]
    let albums: [AlbumPreview]
    let artists: [ArtistPreview]
}

struct SuggestQuery: Identifiable, Codable, Equatable {
    let text: String
    let history: Bool
    var id: String { text }
}

struct SuggestItem: Identifiable, Codable, Equatable {
    let kind: String
    let id: String
    let title: String
    let artist: String?
    let album: String?
    let subtitle: String?
    let thumbnailUrl: String?

    enum CodingKeys: String, CodingKey {
        case kind, id, title, artist, album, subtitle
        case thumbnailUrl = "thumbnail_url"
    }
}

struct SuggestResponse: Codable {
    let queries: [SuggestQuery]
    let items: [SuggestItem]
}

struct AlbumDetail: Codable {
    let browseId: String
    let title: String
    let artist: String
    let year: String?
    let trackCount: Int?
    let duration: String?
    let description: String?
    let thumbnailUrl: String?
    let audioPlaylistId: String?
    let tracks: [Track]

    enum CodingKeys: String, CodingKey {
        case browseId = "browse_id"
        case title, artist, year, duration, description, tracks
        case trackCount = "track_count"
        case thumbnailUrl = "thumbnail_url"
        case audioPlaylistId = "audio_playlist_id"
    }

    var asPreview: AlbumPreview {
        AlbumPreview(
            browseId: browseId,
            title: title,
            artist: artist,
            year: year ?? "",
            thumbnailUrl: thumbnailUrl ?? "",
            trackCount: trackCount ?? tracks.count
        )
    }
}

struct ArtistDetail: Codable {
    let browseId: String
    let name: String
    let description: String?
    let subscribers: String?
    let monthlyListeners: String?
    let thumbnailUrl: String?
    let songs: [Track]
    let songsBrowseId: String?
    let albums: [AlbumPreview]
    let related: [ArtistPreview]

    enum CodingKeys: String, CodingKey {
        case browseId = "browse_id"
        case name, description, subscribers, songs, albums, related
        case monthlyListeners = "monthly_listeners"
        case thumbnailUrl = "thumbnail_url"
        case songsBrowseId = "songs_browse_id"
    }

    var asPreview: ArtistPreview {
        ArtistPreview(
            browseId: browseId,
            name: name,
            thumbnailUrl: thumbnailUrl ?? "",
            subscribers: subscribers ?? ""
        )
    }
}

struct ThumbnailItem: Codable, Equatable {
    let url: String
}

struct PlaylistAuthor: Codable {
    let name: String
}

struct PlaylistDetail: Codable {
    let id: String
    let title: String
    let privacy: String?
    let description: String?
    let author: PlaylistAuthor?
    let year: String?
    let duration: String?
    let trackCount: Int?
    let thumbnails: [ThumbnailItem]?
    let tracks: [Track]

    var artworkURL: URL? {
        guard let raw = thumbnails?.first?.url, !raw.isEmpty else { return nil }
        return URL(string: raw.replacingOccurrences(of: "w120-h120", with: "w544-h544"))
    }
}

struct LibraryPlaylist: Identifiable, Codable, Equatable {
    let title: String
    let playlistId: String
    let count: String
    let thumbnails: [ThumbnailItem]?

    var id: String { playlistId }

    var artworkURL: URL? {
        guard let raw = thumbnails?.first?.url, !raw.isEmpty else { return nil }
        return URL(string: raw.replacingOccurrences(of: "w120-h120", with: "w544-h544"))
    }
}

struct StreamInfo: Codable {
    let url: String
    let itag: Int
    let mime: String
    let bitrate: Int
    let durationSec: Double?
    let hls: Bool
    let userAgent: String

    enum CodingKeys: String, CodingKey {
        case url, itag, mime, bitrate, hls
        case durationSec = "duration_sec"
        case userAgent = "user_agent"
    }
}

struct MetaInfo: Codable {
    let id: String?
    let title: String?
    let artist: String?
    let durationSec: Int?
}

// MARK: - Synced & Word-Timed Lyrics

struct LyricWord: Codable, Equatable {
    let s: Int // start_ms
    let e: Int // end_ms
    let text: String
}

enum LyricAlignment: Equatable {
    case leading
    case center
    case trailing

    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var anchor: UnitPoint {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

struct LyricLine: Identifiable, Codable, Equatable {
    let index: Int
    let t: Double
    let end: Double?
    let text: String
    let translation: String?
    let bgTranslation: String?
    let roman: String?
    let words: [LyricWord]?
    let bgText: String?
    let bgWords: [LyricWord]?
    let isBackground: Bool
    let agent: String?

    var id: Int { index }

    enum CodingKeys: String, CodingKey {
        case index, t, end, text, translation, roman, words, agent
        case bgTranslation = "bg_translation"
        case bgText = "bg_text"
        case bgWords = "bg_words"
        case isBackground = "is_background"
    }

    var startTimeSec: Double {
        var earliestMs: Int?
        if let firstMain = words?.first, firstMain.s > 0 {
            earliestMs = firstMain.s
        }
        if let firstBg = bgWords?.first, firstBg.s > 0 {
            earliestMs = min(earliestMs ?? firstBg.s, firstBg.s)
        }
        if let ms = earliestMs {
            let sec = Double(ms) / 1000.0
            return t > 0 ? min(t, sec) : sec
        }
        return t
    }

    var endTimeSec: Double {
        if let end, end > startTimeSec {
            return end
        }
        var latestMs = 0
        if let lastMain = words?.last {
            latestMs = max(latestMs, lastMain.e)
        }
        if let lastBg = bgWords?.last {
            latestMs = max(latestMs, lastBg.e)
        }
        if latestMs > 0 {
            let sec = Double(latestMs) / 1000.0
            if sec > startTimeSec {
                return sec
            }
        }
        return startTimeSec + 4.0
    }

    var bgBeforeMain: Bool {
        guard let bgStart = bgWords?.first?.s, let mainStart = words?.first?.s else {
            return false
        }
        return bgStart < mainStart
    }

    var displayMainText: String {
        guard !isBackground else { return "" }
        if !text.isEmpty { return text }
        return (words ?? []).map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayMainWords: [LyricWord]? {
        isBackground ? nil : words
    }

    var hasWordTiming: Bool {
        !(words ?? []).isEmpty || !(bgWords ?? []).isEmpty
    }

    var displayBgText: String {
        let fallbackWords = (bgWords?.isEmpty == false ? bgWords : (isBackground ? words : nil)) ?? []
        let raw = (bgText?.isEmpty == false ? bgText : (isBackground ? text : nil))
            ?? fallbackWords.map(\.text).joined()
        return Self.stripOuterParens(raw)
    }

    var displayBgWords: [LyricWord]? {
        let raw = (bgWords?.isEmpty == false ? bgWords : (isBackground ? words : nil))
        guard let raw, !raw.isEmpty else { return nil }
        return Self.stripOuterParens(from: raw)
    }

    var hasBackground: Bool {
        !displayBgText.isEmpty || !(displayBgWords ?? []).isEmpty
    }

    static func stripOuterParens(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("(") && trimmed.hasSuffix(")") && trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    static func stripOuterParens(from words: [LyricWord]) -> [LyricWord] {
        guard !words.isEmpty else { return [] }
        var result = words
        if let first = result.first {
            let trimmedFirst = first.text.trimmingCharacters(in: .whitespaces)
            if trimmedFirst.hasPrefix("(") {
                let updated = first.text.replacingOccurrences(of: "(", with: "", options: [], range: first.text.range(of: "("))
                result[0] = LyricWord(s: first.s, e: first.e, text: updated)
            }
        }
        if let lastIdx = result.indices.last {
            let last = result[lastIdx]
            let trimmedLast = last.text.trimmingCharacters(in: .whitespaces)
            if trimmedLast.hasSuffix(")"), let range = last.text.range(of: ")", options: .backwards) {
                let updated = last.text.replacingOccurrences(of: ")", with: "", range: range)
                result[lastIdx] = LyricWord(s: last.s, e: last.e, text: updated)
            }
        }
        return result.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

struct RawLyricLineDTO: Codable {
    let t: Double?
    let end: Double?
    let text: String?
    let translation: String?
    let bgTranslation: String?
    let roman: String?
    let words: [LyricWord]?
    let bgText: String?
    let bgWords: [LyricWord]?
    let isBackground: Bool?
    let agent: String?

    enum CodingKeys: String, CodingKey {
        case t, end, text, translation, roman, words, agent
        case bgTranslation = "bg_translation"
        case bgText = "bg_text"
        case bgWords = "bg_words"
        case isBackground = "is_background"
    }
}

struct LyricsPayload: Codable, Equatable {
    let version: Int?
    let none: Bool
    let synced: Bool
    let source: String
    let language: String
    let translationState: String
    let translationLang: String
    let lines: [LyricLine]

    enum CodingKeys: String, CodingKey {
        case version, none, synced, source, language, lines
        case translationState = "translation_state"
        case translationLang = "translation_lang"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try? c.decode(Int.self, forKey: .version)
        self.none = (try? c.decode(Bool.self, forKey: .none)) ?? false
        self.synced = (try? c.decode(Bool.self, forKey: .synced)) ?? false
        self.source = (try? c.decode(String.self, forKey: .source)) ?? ""
        self.language = (try? c.decode(String.self, forKey: .language)) ?? ""
        self.translationState = (try? c.decode(String.self, forKey: .translationState)) ?? ""
        self.translationLang = (try? c.decode(String.self, forKey: .translationLang)) ?? ""
        let rawLines = (try? c.decode([RawLyricLineDTO].self, forKey: .lines)) ?? []
        self.lines = rawLines.enumerated().compactMap { idx, dto in
            let txt = (dto.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bgTxt = (dto.bgText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let hasWords = !(dto.words ?? []).isEmpty || !(dto.bgWords ?? []).isEmpty
            guard !txt.isEmpty || !bgTxt.isEmpty || hasWords else { return nil }
            let isBg = dto.isBackground ?? false
            let rawAgent = dto.agent?.trimmingCharacters(in: .whitespacesAndNewlines)
            return LyricLine(
                index: idx,
                t: dto.t ?? 0,
                end: dto.end,
                text: txt,
                translation: dto.translation,
                bgTranslation: dto.bgTranslation,
                roman: dto.roman,
                words: dto.words,
                bgText: bgTxt.isEmpty ? nil : bgTxt,
                bgWords: dto.bgWords,
                isBackground: isBg,
                agent: rawAgent?.isEmpty == true ? nil : rawAgent
            )
        }
    }

    var hasMultipleSingers: Bool {
        let rawAgents = lines.map { $0.agent?.lowercased() }
        let nonEmpty = Set(rawAgents.compactMap { $0 })
        if nonEmpty.count > 1 { return true }
        if nonEmpty.contains("v1000") || nonEmpty.contains(where: { $0.hasPrefix("g") }) {
            return true
        }
        let hasUntagged = rawAgents.contains(nil)
        if hasUntagged && nonEmpty.contains(where: { $0 == "v2" || $0 == "v2000" || $0.hasPrefix("o") }) {
            return true
        }
        return false
    }

    func computedLineAlignments() -> [Int: LyricAlignment] {
        guard hasMultipleSingers else { return [:] }

        var agentSides: [String: LyricAlignment] = [:]
        var lastSide: LyricAlignment = .leading
        var assigned: [Int: LyricAlignment] = [:]

        for line in lines {
            guard let raw = line.agent?.lowercased(), !raw.isEmpty else {
                assigned[line.index] = lastSide
                continue
            }

            if raw == "v1000" || raw.hasPrefix("g") {
                assigned[line.index] = .center
                continue
            }

            if let known = agentSides[raw] {
                assigned[line.index] = known
                lastSide = known
                continue
            }

            let side: LyricAlignment
            if raw == "v1" {
                side = .leading
            } else if raw == "v2" || raw == "v2000" || raw.hasPrefix("o") {
                side = .trailing
            } else {
                side = (lastSide == .leading) ? .trailing : .leading
            }
            agentSides[raw] = side
            assigned[line.index] = side
            lastSide = side
        }

        let nonCenter = assigned.values.filter { $0 != .center }
        if !nonCenter.isEmpty {
            let trailingCount = nonCenter.filter { $0 == .trailing }.count
            if Double(trailingCount) / Double(nonCenter.count) >= 0.85 {
                for (idx, align) in assigned where align != .center {
                    assigned[idx] = (align == .trailing) ? .leading : .trailing
                }
            }
        }
        return assigned
    }
}

// MARK: - Diagnostics & Local Storage Models

struct CoreTrace: Identifiable, Codable {
    let client: String
    let videoId: String
    let status: String
    let itag: Int
    let ms: Int
    let error: String

    var id: String { "\(client)-\(videoId)-\(ms)-\(itag)" }

    enum CodingKeys: String, CodingKey {
        case client, status, itag, ms, error
        case videoId = "video_id"
    }
}

struct CoreDiagnostics: Codable {
    let httpAvailable: Bool
    let preferAac: Bool
    let authenticated: Bool
    let cacheEntries: Int
    let sessionValid: Bool
    let sessionCookies: Int
    let traces: [CoreTrace]

    enum CodingKeys: String, CodingKey {
        case traces
        case httpAvailable = "http_available"
        case preferAac = "prefer_aac"
        case authenticated
        case cacheEntries = "cache_entries"
        case sessionValid = "session_valid"
        case sessionCookies = "session_cookies"
    }
}

struct LocalPlaylist: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
    var tracks: [Track] = []
}

enum RepeatMode: String, Codable, CaseIterable {
    case off
    case all
    case one

    var iconName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
}

enum BackgroundTheme: String, Codable, CaseIterable, Identifiable {
    case darkObsidian = "Dark Obsidian"
    case pureBlackOLED = "Pure Black (OLED)"

    var id: String { rawValue }
}

enum AccentPreset: String, Codable, CaseIterable, Identifiable {
    case electricBlue = "Electric Cyan"
    case coralPulse = "Coral Pulse"
    case violetWave = "Violet Wave"
    case emeraldGlow = "Emerald Glow"
    case amberGold = "Amber Gold"

    var id: String { rawValue }

    var primary: Color {
        switch self {
        case .electricBlue: return Color(red: 0.30, green: 0.72, blue: 1.00)
        case .coralPulse:   return Color(red: 0.98, green: 0.38, blue: 0.52)
        case .violetWave:   return Color(red: 0.68, green: 0.44, blue: 1.00)
        case .emeraldGlow:  return Color(red: 0.24, green: 0.88, blue: 0.66)
        case .amberGold:    return Color(red: 1.00, green: 0.70, blue: 0.28)
        }
    }

    var secondary: Color {
        switch self {
        case .electricBlue: return Color(red: 0.56, green: 0.38, blue: 0.98)
        case .coralPulse:   return Color(red: 1.00, green: 0.62, blue: 0.32)
        case .violetWave:   return Color(red: 0.95, green: 0.36, blue: 0.76)
        case .emeraldGlow:  return Color(red: 0.20, green: 0.68, blue: 0.94)
        case .amberGold:    return Color(red: 0.96, green: 0.42, blue: 0.34)
        }
    }
}
