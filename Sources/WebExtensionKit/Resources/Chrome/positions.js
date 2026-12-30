// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tabs and windows cross to ExtensionHostBridge by position, the one identity both sides share: a window's index in
// windows.getAll() (the controller's openWindows order) and a tab's index in its window.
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
