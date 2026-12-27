<!-- workline
sources:
  - bin/proton-drive-backup.sh
  - bin/proton-drive-backup-check.sh
  - bin/proton-drive-find.sh
  - lib/common.sh
  - install.sh
  - config/backup.conf.example
  - config/mappings.conf.example
  - examples/notify-ntfy.sh
  - systemd/proton-drive-backup.service
  - systemd/proton-drive-backup.timer
  - systemd/proton-drive-backup-check.service
  - systemd/proton-drive-backup-check.timer
checked: b934c55
judged-in-parts: c1cbfc1
weighed: 423aa9b1247d
-->
# proton-drive-backup

Scheduled backup of local folders to Proton Drive on Linux, built on the
official `proton-drive` CLI, with a confirmation prompt (graphical or in the
terminal), a staleness watchdog, and a search over the remote tree by name or
by content.

## Why this exists

The Proton Drive CLI (v0.9.0) does **not** do continuous synchronisation: it
runs one operation and exits. There is also no Linux desktop client yet — Proton
has announced one for late 2026. This repository builds the scheduling,
confirmation and monitoring layer that is missing around the CLI.

It is a **backup** tool, not a sync engine. See [Limitations](#limitations).

## Requirements

- The official [Proton Drive CLI](https://proton.me/blog/proton-drive-cli)
  **0.8.0 or later** at `~/bin/proton-drive`, signed in via
  `proton-drive auth login`. Earlier versions are refused: 0.8.0 renamed the
  conflict strategies the backup relies on. `proton-drive-find.sh --trash`
  needs 0.9.0.
- `systemd` user session, and `jq` for `proton-drive-find.sh`
- On a desktop: `libnotify` (`notify-send`), and `zenity` for the graphical
  prompt — a terminal-only run does without it
- On a host without a desktop: a notification command of your own — see
  [Notification command](#notification-command)
- Tested on Ubuntu 26.04 (GNOME / Wayland)

## Install

```bash
git clone https://github.com/JN0V/proton-drive-backup.git
cd proton-drive-backup
./install.sh
```

The real files stay in the repository; installation only places symlinks in
`~/bin` and `~/.config/systemd/user`. A `git pull` therefore updates the
installation, with nothing to copy.

## Configuration

Two files, both in `~/.config/proton-drive-backup/` and outside the repository.
`install.sh` creates them from the templates in `config/` and never overwrites
them afterwards.

### Host settings

`backup.conf` holds what differs from one machine to the next. Every line is
optional: left commented out, as in the template, the defaults apply.

| Key | Default | |
|---|---|---|
| `SOURCE_ROOT` | `~/Documents/drive` | Local folder whose subfolders are matched against the mappings. |
| `NOTIFY` | `desktop` | Space-separated list of `desktop` (`notify-send`), `command`, `none`. |
| `NOTIFY_COMMAND` | | Executable run for each notification when `command` is listed. See below. |

It is plain `KEY=value`, read rather than sourced: nothing is expanded but a
leading `~/`. Values may be quoted; unquoted, a `#` at the start of the value or
after a space starts a comment. An unknown key or a malformed line is logged by
line number, never by content, since the line may hold a secret and the log is
not private. `SOURCE_ROOT` must be absolute.
Any key can be overridden for one run from the environment, with a
`PROTON_DRIVE_BACKUP_` prefix:

```bash
PROTON_DRIVE_BACKUP_SOURCE_ROOT=/srv/export proton-drive-backup.sh --dry-run
```

### Notification command

`notify-send` covers a desktop. Anything else — a phone, a chat, a mailbox — is
reached through a command of your own, which the tool calls as:

```
NOTIFY_COMMAND URGENCY TITLE BODY
```

- `URGENCY` is `low`, `normal` or `critical`. Only `critical` calls for action:
  a session to renew, a destination not found, a backup overdue.
- Exit status 0 means delivered. Anything else is logged, and the watchdog
  does not count an undelivered overdue alert as sent. Neither does a `NOTIFY`
  that names no known backend, such as the typo `desktop,command`.
- The command gets 30 seconds, and its output is discarded: it may echo a
  secret, and the log is not private.
- `NOTIFY_COMMAND` is an absolute path (or `~/…`) to an executable file,
  nothing more: no arguments, no shell. Its credentials live in its own files,
  not in `backup.conf`.

```
NOTIFY=desktop command
NOTIFY_COMMAND=~/bin/notify-phone.sh
```

Two starting points:

- **ntfy** — [`examples/notify-ntfy.sh`](examples/notify-ntfy.sh) publishes to
  an [ntfy](https://ntfy.sh) topic with `curl` alone, reading `NTFY_URL` and an
  optional `NTFY_TOKEN` from `~/.config/proton-drive-backup/ntfy.conf`. Critical
  messages are sent at high priority, the others at low priority, silent on a
  phone. `ntfy.conf` follows the same rules as `backup.conf`. Link it into
  place: `ln -s "$PWD/examples/notify-ntfy.sh" ~/bin/notify-ntfy.sh`.
  Messages carry folder names and paths: on a public server such as ntfy.sh,
  anyone who knows the topic reads them, so pick a name nobody would guess, or
  a server of your own.
- **[Apprise](https://github.com/caronc/apprise)**, which speaks to a hundred
  services, from its default configuration file:

  ```sh
  #!/bin/sh
  [ "$1" = critical ] && type=failure || type=info
  exec apprise -n "$type" -t "$2" -b "$3"
  ```

### Mappings

Mappings live in `~/.config/proton-drive-backup/mappings.conf` (outside the
repository — it holds personal data). A documented template ships as
`config/mappings.conf.example`.

Single rule: **the contents of the source are placed into the remote folder**,
which allows the remote name to differ from the local one.

```
photos   ->  /my-files/Family pictures
.        ->  /my-files/drive
*        ->  /my-files/drive/%name%
```

`*` is the catch-all (`%name%` expands to the folder name); `.` covers files
sitting loose at the source root. A destination starts with `/`: a line
without it stops the run (dry run included), naming that line of
`mappings.conf`.

Check your rules without transferring anything:

```bash
proton-drive-backup.sh --dry-run
```

```
Backup plan (dry run, no transfer):

  Source   : /home/you/Documents/drive
  Mappings : /home/you/.config/proton-drive-backup/mappings.conf

   1. photos → /my-files/Family pictures
   2. notes → /my-files/drive/notes

  2 destination(s).
```

A rule whose folder is not directly in the source root is listed under
`Mappings that match no folder:`, with its line number, since its folder
would otherwise go to the catch-all without a word. A line the script drops
(no `->`, a side missing, or a `#` that cuts it, as in `C# code -> …`) is
listed whole under `Lines ignored:`; comments and blank lines are not.

## Running it by hand

The timer's job is the daily run, but the script is usable on its own:

```bash
proton-drive-backup.sh            # asks where you started it from
proton-drive-backup.sh --yes      # no question asked
```

The prompt follows the context. Started from a terminal it asks in that
terminal; started by the timer — no terminal on stdin — it opens the zenity
dialog. `--cli` and `--gui` force one or the other, which is what a graphical
session needs to be answered over SSH, or a terminal run to hand the question
to the desktop.

```
Backup to Proton Drive

  2 destination(s):
  • photos → /my-files/Family pictures
  • 3 root file(s) → /my-files/drive

  Local total: 816 files (262M)
  Only modified files will be transferred.

Back up now? [y/N] (no answer within 300s = no)
```

`-y, --yes` skips the question altogether, for a scripted or headless run.
Progress is otherwise silent by design: on a terminal the notifications are
mirrored to stderr, so a CLI run still reports its outcome.

| | |
|---|---|
| `-n, --dry-run` | Print the resolved plan and exit. No prompt, no transfer. |
| `-y, --yes` | Assume yes: skip the confirmation. |
| `--only PATH` | Back up only this sub-path of the source (relative, e.g. `Projects/reports`), to the mapping of its top-level folder extended with the rest of the path. Meant for pushing one folder right after it changed, from another service's `ExecStartPost`. Other destinations' fingerprints are kept as they are, and the success stamp is not written: a partial run must not pass for a full one. |
| `--cli` | Ask in the terminal, even under a graphical session. |
| `--gui` | Ask with a zenity dialog, even from a terminal. |

## How it works

| Component | Role |
|---|---|
| `proton-drive-backup.timer` | Fires at 12:00. `Persistent=true`: a deadline missed while the machine was off is caught up at the next session. |
| `proton-drive-backup.sh` | Resolves mappings, asks for confirmation, transfers. |
| `proton-drive-backup-check.timer` | Fires at 13:00, an hour after the backup window so the result is judged on a finished run. |
| `proton-drive-backup-check.sh` | Alerts when no backup has **succeeded** for 3 days. |
| `proton-drive-find.sh` | Searches the remote tree by name, or by content with `--have`. Manual, read-only, no timer. |
| `lib/common.sh` | Shared by `proton-drive-backup.sh` and the watchdog: reads `backup.conf`, sends notifications. |

Both timers carry `RandomizedDelaySec=5min`, so the actual firing is spread
over the five minutes that follow — a run starting at 12:04 is normal. On the
backup timer this also applies to the catch-up, which keeps the confirmation
dialog from popping up in the middle of a login.

State lives in `~/.local/state/proton-drive-backup/`: log, last-success
timestamp, destination UID fingerprints.

Nothing is ever transferred without an explicit confirmation, unless `--yes`
says otherwise. No answer within 5 minutes counts as a decline, dialog or
terminal alike.

## Headless hosts

The same repository runs on a machine without a desktop — a server, a Raspberry Pi — reached over SSH: see [Headless hosts](README-headless.md).

## Searching the Drive

`proton-drive-find.sh` searches the remote tree by name, or by content with `--have`: see [Searching the Drive](README-search.md).

## Design notes

Why the tool behaves as it does, point by point, each established by testing against the real CLI, is told in [Design notes](README-design-notes.md).

## Limitations

Upload only. Nothing is pulled back down, and a local deletion does not remove
the remote copy. Renaming or deleting a *file* leaves an orphan on the Drive
side. This is not a mirror.

To get everything back, CLI 0.9.0 has `proton-drive takeout run`: a read-only
export of the account into a local folder, with a manifest. Nothing is exported
unless you pick sections with `--include` — `my-files`, `devices`, `photos`,
and `revisions` for the older versions of files that `create-new-revision`
keeps. Proton Docs and Sheets are not exported yet.

```bash
proton-drive takeout run --include my-files --include revisions ~/proton-takeout
```

For true bidirectional sync: wait for Proton's Linux desktop client, or use
[rclone](https://rclone.org/protondrive/) (its `protondrive` backend has known
limitations around non-interactive 2FA and does not handle modification times).

## Licence

MIT
