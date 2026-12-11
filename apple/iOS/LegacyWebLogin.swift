import WebKit

/// Upgrades the 0.1 web session, if present, to the native Keychain session.
/// The WebView is never displayed and may only navigate to the selected origin's health endpoint.
@MainActor
final class LegacyWebLogin: NSObject, WKNavigationDelegate {
    private let server: ServerAddress
    private let endpoint: URL
    private let web: WKWebView
    private var navigation: CheckedContinuation<Bool, Never>?

    init(server: ServerAddress) {
        self.server = server
        endpoint = server.url.appendingPathComponent("healthz")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func restore(into session: PultraSession) async -> Bool {
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            finish(false)
        }
        let ready = await withCheckedContinuation { pending in
            navigation = pending
            web.load(URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5))
        }
        timeout.cancel()
        defer { web.stopLoading() }
        guard ready, !Task.isCancelled, web.url == endpoint else { return false }
        do {
            let value = try await web.callAsyncJavaScript("return localStorage.getItem('mc-auth-token')",
                                                         arguments: [:], in: nil, contentWorld: .defaultClient)
            guard let token = value as? String, !token.isEmpty, token.utf8.count < 16_384 else { return true }
            let client = PultraAPI(server: server, token: token)
            let _: MobileIdentity = try await client.get("api/auth/me")
            try Task.checkCancellation()
            try session.accept(server: server, token: token)
            _ = try? await web.callAsyncJavaScript(
                "if (localStorage.getItem('mc-auth-token') === old) localStorage.removeItem('mc-auth-token')",
                arguments: ["old": token], in: nil, contentWorld: .defaultClient)
            return true
        } catch {
            // A transport failure may be temporary. Offer sign-in now and try migration again on the next launch.
            return (error as? PultraAPIError)?.statusCode == 401
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allow = action.request.url == endpoint
        if !allow { finish(false) }
        decisionHandler(allow ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let http = response.response as? HTTPURLResponse
        let allow = response.isForMainFrame && http?.url == endpoint && http?.statusCode == 200 && http?.mimeType == "application/json"
        if !allow { finish(false) }
        decisionHandler(allow ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }

    private func finish(_ success: Bool) {
        navigation?.resume(returning: success)
        navigation = nil
    }
}
