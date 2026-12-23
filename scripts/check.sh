#!/bin/bash
# Everything CI runs: script syntax, translations, core tests and the app build.
set -euo pipefail
cd "$(dirname "$0")/.."
for f in build.sh install.sh scripts/*.sh; do bash -n "$f"; done
sh -n Resources/scripting/bin/bolt
python3 -c 'import ast,sys; [ast.parse(open(f, encoding="utf-8").read()) for f in sys.argv[1:]]' Resources/scripting/bolt.py scripts/*.py
plutil -lint -s Resources/Info.plist Resources/*.lproj/*.strings
python3 scripts/check_language.py
./build.sh test
./build.sh
codesign --verify --deep --strict build/Bolt.app
echo "All checks passed."
