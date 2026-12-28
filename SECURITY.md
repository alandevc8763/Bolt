# Security

## Reporting a vulnerability

Please do not open a public issue. Use [Report a vulnerability](https://github.com/alandevc8763/Bolt/security/advisories/new) on GitHub, or, if that page is not available, open an issue that only asks for a private contact. Include the version, the steps to reproduce and the impact. Only the latest release is supported.

## What Bolt does with your data

- **No servers and no telemetry.** Bolt has no account and no sync. Apart from connections you open, it only runs `gcloud` or `aws` when you ask it to import hosts, and asks GitHub for the latest version once a day. That request contains nothing about you or your hosts, though GitHub sees your IP address, as with any website. Turn it off in Settings → General.
- **Connections are made by your own tools.** `ssh`, `gcloud` and `aws` do the authentication and encryption, with your configuration.
- **The Tab menu** asks tools such as `kubectl` and `docker` for names when you press Tab, on SSH and gcloud hosts over a second connection with your login. It only runs their hidden `__complete` command and `kubectl config current-context`. Other programs are run only after you allow them and if they contain that command. Names with control characters are dropped and the rest is escaped before it is inserted. Turn it off in Settings → General.
- **Passwords and key passphrases** are saved only if you choose to, in the macOS login keychain, and are not synced to iCloud. They are never put on a command line or in Bolt's own files.
- **A saved password** is given to ssh only when it asks for the password of that user on that host, once per connection. Jump hosts and one-time codes are left to you.
- **Files on AWS SSM hosts** can use a temporary key, if you choose it. Bolt makes it in your private temporary folder, deletes it when it quits, and sends only the public half to the instance through `aws ec2-instance-connect`.
- **Private keys** of yours stay where they are. Bolt reads their type and fingerprint and never copies them.
- **Settings** are in `~/Library/Application Support/Bolt/`, readable only by you.

## Known limits

- Releases are signed ad hoc and **not notarized by Apple**. macOS therefore blocks the first launch of a downloaded copy, and may ask again for keychain access after an update. Compare the SHA-256 on the release page, or build from source.
- **Updates are never installed on their own.** After you click Update, Bolt downloads the release from this repository, checks its SHA-256, code signature, app identifier and version, and only then replaces itself. The signature is ad-hoc, so this protects against damaged or swapped downloads, not against a compromised GitHub account.
- `install.sh` checks the download against the SHA-256 that GitHub reports. Files fetched by `curl` are not quarantined, so macOS does not show its first-launch warning for them.
- Snippets, custom commands and scripts are stored as plain text. Do not put secrets in them.
- Python and shell scripts run as you, with access to your files. Only run scripts you trust.
- Session logs contain whatever the terminal showed. Recording is off by default.
- Telnet, serial and TN3270 without TLS are not encrypted.
