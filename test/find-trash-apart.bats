#!/usr/bin/env bats
# proton-drive-find.sh: once /trash has been walked into the index with
# --refresh --path /trash, what sits in the trash counts only when the
# trash is asked for, and does not hold the age of the rest.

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
# NAME:TYPE[:SHA1], TYPE file or folder. No ENTRY: an empty folder.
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

# trash_indexed AGE_SECONDS: an index of /my-files built AGE_SECONDS
# ago, as its record index.meta says, holding
# /my-files/drive/invoice-2026.pdf and /my-files/drive/report.pdf; then
# the trash walked into it with --refresh --path /trash. The trash holds
# old-invoice.pdf (the only Drive copy of the local old-invoice.pdf) and
# report-old.pdf (same content as /my-files/drive/report.pdf).
# Every root of --all is listable by the stub.
INVOICE_SHA=""
REPORT_SHA=""
trash_indexed() {
    drive_stub
    printf 'old invoice\n' > "$BATS_TEST_TMPDIR/old-invoice.pdf"
    printf 'quarterly report\n' > "$BATS_TEST_TMPDIR/report.pdf"
    INVOICE_SHA="$(sha1sum "$BATS_TEST_TMPDIR/old-invoice.pdf" | cut -d' ' -f1)"
    REPORT_SHA="$(sha1sum "$BATS_TEST_TMPDIR/report.pdf" | cut -d' ' -f1)"
    mkdir -p "$STATE_DIR"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        /my-files/drive folder 0 2026-12-01T10:00:00Z '' '' \
        /my-files/drive/invoice-2026.pdf file 10 2026-12-01T10:00:00Z 5 \
        '3333333333333333333333333333333333333333' \
        /my-files/drive/report.pdf file 10 2026-12-01T10:00:00Z 5 "$REPORT_SHA" \
        > "$STATE_DIR/index.tsv"
    printf 'built=%s\nroots=/my-files\nfolders=2\nentries=3\nfailed=0\n' \
        "$(( $(date +%s) - $1 ))" > "$STATE_DIR/index.meta"

    drive_folder /my-files drive:folder
    drive_folder /my-files/drive \
        'invoice-2026.pdf:file:3333333333333333333333333333333333333333' \
        "report.pdf:file:$REPORT_SHA"
    drive_folder /shared-by-me
    drive_folder /shared-with-me
    drive_folder /devices
    drive_folder /trash \
        "old-invoice.pdf:file:$INVOICE_SHA" \
        "report-old.pdf:file:$REPORT_SHA"

    run "$FIND" --refresh --path /trash
    [ "$status" -eq 0 ]
}

# find_out ARG...: runs the script, $output its stdout alone, its
# stderr kept in $BATS_TEST_TMPDIR/stderr.
find_out() {
    run bash -c '"$@" 2>"$BATS_TEST_TMPDIR/stderr"' _ "$FIND" "$@"
}

# By content.
# Given an index in which the trash was refreshed,
# When I run --have on a local file whose only copy on the Drive is in
# the trash,
# Then it is not said to be on the Drive, and the exit status is 1.
# Clauses:
#   - the trash refreshed into the index: trash_indexed runs
#     --refresh --path /trash, status 0
#   - only copy in the trash: old-invoice.pdf's sha1 is in /trash alone
#   - not said on the Drive: no "on Drive" verdict in stdout
#   - a verdict for that file is still given: its path is in stdout
#   - exit status 1
# Cheapest wrong change: none short of leaving trash lines out of the
# lookup; today the trash line answers "on Drive" with status 0.
@test "find trash apart: --have does not count a copy that is only in the trash" {
    trash_indexed 3600

    find_out --have "$BATS_TEST_TMPDIR/old-invoice.pdf"

    [[ "$output" != *"on Drive"* ]]
    [[ "$output" == *"$BATS_TEST_TMPDIR/old-invoice.pdf"* ]]
    [ "$status" -eq 1 ]
}

# By name.
# Given the same,
# When I search invoice without --path,
# Then /trash/old-invoice.pdf is not listed.
# Clauses:
#   - the trash refreshed into the index: trash_indexed
#   - the plain search, no --path and no --paths: `invoice`
#   - trash file not listed: no stdout line ends with its path
#   - the active invoice still listed: a stdout line ends with
#     /my-files/drive/invoice-2026.pdf
#   - status 0 (a match was found)
# Cheapest wrong change: skipping trash lines only under --paths; the
# plain search here still lists it, and the first check fails.
@test "find trash apart: a search without --path does not list the trash" {
    trash_indexed 3600

    find_out invoice

    ! printf '%s\n' "$output" | grep -q ' /trash/old-invoice\.pdf$'
    printf '%s\n' "$output" | grep -q ' /my-files/drive/invoice-2026\.pdf$'
    [ "$status" -eq 0 ]
}

# Asked for (as today).
# Given the same,
# When I search invoice with --path /trash,
# Then /trash/old-invoice.pdf is listed.
# Clauses:
#   - the trash refreshed into the index: trash_indexed
#   - search restricted to /trash: --path /trash
#   - the trashed file listed, and only it: stdout exactly its path
#   - status 0
# Cheapest wrong change: dropping trash lines from the index altogether
# at refresh; this search then finds nothing.
@test "find trash apart: a search with --path /trash lists the trash" {
    trash_indexed 3600

    find_out --paths --path /trash invoice

    [ "$output" = /trash/old-invoice.pdf ]
    [ "$status" -eq 0 ]
}

# Active copy.
# Given a file present both in /my-files/drive and in the trash,
# When I run --have on its local copy,
# Then it is said to be on the Drive, in /my-files/drive.
# Clauses:
#   - present in both: report.pdf's sha1 in /my-files/drive/report.pdf
#     and /trash/report-old.pdf
#   - said on the Drive: the first stdout line is its "on Drive" verdict
#   - in /my-files/drive: the hit line for /my-files/drive/report.pdf
#   - status 0
# Whether the trash copy is also named is left open.
# Cheapest wrong change: answering ABSENT for any file with a trash
# copy; the verdict line fails.
@test "find trash apart: --have finds a file with an active copy and a trashed one" {
    trash_indexed 3600

    find_out --have "$BATS_TEST_TMPDIR/report.pdf"

    [ "${lines[0]}" = "  on Drive   $BATS_TEST_TMPDIR/report.pdf" ]
    printf '%s\n' "$output" | grep -qxF '               /my-files/drive/report.pdf'
    [ "$status" -eq 0 ]
}

# Age.
# Given an index built 10 days ago in which the trash was refreshed,
# When I run --refresh --all and search,
# Then the index is not said to be old.
# Clauses:
#   - built 10 days (and an hour) ago: trash_indexed's record
#   - the trash refreshed: --refresh --path /trash, status 0
#   - --refresh --all: status 0
#   - the whole refresh resets the index's age: built= in index.meta
#     is no earlier than the moment before --refresh --all ran
#   - not said old: no "days old" on stderr
#   - the search still reports the index's date: "index from" on stderr
# Cheapest wrong change: raising the staleness limit above 10 days;
# built= stays 10 days back and the record check fails.
@test "find trash apart: a whole refresh is not kept old by the trash" {
    trash_indexed $(( 10 * 86400 + 3600 ))

    local started
    started="$(date +%s)"
    run "$FIND" --refresh --all
    [ "$status" -eq 0 ]

    local built
    built="$(sed -n 's/^built=//p' "$STATE_DIR/index.meta")"
    [[ "$built" =~ ^[0-9]+$ ]]
    [ "$built" -ge "$started" ]

    find_out --paths invoice

    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" != *"days old"* ]]
    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" == *"index from "* ]]
}
