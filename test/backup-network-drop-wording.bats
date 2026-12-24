#!/usr/bin/env bats
# proton-drive-backup.sh when the network drops between two destinations,
# with the words of the issue's report ("Unable to connect...") on stdout:
# the second destination is logged as unreachable, its fingerprint is kept,
# and the final notification says Proton Drive could not be reached.

load helper

setup_drive() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
if [ -e "$HOME/network.down" ]; then
    echo "Unable to connect. Is the computer able to access the url?"
    exit 1
fi
case "$1" in
    version) echo 'Proton Drive CLI cli-drive@0.8.0+06e8c605'; exit 0 ;;
esac
case "${2:-}" in
    list) exit 0 ;;
    info)
        uid="$(awk -F'\t' -v p="$3" '$1 == p { print $2; exit }' "$HOME/drive.folders")"
        [ -n "$uid" ] && { printf "name: x\n  uid: '%s'\n  parentUid: 'r'\n" "$uid"; exit 0; }
        echo "Error: Node not found: $3"; exit 1 ;;
    upload) : > "$HOME/network.down"; exit 0 ;;
esac
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
    cat > "$BATS_TEST_TMPDIR/notify" <<'NOTIFY'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$HOME/notifications"
NOTIFY
    chmod +x "$BATS_TEST_TMPDIR/notify"
    export PROTON_DRIVE_BACKUP_NOTIFY=command
    export PROTON_DRIVE_BACKUP_NOTIFY_COMMAND="$BATS_TEST_TMPDIR/notify"
    mappings 'notes -> /my-files/notes' 'photos -> /my-files/photos'
    source_folder notes
    source_folder photos
    printf '%s\t%s\n' /my-files/notes uid-notes /my-files/photos uid-photos \
        > "$HOME/drive.folders"
    mkdir -p "$STATE_DIR"
    cp "$HOME/drive.folders" "$STATE_DIR/dest-uids"
}

@test "network drop wording: 'Unable to connect' is logged as unreachable, fingerprint kept" {
    setup_drive

    backup --yes

    [ "$status" -eq 1 ]
    grep -qF 'FAILED: Proton Drive unreachable (/my-files/photos)' "$STATE_DIR/backup.log"
    # `! cmd` does not fail a bats test unless last: hence the explicit form.
    if grep -q 'renamed, moved or deleted' "$STATE_DIR/backup.log"; then false; fi
    grep -qF "/my-files/photos	uid-photos" "$STATE_DIR/dest-uids"
    grep -q 'Proton Drive could not be reached' "$HOME/notifications"
    if grep -q 'mappings.conf' "$HOME/notifications"; then false; fi
}

@test "network drop wording: the notification asks for no rename nor settings change" {
    setup_drive

    backup --yes

    [ "$status" -eq 1 ]
    if grep -qi 'restore' "$HOME/notifications"; then false; fi
    if grep -q 'mappings.conf' "$HOME/notifications"; then false; fi
    if grep -q 'destination not found' "$HOME/notifications"; then false; fi
    tail -2 "$HOME/notifications" | grep -q '^critical|Backup incomplete|'
}

# A not-found answer echoes the path: a destination whose name holds a network
# word ("network", "fetch failed"...) and is really renamed stays an alert.
@test "network words in the path: a renamed destination named home-network is still an alert" {
    setup_drive
    mappings 'notes -> /my-files/home-network'
    printf '%s\t%s\n' /my-files/home-network uid-net > "$STATE_DIR/dest-uids"
    : > "$HOME/drive.folders"
    # Every call is recorded; the upload no longer cuts the network.
    sed -i '2i echo "$*" >> "$HOME/calls"' "$HOME/bin/proton-drive"
    sed -i 's/upload) : > "$HOME\/network.down"; exit 0 ;;/upload) exit 0 ;;/' "$HOME/bin/proton-drive"

    backup --yes

    [ "$status" -eq 1 ]
    grep -qF 'renamed, moved or deleted' "$STATE_DIR/backup.log"
    if grep -q 'Proton Drive unreachable' "$STATE_DIR/backup.log"; then false; fi
    grep -q 'destination not found' "$HOME/notifications"
    grep -q 'mappings.conf' "$HOME/notifications"
    if grep -qE "create-folder|upload" "$HOME/calls"; then false; fi
}
