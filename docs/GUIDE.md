# Bolt Guide

[繁體中文](GUIDE_TW.md) · [Back to the README](../README.md)

## Connections

| Type | Notes |
|---|---|
| SSH | Runs the system's `ssh`. Hosts in `~/.ssh/config` are listed automatically, and `ProxyCommand`, `Match` and agents work as usual |
| gcloud | `gcloud compute ssh`, through IAP or an internal IP. VMs can be imported from a project |
| AWS SSM | `aws ssm start-session` with a profile and region. Instances can be imported |
| Telnet | Built in, with window size, terminal type and Break. Not encrypted, so use it only on networks you trust |
| Serial port | USB serial adapters and the like, with baud rate, parity, flow control and what Enter sends |
| Mainframe | TN3270. Needs `c3270`: `brew install x3270` |
| Custom command | Any command, run in your login shell, so aliases and functions work |
| Local terminal | Your login shell |

Paste a command into ⌘K or the search bar of the vault and press Enter to open New Host. Bolt recognizes `gcloud compute ssh …`, `aws ssm start-session …`, `ssh …` and `user@host`, and fills in the matching fields; nothing is saved until you click Save. A command with a remote command, variables or options Bolt does not know is kept whole as a custom command. To connect just once, choose "Connect Without Saving" in ⌘K.

"Test Connection" at the bottom left really logs in and disconnects again. It shows a green OK, or the reason it failed.

- SSH and gcloud only log in: no shell is opened and "Run After Login" is not run. As with any first connection, `gcloud` may add your SSH public key to the project or VM.
- AWS SSM opens a session, waits for the shell to answer, and sends `exit`.
- Telnet and mainframe tests only check that the port answers; serial tests only check that the device opens.
- Other custom commands cannot be tested without running them.

You can also start a connection from the command line: `open -n -a /Applications/Bolt.app --args --exec "gcloud compute ssh my-vm"`

## Shortcuts

| Keys | Action |
|---|---|
| ⌘K | Search hosts, or paste a connection command to add one |
| ⌘T / ⌘N | Local terminal / new host |
| ⌘D / ⌘⇧D | Split right / down, using the same host |
| ⌥⌘I | Type in all panes |
| ⌥⌘S | Save a workspace |
| ⌘] | Next pane |
| ⌘⇧[ / ⌘⇧] / ⌘1–9 | Switch tabs |
| ⌘W | Close the pane, also after its connection ended |
| Tab | List subcommands or options |
| ⌘F | Search the output |
| ⌘⇧L | Start or stop recording |
| ⌘⇧S / ⌘⇧J / ⌘⇧F / ⌘⇧E | Snippets / scripts / forwarding / files panel |
| ⌥⌘E | Files in two columns |
| ⌃` | Show or hide the terminal below the two columns |
| ⌘, | Settings (language, theme, font, highlighting) |
| ⌘⇧H | Turn keyword highlighting on or off |
| ⌘⇧K | Back to the vault |
| ⌘⇧B | Send Break (Telnet, serial) |
| Enter | Reconnect after a connection ended |

## Reconnecting terminals

SSH, gcloud and AWS SSM terminals reconnect after a dropped connection, after 2, 5, 10, 30 and 60 seconds, and at once when the network returns or the Mac wakes. While waiting, Enter reconnects now and Ctrl-C stops.

- **The new connection is a new shell**: running programs and the current folder are not carried over. For that, use `tmux` or `screen` on the server, for example with “Run After Login” set to `tmux attach || tmux`.
- **Bolt does not reconnect** after you log out (including `exit` and `~.`), when the first connection fails, when the login is refused or the host key does not match, or when a password is needed and nobody answers. After about 15 minutes without success it pauses until the network returns.
- **SSM idle timeouts** reconnect once. If nothing is typed after that, the next timeout is final.
- **Work is not repeated**: hosts with a login script, or with a “Run After Login” command that does more than open a shell, do not reconnect unless you turn it on. Pasted commands that contain a remote command never do.
- **Typing in all panes** turns off when a pane reconnects. Check the panes, then press ⌥⌘I again.
- **Noticing a drop**: Bolt adds `ServerAliveInterval=30` for saved SSH and gcloud hosts, so a dead connection is noticed within about two minutes. If the host's options or `~/.ssh/config` mention `ServerAlive…`, yours is used. Pasted `ssh` and `gcloud` commands are not changed, so there a silent network loss can take longer to notice.
- **Turning it off**: Settings → General for all hosts, or the host editor for one.

## The Tab menu

Type `docker` and press Tab to list its subcommands, such as `ps` and `logs`. Choose with ↑↓ and press Tab or Return to insert (nothing is run); keep typing to narrow the list. A single match is inserted at once. Type `-` and press Tab for options, as in `docker logs -`.

- It knows docker, docker-compose, podman, kubectl (`k`), git, systemctl, journalctl, the Kafka tools (kafka-topics, kafka-consumer-groups and others), gcloud, aws, helm, terraform, npm, brew, apt, dnf / yum and tmux. Only common subcommands and options are included; the list is `Resources/completions.txt`.
- File names and everything else are still completed by the shell. When the menu is in the way, press Esc and then Tab.
- Nothing is installed on the host, and nothing you type is saved. It stays away in full-screen programs such as `vim`.
- Settings → General turns it off.

### Names of pods, containers and more

Tab after `kubectl logs -n kafka ` lists pods, and after `docker logs ` containers; namespaces, contexts and Helm releases work too. Bolt asks the tool's own completion (`kubectl __complete …`), which only reads names and does not run what you typed. The bottom right shows which host and context answered.

- **Where**: local terminals, and SSH and gcloud hosts (also through IAP). AWS SSM only has the fixed list.
- **Tools**: kubectl (`k`), oc, docker, podman, nerdctl, helm, gh, minikube and kind. For other tools built with Cobra, such as flux, Bolt checks in the background on the first Tab and asks for your permission on the next; you can also add them in Settings → General. Tools without this feature are never run.
- **Hosts get a connection of their own**: it logs in on the first Tab, which can take some seconds through IAP, and closes after 5 idle minutes. Only saved passwords are used and no window appears; when it cannot connect, Tab goes to the shell for a minute.
- **It is not the shell you are looking at**: a `KUBECONFIG` changed with `export` has no effect, so check the context at the bottom right. `KUBECONFIG=… kubectl` on the line itself works.
- **Still left to the shell**: commands with `sudo`, variables or `~`, shells on another machine or user you went on to (judged by `user@host` in the prompt), and hosts with a login script or a command after login (except `tmux`).

## Snippets

⌘⇧S opens the panel. ▶ runs a snippet in the current terminal; the button next to it inserts the text without pressing Enter. Right-click to send it to every pane of the tab. Snippets can also be searched and run from ⌘K. Snippets with several lines are sent line by line.

## Scripts

⌘⇧J opens the panel. Scripts can be written in Python, shell or JavaScript, with the same functions:

```python
from bolt import *
import re

wait_for("Username:")
send_line("admin")
wait_for("Password:")
send_line(ask_password("Device password"))   # never saved
wait_for("#")
send_line("show version")
print("Version", re.search(r"Version (\S+)", read_until("#"))[1])
```

```bash
bolt wait-for "Username:"
bolt send-line "admin"
bolt wait-for "Password:"
bolt send-line "$(bolt ask-password "Device password")"
bolt wait-for "#"
bolt send-line "show version"
echo "Version $(bolt wait-for -r 'Version (\S+)')"
```

```js
waitFor("Username:");
sendLine("admin");
waitFor("Password:");
sendLine(askPassword("Device password"));
```

| Python | Shell (`bolt …`) | JavaScript | Purpose |
|---|---|---|---|
| `send` / `send_line` | `send` / `send-line` | `send` / `sendLine` | Send text / send text and press Enter |
| `wait_for(pattern, seconds)` | `wait-for [-r] [-t seconds] pattern` | `waitFor` | Wait for text, 30 seconds by default. A timeout stops the script |
| `read_until(pattern, seconds)` | `read-until [-r] [-t seconds] pattern` | `readUntil` | The same, returning the output before the match |
| `expect([pattern…], seconds)` | `expect [-r] [-t seconds] pattern…` | `expect` | Which pattern came first, counted from 0, or -1 on timeout |
| `ask` / `ask_password` | `ask` / `ask-password` | `ask` / `askPassword` | Show an input dialog |
| `screen` / `sleep` / `log` / `send_break` | `screen` / `sleep` / `log` / `send-break` | `screen` / `sleep` / `log` / `sendBreak` | Current screen / wait / show a status / send Break |
| `host.name` `.address` `.user` | `$BOLT_HOST_NAME` `_ADDRESS` `_USER` | `host.name` `.address` `.user` | Settings of the current host |

- Patterns can be regular expressions: `re.compile()` in Python, `-r` in shell, `/…/` in JavaScript.
- When a dialog is cancelled, Python and JavaScript get `None` / `null`, and sending that stops the script. Shell scripts stop right away.
- When a `bolt` command fails in a shell script, Bolt ends the whole script; `set -e` is not needed. Python raises `BoltError`, which `try` can handle.
- Python and shell scripts run **on your Mac** as you, can read and change your files, and start in your home folder. Only run scripts you trust.
- A `#!` line chooses the program, such as the Python of a venv. Otherwise `python3` from PATH or `/bin/bash` is used.
- `print`, `echo` and errors appear below the terminal, which keeps the last 500 lines. Scripts have no standard input; use `ask`.

"Script at Login" in the host editor runs a script on every connection, including reconnects. Scripts are plain text files in `~/Library/Application Support/Bolt/Scripts/`, so do not write passwords in them. A JavaScript loop that never calls one of these functions cannot be stopped; Python and shell scripts can.

## Workspaces

Open the hosts you use together, arrange them with splits and press ⌥⌘S. Open them all again from “Workspaces” in the vault, ⌘K or File → Open Workspace. A workspace holds hosts and layout, not what was on the screen, and connects with each host's current settings.

## Typing in all panes

In a split tab, ⌥⌘I sends typing, pasted text and snippets to every pane. An orange bar and borders show that it is on. Panes that have disconnected are skipped, and scripts still run only in their own pane.

## Vault and groups

The Vault tab (⌘⇧K) is the home page. Choose hosts, keychain, forwarding, snippets, scripts, known hosts or logs on the left. Double-click a host to connect; every connection is a tab at the top.

- **Groups** can contain groups. Click to open one, and use the path at the top to go back. Typing `kafka/qa` in the Group field of a host or snippet creates them too.
- **To move hosts**, drag cards onto a group, or right-click and choose Move to Group. ⌘-click selects several.
- **Deleting a group** only removes the group. Its hosts and subgroups move up one level.
- Hosts from `~/.ssh/config` can be grouped too. Bolt remembers this itself and never changes your SSH config.
- **The search field** always searches all groups. You can also paste a connection command and press Enter.

### Colors

Right-click a host or group → “Color”, for example red for production. Hosts and groups inside follow it unless they have their own. The color shows on cards, tabs and the terminal background; icon colors still stand for the kind of connection.

### Tags

Add tags from a host's right-click menu or in the editor; a host can have several. Click tags at the top to filter across groups; with several, only hosts that have all of them are shown. Right-click a tag to rename or remove it. Icon colors show the type of connection, such as orange for AWS.

## Keychain

- **Identities** hold a user name, key and password that several SSH hosts can share. Fields filled in on the host itself win.
- **Keys** lists the private keys in `~/.ssh` with type and fingerprint. You can generate keys, copy public keys and remember passphrases. Bolt never copies key files or overwrites existing ones.

Passwords and passphrases are in this Mac's login keychain. They are not synced to iCloud and never written to Bolt's settings or command lines.

- A password is filled in only when ssh asks for this user on this host. Questions from jump hosts, one-time codes and password changes are left to you.
- It is tried once per connection. If it is wrong, you type it in the terminal, so the account does not get locked.
- This works for terminals, file transfers and forwards. Identities are for SSH hosts only; remembered passphrases also work for `~/.ssh/config` and gcloud hosts.
- The app has no Apple developer signature, so macOS may ask again for keychain access after an update.

## Known Hosts

Lists the host keys in `~/.ssh/known_hosts` and `google_compute_known_hosts`. You can search, copy and delete them; the previous file is kept as `.bolt-backup`. Hashed entries are only found by their complete host name.

## AWS SSM

Needs the [AWS CLI](https://aws.amazon.com/cli/) and the Session Manager plugin (`brew install --cask session-manager-plugin`).

- Paste `aws ssm start-session --target i-… --region … --profile …` into ⌘K and press Enter to fill in the fields.
- File → Import from AWS… lists instances managed by Systems Manager and needs `ssm:DescribeInstanceInformation`. With `ec2:DescribeInstances`, their Name tags are shown.
- Forwards can go to the instance itself or to another host it can reach, such as RDS. They reconnect after an idle timeout.
- Sessions start in `sh`. For bash, put `bash -l` in "Run After Login".
- Bolt tells you when credentials have expired. It never saves or renews them.

### Files

Click Files at the top right of an SSM terminal. The first time, Bolt asks how to log in:

- **User**: an account on the instance, usually `ec2-user` on Amazon Linux and `ubuntu` on Ubuntu. It decides which files you can see, and may differ from the `ssm-user` of the terminal.
- **Temporary key**: Bolt makes a key on this Mac, and each connection sends its public half through EC2 Instance Connect, which accepts it for 60 seconds. This needs the `ec2-instance-connect:SendSSHPublicKey` permission, and EC2 Instance Connect on the instance (normally included in Amazon Linux and Ubuntu).
- **Key file**: for a key whose public half is already on the instance. Machines named `mi-…` only work this way.

Files go through SSM's SSH channel (`AWS-StartSSHSession`). No port has to be opened, but the instance must run sshd. The login is saved with the host, and can be changed when editing it.

## Language, appearance and highlighting

Settings (⌘,) → General sets the language: same as the system, English or 繁體中文. It takes effect the next time Bolt opens. Everything else applies to open terminals at once.

- **Themes**: Bolt, Dracula, Tokyo Night, Nord, Gruvbox, Solarized Dark / Light and GitHub Light. The interface turns dark or light to match.
- **Your own colors**: “New Theme…” starts from a copy of the current theme; change the background, text, accent and the 16 terminal colors. “Import…” reads iTerm2 color schemes (`.itermcolors`). Right-click a theme to duplicate or export it; your own themes can also be edited and deleted.
- **Font**: any installed monospaced font. ⌘= / ⌘- also change the size.
- **Highlighting** marks errors, warnings, successes and IP addresses. A rule is a list of keywords separated by commas (any case, whole words in English) or a regular expression. ⌘⇧H turns it all on or off.

Highlighting only changes what you see, not what is copied, logged or read by scripts. Text that a program colored itself is left alone. A keyword split by a line wrap is not marked. Regular expressions that are too slow are paused and marked in Settings.

## File transfer (SFTP)

Click Files (⌘⇧E) at the top right of a terminal to open the files of its host beside it. Drag files in from Finder to upload them, and out to Finder to download them. Two Columns (⌥⌘E), at the bottom of the panel, puts this Mac and the host side by side.

- Works with SSH, gcloud (including IAP), AWS SSM and `~/.ssh/config` hosts, and with `ssh …` or `gcloud compute ssh …` commands you pasted, unless they contain shell syntax such as `|` or `$`, or `--command`.
- **Upload** by dragging files or folders from Finder, or with Upload…. Bolt asks before replacing anything.
- **Download** by dragging files or folders to Finder or the desktop. Double-clicking, or selecting and clicking Download, saves to the Downloads folder. Right-click to choose another place. Files on your Mac are never overwritten; copies are named `a 2.txt`.
- Data goes to a `.bolt-part-…` file first and gets its real name when complete. When replacing a file that belongs to someone else, or in a folder you cannot write to, the file itself is written to keep its owner, so an interruption leaves it incomplete.
- Links to folders, named pipes and device files are skipped and listed.
- This is a separate SSH connection, so you may have to enter a one-time code again, or a password that is not in the keychain.
- **Organizing**: right-click to rename, delete or change permissions; the “⋯” menu creates folders. Deleting removes files from the server for good, so Bolt asks first.
- **Resuming**: after a dropped connection or a cancel, “Resume” reconnects and goes on where it stopped. The unfinished part is kept as `.bolt-part-…` and removed when you clear the transfer with ✕ or disconnect SFTP. Transfers cannot be resumed after quitting Bolt.
- **Editing**: right-click → “Edit” opens the file in a text editor and uploads it on every save. If the file was changed on the server meanwhile, Bolt asks first. The limit is 20 MB per file; change the editor in “⋯” → “Choose Editor…”.
- **Copying to another host**: right-click → “Copy to Another Host…”, then pick the host and folder. Files pass through this Mac without being stored, so the hosts need not reach each other.
- **Two columns**: press ⌥⌘E, or right-click a host → “Browse Files”, for a Files tab with two lists side by side. Each side shows this Mac or a host. Click the name above a side to change it: hosts are laid out like the Hosts page, with groups, tags and search, and the ones in use come first.
  Drag files to the other side to upload, download or copy between hosts; drop them on a folder to put them inside. Double-clicking a file, or the button below the list, does the same.
  Click a column title to sort by name, size or date. Hosts also accept files dragged from Finder. Closing the tab does not stop running transfers.
- **Terminal below**: under the two columns is a terminal on the host in the right column, or in the left one if only that is a host. A terminal that is already open moves there, and its programs keep running; otherwise one opens once the files are connected. With a host on each side, choose between them in the title bar. Drag the top edge of the bar to resize it, click its title to fold it away, or click the button on the right to show the terminal on its own. With the cursor in the terminal, ⌘W closes only the terminal.
- **SCP**: if the server has no SFTP, click “Use SCP Instead…” and enter the remote path. SCP cannot browse or resume, and uploads replace files with the same name.

## Port forwarding

⌘⇧F opens the panel. Local (`-L`), remote (`-R`) and SOCKS5 (`-D`) forwards go through SSH, gcloud or SSH config hosts. AWS SSM hosts support local forwards only.

Each forward is its own background connection. If it needs a password or a host key confirmation, click Show Terminal. Forwards that worked before reconnect by themselves after 2, 5, 10, 30 and 60 seconds, and at once when the network returns or the Mac wakes. They stop when the login is refused or the host key does not match. Forwards do not start by themselves when Bolt opens.

## Session logs

⌘⇧L starts or stops recording the current pane. The Terminal menu can record new connections automatically; this is off by default. Logs are plain text with the time on every line, in `~/Library/Logs/Bolt/DATE/`, readable only by you. Full-screen programs such as `vim` and `top` are skipped. Passwords that are not shown are not recorded, but sensitive output is. Logs are never deleted automatically.

## Updates

Once a day Bolt asks GitHub whether there is a new version, and shows an **Update** button at the top right when there is. Nothing is downloaded or installed until you click it. Bolt then downloads the release, verifies it, asks before interrupting open connections, and restarts in the new version. If anything fails, the current version stays.

Check at any time with Bolt → Check for Updates…, or turn the daily check off in Settings → General. After an update macOS may ask again whether Bolt may read its keychain items.

## Data and security

Hosts, snippets and forwards are JSON files in `~/Library/Application Support/Bolt/`, readable only by you. Passwords go to the macOS keychain, and only if you choose to save them. Custom commands and snippets are plain text, so do not put passwords in them. More in [SECURITY.md](../SECURITY.md).
