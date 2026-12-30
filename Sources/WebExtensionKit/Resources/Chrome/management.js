// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// management: getSelf needs no permission; the rest asks the browser's ExtensionHost.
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
