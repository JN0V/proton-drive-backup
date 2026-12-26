#!/usr/bin/env bats
# proton-drive-backup.sh on a folder holding tens of thousands of files.
#
# Every item of a destination used to go to the CLI in one call, and one
# folder of 30 000 files overflows the kernel's limit on a command line:
# the call never starts ("Argument list too long"). The file names here
# are long on purpose (about 220 bytes), so the 30 000 paths together
# weigh more than 6 MB, over the limit whatever the machine's stack size.
#
# Bats runs each test under set -e, and a line written `! cmd` never stops
# it: each check that a thing did not happen is written
# `if cmd; then false; fi`, which does fail.

load helper

UPLOAD_OPTS='--file-conflict-strategy create-new-revision --folder-conflict-strategy merge'

# setup_drive: a stand-in Drive that keeps the folders it is asked to
# create ($HOME/drive.tsv, path<TAB>uid), answers version, filesystem list,
# info, create-folder and upload, and records the arguments of each call
# in $HOME/proton-drive.calls, one line a call. Its upload calls are
# counted: when $HOME/fail-upload holds a number N, the Nth upload call
# alone fails (exit 1), the others succeed.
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
        if [ -f "$HOME/fail-upload" ] && [ "$n" = "$(cat "$HOME/fail-upload")" ]; then
            echo "Error: upload failed"
            exit 1
        fi ;;
esac
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
}

# many_files DIR COUNT: COUNT empty files directly in DIR, each with a long name.
many_files() {
    local dir="$1" count="$2" pad i
    pad="$(printf '%0200d' 0 | tr 0 x)"
    mkdir -p "$dir"
    for (( i = 1; i <= count; i++ )); do
        : > "$dir/scan-$i-$pad.jpg"
    done
}

# handed_paths SRCDIR DEST: every path under SRCDIR/ given to an upload
# call, one a line, sorted (a path given twice shows twice); and a line
# "WRONG DESTINATION: <call>" for each upload call not ending with DEST.
handed_paths() {
    awk -v src="$1/" -v dest="$2" '
        $1 == "filesystem" && $2 == "upload" {
            if ($NF != dest) print "WRONG DESTINATION: " substr($0, 1, 200)
            for (i = 3; i < NF; i++) if (index($i, src) == 1) print $i
        }' "$HOME/proton-drive.calls" | sort
}

# paths_per_call SRCDIR: for each upload call, in order, the number of
# its arguments that are paths under SRCDIR/, one a line.
paths_per_call() {
    awk -v src="$1/" '
        $1 == "filesystem" && $2 == "upload" {
            n = 0
            for (i = 3; i < NF; i++) if (index($i, src) == 1) n++
            print n
        }' "$HOME/proton-drive.calls"
}

# Large folder.
# Given a source folder holding 30 000 files directly,
# When I run proton-drive-backup.sh --yes,
# Then the exit status is 0, the log ends with SUCCESS, and each of the
#   30 000 files was handed to the CLI once, with the folder's destination.
# Clauses:
#   - 30 000 files directly in one folder: many_files "$SOURCE/Photos" 30000,
#     long names, so one call holding them all cannot start
#   - exit status 0: $status, the first check (today 1: the one call fails
#     on "Argument list too long")
#   - the log ends with SUCCESS: the last line of backup.log is the
#     SUCCESS line
#   - each file handed once: the paths of all upload calls, sorted, are
#     exactly the folder's files, sorted (a file missing or sent twice
#     shows in the diff)
#   - with the folder's destination: every upload call ends with
#     /my-files/drive/Photos
#   - in calls of 200 (the Scope's decision): exactly 150 upload calls,
#     none holding more than 200 paths
# Cheapest wrong change: sending only the first 200 files, or skipping
# the folder when too large; the diff of the paths fails it. Batches of
# 100: the count of calls fails it.
@test "large folder: 30 000 files in one folder are all sent to its destination, exit 0, SUCCESS" {
    setup_drive
    mappings 'Photos -> /my-files/drive/Photos'
    many_files "$SOURCE/Photos" 30000

    backup --yes

    [ "$status" -eq 0 ]
    tail -n 1 "$STATE_DIR/backup.log" | grep -q ' SUCCESS: '
    find "$SOURCE/Photos" -mindepth 1 -maxdepth 1 -type f | sort > "$BATS_TEST_TMPDIR/expected"
    [ "$(wc -l < "$BATS_TEST_TMPDIR/expected")" -eq 30000 ]
    handed_paths "$SOURCE/Photos" /my-files/drive/Photos > "$BATS_TEST_TMPDIR/handed"
    diff "$BATS_TEST_TMPDIR/expected" "$BATS_TEST_TMPDIR/handed"
    paths_per_call "$SOURCE/Photos" > "$BATS_TEST_TMPDIR/counts"
    [ "$(wc -l < "$BATS_TEST_TMPDIR/counts")" -eq 150 ]
    if awk '$1 > 200 { found = 1 } END { exit !found }' "$BATS_TEST_TMPDIR/counts"; then false; fi
}

# Loose files.
# Given 30 000 files at the source root and a "." rule,
# When I run proton-drive-backup.sh --yes,
# Then the exit status is 0, the log ends with SUCCESS, and each of the
#   30 000 files was handed to the CLI once, with the rule's destination.
# Clauses:
#   - 30 000 files at the root, a "." rule: many_files "$SOURCE" 30000,
#     mapping ". -> /my-files/drive/Loose", no folder at the root
#   - exit status 0: $status, the first check
#   - the log ends with SUCCESS: the last line of backup.log
#   - each file handed once, with the destination: the sorted paths of all
#     upload calls are exactly the root's files; each call ends with
#     /my-files/drive/Loose
# Cheapest wrong change: batching folders but not the root files; the
# status fails it.
@test "loose files: 30 000 files at the source root are all sent to the '.' destination, exit 0, SUCCESS" {
    setup_drive
    mappings '. -> /my-files/drive/Loose'
    many_files "$SOURCE" 30000

    backup --yes

    [ "$status" -eq 0 ]
    tail -n 1 "$STATE_DIR/backup.log" | grep -q ' SUCCESS: '
    find "$SOURCE" -mindepth 1 -maxdepth 1 -type f | sort > "$BATS_TEST_TMPDIR/expected"
    [ "$(wc -l < "$BATS_TEST_TMPDIR/expected")" -eq 30000 ]
    handed_paths "$SOURCE" /my-files/drive/Loose > "$BATS_TEST_TMPDIR/handed"
    diff "$BATS_TEST_TMPDIR/expected" "$BATS_TEST_TMPDIR/handed"
}

# Small folder as today (kept as today).
# Given a folder holding 3 files,
# When I run proton-drive-backup.sh --yes,
# Then the CLI is called once for it, with the 3 files and the destination.
# Clauses:
#   - 3 files: a.txt, b.txt, c.txt in Photos
#   - called once: exactly one upload line in the calls
#   - with the 3 files and the destination: that line, whole, is today's
#     options, the three paths, then /my-files/drive/Photos
# Cheapest wrong change: one call per file; the count fails it.
@test "small folder: 3 files go in one upload call with the destination, as today" {
    setup_drive
    mappings 'Photos -> /my-files/drive/Photos'
    mkdir -p "$SOURCE/Photos"
    for f in a b c; do echo data > "$SOURCE/Photos/$f.txt"; done

    backup --yes

    [ "$(grep -c '^filesystem upload ' "$HOME/proton-drive.calls")" -eq 1 ]
    grep -qFx "filesystem upload $UPLOAD_OPTS $SOURCE/Photos/a.txt $SOURCE/Photos/b.txt $SOURCE/Photos/c.txt /my-files/drive/Photos" \
        "$HOME/proton-drive.calls"
    [ "$status" -eq 0 ]
}

# One call fails.
# Given a folder of 450 files and a CLI that fails on its second upload
#   call only,
# When I run proton-drive-backup.sh --yes,
# Then the third call is still made, the destination counts as one failed
#   destination, and the exit status is 1.
# Clauses:
#   - 450 files, in calls of 200 (the Scope's decision): exactly three
#     upload calls, holding 200, 200 and 50 paths under Photos/
#   - the second upload call alone fails: $HOME/fail-upload holds 2
#   - the third call still made: a third upload call, ending with the
#     destination, holding the last 50 files (not a retry of the failed
#     batch: every file is handed exactly once over the three calls)
#   - one failed destination: the log's outcome line says 0 succeeded,
#     1 failed (not 2 succeeded, nor 1 of each)
#   - exit status 1: $status
# Cheapest wrong change: stopping the folder at the failed call; the third
# call is then missing. Batches of 150: the per-call counts fail it.
# Counting each call: the outcome line fails it.
@test "one call fails: the next call is still made, the folder is one failed destination, exit 1" {
    setup_drive
    mappings 'Photos -> /my-files/drive/Photos'
    mkdir -p "$SOURCE/Photos"
    for (( i = 1; i <= 450; i++ )); do : > "$SOURCE/Photos/file-$i.jpg"; done
    echo 2 > "$HOME/fail-upload"

    backup --yes

    [ "$(paths_per_call "$SOURCE/Photos" | tr '\n' ' ')" = "200 200 50 " ]
    grep '^filesystem upload ' "$HOME/proton-drive.calls" | sed -n 3p > "$BATS_TEST_TMPDIR/third"
    grep -q ' /my-files/drive/Photos$' "$BATS_TEST_TMPDIR/third"
    find "$SOURCE/Photos" -mindepth 1 -maxdepth 1 -type f | sort > "$BATS_TEST_TMPDIR/expected"
    handed_paths "$SOURCE/Photos" /my-files/drive/Photos > "$BATS_TEST_TMPDIR/handed"
    diff "$BATS_TEST_TMPDIR/expected" "$BATS_TEST_TMPDIR/handed"
    grep -q 'PARTIAL FAILURE: 0 succeeded, 1 failed' "$STATE_DIR/backup.log"
    [ "$status" -eq 1 ]
}
