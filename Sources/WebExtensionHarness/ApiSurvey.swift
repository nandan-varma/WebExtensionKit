// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The survey extension behind `wek apis`: one extension that asks for every permission Chrome has, and reports
/// from its background, a page and a content script which of Chrome's API members exist and what harmless calls
/// answer. The member list comes from `ChromeAPIs.json`, made by `Scripts/chrome-apis.py`.
public enum ApiSurvey {
    public static let contexts = ["background", "/popup.html", "content"]

    /// Writes the survey extension into the empty folder `root`.
    public static func write(to root: URL) throws {
        let list = try chromeAPIs()
        let permissions = Set(list.values.compactMap { $0["permission"] as? String }).sorted()
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "wek API survey", "version": "1", "description": "Reports which Chrome APIs exist.",
            "permissions": permissions, "host_permissions": ["<all_urls>"],
            "background": ["service_worker": "background.js"],
            "action": ["default_popup": "popup.html"],
            "options_ui": ["page": "popup.html"],
            "side_panel": ["default_path": "popup.html"],
            "content_scripts": [["matches": ["<all_urls>"], "js": ["survey.js"], "run_at": "document_end"]],
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
            .write(to: root.appending(component: "manifest.json"))
        try Data("importScripts('/survey.js');\n".utf8).write(to: root.appending(component: "background.js"))
        try Data("<!doctype html><html><head><meta charset=\"utf-8\"></head><body><script src=\"/survey.js\"></script></body></html>\n".utf8)
            .write(to: root.appending(component: "popup.html"))
        let trimmed = try JSONSerialization.data(withJSONObject: list, options: [.sortedKeys])
        try Data(survey.replacingOccurrences(of: "__CHROME_APIS__", with: String(decoding: trimmed, as: UTF8.self)).utf8)
            .write(to: root.appending(component: "survey.js"))
    }

    /// Chrome's namespaces that an extension can use on a Mac, with their members.
    static func chromeAPIs() throws -> [String: [String: Any]] {
        guard let url = Bundle.module.url(forResource: "ChromeAPIs", withExtension: "json"),
              let all = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String: Any]] else {
            fatalError("ChromeAPIs.json is missing from the harness bundle")
        }
        return all.filter { name, entry in
            entry["onMac"] as? Bool == true && !legacy.contains(name)
                && ["functions", "events", "properties"].contains { !((entry[$0] as? [String]) ?? []).isEmpty }
        }
    }

    /// Manifest version 2 only, or Chrome apps: not what a Manifest 3 extension is measured against.
    private static let legacy: Set<String> = ["browserAction", "pageAction", "app", "declarativeWebRequest", "mimeHandler", "crossOriginIsolation"]

    private static let survey: String = {
        guard let url = Bundle.module.url(forResource: "ApiSurvey", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { fatalError("ApiSurvey.js is missing from the harness bundle") }
        return source
    }()

    /// A table of what each context lacks and what its calls answered, from the harness events.
    public static func table(from events: [[String: Any]]) -> String {
        var byContext: [String: (surface: [String: Any], calls: [String: String])] = [:]
        for event in events where event["kind"] as? String == "apis" {
            let place = (event["where"] as? String) ?? ""
            let context = place.hasPrefix("content") ? "content" : place
            byContext[context] = (event["surface"] as? [String: Any] ?? [:], event["calls"] as? [String: String] ?? [:])
        }
        func column(_ rows: [[String]]) -> String {
            let rows = rows.map { $0.map { String($0.prefix(70)) } }
            let widths = (0..<(rows.first?.count ?? 0)).map { index in rows.map { $0[index].count }.max() ?? 0 }
            return rows.map { row in zip(row, widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) }.joined(separator: "  ") }
                .joined(separator: "\n")
        }
        let present = contexts.filter { byContext[$0] != nil }
        var out = "Contexts that reported: \(present.joined(separator: ", ")) (missing: \(contexts.filter { byContext[$0] == nil }.joined(separator: ", ")))\n\n"
        out += "MISSING MEMBERS (empty = everything Chrome has is there)\n"
        let namespaces = Set(byContext.values.flatMap { $0.surface.keys }).sorted()
        out += column([["namespace"] + present] + namespaces.map { name in
            [name] + present.map { context in
                switch byContext[context]?.surface[name] {
                case nil: "ok"
                case let text as String: text
                case let members as [String]: "\(members.count): \(members.prefix(6).joined(separator: ", "))\(members.count > 6 ? ", …" : "")"
                default: "?"
                }
            }
        })
        out += "\n\nCALLS\n"
        let calls = Set(byContext.values.flatMap { $0.calls.keys }).sorted()
        out += column([["call"] + present] + calls.map { call in
            [call] + present.map { byContext[$0]?.calls[call] ?? "-" }
        })
        return out
    }
}
