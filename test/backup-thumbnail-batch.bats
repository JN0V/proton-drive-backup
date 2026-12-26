#!/usr/bin/env bats
# The retry without thumbnails, on a folder sent in several upload calls:
# only the call that failed on thumbnails is sent again, without them.

load helper

# setup_drive: a stand-in Drive keeping the folders it creates, recording
# each call in $HOME/proton-drive.calls; its second upload call fails on
# thumbnails, every other call succeeds.
setup_drive() {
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
    "filesystem upload")
        n="$(grep -c '^filesystem upload ' "$HOME/proton-drive.calls")"
        if [ "$n" = 2 ]; then
            echo "Error: Failed to generate thumbnails"
            exit 1
        fi ;;
esac
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
}

@test "thumbnails: only the call that failed on them is retried without, exit 0" {
    setup_drive
    mappings 'Photos -> /my-files/drive/Photos'
    mkdir -p "$SOURCE/Photos"
    for (( i = 1; i <= 450; i++ )); do : > "$SOURCE/Photos/file-$i.jpg"; done

    backup --yes

    [ "$status" -eq 0 ]
    tail -n 1 "$STATE_DIR/backup.log" | grep -q ' SUCCESS: 1 destination'
    grep '^filesystem upload ' "$HOME/proton-drive.calls" > "$BATS_TEST_TMPDIR/uploads"
    [ "$(wc -l < "$BATS_TEST_TMPDIR/uploads")" -eq 4 ]
    [ "$(grep -c -- '--skip-thumbnails' "$BATS_TEST_TMPDIR/uploads")" -eq 1 ]
    # The retry is the third call, and holds the very paths of the second.
    sed -n 3p "$BATS_TEST_TMPDIR/uploads" | grep -q -- '--skip-thumbnails'
    [ "$(sed -n 2p "$BATS_TEST_TMPDIR/uploads" | sed 's/.*merge //')" = \
      "$(sed -n 3p "$BATS_TEST_TMPDIR/uploads" | sed 's/.*merge //')" ]
    [ "$(sed -n 3p "$BATS_TEST_TMPDIR/uploads" | wc -w)" -eq $(( 8 + 200 )) ]
}
