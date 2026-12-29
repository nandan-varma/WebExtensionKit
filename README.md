# WebExtensionKit

WebExtensionKit runs Chrome and Safari extensions in a Mac app built on WebKit. It adds what `WKWebExtension` leaves to the browser: installing from the Chrome Web Store, the Chrome APIs WebKit doesn't have, a host bridge for browser-backed APIs, exact-size action popups, and discovery of Safari extension apps installed on the Mac.

It needs macOS 15.4 or later, where `WKWebExtension` arrived.

## What works

- **Chrome Web Store (`ChromeWebStore`, `CRXPackage`, `ChromeExtensionID`).** Downloads CRX3 packages, verifies the extension's signature against its ID, checks for updates, and derives Chrome's ID from manifest keys.
- **Chrome compatibility (`ExtensionCompatibility.prepare`).** Patches a fresh copy of an unpacked extension at load time (never the original folder) with `ExtensionGlobals.js` and `ChromeCompatibility.js`:
  - Pins `globalThis.chrome` and `globalThis.browser` so WebKit keeps delivering events when extensions wrap them.
  - Fixes `tabs.getCurrent()` in action popups, strips `ws://`/`wss://` patterns from `webRequest` filters, fills missing `commands` descriptions, tolerates unknown Chrome permissions in `permissions.contains`/`request`/`remove`, and accepts late event listener registrations in non-persistent backgrounds.
  - Provides `storage.managed` (empty read-only), `commands.getAll`, `action.getBadgeTextColor`/`setBadgeTextColor`, `declarativeNetRequest` constants, `management.getSelf`, and legacy `chrome.extension` helpers.
- **Host bridge (`ExtensionHostBridge`, `ExtensionHost`).** Routes calls over a reserved native-messaging ID (`wek.host`), checked against the extension's declared permissions:
  - Built into WebExtensionKit (no host code needed): `offscreen` documents (hidden `WKWebView` using `context.webViewConfiguration`), `runtime.getContexts`, `i18n.detectLanguage` (`NLLanguageRecognizer`), `idle.queryState`, `power.requestKeepAwake`/`releaseKeepAwake`, and `system.cpu`/`memory`/`display`/`storage`.
  - Delegated to `ExtensionHost` (implemented by the browser): `notifications`, `identity.launchWebAuthFlow`, `bookmarks`, `history`, `topSites`, `downloads`, `sessions`, `browsingData`, and `management`.
- **Action popups (`ActionPopupPanel`).** Presents `WKWebExtension.Action` popups in a borderless panel at the page's exact size without macOS popover clipping.
- **Safari extension apps (`SafariExtensionApps.discover`).** Finds installed Mac apps carrying a `com.apple.Safari.web-extension` `.appex` in `/Applications` and `~/Applications`.

## What doesn't work

- **Chrome native messaging hosts (`runtime.connectNative` / `sendNativeMessage`)** in sandboxed apps: spawning arbitrary host executables requires leaving the App Sandbox or shipping an unsandboxed helper. Safari Web Extension apps continue to use WebKit's built-in app-extension native messaging.
- **`sidePanel`**: needs a host sidebar UI; not implemented yet.
- **`identity.getAuthToken`**: requires Chrome's Google OAuth client registration; use `identity.launchWebAuthFlow` instead.
- **`userScripts`**, **`tabGroups`**, **`readingList`**, **`search`**, **`tabs.discard`/`group`/`ungroup`/`highlight`/`getZoomSettings`/`setZoomSettings`**: not provided by WebKit.
- **`declarativeNetRequest.getAvailableStaticRuleCount`/`updateStaticRules`/`getDisabledRuleIds`/`testMatchOutcome`** and blocking `webRequest` on all resource types: not exposed by WebKit.
- **`storage.managed` writes** and enterprise policy loading: always empty and read-only.
- **`runtime.restart` / `restartAfterDelay`** and **`permissions.addHostAccessRequest` / `removeHostAccessRequest`**.

## How to integrate

1. Add the `WebExtensionKit` Swift package to your app.
2. Keep each installed extension's original files untouched and call `ExtensionCompatibility.prepare(original:into:browserName:)` before constructing `WKWebExtension(resourceBaseURL:)`.
3. Create an `ExtensionHostBridge(host: yourHost)` conforming to `ExtensionHost`, grant `.nativeMessaging` on patched extension contexts, and call `hostBridge.handle(message:applicationIdentifier:for:replyHandler:)` at the start of `webExtensionController(_:sendMessage:toApplicationWithIdentifier:for:replyHandler:)`. Call `hostBridge.cleanup(for: context)` when unloading a context.
4. Present action popups with `ActionPopupPanel.present(action, from: anchorView)`.
5. Discover Safari Web Extension apps with `SafariExtensionApps.discover()` and load their `.appex` via `WKWebExtension(appExtensionBundle:)`.

## Test it

- `swift test` runs the unit and WebKit integration tests.
- `swift run wek check <store ID | folder | .zip> [--url <page>] [--popup] [--options]` loads one extension into a minimal harness browser and prints a JSON report.
- `swift run wek top [name]` runs a fixed list of popular Chrome Web Store extensions and prints pass/fail with the first error.
- `swift run wek apis` compares the Chrome APIs WebKit gives an extension against Chrome's.

## License

Copyright © 2026 Nandan Varma Pericharla. WebExtensionKit is under the [Mozilla Public License 2.0](LICENSE): use it in any app, and publish your changes to its files.
