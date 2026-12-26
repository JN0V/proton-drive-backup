#!/usr/bin/env bats
# proton-drive-find.sh --have: the answer says how old the index is,
# on the error output, before the verdict. The verdict itself, on the
# standard output, and the exit status stay as they are.

load helper

FIND="$REPO/bin/proton-drive-find.sh"

# have_indexed AGE_SECONDS: an index of /my-files built AGE_SECONDS ago,
# as its record index.meta says, holding /my-files/docs/kept.pdf with
# the digest of the local file $BATS_TEST_TMPDIR/kept.pdf. The local
# file $BATS_TEST_TMPDIR/gone.pdf has a digest the index does not hold.
# BUILT is the build time written; BUILT_DATE is how the script writes it.
BUILT=""
BUILT_DATE=""
have_indexed() {
    printf 'kept on the drive\n' > "$BATS_TEST_TMPDIR/kept.pdf"
    printf 'never uploaded\n' > "$BATS_TEST_TMPDIR/gone.pdf"
    local sha
    sha="$(sha1sum "$BATS_TEST_TMPDIR/kept.pdf" | cut -d' ' -f1)"
    mkdir -p "$STATE_DIR"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        /my-files/docs folder 0 2026-09-01T10:00:00Z '' '' \
        /my-files/docs/kept.pdf file 10 2026-09-01T10:00:00Z 18 "$sha" \
        > "$STATE_DIR/index.tsv"
    BUILT="$(( $(date +%s) - $1 ))"
    BUILT_DATE="$(date -d "@$BUILT" '+%Y-%m-%d %H:%M')"
    printf 'built=%s\nroots=/my-files\nfolders=2\nentries=2\nfailed=0\n' \
        "$BUILT" > "$STATE_DIR/index.meta"
}

# find_out ARG...: runs the script, $output its stdout alone, its
# stderr kept in $BATS_TEST_TMPDIR/stderr.
find_out() {
    run bash -c '"$@" 2>"$BATS_TEST_TMPDIR/stderr"' _ "$FIND" "$@"
}

OLD=$(( 90 * 86400 + 600 ))
RECENT=3600

# Old index.
# Given an index built 90 days ago that holds a local file's digest,
# When I run --have on that file,
# Then the error output carries
# "index from <date> — 90 days old, consider --refresh", before the verdict.
# Clauses:
#   - built 90 days ago: built= in index.meta 90 days (and 10 min) back
#   - holds the local file's digest: kept.pdf's sha1 in the index
#   - the age line with its date and age: stderr holds the exact text
#     with the date the record gives and "90 days old"
#   - before the verdict: in a run with both streams together, the age
#     line comes before the "on Drive" line
# Cheapest wrong change: printing the age line after the verdicts;
# the order check fails.
@test "find have index age: an old index is said old, before the verdict" {
    have_indexed "$OLD"

    find_out --have "$BATS_TEST_TMPDIR/kept.pdf"

    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" == *"index from $BUILT_DATE — 90 days old, consider --refresh"* ]]

    run bash -c '"$@" 2>&1' _ "$FIND" --have "$BATS_TEST_TMPDIR/kept.pdf"
    local age_at verdict_at
    age_at="$(printf '%s\n' "$output" | grep -nF "index from $BUILT_DATE — 90 days old" | head -n1 | cut -d: -f1)"
    verdict_at="$(printf '%s\n' "$output" | grep -nF "on Drive   $BATS_TEST_TMPDIR/kept.pdf" | head -n1 | cut -d: -f1)"
    [ -n "$age_at" ]
    [ -n "$verdict_at" ]
    [ "$age_at" -lt "$verdict_at" ]
}

# Recent index.
# Given the same index built one hour ago,
# When I run --have,
# Then the error output carries "index from <date>" with no mention of
# its age in days.
# Clauses:
#   - built one hour ago: built= in index.meta 3600 s back
#   - the date: stderr holds "index from <the record's date>"
#   - no age in days: stderr holds no "days"
# Cheapest wrong change: always printing the age in days; the last
# check fails.
@test "find have index age: a recent index gives its date without an age" {
    have_indexed "$RECENT"

    find_out --have "$BATS_TEST_TMPDIR/kept.pdf"

    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" == *"index from $BUILT_DATE"* ]]
    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" != *"days"* ]]
}

# Verdict as today (a guard: passes today and must keep passing).
# Given either index,
# When I run --have,
# Then the standard output holds the verdict lines alone and the exit
# status is 0.
# Clauses:
#   - either index: run on the old one, then on the recent one
#   - verdict lines alone: stdout is exactly the "on Drive" line and
#     the hit line, no age line
#   - exit status 0, for both
# Cheapest wrong change: printing the age line on stdout, or failing
# on an old index; the stdout or status check fails.
@test "find have index age: the verdict stays alone on stdout, status 0" {
    local expected
    expected="  on Drive   $BATS_TEST_TMPDIR/kept.pdf"$'\n'"               /my-files/docs/kept.pdf"

    have_indexed "$OLD"
    find_out --have "$BATS_TEST_TMPDIR/kept.pdf"
    [ "$output" = "$expected" ]
    [ "$status" -eq 0 ]

    have_indexed "$RECENT"
    find_out --have "$BATS_TEST_TMPDIR/kept.pdf"
    [ "$output" = "$expected" ]
    [ "$status" -eq 0 ]
}

# Absent file.
# Given the old index and a local file it does not hold,
# When I run --have,
# Then the age line is printed too, the verdict is ABSENT and the exit
# status is 1.
# Clauses:
#   - old index: built 90 days (and 10 min) back
#   - a file it does not hold: gone.pdf's sha1 is not in the index
#   - the age line: stderr holds it with its date and "90 days old"
#   - ABSENT verdict: stdout is exactly the ABSENT line for gone.pdf
#   - exit status 1
# Cheapest wrong change: printing the age only when a file is found;
# the age check fails.
@test "find have index age: an absent file gets the age line too" {
    have_indexed "$OLD"

    find_out --have "$BATS_TEST_TMPDIR/gone.pdf"

    [[ "$(cat "$BATS_TEST_TMPDIR/stderr")" == *"index from $BUILT_DATE — 90 days old, consider --refresh"* ]]
    [ "$output" = "  ABSENT     $BATS_TEST_TMPDIR/gone.pdf" ]
    [ "$status" -eq 1 ]
}
