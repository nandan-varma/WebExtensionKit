// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// scripting: Chrome's enums, and injected scripts that run after their world's prelude, as content scripts do.
fill(api.scripting, {
  ExecutionWorld: { ISOLATED: 'ISOLATED', MAIN: 'MAIN', USER_SCRIPT: 'USER_SCRIPT' },
  StyleOrigin: { AUTHOR: 'AUTHOR', USER: 'USER' },
});
// Every injected script runs after its world's prelude, as manifest content scripts do: globals.js in the
// extension's isolated world, main-world.js in the page's own world.
const preludeFor = world => (world === 'MAIN' ? MAIN_WORLD_PATH : GLOBALS_PATH);
const startsWith = (files, prelude) => files[0] === prelude || files[0] === prelude.slice(1);
const withPrelude = (files, world) => {
  if (!Array.isArray(files) || files.length === 0 || world === 'USER_SCRIPT') return files;
  const prelude = preludeFor(world);
  return startsWith(files, prelude) ? files : [prelude, ...files];
};
// A function can't take a file in front of it, so its prelude is injected into the same frames first.
wrap(api.scripting, 'executeScript', native => (...args) => {
  const [injection, ...rest] = withoutCallback(args);
  if (!injection || typeof injection !== 'object' || injection.world === 'USER_SCRIPT') return native(...args);
  if (Array.isArray(injection.files)) {
    const run = native({ ...injection, files: withPrelude(injection.files, injection.world) }, ...rest);
    return settle(run, callbackOf(args));
  }
  if (typeof injection.func !== 'function') return native(...args);
  // Only the keys that say where: WebKit rejects an injection with both `func` and `files`.
  const { func: _func, args: _args, files: _files, ...where } = injection;
  const run = Promise.resolve(native({ ...where, files: [preludeFor(injection.world)] }))
    .then(() => native(injection, ...rest));
  return settle(run, callbackOf(args));
});
const withPreludeJS = script => (Array.isArray(script?.js) ? { ...script, js: withPrelude(script.js, script.world) } : script);
wrap(api.scripting, 'registerContentScripts', native => (scripts, ...rest) => native(Array.isArray(scripts) ? scripts.map(withPreludeJS) : scripts, ...rest));
wrap(api.scripting, 'updateContentScripts', native => (scripts, ...rest) => native(Array.isArray(scripts) ? scripts.map(withPreludeJS) : scripts, ...rest));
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
