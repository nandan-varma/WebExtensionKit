// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// A window in the harness: an offscreen `NSWindow` holding tabs, as far as extensions can tell.
@MainActor
public final class HarnessWindow: NSObject, WKWebExtensionWindow {
    public let nsWindow: NSWindow
    public private(set) var tabs: [HarnessTab] = []
    public private(set) var activeTab: HarnessTab?
    var onChange: (() -> Void)?
    /// Called with the new and previous active tab whenever the active tab changes, however it changed.
    var onActivate: ((HarnessTab, HarnessTab?) -> Void)?

    init(size: CGSize = CGSize(width: 1000, height: 700)) {
        nsWindow = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                            backing: .buffered, defer: false)
        nsWindow.isReleasedWhenClosed = false
        super.init()
    }

    func add(_ tab: HarnessTab, at index: Int? = nil) {
        tabs.insert(tab, at: index.map { min(max($0, 0), tabs.count) } ?? tabs.count)
        tab.window = self
    }

    /// Makes `tab` the one shown; only the active tab's web view sits in the window.
    func activate(_ tab: HarnessTab) {
        guard tab !== activeTab else { return }
        let previous = activeTab
        previous?.webView.removeFromSuperview()
        activeTab = tab
        tab.webView.frame = nsWindow.contentLayoutRect
        nsWindow.contentView?.addSubview(tab.webView)
        onActivate?(tab, previous)
    }

    func remove(_ tab: HarnessTab) {
        tabs.removeAll { $0 === tab }
        tab.webView.removeFromSuperview()
        if activeTab === tab { activeTab = nil }
    }

    // MARK: WKWebExtensionWindow

    public func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    public func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { activeTab }
    public func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    public func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    public func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    public func frame(for context: WKWebExtensionContext) -> CGRect { nsWindow.frame }
    public func screenFrame(for context: WKWebExtensionContext) -> CGRect { NSScreen.main?.frame ?? nsWindow.frame }

    public func setFrame(_ frame: CGRect, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        nsWindow.setFrame(frame, display: false)
        completionHandler(nil)
    }

    public func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        onChange?()
        completionHandler(nil)
    }

    public func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        tabs.forEach { $0.webView.removeFromSuperview() }
        completionHandler(nil)
    }
}
