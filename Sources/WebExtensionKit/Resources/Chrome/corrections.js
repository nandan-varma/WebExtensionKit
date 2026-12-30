// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Where WebKit's answer differs from Chrome's documented one.
// tabs.getCurrent: Chrome gives the tab only to a page shown in that tab, and undefined to a popup.
if (typeof document !== 'undefined') {
  wrap(api.tabs, 'getCurrent', native => callback => {
    const page = url => url?.split('#')[0];
    const result = Promise.resolve(native()).then(tab => (tab && tab.url !== undefined && page(tab.url) !== page(location.href) ? undefined : tab));
    return settle(result, callback);
  });
}

// permissions: Chrome permissions WebKit doesn't know never throw. contains() is true for a browser-backed
// permission the manifest requires; request() and remove() of unknown ones answer false.
const bridged = new Set(['bookmarks', 'browsingData', 'downloads', 'fontSettings', 'history', 'identity', 'idle',
  'management', 'notifications', 'offscreen', 'power', 'privacy', 'sessions', 'sidePanel', 'system.cpu', 'system.display',
  'system.memory', 'system.storage', 'tabGroups', 'topSites', 'tts']);
const unknownToWebKit = new Set([...bridged,
  'accessibilityFeatures.modify', 'accessibilityFeatures.read', 'audio', 'background', 'certificateProvider', 'clipboardRead',
  'contentSettings', 'debugger', 'declarativeContent', 'desktopCapture', 'documentScan', 'downloads.open', 'downloads.ui', 'enterprise.deviceAttributes',
  'enterprise.hardwarePlatform', 'enterprise.networkingAttributes', 'enterprise.platformKeys', 'favicon', 'fileBrowserHandler',
  'fileSystemProvider', 'gcm', 'geolocation', 'identity.email', 'loginState', 'pageCapture', 'platformKeys', 'printerProvider',
  'printing', 'printingMetrics', 'processes', 'proxy', 'readingList', 'search', 'tabCapture', 'ttsEngine', 'userScripts', 'vpnProvider',
  'wallpaper', 'webAuthenticationProxy', 'webRequestAuthProvider', 'webRequestBlocking']);
const wrapPermissions = (name, allow) => wrap(api.permissions, name, native => (details, callback) => {
  const permissions = Array.isArray(details?.permissions) ? details.permissions : [];
  const unknown = permissions.filter(permission => unknownToWebKit.has(permission));
  if (unknown.length === 0) return typeof callback === 'function' ? native(details, callback) : native(details);
  if (!allow(unknown)) return settle(Promise.resolve(false), callback);
  const known = permissions.filter(permission => !unknownToWebKit.has(permission));
  const origins = Array.isArray(details?.origins) ? details.origins : [];
  if (known.length === 0 && origins.length === 0) return settle(Promise.resolve(true), callback);
  const next = { ...details, permissions: known };
  return typeof callback === 'function' ? native(next, callback) : native(next);
});
wrapPermissions('contains', unknown => unknown.every(permission => bridged.has(permission) && requiredPermissions.has(permission)));
wrapPermissions('request', () => false);
wrapPermissions('remove', () => false);
