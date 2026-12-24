#!/usr/bin/env bats
# proton-drive-backup.sh when the network drops between two destinations:
# the second must be reported as out of reach, not as renamed or deleted.
# The stand-in for the Drive program keeps its folders in
# $HOME/drive.folders (<path><TAB><uid>), and once $HOME/network.down
# exists, answers every call with a network error, as the real program
# does on stdout with exit 1.

load helper

# stand_in_drive: replaces the helper's stub with one that answers like the
# Drive program, and hands every notification to a script of the test,
# each one stored in $HOME/notifications/NNN/{urgency,title,body}.
# With $HOME/drop-after-upload present, the network drops right after the
# first upload: every call from then on gets the network error.
stand_in_drive() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/proton-drive.calls"
if [ -e "$HOME/network.down" ]; then
    echo "Error: TypeError: fetch failed (getaddrinfo ENOTFOUND drive-api.proton.me)"
    exit 1
fi
case "$1" in
    version)
        printf '%s\n' 'Proton Drive CLI cli-drive@0.8.0+06e8c605' \
                      'Proton Drive SDK js@0.21.0+06e8c605' \
                      'You are running the latest version.'
        exit 0 ;;
esac
case "${2:-}" in
    list) exit 0 ;;
    info)
        uid="$(awk -F'\t' -v p="$3" '$1 == p { print $2; exit }' "$HOME/drive.folders" 2>/dev/null)"
        if [ -n "$uid" ]; then
            printf "name: %s\n  uid: '%s'\n  parentUid: 'uid-root'\n" "$(basename "$3")" "$uid"
            exit 0
        fi
        echo "Error: Node not found: $3"
        exit 1 ;;
    create-folder)
        printf '%s/%s\t%s\n' "$3" "$4" "uid-new-$4" >> "$HOME/drive.folders"
        exit 0 ;;
    upload)
        printf '%s\n' "${!#}" >> "$HOME/uploads"
        if [ -e "$HOME/drop-after-upload" ]; then
            rm -f "$HOME/drop-after-upload"
            : > "$HOME/network.down"
        fi
        exit 0 ;;
esac
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"

    cat > "$BATS_TEST_TMPDIR/notify" <<'NOTIFY'
#!/usr/bin/env bash
d="$HOME/notifications"
mkdir -p "$d"
n=$(printf '%03d' $(( $(ls "$d" | wc -l) + 1 )))
mkdir "$d/$n"
printf '%s' "$1" > "$d/$n/urgency"
printf '%s' "$2" > "$d/$n/title"
printf '%s' "$3" > "$d/$n/body"
NOTIFY
    chmod +x "$BATS_TEST_TMPDIR/notify"
    export PROTON_DRIVE_BACKUP_NOTIFY=command
    export PROTON_DRIVE_BACKUP_NOTIFY_COMMAND="$BATS_TEST_TMPDIR/notify"
}

# two_known_destinations: notes and photos, each mapped to its own folder,
# both present on the Drive and both fingerprinted by an earlier backup.
two_known_destinations() {
    mappings 'notes -> /my-files/notes' 'photos -> /my-files/photos'
    source_folder notes
    source_folder photos
    printf '%s\t%s\n' /my-files/notes uid-notes /my-files/photos uid-photos \
        > "$HOME/drive.folders"
    mkdir -p "$STATE_DIR"
    cp "$HOME/drive.folders" "$STATE_DIR/dest-uids"
}

# Network drop.
# Given two known destinations,
# When the network drops after the first one,
# Then the log says for the second that Proton Drive is unreachable, and
#   never that it was renamed, moved or deleted.
# Clauses:
#   - two known destinations: both in drive.folders and in dest-uids
#   - the drop comes after the first one: the stand-in drops right after
#     the upload to /my-files/notes; checked by network.down existing
#   - for the second: only the log from its "[2/2]" line on is read
#   - Proton Drive is unreachable: that part holds "unreachable"
#   - never renamed, moved or deleted: no such words anywhere in the log
# Cheapest wrong change: logging "unreachable" while keeping the rename
# alert; the second check fails it.
@test "network drop: the second destination is logged as unreachable, not as renamed" {
    stand_in_drive
    two_known_destinations
    : > "$HOME/drop-after-upload"

    backup --yes

    [ -e "$HOME/network.down" ]
    sed -n '/\[2\/2\]/,$p' "$STATE_DIR/backup.log" | grep -qi 'unreachable'
    ! grep -q 'renamed, moved or deleted' "$STATE_DIR/backup.log"
}

# Notification.
# Given the same run (two known destinations, the network dropping after
#   the first),
# When it ends,
# Then the notification does not ask to restore a name or to update the
#   settings, and the exit status is 1.
# Clauses:
#   - the same run: same setup as Network drop
#   - when it ends there is a notification: the last one is not
#     "Backup running"
#   - no ask to restore a name: no notification says "restore"
#   - no ask to update the settings: none names mappings.conf, and none
#     is the "destination not found" alert
#   - exit status 1: checked last
# Cheapest wrong change: sending no final notification at all; the
# last-notification check fails it. Exiting 0: the status fails it.
@test "network drop: the notification asks for no rename nor settings change, exit 1" {
    stand_in_drive
    two_known_destinations
    : > "$HOME/drop-after-upload"

    backup --yes

    [ -e "$HOME/network.down" ]
    last="$(ls -d "$HOME"/notifications/* | tail -1)"
    [ "$(cat "$last/title")" != "Backup running" ]
    ! grep -rqi 'restore' "$HOME/notifications"
    ! grep -rq 'mappings.conf' "$HOME/notifications"
    ! grep -rq 'destination not found' "$HOME/notifications"
    [ "$status" -eq 1 ]
}

# Next run (passes before and after the change).
# Given the run where the network dropped after the first destination,
#   and the network back,
# When the backup runs again,
# Then both destinations are backed up, neither as a first backup.
# Clauses:
#   - network back: network.down removed, no drop planned
#   - both backed up: the uploads of this run are /my-files/notes then
#     /my-files/photos, and the log says SUCCESS for 2
#   - neither as a first backup: no "(first backup to this destination)"
#     in this run's log, no folder created
# Cheapest wrong change: forgetting the second's fingerprint on a drop;
# the next run then takes it for a first backup and fails this.
@test "network drop: the next run backs up both destinations, neither as a first backup" {
    stand_in_drive
    two_known_destinations
    : > "$HOME/drop-after-upload"
    backup --yes
    [ -e "$HOME/network.down" ]

    rm -f "$HOME/network.down" "$HOME/uploads" "$HOME/proton-drive.calls"
    before=$(wc -l < "$STATE_DIR/backup.log")
    backup --yes

    [ "$(cat "$HOME/uploads")" = $'/my-files/notes\n/my-files/photos' ]
    tail -n +"$((before + 1))" "$STATE_DIR/backup.log" > "$BATS_TEST_TMPDIR/second.log"
    ! grep -q 'first backup to this destination' "$BATS_TEST_TMPDIR/second.log"
    ! grep -q 'create-folder' "$HOME/proton-drive.calls"
    grep -q 'SUCCESS: 2 destination(s)' "$BATS_TEST_TMPDIR/second.log"
    [ "$status" -eq 0 ]
}

# Really renamed (kept as today).
# Given a known destination renamed on the Drive, with the network up,
# When the backup runs,
# Then the alert and its notification are as today, and nothing is
#   recreated.
# Clauses:
#   - renamed on the Drive: /my-files/photos is gone, its uid now under
#     another path; the Drive answers "Node not found", no network error
#   - the alert as today: the exact ALERT line for /my-files/photos
#   - its notification as today: critical, titled "Proton Drive
#     destination not found", its body whole
#   - nothing recreated: no create-folder call, no upload to
#     /my-files/photos (only notes is uploaded)
#   - exit status 1, as today
# Cheapest wrong change: taking every failed lookup for a network error;
# the alert line and the notification fail it.
@test "really renamed: the alert and its notification are as today, nothing recreated" {
    stand_in_drive
    two_known_destinations
    printf '%s\t%s\n' /my-files/notes uid-notes '/my-files/photos old' uid-photos \
        > "$HOME/drive.folders"

    backup --yes

    grep -qF '  ALERT: the remote folder was renamed, moved or deleted (/my-files/photos). Destination skipped.' \
        "$STATE_DIR/backup.log"
    alert=""
    for d in "$HOME"/notifications/*; do
        [ "$(cat "$d/title")" = "Proton Drive destination not found" ] && alert="$d"
    done
    [ -n "$alert" ]
    [ "$(cat "$alert/urgency")" = critical ]
    expected="Nothing was recreated, to avoid duplicating your content.

  • /my-files/photos: the remote folder was renamed, moved or deleted

Restore the name on the Drive, or update mappings.conf."
    [ "$(cat "$alert/body")" = "$expected" ]
    ! grep -q 'create-folder' "$HOME/proton-drive.calls"
    [ "$(cat "$HOME/uploads")" = '/my-files/notes' ]
    [ "$status" -eq 1 ]
}
