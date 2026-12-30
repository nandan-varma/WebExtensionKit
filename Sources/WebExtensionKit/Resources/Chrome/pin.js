// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// WebKit delivers every extension event to the object it finds at globalThis.browser, or else globalThis.chrome,
// when the event fires. An extension that replaces those globals (Proton Pass hides its API behind a Proxy) gets no
// events, so both names stay WebKit's objects.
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
