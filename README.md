<div align="center">
  <img src="docs/img/icon.png" alt="" width="128" />
  <h1>Bolt</h1>
  <p><b>A native macOS terminal and connection manager that runs your own ssh, gcloud and aws commands.</b></p>
  <p>English · <a href="README_TW.md">繁體中文</a> · <a href="https://alandevc8763.github.io/Bolt/">Website</a></p>
  <a href="https://github.com/alandevc8763/Bolt/stargazers"><img src="https://img.shields.io/github/stars/alandevc8763/Bolt?style=flat-square" alt="Stars"></a>
  <a href="https://github.com/alandevc8763/Bolt/releases"><img src="https://img.shields.io/github/v/release/alandevc8763/Bolt?label=version&style=flat-square" alt="Version"></a>
  <a href="https://github.com/alandevc8763/Bolt/actions/workflows/check.yml"><img src="https://img.shields.io/github/actions/workflow/status/alandevc8763/Bolt/check.yml?branch=main&style=flat-square&label=check" alt="Check"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square" alt="License"></a>
</div>

<p align="center">
  <img src="docs/img/vault-en.png" alt="Hosts in groups, with tags" width="1000" />
</p>

## Features

- **Any connection**: SSH, `gcloud compute ssh`, AWS SSM, Telnet, serial ports, TN3270, or any command that works in a terminal
- **Your SSH config, unchanged**: Hosts in `~/.ssh/config` appear by themselves, and `ProxyCommand`, `Match` and agents keep working
- **Groups and tags**: Nested groups, tags across groups, and import from Google Cloud and AWS
- **Tabs, splits and ⌘K**: Paste a connection command to add a host, or find a host, snippet or script
- **Tab menu**: Pick subcommands of docker, kubectl, git, Kafka and more, and the pods and containers on that host
- **Files and forwarding**: SFTP that also works through IAP, in a side panel or two columns, with resume, editing and copying between hosts, and terminals and port forwards that reconnect by themselves
- **Many hosts at once**: workspaces, typing in all panes, and colors to tell production from test
- **Automation**: Snippets, and Python, shell or JavaScript scripts that wait for output and reply
- **Keychain**: Shared identities and key passphrases, kept in the macOS keychain and never synced
- **Light and local**: A Swift app of about 5.5 MB, without Electron, accounts, sync or telemetry

## Quick Start

Bolt requires macOS 14 or newer. Downloads are for Apple Silicon; on Intel Macs, build from source.

**Install via script**

```bash
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash
```

It installs the latest release in `/Applications`, or in `~/Applications` if that is not writable, and never uses `sudo`. Bolt tells you when there is a new version and updates itself when you click **Update**; running the command again also works.

**Or download**

Get the zip from the [releases page](https://github.com/alandevc8763/Bolt/releases/latest) and move `Bolt.app` to Applications. Bolt is not notarized by Apple, so macOS blocks the first launch: open System Settings → Privacy & Security and click Open Anyway.

**Or build from source**

Only the Xcode Command Line Tools are needed.

```bash
git clone https://github.com/alandevc8763/Bolt.git && cd Bolt && ./build.sh
```

**Then try**

```text
⌘K   gcloud compute ssh my-vm --tunnel-through-iap     paste, press Enter, test and save
⌘N   add a host          ⌘D    split the terminal
⌘⇧K  back to the vault   ⌘⇧E   browse files on the host
```

<details>
<summary><strong>Other install options</strong></summary>

A specific version, another folder, or messages in Traditional Chinese:

```bash
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash -s -- 0.10.0
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash -s -- --prefix "$HOME/Applications"
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Bolt/main/install.sh | bash -s -- --lang zh-Hant
```

Some connections need their own tools: `gcloud`; `aws` with the Session Manager plugin; or `c3270` for mainframes (`brew install x3270`).

**Uninstall**: move `Bolt.app` to the Trash. Your hosts stay in `~/Library/Application Support/Bolt`, logs in `~/Library/Logs/Bolt`, and saved passwords in Keychain Access under "Bolt".

</details>

## Screenshots

**Command menu on Tab**: press Tab for subcommands, or for the pods and containers on that host, and choose with ↑↓. The corner shows which host and context answered.

<p align="center">
  <img src="docs/img/tab-en.png" alt="The Tab menu listing pods on a host" width="1000" />
</p>

**Two-pane files with a terminal** (⌥⌘E): each side is your Mac or any SSH, gcloud or AWS SSM host. Drag files across to copy them. Below is a terminal on the same host, which you can resize or fold away.

<p align="center">
  <img src="docs/img/files-en.png" alt="Files on the Mac and on a host side by side, with a terminal on the host below" width="1000" />
</p>

**Your own themes**: choose the colors with a live preview, or import iTerm2 color schemes.

<p align="center">
  <img src="docs/img/themes-en.png" alt="The theme list and the theme editor" width="1000" />
</p>

**Highlighting and snippets**: errors, warnings and addresses stand out, and common commands stay in the side panel.

<p align="center">
  <img src="docs/img/terminal-en.png" alt="Terminal with highlighted keywords and the snippets panel" width="1000" />
</p>

## Language

Bolt speaks English and Traditional Chinese. It follows the language of your Mac and uses English for all others. To choose one yourself, open Settings (⌘,) → General. The installer speaks English unless you pass `--lang zh-Hant`.

## Safety

- Bolt starts your own `ssh`, `gcloud` and `aws`, so they do the authentication and encryption
- Passwords are saved only if you ask, in the macOS keychain, and are sent only to the host they belong to, once per connection
- `~/.ssh/config` is never changed, and private keys are never copied
- Snippets, custom commands and scripts are plain text, so keep secrets out of them

Read [SECURITY.md](SECURITY.md) for details, known limits and how to report a problem.

## Documentation

- [User guide](docs/GUIDE.md): every feature, all shortcuts and the script API
- [Contributing](CONTRIBUTING.md): building, project layout and guidelines
- [Security](SECURITY.md)

AWS SSM, serial ports and TN3270 have only been tested with simulated devices so far. Reports from real ones are welcome in the [issues](https://github.com/alandevc8763/Bolt/issues).

## License

[MIT](LICENSE). Bolt includes [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) by Miguel de Icaza and contributors, also under the [MIT License](Vendor/SwiftTerm/LICENSE).
