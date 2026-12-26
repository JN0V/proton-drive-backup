#!/usr/bin/env bash
#
# Searches Proton Drive by name.
#
# The CLI (0.9.0) has no search command: the only way to find a file is to walk
# the remote tree with `filesystem list` and match locally. One API call per
# folder, around 1.5 s each, which makes a live walk far too slow to repeat.
# Results are therefore cached in an index and searches read from that.
#
# Interactive and read-only, unlike proton-drive-backup.sh. Deliberately a
# separate script: that one is driven by systemd, upload-only, and its exit
# codes are watched.
#
set -uo pipefail

# ---------- Configuration ----------
PROTON_DRIVE="$HOME/bin/proton-drive"
STATE_DIR="$HOME/.local/state/proton-drive-backup"
INDEX="$STATE_DIR/index.tsv"        # path, type, stored size, mtime, plain size, sha1
INDEX_META="$STATE_DIR/index.meta"  # coverage and freshness of the above
DEFAULT_ROOT="/my-files"
STALE_DAYS=7                        # beyond this, the index age is flagged
# Roots walked by --all. /photos is absent because it is not listable at all
# (see the note on photos in the usage text below); /trash because deleted
# nodes in every result would be noise. Reach it deliberately with -p /trash.
ALL_ROOTS=(/my-files /shared-by-me /shared-with-me /devices)
TRASH_ROOT="/trash"
# -----------------------------------

usage() {
    cat <<'EOF'
Usage: proton-drive-find.sh [OPTIONS] TERM...

Searches the Proton Drive index by name. Every TERM must appear in the path
(case-insensitive, plain substring, no globbing needed).

  proton-drive-find.sh invoice 2024
  proton-drive-find.sh .pdf --type f
  proton-drive-find.sh --refresh

Options:
  -r, --refresh     Rebuild the index before searching (or on its own): every
                    root it covers is walked again (/my-files at least). With
                    --path, only that folder is walked and replaced; the rest
                    of the index is kept, with its age.
  -l, --live        Walk the Drive now instead of reading the index. Slow, but
                    always current, and needs no prior indexing.
  -p, --path PATH   Restrict to a subtree (default: /my-files). Also selects
                    the root walked by --refresh/--live.
  -a, --all         Also cover the shared and device roots, not just /my-files.
                    Deleted files stay out; reach them with -p /trash.
  -t, --type f|d    Files only, or folders only.
      --paths       Print bare paths, one per line, for piping into
                    `proton-drive filesystem download`.
      --have FILE...  Answer whether each local FILE is already on the Drive,
                    by content rather than by name. Reads the index only.
      --trash       Show how much of the subtree (-p, default /my-files) sits
                    in the trash, per top-level folder. Needs a fresh index;
                    takes minutes on a large Drive.
  -h, --help        This help.

The index lives in ~/.local/state/proton-drive-backup/index.tsv and is never
refreshed automatically: a full walk costs one API call per folder.

It records, per node, the sha1 of the file's plaintext, which `filesystem list`
returns at no extra cost. --have hashes a local file and looks it up in that
column: a rename on either side changes nothing, and no download is needed.
An index built before this column existed has to be refreshed once for --have
to work.

Trash: a trashed node keeps counting under its former parent, invisible to
`filesystem list` but included by `filesystem size` (CLI 0.9.0+). --trash
subtracts the indexed, active nodes from that total; the remainder is what
`proton-drive filesystem empty-trash` would free. A stale index skews it.

Photos: images under /photos cannot be searched. `photo timeline` returns UIDs
and capture times but no names, and the CLI rejects a UID as a path. Only the
copies present in the /my-files tree are indexed.
EOF
}

# --- Arguments ----------------------------------------------------------------
REFRESH=0
LIVE=0
ALL=0
PATHS_ONLY=0
HAVE=0
TRASH=0
TYPE=""
ROOT=""
declare -a TERMS=()

while [ $# -gt 0 ]; do
    case "$1" in
        -r|--refresh) REFRESH=1 ;;
        -l|--live)    LIVE=1 ;;
        -a|--all)     ALL=1 ;;
        --paths)      PATHS_ONLY=1 ;;
        --have)       HAVE=1 ;;
        --trash)      TRASH=1 ;;
        -p|--path)
            [ $# -ge 2 ] || { echo "Missing value for $1" >&2; exit 2; }
            # A doubled slash names the same folder as one: collapse every run
            # of slashes, then drop the one at the end, so /my-files/Photos//
            # reads /my-files/Photos and // reads / (an empty ROOT).
            ROOT="$2"
            while [[ "$ROOT" == *//* ]]; do ROOT="${ROOT//\/\//\/}"; done
            ROOT="${ROOT%/}"; shift
            ;;
        -t|--type)
            [ $# -ge 2 ] || { echo "Missing value for $1" >&2; exit 2; }
            case "$2" in
                f|file|files)     TYPE="file" ;;
                d|dir|folder|folders) TYPE="folder" ;;
                *) echo "Unknown type: $2 (expected f or d)" >&2; exit 2 ;;
            esac
            shift
            ;;
        -h|--help)    usage; exit 0 ;;
        --)           shift; while [ $# -gt 0 ]; do TERMS+=("$1"); shift; done ;;
        -*)           echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)            TERMS+=("$1") ;;
    esac
    shift
done

if [ ${#TERMS[@]} -eq 0 ] && [ "$REFRESH" -eq 0 ] && [ "$TRASH" -eq 0 ]; then
    usage >&2
    exit 2
fi

# --- Preflight ----------------------------------------------------------------
if [ ! -x "$PROTON_DRIVE" ]; then
    echo "Proton Drive CLI not found: $PROTON_DRIVE" >&2
    exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
    echo "jq is required (the CLI's JSON output is parsed with it)." >&2
    exit 1
fi

mkdir -p "$STATE_DIR"

# The session is only needed when actually talking to the Drive; a search over
# an existing index works offline.
need_session() {
    # The CLI prints its errors on stdout, not stderr, and exits 1 whether the
    # session is gone or the API was never reached. Sorting the two out is
    # worth the trouble: `auth login` is no answer to a dropped connection.
    local out rc
    out="$("$PROTON_DRIVE" filesystem list "$DEFAULT_ROOT" 2>&1)"
    rc=$?
    [ "$rc" -eq 0 ] && return 0
    if printf '%s' "$out" | grep -qiE \
'unable to connect|connectionrefused|connectionreset|connectiontimeout|econnrefused|econnreset|econnaborted|enetunreach|ehostunreach|enotfound|eai_again|etimedout|getaddrinfo|socket hang up|fetch failed|network'; then
        echo "Proton Drive is unreachable: check the network." >&2
        exit 1
    fi
    echo "Proton Drive session missing or expired." >&2
    echo "Run: proton-drive auth login" >&2
    exit 1
}

# --- Walking the remote tree --------------------------------------------------
# Emits one TSV line per node on stdout. Breadth-first over an explicit queue
# rather than recursion, so progress can be reported and depth is not a concern.
#
# PROGRESS=1 draws a counter on stderr; left off in live mode, where matches are
# streamed to stdout as they are found and a redrawn line would interleave.
PROGRESS=0
WALK_FOLDERS=0
WALK_ENTRIES=0
WALK_FAILED=0
declare -a WALK_FAILED_DIRS=()   # the folders this walk could not list

walk() {
    local -a queue=("$@")
    local head=0 dir out base

    while [ "$head" -lt "${#queue[@]}" ]; do
        dir="${queue[$head]}"
        head=$((head + 1))

        if ! out="$("$PROTON_DRIVE" filesystem list -j "$dir" 2>&1)"; then
            # A single unreadable folder must not abort the whole walk: report
            # it and carry on, the rest of the tree is still worth indexing.
            printf '\rWARN: cannot list %s\n' "$dir" >&2
            WALK_FAILED=$((WALK_FAILED + 1))
            WALK_FAILED_DIRS+=("$dir")
            continue
        fi

        WALK_FOLDERS=$((WALK_FOLDERS + 1))

        # A root path is "/x", so a plain concatenation never doubles a slash.
        base="$dir"
        [ "$base" = "/" ] && base=""

        # An undecryptable name comes back as {"ok":false,...} with no value;
        # the node is still listed so the gap is visible rather than silent.
        # @tsv escapes any tab or newline inside a name, so lines stay intact.
        #
        # The UID is deliberately not kept: it would be four fifths of the file
        # and nothing can consume it, since the CLI rejects a UID as a path.
        #
        # claimedSize and the sha1 digest, however, cost nothing: `filesystem
        # list -j` already returns both. The stored size is the encrypted one
        # and carries a thumbnail for images, audio and video, so it cannot be
        # compared against a local file; claimedSize is the plaintext size and
        # can. The digest settles the question outright, without downloading.
        while IFS=$'\t' read -r p t s m cs h; do
            [ -z "$p" ] && continue
            WALK_ENTRIES=$((WALK_ENTRIES + 1))
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$p" "$t" "$s" "$m" "$cs" "$h"
            [ "$t" = "folder" ] && queue+=("$p")
        done < <(printf '%s' "$out" | jq -r --arg base "$base" '
            .[]? | [ $base + "/" + (.name.value // "<name unavailable>"),
                     .type,
                     (.totalStorageSize // 0),
                     (.modificationTime // ""),
                     (.activeRevision.claimedSize // ""),
                     (.activeRevision.claimedDigests.sha1 // "") ] | @tsv' 2>/dev/null)

        if [ "$PROGRESS" -eq 1 ]; then
            printf '\r  %d folder(s) scanned, %d entries...' \
                "$WALK_FOLDERS" "$WALK_ENTRIES" >&2
        fi
    done
}

# --- Filters ------------------------------------------------------------------
# Each term is tested against the path only. Matching the whole line would let
# "2024" hit a modification date or a UID and return noise.
#
# The case is folded by sed, not by awk: mawk's tolower() leaves any letter
# outside ASCII as it is, so "Été" never met "été". sed folds by the locale, as
# bash does for the terms. Each line goes through prefixed with its folded path
# and leaves without it. awk's own folding is still tried too, for a path sed
# could not fold whole (bytes that are not valid in the locale).
match_terms() {
    [ $# -eq 0 ] && { cat; return; }
    sed 's/^[^\t]*/&\t&/; s/^[^\t]*/\L&/' | match_folded "$@" | cut -f2-
}

match_folded() {
    if [ $# -eq 0 ]; then
        cat
    else
        local t="${1,,}"
        shift
        awk -F'\t' -v t="$t" 'index($1, t) > 0 || index(tolower($2), t) > 0' |
            match_folded "$@"
    fi
}

filter_type() {
    [ -z "$TYPE" ] && { cat; return; }
    awk -F'\t' -v ty="$TYPE" '$2 == ty'
}

filter_prefix() {
    local p="$1"
    [ -z "$p" ] && { cat; return; }
    # The folder itself, or what lies under it: a sibling folder whose name
    # starts the same way (/my-files/drive-old for /my-files/drive) is not.
    awk -F'\t' -v p="$p" '$1 == p || substr($1, 1, length(p) + 1) == p "/"'
}

# What a --refresh --path /trash put in the index stays out of every result,
# unless the trash itself is asked for with --path /trash: a deleted file must
# not read as one still on the Drive.
is_trash() {
    [ "$1" = "$TRASH_ROOT" ] || [[ "$1" == "$TRASH_ROOT"/* ]]
}

filter_trash() {
    [ -n "$ROOT" ] && is_trash "$ROOT" && { cat; return; }
    awk -F'\t' -v t="$TRASH_ROOT/" 'index($1, t) != 1'
}

# --- Output -------------------------------------------------------------------
render() {
    local path type size mtime n=0 kind human

    while IFS=$'\t' read -r path type size mtime csize sha1; do
        [ -z "$path" ] && continue
        n=$((n + 1))

        if [ "$PATHS_ONLY" -eq 1 ]; then
            printf '%s\n' "$path"
            continue
        fi

        if [ "$type" = "folder" ]; then
            kind="d"; human="-"
        else
            kind="f"
            # The plaintext size when the index has it; older indexes and
            # undecryptable revisions fall back to the stored size.
            [ -n "$csize" ] && size="$csize"
            human="$(numfmt --to=iec "$size" 2>/dev/null)" || human="$size"
        fi
        printf '  %s  %8s  %s  %s\n' "$kind" "$human" "${mtime:0:10}" "$path"
    done

    if [ "$PATHS_ONLY" -eq 0 ]; then
        if [ "$n" -eq 0 ]; then
            printf '\n  No match.\n\n' >&2
        else
            printf '\n  %d result(s).\n\n' "$n" >&2
        fi
    fi
    [ "$n" -gt 0 ]
}

# --- Index rebuild ------------------------------------------------------------
declare -a ROOTS=()
if [ "$ALL" -eq 1 ]; then
    ROOTS=("${ALL_ROOTS[@]}")
elif [ -n "$ROOT" ]; then
    ROOTS=("$ROOT")
else
    ROOTS=("$DEFAULT_ROOT")
fi

# root_covers A B: whether the root A holds the path B (B itself included).
root_covers() {
    [ "$1" = "/" ] || [ "$2" = "$1" ] || [[ "$2" == "$1"/* ]]
}

# tsv_escape PATH: PATH as @tsv writes it in the index, where a backslash, a
# tab or a line break inside a name is escaped.
tsv_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    printf '%s' "$s"
}

rebuild_index() {
    need_session

    # What the index covers now, and since when.
    local old_built="" old_trash_built="" old_roots="" r n covered
    local -a roots=() kept=() old_missing=() missing=()
    local m
    if [ -s "$INDEX" ] && [ -f "$INDEX_META" ]; then
        old_built="$(sed -n 's/^built=//p' "$INDEX_META")"
        old_trash_built="$(sed -n 's/^trash_built=//p' "$INDEX_META")"
        old_roots="$(sed -n 's/^roots=//p' "$INDEX_META")"
        mapfile -t old_missing < <(sed -n 's/^missing=//p' "$INDEX_META")
    fi
    # An index whose record predates trash_built: its trash is as old as it.
    [ -z "$old_trash_built" ] && old_trash_built="$old_built"
    [ -n "$old_roots" ] && IFS=',' read -ra roots <<< "$old_roots"

    # A plain --refresh refreshes the whole index: the default root, and every
    # root the index already covers beside it (the shared ones of an --all, a
    # folder added with --path). Otherwise their part would stay as old as it
    # was while the age shown is reset, or be dropped without a word.
    if [ "$ALL" -eq 0 ] && [ -z "$ROOT" ]; then
        local -a want=("$DEFAULT_ROOT" "${roots[@]}")
        ROOTS=()
        for n in "${want[@]}"; do
            [ -z "$n" ] && continue
            covered=0
            for r in "${want[@]}"; do
                [ -z "$r" ] || [ "$r" = "$n" ] && continue
                root_covers "$r" "$n" && covered=1
            done
            for r in "${ROOTS[@]}"; do
                [ "$r" = "$n" ] && covered=1
            done
            [ "$covered" -eq 0 ] && ROOTS+=("$n")
        done
    fi

    # Written to a temp file and moved into place: a walk interrupted halfway
    # must not leave a truncated index that later searches would trust.
    local tmp
    tmp="$(mktemp "$INDEX.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
    trap 'rm -f "$tmp" "$tmp.merge"' EXIT

    printf 'Indexing %s ...\n' "${ROOTS[*]}" >&2
    PROGRESS=1
    walk "${ROOTS[@]}" > "$tmp"
    PROGRESS=0
    printf '\r%*s\r' 60 '' >&2   # wipe the progress line before the summary

    if [ "$WALK_FOLDERS" -eq 0 ]; then
        echo "Nothing could be listed, index left untouched." >&2
        exit 1
    fi

    # A walk of one folder of an indexed Drive replaces that folder alone: the
    # rest of the index is kept, or refreshing one folder would cost the full
    # walk again. Old roots the walk did not cover stay in the record, and so
    # does the old build date, since their part of the index is still that old.
    # The trash, kept out of every result but its own, keeps its own date
    # (trash_built) and never holds the age of the rest; nor the rest its.
    local built trash_built entries walked="" t
    built="$(date +%s)"
    trash_built="$built"
    for r in "${roots[@]}"; do
        [ -z "$r" ] && continue
        covered=0
        for n in "${ROOTS[@]}"; do
            root_covers "$n" "$r" && covered=1
        done
        [ "$covered" -eq 0 ] && kept+=("$r")
    done

    if [ ${#kept[@]} -gt 0 ]; then
        # Old lines under a walked root go: the walk listed what is there now.
        # The root's own line came from its parent's listing and stays. The
        # trailing slash keeps a neighbour such as /x/drive-old out of /x/drive.
        # The roots are compared as the index writes them (escaped by @tsv),
        # and reach awk through its environment: -v would read a backslash in
        # a name as an escape.
        # No walked root is "/" here: it would have left nothing to keep.
        for n in "${ROOTS[@]}"; do
            walked+="$(tsv_escape "$n")"$'\n'
        done
        { WALKED="$walked" awk -F'\t' '
              BEGIN { n = split(ENVIRON["WALKED"], r, "\n") }
              {
                  for (i = 1; i <= n; i++)
                      if (r[i] != "" && index($1, r[i] "/") == 1) next
                  print
              }' "$INDEX"
          cat "$tmp"
        } > "$tmp.merge" || { rm -f "$tmp.merge"; echo "Merging the index failed." >&2; exit 1; }
        mv -f "$tmp.merge" "$tmp"
        for r in "${kept[@]}"; do
            if is_trash "$r"; then
                [[ "$old_trash_built" =~ ^[0-9]+$ ]] && trash_built="$old_trash_built"
            else
                [[ "$old_built" =~ ^[0-9]+$ ]] && built="$old_built"
            fi
        done
        # A walked root inside a kept one adds nothing to the coverage.
        roots=("${kept[@]}")
        for n in "${ROOTS[@]}"; do
            covered=0
            for r in "${kept[@]}"; do
                root_covers "$r" "$n" && covered=1
            done
            [ "$covered" -eq 0 ] && roots+=("$n")
        done
    else
        roots=("${ROOTS[@]}")
    fi
    entries="$(wc -l < "$tmp")"

    # The folders missing from the index: those an earlier refresh could not
    # list and this walk did not cover, still missing; then those this walk
    # could not list. A walk that lists a folder again clears it. Recorded as
    # the index writes paths (escaped by @tsv), one per line.
    for m in "${old_missing[@]}"; do
        [ -z "$m" ] && continue
        covered=0
        for n in "${ROOTS[@]}"; do
            root_covers "$(tsv_escape "$n")" "$m" && covered=1
        done
        [ "$covered" -eq 0 ] && missing+=("$m")
    done
    for n in "${WALK_FAILED_DIRS[@]}"; do
        missing+=("$(tsv_escape "$n")")
    done

    mv -f "$tmp" "$INDEX"
    trap - EXIT

    {
        printf 'built=%s\n' "$built"
        printf 'roots=%s\n' "$(IFS=,; printf '%s' "${roots[*]}")"
        t=0
        for r in "${roots[@]}"; do
            is_trash "$r" && t=1
        done
        [ "$t" -eq 1 ] && printf 'trash_built=%s\n' "$trash_built"
        printf 'folders=%s\nentries=%s\nfailed=%s\n' \
            "$WALK_FOLDERS" "$entries" "$WALK_FAILED"
        for m in "${missing[@]}"; do
            printf 'missing=%s\n' "$m"
        done
    } > "$INDEX_META"

    printf '  %d folder(s), %d entries indexed.\n' "$WALK_FOLDERS" "$WALK_ENTRIES" >&2
    if [ ${#kept[@]} -gt 0 ]; then
        printf '  The rest of the index (%s) is kept as it was.\n' \
            "$(IFS=,; printf '%s' "${kept[*]}")" >&2
    fi
    if [ "$WALK_FAILED" -gt 0 ]; then
        printf '  %d folder(s) could not be listed and are missing from the index.\n' \
            "$WALK_FAILED" >&2
    fi
    if [ $(( ${#missing[@]} - WALK_FAILED )) -gt 0 ]; then
        printf '  %d folder(s) an earlier refresh could not list are still missing.\n' \
            "$(( ${#missing[@]} - WALK_FAILED ))" >&2
    fi
    printf '\n' >&2
}

# --- Missing folders ----------------------------------------------------------
# A folder a refresh could not list has nothing under it in the index, so a
# search would answer as if its files were not on the Drive. Each search says
# so, on stderr, until a refresh lists it. Only the folders the search reaches
# are named: those under --path, or holding it; the trash only when asked for.
missing_note() {
    local m root="" n=0
    local -a shown=()
    [ -f "$INDEX_META" ] || return 0
    [ -n "$ROOT" ] && root="$(tsv_escape "$ROOT")"
    while IFS= read -r m; do
        [ -z "$m" ] && continue
        if [ -n "$root" ]; then
            root_covers "$root" "$m" || root_covers "$m" "$root" || continue
        fi
        if [ -z "$ROOT" ] || ! is_trash "$ROOT"; then
            is_trash "$m" && continue
        fi
        shown+=("$m")
        n=$((n + 1))
    done < <(sed -n 's/^missing=//p' "$INDEX_META")
    [ "$n" -eq 0 ] && return 0
    printf '  WARNING: %d folder(s) could not be listed at the last refresh and are\n' "$n" >&2
    printf '           missing from the index: what they hold is not found here.\n' >&2
    printf '             %s\n' "${shown[@]}" >&2
    printf '           Refresh one with: --refresh --path FOLDER\n\n' >&2
}

# --- Content lookup -----------------------------------------------------------
# "Is this local file on the Drive?" answered on content, not on name: the sha1
# column holds the digest of the plaintext, so a file renamed on either side
# still matches, and a name collision between unrelated files does not.
have_files() {
    local f h hits rc=0

    if ! grep -qP '^[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t' "$INDEX" 2>/dev/null; then
        echo "This index predates the sha1 column. Rebuild it with --refresh." >&2
        exit 1
    fi

    for f in "$@"; do
        if [ ! -f "$f" ]; then
            printf '  ?          %s (not a file)\n' "$f" >&2
            rc=1
            continue
        fi
        # An empty file matches every other empty file on the Drive: same
        # digest, no information. Reporting that as "backed up" is worse than
        # useless when the answer feeds a deletion.
        if [ ! -s "$f" ]; then
            printf '  empty      %s\n' "$f"
            rc=1
            continue
        fi
        h="$(sha1sum -- "$f" | cut -d' ' -f1)"
        # A copy that is only in the trash is no copy: emptying the trash
        # destroys it. Trash lines never count here.
        hits="$(awk -F'\t' -v h="$h" -v t="$TRASH_ROOT/" \
            '$6 == h && index($1, t) != 1 { print $1 }' "$INDEX")"
        # Verdicts are results, so stdout, like every other search output here.
        if [ -n "$hits" ]; then
            printf '  on Drive   %s\n' "$f"
            printf '%s\n' "$hits" | sed 's/^/               /'
        else
            printf '  ABSENT     %s\n' "$f"
            rc=1
        fi
    done
    printf '\n' >&2
    return $rc
}

# --- Trash report -------------------------------------------------------------
# `filesystem size` counts active and trashed descendants alike; the index holds
# only the active ones. The difference, per folder, is the trash left behind.
# One API call per top-level folder, each walking its subtree server-side:
# minutes on a large Drive (4 min for 72,000 nodes), seconds on a small subtree.
trash_report() {
    local root="${ROOT:-$DEFAULT_ROOT}" dir out size total count stored
    local items bytes stale=0 failed=0
    local -a rows=()

    need_session

    # One pass over the index: active count and stored bytes for the root and
    # for each of its direct child folders.
    declare -A icount=() ibytes=()
    while IFS=$'\t' read -r dir count stored; do
        icount[$dir]=$count; ibytes[$dir]=$stored
    done < <(awk -F'\t' -v r="$root" '
        $2 == "folder" && index($1, r "/") == 1 && index(substr($1, length(r) + 2), "/") == 0 {
            kids[$1] = 1
        }
        index($1, r "/") == 1 {
            c[r]++; b[r] += $3
            rest = substr($1, length(r) + 2)
            k = r "/" (index(rest, "/") ? substr(rest, 1, index(rest, "/") - 1) : rest)
            if (k != $1) { c[k]++; b[k] += $3 }
        }
        END {
            printf "%s\t%d\t%.0f\n", r, c[r], b[r]
            for (k in kids) printf "%s\t%d\t%.0f\n", k, c[k], b[k]
        }' "$INDEX")

    for dir in "${!icount[@]}"; do
        if ! out="$("$PROTON_DRIVE" filesystem size --json "$dir" 2>&1)" ||
           ! size="$(printf '%s' "$out" | jq -er '.size' 2>/dev/null)" ||
           ! total="$(printf '%s' "$out" | jq -er '.numberOfDescendants' 2>/dev/null)"; then
            printf '  WARN: cannot size %s: %s\n' "$dir" "${out%%$'\n'*}" >&2
            failed=1
            continue
        fi
        items=$(( total - icount[$dir] ))
        bytes=$(( size - ibytes[$dir] ))
        # Negative means the index lists nodes the Drive no longer has.
        if [ "$items" -lt 0 ] || [ "$bytes" -lt 0 ]; then
            stale=1
            continue
        fi
        [ "$items" -gt 0 ] && rows+=("$bytes"$'\t'"$items"$'\t'"$dir")
    done

    if [ ${#rows[@]} -eq 0 ] && [ "$failed" -eq 0 ]; then
        printf '  Nothing in the trash under %s.\n\n' "$root"
    elif [ ${#rows[@]} -gt 0 ]; then
        printf '  %8s  %8s  %s\n' "items" "size" "folder"
        printf '%s\n' "${rows[@]}" | sort -t$'\t' -k1,1nr |
            while IFS=$'\t' read -r bytes items dir; do
                printf '  %8d  %8s  %s\n' "$items" \
                    "$(numfmt --to=iec "$bytes" 2>/dev/null || echo "$bytes")" "$dir"
            done
        printf '\n  Freed by: proton-drive filesystem empty-trash (irreversible)\n\n'
    fi
    if [ "$stale" -eq 1 ]; then
        echo "  Some folders were skipped: the index is out of date. Run --refresh." >&2
        return 1
    fi
    [ "$failed" -eq 0 ]
}

# --- Index age ----------------------------------------------------------------
# age_note BUILT: says on stderr when the index was built (BUILT, epoch seconds,
# as index.meta records it), and flags it past STALE_DAYS. Silent when BUILT is
# missing or not a number. Both a search and --have print it: an answer read from
# the index is only as current as the index.
age_note() {
    local built="$1" age_days note
    [ -n "$built" ] && [[ "$built" =~ ^[0-9]+$ ]] || return 0
    age_days=$(( ( $(date +%s) - built ) / 86400 ))
    note="index from $(date -d "@$built" '+%Y-%m-%d %H:%M')"
    [ "$age_days" -ge "$STALE_DAYS" ] && \
        note="$note — ${age_days} days old, consider --refresh"
    printf '\n  %s\n\n' "$note" >&2
}

# --- Live search --------------------------------------------------------------
if [ "$LIVE" -eq 1 ]; then
    need_session
    printf 'Walking %s (no index used)...\n\n' "${ROOTS[*]}" >&2
    walk "${ROOTS[@]}" | filter_type | match_terms "${TERMS[@]}" | render
    exit $?
fi

# --- Indexed search -----------------------------------------------------------
[ "$REFRESH" -eq 1 ] && rebuild_index

if [ "$HAVE" -eq 1 ]; then
    [ ${#TERMS[@]} -gt 0 ] || { echo "--have needs at least one file." >&2; exit 2; }
    [ -s "$INDEX" ] || { echo "No index yet: build one with --refresh." >&2; exit 1; }
    # The age of the active part of the index: trash lines never count here.
    [ -f "$INDEX_META" ] && age_note "$(sed -n 's/^built=//p' "$INDEX_META")"
    have_files "${TERMS[@]}"
    rc=$?
    missing_note
    exit $rc
fi

if [ ${#TERMS[@]} -eq 0 ] && [ "$TRASH" -eq 0 ]; then
    exit 0   # --refresh on its own
fi

if [ ! -s "$INDEX" ]; then
    echo "No index yet." >&2
    echo "Build one with --refresh (a few minutes), or search live with --live." >&2
    exit 1
fi

# Freshness and coverage are reported, never silently assumed: the index is only
# ever as current as the last explicit refresh.
INDEX_ROOTS=""
BUILT=""
if [ -f "$INDEX_META" ]; then
    BUILT="$(sed -n 's/^built=//p' "$INDEX_META")"
    INDEX_ROOTS="$(sed -n 's/^roots=//p' "$INDEX_META")"
    # A search of the trash is as old as the trash's own part of the index.
    if [ -n "$ROOT" ] && is_trash "$ROOT"; then
        TRASH_BUILT="$(sed -n 's/^trash_built=//p' "$INDEX_META")"
        [ -n "$TRASH_BUILT" ] && BUILT="$TRASH_BUILT"
    fi
fi

age_note "$BUILT"

# Asking for a subtree the index never covered would otherwise return an empty
# result that reads like "the file is not on the Drive".
if [ -n "$ROOT" ] && [ -n "$INDEX_ROOTS" ]; then
    COVERED=0
    IFS=',' read -ra IR <<< "$INDEX_ROOTS"
    for r in "${IR[@]}"; do
        case "$ROOT" in "$r"|"$r"/*) COVERED=1 ;; esac
    done
    if [ "$COVERED" -eq 0 ]; then
        printf '  WARNING: %s is outside the indexed roots (%s).\n' \
            "$ROOT" "$INDEX_ROOTS" >&2
        printf '           Refresh with: --refresh --path %s\n\n' "$ROOT" >&2
    fi
fi

missing_note

if [ "$TRASH" -eq 1 ]; then
    trash_report
    exit $?
fi

filter_prefix "$ROOT" < "$INDEX" | filter_trash | filter_type | match_terms "${TERMS[@]}" | render
exit $?
