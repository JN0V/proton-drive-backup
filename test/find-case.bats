#!/usr/bin/env bats
# proton-drive-find.sh: case folding of names outside ASCII, beyond the
# acceptance tests: the folder and its file both listed, the full listing
# intact, several terms, and gawk giving the same answer as mawk.

load helper

index_ete() {
    mkdir -p "$STATE_DIR"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        '/my-files/Été 2024' folder 0 '2024-07-01T10:00:00Z' '' '' \
        '/my-files/Été 2024/plage.jpg' file 2048 '2024-07-01T10:00:00Z' 1024 \
        'a94a8fe5ccb19ba61c4c0873d391e987982fbbd3' \
        '/my-files/Hiver/neige.jpg' file 10 '2024-01-01T10:00:00Z' 5 '' \
        > "$STATE_DIR/index.tsv"
}

# use_awk NAME: a UTF-8 locale and /usr/bin/NAME first on PATH as `awk`.
use_awk() {
    [ -x "/usr/bin/$1" ] || skip "no /usr/bin/$1 on this machine"
    export LC_ALL=C.UTF-8 LANG=C.UTF-8
    mkdir -p "$BATS_TEST_TMPDIR/awk-bin"
    ln -sf "/usr/bin/$1" "$BATS_TEST_TMPDIR/awk-bin/awk"
    export PATH="$BATS_TEST_TMPDIR/awk-bin:$PATH"
}

both_paths=$'/my-files/Été 2024\n/my-files/Été 2024/plage.jpg'

@test "find case: each spelling lists the folder and its file, with mawk" {
    use_awk mawk
    index_ete
    for term in 'Été' 'été' 'ÉTÉ'; do
        run "$REPO/bin/proton-drive-find.sh" --paths "$term"
        [ "$status" -eq 0 ]
        [ "$output" = "$both_paths" ]
    done
}

@test "find case: each spelling lists the folder and its file, with gawk" {
    use_awk gawk
    index_ete
    for term in 'Été' 'été' 'ÉTÉ'; do
        run "$REPO/bin/proton-drive-find.sh" --paths "$term"
        [ "$status" -eq 0 ]
        [ "$output" = "$both_paths" ]
    done
}

@test "find case: the listing keeps type, size and date of an accented match" {
    use_awk mawk
    index_ete
    run "$REPO/bin/proton-drive-find.sh" --type f 'ÉTÉ'
    [ "$status" -eq 0 ]
    [[ "$output" == *"  f      1.0K  2024-07-01  /my-files/Été 2024/plage.jpg"* ]]
    [[ "$output" == *"1 result(s)."* ]]
}

@test "find case: every term must match, accented or not" {
    use_awk mawk
    index_ete
    run "$REPO/bin/proton-drive-find.sh" --paths 'été' PLAGE
    [ "$status" -eq 0 ]
    [ "$output" = '/my-files/Été 2024/plage.jpg' ]

    run "$REPO/bin/proton-drive-find.sh" --paths 'été' neige
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}
