// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The scripts `ExtensionCompatibility` adds to an extension, each made of modules from `Resources/Chrome` run in one
/// function scope, in the order listed here. Two layers:
/// - The web platform: what Chrome's pages have and WebKit's don't. It runs in every world extension code runs in,
///   the page's own world included, so its modules stand alone.
/// - Chrome's extension APIs, on top of `core`, which runs once per context.
enum CompatibilityScripts {
    /// Web platform features Chrome has and WebKit lacks. Each module adds only what is missing.
    static let webPlatform = ["idle-callbacks", "scheduler", "readable-stream-from"]

    /// What runs before an extension's script in the page's own world (`"world": "MAIN"`).
    static let pageWorld = webPlatform

    /// What runs before every content script, and first in every extension page.
    static let everyContext = webPlatform + ["core", "pin", "members", "storage-managed", "ports", "messaging"]

    /// Chrome's APIs for the background and extension pages, which reach `ExtensionHostBridge`.
    static let extensionPages = everyContext + [
        "host", "diagnostics", "eye-dropper", "identity", "positions", "runtime", "tabs", "web-request", "declarative-net-request", "scripting",
        "menus-action-permissions", "settings", "tts", "tab-groups", "side-panel", "browser-data", "management",
        "corrections",
    ]

    /// The modules' source, joined, with the browser's values in place of their placeholders.
    static func source(of modules: [String], replacing values: [String: String]) -> String {
        var source = "(() => {\n" + modules.map(module).joined(separator: "\n") + "})();\n"
        for (placeholder, value) in values { source = source.replacingOccurrences(of: placeholder, with: value) }
        return source
    }

    /// Every module's source, for the stamp of a patched copy.
    static var all: String { extensionPages.map(module).joined() }

    private static func module(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js", subdirectory: "Chrome"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            fatalError("Chrome/\(name).js is missing from WebExtensionKit's bundle")
        }
        return source
    }
}
