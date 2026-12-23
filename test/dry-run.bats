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
