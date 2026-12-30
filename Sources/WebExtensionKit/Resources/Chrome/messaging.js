// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Messages sent where nothing listens. Chrome fails them with "Could not establish connection. Receiving end does
// not exist.", which extensions use to tell whether their content script is in a tab; WebKit answers undefined.
// Each context that listens for messages answers a probe from the sender, so a sender can tell "no receiver"
// (Chrome's error) from "a receiver that sent no reply" (undefined). The probe never reaches the extension's own
// listeners. A port where nothing listens disconnects with WebKit's error, which becomes Chrome's.
// A port opens at once, as in Chrome, so it is in place before anything its opener sends next. WebKit delivers
// twice every message posted on it before the receiver's onConnect ran, so until the receiver acknowledges the port
// (ACKNOWLEDGED), the opener numbers its messages (SEQUENCE) and the receiver drops repeats. Neither reaches the
// extension.
const PROBE = '__webExtensionKitProbe';
const ACKNOWLEDGED = '__webExtensionKitPortAcknowledged';
const SEQUENCE = '__webExtensionKitPortSequence';
const NO_RECEIVER = 'Could not establish connection. Receiving end does not exist.';
const WEBKIT_NO_RECEIVER = 'No runtime.onConnect listeners found.';
const carries = (message, key) => message !== null && typeof message === 'object' && Object.prototype.hasOwnProperty.call(message, key);
const isProbe = message => carries(message, PROBE);
let listeners = 0;
let responder = null;
const onMessage = api.runtime.onMessage;
const onConnect = api.runtime.onConnect;
const nativeOnMessage = onMessage && {
  add: onMessage.addListener.bind(onMessage),
  remove: onMessage.removeListener.bind(onMessage),
  has: onMessage.hasListener.bind(onMessage),
};
// A context answers a probe only when it has listeners, so the first answer WebKit delivers comes from a context
// that would receive the real message.
const ensureResponder = () => {
  if (responder || !nativeOnMessage) return;
  responder = (message, sender, sendResponse) => {
    if (!isProbe(message) || listeners === 0) return;
    sendResponse({ [PROBE]: true });
  };
  nativeOnMessage.add(responder);
};

if (onMessage) {
  held.add(onMessage);
  wrapListeners(onMessage, listener => (message, ...values) => (isProbe(message) ? undefined : listener(message, ...values)),
    () => { listeners += 1; ensureResponder(); }, () => { listeners -= 1; });
  define(onMessage, 'hasListeners', () => listeners > 0);
}
// Each port runtime.onConnect listeners get drops repeated messages and is acknowledged before they see it.
if (onConnect) {
  held.add(onConnect);
  const accepted = new WeakSet();
  const accept = port => {
    if (accepted.has(port)) return;
    accepted.add(port);
    // An own property holds the event for the port's life, so WebKit doesn't make it again without the wrapper.
    const onPortMessage = port.onMessage;
    define(port, 'onMessage', onPortMessage);
    let highest = 0;
    wrapListeners(onPortMessage, listener => {
      let last = highest;
      return (message, ...values) => {
        if (!carries(message, SEQUENCE)) return listener(message, ...values);
        if (message[SEQUENCE] <= last) return undefined;
        last = message[SEQUENCE];
        highest = Math.max(highest, last);
        return listener(message.message, ...values);
      };
    });
    port.postMessage({ [ACKNOWLEDGED]: true });
  };
  wrapListeners(onConnect, listener => (port, ...values) => { accept(port); return listener(port, ...values); });
}

// Native senders, captured before they are wrapped: probes must never go through the wrappers.
const sendToExtension = api.runtime.sendMessage?.bind(api.runtime);
const sendToTab = api.tabs?.sendMessage?.bind(api.tabs);
const connectToExtension = api.runtime.connect?.bind(api.runtime);
const connectToTab = api.tabs?.connect?.bind(api.tabs);

// Whether anything would receive a message sent with `send`.
const probe = send => Promise.resolve()
  .then(() => send({ [PROBE]: true }))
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
// messages and ports to other extensions. An empty ID names the extension itself, as in Chrome.
const extensionTarget = values => {
  if (typeof values[0] === 'string' && values[0] !== '' && values[0] !== api.runtime.id) return null;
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
      if (await probe(target.probe)) return reply;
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

// Ports to the extension's own contexts, which run these scripts too.
const wrapConnect = (owner, name, native, targetOf) => {
  if (!native) return;
  define(owner, name, (...args) => (targetOf(args) ? openPort(native(...args)) : native(...args)));
};
// runtime.connect([extensionId], [connectInfo])
wrapConnect(api.runtime, 'connect', connectToExtension, args => extensionTarget(typeof args[0] === 'string' ? args : [undefined, ...args]));
// tabs.connect(tabId, [connectInfo])
wrapConnect(api.tabs, 'connect', connectToTab, args => tabTarget(args, 1));

// A Port over WebKit's `real` that numbers its messages until the receiver acknowledges it.
function openPort(real) {
  const messages = event();
  const disconnects = event();
  let acknowledged = false;
  let sequence = 0;
  let closed = false;
  let disconnectWhenAcknowledged = false;
  const close = error => {
    if (closed) return;
    closed = true;
    if (error) withLastError(error, () => disconnects.dispatch(port));
    else disconnects.dispatch(port);
  };
  const port = {
    name: real.name,
    onMessage: messages,
    onDisconnect: disconnects,
    postMessage: message => {
      if (closed) throw new Error('Attempting to use a disconnected port object');
      real.postMessage(acknowledged ? message : { [SEQUENCE]: ++sequence, message });
    },
    // WebKit drops what was posted before the receiver's onConnect ran when the port disconnects first.
    disconnect: () => {
      if (closed) return;
      closed = true;
      if (acknowledged) real.disconnect(); else disconnectWhenAcknowledged = true;
    },
  };
  real.onMessage.addListener(message => {
    if (!carries(message, ACKNOWLEDGED)) {
      if (!closed) messages.dispatch(message, port);
      return;
    }
    acknowledged = true;
    if (disconnectWhenAcknowledged) real.disconnect();
  });
  real.onDisconnect.addListener(disconnected => {
    // ports.js set lastError from port.error; reading it keeps WebKit from reporting it unchecked.
    void api.runtime.lastError;
    const error = disconnected.error?.message && withoutCallPrefix(disconnected.error.message);
    close(error === WEBKIT_NO_RECEIVER ? NO_RECEIVER : error);
  });
  return port;
}
