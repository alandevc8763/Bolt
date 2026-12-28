# Contributing

Bug reports and pull requests are welcome, in English or Traditional Chinese.

## Set up

You need macOS 14 or newer and the Xcode Command Line Tools (`xcode-select --install`). Xcode itself is not needed.

```bash
./build.sh          # build build/Bolt.app
./build.sh test     # build and run the core tests
scripts/check.sh    # everything CI runs
```

To try changes without touching your own hosts, point Bolt at another folder:

```bash
BOLT_DATA_DIR="$(mktemp -d)" build/Bolt.app/Contents/MacOS/Bolt
```

## Project layout

```text
Sources/Core/       models, commands, SFTP, scripts; no interface code, covered by Tests/
Sources/App/        SwiftUI interface and terminal sessions
Sources/Connect/    bolt-connect: Telnet, serial, and the helper that ssh and scripts call
Resources/          Info.plist, app icon (drawn by scripts/make_icon.swift), translations of system texts, the Python and shell script API
Tests/main.swift    core tests, a plain program without a test framework
Vendor/SwiftTerm/   terminal engine; local changes are listed in BOLT_CHANGES.md
scripts/            checks used locally and by CI
docs/               user guide and images
```

## Guidelines

- **Both languages.** Write interface text as `L("English", "繁體中文")`. `scripts/check_language.py` fails on Chinese text outside of it. Mark data that must stay as it is with `// not translated`.
- **Update both guides** when behavior changes: `docs/GUIDE.md` and `docs/GUIDE_TW.md`. Then run `python3 scripts/build_guide.py` to update their web pages.
- **Put logic in `Sources/Core`** and add a test for it.
- **Never put secrets on a command line** or in a file. Use `SecretStore`.
- **No real host names, addresses or accounts** in code, tests, images or issues.

Contributions are licensed under the [MIT License](LICENSE).
