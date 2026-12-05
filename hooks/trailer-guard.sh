#!/bin/sh
# commit-trailer-guard
# Rejects (or strips) blocked trailer lines such as "Co-Authored-By:" or
# "Claude-Session:" from a commit message, before the commit is created.
#
# Usage:  trailer-guard.sh [--block NAME]... [--strip] [--] COMMIT_MSG_FILE
#
# Works as:
#   - a plain git commit-msg hook (git passes the message file as $1)
#   - a pre-commit framework hook (stage: commit-msg)
#   - a CI checker (pass any file containing a commit message)
#
# Options (highest precedence first):
#   1. Command-line:  --block NAME (repeatable), --strip
#   2. git config:    trailerguard.block (multi-valued), trailerguard.mode = reject|strip
#   3. Defaults:      Co-Authored-By, Claude-Session; mode reject
#
# POSIX sh + awk only, so it runs on Linux, macOS and Git for Windows.

set -u
set -f   # no globbing: names from git config are word-split below

DEFAULT_BLOCK="Co-Authored-By,Claude-Session"
PROG="trailer-guard"

die() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    exit 2
}

usage() {
    cat <<'EOF'
Usage: trailer-guard.sh [--block NAME]... [--strip] [--] COMMIT_MSG_FILE

  --block NAME   Trailer name to block (case-insensitive). Repeatable.
                 Giving any --block replaces the default list.
  --strip        Remove blocked lines instead of rejecting the commit.
  --reject       Reject (the default; overrides trailerguard.mode=strip).
  --verbatim     Treat '#' lines as content (for messages of existing commits).
  -h, --help     Show this help.

Defaults: --block Co-Authored-By --block Claude-Session (reject mode).
Also configurable with: git config trailerguard.block NAME (use --add for more)
                        git config trailerguard.mode strip
EOF
}

cli_names=""
cli_mode=""
verbatim=0
msg_file=""

add_name() {
    case $1 in
        "" | *[!A-Za-z0-9-]*)
            die "invalid trailer name '$1' (letters, digits and '-' only)" ;;
    esac
    if [ -z "$cli_names" ]; then cli_names=$1; else cli_names="$cli_names,$1"; fi
}

while [ $# -gt 0 ]; do
    case $1 in
        --block)
            [ $# -ge 2 ] || die "--block needs a trailer name"
            add_name "$2"
            shift ;;
        --block=*) add_name "${1#--block=}" ;;
        --strip) cli_mode=strip ;;
        --reject) cli_mode=reject ;;
        --verbatim) verbatim=1 ;;
        -h | --help) usage; exit 0 ;;
        --) shift; break ;;
        -*) die "unknown option: $1 (see --help)" ;;
        *) msg_file=$1 ;;
    esac
    shift
done
[ $# -gt 0 ] && msg_file=$1

[ -n "$msg_file" ] || { usage >&2; exit 2; }
[ -f "$msg_file" ] || die "commit message file not found: $msg_file"

# --- resolve settings: CLI > git config > defaults ---------------------------

names=$cli_names
if [ -z "$names" ]; then
    cfg_names=$(git config --get-all trailerguard.block 2>/dev/null || true)
    for n in $cfg_names; do add_name "$n"; done
    names=$cli_names
fi
[ -n "$names" ] || names=$DEFAULT_BLOCK

mode=$cli_mode
[ -n "$mode" ] || mode=$(git config --get trailerguard.mode 2>/dev/null || true)
[ -n "$mode" ] || mode=reject
case $mode in
    reject | strip) ;;
    *) die "trailerguard.mode must be 'reject' or 'strip', got '$mode'" ;;
esac

comment_char=$(git config --get core.commentChar 2>/dev/null || true)
case $comment_char in
    "" | auto) comment_char="#" ;;
esac
[ "$verbatim" -eq 1 ] && comment_char=""   # no comment lines, no scissors

# --- scan ---------------------------------------------------------------------
# Lines are matched as trailers: optional leading whitespace, the name, optional
# whitespace, then ':'. Matching is case-insensitive. Comment lines are ignored,
# and everything below git's "scissors" line (git commit -v) is left alone.
#
# reject mode: prints "LINENO<TAB>LINE" for each hit.
# strip mode:  prints the message with hits removed.

scan() {
    awk -v names="$names" -v mode="$1" -v cc="$comment_char" '
    BEGIN {
        n = split(tolower(names), list, ",")
        cut = 0
    }
    function is_blocked(line,    l, i, name, rest) {
        l = tolower(line)
        sub(/^[ \t]+/, "", l)
        for (i = 1; i <= n; i++) {
            name = list[i]
            if (substr(l, 1, length(name)) == name) {
                rest = substr(l, length(name) + 1)
                if (rest ~ /^[ \t]*:/) return 1
            }
        }
        return 0
    }
    {
        line = $0
        if (cc != "") {
            if (!cut && index(line, cc " ------------------------ >8 ------------------------") == 1) cut = 1
            comment = substr(line, 1, length(cc)) == cc
        } else {
            comment = 0
        }
        hit = !cut && !comment && is_blocked(line)
        if (mode == "reject") {
            if (hit) printf "%d\t%s\n", NR, line
        } else if (!hit) {
            print line
        }
    }' "$msg_file"
}

if [ "$mode" = strip ]; then
    tmp="$msg_file.trailer-guard.$$"
    scan strip > "$tmp" || { rm -f "$tmp"; die "failed to process $msg_file"; }
    if ! cmp -s "$tmp" "$msg_file"; then
        cat "$tmp" > "$msg_file"   # keep the original file (and its permissions)
        printf '%s: removed blocked trailer line(s) from the commit message.\n' "$PROG" >&2
    fi
    rm -f "$tmp"
    exit 0
fi

hits=$(scan reject) || die "failed to read $msg_file"
[ -z "$hits" ] && exit 0

{
    printf '%s: commit rejected, the message contains blocked trailer line(s):\n\n' "$PROG"
    printf '%s\n' "$hits" | while IFS="$(printf '\t')" read -r num text; do
        printf '    line %s: %s\n' "$num" "$text"
    done
    printf '\nBlocked names: %s\n' "$(printf '%s' "$names" | sed 's/,/, /g')"
    printf 'Remove those lines and commit again. To reuse your message:\n'
    printf '    git commit -e -F "$(git rev-parse --git-dir)/COMMIT_EDITMSG"\n'
} >&2
exit 1
