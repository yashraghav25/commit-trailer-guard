#!/bin/sh
# Check every commit message in a git range with trailer-guard.sh (for CI).
#
# Usage: check-range.sh [--block NAME]... BASE HEAD
#   Checks the commits reachable from HEAD but not from BASE.
#   If BASE is empty or all zeros (a newly pushed branch), only HEAD is checked.
# Exit status: 0 if all commits pass, 1 if any commit has a blocked trailer.

set -u

here=$(cd "$(dirname "$0")" && pwd)
guard="$here/trailer-guard.sh"

block_args=""
while [ $# -gt 2 ]; do
    case $1 in
        --block) block_args="$block_args --block $2"; shift 2 ;;
        *) printf 'check-range: unknown argument: %s\n' "$1" >&2; exit 2 ;;
    esac
done
[ $# -eq 2 ] || { printf 'Usage: check-range.sh [--block NAME]... BASE HEAD\n' >&2; exit 2; }
base=$1
head=$2

case $base in
    "" | *[!0]*) ;;
    *) base="" ;;   # all zeros: new branch, no previous tip
esac

if [ -n "$base" ]; then
    commits=$(git rev-list --no-merges "$base..$head") || exit 2
else
    commits=$(git rev-parse --verify "$head^{commit}") || exit 2
fi

if [ -z "$commits" ]; then
    echo "check-range: no commits to check"
    exit 0
fi

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
failed=0
count=0
for sha in $commits; do
    count=$((count + 1))
    git log -1 --format=%B "$sha" > "$tmp"
    # --verbatim: in a stored commit, '#' lines are real content, not comments.
    # shellcheck disable=SC2086
    if ! out=$(sh "$guard" --reject --verbatim $block_args "$tmp" 2>&1); then
        failed=$((failed + 1))
        printf '\n%s %s\n' "$(git log -1 --format='%h' "$sha")" "$(git log -1 --format='%s' "$sha")"
        printf '%s\n' "$out" | sed -n 's/^    line/  line/p'
    fi
done

if [ "$failed" -gt 0 ]; then
    printf '\ncheck-range: %d of %d commit(s) contain blocked trailers.\n' "$failed" "$count"
    printf 'Reword them (git rebase -i, then "reword") and force-push.\n'
    exit 1
fi
printf 'check-range: %d commit(s) checked, all clean.\n' "$count"
