// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
import WebExtensionHarness

/// Where WebKit answers differently from Chrome, checked in WebKit with small extensions that report what they
/// saw over the harness's probe channel (`wek.probe`).
@MainActor
final class ChromeBehaviorTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(component: "ChromeBehaviorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func loaded(manifest: String, files: [String: String]) async throws -> Harness {
        for (path, text) in files.merging(["manifest.json": manifest], uniquingKeysWith: { $1 }) {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let harness = Harness(source: root.path)
        try await harness.prepare()
        try await harness.load()
        return harness
    }

    private func results(_ harness: Harness) -> [String: Any] {
        harness.events.filter { $0["kind"] as? String == "result" }.reduce(into: [:]) { all, event in
            for (key, value) in event where !["kind", "where"].contains(key) { all[key] = value }
        }
    }

    private static let report = "const report = values => chrome.runtime.sendNativeMessage('wek.probe', { kind: 'result', ...values });\n"

    func testMessagesAndPortsWithNoReceiverFailAsInChrome() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},
             "permissions":["tabs"],"host_permissions":["<all_urls>"],
             "content_scripts":[{"matches":["https://example.test/*"],"js":["content.js"]}]}
            """, files: [
                "bg.js": "chrome.runtime.onMessage.addListener(message => (message === 'answer' ? Promise.resolve('yes') : undefined));",
                "content.js": "chrome.runtime.onMessage.addListener((message, sender, reply) => { reply('from content'); });",
                "page.html": "<html><head></head><body><script src=page.js></script></body></html>",
                "page.js": Self.report + """
                    const outcome = promise => promise.then(value => `resolved ${value}`, error => `rejected ${error.message}`);
                    (async () => {
                      const [content] = await chrome.tabs.query({ url: 'https://example.test/*' });
                      const self = await chrome.tabs.getCurrent();
                      report({
                        silent: await outcome(chrome.runtime.sendMessage('silent')),
                        answer: await outcome(chrome.runtime.sendMessage('answer')),
                        content: await outcome(chrome.tabs.sendMessage(content.id, 'hi')),
                        noContent: await outcome(chrome.tabs.sendMessage(self.id, 'hi')),
                        keys: Object.keys(chrome.runtime).includes('sendMessage'),
                      });
                      chrome.runtime.sendMessage('silent', reply => report({ callbackError: String(chrome.runtime.lastError?.message), callbackReply: String(reply) }));
                      const port = chrome.runtime.connect({ name: 'nobody' });
                      port.onDisconnect.addListener(() => report({ port: String(chrome.runtime.lastError?.message) }));
                      const tabPort = chrome.tabs.connect(self.id, { name: 'nobody' });
                      tabPort.onDisconnect.addListener(() => report({ tabPort: String(chrome.runtime.lastError?.message) }));
                    })();
                    """,
            ])
        await harness.open(html: "<title>page</title>", baseURL: URL(string: "https://example.test/")!)
        try await harness.openPage("page.html")
        try await harness.waitForEvents(of: "result", count: 4, within: .seconds(10))
        let results = results(harness)
        XCTAssertEqual(results["silent"] as? String, "resolved undefined", "A receiver that sends no reply answers undefined")
        XCTAssertEqual(results["answer"] as? String, "resolved yes")
        XCTAssertEqual(results["content"] as? String, "resolved from content")
        XCTAssertEqual(results["noContent"] as? String, "rejected Could not establish connection. Receiving end does not exist.")
        XCTAssertEqual(results["keys"] as? Bool, true, "API members are own and enumerable, as in Chrome")
        XCTAssertEqual(results["callbackError"] as? String, "undefined")
        // WebKit prefixes the message of the native call that carries lastError.
        for port in ["port", "tabPort"] {
            XCTAssertEqual(results[port] as? String,
                           "Invalid call to runtime.sendNativeMessage(). Could not establish connection. Receiving end does not exist.")
        }
        // WebKit records each failed connect itself, which the harness counts as Chrome's error.
        XCTAssertEqual((harness.report()["contextErrors"] as? [String])?.map { $0.components(separatedBy: " (").first }, [
            "Error: Invalid call to runtime.connect(). No runtime.onConnect listeners found.",
            "Error: Invalid call to tabs.connect(). No runtime.onConnect listeners found.",
        ])
        XCTAssertEqual(harness.report()["ok"] as? Bool, true)
        try harness.unload()
    }

    func testImportingAMissingScriptKeepsTheStartupTurn() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"}}
            """, files: [
                "bg.js": Self.report + """
                    let starting = true;
                    (async () => { await null; starting = false; })();
                    let failure = '';
                    try { importScripts('/test.js'); } catch (error) { failure = error.name; }
                    report({ failure, starting });
                    """,
            ])
        try await harness.waitForEvents(of: "result", count: 1, within: .seconds(10))
        let results = results(harness)
        XCTAssertEqual(results["failure"] as? String, "NetworkError")
        XCTAssertEqual(results["starting"] as? Bool, true, "Promise jobs wait for the script to finish, as in Chrome")
        XCTAssertEqual(harness.report()["contextErrors"] as? [String], [])
        try harness.unload()
    }

    func testPortMessagesArriveOnceInOrderEvenWhenSentAtConnect() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},
             "permissions":["tabs"],"host_permissions":["<all_urls>"],
             "content_scripts":[{"matches":["https://example.test/*"],"js":["content.js"]}]}
            """, files: [
                "bg.js": Self.report + """
                    const got = {};
                    const ports = {};
                    chrome.runtime.onMessage.addListener(message => {
                      if (message === 'hydrate') ports.hydrated.postMessage('state');
                      if (message?.contentGot) report({ contentGot: message.contentGot });
                    });
                    chrome.runtime.onConnect.addListener(port => {
                      ports[port.name] = port;
                      got[port.name] = [];
                      port.onMessage.addListener(message => got[port.name].push(message));
                      port.onDisconnect.addListener(() => report({ [port.name]: got[port.name].join(' ') + ' | disconnected' }));
                      if (port.name !== 'hydrated') port.postMessage('welcome');
                    });
                    """,
                // An empty extension ID names the extension itself (LastPass connects so).
                "content.js": """
                    const port = chrome.runtime.connect('', { name: 'content' });
                    port.onMessage.addListener(message => chrome.runtime.sendMessage({ contentGot: message }));
                    port.postMessage(1); port.postMessage(2);
                    setTimeout(() => { port.postMessage(3); port.disconnect(); }, 500);
                    """,
                "page.html": "<html><head></head><body><script src=page.js></script></body></html>",
                "page.js": Self.report + """
                    const port = chrome.runtime.connect({ name: 'page' });
                    port.onMessage.addListener(message => report({ pageGot: message }));
                    port.postMessage(1); port.postMessage(2); port.postMessage(3);
                    port.disconnect();
                    // As Proton Pass's popup does: the background answers a message on the port opened just before.
                    const hydrated = chrome.runtime.connect({ name: 'hydrated' });
                    hydrated.onMessage.addListener(message => report({ hydrated: message }));
                    chrome.runtime.sendMessage('hydrate');
                    """,
            ])
        await harness.open(html: "<title>page</title>", baseURL: URL(string: "https://example.test/")!)
        try await harness.openPage("page.html")
        try await harness.waitForEvents(of: "result", count: 4, within: .seconds(10))
        let results = results(harness)
        XCTAssertEqual(results["hydrated"] as? String, "state", "A port is open before the next message is sent, as in Chrome")
        XCTAssertEqual(results["content"] as? String, "1 2 3 | disconnected", "WebKit delivers messages sent before onConnect ran twice")
        XCTAssertEqual(results["page"] as? String, "1 2 3 | disconnected", "Messages sent before disconnect() arrive, as in Chrome")
        XCTAssertNil(results["pageGot"], "A port that disconnected gets no more messages")
        let contentGot = harness.events.compactMap { $0["contentGot"] }.map { String(describing: $0) }
        XCTAssertEqual(contentGot, ["welcome"], "The kit's acknowledgement never reaches the extension")
        try harness.unload()
    }

    func testPortsThatFailSetLastError() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},"permissions":["nativeMessaging"]}
            """, files: [
                "bg.js": Self.report + """
                    const port = chrome.runtime.connectNative('com.example.missing');
                    port.onDisconnect.addListener(() => report({ native: String(chrome.runtime.lastError?.message) }));
                    """,
            ])
        try await harness.waitForEvents(of: "result", count: 1, within: .seconds(10))
        // WebKit prefixes the message of the native call that carries lastError.
        XCTAssertEqual(results(harness)["native"] as? String,
                       "Invalid call to runtime.sendNativeMessage(). Specified native messaging host not found.")
        try harness.unload()
    }

    func testEnabledRulesetsUpdateAsASet() async throws {
        let rule = #"[{"id":1,"priority":1,"action":{"type":"block"},"condition":{"urlFilter":"||ads.example.test"}}]"#
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},
             "permissions":["declarativeNetRequest"],
             "declarative_net_request":{"rule_resources":[{"id":"a","enabled":true,"path":"a.json"},{"id":"b","enabled":false,"path":"b.json"}]}}
            """, files: [
                "a.json": rule,
                "b.json": rule,
                "bg.js": Self.report + """
                    const dnr = chrome.declarativeNetRequest;
                    const outcome = promise => promise.then(() => 'ok', error => error.message);
                    (async () => {
                      const offAgain = await outcome(dnr.updateEnabledRulesets({ disableRulesetIds: ['b'] }));
                      const onAgain = await outcome(dnr.updateEnabledRulesets({ enableRulesetIds: ['a'] }));
                      const allOff = await outcome(dnr.updateEnabledRulesets({ disableRulesetIds: ['a', 'b'] }));
                      const unknown = await outcome(dnr.updateEnabledRulesets({ disableRulesetIds: ['nope'] }));
                      report({ offAgain, onAgain, allOff, unknown, enabled: (await dnr.getEnabledRulesets()).join() });
                    })();
                    """,
            ])
        try await harness.waitForEvents(of: "result", count: 1, within: .seconds(20))
        let results = results(harness)
        XCTAssertEqual(results["offAgain"] as? String, "ok", "Disabling a ruleset that is off changes nothing")
        XCTAssertEqual(results["onAgain"] as? String, "ok")
        XCTAssertEqual(results["allOff"] as? String, "ok")
        XCTAssertNotEqual(results["unknown"] as? String, "ok", "Unknown ruleset IDs are rejected, as in Chrome")
        XCTAssertEqual(results["enabled"] as? String, "")
        try harness.unload()
    }

    func testIdleCallbacksWorkInEveryWorldAWindowHas() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},
             "permissions":["scripting"],"host_permissions":["https://example.test/*"],
             "content_scripts":[{"matches":["https://example.test/*"],"js":["main.js"],"world":"MAIN"},
                                {"matches":["https://example.test/*"],"js":["content.js"]}]}
            """, files: [
                "main.js": "requestIdleCallback(() => { document.documentElement.dataset.manifest = 'ran'; });",
                "main-file.js": "requestIdleCallback(() => { document.documentElement.dataset.file = 'ran'; });",
                "content.js": """
                    requestIdleCallback(deadline => chrome.runtime.sendMessage({ content: `${deadline.didTimeout} ${deadline.timeRemaining() > 0}` }));
                    """,
                "bg.js": Self.report + """
                    report({ worker: typeof requestIdleCallback });
                    // A cancelled callback never runs; the next one gets a deadline.
                    const idle = () => new Promise(resolve => {
                      cancelIdleCallback(requestIdleCallback(() => resolve('cancelled callback ran')));
                      requestIdleCallback(deadline => resolve(`${deadline.didTimeout} ${deadline.timeRemaining() > 0}`), { timeout: 1000 });
                    });
                    const dataset = () => new Promise(resolve => setTimeout(() => resolve(JSON.stringify(document.documentElement.dataset)), 100));
                    chrome.runtime.onMessage.addListener((message, sender) => {
                      if (!message?.content) return;
                      const target = { tabId: sender.tab.id };
                      (async () => {
                        const [main] = await chrome.scripting.executeScript({ target, world: 'MAIN', func: idle });
                        const [isolated] = await chrome.scripting.executeScript({ target, func: idle });
                        await chrome.scripting.executeScript({ target, world: 'MAIN', files: ['main-file.js'] });
                        const [ran] = await chrome.scripting.executeScript({ target, world: 'MAIN', func: dataset });
                        report({ content: message.content, main: main.result, isolated: isolated.result, ran: ran.result });
                      })();
                    });
                    """,
            ])
        await harness.open(html: "<title>page</title>", baseURL: URL(string: "https://example.test/")!)
        try await harness.waitForEvents(of: "result", count: 2, within: .seconds(10))
        let results = results(harness)
        XCTAssertEqual(results["worker"] as? String, "undefined", "Workers have no idle callbacks, as in Chrome")
        XCTAssertEqual(results["content"] as? String, "false true", "Manifest content script")
        XCTAssertEqual(results["isolated"] as? String, "false true", "Function injected into the isolated world")
        XCTAssertEqual(results["main"] as? String, "false true", "Function injected into the page's world")
        XCTAssertEqual(results["ran"] as? String, #"{"manifest":"ran","file":"ran"}"#,
                       "Manifest and injected files in the page's world")
        XCTAssertEqual(harness.report()["contextErrors"] as? [String], [])
        try harness.unload()
    }

    func testSchedulerRunsTasksByPriorityAsInChrome() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"}}
            """, files: [
                "bg.js": Self.report + """
                    (async () => {
                      const order = [];
                      const log = name => () => { order.push(name); return name; };
                      const controller = new TaskController({ priority: 'background' });
                      const aborted = new AbortController();
                      const tasks = [
                        scheduler.postTask(log('background'), { priority: 'background' }),
                        scheduler.postTask(log('raised'), { signal: controller.signal }),
                        scheduler.postTask(log('visible 1')),
                        scheduler.postTask(log('blocking'), { priority: 'user-blocking' }),
                        scheduler.postTask(log('visible 2'), { priority: 'user-visible' }),
                        scheduler.postTask(log('delayed'), { delay: 30, priority: 'user-blocking' }),
                        scheduler.postTask(log('aborted'), { signal: aborted.signal }).catch(error => `rejected ${error.name}`),
                      ];
                      let change = '';
                      controller.signal.onprioritychange = event => { change = `${event.previousPriority} > ${controller.signal.priority}`; };
                      controller.setPriority('user-blocking');
                      aborted.abort();
                      const yielded = scheduler.yield().then(() => order.push('yield'));
                      const results = await Promise.all(tasks);
                      await yielded;
                      const invalid = await scheduler.postTask(() => {}, { priority: 'soon' }).catch(error => error.name);
                      report({
                        order: order.join(', '), aborted: results[6], change, invalid,
                        taskSignal: controller.signal instanceof TaskSignal, value: results[3],
                      });
                    })();
                    """,
            ])
        try await harness.waitForEvents(of: "result", count: 1, within: .seconds(10))
        let results = results(harness)
        XCTAssertEqual(results["order"] as? String,
                       "raised, blocking, yield, visible 1, visible 2, background, delayed",
                       "Highest priority first; within one, the order tasks were posted, even when a signal raised one later; a yield ahead of its priority's tasks; a delay after it")
        XCTAssertEqual(results["aborted"] as? String, "rejected AbortError")
        XCTAssertEqual(results["change"] as? String, "background > user-blocking")
        XCTAssertEqual(results["invalid"] as? String, "TypeError")
        XCTAssertEqual(results["taskSignal"] as? Bool, true)
        XCTAssertEqual(results["value"] as? String, "blocking", "postTask resolves with what the callback returns")
        XCTAssertEqual(harness.report()["contextErrors"] as? [String], [])
        try harness.unload()
    }

    func testEyeDropperFollowsChromesRulesInExtensionPages() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"}}
            """, files: [
                "bg.js": "",
                "page.html": "<html><head></head><body><script src=page.js></script></body></html>",
                "page.js": Self.report + """
                    (async () => {
                      const outcome = promise => promise.then(() => 'opened', error => `${error.name}: ${error.message}`);
                      const name = promise => promise.then(() => 'opened', error => error.name);
                      const aborted = AbortSignal.abort();
                      report({
                        type: typeof EyeDropper,
                        // Never opens the sampler: a page load is no user gesture, and an aborted signal stops first.
                        gesture: await outcome(new EyeDropper().open()),
                        aborted: await name(new EyeDropper().open({ signal: aborted })),
                      });
                    })();
                    """,
            ])
        try await harness.openPage("page.html")
        try await harness.waitForEvents(of: "result", count: 1, within: .seconds(10))
        let results = results(harness)
        XCTAssertEqual(results["type"] as? String, "function")
        XCTAssertEqual(results["gesture"] as? String,
                       "NotAllowedError: Failed to execute 'open' on 'EyeDropper': EyeDropper::open() requires user gesture.")
        XCTAssertEqual(results["aborted"] as? String, "AbortError", "Rejects with the signal's reason")
        try harness.unload()
    }

    func testConsoleErrorsWarningsAndRejectionsReachTheBrowserOnce() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"}}
            """, files: [
                "bg.js": """
                    console.error('background', { code: 1 });
                    console.error('background', { code: 1 });
                    Promise.reject(new TypeError('nobody caught this'));
                    console.warn('[Hydration] Error occured', new Error('no state'));
                    """,
                "page.html": "<html><head></head><body><script src=page.js></script></body></html>",
                "page.js": "setTimeout(() => { throw new RangeError('thrown in a page'); });",
            ])
        try await harness.openPage("page.html")
        try await harness.waitForEvents(of: "error", count: 2, within: .seconds(10))
        try await harness.waitForEvents(of: "rejection", count: 1, within: .seconds(10))
        try await harness.waitForEvents(of: "warning", count: 1, within: .seconds(10))
        let reports = harness.events.filter { ["error", "rejection", "warning"].contains($0["kind"] as? String) }
            .map { "\($0["kind"] ?? "") \($0["where"] ?? ""): \(String(describing: $0["message"] ?? "").prefix { $0 != "\n" })" }
        XCTAssertEqual(Set(reports), [
            #"error background: background {"code":1}"#,
            "rejection background: TypeError: nobody caught this",
            "error /page.html: RangeError: thrown in a page",
            "warning background: [Hydration] Error occured Error: no state",
        ])
        XCTAssertEqual(reports.count, 4, "A repeated message is reported once")
        try harness.unload()
    }

    func testHostEventsReachListeners() async throws {
        let harness = try await loaded(manifest: """
            {"manifest_version":3,"name":"A","description":"d","version":"1","background":{"service_worker":"bg.js"},"permissions":["notifications"]}
            """, files: [
                "bg.js": Self.report + """
                    chrome.notifications.onClicked.addListener(id => report({ clicked: id }));
                    report({ listening: true });
                    """,
            ])
        try await harness.waitForEvents(of: "result", count: 1, within: .seconds(10))
        let context = try XCTUnwrap(harness.context)
        harness.support.bridge.send("notifications.onClicked", arguments: ["n1"], to: context)
        try await harness.waitForEvents(of: "result", count: 2, within: .seconds(10))
        XCTAssertEqual(results(harness)["clicked"] as? String, "n1")
        try harness.unload()
    }
}
