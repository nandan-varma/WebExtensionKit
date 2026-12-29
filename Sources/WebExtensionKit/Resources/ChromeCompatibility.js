// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Chrome extension APIs that WebKit doesn't have yet, so extensions built for Chrome run on WebKit.
// WebExtensionKit adds this file to each extension at load time and runs it before the extension's background
// script and pages (see ExtensionCompatibility.swift). It never replaces anything WebKit provides except where
// WebKit's answer diverges from Chrome's documented behavior. Host-backed APIs route through ExtensionHostBridge
// over native messaging (`__HOST_APP_ID__`).
(() => {
  const roots = [globalThis.chrome, globalThis.browser].filter((v, i, a) => v && v.runtime && a.indexOf(v) === i);
  if (roots.length === 0) return;
  const primary = roots[0];
  if (primary.runtime.__webExtensionKit) return;
  Object.defineProperty(primary.runtime, '__webExtensionKit', { value: true });

  // Extension pages and the background identify as Chrome, as the extension was written for it. Content
  // scripts aren't changed.
  if (location.protocol === 'webkit-extension:' && !navigator.userAgent.includes('Chrome/')) {
    const userAgent = `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/__CHROME_VERSION__ Safari/537.36`;
    Object.defineProperty(Object.getPrototypeOf(navigator), 'userAgent', { get: () => userAgent, configurable: true });
  }

  // WebKit makes namespace objects on demand and can collect one nobody holds, which drops what this
  // file added to it. Holding every patched object from the global object keeps the same one in use.
  const patched = new Set();
  Object.defineProperty(globalThis, Symbol('webExtensionKit'), { value: patched });

  const bridgePermissions = new Set([
    'bookmarks', 'browsingData', 'downloads', 'history', 'identity', 'idle', 'management',
    'notifications', 'offscreen', 'power', 'sessions', 'system.cpu', 'system.display',
    'system.memory', 'system.storage', 'topSites',
  ]);

  const chromeOnlyPermissions = new Set([
    ...bridgePermissions,
    'accessibilityFeatures.modify', 'accessibilityFeatures.read', 'audio', 'background',
    'certificateProvider', 'clipboardRead', 'contentSettings', 'debugger', 'declarativeContent',
    'desktopCapture', 'documentScan', 'downloads.open', 'downloads.ui', 'enterprise.deviceAttributes',
    'enterprise.hardwarePlatform', 'enterprise.networkingAttributes', 'enterprise.platformKeys', 'favicon',
    'fileBrowserHandler', 'fileSystemProvider', 'fontSettings', 'gcm', 'geolocation', 'identity.email',
    'loginState', 'pageCapture', 'platformKeys', 'printerProvider', 'printing', 'printingMetrics',
    'privacy', 'processes', 'proxy', 'readingList', 'runtime', 'search', 'sidePanel', 'tabCapture',
    'tabGroups', 'tts', 'ttsEngine', 'userScripts', 'vpnProvider', 'wallpaper',
    'webAuthenticationProxy', 'webRequestAuthProvider', 'webRequestBlocking',
  ]);

  const badgeTextColors = new Map();

  for (const api of roots) {
    patchAPI(api);
  }

  function patchAPI(api) {
    const manifest = api.runtime.getManifest();
    const requiredPermissions = new Set(manifest.permissions ?? []);
    const declared = new Set([...requiredPermissions, ...(manifest.optional_permissions ?? [])]);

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
    const answer = value => (...args) => {
      const callback = callbackOf(args);
      if (callback) { queueMicrotask(() => callback(structuredClone(value))); return; }
      return Promise.resolve(structuredClone(value));
    };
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
    const hostCall = (method, params = {}, callback = null) => {
      const promise = new Promise((resolve, reject) => {
        try {
          const result = api.runtime.sendNativeMessage('__HOST_APP_ID__', { method, params });
          Promise.resolve(result).then(reply => {
            if (reply && typeof reply === 'object' && 'error' in reply) {
              reject(new Error(String(reply.error)));
            } else if (reply && typeof reply === 'object' && 'value' in reply) {
              resolve(reply.value === null ? undefined : reply.value);
            } else {
              resolve(reply);
            }
          }, reject);
        } catch (error) {
          reject(error);
        }
      });
      if (typeof callback !== 'function') return promise;
      promise.then(value => callback(value), error => failWithLastError(callback, error));
    };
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

    // MARK: runtime
    fill(api.runtime, {
      ...events('onUpdateAvailable', 'onRestartRequired', 'onSuspend', 'onSuspendCanceled', 'onUserScriptMessage',
        'onBrowserUpdateAvailable', 'onConnectNative', 'onEnabled', 'onExtensionLoaded', 'onUserScriptConnect'),
      OnInstalledReason: { INSTALL: 'install', UPDATE: 'update', CHROME_UPDATE: 'chrome_update', SHARED_MODULE_UPDATE: 'shared_module_update' },
      OnRestartRequiredReason: { APP_UPDATE: 'app_update', OS_UPDATE: 'os_update', PERIODIC: 'periodic' },
      PlatformOs: { MAC: 'mac', WIN: 'win', ANDROID: 'android', CROS: 'cros', LINUX: 'linux', OPENBSD: 'openbsd', FUCHSIA: 'fuchsia' },
      PlatformArch: { ARM: 'arm', ARM64: 'arm64', X86_32: 'x86-32', X86_64: 'x86-64', MIPS: 'mips', MIPS64: 'mips64', RISCV64: 'riscv64' },
      ContextType: { TAB: 'TAB', POPUP: 'POPUP', BACKGROUND: 'BACKGROUND', OFFSCREEN_DOCUMENT: 'OFFSCREEN_DOCUMENT', SIDE_PANEL: 'SIDE_PANEL', DEVELOPER_TOOLS: 'DEVELOPER_TOOLS' },
      RequestUpdateCheckStatus: { THROTTLED: 'throttled', NO_UPDATE: 'no_update', UPDATE_AVAILABLE: 'update_available' },
      requestUpdateCheck: answer({ status: 'no_update' }),
      restart: unsupported('runtime.restart'),
      restartAfterDelay: unsupported('runtime.restartAfterDelay'),
      getContexts: (filter = {}, ...rest) => hostCall('runtime.getContexts', filter ?? {}, callbackOf(rest)),
    });

    // MARK: extension (legacy MV2 compatibility)
    if (!('extension' in api)) api.extension = {};
    fill(api.extension, {
      getURL: path => api.runtime.getURL(path),
      inIncognitoContext: false,
      isAllowedIncognitoAccess: answer(false),
      isAllowedFileSchemeAccess: answer(false),
      getViews: () => [],
      getBackgroundPage: () => null,
    });

    // MARK: tabs & windows & webNavigation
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

    // MARK: webRequest & declarativeNetRequest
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
    fill(api.declarativeNetRequest, {
      ...events('onRuleMatchedDebug'),
      ResourceType: resourceType,
      RuleActionType: { BLOCK: 'block', REDIRECT: 'redirect', ALLOW: 'allow', UPGRADE_SCHEME: 'upgradeScheme', MODIFY_HEADERS: 'modifyHeaders', ALLOW_ALL_REQUESTS: 'allowAllRequests' },
      HeaderOperation: { APPEND: 'append', SET: 'set', REMOVE: 'remove' },
      DomainType: { FIRST_PARTY: 'firstParty', THIRD_PARTY: 'thirdParty' },
      RequestMethod: { CONNECT: 'connect', DELETE: 'delete', GET: 'get', HEAD: 'head', OPTIONS: 'options', PATCH: 'patch', POST: 'post', PUT: 'put', OTHER: 'other' },
      DYNAMIC_RULESET_ID: '_dynamic',
      SESSION_RULESET_ID: '_session',
      MAX_NUMBER_OF_REGEX_RULES: 1000,
      MAX_NUMBER_OF_SESSION_RULES: 5000,
      MAX_NUMBER_OF_STATIC_RULESETS: 100,
      MAX_NUMBER_OF_ENABLED_STATIC_RULESETS: 50,
      GUARANTEED_MINIMUM_STATIC_RULES: 30000,
      MAX_NUMBER_OF_UNSAFE_DYNAMIC_RULES: 5000,
      MAX_NUMBER_OF_UNSAFE_SESSION_RULES: 5000,
      getAvailableStaticRuleCount: unsupported('declarativeNetRequest.getAvailableStaticRuleCount'),
      updateStaticRules: unsupported('declarativeNetRequest.updateStaticRules'),
      getDisabledRuleIds: unsupported('declarativeNetRequest.getDisabledRuleIds'),
      testMatchOutcome: unsupported('declarativeNetRequest.testMatchOutcome'),
    });
    if (api.declarativeNetRequest && !('MAX_NUMBER_OF_DYNAMIC_RULES' in api.declarativeNetRequest)) {
      api.declarativeNetRequest.MAX_NUMBER_OF_DYNAMIC_RULES = api.declarativeNetRequest.MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES ?? 30000;
    }

    // MARK: scripting, contextMenus, cookies, action, commands, permissions, i18n, storage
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
      getUserSettings: answer({ isOnToolbar: true }),
      setBadgeTextColor: (details = {}, ...rest) => {
        badgeTextColors.set(details?.tabId ?? -1, details?.color ?? [255, 255, 255, 255]);
        return answer(undefined)(...rest);
      },
      getBadgeTextColor: (details = {}, ...rest) => {
        const color = badgeTextColors.get(details?.tabId ?? -1) ?? badgeTextColors.get(-1) ?? [255, 255, 255, 255];
        return answer(color)(...rest);
      },
    });
    if (manifest.commands && !('commands' in api)) api.commands = {};
    fill(api.commands, {
      ...events('onCommand'),
      getAll: (...args) => {
        const list = Object.entries(manifest.commands ?? {}).map(([name, info]) => ({
          name,
          description: info?.description ?? '',
          shortcut: info?.suggested_key?.mac ?? info?.suggested_key?.default ?? '',
        }));
        return answer(list)(...args);
      },
    });
    fill(api.permissions, {
      addHostAccessRequest: unsupported('permissions.addHostAccessRequest'),
      removeHostAccessRequest: unsupported('permissions.removeHostAccessRequest'),
    });
    fill(api.i18n, {
      detectLanguage: (text, ...rest) => hostCall('i18n.detectLanguage', { text: String(text ?? '') }, callbackOf(rest)),
    });

    if (api.storage) {
      fill(api.storage, { AccessLevel: { TRUSTED_CONTEXTS: 'TRUSTED_CONTEXTS', TRUSTED_AND_UNTRUSTED_CONTEXTS: 'TRUSTED_AND_UNTRUSTED_CONTEXTS' } });
      const readOnly = name => unsupported(`storage.managed.${name}`);
      fill(api.storage, {
        managed: {
          get: answer({}), getBytesInUse: answer(0), getKeys: answer([]),
          set: readOnly('set'), remove: readOnly('remove'), clear: readOnly('clear'), setAccessLevel: readOnly('setAccessLevel'),
          onChanged: event(),
        },
      });
    }

    // MARK: Host-backed namespaces (permission-gated)
    namespace('notifications', {
      ...events('onClicked', 'onClosed', 'onButtonClicked', 'onShowSettings', 'onPermissionLevelChanged'),
      TemplateType: { BASIC: 'basic', IMAGE: 'image', LIST: 'list', PROGRESS: 'progress' },
      PermissionLevel: { GRANTED: 'granted', DENIED: 'denied' },
      create: (idOrOptions, optionsOrCallback, maybeCallback) => {
        const hasID = typeof idOrOptions === 'string';
        const notificationId = hasID ? idOrOptions : '';
        const options = hasID ? optionsOrCallback : idOrOptions;
        const callback = hasID ? maybeCallback : optionsOrCallback;
        return hostCall('notifications.create', { notificationId, options: options ?? {} }, typeof callback === 'function' ? callback : null);
      },
      update: (notificationId, options, callback) =>
        hostCall('notifications.update', { notificationId, options: options ?? {} }, typeof callback === 'function' ? callback : null),
      clear: (notificationId, callback) =>
        hostCall('notifications.clear', { notificationId }, typeof callback === 'function' ? callback : null),
      getAll: (...args) => hostCall('notifications.getAll', {}, callbackOf(args)),
      getPermissionLevel: (...args) => hostCall('notifications.getPermissionLevel', {}, callbackOf(args)),
    });

    namespace('idle', {
      ...events('onStateChanged'),
      IdleState: { ACTIVE: 'active', IDLE: 'idle', LOCKED: 'locked' },
      queryState: (detectionIntervalInSeconds, ...rest) =>
        hostCall('idle.queryState', { detectionIntervalInSeconds }, callbackOf(rest)),
      setDetectionInterval: () => {},
      getAutoLockDelay: answer(0),
    });

    namespace('power', {
      Level: { SYSTEM: 'system', DISPLAY: 'display' },
      requestKeepAwake: level => { hostCall('power.requestKeepAwake', { level: level ?? 'system' }).catch(() => {}); },
      releaseKeepAwake: () => { hostCall('power.releaseKeepAwake', {}).catch(() => {}); },
    });

    for (const sub of ['cpu', 'memory', 'display', 'storage']) {
      if (declared.has(`system.${sub}`)) {
        if (!('system' in api)) api.system = {};
        patched.add(api.system);
        if (!(sub in api.system)) api.system[sub] = {};
        fill(api.system[sub], {
          getInfo: (...args) => hostCall(`system.${sub}.getInfo`, {}, callbackOf(args)),
        });
      }
    }

    namespace('offscreen', {
      Reason: {
        TESTING: 'TESTING', AUDIO_PLAYBACK: 'AUDIO_PLAYBACK', IFRAME_SCRIPTING: 'IFRAME_SCRIPTING', DOM_SCRAPING: 'DOM_SCRAPING', BLOBS: 'BLOBS',
        DOM_PARSER: 'DOM_PARSER', USER_MEDIA: 'USER_MEDIA', DISPLAY_MEDIA: 'DISPLAY_MEDIA', WEB_RTC: 'WEB_RTC', CLIPBOARD: 'CLIPBOARD',
        LOCAL_STORAGE: 'LOCAL_STORAGE', WORKERS: 'WORKERS', BATTERY_STATUS: 'BATTERY_STATUS', MATCH_MEDIA: 'MATCH_MEDIA', GEOLOCATION: 'GEOLOCATION',
      },
      hasDocument: (...args) => hostCall('offscreen.hasDocument', {}, callbackOf(args)),
      createDocument: (params, ...rest) => hostCall('offscreen.createDocument', params ?? {}, callbackOf(rest)),
      closeDocument: (...args) => hostCall('offscreen.closeDocument', {}, callbackOf(args)),
    });

    namespace('identity', {
      ...events('onSignInChanged'),
      getRedirectURL: (path = '') => `https://${api.runtime.id}.chromiumapp.org/${path}`,
      launchWebAuthFlow: (details, ...rest) => hostCall('identity.launchWebAuthFlow', details ?? {}, callbackOf(rest)),
      getAuthToken: unsupported('identity.getAuthToken'),
      getProfileUserInfo: answer({ email: '', id: '' }),
    });

    namespace('bookmarks', {
      ...events('onCreated', 'onRemoved', 'onChanged', 'onMoved', 'onChildrenReordered', 'onImportBegan', 'onImportEnded'),
      getTree: (...args) => hostCall('bookmarks.getTree', {}, callbackOf(args)),
      get: (idOrList, ...rest) => hostCall('bookmarks.get', { ids: Array.isArray(idOrList) ? idOrList : [idOrList] }, callbackOf(rest)),
      getSubTree: (id, ...rest) => hostCall('bookmarks.getSubTree', { ids: [id] }, callbackOf(rest)),
      getChildren: (id, ...rest) => hostCall('bookmarks.getChildren', { id }, callbackOf(rest)),
      search: (query, ...rest) => {
        const text = typeof query === 'string' ? query : (query?.query ?? query?.url ?? query?.title ?? '');
        return hostCall('bookmarks.search', { query: text }, callbackOf(rest));
      },
      create: (bookmark, ...rest) => hostCall('bookmarks.create', bookmark ?? {}, callbackOf(rest)),
      update: (id, changes, ...rest) => hostCall('bookmarks.update', { id, ...(changes ?? {}) }, callbackOf(rest)),
      remove: (id, ...rest) => hostCall('bookmarks.remove', { id }, callbackOf(rest)),
      removeTree: (id, ...rest) => hostCall('bookmarks.removeTree', { id }, callbackOf(rest)),
    });

    namespace('history', {
      ...events('onVisited', 'onVisitRemoved'),
      search: (query, ...rest) => hostCall('history.search', query ?? {}, callbackOf(rest)),
      getVisits: answer([]),
      addUrl: answer(undefined),
      deleteUrl: (details, ...rest) => hostCall('history.deleteUrl', details ?? {}, callbackOf(rest)),
      deleteAll: (...args) => hostCall('history.deleteAll', {}, callbackOf(args)),
      deleteRange: answer(undefined),
    });

    namespace('topSites', {
      get: (...args) => hostCall('topSites.get', {}, callbackOf(args)),
    });

    namespace('downloads', {
      ...events('onCreated', 'onErased', 'onChanged', 'onDeterminingFilename'),
      search: (query, ...rest) => hostCall('downloads.search', query ?? {}, callbackOf(rest)),
      download: (options, ...rest) => hostCall('downloads.download', options ?? {}, callbackOf(rest)),
      pause: unsupported('downloads.pause'),
      resume: unsupported('downloads.resume'),
      cancel: unsupported('downloads.cancel'),
      open: unsupported('downloads.open'),
      show: unsupported('downloads.show'),
      showDefaultFolder: unsupported('downloads.showDefaultFolder'),
    });

    namespace('sessions', {
      ...events('onChanged'),
      MAX_SESSION_RESULTS: 25,
      getRecentlyClosed: (filter, ...rest) => {
        const cb = typeof filter === 'function' ? filter : callbackOf(rest);
        const params = typeof filter === 'object' && filter ? filter : {};
        return hostCall('sessions.getRecentlyClosed', params, cb);
      },
      restore: (sessionId, ...rest) => {
        const cb = typeof sessionId === 'function' ? sessionId : callbackOf(rest);
        const params = typeof sessionId === 'string' ? { sessionId } : {};
        return hostCall('sessions.restore', params, cb);
      },
    });

    namespace('browsingData', {
      settings: answer({ options: { since: 0 }, dataToRemove: {}, dataRemovalPermitted: { history: true, cookies: true, cache: true, localStorage: true } }),
      remove: (options, dataToRemove, ...rest) => {
        const types = Object.entries(dataToRemove ?? {}).filter(([, v]) => v).map(([k]) => k);
        return hostCall('browsingData.remove', { since: options?.since ?? 0, types }, callbackOf(rest));
      },
      removeHistory: (options, ...rest) => hostCall('browsingData.remove', { since: options?.since ?? 0, types: ['history'] }, callbackOf(rest)),
      removeCookies: (options, ...rest) => hostCall('browsingData.remove', { since: options?.since ?? 0, types: ['cookies'] }, callbackOf(rest)),
      removeCache: (options, ...rest) => hostCall('browsingData.remove', { since: options?.since ?? 0, types: ['cache'] }, callbackOf(rest)),
      removeLocalStorage: (options, ...rest) => hostCall('browsingData.remove', { since: options?.since ?? 0, types: ['localStorage'] }, callbackOf(rest)),
      removeDownloads: answer(undefined),
      removeFormData: answer(undefined),
      removePasswords: answer(undefined),
    });

    // MARK: management (getSelf needs no permission; full API needs management permission)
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
      ...(declared.has('management') ? {
        getAll: (...args) => hostCall('management.getAll', {}, callbackOf(args)),
        get: (id, ...rest) => hostCall('management.get', { id }, callbackOf(rest)),
        setEnabled: (id, enabled, ...rest) => hostCall('management.setEnabled', { id, enabled }, callbackOf(rest)),
        uninstall: (id, ...rest) => hostCall('management.uninstall', { id }, callbackOf(rest)),
      } : {}),
    });

    // MARK: Wrappers where WebKit diverges from Chrome

    // tabs.getCurrent: Chrome gives the tab only to a page shown in that tab, and undefined to a popup.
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

    // webRequest: drop ws:// and wss:// URL patterns that WebKit's match pattern parser rejects.
    if (api.webRequest) {
      const wsPattern = /^wss?:\/\//i;
      for (const name of [
        'onBeforeRequest', 'onBeforeSendHeaders', 'onSendHeaders', 'onHeadersReceived',
        'onAuthRequired', 'onResponseStarted', 'onBeforeRedirect', 'onCompleted', 'onErrorOccurred',
      ]) {
        const evt = api.webRequest[name];
        if (!evt || typeof evt.addListener !== 'function') continue;
        patched.add(evt);
        const nativeAdd = evt.addListener.bind(evt);
        const nativeRemove = evt.removeListener.bind(evt);
        const nativeHas = evt.hasListener.bind(evt);
        const ignored = new Set();
        evt.addListener = (listener, filter, ...rest) => {
          if (filter && Array.isArray(filter.urls) && filter.urls.some(u => typeof u === 'string' && wsPattern.test(u))) {
            const urls = filter.urls.filter(u => typeof u !== 'string' || !wsPattern.test(u));
            if (urls.length === 0) { ignored.add(listener); return; }
            return nativeAdd(listener, { ...filter, urls }, ...rest);
          }
          return nativeAdd(listener, filter, ...rest);
        };
        evt.removeListener = listener => { ignored.delete(listener); return nativeRemove(listener); };
        evt.hasListener = listener => ignored.has(listener) || nativeHas(listener);
      }
    }

    // permissions: don't throw on Chrome permissions WebKit doesn't recognize. Bridge-backed permissions
    // answer true for contains() when declared in manifest.permissions; other unknown ones answer false.
    if (api.permissions) {
      patched.add(api.permissions);
      const wrapPermissionCall = (methodName, unknownAnswer) => {
        const native = api.permissions[methodName];
        if (typeof native !== 'function') return;
        const bound = native.bind(api.permissions);
        api.permissions[methodName] = (details, callback) => {
          const perms = Array.isArray(details?.permissions) ? details.permissions : null;
          if (!perms || !perms.some(p => chromeOnlyPermissions.has(p))) {
            return typeof callback === 'function' ? bound(details, callback) : bound(details);
          }
          const unknown = perms.filter(p => chromeOnlyPermissions.has(p));
          const known = perms.filter(p => !chromeOnlyPermissions.has(p));
          const ok = unknownAnswer(unknown);
          const respond = value => {
            if (typeof callback === 'function') { queueMicrotask(() => callback(value)); return; }
            return Promise.resolve(value);
          };
          if (!ok) return respond(false);
          const origins = Array.isArray(details?.origins) ? details.origins : [];
          if (known.length === 0 && origins.length === 0) return respond(true);
          const next = { ...details };
          if (known.length > 0) next.permissions = known; else delete next.permissions;
          return typeof callback === 'function' ? bound(next, callback) : bound(next);
        };
      };
      wrapPermissionCall('contains', unknown => unknown.every(p => bridgePermissions.has(p) && requiredPermissions.has(p)));
      wrapPermissionCall('request', () => false);
      wrapPermissionCall('remove', () => false);
    }

    // Non-persistent background pages (both MV3 service workers and MV2 event pages): WebKit throws if a listener
    // is added after the initial synchronous turn, whereas Chrome allows late listeners. Walk prototype keys too.
    for (const ns of [api.tabs, api.windows, api.webNavigation, api.webRequest, api.runtime, api.contextMenus, api.alarms, api.cookies, api.action]) {
      if (!ns || typeof ns !== 'object') continue;
      const keys = new Set([
        ...Object.getOwnPropertyNames(ns),
        ...Object.getOwnPropertyNames(Object.getPrototypeOf(ns) ?? {}),
      ]);
      for (const key of keys) {
        if (!key.startsWith('on')) continue;
        let evt;
        try { evt = ns[key]; } catch { continue; }
        if (!evt || typeof evt.addListener !== 'function') continue;
        patched.add(evt);
        const nativeAdd = evt.addListener.bind(evt);
        const nativeRemove = evt.removeListener.bind(evt);
        const nativeHas = evt.hasListener.bind(evt);
        const late = new Set();
        evt.addListener = (listener, ...rest) => {
          try {
            return nativeAdd(listener, ...rest);
          } catch (error) {
            if (String(error?.message ?? error).includes('only be registered during startup')) {
              late.add(listener);
              return;
            }
            throw error;
          }
        };
        evt.removeListener = listener => { late.delete(listener); return nativeRemove(listener); };
        evt.hasListener = listener => late.has(listener) || nativeHas(listener);
      }
    }
  }
})();
