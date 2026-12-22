import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

/// Isolated observable object for high-frequency (0.25s) playback progress updates.
/// Keeping `currentTime` and `duration` outside `AudioPlayerManager` prevents
/// Home, Search, Library, and TrackRowView lists from re-rendering 4 times/sec while scrolling.
@MainActor
final class PlaybackProgressModel: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
}

enum SleepTimerChoice: String, CaseIterable, Identifiable {
    case off = "Off"
    case min15 = "15 min"
    case min30 = "30 min"
    case min45 = "45 min"
    case min60 = "60 min"
    case endOfTrack = "End of Track"

    var id: String { rawValue }

    var seconds: Int? {
        switch self {
        case .off, .endOfTrack: return nil
        case .min15: return 15 * 60
        case .min30: return 30 * 60
        case .min45: return 45 * 60
        case .min60: return 60 * 60
        }
    }
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    // Timeline progress (isolated to avoid list re-renders)
    let progress = PlaybackProgressModel()

    // Queue & Playback State
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int = -1
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false
    @Published private(set) var isCrossfading: Bool = false
    @Published private(set) var isFetchingRadio: Bool = false
    @Published var isShuffleEnabled: Bool = false {
        didSet {
            preloadedSlotItem = nil
            prefetchUpcomingTrackIfNeeded()
        }
    }
    @Published var repeatMode: RepeatMode = .off {
        didSet {
            preloadedSlotItem = nil
            prefetchUpcomingTrackIfNeeded()
        }
    }
    @Published var playbackError: String?

    // Sleep Timer
    @Published private(set) var sleepTimerChoice: SleepTimerChoice = .off
    @Published private(set) var sleepTimerRemainingSec: Int?

    // Navigation presentation
    @Published var showNowPlayingSheet: Bool = false

    var currentTrack: Track? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    /// Synchronous current playback position in seconds for on-demand 30fps lyrics rendering
    /// without adding extra @Published properties or timers during normal playback.
    var precisePlaybackTime: Double {
        if isSeeking {
            return progress.currentTime
        }
        guard players[activeSlot].currentItem === activePlayerItem else {
            return progress.currentTime
        }
        let raw = players[activeSlot].currentTime().seconds
        guard raw.isFinite && raw >= 0 else {
            return progress.currentTime
        }
        let dur = progress.duration
        return dur > 0 ? min(raw, dur) : raw
    }

    // Dual AVPlayer slots for gapless crossfade & zero-latency preloading
    private let players: [AVPlayer] = [AVPlayer(), AVPlayer()]
    private var activeSlot: Int = 0
    private var activePlayerItem: AVPlayerItem?
    private var timeObservers: [Any?] = [nil, nil]
    private var endObserver: NSObjectProtocol?
    private var failedEndObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlObservers: [NSKeyValueObservation?] = [nil, nil]
    private var crossfadeTimer: Timer?
    private var crossfadeStep: Int = 0
    private var sleepCountdownTimer: Timer?

    private var prefetchedStreams: [String: StreamInfo] = [:]
    private var preloadedSlotItem: (slot: Int, videoId: String, item: AVPlayerItem)?
    private var prefetchingId: String?
    private var radioGeneration: Int = 0
    private var radioTask: Task<Void, Never>?
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var currentLoadGeneration: Int = 0
    private var authoritativeDuration: Double?
    private var retriedTrackIds: Set<String> = []
    private var pendingStreamToCache: (videoId: String, stream: StreamInfo)?
    private var isSeeking: Bool = false
    private var hlsAssetURLs: Set<URL> = []
    private var lastMeteredPlaybackSec: Double?
    private var currentTrackListenedSec: Double = 0
    private var qualifiedPlayGen: Int = -1

    weak var library: LibraryStore?

    init() {
        configureAudioSession()
        setupPlayers()
        setupRemoteTransportControls()
        observeAudioNotifications()
    }

    // MARK: - Audio Session & System Controls

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            do {
                try session.setCategory(.playback, mode: .default, options: [])
                try session.setActive(true)
            } catch {
                playbackError = "Audio session warning: \(error.localizedDescription)"
            }
        }
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    private func setupPlayers() {
        for slot in 0..<2 {
            players[slot].automaticallyWaitsToMinimizeStalling = true
            players[slot].audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            players[slot].allowsExternalPlayback = true
            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObservers[slot] = players[slot].addPeriodicTimeObserver(
                forInterval: interval,
                queue: .main
            ) { [weak self] time in
                Task { @MainActor [weak self] in
                    self?.handlePeriodicTime(slot: slot, time: time)
                }
            }
            timeControlObservers[slot] = players[slot].observe(
                \.timeControlStatus,
                options: [.new]
            ) { [weak self] player, _ in
                Task { @MainActor [weak self] in
                    guard let self, slot == self.activeSlot else { return }
                    switch player.timeControlStatus {
                    case .waitingToPlayAtSpecifiedRate:
                        if self.isPlaying && !self.isBuffering {
                            self.isBuffering = true
                            self.updateNowPlayingInfo()
                        }
                    case .playing:
                        let wasBuffering = self.isBuffering
                        self.isBuffering = false
                        if !self.isSeeking, player.currentItem === self.activePlayerItem {
                            let secs = player.currentTime().seconds
                            if secs.isFinite && secs >= 0 {
                                let dur = self.progress.duration
                                self.progress.currentTime = dur > 0 ? min(secs, dur) : secs
                            }
                        }
                        if wasBuffering || self.isPlaying {
                            self.updateNowPlayingInfo()
                        }
                    case .paused:
                        if !self.isPlaying {
                            self.updateNowPlayingInfo()
                        }
                    @unknown default:
                        break
                    }
                }
            }
        }
    }

    private func setupRemoteTransportControls() {
        let cmd = MPRemoteCommandCenter.shared()

        cmd.playCommand.isEnabled = true
        cmd.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.resume() }
            return .success
        }

        cmd.pauseCommand.isEnabled = true
        cmd.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.pause() }
            return .success
        }

        cmd.togglePlayPauseCommand.isEnabled = true
        cmd.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.togglePlayPause() }
            return .success
        }

        cmd.nextTrackCommand.isEnabled = true
        cmd.nextTrackCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.playNext(manual: true) }
            return .success
        }

        cmd.previousTrackCommand.isEnabled = true
        cmd.previousTrackCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.playPrevious() }
            return .success
        }

        cmd.changePlaybackPositionCommand.isEnabled = true
        cmd.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    private func observeAudioNotifications() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType)
            else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.pause()
                case .ended:
                    let rawOpts = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let opts = AVAudioSession.InterruptionOptions(rawValue: rawOpts)
                    if opts.contains(.shouldResume) {
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
            else { return }
            if reason == .oldDeviceUnavailable {
                Task { @MainActor [weak self] in
                    self?.pause()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.library?.flushListeningStats()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.library?.flushListeningStats()
            }
        }
    }

    // MARK: - Sleep Timer

    func setSleepTimer(_ choice: SleepTimerChoice) {
        sleepCountdownTimer?.invalidate()
        sleepCountdownTimer = nil
        sleepTimerChoice = choice

        guard let totalSec = choice.seconds else {
            sleepTimerRemainingSec = nil
            return
        }

        sleepTimerRemainingSec = totalSec
        sleepCountdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                guard let rem = self.sleepTimerRemainingSec else {
                    timer.invalidate()
                    return
                }
                if rem <= 1 {
                    timer.invalidate()
                    self.sleepCountdownTimer = nil
                    self.sleepTimerChoice = .off
                    self.sleepTimerRemainingSec = nil
                    self.pause()
                } else {
                    self.sleepTimerRemainingSec = rem - 1
                }
            }
        }
    }

    // MARK: - Queue & Transport API

    func play(track: Track, in contextQueue: [Track]? = nil, presentFullPlayer: Bool = false) {
        if let list = contextQueue, !list.isEmpty {
            radioGeneration += 1
            radioTask?.cancel()
            radioTask = nil
            isFetchingRadio = false
            queue = list
            currentIndex = list.firstIndex(where: { $0.id == track.id }) ?? 0
        } else if let existingIdx = queue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = existingIdx
        } else {
            queue.insert(track, at: max(0, currentIndex + 1))
            currentIndex = max(0, currentIndex + 1)
        }
        if presentFullPlayer {
            showNowPlayingSheet = true
        }
        startTrackAtCurrentIndex(useCrossfade: false)
    }

    func playAll(_ tracks: [Track], shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        radioGeneration += 1
        radioTask?.cancel()
        radioTask = nil
        isFetchingRadio = false
        isShuffleEnabled = shuffled
        queue = shuffled ? tracks.shuffled() : tracks
        currentIndex = 0
        showNowPlayingSheet = true
        startTrackAtCurrentIndex(useCrossfade: false)
    }

    func enqueueNext(_ track: Track) {
        if queue.isEmpty {
            play(track: track)
            return
        }
        let insertIdx = min(queue.count, currentIndex + 1)
        queue.insert(track, at: insertIdx)
    }

    func appendToQueue(_ track: Track) {
        if queue.isEmpty {
            play(track: track)
            return
        }
        queue.append(track)
    }

    func removeFromQueue(at index: Int) {
        guard index >= 0 && index < queue.count, index != currentIndex else { return }
        queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        }
    }

    func jumpToQueueIndex(_ index: Int) {
        guard index >= 0 && index < queue.count else { return }
        if index == currentIndex {
            togglePlayPause()
            return
        }
        currentIndex = index
        startTrackAtCurrentIndex(useCrossfade: false)
    }

    func clearUpcomingQueue() {
        guard currentIndex >= 0 && currentIndex + 1 < queue.count else { return }
        queue.removeSubrange((currentIndex + 1)..<queue.count)
        preloadedSlotItem = nil
    }

    func clearEarlierQueue() {
        guard currentIndex > 0 && currentIndex < queue.count else { return }
        queue.removeSubrange(0..<currentIndex)
        currentIndex = 0
    }

    func extendQueueFromCurrentTrack() {
        guard let seed = currentTrack else { return }
        triggerRadioExtension(seedId: seed.id)
    }

    func startRadio(from seedTrack: Track, presentFullPlayer: Bool = true) {
        play(track: seedTrack, in: [seedTrack], presentFullPlayer: presentFullPlayer)
        // `startTrackAtCurrentIndex` already schedules radio extension when `autoRadio == true`.
        if library?.autoRadio != true {
            triggerRadioExtension(seedId: seedTrack.id)
        }
    }

    func retryCurrentTrack() {
        guard let track = currentTrack else { return }
        retriedTrackIds.remove(track.id)
        prefetchedStreams.removeValue(forKey: track.id)
        preloadedSlotItem = nil
        playbackError = nil
        CoreBridge.shared.resetSession()
        startTrackAtCurrentIndex(useCrossfade: false, recordHistory: false)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard currentTrack != nil else { return }
        lastMeteredPlaybackSec = nil
        try? AVAudioSession.sharedInstance().setActive(true)
        players[activeSlot].play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        lastMeteredPlaybackSec = nil
        library?.flushListeningStats()
        cancelCrossfade(stopOutgoing: true)
        players[activeSlot].pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        lastMeteredPlaybackSec = nil
        let dur = progress.duration
        let maxDur = dur > 0 ? dur : max(seconds, 1)
        let clamped = max(0, min(seconds, maxDur))

        if dur > 5 && clamped >= dur - 0.35 {
            if repeatMode == .one {
                seek(to: 0)
            } else {
                playNext(manual: false)
            }
            return
        }

        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        isSeeking = true
        progress.currentTime = clamped
        players[activeSlot].seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSeeking = false
                self.updateNowPlayingInfo()
            }
        }
        updateNowPlayingInfo()
    }

    private var playHistory: [Track] = []
    private var confirmedPlayedTrack: Track?
    private var recordedPlayGen: Int = -1
    private var lastRewindTapAt: Date = .distantPast

    func playPrevious() {
        let now = Date()
        let shouldRewind = precisePlaybackTime > 4.0
            && now.timeIntervalSince(lastRewindTapAt) >= 2.5
            && playbackError == nil
        if shouldRewind {
            lastRewindTapAt = now
            seek(to: 0)
            return
        }
        lastRewindTapAt = .distantPast
        guard !queue.isEmpty else { return }
        let currentId = currentTrack?.id
        while let prev = playHistory.popLast() {
            if prev.id == currentId {
                continue
            }
            if let idx = queue.firstIndex(where: { $0.id == prev.id }) {
                currentIndex = idx
            } else {
                let insertIdx = min(max(0, currentIndex), queue.count)
                queue.insert(prev, at: insertIdx)
                currentIndex = insertIdx
            }
            startTrackAtCurrentIndex(useCrossfade: false, recordHistory: false)
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
            startTrackAtCurrentIndex(useCrossfade: false, recordHistory: false)
        } else if repeatMode == .all && queue.count > 1 {
            currentIndex = queue.count - 1
            startTrackAtCurrentIndex(useCrossfade: false, recordHistory: false)
        } else {
            seek(to: 0)
        }
    }

    func playNext(manual: Bool) {
        if !manual && sleepTimerChoice == .endOfTrack {
            sleepTimerChoice = .off
            sleepTimerRemainingSec = nil
            pause()
            return
        }
        guard !queue.isEmpty else { return }
        if !manual && repeatMode == .one {
            seek(to: 0)
            resume()
            return
        }
        if let nextIdx = nextTrackIndex(manual: manual) {
            currentIndex = nextIdx
            let cfSec = library?.crossfadeSeconds ?? 0
            let shouldCrossfade = !manual && cfSec > 0.25 && isPlaying
            startTrackAtCurrentIndex(useCrossfade: shouldCrossfade)
        } else if (manual || library?.autoRadio == true), let seed = currentTrack {
            let expectedGen = currentLoadGeneration
            Task {
                if let existingTask = self.radioTask {
                    await existingTask.value
                } else {
                    await self.extendQueueWithRadio(seedId: seed.id)
                }
                guard self.currentLoadGeneration == expectedGen else { return }
                if let nextIdx = self.nextTrackIndex(manual: manual) {
                    self.currentIndex = nextIdx
                    self.startTrackAtCurrentIndex(useCrossfade: false)
                } else if manual && self.queue.count > 1 {
                    self.currentIndex = 0
                    self.startTrackAtCurrentIndex(useCrossfade: false)
                } else {
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                }
            }
        } else {
            isPlaying = false
            updateNowPlayingInfo()
        }
    }

    private func nextTrackIndex(manual: Bool = false) -> Int? {
        guard !queue.isEmpty else { return nil }
        if isShuffleEnabled && queue.count > 1 {
            let candidates = queue.indices.filter { $0 != currentIndex }
            return candidates.randomElement()
        }
        if currentIndex + 1 < queue.count {
            return currentIndex + 1
        }
        if repeatMode == .all && (!manual || queue.count > 1) {
            return 0
        }
        return nil
    }

    // MARK: - Core Stream Loading, Preloading & Dual-Player Crossfade

    private func startTrackAtCurrentIndex(useCrossfade: Bool, recordHistory: Bool = true) {
        guard let track = currentTrack else { return }
        if recordHistory, let prev = confirmedPlayedTrack, prev.id != track.id {
            playHistory.append(prev)
            if playHistory.count > 50 { playHistory.removeFirst() }
        }
        lastRewindTapAt = .distantPast
        library?.flushListeningStats()
        lastMeteredPlaybackSec = nil
        currentTrackListenedSec = 0
        playbackError = nil
        isBuffering = true
        currentLoadGeneration += 1
        let gen = currentLoadGeneration

        if !useCrossfade {
            cancelCrossfade(stopOutgoing: isCrossfading)
            players[activeSlot].pause()
        }

        progress.currentTime = 0
        isSeeking = false
        activePlayerItem = nil
        if track.durationSec > 0 {
            authoritativeDuration = Double(track.durationSec)
            library?.rememberDuration(Double(track.durationSec), for: track.id)
        } else {
            authoritativeDuration = library?.knownDuration(for: track.id)
        }
        progress.duration = authoritativeDuration ?? 0
        pendingStreamToCache = nil
        if !retriedTrackIds.contains(track.id) {
            retriedTrackIds.removeAll()
        }
        updateNowPlayingInfo(loadArtwork: true)

        // Extend radio proactively when reaching the tail of the queue.
        if library?.autoRadio == true && currentIndex >= queue.count - 2 {
            triggerRadioExtension(seedId: track.id)
        }

        // Fast zero-ms path: reuse pre-buffered AVPlayerItem already attached to the inactive slot.
        if let pre = preloadedSlotItem, pre.videoId == track.id, pre.slot != activeSlot {
            preloadedSlotItem = nil
            let oldSlot = activeSlot
            if !useCrossfade {
                players[oldSlot].replaceCurrentItem(with: nil)
            }
            activatePlayerItem(pre.item, for: track, useCrossfade: useCrossfade, preloadedInSlot: pre.slot)
            return
        }
        preloadedSlotItem = nil
        if !isCrossfading {
            let idle = 1 - activeSlot
            players[idle].pause()
            players[idle].replaceCurrentItem(with: nil)
        }

        Task {
            do {
                let item = try await buildPlayerItem(for: track)
                guard gen == self.currentLoadGeneration else { return }
                self.activatePlayerItem(item, for: track, useCrossfade: useCrossfade)
            } catch {
                guard gen == self.currentLoadGeneration else { return }
                self.isBuffering = false
                self.isPlaying = false
                self.playbackError = error.localizedDescription
                DiagnosticLog.shared.log("Player", "resolve failed (\(track.id)): \(error.localizedDescription)")
                self.updateNowPlayingInfo()
            }
        }
    }

    private func buildPlayerItem(for track: Track, isPreload: Bool = false) async throws -> AVPlayerItem {
        if let localURL = library?.localAudioURL(for: track.id),
           let lib = library,
           localURL.isFileURL {
            let stdPath = localURL.standardizedFileURL.path
            let dlBase = lib.downloadsDirectory.standardizedFileURL.path
            let cacheBase = lib.streamCacheDirectory.standardizedFileURL.path
            guard stdPath.hasPrefix(dlBase.hasSuffix("/") ? dlBase : dlBase + "/")
                || stdPath.hasPrefix(cacheBase.hasSuffix("/") ? cacheBase : cacheBase + "/") else {
                throw CoreError.backend("Blocked local audio path outside app storage")
            }
            let asset = AVURLAsset(
                url: localURL,
                options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            )
            if !isPreload && authoritativeDuration == nil {
                let vid = track.id
                Task {
                    if let meta = try? await CoreBridge.shared.fetchMeta(videoId: vid),
                       let dur = meta.durationSec, dur > 1 {
                        await MainActor.run {
                            self.library?.rememberDuration(Double(dur), for: vid)
                            if self.currentTrack?.id == vid {
                                self.authoritativeDuration = Double(dur)
                                self.progress.duration = Double(dur)
                                self.updateNowPlayingInfo()
                            }
                        }
                    }
                }
            }
            let item = AVPlayerItem(asset: asset)
            item.audioMix = await EQEngine.shared.makeAudioMix(for: asset)
            return item
        }

        let stream: StreamInfo
        if let cachedStream = prefetchedStreams.removeValue(forKey: track.id) {
            stream = cachedStream
        } else {
            stream = try await CoreBridge.shared.resolveAudio(videoId: track.id)
        }

        if let streamDur = stream.durationSec, streamDur > 1 {
            await MainActor.run {
                self.library?.rememberDuration(streamDur, for: track.id)
                if !isPreload && self.currentTrack?.id == track.id {
                    self.authoritativeDuration = streamDur
                    self.progress.duration = streamDur
                }
            }
        }

        guard let remoteURL = URL(string: stream.url),
              remoteURL.scheme?.lowercased() == "https",
              let host = remoteURL.host, !host.isEmpty else {
            throw CoreError.backend("Invalid or insecure stream URL")
        }

        if !isPreload {
            // Defer disk caching until AVPlayerItem reaches .readyToPlay so we don't compete for mobile bandwidth.
            pendingStreamToCache = (track.id, stream)
        }

        let cleanUA = String(stream.userAgent.unicodeScalars.filter { $0.value != 10 && $0.value != 13 && $0.value != 0 })
        let options: [String: Any] = cleanUA.isEmpty ? [:] : [
            "AVURLAssetHTTPHeaderFieldsKey": [
                "User-Agent": cleanUA
            ]
        ]
        let asset = AVURLAsset(url: remoteURL, options: options)
        if stream.hls {
            hlsAssetURLs.insert(remoteURL)
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12.0
        return item
    }

    private func attachEQIfNeeded(to item: AVPlayerItem) {
        guard item.audioMix == nil else { return }
        if let urlAsset = item.asset as? AVURLAsset, hlsAssetURLs.contains(urlAsset.url) {
            return
        }
        let asset = item.asset
        Task {
            guard let mix = await EQEngine.shared.makeAudioMix(for: asset) else { return }
            await MainActor.run {
                if item.status != .failed && item.audioMix == nil {
                    item.audioMix = mix
                }
            }
        }
    }

    private func activatePlayerItem(
        _ item: AVPlayerItem,
        for track: Track,
        useCrossfade: Bool,
        preloadedInSlot: Int? = nil
    ) {
        try? AVAudioSession.sharedInstance().setActive(true)

        let outgoingSlot = activeSlot
        let incomingSlot = preloadedInSlot ?? (useCrossfade ? (1 - activeSlot) : activeSlot)
        activeSlot = incomingSlot
        activePlayerItem = item

        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        if let fobs = failedEndObserver {
            NotificationCenter.default.removeObserver(fobs)
            failedEndObserver = nil
        }
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isCrossfading else { return }
                self.playNext(manual: false)
            }
        }

        failedEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor [weak self] in
                self?.handleItemFailure(for: track, error: err)
            }
        }

        let itemGen = currentLoadGeneration
        let confirmReadyToPlay: () -> Void = { [weak self] in
            guard let self, self.currentLoadGeneration == itemGen else { return }
            self.confirmedPlayedTrack = track
            if self.recordedPlayGen != itemGen {
                self.recordedPlayGen = itemGen
                self.library?.recordTrackStarted(track)
            }
        }

        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentTrack?.id == track.id else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.playbackError = nil
                    self.retriedTrackIds.remove(track.id)
                    confirmReadyToPlay()
                    self.attachEQIfNeeded(to: observedItem)
                    self.updateNowPlayingInfo()
                    self.prefetchUpcomingTrackIfNeeded()
                    if let pending = self.pendingStreamToCache, pending.videoId == track.id {
                        self.library?.cacheStreamInBackground(videoId: pending.videoId, stream: pending.stream)
                        self.pendingStreamToCache = nil
                    }
                case .failed:
                    self.handleItemFailure(for: track, error: observedItem.error)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        let incoming = players[incomingSlot]
        if preloadedInSlot == nil {
            incoming.replaceCurrentItem(with: item)
        }
        if item.status == .readyToPlay {
            isBuffering = false
            confirmReadyToPlay()
            attachEQIfNeeded(to: item)
            prefetchUpcomingTrackIfNeeded()
        }
        isPlaying = true

        // Only fall back to AVAsset duration if InnerTube metadata had no duration at all.
        if authoritativeDuration == nil {
            Task {
                if let cmDur = try? await item.asset.load(.duration) {
                    let secs = cmDur.seconds
                    if secs.isFinite && secs > 1 {
                        await MainActor.run {
                            if self.currentTrack?.id == track.id && self.authoritativeDuration == nil {
                                self.progress.duration = secs
                                self.updateNowPlayingInfo()
                            }
                        }
                    }
                }
            }
        }

        let fadeDuration = library?.crossfadeSeconds ?? 0
        if useCrossfade && fadeDuration > 0.25 && outgoingSlot != incomingSlot {
            beginVolumeCrossfade(
                outgoing: players[outgoingSlot],
                incoming: incoming,
                durationSec: fadeDuration
            )
        } else {
            incoming.volume = 1.0
            incoming.play()
        }

        updateNowPlayingInfo()
    }

    private func handleItemFailure(for track: Track, error: Error?) {
        guard currentTrack?.id == track.id else { return }
        if !retriedTrackIds.contains(track.id) {
            retriedTrackIds.insert(track.id)
            prefetchedStreams.removeValue(forKey: track.id)
            preloadedSlotItem = nil
            CoreBridge.shared.resetSession()
            startTrackAtCurrentIndex(useCrossfade: false)
            return
        }
        isBuffering = false
        isPlaying = false
        playbackError = error?.localizedDescription ?? "Stream failed to load"
        DiagnosticLog.shared.log("Player", "item failed: \(playbackError ?? "")")
        updateNowPlayingInfo()
    }

    private func beginVolumeCrossfade(outgoing: AVPlayer, incoming: AVPlayer, durationSec: Double) {
        crossfadeTimer?.invalidate()
        isCrossfading = true
        incoming.volume = 0.0
        incoming.play()

        let steps = max(8, Int(durationSec * 20.0))
        let stepInterval = durationSec / Double(steps)
        crossfadeStep = 0

        crossfadeTimer = Timer.scheduledTimer(withTimeInterval: stepInterval, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.crossfadeStep += 1
                let progress = min(1.0, Float(self.crossfadeStep) / Float(steps))
                incoming.volume = sin(progress * .pi * 0.5)
                outgoing.volume = cos(progress * .pi * 0.5)

                if self.crossfadeStep >= steps {
                    timer.invalidate()
                    outgoing.pause()
                    outgoing.replaceCurrentItem(with: nil)
                    outgoing.volume = 1.0
                    incoming.volume = 1.0
                    self.isCrossfading = false
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func cancelCrossfade(stopOutgoing: Bool) {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        if isCrossfading {
            let inactiveSlot = 1 - activeSlot
            if stopOutgoing {
                players[inactiveSlot].pause()
                players[inactiveSlot].replaceCurrentItem(with: nil)
            }
            players[inactiveSlot].volume = 1.0
            players[activeSlot].volume = 1.0
            isCrossfading = false
        }
    }

    private func handlePeriodicTime(slot: Int, time: CMTime) {
        guard slot == activeSlot, !isSeeking else { return }
        let secs = time.seconds
        guard secs.isFinite && secs >= 0 else { return }

        let dur = progress.duration
        progress.currentTime = dur > 0 ? min(secs, dur) : secs

        if players[slot].timeControlStatus == .playing {
            if let prev = lastMeteredPlaybackSec {
                let delta = secs - prev
                if delta > 0 && delta <= 2.5 {
                    currentTrackListenedSec += delta
                    library?.addListeningTime(delta)
                    if qualifiedPlayGen != currentLoadGeneration, let track = currentTrack {
                        let trackDur = dur > 1 ? dur : Double(track.durationSec)
                        let threshold = trackDur > 0 ? min(15.0, max(5.0, trackDur * 0.30)) : 12.0
                        if currentTrackListenedSec >= threshold {
                            qualifiedPlayGen = currentLoadGeneration
                            library?.recordQualifiedPlay(track)
                        }
                    }
                }
            }
            lastMeteredPlaybackSec = secs
        } else {
            lastMeteredPlaybackSec = nil
        }

        if isBuffering && players[slot].timeControlStatus == .playing {
            isBuffering = false
            updateNowPlayingInfo()
        }

        guard dur > 5 else { return }
        let remaining = dur - progress.currentTime

        // Stop/advance cleanly if the underlying stream has trailing silence past authoritative duration.
        if secs >= dur + 0.35 && isPlaying && !isCrossfading {
            playNext(manual: false)
            return
        }

        // Preload next track AVPlayerItem 16s ahead so skip and crossfade start with zero delay.
        if remaining <= 16.0 && remaining > 1.0 {
            prefetchUpcomingTrackIfNeeded()
        }

        // Trigger automatic crossfade when entering the crossfade window.
        let cfSec = library?.crossfadeSeconds ?? 0
        if cfSec >= 0.5 && isPlaying && !isCrossfading && remaining <= cfSec && remaining > 0.3 {
            if repeatMode != .one && nextTrackIndex() != nil {
                playNext(manual: false)
            }
        }
    }

    private func prefetchUpcomingTrackIfNeeded() {
        guard !isCrossfading,
              let nextIdx = nextTrackIndex(),
              nextIdx >= 0 && nextIdx < queue.count else { return }
        let nextTrack = queue[nextIdx]
        let targetSlot = 1 - activeSlot

        guard preloadedSlotItem?.videoId != nextTrack.id,
              prefetchingId != nextTrack.id else { return }

        prefetchingId = nextTrack.id
        Task {
            defer { if self.prefetchingId == nextTrack.id { self.prefetchingId = nil } }
            if let item = try? await buildPlayerItem(for: nextTrack, isPreload: true) {
                guard !self.isCrossfading,
                      self.activeSlot != targetSlot,
                      self.nextTrackIndex() == nextIdx else { return }
                let idlePlayer = self.players[targetSlot]
                idlePlayer.pause()
                idlePlayer.volume = 0.0
                idlePlayer.replaceCurrentItem(with: item)
                self.attachEQIfNeeded(to: item)
                self.preloadedSlotItem = (targetSlot, nextTrack.id, item)
            }

            // Also resolve URL for the track after next so consecutive manual skips stay fast.
            let afterIdx = nextIdx + 1
            if afterIdx < self.queue.count {
                let afterTrack = self.queue[afterIdx]
                if self.library?.localAudioURL(for: afterTrack.id) == nil,
                   self.prefetchedStreams[afterTrack.id] == nil,
                   let info = try? await CoreBridge.shared.resolveAudio(videoId: afterTrack.id) {
                    self.prefetchedStreams[afterTrack.id] = info
                }
            }
        }
    }

    private func triggerRadioExtension(seedId: String) {
        guard !isFetchingRadio, radioTask == nil, !seedId.isEmpty else { return }
        let gen = radioGeneration
        radioTask = Task { [weak self] in
            guard let self else { return }
            await self.extendQueueWithRadio(seedId: seedId)
            await MainActor.run {
                if gen == self.radioGeneration {
                    self.radioTask = nil
                }
            }
        }
    }

    private func extendQueueWithRadio(seedId: String) async {
        guard !isFetchingRadio, !seedId.isEmpty else { return }
        let gen = radioGeneration
        isFetchingRadio = true
        defer {
            if gen == self.radioGeneration {
                self.isFetchingRadio = false
            }
        }

        guard let tracks = try? await CoreBridge.shared.fetchRadio(videoId: seedId, limit: 25) else {
            return
        }
        guard !Task.isCancelled, gen == self.radioGeneration else { return }
        let existingIds = Set(queue.map(\.id))
        let fresh = tracks.filter { !existingIds.contains($0.id) }
        if !fresh.isEmpty {
            queue.append(contentsOf: fresh)
            prefetchUpcomingTrackIfNeeded()
        }
    }

    // MARK: - Lock Screen / Dynamic Island & Dynamic Palette

    private func updateNowPlayingInfo(loadArtwork: Bool = false) {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            ArtworkPaletteExtractor.shared.reset()
            return
        }

        let effectivePlaying = isPlaying && !isBuffering
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = track.title
        info[MPMediaItemPropertyArtist] = track.artist
        if !track.album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = track.album
        }
        let dur = progress.duration > 0 ? progress.duration : Double(track.durationSec)
        info[MPMediaItemPropertyPlaybackDuration] = dur
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = precisePlaybackTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = effectivePlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyIsLiveStream] = false

        if let cachedArt = artworkCache[track.id] {
            info[MPMediaItemPropertyArtwork] = cachedArt
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = effectivePlaying ? .playing : .paused

        if loadArtwork, let artURL = track.highResArtworkURL {
            if let memImg = ArtworkCache.shared.image(for: artURL) {
                ArtworkPaletteExtractor.shared.update(for: track.id, image: memImg)
            } else {
                ArtworkPaletteExtractor.shared.update(for: track.id, image: nil)
                let trackId = track.id
                Task.detached(priority: .utility) {
                    guard let (data, _) = try? await ArtworkCache.imageSession.data(from: artURL),
                          let image = UIImage(data: data) else { return }
                    let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        ArtworkCache.shared.store(image, for: artURL)
                        self.artworkCache[trackId] = artwork
                        if self.currentTrack?.id == trackId {
                            ArtworkPaletteExtractor.shared.update(for: trackId, image: image)
                            self.updateNowPlayingInfo(loadArtwork: false)
                        }
                    }
                }
            }
        }
    }
}
