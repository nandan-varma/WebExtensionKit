// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The script `wek` adds after WebExtensionKit's own, in the background, every extension page and every content
// script. The background and pages report errors through WebExtensionKit's diagnostics, as in a browser; this
// adds what a browser doesn't get: errors in content scripts, which can't send native messages and so ask the
// background to, window.close() in extension pages, runtime.onInstalled, and `wek.probe`, the channel tests report
// their results on.
(() => {
  const api = globalThis.chrome;
  // Every content script entry loads this again into the same world.
  if (!api?.runtime?.id || globalThis.__wekSend) return;
  const inExtension = location.protocol === 'webkit-extension:';
  const backgroundPage = api.runtime.getManifest().background?.page;
  const isBackground = inExtension && (typeof document === 'undefined' || location.pathname === '/_generated_background_page.html'
    || location.pathname === `/${backgroundPage}`);
  const where = isBackground ? 'background' : inExtension ? location.pathname : `content ${location.href.slice(0, 120)}`;
  // WebKit's stacks leave out the message.
  const text = value => String(value instanceof Error ? `${value.name}: ${value.message}\n${value.stack}` : value?.stack || value?.message || value)
    .slice(0, 1500);
  const send = event => (inExtension
    ? api.runtime.sendNativeMessage('__APPLICATION_ID__', { where, ...event })
    : api.runtime.sendMessage({ __wekProbe: { where, ...event } })).catch(() => {});
  Object.defineProperty(globalThis, '__wekSend', { value: send });
  if (!inExtension) {
    addEventListener('error', event => send({ kind: 'error', message: text(event.error ?? event.message) }));
    addEventListener('unhandledrejection', event => send({ kind: 'rejection', message: text(event.reason) }));
    const original = console.error.bind(console);
    console.error = (...values) => { send({ kind: 'error', message: values.map(text).join(' ') }); original(...values); };
  }
  if (inExtension && !isBackground) {
    const close = window.close.bind(window);
    window.close = () => { send({ kind: 'windowClose' }); close(); };
  }
  if (isBackground) {
    api.runtime.onInstalled.addListener(details => send({ kind: 'installed', reason: details.reason }));
    api.runtime.onMessage.addListener(message => {
      if (message?.__wekProbe) api.runtime.sendNativeMessage('__APPLICATION_ID__', message.__wekProbe).catch(() => {});
    });
  }
})();
