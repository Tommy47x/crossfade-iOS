import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

@MainActor
final class AudioPlayerManager: ObservableObject {
    // Queue & Playback State
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int = -1
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false
    @Published private(set) var isCrossfading: Bool = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var isShuffleEnabled: Bool = false
    @Published var repeatMode: RepeatMode = .off
    @Published var playbackError: String?

    // Lyrics State
    @Published private(set) var lyrics: LyricsPayload?
    @Published private(set) var isLoadingLyrics: Bool = false

    // Navigation presentation
    @Published var showNowPlayingSheet: Bool = false
    @Published var showImmersiveLyrics: Bool = false

    var currentTrack: Track? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    // Dual AVPlayer slots for gapless crossfade
    private let players: [AVPlayer] = [AVPlayer(), AVPlayer()]
    private var activeSlot: Int = 0
    private var timeObservers: [Any?] = [nil, nil]
    private var endObserver: NSObjectProtocol?
    private var failedEndObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlObservers: [NSKeyValueObservation?] = [nil, nil]
    private var crossfadeTimer: Timer?
    private var crossfadeStep: Int = 0
    private var prefetchedStreams: [String: StreamInfo] = [:]
    private var prefetchingId: String?
    private var isFetchingRadio: Bool = false
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var currentLoadGeneration: Int = 0
    private var authoritativeDuration: Double?
    private var retriedTrackIds: Set<String> = []
    private var pendingStreamToCache: (videoId: String, stream: StreamInfo)?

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
                        if self.isPlaying {
                            self.isBuffering = true
                        }
                    case .playing:
                        self.isBuffering = false
                    case .paused:
                        break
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
    }

    // MARK: - Queue & Transport API

    func play(track: Track, in contextQueue: [Track]? = nil, presentFullPlayer: Bool = false) {
        if let list = contextQueue, !list.isEmpty {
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

    func startRadio(from seedTrack: Track) {
        play(track: seedTrack, in: [seedTrack], presentFullPlayer: true)
        Task {
            await extendQueueWithRadio(seedId: seedTrack.id)
        }
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard currentTrack != nil else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        players[activeSlot].play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        cancelCrossfade(stopOutgoing: true)
        players[activeSlot].pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        let maxDur = duration > 0 ? duration : max(seconds, 1)
        let clamped = max(0, min(seconds, maxDur))
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        currentTime = clamped
        players[activeSlot].seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateNowPlayingInfo()
            }
        }
        updateNowPlayingInfo()
    }

    func playPrevious() {
        if currentTime > 3.5 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty else { return }
        if currentIndex > 0 {
            currentIndex -= 1
            startTrackAtCurrentIndex(useCrossfade: false)
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            startTrackAtCurrentIndex(useCrossfade: false)
        } else {
            seek(to: 0)
        }
    }

    func playNext(manual: Bool) {
        guard !queue.isEmpty else { return }
        if !manual && repeatMode == .one {
            seek(to: 0)
            resume()
            return
        }
        if let nextIdx = nextTrackIndex() {
            currentIndex = nextIdx
            let cfSec = library?.crossfadeSeconds ?? 0
            let shouldCrossfade = !manual && cfSec > 0.25 && isPlaying
            startTrackAtCurrentIndex(useCrossfade: shouldCrossfade)
        } else if library?.autoRadio == true, let seed = currentTrack {
            Task {
                await extendQueueWithRadio(seedId: seed.id)
                if let nextIdx = nextTrackIndex() {
                    currentIndex = nextIdx
                    startTrackAtCurrentIndex(useCrossfade: false)
                }
            }
        } else {
            isPlaying = false
            updateNowPlayingInfo()
        }
    }

    private func nextTrackIndex() -> Int? {
        guard !queue.isEmpty else { return nil }
        if isShuffleEnabled && queue.count > 1 {
            let candidates = queue.indices.filter { $0 != currentIndex }
            return candidates.randomElement()
        }
        if currentIndex + 1 < queue.count {
            return currentIndex + 1
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    // MARK: - Core Stream Loading & Dual-Player Crossfade

    private func startTrackAtCurrentIndex(useCrossfade: Bool) {
        guard let track = currentTrack else { return }
        playbackError = nil
        isBuffering = true
        currentLoadGeneration += 1
        let gen = currentLoadGeneration

        if !useCrossfade {
            cancelCrossfade(stopOutgoing: true)
            players[activeSlot].pause()
        }

        currentTime = 0
        authoritativeDuration = track.durationSec > 0 ? Double(track.durationSec) : nil
        duration = authoritativeDuration ?? 0
        pendingStreamToCache = nil
        if !retriedTrackIds.contains(track.id) {
            retriedTrackIds.removeAll()
        }
        library?.recordPlay(track)
        loadLyricsForCurrentTrack()
        updateNowPlayingInfo(loadArtwork: true)

        // Extend radio proactively when reaching the tail of the queue.
        if library?.autoRadio == true && currentIndex >= queue.count - 2 {
            Task { await extendQueueWithRadio(seedId: track.id) }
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
            }
        }
    }

    private func buildPlayerItem(for track: Track) async throws -> AVPlayerItem {
        if let localURL = library?.localAudioURL(for: track.id) {
            let asset = AVURLAsset(url: localURL)
            return AVPlayerItem(asset: asset)
        }

        let stream: StreamInfo
        if let cachedStream = prefetchedStreams.removeValue(forKey: track.id) {
            stream = cachedStream
        } else {
            stream = try await CoreBridge.shared.resolveAudio(videoId: track.id)
        }

        if let streamDur = stream.durationSec, streamDur > 1 {
            await MainActor.run {
                if self.currentTrack?.id == track.id {
                    self.authoritativeDuration = streamDur
                    self.duration = streamDur
                }
            }
        }

        guard let remoteURL = URL(string: stream.url) else {
            throw CoreError.backend("Invalid stream URL")
        }

        // Defer disk caching until AVPlayerItem reaches .readyToPlay so we don't compete for mobile bandwidth.
        pendingStreamToCache = (track.id, stream)

        let options: [String: Any] = [
            "AVURLAssetHTTPHeaderFieldsKey": [
                "User-Agent": stream.userAgent
            ]
        ]
        let asset = AVURLAsset(url: remoteURL, options: options)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12.0
        return item
    }

    private func activatePlayerItem(_ item: AVPlayerItem, for track: Track, useCrossfade: Bool) {
        try? AVAudioSession.sharedInstance().setActive(true)

        let outgoingSlot = activeSlot
        let incomingSlot = useCrossfade ? (1 - activeSlot) : activeSlot
        activeSlot = incomingSlot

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

        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentTrack?.id == track.id else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.playbackError = nil
                    self.retriedTrackIds.remove(track.id)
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
        incoming.replaceCurrentItem(with: item)
        isPlaying = true

        // Only fall back to AVAsset duration if InnerTube/track metadata had no duration.
        // YouTube itag 140 fMP4 streams often report ~2x duration in AVPlayerItem.
        if authoritativeDuration == nil {
            Task {
                if let cmDur = try? await item.asset.load(.duration) {
                    let secs = cmDur.seconds
                    if secs.isFinite && secs > 1 {
                        await MainActor.run {
                            if self.currentTrack?.id == track.id && self.authoritativeDuration == nil {
                                self.duration = secs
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
            CoreBridge.shared.resetSession()
            startTrackAtCurrentIndex(useCrossfade: false)
            return
        }
        isBuffering = false
        isPlaying = false
        playbackError = error?.localizedDescription ?? "Stream failed to load"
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
                // Equal-power-inspired smooth curve
                incoming.volume = sin(progress * .pi * 0.5)
                outgoing.volume = cos(progress * .pi * 0.5)

                if self.crossfadeStep >= steps {
                    timer.invalidate()
                    outgoing.pause()
                    outgoing.replaceCurrentItem(with: nil)
                    outgoing.volume = 1.0
                    incoming.volume = 1.0
                    self.isCrossfading = false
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
        guard slot == activeSlot else { return }
        let secs = time.seconds
        guard secs.isFinite && secs >= 0 else { return }
        currentTime = secs

        if let item = players[slot].currentItem {
            let itemDur = item.duration.seconds
            if itemDur.isFinite && itemDur > 1 {
                if let authDur = authoritativeDuration {
                    // Accept AVPlayerItem duration only if it agrees closely with InnerTube metadata
                    // (guards against the ~2x itag 140 container duration bug on iOS).
                    if abs(itemDur - authDur) <= max(6.0, authDur * 0.12) {
                        duration = itemDur
                    }
                } else {
                    duration = itemDur
                }
            }
        }

        guard duration > 5 else { return }
        let remaining = duration - currentTime

        // Prefetch next track stream 16s ahead so crossfade starts instantaneously.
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
        guard let nextIdx = nextTrackIndex(),
              nextIdx >= 0 && nextIdx < queue.count else { return }
        let nextTrack = queue[nextIdx]
        guard library?.localAudioURL(for: nextTrack.id) == nil,
              prefetchedStreams[nextTrack.id] == nil,
              prefetchingId != nextTrack.id else { return }

        prefetchingId = nextTrack.id
        Task {
            defer { if self.prefetchingId == nextTrack.id { self.prefetchingId = nil } }
            if let info = try? await CoreBridge.shared.resolveAudio(videoId: nextTrack.id) {
                self.prefetchedStreams[nextTrack.id] = info
            }
        }
    }

    private func extendQueueWithRadio(seedId: String) async {
        guard !isFetchingRadio, !seedId.isEmpty else { return }
        isFetchingRadio = true
        defer { isFetchingRadio = false }

        guard let tracks = try? await CoreBridge.shared.fetchRadio(videoId: seedId, limit: 25) else {
            return
        }
        let existingIds = Set(queue.map(\.id))
        let fresh = tracks.filter { !existingIds.contains($0.id) }
        if !fresh.isEmpty {
            queue.append(contentsOf: fresh)
        }
    }

    // MARK: - Synced Lyrics

    func loadLyricsForCurrentTrack() {
        guard let track = currentTrack else {
            lyrics = nil
            return
        }
        lyrics = nil
        isLoadingLyrics = true
        let trackId = track.id
        let lang = (library?.lyricsTranslationEnabled == true)
            ? (library?.lyricsTranslationLang ?? "en")
            : "en"

        Task {
            let result = try? await CoreBridge.shared.fetchLyrics(videoId: trackId, targetLang: lang)
            guard self.currentTrack?.id == trackId else { return }
            self.lyrics = result
            self.isLoadingLyrics = false
        }
    }

    func activeLyricIndex(at timeSec: Double) -> Int? {
        guard let payload = lyrics, payload.synced, !payload.lines.isEmpty else { return nil }
        var active: Int?
        for (idx, line) in payload.lines.enumerated() {
            if timeSec + 0.18 >= line.startTimeSec {
                active = idx
            } else {
                break
            }
        }
        return active
    }

    // MARK: - Deterministic UI Test Preview Seeding

    func seedUITestPreview() {
        let sample = Track(
            id: "dQw4w9WgXcQ",
            title: "Go Easy",
            artist: "Dua Lipa",
            album: "Crossfade Preview",
            durationSec: 192
        )
        queue = [sample]
        currentIndex = 0
        currentTime = 46
        duration = 192
        authoritativeDuration = 192
        isPlaying = true

        let sampleLyricsJSON = """
        {
          "none": false,
          "synced": true,
          "source": "Unison",
          "language": "en",
          "translation_state": "done",
          "translation_lang": "ro",
          "lines": [
            {"t": 12, "text": "Midnight glow across the glass", "translation": "Strălucire de miez de noapte pe sticlă"},
            {"t": 44, "text": "Every beat flows smooth and clear", "translation": "Fiecare ritm curge lin și clar"},
            {"t": 58, "text": "Hold the line and fade into the night", "translation": "Păstrează ritmul și intră în noapte"}
          ]
        }
        """
        if let data = sampleLyricsJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(LyricsPayload.self, from: data) {
            self.lyrics = decoded
        }
    }

    // MARK: - Lock Screen / Dynamic Island Metadata

    private func updateNowPlayingInfo(loadArtwork: Bool = false) {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = track.title
        info[MPMediaItemPropertyArtist] = track.artist
        if !track.album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = track.album
        }
        info[MPMediaItemPropertyPlaybackDuration] = duration > 0 ? duration : Double(track.durationSec)
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyIsLiveStream] = false

        if let cachedArt = artworkCache[track.id] {
            info[MPMediaItemPropertyArtwork] = cachedArt
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        if loadArtwork, artworkCache[track.id] == nil, let artURL = track.highResArtworkURL {
            let trackId = track.id
            Task.detached(priority: .utility) {
                guard let (data, _) = try? await URLSession.shared.data(from: artURL),
                      let image = UIImage(data: data) else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.artworkCache[trackId] = artwork
                    if self.currentTrack?.id == trackId {
                        self.updateNowPlayingInfo(loadArtwork: false)
                    }
                }
            }
        }
    }
}
