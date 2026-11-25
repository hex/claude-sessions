# Unattended runs: a spawned feature session that works to a verified done

Date: 2026-11-25
Status: design, awaiting go
Grounding: a 12-seat council (`.claude/council-cache/council-1795589915.md`), a Fable read of the Claude Code 2.1.332 bundle, and six rounds of live probes run the same day. The probe results and Alex's rulings are in the session narrative, entries of 2026-11-25.

## What it does

You type `/unattended <goal>` in a cs session while you are still at the keyboard. Claude drafts a brief with you, shows the pending Claude Code tasks in this session's list, and you confirm which ones the run takes. cs then spawns a feature session, `<base>@<task>`, in its own worktree. That session works the goal and the confirmed tasks without asking you anything. It stops when the brief's `## Done when` holds at the current `HEAD`, or when a breaker parks it. Either way, cs writes a report and mails the base session, so the outcome waits for you there.

The run's work stays on the feature branch until you run `/finish`. The run cannot push, publish, merge, or send messages through the routes listed under "Rails". Those rails narrow what a run can do; they are not a sandbox, and the section says where they stop.

## Rulings this design carries out

- The run decides reversible, in-scope choices itself and logs each one. Three failed fixes on one item, or a third review round on one item that still finds defects, parks that item, and the run goes on with the others. Actions on the never list stay denied.
- The run is a separate spawned session with settings fixed at launch, not a mode switched on inside a running conversation.
- The run works through the pending Claude Code tasks you confirm at launch, older ones included. Every question is asked before you walk away. None is asked after.

## Facts the design rests on

Measured on Claude Code 2.1.332 in an isolated tmux server unless the row says "read". The eris rows replay the shape of the mutation-test command from the original screenshot: `B=$(cat …b64); … wh eris -- gtimeout … bash -lc "echo $B | base64 -d > x.mjs && node x.mjs mod; rc=\$?; rm -f x.mjs; exit \$rc"`, which raises "This shell -c script runs rm and could not be checked".

| Fact | Evidence |
|---|---|
| `--disallowedTools AskUserQuestion` removes the tool. | live (G) |
| A `PreToolUse` hook can deny `AskUserQuestion`, and the model reads the reason verbatim. | live (P2) |
| `permissions.denyInsteadOfPrompting` also removes `AskUserQuestion`, but it refuses the eris command before any `PermissionRequest` hook runs, so no hook can allow it. | live (P2, P4-A, P4-C) |
| Under `bypassPermissions`, a `PermissionRequest` hook runs before the eris dialog, in the main agent and in a subagent (whose input carries `agent_id`, `agent_type`). The hook's `allow` runs it (main agent); its `deny` shows no dialog and the agent, subagent included, reads the message. | live (P1) |
| Under `auto`, the hook's `allow` runs the eris command in the main agent. In a subagent the check refuses it with no hook event. | live (P5-E, P5-F) |
| Under `acceptEdits`, the hook runs but its `allow` does not stop the dialog. | live (P5-D) |
| An unanswered safety-check dialog is denied after about two minutes ("to avoid holding up an unattended session"). | live (P1); `autoDenyWindow` read |
| `--settings` hooks run beside the user's own: each probe Stop showed "Ran 9 stop hooks", the probe hook among them. | live (P3) |
| A `Stop` hook that always blocks is called 9 times on turns with no tool call; then Claude Code prints "A hook blocked the turn from ending 9 consecutive times—overriding and ending turn" and nothing restarts the turn. A turn with a tool call resets the count. | live (P3); the reset is read |
| `sandbox` with `network.allowedDomains: ["registry.npmjs.org"]`, `allowUnsandboxedCommands: false` under `auto` did not block `curl https://github.com` or `git ls-remote` to GitHub, with Code Mode on and off. | live (P6); cause not found |
| `/goal` is a model-judged `Stop` check that `/clear` removes, so it does not survive a cs rotation. | read |
| cs's own `PermissionRequest` hook is registered for `Write|Edit` only (`install.sh.in:1026`). | read |

Two consequences shape everything below. No permission mode lets a hook approve the eris command from a subagent, so the run's policy steers the model away from that shape: a multi-step remote job goes in a script file, and `wh eris -- bash run.sh` raises no check. And `denyInsteadOfPrompting` is not used, because it removes the guard's only path.

## Shape

### The run's files

All run state lives in `$CS_FILES/unattended/` of the spawned session (`.cs/local/`, or `.cs/private/` in an encrypted session). Every hook write goes through `cs_write_atomic`.

| File | Writer | Contents |
|---|---|---|
| `state` | cs, the Stop hook | One word: `running`, `verifying`, `done` or `parked` |
| `brief.md` | `cs -spawn --unattended` | The frozen brief: the six feature headings plus `## Allowed commands` and `## Tasks` |
| `settings.json` | `cs -spawn --unattended` | The launch settings: the guard's hook entries |
| `start-sha` | `cs -spawn --unattended` | `HEAD` when the run began |
| `progress` | the Stop hook | `<HEAD> <diff hash> <decisions.md size>`, the last progress reading |
| `stalls`, `blocks` | the Stop hook | Item stalls, and consecutive blocks without progress across the run |
| `verify-rounds` | the Stop hook | A count, 0 to 3 |
| `checks/` | the Stop hook | One file per `Done when` command item: the command, its exit code, the output tail, the sha |
| `verdict` | the verifier subagent | `PASS <sha>` or `FAIL <sha>`, then one line per unmet statement item |
| `decisions.md`, `parked.md` | the model | Decisions (question, options, choice, reason, reversible or not); parked items (what, why, what unblocks it) |
| `facts.md` | the Stop hook | The facts report, written at every transition to `done` or `parked` |
| `report.md` | the model | The prose report, asked for after `facts.md` exists |

Lifecycle and policy events also go to the existing inbox, `notifications.jsonl`: `unattended_denied` (tool, command, `agent_id`), `unattended_approved`, `unattended_item_parked`, `unattended_verified` and `unattended_finished`. `cs -queue log` prints them.

### The run's states

```mermaid
graph LR
  s((spawn)) --> R[running]
  R -->|queue empty| V[verifying]
  V -->|checks pass, PASS at HEAD| D((done))
  V -->|gaps queued| R
  R -->|run breaker| P((parked))
  V -->|3rd failed round| P
```

The Stop hook is the only writer of `state` after launch. It derives each step from the files that exist, so the next Stop resumes a run that crashed at any point. An unreadable `state` reads as `parked`. A `verdict` or a check file at another sha reads as missing.

## Components

### 1. The `/unattended` skill: everything that needs you happens here

A skill (`skills/unattended/SKILL.md`) runs in the base session while you are present.

1. It drafts the brief with you. `## Done when` holds one item per line. An item is a command whose exit code decides it, or a statement the verifier checks by reading the repo. The skill pushes for command items, because cs runs those itself.
2. It reads the session's task list with `TaskList`, shows every pending task, and asks with one multi-select `AskUserQuestion` which ones the run takes. The chosen tasks go into `## Tasks` with their ids.
3. It proposes `## Allowed commands`: patterns the guard may approve when Claude Code would otherwise prompt. You confirm or edit the list.
4. It runs `cs -spawn <base>@<task> --brief <file> --unattended` and says how to watch (`tmux attach -t cs`).

### 2. `cs -spawn --unattended`: fixes the run's settings at launch

`--unattended` requires `--brief` and a feature name, and refuses a brief with no `## Done when` items. It extends the existing feature-brief check (`_require_feature_brief`, `lib/52-spawn.sh`). It writes the run's files, queues one item for the goal and one per confirmed task, and records `state=running`.

The launch (`lib/75-launch.sh`, all three `exec` sites, the resume arm included) reads `state`. While it says `running` or `verifying`, the launch adds the flags and environment of the next section.

### 3. Rails

Each rail names what it stops and how far it holds.

| Rail | Stops | Holds until |
|---|---|---|
| `--permission-mode auto` | Commands the classifier judges risky reach the guard instead of running | the classifier misjudges a command |
| `--disallowedTools AskUserQuestion` and the message-sending MCP tools (Slack, Gmail) | Questions, and messages through those tools | a message sent another way, such as `curl` to a webhook |
| `GH_CONFIG_DIR` set to an empty directory, `GH_TOKEN` and `GITHUB_TOKEN` unset | `gh release`, `gh pr merge`, `gh pr create`, `gh api` writes | a token read from elsewhere |
| A push URL that fails, set for the run's git through `GIT_CONFIG_COUNT` environment entries | `git push` from the worktree | a command that clears the environment |
| `hooks/unattended-guard.sh` on `PreToolUse` (`Bash|Write|Edit`) | The never list by command text (`git push`, `gh` write verbs, `npm publish`, `sudo`, `install.sh`, `cs -rm`, `cs -update`, `cs -msg` to anyone but the spawner); writes outside the worktree and its session directory; a main-agent write to `verdict` | a command spelled to dodge the text match |
| The same guard on `PermissionRequest` (matcher `""`) | Every prompt: allow when it matches `## Allowed commands` and nothing on the never list, deny otherwise with a message that names the reroute | a subagent's safety check, which never reaches it under `auto` |
| `--append-system-prompt-file hooks/unattended-policy.md` | The scoped rule waiver, the never list, the done marker, the script-file rule for remote jobs, where decisions and parked items go | the model ignoring it; the rails above do not depend on it |

The guard reads `tool_input` with `jq` at the boundary and never `eval`s it. Every approval is logged and listed in the report. `## Allowed commands` is Alex's authorization: `wh * -- *` approves anything on a workhorse.

Claude Code's own sandbox would be the rail that holds where these stop: a network allowlist instead of text matching. P6 found that the settings tried did not block GitHub. If Fable's validation finds the setting that does (`network.strictAllowlist` is the lead), the sandbox replaces the `GIT_CONFIG` and `GH_CONFIG_DIR` rails, with `wh` and `ssh` listed in `excludedCommands`.

### 4. The drain's unattended branch: `hooks/stop-blocks.sh`

The run is the existing walk-away queue with a mode file. It keeps the drain's turn handling, breakers, inbox, background-task hold, and spawned-by mail. While `state` is `running` or `verifying`:

| Case | Ordinary drain | Unattended run |
|---|---|---|
| The turn ends without the line `cs-task-done` | The task counts as done | Block: keep working on this item; decide, do not ask |
| A blocked Stop with `HEAD`, the diff hash and `decisions.md` unchanged | n/a | `stalls` +1 and `blocks` +1. 3 stalls park the item. 6 `blocks` park the run, below Claude Code's override at 9. A Stop with progress resets both. |
| `cs-task-failed`, or 5 tool failures | The run parks | The item is parked and the next one starts |
| Context 85% | The run parks | Unchanged; the forced rotation at 80% (`CS_ROTATE_FORCE_CTX`) normally runs first, and `state` survives `/clear` |
| Five-hour window 85% | The run parks | Unchanged |
| A background agent still runs | The Stop pops nothing | Unchanged; this is what lets the verifier run in the background |
| The queue empties | "all tasks complete" | `state=verifying` and the verify stage starts |

**The verify stage.**
1. The hook starts each `Done when` command item detached, the way the staged retire uses `retire-runs/`, and writes its result to `checks/` with `HEAD`'s sha. These results are cs's, not the model's.
2. For statement items, the hook blocks and asks the model to dispatch one subagent whose prompt is `brief.md`'s `## Goal` and the statement items, with fixed instructions to change nothing and to write `verdict`. The guard refuses a `verdict` write that carries no `agent_id`. That check reads one field. It does not stop a determined main agent, so the report calls statement verdicts model-attested.
3. On a later Stop, all checks at `HEAD` exited 0 and `verdict` says `PASS` at `HEAD`: `state=done`. Otherwise each failed check and each gap line is queued as an item, `verify-rounds` +1, and `state=running`. The third failed round parks the run.

**The end.** At every transition to `done` or `parked`, the hook writes `facts.md` and sends the spawned-by mail before it asks the model for anything. A run that parks on the five-hour window, or one Claude Code ends at the block cap, still leaves both. The hook then blocks once to ask for `report.md`.

### 5. The reports

`facts.md`, written by the hook from files alone:
1. Outcome, `done` or `parked`, and the breaker or check that decided it.
2. The branch, and the commits since `start-sha`.
3. Each `Done when` item: the check's exit code and sha, or the verdict line.
4. Every denied and every approved command, from the inbox.
5. Each base task id with the item's end state.

`report.md`, written by the model: the decisions that cannot be undone, each parked item with the one action that unblocks it, and what is left.

The mail carries the outcome and both paths. The base session's mail wake delivers it, and its text asks the base conversation to mark the listed base tasks done, the reconcile step a rotation already uses.

## Breakers

| Breaker | Trips at | Action |
|---|---|---|
| Item failures | 5 tool failures, or `cs-task-failed` | Park the item |
| Item stalls | 3 blocked Stops with no progress | Park the item |
| Run blocks | 6 consecutive blocks with no progress | Park the run |
| Verify rounds | 3rd failed round | Park the run |
| Context | 85% | Park the run |
| Five-hour window | 85% | Park the run |

## Not in v1

- A mode switched on inside a running session; settings that hold only at launch decide this.
- Answering `AskUserQuestion` through `updatedInput`: unverified, and filling in answers would fake your consent.
- `denyInsteadOfPrompting`: it refuses the commands the guard exists to allow.
- A watcher outside Claude Code: the guard answers every prompt that reaches it, and Claude Code's two-minute auto-deny covers the rest.
- More than one unattended run from one base at a time.
- A status line or tab title for the run; those surfaces need consent.

## Delivery

Three PRs, landed in order, each branching from the one before. Each gate runs on ghost.

### PR 1: launch, rails and guard

- [ ] Depends on: nothing
- [ ] Files: `lib/52-spawn.sh`, `lib/75-launch.sh`, `hooks/unattended-guard.sh`, `hooks/unattended-policy.md`, `build.sh`, `install.sh.in`
- [ ] Change: `cs -spawn --unattended` writes the run's files and the queue; the launch adds the rails; the guard enforces the never list and the allowlist.
- [ ] Result: a spawned run has no `AskUserQuestion`; an allowlisted command that prompts runs in the main agent; `git push` and `gh pr create` fail; an unlisted prompt is denied; each is logged.
- [ ] Unit: a suite driving `unattended-guard.sh` with raw `PermissionRequest` and `PreToolUse` inputs captured from Claude Code (P4 saved two in the session scratchpad; PR 1 recaptures them into `tests/fixtures/`): allow, deny, the never list over the allowlist, a `verdict` write with and without `agent_id`.
- [ ] Live: the probe kit in a spawned run, `wh` stubbed by absolute path. Pass: the main-agent eris command runs once with no dialog; the subagent's is refused and the model reroutes through a script file; `git push` and `gh pr create` fail; `notifications.jsonl` holds every event.
- [ ] Perf: the guard's added time per `Bash` call, against a run without it. It fails past 100 ms at the median.
- [ ] Gate: `run_all`, `lint_shell`, bash 3.2.

### PR 2: the drain's unattended branch

- [ ] Depends on: PR 1
- [ ] Files: `hooks/stop-blocks.sh`, `lib/55-queue.sh`
- [ ] Change: the done marker, the stall and block counters, item parking, the verify stage with cs-run checks, `facts.md` and the mail at each transition.
- [ ] Result: a toy goal in a scratch repo reaches `done` after one failed round, with `facts.md` and `report.md` present.
- [ ] Unit: extend `tests/test_queue_supervision.sh` (a fake `claude` and real hooks): no marker re-blocks; 3 stalls park the item; 6 blocks park the run and write `facts.md` and the mail before any model turn; a failed check queues a gap; a `PASS` at a stale sha does not end the run; an unreadable `state` reads as parked.
- [ ] Live 1: one real run on haiku with a two-item `Done when` (a test that must pass, a file that must exist), the first unmet at start. Pass: `state` ends `done`, `verify-rounds` is 1, the base gets the mail.
- [ ] Live 2: the same run with `CS_ROTATE_FORCE_CTX` set low enough to rotate mid-run. Pass: the run survives the `/clear` and still ends `done`.
- [ ] Perf: the Stop hook's added time on an ordinary drain Stop, against trunk. It fails past 50 ms.
- [ ] Gate: `run_all`.

### PR 3: the skill, the reconcile and the docs

- [ ] Depends on: PR 2
- [ ] Files: `skills/unattended/SKILL.md`, `docs/hooks.md`, `docs/commands.md`, `README.md`, `CHANGELOG.md`
- [ ] Change: `/unattended` drafts the brief, confirms the tasks and the allowlist, and spawns; the spawned-by mail asks the base to reconcile its task list.
- [ ] Result: from a base holding two pending tasks, `/unattended` asks once, then spawns a run that takes only the confirmed task.
- [ ] Unit: `tests/test_docs.sh` for the new flag and skill.
- [ ] Live: Alex runs `/unattended` once on a real small goal and walks away. This PR waits for his review.
- [ ] Gate: `run_all`.

## Decisions for Alex

1. **Permission mode: `auto` (recommended) or `bypassPermissions`.** `auto` adds the classifier in front of every risky command, and the guard can still approve the eris command in the main agent. `bypassPermissions` is what you run daily and lets the guard see a subagent's safety check, but nothing stands between the model and a risky command except the text rails. Neither lets a subagent run the eris shape; the script-file rule covers that.
2. **Sandbox: adopt it if validation finds a working network allowlist.** It is the only rail here that is not text matching.
