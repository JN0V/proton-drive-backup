#!/usr/bin/env bats
# proton-drive-find.sh: what index.meta records after --refresh --path.

load helper

FIND="$REPO/bin/proton-drive-find.sh"

# A stub answering `filesystem list -j DIR` from $HOME/drive/DIR.json.
setup_drive() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = filesystem ] && [ "$2" = list ] && [ "${3:-}" = -j ]; then
    f="$HOME/drive$4.json"
    [ -f "$f" ] || { echo "not found: $4"; exit 1; }
    cat "$f"
fi
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
    mkdir -p "$HOME/drive/my-files" "$HOME/drive/shared-by-me"
    printf '[{"name":{"ok":true,"value":"a.txt"},"type":"file","activeRevision":{"claimedDigests":{"sha1":"%s"}}}]\n' \
        3333333333333333333333333333333333333333 > "$HOME/drive/my-files/drive.json"
    printf '[{"name":{"ok":true,"value":"s.txt"},"type":"file"}]\n' \
        > "$HOME/drive/shared-by-me.json"
}

old_index() {
    mkdir -p "$STATE_DIR"
    printf '/my-files/Pictures/p.txt\tfile\t10\t\t5\t\n' > "$STATE_DIR/index.tsv"
    printf 'built=1000\nroots=/my-files\nfolders=1\nentries=1\nfailed=0\n' \
        > "$STATE_DIR/index.meta"
}

@test "find partial refresh record: with no index, the record covers the folder only" {
    setup_drive
    run "$FIND" --refresh --path /my-files/drive
    [ "$status" -eq 0 ]
    grep -qx 'roots=/my-files/drive' "$STATE_DIR/index.meta"
    [ "$(cat "$STATE_DIR/index.tsv" | cut -f1)" = /my-files/drive/a.txt ]
}

@test "find partial refresh record: a folder inside the indexed roots keeps the roots and age" {
    setup_drive
    old_index
    run "$FIND" --refresh --path /my-files/drive
    [ "$status" -eq 0 ]
    grep -qx 'roots=/my-files' "$STATE_DIR/index.meta"
    grep -qx 'built=1000' "$STATE_DIR/index.meta"
    grep -qx 'entries=2' "$STATE_DIR/index.meta"
}

@test "find partial refresh record: a folder outside the indexed roots is added to them" {
    setup_drive
    old_index
    run "$FIND" --refresh --path /shared-by-me
    [ "$status" -eq 0 ]
    grep -qx 'roots=/my-files,/shared-by-me' "$STATE_DIR/index.meta"
    run bash -c '"$@" 2>/dev/null' _ "$FIND" --paths .txt
    [ "$output" = "/my-files/Pictures/p.txt
/shared-by-me/s.txt" ]
}

@test "find partial refresh record: a walk that lists nothing leaves the index as it was" {
    setup_drive
    old_index
    cp "$STATE_DIR/index.tsv" "$BATS_TEST_TMPDIR/before.tsv"
    cp "$STATE_DIR/index.meta" "$BATS_TEST_TMPDIR/before.meta"
    run "$FIND" --refresh --path /my-files/nowhere
    [ "$status" -eq 1 ]
    cmp "$STATE_DIR/index.tsv" "$BATS_TEST_TMPDIR/before.tsv"
    cmp "$STATE_DIR/index.meta" "$BATS_TEST_TMPDIR/before.meta"
    [ -z "$(ls "$STATE_DIR" | grep -v '^index\.\(tsv\|meta\)$')" ]
}

# An index of /my-files and /shared-by-me, 10 days old, as --refresh --all
# leaves it; /shared-by-me/gone.txt deleted from the Drive since.
all_index() {
    mkdir -p "$STATE_DIR"
    printf '%s\tfile\t10\t\t5\t\n' /my-files/drive/a.txt /shared-by-me/gone.txt \
        > "$STATE_DIR/index.tsv"
    printf 'built=%s\nroots=/my-files,/shared-by-me\nfolders=2\nentries=2\nfailed=0\n' \
        "$(( $(date +%s) - 10 * 86400 ))" > "$STATE_DIR/index.meta"
    printf '[{"name":{"ok":true,"value":"drive"},"type":"folder"}]\n' \
        > "$HOME/drive/my-files.json"
}

@test "find partial refresh record: a plain refresh resets the age of an index of several roots" {
    setup_drive
    all_index
    run "$FIND" --refresh
    [ "$status" -eq 0 ]
    run bash -c '"$@" 2>&1 >/dev/null' _ "$FIND" a.txt
    [[ "$output" != *"days old"* ]]
}

@test "find partial refresh record: a plain refresh reads the other indexed roots again" {
    setup_drive
    all_index
    run "$FIND" --refresh
    [ "$status" -eq 0 ]
    grep -qx 'roots=/my-files,/shared-by-me' "$STATE_DIR/index.meta"
    run bash -c '"$@" 2>/dev/null | sort' _ "$FIND" --paths .txt
    [ "$output" = "/my-files/drive/a.txt
/shared-by-me/s.txt" ]
}

@test "find partial refresh record: a folder named with a backslash gets its lines once" {
    setup_drive
    old_index
    mkdir -p "$HOME/drive/my-files/a\\b"
    printf '[{"name":{"ok":true,"value":"x.txt"},"type":"file"}]\n' \
        > "$HOME/drive/my-files/a\\b.json"
    run "$FIND" --refresh --path '/my-files/a\b'
    [ "$status" -eq 0 ]
    run "$FIND" --refresh --path '/my-files/a\b'
    [ "$status" -eq 0 ]
    [ "$(grep -c 'x\.txt' "$STATE_DIR/index.tsv")" -eq 1 ]
}
