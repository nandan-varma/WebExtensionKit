// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebExtensionKit
import WebKit

/// `wek`: loads real extensions in WebKit, the way a browser using WebExtensionKit does, and reports what fails.
let usage = """
    usage: wek check <store ID | folder | .zip> [--page <path>] [--seconds <n>]

    Downloads (for a store ID), unpacks and patches the extension, grants everything it asks for, loads it
    after WebKit's 5-second launch window so it gets runtime.onInstalled, and prints a JSON report of what
    its background (and --page, such as popup.html) threw, rejected or logged as an error.
    """

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.first == "check", arguments.count >= 2 else {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(arguments.first == "--help" ? 0 : 64)
}
let source = arguments[1]
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        let report = try await Check(source: source, page: option("--page"),
                                     seconds: option("--seconds").flatMap(Double.init) ?? 8).run()
        print(report)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("wek: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
app.run()
