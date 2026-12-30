// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Chrome extension APIs that WebKit doesn't have, so extensions built for Chrome run on WebKit. WebExtensionKit
// adds this file to each extension at load time and runs it, after ExtensionGlobals.js, before the extension's
// background script and pages (see ExtensionCompatibility.swift). It never replaces anything WebKit provides except
// where WebKit's answer differs from Chrome's documented one. Browser-backed APIs reach ExtensionHostBridge over
// native messaging (`__HOST_APP_ID__`); calls that need a tab or window name it by its position (window index in
// windows.getAll(), tab index in the window), which is the one identity both sides share.
(() => {
  const api = globalThis.chrome ?? globalThis.browser;
  if (!api?.runtime?.id) return;
  const applied = Symbol.for('webExtensionKit.compatibility');
  if (globalThis[applied]) return;
  const held = new Set();
  Object.defineProperty(globalThis, applied, { value: held });

  const BROWSER = '__BROWSER_NAME__';
  const CHROME_VERSION = '__CHROME_VERSION__';
  const GLOBALS_PATH = '/__GLOBALS_PATH__';
  const manifest = api.runtime.getManifest();
  const requiredPermissions = new Set(manifest.permissions ?? []);
  const declared = new Set([...requiredPermissions, ...(manifest.optional_permissions ?? [])]);

  // MARK: Identify as Chrome
  // Extension pages and the background identify as the Chrome release the store served the extension to.
  // Content scripts see the page's real user agent.
  if (location.protocol === 'webkit-extension:') {
    const major = CHROME_VERSION.split('.')[0];
    const userAgent = `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${CHROME_VERSION} Safari/537.36`;
    const navigatorPrototype = Object.getPrototypeOf(navigator);
    Object.defineProperty(navigatorPrototype, 'userAgent', { get: () => userAgent, configurable: true });
    Object.defineProperty(navigatorPrototype, 'appVersion', { get: () => userAgent.slice('Mozilla/'.length), configurable: true });
    if (!('userAgentData' in navigator)) {
      const brands = [{ brand: 'Chromium', version: major }, { brand: 'Google Chrome', version: major }, { brand: 'Not_A Brand', version: '24' }];
      const arm = /arm|aarch/i.test(navigator.platform) || !navigator.platform;
      const high = {
        architecture: arm ? 'arm' : 'x86', bitness: '64', brands, fullVersionList: brands.map(({ brand }) => ({ brand, version: brand === 'Not_A Brand' ? '24.0.0.0' : CHROME_VERSION })),
        mobile: false, model: '', platform: 'macOS', platformVersion: '15.0.0', uaFullVersion: CHROME_VERSION, wow64: false, formFactors: ['Desktop'],
      };
      const data = {
        brands, mobile: false, platform: 'macOS',
        getHighEntropyValues: hints => Promise.resolve(Object.fromEntries([['brands', brands], ['mobile', false], ['platform', 'macOS'],
          ...[...(hints ?? [])].filter(hint => hint in high).map(hint => [hint, high[hint]])])),
        toJSON: () => ({ brands, mobile: false, platform: 'macOS' }),
      };
      Object.defineProperty(navigatorPrototype, 'userAgentData', { get: () => data, configurable: true });
    }
  }

  // MARK: Helpers
  const callbackOf = args => (typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null);
  const withoutCallback = args => (typeof args[args.length - 1] === 'function' ? args.slice(0, -1) : args);
  // A callback that must see an error runs as the callback of a native call that fails with it: WebKit's
  // runtime.lastError ignores JavaScript (see ExtensionGlobals.js).
  const withLastError = (message, callback) => {
    api.runtime.sendNativeMessage('__HOST_APP_ID__', { method: 'runtime.lastError', params: { message } }, () => callback());
  };
  // Settles `promise` the way Chrome does: through the callback when there is one, else by returning it.
  const settle = (promise, callback) => {
    if (typeof callback !== 'function') return promise;
    promise.then(value => callback(value), error => withLastError(error?.message ?? String(error), callback));
  };
  const answer = value => (...args) => settle(Promise.resolve(structuredClone(value)), callbackOf(args));
  const unsupported = name => (...args) => settle(Promise.reject(new Error(`${name}() isn't supported in ${BROWSER}.`)), callbackOf(args));
  const event = () => {
    const listeners = new Set();
    return {
      addListener: listener => { listeners.add(listener); },
      removeListener: listener => { listeners.delete(listener); },
      hasListener: listener => listeners.has(listener),
      hasListeners: () => listeners.size > 0,
      dispatch: (...values) => { for (const listener of [...listeners]) listener(...values); },
    };
  };
  const events = (...names) => Object.fromEntries(names.map(name => [name, event()]));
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
  // Replaces or adds an API member. WebKit makes some members own, non-writable properties (runtime.connectNative),
  // which plain assignment leaves unchanged without an error.
  const define = (owner, name, value) =>
    Object.defineProperty(owner, name, { value, writable: true, enumerable: true, configurable: true });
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

  // MARK: Tab and window positions
  const windowIndexOf = async windowId => {
    const windows = await api.windows.getAll();
    const index = windows.findIndex(window => window.id === windowId);
    if (index < 0) throw new Error(`No window with id: ${windowId}.`);
    return index;
  };
  const tabPosition = async tabId => {
    const tab = await api.tabs.get(tabId);
    return { window: await windowIndexOf(tab.windowId), index: tab.index, url: tab.url ?? '' };
  };
  const currentWindowIndex = async () => windowIndexOf((await api.windows.getCurrent()).id);
  const windowIdAt = async index => {
    const windows = await api.windows.getAll();
    return windows[index]?.id ?? api.windows.WINDOW_ID_NONE ?? -1;
  };
  const tabIdAt = async position => {
    const windows = await api.windows.getAll({ populate: true });
    return windows[position.window]?.tabs?.find(tab => tab.index === position.index)?.id ?? api.tabs.TAB_ID_NONE ?? -1;
  };

  // MARK: runtime
  fill(api.runtime, {
    ...events('onUpdateAvailable', 'onRestartRequired', 'onSuspend', 'onSuspendCanceled', 'onUserScriptMessage',
      'onBrowserUpdateAvailable', 'onConnectNative', 'onUserScriptConnect'),
    OnInstalledReason: { INSTALL: 'install', UPDATE: 'update', CHROME_UPDATE: 'chrome_update', SHARED_MODULE_UPDATE: 'shared_module_update' },
    OnRestartRequiredReason: { APP_UPDATE: 'app_update', OS_UPDATE: 'os_update', PERIODIC: 'periodic' },
    PlatformOs: { MAC: 'mac', WIN: 'win', ANDROID: 'android', CROS: 'cros', LINUX: 'linux', OPENBSD: 'openbsd', FUCHSIA: 'fuchsia' },
    PlatformArch: { ARM: 'arm', ARM64: 'arm64', X86_32: 'x86-32', X86_64: 'x86-64', MIPS: 'mips', MIPS64: 'mips64', RISCV64: 'riscv64' },
    PlatformNaclArch: { ARM: 'arm', X86_32: 'x86-32', X86_64: 'x86-64', MIPS: 'mips', MIPS64: 'mips64' },
    ContextType: { TAB: 'TAB', POPUP: 'POPUP', BACKGROUND: 'BACKGROUND', OFFSCREEN_DOCUMENT: 'OFFSCREEN_DOCUMENT', SIDE_PANEL: 'SIDE_PANEL', DEVELOPER_TOOLS: 'DEVELOPER_TOOLS' },
    RequestUpdateCheckStatus: { THROTTLED: 'throttled', NO_UPDATE: 'no_update', UPDATE_AVAILABLE: 'update_available' },
    requestUpdateCheck: answer({ status: 'no_update' }),
    restart: unsupported('runtime.restart'),
    restartAfterDelay: unsupported('runtime.restartAfterDelay'),
    getContexts: host('runtime.getContexts', filter => filter ?? {}),
  });

  // MARK: extension (Manifest 2)
  fill(ensure(api, 'extension'), {
    ViewType: { TAB: 'tab', POPUP: 'popup' },
    getURL: path => api.runtime.getURL(path),
    inIncognitoContext: false,
    isAllowedIncognitoAccess: answer(false),
    isAllowedFileSchemeAccess: answer(false),
    getViews: () => [],
    getBackgroundPage: () => null,
    setUpdateUrlData: () => {},
  });

  // MARK: tabs, windows, webNavigation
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
    // WebKit zooms each tab on its own, automatically.
    getZoomSettings: answer({ mode: 'automatic', scope: 'per-tab', defaultZoomFactor: 1 }),
    setZoomSettings: (...args) => {
      const values = withoutCallback(args);
      const settings = (typeof values[0] === 'number' ? values[1] : values[0]) ?? {};
      const supported = (settings.mode ?? 'automatic') === 'automatic' && (settings.scope ?? 'per-tab') === 'per-tab';
      return settle(supported ? Promise.resolve() : Promise.reject(new Error(`Only automatic, per-tab zoom is supported in ${BROWSER}.`)), callbackOf(args));
    },
    // A browser with one selected tab per window highlights a tab by activating it.
    highlight: (info, ...rest) => settle((async () => {
      const windowId = info?.windowId ?? (await api.windows.getCurrent()).id;
      const indices = Array.isArray(info?.tabs) ? info.tabs : [info?.tabs];
      const tabs = await api.tabs.query({ windowId });
      const tab = tabs.find(candidate => candidate.index === indices[0]);
      if (!tab) throw new Error(`No tab at index: ${indices[0]}.`);
      await api.tabs.update(tab.id, { active: true });
      return api.windows.get(windowId, { populate: true });
    })(), callbackOf(rest)),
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

  // MARK: webRequest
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

  // MARK: declarativeNetRequest
  const dnr = api.declarativeNetRequest;
  fill(dnr, {
    ...events('onRuleMatchedDebug'),
    ResourceType: resourceType,
    RuleActionType: { BLOCK: 'block', REDIRECT: 'redirect', ALLOW: 'allow', UPGRADE_SCHEME: 'upgradeScheme', MODIFY_HEADERS: 'modifyHeaders', ALLOW_ALL_REQUESTS: 'allowAllRequests' },
    HeaderOperation: { APPEND: 'append', SET: 'set', REMOVE: 'remove' },
    DomainType: { FIRST_PARTY: 'firstParty', THIRD_PARTY: 'thirdParty' },
    RequestMethod: { CONNECT: 'connect', DELETE: 'delete', GET: 'get', HEAD: 'head', OPTIONS: 'options', PATCH: 'patch', POST: 'post', PUT: 'put', OTHER: 'other' },
    UnsupportedRegexReason: { SYNTAX_ERROR: 'syntaxError', MEMORY_LIMIT_EXCEEDED: 'memoryLimitExceeded' },
    DYNAMIC_RULESET_ID: '_dynamic',
    SESSION_RULESET_ID: '_session',
    MAX_NUMBER_OF_REGEX_RULES: 1000,
    MAX_NUMBER_OF_SESSION_RULES: 5000,
    MAX_NUMBER_OF_DYNAMIC_RULES: dnr?.MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES ?? 30000,
    MAX_NUMBER_OF_STATIC_RULESETS: 100,
    MAX_NUMBER_OF_ENABLED_STATIC_RULESETS: 50,
    GUARANTEED_MINIMUM_STATIC_RULES: 30000,
    MAX_NUMBER_OF_UNSAFE_DYNAMIC_RULES: 5000,
    MAX_NUMBER_OF_UNSAFE_SESSION_RULES: 5000,
    // Every static rule WebKit loads counts against the guaranteed minimum; there is no shared global pool.
    getAvailableStaticRuleCount: (...args) => settle((async () => {
      const enabled = new Set(await dnr.getEnabledRulesets());
      const counts = await Promise.all((manifest.declarative_net_request?.rule_resources ?? [])
        .filter(resource => enabled.has(resource.id))
        .map(resource => fetch(api.runtime.getURL(resource.path)).then(response => response.json()).then(rules => rules.length, () => 0)));
      return Math.max(0, 30000 - counts.reduce((sum, count) => sum + count, 0));
    })(), callbackOf(args)),
    // WebKit can't turn off single static rules, so none ever are.
    getDisabledRuleIds: answer([]),
    updateStaticRules: unsupported('declarativeNetRequest.updateStaticRules'),
    testMatchOutcome: unsupported('declarativeNetRequest.testMatchOutcome'),
  });
  // WebKit's content blocker understands a smaller regular expression language than Chrome's RE2 and rejects the
  // whole update for one rule it can't compile, which leaves the extension with none. Rules WebKit can't run are
  // dropped instead, with a warning naming them.
  if (dnr && typeof dnr.isRegexSupported === 'function') {
    for (const name of ['updateDynamicRules', 'updateSessionRules']) {
      wrap(dnr, name, native => (options, ...rest) => {
        const rules = Array.isArray(options?.addRules) ? options.addRules : [];
        const regexRules = rules.filter(rule => typeof rule?.condition?.regexFilter === 'string');
        if (regexRules.length === 0) return native(options, ...rest);
        return settle((async () => {
          const verdicts = await Promise.all(regexRules.map(rule => dnr.isRegexSupported({
            regex: rule.condition.regexFilter, isCaseSensitive: rule.condition.isUrlFilterCaseSensitive ?? false,
          }).then(result => result?.isSupported !== false, () => false)));
          const dropped = new Set(regexRules.filter((rule, index) => !verdicts[index]));
          if (dropped.size > 0) {
            console.warn(`${BROWSER} can't run the regular expressions of ${dropped.size} rule(s), so it skips them: ${[...dropped].map(rule => rule.id).join(', ')}`);
          }
          return native({ ...options, addRules: rules.filter(rule => !dropped.has(rule)) });
        })(), callbackOf(rest));
      });
    }
  }

  // Chrome's updateEnabledRulesets is a set operation. WebKit's differs in two ways:
  // - Disabling a ruleset that is already off fails with "exceeds the limit" (its count goes below zero), so the
  //   update is reduced to the changes it makes. Unknown IDs stay in, for WebKit to reject as Chrome does.
  // - While it compiles the rulesets a context starts with, an update that leaves none enabled fails with a bare
  //   "Failed to apply rules." (other updates wait for the compile). That one is retried until the compile is done.
  const staticRulesets = new Set((manifest.declarative_net_request?.rule_resources ?? []).map(resource => resource.id));
  wrap(dnr, 'updateEnabledRulesets', native => (options, ...rest) => settle((async () => {
    const enabled = new Set(await dnr.getEnabledRulesets());
    const disable = (options?.disableRulesetIds ?? []).filter(id => enabled.has(id) || !staticRulesets.has(id));
    const enable = (options?.enableRulesetIds ?? []).filter(id => !enabled.has(id) || disable.includes(id));
    if (disable.length === 0 && enable.length === 0) return;
    const change = { ...options, disableRulesetIds: disable, enableRulesetIds: enable };
    for (const id of disable) enabled.delete(id);
    for (const id of enable) enabled.add(id);
    if (enabled.size > 0) return native(change);
    const deadline = Date.now() + 120000;
    for (;;) {
      try {
        return await native(change);
      } catch (error) {
        if (!/Failed to apply rules\.$/.test(String(error?.message)) || Date.now() > deadline) throw error;
        await new Promise(resolve => setTimeout(resolve, 250));
      }
    }
  })(), callbackOf(rest)));

  // MARK: scripting
  fill(api.scripting, {
    ExecutionWorld: { ISOLATED: 'ISOLATED', MAIN: 'MAIN', USER_SCRIPT: 'USER_SCRIPT' },
    StyleOrigin: { AUTHOR: 'AUTHOR', USER: 'USER' },
  });
  // Files injected into a page get ExtensionGlobals.js first, as manifest content scripts do.
  const withGlobals = script => {
    if (!script || !Array.isArray(script.files) || script.files.length === 0 || script.world === 'MAIN') return script;
    if (script.files[0] === GLOBALS_PATH || script.files[0] === GLOBALS_PATH.slice(1)) return script;
    return { ...script, files: [GLOBALS_PATH, ...script.files] };
  };
  const withGlobalsJS = script => {
    if (!Array.isArray(script?.js) || script.js.length === 0 || script.world === 'MAIN') return script;
    if (script.js[0] === GLOBALS_PATH || script.js[0] === GLOBALS_PATH.slice(1)) return script;
    return { ...script, js: [GLOBALS_PATH, ...script.js] };
  };
  wrap(api.scripting, 'executeScript', native => (injection, ...rest) => native(withGlobals(injection), ...rest));
  wrap(api.scripting, 'registerContentScripts', native => (scripts, ...rest) => native(Array.isArray(scripts) ? scripts.map(withGlobalsJS) : scripts, ...rest));
  wrap(api.scripting, 'updateContentScripts', native => (scripts, ...rest) => native(Array.isArray(scripts) ? scripts.map(withGlobalsJS) : scripts, ...rest));
  // Manifest 2's tabs.executeScript([tabId], details): the globals run first in the same frames, and the call
  // answers with the extension file's results.
  wrap(api.tabs, 'executeScript', native => (...args) => {
    const values = withoutCallback(args);
    const tabArgs = typeof values[0] === 'object' && values[0] !== null ? [] : [values[0]];
    const details = values[tabArgs.length];
    if (!details?.file) return native(...args);
    const run = Promise.resolve(native(...tabArgs, { ...details, file: GLOBALS_PATH }))
      .then(() => native(...tabArgs, details));
    return settle(run, callbackOf(args));
  });

  // MARK: contextMenus, cookies, action, commands, permissions, i18n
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

  // MARK: Browser settings (read-only)
  // Chrome's settings objects. WebKit doesn't let extensions change these, so each answers its value as
  // not_controllable, which is what Chrome answers for a setting it won't let the extension change.
  const setting = (name, value) => ({
    get: answer({ value, levelOfControl: 'not_controllable' }),
    set: unsupported(`${name}.set`),
    clear: unsupported(`${name}.clear`),
    onChange: event(),
  });
  const settings = (prefix, values) => Object.fromEntries(Object.entries(values).map(([key, value]) => [key, setting(`${prefix}.${key}`, value)]));
  namespace('privacy', {
    IPHandlingPolicy: { DEFAULT: 'default', DEFAULT_PUBLIC_AND_PRIVATE_INTERFACES: 'default_public_and_private_interfaces', DEFAULT_PUBLIC_INTERFACE_ONLY: 'default_public_interface_only', DISABLE_NON_PROXIED_UDP: 'disable_non_proxied_udp' },
    network: settings('privacy.network', { networkPredictionEnabled: true, webRTCIPHandlingPolicy: 'default' }),
    services: settings('privacy.services', {
      alternateErrorPagesEnabled: false, autofillEnabled: false, autofillAddressEnabled: false, autofillCreditCardEnabled: false,
      passwordSavingEnabled: false, safeBrowsingEnabled: true, safeBrowsingExtendedReportingEnabled: false, searchSuggestEnabled: true,
      spellingServiceEnabled: false, translationServiceEnabled: false,
    }),
    websites: settings('privacy.websites', {
      thirdPartyCookiesAllowed: false, hyperlinkAuditingEnabled: true, referrersEnabled: true, doNotTrackEnabled: false,
      protectedContentEnabled: true, topicsEnabled: false, fledgeEnabled: false, adMeasurementEnabled: false, relatedWebsiteSetsEnabled: false,
    }),
  });
  namespace('fontSettings', {
    ...events('onFontChanged', 'onDefaultFontSizeChanged', 'onDefaultFixedFontSizeChanged', 'onMinimumFontSizeChanged'),
    GenericFamily: { STANDARD: 'standard', SANSSERIF: 'sansserif', SERIF: 'serif', FIXED: 'fixed', CURSIVE: 'cursive', FANTASY: 'fantasy', MATH: 'math' },
    LevelOfControl: { NOT_CONTROLLABLE: 'not_controllable', CONTROLLED_BY_OTHER_EXTENSIONS: 'controlled_by_other_extensions', CONTROLLABLE_BY_THIS_EXTENSION: 'controllable_by_this_extension', CONTROLLED_BY_THIS_EXTENSION: 'controlled_by_this_extension' },
    getFontList: host('fontSettings.getFontList'),
    getFont: (details, ...rest) => answer({ fontId: { serif: 'Times', fixed: 'Courier', sansserif: 'Helvetica' }[details?.genericFamily] ?? 'Times', levelOfControl: 'not_controllable' })(...rest),
    getDefaultFontSize: answer({ pixelSize: 16, levelOfControl: 'not_controllable' }),
    getDefaultFixedFontSize: answer({ pixelSize: 13, levelOfControl: 'not_controllable' }),
    getMinimumFontSize: answer({ pixelSize: 0, levelOfControl: 'not_controllable' }),
    ...Object.fromEntries(['setFont', 'clearFont', 'setDefaultFontSize', 'clearDefaultFontSize', 'setDefaultFixedFontSize',
      'clearDefaultFixedFontSize', 'setMinimumFontSize', 'clearMinimumFontSize'].map(name => [name, unsupported(`fontSettings.${name}`)])),
  });

  // MARK: tts (macOS speech)
  if (declared.has('tts')) {
    const ttsEvents = new Map();
    namespace('tts', {
      ...hostEvents('tts', 'onVoicesChanged'),
      EventType: { START: 'start', END: 'end', WORD: 'word', SENTENCE: 'sentence', MARKER: 'marker', INTERRUPTED: 'interrupted', CANCELLED: 'cancelled', ERROR: 'error', PAUSE: 'pause', RESUME: 'resume' },
      VoiceGender: { MALE: 'male', FEMALE: 'female' },
      speak: (utterance, ...rest) => {
        const values = withoutCallback(rest);
        const options = values[0] ?? {};
        const onEvent = typeof options.onEvent === 'function' ? options.onEvent : null;
        const params = {
          utterance: String(utterance ?? ''), enqueue: options.enqueue === true, voiceName: options.voiceName, lang: options.lang,
          rate: options.rate, pitch: options.pitch, volume: options.volume,
        };
        const started = hostCall('tts.speak', params).then(id => {
          onEvent?.({ type: 'start', charIndex: 0 });
          if (onEvent) ttsEvents.set(id, onEvent);
          hostCall('tts.finished', { id }).then(type => {
            ttsEvents.delete(id);
            onEvent?.({ type, charIndex: type === 'end' ? params.utterance.length : undefined });
          }, error => onEvent?.({ type: 'error', errorMessage: error.message }));
        });
        return settle(started.then(() => undefined), callbackOf(rest));
      },
      stop: () => { hostCall('tts.stop').catch(() => {}); },
      pause: () => { hostCall('tts.pause').catch(() => {}); },
      resume: () => { hostCall('tts.resume').catch(() => {}); },
      isSpeaking: host('tts.isSpeaking'),
      getVoices: host('tts.getVoices'),
    });
  }

  // MARK: tabGroups
  const groupOf = async group => group && ({
    id: group.id, title: group.title, color: group.color, collapsed: group.collapsed, windowId: await windowIdAt(group.window),
    shared: false,
  });
  if (declared.has('tabGroups')) {
    namespace('tabGroups', {
      ...hostEvents('tabGroups', 'onCreated', 'onUpdated', 'onMoved', 'onRemoved'),
      TAB_GROUP_ID_NONE: -1,
      Color: { GREY: 'grey', BLUE: 'blue', RED: 'red', YELLOW: 'yellow', GREEN: 'green', PINK: 'pink', PURPLE: 'purple', CYAN: 'cyan', ORANGE: 'orange' },
      get: host('tabGroups.get', groupId => ({ groupId }), groupOf),
      query: host('tabGroups.query', async (info = {}) => ({
        ...info, window: info.windowId === undefined ? undefined
          : info.windowId === (api.windows.WINDOW_ID_CURRENT ?? -2) ? await currentWindowIndex() : await windowIndexOf(info.windowId),
      }), groups => Promise.all((groups ?? []).map(groupOf))),
      update: host('tabGroups.update', (groupId, properties = {}) => ({ groupId, ...properties }), groupOf),
      move: host('tabGroups.move', async (groupId, properties = {}) => ({
        groupId, index: properties.index ?? -1, window: properties.windowId === undefined ? undefined : await windowIndexOf(properties.windowId),
      }), groupOf),
    });
  }
  fill(api.tabs, {
    group: host('tabs.group', async (options = {}) => ({
      tabs: await Promise.all((Array.isArray(options.tabIds) ? options.tabIds : [options.tabIds]).map(tabPosition)),
      groupId: options.groupId,
      window: options.createProperties?.windowId === undefined ? undefined : await windowIndexOf(options.createProperties.windowId),
    })),
    ungroup: host('tabs.ungroup', async tabIds => ({
      tabs: await Promise.all((Array.isArray(tabIds) ? tabIds : [tabIds]).map(tabPosition)),
    })),
  });
  // Chrome's tabs carry groupId, -1 for a tab in no group.
  for (const name of ['get', 'query', 'create', 'update', 'duplicate', 'getCurrent']) {
    wrap(api.tabs, name, native => (...args) => {
      const callback = callbackOf(args);
      const values = withoutCallback(args);
      const addGroup = tab => (tab && typeof tab === 'object' && !('groupId' in tab) ? Object.assign(tab, { groupId: -1 }) : tab);
      const result = Promise.resolve(native(...values)).then(value => (Array.isArray(value) ? value.map(addGroup) : addGroup(value)));
      return settle(result, callback);
    });
  }

  // MARK: sidePanel
  if (declared.has('sidePanel')) {
    namespace('sidePanel', {
      ...hostEvents('sidePanel', 'onOpened', 'onClosed'),
      Side: { LEFT: 'left', RIGHT: 'right' },
      setOptions: host('sidePanel.setOptions', async (options = {}) => ({
        ...options, tab: options.tabId === undefined ? undefined : await tabPosition(options.tabId),
      })),
      getOptions: host('sidePanel.getOptions', async (options = {}) => ({
        tab: options.tabId === undefined ? undefined : await tabPosition(options.tabId),
      })),
      setPanelBehavior: host('sidePanel.setPanelBehavior', behavior => behavior ?? {}),
      getPanelBehavior: host('sidePanel.getPanelBehavior'),
      open: host('sidePanel.open', async (options = {}) => ({
        tab: options.tabId === undefined ? undefined : await tabPosition(options.tabId),
        window: options.windowId === undefined ? undefined : await windowIndexOf(options.windowId),
      })),
      close: host('sidePanel.close', async (options = {}) => ({
        tab: options.tabId === undefined ? undefined : await tabPosition(options.tabId),
        window: options.windowId === undefined ? undefined : await windowIndexOf(options.windowId),
      })),
    });
  }

  // MARK: Browser-backed namespaces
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

  // MARK: management (getSelf needs no permission)
  const optionsPage = manifest.options_ui?.page ?? manifest.options_page;
  fill(ensure(api, 'management'), {
    ...hostEvents('management', 'onInstalled', 'onUninstalled', 'onEnabled', 'onDisabled'),
    getSelf: answer({
      id: api.runtime.id, name: manifest.name, shortName: manifest.short_name ?? manifest.name,
      description: manifest.description ?? '', version: manifest.version, versionName: manifest.version_name,
      enabled: true, mayDisable: true, installType: 'normal', type: 'extension', isApp: false, offlineEnabled: false,
      homepageUrl: manifest.homepage_url ?? '', optionsUrl: optionsPage ? api.runtime.getURL(optionsPage) : '',
      permissions: manifest.permissions ?? [], hostPermissions: manifest.host_permissions ?? [], icons: [],
    }),
    ...(declared.has('management') ? {
      getAll: host('management.getAll'),
      get: host('management.get', id => ({ id })),
      setEnabled: host('management.setEnabled', (id, enabled) => ({ id, enabled })),
      uninstall: host('management.uninstall', id => ({ id })),
    } : {}),
  });

  // MARK: Where WebKit's answer differs from Chrome's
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
})();
