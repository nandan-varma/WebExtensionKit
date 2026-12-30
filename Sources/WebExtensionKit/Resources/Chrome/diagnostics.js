// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Diagnostics: what Chrome's extension error page collects (uncaught errors, unhandled rejections, console.error and
// console.warn) also reaches the browser through ExtensionHostBridge, which logs it and hands it to the browser's
// ExtensionHost. Each distinct message is reported once per context, up to a limit. Content scripts can't reach the
// bridge; WebKit records their uncaught errors itself.
{
  const page = self.location.pathname;
  const where = typeof document === 'undefined' || page === '/_generated_background_page.html'
    || page === `/${String(manifest.background?.page ?? '').replace(/^\//, '')}` ? 'background' : page;
  const consoleError = console.error.bind(console);
  const consoleWarn = console.warn.bind(console);
  const limit = 100;
  const reported = new Set();
  // WebKit's stacks leave out the message.
  const text = value => {
    if (value instanceof Error) return `${value.name}: ${value.message}${value.stack ? `\n${value.stack}` : ''}`;
    if (typeof value === 'string') return value;
    try { return JSON.stringify(value) ?? String(value); } catch { return String(value); }
  };
  const report = (kind, text) => {
    text = text.slice(0, 2000);
    if (reported.size > limit || reported.has(text)) return;
    reported.add(text);
    const message = reported.size > limit ? `More than ${limit} distinct messages; the rest aren't reported.` : text;
    hostCall('diagnostics.report', { kind, location: where, message })
      .catch(error => consoleError('WebExtensionKit couldn’t report a diagnostic:', error));
  };
  self.addEventListener('error', event => {
    const place = event.filename ? ` (${event.filename.replace(self.location.origin, '')}:${event.lineno}:${event.colno})` : '';
    report('error', text(event.error ?? event.message) + place);
  });
  self.addEventListener('unhandledrejection', event => report('rejection', text(event.reason)));
  console.error = (...values) => {
    report('consoleError', values.map(text).join(' '));
    consoleError(...values);
  };
  console.warn = (...values) => {
    report('consoleWarning', values.map(text).join(' '));
    consoleWarn(...values);
  };
}
