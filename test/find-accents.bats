#!/usr/bin/env bats
# proton-drive-find.sh, searching the index for a name that holds an
# accented capital letter, whichever awk the machine has.

load helper

ACCENTED_PATH='/my-files/Été 2024/plage.jpg'

# The index the scenarios share: one folder and one file inside it,
# written where the script reads it, under the throwaway HOME.
accented_index() {
    mkdir -p "$STATE_DIR"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        '/my-files/Été 2024' folder 0 '2024-07-01T10:00:00Z' '' '' \
        "$ACCENTED_PATH" file 2048 '2024-07-01T10:00:00Z' 1024 \
        'a94a8fe5ccb19ba61c4c0873d391e987982fbbd3' > "$STATE_DIR/index.tsv"
}

# A UTF-8 locale, and mawk first on PATH as `awk`: the awk the search
# failed with. The other awks a machine may have (gawk, nawk,
# original-awk, busybox) are replaced by stand-ins that fail, so the
# script cannot reach one by name and must work with mawk alone.
# Skipped, saying so, where mawk is not installed.
utf8_and_mawk() {
    [ -x /usr/bin/mawk ] || skip "no /usr/bin/mawk on this machine"
    export LC_ALL=C.UTF-8 LANG=C.UTF-8
    mkdir -p "$BATS_TEST_TMPDIR/awk-bin"
    ln -sf /usr/bin/mawk "$BATS_TEST_TMPDIR/awk-bin/awk"
    local other
    for other in gawk nawk original-awk busybox; do
        printf '#!/bin/sh\necho "%s is not on this machine" >&2\nexit 127\n' \
            "$other" > "$BATS_TEST_TMPDIR/awk-bin/$other"
        chmod +x "$BATS_TEST_TMPDIR/awk-bin/$other"
    done
    export PATH="$BATS_TEST_TMPDIR/awk-bin:$PATH"
}

# Same spelling.
# Given an index holding /my-files/Été 2024/plage.jpg,
# When I run proton-drive-find.sh --paths Été in a UTF-8 locale,
# Then that path is listed.
# Clauses:
#   - the index holds that path: accented_index writes it
#   - UTF-8 locale, mawk as awk, no other awk reachable: utf8_and_mawk
#   - the path is listed: the output holds the line exactly
#   - the search succeeds: status 0
# Cheapest wrong change: calling gawk by name; its stand-in fails, and
# nothing is listed.
@test "find: a name with an accented capital is found in the same spelling" {
    utf8_and_mawk
    accented_index

    run "$REPO/bin/proton-drive-find.sh" --paths 'Été'

    [[ "$output" == *"$ACCENTED_PATH"* ]]
    [ "$status" -eq 0 ]
}

# Other case.
# Given the same index,
# When I search été and then ÉTÉ,
# Then that path is listed both times.
# Clauses:
#   - lower case term: the path in the output of the first search
#   - upper case term: the path in the output of the second search
#   - both succeed: status 0 each time
#   - with mawk alone: utf8_and_mawk makes gawk and the others fail
# Cheapest wrong change: matching only the spelling typed; one of the
# two searches then lists nothing.
@test "find: a name with an accented capital is found in lower and upper case" {
    utf8_and_mawk
    accented_index

    run "$REPO/bin/proton-drive-find.sh" --paths 'été'
    [[ "$output" == *"$ACCENTED_PATH"* ]]
    [ "$status" -eq 0 ]

    run "$REPO/bin/proton-drive-find.sh" --paths 'ÉTÉ'
    [[ "$output" == *"$ACCENTED_PATH"* ]]
    [ "$status" -eq 0 ]
}

# Plain letters (kept as today).
# Given the same index,
# When I search PLAGE,
# Then that path is listed.
# Clauses:
#   - an upper case plain term: PLAGE
#   - the path is listed, and only it: output is that one line
#   - status 0
# Cheapest wrong change: a fix that breaks ASCII case folding; nothing listed.
@test "find: a plain-letter term in another case still finds the path" {
    utf8_and_mawk
    accented_index

    run "$REPO/bin/proton-drive-find.sh" --paths PLAGE

    [ "$output" = "$ACCENTED_PATH" ]
    [ "$status" -eq 0 ]
}

# No match (kept as today).
# Given the same index,
# When I search hiver,
# Then nothing is listed and the exit status is 1.
# Clauses:
#   - nothing listed: output empty (no meta file, so no index note)
#   - exit status 1, exactly
# Cheapest wrong change: a fix that matches everything; output not empty.
@test "find: a term in no path lists nothing and exits 1" {
    utf8_and_mawk
    accented_index

    run "$REPO/bin/proton-drive-find.sh" --paths hiver

    [ -z "$output" ]
    [ "$status" -eq 1 ]
}
