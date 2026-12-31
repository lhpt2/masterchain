#!/usr/bin/env python3
"""Every key in Keys.swift has a place in a settings file or scene (a `.at(Keys.<name>, …)` in a
`settingFields` list) or is listed in `Keys.transient`. Exits 1 and names the keys that have
neither: a setting added without its place would silently be left out of settings.cson and the
scenes."""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent / "Sources" / "MasterChain"
keys_file = (root.parent / "MasterChainFoundation" / "Keys.swift").read_text()
keys = re.findall(r"static let (\w+) = \"", keys_file)
transient = re.search(r"static let transient: Set<String> = \[([^\]]*)\]", keys_file)
transient = set(re.findall(r"\w+", transient.group(1))) if transient else set()
placed = set()
for path in root.rglob("*.swift"):
    placed |= set(re.findall(r"\.at\(Keys\.(\w+)[,)]", path.read_text()))
missing = [k for k in keys if k not in placed and k not in transient]
if missing:
    print("Keys without a place in a settings file or scene (add a SettingField, or list them in Keys.transient):")
    for key in missing:
        print("  " + key)
    sys.exit(1)
print(f"{len(keys)} keys: each in a settings file or scene, or transient.")
