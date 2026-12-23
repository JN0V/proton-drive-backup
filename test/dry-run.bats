#!/usr/bin/env bats
# The plan printed by proton-drive-backup.sh --dry-run.

load helper

@test "dry run: an explicit mapping wins over the catch-all" {
    mappings 'photos -> /my-files/Family pictures' \
             '*      -> /my-files/drive/%name%'
    source_folder photos
    source_folder notes

    backup --dry-run

    [ "$status" -eq 0 ]
    [[ "$output" == *" 1. notes → /my-files/drive/notes"* ]]
    [[ "$output" == *" 2. photos → /my-files/Family pictures"* ]]
    [[ "$output" == *"2 destination(s)."* ]]
}

@test "dry run: loose files go to the '.' rule, an unmapped folder is listed as skipped" {
    mappings '. -> /my-files/drive'
    source_folder notes
    echo data > "$SOURCE/todo.txt"

    backup --dry-run

    [ "$status" -eq 0 ]
    [[ "$output" == *"1 root file(s) → /my-files/drive"* ]]
    [[ "$output" == *"• notes (no mapping)"* ]]
}

@test "dry run: nothing is transferred and the CLI is not called" {
    mappings '* -> /my-files/drive/%name%'
    source_folder notes

    backup --dry-run

    [ "$status" -eq 0 ]
    [ ! -e "$HOME/proton-drive.calls" ]
    grep -q 'DRY RUN: plan printed, nothing transferred.' "$STATE_DIR/backup.log"
}

# No final newline.
# Given mappings.conf holding a catch-all, then as its last line
#   `photos -> /my-files/Family pictures` with no newline after it,
# When I run proton-drive-backup.sh --dry-run,
# Then the plan shows `photos → /my-files/Family pictures`.
# Clauses:
#   - the last line has no newline: written with printf '%s', no '\n' at the end
#   - photos goes to its own mapping: the plan line " 1. photos → /my-files/Family pictures"
#   - not to the catch-all: no "photos → /my-files/drive/photos" in the plan
# Cheapest wrong change: none that keeps the catch-all line and drops the
# last one turns this green; the plan line is checked whole.
@test "dry run: the last mapping is read when mappings.conf has no final newline" {
    printf '%s\n%s' '* -> /my-files/drive/%name%' \
                    'photos -> /my-files/Family pictures' > "$CONF_DIR/mappings.conf"
    source_folder photos

    backup --dry-run

    [[ "$output" == *" 1. photos → /my-files/Family pictures"* ]]
    [[ "$output" != *"photos → /my-files/drive/photos"* ]]
    [[ "$output" == *"1 destination(s)."* ]]
    [ "$status" -eq 0 ]
}

# Final newline (kept as today).
# Given the same mappings.conf, ending with a newline,
# When I run --dry-run,
# Then the plan is the same: `photos → /my-files/Family pictures`.
# Clauses:
#   - the file ends with a newline: written by the helper, one '\n' a line
#   - photos goes to its own mapping: the plan line " 1. photos → /my-files/Family pictures"
#   - not to the catch-all: no "photos → /my-files/drive/photos"
# Cheapest wrong change: a fix that reads a line twice or drops the
# newline-ended last line; both fail the plan line or the count.
@test "dry run: the last mapping is read when mappings.conf ends with a newline" {
    mappings '* -> /my-files/drive/%name%' \
             'photos -> /my-files/Family pictures'
    source_folder photos

    backup --dry-run

    [[ "$output" == *" 1. photos → /my-files/Family pictures"* ]]
    [[ "$output" != *"photos → /my-files/drive/photos"* ]]
    [[ "$output" == *"1 destination(s)."* ]]
    [ "$status" -eq 0 ]
}

# Without a catch-all.
# Given mappings.conf holding only `photos -> /my-files/Family pictures`,
#   with no newline,
# When I run --dry-run,
# Then photos is planned and not listed under Skipped.
# Clauses:
#   - only that one line, no newline: printf '%s', nothing else in the file
#   - photos is planned: the plan line " 1. photos → /my-files/Family pictures"
#   - not skipped: no "photos (no mapping)" and no "Skipped:" block
# Cheapest wrong change: listing photos in the plan while still reporting
# it skipped; the Skipped checks fail it.
@test "dry run: a single mapping with no final newline is planned, not skipped" {
    printf '%s' 'photos -> /my-files/Family pictures' > "$CONF_DIR/mappings.conf"
    source_folder photos

    backup --dry-run

    [[ "$output" == *" 1. photos → /my-files/Family pictures"* ]]
    [[ "$output" != *"photos (no mapping)"* ]]
    [[ "$output" != *"Skipped:"* ]]
    [[ "$output" == *"1 destination(s)."* ]]
    [ "$status" -eq 0 ]
}

# Ampersand, whole run.
# Given mappings.conf with only `* -> /my-files/drive/%name%` and a source
#   folder `Tom & Jerry`,
# When I run proton-drive-backup.sh --dry-run,
# Then the plan reads `Tom & Jerry → /my-files/drive/Tom & Jerry`.
# Clauses:
#   - only the catch-all rule: the helper writes that one line
#   - a folder named with '&': source_folder 'Tom & Jerry'
#   - the '&' is kept in the remote path, not turned into %name%: the whole
#     plan line " 1. Tom & Jerry → /my-files/drive/Tom & Jerry"
#   - no "%name%" left anywhere in the plan
# Cheapest wrong change: dropping the '&' or the name from the path; the
# whole plan line fails it.
@test "dry run: a folder name holding & keeps it in the catch-all destination" {
    mappings '* -> /my-files/drive/%name%'
    source_folder 'Tom & Jerry'

    backup --dry-run

    [[ "$output" == *" 1. Tom & Jerry → /my-files/drive/Tom & Jerry"$'\n'* ]]
    [[ "$output" != *"%name%"* ]]
    [[ "$output" == *"1 destination(s)."* ]]
    [ "$status" -eq 0 ]
}

# Ampersand, one folder.
# Given the same mappings.conf and folder `Tom & Jerry`,
# When I run proton-drive-backup.sh --dry-run --only "Tom & Jerry",
# Then the plan reads `Tom & Jerry → /my-files/drive/Tom & Jerry`.
# Clauses:
#   - only the catch-all rule, a folder with '&': as above
#   - --only names that folder: passed as one argument
#   - its destination keeps the '&': the whole plan line
#     " 1. Tom & Jerry → /my-files/drive/Tom & Jerry"
#   - no "%name%" left in the plan
# Cheapest wrong change: fixing only the whole-run substitution; this
# path has its own and still fails.
@test "dry run: --only on a folder name holding & keeps it in the catch-all destination" {
    mappings '* -> /my-files/drive/%name%'
    source_folder 'Tom & Jerry'

    backup --dry-run --only 'Tom & Jerry'

    [[ "$output" == *" 1. Tom & Jerry → /my-files/drive/Tom & Jerry"$'\n'* ]]
    [[ "$output" != *"%name%"* ]]
    [[ "$output" == *"1 destination(s)."* ]]
    [ "$status" -eq 0 ]
}

# Other names unchanged (kept as today).
# Given mappings.conf with only `* -> /my-files/drive/%name%` and a folder
#   `photos`,
# When I run --dry-run,
# Then it still reads `photos → /my-files/drive/photos`.
# Clauses:
#   - only the catch-all rule: the helper writes that one line
#   - photos's destination is the rule with its name put in: the whole
#     plan line " 1. photos → /my-files/drive/photos"
# Cheapest wrong change: a fix that escapes or quotes every name; the
# plan line fails it.
@test "dry run: a plain folder name still fills the catch-all destination" {
    mappings '* -> /my-files/drive/%name%'
    source_folder photos

    backup --dry-run

    [[ "$output" == *" 1. photos → /my-files/drive/photos"$'\n'* ]]
    [[ "$output" == *"1 destination(s)."* ]]
    [ "$status" -eq 0 ]
}
