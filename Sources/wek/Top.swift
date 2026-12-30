// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebExtensionHarness

/// `wek top`: runs `check` over the popular extensions and summarizes. Extensions run together, so the
/// controllers share WebKit's launch window and the whole list takes about as long as one extension.
@MainActor
struct Top {
    struct Outcome: Sendable {
        let entry: TopExtensions.Entry
        let ok: Bool
        let firstError: String
        let consoleNotes: Int
        /// The full report as JSON.
        let report: Data
    }

    var only: String?
    var seconds = 8.0

    func run() async -> [Outcome] {
        let entries = TopExtensions.all.filter { only == nil || $0.id == only || $0.name.localizedCaseInsensitiveContains(only!) }
        let seconds = seconds
        let running = entries.map { entry in Task { await Self.check(entry, seconds: seconds) } }
        var outcomes: [Outcome] = []
        for task in running { outcomes.append(await task.value) }
        return outcomes
    }

    private static func check(_ entry: TopExtensions.Entry, seconds: Double) async -> Outcome {
        let harness = Harness(source: entry.id)
        harness.expected = entry.expect ?? []
        var report: [String: Any]
        do {
            try await harness.prepare()
            try await harness.load()
            await harness.openSamplePage()
            if harness.hasPopup { try harness.openPopup() }
            try await Task.sleep(for: .seconds(seconds))
            try await harness.inspectPopup()
            report = harness.report()
        } catch {
            report = ["id": entry.id, "name": entry.name, "ok": false, "firstError": error.localizedDescription]
        }
        do {
            try harness.unload()
        } catch {
            report["ok"] = false
            report["firstError"] = "Unloading failed: \(error.localizedDescription)"
        }
        let events = report["events"] as? [[String: Any]] ?? []
        let data = (try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return Outcome(entry: entry, ok: report["ok"] as? Bool == true, firstError: report["firstError"] as? String ?? "",
                       consoleNotes: events.filter { ["error", "rejection"].contains($0["kind"] as? String) }.count, report: data)
    }

    static func table(_ outcomes: [Outcome]) -> String {
        let width = outcomes.map(\.entry.name.count).max() ?? 0
        let rows = outcomes.map { outcome in
            "\(outcome.ok ? "pass" : "FAIL")  \(outcome.entry.name.padding(toLength: width, withPad: " ", startingAt: 0))  "
                + "\(outcome.consoleNotes) console  \(String(outcome.firstError.replacingOccurrences(of: "\n", with: " ").prefix(150)))"
        }
        return (rows + ["", "\(outcomes.filter(\.ok).count) of \(outcomes.count) pass"]).joined(separator: "\n")
    }
}
