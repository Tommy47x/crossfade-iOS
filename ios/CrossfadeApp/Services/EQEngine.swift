import Accelerate
import AVFoundation
import CoreMedia
import Foundation
import MediaToolbox
import os

enum EQPreset: String, CaseIterable, Identifiable, Codable {
    case flat = "Flat"
    case bassBoost = "Bass Boost"
    case vocal = "Vocal"
    case rock = "Rock"
    case custom = "Custom"

    var id: String { rawValue }

    var defaultGains: [Double] {
        switch self {
        case .flat:      return [0.0, 0.0, 0.0, 0.0, 0.0]
        case .bassBoost: return [6.0, 4.0, 0.0, 0.0, 1.0]
        case .vocal:     return [-2.0, -1.0, 3.5, 4.5, 1.5]
        case .rock:      return [4.5, 2.0, -1.5, 2.5, 4.0]
        case .custom:    return [0.0, 0.0, 0.0, 0.0, 0.0]
        }
    }
}

final class EQEngine: ObservableObject {
    static let shared = EQEngine()

    static let bandFrequencies: [Double] = [60, 230, 910, 3600, 14000]
    static let bandLabels: [String] = ["60 Hz", "230 Hz", "910 Hz", "3.6 kHz", "14 kHz"]
    static let bandCount = 5

    private static let enabledKey = "cf_eq_enabled"
    private static let presetKey = "cf_eq_preset"
    private static let gainsKey = "cf_eq_gains"

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            syncStateLock()
        }
    }

    @Published var preset: EQPreset {
        didSet {
            UserDefaults.standard.set(preset.rawValue, forKey: Self.presetKey)
        }
    }

    @Published var gains: [Double] {
        didSet {
            let clamped = Self.normalizeGains(gains)
            if clamped != gains {
                gains = clamped
                return
            }
            UserDefaults.standard.set(gains, forKey: Self.gainsKey)
            syncStateLock()
        }
    }

    private struct SharedState {
        var enabled: Bool
        var gains: (Double, Double, Double, Double, Double)
        var generation: UInt64
    }

    private var lock = os_unfair_lock_s()
    private var sharedState: SharedState

    private init() {
        let ud = UserDefaults.standard
        let savedEnabled = ud.object(forKey: Self.enabledKey) as? Bool ?? true
        let savedPreset = EQPreset(rawValue: ud.string(forKey: Self.presetKey) ?? "") ?? .flat
        let savedGains = Self.normalizeGains(ud.array(forKey: Self.gainsKey) as? [Double] ?? savedPreset.defaultGains)

        self.isEnabled = savedEnabled
        self.preset = savedPreset
        self.gains = savedGains
        self.sharedState = SharedState(
            enabled: savedEnabled,
            gains: (savedGains[0], savedGains[1], savedGains[2], savedGains[3], savedGains[4]),
            generation: 1
        )
    }

    func applyPreset(_ newPreset: EQPreset) {
        preset = newPreset
        if newPreset != .custom {
            gains = newPreset.defaultGains
        }
    }

    func setBand(_ index: Int, gainDb: Double) {
        guard index >= 0 && index < Self.bandCount else { return }
        var next = gains
        next[index] = min(12.0, max(-12.0, gainDb))
        gains = next
        if preset != .custom {
            preset = .custom
        }
    }

    func resetToFlat() {
        applyPreset(.flat)
    }

    fileprivate func snapshot() -> (enabled: Bool, gains: (Double, Double, Double, Double, Double), generation: UInt64) {
        os_unfair_lock_lock(&lock)
        let copy = sharedState
        os_unfair_lock_unlock(&lock)
        return (copy.enabled, copy.gains, copy.generation)
    }

    private func syncStateLock() {
        let g = Self.normalizeGains(gains)
        os_unfair_lock_lock(&lock)
        sharedState.enabled = isEnabled
        sharedState.gains = (g[0], g[1], g[2], g[3], g[4])
        sharedState.generation &+= 1
        os_unfair_lock_unlock(&lock)
    }

    private static func normalizeGains(_ raw: [Double]) -> [Double] {
        var out = Array(raw.prefix(bandCount))
        while out.count < bandCount { out.append(0.0) }
        return out.map { min(12.0, max(-12.0, $0)) }
    }

    // MARK: - AVAudioMix + MTAudioProcessingTap Builder

    func makeAudioMix(for asset: AVAsset) async -> AVAudioMix? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let audioTrack = tracks.first else {
            return nil
        }

        let context = EQTapContext()
        let clientInfo = Unmanaged.passRetained(context).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: eqTapInit,
            finalize: eqTapFinalize,
            prepare: eqTapPrepare,
            unprepare: eqTapUnprepare,
            process: eqTapProcess
        )

        var tapOut: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapOut
        )
        guard status == noErr, let tap = tapOut?.takeRetainedValue() else {
            Unmanaged<EQTapContext>.fromOpaque(clientInfo).release()
            return nil
        }

        let params = AVMutableAudioMixInputParameters(track: audioTrack)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}

// MARK: - Per-Tap Real-Time DSP Context (Zero ARC/Heap Allocations in Render Callback)

private final class EQTapContext {
    var sampleRate: Double = 44100.0
    var channels: Int = 2
    var maxFrames: Int = 4096
    var isNonInterleaved: Bool = true
    var isFloat32: Bool = true

    var lastGeneration: UInt64 = 0
    var isBypassed: Bool = true

    var setups: [vDSP_biquad_Setup?] = []
    var delays: [UnsafeMutablePointer<Float>] = []
    var scratchA: UnsafeMutablePointer<Float>?
    var scratchB: UnsafeMutablePointer<Float>?
    var coeffs: [Double] = Array(repeating: 0.0, count: EQEngine.bandCount * 5)

    func prepare(sampleRate: Double, channels: Int, maxFrames: Int, isNonInterleaved: Bool, isFloat32: Bool) {
        unprepare()
        self.sampleRate = sampleRate > 1000 ? sampleRate : 44100.0
        self.channels = max(1, min(8, channels))
        self.maxFrames = max(256, maxFrames)
        self.isNonInterleaved = isNonInterleaved
        self.isFloat32 = isFloat32
        self.lastGeneration = 0

        let snap = EQEngine.shared.snapshot()
        updateCoefficients(gains: snap.gains)
        self.lastGeneration = snap.generation
        self.isBypassed = !snap.enabled || Self.isFlat(snap.gains)

        let delayCount = 2 * EQEngine.bandCount + 2
        for _ in 0..<self.channels {
            let setup = coeffs.withUnsafeBufferPointer { buf in
                vDSP_biquad_CreateSetup(buf.baseAddress!, vDSP_Length(EQEngine.bandCount))
            }
            setups.append(setup)

            let d = UnsafeMutablePointer<Float>.allocate(capacity: delayCount)
            d.initialize(repeating: 0, count: delayCount)
            delays.append(d)
        }

        let scratchA = UnsafeMutablePointer<Float>.allocate(capacity: self.maxFrames)
        scratchA.initialize(repeating: 0, count: self.maxFrames)
        self.scratchA = scratchA

        let scratchB = UnsafeMutablePointer<Float>.allocate(capacity: self.maxFrames)
        scratchB.initialize(repeating: 0, count: self.maxFrames)
        self.scratchB = scratchB
    }

    func unprepare() {
        for s in setups {
            if let s {
                vDSP_biquad_DestroySetup(s)
            }
        }
        setups.removeAll()

        for d in delays {
            d.deallocate()
        }
        delays.removeAll()

        scratchA?.deallocate()
        scratchA = nil
        scratchB?.deallocate()
        scratchB = nil
    }

    func refreshIfNeeded() {
        let snap = EQEngine.shared.snapshot()
        guard snap.generation != lastGeneration else { return }
        lastGeneration = snap.generation
        let flat = Self.isFlat(snap.gains)
        isBypassed = !snap.enabled || flat
        if isBypassed {
            resetDelays()
            return
        }
        updateCoefficients(gains: snap.gains)
        coeffs.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for s in setups {
                if let s {
                    vDSP_biquad_SetCoefficientsDouble(s, ptr, 0, vDSP_Length(EQEngine.bandCount))
                }
            }
        }
    }

    private func resetDelays() {
        let delayCount = 2 * EQEngine.bandCount + 2
        for d in delays {
            d.initialize(repeating: 0, count: delayCount)
        }
    }

    private static func isFlat(_ g: (Double, Double, Double, Double, Double)) -> Bool {
        abs(g.0) < 0.05 && abs(g.1) < 0.05 && abs(g.2) < 0.05 && abs(g.3) < 0.05 && abs(g.4) < 0.05
    }

    private func updateCoefficients(gains: (Double, Double, Double, Double, Double)) {
        let vals = [gains.0, gains.1, gains.2, gains.3, gains.4]
        let nyquistLimit = sampleRate * 0.45

        for idx in 0..<EQEngine.bandCount {
            let freq = min(EQEngine.bandFrequencies[idx], nyquistLimit)
            let db = vals[idx]
            let base = idx * 5

            if abs(db) < 0.05 {
                coeffs[base + 0] = 1.0
                coeffs[base + 1] = 0.0
                coeffs[base + 2] = 0.0
                coeffs[base + 3] = 0.0
                coeffs[base + 4] = 0.0
                continue
            }

            let a = pow(10.0, db / 40.0)
            let w0 = 2.0 * .pi * freq / sampleRate
            let cosw = cos(w0)
            let sinw = sin(w0)

            let b0, b1, b2, a0, a1, a2: Double
            if idx == 0 {
                // Low-shelf at 60 Hz
                let slope = 0.9
                let alpha = (sinw / 2.0) * sqrt((a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0)
                let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha
                b0 = a * ((a + 1.0) - (a - 1.0) * cosw + twoSqrtAAlpha)
                b1 = 2.0 * a * ((a - 1.0) - (a + 1.0) * cosw)
                b2 = a * ((a + 1.0) - (a - 1.0) * cosw - twoSqrtAAlpha)
                a0 = (a + 1.0) + (a - 1.0) * cosw + twoSqrtAAlpha
                a1 = -2.0 * ((a - 1.0) + (a + 1.0) * cosw)
                a2 = (a + 1.0) + (a - 1.0) * cosw - twoSqrtAAlpha
            } else if idx == EQEngine.bandCount - 1 {
                // High-shelf at 14 kHz
                let slope = 0.9
                let alpha = (sinw / 2.0) * sqrt((a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0)
                let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha
                b0 = a * ((a + 1.0) + (a - 1.0) * cosw + twoSqrtAAlpha)
                b1 = -2.0 * a * ((a - 1.0) + (a + 1.0) * cosw)
                b2 = a * ((a + 1.0) + (a - 1.0) * cosw - twoSqrtAAlpha)
                a0 = (a + 1.0) - (a - 1.0) * cosw + twoSqrtAAlpha
                a1 = 2.0 * ((a - 1.0) - (a + 1.0) * cosw)
                a2 = (a + 1.0) - (a - 1.0) * cosw - twoSqrtAAlpha
            } else {
                // Peaking EQ
                let q = 1.1
                let alpha = sinw / (2.0 * q)
                b0 = 1.0 + alpha * a
                b1 = -2.0 * cosw
                b2 = 1.0 - alpha * a
                a0 = 1.0 + alpha / a
                a1 = -2.0 * cosw
                a2 = 1.0 - alpha / a
            }

            coeffs[base + 0] = b0 / a0
            coeffs[base + 1] = b1 / a0
            coeffs[base + 2] = b2 / a0
            coeffs[base + 3] = a1 / a0
            coeffs[base + 4] = a2 / a0
        }
    }

    func processAudio(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        guard isFloat32, frameCount > 0, frameCount <= maxFrames,
              let scratchA, let scratchB else { return }

        refreshIfNeeded()
        guard !isBypassed else { return }

        let abl = UnsafeMutableAudioBufferListPointer(bufferList)
        let n = vDSP_Length(frameCount)
        var lowClip: Float = -0.995
        var highClip: Float = 0.995

        if isNonInterleaved || abl.count > 1 {
            let count = min(abl.count, setups.count)
            for ch in 0..<count {
                guard let setup = setups[ch],
                      let rawData = abl[ch].mData else { continue }
                let samples = rawData.assumingMemoryBound(to: Float.self)
                memcpy(scratchA, samples, frameCount * MemoryLayout<Float>.size)
                vDSP_biquad(setup, delays[ch], scratchA, 1, scratchB, 1, n)
                vDSP_vclip(scratchB, 1, &lowClip, &highClip, samples, 1, n)
            }
        } else if let buf = abl.first, let rawData = buf.mData {
            let stride = max(1, Int(buf.mNumberChannels))
            let totalSamples = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            guard totalSamples >= frameCount * stride else { return }
            let basePtr = rawData.assumingMemoryBound(to: Float.self)
            let count = min(stride, setups.count)
            var zero: Float = 0
            for ch in 0..<count {
                guard let setup = setups[ch] else { continue }
                let chPtr = basePtr.advanced(by: ch)
                let vStride = vDSP_Stride(stride)
                vDSP_vsadd(chPtr, vStride, &zero, scratchA, 1, n)
                vDSP_biquad(setup, delays[ch], scratchA, 1, scratchB, 1, n)
                vDSP_vclip(scratchB, 1, &lowClip, &highClip, chPtr, vStride, n)
            }
        }
    }
}

// MARK: - C-Convention MTAudioProcessingTap Callbacks

private func contextFromTap(_ tap: MTAudioProcessingTap) -> EQTapContext {
    let raw = MTAudioProcessingTapGetStorage(tap)
    return Unmanaged<EQTapContext>.fromOpaque(raw).takeUnretainedValue()
}

private let eqTapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    tapStorageOut.pointee = clientInfo
}

private let eqTapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    let raw = MTAudioProcessingTapGetStorage(tap)
    Unmanaged<EQTapContext>.fromOpaque(raw).release()
}

private let eqTapPrepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, processingFormat in
    let ctx = contextFromTap(tap)
    let asbd = processingFormat.pointee
    let isFloat32 = (asbd.mFormatID == kAudioFormatLinearPCM) &&
        ((asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0) &&
        (asbd.mBitsPerChannel == 32)
    let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
    ctx.prepare(
        sampleRate: asbd.mSampleRate,
        channels: Int(asbd.mChannelsPerFrame),
        maxFrames: Int(maxFrames),
        isNonInterleaved: isNonInterleaved,
        isFloat32: isFloat32
    )
}

private let eqTapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    contextFromTap(tap).unprepare()
}

private let eqTapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
    var actualFrames: CMItemCount = 0
    let status = MTAudioProcessingTapGetSourceAudio(
        tap,
        numberFrames,
        bufferListInOut,
        flagsOut,
        nil,
        &actualFrames
    )
    numberFramesOut.pointee = actualFrames
    guard status == noErr else { return }
    contextFromTap(tap).processAudio(bufferList: bufferListInOut, frameCount: Int(actualFrames))
}
