// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// WebKit delivers every extension event (runtime messages, alarms, onInstalled, …) to the object it finds at
// globalThis.browser, or else globalThis.chrome, when the event fires. An extension that replaces those globals,
// as Proton Pass does to hide its API behind a Proxy, stops receiving events in WebKit, though Chrome doesn't
// care. WebExtensionKit loads this first in the background, extension pages and content scripts, so both names keep
// WebKit's objects. Assigning to them does nothing.
(() => {
  for (const name of ['browser', 'chrome']) {
    const value = globalThis[name];
    const own = Object.getOwnPropertyDescriptor(globalThis, name);
    if (!value || own?.get || own?.configurable === false) continue;
    Object.defineProperty(globalThis, name, {
      get: () => value,
      set: () => console.warn(`globalThis.${name} can't be replaced: WebKit delivers extension events through it.`),
      enumerable: own?.enumerable ?? true,
      configurable: false,
    });
  }
})();
