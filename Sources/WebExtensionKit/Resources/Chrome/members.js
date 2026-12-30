// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// WebKit's API members aren't own enumerable properties, so `Object.keys(chrome.runtime)` misses sendMessage, and
// libraries that wrap the API by walking it (chrome-promise, used by ColorZilla) lose most of it. Members Chrome
// gives the extension (ChromeAPIs.json, for its permissions) become own enumerable properties.
const members = __CHROME_MEMBERS__;
const dynamic = new Set(['lastError']);
const reify = (target, names) => {
  if (!target || typeof target !== 'object') return;
  for (const name of names) {
    if (dynamic.has(name) || Object.prototype.hasOwnProperty.call(target, name) || !(name in target)) continue;
    let value;
    try { value = target[name]; } catch { continue; }
    if (value === undefined) continue;
    Object.defineProperty(target, name, { value, writable: true, enumerable: true, configurable: true });
  }
};
for (const [path, names] of Object.entries(members)) {
  let target = api;
  for (const part of path.split('.')) {
    if (!target || !Object.prototype.hasOwnProperty.call(target, part) && !(part in target)) { target = null; break; }
    target = target[part];
  }
  if (!target) continue;
  held.add(target);
  reify(target, names);
}
