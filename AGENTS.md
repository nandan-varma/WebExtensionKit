# WebExtensionKit

- Track work in GitHub issues and PRs: open an issue for anything left to do, reference it in commits and PRs, and read the open issues before starting. They're the project's memory between sessions.
- Swift package. Build and test with `swift build` and `swift test`. `swift run wek` is the harness that loads real extensions in WebKit and reports what fails.
- Scope: what any WebKit browser needs to run Chrome and Safari extensions. Windows, tabs, prompts, storage and UI belong to the host app and reach the package through protocols.
- WebKit first: never replace what `WKWebExtension` provides, except to wrap a function whose answer differs from Chrome's documented one. Add a fix only for a failure you can reproduce, and add a test or a `wek` check that fails without it.
- Every source file starts with the MPL-2.0 header.
- Where things live:
  - `ExtensionSupport`: the one object a browser uses. Its delegate sits in front of the browser's and owns native messaging.
  - `ExtensionCompatibility` patches a copy of each extension. `ManifestFixes` changes the manifest. `CompatibilityScripts` builds `main-world.js` (the web platform layer, for extension scripts in the page's own world), `globals.js` (every content script) and `chrome.js` (background and pages) from the modules in `Resources/Chrome`, in the order it lists. Web platform modules stand alone, since `main-world.js` has no `core.js`. Each module covers one difference from Chrome and starts by saying which; helpers live once, in `core.js`.
  - `ExtensionHostBridge` (+`System`, `Browser`, `Tabs`, `Diagnostics`) answers the scripts' calls over native messaging (`wek.host`), itself or through the browser's `ExtensionHost`. Its state is per context.
- Put a fix in the smallest layer that can hold it: a manifest problem in `ManifestFixes`, a JavaScript difference in its module, macOS work in the bridge, browser UI in `ExtensionHost`, a missing web feature in the web platform layer. Never special-case one extension; fix the behavior it depends on.
- Every web feature Chrome has (`WebPlatform.json`) is added or listed as a limitation with its reason; `WebPlatformTests` enforces it in every world. Add a feature to the list when an extension needs one.
- Errors Chrome raises too (a message nobody receives, a native host that isn't installed) are `Harness.chromeErrors`, not failures.
- `wek` commands (all print what failed, never fix it):
  - `wek check <store ID | folder | .zip> [--url <page>] [--page <path>] [--popup] [--options]`: loads one extension into a harness browser (window, tabs, popup, prompts) with the sample sign-in page open (or `--url` pages) and prints a JSON report. A popup that shows nothing fails.
  - Code behind a sign-in (a password manager's autofill) doesn't run in the harness; the web platform survey covers what it needs.
  - `wek top [name]`: runs `check` over `TopExtensions.json` (popular store extensions) together and prints pass or fail with the first error. Run it after every change to the compatibility scripts.
  - `wek apis`: loads survey extensions and prints which of Chrome's API members and web features each context lacks and what harmless calls answer. The member list is `ChromeAPIs.json`, made by `Scripts/chrome-apis.py` from Google's `chrome-types`.
- The loop for an extension that fails:
  1. Reproduce it with `swift run wek check <store ID or folder>`.
  2. Find the cause in WebKit's source or the extension's code.
  3. Fix it in the smallest layer that can.
  4. Add the check, then run `swift test`.
- WebKit facts the package relies on:
  - Contexts loaded in a controller's first 5 seconds get `runtime.onStartup` instead of `runtime.onInstalled`.
  - WebKit has no `requestIdleCallback`, `scheduler` or `EyeDropper` (`idle-callbacks.js`, `scheduler.js`, `eye-dropper.js`), and before macOS 27 no `ReadableStream.from` (`readable-stream-from.js`). `WebPlatformTests` lists the rest. CI runs an older macOS than development Macs, so it catches features only newer WebKit has; a module that fills one in needs a test that removes WebKit's own first.
  - WebKit records a `console.error` as a context error located at its caller, which is `diagnostics.js`'s wrapper (`_wek/chrome.js`); the extension's own frame is in the diagnostic's stack.
  - WebKit loads an action popup and runs its script before asking the browser to present it, and asking `Action.popupWebView` after the popup closed makes a new web view.
  - An extension's service worker never sees `fetch` events for the extension's own URLs, so a resource it serves itself (Proton Pass's `/api-proxy/` logos) is "not found".
  - WebKit can collect a namespace object nobody holds, which drops anything added to it.
  - WebKit delivers events to whatever `globalThis.browser` or `globalThis.chrome` holds when the event fires, so `pin.js` pins both names.
  - WebKit routes `runtime.sendMessage(id, …)` and `externally_connectable` messages by the context's `uniqueIdentifier`.
  - `tabs.getCurrent()` in a popup returns the tab the popup opened over; Chrome returns undefined. `corrections.js` wraps it.
  - `runtime.lastError` and `runtime.connectNative` are static binding properties: assigning, `defineProperty` and `delete` report success and change nothing. Other members are own non-writable properties, which only `defineProperty` replaces (`define` in `core.js`). A callback gets `lastError` by running as the callback of a native call that fails (`withLastError`), so the message gains WebKit's "Invalid call to runtime.sendNativeMessage(). " prefix.
  - API members live on prototypes, not as own enumerable properties (`members.js`).
  - `runtime.sendMessage` and `tabs.sendMessage` resolve undefined when nothing listens (`messaging.js`).
  - A port where nothing listens disconnects with "No runtime.onConnect listeners found." and WebKit records the failed `connect` as a context error, which no script can prevent (Chrome logs only an unchecked `lastError`).
  - A message posted on a port before the receiver's `onConnect` ran arrives twice, and a `disconnect()` before then drops it. Ports must still open synchronously: Chrome delivers `onConnect` before any message the opener sends next, and extensions rely on it (Proton Pass's popup gets its vault over a port opened just before it asks). `messaging.js` numbers messages until the receiver acknowledges the port.
  - An extension's `.wasm` is served without the `application/wasm` type, so `WebAssembly.instantiateStreaming` fails and extensions fall back to `instantiate`.
  - A port says why it closed in `port.error` and never sets `lastError` (`ports.js`, on the prototype all events share).
  - A classic service worker runs queued promise jobs inside `importScripts`; the worker loader keeps missing files from reaching it.
  - Late event listeners in a non-persistent background work; WebKit never throws for them.
  - `WKWebExtension.MatchPattern` rejects ports, `ws://`, `wss://` and `chrome-extension://` patterns, and a manifest entry with one is dropped whole (`ManifestFixes`).
  - `tabs.sendMessage` throws when its options give both `frameId` and `documentId`; Chrome goes by the document.
  - While WebKit compiles the rulesets a context starts with, an `updateEnabledRulesets` that leaves none enabled fails with a bare "Failed to apply rules.", and disabling a ruleset that is already off fails with "exceeds the limit" (`declarative-net-request.js`).
  - A web request filter with an unknown resource type (`webtransport`, `webbundle`) is rejected whole.
  - WebKit uses its own native messaging for Safari web extensions only while the controller's delegate doesn't implement it, so a controller with one can't also give Chrome extensions the bridge.
  - WebKit serves extension `.wasm` files without `application/wasm`, so `WebAssembly.instantiateStreaming` falls back to the slower path.
  - The store offers installs to Chrome versions before 142.0.7430 by user agent alone.
  - A content script's uncaught error reaches the page's error event as "Script error." with no stack, so `wek` shows only that one happened.
  - An extension's own page loads in a tab only in a web view made from `context.webViewConfiguration`; WebKit answers a main-frame load from any other configuration with NSURLErrorResourceUnavailable (-1008).
  - Content scripts that match a page run in a web view whose configuration has the controller; `loadHTMLString` with a `baseURL` counts as that address.
