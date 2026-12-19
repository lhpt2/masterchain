#!/usr/bin/env bash
# Sets the version everywhere it is defined: config.mk, Cargo.toml, Cargo.lock (workspace
# crates), Resources/Info.plist (CFBundleShortVersionString; CFBundleVersion one up) and
# CHANGELOG.md ("## Unreleased" becomes "## <version>", a new empty "## Unreleased" on top).
# Usage: Tools/set-version.sh 4.1 [build]   (run from the repository root)
set -euo pipefail
[ $# -ge 1 ] || { echo "usage: $0 VERSION [BUILD]" >&2; exit 1; }
cd "$(dirname "$0")/.."
python3 - "$@" <<'PY'
import re, sys
v = sys.argv[1]
if not re.fullmatch(r'\d+\.\d+(\.\d+)?', v):
    sys.exit(f"not a version: {v}")
full = v if v.count('.') == 2 else v + '.0'

def edit(path, fn):
    with open(path) as f: s = f.read()
    with open(path, 'w') as f: f.write(fn(s))

t = open('Cargo.toml').read()
old = re.search(r'^version = "(.*)"', t, re.M).group(1)
edit('Cargo.toml', lambda s: re.sub(r'^version = ".*"', f'version = "{full}"', s, count=1, flags=re.M))
edit('Cargo.lock', lambda s: '\n\n'.join(
    b.replace(f'version = "{old}"', f'version = "{full}"')
    if b.startswith('[[package]]') and 'source =' not in b else b
    for b in s.split('\n\n')))

p = open('Resources/Info.plist').read()
build = sys.argv[2] if len(sys.argv) > 2 else str(int(re.search(r'CFBundleVersion</key>\s*<string>(\d+)', p).group(1)) + 1)
edit('Resources/Info.plist', lambda s: re.sub(r'(CFBundleVersion</key>\s*<string>)[^<]*', r'\g<1>' + build,
    re.sub(r'(CFBundleShortVersionString</key>\s*<string>)[^<]*', r'\g<1>' + v, s)))
edit('config.mk', lambda s: re.sub(r'^VERSION(\s*)= .*', r'VERSION\g<1>= ' + v, s, count=1, flags=re.M))
edit('CHANGELOG.md', lambda s: s.replace('## Unreleased', f'## Unreleased\n\n## {v}', 1))
print(f"version {v} (Cargo {full}), build {build}")
PY
