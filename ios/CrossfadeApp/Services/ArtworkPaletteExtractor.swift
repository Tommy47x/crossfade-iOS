import SwiftUI
import UIKit

struct ArtworkPalette: Equatable {
    let primary: Color
    let secondary: Color
}

@MainActor
final class ArtworkPaletteExtractor: ObservableObject {
    static let shared = ArtworkPaletteExtractor()

    @Published private(set) var currentPalette: ArtworkPalette?
    private var cache: [String: ArtworkPalette] = [:]

    private var activeTrackId: String = ""

    private init() {}

    func update(for trackId: String, image: UIImage?) {
        activeTrackId = trackId
        guard !trackId.isEmpty else {
            currentPalette = nil
            return
        }
        if let hit = cache[trackId] {
            currentPalette = hit
            return
        }
        currentPalette = nil
        guard let image else {
            return
        }

        Task.detached(priority: .utility) {
            let extracted = Self.extractPalette(from: image)
            await MainActor.run {
                if let extracted {
                    self.cache[trackId] = extracted
                }
                guard self.activeTrackId == trackId else { return }
                self.currentPalette = extracted
            }
        }
    }

    func reset() {
        currentPalette = nil
    }

    private nonisolated static func extractPalette(from image: UIImage) -> ArtworkPalette? {
        guard let cgImage = image.cgImage else { return nil }
        let sampleSize = 16
        let bytesPerPixel = 4
        let bytesPerRow = sampleSize * bytesPerPixel
        var raw = [UInt8](repeating: 0, count: sampleSize * sampleSize * bytesPerPixel)

        guard let ctx = CGContext(
            data: &raw,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        struct Bucket {
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
            var weight: Double = 0
        }
        var buckets = [Int: Bucket]()

        for i in stride(from: 0, to: raw.count, by: 4) {
            let r = Double(raw[i]) / 255.0
            let g = Double(raw[i + 1]) / 255.0
            let b = Double(raw[i + 2]) / 255.0
            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            // Ignore near-black and near-white pixels so vibrant artwork tones win.
            if maxC < 0.14 || minC > 0.90 { continue }

            let score = 0.35 + sat * 1.65
            let qr = Int(r * 5)
            let qg = Int(g * 5)
            let qb = Int(b * 5)
            let key = (qr << 8) | (qg << 4) | qb
            var entry = buckets[key] ?? Bucket()
            entry.rSum += r * score
            entry.gSum += g * score
            entry.bSum += b * score
            entry.weight += score
            buckets[key] = entry
        }

        let sorted = buckets.values.sorted { $0.weight > $1.weight }
        guard let top = sorted.first, top.weight > 0 else { return nil }

        func brighten(_ bucket: Bucket) -> Color {
            var r = bucket.rSum / bucket.weight
            var g = bucket.gSum / bucket.weight
            var b = bucket.bSum / bucket.weight
            // Ensure minimum perceived brightness for dark-mode legibility.
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if lum < 0.38 && max(r, g, b) > 0.01 {
                let boost = min(2.2, 0.44 / max(lum, 0.15))
                r = min(1.0, r * boost)
                g = min(1.0, g * boost)
                b = min(1.0, b * boost)
            }
            return Color(red: r, green: g, blue: b)
        }

        let primary = brighten(top)
        let secondary: Color
        if sorted.count > 1, sorted[1].weight > 0 {
            secondary = brighten(sorted[1])
        } else {
            secondary = primary.opacity(0.75)
        }
        return ArtworkPalette(primary: primary, secondary: secondary)
    }
}
