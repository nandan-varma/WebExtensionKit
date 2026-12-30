// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebExtensionKit

/// Adds `Probe.js` to a patched extension, after WebExtensionKit's own scripts: in the worker loader, the
/// background scripts, every page and every content script. An extension with no background gets one that holds
/// only the probe, so content scripts have somewhere to report.
public enum Probe {
    public static let applicationID = "wek.probe"
    static let path = "\(ExtensionCompatibility.folder)/probe.js"

    public static func install(in root: URL) throws {
        let manifestURL = root.appending(component: "manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL), options: .json5Allowed)
            as? [String: Any] else { return }
        manifest["permissions"] = ((manifest["permissions"] as? [String]) ?? []) + ["nativeMessaging"]
        try Data(script.utf8).write(to: root.appending(path: path))

        if var background = manifest["background"] as? [String: Any] {
            if var scripts = background["scripts"] as? [String], let index = scripts.firstIndex(of: ExtensionCompatibility.scriptPath) {
                scripts.insert(path, at: index + 1)
                background["scripts"] = scripts
                manifest["background"] = background
            }
        } else {
            manifest["background"] = ["scripts": [path]]
        }
        if let entries = manifest["content_scripts"] as? [[String: Any]] {
            manifest["content_scripts"] = entries.map { entry in
                guard var scripts = entry["js"] as? [String], let index = scripts.firstIndex(of: ExtensionCompatibility.globalsPath) else { return entry }
                scripts.insert(path, at: index + 1)
                return entry.merging(["js": scripts]) { $1 }
            }
        }
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: manifestURL)

        // Pages and a worker loader load the probe where they load WebExtensionKit's compatibility script.
        let compat = "/\(ExtensionCompatibility.scriptPath)"
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in walker {
            switch url.lastPathComponent {
            case ExtensionCompatibility.workerName:
                let original = try String(contentsOf: url, encoding: .utf8)
                let loader = original
                    .replacingOccurrences(of: "\"\(compat)\");\n", with: "\"\(compat)\", \"/\(path)\");\n")
                    .replacingOccurrences(of: "import \"\(compat)\";\n", with: "import \"\(compat)\";\nimport \"/\(path)\";\n")
                precondition(loader != original, "The worker loader no longer loads \(compat) the way Probe expects")
                try loader.write(to: url, atomically: true, encoding: .utf8)
            case let name where name.hasSuffix(".html") || name.hasSuffix(".htm"):
                let tag = "<script src=\"\(compat)\"></script>"
                let html = try String(contentsOf: url, encoding: .utf8)
                try html.replacingOccurrences(of: tag, with: tag + "<script src=\"/\(path)\"></script>")
                    .write(to: url, atomically: true, encoding: .utf8)
            default: break
            }
        }
    }

    private static let script: String = {
        guard let url = Bundle.module.url(forResource: "Probe", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { fatalError("Probe.js is missing from the harness bundle") }
        return source.replacingOccurrences(of: "__APPLICATION_ID__", with: applicationID)
    }()
}
