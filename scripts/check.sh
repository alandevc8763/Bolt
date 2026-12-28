#!/bin/bash
# Everything CI runs: script syntax, translations, core tests and the app build.
set -euo pipefail
cd "$(dirname "$0")/.."
for f in build.sh install.sh scripts/*.sh; do bash -n "$f"; done
sh -n Resources/scripting/bin/bolt
# In a UTF-8 locale the bash of macOS takes the first byte of a character such as "…" for a part of the variable name before it.
if LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~[:space:]]' build.sh install.sh scripts/*.sh Resources/scripting/bin/bolt; then
  echo 'Write ${NAME} before a character that is not ASCII.'; exit 1
fi
python3 -c 'import ast,sys; [ast.parse(open(f, encoding="utf-8").read()) for f in sys.argv[1:]]' Resources/scripting/bolt.py scripts/*.py
plutil -lint -s Resources/Info.plist Resources/*.lproj/*.strings
python3 scripts/check_language.py
python3 scripts/build_guide.py --check
./build.sh test
./build.sh
codesign --verify --deep --strict build/Bolt.app
echo "All checks passed."
