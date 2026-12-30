// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// runtime and Manifest 2's extension namespace: Chrome's enums and the members WebKit lacks.
fill(api.runtime, {
  ...events('onUpdateAvailable', 'onRestartRequired', 'onSuspend', 'onSuspendCanceled', 'onUserScriptMessage',
    'onBrowserUpdateAvailable', 'onConnectNative', 'onUserScriptConnect'),
  OnInstalledReason: { INSTALL: 'install', UPDATE: 'update', CHROME_UPDATE: 'chrome_update', SHARED_MODULE_UPDATE: 'shared_module_update' },
  OnRestartRequiredReason: { APP_UPDATE: 'app_update', OS_UPDATE: 'os_update', PERIODIC: 'periodic' },
  PlatformOs: { MAC: 'mac', WIN: 'win', ANDROID: 'android', CROS: 'cros', LINUX: 'linux', OPENBSD: 'openbsd', FUCHSIA: 'fuchsia' },
  PlatformArch: { ARM: 'arm', ARM64: 'arm64', X86_32: 'x86-32', X86_64: 'x86-64', MIPS: 'mips', MIPS64: 'mips64', RISCV64: 'riscv64' },
  PlatformNaclArch: { ARM: 'arm', X86_32: 'x86-32', X86_64: 'x86-64', MIPS: 'mips', MIPS64: 'mips64' },
  ContextType: { TAB: 'TAB', POPUP: 'POPUP', BACKGROUND: 'BACKGROUND', OFFSCREEN_DOCUMENT: 'OFFSCREEN_DOCUMENT', SIDE_PANEL: 'SIDE_PANEL', DEVELOPER_TOOLS: 'DEVELOPER_TOOLS' },
  RequestUpdateCheckStatus: { THROTTLED: 'throttled', NO_UPDATE: 'no_update', UPDATE_AVAILABLE: 'update_available' },
  requestUpdateCheck: answer({ status: 'no_update' }),
  restart: unsupported('runtime.restart'),
  restartAfterDelay: unsupported('runtime.restartAfterDelay'),
  getContexts: host('runtime.getContexts', filter => filter ?? {}),
});

// MARK: extension (Manifest 2)
fill(ensure(api, 'extension'), {
  ViewType: { TAB: 'tab', POPUP: 'popup' },
  getURL: path => api.runtime.getURL(path),
  inIncognitoContext: false,
  isAllowedIncognitoAccess: answer(false),
  isAllowedFileSchemeAccess: answer(false),
  getViews: () => [],
  getBackgroundPage: () => null,
  setUpdateUrlData: () => {},
});
