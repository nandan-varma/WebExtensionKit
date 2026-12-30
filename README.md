# WebExtensionKit

Run Chrome extensions in your WebKit browser on the Mac.

WebKit's `WKWebExtension` runs web extensions, but extensions written for Chrome expect things it doesn't do the
way Chrome does. WebExtensionKit closes that gap. It installs from the Chrome Web Store, patches each extension to
behave as it would in Chrome, and fills in Chrome APIs that WebKit lacks.

Requires macOS 15.4 or later.

## Install

```swift
.package(url: "https://github.com/nandan-varma/WebExtensionKit", branch: "main")
```

## Use it

```swift
import WebExtensionKit

let support = ExtensionSupport(browserName: "My Browser")

// For each WKWebExtensionController. Your delegate stays yours.
support.attach(controller, delegate: myDelegate)

// For each extension, before loading it. `installed` is the unpacked extension, left untouched.
try support.prepare(original: installed, into: patched)
let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: patched))
try support.load(context, into: controller)
```

`prepare` writes a patched copy and skips the work when the copy is already up to date, so call it on every load.

To install from the Chrome Web Store, download the extension, then unzip it to get the unpacked folder.
`download` checks the package's signature against the extension ID:

```swift
let zip = try await ChromeWebStore.download("ddkjiahejlhfcafbddmgiahcphecmpfh")  // uBlock Origin Lite
let newer = try await ChromeWebStore.availableUpdate(for: id, version: installedVersion)  // nil when current
```

## Browser features

Some Chrome APIs need your browser: notifications, bookmarks, history, downloads, tab groups, the side panel.
Pass an `ExtensionHost` to answer them. Every method has a default, so implement only what your browser has:

```swift
let support = ExtensionSupport(browserName: "My Browser", host: myHost)
```

To send an event to an extension, such as a notification click:

```swift
support.bridge.send("notifications.onClicked", arguments: [notificationID], to: context)
```

## Diagnostics

Uncaught errors, unhandled rejections, `console.error` and `console.warn` from an extension's background and pages are logged under
the `WebExtensionKit` subsystem, with the extension named. Implement
`extensionContext(_:didReport:)` on your `ExtensionHost` to show them, for example in your extensions settings.

## Also included

- `ActionPopupPanel` shows an extension's popup at the size its page asks for.
- `SafariExtensionApps` finds Safari web extensions installed on the Mac.
- `ChromeExtensionID` and `CRXPackage` derive Chrome's extension IDs and verify Web Store packages.

## Limits

- Chrome native messaging hosts don't run, because a sandboxed app can't launch them. Safari web extensions still
  reach their own app.
- WebKit has no `chrome.debugger`, `userScripts` or `identity.getAuthToken`.
- An extension's service worker doesn't receive `fetch` events for the extension's own URLs, so files it serves
  itself, rather than from its folder, don't load.
- Web features Chrome has and WebKit lacks are added where they can be (`requestIdleCallback`, `scheduler`,
  `EyeDropper`, `ReadableStream.from`). The rest, with the reason for each, are the `limitations` in
  [`WebPlatform.json`](Sources/WebExtensionHarness/Resources/WebPlatform.json), which `swift test` keeps current.
- `declarativeNetRequest` runs on WebKit's content blocker, which doesn't support every regular expression Chrome
  does. Rules WebKit can't run are skipped with a warning.

## How it works

`prepare` adds scripts to the copy, built from the modules in
[`Sources/WebExtensionKit/Resources/Chrome`](Sources/WebExtensionKit/Resources/Chrome). Each module handles one
difference from Chrome and explains it at the top. Calls that need macOS or your browser go over native messaging
to `ExtensionHostBridge`. [AGENTS.md](AGENTS.md) lists the WebKit behaviors the modules work around.

## Try an extension

`wek` loads an extension into a small test browser and reports what went wrong:

```sh
swift run wek check <store ID | folder | .zip> --popup
swift run wek top        # popular Web Store extensions, pass or fail
swift test
```

## License

[Mozilla Public License 2.0](LICENSE). Use it in any app, and publish your changes to its files.
