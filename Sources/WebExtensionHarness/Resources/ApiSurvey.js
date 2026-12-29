// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Runs in the background, a page and a content script of `wek apis`' survey extension. It reports which of Chrome's
// namespaces and members exist in this context, and what a fixed set of harmless calls answer. `wek` replaces
// __CHROME_APIS__ with Resources/ChromeAPIs.json, trimmed to what Chrome offers extensions on a Mac.
(() => {
  const api = globalThis.chrome;
  if (!globalThis.__wekSend || !api?.runtime?.id) return;
  const inExtension = location.protocol === 'webkit-extension:';
  const list = __CHROME_APIS__;
  const timeout = ms => new Promise((_, reject) => setTimeout(() => reject(new Error('no answer in 4 s')), ms));
  const dig = (root, path) => path.split('.').reduce((value, key) => value?.[key], root);

  // What Chrome gives a content script, which has only a few namespaces.
  const contentScriptSurface = {
    runtime: ['connect', 'sendMessage', 'getManifest', 'getURL', 'id', 'onConnect', 'onMessage', 'lastError'],
    storage: null, i18n: null, extension: null, dom: null,
  };

  const surface = {};
  for (const [name, entry] of Object.entries(list)) {
    if (!inExtension && !(name in contentScriptSurface)) continue;
    const namespace = dig(api, name);
    if (namespace === undefined) { surface[name] = 'missing'; continue; }
    const allowed = inExtension ? null : contentScriptSurface[name];
    const missing = [];
    for (const key of ['functions', 'events', 'properties']) {
      for (const member of entry[key]) {
        if ((!allowed || allowed.includes(member)) && !(member in namespace)) missing.push(member);
      }
    }
    if (missing.length) surface[name] = missing;
  }

  // Calls that change nothing the user cares about, as [path, arguments].
  const calls = inExtension ? [
    ['runtime.getPlatformInfo', []], ['runtime.getContexts', [{}]], ['runtime.sendMessage', [{ ping: true }]],
    ['tabs.query', [{}]], ['tabs.getCurrent', []], ['tabs.captureVisibleTab', [{}]], ['tabs.getZoom', []],
    ['windows.getAll', []], ['windows.getCurrent', []], ['windows.getLastFocused', []],
    ['storage.local.set', [{ wek: 1 }]], ['storage.local.get', [null]], ['storage.local.remove', ['wek']],
    ['storage.sync.get', [null]], ['storage.session.get', [null]], ['storage.managed.get', [null]],
    ['alarms.create', ['wek', { delayInMinutes: 60 }]], ['alarms.getAll', []], ['alarms.clear', ['wek']],
    ['cookies.getAll', [{}]], ['cookies.getAllCookieStores', []],
    ['bookmarks.getTree', []], ['history.search', [{ text: '', maxResults: 1 }]], ['downloads.search', [{}]],
    ['sessions.getRecentlyClosed', []], ['sessions.getDevices', []], ['topSites.get', []], ['readingList.query', [{}]],
    ['tabGroups.query', [{}]], ['management.getSelf', []], ['management.getAll', []],
    ['permissions.getAll', []], ['permissions.contains', [{ permissions: ['storage'] }]],
    ['i18n.getAcceptLanguages', []], ['i18n.detectLanguage', ['hello there, how are you today']],
    ['idle.queryState', [60]], ['power.requestKeepAwake', ['system']], ['power.releaseKeepAwake', []],
    ['system.cpu.getInfo', []], ['system.memory.getInfo', []], ['system.display.getInfo', []], ['system.storage.getInfo', []],
    ['notifications.getAll', []], ['notifications.getPermissionLevel', []],
    ['notifications.create', ['wek', { type: 'basic', title: 'wek', message: 'wek', iconUrl: 'data:image/gif;base64,R0lGODlhAQABAAAAACw=' }]],
    ['notifications.clear', ['wek']],
    ['offscreen.hasDocument', []],
    ['identity.getProfileUserInfo', [{}]],
    ['contextMenus.create', [{ id: 'wek', title: 'wek' }]], ['contextMenus.removeAll', []],
    ['commands.getAll', []],
    ['scripting.getRegisteredContentScripts', []],
    ['declarativeNetRequest.getDynamicRules', []], ['declarativeNetRequest.getSessionRules', []],
    ['declarativeNetRequest.getEnabledRulesets', []], ['declarativeNetRequest.getAvailableStaticRuleCount', []],
    ['sidePanel.getOptions', [{}]], ['sidePanel.getPanelBehavior', []],
    ['action.getBadgeText', [{}]], ['action.getTitle', [{}]], ['action.getPopup', [{}]], ['action.setBadgeText', [{ text: '' }]],
    ['action.isEnabled', []],
    ['userScripts.getScripts', []],
    ['tts.getVoices', []], ['fontSettings.getFontList', []], ['proxy.settings.get', [{}]],
    ['privacy.network.networkPredictionEnabled.get', [{}]],
    ['webNavigation.getAllFrames', [{ tabId: 1 }]],
    ['browsingData.settings', []],
    ['processes.getProcessIdForTab', [1]],
  ] : [
    ['runtime.sendMessage', [{ ping: true }]], ['storage.local.get', [null]], ['i18n.getUILanguage', []],
    ['runtime.getManifest', []], ['runtime.getURL', ['x']],
  ];

  const call = ([path, args]) => {
    const dot = path.lastIndexOf('.');
    const owner = dot < 0 ? api : dig(api, path.slice(0, dot));
    const member = owner?.[path.slice(dot + 1)];
    if (typeof member !== 'function') return Promise.resolve('missing');
    const answer = new Promise((resolve, reject) => {
      try {
        const result = member.apply(owner, args);
        if (result && typeof result.then === 'function') result.then(() => resolve('ok'), reject);
        else resolve('ok');
      } catch (error) { reject(error); }
    });
    return Promise.race([answer, timeout(4000)]).catch(error => `error: ${String(error?.message ?? error).slice(0, 160)}`);
  };

  (async () => {
    const results = {};
    for (const entry of calls) results[entry[0]] = await call(entry);
    __wekSend({ kind: 'apis', surface, calls: results });
  })();
})();
