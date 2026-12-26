#!/usr/bin/env bats
# The steps of #49 as written: a relative destination on line 1 before a
# right catch-all, two folders, and a Drive that answers "not found" for a
# folder it does not hold. Before the fix, ensure_remote_path walked up to
# '.' forever and bash crashed; the run must now stop before any call.

load helper

# The issue's stub: remote folders are the lines of $HOME/remote.tree.
setup_not_found_drive() {
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/proton-drive.calls"
T="$HOME/remote.tree"; touch "$T"
case "$1 ${2:-}" in
  "version "*) echo "Proton Drive CLI cli-drive@0.9.0+abc"; echo "You are running the latest version." ;;
  "filesystem list") exit 0 ;;
  "filesystem info")
      case "$3" in /my-files) echo "  uid: 'root'"; exit 0 ;; esac
      grep -qxF -- "$3" "$T" || { echo "Error: node not found: $3"; exit 1; }
      echo "  uid: 'uid-$(printf '%s' "$3" | md5sum | cut -c1-8)'" ;;
  "filesystem create-folder")
      case "$3" in /*) ;; *) echo "Error: invalid path"; exit 1 ;; esac
      echo "${3%/}/$4" >> "$T" ;;
  "filesystem upload") exit 0 ;;
esac
STUB
    chmod +x "$HOME/bin/proton-drive"
}

@test "issue 49 steps: --yes ends at once with the line named, no crash, no call" {
    setup_not_found_drive
    mappings 'photos -> my-files/Pictures' \
             '* -> /my-files/drive/%name%'
    source_folder photos
    source_folder notes

    run timeout 20 "$REPO/bin/proton-drive-backup.sh" --yes

    [ "$status" -eq 1 ]
    grep -qF 'mappings.conf line 1: the destination must start with / (found: my-files/Pictures)' \
        "$STATE_DIR/backup.log"
    [ ! -e "$HOME/proton-drive.calls" ]
}

@test "issue 49 steps: --dry-run no longer prints the relative destination as a plan" {
    setup_not_found_drive
    mappings 'photos -> my-files/Pictures' \
             '* -> /my-files/drive/%name%'
    source_folder photos
    source_folder notes

    run "$REPO/bin/proton-drive-backup.sh" --dry-run

    [ "$status" -eq 1 ]
    [[ "$output" == *'mappings.conf line 1: the destination must start with / (found: my-files/Pictures)'* ]]
    [[ "$output" != *'photos → my-files/Pictures'* ]]
}
