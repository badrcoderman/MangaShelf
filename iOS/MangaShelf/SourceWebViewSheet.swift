import SwiftUI
import WebKit
import ReaderCore

/// Interactive, user-driven browser sheet for sources requiring session login or browser checks.
/// Never attempts automated anti-bot circumvention; transfers cookies only after explicit user confirmation.
struct SourceWebViewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    let sourceTitle: String
    let onDone: () -> Void

    @State private var currentURL: URL
    @State private var loading = true
    @State private var reloadToken = UUID()
    @State private var clearingCookies = false
    @State private var detectedUserAgent: String?

    init(url: URL, sourceTitle: String, onDone: @escaping () -> Void) {
        self.url = url
        self.sourceTitle = sourceTitle
        self.onDone = onDone
        _currentURL = State(initialValue: url)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if loading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(ShelfStyle.accent)
                }
                InteractiveSourceWebView(
                    initialURL: url,
                    reloadToken: reloadToken,
                    currentURL: $currentURL,
                    loading: $loading,
                    detectedUserAgent: $detectedUserAgent
                )
            }
            .navigationTitle(sourceTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("Cancel")) { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Text(currentURL.host ?? url.host ?? "")
                        .shelfFont(.caption)
                        .foregroundStyle(ShelfStyle.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        reloadToken = UUID()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(L10n.string("Reload"))
                    Button(L10n.string("Clear site cookies")) {
                        Task { await clearSiteCookies() }
                    }
                    .disabled(clearingCookies)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("Done")) {
                        Task { await finishAndCaptureCookies() }
                    }
                    .accessibilityIdentifier("source.webview.done")
                }
            }
        }
        .tachiSheet()
    }

    @MainActor private func clearSiteCookies() async {
        clearingCookies = true
        defer { clearingCookies = false }
        let host = currentURL.host ?? url.host ?? ""
        ExtensionCookieStore.shared.clearCookies(forHost: host)
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        for cookie in cookies {
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            if host.isEmpty || host.lowercased() == domain || host.lowercased().hasSuffix("." + domain) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    store.delete(cookie) { continuation.resume() }
                }
            }
        }
        reloadToken = UUID()
    }

    @MainActor private func finishAndCaptureCookies() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let targetHost = (currentURL.host ?? url.host ?? "").lowercased()
        let relevant = cookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return targetHost.isEmpty || targetHost == domain || targetHost.hasSuffix("." + domain) || domain.hasSuffix("." + targetHost)
        }
        ExtensionCookieStore.shared.importCookies(relevant)
        if let ua = detectedUserAgent, !ua.isEmpty {
            if !targetHost.isEmpty {
                ExtensionCookieStore.shared.setUserAgent(ua, forHost: targetHost)
            }
            for domain in Set(relevant.map(\.domain)) where !domain.isEmpty {
                ExtensionCookieStore.shared.setUserAgent(ua, forHost: domain)
            }
        }
        for cookie in relevant {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
        dismiss()
        onDone()
    }
}

private struct InteractiveSourceWebView: UIViewRepresentable {
    let initialURL: URL
    let reloadToken: UUID
    @Binding var currentURL: URL
    @Binding var loading: Bool
    @Binding var detectedUserAgent: String?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.lastReloadToken = reloadToken
        context.coordinator.captureUserAgent(from: webView)
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            webView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: InteractiveSourceWebView
        var lastReloadToken: UUID?

        init(parent: InteractiveSourceWebView) {
            self.parent = parent
        }

        func captureUserAgent(from webView: WKWebView) {
            webView.evaluateJavaScript("navigator.userAgent") { result, _ in
                if let ua = result as? String, !ua.isEmpty {
                    Task { @MainActor in self.parent.detectedUserAgent = ua }
                }
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.loading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            if let url = webView.url { parent.currentURL = url }
            captureUserAgent(from: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
        }
    }
}
