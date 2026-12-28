---
allowed-tools:
  - Read
  - Edit
  - Grep
  - Glob
  - Bash
  - Task
  - AskUserQuestion
  - Skill
---

Release a new version of cs (claude-sessions).

## Version Format

The version format is `YYYY.MM.BUILD` where:
- `YYYY` = current year (4 digits)
- `MM` = current month (1-2 digits, no leading zero)
- `BUILD` = incrementing build counter that resets each month

Examples: `2026.1.42`, `2026.12.1`

## Release Steps

### 0. Preflight: Confirm Branch and Sync

Before touching anything, verify you are releasing from the right point:

```bash
git fetch --tags origin 2>/dev/null
git status -sb   # shows current branch and ahead/behind vs origin
```

If you are not on `main`, or `main` is behind `origin/main`, STOP and ask the user
via **AskUserQuestion** before proceeding — bumping, committing, and tagging from a
feature branch or a stale `main` puts the tag on the wrong commit (and Step 8c's bare
`git push` may fail). Only continue once you are on `main` and up to date with origin.

### 0b. Preflight: The Release Content Must Be Green on CI First

The ghost gate (Step 8b) runs the suite on one machine and one shell (bash
5.3). Every job in `.github/workflows/test.yml` must have judged the content
being released **before** the tag is cut, or the tag lands on a commit CI has
never seen. Step 8c gates the tag on the release commit's own run; this step
catches a red lane before the bump and the notes are written.

Push anything unpushed, then wait for the Test workflow on `HEAD` and read every
job:

```bash
git push                       # the release content, not the release commit
CONTENT_SHA=$(git rev-parse HEAD)
gh run list --workflow=test.yml --branch main --commit "$CONTENT_SHA" --limit 1 \
  --json databaseId,status,conclusion,headSha --jq '.[0]'
```

Set `RUN_ID` to the returned `databaseId`. An empty run id means GitHub has not
created the run yet; repeat the lookup. Confirm the run's `headSha` equals
`$CONTENT_SHA`, the commit you are about to release from.

If no run appears within a few minutes, check
`git diff --name-only <newest commit with a run>..HEAD`. The Test workflow ignores
pushes that touch only `docs/superpowers/**` and `docs/upstream/**`. If the diff
lists only those paths, set `CONTENT_SHA` to that earlier commit and judge its
run. For any other changed path, an older green run does not cover this commit;
keep waiting for the run on `HEAD`.

Run the following from the repo root with the Bash tool's `run_in_background`
and longest timeout, `7200000` ms. The default kills a background command after
30 minutes; one rerun of a 15-minute lane can exceed that. Read the script's exit
code. If the shell kills the wait without an exit code, use the attempt/status
check in the exit-4 row before running the script again on the same run id.
The run's "success" conclusion is not enough; the script waits
for every job's conclusion and prints the job table and skipped tests.

Replace the `CONTENT_SHA` placeholder with the full hash of the commit you are checking.
This Bash call resolves `RUN_ID` and `PREV_TAG` because shell variables do not
carry between Bash tool calls:

```bash
CONTENT_SHA='<full SHA selected above>'
RUN_ID=$(gh run list --workflow=test.yml --branch main --commit "$CONTENT_SHA" --limit 1 --json databaseId --jq '.[0].databaseId // empty') || { echo 'ci_wait: gh run list failed' >&2; exit 4; }; [ -n "$RUN_ID" ] || { echo "ci_wait: no run yet for $CONTENT_SHA; list again in a minute" >&2; exit 4; }; PREV_TAG=$(git tag --list 'v*' --sort=-version:refname | head -1) && bash tests/ci_wait.sh "$RUN_ID" --since "$PREV_TAG"
```

If `PREV_TAG` is empty, confirm the first-release comparison revision before
calling the script; `--since` needs a revision Git can resolve. Step 4b uses the
same tag selection command.

| Exit | Action before bumping |
|---|---|
| 0 | Continue after reading the printed skip list. |
| 1 | Stop, fix the failure in a new commit, and re-verify. |
| 2 | Correct the arguments shown by the usage line, including an unresolvable `--since` revision. |
| 3 | Check `https://www.githubstatus.com/api/v2/incidents/unresolved.json` and hold the release. The script used all infrastructure reruns. |
| 4 | Read the error. For a missing `headSha`, run `git fetch` first. For a gh error, including `ci_wait: gh run list failed`, wait one minute and repeat the lookup. `ci_wait: no run yet for <commit or tag>; list again in a minute` means GitHub has not created the run; repeat the lookup after one minute. After `attempt never rose past <a> after the rerun`, read `gh run view <id> --json attempt,status` first. If the attempt has risen, run the script again on that run id. If it has not, treat the first request as lost. Running again requests one more rerun and restarts the rerun counter. |
| 5 | A check added in the range did not run. Stop and investigate each named skip. If CI skips it by design, such as a mermaid test needing a tool `test.yml` never installs, record it in the session narrative (`.cs/memory/narrative.<actor>.md`) and name it to the user before Step 9, then continue. Never edit approved release notes. Fix any other skip before tagging. |

Read the printed skip list for checks the release range depends on, including
checks it did not add. The script cannot judge those dependencies.

**Why this step exists.** 2026.8.10 and 2026.8.11 were both tagged on commits
whose CI then went red, and both were repaired by the very next commit — so
`main` recovered while the *tags* kept pointing at red. Both failures were
Linux-only (a signed-`pid_t` split in `kill`, then a SIGPIPE race that only lost
on a 2-core runner), and neither could reproduce on a macOS dev box. Local green
is one platform's opinion.

### 1. Bump Version Number

Read `lib/00-header.sh` and find the VERSION line (near the top). Calculate the new version:

```bash
# Get current date
YEAR=$(date +%Y)
MONTH=$(date +%-m)  # No leading zero
```

- If current version's YYYY.MM matches today's YYYY.M: increment BUILD by 1
- If current version's YYYY.MM is older: reset to YYYY.M.1

Update the VERSION line in `lib/00-header.sh`, then run `./build.sh --add-release-hashes`
to regenerate `bin/cs` from the `lib/` fragments. `bin/cs` is assembled — never edit it directly.

The flag adds the sha256 of every file this release deploys under `~/.claude` to
`CS_KNOWN_SHA256` in `lib/01-manifests.sh` before building, so a later install still
knows those files as cs's and replaces them after someone deletes `~/.claude/hooks/cs`,
install record included, by hand.

### 2. Verify Install/Uninstall Parity

Check that `install.sh` and `run_uninstall()` in `bin/cs` are in sync. Both read the manifest arrays (`CS_HOOKS`, `CS_HOOK_LIBS`, `RETIRED_HOOKS`, `CS_COMMANDS`, `CS_SKILLS`, `RETIRED_SKILLS`, `CS_SKILL_FILES`, `CS_MOD_FILES`) and the settings-strip filter from one file, `lib/01-manifests.sh`: `./build.sh` folds it into `bin/cs` and splices it into `install.sh` from `install.sh.in`. Edit the lib file or the template, never `install.sh`. The sync is machine-checked:

```bash
# The manifest tests are the authoritative parity check: they rebuild
# install.sh and hooks/cs-shared.sh from source and diff them against the
# committed files, and compare the arrays against the actual repo contents
# of hooks/, commands/, skills/ and mods/.
bash tests/test_install.sh
```

**Check these specifically (not covered by the sync tests):**
- Every binary installed (`cs`, `cs-secrets`, `cs-statusline`, `cs-tui`) is removed by `run_uninstall()`
- Every settings.json hook event configured by `install.sh` is cleaned up by `run_uninstall()`

**Fix any drift immediately** — update `install.sh.in`, `lib/01-manifests.sh` or the `run_uninstall()` source in `lib/85-adopt-uninstall.sh` (then re-run `./build.sh` to regenerate bin/cs and install.sh), and docs/hooks.md before proceeding. Never hand-edit bin/cs or install.sh; both come out of `./build.sh`.

### 3. Review Documentation

Check these files for accuracy against the current code:

**Required checks:**
- `README.md` - Verify features list matches actual functionality
- `docs/hooks.md` - Verify hook descriptions match actual hook files
- `docs/secrets.md` - Verify backend descriptions and commands
- `docs/session-layout.md` - Verify the .cs/ layout and paths (.cs/local/, timeline.jsonl)
- `docs/statusline.md` - Verify status line segments, flags, and behavior

**What to look for:**
- Commands or flags mentioned in docs that don't exist in code
- Features in code not documented
- Incorrect examples or outdated syntax
- Missing new features added since last release

**How to verify (do not skim):** for each doc, extract the commands, flags, and paths
it names and grep them against the source to confirm each still exists — e.g.
`grep -n -- '-secrets' bin/cs lib/*.sh`, or check a flag with `rg` across `bin/` and
`lib/`. Then cross-check what changed since the previous release
(`git log <PREV_TAG>..HEAD --oneline`, where PREV_TAG is
`git tag --list 'v*' --sort=-version:refname | head -1`) against `README.md` so newly
added features are documented. This turns "docs look accurate" into a checked claim.

**Report before proceeding:** one line per doc — `checked / issues found / fixed` — so
the review is auditable rather than a skim.

**Fix any issues found** - update the documentation to match current code.

**Spinner tips** (`mods/cs/tips.json`, the file the installer names in Claude
Code's `spinnerTipsOverride.tipsFile`): the tips are documentation the user
reads in the spinner, so review them in the same pass. For each tip, run the
command or path it names and confirm it still exists and still does what the
tip says; drop a tip for a feature this release removes, reword one whose
command or wording changed, and add one for each user-facing feature in
`git log <PREV_TAG>..HEAD` that a tip could lead the user to (a slash command,
a `/config` row, a cs verb). Keep the shape `tests/test_install.sh` enforces:
an `id` of letters, digits, `.`, `_` or `-`, a `text` under 500 characters.
Report it on the same one line per file as the docs. Changing the file
changes the hash `install.sh` carries for it, so `./build.sh` runs in Step 2's
spirit and the rebuilt `install.sh` goes into the release commit.

### 4. Simplify Code

Invoke the `/simplify` skill via the Skill tool to review all pending changes for reuse, quality, and efficiency. This catches duplicated logic, hacky patterns, and inefficiencies before they ship.

The skill fans out three parallel review agents (reuse, quality, efficiency) over the diff and auto-applies fixes it finds. The ghost gate on the release commit (Step 8b) and its CI run (Step 8c) validate that nothing was broken.

An empty working-tree diff is expected, not an anomaly, when the release's changes were
already committed in earlier sessions (the normal case) — `/simplify` reviews only the
uncommitted diff, not the release's shipped content. Confirm the release content exists
via `git log <PREV_TAG>..HEAD --oneline` (PREV_TAG =
`git tag --list 'v*' --sort=-version:refname | head -1`) and move on. Only if BOTH the
working-tree diff and that commit range are empty, stop and confirm with the user via
**AskUserQuestion** whether a zero-change release is intended.

### 4b. Code-Review the Release Range

`/simplify` hunts quality problems and explicitly not correctness bugs; this
step is the correctness gate. Skip it only when the release range
touches documentation alone.

Review everything the release ships — the committed range plus any
working-tree changes:

```bash
PREV_TAG=$(git tag --list 'v*' --sort=-version:refname | head -1)
git log "$PREV_TAG"..HEAD --oneline
```

Run an adversarial review: parallel finder agents over the range diff with a
correctness lens (wrong paths, inverted conditions, test fixtures that diverge
from production layouts), then an independent skeptic per finding that tries
to refute it. Count only skeptic-confirmed findings. Each finder and skeptic
brief opens with an instruction to read `REVIEW.md`. The `/code-review` skill
may run beside this pass, never instead of it: put the level before the target
(`/code-review high <range>`), and read the first lines of its agent's brief
for the level it actually ran at, because Claude Code has ignored a trailing
level word and run the review at low effort while the gate claimed high. A
green test suite does not catch a test whose fixture builds the same wrong path
the code probes; that fixture-reaches-branch class is what this step exists to catch.

Do not proceed until the Critical and Important findings are fixed (or
dismissed as false positives, each with a stated reason). Minor findings may
ship as follow-ups noted in the release notes or the narrative. For an
unusually large or risky range, suggest the user run `/code-review ultra` —
it is user-triggered and billed; never attempt to launch it yourself.

**Rule-shaped changes need a measurement, not a reading.** If the range touches
anything whose correctness is a claim about a population — a redaction or
validation rule, a regex, a filter, a matcher, a classifier — one reviewer MUST
run it against the real population and report two numbers: how often it fires,
and how often that firing is correct. Reading the diff is not enough and neither
is a green suite.

The author cannot supply that measurement, because the failure is not a wrong
answer, it is a fixture chosen where the author's own assumption holds. Test
both directions explicitly: what the rule wrongly lets through, and what it
wrongly destroys. A rule that fires twice on real input and is wrong both times
is data loss, not a filter, and a suite can be entirely green while that is true.

This is the step's own history, not a hypothetical. The corpus redactor merged
in `fa8856b` and was tagged 80 minutes later in `v2026.7.14`, one day before
this gate existed. It then survived 29 releases unseen, because every review
after it was scoped to the range that release touched. It was caught only when
`dcf8eec` re-touched the code and a reviewer measured it over 2384 real
transcripts: two firings, both false positives, zero credentials caught. Scope a
review to a diff and it sees a defect once; measure a rule against its
population and the defect has nowhere to sit.

### 5. Run Tests

The bash suites do not run on this machine. They run twice on the release
commit itself, once it exists: on ghost (Step 8b), then in CI (Step 8c). A
local full run loads the dev box for minutes and judges nothing the ghost run
does not. Here, run only the Rust tests:

```bash
cargo test --manifest-path tui/Cargo.toml    # cs-tui binaries ship in the release
```

Stop immediately if any tests fail. Do not proceed with the release until all tests pass.

### 6. Generate Release Notes and Get Approval

Generate release notes by looking at what changed since the last release:

```bash
# Fetch tags from remote (gh release create makes tags on GitHub, not locally)
git fetch --tags origin 2>/dev/null

# Find the previous release tag
PREV_TAG=$(git tag --list 'v*' --sort=-version:refname | head -1)

# View commits since last tag
git log "$PREV_TAG"..HEAD --oneline --no-merges

# IMPORTANT: Also check uncommitted changes (git diff --stat) since
# some releases may have only working tree changes with no intermediate commits
```

If `PREV_TAG` is empty (first release, or the tag fetch failed), treat this as the
first release: use the full `git log` and omit the Full Changelog compare link below —
do not run `git log ""..HEAD`, which errors.

**Cross-check against CHANGELOG.md** to avoid duplicating already-released features. Read the previous release entry in CHANGELOG.md and verify that nothing in your draft was already shipped. This is critical when working tree changes accumulate across multiple sessions — features from earlier sessions may already be released even though the files show as modified in `git diff`.

- Group the commits into categories: **Features**, **Fixes**, **Docs**, **Other**
- Draft release notes in markdown format with a `## What's Changed` heading
- Open with two or three lines that say what changed for someone who uses cs,
  then fold the grouped list, with blank lines around it so GitHub renders its
  Markdown:

  ```
  <details>
  <summary>Full changelog</summary>

  The grouped list.

  </details>
  ```
- Include a `**Full Changelog**` link: `https://github.com/hex/claude-sessions/compare/vPREVIOUS...vNEW`

Before you ask, list every item that a ruling this cycle put into the release
notes, such as a known issue, a limit or an accepted finding. Look in the
user's answers and in the review and triage notes the cycle wrote. Find each
item's line in the draft and under `## Unreleased` in `CHANGELOG.md`, and
write each missing line in both places first. Step 7 folds `## Unreleased`
into the release section.

Show the draft to the user via **AskUserQuestion** with options:
- **Approve** - proceed with commit and release
- **Edit** - let the user provide revised release notes
- **Cancel release** - abort; make no commit, push, tag, or GitHub release

Do NOT proceed to commit until the user explicitly approves. **Edit** does not count as
approval: after the user provides edits, show the revised notes and ask again via
**AskUserQuestion**, looping until you get an explicit **Approve**. Only that unlocks
Step 8.

### 7. Update Changelog

CHANGELOG.md exists at the repo root. Now that the release notes are approved (Step 6), insert them as a new `## X.Y.Z` section at the top of the file (after the header, before the previous version's section). Use the version number WITHOUT the `v` prefix to match existing entries. Include the grouped list from the GitHub Release notes, without the opener and the fold. If a `## Unreleased` section exists, fold its entries into this new version section rather than leaving a duplicate.

Keep the `## X.Y.Z` heading for every `v*` tag, even if its GitHub release is unpublished. Never rename an unpublished tag's heading to the new version.

Immediately after editing CHANGELOG.md, run the suite guards (about 1 second) and fix any missing headings before Step 8.

```bash
bash tests/test_suite_guards.sh
```

The CHANGELOG entry is committed as part of the release commit in Step 8.

### 8. Commit

```bash
# Steps 2-7 may have changed a hook, command, skill or mod file, and the table
# must hold the payload this commit ships; a run with nothing to add changes
# nothing
./build.sh --add-release-hashes

# Run git status first to verify what's being included
git status

# Stage all changes
git add -A

# Commit with version; do not push yet
git commit -m "Release vX.Y.Z"

# The full sha every later step names
SHA=$(git rev-parse HEAD)
```

**Inspect the `git status` output before `git add -A`.** If it shows files unrelated to
the release — scratch scripts, test artifacts, `.DS_Store`, stray build output — do NOT
use `-A`: stage the release files explicitly (`git add lib/00-header.sh
lib/01-manifests.sh bin/cs install.sh hooks/cs-shared.sh CHANGELOG.md <docs you touched>`,
plus every file under `hooks/`, `commands/`, `skills/` and `mods/` that Steps 2-7
changed) and ask the user about the strays before committing.
`-A` is only safe when status shows exactly the release's own changes.

### 8b. Ghost Gate on the Release Commit

Run the full bash suite on ghost against exactly `$SHA`, with the claude-tmux
plugin's `remote-tests` script (`scripts/remote-tests.sh`):

```bash
GATE=<scratchpad>/release-gate-$SHA
git clone --quiet . "$GATE" \
  && git -C "$GATE" checkout --quiet --detach "$SHA" \
  && [ "$(git -C "$GATE" rev-parse HEAD)" = "$SHA" ] \
  && bash <claude-tmux>/scripts/remote-tests.sh --host ghost@ghost --repo "$GATE" \
       --cmd 'bash tests/run_all.sh'
```

The clone checks out `$SHA` itself, never `main`'s tip: a commit that lands on
`main` after Step 8 would otherwise be the one judged. If the clone, the
checkout or the sha check fails, nothing launches; stop and find out why.

- Gate from a clone, never a git worktree: a worktree's `.git` points at a path
  that exists only on this machine, and every git-using suite fails on ghost.
- Use the literal `--host ghost@ghost`; the bare name needs `/remote`'s host
  store. A remote-tests failure is a reason to try the literal form, never to
  fall back to a local run.
- One suite command per launch. `tests/run_all.sh` is the multi-suite command;
  a `;`-chained `--cmd` keeps only the last suite's output. Never glob
  (`bash tests/test_*.sh`): bash runs the first match and passes the rest as
  ignored arguments, so all but one suite silently never run.
- The script returns once the run starts. Remove any stale `suite.status` in
  the remote directory before launching, then wait for it from a background
  shell (never a foreground `sleep`) and read the exit code it holds, not a
  count of failures.
- ghost runs bash 5.3, so it never judges a bash 3.2 defect; only CI's
  macos-latest lane does (Step 8c). Before reading a mod-suite failure or skip
  there, compare `claude --version` on both machines; a stale ghost Claude Code
  refuses newer plugin manifest keys.

Stop if the exit code is not 0. Fix the failure in a new commit, then repeat
Step 8 and this step on the new sha.

### 8c. Push and Wait for That Commit's CI

```bash
git push
gh run list --workflow=test.yml --commit "$SHA" --limit 1 \
  --json databaseId,status,conclusion,headSha --jq '.[0]'
```

Set `RUN_ID` to the returned `databaseId`. An empty run id means GitHub has not
created the run yet; repeat the lookup. Confirm the run's `headSha` is `$SHA`.
Run the following from the repo root with the Bash tool's `run_in_background`
and longest timeout, `7200000` ms. The default kills a background command after
30 minutes; the lanes take about 15 minutes, so one rerun can exceed it. Read
the script's exit code. If the shell kills the wait without an exit code, use
the attempt/status check in the exit-4 row before running the script again on the
same run id.

Replace the `SHA` placeholder with the full release commit from Step 8.
Resolve `RUN_ID` here and select `PREV_TAG` as in Step 0b because shell variables
do not carry between Bash tool calls:

```bash
SHA='<full release SHA from Step 8>'
RUN_ID=$(gh run list --workflow=test.yml --commit "$SHA" --limit 1 --json databaseId --jq '.[0].databaseId // empty') || { echo 'ci_wait: gh run list failed' >&2; exit 4; }; [ -n "$RUN_ID" ] || { echo "ci_wait: no run yet for $SHA; list again in a minute" >&2; exit 4; }; PREV_TAG=$(git tag --list 'v*' --sort=-version:refname | head -1) && bash tests/ci_wait.sh "$RUN_ID" --since "$PREV_TAG"
```

Judge by the per-job conclusions, never by
`gh run watch`'s exit status, which can return 1 while a job is still running.
The run's "success" conclusion is not enough. A job `cancelled` with zero steps is
infrastructure; the script reruns it only when every other non-success job is
also cancelled or skipped with zero steps.

| Exit | Action before tagging |
|---|---|
| 0 | Continue after reading the printed skip list. |
| 1 | Stop and fix the failure in a new commit. |
| 2 | Correct the arguments shown by the usage line, including an unresolvable `--since` revision. |
| 3 | Check `https://www.githubstatus.com/api/v2/incidents/unresolved.json` and hold the release. The script used all infrastructure reruns. |
| 4 | Read the error. For a missing `headSha`, run `git fetch` first. For a gh error, including `ci_wait: gh run list failed`, wait one minute and repeat the lookup. `ci_wait: no run yet for <commit or tag>; list again in a minute` means GitHub has not created the run; repeat the lookup after one minute. After `attempt never rose past <a> after the rerun`, read `gh run view <id> --json attempt,status` first. If the attempt has risen, run the script again on that run id. If it has not, treat the first request as lost. Running again requests one more rerun and restarts the rerun counter. |
| 5 | A check added in the range did not run. Stop and investigate each named skip. If CI skips it by design, such as a mermaid test needing a tool `test.yml` never installs, record it in the session narrative (`.cs/memory/narrative.<actor>.md`) and name it to the user before Step 9, then continue. Never edit approved release notes. Fix any other skip before tagging. |

Read the printed skip list for checks the release range depends on, including
checks it did not add. The script cannot judge those dependencies.

After a code fix, repeat Step 8 from its `./build.sh --add-release-hashes` line (the fix
may touch a hook, command, skill or mod file), then Steps 8b and 8c on the new
sha. Do not tag until every job is `success`.

### 9. Create GitHub Release

Just before creating the release, ask Alex to unlock Bitwarden and keep it
unlocked through signing. It can lock during the CI wait. Once Alex confirms,
print the release key fingerprint and list the keys using the same socket as Step 10.

```bash
ssh-keygen -lf "${RELEASE_SIGNING_KEY:-$HOME/.ssh/release-signing.pub}" && \
  SSH_AUTH_SOCK="${RELEASE_SIGNING_AGENT:-$HOME/Library/Containers/com.bitwarden.desktop/Data/.bitwarden-ssh-agent.sock}" \
    ssh-add -l
```

Confirm that the fingerprint (the second field of the first line) exactly
matches the second field of a line from `ssh-add -l`. If either command fails
or the fingerprint is missing, stop and tell Alex before creating the release.
Repeat the check after the issue is resolved. Never publish until it passes.

Create a GitHub release with the approved release notes using the `gh` CLI, on
the commit Steps 8b and 8c judged:

```bash
gh release create vX.Y.Z --target "$SHA" --latest=false --title "vX.Y.Z" --notes "$(cat <<'EOF'
<approved release notes here>
EOF
)"
```

Go straight to Step 10 after creation and sign as soon as the workflow and
asset checks pass.

`--latest=false` keeps the previous release as Latest until Step 10 has signed
this one. The README's install command downloads from Latest, and this release
has no files until its workflow ends, which can take over an hour when GitHub
is short of macOS runners.

`--target` takes the FULL sha; a short one fails with "target_commitish is
invalid". It pins the tag to the release commit even when another commit (a
session-state commit, say) has landed on `main` since. Hold the tag while
GitHub reports Actions runners delayed: `release.yml` builds the assets after
the tag, and a cancelled build leaves the release public with none.

### 10. Verify the Release Workflow Succeeded

Wait for the release workflow for this tag to succeed before signing its assets.

```bash
gh run list --workflow=release.yml --branch vX.Y.Z --commit "$SHA" --limit 1 \
  --json databaseId,status,conclusion,headSha
```

Set `RUN_ID` to the returned `databaseId`. An empty run id means GitHub has not
created the run yet; repeat the lookup. Confirm that the run's `headSha` is `$SHA`.
Run the following from the repo root with the Bash tool's `run_in_background`
and longest timeout, `7200000` ms. The default kills a background command after
30 minutes; one rerun of a 15-minute lane can exceed that. Read the script's exit
code. If the shell kills the wait without an exit code, use the attempt/status
check in the exit-4 row before running the script again on the same run id.
Replace the `SHA` placeholder with the full release commit from Step 8.
Resolve `RUN_ID` in this Bash call because variables do not carry between calls.
Do not pass `--since`; `release.yml` runs no test suites.

```bash
SHA='<full release SHA from Step 8>'
RUN_ID=$(gh run list --workflow=release.yml --branch vX.Y.Z --commit "$SHA" --limit 1 --json databaseId --jq '.[0].databaseId // empty') || { echo 'ci_wait: gh run list failed' >&2; exit 4; }; [ -n "$RUN_ID" ] || { echo 'ci_wait: no run yet for vX.Y.Z; list again in a minute' >&2; exit 4; }; bash tests/ci_wait.sh "$RUN_ID"
```

| Exit | Action before signing |
|---|---|
| 0 | Continue; every job succeeded. |
| 1 | Step 9 has already published the release. Stop and report the failure before signing; never re-tag. |
| 2 | Correct the arguments shown by the usage line. An unresolvable `--since` revision also returns 2, though this step passes no `--since`. |
| 3 | Check `https://www.githubstatus.com/api/v2/incidents/unresolved.json` and hold the release. The script used all infrastructure reruns. |
| 4 | Read the error. For a missing `headSha`, run `git fetch` first. For a gh error, including `ci_wait: gh run list failed`, wait one minute and repeat the lookup. `ci_wait: no run yet for <commit or tag>; list again in a minute` means GitHub has not created the run; repeat the lookup after one minute. After `attempt never rose past <a> after the rerun`, read `gh run view <id> --json attempt,status` first. If the attempt has risen, run the script again on that run id. If it has not, treat the first request as lost. Running again requests one more rerun and restarts the rerun counter. |
| 5 | This step cannot return 5 because it passes no `--since`. In a `--since` gate, 5 means a check added in the range did not run. Stop and investigate each named skip. If CI skips it by design, such as a mermaid test needing a tool `test.yml` never installs, record it in the session narrative (`.cs/memory/narrative.<actor>.md`) and name it to the user before Step 9, then continue. Never edit approved release notes. Fix any other skip before tagging. |

Download the assets, verify every manifest digest, and compare the installer
with the tagged commit. The only permitted difference is `CS_DEFAULT_REF=main`
replaced by the release tag. Run the following from the repo root, with the
`SHA` placeholder replaced by the full release commit from Step 8. It runs in
its own bash so a failed check stops before signing: the Bash tool runs a
command as `eval '...' && pwd`, and a shell ignores `set -e` on the left of
`&&`. The script comes in on descriptor 3 so that no command in it can read the
script's own text from stdin.

```bash
bash -euo pipefail /dev/fd/3 3<<'VERIFY'
SHA='<full release SHA from Step 8>'
tag=vX.Y.Z
git fetch origin "refs/tags/${tag}:refs/tags/${tag}"
test "$(git rev-parse "$tag^{commit}")" = "$SHA"
test "$(git show "${tag}:lib/00-header.sh" | grep -m1 '^VERSION=' | cut -d'"' -f2)" = "${tag#v}"
release_dir=$(mktemp -d "${TMPDIR:-/tmp}/cs-release-verify.XXXXXX")
gh release download "$tag" -p SHA256SUMS -p install.sh -p 'cs-tui-*' -D "$release_dir"
(
  cd "$release_dir"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -c SHA256SUMS
  else
    shasum -a 256 -c SHA256SUMS
  fi
)
git show "${tag}:install.sh" > "$release_dir/committed-install.sh"
awk -v tag="$tag" '$0 == "CS_DEFAULT_REF=main" {$0="CS_DEFAULT_REF=" tag} {print}' \
  "$release_dir/committed-install.sh" > "$release_dir/expected-install.sh"
diff -u "$release_dir/expected-install.sh" "$release_dir/install.sh"
(
  cd "$release_dir"
  SSH_AUTH_SOCK="${RELEASE_SIGNING_AGENT:-$HOME/Library/Containers/com.bitwarden.desktop/Data/.bitwarden-ssh-agent.sock}" \
    ssh-keygen -Y sign -f "${RELEASE_SIGNING_KEY:-$HOME/.ssh/release-signing.pub}" -n "cs-release-$tag" SHA256SUMS
)
gh release upload "$tag" "$release_dir/SHA256SUMS.sig"
gh release view "$tag" --json assets --jq '.assets[].name' | grep -qxF SHA256SUMS.sig
gh release edit "$tag" --latest
test "$(gh release view --json tagName --jq .tagName)" = "$tag"
VERIFY
```

The release is not done until `SHA256SUMS.sig` is a release asset and the
release is Latest. If the sign fails with `agent refused operation`, ask Alex to
unlock Bitwarden again and run the block once more: `ssh-add -l` lists the key
even when the agent refuses to sign.
The signature's namespace is the tag, and the verifiers derive it from the
release's own `VERSION`, so a tag that does not match the tagged commit's
`VERSION` is never signed. Investigate a checksum failure or installer diff
before signing.
An installer changed by CI must never receive a local signature.

### 11. After the Release: Read the Claude Code Changelog

Claude Code ships more often than cs. Once the release is out, read what
changed in Claude Code since the last check, so the next cycle starts with it.
This step never holds a release: it runs after Step 10.

1. Read the date of the last entry checked, such as `2026-12-16`:
   `cat .claude/claude-changelog-read`.
2. Read https://claude.com/changelog and take every entry dated after it.
   The page covers every Claude product and dates its entries rather than
   naming Claude Code versions, so read every entry, not only those tagged
   Claude Code: a weekly roundup under another tag can carry a Claude Code
   change. Go by the dates on the page; its feed shows republish times.
   The list shows one line per entry and cuts its tags short ("+4"), so
   open each entry's own page, `https://claude.com/changelog/<slug>`, for
   its full text and tags.
3. Keep an entry only when cs could use it (a hook event or field, a setting,
   a mod API, a flag that replaces a workaround in cs) or when it could break
   cs (a hook field, setting, flag or output format that cs reads, renamed,
   removed or changed).
4. Check each kept entry in the installed bundle,
   `~/.local/share/claude/versions/<version>`, before it becomes work. The
   changelog states intent; the bundle is the contract. Search it with
   `rg -a -o -m 6 '.{160}<literal>.{260}'` and drop an entry the bundle does
   not show.
5. Add each entry that survives as a native task (TaskCreate): the changelog
   entry, its Claude Code version, what cs would change, and the bundle
   evidence. Ask the user about a breaking change at once with
   **AskUserQuestion**: installed copies of cs already meet it.
6. Write the date of the newest entry read to `.claude/claude-changelog-read`
   and commit it on `main`. Git ignores the `.claude/` folder, so add it with
   `git add -f`. It ships with the next release; do not push it on its own.
7. Report the dates read, the entries kept and dropped with the reason, and
   the tasks created.

## Signed Releases

CI publishes `install.sh`, the `cs-tui-*` binaries, and their `SHA256SUMS`
manifest. It also publishes `install.sh.sha256` and each binary's `.sha256`
file for installed copies that read those assets.

Step 10 signs the manifest locally with the agent-held SSH key named by
`~/.ssh/release-signing.pub`. Bitwarden's ssh-agent holds the private key.
`RELEASE_SIGNING_KEY` overrides that path. CI holds no signing key.

The private key is reachable only through Bitwarden's own agent socket,
`~/Library/Containers/com.bitwarden.desktop/Data/.bitwarden-ssh-agent.sock`
(`RELEASE_SIGNING_AGENT` overrides it). Every shell here, the Bash tool's
and the user's, has `SSH_AUTH_SOCK` on the macOS launchd agent, which holds
only the login keys, so a sign without that override fails with
`No private key found for public key`. The socket exists only while
Bitwarden desktop is open and unlocked with its SSH agent on; the sign
runs from the Bash tool and needs no hand-off to the user. The step's
tag expansions stay braced (`${tag}:...`) so a line of it can be rerun by
hand in the Bash tool's zsh, where `$tag:lib` reads `:l` as a modifier and
corrupts the ref.

`cs -update` and the installer's picker download require
`ssh-keygen -Y verify` to authenticate `SHA256SUMS.sig` in the release's own
namespace, `cs-release-vX.Y.Z`, then compare the downloaded file with its
manifest digest. A signature made for one tag never verifies another, and
`cs -update` refuses a release older than the installed cs.
`CS_RELEASE_SIGNERS` contains the allowed signers and `CS_RELEASE_REVOKED`
contains revoked public keys. An update refuses a release that drops any
revoked key.

## Important

- Do NOT skip the documentation review - it's the most important part
- If you find significant documentation issues, list them before fixing
- The version bump is a single Edit to the VERSION line in `lib/00-header.sh`, followed by `./build.sh --add-release-hashes` — never edit `bin/cs` directly (it is assembled, and CI fails if it drifts from `lib/`)
- Run `git status` before committing to verify what's being included
- Create the GitHub release only after the release commit passed the ghost gate and every CI job, with `--target <full sha>`
- Do NOT commit or push until release notes are approved
