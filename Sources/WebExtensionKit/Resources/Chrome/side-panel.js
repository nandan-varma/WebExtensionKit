// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// sidePanel: its options are kept by ExtensionHostBridge, and the browser's ExtensionHost shows the panel.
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
