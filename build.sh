#!/bin/bash
# Builds build/Bolt.app with swiftc only; no Xcode or SwiftPM needed.
#   ./build.sh        build the app
#   ./build.sh test   build and run the core tests
set -euo pipefail
cd "$(dirname "$0")"
OUT=build; LIB=$OUT/lib
FLAGS=(-swift-version 5 -target "$(uname -m)-apple-macos14.0")
mkdir -p "$LIB"

if [[ "${1:-}" == test ]]; then
  rm -f $OUT/tests
  swiftc "${FLAGS[@]}" -o $OUT/bolt-connect Sources/Connect/main.swift Sources/Core/{Telnet,Serial,LaunchError,Language}.swift
  swiftc "${FLAGS[@]}" -o $OUT/tests Sources/Core/*.swift Tests/main.swift
  exec $OUT/tests
fi

# The terminal engine rarely changes, so it is only rebuilt when its sources do.
if [[ ! -f $LIB/libSwiftTerm.a || -n "$(find Vendor/SwiftTerm -newer $LIB/libSwiftTerm.a -name '*.swift' -print -quit)" ]]; then
  echo "Building SwiftTerm…"
  find Vendor/SwiftTerm -name '*.swift' -print0 | xargs -0 swiftc "${FLAGS[@]}" -O -wmo -parse-as-library \
    -suppress-warnings -module-name SwiftTerm -emit-module -emit-module-path $LIB/SwiftTerm.swiftmodule \
    -emit-library -static -o $LIB/libSwiftTerm.a
fi

echo "Building Bolt…"
APP=$OUT/Bolt.app
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
swiftc "${FLAGS[@]}" -O -wmo -parse-as-library -module-name Bolt -I $LIB -L $LIB -lSwiftTerm \
  -o $APP/Contents/MacOS/Bolt Sources/Core/*.swift Sources/App/*.swift
swiftc "${FLAGS[@]}" -O -wmo -o $APP/Contents/MacOS/bolt-connect \
  Sources/Connect/main.swift Sources/Core/{Telnet,Serial,LaunchError,Language}.swift
strip -x $APP/Contents/MacOS/Bolt $APP/Contents/MacOS/bolt-connect
rm -rf $APP/Contents/Resources/scripting
cp -R Resources/scripting $APP/Contents/Resources/scripting
cp Resources/Info.plist $APP/Contents/Info.plist
for l in en zh-Hant; do mkdir -p $APP/Contents/Resources/$l.lproj; cp Resources/$l.lproj/*.strings $APP/Contents/Resources/$l.lproj/; done
cp Resources/completions.txt $APP/Contents/Resources/completions.txt
cp Resources/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
cp LICENSE $APP/Contents/Resources/Bolt-LICENSE.txt
cp Vendor/SwiftTerm/LICENSE $APP/Contents/Resources/SwiftTerm-LICENSE.txt
codesign --force --sign - $APP/Contents/MacOS/bolt-connect 2>/dev/null
codesign --force --sign - $APP 2>/dev/null
echo "Done: $APP ($(du -sh $APP | cut -f1 | tr -d ' '))"
