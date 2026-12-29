// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Chrome extension APIs that WebKit doesn't have yet, so extensions built for Chrome start instead of failing
// on their first missing name. WebExtensionKit adds this file to each extension at install and loads it before the
// extension's background script and pages (see ExtensionCompatibility.swift). It never replaces anything
// WebKit provides. Constants carry Chrome's values. Events WebKit never fires keep their listeners and never
// call them. Functions the browser can't perform reject with an error that says so.
(() => {
  const api = globalThis.chrome;
  if (!api || !api.runtime || api.runtime.__webExtensionKit) return;
  Object.defineProperty(api.runtime, '__webExtensionKit', { value: true });
  const manifest = api.runtime.getManifest();
  const declared = new Set([...(manifest.permissions ?? []), ...(manifest.optional_permissions ?? [])]);

  // Extension pages and the background identify as Chrome, as the extension was written for it. Content
  // scripts aren't changed.
  if (location.protocol === 'webkit-extension:' && !navigator.userAgent.includes('Chrome/')) {
    const userAgent = `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/__CHROME_VERSION__ Safari/537.36`;
    Object.defineProperty(Object.getPrototypeOf(navigator), 'userAgent', { get: () => userAgent, configurable: true });
  }

  const event = () => {
    const listeners = new Set();
    return {
      addListener: listener => { listeners.add(listener); },
      removeListener: listener => { listeners.delete(listener); },
      hasListener: listener => listeners.has(listener),
      hasListeners: () => listeners.size > 0,
    };
  };
  const callbackOf = args => (typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null);
  // Each caller gets its own copy, as from a real API call.
  const answer = value => (...args) => {
    const callback = callbackOf(args);
    if (callback) { queueMicrotask(() => callback(structuredClone(value))); return; }
    return Promise.resolve(structuredClone(value));
  };
  // A callback hears of a failure through runtime.lastError, as in Chrome.
  const failWithLastError = (callback, error) => {
    Object.defineProperty(api.runtime, 'lastError', { value: { message: error.message }, configurable: true });
    try { callback(); } finally { delete api.runtime.lastError; }
  };
  const unsupported = name => (...args) => {
    const error = new Error(`${name}() isn't supported in __BROWSER_NAME__.`);
    const callback = callbackOf(args);
    if (!callback) return Promise.reject(error);
    queueMicrotask(() => failWithLastError(callback, error));
  };
  // WebKit makes namespace objects on demand and can collect one nobody holds, which drops what this
  // file added to it. Holding every patched object from the global object keeps the same one in use.
  const patched = new Set();
  Object.defineProperty(globalThis, Symbol('webExtensionKit'), { value: patched });
  const fill = (target, values) => {
    if (!target) return;
    patched.add(target);
    for (const [key, value] of Object.entries(values)) {
      if (!(key in target)) target[key] = value;
    }
  };
  const events = (...names) => Object.fromEntries(names.map(name => [name, event()]));
  const namespace = (name, values) => {
    if (declared.has(name) && !(name in api)) api[name] = {};
    fill(api[name], values);
  };

  fill(api.runtime, {
    ...events('onUpdateAvailable', 'onRestartRequired', 'onSuspend', 'onSuspendCanceled', 'onUserScriptMessage'),
    OnInstalledReason: { INSTALL: 'install', UPDATE: 'update', CHROME_UPDATE: 'chrome_update', SHARED_MODULE_UPDATE: 'shared_module_update' },
    OnRestartRequiredReason: { APP_UPDATE: 'app_update', OS_UPDATE: 'os_update', PERIODIC: 'periodic' },
    PlatformOs: { MAC: 'mac', WIN: 'win', ANDROID: 'android', CROS: 'cros', LINUX: 'linux', OPENBSD: 'openbsd', FUCHSIA: 'fuchsia' },
    PlatformArch: { ARM: 'arm', ARM64: 'arm64', X86_32: 'x86-32', X86_64: 'x86-64', MIPS: 'mips', MIPS64: 'mips64', RISCV64: 'riscv64' },
    ContextType: { TAB: 'TAB', POPUP: 'POPUP', BACKGROUND: 'BACKGROUND', OFFSCREEN_DOCUMENT: 'OFFSCREEN_DOCUMENT', SIDE_PANEL: 'SIDE_PANEL', DEVELOPER_TOOLS: 'DEVELOPER_TOOLS' },
    RequestUpdateCheckStatus: { THROTTLED: 'throttled', NO_UPDATE: 'no_update', UPDATE_AVAILABLE: 'update_available' },
    // The browser checks the Chrome Web Store for updates itself.
    requestUpdateCheck: answer({ status: 'no_update' }),
    restart: unsupported('runtime.restart'),
    restartAfterDelay: unsupported('runtime.restartAfterDelay'),
    // The browser has no offscreen documents or side panels, so there are never any of those to list.
    getContexts: (filter = {}, ...rest) => {
      const types = filter.contextTypes ?? [];
      const none = types.length > 0 && types.every(type => type === 'OFFSCREEN_DOCUMENT' || type === 'SIDE_PANEL');
      return none ? answer([])(...rest) : unsupported('runtime.getContexts')(filter, ...rest);
    },
  });

  const windowType = { NORMAL: 'normal', POPUP: 'popup', PANEL: 'panel', APP: 'app', DEVTOOLS: 'devtools' };
  fill(api.tabs, {
    ...events('onZoomChange'),
    TAB_INDEX_NONE: -1,
    TabStatus: { UNLOADED: 'unloaded', LOADING: 'loading', COMPLETE: 'complete' },
    MutedInfoReason: { USER: 'user', CAPTURE: 'capture', EXTENSION: 'extension' },
    ZoomSettingsMode: { AUTOMATIC: 'automatic', MANUAL: 'manual', DISABLED: 'disabled' },
    ZoomSettingsScope: { PER_ORIGIN: 'per-origin', PER_TAB: 'per-tab' },
    WindowType: windowType,
    discard: unsupported('tabs.discard'),
    group: unsupported('tabs.group'),
    ungroup: unsupported('tabs.ungroup'),
    highlight: unsupported('tabs.highlight'),
    getZoomSettings: unsupported('tabs.getZoomSettings'),
    setZoomSettings: unsupported('tabs.setZoomSettings'),
  });
  fill(api.windows, {
    ...events('onBoundsChanged'),
    WindowType: windowType,
    WindowState: { NORMAL: 'normal', MINIMIZED: 'minimized', MAXIMIZED: 'maximized', FULLSCREEN: 'fullscreen', LOCKED_FULLSCREEN: 'locked-fullscreen' },
    CreateType: { NORMAL: 'normal', POPUP: 'popup', PANEL: 'panel' },
  });
  fill(api.webNavigation, {
    ...events('onHistoryStateUpdated', 'onReferenceFragmentUpdated', 'onTabReplaced', 'onCreatedNavigationTarget'),
    TransitionType: {
      LINK: 'link', TYPED: 'typed', AUTO_BOOKMARK: 'auto_bookmark', AUTO_SUBFRAME: 'auto_subframe', MANUAL_SUBFRAME: 'manual_subframe',
      GENERATED: 'generated', START_PAGE: 'start_page', FORM_SUBMIT: 'form_submit', RELOAD: 'reload', KEYWORD: 'keyword', KEYWORD_GENERATED: 'keyword_generated',
    },
    TransitionQualifier: { CLIENT_REDIRECT: 'client_redirect', SERVER_REDIRECT: 'server_redirect', FORWARD_BACK: 'forward_back', FROM_ADDRESS_BAR: 'from_address_bar' },
  });

  // Only the resource types WebKit accepts: extensions pass every value of this enum as a request filter.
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
    // WebKit keeps no cache of listener results, so there is nothing to flush.
    handlerBehaviorChanged: answer(undefined),
  });
  fill(api.declarativeNetRequest, {
    ...events('onRuleMatchedDebug'),
    ResourceType: resourceType,
    RuleActionType: { BLOCK: 'block', REDIRECT: 'redirect', ALLOW: 'allow', UPGRADE_SCHEME: 'upgradeScheme', MODIFY_HEADERS: 'modifyHeaders', ALLOW_ALL_REQUESTS: 'allowAllRequests' },
    HeaderOperation: { APPEND: 'append', SET: 'set', REMOVE: 'remove' },
    DomainType: { FIRST_PARTY: 'firstParty', THIRD_PARTY: 'thirdParty' },
    RequestMethod: { CONNECT: 'connect', DELETE: 'delete', GET: 'get', HEAD: 'head', OPTIONS: 'options', PATCH: 'patch', POST: 'post', PUT: 'put', OTHER: 'other' },
    DYNAMIC_RULESET_ID: '_dynamic',
    SESSION_RULESET_ID: '_session',
    getAvailableStaticRuleCount: unsupported('declarativeNetRequest.getAvailableStaticRuleCount'),
    updateStaticRules: unsupported('declarativeNetRequest.updateStaticRules'),
    getDisabledRuleIds: unsupported('declarativeNetRequest.getDisabledRuleIds'),
    testMatchOutcome: unsupported('declarativeNetRequest.testMatchOutcome'),
  });
  if (api.declarativeNetRequest && !('MAX_NUMBER_OF_DYNAMIC_RULES' in api.declarativeNetRequest)) {
    api.declarativeNetRequest.MAX_NUMBER_OF_DYNAMIC_RULES = api.declarativeNetRequest.MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES;
  }
  fill(api.scripting, {
    ExecutionWorld: { ISOLATED: 'ISOLATED', MAIN: 'MAIN' },
    StyleOrigin: { AUTHOR: 'AUTHOR', USER: 'USER' },
  });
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
  fill(api.action, {
    ...events('onUserSettingsChanged'),
    // The browser shows every extension's button in its toolbar.
    getUserSettings: answer({ isOnToolbar: true }),
  });
  fill(api.permissions, { addHostAccessRequest: unsupported('permissions.addHostAccessRequest') });
  fill(api.i18n, { detectLanguage: unsupported('i18n.detectLanguage') });

  if (api.storage) {
    fill(api.storage, { AccessLevel: { TRUSTED_CONTEXTS: 'TRUSTED_CONTEXTS', TRUSTED_AND_UNTRUSTED_CONTEXTS: 'TRUSTED_AND_UNTRUSTED_CONTEXTS' } });
    // No administrator policy applies, so managed storage is empty.
    const readOnly = name => unsupported(`storage.managed.${name}`);
    fill(api.storage, {
      managed: {
        get: answer({}), getBytesInUse: answer(0), getKeys: answer([]),
        set: readOnly('set'), remove: readOnly('remove'), clear: readOnly('clear'), setAccessLevel: readOnly('setAccessLevel'),
        onChanged: event(),
      },
    });
  }

  // Namespaces WebKit lacks entirely, added only for extensions that declare the permission.
  namespace('notifications', {
    ...events('onClicked', 'onClosed', 'onButtonClicked', 'onShowSettings', 'onPermissionLevelChanged'),
    TemplateType: { BASIC: 'basic', IMAGE: 'image', LIST: 'list', PROGRESS: 'progress' },
    PermissionLevel: { GRANTED: 'granted', DENIED: 'denied' },
    getPermissionLevel: answer('denied'),
    getAll: answer({}),
    clear: answer(false),
    create: unsupported('notifications.create'),
    update: unsupported('notifications.update'),
  });
  namespace('idle', {
    ...events('onStateChanged'),
    IdleState: { ACTIVE: 'active', IDLE: 'idle', LOCKED: 'locked' },
    queryState: unsupported('idle.queryState'),
    // onStateChanged never fires, so the interval has nothing to change.
    setDetectionInterval: () => {},
    getAutoLockDelay: unsupported('idle.getAutoLockDelay'),
  });
  namespace('offscreen', {
    Reason: {
      TESTING: 'TESTING', AUDIO_PLAYBACK: 'AUDIO_PLAYBACK', IFRAME_SCRIPTING: 'IFRAME_SCRIPTING', DOM_SCRAPING: 'DOM_SCRAPING', BLOBS: 'BLOBS',
      DOM_PARSER: 'DOM_PARSER', USER_MEDIA: 'USER_MEDIA', DISPLAY_MEDIA: 'DISPLAY_MEDIA', WEB_RTC: 'WEB_RTC', CLIPBOARD: 'CLIPBOARD',
      LOCAL_STORAGE: 'LOCAL_STORAGE', WORKERS: 'WORKERS', BATTERY_STATUS: 'BATTERY_STATUS', MATCH_MEDIA: 'MATCH_MEDIA', GEOLOCATION: 'GEOLOCATION',
    },
    hasDocument: answer(false),
    createDocument: unsupported('offscreen.createDocument'),
    closeDocument: unsupported('offscreen.closeDocument'),
  });
  namespace('identity', {
    ...events('onSignInChanged'),
    getRedirectURL: (path = '') => `https://${api.runtime.id}.chromiumapp.org/${path}`,
    launchWebAuthFlow: unsupported('identity.launchWebAuthFlow'),
    getAuthToken: unsupported('identity.getAuthToken'),
    getProfileUserInfo: answer({ email: '', id: '' }),
  });

  // chrome.management.getSelf needs no permission in Chrome.
  const optionsPage = manifest.options_ui?.page ?? manifest.options_page;
  if (!('management' in api)) api.management = {};
  fill(api.management, {
    ...events('onInstalled', 'onUninstalled', 'onEnabled', 'onDisabled'),
    getSelf: answer({
      id: api.runtime.id, name: manifest.name, shortName: manifest.short_name ?? manifest.name,
      description: manifest.description ?? '', version: manifest.version, versionName: manifest.version_name,
      enabled: true, mayDisable: true, installType: 'normal', type: 'extension', isApp: false, offlineEnabled: false,
      homepageUrl: manifest.homepage_url ?? '', optionsUrl: optionsPage ? api.runtime.getURL(optionsPage) : '',
      permissions: manifest.permissions ?? [], hostPermissions: manifest.host_permissions ?? [], icons: [],
    }),
  });

  // Where WebKit answers differently from Chrome, WebKit's own function is wrapped to give Chrome's answer.

  // tabs.getCurrent: Chrome gives the tab only to a page shown in that tab, and undefined to a popup. WebKit
  // gives a popup the tab it opened over, so a popup that checks "am I in a tab?" (as Proton Pass does to pick
  // its size) takes the tab layout.
  if (typeof document !== 'undefined' && typeof api.tabs?.getCurrent === 'function') {
    const getCurrent = api.tabs.getCurrent.bind(api.tabs);
    const page = url => url?.split('#')[0];
    const ownTab = tab => (tab && tab.url !== undefined && page(tab.url) !== page(location.href) ? undefined : tab);
    patched.add(api.tabs);
    api.tabs.getCurrent = callback => {
      const result = getCurrent().then(ownTab);
      if (typeof callback !== 'function') return result;
      result.then(tab => callback(tab), error => failWithLastError(callback, error));
    };
  }
})();
