#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
# was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Builds Sources/WebExtensionHarness/Resources/ChromeAPIs.json from Google's `chrome-types` package (Apache-2.0),
which is generated from Chromium's API schemas.

    npm pack chrome-types && mkdir x && tar xzf chrome-types-*.tgz -C x
    python3 -I Scripts/chrome-apis.py x/package/_all.d.ts > Sources/WebExtensionHarness/Resources/ChromeAPIs.json

Each namespace lists its functions, events and properties (constants and enums), the permission it needs, and
whether Chrome offers it to extensions on macOS. `wek apis` compares the browser against this list.
"""
import json
import re
import sys

source = open(sys.argv[1], encoding="utf-8").read().splitlines()
namespaces = {}
current = None
tags = {}
doc = []
in_doc = False
for line in source:
    stripped = line.strip()
    if stripped.startswith("/**"):
        doc, in_doc = [], True
    if in_doc:
        doc.append(stripped)
        if stripped.endswith("*/"):
            in_doc = False
            tags = {}
            for entry in doc:
                match = re.match(r"\*\s*@chrome-([a-z-]+)\s*(.*)", entry)
                if match:
                    tags.setdefault(match.group(1), []).append(match.group(2))
        continue
    match = re.match(r"^  export namespace ([\w.]+) \{", line)
    if match:
        name = match.group(1)
        platforms = tags.get("platform", [])
        namespaces[name] = {
            "permission": (tags.get("permission") or [None])[0],
            "apps": "platform-apps" in tags,
            "platforms": platforms,
            "functions": [], "events": [], "properties": [],
        }
        current = namespaces[name]
        tags = {}
        continue
    if current is None:
        continue
    match = re.match(r"^    export (const|function|enum) (\w+)", line)
    if match:
        kind, member = match.groups()
        if kind == "function":
            if member not in current["functions"]:
                current["functions"].append(member)
        elif kind == "const" and re.match(r"^    export const \w+: events\.Event", line):
            current["events"].append(member)
        else:
            current["properties"].append(member)
    tags = {}

for name, entry in namespaces.items():
    for key in ("functions", "events", "properties"):
        entry[key] = sorted(set(entry[key]))
# Namespaces for Chrome apps, ChromeOS-only or enterprise-only APIs are not offered to extensions on a Mac.
for entry in namespaces.values():
    entry["onMac"] = not entry["apps"] and (not entry["platforms"] or "mac" in entry["platforms"])
json.dump(dict(sorted(namespaces.items())), sys.stdout, indent=1)
print()
