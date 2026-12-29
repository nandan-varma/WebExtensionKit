# WebExtensionKit

WebExtensionKit runs Chrome and Safari extensions in a Mac app built on WebKit. It adds what `WKWebExtension` leaves to the browser: installing from the Chrome Web Store, the Chrome APIs WebKit doesn't have, and Safari extension apps found on the Mac.

It needs macOS 15.4 or later, where `WKWebExtension` arrived.

## What it does

- **Chrome Web Store.** It downloads an extension's CRX3 package, checks its signatures against the extension's ID, and unpacks it. It also checks for updates, and makes the store page's own Add to Chrome button work.
- **Chrome compatibility.** At install, it adds scripts to the extension so code written for Chrome runs on WebKit. They fill in the APIs WebKit lacks and work around the places where WebKit behaves differently from Chrome.
- **Chrome IDs.** An extension gets the ID Chrome would give it, so `runtime.id` and messages sent to it by ID work as in Chrome.

## Use it

Add the package to your app, then hand each install to WebExtensionKit before you load it into your `WKWebExtensionController`. Your app keeps its own windows, tabs, prompts and storage.

## Test it

`swift test` runs the unit and WebKit integration tests. `swift run wek` loads real extensions in WebKit and reports what fails, with no app around them. Run `swift run wek --help` for its commands.

## License

Copyright © 2026 Nandan Varma Pericharla. WebExtensionKit is under the [Mozilla Public License 2.0](LICENSE): use it in any app, and publish your changes to its files.
