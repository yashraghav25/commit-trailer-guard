#!/bin/sh
# Test suite for commit-trailer-guard. Run from anywhere: sh tests/run.sh
# Uses a throwaway HOME so global installs never touch your real git config.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
GUARD="$ROOT/hooks/trailer-guard.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

export HOME="$WORK/home"
mkdir -p "$HOME"
unset GIT_CONFIG_GLOBAL XDG_CONFIG_HOME
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }

# expect STATUS DESCRIPTION -- command...
expect() {
    want=$1; desc=$2; shift 3
    "$@" > "$WORK/out" 2>&1
    got=$?
    if [ "$got" -eq "$want" ]; then ok "$desc"; else no "$desc (exit $got, wanted $want)"; sed 's/^/       /' "$WORK/out"; fi
}

msg() { printf '%b' "$1" > "$WORK/msg"; }

new_repo() {
    rm -rf "$WORK/repo"
    git init -q "$WORK/repo"
    git -C "$WORK/repo" config commit.gpgsign false
}

# Run inside a scratch repo so the guard's git config lookups have a repo.
new_repo
cd "$WORK/repo" || exit 1

echo "trailer-guard.sh: matching"
msg 'Fix bug\n\nPlain body.\n'
expect 0 "clean message passes" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\n\nCo-Authored-By: Someone <a@b.c>\n'
expect 1 "Co-Authored-By rejected" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\n\nco-authored-by: someone\n'
expect 1 "lowercase variant rejected" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\n\nClaude-Session: abc123\n'
expect 1 "Claude-Session rejected" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\n\nCo-Authored-By : x\n'
expect 1 "blank before ':' still rejected" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\n\n   Co-Authored-By: x\n'
expect 0 "indented line is not a trailer (git treats it as a continuation)" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\r\n\r\nCo-Authored-By: x\r\n'
expect 1 "CRLF message rejected" -- sh "$GUARD" "$WORK/msg"
msg 'Remove Co-Authored-By handling\n\nWe no longer add Co-Authored-By lines.\n'
expect 0 "mentions inside sentences are allowed" -- sh "$GUARD" "$WORK/msg"
msg 'Fix\n\nCo-Authored-By-Bot: x\n'
expect 0 "longer trailer name is not a match" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\n# Co-Authored-By: x\n'
expect 0 "comment lines ignored" -- sh "$GUARD" "$WORK/msg"
msg 'Fix bug\n# ------------------------ >8 ------------------------\nCo-Authored-By: x\n'
expect 1 "--verbatim does not stop at a scissors-like line" -- sh "$GUARD" --verbatim "$WORK/msg"
msg 'Fix bug\n# ------------------------ >8 ------------------------\ndiff --git a/f b/f\n+Co-Authored-By: x\n-Claude-Session: y\n Co-Authored-By: context\n'
expect 0 "diff lines below the scissors line never match" -- sh "$GUARD" "$WORK/msg"

echo "trailer-guard.sh: options"
msg 'Fix\n\nGenerated-By: tool\nCo-Authored-By: x\n'
expect 1 "--block custom name rejected" -- sh "$GUARD" --block Generated-By "$WORK/msg"
msg 'Fix\n\nCo-Authored-By: x\n'
expect 0 "--block replaces defaults" -- sh "$GUARD" --block Generated-By "$WORK/msg"
expect 2 "invalid --block name refused" -- sh "$GUARD" --block 'bad name' "$WORK/msg"
expect 2 "unknown option refused" -- sh "$GUARD" --nope "$WORK/msg"
expect 2 "missing file refused" -- sh "$GUARD" "$WORK/does-not-exist"
expect 0 "--help works" -- sh "$GUARD" --help

msg 'Fix bug\n\nBody stays.\n\nSigned-off-by: Me <m@e>\nCo-Authored-By: x\nClaude-Session: y\n'
expect 0 "--strip exits 0" -- sh "$GUARD" --strip "$WORK/msg"
if grep -qi 'co-authored-by\|claude-session' "$WORK/msg"; then no "--strip removed blocked lines"; else ok "--strip removed blocked lines"; fi
if grep -q 'Signed-off-by: Me' "$WORK/msg" && grep -q 'Body stays.' "$WORK/msg"; then ok "--strip kept other lines"; else no "--strip kept other lines"; fi

echo "trailer-guard.sh: git config"
git config trailerguard.block Generated-By
msg 'Fix\n\nGenerated-By: x\n'
expect 1 "trailerguard.block honoured" -- sh "$GUARD" "$WORK/msg"
git config --unset trailerguard.block
git config trailerguard.mode strip
msg 'Fix\n\nCo-Authored-By: x\n'
expect 0 "trailerguard.mode=strip honoured" -- sh "$GUARD" "$WORK/msg"
msg 'Fix\n\nCo-Authored-By: x\n'
expect 1 "--reject overrides config strip" -- sh "$GUARD" --reject "$WORK/msg"
git config --unset trailerguard.mode
git config core.commentChar ';'
msg 'Fix\n; Co-Authored-By: x\n'
expect 0 "custom core.commentChar respected" -- sh "$GUARD" "$WORK/msg"
git config --unset core.commentChar

echo "install.sh: repo mode"
new_repo
cd "$WORK/repo" || exit 1
printf '#!/bin/sh\necho existing-hook-ran >> "%s/existing.log"\n' "$WORK" > .git/hooks/commit-msg
chmod +x .git/hooks/commit-msg
expect 0 "install into repo" -- sh "$ROOT/install.sh"
[ -f .git/hooks/commit-msg.local ] && ok "existing hook kept as commit-msg.local" || no "existing hook kept as commit-msg.local"
echo a > a.txt && git add a.txt
expect 1 "commit with Co-Authored-By blocked" -- git commit -q -m "add a" -m "Co-Authored-By: Bot <b@b>"
expect 0 "clean commit allowed" -- git commit -q -m "add a"
grep -q existing-hook-ran "$WORK/existing.log" 2>/dev/null && ok "existing hook still runs" || no "existing hook still runs"
expect 0 "reinstall is idempotent" -- sh "$ROOT/install.sh"
[ -f .git/hooks/commit-msg.local ] && ! grep -q "managed by" .git/hooks/commit-msg.local && ok "reinstall did not clobber commit-msg.local" || no "reinstall did not clobber commit-msg.local"
expect 0 "uninstall from repo" -- sh "$ROOT/install.sh" --uninstall
grep -q existing-hook-ran .git/hooks/commit-msg && ok "original hook restored" || no "original hook restored"
echo b > b.txt && git add b.txt
expect 0 "after uninstall, trailer allowed" -- git commit -q -m "add b" -m "Co-Authored-By: Bot <b@b>"
expect 1 "install outside a repo fails" -- sh "$ROOT/install.sh" --repo "$WORK/home"

echo "install.sh: global mode"
new_repo
cd "$WORK/repo" || exit 1
printf '#!/bin/sh\necho local-pre-commit-ran >> "%s/precommit.log"\n' "$WORK" > .git/hooks/pre-commit
chmod +x .git/hooks/pre-commit
expect 0 "global install" -- sh "$ROOT/install.sh" --global
[ "$(git config --global core.hooksPath)" = "~/.config/commit-trailer-guard/hooks" ] && ok "global core.hooksPath set" || no "global core.hooksPath set"
echo c > c.txt && git add c.txt
expect 1 "global hook blocks trailer" -- git commit -q -m "add c" -m "Claude-Session: s1"
expect 0 "global hook allows clean commit" -- git commit -q -m "add c"
grep -q local-pre-commit-ran "$WORK/precommit.log" 2>/dev/null && ok "repo's own pre-commit still chained" || no "repo's own pre-commit still chained"
expect 0 "global uninstall" -- sh "$ROOT/install.sh" --global --uninstall
[ -z "$(git config --global core.hooksPath)" ] && ok "global core.hooksPath unset" || no "global core.hooksPath unset"
git config --global core.hooksPath /somewhere/else
expect 1 "refuses to replace someone else's hooksPath" -- sh "$ROOT/install.sh" --global
git config --global --unset core.hooksPath

echo "check-range.sh"
new_repo
cd "$WORK/repo" || exit 1
git commit -q --allow-empty -m "base"
base=$(git rev-parse HEAD)
git commit -q --allow-empty -m "clean one"
expect 0 "clean range passes" -- sh "$ROOT/hooks/check-range.sh" "$base" HEAD
git commit -q --allow-empty -m "dirty" -m "Co-Authored-By: x"
git commit -q --allow-empty -m "# Heading-style first line" -m "Claude-Session: y"
expect 1 "dirty range fails" -- sh "$ROOT/hooks/check-range.sh" "$base" HEAD
grep -q "2 of 3" "$WORK/out" && ok "reports both bad commits" || { no "reports both bad commits"; sed 's/^/       /' "$WORK/out"; }
expect 1 "all-zero base checks HEAD only" -- sh "$ROOT/hooks/check-range.sh" 0000000000000000000000000000000000000000 HEAD
expect 0 "--block narrows the check" -- sh "$ROOT/hooks/check-range.sh" --block Generated-By "$base" HEAD

# --- policy file -----------------------------------------------------------------

pol() { printf '[policy]\n\tversion = 1\n%b' "$1" > "${2:-.trailer-guard}"; }

echo "policy file: semantics"
new_repo
cd "$WORK/repo" || exit 1
pol '\tblocked = *-By\n\tallowed = Signed-off-by\n\tallowed = Reviewed-by\n\tignore = Merge-Generated-By\n'
msg 'x\n\nSigned-off-by: a\nReviewed-By: b\n'
expect 0 "allowed wins over a matching blocked glob" -- sh "$GUARD" "$WORK/msg"
msg 'x\n\nTested-By: a\n'
expect 1 "glob '*-By' blocks Tested-By" -- sh "$GUARD" "$WORK/msg"
grep -q 'blocked: \*-By' "$WORK/out" && ok "rejection names the matching pattern" || no "rejection names the matching pattern"
grep -q 'Policy: .trailer-guard (repository)' "$WORK/out" && ok "rejection names the policy source" || no "rejection names the policy source"
msg 'x\n\nClaude-Session: a\n'
expect 0 "policy file replaces the built-in defaults" -- sh "$GUARD" "$WORK/msg"
msg 'x\n\nCo-Authored-By: a\nMerge-Generated-By: bot\n'
expect 0 "ignore marker exempts the whole commit" -- sh "$GUARD" "$WORK/msg"
git config trailerguard.block Foo
msg 'x\n\nFoo: a\n'
expect 0 "git config trailerguard.block ignored when a policy file exists" -- sh "$GUARD" "$WORK/msg"
git config --unset trailerguard.block
expect 2 "--block conflicts with a policy file" -- sh "$GUARD" --block X "$WORK/msg"
expect 2 "--strip conflicts with a policy file" -- sh "$GUARD" --strip "$WORK/msg"

pol '\tmode = strip\n\tblocked = *-By\n\tallowed = Signed-off-by\n\tignore = Merge-Generated-By\n'
msg 'x\n\nSigned-off-by: a\nTested-By: b\n'
expect 0 "mode = strip from the file" -- sh "$GUARD" "$WORK/msg"
if grep -q 'Tested-By' "$WORK/msg" || ! grep -q 'Signed-off-by' "$WORK/msg"; then no "strip removes blocked, keeps allowed"; else ok "strip removes blocked, keeps allowed"; fi
msg 'x\n\nTested-By: b\nMerge-Generated-By: bot\n'
expect 0 "strip leaves exempt messages alone" -- sh "$GUARD" "$WORK/msg"
grep -q 'Tested-By' "$WORK/msg" && ok "exempt message unchanged" || no "exempt message unchanged"
msg 'x\n\nTested-By: b\n'
expect 1 "--ci rejects even when mode = strip" -- sh "$GUARD" --ci "$WORK/msg"
grep -q 'Tested-By' "$WORK/msg" && ok "--ci never modifies the message" || no "--ci never modifies the message"

pol '\tcaseSensitive = true\n\tblocked = Co-Authored-By\n'
msg 'x\n\nco-authored-by: a\n'
expect 0 "caseSensitive = true: other casing allowed" -- sh "$GUARD" "$WORK/msg"
msg 'x\n\nCo-Authored-By: a\n'
expect 1 "caseSensitive = true: exact casing blocked" -- sh "$GUARD" "$WORK/msg"

echo "policy file: validation"
bad_policy() {   # description, file content (after [policy] header unless it starts with '!')
    case $2 in
        !*) printf '%b' "${2#!}" > .trailer-guard ;;
        *) printf '[policy]\n%b' "$2" > .trailer-guard ;;
    esac
    expect 2 "$1" -- sh "$GUARD" --validate
}
bad_policy "missing version" '\tblocked = X\n'
bad_policy "unsupported version" '\tversion = 2\n\tblocked = X\n'
bad_policy "unknown key" '\tversion = 1\n\tblockd = X\n'
bad_policy "unknown section" '!\n[policy]\n\tversion = 1\n\tblocked = X\n[other]\n\tx = 1\n'
bad_policy "pattern with a space" '\tversion = 1\n\tblocked = Foo Bar\n'
bad_policy "pattern with regex characters" '\tversion = 1\n\tblocked = Foo.*\n'
bad_policy "mode set twice" '\tversion = 1\n\tmode = reject\n\tmode = strip\n\tblocked = X\n'
bad_policy "invalid mode" '\tversion = 1\n\tmode = warn\n\tblocked = X\n'
bad_policy "mode without a value" '\tversion = 1\n\tmode\n\tblocked = X\n'
bad_policy "invalid boolean" '\tversion = 1\n\tcaseSensitive = maybe\n\tblocked = X\n'
bad_policy "nothing blocked" '\tversion = 1\n\tallowed = X\n'
bad_policy "syntax error" '!\n[policy\n\tversion = 1\n'
grep -q 'not a valid policy file' "$WORK/out" && ok "syntax error is explained" || no "syntax error is explained"
msg 'x\n'
expect 2 "invalid policy blocks the commit (fails closed)" -- sh "$GUARD" "$WORK/msg"

echo "policy file: sources"
pol '\tmode = reject\n\tcaseSensitive = false\n\tblocked = *-By\n\tallowed = Signed-off-by\n\tignore = Merge-Generated-By\n'
sh "$GUARD" --validate > "$WORK/p1"
sh "$GUARD" --policy "$WORK/p1" --validate > "$WORK/p2"
if [ "$(grep -v '^#' "$WORK/p1")" = "$(grep -v '^#' "$WORK/p2")" ]; then ok "--validate output is itself a valid, equivalent policy"; else no "--validate output is itself a valid, equivalent policy"; diff "$WORK/p1" "$WORK/p2"; fi
rm .trailer-guard
pol '\tblocked = Personal-Trailer\n' "$WORK/personal"
git config trailerguard.policy "$WORK/personal"
msg 'x\n\nPersonal-Trailer: a\n'
expect 1 "personal policy (trailerguard.policy) applies" -- sh "$GUARD" "$WORK/msg"
pol '\tblocked = Other\n'
expect 0 "repository policy overrides the personal one" -- sh "$GUARD" "$WORK/msg"
rm .trailer-guard
git config trailerguard.policy "$WORK/missing"
expect 2 "missing personal policy file is an error" -- sh "$GUARD" "$WORK/msg"
git config --unset trailerguard.policy

pol '\tblocked = Committed-Trailer\n'
git add .trailer-guard && git commit -q -m "add policy"
pol '\tblocked = Working-Trailer\n'
msg 'x\n\nCommitted-Trailer: a\n'
expect 1 "--policy-rev reads the committed policy" -- sh "$GUARD" --policy-rev HEAD "$WORK/msg"
expect 0 "without --policy-rev the working tree policy is used" -- sh "$GUARD" "$WORK/msg"
msg 'x\n\nWorking-Trailer: a\n'
expect 0 "--policy-rev ignores working tree edits" -- sh "$GUARD" --policy-rev HEAD "$WORK/msg"
git checkout -q -- .trailer-guard
git rm -q .trailer-guard && git commit -q -m "drop policy"
msg 'x\n\nCo-Authored-By: a\n'
expect 1 "--policy-rev without a file falls back to defaults" -- sh "$GUARD" --policy-rev HEAD "$WORK/msg"
expect 2 "--policy-rev with a bad revision" -- sh "$GUARD" --policy-rev no-such-rev "$WORK/msg"

echo "check-range: policy comes from the base commit"
new_repo
cd "$WORK/repo" || exit 1
pol '\tblocked = Co-Authored-By\n'
git add .trailer-guard && git commit -q -m "policy"
base=$(git rev-parse HEAD)
pol '\tblocked = Nothing-Matches-This\n'
git add .trailer-guard && git commit -q -m "loosen policy" -m "Co-Authored-By: sneaky"
expect 1 "a PR cannot loosen the policy that checks it" -- sh "$ROOT/hooks/check-range.sh" "$base" HEAD
grep -q "policy from .trailer-guard at" "$WORK/out" && ok "check-range reports where the policy came from" || no "check-range reports where the policy came from"
expect 0 "--policy-rev HEAD opts into the new policy" -- sh "$ROOT/hooks/check-range.sh" --policy-rev HEAD "$base" HEAD
printf '[policy]\n\tblocked = X\n' > .trailer-guard
git add .trailer-guard && git commit -q --no-verify -m "break policy"
expect 2 "broken policy is an error, not a pass" -- sh "$ROOT/hooks/check-range.sh" --policy-rev HEAD "$base" HEAD

echo "parity: local hook and CI reach the same verdict"
new_repo
cd "$WORK/repo" || exit 1
sh "$ROOT/install.sh" > /dev/null
pol '\tmode = reject\n\tblocked = *-By\n\tblocked = Claude-Session\n\tallowed = Signed-off-by\n\tignore = Merge-Generated-By\n'
git add .trailer-guard && git commit -q -m "policy"
i=0
for m in \
    'Clean subject\n\nJust a body.\n' \
    'x\n\nCo-Authored-By: a <a@b>\n' \
    'x\n\nco-authored-by: a\n' \
    'x\n\nTested-By: a\n' \
    'x\n\nSigned-off-by: a\n' \
    'x\n\nSIGNED-OFF-BY: a\n' \
    'x\n\n  Co-Authored-By: indented\n' \
    'x\n\nCo-Authored-By: a\nMerge-Generated-By: bot\n' \
    'x\n# Co-Authored-By: commented\n' \
    'x\r\n\r\nClaude-Session: crlf\r\n' \
    'x\n\nCo-Authored-By : spaced\n' \
    'Mention Co-Authored-By in the subject\n' \
    'x\n# ------------------------ >8 ------------------------\n+Co-Authored-By: diff\n' \
    'x\n\nClaude-Session-Extra: longer name\n'
do
    i=$((i + 1))
    printf '%b' "$m" > "$WORK/m"
    git commit -q --allow-empty -F "$WORK/m" > /dev/null 2>&1
    local_rc=$?
    [ "$local_rc" -eq 0 ] && git reset -q HEAD~1
    git commit -q --allow-empty --no-verify -F "$WORK/m"
    sh "$ROOT/hooks/check-range.sh" HEAD~1 HEAD > /dev/null 2>&1
    ci_rc=$?
    git reset -q HEAD~1
    if [ "$local_rc" -eq "$ci_rc" ]; then ok "message $i: hook=$local_rc ci=$ci_rc"; else no "message $i: hook=$local_rc ci=$ci_rc"; fi
done

pol '\tmode = strip\n\tblocked = *-By\n\tallowed = Signed-off-by\n'
git add .trailer-guard && git commit -q -m "strip policy"
printf 'x\n\nSigned-off-by: a\nTested-By: b\n' > "$WORK/m"
expect 0 "strip mode: hook commits a cleaned message" -- git commit -q --allow-empty -F "$WORK/m"
expect 0 "strip mode: CI accepts what the hook produced" -- sh "$ROOT/hooks/check-range.sh" HEAD~1 HEAD

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
