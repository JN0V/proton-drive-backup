#!/usr/bin/env bats
# proton-drive-backup.sh, a failed destination lookup whose answer echoes the
# destination in some form (as written, cleaned up, or the bare name): the
# names of the path never read as a network error, the run always ends, and a
# real network drop is still told as unreachable whatever the folder's name.
# A failed lookup is told apart by asking the Drive whether it answers at all.

load helper

# The stand-in Drive: folders in $HOME/drive.folders (path TAB uid). A lookup
# of a missing folder answers "Error: Node not found: X", X chosen by
# $HOME/notfound.form: "name" the last name alone, "clean" the path with "//"
# folded, else the path as given. $HOME/network.down makes every call answer
# the network error, $HOME/drop.after.list every call but the version after
# the start-up session probe (the first list);
# $HOME/drop.on.upload sets $HOME/network.down on the first upload.
setup_drive() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/calls"
if [ -e "$HOME/network.down" ] \
    || { [ -e "$HOME/drop.after.list" ] && [ -e "$HOME/listed" ] && [ "$1" != version ]; }; then
    echo "Unable to connect. Is the computer able to access the url?"
    exit 1
fi
case "$1" in
    version) echo 'Proton Drive CLI cli-drive@0.8.0+06e8c605'; exit 0 ;;
esac
case "${2:-}" in
    list) : > "$HOME/listed"; exit 0 ;;
    info)
        uid="$(awk -F'\t' -v p="$3" '$1 == p { print $2; exit }' "$HOME/drive.folders")"
        [ -n "$uid" ] && { printf "name: x\n  uid: '%s'\n  parentUid: 'r'\n" "$uid"; exit 0; }
        case "$(cat "$HOME/notfound.form" 2>/dev/null)" in
            name)  echo "Error: Node not found: ${3##*/}" ;;
            clean) echo "Error: Node not found: $(printf '%s' "$3" | tr -s /)" ;;
            *)     echo "Error: Node not found: $3" ;;
        esac
        exit 1 ;;
    create-folder)
        printf '%s/%s\t%s\n' "$3" "$4" "uid-new-$RANDOM" >> "$HOME/drive.folders"
        exit 0 ;;
    upload)
        [ -e "$HOME/drop.on.upload" ] && : > "$HOME/network.down"
        exit 0 ;;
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
    : > "$HOME/drive.folders"
    mkdir -p "$STATE_DIR"
}

# The run, bounded: a run that never ends fails the test instead of hanging.
bounded_backup() {
    run timeout 20 "$REPO/bin/proton-drive-backup.sh" "$@"
    [ "$status" -ne 124 ]
}

assert_rename_alert() {
    [ "$status" -eq 1 ]
    grep -qF 'renamed, moved or deleted' "$STATE_DIR/backup.log"
    if grep -q 'Proton Drive unreachable' "$STATE_DIR/backup.log"; then false; fi
    grep -q 'destination not found' "$HOME/notifications"
    grep -q 'mappings.conf' "$HOME/notifications"
    if grep -qE 'create-folder|upload' "$HOME/calls"; then false; fi
}

# A destination with no leading / is refused before any call (#49): neither a
# rename alert nor a network drop can be told for it, the run names the line.
assert_relative_refused() {
    [ "$status" -eq 1 ]
    grep -qF 'mappings.conf line 1: the destination must start with / (found: my-files/notes)' \
        "$STATE_DIR/backup.log"
    grep -qF 'critical|Backup unavailable|mappings.conf line 1' "$HOME/notifications"
    [ ! -e "$HOME/calls" ]
}

@test "network drop names: a destination with no leading / is refused, not taken for a rename" {
    setup_drive
    mappings 'notes -> my-files/notes'
    source_folder notes
    printf '%s\t%s\n' my-files/notes uid-notes > "$STATE_DIR/dest-uids"

    bounded_backup --yes

    assert_relative_refused
}

@test "network drop names: a destination with no leading / on a network drop is refused before any call" {
    setup_drive
    mappings 'notes -> my-files/notes'
    source_folder notes
    printf '%s\t%s\n' my-files/notes uid-notes > "$STATE_DIR/dest-uids"
    : > "$HOME/drop.after.list"

    bounded_backup --yes

    assert_relative_refused
}

@test "network drop names: a renamed home-network, answered by its name alone, is an alert" {
    setup_drive
    mappings 'notes -> /my-files/home-network'
    source_folder notes
    printf '%s\t%s\n' /my-files/home-network uid-net > "$STATE_DIR/dest-uids"
    echo name > "$HOME/notfound.form"

    bounded_backup --yes

    assert_rename_alert
}

@test "network drop names: a renamed /my-files//home-network, answered cleaned up, is an alert" {
    setup_drive
    mappings 'notes -> /my-files//home-network'
    source_folder notes
    printf '%s\t%s\n' /my-files//home-network uid-net > "$STATE_DIR/dest-uids"
    echo clean > "$HOME/notfound.form"

    bounded_backup --yes

    assert_rename_alert
}

@test "network drop names: a new folder 'Network configs' under a catch-all is created" {
    setup_drive
    mappings '* -> /my-files/%name%'
    source_folder 'Network configs'
    printf '%s\t%s\n' /my-files uid-root > "$HOME/drive.folders"
    echo name > "$HOME/notfound.form"

    bounded_backup --yes

    [ "$status" -eq 0 ]
    grep -qF '(first backup to this destination)' "$STATE_DIR/backup.log"
    grep -qF 'create-folder /my-files Network configs' "$HOME/calls"
    grep -q 'upload' "$HOME/calls"
    if grep -q 'Proton Drive unreachable' "$STATE_DIR/backup.log"; then false; fi
}

@test "network drop names: a real drop on a known home-network is told as unreachable" {
    setup_drive
    mappings 'alpha -> /my-files/notes' 'beta -> /my-files/home-network'
    source_folder alpha
    source_folder beta
    printf '%s\t%s\n' /my-files/notes uid-notes /my-files/home-network uid-net \
        > "$HOME/drive.folders"
    cp "$HOME/drive.folders" "$STATE_DIR/dest-uids"
    : > "$HOME/drop.on.upload"

    bounded_backup --yes

    [ "$status" -eq 1 ]
    grep -qF 'FAILED: Proton Drive unreachable (/my-files/home-network)' "$STATE_DIR/backup.log"
    if grep -q 'renamed, moved or deleted' "$STATE_DIR/backup.log"; then false; fi
    grep -q 'Proton Drive could not be reached' "$HOME/notifications"
    grep -qF "/my-files/home-network	uid-net" "$STATE_DIR/dest-uids"
}

@test "network drop names: a renamed /my-files/home/home-network, network up, is an alert" {
    setup_drive
    mappings 'notes -> /my-files/home/home-network'
    source_folder notes
    printf '%s\t%s\n' /my-files/home/home-network uid-net > "$STATE_DIR/dest-uids"
    printf '%s\t%s\n' /my-files/home uid-home '/my-files/home/home-network old' uid-net \
        > "$HOME/drive.folders"

    bounded_backup --yes

    assert_rename_alert
    grep -q 'Restore the name on the Drive' "$HOME/notifications"
    if grep -q 'could not be reached' "$HOME/notifications"; then false; fi
}

@test "network drop names: a new folder 'drive network' under a catch-all is created and backed up" {
    setup_drive
    mappings '* -> /my-files/drive/%name%'
    source_folder 'drive network'

    bounded_backup --yes

    [ "$status" -eq 0 ]
    grep -qF '(first backup to this destination)' "$STATE_DIR/backup.log"
    grep -qF 'create-folder /my-files/drive drive network' "$HOME/calls"
    grep -qF '/my-files/drive/drive network' "$STATE_DIR/dest-uids"
    grep -q 'upload' "$HOME/calls"
    if grep -q 'Proton Drive unreachable' "$STATE_DIR/backup.log"; then false; fi
    if grep -q 'could not be reached' "$HOME/notifications"; then false; fi
}
