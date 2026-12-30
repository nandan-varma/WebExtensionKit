// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Which of Chrome's web platform features (`WebPlatform.json`) extension code finds missing in each world it runs in,
/// after WebExtensionKit's patch: the background service worker, an extension page, a content script and the page's
/// own world. Every missing feature should be added by the web platform layer or listed as a limitation.
@MainActor
public enum WebPlatformSurvey {
    public static let contexts = ["background", "page", "content", "page world"]

    public struct List: Decodable, Sendable {
        public let everywhere: [String]
        public let windows: [String]
        /// Features WebKit lacks that WebExtensionKit doesn't add, with why.
        public let limitations: [String: String]
    }

    public static let list: List = {
        guard let url = Bundle.module.url(forResource: "WebPlatform", withExtension: "json"),
              let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode(List.self, from: data) else {
            fatalError("WebPlatform.json is missing from the harness bundle or malformed")
        }
        return list
    }()

    /// Loads the survey extension in `browser` and returns, for each context, the features it found missing.
    public static func run(in browser: HarnessBrowser = HarnessBrowser()) async throws -> [String: [String]] {
        let folder = FileManager.default.temporaryDirectory.appending(component: "wek-platform-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(to: folder)
        let harness = Harness(source: folder.path, browser: browser)
        try await harness.prepare()
        try await harness.load()
        await harness.openSamplePage()
        try await harness.openPage("page.html")
        try await harness.waitForEvents(of: "webPlatform", count: contexts.count, within: .seconds(20))
        try harness.unload()
        return harness.events.filter { $0["kind"] as? String == "webPlatform" }.reduce(into: [:]) { result, event in
            if let context = event["context"] as? String { result[context] = (event["missing"] as? [String] ?? []).sorted() }
        }
    }

    /// Missing features that are neither added nor listed as limitations, by context.
    public static func unexplained(in missing: [String: [String]]) -> [String: [String]] {
        missing.mapValues { $0.filter { list.limitations[$0] == nil } }.filter { !$0.value.isEmpty }
    }

    /// Limitations no context found missing any more, which the list should drop.
    public static func stale(in missing: [String: [String]]) -> [String] {
        let found = Set(missing.values.joined())
        return list.limitations.keys.filter { !found.contains($0) }.sorted()
    }

    public static func table(_ missing: [String: [String]]) -> String {
        let features = Set(missing.values.joined()).sorted()
        guard !features.isEmpty else { return "Every web platform feature on the list is there in every context." }
        let width = features.map(\.count).max() ?? 0
        let header = "feature".padding(toLength: width, withPad: " ", startingAt: 0) + "  "
            + contexts.map { $0.padding(toLength: 11, withPad: " ", startingAt: 0) }.joined() + "why"
        let rows = features.map { feature in
            feature.padding(toLength: width, withPad: " ", startingAt: 0) + "  "
                + contexts.map { (missing[$0]?.contains(feature) == true ? "missing" : "-").padding(toLength: 11, withPad: " ", startingAt: 0) }.joined()
                + (list.limitations[feature] ?? "UNEXPLAINED")
        }
        return ([header] + rows).joined(separator: "\n")
    }

    // MARK: The survey extension

    private static func write(to root: URL) throws {
        let encoder = JSONEncoder()
        let everywhere = String(decoding: try encoder.encode(list.everywhere), as: UTF8.self)
        let windows = String(decoding: try encoder.encode(list.everywhere + list.windows), as: UTF8.self)
        let missing = """
            const missing = paths => paths.filter(path => {
              let value = globalThis;
              for (const key of path.split('.')) { try { value = value?.[key]; } catch { return true; } }
              return value === undefined || value === null;
            });

            """
        let report = missing + """
            const report = values => chrome.runtime.sendNativeMessage('\(Probe.applicationID)', { kind: 'webPlatform', ...values });

            """
        let files: [String: String] = [
            "manifest.json": """
                {"manifest_version":3,"name":"wek web platform survey","version":"1","description":"Reports missing web features.",
                 "background":{"service_worker":"background.js"},"host_permissions":["https://*/*"],
                 "content_scripts":[{"matches":["https://*/*"],"js":["page-world.js"],"world":"MAIN","run_at":"document_end"},
                                    {"matches":["https://*/*"],"js":["content.js"],"run_at":"document_end"}]}
                """,
            "background.js": report + """
                report({ context: 'background', missing: missing(\(everywhere)) });
                chrome.runtime.onMessage.addListener(message => { if (message?.webPlatform) report(message.webPlatform); });
                """,
            "page.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body><script src=\"page.js\"></script></body></html>",
            "page.js": report + "report({ context: 'page', missing: missing(\(windows)) });",
            // The page's world can't reach the extension, so it leaves its answer in the DOM for the content script.
            "page-world.js": missing + """
                document.documentElement.dataset.wekPageWorld = JSON.stringify(missing(\(windows)));
                """,
            "content.js": missing + """
                const send = values => chrome.runtime.sendMessage({ webPlatform: values });
                send({ context: 'content', missing: missing(\(windows)) });
                const relay = () => {
                  const pageWorld = document.documentElement.dataset.wekPageWorld;
                  if (pageWorld === undefined) return setTimeout(relay, 50);
                  send({ context: 'page world', missing: JSON.parse(pageWorld) });
                };
                relay();
                """,
        ]
        for (path, text) in files { try Data(text.utf8).write(to: root.appending(component: path)) }
    }
}
