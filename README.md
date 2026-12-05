# commit-trailer-guard

A `commit-msg` git hook that rejects commit messages containing trailer lines
you don't want in your history: by default `Co-Authored-By:` and
`Claude-Session:`. The check runs on your machine, so the commit is never
created. It ships with a GitHub Action that enforces the same rule on the
server, where it can't be skipped.

```text
$ git commit -m "Fix parser" -m "Co-Authored-By: Bot <bot@example.com>"
trailer-guard: commit rejected, the message contains blocked trailer line(s):

    line 3: Co-Authored-By: Bot <bot@example.com>

Blocked names: Co-Authored-By, Claude-Session
Remove those lines and commit again. To reuse your message:
    git commit -e -F "$(git rev-parse --git-dir)/COMMIT_EDITMSG"
```

- Plain POSIX `sh` + `awk`: runs on Linux, macOS and Windows (Git for Windows ships `sh`).
- Matches **trailer lines only**, case-insensitively. A sentence like
  "remove Co-Authored-By handling" is fine.
- Ignores comment lines and everything below the `git commit -v` scissors line.
- Choose your own list of names, or **strip** the lines instead of rejecting.

## Install

Pick the option that fits. They can be combined.

### 1. pre-commit framework (recommended for teams)

Add to `.pre-commit-config.yaml` in your repository:

```yaml
repos:
  - repo: https://github.com/yashraghav25/commit-trailer-guard
    rev: v1.0.0
    hooks:
      - id: trailer-guard
        # args: [--block, Co-Authored-By, --block, Generated-By]   # custom list
        # args: [--strip]                                          # strip instead of reject
```

Then each person runs this once:

```sh
pre-commit install --hook-type commit-msg
```

### 2. Installer script (no extra tools)

```sh
git clone https://github.com/yashraghav25/commit-trailer-guard
sh commit-trailer-guard/install.sh --repo path/to/your/repo   # one repository
sh commit-trailer-guard/install.sh --global                   # every repository on this machine
```

On Windows you can use PowerShell instead. The wrapper finds Git's `sh` for you:

```powershell
.\commit-trailer-guard\install.ps1 --global
```

What the installer does:

- **Repo mode** copies the guard into `.git/hooks/`. If you already have a
  `commit-msg` hook, it is renamed to `commit-msg.local` and still runs after the guard.
- **Global mode** sets `git config --global core.hooksPath ~/.config/commit-trailer-guard/hooks`.
  Normally a global `core.hooksPath` switches off every repository's own
  `.git/hooks`. The installed dispatchers avoid that by forwarding to each
  repository's own hooks (`pre-commit`, `pre-push`, and the others).
  Repositories that set their own `core.hooksPath` (husky, lefthook) override
  the global one; use option 1 or repo mode there. The installer refuses to
  replace a global `core.hooksPath` you already have unless you pass `--force`.
- Remove it with the same command plus `--uninstall`. Your original hooks are restored.

### 3. CI enforcement (GitHub Actions)

Local hooks can be skipped (`git commit --no-verify`), deleted, or never
installed. To actually block such commits from reaching your main branch, add
`.github/workflows/commit-trailer-guard.yml`:

```yaml
name: commit-trailer-guard
on:
  pull_request:
  push:
    branches: [main]
jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - uses: yashraghav25/commit-trailer-guard@v1
        # with:
        #   block: Co-Authored-By, Claude-Session, Generated-By
```

Then mark the check as **required** in your branch protection settings.
Other CI systems can call the script directly:

```sh
sh hooks/check-range.sh "$BASE_SHA" "$HEAD_SHA"
```

## Configuration

From highest to lowest priority:

| Where | Blocked names | Mode |
|---|---|---|
| Hook arguments | `--block NAME` (repeatable; replaces the defaults) | `--strip` / `--reject` |
| `git config` (repo or `--global`) | `git config --add trailerguard.block NAME` | `git config trailerguard.mode strip` |
| Built-in defaults | `Co-Authored-By`, `Claude-Session` | `reject` |

Installer users (option 2) configure the hook with `git config`, because git
calls the hook without arguments.

## What this can and cannot stop

| Situation | Local hook | CI check |
|---|---|---|
| A tool or person adds a trailer during `git commit` | blocked | blocked |
| `git commit --no-verify` | **not blocked** | blocked |
| Commits made in the GitHub web editor | not run | blocked |
| `Co-authored-by` lines GitHub adds when it squash-merges | not run | **not blocked**: they are added at merge time, after CI has run |
| `git commit --amend` that keeps an existing trailer | blocked | blocked |
| Cherry-pick or rebase of commits that already have the trailer | **not run** (git skips `commit-msg` there) | blocked |

If the lines come from an AI coding tool, also turn the attribution off at the
source. Claude Code, for example, has an attribution setting in its
`settings.json`; see the Claude Code settings documentation. The hook then
catches anything that still gets through.

## Development

```sh
sh tests/run.sh
```

The tests use a temporary `HOME`, so they never change your real git config.
CI runs them on Linux, macOS and Windows.

## Publishing your copy

1. Replace `OWNER` in this README and in `examples/` with your GitHub user or organisation.
2. Make sure the scripts are committed as executable (required by pre-commit's `language: script`).
   On Windows, git doesn't record this on its own:

   ```sh
   git add --chmod=+x hooks/trailer-guard.sh hooks/check-range.sh install.sh tests/run.sh
   ```

3. Push to GitHub, then tag a release (`git tag v1.0.0 && git push --tags`) and a
   moving major tag (`git tag -f v1 && git push -f origin v1`) for `uses: ...@v1`.
4. Optional: publish the action to the GitHub Marketplace from the release page.

## License

MIT
