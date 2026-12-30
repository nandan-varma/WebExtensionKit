// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// requestIdleCallback, cancelIdleCallback: Chrome has them in every window, so extensions call them in pages, content
// scripts and the page's own world without checking. WebKit has neither. Each callback runs in its own task once
// pending work is done, in the order requested, with an IdleDeadline: timeRemaining() counts down from Chrome's 50 ms
// idle period, and didTimeout says the `timeout` option ran out first. Workers get nothing, as in Chrome.
// This module runs alone in the page's own world (main-world.js), so it uses nothing from core.js.
if (typeof window === 'object' && typeof window.requestIdleCallback !== 'function') {
  const idlePeriod = 50;
  const timers = new Map();
  let lastHandle = 0;
  class IdleDeadline {
    #start;
    #didTimeout;
    constructor(start, didTimeout) { this.#start = start; this.#didTimeout = didTimeout; }
    get didTimeout() { return this.#didTimeout; }
    timeRemaining() { return Math.max(0, idlePeriod - (performance.now() - this.#start)); }
  }
  const operations = {
    requestIdleCallback(callback, options = {}) {
      if (typeof callback !== 'function') {
        throw new TypeError("Failed to execute 'requestIdleCallback' on 'Window': parameter 1 is not of type 'Function'.");
      }
      const handle = ++lastHandle;
      const requested = performance.now();
      const timeout = Math.max(0, Number(options?.timeout) || 0);
      timers.set(handle, setTimeout(() => {
        timers.delete(handle);
        const start = performance.now();
        callback(new IdleDeadline(start, timeout > 0 && start - requested >= timeout));
      }, 1));
      return handle;
    },
    cancelIdleCallback(handle) {
      clearTimeout(timers.get(handle));
      timers.delete(handle);
    },
  };
  for (const [name, value] of Object.entries(operations)) {
    Object.defineProperty(window, name, { value, writable: true, enumerable: true, configurable: true });
  }
  Object.defineProperty(window, 'IdleDeadline', { value: IdleDeadline, writable: true, configurable: true });
}
