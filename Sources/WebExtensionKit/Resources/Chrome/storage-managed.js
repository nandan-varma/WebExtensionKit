// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// storage.managed, which WebKit lacks: empty and read-only, as in Chrome with no enterprise policy.
if (api.storage && !('managed' in api.storage)) {
  const readOnly = name => (...args) =>
    settle(Promise.reject(new Error(`storage.managed.${name}() isn't supported: managed storage is read-only.`)), callbackOf(args));
  define(api.storage, 'managed', {
    get: answer({}), getBytesInUse: answer(0), getKeys: answer([]),
    set: readOnly('set'), remove: readOnly('remove'), clear: readOnly('clear'), setAccessLevel: readOnly('setAccessLevel'),
    onChanged: event(),
  });
}
