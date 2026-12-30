// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Extension pages and the background identify as the Chrome release the store served the extension to: user agent,
// appVersion and userAgentData. Content scripts see the page's real user agent.
// Extension pages and the background identify as the Chrome release the store served the extension to.
// Content scripts see the page's real user agent.
if (location.protocol === 'webkit-extension:') {
  const major = CHROME_VERSION.split('.')[0];
  const userAgent = `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${CHROME_VERSION} Safari/537.36`;
  const navigatorPrototype = Object.getPrototypeOf(navigator);
  Object.defineProperty(navigatorPrototype, 'userAgent', { get: () => userAgent, configurable: true });
  Object.defineProperty(navigatorPrototype, 'appVersion', { get: () => userAgent.slice('Mozilla/'.length), configurable: true });
  if (!('userAgentData' in navigator)) {
    const brands = [{ brand: 'Chromium', version: major }, { brand: 'Google Chrome', version: major }, { brand: 'Not_A Brand', version: '24' }];
    const arm = /arm|aarch/i.test(navigator.platform) || !navigator.platform;
    const high = {
      architecture: arm ? 'arm' : 'x86', bitness: '64', brands, fullVersionList: brands.map(({ brand }) => ({ brand, version: brand === 'Not_A Brand' ? '24.0.0.0' : CHROME_VERSION })),
      mobile: false, model: '', platform: 'macOS', platformVersion: '15.0.0', uaFullVersion: CHROME_VERSION, wow64: false, formFactors: ['Desktop'],
    };
    const data = {
      brands, mobile: false, platform: 'macOS',
      getHighEntropyValues: hints => Promise.resolve(Object.fromEntries([['brands', brands], ['mobile', false], ['platform', 'macOS'],
        ...[...(hints ?? [])].filter(hint => hint in high).map(hint => [hint, high[hint]])])),
      toJSON: () => ({ brands, mobile: false, platform: 'macOS' }),
    };
    Object.defineProperty(navigatorPrototype, 'userAgentData', { get: () => data, configurable: true });
  }
}
