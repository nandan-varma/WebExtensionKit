// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Runs first in every context of an extension: the background, its pages and every content script, including
// scripts injected with scripting.executeScript. It fixes what differs from Chrome in all of them:
// - WebKit delivers every extension event to the object it finds at globalThis.browser, or else globalThis.chrome,
//   when the event fires. An extension that replaces those globals (Proton Pass hides its API behind a Proxy) gets
//   no events, so both names are pinned to WebKit's objects.
// - WebKit's API members aren't own enumerable properties, so `Object.keys(chrome.runtime)` misses sendMessage and
//   libraries that wrap the API by walking it (chrome-promise, used by ColorZilla) lose most of it.
// - Messages and ports to a context with no listener: Chrome fails them with "Could not establish connection.
//   Receiving end does not exist.", which extensions use to tell whether their content script is in a tab; WebKit
//   answers undefined and drops the port with no error.
// - storage.managed is missing.
(() => {
  const api = globalThis.chrome ?? globalThis.browser;
  if (!api?.runtime?.id) return;
  const applied = Symbol.for('webExtensionKit.globals');
  if (globalThis[applied]) return;
  const held = [];
  Object.defineProperty(globalThis, applied, { value: held });

  // MARK: Pin the globals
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

  const callbackOf = args => (typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null);
  // WebKit's runtime.lastError ignores JavaScript. Where native messaging reaches ExtensionHostBridge (extension
  // pages and the background), a callback that must see an error runs as the callback of a native call that fails
  // with it, so WebKit sets lastError to "Invalid call to runtime.sendNativeMessage(). <message>". Content scripts
  // have no native messaging, and their callbacks run without lastError.
  const withLastError = (message, callback, ...values) => {
    if (typeof api.runtime.sendNativeMessage !== 'function') { callback(...values); return; }
    api.runtime.sendNativeMessage('__HOST_APP_ID__', { method: 'runtime.lastError', params: { message } }, () => callback(...values));
  };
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

  // MARK: Own enumerable members, as Chrome's bindings have
  const members = __CHROME_MEMBERS__;
  const dynamic = new Set(['lastError']);
  const reify = (target, names) => {
    if (!target || typeof target !== 'object') return;
    for (const name of names) {
      if (dynamic.has(name) || Object.prototype.hasOwnProperty.call(target, name) || !(name in target)) continue;
      let value;
      try { value = target[name]; } catch { continue; }
      if (value === undefined) continue;
      Object.defineProperty(target, name, { value, writable: true, enumerable: true, configurable: true });
    }
  };
  for (const [path, names] of Object.entries(members)) {
    let target = api;
    for (const part of path.split('.')) {
      if (!target || !Object.prototype.hasOwnProperty.call(target, part) && !(part in target)) { target = null; break; }
      target = target[part];
    }
    if (!target) continue;
    held.push(target);
    reify(target, names);
  }

  // MARK: storage.managed
  if (api.storage && !('managed' in api.storage)) {
    const answer = value => (...args) => {
      const callback = callbackOf(args);
      if (callback) { queueMicrotask(() => callback(structuredClone(value))); return; }
      return Promise.resolve(structuredClone(value));
    };
    const readOnly = op => (...args) => {
      const message = `storage.managed.${op}() isn't supported: managed storage is read-only.`;
      const callback = callbackOf(args);
      if (!callback) return Promise.reject(new Error(message));
      queueMicrotask(() => withLastError(message, callback));
    };
    api.storage.managed = {
      get: answer({}), getBytesInUse: answer(0), getKeys: answer([]),
      set: readOnly('set'), remove: readOnly('remove'), clear: readOnly('clear'), setAccessLevel: readOnly('setAccessLevel'),
      onChanged: event(),
    };
  }

  // MARK: Receivers
  // Each context that listens for messages or ports answers a probe from the sender, so a sender can tell "no
  // receiver" (Chrome's error) from "a receiver that sent no reply" (undefined). The probe never reaches the
  // extension's own listeners.
  const PROBE = '__webExtensionKitProbe';
  const NO_RECEIVER = 'Could not establish connection. Receiving end does not exist.';
  const isProbe = message => message !== null && typeof message === 'object' && Object.prototype.hasOwnProperty.call(message, PROBE);
  const listening = { message: 0, connect: 0 };
  let responder = null;
  const onMessage = api.runtime.onMessage;
  const onConnect = api.runtime.onConnect;
  const nativeOnMessage = onMessage && {
    add: onMessage.addListener.bind(onMessage),
    remove: onMessage.removeListener.bind(onMessage),
    has: onMessage.hasListener.bind(onMessage),
  };
  // A context answers a probe only when it has listeners of the kind asked about, so the first answer WebKit
  // delivers comes from a context that would receive the real message or port.
  const ensureResponder = () => {
    if (responder || !nativeOnMessage) return;
    responder = (message, sender, sendResponse) => {
      if (!isProbe(message) || !(listening[message[PROBE]] > 0)) return;
      sendResponse({ [PROBE]: true });
    };
    nativeOnMessage.add(responder);
  };

  if (onMessage) {
    held.push(onMessage);
    const wrapped = new WeakMap();
    onMessage.addListener = (listener, ...rest) => {
      if (typeof listener !== 'function') return nativeOnMessage.add(listener, ...rest);
      if (wrapped.has(listener)) return;
      const wrapper = (message, ...values) => (isProbe(message) ? undefined : listener(message, ...values));
      wrapped.set(listener, wrapper);
      listening.message += 1;
      ensureResponder();
      return nativeOnMessage.add(wrapper, ...rest);
    };
    onMessage.removeListener = listener => {
      const wrapper = wrapped.get(listener);
      if (!wrapper) return nativeOnMessage.remove(listener);
      wrapped.delete(listener);
      listening.message -= 1;
      return nativeOnMessage.remove(wrapper);
    };
    onMessage.hasListener = listener => wrapped.has(listener) || nativeOnMessage.has(listener);
    onMessage.hasListeners = () => listening.message > 0;
  }
  if (onConnect) {
    held.push(onConnect);
    const add = onConnect.addListener.bind(onConnect);
    const remove = onConnect.removeListener.bind(onConnect);
    const has = onConnect.hasListener.bind(onConnect);
    const counted = new Set();
    onConnect.addListener = (listener, ...rest) => {
      if (typeof listener === 'function' && !counted.has(listener)) {
        counted.add(listener);
        listening.connect += 1;
        ensureResponder();
      }
      return add(listener, ...rest);
    };
    onConnect.removeListener = listener => {
      if (counted.delete(listener)) listening.connect -= 1;
      return remove(listener);
    };
    onConnect.hasListener = listener => has(listener);
  }

  // Native senders, captured before they are wrapped: probes must never go through the wrappers.
  const sendToExtension = api.runtime.sendMessage?.bind(api.runtime);
  const sendToTab = api.tabs?.sendMessage?.bind(api.tabs);
  const connectToExtension = api.runtime.connect?.bind(api.runtime);
  const connectToTab = api.tabs?.connect?.bind(api.tabs);

  // Whether anything would receive a message (`kind` 'message') or a port ('connect') sent with `send`.
  const probe = (send, kind) => Promise.resolve()
    .then(() => send({ [PROBE]: kind }))
    .then(reply => isProbe(reply) && reply[PROBE] === true, () => false);
  const tabOptions = options => {
    if (!options || typeof options !== 'object') return options;
    const { frameId, documentId, ...rest } = options;
    return { ...rest, ...frameOptions(options) };
  };
  const frameOptions = options => {
    if (!options || typeof options !== 'object') return undefined;
    const next = {};
    // Chrome takes both and goes by the document; WebKit throws when both are given.
    if (options.documentId !== undefined) next.documentId = options.documentId;
    else if (options.frameId !== undefined) next.frameId = options.frameId;
    return next;
  };
  // Where a call goes, from its arguments (without the callback), or null for calls left as WebKit makes them:
  // messages and ports to other extensions.
  const extensionTarget = values => {
    const named = typeof values[0] === 'string';
    if (named && values[0] !== api.runtime.id) return null;
    return { probe: message => sendToExtension(message) };
  };
  const tabTarget = (values, optionsIndex) => {
    if (typeof values[0] !== 'number') return null;
    const options = frameOptions(values[optionsIndex]);
    return { probe: message => sendToTab(values[0], message, options) };
  };

  // A one-time message that WebKit answered with undefined fails as in Chrome when nothing received it.
  const wrapSendMessage = (owner, name, native, targetOf) => {
    if (!native) return;
    owner[name] = (...args) => {
      const callback = callbackOf(args);
      const values = callback ? args.slice(0, -1) : args;
      const target = targetOf(values);
      if (!target) return native(...args);
      const result = Promise.resolve(native(...values)).then(async reply => {
        if (reply !== undefined) return reply;
        if (await probe(target.probe, 'message')) return reply;
        throw new Error(NO_RECEIVER);
      });
      if (!callback) return result;
      result.then(reply => callback(reply), error => withLastError(error?.message ?? String(error), callback));
    };
  };
  // runtime.sendMessage([extensionId], message, [options])
  wrapSendMessage(api.runtime, 'sendMessage', sendToExtension,
    values => extensionTarget(typeof values[0] === 'string' && values.length > 1 ? values : [undefined, ...values]));
  // tabs.sendMessage(tabId, message, [options])
  wrapSendMessage(api.tabs, 'sendMessage', sendToTab && ((tabId, message, options, ...rest) =>
    sendToTab(tabId, message, tabOptions(options), ...rest)),
  values => tabTarget(values, 2));

  // A port opens only when something listens for it. With no listener Chrome still returns a port, which then
  // disconnects with lastError set; WebKit logs an error and drops the port without one.
  const wrapConnect = (owner, name, native, targetOf) => {
    if (!native) return;
    owner[name] = (...args) => {
      const target = targetOf(args);
      return target ? openPort(args, native, target) : native(...args);
    };
  };
  // runtime.connect([extensionId], [connectInfo])
  wrapConnect(api.runtime, 'connect', connectToExtension, args => extensionTarget(typeof args[0] === 'string' ? args : [undefined, ...args]));
  // tabs.connect(tabId, [connectInfo])
  wrapConnect(api.tabs, 'connect', connectToTab, args => tabTarget(args, 1));

  // A Port that becomes WebKit's once a receiver answers the probe, queueing messages until then.
  function openPort(args, connect, target) {
    const info = args.find(value => value !== null && typeof value === 'object') ?? {};
    const messages = event();
    const disconnects = event();
    const queue = [];
    let real = null;
    let closed = false;
    const close = error => {
      if (closed) return;
      closed = true;
      if (error) withLastError(error, () => disconnects.dispatch(port));
      else disconnects.dispatch(port);
    };
    const port = {
      name: typeof info.name === 'string' ? info.name : '',
      onMessage: messages,
      onDisconnect: disconnects,
      postMessage: message => {
        if (closed) throw new Error('Attempting to use a disconnected port object');
        if (real) real.postMessage(message); else queue.push(structuredClone(message));
      },
      disconnect: () => {
        if (closed) return;
        closed = true;
        real?.disconnect();
      },
    };
    probe(target.probe, 'connect').then(received => {
      if (closed) return;
      if (!received) { close(NO_RECEIVER); return; }
      try {
        real = connect(...args);
      } catch (error) {
        close(error?.message ?? String(error));
        return;
      }
      real.onMessage.addListener(message => messages.dispatch(message, port));
      real.onDisconnect.addListener(() => close(api.runtime.lastError?.message));
      for (const message of queue.splice(0)) real.postMessage(message);
    });
    return port;
  }
})();
