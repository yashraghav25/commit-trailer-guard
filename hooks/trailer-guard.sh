#!/bin/sh
# commit-trailer-guard: policy-driven check of commit-message trailers.
#
# Rejects (or strips) trailer lines whose names match the policy's blocked
# patterns. This one script is the only interpreter of the policy: the git
# hook, the pre-commit hook, the GitHub Action and other CI systems all call
# it, so they cannot disagree about what a policy means.
#
# The policy file (.trailer-guard) uses git config syntax and is read by git
# itself (git config --file / --blob), so there is no second parser either.
#
#   trailer-guard.sh [options] COMMIT_MSG_FILE   check (or fix) one message
#   trailer-guard.sh [options] --validate        check and print the policy
#
# POSIX sh + awk + git only: runs on Linux, macOS and Git for Windows.

set -u
set -f   # no globbing: patterns such as '*-By' are word-split below

PROG=trailer-guard
POLICY_NAME=.trailer-guard
POLICY_VERSION=1
DEFAULT_BLOCKED="Co-Authored-By Claude-Session"

die() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    exit 2
}

usage() {
    cat <<'EOF'
Usage: trailer-guard.sh [options] COMMIT_MSG_FILE
       trailer-guard.sh [options] --validate

Where the policy comes from (first match wins):
  --policy FILE        this policy file
  --policy-rev REV     .trailer-guard as committed in REV (what CI uses)
  .trailer-guard       at the top of the current repository
  trailerguard.policy  git config setting: path to a personal policy file
  legacy settings      --block / --strip / --reject, or git config
                       trailerguard.block / trailerguard.mode
  built-in defaults    block Co-Authored-By and Claude-Session, reject

Options:
  --validate           check the policy and print it in .trailer-guard syntax
  --ci                 check only: never modify the message (mode=strip acts
                       as reject)
  --block PATTERN      legacy: block a trailer name ('*' is a wildcard);
                       repeatable, replaces the defaults
  --strip, --reject    legacy: choose the mode
  -h, --help           show this help

Interactive repair (reject mode, at a terminal): instead of only rejecting,
offer to remove the blocked trailers, edit the message, or abort. Controlled by
TRAILER_GUARD_INTERACTIVE or git config trailerguard.interactive:
auto (default: only when stderr is a terminal), true, false.

Exit status: 0 allowed, 1 blocked, 2 usage or policy error.
EOF
}

# --- arguments ---------------------------------------------------------------

opt_policy=""
opt_policy_rev=""
opt_validate=0
opt_ci=0
legacy_flags=0
legacy_blocked=""
legacy_mode=""
msg_file=""

check_pattern() {   # $1 = where it came from, $2 = pattern
    case $2 in
        "" | *[!A-Za-z0-9*-]*)
            die "$1: invalid pattern '$2' (use letters, digits, '-' and '*')" ;;
    esac
}

need_value() {
    [ $# -ge 2 ] || die "$1 needs a value"
}

while [ $# -gt 0 ]; do
    case $1 in
        --policy) need_value "$@"; opt_policy=$2; shift ;;
        --policy=*) opt_policy=${1#*=} ;;
        --policy-rev) need_value "$@"; opt_policy_rev=$2; shift ;;
        --policy-rev=*) opt_policy_rev=${1#*=} ;;
        --validate) opt_validate=1 ;;
        --ci) opt_ci=1 ;;
        --verbatim) ;;   # 1.0 option, no longer needed: kept so old callers work
        --block)
            need_value "$@"
            check_pattern --block "$2"
            legacy_blocked="$legacy_blocked $2"; legacy_flags=1; shift ;;
        --block=*)
            check_pattern --block "${1#*=}"
            legacy_blocked="$legacy_blocked ${1#*=}"; legacy_flags=1 ;;
        --strip) legacy_mode=strip; legacy_flags=1 ;;
        --reject) legacy_mode=reject; legacy_flags=1 ;;
        -h | --help) usage; exit 0 ;;
        --) shift; break ;;
        -*) die "unknown option: $1 (see --help)" ;;
        *) msg_file=$1 ;;
    esac
    shift
done
[ $# -gt 0 ] && msg_file=$1

[ -z "$opt_policy" ] || [ -z "$opt_policy_rev" ] || die "use either --policy or --policy-rev, not both"

# --- policy loading ----------------------------------------------------------
# Result: P_SOURCE, P_MODE (reject|strip), P_CASE (true|false),
#         P_BLOCKED, P_ALLOWED, P_IGNORE (space-separated patterns)

src_kind=""
src_ref=""

pcfg() {   # git config, reading only the policy source being loaded
    if [ "$src_kind" = blob ]; then
        git config --blob "$src_ref" "$@"
    else
        git config --file "$src_ref" "$@"
    fi
}

add_patterns() {   # $1 = where, $2 = newline-separated values; sets $patterns
    patterns=""
    while IFS= read -r p; do
        check_pattern "$1" "$p"
        patterns="$patterns $p"
    done <<EOF
$2
EOF
}

get_scalar() {   # $1 = key; sets $val ("" if unset)
    val=""
    count=$(( $(pcfg --get-all "policy.$1" 2>/dev/null | wc -l) ))
    [ "$count" -le 1 ] || die "$P_SOURCE: policy.$1 is set $count times, set it once"
    [ "$count" -eq 1 ] || return 0
    val=$(pcfg --get "policy.$1")
    [ -n "$val" ] || die "$P_SOURCE: policy.$1 needs a value"
}

get_list() {   # $1 = key; sets $patterns
    patterns=""
    vals=$(pcfg --get-all "policy.$1" 2>/dev/null) || return 0
    add_patterns "$P_SOURCE: policy.$1" "$vals"
}

load_policy_file() {   # $1 = file|blob, $2 = path or REV:path, $3 = description
    src_kind=$1
    src_ref=$2
    P_SOURCE=$3

    keys=$(pcfg --name-only --list 2>&1) || die "$P_SOURCE: not a valid policy file: $keys"
    bad=$(printf '%s\n' "$keys" | awk 'NF && !/^policy\.(version|mode|blocked|allowed|ignore|casesensitive)$/ { print; exit }')
    [ -z "$bad" ] || die "$P_SOURCE: unknown setting '$bad' (known: policy.version, mode, blocked, allowed, ignore, caseSensitive)"

    get_scalar version
    [ -n "$val" ] || die "$P_SOURCE: policy.version is required (add: version = $POLICY_VERSION)"
    [ "$val" = "$POLICY_VERSION" ] ||
        die "$P_SOURCE: policy version '$val' is not supported (this trailer-guard supports version $POLICY_VERSION; upgrade it)"

    get_scalar mode
    P_MODE=${val:-reject}
    case $P_MODE in
        reject | strip) ;;
        *) die "$P_SOURCE: policy.mode must be 'reject' or 'strip', got '$P_MODE'" ;;
    esac

    get_scalar caseSensitive
    if [ -n "$val" ]; then
        P_CASE=$(pcfg --type=bool --get policy.caseSensitive 2>&1) ||
            die "$P_SOURCE: policy.caseSensitive must be true or false, got '$val'"
    fi

    get_list blocked; P_BLOCKED=$patterns
    get_list allowed; P_ALLOWED=$patterns
    get_list ignore;  P_IGNORE=$patterns
    [ -n "$P_BLOCKED" ] || die "$P_SOURCE: policy.blocked is empty, list at least one trailer name"
}

load_legacy() {
    used=""
    if [ -n "$legacy_blocked" ]; then
        P_BLOCKED=$legacy_blocked; used="--block"
    elif cfg=$(git config --get-all trailerguard.block 2>/dev/null); then
        add_patterns "git config trailerguard.block" "$cfg"
        P_BLOCKED=$patterns; used="git config trailerguard.block"
    else
        P_BLOCKED=$DEFAULT_BLOCKED
    fi

    if [ -n "$legacy_mode" ]; then
        P_MODE=$legacy_mode; used="${used:+$used, }--$legacy_mode"
    elif P_MODE=$(git config --get trailerguard.mode 2>/dev/null); then
        used="${used:+$used, }git config trailerguard.mode"
    else
        P_MODE=reject
    fi
    case $P_MODE in
        reject | strip) ;;
        *) die "trailerguard.mode must be 'reject' or 'strip', got '$P_MODE'" ;;
    esac

    if [ -n "$used" ]; then P_SOURCE="legacy settings ($used)"; else P_SOURCE="built-in defaults"; fi
}

resolve_policy() {
    P_SOURCE="" P_MODE=reject P_CASE=false P_BLOCKED="" P_ALLOWED="" P_IGNORE=""

    if [ -n "$opt_policy" ]; then
        [ -f "$opt_policy" ] || die "policy file not found: $opt_policy"
        load_policy_file file "$opt_policy" "$opt_policy"
    elif [ -n "$opt_policy_rev" ]; then
        git rev-parse --verify --quiet "$opt_policy_rev^{commit}" >/dev/null ||
            die "--policy-rev: '$opt_policy_rev' is not a commit in this repository"
        if git cat-file -e "$opt_policy_rev:$POLICY_NAME" 2>/dev/null; then
            load_policy_file blob "$opt_policy_rev:$POLICY_NAME" \
                "$POLICY_NAME at $(git rev-parse --short "$opt_policy_rev")"
        fi
    else
        top=$(git rev-parse --show-toplevel 2>/dev/null) || top=""
        if [ -n "$top" ] && [ -f "$top/$POLICY_NAME" ]; then
            load_policy_file file "$top/$POLICY_NAME" "$POLICY_NAME (repository)"
        fi
        # A personal policy only applies on this machine, so CI (--policy-rev) skips it.
        if [ -z "$P_SOURCE" ]; then
            personal=$(git config --type=path --get trailerguard.policy 2>/dev/null) || personal=""
            if [ -n "$personal" ]; then
                [ -f "$personal" ] || die "git config trailerguard.policy points to a missing file: $personal"
                load_policy_file file "$personal" "$personal (git config trailerguard.policy)"
            fi
        fi
    fi

    if [ -n "$P_SOURCE" ]; then
        [ "$legacy_flags" -eq 0 ] ||
            die "--block/--strip/--reject cannot be combined with a policy file ($P_SOURCE); put those settings in the file"
    else
        load_legacy
    fi
}

print_policy() {
    printf '# Effective trailer-guard policy\n# source: %s\n[policy]\n' "$P_SOURCE"
    printf '\tversion = %s\n\tmode = %s\n\tcaseSensitive = %s\n' "$POLICY_VERSION" "$P_MODE" "$P_CASE"
    for p in $P_BLOCKED; do printf '\tblocked = %s\n' "$p"; done
    for p in $P_ALLOWED; do printf '\tallowed = %s\n' "$p"; done
    for p in $P_IGNORE; do printf '\tignore = %s\n' "$p"; done
}

# --- message scan --------------------------------------------------------------
# A trailer line starts in column 1 with a token (letter or digit, then letters,
# digits, '-'), optional blanks, then ':'. That is git's own trailer shape: an
# indented line is a continuation, not a trailer. It also means diff lines
# below a `git commit -v` scissors line (' ', '+', '-' prefixes) never match,
# and neither do comment lines.
#
# For each trailer line, by name:
#   matches an ignore pattern   -> the whole message is exempt
#   matches an allowed pattern  -> fine (allowed wins over blocked)
#   matches a blocked pattern   -> violation
#
# reject mode prints "exempt<TAB>NAME", or "LINENO<TAB>PATTERN<TAB>LINE" per hit.
# strip mode prints the message without the violating lines.

scan() {
    cs=0
    [ "$P_CASE" = true ] && cs=1
    awk -v blocked="$P_BLOCKED" -v allowed="$P_ALLOWED" -v ignore="$P_IGNORE" \
        -v cs="$cs" -v mode="$1" '
    function compile(list, orig, re,    n, i, p) {
        n = split(list, orig, " ")
        for (i = 1; i <= n; i++) {
            p = cs ? orig[i] : tolower(orig[i])
            gsub(/\*/, "[A-Za-z0-9-]*", p)
            re[i] = "^" p "$"
        }
        return n
    }
    function first_match(key, re, n,    i) {
        for (i = 1; i <= n; i++) if (key ~ re[i]) return i
        return 0
    }
    BEGIN {
        nb = compile(blocked, b_orig, b_re)
        na = compile(allowed, a_orig, a_re)
        ni = compile(ignore, i_orig, i_re)
        exempt = ""
    }
    {
        text[NR] = $0
        if (match($0, /^[A-Za-z0-9][A-Za-z0-9-]*[ \t]*:/)) {
            name = substr($0, 1, RLENGTH - 1)
            sub(/[ \t]+$/, "", name)
            key = cs ? name : tolower(name)
            if (exempt == "" && first_match(key, i_re, ni)) exempt = name
            if (!first_match(key, a_re, na)) {
                k = first_match(key, b_re, nb)
                if (k) hit[NR] = b_orig[k]
            }
        }
    }
    END {
        if (mode == "strip") {
            for (l = 1; l <= NR; l++) if (exempt != "" || !(l in hit)) print text[l]
        } else if (exempt != "") {
            printf "exempt\t%s\n", exempt
        } else {
            for (l = 1; l <= NR; l++) if (l in hit) printf "%d\t%s\t%s\n", l, hit[l], text[l]
        }
    }' "$msg_file"
}


# --- interactive remediation ---------------------------------------------------
# When a person is at a terminal, offer to fix the message instead of only
# rejecting it. Never used by CI (--ci), and never when nobody can answer: git
# runs hooks with stdin from /dev/null, so the menu talks to the terminal
# directly through /dev/tty.
#
#   TRAILER_GUARD_INTERACTIVE / git config trailerguard.interactive:
#     auto (default)  only when stderr is a terminal and /dev/tty can be opened
#     true / false    always / never
#   TRAILER_GUARD_TTY_IN, TRAILER_GUARD_TTY_OUT: terminal to use (default
#     /dev/tty); for tests and automation.

tty_in=${TRAILER_GUARD_TTY_IN:-/dev/tty}
tty_out=${TRAILER_GUARD_TTY_OUT:-/dev/tty}

want_interactive() {
    [ "$opt_ci" -eq 0 ] || return 1
    setting=${TRAILER_GUARD_INTERACTIVE:-}
    [ -n "$setting" ] || setting=$(git config --get trailerguard.interactive 2>/dev/null) || setting=auto
    case $(printf '%s' "$setting" | tr '[:upper:]' '[:lower:]') in
        0 | false | no | off | never) return 1 ;;
        1 | true | yes | on | always) ;;
        *) [ -t 2 ] || return 1 ;;   # auto (or unrecognised): only for a person at a terminal
    esac
    # Probe in subshells: in a POSIX shell (dash, bash --posix) a failed
    # redirection on a special built-in such as ':' or 'exec' exits the whole
    # script, so only open fd 3 for real once we know it will work.
    ( : < "$tty_in" ) 2>/dev/null || return 1
    ( : >> "$tty_out" ) 2>/dev/null || return 1
    exec 3< "$tty_in"
    return 0
}

strip_message() {   # rewrite $msg_file without the blocked lines; true if it changed
    tmp="$msg_file.trailer-guard.$$"
    scan strip > "$tmp" || { rm -f "$tmp"; die "failed to process $msg_file"; }
    if cmp -s "$tmp" "$msg_file"; then
        rm -f "$tmp"
        return 1
    fi
    cat "$tmp" > "$msg_file"   # keep the original file (and its permissions)
    rm -f "$tmp"
    return 0
}

tab=$(printf '\t')

print_hits() {
    printf '%s\n' "$hits" | while IFS="$tab" read -r num pattern text; do
        printf '    line %s: %s   [blocked: %s]\n' "$num" "$text" "$pattern"
    done
}

editor_command() {
    # Inside commit-msg, git sets GIT_EDITOR=: when it is not opening an editor
    # itself (git commit -m / -F). That means "no editor this time", not "the
    # user's editor is ':'", so look past it to core.editor, VISUAL, EDITOR.
    if [ "${GIT_EDITOR-}" = ":" ]; then
        ed=$(unset GIT_EDITOR; git var GIT_EDITOR 2>/dev/null) || ed=""
    else
        ed=$(git var GIT_EDITOR 2>/dev/null) || ed=""
    fi
    [ -n "$ed" ] && [ "$ed" != ":" ] || ed=vi
    printf '%s\n' "$ed"
}

edit_message() {
    ed=$(editor_command)
    printf 'Opening %s ...\n' "$ed" >> "$tty_out"
    # Same invocation as git: the editor string may carry arguments ("code --wait").
    sh -c "$ed \"\$@\"" "$ed" "$msg_file" <&3 >> "$tty_out" 2>&1 ||
        printf 'The editor exited with an error.\n' >> "$tty_out"
}

remediate() {   # 0 = message fixed, go ahead; 1 = abort
    while :; do
        count=$(( $(printf '%s\n' "$hits" | wc -l) ))
        {
            printf '\n%s: found %d blocked trailer(s):\n\n' "$PROG" "$count"
            print_hits
            printf '\nPolicy: %s\n\n' "$P_SOURCE"
            printf '  [1] Remove blocked trailers and commit\n'
            printf '  [2] Edit commit message\n'
            printf '  [3] Abort\n\n'
        } >> "$tty_out"

        choice=""
        while :; do
            printf 'Choose 1, 2 or 3: ' >> "$tty_out"
            if ! IFS= read -r choice <&3; then
                printf '\n' >> "$tty_out"
                return 1   # end of input: nobody is answering
            fi
            choice=$(printf '%s' "$choice" | tr -d ' \r')
            case $choice in
                1 | 2 | 3) break ;;
                *) printf 'Please type 1, 2 or 3.\n' >> "$tty_out" ;;
            esac
        done

        case $choice in
            1)
                strip_message
                printf 'Removed %d blocked trailer line(s).\n' "$count" >> "$tty_out" ;;
            2)
                edit_message ;;
            3)
                return 1 ;;
        esac

        hits=$(scan reject) || die "failed to read $msg_file"
        case $hits in "" | exempt*) return 0 ;; esac
        printf '\nThe message still has blocked trailers.\n' >> "$tty_out"
    done
}

# --- main ----------------------------------------------------------------------

resolve_policy

if [ "$opt_validate" -eq 1 ]; then
    print_policy
    exit 0
fi

[ -n "$msg_file" ] || { usage >&2; exit 2; }
[ -f "$msg_file" ] || die "commit message file not found: $msg_file"

if [ "$P_MODE" = strip ] && [ "$opt_ci" -eq 0 ]; then
    if strip_message; then
        printf '%s: removed blocked trailer line(s) from the commit message.\n' "$PROG" >&2
    fi
    exit 0
fi

hits=$(scan reject) || die "failed to read $msg_file"
case $hits in "" | exempt*) exit 0 ;; esac

if want_interactive; then
    if remediate; then
        exit 0
    fi
    {
        printf '%s: commit aborted.\n' "$PROG"
        printf 'Your message is saved. To reuse it:\n'
        printf '    git commit -e -F "$(git rev-parse --git-dir)/COMMIT_EDITMSG"\n'
    } >&2
    exit 1
fi

{
    printf '%s: commit rejected, the message contains blocked trailer line(s):\n\n' "$PROG"
    print_hits
    printf '\nPolicy: %s\n' "$P_SOURCE"
    if [ "$opt_ci" -eq 0 ]; then
        printf 'Remove those lines and commit again. To reuse your message:\n'
        printf '    git commit -e -F "$(git rev-parse --git-dir)/COMMIT_EDITMSG"\n'
    fi
} >&2
exit 1
