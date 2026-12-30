// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// WebKit says why a port closed on port.error, as Firefox does, and leaves runtime.lastError unset, which is where
// Chrome says it. runtime.connectNative can't be wrapped (it is a static binding property, like lastError), so the
// fix sits on the prototype all of WebKit's events share: a listener called with a port whose onDisconnect is the
// event it was added to runs with lastError set, without WebKit's "Invalid call to …(). " prefix.
const withoutCallPrefix = message => message.replace(/^Invalid call to [\w.]+\(\)\. /, '');
const eventPrototype = Object.getPrototypeOf(api.runtime.onMessage);
if (eventPrototype && typeof eventPrototype.addListener === 'function') {
  const { addListener, removeListener, hasListener } = eventPrototype;
  const wrappersByEvent = new WeakMap();
  const wrappersOf = event => {
    if (!wrappersByEvent.has(event)) wrappersByEvent.set(event, new Map());
    return wrappersByEvent.get(event);
  };
  define(eventPrototype, 'addListener', function (listener, ...rest) {
    if (typeof listener !== 'function') return addListener.call(this, listener, ...rest);
    const event = this;
    const wrappers = wrappersOf(event);
    if (wrappers.has(listener)) return;
    const wrapper = (...values) => {
      const port = values[0];
      const message = values.length === 1 && port?.onDisconnect === event ? port.error?.message : undefined;
      if (!message) return listener(...values);
      withLastError(withoutCallPrefix(message), listener, port);
    };
    wrappers.set(listener, wrapper);
    return addListener.call(this, wrapper, ...rest);
  });
  define(eventPrototype, 'removeListener', function (listener) {
    const wrappers = wrappersOf(this);
    const wrapper = wrappers.get(listener);
    wrappers.delete(listener);
    return removeListener.call(this, wrapper ?? listener);
  });
  define(eventPrototype, 'hasListener', function (listener) {
    return wrappersOf(this).has(listener) || hasListener.call(this, listener);
  });
}
