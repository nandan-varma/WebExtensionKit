// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Namespaces the browser's ExtensionHost answers: notifications, identity, bookmarks, history, topSites, downloads,
// sessions, browsingData, idle, power, system, offscreen and more.
namespace('notifications', {
  ...hostEvents('notifications', 'onClicked', 'onClosed', 'onButtonClicked', 'onShowSettings', 'onPermissionLevelChanged'),
  TemplateType: { BASIC: 'basic', IMAGE: 'image', LIST: 'list', PROGRESS: 'progress' },
  PermissionLevel: { GRANTED: 'granted', DENIED: 'denied' },
  create: host('notifications.create', (idOrOptions, maybeOptions) => (typeof idOrOptions === 'string'
    ? { notificationId: idOrOptions, options: maybeOptions ?? {} } : { notificationId: '', options: idOrOptions ?? {} })),
  update: host('notifications.update', (notificationId, options) => ({ notificationId, options: options ?? {} })),
  clear: host('notifications.clear', notificationId => ({ notificationId })),
  getAll: host('notifications.getAll'),
  getPermissionLevel: host('notifications.getPermissionLevel'),
});
namespace('idle', {
  ...hostEvents('idle', 'onStateChanged'),
  IdleState: { ACTIVE: 'active', IDLE: 'idle', LOCKED: 'locked' },
  queryState: host('idle.queryState', detectionIntervalInSeconds => ({ detectionIntervalInSeconds })),
  setDetectionInterval: () => {},
  getAutoLockDelay: answer(0),
});
namespace('power', {
  Level: { SYSTEM: 'system', DISPLAY: 'display' },
  requestKeepAwake: level => { hostCall('power.requestKeepAwake', { level: level ?? 'system' }).catch(() => {}); },
  releaseKeepAwake: () => { hostCall('power.releaseKeepAwake').catch(() => {}); },
});
for (const part of ['cpu', 'memory', 'display', 'storage']) {
  if (!declared.has(`system.${part}`)) continue;
  held.add(ensure(api, 'system'));
  fill(ensure(api.system, part), { getInfo: host(`system.${part}.getInfo`) });
}
namespace('offscreen', {
  Reason: {
    TESTING: 'TESTING', AUDIO_PLAYBACK: 'AUDIO_PLAYBACK', IFRAME_SCRIPTING: 'IFRAME_SCRIPTING', DOM_SCRAPING: 'DOM_SCRAPING', BLOBS: 'BLOBS',
    DOM_PARSER: 'DOM_PARSER', USER_MEDIA: 'USER_MEDIA', DISPLAY_MEDIA: 'DISPLAY_MEDIA', WEB_RTC: 'WEB_RTC', CLIPBOARD: 'CLIPBOARD',
    LOCAL_STORAGE: 'LOCAL_STORAGE', WORKERS: 'WORKERS', BATTERY_STATUS: 'BATTERY_STATUS', MATCH_MEDIA: 'MATCH_MEDIA', GEOLOCATION: 'GEOLOCATION',
  },
  hasDocument: host('offscreen.hasDocument'),
  createDocument: host('offscreen.createDocument', parameters => parameters ?? {}),
  closeDocument: host('offscreen.closeDocument'),
});
namespace('identity', {
  ...hostEvents('identity', 'onSignInChanged'),
  AccountStatus: { SYNC: 'SYNC', ANY: 'ANY' },
  getRedirectURL: (path = '') => `https://${api.runtime.id}.chromiumapp.org/${String(path).replace(/^\//, '')}`,
  launchWebAuthFlow: host('identity.launchWebAuthFlow', details => details ?? {}),
  getAuthToken: unsupported('identity.getAuthToken'),
  removeCachedAuthToken: answer(undefined),
  clearAllCachedAuthTokens: answer(undefined),
  getAccounts: answer([]),
  getProfileUserInfo: answer({ email: '', id: '' }),
});
namespace('bookmarks', {
  ...hostEvents('bookmarks', 'onCreated', 'onRemoved', 'onChanged', 'onMoved', 'onChildrenReordered', 'onImportBegan', 'onImportEnded'),
  MAX_WRITE_OPERATIONS_PER_HOUR: 1000000,
  MAX_SUSTAINED_WRITE_OPERATIONS_PER_MINUTE: 1000000,
  getTree: host('bookmarks.getTree'),
  get: host('bookmarks.get', idOrList => ({ ids: Array.isArray(idOrList) ? idOrList : [idOrList] })),
  getSubTree: host('bookmarks.getSubTree', id => ({ ids: [id] })),
  getChildren: host('bookmarks.getChildren', id => ({ id })),
  getRecent: host('bookmarks.getRecent', numberOfItems => ({ numberOfItems })),
  search: host('bookmarks.search', query => ({ query: typeof query === 'string' ? query : (query?.query ?? query?.url ?? query?.title ?? '') })),
  create: host('bookmarks.create', bookmark => bookmark ?? {}),
  update: host('bookmarks.update', (id, changes) => ({ id, ...(changes ?? {}) })),
  move: host('bookmarks.move', (id, destination) => ({ id, ...(destination ?? {}) })),
  remove: host('bookmarks.remove', id => ({ id })),
  removeTree: host('bookmarks.removeTree', id => ({ id })),
});
namespace('history', {
  ...hostEvents('history', 'onVisited', 'onVisitRemoved'),
  TransitionType: api.webNavigation?.TransitionType,
  search: host('history.search', query => query ?? {}),
  getVisits: answer([]),
  addUrl: answer(undefined),
  deleteUrl: host('history.deleteUrl', details => details ?? {}),
  deleteAll: host('history.deleteAll'),
  deleteRange: host('history.deleteRange', range => range ?? {}),
});
namespace('topSites', { get: host('topSites.get') });
namespace('downloads', {
  ...hostEvents('downloads', 'onCreated', 'onErased', 'onChanged', 'onDeterminingFilename'),
  FilenameConflictAction: { UNIQUIFY: 'uniquify', OVERWRITE: 'overwrite', PROMPT: 'prompt' },
  State: { IN_PROGRESS: 'in_progress', INTERRUPTED: 'interrupted', COMPLETE: 'complete' },
  search: host('downloads.search', query => query ?? {}),
  download: host('downloads.download', options => options ?? {}),
  pause: unsupported('downloads.pause'),
  resume: unsupported('downloads.resume'),
  cancel: unsupported('downloads.cancel'),
  open: unsupported('downloads.open'),
  show: unsupported('downloads.show'),
  showDefaultFolder: unsupported('downloads.showDefaultFolder'),
  erase: answer([]),
  setUiOptions: answer(undefined),
});
namespace('sessions', {
  ...hostEvents('sessions', 'onChanged'),
  MAX_SESSION_RESULTS: 25,
  getRecentlyClosed: host('sessions.getRecentlyClosed', filter => (filter && typeof filter === 'object' ? filter : {})),
  getDevices: answer([]),
  restore: host('sessions.restore', sessionId => (typeof sessionId === 'string' ? { sessionId } : {})),
});
const removeData = types => host('browsingData.remove', options => ({ since: options?.since ?? 0, types }));
namespace('browsingData', {
  settings: answer({ options: { since: 0 }, dataToRemove: {}, dataRemovalPermitted: { history: true, cookies: true, cache: true, localStorage: true } }),
  remove: host('browsingData.remove', (options, dataToRemove) => ({
    since: options?.since ?? 0, types: Object.entries(dataToRemove ?? {}).filter(([, value]) => value).map(([key]) => key),
  })),
  removeHistory: removeData(['history']),
  removeCookies: removeData(['cookies']),
  removeCache: removeData(['cache']),
  removeLocalStorage: removeData(['localStorage']),
  removeDownloads: answer(undefined),
  removeFormData: answer(undefined),
  removePasswords: answer(undefined),
});
