#!/bin/sh
# Check every commit message in a git range against the trailer-guard policy.
# Works in any CI system that can run sh and git.
#
# Usage: check-range.sh [--policy-rev REV | --policy FILE] [--block NAME]... BASE HEAD
#
#   Checks the commits reachable from HEAD but not from BASE (merges skipped).
#   If BASE is empty or all zeros (a newly pushed branch), only HEAD is checked.
#
#   The policy is .trailer-guard as committed in BASE (or in HEAD when there is
#   no BASE), never the working tree, so a pull request cannot loosen the
#   policy that is checking it. --policy-rev or --policy override that.
#
# Exit status: 0 all commits pass, 1 a commit is blocked, 2 usage or policy error.

set -u
set -f

here=$(cd "$(dirname "$0")" && pwd)
guard="$here/trailer-guard.sh"

usage() {
    printf 'Usage: check-range.sh [--policy-rev REV | --policy FILE] [--block NAME]... BASE HEAD\n' >&2
    exit 2
}

policy_rev=""
policy_file=""
block_args=""
while [ $# -gt 2 ]; do
    case $1 in
        --policy-rev) policy_rev=$2; shift 2 ;;
        --policy) policy_file=$2; shift 2 ;;
        --block)
            case $2 in *[!A-Za-z0-9*-]* | "")
                printf 'check-range: invalid --block pattern: %s\n' "$2" >&2; exit 2 ;;
            esac
            block_args="$block_args --block $2"; shift 2 ;;
        *) printf 'check-range: unknown argument: %s\n' "$1" >&2; usage ;;
    esac
done
[ $# -eq 2 ] || usage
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
[ -n "$policy_rev" ] || policy_rev=${base:-$head}

guard_call() {
    # shellcheck disable=SC2086
    if [ -n "$policy_file" ]; then
        sh "$guard" --policy "$policy_file" $block_args "$@"
    else
        sh "$guard" --policy-rev "$policy_rev" $block_args "$@"
    fi
}

# Validate the policy once, up front; a broken policy is an error, not a pass.
policy=$(guard_call --validate) || exit 2
printf 'check-range: policy from %s\n' "$(printf '%s\n' "$policy" | sed -n 's/^# source: //p')"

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
    out=$(guard_call --ci "$tmp" 2>&1)
    case $? in
        0) ;;
        1)
            failed=$((failed + 1))
            printf '\n%s %s\n' "$(git log -1 --format='%h' "$sha")" "$(git log -1 --format='%s' "$sha")"
            printf '%s\n' "$out" | sed -n 's/^    line/  line/p' ;;
        *)
            printf '%s\n' "$out" >&2
            exit 2 ;;
    esac
done

if [ "$failed" -gt 0 ]; then
    printf '\ncheck-range: %d of %d commit(s) contain blocked trailers.\n' "$failed" "$count"
    printf 'Reword them (git rebase -i, then "reword") and force-push.\n'
    exit 1
fi
printf 'check-range: %d commit(s) checked, all clean.\n' "$count"
