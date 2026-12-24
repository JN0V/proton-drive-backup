#!/usr/bin/env bats
# proton-drive-find.sh: a folder the last refresh could not list is said
# to be missing from the index at each search, until a refresh lists it.

load helper

FIND="$REPO/bin/proton-drive-find.sh"

# drive_stub: replaces the helper's stub of proton-drive with one that
# answers `filesystem list -j DIR` from $HOME/drive/DIR/listing.json,
# and fails for a folder holding a file named .fail (or no listing).
# Any other call (the session check) answers 0.
drive_stub() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/proton-drive.calls"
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

# drive_folder DIR ENTRY...: what the Drive lists in DIR, each ENTRY
# NAME:TYPE[:SHA1], TYPE file or folder. With no ENTRY, DIR lists [].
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

# small_drive FAIL: a Drive of /my-files holding Pictures/photo.jpg,
# drive/note.txt and an empty folder Empty, listed fine; a local copy
# of photo.jpg in $BATS_TEST_TMPDIR; and, when FAIL is 1,
# /my-files/Pictures cannot be listed. Then a whole refresh is run,
# with no index before it.
small_drive() {
    drive_stub
    printf 'holiday photo\n' > "$BATS_TEST_TMPDIR/photo.jpg"
    local sha
    sha="$(sha1sum "$BATS_TEST_TMPDIR/photo.jpg" | cut -d' ' -f1)"
    drive_folder /my-files Pictures:folder drive:folder Empty:folder
    drive_folder /my-files/Pictures "photo.jpg:file:$sha"
    drive_folder /my-files/drive \
        'note.txt:file:3333333333333333333333333333333333333333'
    drive_folder /my-files/Empty
    [ "$1" -eq 1 ] && touch "$HOME/drive/my-files/Pictures/.fail"
    run "$FIND" --refresh
}

# find_out ARG...: runs the script, $output its stdout alone, its
# stderr kept in $BATS_TEST_TMPDIR/stderr.
find_out() {
    run bash -c '"$@" 2>"$BATS_TEST_TMPDIR/stderr"' _ "$FIND" "$@"
}

# says_pictures_missing TEXT: TEXT names /my-files/Pictures and says it
# is missing.
says_pictures_missing() {
    [[ "$1" == *"/my-files/Pictures"* ]] &&
        printf '%s' "$1" | grep -qi 'missing'
}

# Search.
# Given a refresh that could not list /my-files/Pictures,
# When I search photo.jpg,
# Then the answer says that /my-files/Pictures is missing from the index.
# Clauses:
#   - the refresh failed on Pictures alone: small_drive 1, the .fail
#     marker; /my-files/drive was listed
#   - the answer is on stderr: read from the stderr file
#   - which folder: /my-files/Pictures named there
#   - what about it: said missing
#   - not another one: /my-files/drive, which was listed, not named
# Cheapest wrong change: printing the count of failed folders from
# index.meta with no name; /my-files/Pictures is not named.
@test "find missing folder: a search names the folder the refresh could not list" {
    small_drive 1

    find_out photo.jpg

    says_pictures_missing "$(cat "$BATS_TEST_TMPDIR/stderr")"
    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" != *"/my-files/drive"* ]]
}

# By content.
# Given the same,
# When I run --have on a local copy of photo.jpg,
# Then the answer says /my-files/Pictures is missing, and the exit
# status is 1.
# Clauses:
#   - local copy: same content as the Drive's photo.jpg, never indexed
#   - the answer says Pictures is missing: stdout and stderr together
#     (the verdicts are on stdout, the notes on stderr)
#   - exit status 1
# Cheapest wrong change: the note added to the name search only; the
# --have path exits before it and the answer is a bare ABSENT.
@test "find missing folder: --have names the folder the refresh could not list" {
    small_drive 1

    run "$FIND" --have "$BATS_TEST_TMPDIR/photo.jpg"

    says_pictures_missing "$output"
    [ "$status" -eq 1 ]
}

# Another folder refreshed.
# Given the same,
# When I refresh /my-files/drive alone and search photo.jpg,
# Then the answer still says that /my-files/Pictures is missing.
# Clauses:
#   - the failed refresh first: small_drive 1
#   - the refresh of another folder, which lists all it walks: status 0
#   - Pictures still said missing on the search's stderr
# Cheapest wrong change: keeping the missing folders in index.meta and
# rewriting them from the last walk alone; the walk of /my-files/drive
# failed nowhere, so Pictures is forgotten.
@test "find missing folder: refreshing another folder keeps it said missing" {
    small_drive 1

    run "$FIND" --refresh --path /my-files/drive
    [ "$status" -eq 0 ]

    find_out photo.jpg

    says_pictures_missing "$(cat "$BATS_TEST_TMPDIR/stderr")"
}

# Folder listed again.
# Given the same,
# When I refresh /my-files/Pictures alone and search photo.jpg,
# Then the file is found, and no folder is said to be missing.
# Clauses:
#   - the failed refresh first: small_drive 1
#   - Pictures listable again: the .fail marker removed; refresh status 0
#   - the file found, in a plain search as the scenario runs it: its
#     result line on stdout as render writes it, status 0
#   - nothing said missing: no "missing" on the plain search's stderr
#   - and with --paths too: stdout is its path exactly
# Cheapest wrong change: a missing list only ever added to; Pictures is
# still said missing once listed. The plain search (not --paths) is
# what shows it, as the note may be left out under --paths.
@test "find missing folder: a refresh that lists the folder clears it" {
    small_drive 1
    rm -f "$HOME/drive/my-files/Pictures/.fail"

    run "$FIND" --refresh --path /my-files/Pictures
    [ "$status" -eq 0 ]

    find_out photo.jpg

    [ "$output" = "$(printf '  %s  %8s  %s  %s' f 5 2026-12-01 /my-files/Pictures/photo.jpg)" ]
    [ "$status" -eq 0 ]
    ! grep -qi 'missing' "$BATS_TEST_TMPDIR/stderr"

    find_out --paths photo.jpg

    [ "$output" = /my-files/Pictures/photo.jpg ]
    [ "$status" -eq 0 ]
    ! grep -qi 'missing' "$BATS_TEST_TMPDIR/stderr"
}

# Nothing missing (as today).
# Given a refresh that listed every folder,
# When I search,
# Then the answer is as today.
# Clauses:
#   - every folder listed: small_drive 0, refresh status 0; among them
#     /my-files/Empty, listed fine but holding nothing, so an empty
#     folder is not taken for one the refresh could not list
#   - a found file: its result line on stdout, as render writes it,
#     "1 result(s)." on stderr, status 0, nothing said missing
#   - a name not on the Drive: "No match." on stderr, status 1,
#     nothing said missing
# Cheapest wrong changes: a missing note printed whenever index.meta
# holds a failed= line, even failed=0; or any folder with nothing
# under it in the index said missing (Empty would be named).
@test "find missing folder: with every folder listed, the answer is as today" {
    small_drive 0
    [ "$status" -eq 0 ]

    find_out photo.jpg
    [ "$output" = "$(printf '  %s  %8s  %s  %s' f 5 2026-12-01 /my-files/Pictures/photo.jpg)" ]
    [ "$status" -eq 0 ]
    grep -qF '1 result(s).' "$BATS_TEST_TMPDIR/stderr"
    ! grep -qi 'missing' "$BATS_TEST_TMPDIR/stderr"

    find_out nothing-such
    [ -z "$output" ]
    [ "$status" -eq 1 ]
    grep -qF 'No match.' "$BATS_TEST_TMPDIR/stderr"
    ! grep -qi 'missing' "$BATS_TEST_TMPDIR/stderr"
}
