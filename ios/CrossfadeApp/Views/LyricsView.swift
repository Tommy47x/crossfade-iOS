import SwiftUI
import UIKit

// MARK: - On-Demand In-Memory Lyrics Cache (Zero Impact on Track Startup)

@MainActor
final class LyricsSessionCache {
    static let shared = LyricsSessionCache()

    private var entries: [String: LyricsPayload] = [:]
    private var order: [String] = []
    private let maxEntries = 40

    private init() {}

    func key(videoId: String, targetLang: String) -> String {
        "\(videoId):\(targetLang)"
    }

    func get(videoId: String, targetLang: String) -> LyricsPayload? {
        entries[key(videoId: videoId, targetLang: targetLang)]
    }

    func put(_ payload: LyricsPayload, videoId: String, targetLang: String) {
        let k = key(videoId: videoId, targetLang: targetLang)
        if entries[k] == nil {
            order.append(k)
            while order.count > maxEntries {
                let oldest = order.removeFirst()
                entries.removeValue(forKey: oldest)
            }
        }
        entries[k] = payload
    }
}

// MARK: - Main Lyrics Stage View

struct LyricsView: View {
    let track: Track
    let accentPrimary: Color
    let accentSecondary: Color

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore

    @State private var payload: LyricsPayload?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var userScrolled = false
    @State private var syncScrollTrigger = 0
    @State private var scrollPauseTask: Task<Void, Never>?

    private var lyricsFontSize: CGFloat {
        CGFloat(min(34.0, max(18.0, library.lyricsFontSize)))
    }

    private var effectiveTargetLang: String {
        library.lyricsTranslationEnabled ? library.lyricsTranslationLang : "off"
    }

    private var fetchTaskId: String {
        "\(track.id):\(effectiveTargetLang)"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            contentView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.06),
                            .init(color: .black, location: 0.90),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            if let payload, !payload.none, !payload.lines.isEmpty {
                footerOverlay(payload: payload)
                    .padding(.bottom, 4)
            }
        }
        .task(id: fetchTaskId) {
            await loadLyricsOnDemand(forceRefresh: false)
        }
        .onDisappear {
            scrollPauseTask?.cancel()
            scrollPauseTask = nil
        }
    }

    @ViewBuilder
    private var contentView: some View {
        if isLoading && payload == nil {
            VStack(spacing: 12) {
                ProgressView()
                    .tint(accentPrimary)
                Text("Loading lyrics…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let err = errorMessage, payload == nil {
            VStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textMuted)
                Text("Couldn't load lyrics")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                Text(err)
                    .font(.system(size: 12))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button {
                    Task { await loadLyricsOnDemand(forceRefresh: true) }
                } label: {
                    Text("Retry")
                        .font(.system(size: 13, weight: .bold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .glassSurface(cornerRadius: 14)
                        .foregroundColor(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let payload, !payload.none, !payload.lines.isEmpty {
            SyncedLyricsScrollContainer(
                payload: payload,
                progress: player.progress,
                accentPrimary: accentPrimary,
                accentSecondary: accentSecondary,
                showTranslations: library.lyricsTranslationEnabled,
                mainFontSize: lyricsFontSize,
                syncScrollTrigger: syncScrollTrigger,
                userScrolled: $userScrolled,
                onUserDrag: { pauseAutoScrollBriefly() },
                onTapLine: { line in
                    guard payload.synced else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    userScrolled = false
                    scrollPauseTask?.cancel()
                    player.seek(to: line.startTimeSec)
                }
            )
        } else {
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(CrossfadeTheme.textMuted)
                Text("No lyrics available")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                Text("Instrumental or lyrics haven't been indexed for this track yet.")
                    .font(.system(size: 13))
                    .foregroundColor(CrossfadeTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func footerOverlay(payload: LyricsPayload) -> some View {
        HStack(spacing: 8) {
            if userScrolled && payload.synced {
                Button {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        userScrolled = false
                    }
                    scrollPauseTask?.cancel()
                    syncScrollTrigger += 1
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.and.down.circle.fill")
                            .font(.system(size: 12))
                        Text("Sync")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .glassSurface(cornerRadius: 12, highlightOpacity: 0.22)
                    .foregroundColor(accentPrimary)
                }
                .transition(.scale.combined(with: .opacity))
            }

            Spacer()

            HStack(spacing: 6) {
                if !payload.source.isEmpty {
                    Text(payload.source)
                }
                if payload.lines.contains(where: { $0.hasWordTiming }) {
                    Text("· Word-Synced")
                        .foregroundColor(accentPrimary.opacity(0.9))
                } else if payload.synced {
                    Text("· Synced")
                } else {
                    Text("· Plain")
                }
            }
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundColor(CrossfadeTheme.textMuted)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .glassSurface(cornerRadius: 10, highlightOpacity: 0.10)
        }
        .animation(.easeInOut(duration: 0.2), value: userScrolled)
    }

    private func pauseAutoScrollBriefly() {
        userScrolled = true
        scrollPauseTask?.cancel()
        scrollPauseTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            userScrolled = false
        }
    }

    private func loadLyricsOnDemand(forceRefresh: Bool) async {
        let vid = track.id
        let lang = effectiveTargetLang
        guard !vid.isEmpty else {
            payload = nil
            errorMessage = nil
            isLoading = false
            return
        }

        if !forceRefresh, let cached = LyricsSessionCache.shared.get(videoId: vid, targetLang: lang) {
            payload = cached
            errorMessage = nil
            isLoading = false
            return
        }

        payload = nil
        errorMessage = nil
        isLoading = true

        do {
            let fetched = try await CoreBridge.shared.fetchLyrics(videoId: vid, targetLang: lang)
            guard !Task.isCancelled, track.id == vid else { return }
            DiagnosticLog.shared.log("Lyrics", "\(track.title) (\(vid)): source=\(fetched.source) synced=\(fetched.synced) lines=\(fetched.lines.count)")
            if !fetched.none && !fetched.lines.isEmpty {
                LyricsSessionCache.shared.put(fetched, videoId: vid, targetLang: lang)
            }
            payload = fetched
            isLoading = false
        } catch {
            guard !Task.isCancelled, track.id == vid else { return }
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }
}

// MARK: - Synced Scroll Container (observes 0.25s progress only for active line index)

private struct SyncedLyricsScrollContainer: View {
    let payload: LyricsPayload
    @ObservedObject var progress: PlaybackProgressModel
    let accentPrimary: Color
    let accentSecondary: Color
    let showTranslations: Bool
    let mainFontSize: CGFloat
    let syncScrollTrigger: Int
    @Binding var userScrolled: Bool
    let onUserDrag: () -> Void
    let onTapLine: (LyricLine) -> Void

    @EnvironmentObject private var player: AudioPlayerManager

    private let hasMultipleSingers: Bool
    private let lineAlignments: [Int: LyricAlignment]

    private static let lookaheadSec: Double = 0.10

    init(
        payload: LyricsPayload,
        progress: PlaybackProgressModel,
        accentPrimary: Color,
        accentSecondary: Color,
        showTranslations: Bool,
        mainFontSize: CGFloat,
        syncScrollTrigger: Int,
        userScrolled: Binding<Bool>,
        onUserDrag: @escaping () -> Void,
        onTapLine: @escaping (LyricLine) -> Void
    ) {
        self.payload = payload
        self.progress = progress
        self.accentPrimary = accentPrimary
        self.accentSecondary = accentSecondary
        self.showTranslations = showTranslations
        self.mainFontSize = mainFontSize
        self.syncScrollTrigger = syncScrollTrigger
        self._userScrolled = userScrolled
        self.onUserDrag = onUserDrag
        self.onTapLine = onTapLine
        self.hasMultipleSingers = payload.hasMultipleSingers
        self.lineAlignments = payload.computedLineAlignments()
    }

    private var primaryActiveIndex: Int? {
        guard payload.synced, !payload.lines.isEmpty else { return nil }
        let t = progress.currentTime + Self.lookaheadSec
        var found: Int?
        for line in payload.lines {
            if line.startTimeSec <= t {
                found = line.index
            } else {
                break
            }
        }
        return found
    }

    private func isLineActive(_ line: LyricLine, primaryIdx: Int?) -> Bool {
        guard payload.synced else { return false }
        if line.index == primaryIdx {
            return true
        }
        let t = progress.currentTime
        return t >= (line.startTimeSec - Self.lookaheadSec) && t <= (line.endTimeSec + 0.08)
    }

    private static func isInstrumentalMarker(_ raw: String) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if trimmed.isEmpty { return false }
        let stripped = trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]()♪♫🎵🎶🎼•.- "))
        return stripped.isEmpty
            || stripped == "music"
            || stripped == "muzica"
            || stripped == "muzică"
            || stripped == "instrumental"
            || stripped == "interlude"
            || stripped == "solo"
    }

    var body: some View {
        let activeIdx = primaryActiveIndex
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Color.clear.frame(height: 22)

                    if payload.synced, let firstLine = payload.lines.first,
                       firstLine.startTimeSec >= 3.0,
                       progress.currentTime < firstLine.startTimeSec {
                        InstrumentalWaitRingView(
                            startSec: 0,
                            endSec: firstLine.startTimeSec,
                            accentPrimary: accentPrimary,
                            accentSecondary: accentSecondary,
                            alignment: lineAlignments[firstLine.index] ?? .leading,
                            isPlaying: player.isPlaying,
                            fallbackTime: progress.currentTime,
                            preciseTimeProvider: { player.precisePlaybackTime }
                        )
                        .id("intro-wait")
                    }

                    ForEach(Array(payload.lines.enumerated()), id: \.element.id) { idx, line in
                        let active = isLineActive(line, primaryIdx: activeIdx)
                        let nextLine: LyricLine? = (idx + 1 < payload.lines.count) ? payload.lines[idx + 1] : nil
                        let lineAlign = lineAlignments[line.index] ?? .leading

                        if payload.synced && Self.isInstrumentalMarker(line.displayMainText),
                           let next = nextLine, next.startTimeSec > line.startTimeSec {
                            if active {
                                InstrumentalWaitRingView(
                                    startSec: line.startTimeSec,
                                    endSec: next.startTimeSec,
                                    accentPrimary: accentPrimary,
                                    accentSecondary: accentSecondary,
                                    alignment: lineAlign,
                                    isPlaying: player.isPlaying,
                                    fallbackTime: progress.currentTime,
                                    preciseTimeProvider: { player.precisePlaybackTime }
                                )
                                .id(line.index)
                            } else {
                                Image(systemName: "music.note")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.28))
                                    .frame(maxWidth: .infinity, alignment: lineAlign.frameAlignment)
                                    .padding(.vertical, 6)
                                    .id(line.index)
                                    .onTapGesture { onTapLine(line) }
                            }
                        } else {
                            LyricLineRow(
                                line: line,
                                alignment: lineAlign,
                                hasMultipleSingers: hasMultipleSingers,
                                isSyncedPayload: payload.synced,
                                isActive: active,
                                isPast: activeIdx.map { line.index < $0 } ?? false,
                                showTranslations: showTranslations,
                                mainFontSize: mainFontSize,
                                accentPrimary: accentPrimary,
                                accentSecondary: accentSecondary,
                                fallbackTime: progress.currentTime,
                                isPlaying: player.isPlaying,
                                preciseTimeProvider: { player.precisePlaybackTime }
                            )
                            .id(line.index)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onTapLine(line)
                            }

                            if payload.synced, let next = nextLine,
                               !Self.isInstrumentalMarker(next.displayMainText),
                               line.endTimeSec > line.startTimeSec,
                               (next.startTimeSec - line.endTimeSec) >= 3.0,
                               progress.currentTime >= line.endTimeSec,
                               progress.currentTime < next.startTimeSec {
                                InstrumentalWaitRingView(
                                    startSec: line.endTimeSec,
                                    endSec: next.startTimeSec,
                                    accentPrimary: accentPrimary,
                                    accentSecondary: accentSecondary,
                                    alignment: lineAlignments[next.index] ?? .leading,
                                    isPlaying: player.isPlaying,
                                    fallbackTime: progress.currentTime,
                                    preciseTimeProvider: { player.precisePlaybackTime }
                                )
                                .id("gap-\(line.index)")
                            }
                        }
                    }

                    Color.clear.frame(height: 44)
                }
                .padding(.horizontal, 4)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { _ in
                        if payload.synced {
                            onUserDrag()
                        }
                    }
            )
            .onChange(of: activeIdx) { newIdx in
                guard !userScrolled, let idx = newIdx else { return }
                withAnimation(.easeInOut(duration: 0.42)) {
                    proxy.scrollTo(idx, anchor: UnitPoint(x: 0.5, y: 0.34))
                }
            }
            .onChange(of: syncScrollTrigger) { _ in
                guard let idx = activeIdx else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(idx, anchor: UnitPoint(x: 0.5, y: 0.34))
                }
            }
            .onAppear {
                if let idx = activeIdx {
                    DispatchQueue.main.async {
                        proxy.scrollTo(idx, anchor: UnitPoint(x: 0.5, y: 0.34))
                    }
                }
            }
        }
    }
}

// MARK: - Single Lyric Line (Main Vocal + Echo/Background Sub-line)

private struct LyricLineRow: View {
    let line: LyricLine
    let alignment: LyricAlignment
    let hasMultipleSingers: Bool
    let isSyncedPayload: Bool
    let isActive: Bool
    let isPast: Bool
    let showTranslations: Bool
    let mainFontSize: CGFloat
    let accentPrimary: Color
    let accentSecondary: Color
    let fallbackTime: Double
    let isPlaying: Bool
    let preciseTimeProvider: () -> Double

    private var bgFontSize: CGFloat {
        mainFontSize * 0.62
    }

    private var leadingPadding: CGFloat {
        guard hasMultipleSingers else { return 0 }
        switch alignment {
        case .leading: return 0
        case .center: return 24
        case .trailing: return 64
        }
    }

    private var trailingPadding: CGFloat {
        guard hasMultipleSingers else { return 0 }
        switch alignment {
        case .leading: return 64
        case .center: return 24
        case .trailing: return 0
        }
    }

    var body: some View {
        VStack(alignment: alignment.horizontal, spacing: 6) {
            if line.bgBeforeMain && line.hasBackground {
                backgroundSection
            }

            if !line.displayMainText.isEmpty || !(line.displayMainWords ?? []).isEmpty {
                mainSection
            }

            if !line.bgBeforeMain && line.hasBackground {
                backgroundSection
            }

            if let roman = line.roman, !roman.isEmpty {
                Text(roman)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(isActive || !isSyncedPayload ? 0.62 : 0.24))
                    .multilineTextAlignment(alignment.textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showTranslations, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundColor(
                        isActive || !isSyncedPayload
                            ? accentPrimary.opacity(0.92)
                            : Color.white.opacity(0.32)
                    )
                    .multilineTextAlignment(alignment.textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showTranslations, let bgTranslation = line.bgTranslation, !bgTranslation.isEmpty {
                Text(bgTranslation)
                    .font(.system(size: 12, weight: .regular, design: .rounded))
                    .foregroundColor(
                        isActive || !isSyncedPayload
                            ? accentSecondary.opacity(0.82)
                            : Color.white.opacity(0.24)
                    )
                    .multilineTextAlignment(alignment.textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
        .scaleEffect(lineScale, anchor: alignment.anchor)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: isActive)
    }

    private var lineScale: CGFloat {
        guard isSyncedPayload else { return 1.0 }
        return isActive ? 1.0 : 0.94
    }

    @ViewBuilder
    private var mainSection: some View {
        if isActive, let words = line.displayMainWords, !words.isEmpty {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { _ in
                let nowMs = Int((isPlaying ? preciseTimeProvider() : fallbackTime) * 1000.0)
                WordSyncedBlockView(
                    words: words,
                    nowMs: nowMs,
                    fontSize: mainFontSize,
                    fontWeight: .bold,
                    unlitAlpha: 0.34,
                    litAlpha: 1.0,
                    accentColor: accentPrimary,
                    isBackground: false,
                    alignment: alignment
                )
            }
        } else {
            let alpha: Double = {
                if !isSyncedPayload { return 0.92 }
                if isActive { return 1.0 }
                return isPast ? 0.32 : 0.36
            }()
            Text(line.displayMainText)
                .font(.system(size: mainFontSize, weight: .bold, design: .rounded))
                .foregroundColor(isActive ? accentPrimary : .white.opacity(alpha))
                .shadow(color: isActive ? accentPrimary.opacity(0.35) : .clear, radius: isActive ? 10 : 0)
                .multilineTextAlignment(alignment.textAlignment)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var backgroundSection: some View {
        let revealScale: CGFloat = (!isSyncedPayload || isActive) ? 1.0 : 0.86
        let revealOpacity: Double = {
            if !isSyncedPayload { return 0.72 }
            if isActive { return 1.0 }
            return line.isBackground ? 0.34 : 0.28
        }()

        Group {
            if isActive, let bgWords = line.displayBgWords, !bgWords.isEmpty {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { _ in
                    let nowMs = Int((isPlaying ? preciseTimeProvider() : fallbackTime) * 1000.0)
                    WordSyncedBlockView(
                        words: bgWords,
                        nowMs: nowMs,
                        fontSize: bgFontSize,
                        fontWeight: .semibold,
                        unlitAlpha: 0.30,
                        litAlpha: 0.78,
                        accentColor: accentSecondary,
                        isBackground: true,
                        alignment: alignment
                    )
                }
            } else {
                Text(line.displayBgText)
                    .font(.system(size: bgFontSize, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(isActive ? 0.76 : 0.70))
                    .multilineTextAlignment(alignment.textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .scaleEffect(revealScale, anchor: alignment.anchor)
        .opacity(revealOpacity)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: isActive)
    }
}

// MARK: - Word-by-Word Real-Time Glow & Progressive Wipe

private struct SyllableToken: Identifiable {
    let id: Int
    let word: LyricWord
}

private struct WordCluster: Identifiable {
    let id: Int
    let tokens: [SyllableToken]
    let hasTrailingSpace: Bool
}

private struct WordSyncedBlockView: View {
    let words: [LyricWord]
    let nowMs: Int
    let fontSize: CGFloat
    let fontWeight: Font.Weight
    let unlitAlpha: Double
    let litAlpha: Double
    let accentColor: Color
    let isBackground: Bool
    var alignment: LyricAlignment = .leading

    private static let minWordDurationMs = 100

    private var clusters: [WordCluster] {
        var result: [WordCluster] = []
        var currentTokens: [SyllableToken] = []
        var pendingLeadingSpace = false
        var clusterIdx = 0

        for (idx, w) in words.enumerated() {
            let trimmed = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                pendingLeadingSpace = true
                continue
            }

            let startsWithSpace = (w.text.first?.isWhitespace == true) || pendingLeadingSpace
            pendingLeadingSpace = false
            if startsWithSpace && !currentTokens.isEmpty {
                result.append(WordCluster(id: clusterIdx, tokens: currentTokens, hasTrailingSpace: true))
                clusterIdx += 1
                currentTokens = []
            }

            let cleanedWord = LyricWord(s: w.s, e: w.e, text: trimmed)
            currentTokens.append(SyllableToken(id: idx, word: cleanedWord))

            if w.text.last?.isWhitespace == true {
                result.append(WordCluster(id: clusterIdx, tokens: currentTokens, hasTrailingSpace: true))
                clusterIdx += 1
                currentTokens = []
            }
        }

        if !currentTokens.isEmpty {
            result.append(WordCluster(id: clusterIdx, tokens: currentTokens, hasTrailingSpace: false))
        }
        return result
    }

    var body: some View {
        let spaceWidth = fontSize * 0.26
        WordFlowLayout(alignment: alignment, lineSpacing: isBackground ? 3 : 4) {
            ForEach(clusters) { cluster in
                HStack(spacing: 0) {
                    ForEach(cluster.tokens) { token in
                        WordSyllableView(
                            word: token.word,
                            progress: wordProgress(for: token.word),
                            fontSize: fontSize,
                            fontWeight: fontWeight,
                            unlitAlpha: unlitAlpha,
                            litAlpha: litAlpha,
                            accentColor: accentColor,
                            isBackground: isBackground
                        )
                    }
                }
                .layoutValue(key: WordTrailingSpaceKey.self, value: cluster.hasTrailingSpace ? spaceWidth : 0)
            }
        }
    }

    private func wordProgress(for word: LyricWord) -> Double {
        let start = word.s
        let end = max(word.e, start + Self.minWordDurationMs)
        if nowMs <= start { return 0.0 }
        if nowMs >= end { return 1.0 }
        return Double(nowMs - start) / Double(end - start)
    }
}

private struct WordSyllableView: View {
    let word: LyricWord
    let progress: Double
    let fontSize: CGFloat
    let fontWeight: Font.Weight
    let unlitAlpha: Double
    let litAlpha: Double
    let accentColor: Color
    let isBackground: Bool

    private var isSustained: Bool {
        !isBackground && (word.e - word.s) >= 1000 && word.text.count <= 7
    }

    private var activePulse: Double {
        guard !isBackground, progress > 0, progress < 1 else { return 0 }
        return sin(progress * .pi)
    }

    private var whiteGlowOpacity: Double {
        guard !isBackground, progress > 0 else { return 0 }
        if progress < 1 {
            return 0.45 * activePulse + 0.18
        }
        return isSustained ? 0.30 : 0.14
    }

    private var accentGlowOpacity: Double {
        guard !isBackground, progress > 0 else { return 0 }
        if progress < 1 {
            return (isSustained ? 0.55 : 0.36) * activePulse + 0.12
        }
        return isSustained ? 0.28 : 0.10
    }

    var body: some View {
        let base = Text(word.text)
            .font(.system(size: fontSize, weight: fontWeight, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)

        base
            .foregroundColor(.white.opacity(unlitAlpha))
            .overlay {
                if progress > 0.001 {
                    if progress >= 0.999 {
                        base
                            .foregroundColor(accentColor.opacity(litAlpha))
                    } else {
                        base
                            .foregroundColor(accentColor.opacity(litAlpha))
                            .mask {
                                GeometryReader { geo in
                                    let feather = 0.24
                                    let head = progress * (1.0 + feather)
                                    let solidStop = max(0.0, min(1.0, head - feather))
                                    let fadeStop = max(solidStop, min(1.0, head))
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black, location: 0.0),
                                            .init(color: .black, location: solidStop),
                                            .init(color: .clear, location: fadeStop),
                                            .init(color: .clear, location: 1.0)
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    .frame(width: geo.size.width, height: geo.size.height)
                                }
                            }
                    }
                }
            }
            .shadow(color: .white.opacity(whiteGlowOpacity), radius: isSustained ? 10 : 6, x: 0, y: 0)
            .shadow(color: accentColor.opacity(accentGlowOpacity), radius: isSustained ? 14 : 8, x: 0, y: 0)
            .offset(y: isBackground || progress <= 0 ? 0 : -1.4 * min(1.0, progress * 1.35))
            .scaleEffect(isSustained && progress > 0 && progress < 1 ? 1.04 : 1.0, anchor: .bottom)
    }
}

// MARK: - iOS 16+ Custom Wrapping Flow Layout (preserves inter-word spacing & avoids mid-word wraps)

private struct WordTrailingSpaceKey: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

private struct WordFlowLayout: Layout {
    var alignment: LyricAlignment = .leading
    var lineSpacing: CGFloat = 4

    private struct FlowItem {
        let subview: LayoutSubview
        let size: CGSize
        let trailingSpace: CGFloat
    }

    private struct FlowRow {
        var items: [FlowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [FlowRow] {
        var rows: [FlowRow] = []
        var current = FlowRow()
        var pendingGap: CGFloat = 0

        for subview in subviews {
            let intrinsic = subview.sizeThatFits(.unspecified)
            let size = (maxWidth.isFinite && intrinsic.width > maxWidth)
                ? subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                : intrinsic

            let neededGap = current.items.isEmpty ? 0 : pendingGap
            if !current.items.isEmpty && maxWidth.isFinite && current.width + neededGap + size.width > maxWidth {
                rows.append(current)
                current = FlowRow()
                pendingGap = 0
            }

            let gap = current.items.isEmpty ? 0 : pendingGap
            current.items.append(FlowItem(subview: subview, size: size, trailingSpace: subview[WordTrailingSpaceKey.self]))
            current.width += gap + size.width
            current.height = max(current.height, size.height)
            pendingGap = subview[WordTrailingSpaceKey.self]
        }

        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let maxRowWidth = rows.map(\.width).max() ?? 0
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let finalWidth = maxWidth.isFinite ? maxWidth : maxRowWidth
        return CGSize(width: finalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var currentY = bounds.minY

        for row in rows {
            var currentX: CGFloat
            switch alignment {
            case .leading:
                currentX = bounds.minX
            case .center:
                currentX = bounds.minX + max(0, (bounds.width - row.width) * 0.5)
            case .trailing:
                currentX = bounds.maxX - row.width
            }

            for item in row.items {
                let itemProposal: ProposedViewSize = item.size.width <= bounds.width
                    ? .unspecified
                    : ProposedViewSize(width: bounds.width, height: nil)
                item.subview.place(
                    at: CGPoint(x: currentX, y: currentY),
                    anchor: .topLeading,
                    proposal: itemProposal
                )
                currentX += item.size.width + item.trailingSpace
            }
            currentY += row.height + lineSpacing
        }
    }
}

// MARK: - Clockwise Instrumental / Interlude Wait Ring

private struct InstrumentalWaitRingView: View {
    let startSec: Double
    let endSec: Double
    let accentPrimary: Color
    let accentSecondary: Color
    let alignment: LyricAlignment
    let isPlaying: Bool
    let fallbackTime: Double
    let preciseTimeProvider: () -> Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { _ in
            let now = isPlaying ? preciseTimeProvider() : fallbackTime
            let total = max(0.5, endSec - startSec)
            let fraction = min(1.0, max(0.0, (now - startSec) / total))

            // Reactive beat-like pulse during wait + shrink-and-explode finish at >= 92%
            let pulse = 1.0 + 0.08 * sin(now * 6.2) + 0.04 * cos(now * 11.4)
            let remaining = endSec - now
            let finishProgress: Double = remaining <= 0.35 ? min(1.0, max(0.0, (0.35 - remaining) / 0.35)) : 0.0
            let finishScale: CGFloat = finishProgress > 0
                ? (finishProgress < 0.35 ? 1.0 + 0.25 * (finishProgress / 0.35) : max(0.05, 1.25 * (1.0 - (finishProgress - 0.35) / 0.65)))
                : pulse
            let finishOpacity: Double = finishProgress > 0.35 ? max(0.0, 1.0 - (finishProgress - 0.35) / 0.65) : 1.0

            ZStack {
                if finishProgress > 0.05 {
                    Circle()
                        .stroke(accentSecondary.opacity(0.65 * (1.0 - finishProgress)), lineWidth: 2.5)
                        .frame(width: 42 + 28 * finishProgress, height: 42 + 28 * finishProgress)
                }

                Circle()
                    .fill(accentPrimary.opacity(0.16 + 0.10 * sin(now * 6.2)))
                    .frame(width: 44, height: 44)
                    .blur(radius: 8)

                Circle()
                    .stroke(Color.white.opacity(0.14), lineWidth: 3.8)
                    .frame(width: 42, height: 42)

                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(
                        AngularGradient(
                            colors: [accentPrimary, accentSecondary, accentPrimary],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 3.8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 42, height: 42)
                    .shadow(color: accentPrimary.opacity(0.65), radius: 8)

                Image(systemName: "music.note")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(accentPrimary)
                    .scaleEffect(0.92 + 0.16 * sin(now * 6.2))
            }
            .scaleEffect(finishScale)
            .opacity(finishOpacity)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
