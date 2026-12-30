// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

// declarativeNetRequest: Chrome's constants and the members WebKit lacks, and fixes for where WebKit's rule
// handling differs.
const dnr = api.declarativeNetRequest;
fill(dnr, {
  ...events('onRuleMatchedDebug'),
  ResourceType: resourceType,
  RuleActionType: { BLOCK: 'block', REDIRECT: 'redirect', ALLOW: 'allow', UPGRADE_SCHEME: 'upgradeScheme', MODIFY_HEADERS: 'modifyHeaders', ALLOW_ALL_REQUESTS: 'allowAllRequests' },
  HeaderOperation: { APPEND: 'append', SET: 'set', REMOVE: 'remove' },
  DomainType: { FIRST_PARTY: 'firstParty', THIRD_PARTY: 'thirdParty' },
  RequestMethod: { CONNECT: 'connect', DELETE: 'delete', GET: 'get', HEAD: 'head', OPTIONS: 'options', PATCH: 'patch', POST: 'post', PUT: 'put', OTHER: 'other' },
  UnsupportedRegexReason: { SYNTAX_ERROR: 'syntaxError', MEMORY_LIMIT_EXCEEDED: 'memoryLimitExceeded' },
  DYNAMIC_RULESET_ID: '_dynamic',
  SESSION_RULESET_ID: '_session',
  MAX_NUMBER_OF_REGEX_RULES: 1000,
  MAX_NUMBER_OF_SESSION_RULES: 5000,
  MAX_NUMBER_OF_DYNAMIC_RULES: dnr?.MAX_NUMBER_OF_DYNAMIC_AND_SESSION_RULES ?? 30000,
  MAX_NUMBER_OF_STATIC_RULESETS: 100,
  MAX_NUMBER_OF_ENABLED_STATIC_RULESETS: 50,
  GUARANTEED_MINIMUM_STATIC_RULES: 30000,
  MAX_NUMBER_OF_UNSAFE_DYNAMIC_RULES: 5000,
  MAX_NUMBER_OF_UNSAFE_SESSION_RULES: 5000,
  // Every static rule WebKit loads counts against the guaranteed minimum; there is no shared global pool.
  getAvailableStaticRuleCount: (...args) => settle((async () => {
    const enabled = new Set(await dnr.getEnabledRulesets());
    const counts = await Promise.all((manifest.declarative_net_request?.rule_resources ?? [])
      .filter(resource => enabled.has(resource.id))
      .map(resource => fetch(api.runtime.getURL(resource.path)).then(response => response.json()).then(rules => rules.length, () => 0)));
    return Math.max(0, 30000 - counts.reduce((sum, count) => sum + count, 0));
  })(), callbackOf(args)),
  // WebKit can't turn off single static rules, so none ever are.
  getDisabledRuleIds: answer([]),
  updateStaticRules: unsupported('declarativeNetRequest.updateStaticRules'),
  testMatchOutcome: unsupported('declarativeNetRequest.testMatchOutcome'),
});
// WebKit's content blocker understands a smaller regular expression language than Chrome's RE2 and rejects the
// whole update for one rule it can't compile, which leaves the extension with none. Rules WebKit can't run are
// dropped instead, with a warning naming them.
if (dnr && typeof dnr.isRegexSupported === 'function') {
  for (const name of ['updateDynamicRules', 'updateSessionRules']) {
    wrap(dnr, name, native => (options, ...rest) => {
      const rules = Array.isArray(options?.addRules) ? options.addRules : [];
      const regexRules = rules.filter(rule => typeof rule?.condition?.regexFilter === 'string');
      if (regexRules.length === 0) return native(options, ...rest);
      return settle((async () => {
        const verdicts = await Promise.all(regexRules.map(rule => dnr.isRegexSupported({
          regex: rule.condition.regexFilter, isCaseSensitive: rule.condition.isUrlFilterCaseSensitive ?? false,
        }).then(result => result?.isSupported !== false, () => false)));
        const dropped = new Set(regexRules.filter((rule, index) => !verdicts[index]));
        if (dropped.size > 0) {
          console.warn(`${BROWSER} can't run the regular expressions of ${dropped.size} rule(s), so it skips them: ${[...dropped].map(rule => rule.id).join(', ')}`);
        }
        return native({ ...options, addRules: rules.filter(rule => !dropped.has(rule)) });
      })(), callbackOf(rest));
    });
  }
}

// Chrome's updateEnabledRulesets is a set operation. WebKit's differs in two ways:
// - Disabling a ruleset that is already off fails with "exceeds the limit" (its count goes below zero), so the
//   update is reduced to the changes it makes. Unknown IDs stay in, for WebKit to reject as Chrome does.
// - While it compiles the rulesets a context starts with, an update that leaves none enabled fails with a bare
//   "Failed to apply rules." (other updates wait for the compile). That one is retried until the compile is done.
const staticRulesets = new Set((manifest.declarative_net_request?.rule_resources ?? []).map(resource => resource.id));
wrap(dnr, 'updateEnabledRulesets', native => (options, ...rest) => settle((async () => {
  const enabled = new Set(await dnr.getEnabledRulesets());
  const disable = (options?.disableRulesetIds ?? []).filter(id => enabled.has(id) || !staticRulesets.has(id));
  const enable = (options?.enableRulesetIds ?? []).filter(id => !enabled.has(id) || disable.includes(id));
  if (disable.length === 0 && enable.length === 0) return;
  const change = { ...options, disableRulesetIds: disable, enableRulesetIds: enable };
  for (const id of disable) enabled.delete(id);
  for (const id of enable) enabled.add(id);
  if (enabled.size > 0) return native(change);
  const deadline = Date.now() + 120000;
  for (;;) {
    try {
      return await native(change);
    } catch (error) {
      if (!/Failed to apply rules\.$/.test(String(error?.message)) || Date.now() > deadline) throw error;
      await new Promise(resolve => setTimeout(resolve, 250));
    }
  }
})(), callbackOf(rest)));
