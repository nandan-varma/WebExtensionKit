// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import OSLog
import WebKit

/// What `diagnostics.js` reports: logged under the `WebExtensionKit` subsystem, then handed to the browser.
extension ExtensionHostBridge {
    static let diagnosticsLog = Logger(subsystem: "WebExtensionKit", category: "diagnostics")

    func diagnostics(_ method: String, _ params: [String: Any], _ context: WKWebExtensionContext) throws -> Any {
        guard method == "diagnostics.report",
              let kind = (params["kind"] as? String).flatMap(ExtensionDiagnostic.Kind.init(rawValue:)),
              let location = params["location"] as? String, let message = params["message"] as? String else {
            throw ExtensionHostError.invalidArguments("Invalid \(method) call.")
        }
        let diagnostic = ExtensionDiagnostic(kind: kind, location: location, message: message)
        let name = context.webExtension.displayName ?? context.uniqueIdentifier
        // Messages can hold what the extension saw on pages, so release builds keep them private.
        let level: OSLogType = kind == .consoleWarning ? .default : .error
        #if DEBUG
        Self.diagnosticsLog.log(level: level, "\(name, privacy: .public) (\(context.uniqueIdentifier, privacy: .public)) \(location, privacy: .public) \(kind.rawValue, privacy: .public): \(message, privacy: .public)")
        #else
        Self.diagnosticsLog.log(level: level, "\(name, privacy: .public) (\(context.uniqueIdentifier, privacy: .public)) \(location, privacy: .public) \(kind.rawValue, privacy: .public): \(message, privacy: .private)")
        #endif
        host?.extensionContext(context, didReport: diagnostic)
        return true
    }
}
