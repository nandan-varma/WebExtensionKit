// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Messages and ports sent where nothing listens. Chrome fails them with "Could not establish connection. Receiving
// end does not exist.", which extensions use to tell whether their content script is in a tab; WebKit answers
// undefined and drops the port without an error.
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
  held.add(onMessage);
  wrapListeners(onMessage, listener => (message, ...values) => (isProbe(message) ? undefined : listener(message, ...values)),
    () => { listening.message += 1; ensureResponder(); }, () => { listening.message -= 1; });
  define(onMessage, 'hasListeners', () => listening.message > 0);
}
// runtime.onConnect listeners count as receivers for the probe.
if (onConnect) {
  held.add(onConnect);
  wrapListeners(onConnect, listener => listener, () => { listening.connect += 1; ensureResponder(); }, () => { listening.connect -= 1; });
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
  define(owner, name, (...args) => {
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
  });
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
  define(owner, name, (...args) => {
    const target = targetOf(args);
    return target ? openPort(args, native, target) : native(...args);
  });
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
    real.onDisconnect.addListener(closed => close(closed?.error?.message && withoutCallPrefix(closed.error.message)));
    for (const message of queue.splice(0)) real.postMessage(message);
  });
  return port;
}
