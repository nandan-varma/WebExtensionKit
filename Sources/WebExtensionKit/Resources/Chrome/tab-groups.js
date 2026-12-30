// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// tabGroups and tabs.group/ungroup, answered by the browser's ExtensionHost.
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
