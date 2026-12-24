#!/usr/bin/env bats
# proton-drive-find.sh: the trash, once walked into the index, stays apart
# through later refreshes, and keeps its own age apart from the rest's.

load helper

FIND="$REPO/bin/proton-drive-find.sh"

drive_stub() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = filesystem ] && [ "$2" = list ] && [ "${3:-}" = -j ]; then
    f="$HOME/drive$4/listing.json"
    [ -f "$f" ] || { echo "not found: $4"; exit 1; }
    cat "$f"
fi
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
}

# drive_folder DIR NAME...: DIR lists each NAME as a file.
drive_folder() {
    local dir="$1" name sep=""
    shift
    mkdir -p "$HOME/drive$dir"
    {
        printf '['
        for name in "$@"; do
            printf '%s{"name":{"ok":true,"value":"%s"},"type":"file","totalStorageSize":10,"modificationTime":"2026-12-01T10:00:00Z","activeRevision":{"claimedSize":5,"claimedDigests":{"sha1":"%s"}}}' \
                "$sep" "$name" "$(printf '%s' "$name" | sha1sum | cut -d' ' -f1)"
            sep=","
        done
        printf ']\n'
    } > "$HOME/drive$dir/listing.json"
}

# trash_indexed AGE_SECONDS: an index of /my-files built AGE_SECONDS ago,
# then the trash walked into it with --refresh --path /trash.
trash_indexed() {
    drive_stub
    drive_folder /my-files invoice-2026.pdf
    drive_folder /shared-by-me
    drive_folder /shared-with-me
    drive_folder /devices
    drive_folder /trash old-invoice.pdf
    mkdir -p "$STATE_DIR"
    printf '%s\tfile\t10\t2026-12-01T10:00:00Z\t5\t%s\n' \
        /my-files/invoice-2026.pdf 3333333333333333333333333333333333333333 \
        > "$STATE_DIR/index.tsv"
    printf 'built=%s\nroots=/my-files\nfolders=1\nentries=1\nfailed=0\n' \
        "$(( $(date +%s) - $1 ))" > "$STATE_DIR/index.meta"
    run "$FIND" --refresh --path /trash
    [ "$status" -eq 0 ]
}

# Step 4 of #29: a plain --refresh walks the trash again, and it still stays
# out of a search without --path.
@test "find trash apart: a plain refresh keeps the trash out of a search" {
    trash_indexed 3600

    run "$FIND" --refresh
    [ "$status" -eq 0 ]
    grep -q '^/trash/old-invoice\.pdf' "$STATE_DIR/index.tsv"

    run bash -c '"$1" --paths invoice 2>/dev/null' _ "$FIND"
    [ "$output" = /my-files/invoice-2026.pdf ]
}

# Walking the trash alone resets neither the age of the rest nor is reset by it.
@test "find trash apart: a refresh of the trash leaves the age of the rest" {
    trash_indexed $(( 10 * 86400 + 3600 ))

    run bash -c '"$1" --paths invoice 2>&1 >/dev/null' _ "$FIND"
    [[ "$output" == *"10 days old"* ]]

    run bash -c '"$1" --paths --path /trash invoice 2>&1 >/dev/null' _ "$FIND"
    [[ "$output" != *"days old"* ]]
}

# After --refresh --all, which leaves the trash as it was, a search of the
# trash still says how old its part of the index is.
@test "find trash apart: the trash keeps its own age after a whole refresh" {
    trash_indexed 3600
    sed -i "s/^trash_built=.*/trash_built=$(( $(date +%s) - 10 * 86400 - 3600 ))/" \
        "$STATE_DIR/index.meta"

    run "$FIND" --refresh --all
    [ "$status" -eq 0 ]

    run bash -c '"$1" --paths invoice 2>&1 >/dev/null' _ "$FIND"
    [[ "$output" != *"days old"* ]]

    run bash -c '"$1" --paths --path /trash invoice 2>&1 >/dev/null' _ "$FIND"
    [[ "$output" == *"10 days old"* ]]
}

# By name of #29: right after --refresh --path /trash, a search without
# --path lists the active invoice and not the trashed one.
@test "find trash apart: the trash refreshed stays out of a search by name" {
    trash_indexed 3600
    grep -q '^/trash/old-invoice\.pdf' "$STATE_DIR/index.tsv"

    run bash -c '"$1" invoice 2>/dev/null' _ "$FIND"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == *" /my-files/invoice-2026.pdf" ]]
}
