// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// tabs, windows and webNavigation: Chrome's enums, zoom settings for WebKit's per-tab automatic zoom, and highlight
// for a browser with one selected tab per window.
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
