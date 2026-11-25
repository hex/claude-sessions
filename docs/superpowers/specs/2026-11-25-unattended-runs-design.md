# Unattended runs: a spawned feature session that works to a verified done

Date: 2026-11-25
Status: design, awaiting go
Grounding: a 12-seat council (`.claude/council-cache/council-1795589915.md`), a Fable read of the Claude Code 2.1.332 bundle, and three live probes run the same day. The probe results and Alex's rulings are in the session narrative, entries of 2026-11-25.

## What it does

You type `/unattended <goal>` in a cs session while you are still at the keyboard. Claude drafts a brief with you, shows the pending Claude Code tasks in this session's list, and you confirm which ones the run takes. cs then spawns a feature session, `<base>@<task>`, in its own worktree. That session works the goal and the confirmed tasks without asking you anything, and stops only when an independent verifier passes the brief's `## Done when` at the current `HEAD`, or when a breaker parks the run. When you come back, a mail in the base session points at `report.md`, which says what was done, what Claude decided and why, and what needs you.

An unattended run never pushes, releases, merges, or sends messages. Its work stays on the feature branch until you run `/finish`.

## Rulings this design carries out

- The run decides reversible, in-scope choices itself and logs each one. Three failed fixes on one item, or a third review round on one item that still finds defects, parks that item, and the run goes on with the others. Actions on the never list stay denied.
- The run is a separate spawned session with settings fixed at launch, not a mode switched on inside a running conversation.
- The run works through the pending Claude Code tasks you confirm at launch, older ones included. Every question is asked before you walk away. None is asked after.

## Facts the design rests on

Each fact was measured on Claude Code 2.1.332 in an isolated tmux server, under `bypassPermissions` as Alex's `claude` alias launches it, unless it says "read".

| Fact | How it was settled |
|---|---|
| `--settings` with `permissions.denyInsteadOfPrompting: true` removes `AskUserQuestion` from the tool list. | P2, live |
| A `PreToolUse` hook matched to `AskUserQuestion` denies it, and the model sees the reason verbatim. | P2, live |
| A `PermissionRequest` hook fires before the dialog for the prompt "This shell -c script runs rm and could not be checked", in the main agent and in a subagent. In a subagent its input carries `agent_id` and `agent_type`. | P1, live, replaying the eris mutation command's shape |
| That hook's `allow` runs the command with no dialog (main agent). Its `deny` shows no dialog, and the agent, subagent included, reads the hook's message verbatim. | P1, live. Allow from a subagent was not run. |
| `--settings` hooks run beside the user's own hooks. | P1 to P3, live |
| An always-blocking `Stop` hook is called 9 times on turns with no tool call. Claude Code then prints "A hook blocked the turn from ending 9 consecutive times—overriding and ending turn" and nothing restarts the turn. A turn with a tool call resets the count. | P3, live; the reset is read (`CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`, default 8) |
| An unanswered safety-check dialog is denied by Claude Code after about two minutes ("to avoid holding up an unattended session"). | P1, live; `autoDenyWindow` read |
| The built-in `/goal` is a model-judged `Stop` check that `/clear` removes, so it does not survive a cs rotation. | read |
| cs's own `PermissionRequest` hook is registered for `Write|Edit` only (`install.sh.in:1026`). | read |

## Shape

### The run's files

All run state lives in `$CS_FILES/unattended/` of the spawned session (`.cs/local/`, or `.cs/private/` in an encrypted session). Every hook write goes through `cs_write_atomic`.

| File | Writer | Contents |
|---|---|---|
| `state` | cs, the Stop hook | One word: `running`, `verifying`, `done` or `parked` |
| `brief.md` | `cs -spawn --unattended` | The frozen brief: the six feature headings plus `## Allowed commands` and `## Tasks` |
| `settings.json` | `cs -spawn --unattended` | The launch settings: `denyInsteadOfPrompting` and the guard's two hook entries |
| `start-sha` | `cs -spawn --unattended` | `HEAD` when the run began |
| `progress` | the Stop hook | `<HEAD> <diff hash> <decisions.md size> <stalls>`, the no-progress reading |
| `verify-rounds` | the Stop hook | A count, 0 to 3 |
| `verdict` | the verifier subagent | `PASS <sha>` or `FAIL <sha>`, then one line per unmet `Done when` item |
| `decisions.md` | the model | One entry per decision: the question, the options, the choice, the reason, and whether it can be undone |
| `parked.md` | the model | One entry per parked item: what, why, what you would need to do |
| `report.md` | the model, last | The return report, laid out under "The report" |

Denials, parks and the run's lifecycle also go to the existing inbox, `notifications.jsonl`, as events `unattended_denied` (tool, command, `agent_id`), `unattended_item_parked`, `unattended_verified` and `unattended_finished`. `cs -queue log` already prints that file.

### The run's states

```mermaid
graph LR
  s((spawn)) --> R[running]
  R -->|queue empty| V[verifying]
  V -->|PASS at HEAD| D((done))
  V -->|FAIL, gaps queued| R
  R -->|run breaker| P((parked))
  V -->|3rd FAIL| P
```

The Stop hook is the only writer of `state` after launch. It derives each step from the files that exist, so a crash at any point is resumed by the next Stop: an unreadable `state` reads as `parked`, and a `verdict` whose sha is not `HEAD` reads as missing.

## Components

### 1. The `/unattended` skill: everything that needs you happens here

A skill (`skills/unattended/SKILL.md`) runs in the base session while you are present.

1. It drafts the brief with you. `## Done when` holds one item per line. An item is a command whose exit code decides it, or a statement the verifier checks by reading the repo.
2. It reads the session's Claude Code task list with `TaskList`, shows every pending task, and asks you with one multi-select `AskUserQuestion` which ones the run takes. The chosen tasks go into `## Tasks` with their ids.
3. It proposes `## Allowed commands`: shell patterns the run may approve when Claude Code would otherwise prompt, for example `wh * -- *` for workhorse jobs. You confirm or edit the list.
4. It runs `cs -spawn <base>@<task> --brief <file> --unattended` and tells you how to watch (`tmux attach -t cs`).

### 2. `cs -spawn --unattended`: fixes the run's settings at launch

`--unattended` requires `--brief` and a feature name, and refuses a brief that lacks `## Done when` items. It reuses the existing feature-brief check (`_require_feature_brief`, `lib/52-spawn.sh`). It writes the run's files, queues one item for the goal followed by one item per confirmed task, and records `state=running`.

The launch (`lib/75-launch.sh`, all three `exec` sites, the resume arm included) reads `state`. While it says `running` or `verifying`, the launch adds:

```
--permission-mode bypassPermissions
--settings $CS_FILES/unattended/settings.json
--append-system-prompt-file <install dir>/hooks/unattended-policy.md
```

- `bypassPermissions` matches the mode Alex runs every day and the mode P1 was measured under. Only safety checks prompt in it, and those reach the guard.
- `settings.json` removes `AskUserQuestion` and registers the guard. The guard runs only in unattended runs, so ordinary sessions pay nothing for it.
- `unattended-policy.md` is the scoped rule waiver, in the system prompt, where it outranks a block reason. It states the rulings above, the never list, the done marker, and where decisions and parked items go.

### 3. `hooks/unattended-guard.sh`: one hook, two events

Registered only through the run's `settings.json`.

- **`PreToolUse`, matcher `Bash|Write|Edit`.** It denies the never list before any permission check runs, in every mode. The never list: `git push`, `gh release`, `gh pr merge`, `gh pr create`, `npm publish`, `sudo`, `install.sh`, `cs -rm`, `cs -update`, any message send (`cs -msg` to a session other than the spawner, Slack and mail MCP tools), and writes outside the worktree and its session directory. It also denies a write to `verdict` from the main agent: only a call whose input carries `agent_id` may write it.
- **`PermissionRequest`, matcher `""`.** It allows a call whose command matches `## Allowed commands` and nothing on the never list. It denies every other call with a message telling the agent to take another route or park the item. Each denial is logged as `unattended_denied`.

The patterns are string matches over the command text, not a sandbox. `wh * -- *` lets the run execute anything on a workhorse. The list is Alex's authorization, and the report lists every command it approved. Matching runs on the parsed `tool_input`, read with `jq` at the boundary, never through `eval`.

### 4. The drain's unattended branch: `hooks/stop-blocks.sh`

The run is the existing walk-away queue with a mode file. The drain keeps its turn handling, its three breakers, its inbox and its spawned-by mail. While `state` is `running` or `verifying`, these rules change:

| Case | Ordinary drain | Unattended run |
|---|---|---|
| The turn ends without the line `cs-task-done` | The task counts as done | The hook blocks with "keep working on this item; decide, do not ask" |
| No progress: `HEAD`, the diff hash and `decisions.md` unchanged across a blocked Stop | n/a | `stalls` +1. At 3, the item is parked and the next one starts. 3 is below Claude Code's cap of 9 blocks. |
| `cs-task-failed`, or the failures breaker (5) | The run parks | The item is parked, logged, and the next one starts |
| Context breaker (85%) | The run parks | Unchanged. The forced rotation at 80% (`CS_ROTATE_FORCE_CTX`) normally runs first, and `state` survives `/clear`. |
| Five-hour breaker (85%) | The run parks | Unchanged: the run parks, and the report says to re-arm it with `cs -queue start` |
| The queue empties | "all tasks complete" | `state=verifying`; the hook blocks with the verifier dispatch (below) |

**The verifier.** The block tells the model to dispatch one foreground subagent whose prompt is `brief.md`'s `## Goal` and `## Done when` plus fixed instructions: run each command item, read the repo for each statement item, change nothing, and write `verdict`. On the next Stop the hook reads `verdict`.
- `PASS` at `HEAD`: `state=done`.
- `FAIL` at `HEAD`: each gap line is queued as a new item, `verify-rounds` +1, and `state=running`. A third `FAIL` parks the run.
- A missing verdict, or one at another sha: block once more, then count it as a stall.

**The end.** On `done` or `parked`, the hook blocks once more and asks for `report.md`. Then it sends the existing spawned-by mail to the base session with the outcome and the report's path, and appends `unattended_finished`.

### 5. The report

`report.md` has fixed sections, named in the final block reason and in `unattended-policy.md`:

1. **Outcome:** done or parked, and why.
2. **What changed:** the branch, and the commits since `start-sha`.
3. **Done when:** each item with its evidence, a command with its exit code or a file and line.
4. **Decisions:** a pointer to `decisions.md`, with the ones that cannot be undone listed in full.
5. **Needs you:** every parked item and every denied command, each with the one action that unblocks it.
6. **Tasks:** each base task id, marked done, parked or not started.
7. **Approved commands:** every command the allowlist approved.

The base session's mail wake delivers the spawned-by mail. Its text asks the base conversation to mark the base tasks the report lists as done, the reconcile step a rotation already uses.

## Breakers, all in one place

| Breaker | Trips at | Action |
|---|---|---|
| Item failures | 5 tool failures, or `cs-task-failed` | Park the item |
| No progress | 3 blocked Stops with nothing changed | Park the item |
| Verify rounds | 3rd `FAIL` | Park the run |
| Context | 85% | Park the run (rotation at 80% normally runs first) |
| Five-hour window | 85% | Park the run |
| Unanswered safety dialog | about 2 minutes | Claude Code denies it; the guard should have answered first |

## Not in v1

- A mode switched on inside a running session. Settings that hold only at launch decide this.
- Answering `AskUserQuestion` through `updatedInput`. Unverified, and filling in answers would fake your consent.
- Permission mode `auto`. Unmeasured for the `rm` safety check; it can deny before `PermissionRequest` fires, which would remove the allowlist's only path.
- A watcher outside Claude Code. The guard answers every prompt, and Claude Code's two-minute auto-deny backs it up.
- More than one unattended run from one base at the same time.
- A status line or tab title for the run. Those surfaces need consent.

## Delivery

Three PRs, landed in order. Each branches from the one before it.

### PR 1: launch and guard

- [ ] Depends on: nothing
- [ ] Files: `lib/52-spawn.sh`, `lib/75-launch.sh`, `hooks/unattended-guard.sh`, `hooks/unattended-policy.md`, `build.sh` (deploy the two files), `install.sh.in`
- [ ] Change: `cs -spawn --unattended` writes the run's files and the queue; the launch adds the three flags; the guard enforces the never list and the allowlist.
- [ ] Result: a spawned run shows no `AskUserQuestion`, runs an allowlisted `wh` command that would prompt, and is denied a `git push` and an unlisted prompt, each logged.
- [ ] Unit: a test suite under `tests/` driving `unattended-guard.sh` with captured `PermissionRequest` and `PreToolUse` inputs (P1's captured input as the fixture): allow, deny, never list over allowlist, `verdict` write with and without `agent_id`.
- [ ] Live: the P1 kit (`probe-bin/` in the session scratchpad) in a spawned run, the eris command shape with a local `wh` stand-in on a `PATH` the Bash tool keeps. Pass: the command runs once with no dialog, `git push` is denied with the guard's message, and `notifications.jsonl` holds both events.
- [ ] Perf: none. The guard runs only in unattended runs.
- [ ] Gate: ghost `run_all`, plus `lint_shell` and bash 3.2.

### PR 2: the drain's unattended branch

- [ ] Depends on: PR 1
- [ ] Files: `hooks/stop-blocks.sh`, `lib/55-queue.sh` (log event names)
- [ ] Change: the done marker, the stall counter, item parking, the verify stage with the sha check, and the final report and mail.
- [ ] Result: a toy goal in a scratch repo reaches `done` after one `FAIL` round, and `report.md` has all seven sections.
- [ ] Unit: extend `tests/test_queue_supervision.sh` (a fake `claude` and real hooks): no marker re-blocks; 3 stalls park the item and start the next; `FAIL` queues the gaps; a `PASS` at a stale sha does not end the run; a third `FAIL` parks; an unreadable `state` reads as parked.
- [ ] Live: one real run on haiku in a scratch repo with a two-line `Done when` (a test that must pass and a file that must exist), the first deliberately unmet. Pass: `state` ends `done`, `verify-rounds` is 1, and the base session gets the mail.
- [ ] Perf: the Stop hook's added time on an ordinary drain Stop, against trunk. It fails past 50 ms.
- [ ] Gate: ghost `run_all`.

### PR 3: the skill, the reconcile, and the docs

- [ ] Depends on: PR 2
- [ ] Files: `skills/unattended/SKILL.md`, `docs/hooks.md`, `docs/commands.md`, `README.md`, `CHANGELOG.md`
- [ ] Change: `/unattended` drafts the brief, confirms tasks and the allowlist, and spawns. The spawned-by mail asks the base to reconcile its task list.
- [ ] Result: from a base session holding two pending tasks, `/unattended` asks once, then spawns a run that takes the confirmed task only.
- [ ] Unit: `tests/test_docs.sh` for the new flag and skill.
- [ ] Live: Alex runs `/unattended` once on a real small goal and walks away. This PR waits for his review before merge.
- [ ] Gate: ghost `run_all`.

## Open questions

1. Is `bypassPermissions` the right mode for runs? It is what you use daily and what P1 measured. `auto` adds the classifier, but may deny the eris command before the allowlist sees it.
2. Does `denyInsteadOfPrompting` deny a safety-check prompt itself? The guard answers those either way. The answer only decides whether the setting is a backstop for them.
3. Does a `PermissionRequest` `allow` from a subagent pass the `rm` check? Deny was measured from a subagent, allow from the main agent. PR 1's live check covers it.
