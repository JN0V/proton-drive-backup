#!/usr/bin/env bats
# proton-drive-find.sh --path: a search narrowed to one folder returns that
# folder and what lies under it, never a neighbour folder whose name starts
# the same way (/my-files/drive-old beside /my-files/drive).

load helper

FIND="$REPO/bin/proton-drive-find.sh"

# A stub of proton-drive answering `filesystem list -j DIR` from
# $HOME/drive/DIR/listing.json, as in find-missing-folder-scope.bats.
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

# The index: /my-files/drive/report.pdf and /my-files/drive-old/report-2019.pdf.
two_siblings() {
    drive_stub
    drive_folder /my-files drive:folder drive-old:folder
    drive_folder /my-files/drive report.pdf:file
    drive_folder /my-files/drive-old report-2019.pdf:file
    run "$FIND" --refresh
    [ "$status" -eq 0 ]
}

# A neighbour folder
# Given an index holding /my-files/drive/report.pdf and
#   /my-files/drive-old/report-2019.pdf (set up by a real --refresh)
# When I search `report` with --path /my-files/drive
# Then only /my-files/drive/report.pdf is listed.
# Clauses:
#   - the neighbour's file is not listed: no stdout line names drive-old
#   - the folder's own file is listed: the one line ends in its path
#   - only it: exactly one result line on stdout
@test "find path neighbour: a search under --path leaves out a sibling folder of the same prefix" {
    two_siblings
    run bash -c '"$1" --path /my-files/drive report 2>/dev/null' _ "$FIND"
    [[ "$output" != *"/my-files/drive-old"* ]]
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == *"  /my-files/drive/report.pdf" ]]
}

# Bare paths
# Given the same index
# When I search `report` with --path /my-files/drive --paths
# Then only /my-files/drive/report.pdf is printed.
# Clauses:
#   - stdout is exactly that one path, nothing of drive-old beside it
@test "find path neighbour: bare paths under --path print only the folder's file" {
    two_siblings
    run bash -c '"$1" --path /my-files/drive --paths report 2>/dev/null' _ "$FIND"
    [ "$output" = "/my-files/drive/report.pdf" ]
    [ "$status" -eq 0 ]
}

# Deeper levels still found (kept as today)
# Given a file /my-files/drive/2024/report.pdf, beside the neighbour
#   /my-files/drive-old/report-2019.pdf
# When I search `report` with --path /my-files/drive
# Then it is listed.
# Clauses:
#   - the deeper file is listed: a stdout line ends in its path
#   - the search succeeds: status 0
@test "find path neighbour: a file deeper under the --path folder is still listed" {
    drive_stub
    drive_folder /my-files drive:folder drive-old:folder
    drive_folder /my-files/drive 2024:folder
    drive_folder /my-files/drive/2024 report.pdf:file
    drive_folder /my-files/drive-old report-2019.pdf:file
    run "$FIND" --refresh
    [ "$status" -eq 0 ]

    run bash -c '"$1" --path /my-files/drive report 2>/dev/null' _ "$FIND"
    [[ "$output" == *"  /my-files/drive/2024/report.pdf"* ]]
    [ "$status" -eq 0 ]
}

# The folder itself
# Given the same index as "A neighbour folder"
# When I search `drive` with --path /my-files/drive
# Then the folder /my-files/drive is listed and /my-files/drive-old is not.
# Clauses:
#   - drive-old is not listed: no stdout line names it
#   - the folder itself is listed, as a folder: a line "d ... /my-files/drive"
@test "find path neighbour: the --path folder itself is listed, not its sibling" {
    two_siblings
    run bash -c '"$1" --path /my-files/drive drive 2>/dev/null' _ "$FIND"
    [[ "$output" != *"/my-files/drive-old"* ]]
    local line found=0
    for line in "${lines[@]}"; do
        [[ "$line" =~ ^\ +d\ .*\ /my-files/drive$ ]] && found=1
    done
    [ "$found" -eq 1 ]
    [ "$status" -eq 0 ]
}
