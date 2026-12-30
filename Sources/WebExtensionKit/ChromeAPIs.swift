// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Chrome's extension API surface, from `Resources/ChromeAPIs.json` (made by `Scripts/chrome-apis.py` from Google's
/// `chrome-types`). WebExtensionKit uses it to give WebKit's API objects Chrome's own enumerable members, and `wek
/// apis` measures WebKit against it.
public enum ChromeAPIs {
    public struct Namespace: Sendable {
        public let name: String
        /// The permission an extension declares to see the namespace, or nil when every extension sees it.
        public let permission: String?
        public let functions: [String]
        public let events: [String]
        public let properties: [String]
        /// Whether Chrome offers the namespace to extensions on macOS.
        public let onMac: Bool

        public var members: [String] { functions + events + properties }
    }

    /// Every namespace, by name (`runtime`, `devtools.panels`).
    public static let namespaces: [String: Namespace] = {
        guard let url = Bundle.module.url(forResource: "ChromeAPIs", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            fatalError("ChromeAPIs.json is missing from WebExtensionKit's bundle")
        }
        return entries.reduce(into: [:]) { result, entry in
            let (name, value) = entry
            result[name] = Namespace(name: name, permission: value["permission"] as? String,
                                     functions: value["functions"] as? [String] ?? [], events: value["events"] as? [String] ?? [],
                                     properties: value["properties"] as? [String] ?? [], onMac: value["onMac"] as? Bool ?? false)
        }
    }()

    /// The members of each namespace an extension with `permissions` can see on a Mac, as JSON for
    /// `Resources/Chrome/members.js`.
    static func membersJSON(for permissions: Set<String>) -> String {
        let visible = namespaces.values.filter { namespace in
            guard namespace.onMac, !namespace.members.isEmpty else { return false }
            guard let permission = namespace.permission else { return true }
            return permissions.contains(permission) || permissions.contains(where: { $0.hasPrefix(permission + ".") })
                || permissions.contains(where: { permission.hasPrefix($0 + ".") })
        }
        let table = Dictionary(uniqueKeysWithValues: visible.map { ($0.name, $0.members) })
        guard let data = try? JSONSerialization.data(withJSONObject: table, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
