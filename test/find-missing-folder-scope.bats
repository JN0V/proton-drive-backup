#!/usr/bin/env bats
# proton-drive-find.sh: which folders missing from the index a search names,
# and a walk that loses several folders, as on a network cut mid-refresh.

load helper

FIND="$REPO/bin/proton-drive-find.sh"

# A stub of proton-drive answering `filesystem list -j DIR` from
# $HOME/drive/DIR/listing.json, failing where DIR holds a .fail file.
drive_stub() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = filesystem ] && [ "$2" = list ] && [ "${3:-}" = -j ]; then
    f="$HOME/drive$4/listing.json"
    if [ ! -f "$f" ] || [ -e "$HOME/drive$4/.fail" ]; then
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

# Six folders under /my-files, one file in each.
six_folders() {
    drive_stub
    drive_folder /my-files d1:folder d2:folder d3:folder d4:folder d5:folder d6:folder
    local i
    for i in 1 2 3 4 5 6; do
        drive_folder "/my-files/d$i" "f$i.txt:file"
    done
}

@test "find missing folder scope: every folder a walk lost is named, until listed" {
    six_folders
    for i in 3 4 5 6; do touch "$HOME/drive/my-files/d$i/.fail"; done
    run "$FIND" --refresh
    [ "$status" -eq 0 ]

    run bash -c '"$1" f1.txt 2>&1 >/dev/null' _ "$FIND"
    for i in 3 4 5 6; do [[ "$output" == *"/my-files/d$i"* ]]; done
    [[ "$output" != *"/my-files/d1"* ]]
    [[ "$output" == *missing* ]]

    rm -f "$HOME"/drive/my-files/d*/.fail
    run "$FIND" --refresh
    [ "$status" -eq 0 ]
    run bash -c '"$1" f3.txt 2>&1' _ "$FIND"
    [ "$status" -eq 0 ]
    [[ "$output" == *"/my-files/d3/f3.txt"* ]]
    [[ "$output" != *missing* ]]
}

@test "find missing folder scope: a search under --path names only what it reaches" {
    six_folders
    touch "$HOME/drive/my-files/d3/.fail"
    run "$FIND" --refresh
    [ "$status" -eq 0 ]

    # Another subtree: d3 is not where this search looks.
    run bash -c '"$1" -p /my-files/d1 f1.txt 2>&1' _ "$FIND"
    [ "$status" -eq 0 ]
    [[ "$output" != *missing* ]]

    # Inside the missing folder, and the folder itself: it is named.
    run bash -c '"$1" -p /my-files/d3/sub f3.txt 2>&1' _ "$FIND"
    [[ "$output" == *"/my-files/d3"* ]]
    [[ "$output" == *missing* ]]
    run bash -c '"$1" -p /my-files f3.txt 2>&1' _ "$FIND"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/my-files/d3"* ]]
}

@test "find missing folder scope: a folder that fails again stays missing" {
    six_folders
    touch "$HOME/drive/my-files/d3/.fail"
    run "$FIND" --refresh
    run "$FIND" --refresh --path /my-files
    [ "$status" -eq 0 ]

    run bash -c '"$1" f3.txt 2>&1' _ "$FIND"
    [[ "$output" == *"/my-files/d3"* ]]
    [ "$(grep -c '^missing=' "$STATE_DIR/index.meta")" -eq 1 ]
}
