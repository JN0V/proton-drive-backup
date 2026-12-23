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
