import SwiftUI
import WebKit

private let kSafariMobileUA =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

private func containsControlScalar(_ value: String) -> Bool {
    value.unicodeScalars.contains { $0.value == 13 || $0.value == 10 || $0.value == 0 }
}

private func extractYouTubeCookieHeader(from cookies: [HTTPCookie]) -> String? {
    let now = Date()
    let ytCookies = cookies.filter { cookie in
        let domain = cookie.domain.lowercased()
        let exactYTDomain = (domain == "youtube.com" || domain.hasSuffix(".youtube.com"))
        let notExpired = (cookie.expiresDate == nil || cookie.expiresDate! > now)
        return exactYTDomain && cookie.isSecure && notExpired
    }
    let hasAuth = ytCookies.contains {
        $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID"
    }
    guard hasAuth else { return nil }
    var dedup: [String: String] = [:]
    for c in ytCookies {
        if !containsControlScalar(c.name) && !containsControlScalar(c.value) {
            dedup[c.name] = c.value
        }
    }
    return dedup.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
}

private func isAllowedAuthHost(_ host: String) -> Bool {
    let lower = host.lowercased()
    let allowedRoots = [
        "youtube.com",
        "google.com",
        "gstatic.com",
        "googleusercontent.com",
        "googlevideo.com"
    ]
    return allowedRoots.contains { root in
        lower == root || lower.hasSuffix(".\(root)")
    }
}

struct YouTubeLoginSheet: View {
    var onSuccess: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var statusText: String = "Sign in to your Google / YouTube Music account below, then tap Save Session."
    @State private var manualCookieInput: String = ""
    @State private var showManualFallback: Bool = false
    @State private var ephemeralStore: WKWebsiteDataStore = .nonPersistent()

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
                                if containsControlScalar(manualCookieInput) {
                                    statusText = "Cookie header contains invalid control characters."
                                    return
                                }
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
                    YouTubeWebViewRepresentable(dataStore: ephemeralStore) { detectedCookies in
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
        ephemeralStore.httpCookieStore.getAllCookies { cookies in
            guard let header = extractYouTubeCookieHeader(from: cookies) else {
                DispatchQueue.main.async {
                    statusText = "No signed-in YouTube session detected yet. Complete Google Sign-In first."
                }
                return
            }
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
    let dataStore: WKWebsiteDataStore
    var onAuthenticatedCookies: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(dataStore: dataStore, onAuthenticatedCookies: onAuthenticatedCookies)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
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
        let dataStore: WKWebsiteDataStore
        let onAuthenticatedCookies: (String) -> Void
        private var didCapture = false

        init(dataStore: WKWebsiteDataStore, onAuthenticatedCookies: @escaping (String) -> Void) {
            self.dataStore = dataStore
            self.onAuthenticatedCookies = onAuthenticatedCookies
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if url.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            guard url.scheme?.lowercased() == "https",
                  let host = url.host,
                  isAllowedAuthHost(host) else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !didCapture,
                  let host = webView.url?.host?.lowercased(),
                  host == "music.youtube.com" else { return }

            dataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.didCapture else { return }
                guard let header = extractYouTubeCookieHeader(from: cookies) else { return }
                self.didCapture = true
                DispatchQueue.main.async {
                    self.onAuthenticatedCookies(header)
                }
            }
        }
    }
}
