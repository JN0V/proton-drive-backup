#!/usr/bin/env bats
# proton-drive-backup.sh on a source holding a folder it cannot read.
#
# A user other than root is needed: root reads any folder, so the folder
# made unreadable here would read as usual.
#
# Bats runs each test under set -e, and a line written `! cmd` never stops
# it: each check that a thing did not happen is written
# `if cmd; then false; fi`, which does fail.

load helper

MAP='* -> /my-files/drive/%name%'
# What a line or a notification says when it tells a folder was not backed up.
NOT_BACKED_UP='not backed up|incomplete|fail|cannot|could not|unreadable|not readable|permission|error'

# setup_run: a stand-in Drive that keeps the folders it is asked to create
# ($HOME/drive.tsv, path<TAB>uid), answers version, filesystem list, info,
# create-folder and upload, and records each call; notifications handed to
# a script of the test, one file per notification in $NOTES
# (urgency, title, body, one a line).
setup_run() {
    [ "$(id -u)" -ne 0 ] || skip "root reads any folder"
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/proton-drive.calls"
db="$HOME/drive.tsv"
touch "$db"
uid_of() { awk -F'\t' -v p="$1" '$1 == p { print $2 }' "$db"; }
case "$1 ${2:-}" in
    "version "*)
        printf 'Proton Drive CLI cli-drive@0.8.0+0000\nProton Drive SDK js@0.21.0+0000\nYou are running the latest version.\n' ;;
    "filesystem list") ;;
    "filesystem info")
        uid="$(uid_of "$3")"
        [ -n "$uid" ] || { echo "not found: $3"; exit 1; }
        printf "  uid: '%s'\n  parentUid: 'parent'\n" "$uid" ;;
    "filesystem create-folder")
        p="$3/$4"
        [ -z "$(uid_of "$p")" ] || { echo "already exists: $p"; exit 1; }
        printf '%s\tuid-%s\n' "$p" "$(( $(wc -l < "$db") + 1 ))" >> "$db" ;;
    "filesystem upload") ;;
esac
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"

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

# note_titles: the title of each notification, one a line.
note_titles() {
    local f
    for f in "$NOTES"/*; do
        [ -f "$f" ] && sed -n 2p "$f"
    done
    return 0
}

# drive_rename OLD NEW: the folder at OLD is renamed to NEW on the Drive, its uid kept.
drive_rename() {
    awk -F'\t' -v o="$1" -v n="$2" 'BEGIN { OFS = "\t" } $1 == o { $1 = n } { print }' \
        "$HOME/drive.tsv" > "$HOME/drive.tsv.new"
    mv "$HOME/drive.tsv.new" "$HOME/drive.tsv"
}

teardown() {
    [ -d "$SOURCE/Taxes" ] && chmod 755 "$SOURCE/Taxes"
    [ -d "$SOURCE/Archive" ] && chmod 755 "$SOURCE/Archive"
    [ -d "$SOURCE/lost+found" ] && chmod 755 "$SOURCE/lost+found"
    [ -d "$SOURCE/private" ] && chmod 755 "$SOURCE/private"
    return 0
}

# Unreadable folder.
# Given two folders, Photos and Taxes, Taxes unreadable,
# When the backup runs (--yes),
# Then the log and the notification say Taxes was not backed up, the exit
#   status is 1, and last-success is not written.
# Clauses:
#   - two folders, one unreadable: source_folder twice, chmod 000 on Taxes
#   - the log says Taxes was not backed up: a log line naming Taxes says a
#     failure (not "empty"); today it says "SKIP: 'Taxes' is empty."
#   - the notification says it: one notification names Taxes and says a
#     failure; none is titled "Backup complete"
#   - exit status 1: $status
#   - last-success not written: the stamp file absent
# Cheapest wrong change: exit 1 with a generic "Backup incomplete" that
# names no folder; the notification naming Taxes fails it.
@test "unreadable folder: the log and the notification name it, exit 1, no success stamp" {
    setup_run
    mappings "$MAP"
    source_folder Photos
    source_folder Taxes
    chmod 000 "$SOURCE/Taxes"

    backup --yes

    grep -F 'Taxes' "$STATE_DIR/backup.log" | grep -v 'is empty' | grep -qiE "$NOT_BACKED_UP"
    note="$(grep -l -F 'Taxes' "$NOTES"/* | head -1)"
    [ -n "$note" ]
    grep -qiE "$NOT_BACKED_UP" "$note"
    if note_titles | grep -qx 'Backup complete'; then false; fi
    [ "$status" -eq 1 ]
    [ ! -e "$STATE_DIR/last-success" ]
}

# Others still sent (kept as today).
# Given Archive and Photos, Archive unreadable,
# When the backup runs,
# Then Photos is backed up.
# Clauses:
#   - Archive unreadable: chmod 000; it sorts before Photos, so a run
#     that stops at it never reaches Photos
#   - Photos backed up: the upload of its file to /my-files/drive/Photos
#     called, whole line
# Cheapest wrong change: stopping the whole run at the unreadable folder;
# Archive comes first, so the Photos upload line is then missing.
@test "unreadable folder: the other folder is still uploaded" {
    setup_run
    mappings "$MAP"
    source_folder Archive
    source_folder Photos
    chmod 000 "$SOURCE/Archive"

    backup --yes

    grep -qFx "filesystem upload --file-conflict-strategy create-new-revision --folder-conflict-strategy merge $SOURCE/Photos/file.txt /my-files/drive/Photos" \
        "$HOME/proton-drive.calls"
}

# One folder asked.
# Given Photos and Taxes, Taxes unreadable,
# When I run --only Taxes,
# Then it is not said to be complete, and the exit status is 1.
# Clauses:
#   - --only on the unreadable folder: backup --yes --only Taxes
#   - not said complete: no notification titled "Backup of Taxes complete"
#     nor "Backup complete", no SUCCESS line in the log
#   - exit status 1: $status
# Cheapest wrong change: exit 1 after the "complete" notification and the
# SUCCESS line; the title and log checks fail it.
@test "unreadable folder: --only on it is not said complete and exits 1" {
    setup_run
    mappings "$MAP"
    source_folder Photos
    source_folder Taxes
    chmod 000 "$SOURCE/Taxes"

    backup --yes --only Taxes

    if note_titles | grep -qxE 'Backup of Taxes complete|Backup complete'; then false; fi
    if grep -qs 'SUCCESS:' "$STATE_DIR/backup.log"; then false; fi
    [ "$status" -eq 1 ]
}

# Rename still seen.
# Given Taxes backed up once, then unreadable for one run,
# When it is readable again and was renamed on the Drive, and the backup runs,
# Then the rename alert is given and nothing is recreated.
# Clauses:
#   - already backed up: a first run with both folders readable
#   - unreadable one run: chmod 000, a second run
#   - readable again, renamed on the Drive: chmod 755, the stand-in's
#     /my-files/drive/Taxes renamed to "/my-files/drive/Taxes 2024"
#   - the rename alert: a notification "Proton Drive destination not found"
#     naming /my-files/drive/Taxes
#   - nothing recreated: no create-folder of Taxes, no upload to
#     /my-files/drive/Taxes, the path still vacant on the Drive
# Cheapest wrong change: keeping the run's fingerprints only for folders
# read, or uploading after the alert; Taxes is then recreated.
@test "unreadable folder: a rename on the Drive is still caught once it is readable again" {
    setup_run
    mappings "$MAP"
    source_folder Photos
    source_folder Taxes
    backup --yes
    [ "$status" -eq 0 ]

    chmod 000 "$SOURCE/Taxes"
    backup --yes
    chmod 755 "$SOURCE/Taxes"

    drive_rename /my-files/drive/Taxes '/my-files/drive/Taxes 2024'
    rm -f "$HOME/proton-drive.calls" "$NOTES"/*

    backup --yes

    note="$(grep -lx 'Proton Drive destination not found' "$NOTES"/* | head -1)"
    [ -n "$note" ]
    grep -qF '/my-files/drive/Taxes' "$note"
    if grep -qFx 'filesystem create-folder /my-files/drive Taxes' "$HOME/proton-drive.calls"; then false; fi
    if grep -qE '^filesystem upload .* /my-files/drive/Taxes$' "$HOME/proton-drive.calls"; then false; fi
    if grep -qP '^/my-files/drive/Taxes\t' "$HOME/drive.tsv"; then false; fi
    [ "$status" -eq 1 ]
}

# Empty folder (kept as today).
# Given Photos holding a file and Empty readable and empty,
# When the backup runs,
# Then Empty is skipped and the run is a success.
# Clauses:
#   - readable and empty: mkdir, nothing in it
#   - skipped: no Drive call names its destination (no create-folder
#     in /my-files/drive of Empty, nothing on /my-files/drive/Empty)
#   - a success: status 0, last-success written, a notification titled
#     "Backup complete"
# Cheapest wrong change: treating any folder with no entries as a failure;
# the status and stamp fail it. Making empty folders jobs creates
# /my-files/drive/Empty; the Drive call checks fail it.
@test "empty folder: a readable empty folder is skipped and the run succeeds" {
    setup_run
    mappings "$MAP"
    source_folder Photos
    mkdir "$SOURCE/Empty"

    backup --yes

    if grep -qE '/my-files/drive Empty$|/my-files/drive/Empty' "$HOME/proton-drive.calls"; then false; fi
    [ "$status" -eq 0 ]
    [ -s "$STATE_DIR/last-success" ]
    note_titles | grep -qx 'Backup complete'
}

# System folder.
# Given a source with a lost+found that cannot be read and two folders
#   that can, Photos and Taxes,
# When the backup runs (--yes),
# Then both folders are backed up, the log says that lost+found was
#   skipped, the exit status is 0, and the date of the last success is
#   written.
# Clauses:
#   - lost+found unreadable, directly under the source: mkdir, chmod 000
#   - two readable folders: source_folder Photos and Taxes
#   - both backed up: the upload line of each folder's file to its
#     destination, whole line
#   - the log says lost+found was skipped: a log line naming lost+found
#     says "skip" (any case), and no log line naming it says it failed
#   - exit status 0: $status
#   - last success written: the stamp file not empty
# Cheapest wrong change: exit 0 while still counting lost+found as a
# failure, or leaving it out silently; the stamp and the skip line
# checks fail them. Skipping it by dropping every unreadable folder is
# caught by the "Other unreadable folder" test.
@test "lost+found unreadable: skipped, the other folders backed up, exit 0, success stamp written" {
    setup_run
    mappings "$MAP"
    source_folder Photos
    source_folder Taxes
    mkdir "$SOURCE/lost+found"
    chmod 000 "$SOURCE/lost+found"

    backup --yes

    [ "$status" -eq 0 ]
    [ -s "$STATE_DIR/last-success" ]
    grep -F 'lost+found' "$STATE_DIR/backup.log" | grep -qi 'skip'
    if grep -F 'lost+found' "$STATE_DIR/backup.log" | grep -qi 'fail'; then false; fi
    grep -qFx "filesystem upload --file-conflict-strategy create-new-revision --folder-conflict-strategy merge $SOURCE/Photos/file.txt /my-files/drive/Photos" \
        "$HOME/proton-drive.calls"
    grep -qFx "filesystem upload --file-conflict-strategy create-new-revision --folder-conflict-strategy merge $SOURCE/Taxes/file.txt /my-files/drive/Taxes" \
        "$HOME/proton-drive.calls"
}

# Other unreadable folder.
# Given an unreadable lost+found, two readable folders, Photos and
#   Taxes, and a third folder, private, that cannot be read,
# When the backup runs (--yes),
# Then the log and the notification name private and not lost+found,
#   and the exit status is 1.
# Clauses:
#   - lost+found and private unreadable: chmod 000 on both
#   - the log names private: a log line naming private says it was not
#     backed up
#   - the log does not name lost+found as failed: no log line naming
#     lost+found says a failure (the skip line of the system folder
#     stays allowed)
#   - the notification names private: one notification names it and
#     says a failure
#   - the notification does not name lost+found: no notification holds it
#   - exit status 1: $status
# Cheapest wrong change: skipping every unreadable folder; private is
# then not named and the status is 0. Keeping lost+found in the
# unreadable list: the notification names it.
@test "lost+found unreadable with another unreadable folder: private named, not lost+found, exit 1" {
    setup_run
    mappings "$MAP"
    source_folder Photos
    source_folder Taxes
    source_folder private
    mkdir "$SOURCE/lost+found"
    chmod 000 "$SOURCE/lost+found"
    chmod 000 "$SOURCE/private"

    backup --yes

    note="$(grep -l -F 'private' "$NOTES"/* | head -1)"
    [ -n "$note" ]
    grep -qiE "$NOT_BACKED_UP" "$note"
    if grep -qF 'lost+found' "$NOTES"/*; then false; fi
    grep -F 'private' "$STATE_DIR/backup.log" | grep -qiE "$NOT_BACKED_UP"
    if grep -F 'lost+found' "$STATE_DIR/backup.log" | grep -qi 'fail'; then false; fi
    [ "$status" -eq 1 ]
}

# Readable (kept as today).
# Given a lost+found that can be read and holds files, beside Photos,
# When the backup runs (--yes),
# Then it is backed up, as today.
# Clauses:
#   - readable, holding a file: source_folder lost+found
#   - backed up: the upload of its file to /my-files/drive/lost+found
#     called, whole line
# Cheapest wrong change: skipping lost+found by its name alone; its
# upload line is then missing.
@test "lost+found readable: it is backed up" {
    setup_run
    mappings "$MAP"
    source_folder Photos
    source_folder 'lost+found'

    backup --yes

    grep -qFx "filesystem upload --file-conflict-strategy create-new-revision --folder-conflict-strategy merge $SOURCE/lost+found/file.txt /my-files/drive/lost+found" \
        "$HOME/proton-drive.calls"
}
