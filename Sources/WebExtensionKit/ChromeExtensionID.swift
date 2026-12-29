// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The ID Chrome gives an extension. A browser that uses it as the extension's `WKWebExtensionContext`
/// `uniqueIdentifier` makes `runtime.id`, and messages sent to the extension by ID (`externally_connectable`),
/// work as in Chrome.
public enum ChromeExtensionID {
    public enum Error: LocalizedError, Equatable, Sendable {
        case invalidKey

        public var errorDescription: String? {
            "The extension’s manifest has a “key” that isn’t a base64 public key."
        }
    }

    /// The ID for an extension whose manifest has a `key` (its public key, base64-encoded); nil without one.
    public static func fromManifestKey(_ key: Any?) throws -> String? {
        guard let key else { return nil }
        guard let text = key as? String, let data = Data(base64Encoded: text), !data.isEmpty else { throw Error.invalidKey }
        return CRXPackage.extensionID(forPublicKey: Array(data))
    }
}
