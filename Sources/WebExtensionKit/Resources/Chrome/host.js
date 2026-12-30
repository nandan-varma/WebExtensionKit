// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the API modules after this one build on: the extension's manifest, calls to ExtensionHostBridge over native
// messaging (`__HOST_APP_ID__`), events the browser fires over a native port, and adding to WebKit's namespaces.
const GLOBALS_PATH = '/__GLOBALS_PATH__';
const MAIN_WORLD_PATH = '/__MAIN_WORLD_PATH__';
const manifest = api.runtime.getManifest();
const requiredPermissions = new Set(manifest.permissions ?? []);
const declared = new Set([...requiredPermissions, ...(manifest.optional_permissions ?? [])]);

// Events the browser fires (ExtensionHostBridge.send) arrive over a native port, opened when the extension first
// listens for one.
const hostEventTargets = new Map();
let eventPort = null;
const listenForHostEvents = () => {
  if (eventPort) return;
  eventPort = api.runtime.connectNative('__HOST_APP_ID__');
  eventPort.onMessage.addListener(message => hostEventTargets.get(message?.event)?.dispatch(...(message?.arguments ?? [])));
  eventPort.onDisconnect.addListener(() => { eventPort = null; });
};
const hostEvents = (prefix, ...names) => Object.fromEntries(names.map(name => {
  const target = event();
  const add = target.addListener;
  target.addListener = listener => { add(listener); listenForHostEvents(); };
  hostEventTargets.set(`${prefix}.${name}`, target);
  return [name, target];
}));
const hostCall = (method, params = {}) => new Promise((resolve, reject) => {
  Promise.resolve(api.runtime.sendNativeMessage('__HOST_APP_ID__', { method, params })).then(reply => {
    if (reply && typeof reply === 'object' && 'error' in reply) reject(new Error(String(reply.error)));
    else resolve(reply && typeof reply === 'object' && 'value' in reply ? (reply.value ?? undefined) : reply);
  }, reject);
});
// A Chrome function backed by the host: `paramsOf` turns the arguments (without the callback) into the call's
// parameters, and `then` shapes the reply.
const host = (method, paramsOf = () => ({}), then = value => value) => (...args) =>
  settle(Promise.resolve().then(() => paramsOf(...withoutCallback(args))).then(params => hostCall(method, params)).then(then), callbackOf(args));

// Adds what `target` lacks; never replaces what WebKit has.
const fill = (target, values) => {
  if (!target) return;
  held.add(target);
  for (const [key, value] of Object.entries(values)) {
    if (!(key in target)) define(target, key, value);
  }
};
// The namespace `name` of `api`, made when WebKit has none.
const ensure = (owner, name) => {
  if (!(name in owner)) define(owner, name, {});
  return owner[name];
};
// A namespace Chrome shows only to extensions that declare `permission`.
const namespace = (name, values, permission = name) => {
  if (!declared.has(permission)) return;
  fill(ensure(api, name), values);
};
// Replaces WebKit's `owner[name]` with `make(native)`, keeping the namespace object alive.
const wrap = (owner, name, make) => {
  const native = owner?.[name];
  if (typeof native !== 'function') return;
  held.add(owner);
  define(owner, name, make(native.bind(owner)));
};
