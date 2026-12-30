// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// webRequest: Chrome's enums, and filters with ws:// and wss:// patterns, which WebKit rejects whole.
const resourceType = {
  MAIN_FRAME: 'main_frame', SUB_FRAME: 'sub_frame', STYLESHEET: 'stylesheet', SCRIPT: 'script', IMAGE: 'image', FONT: 'font',
  OBJECT: 'object', XMLHTTPREQUEST: 'xmlhttprequest', PING: 'ping', CSP_REPORT: 'csp_report', MEDIA: 'media', WEBSOCKET: 'websocket',
  OTHER: 'other',
};
fill(api.webRequest, {
  ...events('onActionIgnored'),
  ResourceType: resourceType,
  OnBeforeRequestOptions: { BLOCKING: 'blocking', REQUEST_BODY: 'requestBody', EXTRA_HEADERS: 'extraHeaders' },
  OnBeforeSendHeadersOptions: { REQUEST_HEADERS: 'requestHeaders', BLOCKING: 'blocking', EXTRA_HEADERS: 'extraHeaders' },
  OnSendHeadersOptions: { REQUEST_HEADERS: 'requestHeaders', EXTRA_HEADERS: 'extraHeaders' },
  OnHeadersReceivedOptions: { BLOCKING: 'blocking', RESPONSE_HEADERS: 'responseHeaders', EXTRA_HEADERS: 'extraHeaders' },
  OnAuthRequiredOptions: { RESPONSE_HEADERS: 'responseHeaders', BLOCKING: 'blocking', ASYNC_BLOCKING: 'asyncBlocking', EXTRA_HEADERS: 'extraHeaders' },
  OnResponseStartedOptions: { RESPONSE_HEADERS: 'responseHeaders', EXTRA_HEADERS: 'extraHeaders' },
  OnBeforeRedirectOptions: { RESPONSE_HEADERS: 'responseHeaders', EXTRA_HEADERS: 'extraHeaders' },
  OnCompletedOptions: { RESPONSE_HEADERS: 'responseHeaders', EXTRA_HEADERS: 'extraHeaders' },
  OnErrorOccurredOptions: { EXTRA_HEADERS: 'extraHeaders' },
  MAX_HANDLER_BEHAVIOR_CHANGED_CALLS_PER_10_MINUTES: 20,
  handlerBehaviorChanged: answer(undefined),
});
// WebKit's match pattern parser rejects ws:// and wss:// patterns, and the whole filter with them.
if (api.webRequest) {
  const socketPattern = /^wss?:\/\//i;
  for (const name of ['onBeforeRequest', 'onBeforeSendHeaders', 'onSendHeaders', 'onHeadersReceived', 'onAuthRequired',
    'onResponseStarted', 'onBeforeRedirect', 'onCompleted', 'onErrorOccurred']) {
    const target = api.webRequest[name];
    if (!target || typeof target.addListener !== 'function') continue;
    held.add(target);
    const add = target.addListener.bind(target);
    const remove = target.removeListener.bind(target);
    const has = target.hasListener.bind(target);
    const sockets = new Set();
    define(target, 'addListener', (listener, filter, ...rest) => {
      if (!Array.isArray(filter?.urls) || !filter.urls.some(url => socketPattern.test(url))) return add(listener, filter, ...rest);
      const urls = filter.urls.filter(url => !socketPattern.test(url));
      if (urls.length === 0) { sockets.add(listener); return; }
      return add(listener, { ...filter, urls }, ...rest);
    });
    define(target, 'removeListener', listener => { sockets.delete(listener); return remove(listener); });
    define(target, 'hasListener', listener => sockets.has(listener) || has(listener));
  }
}
