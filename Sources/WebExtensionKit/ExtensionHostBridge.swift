// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import IOKit.pwr_mgt
import WebKit

/// The native side of the compatibility scripts (`Resources/Chrome/host.js`). Extension calls arrive over WebKit's native messaging under the
/// reserved application ID `wek.host` and go to macOS services (offscreen documents, `idle`, `power`, `system.*`,
/// `tts`, `fontSettings`, `i18n.detectLanguage`), to state the bridge keeps (`sidePanel`), or to the browser's
/// `ExtensionHost` (notifications, tab groups, the side panel itself, bookmarks, history, downloads, sessions,
/// browsing data, management). Events go the other way over a native port each extension context opens when it
/// first listens for one; the browser sends them with `send(_:arguments:to:)`.
///
/// Wire it into a `WKWebExtensionControllerDelegate` in two places:
///
///     func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
///                                 toApplicationWithIdentifier id: String?, for context: WKWebExtensionContext,
///                                 replyHandler: @escaping (Any?, (any Error)?) -> Void) {
///         if bridge.handle(message: message, applicationIdentifier: id, for: context, replyHandler: replyHandler) { return }
///         // … the browser's own native messaging
///     }
///
///     func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
///                                 for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
///         if bridge.handle(port: port, for: context, completionHandler: completionHandler) { return }
///         // … the browser's own native messaging
///     }
///
/// and call `cleanup(for:)` when unloading a context.
@MainActor
public final class ExtensionHostBridge {
    /// Reserved native messaging application ID intercepted before real native hosts.
    public nonisolated static let applicationID = "wek.host"

    public weak var host: (any ExtensionHost)?

    struct OffscreenDocument {
        let webView: WKWebView
        let url: URL
    }

    // State is per context, not per extension: each profile's controller has its own context of an extension.
    var offscreenDocuments: [ObjectIdentifier: OffscreenDocument] = [:]
    var powerAssertions: [ObjectIdentifier: IOPMAssertionID] = [:]
    var sidePanels: [ObjectIdentifier: SidePanelState] = [:]
    let speech = Speech()
    private var eventPorts: [ObjectIdentifier: [WKWebExtension.MessagePort]] = [:]
    private var pendingEvents: [ObjectIdentifier: [[String: Any]]] = [:]

    public init(host: (any ExtensionHost)? = nil) {
        self.host = host
    }

    /// Releases what `context` owns here: offscreen documents, power assertions, side panel state and event ports.
    public func cleanup(for context: WKWebExtensionContext) {
        let key = ObjectIdentifier(context)
        offscreenDocuments.removeValue(forKey: key)
        releasePowerAssertion(for: key)
        sidePanels.removeValue(forKey: key)
        pendingEvents.removeValue(forKey: key)
        for port in eventPorts.removeValue(forKey: key) ?? [] { port.disconnect() }
    }

    // MARK: Calls

    /// Handles a `webExtensionController(_:sendMessage:toApplicationWithIdentifier:for:replyHandler:)` call.
    /// Returns `true` if `applicationIdentifier == Self.applicationID` (meaning the bridge owns the reply).
    public func handle(message: Any, applicationIdentifier: String?, for context: WKWebExtensionContext,
                       replyHandler: @escaping (Any?, (any Error)?) -> Void) -> Bool {
        guard applicationIdentifier == Self.applicationID else { return false }
        guard let payload = message as? [String: Any], let method = payload["method"] as? String else {
            replyHandler(["error": "Invalid host bridge call."], nil)
            return true
        }
        let params = payload["params"] as? [String: Any] ?? [:]
        // WebKit's runtime.lastError ignores JavaScript, so a callback that must see one runs as the callback of a
        // native call that fails with its message: WebKit then sets lastError while the callback runs.
        if method == "runtime.lastError" {
            let message = params["message"] as? String ?? "Unknown error."
            replyHandler(nil, NSError(domain: "WebExtensionKit", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))
            return true
        }
        Task { @MainActor in
            do {
                let value = try await dispatch(method: method, params: params, context: context)
                replyHandler(["value": value], nil)
            } catch {
                replyHandler(["error": error.localizedDescription], nil)
            }
        }
        return true
    }

    private func dispatch(method: String, params: [String: Any], context: WKWebExtensionContext) async throws -> Any {
        let namespace = method.split(separator: ".").first.map(String.init) ?? method
        switch namespace {
        case "offscreen", "runtime", "i18n", "idle", "power", "system", "tts", "fontSettings", "eyeDropper":
            return try await system(method, params, context)
        case "tabs", "tabGroups", "sidePanel":
            return try await tabs(method, params, context)
        case "diagnostics":
            return try diagnostics(method, params, context)
        default:
            return try await browser(method, params, context)
        }
    }

    // MARK: Events

    /// Handles a `webExtensionController(_:connectUsing:for:completionHandler:)` call. Returns `true` when the port
    /// is the bridge's event channel (meaning the bridge owns the completion handler).
    public func handle(port: WKWebExtension.MessagePort, for context: WKWebExtensionContext,
                       completionHandler: @escaping ((any Error)?) -> Void) -> Bool {
        guard port.applicationIdentifier == Self.applicationID else { return false }
        let key = ObjectIdentifier(context)
        eventPorts[key, default: []].append(port)
        port.disconnectHandler = { [weak self, weak port] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.eventPorts[key]?.removeAll { $0 === port || $0.isDisconnected }
            }
        }
        completionHandler(nil)
        for event in pendingEvents.removeValue(forKey: key) ?? [] { port.sendMessage(event, completionHandler: nil) }
        return true
    }

    /// Fires the Chrome event `name` (such as `notifications.onClicked`) with `arguments` in every context of the
    /// extension that listens for it. When none is listening, the extension's background is started and gets the
    /// event once its listeners are in place. `arguments` must be JSON-compatible.
    public func send(_ name: String, arguments: [Any], to context: WKWebExtensionContext) {
        let event: [String: Any] = ["event": name, "arguments": arguments]
        let key = ObjectIdentifier(context)
        let ports = (eventPorts[key] ?? []).filter { !$0.isDisconnected }
        guard ports.isEmpty else {
            for port in ports { port.sendMessage(event, completionHandler: nil) }
            return
        }
        pendingEvents[key, default: []].append(event)
        if pendingEvents[key]!.count > 100 { pendingEvents[key]!.removeFirst() }
        context.loadBackgroundContent { _ in }
    }

    // MARK: Permissions

    func declaredPermissions(in context: WKWebExtensionContext) -> Set<String> {
        let manifest = context.webExtension.manifest
        return Set((manifest["permissions"] as? [String] ?? []) + (manifest["optional_permissions"] as? [String] ?? []))
    }

    func requirePermission(_ permission: String, in context: WKWebExtensionContext) throws {
        guard declaredPermissions(in: context).contains(permission) else {
            throw ExtensionHostError.permissionDenied(permission)
        }
    }

    /// The browser, or the error a call to `method` gets when there is none.
    func requireHost(_ method: String) throws -> any ExtensionHost {
        guard let host else { throw ExtensionHostError.unsupported(method) }
        return host
    }
}
