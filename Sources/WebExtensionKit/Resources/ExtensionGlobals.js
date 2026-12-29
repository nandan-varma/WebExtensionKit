// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// WebKit delivers every extension event (runtime messages, alarms, onInstalled, …) to the object it finds at
// globalThis.browser, or else globalThis.chrome, when the event fires. An extension that replaces those globals,
// as Proton Pass does to hide its API behind a Proxy, stops receiving events in WebKit, though Chrome doesn't
// care. WebExtensionKit loads this first in the background, extension pages and content scripts, so both names keep
// WebKit's objects. Assigning to them does nothing.
(() => {
  const pinned = [];
  for (const name of ['browser', 'chrome']) {
    const value = globalThis[name];
    const own = Object.getOwnPropertyDescriptor(globalThis, name);
    if (!value) continue;
    if (!own?.get && own?.configurable !== false) {
      Object.defineProperty(globalThis, name, {
        get: () => value,
        set: () => console.warn(`globalThis.${name} can't be replaced: WebKit delivers extension events through it.`),
        enumerable: own?.enumerable ?? true,
        configurable: false,
      });
    }
    // Content scripts also read storage.managed (e.g. LanguageTool); keep an empty read-only area on both
    // chrome and browser, and pin storage so WebKit never collects the patched namespace object.
    if (value.storage && !('managed' in value.storage)) {
      pinned.push(value.storage);
      const answer = v => (...args) => {
        const cb = typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null;
        if (cb) { queueMicrotask(() => cb(structuredClone(v))); return; }
        return Promise.resolve(structuredClone(v));
      };
      const listeners = new Set();
      const readOnly = op => (...args) => {
        const err = new Error(`storage.managed.${op}() isn't supported.`);
        const cb = typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null;
        if (!cb) return Promise.reject(err);
        queueMicrotask(() => {
          Object.defineProperty(value.runtime, 'lastError', { value: { message: err.message }, configurable: true });
          try { cb(); } finally { delete value.runtime.lastError; }
        });
      };
      value.storage.managed = {
        get: answer({}), getBytesInUse: answer(0), getKeys: answer([]),
        set: readOnly('set'), remove: readOnly('remove'), clear: readOnly('clear'), setAccessLevel: readOnly('setAccessLevel'),
        onChanged: {
          addListener: fn => { listeners.add(fn); },
          removeListener: fn => { listeners.delete(fn); },
          hasListener: fn => listeners.has(fn),
          hasListeners: () => listeners.size > 0,
        },
      };
    }
  }
  if (pinned.length) Object.defineProperty(globalThis, Symbol('webExtensionKitGlobals'), { value: pinned });
})();
