#!/usr/bin/env bats
# proton-drive-backup.sh --dry-run: the mappings that match no folder and
# the lines of mappings.conf it ignored, listed after the plan.

load helper

# list_under HEADING: the lines printed right under HEADING in $output,
# each with its leading blanks removed, up to the first blank line.
list_under() {
    local heading="$1" rest line out=""
    [[ "$output" == *"$heading"$'\n'* ]] || return 1
    rest="${output#*"$heading"$'\n'}"
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        [ -z "$line" ] && break
        out+="$line"$'\n'
    done <<< "$rest"
    printf '%s' "${out%$'\n'}"
}

# A rule for no folder.
# Given a source holding `photos` and a mappings.conf whose line 1 is
#   `phtos -> /my-files/Family pictures`,
# When I run proton-drive-backup.sh --dry-run,
# Then the output holds `Mappings that match no folder:` and under it
#   `• line 1: phtos → /my-files/Family pictures`, and the exit status is 0.
# Clauses:
#   - the source holds photos only: source_folder photos
#   - line 1 is the misspelt rule: the helper writes it first
#   - the heading is printed: the first assertion
#   - under it, that rule, with its line number, its key, an arrow and its
#     destination: the block under the heading is that one line, whole
#   - exit status 0: checked last
# Cheapest wrong change: printing the heading with every rule, or the rule
# without its line number; the whole block fails both.
@test "dry run unused mappings: a rule for no folder is listed with its line" {
    mappings 'phtos -> /my-files/Family pictures'
    source_folder photos

    backup --dry-run

    [[ "$output" == *"Mappings that match no folder:"* ]]
    block="$(list_under 'Mappings that match no folder:')"
    [ "$block" = "• line 1: phtos → /my-files/Family pictures" ]
    [ "$status" -eq 0 ]
}

# A line without an arrow.
# Given a line 2 reading `notes => /my-files/Notebook`,
# When I run the dry run,
# Then the output holds `Lines ignored:` and under it
#   `• line 2: notes => /my-files/Notebook`.
# Clauses:
#   - line 2 has no '->': line 1 is a valid catch-all, line 2 the '=>' one
#   - the heading is printed: the first assertion
#   - under it, line 2 as written, with its number: the block, whole
# Cheapest wrong change: listing the line as the loop cut it, or with the
# wrong number; the whole block fails both.
@test "dry run unused mappings: a line without an arrow is listed under Lines ignored" {
    mappings '* -> /my-files/drive/%name%' \
             'notes => /my-files/Notebook'
    source_folder notes

    backup --dry-run

    [[ "$output" == *"Lines ignored:"* ]]
    block="$(list_under 'Lines ignored:')"
    [ "$block" = "• line 2: notes => /my-files/Notebook" ]
    [ "$status" -eq 0 ]
}

# A name holding #.
# Given a line 3 reading `C# code -> /my-files/Dev/C# code`,
# When I run the dry run,
# Then it is listed under `Lines ignored:`, whole, as the file has it.
# Clauses:
#   - line 3 holds '#' in its key and its destination: lines 1 and 2 are
#     the '*' and '.' rules, line 3 the C# one
#   - listed under the heading: the block under `Lines ignored:`
#   - whole, as the file has it, not cut at '#': the block is the full line
#     `• line 3: C# code -> /my-files/Dev/C# code`
# Cheapest wrong change: listing the line after its cut at '#' (`C`); the
# whole block fails it.
@test "dry run unused mappings: a line holding # is listed whole under Lines ignored" {
    mappings '* -> /my-files/drive/%name%' \
             '. -> /my-files/drive' \
             'C# code -> /my-files/Dev/C# code'
    source_folder photos

    backup --dry-run

    [[ "$output" == *"Lines ignored:"* ]]
    block="$(list_under 'Lines ignored:')"
    [ "$block" = "• line 3: C# code -> /my-files/Dev/C# code" ]
    [ "$status" -eq 0 ]
}

# Comments and blank lines.
# Given a mappings.conf with comment lines and blank lines,
# When I run the dry run,
# Then none of them is listed.
# Clauses:
#   - comment lines, at the start and indented: lines 1, 3 and 4
#   - a commented-out rule for no folder: line 4, `# phtos -> ...`
#   - blank lines, empty and of spaces: lines 2, 6 and 8
#   - none of them listed: one ignored line (line 7) is in the file so the
#     list is printed; it holds that line alone, and no rule is listed as
#     matching no folder (photos, line 5, matches)
# Cheapest wrong change: listing every line the loop skips, comments and
# blanks included; the block, which must hold line 7 alone, fails it.
@test "dry run unused mappings: comment and blank lines are not listed" {
    mappings '# My mappings' \
             '' \
             '   # an indented comment' \
             '# phtos -> /my-files/Old pictures' \
             'photos -> /my-files/Family pictures' \
             '    ' \
             'notes => /my-files/Notebook' \
             ''
    source_folder photos

    backup --dry-run

    [[ "$output" == *"Lines ignored:"* ]]
    block="$(list_under 'Lines ignored:')"
    [ "$block" = "• line 7: notes => /my-files/Notebook" ]
    [[ "$output" != *"Mappings that match no folder:"* ]]
    [[ "$output" != *"phtos"* ]]
    [ "$status" -eq 0 ]
}

# Nothing to say (kept as today).
# Given a mappings.conf whose every rule matches a folder, with `*` and
#   `.` rules,
# When I run the dry run,
# Then neither heading is printed and the output is today's.
# Clauses:
#   - every rule matches: photos is a folder of the source holding a
#     file, archive a folder of the source with nothing in it (an empty
#     folder matches, though the job list leaves it out)
#   - '*' and '.' rules: both in the file, with a folder (notes) and a root
#     file (todo.txt) for them to apply to
#   - neither heading, and today's output: the whole output compared
# Cheapest wrong change: listing '*' or '.' as matching no folder, a rule
# matched against the job list (the empty archive then listed), or a
# heading printed with an empty list; the whole output fails each.
@test "dry run unused mappings: nothing to say leaves the output as today" {
    mappings 'photos -> /my-files/Family pictures' \
             'archive -> /my-files/Archive' \
             '*      -> /my-files/drive/%name%' \
             '.      -> /my-files/drive'
    source_folder photos
    source_folder notes
    mkdir "$SOURCE/archive"
    echo data > "$SOURCE/todo.txt"

    backup --dry-run

    expected="$(printf '\nBackup plan (dry run, no transfer):\n\n'
                printf '  Source   : %s\n' "$SOURCE"
                printf '  Mappings : %s\n\n' "$CONF_DIR/mappings.conf"
                printf '   1. notes → /my-files/drive/notes\n'
                printf '   2. photos → /my-files/Family pictures\n'
                printf '   3. 1 root file(s) → /my-files/drive\n'
                printf '\n  3 destination(s).\n\n')"
    [ "$output" = "$expected" ]
    [ "$status" -eq 0 ]
}

# A real run is unchanged (kept as today).
# Given the mappings.conf of the example,
# When I run proton-drive-backup.sh --yes,
# Then its notifications and its exit status are today's.
# Clauses:
#   - the example file, as shipped: copied from config/mappings.conf.example
#   - a run that succeeds: a stub CLI that answers its version and every call
#   - its notifications: exactly the two of today, "Backup running" and
#     "Backup complete", in that order, nothing else
#   - its exit status: 0
# Cheapest wrong change: a notification about the example's comments or
# its '*' and '.' rules; the exact list of notifications fails it.
@test "dry run unused mappings: a real run with the example mappings is unchanged" {
    cp "$REPO/config/mappings.conf.example" "$CONF_DIR/mappings.conf"
    source_folder photos
    source_folder notes
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    version)
        echo 'Proton Drive CLI cli-drive@0.8.0+06e8c605'
        echo 'You are running the latest version.'
        exit 0 ;;
esac
case "${2:-}" in
    info) exit 1 ;;
esac
exit 0
STUB
    chmod +x "$HOME/bin/proton-drive"
    cat > "$BATS_TEST_TMPDIR/notify" <<'NOTIFY'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$HOME/notifications"
NOTIFY
    chmod +x "$BATS_TEST_TMPDIR/notify"
    export PROTON_DRIVE_BACKUP_NOTIFY=command
    export PROTON_DRIVE_BACKUP_NOTIFY_COMMAND="$BATS_TEST_TMPDIR/notify"

    backup --yes

    mapfile -t sent < "$HOME/notifications"
    [ "${#sent[@]}" -eq 2 ]
    [ "${sent[0]}" = "normal|Backup running|2 destination(s) to Proton Drive..." ]
    [[ "${sent[1]}" == "normal|Backup complete|2 destination(s) processed in "*"s." ]]
    [ "$status" -eq 0 ]
}
