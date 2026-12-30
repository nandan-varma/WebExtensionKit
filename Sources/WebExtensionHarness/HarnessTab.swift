// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebExtensionKit
import WebKit

/// A tab in the harness: one web view that records what loaded, for extensions' `tabs` API and for reports.
@MainActor
public final class HarnessTab: NSObject, WKWebExtensionTab, WKNavigationDelegate {
    /// The web view changes when the tab moves between a web page and one of the extension's pages: WebKit only
    /// loads an extension's page in a web view made from that extension's own configuration.
    public private(set) var webView: WKWebView
    public internal(set) weak var window: HarnessWindow?
    public private(set) var isLoading = false
    public private(set) var failure: String?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var onClose: ((HarnessTab) -> Void)?
    private let makeConfiguration: (URL?) -> WKWebViewConfiguration

    init(makeConfiguration: @escaping (URL?) -> WKWebViewConfiguration) {
        self.makeConfiguration = makeConfiguration
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700), configuration: makeConfiguration(nil))
        super.init()
        webView.navigationDelegate = self
    }

    private func useWebView(for url: URL) {
        guard (url.scheme == "webkit-extension") != (webView.url?.scheme == "webkit-extension") else { return }
        let old = webView
        let replacement = WKWebView(frame: old.frame, configuration: makeConfiguration(url))
        replacement.navigationDelegate = self
        if let superview = old.superview { superview.addSubview(replacement) }
        old.removeFromSuperview()
        webView = replacement
    }

    /// Starts loading `url`. `finishedLoading()` returns when the page has finished or failed; `failure` says which.
    func startLoading(_ url: URL) {
        isLoading = true
        failure = nil
        useWebView(for: url)
        webView.load(URLRequest(url: url))
    }

    public func load(_ url: URL) async {
        startLoading(url)
        await finishedLoading()
    }

    /// Loads `html` as if it were the page at `baseURL`, so content scripts that match that address run in it.
    public func load(html: String, baseURL: URL) async {
        isLoading = true
        failure = nil
        useWebView(for: baseURL)
        webView.loadHTMLString(html, baseURL: baseURL)
        await finishedLoading()
    }

    /// Returns once the tab is not loading.
    public func finishedLoading() async {
        guard isLoading else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func finish(_ error: (any Error)?) {
        isLoading = false
        failure = error.map { ($0 as NSError).code == NSURLErrorCancelled ? nil : $0.localizedDescription } ?? nil
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(error) }
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(error)
    }

    // MARK: WKWebExtensionTab

    public func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }
    public func indexInWindow(for context: WKWebExtensionContext) -> Int { window?.tabs.firstIndex(of: self) ?? NSNotFound }
    public func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    public func title(for context: WKWebExtensionContext) -> String? { webView.title }
    public func url(for context: WKWebExtensionContext) -> URL? { webView.url }
    public func pendingURL(for context: WKWebExtensionContext) -> URL? { isLoading ? webView.url : nil }
    public func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }
    public func isSelected(for context: WKWebExtensionContext) -> Bool { window?.activeTab === self }
    public func size(for context: WKWebExtensionContext) -> CGSize { webView.bounds.size }
    public func zoomFactor(for context: WKWebExtensionContext) -> Double { Double(webView.pageZoom) }

    public func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.pageZoom = zoomFactor
        completionHandler(nil)
    }

    public func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        startLoading(url)
        completionHandler(nil)
    }

    public func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
        completionHandler(nil)
    }

    public func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.goBack()
        completionHandler(nil)
    }

    public func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.goForward()
        completionHandler(nil)
    }

    public func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.activate(self)
        completionHandler(nil)
    }

    public func setSelected(_ selected: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if selected { window?.activate(self) }
        completionHandler(nil)
    }

    public func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        onClose?(self)
        completionHandler(nil)
    }

    public func detectWebpageLocale(for context: WKWebExtensionContext, completionHandler: @escaping (Locale?, (any Error)?) -> Void) {
        Task {
            do { completionHandler(try await Language.ofPage(in: webView), nil) } catch { completionHandler(nil, error) }
        }
    }
}
