#!/usr/bin/env bats
# proton-drive-find.sh: refreshing one folder of the index with
# --refresh --path, while the rest of the index stays as it was.

load helper

FIND="$REPO/bin/proton-drive-find.sh"

# drive_stub: replaces the helper's stub of proton-drive with one that
# answers `filesystem list -j DIR` from $HOME/drive/DIR/listing.json,
# and fails for a folder it has no listing for. Any other call
# (`filesystem list /my-files`, the session check) answers 0.
drive_stub() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/proton-drive.calls"
if [ "$1" = filesystem ] && [ "$2" = list ] && [ "${3:-}" = -j ]; then
    f="$HOME/drive$4/listing.json"
    [ -f "$f" ] || { echo "not found: $4"; exit 1; }
    cat "$f"
fi
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
}

# drive_folder DIR ENTRY...: what the Drive lists in DIR, each ENTRY
# NAME:TYPE[:SHA1], TYPE file or folder.
drive_folder() {
    local dir="$1" e name type sha sep=""
    shift
    mkdir -p "$HOME/drive$dir"
    {
        printf '['
        for e in "$@"; do
            IFS=: read -r name type sha <<< "$e"
            printf '%s{"name":{"ok":true,"value":"%s"},"type":"%s","totalStorageSize":10,"modificationTime":"2026-12-01T10:00:00Z","activeRevision":{"claimedSize":5,"claimedDigests":{"sha1":"%s"}}}' \
                "$sep" "$name" "$type" "$sha"
            sep=","
        done
        printf ']\n'
    } > "$HOME/drive$dir/listing.json"
}

# whole_drive_index AGE_SECONDS: an index of the whole of /my-files,
# built AGE_SECONDS ago, as its record index.meta says; and the Drive
# as it is now: old-note.txt deleted from /my-files/drive since then,
# new-note.txt added there.
PHOTO_SHA=""
whole_drive_index() {
    drive_stub
    printf 'holiday photos\n' > "$BATS_TEST_TMPDIR/photos.txt"
    PHOTO_SHA="$(sha1sum "$BATS_TEST_TMPDIR/photos.txt" | cut -d' ' -f1)"
    mkdir -p "$STATE_DIR"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        /my-files/Pictures folder 0 2026-12-01T10:00:00Z '' '' \
        /my-files/Pictures/photos.txt file 10 2026-12-01T10:00:00Z 15 "$PHOTO_SHA" \
        /my-files/drive folder 0 2026-12-01T10:00:00Z '' '' \
        /my-files/drive/old-note.txt file 10 2026-12-01T10:00:00Z 5 \
        '1111111111111111111111111111111111111111' \
        /my-files/drive-old folder 0 2026-12-01T10:00:00Z '' '' \
        /my-files/drive-old/archive.txt file 10 2026-12-01T10:00:00Z 5 \
        '2222222222222222222222222222222222222222' \
        > "$STATE_DIR/index.tsv"
    printf 'built=%s\nroots=/my-files\nfolders=4\nentries=6\nfailed=0\n' \
        "$(( $(date +%s) - $1 ))" > "$STATE_DIR/index.meta"

    drive_folder /my-files Pictures:folder drive:folder drive-old:folder
    drive_folder /my-files/Pictures "photos.txt:file:$PHOTO_SHA"
    drive_folder /my-files/drive \
        'new-note.txt:file:3333333333333333333333333333333333333333'
    drive_folder /my-files/drive-old \
        'archive.txt:file:2222222222222222222222222222222222222222'
}

# find_out ARG...: runs the script, $output its stdout alone, its
# stderr kept in $BATS_TEST_TMPDIR/stderr.
find_out() {
    run bash -c '"$@" 2>"$BATS_TEST_TMPDIR/stderr"' _ "$FIND" "$@"
}

refresh_drive_folder() {
    run "$FIND" --refresh --path /my-files/drive
    [ "$status" -eq 0 ]
}

# Other folders kept.
# Given an index of the whole Drive,
# When I run --refresh --path /my-files/drive,
# Then a search for photos still lists /my-files/Pictures/photos.txt.
# Clauses:
#   - index of the whole Drive: whole_drive_index, roots=/my-files
#   - the refresh of that one folder: the run, status 0
#   - photos.txt still listed, and only it: stdout is that path exactly
#   - the search succeeds: status 0
# Cheapest wrong change: keeping the old index lines only when the
# refresh walked nothing; the walk here lists a file, so photos.txt is
# gone and stdout is empty.
@test "find partial refresh: other folders are kept in the index" {
    whole_drive_index 3600
    refresh_drive_folder

    find_out --paths photos

    [ "$output" = /my-files/Pictures/photos.txt ]
    [ "$status" -eq 0 ]
}

# Content kept.
# Given the same,
# When I run --have on the local copy of /my-files/Pictures/photos.txt,
# Then it is said to be on the Drive.
# Clauses:
#   - local copy: same content, so same sha1 as the indexed file
#   - said on the Drive: the verdict line "on Drive" with that file
#   - where: the Drive path listed under it
#   - status 0
# Cheapest wrong change: keeping the paths of other folders but not
# their sha1 column; the verdict reads ABSENT.
@test "find partial refresh: content of other folders is still found by --have" {
    whole_drive_index 3600
    refresh_drive_folder

    find_out --have "$BATS_TEST_TMPDIR/photos.txt"

    [ "$output" = "  on Drive   $BATS_TEST_TMPDIR/photos.txt
               /my-files/Pictures/photos.txt" ]
    [ "$status" -eq 0 ]
}

# Folder brought up to date (passes before the change and after).
# Given new-note.txt added to and old-note.txt deleted from
# /my-files/drive since the index was built,
# When I refresh that folder,
# Then a search finds the first and no longer the second.
# Clauses:
#   - added file found: stdout is /my-files/drive/new-note.txt, status 0
#   - deleted file gone: stdout empty, status 1
# Cheapest wrong change: appending the walk to the old index; the
# deleted file is still listed.
@test "find partial refresh: the refreshed folder is brought up to date" {
    whole_drive_index 3600
    refresh_drive_folder

    find_out --paths new-note
    [ "$output" = /my-files/drive/new-note.txt ]
    [ "$status" -eq 0 ]

    find_out --paths old-note
    [ -z "$output" ]
    [ "$status" -eq 1 ]
}

# Neighbour kept.
# Given a folder /my-files/drive-old,
# When I refresh /my-files/drive,
# Then the files of /my-files/drive-old are still found.
# Clauses:
#   - the neighbour shares the refreshed folder's name as a prefix
#   - its file still found: stdout is its path exactly, status 0
# Cheapest wrong change: dropping every old line starting with
# "/my-files/drive" without the slash; archive.txt is gone.
@test "find partial refresh: a neighbour folder with the same prefix is kept" {
    whole_drive_index 3600
    refresh_drive_folder

    find_out --paths archive

    [ "$output" = /my-files/drive-old/archive.txt ]
    [ "$status" -eq 0 ]
}

# Age not hidden.
# Given an index built 10 days ago (built= in index.meta),
# When I refresh one folder and search,
# Then the index is still said to be 10 days old.
# Clauses:
#   - built 10 days (and an hour) ago: whole_drive_index's record
#   - the refresh of one folder: status 0
#   - said 10 days old: the search's note on stderr says so
# Cheapest wrong change: writing built=now on a partial refresh; no
# age note is printed.
@test "find partial refresh: the index age is not reset by a one-folder refresh" {
    whole_drive_index $(( 10 * 86400 + 3600 ))
    refresh_drive_folder

    find_out --paths photos

    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" == *"10 days old"* ]]
}

# Whole refresh (as today).
# Given a file deleted from the Drive (old-note.txt),
# When I run --refresh with no path,
# Then no search finds it.
# Clauses:
#   - refresh with no path: status 0
#   - the deleted file not found: stdout empty, status 1
#   - the rest found: photos.txt listed
# Cheapest wrong change: merging a whole refresh with the old index;
# the deleted file is still listed.
@test "find partial refresh: a whole refresh forgets a deleted file" {
    whole_drive_index 3600

    run "$FIND" --refresh
    [ "$status" -eq 0 ]

    find_out --paths old-note
    [ -z "$output" ]
    [ "$status" -eq 1 ]

    find_out --paths photos
    [ "$output" = /my-files/Pictures/photos.txt ]
}
