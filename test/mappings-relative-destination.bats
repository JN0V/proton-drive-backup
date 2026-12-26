#!/usr/bin/env bats
# proton-drive-backup.sh with a mappings.conf destination written without
# its leading slash.
#
# Bats runs each test under set -e, and a line written `! cmd` never stops
# it: each check that a thing did not happen is written
# `if cmd; then false; fi`, which does fail.
#
# The Drive is the helper's stub: it records each call in
# $HOME/proton-drive.calls and answers 0. A refused run must leave that
# file absent. (With the stub of backup-unreadable-folder.bats, which
# answers "not found", the code as it is recurses until bash crashes:
# the plain stub keeps these tests quick while still red on that code.)

load helper

# notify_to_files: notifications handed to a script of the test, one file
# per notification in $NOTES (urgency, title, body, one a line).
notify_to_files() {
    NOTES="$BATS_TEST_TMPDIR/notes"
    mkdir -p "$NOTES"
    cat > "$BATS_TEST_TMPDIR/notify.sh" <<NOTIFY
#!/usr/bin/env bash
n=\$(ls "$NOTES" | wc -l)
printf '%s\n%s\n%s\n' "\$1" "\$2" "\$3" > "$NOTES/\$((n + 1))"
NOTIFY
    chmod +x "$BATS_TEST_TMPDIR/notify.sh"
    export PROTON_DRIVE_BACKUP_NOTIFY=command
    export PROTON_DRIVE_BACKUP_NOTIFY_COMMAND="$BATS_TEST_TMPDIR/notify.sh"
}

# backup_split ARGS...: runs the script with its standard output in $OUT
# and its error output in $ERR, its exit status in $status.
backup_split() {
    OUT="$BATS_TEST_TMPDIR/out"
    ERR="$BATS_TEST_TMPDIR/err"
    status=0
    "$REPO/bin/proton-drive-backup.sh" "$@" >"$OUT" 2>"$ERR" </dev/null || status=$?
}

# Refused before any transfer.
# Given a mappings.conf whose line 1 is `photos -> my-files/Pictures`,
# When I run proton-drive-backup.sh --yes,
# Then it exits 1 at once, the CLI is not called, and the log and a
#   critical notification say
#   `mappings.conf line 1: the destination must start with / (found: my-files/Pictures)`.
# Clauses:
#   - line 1 is that line: the helper writes it alone
#   - a source to back up: source_folder photos (an empty source stops
#     the run earlier, for another reason)
#   - the log says it: a line of backup.log holds the whole message
#   - a notification says it: one notification's body holds the whole
#     message, its urgency critical, its title "Backup unavailable" (the
#     Scope's decision, as the other preflight stops)
#   - the CLI is not called: proton-drive.calls absent
#   - exit status 1: $status
# Cheapest wrong change: refusing the line with a message that leaves out
# the line number or the value found; the whole message fails it.
# Ignoring the line instead of stopping: exit 0 and Drive calls.
@test "relative destination: --yes is refused before any call, logged and notified" {
    notify_to_files
    mappings 'photos -> my-files/Pictures'
    source_folder photos

    backup --yes

    msg='mappings.conf line 1: the destination must start with / (found: my-files/Pictures)'
    grep -qF "$msg" "$STATE_DIR/backup.log"
    note="$(grep -l -F "$msg" "$NOTES"/* | head -1)"
    [ -n "$note" ]
    [ "$(sed -n 1p "$note")" = critical ]
    [ "$(sed -n 2p "$note")" = 'Backup unavailable' ]
    [ ! -e "$HOME/proton-drive.calls" ]
    [ "$status" -eq 1 ]
}

# The dry run says it too.
# Given the same file,
# When I run proton-drive-backup.sh --dry-run,
# Then that message is printed on the error output, the exit status is 1,
#   and no notification is sent.
# Clauses:
#   - the same file: `photos -> my-files/Pictures` on line 1
#   - printed on the error output: the whole message in the run's stderr
#   - exit status 1: $status
#   - no notification: the notify script wrote no file
# Cheapest wrong change: printing the plan and exit 0 as today; the
# stderr and status checks fail it. Notifying in a dry run: the notes
# check fails it.
@test "relative destination: --dry-run prints the refusal on stderr, exits 1, sends no notification" {
    notify_to_files
    mappings 'photos -> my-files/Pictures'
    source_folder photos

    backup_split --dry-run

    grep -qF 'mappings.conf line 1: the destination must start with / (found: my-files/Pictures)' "$ERR"
    [ "$status" -eq 1 ]
    [ -z "$(ls -A "$NOTES")" ]
}

# Catch-all and root rules (catch-all).
# Given a line `* -> drive/%name%`, here line 2 after a right line,
# When I run a backup (--yes), and a dry run,
# Then each is refused the same way, with its own line number.
# Clauses:
#   - the catch-all rule on line 2: a right mapping on line 1 before it
#   - the backup refused the same way: the whole message with "line 2"
#     in the log and in a critical "Backup unavailable" notification,
#     the CLI not called, exit 1
#   - the dry run refused the same way: the message on stderr, exit 1,
#     no notification
# Cheapest wrong change: checking only explicit mappings; the catch-all
# is then taken and the message missing. Counting mappings, not lines,
# gives the same here; a fixed "line 1" fails it.
@test "relative destination: a catch-all rule without its slash is refused with its line number" {
    notify_to_files
    mappings 'photos -> /my-files/Pictures' \
             '* -> drive/%name%'
    source_folder photos
    source_folder notes
    msg='mappings.conf line 2: the destination must start with / (found: drive/%name%)'

    backup --yes

    grep -qF "$msg" "$STATE_DIR/backup.log"
    note="$(grep -l -F "$msg" "$NOTES"/* | head -1)"
    [ -n "$note" ]
    [ "$(sed -n 1p "$note")" = critical ]
    [ "$(sed -n 2p "$note")" = 'Backup unavailable' ]
    [ ! -e "$HOME/proton-drive.calls" ]
    [ "$status" -eq 1 ]

    rm -f "$NOTES"/*
    backup_split --dry-run

    grep -qF "$msg" "$ERR"
    [ "$status" -eq 1 ]
    [ -z "$(ls -A "$NOTES")" ]
}

# Catch-all and root rules (root).
# Given a line `. -> drive`, here line 3 after two right lines,
# When I run a backup (--yes), and a dry run,
# Then each is refused the same way, with its own line number.
# Clauses:
#   - the root rule on line 3: two right mappings before it
#   - a root file, so the rule has a use: todo.txt at the source's root
#   - the backup refused the same way: the whole message with "line 3"
#     in the log and in a critical "Backup unavailable" notification,
#     the CLI not called, exit 1
#   - the dry run refused the same way: the message on stderr, exit 1,
#     no notification
# Cheapest wrong change: checking explicit mappings and the catch-all but
# not the '.' rule; the message is then missing.
@test "relative destination: a root rule without its slash is refused with its line number" {
    notify_to_files
    mappings 'photos -> /my-files/Pictures' \
             '* -> /my-files/drive/%name%' \
             '. -> drive'
    source_folder photos
    echo data > "$SOURCE/todo.txt"
    msg='mappings.conf line 3: the destination must start with / (found: drive)'

    backup --yes

    grep -qF "$msg" "$STATE_DIR/backup.log"
    note="$(grep -l -F "$msg" "$NOTES"/* | head -1)"
    [ -n "$note" ]
    [ "$(sed -n 1p "$note")" = critical ]
    [ "$(sed -n 2p "$note")" = 'Backup unavailable' ]
    [ ! -e "$HOME/proton-drive.calls" ]
    [ "$status" -eq 1 ]

    rm -f "$NOTES"/*
    backup_split --dry-run

    grep -qF "$msg" "$ERR"
    [ "$status" -eq 1 ]
    [ -z "$(ls -A "$NOTES")" ]
}

# A right file is untouched (kept as today).
# Given `photos -> /my-files/Family pictures`,
# When I run proton-drive-backup.sh --dry-run,
# Then the plan is the one printed today, exit status 0.
# Clauses:
#   - the right line, with a space in the destination: the helper writes it
#   - the plan as today: the whole block from its title to the count of
#     destinations, source and mappings file named, photos's line whole
#   - no refusal: no "must start with" anywhere in the output
#   - exit status 0: $status
# Cheapest wrong change: a check that refuses any destination holding a
# space, or one under /my-files; the status and the plan fail it.
@test "absolute destination: the dry-run plan is printed as today" {
    mappings 'photos -> /my-files/Family pictures'
    source_folder photos

    backup --dry-run

    plan="Backup plan (dry run, no transfer):

  Source   : $SOURCE
  Mappings : $CONF_DIR/mappings.conf

   1. photos → /my-files/Family pictures

  1 destination(s)."
    [[ "$output" == *"$plan"* ]]
    [[ "$output" != *"must start with"* ]]
    [ "$status" -eq 0 ]
}
