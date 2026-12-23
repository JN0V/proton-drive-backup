# Shared by the tests in test/: a throwaway HOME, a stub proton-drive, and
# nothing that reaches a desktop, systemd or Proton.
#
# Every script reads its files under $HOME and calls $HOME/bin/proton-drive, so
# a temporary HOME is all the isolation it takes.

REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    SOURCE="$BATS_TEST_TMPDIR/source"
    CONF_DIR="$HOME/.config/proton-drive-backup"
    STATE_DIR="$HOME/.local/state/proton-drive-backup"
    mkdir -p "$HOME/bin" "$CONF_DIR" "$SOURCE"

    # The stub records each call and answers 0. A dry run never calls it.
    cat > "$HOME/bin/proton-drive" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/proton-drive.calls"
STUB
    chmod +x "$HOME/bin/proton-drive"

    export PROTON_DRIVE_BACKUP_SOURCE_ROOT="$SOURCE"
    export PROTON_DRIVE_BACKUP_NOTIFY=none
}

# mappings LINE...: writes mappings.conf, one line per argument.
mappings() {
    printf '%s\n' "$@" > "$CONF_DIR/mappings.conf"
}

# source_folder NAME: a source folder holding one file.
source_folder() {
    mkdir -p "$SOURCE/$1"
    echo data > "$SOURCE/$1/file.txt"
}

backup() {
    run "$REPO/bin/proton-drive-backup.sh" "$@"
}
