# commit-trailer-guard

Policy-as-code for commit-message trailers. A repository declares which
trailer lines (`Co-Authored-By:`, `Claude-Session:`, `Generated-By:`, ...) it
does not accept, in a `.trailer-guard` file. That one policy is enforced by:

- a `commit-msg` hook on developer machines, so the commit is never created,
- a GitHub Action (or any CI) on the server, where the check can't be skipped.

```text
$ git commit -m "Fix parser" -m "Co-Authored-By: Bot <bot@example.com>"
trailer-guard: commit rejected, the message contains blocked trailer line(s):

    line 3: Co-Authored-By: Bot <bot@example.com>   [blocked: *-By]

Policy: .trailer-guard (repository)
Remove those lines and commit again. To reuse your message:
    git commit -e -F "$(git rev-parse --git-dir)/COMMIT_EDITMSG"
```

- At a terminal, it offers to **fix the message for you** instead of only
  rejecting it (see [Interactive repair](#interactive-repair)).
- Plain POSIX `sh` + `awk` + `git`: runs on Linux, macOS and Windows (Git for
  Windows ships `sh`). No runtime to install.
- Without a policy file it blocks `Co-Authored-By` and `Claude-Session`, as in 1.0.

## The policy file

Put `.trailer-guard` at the top of your repository and commit it:

```ini
# .trailer-guard
[policy]
	version = 1
	mode = reject              # or: strip (remove the lines instead of failing)
	caseSensitive = false      # trailer names compare case-insensitively by default

	blocked = *-By             # '*' matches any run of letters, digits and '-'
	blocked = Claude-Session
	allowed = Signed-off-by    # exceptions: allowed wins over blocked
	allowed = Reviewed-by
	ignore = Merge-Generated-By   # a commit carrying this trailer is exempt
```

The format is git config syntax: `#` comments, one `key = value` per line, and
repeat a key to add list items. It is read by **git itself**, with
`git config --file` locally and `git config --blob` in CI. trailer-guard has no
parser of its own, so there is nothing that could read the file differently in
two places.

| Key | Required | Meaning |
|---|---|---|
| `version` | yes | Policy format version. Must be `1`. A future trailer-guard that changes the meaning will bump it, and an older guard refuses a newer policy instead of guessing. |
| `mode` | no | `reject` (default) fails the commit. `strip` removes the offending lines and lets the commit through. CI always rejects. |
| `caseSensitive` | no | `false` (default) or `true`. Git treats trailer names case-insensitively. |
| `blocked` | yes, 1+ | Trailer-name patterns that are not allowed. |
| `allowed` | no | Patterns that are always fine, even if a `blocked` pattern matches. Combined with `blocked = *` this gives an allowlist. |
| `ignore` | no | If a commit contains a trailer matching one of these, the whole commit is exempt. Meant for markers that bots add. Anyone can write such a trailer, so treat it as a deliberate escape hatch. |

### Exact semantics

The same rules apply in every consumer, because they all run the same script:

1. A **trailer line** starts in column 1 with a name (a letter or digit, then
   letters, digits or `-`), optional spaces, then `:`. This is git's own
   trailer shape. Indented lines are continuations, not trailers, and lines
   inside sentences never match.
2. A **pattern** is letters, digits, `-` and `*`. It must match the whole name:
   `*-By` matches `Tested-By` but not `By-Line`.
3. For each trailer line: `ignore` match → the commit is exempt; else `allowed`
   match → fine; else `blocked` match → violation.
4. Invalid policy (unknown key, bad pattern, missing version, a key set twice,
   syntax error) → **error, exit 2**. The commit is blocked and CI fails. A
   broken policy never silently passes.

### Where the policy comes from

First match wins:

| Source | Used by |
|---|---|
| `--policy FILE` | anyone, explicitly |
| `--policy-rev REV`: `.trailer-guard` as committed in `REV` | CI (`check-range.sh` and the Action) |
| `.trailer-guard` at the top of the working tree | local hooks |
| `git config trailerguard.policy PATH`: a personal policy file | developer machines, for repositories without a policy |
| legacy: `--block` / `--strip` / `--reject`, `git config trailerguard.block` / `trailerguard.mode` | 1.0 setups |
| built-in defaults: block `Co-Authored-By`, `Claude-Session`; reject | everything else |

When a policy file applies, the legacy `git config` keys are ignored. Passing
`--block`, `--strip` or `--reject` alongside a policy file is an error, so a
repository can't end up with two policies at once.

### Inspect and validate

```sh
sh hooks/trailer-guard.sh --validate              # the policy this repo resolves to
sh hooks/trailer-guard.sh --validate --policy-rev origin/main
```

`--validate` checks the policy and prints the effective result in
`.trailer-guard` syntax, with a `# source:` line. The output is itself a valid
policy file, so `--validate > .trailer-guard` starts a policy from your
current settings.

### How local and CI stay in agreement

- **One interpreter.** The hook, pre-commit, the Action and `check-range.sh`
  all call `hooks/trailer-guard.sh`. There is no second implementation.
- **One parser.** git reads the policy file in every case.
- **Versioned format.** An installed hook older than the policy refuses it
  (exit 2) instead of interpreting it differently.
- **Trusted policy in CI.** CI reads `.trailer-guard` from the **base** commit
  (`--policy-rev`), not from the pull request. A PR that loosens the policy
  is still checked against the old one. The new policy applies once it is
  merged. To opt in earlier, set `policy-ref`.
- **Tested.** `tests/run.sh` commits a corpus of messages through the real hook
  and through CI, and asserts that both reach the same verdict.

The one place they can differ is in the safe direction. The hook sees the
message before git removes comments and the text below the `git commit -v`
scissors line, so it can be stricter than CI, never looser. With `mode = strip`,
CI also accepts what the hook committed (tested).

## Interactive repair

When you commit from a terminal and the policy's mode is `reject`, the hook
doesn't just fail. It offers to fix the message:

```text
$ git commit -m "Fix parser" -m "Co-Authored-By: Bot <b@b>" -m "Claude-Session: abc"

trailer-guard: found 2 blocked trailer(s):

    line 3: Co-Authored-By: Bot <b@b>   [blocked: Co-Authored-By]
    line 5: Claude-Session: abc   [blocked: Claude-Session]

Policy: built-in defaults

  [1] Remove blocked trailers and commit
  [2] Edit commit message
  [3] Abort

Choose 1, 2 or 3:
```

- **1** removes exactly the blocked lines and the commit goes ahead.
- **2** opens your git editor (`core.editor`, `VISUAL`, `EDITOR`), even after
  `git commit -m`. If the message still breaks the policy after you save, the
  menu comes back.
- **3** (or no answer) aborts. Your message is kept, and the hook prints how to reuse it.

The repaired message is checked again by the same rules before the commit
goes ahead, so whatever the menu lets through, CI accepts too (tested).

When the menu appears:

| Setting (`TRAILER_GUARD_INTERACTIVE` env var, or `git config trailerguard.interactive`) | Behaviour |
|---|---|
| `auto` (default) | Only when git's stderr is a terminal and `/dev/tty` can be opened. GUI clients, IDEs, scripts and the pre-commit framework (which captures output) get the plain rejection. |
| `true` | Whenever `/dev/tty` can be opened. |
| `false` | Never. Plain rejection, as in 1.1. |

The environment variable wins over git config. CI (`--ci`, `check-range.sh`,
the Action) never prompts, and `mode = strip` never needs to. This is a
personal preference, not policy, so it isn't a `.trailer-guard` key: it
doesn't change what is allowed, only how you're told.

## Install

Pick the option that fits. They can be combined, and all of them read the
same `.trailer-guard`.

### 1. pre-commit framework (recommended for teams)

Add to `.pre-commit-config.yaml` in your repository:

```yaml
repos:
  - repo: https://github.com/yashraghav25/commit-trailer-guard
    rev: v1.1.0
    hooks:
      - id: trailer-guard
```

Then each person runs this once:

```sh
pre-commit install --hook-type commit-msg
```

Configure it with `.trailer-guard`, not `args:`, so the hook and CI read the same policy.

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
- Each repository's `.trailer-guard` applies automatically. For repositories
  without one, you can set a personal policy:
  `git config --global trailerguard.policy ~/.config/trailer-guard-policy`.
- The installed hook is a copy. Re-run the installer to upgrade it. If a
  repository's policy needs a newer version, the hook tells you so.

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
        #   policy-ref: ${{ github.sha }}   # use the PR's own policy (not recommended)
```

Then mark the check as **required** in your branch protection settings.
Other CI systems can call the script directly. It reads the policy from
`BASE` the same way:

```sh
sh hooks/check-range.sh "$BASE_SHA" "$HEAD_SHA"
```

## What this can and cannot stop

| Situation | Local hook | CI check |
|---|---|---|
| A tool or person adds a trailer during `git commit` | blocked | blocked |
| `git commit --no-verify` | **not blocked** | blocked |
| Commits made in the GitHub web editor | not run | blocked |
| A PR that edits `.trailer-guard` to allow its own trailers | the edited policy applies locally | blocked: CI uses the base commit's policy |
| `Co-authored-by` lines GitHub adds when it squash-merges | not run | **not blocked**: they are added at merge time, after CI has run |
| `git commit --amend` that keeps an existing trailer | blocked | blocked |
| Cherry-pick or rebase of commits that already have the trailer | **not run** (git skips `commit-msg` there) | blocked |

If the lines come from an AI coding tool, also turn the attribution off at the
source. Claude Code, for example, has an attribution setting in its
`settings.json`; see the Claude Code settings documentation. The hook then
catches anything that still gets through.

## Changes in 1.2

- **New:** interactive repair menu (remove / edit / abort) for rejected commits
  made at a terminal. Controlled by `TRAILER_GUARD_INTERACTIVE` or
  `git config trailerguard.interactive`. Default `auto`, which stays off for
  GUIs, scripts and CI.

## Changes in 1.1

- **New:** the `.trailer-guard` policy file, with `allowed`, `ignore`,
  `caseSensitive` and `*` patterns; `--validate`; `--policy` and `--policy-rev`;
  the personal policy (`trailerguard.policy`); and the Action's `policy-ref` input.
- **New:** CI reads the policy from the base commit.
- **Changed:** trailers must start in column 1, as in git. 1.0 also matched
  indented lines. Comment and scissors handling is gone because it is no
  longer needed: such lines can't match. `--verbatim` is still accepted but
  does nothing.
- **Unchanged:** without a policy file, behaviour and options are the same as 1.0.

## Development

```sh
sh tests/run.sh
```

The tests use a temporary `HOME`, so they never change your real git config.
CI runs them on Linux, macOS and Windows.

## Releasing

1. Scripts must be committed as executable (required by pre-commit's
   `language: script`). On Windows, git doesn't record this on its own:

   ```sh
   git add --chmod=+x hooks/trailer-guard.sh hooks/check-range.sh install.sh tests/run.sh
   ```

2. Tag the release and move the major tag used by `uses: ...@v1`:

   ```sh
   git tag v1.1.0 && git tag -f v1 && git push origin v1.1.0 && git push -f origin v1
   ```

## License

MIT
