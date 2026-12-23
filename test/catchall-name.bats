#!/usr/bin/env bats
# The catch-all's %name% takes the folder name literally, whatever it holds.

load helper

@test "catch-all: a backslash and an & in the name are kept as they are" {
    mappings '* -> /my-files/drive/%name%'
    source_folder 'A\&B & C'

    backup --dry-run

    [[ "$output" == *' 1. A\&B & C → /my-files/drive/A\&B & C'$'\n'* ]]
    [ "$status" -eq 0 ]
}

@test "catch-all: every %name% in the rule is filled with the name" {
    mappings '* -> /my-files/%name%/drive/%name%'
    source_folder 'Tom & Jerry'

    backup --dry-run --only 'Tom & Jerry'

    [[ "$output" == *" 1. Tom & Jerry → /my-files/Tom & Jerry/drive/Tom & Jerry"$'\n'* ]]
    [[ "$output" != *"%name%"* ]]
    [ "$status" -eq 0 ]
}
