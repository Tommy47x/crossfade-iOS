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
    @State private var cacheClearedNotice = false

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

    private let cacheLimits: [(mb: Int, label: String)] = [
        (512, "512 MB"),
        (1024, "1 GB"),
        (2048, "2 GB")
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                CrossfadeTheme.background(for: library.backgroundTheme).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        accountSection
                        playbackSection
                        lyricsSection
                        appearanceSection
                        storageSection
                        aboutSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, CrossfadeTheme.bottomChromeClearance(hasMiniPlayer: player.currentTrack != nil))
                }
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

    // MARK: - Sections

    private var accountSection: some View {
        SettingsGroup(title: "YouTube Music Account", theme: library.backgroundTheme) {
            HStack(spacing: 12) {
                Image(systemName: library.isAuthenticated ? "checkmark.seal.fill" : "person.crop.circle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundColor(library.isAuthenticated ? Color(red: 0.28, green: 0.86, blue: 0.56) : CrossfadeTheme.textSecondary)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text(library.isAuthenticated ? "Signed In" : "Guest Mode")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                    Text(library.isAuthenticated
                         ? "SAPISIDHASH authentication active"
                         : "Streaming works anonymously; sign in for personal playlists and likes")
                        .font(.system(size: 13))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            SettingsDivider()

            if library.isAuthenticated {
                Button(role: .destructive) {
                    library.signOut()
                } label: {
                    HStack {
                        Text("Sign Out of YouTube Music")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color(red: 1.0, green: 0.42, blue: 0.42))
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    showLoginSheet = true
                } label: {
                    HStack {
                        Text("Sign In with YouTube Music")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(library.accent.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(CrossfadeTheme.textSecondary)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var playbackSection: some View {
        SettingsGroup(title: "Playback & Crossfade", theme: library.backgroundTheme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Crossfade Duration")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                    Spacer()
                    Text(library.crossfadeSeconds < 0.5 ? "Off" : "\(Int(library.crossfadeSeconds)) s")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundColor(library.crossfadeSeconds < 0.5 ? CrossfadeTheme.textSecondary : library.accent.primary)
                }
                Slider(value: $library.crossfadeSeconds, in: 0...12, step: 1)
                    .tint(library.accent.primary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            SettingsDivider()

            settingsToggleRow("Auto-Extend Queue with Radio", isOn: $library.autoRadio)

            SettingsDivider()

            settingsToggleRow("Auto-Cache Played Streams (.m4a)", isOn: $library.autoCacheAudio)

            SettingsDivider()

            settingsToggleRow("Auto-Download Liked on Wi-Fi", isOn: $library.wifiAutoDownloadLiked)
                .onChange(of: library.wifiAutoDownloadLiked) { enabled in
                    if enabled {
                        library.syncLikedDownloadsIfNeeded()
                    }
                }

            SettingsDivider()

            Button {
                showEQSheet = true
            } label: {
                HStack(spacing: 8) {
                    Text("5-Band Equalizer")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                    Spacer()
                    Text(eq.isEnabled ? eq.preset.rawValue : "Off")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(eq.isEnabled && eq.preset != .flat ? library.accent.primary : CrossfadeTheme.textSecondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var lyricsSection: some View {
        SettingsGroup(title: "Lyrics & Translation", theme: library.backgroundTheme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Lyrics Font Size")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                    Spacer()
                    Text("\(Int(library.lyricsFontSize)) pt")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundColor(library.accent.primary)
                }
                Slider(value: $library.lyricsFontSize, in: 18...34, step: 1)
                    .tint(library.accent.primary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            SettingsDivider()

            settingsToggleRow("Translate Foreign Lyrics", isOn: $library.lyricsTranslationEnabled)

            if library.lyricsTranslationEnabled {
                SettingsDivider()

                HStack {
                    Text("Translation Language")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                    Spacer()
                    Menu {
                        ForEach(supportedLangs, id: \.code) { lang in
                            Button {
                                library.lyricsTranslationLang = lang.code
                            } label: {
                                if library.lyricsTranslationLang == lang.code {
                                    Label(lang.label, systemImage: "checkmark")
                                } else {
                                    Text(lang.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(selectedLanguageLabel)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(library.accent.primary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                        }
                        .frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 46)
            }
        }
    }

    private var appearanceSection: some View {
        SettingsGroup(title: "Appearance & Theme", theme: library.backgroundTheme) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Theme")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textPrimary)

                HStack(spacing: 8) {
                    ForEach(BackgroundTheme.allCases) { theme in
                        let isSelected = library.backgroundThemeRaw == theme.rawValue
                        Button {
                            library.backgroundThemeRaw = theme.rawValue
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            Text(theme.rawValue)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? CrossfadeTheme.textPrimary : CrossfadeTheme.textSecondary)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSelected ? library.accent.primary.opacity(0.22) : Color.white.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? library.accent.primary : Color.white.opacity(0.08),
                                            lineWidth: isSelected ? 1.2 : 0.8
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            SettingsDivider()

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Accent Color")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                    Spacer()
                    Text(library.accent.rawValue)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                }

                HStack(spacing: 14) {
                    ForEach(AccentPreset.allCases) { preset in
                        let isSelected = library.accentPresetRaw == preset.rawValue
                        Button {
                            library.accentPresetRaw = preset.rawValue
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(preset.primary)
                                    .frame(width: 28, height: 28)

                                if isSelected {
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: 2.2)
                                        .frame(width: 36, height: 36)
                                }
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.rawValue)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            SettingsDivider()

            settingsToggleRow("Dynamic Artwork Colors", isOn: $library.dynamicArtworkColors)
        }
    }

    private var storageSection: some View {
        SettingsGroup(title: "Storage & Cache", theme: library.backgroundTheme) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Stream Cache Limit")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(CrossfadeTheme.textPrimary)

                HStack(spacing: 8) {
                    ForEach(cacheLimits, id: \.mb) { option in
                        let isSelected = library.streamCacheLimitMB == option.mb
                        Button {
                            library.streamCacheLimitMB = option.mb
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            Text(option.label)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium).monospacedDigit())
                                .foregroundColor(isSelected ? CrossfadeTheme.textPrimary : CrossfadeTheme.textSecondary)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSelected ? library.accent.primary.opacity(0.22) : Color.white.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? library.accent.primary : Color.white.opacity(0.08),
                                            lineWidth: isSelected ? 1.2 : 0.8
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            SettingsDivider()

            settingsValueRow("Offline Downloads", value: formatBytes(offlineBytes))

            SettingsDivider()

            settingsValueRow("Stream Audio Cache", value: formatBytes(streamCacheBytes))

            SettingsDivider()

            settingsValueRow("SQLite Lyrics/Metadata Entries", value: "\(sqliteEntries)")

            SettingsDivider()

            Button {
                library.clearStreamAudioCache()
                CoreBridge.shared.clearCoreCache()
                refreshStorageMetrics()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                cacheClearedNotice = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    cacheClearedNotice = false
                }
            } label: {
                HStack {
                    Text(cacheClearedNotice ? "Cache Cleared" : "Clear Stream & Metadata Cache")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(cacheClearedNotice ? Color(red: 0.28, green: 0.86, blue: 0.56) : library.accent.primary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var aboutSection: some View {
        SettingsGroup(title: "About & Diagnostics", theme: library.backgroundTheme) {
            Button {
                showDiagnosticsSheet = true
            } label: {
                HStack {
                    Text("Inspect C++ Core Diagnostics")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(CrossfadeTheme.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SettingsDivider()

            settingsValueRow("Engine", value: "C++17 VISIONOS + AVPlayer")

            SettingsDivider()

            settingsValueRow("Version", value: appVersionLabel)
        }
    }

    // MARK: - Row Helpers

    private func settingsToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(CrossfadeTheme.textPrimary)
        }
        .tint(library.accent.primary)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
    }

    private func settingsValueRow(_ title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(CrossfadeTheme.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundColor(CrossfadeTheme.textSecondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
    }

    private var selectedLanguageLabel: String {
        supportedLangs.first(where: { $0.code == library.lyricsTranslationLang })?.label
            ?? library.lyricsTranslationLang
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

// MARK: - Flat Grouped Section Primitives

private struct SettingsGroup<Content: View>: View {
    let title: String
    let theme: BackgroundTheme
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(CrossfadeTheme.textSecondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                content
            }
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(CrossfadeTheme.cardBackground(for: theme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
            )
        }
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.07))
            .frame(height: 0.6)
            .padding(.leading, 16)
    }
}

// MARK: - Diagnostics Sheet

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

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let d = diag {
                            SettingsGroup(title: "Core Status", theme: library.backgroundTheme) {
                                diagRow("TLS / NSURLSession", value: d.httpAvailable ? "Ready" : "Unavailable")
                                SettingsDivider()
                                diagRow("Prefer AAC (.m4a)", value: d.preferAac ? "Enabled" : "Disabled")
                                SettingsDivider()
                                diagRow("Authenticated", value: d.authenticated ? "Yes" : "No")
                                SettingsDivider()
                                diagRow("Watch Session", value: d.sessionValid ? "Active (\(d.sessionCookies) cookies)" : "Idle")
                                SettingsDivider()
                                diagRow("SQLite Cache Rows", value: "\(d.cacheEntries)")
                            }

                            if !d.traces.isEmpty {
                                SettingsGroup(title: "Recent InnerTube Requests", theme: library.backgroundTheme) {
                                    ForEach(Array(d.traces.enumerated()), id: \.element.id) { index, tr in
                                        if index > 0 {
                                            SettingsDivider()
                                        }
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("\(tr.client) · \(tr.ms) ms \(tr.itag > 0 ? "· itag \(tr.itag)" : "")")
                                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                                .foregroundColor(CrossfadeTheme.textPrimary)
                                            if !tr.videoId.isEmpty {
                                                Text("videoId: \(tr.videoId) (\(tr.status))")
                                                    .font(.system(size: 12))
                                                    .foregroundColor(CrossfadeTheme.textSecondary)
                                            }
                                            if !tr.error.isEmpty {
                                                Text(tr.error)
                                                    .font(.system(size: 12))
                                                    .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 10)
                                    }
                                }
                            }

                            SettingsGroup(title: "Export Logs", theme: library.backgroundTheme) {
                                Button {
                                    UIPasteboard.general.string = buildReport()
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    copiedLogs = true
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: copiedLogs ? "checkmark.circle.fill" : "doc.on.doc")
                                            .font(.system(size: 15, weight: .medium))
                                        Text(copiedLogs ? "Copied Diagnostic Report" : "Copy Diagnostic Logs")
                                            .font(.system(size: 15, weight: .semibold))
                                        Spacer()
                                    }
                                    .foregroundColor(copiedLogs ? Color(red: 0.28, green: 0.86, blue: 0.56) : library.accent.primary)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 46)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                SettingsDivider()

                                ShareLink(item: buildReport()) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.system(size: 15, weight: .medium))
                                        Text("Share Diagnostic Logs")
                                            .font(.system(size: 15, weight: .medium))
                                        Spacer()
                                    }
                                    .foregroundColor(CrossfadeTheme.textPrimary)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 46)
                                    .contentShape(Rectangle())
                                }
                            }

                            if !events.isEmpty {
                                SettingsGroup(title: "Recent App Events", theme: library.backgroundTheme) {
                                    let recent = Array(events.suffix(30).reversed())
                                    ForEach(Array(recent.enumerated()), id: \.offset) { index, line in
                                        if index > 0 {
                                            SettingsDivider()
                                        }
                                        Text(line)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(CrossfadeTheme.textSecondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 8)
                                    }
                                }
                            }
                        } else {
                            HStack(spacing: 12) {
                                ProgressView()
                                    .tint(library.accent.primary)
                                Text("Reading core state...")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(CrossfadeTheme.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 48)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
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

    private func diagRow(_ title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(CrossfadeTheme.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundColor(CrossfadeTheme.textSecondary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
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
