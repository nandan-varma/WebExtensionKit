// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The start of both of WebExtensionKit's scripts (see CompatibilityScripts.swift), which run the modules in this
// folder in one function scope: `globals.js` in every context of an extension, content scripts included, and
// `chrome.js` in its background and pages. It runs once per context, whichever script gets there first.
const api = globalThis.chrome ?? globalThis.browser;
if (!api?.runtime?.id) return;
const applied = Symbol.for('webExtensionKit');
if (globalThis[applied]) return;
// The namespace and event objects the scripts change. WebKit makes its binding objects again when nothing holds
// them, which would lose the changes.
const held = new Set();
Object.defineProperty(globalThis, applied, { value: held });

const BROWSER = '__BROWSER_NAME__';
const CHROME_VERSION = '__CHROME_VERSION__';

// Replaces or adds an API member. WebKit makes some members own, non-writable properties, which assignment leaves
// unchanged without an error.
const define = (owner, name, value) =>
  Object.defineProperty(owner, name, { value, writable: true, enumerable: true, configurable: true });

const callbackOf = args => (typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null);
const withoutCallback = args => (typeof args[args.length - 1] === 'function' ? args.slice(0, -1) : args);

// WebKit's runtime.lastError ignores JavaScript. Where native messaging reaches ExtensionHostBridge (extension pages
// and the background), a callback that must see an error runs as the callback of a native call that fails with it,
// so WebKit sets lastError to "Invalid call to runtime.sendNativeMessage(). <message>". Content scripts have no
// native messaging, and their callbacks run without lastError.
const withLastError = (message, callback, ...values) => {
  if (typeof api.runtime.sendNativeMessage !== 'function') { callback(...values); return; }
  api.runtime.sendNativeMessage('__HOST_APP_ID__', { method: 'runtime.lastError', params: { message } }, () => callback(...values));
};

// Settles `promise` the way Chrome does: through the callback when there is one, else by returning it.
const settle = (promise, callback) => {
  if (typeof callback !== 'function') return promise;
  promise.then(value => callback(value), error => withLastError(error?.message ?? String(error), callback));
};
// A Chrome function that always answers `value`.
const answer = value => (...args) => settle(Promise.resolve(structuredClone(value)), callbackOf(args));
// A Chrome function the browser can't provide.
const unsupported = name => (...args) => settle(Promise.reject(new Error(`${name}() isn't supported in ${BROWSER}.`)), callbackOf(args));

// An event object of our own, for events WebKit doesn't have.
const event = () => {
  const listeners = new Set();
  return {
    addListener: listener => { listeners.add(listener); },
    removeListener: listener => { listeners.delete(listener); },
    hasListener: listener => listeners.has(listener),
    hasListeners: () => listeners.size > 0,
    dispatch: (...values) => { for (const listener of [...listeners]) listener(...values); },
  };
};
const events = (...names) => Object.fromEntries(names.map(name => [name, event()]));

// Makes the listeners of `target`, one of WebKit's events, run through `wrap(listener)`, keeping removeListener and
// hasListener working with the extension's own functions. The caller holds `target` (see `held`).
const wrapListeners = (target, wrap, onAdd = () => {}, onRemove = () => {}) => {
  const add = target.addListener.bind(target);
  const remove = target.removeListener.bind(target);
  const has = target.hasListener.bind(target);
  const wrappers = new Map();
  define(target, 'addListener', (listener, ...rest) => {
    if (typeof listener !== 'function') return add(listener, ...rest);
    if (wrappers.has(listener)) return;
    const wrapper = wrap(listener);
    wrappers.set(listener, wrapper);
    onAdd();
    return add(wrapper, ...rest);
  });
  define(target, 'removeListener', listener => {
    const wrapper = wrappers.get(listener);
    if (!wrapper) return remove(listener);
    wrappers.delete(listener);
    onRemove();
    return remove(wrapper);
  });
  define(target, 'hasListener', listener => wrappers.has(listener) || has(listener));
};
