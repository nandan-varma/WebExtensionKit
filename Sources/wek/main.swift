// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebExtensionHarness

/// `wek`: loads real extensions in WebKit, the way a browser using WebExtensionKit does, and reports what fails.
let usage = """
    usage: wek check <store ID | folder | .zip> [--url <page>]... [--page <path>] [--popup] [--options] [--seconds <n>]

    Downloads (for a store ID), unpacks and patches the extension, grants everything it asks for, loads it after
    WebKit's 5-second launch window so it gets runtime.onInstalled, and prints a JSON report of what it threw,
    rejected or logged as an error. It opens a sample sign-in page so content scripts do their work; --url opens
    real pages instead. --page opens one of the extension's own pages (popup.html) in a tab, --popup clicks its
    toolbar button (a popup that shows nothing fails) and --options opens its options page.

    usage: wek top [<name or ID>] [--seconds <n>] [--json]

    Runs check, with the sample page and the popup open, over a fixed list of popular store extensions and prints
    which pass and the first error of each that doesn't.

    usage: wek apis [--json]

    Loads a survey extension that asks for every permission and reports, from its background, a page and a
    content script, which of Chrome's API members exist and what a set of harmless calls answer.
    """

let arguments = Array(CommandLine.arguments.dropFirst())
func values(_ name: String) -> [String] {
    arguments.indices.filter { arguments[$0] == name && arguments.indices.contains($0 + 1) }.map { arguments[$0 + 1] }
}
func fail(_ message: String, status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}
func print(json: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: data, as: UTF8.self))
}

guard let command = arguments.first, command == "apis" || command == "top" || (command == "check" && arguments.count >= 2) else {
    fail(usage, status: arguments.first == "--help" ? 0 : 64)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        if command == "top" {
            let outcomes = await Top(only: arguments.dropFirst().first.flatMap { $0.hasPrefix("--") ? nil : $0 },
                                     seconds: values("--seconds").first.flatMap(Double.init) ?? 8).run()
            if arguments.contains("--json") {
                try print(json: ["extensions": outcomes.map { try JSONSerialization.jsonObject(with: $0.report) }])
            } else {
                print(Top.table(outcomes))
            }
            exit(outcomes.allSatisfy(\.ok) ? 0 : 1)
        }
        if command == "apis" {
            let survey = try await Apis().run()
            if arguments.contains("--json") { try print(json: survey.report) } else { print(survey.table) }
            exit(0)
        }
        let check = Check(source: arguments[1], urls: values("--url").compactMap(URL.init(string:)), page: values("--page").first,
                          popup: arguments.contains("--popup"), options: arguments.contains("--options"),
                          seconds: values("--seconds").first.flatMap(Double.init) ?? 8)
        try print(json: await check.run())
        exit(0)
    } catch {
        fail("wek: \(error.localizedDescription)", status: 1)
    }
}
app.run()
