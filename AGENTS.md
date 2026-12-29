# WebExtensionKit

- Track work in GitHub issues and PRs: open an issue for anything left to do, reference it in commits and PRs, and read the open issues before starting. They're the project's memory between sessions.
- Swift package. Build and test with `swift build` and `swift test`. `swift run wek` is the harness that loads real extensions in WebKit and reports what fails.
- Scope: what any WebKit browser needs to run Chrome and Safari extensions. Windows, tabs, prompts, storage and UI belong to the host app and reach the package through protocols.
- WebKit first: never replace what `WKWebExtension` provides, except to wrap a function whose answer differs from Chrome's documented one. Add a fix only for a failure you can reproduce, and add a test or a `wek` check that fails without it.
- Every source file starts with the MPL-2.0 header.
- `wek` commands (all print what failed, never fix it):
  - `wek check <store ID | folder | .zip> [--url <page>] [--page <path>] [--popup] [--options]`: loads one extension into a harness browser (window, tabs, popup, prompts) and prints a JSON report.
  - `wek top [name]`: runs `check` over `TopExtensions.json` (popular store extensions) together and prints pass or fail with the first error. Run it after every change to the compatibility scripts.
  - `wek apis`: loads a survey extension and prints which of Chrome's API members each context lacks and what harmless calls answer. The member list is `ChromeAPIs.json`, made by `Scripts/chrome-apis.py` from Google's `chrome-types`.
- The loop for an extension that fails:
  1. Reproduce it with `swift run wek check <store ID or folder>`.
  2. Find the cause in WebKit's source or the extension's code.
  3. Fix it in the smallest layer that can.
  4. Add the check, then run `swift test`.
- WebKit facts the package relies on:
  - Contexts loaded in a controller's first 5 seconds get `runtime.onStartup` instead of `runtime.onInstalled`.
  - WebKit can collect a namespace object nobody holds, which drops anything added to it.
  - WebKit delivers events to whatever `globalThis.browser` or `globalThis.chrome` holds when the event fires, so `ExtensionGlobals.js` pins both names.
  - WebKit routes `runtime.sendMessage(id, …)` and `externally_connectable` messages by the context's `uniqueIdentifier`.
  - `tabs.getCurrent()` in a popup returns the tab the popup opened over; Chrome returns undefined. `ChromeCompatibility.js` wraps it.
  - WebKit serves extension `.wasm` files without `application/wasm`, so `WebAssembly.instantiateStreaming` falls back to the slower path.
  - The store offers installs to Chrome versions before 142.0.7430 by user agent alone.
  - A content script's uncaught error reaches the page's error event as "Script error." with no stack, so `wek` shows only that one happened.
  - An extension's own page loads in a tab only in a web view made from `context.webViewConfiguration`; WebKit answers a main-frame load from any other configuration with NSURLErrorResourceUnavailable (-1008).
  - Content scripts that match a page run in a web view whose configuration has the controller; `loadHTMLString` with a `baseURL` counts as that address.
