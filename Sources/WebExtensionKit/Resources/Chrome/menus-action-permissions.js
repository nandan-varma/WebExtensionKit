// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// contextMenus, cookies, action, commands, permissions and i18n: members WebKit lacks.
fill(api.contextMenus, {
  ContextType: {
    ALL: 'all', PAGE: 'page', FRAME: 'frame', SELECTION: 'selection', LINK: 'link', EDITABLE: 'editable', IMAGE: 'image', VIDEO: 'video',
    AUDIO: 'audio', LAUNCHER: 'launcher', BROWSER_ACTION: 'browser_action', PAGE_ACTION: 'page_action', ACTION: 'action',
  },
  ItemType: { NORMAL: 'normal', CHECKBOX: 'checkbox', RADIO: 'radio', SEPARATOR: 'separator' },
  ACTION_MENU_TOP_LEVEL_LIMIT: 6,
});
fill(api.cookies, {
  OnChangedCause: { EVICTED: 'evicted', EXPIRED: 'expired', EXPLICIT: 'explicit', EXPIRED_OVERWRITE: 'expired_overwrite', OVERWRITE: 'overwrite' },
  SameSiteStatus: { NO_RESTRICTION: 'no_restriction', LAX: 'lax', STRICT: 'strict', UNSPECIFIED: 'unspecified' },
});
const badgeTextColors = new Map();
fill(api.action, {
  ...events('onUserSettingsChanged'),
  getUserSettings: answer({ isOnToolbar: true }),
  setBadgeTextColor: (details = {}, ...rest) => {
    badgeTextColors.set(details?.tabId ?? -1, details?.color ?? [255, 255, 255, 255]);
    return answer(undefined)(...rest);
  },
  getBadgeTextColor: (details = {}, ...rest) =>
    answer(badgeTextColors.get(details?.tabId ?? -1) ?? badgeTextColors.get(-1) ?? [255, 255, 255, 255])(...rest),
});
fill(manifest.commands ? ensure(api, 'commands') : api.commands, {
  ...events('onCommand'),
  getAll: (...args) => answer(Object.entries(manifest.commands ?? {}).map(([name, info]) => ({
    name, description: info?.description ?? '', shortcut: info?.suggested_key?.mac ?? info?.suggested_key?.default ?? '',
  })))(...args),
});
fill(api.permissions, {
  addHostAccessRequest: unsupported('permissions.addHostAccessRequest'),
  removeHostAccessRequest: unsupported('permissions.removeHostAccessRequest'),
});
fill(api.i18n, {
  detectLanguage: host('i18n.detectLanguage', text => ({ text: String(text ?? '') })),
});
if (api.storage) fill(api.storage, { AccessLevel: { TRUSTED_CONTEXTS: 'TRUSTED_CONTEXTS', TRUSTED_AND_UNTRUSTED_CONTEXTS: 'TRUSTED_AND_UNTRUSTED_CONTEXTS' } });
