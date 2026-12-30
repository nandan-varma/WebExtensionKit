// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ObjectiveC
import WebKit

/// Shows an extension's action popup as Chrome does: a window under the toolbar button, exactly the size the popup
/// page lays out to (WebKit keeps it within Chrome's 800 × 600), with no part of the page hidden.
///
/// `WKWebExtension.Action.popupPopover` is an `NSPopover`. On macOS 26 its glass frame either adds a 13-point margin
/// around the page or, with full-size content, rounds away the page's corners and edges. This shows WebKit's popup web
/// view in a small panel instead. The panel's corner radius is small enough that a frame of `inset` points keeps the
/// page's square corners inside it, so the page keeps its whole viewport.
///
/// WebKit still owns the popup: it sizes the page, through the popover's `preferredContentSize`, and closes it
/// (`window.close()`, unloading, another popup), which releases the popover and so closes the panel. Chrome also
/// closes it when the window's active tab changes, which only the browser knows: call `close(over:)` then.
@MainActor
public final class ActionPopupPanel: NSObject, NSWindowDelegate {
    public static let cornerRadius: CGFloat = 6
    /// The smallest frame that keeps a square page inside the rounded corners: r × (1 − 1/√2), rounded up.
    public static let inset: CGFloat = (cornerRadius * (1 - 1 / 2.0.squareRoot())).rounded(.up)
    /// Space between the toolbar button and the panel.
    public static let gap: CGFloat = 4

    private static var shown: [ObjectIdentifier: ActionPopupPanel] = [:]

    private let action: WKWebExtension.Action
    private let panel: Panel
    private weak var anchor: NSView?
    private var sizeObservation: NSKeyValueObservation?
    private var monitors: [Any] = []
    private var isClosing = false

    /// Shows `action`'s popup under `anchor`. Returns false when the action has no popup.
    @discardableResult
    public static func present(_ action: WKWebExtension.Action, from anchor: NSView) -> Bool {
        guard let popover = action.popupPopover, let controller = popover.contentViewController,
              let webView = action.popupWebView, let parent = anchor.window else { return false }
        shown.values.forEach { $0.close() }
        let presented = ActionPopupPanel(action: action, anchor: anchor)
        presented.show(webView, sizedBy: controller, releasedWith: popover, over: parent)
        shown[ObjectIdentifier(presented)] = presented
        return true
    }

    /// Closes the popup shown over `window`. Call it when the window's active tab changes, as Chrome closes the popup
    /// then (an extension that opens a tab from its popup relies on it).
    public static func close(over window: NSWindow) {
        shown.values.filter { $0.anchor?.window === window }.forEach { $0.close() }
    }

    private init(action: WKWebExtension.Action, anchor: NSView) {
        self.action = action
        self.anchor = anchor
        panel = Panel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
    }

    private func show(_ webView: WKWebView, sizedBy controller: NSViewController, releasedWith popover: NSPopover,
                      over parent: NSWindow) {
        let frame = NSView()
        frame.wantsLayer = true
        frame.layer?.cornerRadius = Self.cornerRadius
        frame.layer?.cornerCurve = .continuous
        frame.layer?.masksToBounds = true
        frame.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        frame.layer?.borderWidth = 1 / (parent.backingScaleFactor)
        frame.layer?.borderColor = NSColor.separatorColor.cgColor

        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        frame.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: frame.leadingAnchor, constant: Self.inset),
            webView.trailingAnchor.constraint(equalTo: frame.trailingAnchor, constant: -Self.inset),
            webView.topAnchor.constraint(equalTo: frame.topAnchor, constant: Self.inset),
            webView.bottomAnchor.constraint(equalTo: frame.bottomAnchor, constant: -Self.inset),
        ])

        panel.contentView = frame
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.onCancel = { [weak self] in self?.close() }
        panel.setAccessibilityLabel(webView.accessibilityLabel())

        // WebKit drops the popover when it closes the popup; the panel goes with it.
        // The last release can happen on any thread.
        objc_setAssociatedObject(popover, &Self.releaseKey, OnRelease { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.close() }
            } else {
                DispatchQueue.main.async { self?.close() }
            }
        }, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        resize(to: controller.preferredContentSize)
        sizeObservation = controller.observe(\.preferredContentSize) { [weak self] controller, _ in
            MainActor.assumeIsolated { self?.resize(to: controller.preferredContentSize) }
        }
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(webView)
        watchForDismissal()
    }

    /// Puts the panel under the anchor, right edges aligned as in Chrome, and keeps it on screen.
    private func resize(to content: NSSize) {
        guard !isClosing, let anchor, let window = anchor.window, content.width > 0, content.height > 0 else { return }
        let size = NSSize(width: content.width + 2 * Self.inset, height: content.height + 2 * Self.inset)
        let button = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        var origin = NSPoint(x: button.maxX - size.width, y: button.minY - Self.gap - size.height)
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
            origin.y = max(origin.y, screen.minY)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Clicks outside the panel close it. A click on the popup's own button only closes it, as in Chrome.
    private func watchForDismissal() {
        // Local monitors run on the main thread, with the event being dispatched.
        let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let window = event.window, location = event.locationInWindow
            let swallow = MainActor.assumeIsolated { self?.dismiss(forClickIn: window, at: location) ?? false }
            return swallow ? nil : event
        }
        let resign = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        monitors = [clicks as Any, resign]
    }

    /// Closes the panel for a click outside it; true when the click was on the popup's own button, which it uses up.
    private func dismiss(forClickIn window: NSWindow?, at location: NSPoint) -> Bool {
        guard !isClosing, window !== panel, !(panel.childWindows ?? []).contains(where: { $0 === window }) else { return false }
        let onButton = anchor.map { anchor in
            window === anchor.window && anchor.bounds.contains(anchor.convert(location, from: nil))
        } ?? false
        close()
        return onButton
    }

    public func close() {
        guard !isClosing else { return }
        isClosing = true
        sizeObservation = nil
        if let clicks = monitors.first { NSEvent.removeMonitor(clicks) }
        if let resign = monitors.last { NotificationCenter.default.removeObserver(resign) }
        monitors = []
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        Self.shown[ObjectIdentifier(self)] = nil
        action.closePopup()
    }

    public func windowDidResignKey(_ notification: Notification) {
        // A sheet or alert of the popup's own keeps it open.
        guard let key = NSApp.keyWindow, key !== panel, key.sheetParent !== panel, key.parent !== panel else { return }
        close()
    }

    private static var releaseKey: UInt8 = 0

    private final class OnRelease: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        deinit { action() }
    }

    /// A borderless window that takes the keyboard, so the popup's fields work, and closes on Escape.
    private final class Panel: NSPanel {
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }
}
