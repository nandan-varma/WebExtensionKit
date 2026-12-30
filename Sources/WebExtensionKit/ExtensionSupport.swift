// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// Runs extensions written for Chrome in a browser built on `WKWebExtensionController`. One per browser:
///
///     let support = ExtensionSupport(browserName: "Scout", host: myHost)
///     support.attach(controller, delegate: myDelegate)          // for each controller
///     try support.prepare(original: installed, into: patched)   // before each load
///     let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: patched))
///     try support.load(context, into: controller)
///
/// `attach` puts a delegate in front of the browser's own. It answers what WebExtensionKit owns, the native
/// messaging that carries the compatibility scripts' calls to `bridge`, and passes every other call to the
/// browser's delegate. A native application the browser doesn't answer for fails as in Chrome when the
/// application isn't installed.
@MainActor
public final class ExtensionSupport {
    public let browserName: String
    public let bridge: ExtensionHostBridge
    private var proxies: [ObjectIdentifier: ControllerDelegate] = [:]

    /// `browserName` names the browser in the errors extensions see for what it doesn't support. `host` answers
    /// the calls that need the browser (notifications, bookmarks, tab groups and so on); without one they fail as
    /// unsupported.
    public init(browserName: String, host: (any ExtensionHost)? = nil) {
        self.browserName = browserName
        bridge = ExtensionHostBridge(host: host)
    }

    /// Chrome's message for a native application that isn't installed, which extensions look for.
    public nonisolated static let nativeHostNotFound = "Specified native messaging host not found."

    // MARK: Controllers

    /// Makes `controller` ask WebExtensionKit first and then `delegate`, which stays the browser's to implement
    /// as usual. The controller keeps a weak reference to its delegate, so this object holds the one it installs.
    public func attach(_ controller: WKWebExtensionController, delegate: any WKWebExtensionControllerDelegate) {
        let proxy = ControllerDelegate(support: self, controller: controller, delegate: delegate)
        proxies[ObjectIdentifier(controller)] = proxy
        controller.delegate = proxy
    }

    /// Unloads every context of `controller` and takes WebExtensionKit's delegate off it.
    public func detach(_ controller: WKWebExtensionController) throws {
        for context in controller.extensionContexts { try unload(context, from: controller) }
        if controller.delegate === proxies[ObjectIdentifier(controller)] { controller.delegate = nil }
        proxies[ObjectIdentifier(controller)] = nil
    }

    // MARK: Extensions

    /// Makes `destination` a patched copy of the unpacked Chrome extension at `original`, for
    /// `WKWebExtension(resourceBaseURL:)`. Call it before every load and keep `original` as installed: it does
    /// nothing when `destination` is already current, and repatches when WebExtensionKit has changed.
    public func prepare(original: URL, into destination: URL) throws {
        try ExtensionCompatibility.prepare(original: original, into: destination, browserName: browserName)
    }

    /// Grants a patched extension the native messaging its compatibility scripts use. Call it after setting the
    /// context's permissions from the browser's records, since resetting them takes this grant away too. `load`
    /// calls it.
    public func configure(_ context: WKWebExtensionContext) {
        guard ExtensionCompatibility.isPatched(context.webExtension) else { return }
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
    }

    /// Configures `context` and loads it into `controller`.
    public func load(_ context: WKWebExtensionContext, into controller: WKWebExtensionController) throws {
        configure(context)
        try controller.load(context)
    }

    /// Releases what the bridge keeps for `context` (offscreen documents, power assertions, event ports) and
    /// unloads it.
    public func unload(_ context: WKWebExtensionContext, from controller: WKWebExtensionController) throws {
        bridge.cleanup(for: context)
        try controller.unload(context)
    }

    /// Whether WebKit's own native messaging must stay: a Safari web extension from an app bundle talks to its
    /// app through it, and WebKit uses it only while the delegate doesn't implement native messaging. That
    /// choice is per controller, so a controller with a Safari web extension leaves Chrome extensions without
    /// the bridge.
    fileprivate func defersNativeMessaging(_ controller: WKWebExtensionController?) -> Bool {
        controller?.extensionContexts.contains { !ExtensionCompatibility.isPatched($0.webExtension) } ?? false
    }
}

/// The delegate `ExtensionSupport` installs: native messaging goes to the bridge or, for other applications, to
/// the browser's delegate; everything else goes straight to the browser's delegate.
@MainActor
private final class ControllerDelegate: NSObject, WKWebExtensionControllerDelegate {
    private weak var support: ExtensionSupport?
    private weak var controller: WKWebExtensionController?
    private weak var delegate: (any WKWebExtensionControllerDelegate)?

    init(support: ExtensionSupport, controller: WKWebExtensionController, delegate: any WKWebExtensionControllerDelegate) {
        self.support = support
        self.controller = controller
        self.delegate = delegate
    }

    private static let sendMessage = #selector(WKWebExtensionControllerDelegate.webExtensionController(_:sendMessage:toApplicationWithIdentifier:for:replyHandler:))
    private static let connect = #selector(WKWebExtensionControllerDelegate.webExtensionController(_:connectUsing:for:completionHandler:))

    // WebKit asks from the main thread, each time it would call.
    override nonisolated func responds(to selector: Selector!) -> Bool {
        MainActor.assumeIsolated {
            if selector == Self.sendMessage || selector == Self.connect {
                return !(support?.defersNativeMessaging(controller) ?? false)
            }
            return super.responds(to: selector) || delegate?.responds(to: selector) == true
        }
    }

    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
        MainActor.assumeIsolated { delegate }
    }

    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                toApplicationWithIdentifier applicationIdentifier: String?,
                                for context: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        if let support, support.bridge.handle(message: message, applicationIdentifier: applicationIdentifier,
                                              for: context, replyHandler: replyHandler) {
            return
        }
        guard let delegate, delegate.responds(to: Self.sendMessage) else {
            return replyHandler(nil, Self.hostNotFound)
        }
        delegate.webExtensionController?(controller, sendMessage: message, toApplicationWithIdentifier: applicationIdentifier,
                                         for: context, replyHandler: replyHandler)
    }

    func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let support, support.bridge.handle(port: port, for: context, completionHandler: completionHandler) { return }
        guard let delegate, delegate.responds(to: Self.connect) else {
            return completionHandler(Self.hostNotFound)
        }
        delegate.webExtensionController?(controller, connectUsing: port, for: context, completionHandler: completionHandler)
    }

    private static let hostNotFound = NSError(domain: "WebExtensionKit", code: 2,
                                              userInfo: [NSLocalizedDescriptionKey: ExtensionSupport.nativeHostNotFound])
}
