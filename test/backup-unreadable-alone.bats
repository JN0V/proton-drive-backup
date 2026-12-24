#!/usr/bin/env bats
# proton-drive-backup.sh on a source whose only folder cannot be read.
#
# Such a source lists no folder to send, yet it is not "nothing to back up":
# the folder is a failed destination, and its fingerprint is kept for the
# next run. A dry run still leaves it out of its plan, as before.

load helper

# A stand-in Drive that answers version and info, the uid of info set by
# $HOME/uid. Notifications land in $NOTES, one line each: title|body.
setup_run() {
    [ "$(id -u)" -ne 0 ] || skip "root reads any folder"
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/proton-drive.calls"
case "$1 ${2:-}" in
    "version "*) printf 'Proton Drive CLI cli-drive@0.8.0+0000\nYou are running the latest version.\n' ;;
    "filesystem info") printf "  uid: '%s'\n" "$(cat "$HOME/uid")" ;;
esac
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
    echo uid-1 > "$HOME/uid"
    NOTES="$BATS_TEST_TMPDIR/notes"
    printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$2" "$3" >> "%s"\n' "$NOTES" \
        > "$BATS_TEST_TMPDIR/notify.sh"
    chmod +x "$BATS_TEST_TMPDIR/notify.sh"
    export PROTON_DRIVE_BACKUP_NOTIFY=command
    export PROTON_DRIVE_BACKUP_NOTIFY_COMMAND="$BATS_TEST_TMPDIR/notify.sh"
    mappings '* -> /my-files/drive/%name%'
}

teardown() {
    [ -d "$SOURCE/Taxes" ] && chmod 755 "$SOURCE/Taxes"
    return 0
}

@test "unreadable alone: a source whose only folder cannot be read fails, not 'nothing to back up'" {
    setup_run
    source_folder Taxes
    backup --yes
    [ "$status" -eq 0 ]
    grep -qP '^/my-files/drive/Taxes\tuid-1$' "$HOME/.local/state/proton-drive-backup/dest-uids"
    rm -f "$NOTES" "$HOME/.local/state/proton-drive-backup/last-success"

    chmod 000 "$SOURCE/Taxes"
    backup --yes

    [ "$status" -eq 1 ]
    if grep -q 'nothing to back up' "$HOME/.local/state/proton-drive-backup/backup.log"; then false; fi
    grep -q "FAILED: 'Taxes' cannot be read" "$HOME/.local/state/proton-drive-backup/backup.log"
    grep -q '^Backup incomplete|' "$NOTES"
    if grep -q '^Backup running|' "$NOTES"; then false; fi
    [ ! -e "$HOME/.local/state/proton-drive-backup/last-success" ]
    # The fingerprint of its destination is kept for the next run.
    grep -qP '^/my-files/drive/Taxes\tuid-1$' "$HOME/.local/state/proton-drive-backup/dest-uids"
}

@test "unreadable alone: the dry run plan leaves it out and exits 0, as before" {
    setup_run
    source_folder Photos
    source_folder Taxes
    chmod 000 "$SOURCE/Taxes"

    backup --dry-run

    [ "$status" -eq 0 ]
    [[ "$output" == *"Photos → /my-files/drive/Photos"* ]]
    [[ "$output" != *Taxes* ]]
    [ ! -e "$HOME/proton-drive.calls" ]
}
