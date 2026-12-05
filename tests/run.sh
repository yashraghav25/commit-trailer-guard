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
msg 'Fix bug\n\n   Co-Authored-By : x\n'
expect 1 "leading/inner whitespace still rejected" -- sh "$GUARD" "$WORK/msg"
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
msg 'Fix bug\n# ------------------------ >8 ------------------------\n+Co-Authored-By: x\nCo-Authored-By: diff context\n'
expect 0 "text below scissors line ignored" -- sh "$GUARD" "$WORK/msg"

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

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
