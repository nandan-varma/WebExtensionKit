// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebExtensionKit

/// The script `wek` adds after WebExtensionKit's own, so it sees the extension exactly as a browser would.
/// It forwards uncaught errors, unhandled rejections, console errors and warnings, and runtime.onInstalled to
/// the harness over native messaging.
enum Probe {
    static let applicationID = "wek.probe"
    static let path = "\(ExtensionCompatibility.folder)/probe.js"

    static func install(in root: URL) throws {
        let manifestURL = root.appending(component: "manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL), options: .json5Allowed)
            as? [String: Any] else { return }
        manifest["permissions"] = ((manifest["permissions"] as? [String]) ?? []) + ["nativeMessaging"]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: manifestURL)
        try Data(script.utf8).write(to: root.appending(path: path))

        // After WebExtensionKit's scripts in the worker loader, the background scripts and every page.
        let compat = "/\(ExtensionCompatibility.scriptPath)"
        let files = FileManager.default
        guard let walker = files.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in walker {
            switch url.lastPathComponent {
            case ExtensionCompatibility.workerName:
                var loader = try String(contentsOf: url, encoding: .utf8)
                loader = loader.replacingOccurrences(of: "\"\(compat)\", ", with: "\"\(compat)\", \"/\(path)\", ")
                    .replacingOccurrences(of: "import \"\(compat)\";\n", with: "import \"\(compat)\";\nimport \"/\(path)\";\n")
                try loader.write(to: url, atomically: true, encoding: .utf8)
            case let name where name.hasSuffix(".html") || name.hasSuffix(".htm"):
                let html = try String(contentsOf: url, encoding: .utf8)
                let tag = "<script src=\"\(compat)\"></script>"
                try html.replacingOccurrences(of: tag, with: tag + "<script src=\"/\(path)\"></script>")
                    .write(to: url, atomically: true, encoding: .utf8)
            default: break
            }
        }
        if var updated = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any],
           var background = updated["background"] as? [String: Any], var scripts = background["scripts"] as? [String],
           let index = scripts.firstIndex(of: ExtensionCompatibility.scriptPath) {
            scripts.insert(path, at: index + 1)
            background["scripts"] = scripts
            updated["background"] = background
            try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: manifestURL)
        }
    }

    private static let script = """
        (() => {
          const api = globalThis.chrome;
          const where = typeof document === 'undefined' ? 'background' : location.pathname;
          const text = value => String(value?.stack || value?.message || value).slice(0, 1500);
          const send = event => api.runtime.sendNativeMessage('\(applicationID)', { where, ...event }).catch(() => {});
          addEventListener('error', event => send({ kind: 'error', message: text(event.error ?? event.message) }));
          addEventListener('unhandledrejection', event => send({ kind: 'rejection', message: text(event.reason) }));
          for (const level of ['error', 'warn']) {
            const original = console[level].bind(console);
            console[level] = (...values) => { send({ kind: level, message: values.map(text).join(' ') }); original(...values); };
          }
          if (where === 'background') {
            api.runtime.onInstalled.addListener(details => send({ kind: 'installed', reason: details.reason }));
            api.tabs?.create && (() => {
              const create = api.tabs.create.bind(api.tabs);
              api.tabs.create = (properties, ...rest) => { send({ kind: 'tabsCreate', url: properties?.url ?? '' }); return create(properties, ...rest); };
            })();
          }
        })();
        """
}
