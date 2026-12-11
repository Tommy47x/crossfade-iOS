import SwiftUI
import WebKit

private let kSafariMobileUA =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

struct YouTubeLoginSheet: View {
    var onSuccess: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var statusText: String = "Sign in to your Google / YouTube Music account below, then tap Save Session."
    @State private var manualCookieInput: String = ""
    @State private var showManualFallback: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundColor(.green)
                    Text(statusText)
                        .font(.system(size: 12))
                        .foregroundColor(CrossfadeTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(CrossfadeTheme.bgElevated)

                if showManualFallback {
                    Form {
                        Section("Manual Cookie Header Fallback") {
                            Text("Paste a Cookie header containing SAPISID or __Secure-3PAPISID from music.youtube.com:")
                                .font(.system(size: 12))
                                .foregroundColor(CrossfadeTheme.textSecondary)
                            TextEditor(text: $manualCookieInput)
                                .frame(minHeight: 110)
                                .font(.system(size: 12, design: .monospaced))
                            Button("Save Manual Cookies") {
                                if CoreBridge.shared.saveBrowserCookies(manualCookieInput, userAgent: kSafariMobileUA) {
                                    onSuccess()
                                    dismiss()
                                } else {
                                    statusText = "Cookie string could not be saved."
                                }
                            }
                            .disabled(manualCookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } else {
                    YouTubeWebViewRepresentable { detectedCookies in
                        if CoreBridge.shared.saveBrowserCookies(detectedCookies, userAgent: kSafariMobileUA) {
                            onSuccess()
                            dismiss()
                        }
                    }
                }

                HStack {
                    Button(showManualFallback ? "Use Web Sign-In" : "Paste Cookies Manually") {
                        showManualFallback.toggle()
                    }
                    .font(.system(size: 12, weight: .semibold))

                    Spacer()

                    Button("Save Session") {
                        extractWebKitCookiesAndSave()
                    }
                    .font(.system(size: 13, weight: .bold))
                    .buttonStyle(.borderedProminent)
                }
                .padding(12)
                .background(CrossfadeTheme.bgElevated)
            }
            .navigationTitle("YouTube Music Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func extractWebKitCookiesAndSave() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let ytCookies = cookies.filter {
                $0.domain.contains("youtube.com")
            }
            let hasAuth = ytCookies.contains {
                $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID"
            }
            guard hasAuth else {
                DispatchQueue.main.async {
                    statusText = "No signed-in YouTube session detected yet. Complete Google Sign-In first."
                }
                return
            }
            var dedup: [String: String] = [:]
            for c in ytCookies {
                dedup[c.name] = c.value
            }
            let header = dedup.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
            DispatchQueue.main.async {
                if CoreBridge.shared.saveBrowserCookies(header, userAgent: kSafariMobileUA) {
                    onSuccess()
                    dismiss()
                }
            }
        }
    }
}

private struct YouTubeWebViewRepresentable: UIViewRepresentable {
    var onAuthenticatedCookies: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onAuthenticatedCookies: onAuthenticatedCookies)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = kSafariMobileUA
        webView.navigationDelegate = context.coordinator
        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onAuthenticatedCookies: (String) -> Void
        private var didCapture = false

        init(onAuthenticatedCookies: @escaping (String) -> Void) {
            self.onAuthenticatedCookies = onAuthenticatedCookies
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !didCapture,
                  let host = webView.url?.host,
                  host.contains("music.youtube.com") else { return }

            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.didCapture else { return }
                let ytCookies = cookies.filter { $0.domain.contains("youtube.com") }
                let hasAuth = ytCookies.contains {
                    $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID"
                }
                guard hasAuth else { return }
                self.didCapture = true
                var dedup: [String: String] = [:]
                for c in ytCookies {
                    dedup[c.name] = c.value
                }
                let header = dedup.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
                DispatchQueue.main.async {
                    self.onAuthenticatedCookies(header)
                }
            }
        }
    }
}
