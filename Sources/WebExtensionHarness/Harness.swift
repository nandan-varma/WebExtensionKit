// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebExtensionKit
import WebKit

/// Loads one extension into a WebKit controller with a minimal browser around it (a window, tabs, popups,
/// permission prompts), the way a browser built on WebExtensionKit does, and reports what went wrong.
@MainActor
public final class Harness: NSObject, WKWebExtensionControllerDelegate, ExtensionHost {
    public enum Failure: LocalizedError {
        case unzip(String)
        case noPopup
        case timedOut(String)
        case noOptionsPage
        case unreadablePopup(String)

        public var errorDescription: String? {
            switch self {
            case .unzip(let name): "Couldn’t unzip \(name)."
            case .noPopup: "The extension has no action popup."
            case .timedOut(let what): "Timed out waiting for \(what)."
            case .noOptionsPage: "The extension has no options page."
            case .unreadablePopup(let reason): "Couldn’t read what the popup shows: \(reason)"
            }
        }
    }

    /// Loads in a controller's first 5 seconds count as a browser launch (`runtime.onStartup`), not an install.
    private static let launchWindow = Duration.milliseconds(5500)

    public let source: String
    public private(set) var events: [[String: Any]] = []
    public private(set) var popup: [String: Any]?
    public private(set) var webExtension: WKWebExtension?
    public private(set) var context: WKWebExtensionContext?
    public private(set) var id = ""
    public private(set) var windows: [HarnessWindow] = []

    public let browser: HarnessBrowser
    private var controller: WKWebExtensionController { browser.controller }
    /// WebExtensionKit as a browser uses it. The harness is its `ExtensionHost` only to hear diagnostics; every other
    /// call gets the protocol's defaults.
    public let support = ExtensionSupport(browserName: "wek")
    /// Where the extension is staged; `deinit` removes it, from whichever thread releases the harness.
    private let staging = FileManager.default.temporaryDirectory.appending(component: "wek-\(UUID().uuidString)")
    private var root: URL?
    private var popupWindow: NSWindow?
    private var popupContent: NSViewController?
    private var popupAction: WKWebExtension.Action?
    /// The popup's web view as presented. (Asking the action for it again after the popup closed makes a new one.)
    private var popupWebView: WKWebView?
    private var eventWaiters: [(kind: String, count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// A harness for the extension at `source` (a Chrome Web Store ID, folder or `.zip`) in `browser`, which it takes
    /// over from the harness using it before.
    public init(source: String, browser: HarnessBrowser = HarnessBrowser()) {
        self.source = source
        self.browser = browser
        super.init()
        support.bridge.host = self
        browser.adopt(self)
        support.attach(controller, delegate: self)
    }

    deinit {
        try? FileManager.default.removeItem(at: staging)
    }

    // MARK: Loading

    /// Stages and patches the extension, and opens a window with a blank tab for it to find.
    public func prepare() async throws {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let original = staging.appending(component: "original")
        let root = staging.appending(component: "patched")
        self.root = root
        id = try await Self.stage(source, in: staging, to: original)
        try support.prepare(original: original, into: root)
        try Probe.install(in: root)

        let webExtension = try await WKWebExtension(resourceBaseURL: URL(filePath: root.path, directoryHint: .isDirectory))
        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = id
        for permission in webExtension.requestedPermissions.union(webExtension.optionalPermissions) {
            context.setPermissionStatus(.grantedExplicitly, for: permission)
        }
        for pattern in webExtension.allRequestedMatchPatterns.union(webExtension.optionalPermissionMatchPatterns) {
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
        self.webExtension = webExtension
        self.context = context

        let window = makeWindow()
        windows = [window]
        controller.didOpenWindow(window)
        let tab = makeTab(in: window)
        window.activate(tab)
        controller.didFocusWindow(window)
        // A browser's new tab shows a page; an empty web view has no main frame for webNavigation to find.
        await tab.load(URL(string: "about:blank")!)
    }

    /// Loads the extension once the browser's launch window has passed, and gives its background a moment to start,
    /// as it would have long before anyone opened a page in a browser.
    public func load() async throws {
        guard let context else { preconditionFailure("prepare() first") }
        try await Task.sleep(until: browser.created + Self.launchWindow)
        try support.load(context, into: controller)
        guard webExtension?.hasBackgroundContent == true else { return }
        try? await waitForEvents(of: "installed", count: 1, within: .seconds(6))
        try await Task.sleep(for: .seconds(1))
    }

    // MARK: Driving

    public var activeTab: HarnessTab? { windows.first?.activeTab }

    /// Opens `url` in the active tab and waits for it to finish.
    @discardableResult
    public func open(_ url: URL) async -> HarnessTab? {
        guard let tab = activeTab else { return nil }
        await tab.load(url)
        return tab
    }

    /// Opens `html` as the page at `baseURL` in the active tab, so content scripts that match it run.
    @discardableResult
    public func open(html: String, baseURL: URL) async -> HarnessTab? {
        guard let tab = activeTab else { return nil }
        await tab.load(html: html, baseURL: baseURL)
        return tab
    }

    /// Where `openSamplePage()` puts the sample page: an https site, so content scripts for real sites run there.
    public static let samplePageURL = URL(string: "https://accounts.example.com/sign-in")!

    /// Opens the sample page in the active tab: sign-in and sign-up forms, a search box, editable text, links and
    /// media, and a form added after load, so content scripts do their work, not just start.
    @discardableResult
    public func openSamplePage() async -> HarnessTab? {
        guard let url = Bundle.module.url(forResource: "SamplePage", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else {
            fatalError("SamplePage.html is missing from the harness bundle")
        }
        return await open(html: html, baseURL: Self.samplePageURL)
    }

    /// Opens one of the extension's own pages, such as `popup.html`, in a new tab.
    public func openPage(_ path: String) async throws {
        guard let context else { preconditionFailure("prepare() first") }
        guard let window = windows.first else { return }
        let tab = makeTab(in: window)
        window.activate(tab)
        await tab.load(context.baseURL.appending(path: path))
    }

    /// Clicks the extension's toolbar button over the active tab and records the popup that opens.
    public func openPopup() throws {
        guard let context, let tab = activeTab else { preconditionFailure("prepare() and load() first") }
        guard context.action(for: tab)?.presentsPopup == true else { throw Failure.noPopup }
        context.performAction(for: tab)
    }

    /// Whether clicking the extension's toolbar button opens a popup.
    public var hasPopup: Bool {
        guard let context, let tab = activeTab else { return false }
        return context.action(for: tab)?.presentsPopup == true
    }

    public func openOptions() throws {
        guard let context, context.optionsPageURL != nil else { throw Failure.noOptionsPage }
        controller.delegate?.webExtensionController?(controller, openOptionsPageFor: context) { [weak self] error in
            if let error { self?.record(["kind": "optionsPage", "message": error.localizedDescription]) }
        }
    }

    /// Records what the open popup shows: how many elements are laid out with a size and how much text. The report
    /// fails a popup that shows nothing, which an extension does when it breaks without throwing. A popup that
    /// called `window.close()` (a launcher, like Loom's) is recorded as closed, as Chrome closes it.
    public func inspectPopup() async throws {
        guard let webView = popupWebView, let url = webView.url else { return }
        if events.contains(where: { $0["kind"] as? String == "windowClose" && $0["where"] as? String == url.path }) {
            popup?["closed"] = "window.close()"
            return
        }
        let script = """
            const shown = [...(document.body?.querySelectorAll('*') ?? [])].filter(element => {
              const box = element.getBoundingClientRect();
              const style = getComputedStyle(element);
              return box.width > 0 && box.height > 0 && style.visibility !== 'hidden' && style.opacity !== '0'
                && (element.childElementCount === 0 || [...element.childNodes].some(node => node.nodeType === 3 && node.textContent.trim()));
            });
            return JSON.stringify({ elements: shown.length, text: (document.body?.innerText ?? '').trim().length });
            """
        do {
            let json = try await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String ?? "{}"
            let shown = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            popup?["shownElements"] = shown?["elements"] ?? 0
            popup?["shownText"] = shown?["text"] ?? 0
        } catch {
            throw Failure.unreadablePopup(error.localizedDescription)
        }
    }

    /// The JSON-ready outcome of the run.
    public func report() -> [String: Any] {
        guard let webExtension, let context else { preconditionFailure("prepare() first") }
        var report: [String: Any] = [
            "id": id,
            "name": webExtension.displayName ?? "",
            "version": webExtension.version ?? "",
            "manifestErrors": webExtension.errors.map(\.localizedDescription),
            "contextErrors": context.errors.map(\.localizedDescription),
            "events": events,
            "tabs": windows.flatMap(\.tabs).map { tab in
                var entry: [String: Any] = ["url": tab.webView.url?.absoluteString ?? "", "title": tab.webView.title ?? ""]
                if let failure = tab.failure { entry["failure"] = failure }
                return entry
            },
        ]
        if var popup {
            // WebKit sizes the popup through the popover's preferred content size, as it would in a browser.
            if let size = popupContent?.preferredContentSize { popup["size"] = "\(Int(size.width))x\(Int(size.height))" }
            report["popup"] = popup
        }
        let errors = ((report["manifestErrors"] as! [String]) + (report["contextErrors"] as! [String])
            + events.filter { ["error", "rejection"].contains($0["kind"] as? String) }.map { "\($0["where"] ?? ""): \($0["message"] ?? "")" })
            .filter { failure in !expected.contains { failure.localizedCaseInsensitiveContains($0) } }
        var failures = errors.filter { error in !Self.chromeErrors.contains { error.contains($0) } }
        if let popup = report["popup"] as? [String: Any], popup["shownElements"] as? Int == 0, popup["shownText"] as? Int == 0 {
            failures.insert("The popup shows nothing.", at: 0)
        }
        report["chromeErrors"] = errors.filter { error in Self.chromeErrors.contains { error.contains($0) } }
        report["ok"] = failures.isEmpty
        if let first = failures.first { report["firstError"] = String(first.prefix(300)) }
        return report
    }

    /// Errors the extension raises because of where it runs rather than how WebKit runs it (no native app to talk
    /// to, nobody signed in), as parts of their messages. The report doesn't count them.
    public var expected: [String] = []

    /// Errors Chrome raises in the same situation, which the report lists as `chromeErrors` instead of failures:
    /// a message or port sent where nothing listens (a tab without the content script, a popup that isn't open)
    /// fails in Chrome as well, and WebKit records the port's failure in its own words.
    /// The harness has no native applications, like a Mac without the extension's companion app.
    public static let chromeErrors = ["Could not establish connection. Receiving end does not exist.",
                                      "No runtime.onConnect listeners found.", ExtensionSupport.nativeHostNotFound]

    public func unload() throws {
        if let context, context.isLoaded { try support.unload(context, from: controller) }
    }

    /// Gives the browser back: the extension unloads, the windows close and WebExtensionKit's delegate comes off.
    func close() {
        closePopup(because: "the harness closed")
        popupWindow?.close()
        for window in windows {
            controller.didCloseWindow(window)
            window.nsWindow.close()
        }
        windows = []
        do {
            try support.detach(controller)
        } catch {
            preconditionFailure("The harness for \(source) couldn't give the browser back: \(error.localizedDescription)")
        }
    }

    private static let noNativeHost = NSError(domain: "wek", code: 1, userInfo: [NSLocalizedDescriptionKey: ExtensionSupport.nativeHostNotFound])

    // MARK: Staging

    /// A writable copy of the extension at `root`; returns its Chrome ID.
    private static func stage(_ source: String, in staging: URL, to root: URL) async throws -> String {
        let files = FileManager.default
        if ChromeWebStore.isExtensionID(source) {
            let archive = staging.appending(component: "\(source).zip")
            try await ChromeWebStore.download(source).write(to: archive)
            try unzip(archive, to: root)
            return source
        }
        let url = URL(filePath: (source as NSString).expandingTildeInPath)
        if url.pathExtension == "zip" { try unzip(url, to: root) } else { try files.copyItem(at: url, to: root) }
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(component: "manifest.json")),
                                                        options: .json5Allowed) as? [String: Any]
        return try ChromeExtensionID.fromManifestKey(manifest?["key"]) ?? UUID().uuidString.lowercased()
    }

    private static func unzip(_ archive: URL, to folder: URL) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, folder.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.unzip(archive.lastPathComponent) }
    }

    // MARK: Tabs and windows

    /// A window whose active tab changes reach WebKit, and close the popup, as Chrome closes it then.
    private func makeWindow() -> HarnessWindow {
        let window = HarnessWindow()
        window.onActivate = { [unowned self] tab, previous in
            controller.didActivateTab(tab, previousActiveTab: previous)
            closePopup(because: "the active tab changed")
        }
        return window
    }

    private func closePopup(because reason: String) {
        guard let popupAction, popupWebView != nil else { return }
        popupAction.closePopup()
        self.popupAction = nil
        popupWebView = nil
        popup?["closed"] = reason
    }

    private func makeTab(in window: HarnessWindow) -> HarnessTab {
        let tab = HarnessTab { [unowned self] url in configuration(for: url) }
        tab.onClose = { [weak self, weak window] tab in
            guard let self, let window else { return }
            window.remove(tab)
            controller.didCloseTab(tab, windowIsClosing: false)
        }
        window.add(tab)
        controller.didOpenTab(tab)
        return tab
    }

    /// What a tab's web view is made from: the extension's own configuration for its pages, else a plain one that
    /// belongs to the controller.
    private func configuration(for url: URL?) -> WKWebViewConfiguration {
        if url?.scheme == "webkit-extension", let configuration = context?.webViewConfiguration { return configuration }
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        return configuration
    }

    private func record(_ event: [String: Any]) {
        events.append(event)
        if let kind = event["kind"] as? String, let index = eventWaiters.firstIndex(where: { $0.kind == kind && count(of: kind) >= $0.count }) {
            eventWaiters.remove(at: index).continuation.resume()
        }
    }

    private func count(of kind: String) -> Int { events.filter { $0["kind"] as? String == kind }.count }

    /// Returns once `count` events of `kind` have arrived; throws if `limit` passes first.
    public func waitForEvents(of kind: String, count: Int, within limit: Duration) async throws {
        guard self.count(of: kind) < count else { return }
        let deadline = Task { try await Task.sleep(for: limit); resumeWaiters(of: kind) }
        await withCheckedContinuation { eventWaiters.append((kind, count, $0)) }
        deadline.cancel()
        guard self.count(of: kind) >= count else { throw Failure.timedOut("\(count) “\(kind)” event(s)") }
    }

    private func resumeWaiters(of kind: String) {
        for waiter in eventWaiters where waiter.kind == kind { waiter.continuation.resume() }
        eventWaiters.removeAll { $0.kind == kind }
    }

    // MARK: ExtensionHost

    public func extensionContext(_ context: WKWebExtensionContext, didReport diagnostic: ExtensionDiagnostic) {
        let kind = switch diagnostic.kind {
        case .error, .consoleError: "error"
        case .rejection: "rejection"
        case .consoleWarning: "warning"
        }
        record(["kind": kind, "where": diagnostic.location,
                "message": diagnostic.message])
    }

    // MARK: WKWebExtensionControllerDelegate

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] { windows }

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { windows.first }

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                       for extensionContext: WKWebExtensionContext,
                                       completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let window = configuration.window as? HarnessWindow ?? windows.first else {
            return completionHandler(nil, CocoaError(.featureUnsupported))
        }
        let tab = makeTab(in: window)
        if configuration.shouldBeActive { window.activate(tab) }
        record(["kind": "tabsCreate", "url": configuration.url?.absoluteString ?? ""])
        if let url = configuration.url { tab.startLoading(url) }
        completionHandler(tab, nil)
    }

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                       for extensionContext: WKWebExtensionContext,
                                       completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        let window = makeWindow()
        windows.append(window)
        controller.didOpenWindow(window)
        record(["kind": "windowsCreate", "urls": configuration.tabURLs.map(\.absoluteString)])
        let urls = configuration.tabURLs.isEmpty ? [nil] : configuration.tabURLs.map { Optional($0) }
        for url in urls {
            let tab = makeTab(in: window)
            if window.activeTab == nil { window.activate(tab) }
            if let url { tab.startLoading(url) }
        }
        completionHandler(window, nil)
    }

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       openOptionsPageFor extensionContext: WKWebExtensionContext,
                                       completionHandler: @escaping ((any Error)?) -> Void) {
        guard let url = extensionContext.optionsPageURL, let window = windows.first else {
            return completionHandler(Failure.noOptionsPage)
        }
        let tab = makeTab(in: window)
        window.activate(tab)
        record(["kind": "optionsPage", "url": url.absoluteString])
        tab.startLoading(url)
        completionHandler(nil)
    }

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                       in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                       completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        record(["kind": "permissionPrompt", "permissions": permissions.map(\.rawValue).sorted()])
        permissions.forEach { extensionContext.setPermissionStatus(.grantedExplicitly, for: $0) }
        completionHandler(permissions, nil)
    }

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                       in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                       completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        record(["kind": "permissionPrompt", "hosts": matchPatterns.map(\.string).sorted()])
        matchPatterns.forEach { extensionContext.setPermissionStatus(.grantedExplicitly, for: $0) }
        completionHandler(matchPatterns, nil)
    }

    public func webExtensionController(_ controller: WKWebExtensionController,
                                       promptForPermissionToAccess urls: Set<URL>,
                                       in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                       completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        record(["kind": "permissionPrompt", "urls": urls.map(\.absoluteString).sorted()])
        urls.forEach { extensionContext.setPermissionStatus(.grantedExplicitly, for: $0) }
        completionHandler(urls, nil)
    }

    public func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                       for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let popover = action.popupPopover, let content = popover.contentViewController else {
            return completionHandler(Failure.noPopup)
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content.view
        popupWindow = window
        popup = ["url": action.popupWebView?.url?.absoluteString ?? ""]
        popupContent = content
        popupAction = action
        popupWebView = action.popupWebView
        record(["kind": "popup"])
        completionHandler(nil)
    }

    public func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                       for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        record(["kind": "nativePort", "application": port.applicationIdentifier ?? ""])
        completionHandler(Self.noNativeHost)
    }

    public func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                       toApplicationWithIdentifier applicationIdentifier: String?,
                                       for extensionContext: WKWebExtensionContext,
                                       replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        if applicationIdentifier == Probe.applicationID, let event = message as? [String: Any] {
            record(event)
            replyHandler(nil, nil)
        } else {
            record(["kind": "nativeMessage", "application": applicationIdentifier ?? ""])
            replyHandler(nil, Self.noNativeHost)
        }
    }
}
