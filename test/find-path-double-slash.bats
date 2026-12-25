#!/usr/bin/env bats
# proton-drive-find.sh --path: a folder typed with a doubled slash lists
# the same files as with one slash, and still never a neighbour folder
# whose name starts the same way.

load helper

FIND="$REPO/bin/proton-drive-find.sh"

# A stub of proton-drive answering `filesystem list -j DIR` from
# $HOME/drive/DIR/listing.json, as in find-path-neighbour.bats.
drive_stub() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = filesystem ] && [ "$2" = list ] && [ "${3:-}" = -j ]; then
    f="$HOME/drive$4/listing.json"
    if [ ! -f "$f" ]; then
        echo "cannot list: $4"
        exit 1
    fi
    cat "$f"
fi
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
}

# drive_folder DIR ENTRY...: ENTRY NAME:TYPE.
drive_folder() {
    local dir="$1" e name type sep=""
    shift
    mkdir -p "$HOME/drive$dir"
    {
        printf '['
        for e in "$@"; do
            IFS=: read -r name type <<< "$e"
            printf '%s{"name":{"ok":true,"value":"%s"},"type":"%s","totalStorageSize":10,"modificationTime":"2026-12-01T10:00:00Z","activeRevision":{"claimedSize":5,"claimedDigests":{"sha1":"1111111111111111111111111111111111111111"}}}' \
                "$sep" "$name" "$type"
            sep=","
        done
        printf ']\n'
    } > "$HOME/drive$dir/listing.json"
}

# Doubled slash at the end
# Given an index holding /my-files/Photos/a.jpg (built by a real --refresh)
# When a person runs `--paths -p /my-files/Photos// .`
# Then /my-files/Photos/a.jpg is listed.
# Clauses:
#   - the index holds the file: built through --refresh from the stub
#   - the doubled slash is what is typed: -p /my-files/Photos//
#   - the file is listed: stdout is exactly its path
#   - the search succeeds: status 0
@test "find path double slash: a folder typed with a doubled slash at the end lists its file" {
    drive_stub
    drive_folder /my-files Photos:folder
    drive_folder /my-files/Photos a.jpg:file
    run "$FIND" --refresh
    [ "$status" -eq 0 ]

    run bash -c '"$1" --paths -p /my-files/Photos// . 2>/dev/null' _ "$FIND"
    [ "$output" = "/my-files/Photos/a.jpg" ]
    [ "$status" -eq 0 ]
}

# Root typed twice
# Given the same index, with one more file /my-files/notes.txt beside it
# When a person runs `--paths -p // .`
# Then every path is listed, as with `-p /`.
# Clauses:
#   - every path: both files stand on stdout
#   - as with -p /: stdout equals what `--paths -p / .` prints
#   - the search succeeds: status 0
@test "find path double slash: the root typed twice lists every path, as with one slash" {
    drive_stub
    drive_folder /my-files Photos:folder notes.txt:file
    drive_folder /my-files/Photos a.jpg:file
    run "$FIND" --refresh
    [ "$status" -eq 0 ]

    run bash -c '"$1" --paths -p / . 2>/dev/null' _ "$FIND"
    [ "$status" -eq 0 ]
    local one_slash="$output"

    run bash -c '"$1" --paths -p // . 2>/dev/null' _ "$FIND"
    [ "$output" = "$one_slash" ]
    [[ $'\n'"$output"$'\n' == *$'\n'"/my-files/Photos/a.jpg"$'\n'* ]]
    [[ $'\n'"$output"$'\n' == *$'\n'"/my-files/notes.txt"$'\n'* ]]
    [ "$status" -eq 0 ]
}

# Neighbour kept apart
# Given an index holding /my-files/Photos/a.jpg and
#   /my-files/Photos 2020/b.jpg
# When a person runs `--paths -p /my-files/Photos// .`
# Then only a.jpg is listed.
# Clauses:
#   - the neighbour is in the index: built through --refresh
#   - a.jpg is listed and nothing else: stdout is exactly its path
#   - b.jpg of the neighbour is not: checked by the same equality
@test "find path double slash: a doubled slash keeps a neighbour folder of the same prefix apart" {
    drive_stub
    drive_folder /my-files Photos:folder "Photos 2020:folder"
    drive_folder /my-files/Photos a.jpg:file
    drive_folder "/my-files/Photos 2020" b.jpg:file
    run "$FIND" --refresh
    [ "$status" -eq 0 ]

    run bash -c '"$1" --paths -p /my-files/Photos// . 2>/dev/null' _ "$FIND"
    [ "$output" = "/my-files/Photos/a.jpg" ]
    [ "$status" -eq 0 ]
}
