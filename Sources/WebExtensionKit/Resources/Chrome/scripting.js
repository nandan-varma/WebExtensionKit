// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// scripting: Chrome's enums, and injected files that get WebExtensionKit's globals first, as content scripts do.
fill(api.scripting, {
  ExecutionWorld: { ISOLATED: 'ISOLATED', MAIN: 'MAIN', USER_SCRIPT: 'USER_SCRIPT' },
  StyleOrigin: { AUTHOR: 'AUTHOR', USER: 'USER' },
});
// Files injected into a page get globals.js first, as manifest content scripts do.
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
