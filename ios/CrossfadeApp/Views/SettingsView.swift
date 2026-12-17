import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    @ObservedObject private var eq = EQEngine.shared
    @State private var showLoginSheet = false
    @State private var showDiagnosticsSheet = false
    @State private var showEQSheet = false
    @State private var streamCacheBytes: Int64 = 0
    @State private var offlineBytes: Int64 = 0
    @State private var sqliteEntries: Int = 0

    private let supportedLangs: [(code: String, label: String)] = [
        ("ro", "Română (ro)"),
        ("en", "English (en)"),
        ("es", "Español (es)"),
        ("fr", "Français (fr)"),
        ("de", "Deutsch (de)"),
        ("it", "Italiano (it)"),
        ("pt", "Português (pt)"),
        ("ja", "日本語 (ja)"),
        ("ko", "한국어 (ko)")
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

                Form {
                    Section("YouTube Music Account") {
                        HStack {
                            Image(systemName: library.isAuthenticated ? "checkmark.seal.fill" : "person.crop.circle.badge.questionmark")
                                .foregroundColor(library.isAuthenticated ? .green : CrossfadeTheme.textSecondary)
                                .font(.system(size: 20))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(library.isAuthenticated ? "Signed In" : "Guest Mode")
                                    .font(.system(size: 15, weight: .semibold))
                                Text(library.isAuthenticated
                                     ? "SAPISIDHASH authentication active"
                                     : "Streaming works anonymously; sign in for personal playlists & likes")
                                    .font(.system(size: 12))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                            }
                        }

                        if library.isAuthenticated {
                            Button(role: .destructive) {
                                library.signOut()
                            } label: {
                                Text("Sign Out of YouTube Music")
                            }
                            Section("Export Logs") {
                            Button {
                                UIPasteboard.general.string = buildReport()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                copiedLogs = true
                            } label: {
                                Label(copiedLogs ? "Copied Diagnostic Report" : "Copy Diagnostic Logs", systemImage: copiedLogs ? "checkmark.circle.fill" : "doc.on.doc")
                                    .foregroundColor(library.accent.primary)
                            }

                            ShareLink(item: buildReport()) {
                                Label("Share Diagnostic Logs", systemImage: "square.and.arrow.up")
                            }
                        }

                        if !events.isEmpty {
                            Section("Recent App Events") {
                                ForEach(Array(events.suffix(30).reversed().enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(CrossfadeTheme.textSecondary)
                                }
                            }
                        }
                    } else {
                            Button {
                                showLoginSheet = true
                            } label: {
                                Text("Sign In with YouTube Music…")
                                    .fontWeight(.semibold)
                            }
                        }
                    }

                    Section("Playback & Crossfade") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Crossfade Duration")
                                Spacer()
                                Text(library.crossfadeSeconds < 0.5 ? "Off" : "\(Int(library.crossfadeSeconds)) s")
                                    .foregroundColor(library.accent.primary)
                                    .fontWeight(.bold)
                            }
                            Slider(value: $library.crossfadeSeconds, in: 0...12, step: 1)
                        }

                        Toggle("Auto-Extend Queue with Radio", isOn: $library.autoRadio)
                        Toggle("Auto-Cache Played Streams (.m4a)", isOn: $library.autoCacheAudio)

                        Toggle("Auto-Download Liked on Wi-Fi", isOn: $library.wifiAutoDownloadLiked)
                            .onChange(of: library.wifiAutoDownloadLiked) { enabled in
                                if enabled {
                                    library.syncLikedDownloadsIfNeeded()
                                }
                            }

                        Button {
                            showEQSheet = true
                        } label: {
                            HStack {
                                Text("5-Band Equalizer")
                                    .foregroundColor(.white)
                                Spacer()
                                Text(eq.isEnabled ? eq.preset.rawValue : "Off")
                                    .foregroundColor(eq.isEnabled && eq.preset != .flat ? library.accent.primary : CrossfadeTheme.textSecondary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(CrossfadeTheme.textMuted)
                            }
                        }
                    }

                    Section("Lyrics & Translation") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Lyrics Font Size")
                                Spacer()
                                Text("\(Int(library.lyricsFontSize)) pt")
                                    .foregroundColor(library.accent.primary)
                                    .fontWeight(.bold)
                            }
                            Slider(value: $library.lyricsFontSize, in: 18...34, step: 1)
                        }

                        Toggle("Translate Foreign Lyrics", isOn: $library.lyricsTranslationEnabled)
                        if library.lyricsTranslationEnabled {
                            Picker("Translation Language", selection: $library.lyricsTranslationLang) {
                                ForEach(supportedLangs, id: \.code) { lang in
                                    Text(lang.label).tag(lang.code)
                                }
                            }
                        }
                    }

                    Section("Appearance & Theme") {
                        Picker("Theme", selection: $library.backgroundThemeRaw) {
                            ForEach(BackgroundTheme.allCases) { theme in
                                Text(theme.rawValue).tag(theme.rawValue)
                            }
                        }

                        Picker("Accent Color", selection: $library.accentPresetRaw) {
                            ForEach(AccentPreset.allCases) { preset in
                                Text(preset.rawValue).tag(preset.rawValue)
                            }
                        }

                        Toggle("Dynamic Artwork Colors", isOn: $library.dynamicArtworkColors)
                    }

                    Section("Storage & Cache") {
                        Picker("Stream Cache Limit", selection: $library.streamCacheLimitMB) {
                            Text("512 MB").tag(512)
                            Text("1 GB").tag(1024)
                            Text("2 GB").tag(2048)
                        }
                        HStack {
                            Text("Offline Downloads")
                            Spacer()
                            Text(formatBytes(offlineBytes))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }

                        HStack {
                            Text("Stream Audio Cache")
                            Spacer()
                            Text(formatBytes(streamCacheBytes))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }

                        HStack {
                            Text("SQLite Lyrics/Metadata Entries")
                            Spacer()
                            Text("\(sqliteEntries)")
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }

                        Button("Clear Stream & Metadata Cache") {
                            library.clearStreamAudioCache()
                            CoreBridge.shared.clearCoreCache()
                            refreshStorageMetrics()
                        }
                    }

                    Section("About & Diagnostics") {
                        Button("Inspect C++ Core Diagnostics") {
                            showDiagnosticsSheet = true
                        }
                        HStack {
                            Text("Engine")
                            Spacer()
                            Text("C++17 VISIONOS + AVPlayer")
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }
                        HStack {
                            Text("Version")
                            Spacer()
                            Text(appVersionLabel)
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                library.refreshAuthState()
                refreshStorageMetrics()
            }
            .sheet(isPresented: $showLoginSheet) {
                YouTubeLoginSheet {
                    library.refreshAuthState()
                }
            }
            .sheet(isPresented: $showDiagnosticsSheet) {
                DiagnosticsSheetView()
                    .environmentObject(library)
            }
            .sheet(isPresented: $showEQSheet) {
                EqualizerSheetView()
                    .environmentObject(library)
            }
        }
    }

    private var appVersionLabel: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.3"
        return "\(short) (iOS)"
    }

    private func refreshStorageMetrics() {
        offlineBytes = library.directorySizeBytes(library.downloadsDirectory)
        streamCacheBytes = library.directorySizeBytes(library.streamCacheDirectory)
        sqliteEntries = CoreBridge.shared.cacheEntryCount
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

struct DiagnosticsSheetView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var diag: CoreDiagnostics?
    @State private var copiedLogs = false
    @State private var events: [String] = DiagnosticLog.shared.snapshot()

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()
                List {
                    if let d = diag {
                        Section("Core Status") {
                            LabeledContent("TLS / NSURLSession", value: d.httpAvailable ? "Ready" : "Unavailable")
                            LabeledContent("Prefer AAC (.m4a)", value: d.preferAac ? "Enabled" : "Disabled")
                            LabeledContent("Authenticated", value: d.authenticated ? "Yes" : "No")
                            LabeledContent("Watch Session", value: d.sessionValid ? "Active (\(d.sessionCookies) cookies)" : "Idle")
                            LabeledContent("SQLite Cache Rows", value: "\(d.cacheEntries)")
                        }

                        if !d.traces.isEmpty {
                            Section("Recent InnerTube Requests") {
                                ForEach(d.traces) { tr in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("\(tr.client) · \(tr.ms) ms \(tr.itag > 0 ? "· itag \(tr.itag)" : "")")
                                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                        if !tr.videoId.isEmpty {
                                            Text("videoId: \(tr.videoId) (\(tr.status))")
                                                .font(.system(size: 11))
                                                .foregroundColor(CrossfadeTheme.textSecondary)
                                        }
                                        if !tr.error.isEmpty {
                                            Text(tr.error)
                                                .font(.system(size: 11))
                                                .foregroundColor(.red)
                                        }
                                    }
                                }
                            }
                        }
                        Section("Export Logs") {
                            Button {
                                UIPasteboard.general.string = buildReport()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                copiedLogs = true
                            } label: {
                                Label(copiedLogs ? "Copied Diagnostic Report" : "Copy Diagnostic Logs", systemImage: copiedLogs ? "checkmark.circle.fill" : "doc.on.doc")
                                    .foregroundColor(library.accent.primary)
                            }

                            ShareLink(item: buildReport()) {
                                Label("Share Diagnostic Logs", systemImage: "square.and.arrow.up")
                            }
                        }

                        if !events.isEmpty {
                            Section("Recent App Events") {
                                ForEach(Array(events.suffix(30).reversed().enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(CrossfadeTheme.textSecondary)
                                }
                            }
                        }
                    } else {
                        ProgressView("Reading core state…")
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Core Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task {
                diag = try? await CoreBridge.shared.diagnostics()
                events = DiagnosticLog.shared.snapshot()
            }
        }
    }

    private func buildReport() -> String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        var lines: [String] = [
            "=== Crossfade iOS Diagnostics ===",
            "App: v\(ver) (\(build)) | iOS \(UIDevice.current.systemVersion) | \(UIDevice.current.model)"
        ]
        if let d = diag {
            lines.append("Core: auth=\(d.authenticated) session=\(d.sessionValid)(\(d.sessionCookies)) preferAac=\(d.preferAac) cacheRows=\(d.cacheEntries)")
            if !d.traces.isEmpty {
                lines.append("--- InnerTube Requests ---")
                for tr in d.traces {
                    lines.append("\(tr.client) \(tr.ms)ms status=\(tr.status) itag=\(tr.itag) vid=\(tr.videoId) err=\(tr.error)")
                }
            }
        }
        if !events.isEmpty {
            lines.append("--- App Events ---")
            lines.append(contentsOf: events)
        }
        return lines.joined(separator: "\n")
    }
}
