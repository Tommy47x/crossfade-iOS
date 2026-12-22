import ImageIO
import SwiftUI
import UIKit

enum CrossfadeTheme {
    static let bgDeep = Color(red: 0.04, green: 0.045, blue: 0.075)
    static let bgPureBlack = Color.black
    static let bgElevated = Color(red: 0.085, green: 0.095, blue: 0.145)
    static let cardFill = Color(red: 0.095, green: 0.105, blue: 0.160).opacity(0.82)
    static let cardFillOLED = Color(red: 0.075, green: 0.075, blue: 0.088)
    static let cardBorder = Color.white.opacity(0.09)
    static let cardBorderOLED = Color.white.opacity(0.11)
    static let glassFill = Color.white.opacity(0.065)
    static let glassDockTint = Color(red: 0.06, green: 0.065, blue: 0.105).opacity(0.46)
    static let glassBorder = Color.white.opacity(0.14)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.68)
    static let textMuted = Color.white.opacity(0.48)

    static func bottomChromeClearance(hasMiniPlayer: Bool) -> CGFloat {
        hasMiniPlayer ? 154 : 86
    }

    static func background(for theme: BackgroundTheme) -> Color {
        switch theme {
        case .darkObsidian: return bgDeep
        case .pureBlackOLED: return bgPureBlack
        }
    }

    static func cardBackground(for theme: BackgroundTheme) -> Color {
        switch theme {
        case .darkObsidian: return cardFill
        case .pureBlackOLED: return cardFillOLED
        }
    }

    static func cardStroke(for theme: BackgroundTheme) -> Color {
        switch theme {
        case .darkObsidian: return cardBorder
        case .pureBlackOLED: return cardBorderOLED
        }
    }
}

// Fast GPU-friendly card surface (no full-screen blur recompute during scroll)
struct CardSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    @EnvironmentObject private var library: LibraryStore

    func body(content: Content) -> some View {
        let baseStroke = CrossfadeTheme.cardStroke(for: library.backgroundTheme)
        return content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(CrossfadeTheme.cardBackground(for: library.backgroundTheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.14),
                                baseStroke,
                                Color.white.opacity(0.03)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85
                    )
            )
    }
}

// Frosted material surface reserved for compact floating HUD elements only
struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    var highlightOpacity: Double = 0.14

    @ViewBuilder
    func body(content: Content) -> some View {
#if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            fallbackGlass(content)
        }
#else
        fallbackGlass(content)
#endif
    }

    private func fallbackGlass(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return content
            .background(
                shape
                    .fill(CrossfadeTheme.glassDockTint)
                    .background(.ultraThinMaterial, in: shape)
            )
            .overlay(
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(min(0.42, highlightOpacity * 1.85)),
                                Color.white.opacity(highlightOpacity * 0.55),
                                Color.white.opacity(highlightOpacity * 0.18)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
    }
}

extension View {
    func cardSurface(cornerRadius: CGFloat = 18) -> some View {
        modifier(CardSurfaceModifier(cornerRadius: cornerRadius))
    }

    func glassSurface(cornerRadius: CGFloat = 18, highlightOpacity: Double = 0.14) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius, highlightOpacity: highlightOpacity))
    }
}

// MARK: - Downsampled In-Memory + Persistent Disk Artwork Loader (120fps scrolling)

final class ArtworkCache {
    static let shared = ArtworkCache()
    private let cache = NSCache<NSString, UIImage>()

    static let imageSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 150 * 1024 * 1024,
            directory: nil
        )
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private init() {
        cache.countLimit = 350
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func image(for url: URL, pixelSize: Int = 0) -> UIImage? {
        cache.object(forKey: cacheKey(url: url, pixelSize: pixelSize))
    }

    func store(_ image: UIImage, for url: URL, pixelSize: Int = 0) {
        let cost = Int(image.size.width * image.size.height * image.scale * 4)
        cache.setObject(image, forKey: cacheKey(url: url, pixelSize: pixelSize), cost: max(1, cost))
    }

    private func cacheKey(url: URL, pixelSize: Int) -> NSString {
        "\(url.absoluteString)#\(pixelSize)" as NSString
    }

    nonisolated static func downsample(data: Data, maxPixelSize: Int) -> UIImage? {
        guard maxPixelSize > 0 else { return UIImage(data: data) }
        let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOpts) else {
            return UIImage(data: data)
        }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgThumb)
    }
}

struct ArtworkImageView: View {
    let url: URL?
    var size: CGFloat = 52
    var cornerRadius: CGFloat = 10
    var fallbackIcon: String = "music.note"

    @State private var loadedImage: UIImage?

    private var targetPixelSize: Int {
        Int(ceil(size * UIScreen.main.scale))
    }

    var body: some View {
        Group {
            if let img = cachedOrLoadedImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.14, green: 0.16, blue: 0.26),
                            Color(red: 0.08, green: 0.09, blue: 0.15)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: fallbackIcon)
                        .font(.system(size: max(14, size * 0.34), weight: .semibold))
                        .foregroundColor(.white.opacity(0.42))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.18),
                            Color.white.opacity(0.06)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
        )
        .shadow(color: .black.opacity(0.28), radius: 4, x: 0, y: 2)
        .task(id: url) {
            await loadIfNeeded()
        }
    }

    private var cachedOrLoadedImage: UIImage? {
        if let loadedImage { return loadedImage }
        if let url {
            if let exact = ArtworkCache.shared.image(for: url, pixelSize: targetPixelSize) {
                return exact
            }
            if let full = ArtworkCache.shared.image(for: url, pixelSize: 0) {
                return full
            }
        }
        return nil
    }

    private func loadIfNeeded() async {
        guard let url else {
            loadedImage = nil
            return
        }
        let px = targetPixelSize
        if let cached = ArtworkCache.shared.image(for: url, pixelSize: px) {
            loadedImage = cached
            return
        }
        loadedImage = nil
        do {
            let (data, resp) = try await ArtworkCache.imageSession.data(from: url)
            if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                return
            }
            let image = await Task.detached(priority: .utility) {
                ArtworkCache.downsample(data: data, maxPixelSize: px)
            }.value
            if let image {
                ArtworkCache.shared.store(image, for: url, pixelSize: px)
                await MainActor.run {
                    self.loadedImage = image
                }
            }
        } catch {
            // Leave placeholder cleanly on cancellation or transient failure
        }
    }
}

// MARK: - Lightweight Reusable Track Row

struct TrackRowView: View {
    let track: Track
    var indexNumber: Int? = nil
    var onRemove: (() -> Void)? = nil
    let onTap: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var showPlaylistPicker = false

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id
    }

    var body: some View {
        HStack(spacing: 12) {
            if let idx = indexNumber {
                Text("\(idx)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(isCurrent ? library.accent.primary : CrossfadeTheme.textMuted)
                    .frame(width: 24)
            } else {
                ZStack {
                    ArtworkImageView(url: track.highResArtworkURL, size: 50, cornerRadius: 10)
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.48))
                            .frame(width: 50, height: 50)
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(library.accent.primary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 15, weight: isCurrent ? .semibold : .medium))
                    .foregroundColor(isCurrent ? library.accent.primary : CrossfadeTheme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if library.isDownloaded(track) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(library.accent.primary)
                    } else if library.downloadingIds.contains(track.id) {
                        ProgressView()
                            .scaleEffect(0.55)
                            .frame(width: 12, height: 12)
                    }

                    Text(subtitleText)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if onRemove == nil && !track.formattedDuration.isEmpty {
                Text(track.formattedDuration)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(CrossfadeTheme.textMuted)
            }

            HStack(spacing: 0) {
                Menu {
                    trackMenuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More options for \(track.title)")

                if let onRemove {
                    Button(role: .destructive) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onRemove()
                    } label: {
                        Image(systemName: "minus.circle")
                            .font(.system(size: 19, weight: .medium))
                            .foregroundColor(.red.opacity(0.88))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(track.title)")
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.leading, 12)
        .padding(.trailing, onRemove == nil ? 12 : 6)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    isCurrent
                        ? library.accent.primary.opacity(0.14)
                        : CrossfadeTheme.cardBackground(for: library.backgroundTheme)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isCurrent
                        ? library.accent.primary.opacity(0.28)
                        : Color.white.opacity(0.05),
                    lineWidth: 0.75
                )
        )
        .contentShape(Rectangle())
        .modifier(
            TrackRowSwipeModifier(
                enabled: onRemove == nil,
                track: track,
                player: player,
                library: library
            )
        )
        .onTapGesture(perform: onTap)
        .contextMenu { trackMenuItems }
        .sheet(isPresented: $showPlaylistPicker) {
            AddToPlaylistSheet(track: track)
        }
    }

    private var subtitleText: String {
        let base = track.album.isEmpty ? track.artist : "\(track.artist) · \(track.album)"
        if onRemove != nil && !track.formattedDuration.isEmpty {
            return "\(base) · \(track.formattedDuration)"
        }
        return base
    }

    @ViewBuilder
    private var trackMenuItems: some View {
        Button {
            player.enqueueNext(track)
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            player.appendToQueue(track)
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }

        Button {
            player.startRadio(from: track)
        } label: {
            Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
        }

        if let url = URL(string: "https://music.youtube.com/watch?v=\(track.id)"), !track.id.isEmpty {
            Button {
                UIPasteboard.general.string = url.absoluteString
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Label("Copy Link", systemImage: "doc.on.doc")
            }

            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }

        Divider()

        Button {
            library.toggleLike(track)
        } label: {
            Label(
                library.isLiked(track) ? "Remove from Liked" : "Like Song",
                systemImage: library.isLiked(track) ? "heart.slash" : "heart"
            )
        }

        Button {
            showPlaylistPicker = true
        } label: {
            Label("Add to Playlist…", systemImage: "music.note.list")
        }

        Button {
            UIPasteboard.general.string = track.url
        } label: {
            Label("Copy Song Link", systemImage: "link")
        }

        if library.isDownloaded(track) {
            Button(role: .destructive) {
                library.removeDownload(track)
            } label: {
                Label("Remove Offline Download", systemImage: "trash")
            }
        } else {
            Button {
                Task { await library.downloadTrackOffline(track) }
            } label: {
                Label("Download Offline (.m4a)", systemImage: "arrow.down.circle")
            }
        }
    }
}

// MARK: - Optional Horizontal Swipe Actions (disabled in Queue for smooth sheet dismiss)

private struct TrackRowSwipeModifier: ViewModifier {
    private enum SwipeAxis: Equatable {
        case undecided
        case horizontal
        case vertical
    }

    let enabled: Bool
    let track: Track
    let player: AudioPlayerManager
    let library: LibraryStore

    @GestureState private var dragState: (offset: CGFloat, axis: SwipeAxis) = (0, .undecided)
    @State private var lockedAxis: SwipeAxis = .undecided

    private var swipeOffset: CGFloat {
        dragState.offset
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .offset(x: swipeOffset)
                .background(alignment: .leading) {
                    if swipeOffset > 12 {
                        HStack(spacing: 6) {
                            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                            Text("Play Next")
                                .font(.system(size: 12, weight: .bold))
                        }
                        .foregroundColor(library.accent.primary)
                        .padding(.leading, 14)
                    }
                }
                .background(alignment: .trailing) {
                    if swipeOffset < -12 {
                        HStack(spacing: 6) {
                            Text(library.isLiked(track) ? "Unlike" : "Like")
                                .font(.system(size: 12, weight: .bold))
                            Image(systemName: library.isLiked(track) ? "heart.slash.fill" : "heart.fill")
                        }
                        .foregroundColor(library.accent.secondary)
                        .padding(.trailing, 14)
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 22, coordinateSpace: .local)
                        .updating($dragState) { value, state, _ in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            var axis = state.axis
                            if axis == .undecided {
                                if abs(dy) > 10 && abs(dy) >= abs(dx) * 0.8 {
                                    axis = .vertical
                                } else if abs(dx) > 24 && abs(dx) > abs(dy) * 2.2 {
                                    axis = .horizontal
                                }
                            }
                            state.axis = axis
                            state.offset = (axis == .horizontal) ? max(-88, min(88, dx * 0.65)) : 0
                        }
                        .onChanged { value in
                            if lockedAxis == .undecided {
                                let dx = value.translation.width
                                let dy = value.translation.height
                                if abs(dy) > 10 && abs(dy) >= abs(dx) * 0.8 {
                                    lockedAxis = .vertical
                                } else if abs(dx) > 24 && abs(dx) > abs(dy) * 2.2 {
                                    lockedAxis = .horizontal
                                }
                            }
                        }
                        .onEnded { value in
                            let wasHorizontal = (lockedAxis == .horizontal)
                            lockedAxis = .undecided
                            guard wasHorizontal else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) * 1.8 else { return }
                            if dx > 76 {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.enqueueNext(track)
                            } else if dx < -76 {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                library.toggleLike(track)
                            }
                        }
                )
                .animation(.spring(response: 0.25, dampingFraction: 0.82), value: swipeOffset)
                .onChange(of: dragState.axis) { newAxis in
                    if newAxis == .undecided {
                        lockedAxis = .undecided
                    }
                }
        } else {
            content
        }
    }
}

// MARK: - Add to Local Playlist Sheet

struct AddToPlaylistSheet: View {
    let track: Track
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newPlaylistName = ""

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()
                List {
                    Section("New Playlist") {
                        HStack {
                            TextField("Playlist title", text: $newPlaylistName)
                            Button("Create") {
                                library.createPlaylist(name: newPlaylistName, initialTrack: track)
                                dismiss()
                            }
                            .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if !library.playlists.isEmpty {
                        Section("Your Playlists") {
                            ForEach(library.playlists) { pl in
                                Button {
                                    library.addTrack(track, to: pl.id)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Image(systemName: "music.note.list")
                                            .foregroundColor(library.accent.primary)
                                        Text(pl.name)
                                            .foregroundColor(.white)
                                        Spacer()
                                        Text("\(pl.tracks.count)")
                                            .foregroundColor(CrossfadeTheme.textMuted)
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
