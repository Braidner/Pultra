import SwiftUI
import WebKit

struct BrowserNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

@MainActor
final class DashboardBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let server: ServerAddress
    let webView: WKWebView
    @Published private(set) var canGoBack = false
    @Published private(set) var opening = true
    @Published private(set) var failure: String?
    @Published var notice: BrowserNotice?

    private var backObservation: NSKeyValueObservation?
    private var downloads: [WKDownload: URL] = [:]

    init(server: ServerAddress) {
        self.server = server
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        backObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in self?.canGoBack = view.canGoBack }
        }
    }

    func disconnect() {
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        for (download, staged) in downloads {
            download.delegate = nil
            download.cancel { _ in
                try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            }
        }
        downloads.removeAll()
    }

    func retry() {
        failure = nil
        opening = true
        if let url = webView.url, server.contains(url) {
            webView.reload()
        } else {
            webView.load(URLRequest(url: server.url))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        opening = false
        failure = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    private func handleNavigationError(_ error: Error) {
        let issue = error as NSError
        // WebKit reports an interrupted navigation when a response becomes a download.
        if issue.domain == NSURLErrorDomain && issue.code == NSURLErrorCancelled { return }
        if issue.domain == "WebKitErrorDomain" && issue.code == 102 { return }
        opening = false
        failure = issue.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        opening = false
        failure = "Страница была выгружена из памяти. Откройте её ещё раз."
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if action.shouldPerformDownload {
            guard let source = action.sourceFrame.request.url, server.contains(source) else {
                return decisionHandler(.cancel)
            }
            let blobOrigin = url.scheme == "blob" ? URL(string: String(url.absoluteString.dropFirst(5))) : nil
            let trusted = server.contains(url) || blobOrigin.map(server.contains) == true
            return decisionHandler(trusted ? .download : .cancel)
        }
        if action.targetFrame?.isMainFrame == false { return decisionHandler(.allow) }
        if server.contains(url) {
            if action.targetFrame == nil {
                decisionHandler(.cancel)
                webView.load(action.request)
            } else {
                decisionHandler(.allow)
            }
            return
        }
        decisionHandler(.cancel)
        if action.navigationType == .linkActivated, ["https", "http", "mailto", "tel"].contains(url.scheme) {
            UIApplication.shared.open(url)
        } else if action.targetFrame?.isMainFrame == true {
            let message = "Для перехода на другой сервер измените адрес подключения."
            if opening {
                failure = message
            } else {
                notice = BrowserNotice(title: "Переход на другой сервер", message: message)
            }
            opening = false
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        guard response.isForMainFrame else { return decisionHandler(.allow) }
        guard let url = response.response.url, server.contains(url) else { return decisionHandler(.cancel) }
        if let http = response.response as? HTTPURLResponse {
            if http.statusCode >= 400 {
                opening = false
                failure = "Сервер вернул HTTP \(http.statusCode). Проверьте адрес и повторите попытку."
                return decisionHandler(.cancel)
            }
            let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased()
            if disposition?.hasPrefix("attachment") == true { return decisionHandler(.download) }
        }
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    // Pultra uses native JavaScript dialogs for file operations and cache management.
    private func dialog(_ message: String, frame: WKFrameInfo, in webView: WKWebView) -> (UIViewController, UIAlertController)? {
        guard let source = frame.request.url, server.contains(source),
              let presenter = webView.window?.rootViewController,
              presenter.presentedViewController == nil else { return nil }
        return (presenter, UIAlertController(title: server.url.host(), message: message, preferredStyle: .alert))
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        guard let (presenter, alert) = dialog(message, frame: frame, in: webView) else { return completionHandler() }
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        presenter.present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let (presenter, alert) = dialog(message, frame: frame, in: webView) else { return completionHandler(false) }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        presenter.present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        guard let (presenter, alert) = dialog(prompt, frame: frame, in: webView) else { return completionHandler(nil) }
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "Сохранить", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        presenter.present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void) {
        decisionHandler(request.url.map(server.contains) == true ? .allow : .cancel)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            notice = BrowserNotice(title: "Не удалось скачать файл", message: "Сервер вернул HTTP \(http.statusCode).")
            return completionHandler(nil)
        }
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let name = (suggestedFilename as NSString).lastPathComponent
        let safeName = name.isEmpty || name.hasPrefix(".") || name == "/" ? "Файл" : name
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            let url = staging.appendingPathComponent(safeName)
            downloads[download] = url
            completionHandler(url)
        } catch {
            reportDownloadError(error)
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let staged = downloads.removeValue(forKey: download) else { return }
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staged.deletingLastPathComponent()) }
        do {
            let documents = try manager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let folder = documents.appendingPathComponent("Загрузки", isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var destination = folder.appendingPathComponent(staged.lastPathComponent)
            var number = 2
            while manager.fileExists(atPath: destination.path) {
                let suffix = staged.pathExtension.isEmpty ? "" : "." + staged.pathExtension
                let name = staged.deletingPathExtension().lastPathComponent
                destination = folder.appendingPathComponent("\(name) (\(number))\(suffix)")
                number += 1
            }
            try manager.moveItem(at: staged, to: destination)
            notice = BrowserNotice(title: "Файл сохранён", message: "Файлы → Pultra → Загрузки → \(destination.lastPathComponent)")
        } catch {
            reportDownloadError(error)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let staged = downloads.removeValue(forKey: download) {
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
        }
        reportDownloadError(error)
    }

    private func reportDownloadError(_ error: Error) {
        notice = BrowserNotice(title: "Не удалось скачать файл", message: error.localizedDescription)
    }
}
