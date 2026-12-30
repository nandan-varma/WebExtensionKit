// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Browser settings Chrome exposes and WebKit doesn't: privacy (read-only) and fontSettings.
// Chrome's settings objects. WebKit doesn't let extensions change these, so each answers its value as
// not_controllable, which is what Chrome answers for a setting it won't let the extension change.
const setting = (name, value) => ({
  get: answer({ value, levelOfControl: 'not_controllable' }),
  set: unsupported(`${name}.set`),
  clear: unsupported(`${name}.clear`),
  onChange: event(),
});
const settings = (prefix, values) => Object.fromEntries(Object.entries(values).map(([key, value]) => [key, setting(`${prefix}.${key}`, value)]));
namespace('privacy', {
  IPHandlingPolicy: { DEFAULT: 'default', DEFAULT_PUBLIC_AND_PRIVATE_INTERFACES: 'default_public_and_private_interfaces', DEFAULT_PUBLIC_INTERFACE_ONLY: 'default_public_interface_only', DISABLE_NON_PROXIED_UDP: 'disable_non_proxied_udp' },
  network: settings('privacy.network', { networkPredictionEnabled: true, webRTCIPHandlingPolicy: 'default' }),
  services: settings('privacy.services', {
    alternateErrorPagesEnabled: false, autofillEnabled: false, autofillAddressEnabled: false, autofillCreditCardEnabled: false,
    passwordSavingEnabled: false, safeBrowsingEnabled: true, safeBrowsingExtendedReportingEnabled: false, searchSuggestEnabled: true,
    spellingServiceEnabled: false, translationServiceEnabled: false,
  }),
  websites: settings('privacy.websites', {
    thirdPartyCookiesAllowed: false, hyperlinkAuditingEnabled: true, referrersEnabled: true, doNotTrackEnabled: false,
    protectedContentEnabled: true, topicsEnabled: false, fledgeEnabled: false, adMeasurementEnabled: false, relatedWebsiteSetsEnabled: false,
  }),
});
namespace('fontSettings', {
  ...events('onFontChanged', 'onDefaultFontSizeChanged', 'onDefaultFixedFontSizeChanged', 'onMinimumFontSizeChanged'),
  GenericFamily: { STANDARD: 'standard', SANSSERIF: 'sansserif', SERIF: 'serif', FIXED: 'fixed', CURSIVE: 'cursive', FANTASY: 'fantasy', MATH: 'math' },
  LevelOfControl: { NOT_CONTROLLABLE: 'not_controllable', CONTROLLED_BY_OTHER_EXTENSIONS: 'controlled_by_other_extensions', CONTROLLABLE_BY_THIS_EXTENSION: 'controllable_by_this_extension', CONTROLLED_BY_THIS_EXTENSION: 'controlled_by_this_extension' },
  getFontList: host('fontSettings.getFontList'),
  getFont: (details, ...rest) => answer({ fontId: { serif: 'Times', fixed: 'Courier', sansserif: 'Helvetica' }[details?.genericFamily] ?? 'Times', levelOfControl: 'not_controllable' })(...rest),
  getDefaultFontSize: answer({ pixelSize: 16, levelOfControl: 'not_controllable' }),
  getDefaultFixedFontSize: answer({ pixelSize: 13, levelOfControl: 'not_controllable' }),
  getMinimumFontSize: answer({ pixelSize: 0, levelOfControl: 'not_controllable' }),
  ...Object.fromEntries(['setFont', 'clearFont', 'setDefaultFontSize', 'clearDefaultFontSize', 'setDefaultFixedFontSize',
    'clearDefaultFixedFontSize', 'setMinimumFontSize', 'clearMinimumFontSize'].map(name => [name, unsupported(`fontSettings.${name}`)])),
});
