#!/bin/sh
# Install commit-trailer-guard as a plain git hook (no pre-commit framework needed).
#
#   sh install.sh                    install into the git repo in the current folder
#   sh install.sh --repo PATH        install into the git repo at PATH
#   sh install.sh --global           install for every repo on this machine
#   sh install.sh --uninstall [...]  remove it again (same scope flags)
#
# Existing hooks are preserved and still run:
#   repo mode:   an existing commit-msg hook is kept as commit-msg.local
#   global mode: each repo's own .git/hooks/<name> hooks are chained, because a
#                global core.hooksPath would otherwise switch them off

set -eu

MARKER="managed by commit-trailer-guard"
GLOBAL_CFG="~/.config/commit-trailer-guard/hooks"   # stored literally; git expands ~
GLOBAL_DIR="$HOME/.config/commit-trailer-guard/hooks"
# Client-side hooks that the global dispatcher forwards to each repo's own hooks.
CHAIN_HOOKS="applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit
prepare-commit-msg commit-msg post-commit pre-rebase post-checkout post-merge pre-push
post-rewrite pre-auto-gc"

SRC_DIR=$(cd "$(dirname "$0")" && pwd)
GUARD="$SRC_DIR/hooks/trailer-guard.sh"

say() { printf 'commit-trailer-guard: %s\n' "$1"; }
die() { printf 'commit-trailer-guard: error: %s\n' "$1" >&2; exit 1; }

usage() {
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
}

scope=repo
repo=.
action=install
force=0

while [ $# -gt 0 ]; do
    case $1 in
        --global) scope=global ;;
        --repo) [ $# -ge 2 ] || die "--repo needs a path"; repo=$2; shift ;;
        --uninstall) action=uninstall ;;
        --force) force=1 ;;
        -h | --help) usage; exit 0 ;;
        *) die "unknown argument: $1 (see --help)" ;;
    esac
    shift
done

[ -f "$GUARD" ] || die "cannot find $GUARD (run install.sh from a full copy of the project)"

# --- hook file contents --------------------------------------------------------

write_repo_dispatcher() {
    cat > "$1" <<EOF
#!/bin/sh
# commit-msg hook, $MARKER.
# Remove with: sh install.sh --uninstall
dir=\$(dirname "\$0")
sh "\$dir/trailer-guard.sh" "\$@" || exit \$?
if [ -f "\$dir/commit-msg.local" ]; then
    exec "\$dir/commit-msg.local" "\$@"
fi
exit 0
EOF
    chmod +x "$1"
}

write_global_dispatcher() {
    cat > "$1" <<EOF
#!/bin/sh
# Global git hook, $MARKER.
# Runs the trailer guard for commit-msg, then the repository's own hook of the
# same name (a global core.hooksPath would otherwise skip it).
# Remove with: sh install.sh --global --uninstall
name=\$(basename "\$0")
dir=\$(dirname "\$0")
if [ "\$name" = commit-msg ]; then
    sh "\$dir/trailer-guard.sh" "\$@" || exit \$?
fi
common=\$(git rev-parse --git-common-dir 2>/dev/null) || exit 0
own="\$common/hooks/\$name"
if [ -f "\$own" ] && [ -x "\$own" ]; then
    exec "\$own" "\$@"
fi
exit 0
EOF
    chmod +x "$1"
}

# --- repo scope ----------------------------------------------------------------

repo_hooks_dir() {
    git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || die "'$repo' is not inside a git repository"
    local_path=$(git -C "$repo" config --local --get core.hooksPath || true)
    if [ -n "$local_path" ]; then
        say "this repo sets core.hooksPath=$local_path, using that folder"
        git -C "$repo" rev-parse --path-format=absolute --git-path hooks
    else
        # Ignore any global core.hooksPath: we want this repo's own hooks folder.
        printf '%s/hooks\n' "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)"
    fi
}

repo_install() {
    hooks=$(repo_hooks_dir)
    mkdir -p "$hooks"
    if [ -f "$hooks/commit-msg" ] && ! grep -q "$MARKER" "$hooks/commit-msg"; then
        [ -e "$hooks/commit-msg.local" ] &&
            die "both commit-msg and commit-msg.local exist in $hooks; combine them by hand first"
        mv "$hooks/commit-msg" "$hooks/commit-msg.local"
        say "kept your existing commit-msg hook as commit-msg.local (it still runs)"
    fi
    cp "$GUARD" "$hooks/trailer-guard.sh"
    chmod +x "$hooks/trailer-guard.sh"
    write_repo_dispatcher "$hooks/commit-msg"
    say "installed in $hooks"

    global_now=$(git config --global --get core.hooksPath || true)
    if [ -n "$global_now" ] && [ -z "$(git -C "$repo" config --local --get core.hooksPath || true)" ]; then
        say "warning: global core.hooksPath=$global_now is set, so git ignores this repo's hooks folder."
        say "         Either use 'sh install.sh --global' or unset the global core.hooksPath."
    fi
}

repo_uninstall() {
    hooks=$(repo_hooks_dir)
    if [ -f "$hooks/commit-msg" ] && grep -q "$MARKER" "$hooks/commit-msg"; then
        rm -f "$hooks/commit-msg" "$hooks/trailer-guard.sh"
        if [ -f "$hooks/commit-msg.local" ]; then
            mv "$hooks/commit-msg.local" "$hooks/commit-msg"
            say "restored your original commit-msg hook"
        fi
        say "removed from $hooks"
    else
        say "not installed in $hooks, nothing to do"
    fi
}

# --- global scope --------------------------------------------------------------

global_install() {
    current=$(git config --global --get core.hooksPath || true)
    if [ -n "$current" ] && [ "$current" != "$GLOBAL_CFG" ] && [ "$force" -eq 0 ]; then
        die "global core.hooksPath is already '$current'.
  Re-run with --force to replace it (hooks in that folder will stop running),
  or copy hooks/trailer-guard.sh into that folder and call it from its commit-msg."
    fi
    mkdir -p "$GLOBAL_DIR"
    cp "$GUARD" "$GLOBAL_DIR/trailer-guard.sh"
    chmod +x "$GLOBAL_DIR/trailer-guard.sh"
    for h in $CHAIN_HOOKS; do
        write_global_dispatcher "$GLOBAL_DIR/$h"
    done
    git config --global core.hooksPath "$GLOBAL_CFG"
    say "installed globally in $GLOBAL_DIR (git config --global core.hooksPath $GLOBAL_CFG)"
    say "repos that set their own core.hooksPath (husky, lefthook...) are not covered;"
    say "use the pre-commit hook or 'sh install.sh --repo PATH' there."
}

global_uninstall() {
    current=$(git config --global --get core.hooksPath || true)
    if [ "$current" = "$GLOBAL_CFG" ]; then
        git config --global --unset core.hooksPath
        say "unset global core.hooksPath"
    fi
    if [ -f "$GLOBAL_DIR/commit-msg" ] && grep -q "$MARKER" "$GLOBAL_DIR/commit-msg"; then
        for h in $CHAIN_HOOKS; do rm -f "$GLOBAL_DIR/$h"; done
        rm -f "$GLOBAL_DIR/trailer-guard.sh"
        rmdir "$GLOBAL_DIR" 2>/dev/null || true
        say "removed $GLOBAL_DIR"
    else
        say "no global install found"
    fi
}

case "$scope-$action" in
    repo-install) repo_install ;;
    repo-uninstall) repo_uninstall ;;
    global-install) global_install ;;
    global-uninstall) global_uninstall ;;
esac
