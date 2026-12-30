// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// EyeDropper: Chrome's screen color picker. WebKit has none, so extension pages get one backed by macOS's color
// sampler through ExtensionHostBridge. As in Chrome, open() needs a user gesture, one picker is open at a time, and
// the promise resolves with { sRGBHex } or rejects with an AbortError when the user cancels or the signal aborts.
// Content scripts and the page's world can't reach the bridge, so they still have none.
if (typeof window === 'object' && typeof window.EyeDropper !== 'function') {
  let opened = null;
  class EyeDropper {
    open(options = {}) {
      const failure = (message, name) => Promise.reject(new DOMException(`Failed to execute 'open' on 'EyeDropper': ${message}`, name));
      const signal = options?.signal;
      if (signal?.aborted) return Promise.reject(signal.reason);
      if (navigator.userActivation && !navigator.userActivation.isActive) return failure('EyeDropper::open() requires user gesture.', 'NotAllowedError');
      if (opened) return failure('EyeDropper is already open.', 'InvalidStateError');
      const pick = new Promise((resolve, reject) => {
        const abort = () => { opened = null; reject(signal.reason); };
        signal?.addEventListener('abort', abort, { once: true });
        hostCall('eyeDropper.open').then(color => {
          signal?.removeEventListener('abort', abort);
          if (opened !== pick) return;
          opened = null;
          if (color) resolve({ sRGBHex: color });
          else reject(new DOMException('The user canceled the selection.', 'AbortError'));
        }, error => {
          if (opened === pick) opened = null;
          reject(error);
        });
      });
      opened = pick;
      return pick;
    }
  }
  Object.defineProperty(window, 'EyeDropper', { value: EyeDropper, writable: true, configurable: true });
}
