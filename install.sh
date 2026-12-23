#!/bin/bash
# Installs Bolt from its GitHub releases. Never uses sudo.
#   curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash
#   … | bash -s -- [VERSION] [--prefix DIR] [--lang en|zh-Hant]
set -euo pipefail

REPO=alandevc8763/Bolt
VERSION="" PREFIX="" LANGUAGE=en WORK=""

say() { if [[ $LANGUAGE == zh* ]]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi; }
fail() { say "Error: $1" "錯誤:$2" >&2; exit 1; }
cleanup() { if [[ -n $WORK ]]; then rm -rf "$WORK"; fi; }

# In a function, so that a download cut short never runs half a script.
main() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      --prefix) [[ $# -ge 2 ]] || fail "--prefix needs a folder" "--prefix 需要資料夾"; PREFIX=$2; shift 2 ;;
      --lang) [[ $# -ge 2 ]] || fail "--lang needs a language" "--lang 需要語言"; LANGUAGE=$2; shift 2 ;;
      -h|--help) echo "usage: install.sh [VERSION] [--prefix DIR] [--lang en|zh-Hant]"; exit 0 ;;
      -*) fail "unknown option $1" "不認識的選項 $1" ;;
      *) VERSION=${1#[vV]}; shift ;;
    esac
  done
  case $LANGUAGE in en|zh-Hant|zh-TW) ;; *) LANGUAGE=en; fail "--lang must be en or zh-Hant" "" ;; esac

  [[ $(uname -s) == Darwin ]] || fail "Bolt runs only on macOS." "Bolt 只能在 macOS 上執行。"
  [[ $(sysctl -n hw.optional.arm64 2>/dev/null || echo 0) == 1 ]] ||
    fail "The download needs Apple Silicon. On Intel, build from source with ./build.sh." "下載檔只支援 Apple Silicon。Intel Mac 請下載原始碼後執行 ./build.sh。"
  [[ $(sw_vers -productVersion | cut -d. -f1) -ge 14 ]] || fail "Bolt needs macOS 14 or newer." "Bolt 需要 macOS 14 以上。"
  if [[ -n $VERSION && ! $VERSION =~ ^[0-9]+(\.[0-9]+)*$ ]]; then fail "invalid version $VERSION" "版本 $VERSION 的格式不正確"; fi

  if [[ -z $PREFIX ]]; then
    PREFIX=/Applications
    [[ -w $PREFIX ]] || PREFIX=$HOME/Applications
  fi
  mkdir -p "$PREFIX"
  PREFIX=$(cd "$PREFIX" && pwd -P)
  local app=$PREFIX/Bolt.app
  if [[ -e $app && $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null) != local.bolt.terminal ]]; then
    fail "$app is a different app and was left alone. Use --prefix to choose another folder." "$app 是另一個 App,沒有更動。請用 --prefix 指定其他資料夾。"
  fi
  # Not `ps | grep -q`: with pipefail that reports failure when grep stops reading early.
  local running; running=$(ps -axo comm=)
  if [[ $'\n'$running$'\n' == *$'\n'"$app/Contents/MacOS/Bolt"$'\n'* ]]; then
    fail "Bolt is running. Quit it with Cmd-Q and try again." "Bolt 正在執行。請先按 Cmd-Q 結束,再試一次。"
  fi

  # Inside the target folder, so that the final step is a rename and never half a copy.
  WORK=$(mktemp -d "$PREFIX/.bolt-install.XXXXXX")
  trap cleanup EXIT

  say "Finding the release…" "正在尋找版本…"
  local api=https://api.github.com/repos/$REPO/releases/latest
  if [[ -n $VERSION ]]; then api=https://api.github.com/repos/$REPO/releases/tags/v$VERSION; fi
  curl -fsSL "$api" -o "$WORK/release.json" || fail "could not find this release on GitHub" "在 GitHub 上找不到這個版本"
  VERSION=$(plutil -extract tag_name raw "$WORK/release.json"); VERSION=${VERSION#v}
  local name=Bolt-$VERSION-arm64.zip digest="" i=0 asset
  while asset=$(plutil -extract "assets.$i.name" raw "$WORK/release.json" 2>/dev/null); do
    if [[ $asset == "$name" ]]; then digest=$(plutil -extract "assets.$i.digest" raw "$WORK/release.json" 2>/dev/null || true); fi
    i=$((i + 1))
  done
  [[ $digest == sha256:* ]] || fail "release $VERSION has no verifiable download" "$VERSION 版沒有可以驗證的下載檔"

  say "Downloading Bolt ${VERSION}…" "正在下載 Bolt ${VERSION}…"
  curl -fsSL "https://github.com/$REPO/releases/download/v$VERSION/$name" -o "$WORK/bolt.zip" || fail "download failed" "下載失敗"
  [[ $(shasum -a 256 "$WORK/bolt.zip" | cut -d' ' -f1) == "${digest#sha256:}" ]] || fail "the checksum does not match, nothing was installed" "校驗碼不符,沒有安裝"
  ditto -x -k "$WORK/bolt.zip" "$WORK/new"
  codesign --verify --deep --strict "$WORK/new/Bolt.app" 2>/dev/null || fail "the app is damaged, nothing was installed" "App 已損壞,沒有安裝"

  if [[ -e $app ]]; then mv "$app" "$WORK/old.app"; fi
  if ! mv "$WORK/new/Bolt.app" "$app"; then
    if [[ -e $WORK/old.app ]]; then mv "$WORK/old.app" "$app"; fi
    fail "could not write to $PREFIX" "無法寫入 $PREFIX"
  fi
  say "Installed Bolt $VERSION in $app" "已將 Bolt $VERSION 安裝到 $app"
  say "Open it with: open \"$app\"" "開啟:open \"$app\""
}

main "$@"
