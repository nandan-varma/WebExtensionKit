// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Diagnostics: what an extension's developer sees in Chrome's console (uncaught errors, unhandled rejections and
// console.error) also reaches the browser, through ExtensionHostBridge, which logs it and hands it to the browser's
// ExtensionHost. Without it, an extension that fails without an uncaught error, like a popup that renders nothing,
// leaves no trace. Each distinct message is reported once per context, up to a limit. Content scripts can't reach
// the bridge; WebKit records their uncaught errors itself.
{
  const page = self.location.pathname;
  const where = typeof document === 'undefined' || page === '/_generated_background_page.html'
    || page === `/${String(manifest.background?.page ?? '').replace(/^\//, '')}` ? 'background' : page;
  const consoleError = console.error.bind(console);
  const limit = 100;
  const reported = new Set();
  // WebKit's stacks leave out the message.
  const text = value => {
    if (value instanceof Error) return `${value.name}: ${value.message}${value.stack ? `\n${value.stack}` : ''}`;
    if (typeof value === 'string') return value;
    try { return JSON.stringify(value) ?? String(value); } catch { return String(value); }
  };
  const report = (kind, message) => {
    message = message.slice(0, 2000);
    if (reported.has(message) || reported.size > limit) return;
    reported.add(message);
    if (reported.size > limit) message = `More than ${limit} distinct messages; the rest aren't reported.`;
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
}
