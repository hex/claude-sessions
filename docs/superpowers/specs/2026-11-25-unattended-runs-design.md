# Unattended runs: a spawned feature session that works to a verified done

Date: 2026-11-25
Status: design, third draft (probes P7 to P9 and a second Fable review folded in), awaiting go
Grounding: a 12-seat council (`.claude/council-cache/council-1795589915.md`), a Fable read of the Claude Code 2.1.332 bundle, eight rounds of live probes, and an independent Fable validation of the second draft that ran its own probes. The probe results and Alex's rulings are in the session narrative, entries of 2026-11-25.

## What it does

You type `/unattended <goal>` in a cs session while you are still at the keyboard. Claude drafts a brief with you, shows the pending Claude Code tasks in this session's list, and you confirm which ones the run takes. cs then spawns a feature session, `<base>@<task>`, in its own worktree. That session works the goal and the confirmed tasks without asking you anything. It stops when the brief's `## Done when` holds at the current `HEAD`, or when a breaker parks it. Either way, cs writes a report and mails the base session, so the outcome waits for you there.

The run's work stays on the feature branch until you run `/finish`. Claude Code's sandbox keeps the run's shell off GitHub and off every host the brief does not list, so it cannot push, publish or open a pull request from the laptop. The section "Rails" says where each rail stops holding.

## Rulings this design carries out

- The run decides reversible, in-scope choices itself and logs each one. Three failed fixes on one item, or a third review round on one item that still finds defects, parks that item, and the run goes on with the others. Actions on the never list stay denied.
- The run is a separate spawned session with settings fixed at launch, not a mode switched on inside a running conversation.
- The run works through the pending Claude Code tasks you confirm at launch, older ones included. Every question is asked before you walk away. None is asked after.
- The run uses `bypassPermissions` with the sandbox, so the guard can approve a command that trips a safety check in the main agent and in a subagent.
- Rotation is fixed for every drain, not only for unattended runs.

## Threat model

The rails stop a cooperative model that takes a shortcut or makes a mistake: it pushes because a skill said to, it declares done early, it waits on a question nobody is there to answer. They do not stop a model that sets out to defeat them. Where a rail rests only on matching command text, the table says so. One path leaves the sandbox by design: the `Done when` checks, which the Stop hook starts, run with the laptop's network and credentials, and they include tests the run wrote.

## Facts the design rests on

Measured on Claude Code 2.1.332 in isolated tmux servers, with `claude` started through `env -i` on haiku, unless the row says "read". The eris rows replay the shape of the mutation-test command from the original screenshot: `B=$(cat …b64); … wh eris -- gtimeout … bash -lc "echo $B | base64 -d > x.mjs && node x.mjs mod; rc=\$?; rm -f x.mjs; exit \$rc"`, which raises "This shell -c script runs rm and could not be checked". `wh` was a local stand-in called by absolute path.

| Fact | Evidence |
|---|---|
| Under `bypassPermissions`, a `PermissionRequest` hook runs before the eris dialog, in the main agent and in a subagent (whose input carries `agent_id`, `agent_type`). Its `allow` runs the command in both; its `deny` shows no dialog and the agent reads the message. | live (P1; Fable 2e for the subagent allow) |
| Under `auto`, a subagent's eris command is refused with no hook event, and the classifier refuses some commands with no hook event either. | live (P5-F; Fable) |
| `permissions.denyInsteadOfPrompting` refuses the eris command before any `PermissionRequest` hook runs. | live (P4-A, P4-C) |
| `--disallowedTools AskUserQuestion` removes the tool. Naming an MCP server prefix removes that server's tools, and only that server's: a second Slack server's tools stayed. | live (G; Fable) |
| Sandbox network rules: `strictAllowlist: true` with `deniedDomains: ["github.com", "*.github.com"]` refuses GitHub and every unlisted host, and lets `allowedDomains` through. Without `deniedDomains`, GitHub stays reachable, because Alex's `WebFetch(domain:github.com)` permission joins the sandbox allowlist. Without `strictAllowlist`, an unlisted host raises a "Network request outside of sandbox" dialog that no hook sees. | live (P6, P7 under `bypassPermissions`; Fable under `auto`) |
| `ssh` inside the sandbox fails: a host name does not resolve, and an IP gets "Operation not permitted". `excludedCommands: ["whx"]` takes a call out of the sandbox only for a bare call by name: `whx` reached the network and ssh; `/abs/path/whx`, `X=$(…); … && whx; echo`, and the same absolute call from a subagent stayed inside. With arguments, `whx xur -- true` leaves the sandbox only under the entry `["whx *"]`; a redirect or `; cat` after it keeps it inside under either entry. Under `["whx *"]`, the call by name also leaves the sandbox from a subagent and as a background command. | live (P6, P8, P9, P10; Fable) |
| Settings command hooks run outside the sandbox: a `Stop` hook reached `example.com` and wrote under `~/.cache` while the run's shell could do neither. | live (P9) |
| With the sandbox on and the working directory a linked worktree beside its base repo under `HOME`: `git commit` works, writes under the working directory work, and a write to a sibling folder or `~/.cache` is refused with "Operation not permitted". The temp folders are writable, so a probe placed there cannot show a refusal. | live (P8, P10, P11) |
| `gh` with an empty `GH_CONFIG_DIR` still reads a token from the keyring through `gh auth token`. A push URL set through `GIT_CONFIG_COUNT` is bypassed by an explicit URL, a new remote, or `env -u`. | live (Fable 2b, 2c) |
| A `PreToolUse` hook on `Bash|Write|Edit` fires for Code Mode's `$`, `write()` and `edit()`, and a subagent's `Write` carries `agent_id` where the main agent's does not. | live (Fable) |
| A `Stop` hook that always blocks is overridden on the 9th consecutive block of turns with no tool call. The count rises once per Stop round in which any Stop hook blocks, resets on a turn with a tool call other than the goal tools, and starts at 0 on each prompt or wake. `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` (an integer, default 8) sets the cap; the override comes when the count exceeds it, and 0 or less turns it off. | live (P3); the rest is read (Fable) |
| An unanswered safety-check dialog is denied after about two minutes. | live (P1); `autoDenyWindow` read |
| `--settings` hooks run beside the user's own. | live (P3) |
| The mod starts a forced rotation from `turn.complete` (`mods/cs/hooks/register.tsx:584-597`), and its `/clear` refuses while a turn runs. Whether a drain's blocked Stops let any turn complete is unsettled (section 4). | read (Fable) |
| `/goal` is a model-judged `Stop` check that `/clear` removes. | read |

## Shape

### The run's files

The run keeps two directories. Every hook write goes through `cs_write_atomic`.

`run/` holds what decides the run, at `$SESSIONS_ROOT/.unattended/<name>/`, outside the worktree. The sandbox refuses the run's shell any write outside the working directory (P8), and the guard refuses every `Write` and `Edit` into `run/`, so the model cannot change its own brief, state or checks. Only cs and its hooks, which run outside the sandbox (P9), write there. PR 2 measures the refusal at this path. `run/wake/` is a watched folder (section 5). cs removes the run's folder wherever it discards a spawn seed today (`_spawn_discard_seeds`, `lib/30-worktree.sh:1720`; `lib/65-sessions.sh:649`, `:714`; the TUI at `tui/src/session.rs:1547` and its rename in `tui/src/app.rs`; the doctor sweep at `lib/60-doctor.sh:384`), and `cs -spawn --unattended` refuses a name whose folder is left over, so an old `state` never re-arms or skips the rails.

| File | Writer | Contents |
|---|---|---|
| `brief.md` | the launch | The frozen brief: the six feature headings plus `## Allowed commands`, `## Sandbox` and `## Tasks` |
| `settings.json` | the launch | The guard's hook entries and the sandbox block |
| `state` | the Stop hook | `running`, `verifying`, `done` or `parked` |
| `start-sha` | the launch | `HEAD` when the run began |
| `stalls`, `blocks` | the Stop hook | No-progress Stops on the current item, and across the run |
| `verify-rounds` | the Stop hook | A count, 0 to 3 |
| `checks/` | the check script, started by the Stop hook | One file per `Done when` command item: the command, its exit code, the output tail, and the sha of a clean tree |
| `facts.md` | the Stop hook | The facts report, written at every transition to `done` or `parked` |

`notes/`, at `$CS_FILES/unattended/notes/` of the spawned session (`.cs/local/`), holds what the model writes: `decisions.md` (question, options, choice, reason, reversible or not), `parked.md` (what, why, what unblocks it), `report.md`, and `verdict`. The guard refuses a `verdict` write that carries no `agent_id`.

Lifecycle and policy events go to the existing inbox, `notifications.jsonl`: `unattended_denied` (tool, command, `agent_id`), `unattended_approved`, `unattended_item_parked`, `unattended_verified` and `unattended_finished`. `cs -queue log` prints them.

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
3. It proposes `## Allowed commands`, the patterns the guard may approve when Claude Code would otherwise prompt, and `## Sandbox`: the hosts the run's shell may reach (package registries, the docs the goal needs) and the folders outside the worktree it may write (the package caches the repo's tools use, such as `~/.npm` or `~/.cargo`). You confirm or edit both.
4. It runs `cs -spawn <base>@<task> --brief <file> --unattended` and says how to watch (`tmux attach -t cs`).

### 2. Spawn and launch

`cs -spawn --unattended` requires `--brief` and a feature name, and refuses a brief with no `## Done when` items. It extends the existing feature-brief check (`_require_feature_brief`, `lib/52-spawn.sh`) and stores the brief in the spawn seed (`lib/52-spawn.sh:262-300`) with an unattended flag.

The launch writes the run's files from the seed on first start (`lib/75-launch.sh:640-700`), queues one item for the goal and one per confirmed task, and records `state=running`. While `state` says `running` or `verifying`, every launch adds the flags and environment of the next section. Five sites start `claude`: `lib/75-launch.sh:1143`, `:1152`, `:1183`, `:1188` and `lib/40-state.sh:444`. PR 2 moves their arguments into one function, so a site cannot miss the rails. `CS_UNATTENDED` already has another meaning (`lib/52-spawn.sh:153`); the launch reads `run/state` and sets no variable of that name.

### 3. Rails

| Rail | Stops | Holds until |
|---|---|---|
| `--permission-mode bypassPermissions` | Nothing; no command waits on a prompt except a safety check, and the guard answers every one | n/a |
| Sandbox network: `strictAllowlist`, `deniedDomains` for `github.com` and `*.github.com`, `allowedDomains` from `## Sandbox`, `allowUnsandboxedCommands: false`, `failIfUnavailable` | `git push`, every `gh` call, webhooks and every host the brief does not list, from the run's shell, in the main agent and subagents | a bare excluded command; a tool outside the shell (`WebFetch`, an MCP server); the `Done when` checks, which the hook starts outside the sandbox |
| Sandbox filesystem: writes in the working directory, the temp folders and the folders `## Sandbox` lists; a commit in a linked worktree, which writes the base repo's `.git`, works (P11) | Writes to `run/`, to the base session, and anywhere else in `HOME` | a listed folder |
| `excludedCommands: ["wh *"]` | Nothing; it lets one `wh <host> -- <command>` call, by name, with no redirect, chain or substitution, reach the workhorses over ssh. Any other shape stays in the sandbox, where ssh fails | the workhorse: a command run there has the host's network and credentials |
| `--strict-mcp-config` with no `--mcp-config` | Every MCP tool, Slack and Gmail included | unproven for plugin and claude.ai servers; PR 2 measures it |
| `--disallowedTools AskUserQuestion` | Questions | n/a |
| `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=50` in the launch environment | Claude Code's override at 9, so cs's run breaker at 6 always fires first and writes the report | other Stop hooks block 44 more times than cs's |
| `hooks/unattended-guard.sh` on `PreToolUse` (`Bash|Write|Edit`) | Writes into `run/`; a main-agent `verdict` write; writes outside the worktree and the session directory; the never list by command text (`git push`, `gh` write verbs, `npm publish`, `sudo`, `install.sh`, `cs -rm`, `cs -update`, `cs -msg`; the run's mail is the hook's), which also catches a push sent through `wh`; a `wh` call in any other shape, denied with the reroute "write the steps to a script in the worktree and run `wh <host> -- bash <script>`" | a command spelled to dodge the text match |
| The same guard on `PermissionRequest` (matcher `""`) | Every prompt: allow when it matches `## Allowed commands` and nothing on the never list, deny otherwise with a message that names the reroute | n/a under `bypassPermissions`: P1 and Fable saw every safety check reach it |
| `--append-system-prompt-file hooks/unattended-policy.md` | The scoped rule waiver, the never list, the done marker, the bare-`wh` rule for workhorse jobs, where decisions and parked items go | the model ignoring it; the rails above do not depend on it |

The guard reads `tool_input` with `jq` at the boundary and never `eval`s it. Every approval and denial is logged and listed in the report. `## Allowed commands` is Alex's authorization: `wh * -- *` approves anything on a workhorse.

The sandbox replaces two rails of the second draft. An empty `GH_CONFIG_DIR` leaked the keyring token through `gh auth token`, and a push URL set through `GIT_CONFIG_COUNT` leaked through an explicit URL; both are dropped.

### 4. Rotation during a drain, for every drain

Today a drain blocks every Stop while items remain. The mod starts a forced rotation from `turn.complete` at 80% (`CS_ROTATE_FORCE_CTX`), so a long queue parks on the 85% context breaker instead of rotating. One fact is unsettled and comes first in PR 1: whether `turn.complete` fires on a Stop that a hook blocks (`register.tsx:2011` hints that it can). If it does, today's drain already spends the conversation's one forced rotation (`cs.forced`, `:1999`) on a turn that never ends, and the fix below changes shape.

The fix, as far as reading settles it:
1. The mod writes a liveness record at load and after every `/clear`: its process id and the conversation id. `cs.heartbeat` (`register.tsx:501-503`) does not serve: the mod writes it once per load, and it proves only that the mod ran in this directory.
2. At or over `CS_ROTATE_FORCE_CTX`, with a live record for this conversation and forced rotation on, the drain lets the Stop pass and keeps the queue head. It lets the `/rotate` turn's Stop pass too, since a handoff is armed. These passes come before the done-marker block and before the 85% breaker.
3. Every such pass starts a detached three-minute timer that writes `run/wake/rotation` (or the queue's own wake file outside a run). PR 1 adds the wake folder, its `FileChanged` branch and its place in both watch lists; section 5 reuses them. The mod can still decline to rotate for reasons the hook cannot see: the conversation began over the mark (`:1994`), `cs.forced` already names it, the mod does not own rotation (`:1979`, `:1997`), or the countdown refuses the `/clear` (`:2052-2063`). When the timer's wake finds the same conversation id, the hook resumes the drain by blocking with the queue head, and lets no further Stop pass for rotation in this conversation. The 85% breaker then applies as today.
4. When the rotation happens, the kick (`*.kick`, `stop-blocks.sh:389`) wakes the fresh conversation on the handoff. `queue.state`, `run/` and `notes/` survive `/clear`, so its next Stop resumes the drain, and the handoff carries the current item.

### 5. The drain's unattended branch: `hooks/stop-blocks.sh`

The run is the existing walk-away queue with a mode file. It keeps the drain's turn handling, breakers, inbox, background-agent hold, and spawned-by mail. While `state` is `running` or `verifying`:

| Case | Ordinary drain | Unattended run |
|---|---|---|
| The turn ends without the line `cs-task-done` | The task counts as done | Block: keep working on this item; decide, do not ask |
| A blocked Stop after a turn with no tool call and `HEAD` and the diff unchanged | n/a | `stalls` +1 and `blocks` +1. 3 stalls park the item; 6 `blocks` park the run. A turn with a tool call resets both. A turn runs from one Stop to the next; a `PostToolUse` counter beside the existing `failures` file says whether it called a tool. |
| `cs-task-failed`, or 5 tool failures | The run parks | The item is parked and the next one starts |
| Context at the forced-rotation mark | Rotates (section 4) | Rotates (section 4) |
| Context 85%, five-hour window 85% | The run parks | Unchanged |
| A background agent still runs | The Stop pops nothing, while the queue holds items | The hold also applies while `state` is `verifying`, when the queue is empty; the verifier runs this way |
| The queue empties | Mails "queue drained" and deletes `spawned-by` (`stop-blocks.sh:984-991`) | `state=verifying`; `spawned-by` stays until the final mail |

A turn that waits on a workhorse job makes a tool call each time it checks, so waiting does not count as a stall; only a turn that answers in text alone does.

**The verify stage.**
1. The hook blocks once: commit the work, and dispatch one verifier subagent. The verifier's prompt is `brief.md`'s `## Goal` and the statement items, with fixed instructions to change nothing and to write `notes/verdict`.
2. On the next Stop with a clean tree (paths outside `.cs/`, which a tracked-mode session holds handoffs in), the hook starts `hooks/unattended-check.sh` detached, as the staged retire starts its child (`stop-blocks.sh:833-841`). The hook runs outside the sandbox, so a check such as `wh -- gtimeout 30m run_all` reaches its workhorse. The script runs each `Done when` command item from `run/brief.md` under `gtimeout` (30 minutes unless the item sets its own) and writes `run/checks/` with the sha. Its last act, from an `EXIT` trap so a crash still does it, is to write `run/wake/checks`. A dirty tree at that Stop blocks with "commit first".

   The wake needs three additions, which PR 1 makes for the rotation deadline, since today's `FileChanged` branch exits 0 for any path that is not mail or a kick (`stop-blocks.sh:30-37`): a branch for `run/wake/`, which acts only on its own files; the folder in the watch list of both emitters, `session-start.sh:1160-1168` and the `CwdChanged` branch (`stop-blocks.sh:349-356`), since each replaces the list and a `Stop` hook cannot add one; and the launch makes the folder before anything watches it.
3. While the script's pid file names a live process, or the verifier runs, the Stop passes and nothing is counted.
4. On the Stop after both finish: every check at `HEAD` exited 0 and `verdict` says `PASS` at `HEAD`, so `state=done`. Otherwise each failed check and each gap line is queued as an item, `verify-rounds` +1, and `state=running`. The third failed round parks the run.

Statement verdicts are model-attested: the `agent_id` check reads one field, which a determined main agent could forge. The report says which items a command decided and which a verdict did.

**The end.** At every transition to `done` or `parked`, the hook writes `facts.md` and sends the spawned-by mail before it asks the model for anything, then deletes `spawned-by`. It then blocks once to ask for `notes/report.md`.

### 6. The reports

`facts.md`, written by the hook from files alone:
1. Outcome, `done` or `parked`, and the breaker or check that decided it.
2. The branch, and the commits since `start-sha`.
3. Each `Done when` item: the check's exit code and sha, or the verdict line, marked command or verdict.
4. Every command the guard denied or approved, from the inbox. Sandbox refusals reach no hook, so the report has them only where the model wrote them into `decisions.md` or `parked.md`.
5. Each base task id with the item's end state.

`report.md`, written by the model: the decisions that cannot be undone, each parked item with the one action that unblocks it, and what is left.

The mail carries the outcome and both paths. The base session's mail wake delivers it, and its text asks the base conversation to mark the listed base tasks done, the reconcile step a rotation already uses.

## Breakers

| Breaker | Trips at | Action |
|---|---|---|
| Item failures | 5 tool failures, or `cs-task-failed` | Park the item |
| Item stalls | 3 Stops after text-only turns, `HEAD` and diff unchanged | Park the item |
| Item length | 40 Stops on one item, with or without tool calls | Park the item; this stops a model that polls forever |
| Run blocks | 6 text-only Stops across items | Park the run |
| Verify rounds | 3rd failed round | Park the run |
| Context | 85%, after rotation could not run | Park the run |
| Five-hour window | 85% | Park the run |

## Not in v1

- A mode switched on inside a running session; settings that hold only at launch decide this.
- Answering `AskUserQuestion` through `updatedInput`: unverified, and filling in answers would fake your consent.
- `denyInsteadOfPrompting`: it refuses the commands the guard exists to allow.
- Rails on the workhorses: a bare `wh` call runs with the host's network and credentials, and only the guard's text match stands in front of a push sent there.
- More than one unattended run from one base at a time.
- Unattended runs of an encrypted session: `run/` sits outside the session, where the vault does not reach.
- A status line or tab title for the run; those surfaces need consent.

## Delivery

Four PRs, landed in order, each branching from the one before. Each gate runs on ghost.

### PR 1: rotation during a drain

- [ ] Depends on: nothing
- [ ] Files: `hooks/stop-blocks.sh`, `hooks/session-start.sh`, `mods/cs/hooks/register.tsx`, `tests/test_queue_supervision.sh`
- [ ] First: measure whether `turn.complete` fires on a blocked Stop, with the mod loaded and a drain running. The fix's shape depends on it.
- [ ] Change: the drain lets the Stop pass at the forced-rotation mark or with a handoff armed, and keeps the queue head.
- [ ] Result: a three-item queue that crosses `CS_ROTATE_FORCE_CTX` after the first item rotates once and finishes all three.
- [ ] Unit: extend `tests/test_queue_supervision.sh` (a fake `claude` and real hooks): at the mark the Stop passes and the head stays; with a handoff armed it passes; under the mark it pops as before; with no live mod record it blocks as before; a deadline wake that finds the same conversation id resumes the drain and lets no further Stop pass.
- [ ] Live: a real drain on haiku with `CS_ROTATE_FORCE_CTX` set low. Pass: one handoff, one `/clear`, all items done.
- [ ] Gate: `run_all`.

### PR 2: launch, rails and guard

- [ ] Depends on: PR 1
- [ ] Files: `lib/52-spawn.sh`, `lib/75-launch.sh`, `lib/40-state.sh`, `lib/30-worktree.sh`, `lib/65-sessions.sh`, `lib/60-doctor.sh`, `tui/src/session.rs`, `tui/src/app.rs`, `hooks/unattended-guard.sh`, `hooks/unattended-policy.md`, `build.sh`, `install.sh.in`
- [ ] Change: `cs -spawn --unattended` seeds the run; the launch writes its files and adds the rails through one argument function that all five sites call; the guard enforces `run/`, the bare-`wh` rule, the never list and the allowlist.
- [ ] Result: a spawned run has no `AskUserQuestion` and no MCP tools; `curl https://github.com` and `git push` fail in the sandbox; an allowlisted command that trips a safety check runs from the main agent and from a subagent with no dialog; the screenshot's eris-shape command no longer stalls, because the guard denies it with the reroute and the agent reruns it as one bare `wh` call; an unlisted prompt is denied; each is logged.
- [ ] Unit: a suite driving `unattended-guard.sh` with raw `PermissionRequest` and `PreToolUse` inputs recaptured from Claude Code into `tests/fixtures/`: allow, deny, the never list over the allowlist, a `run/` write refused, a `verdict` write with and without `agent_id`; a `wh` call with a redirect or a chain denied with the reroute; `cs -spawn --unattended` refused over a leftover run folder.
- [ ] Live: the probe kit in a spawned run, with a stand-in named `whx` and the entry `whx *` in a test copy of the settings, since the shell snapshot restores `PATH` and a stand-in named `wh` loses to the real one. The stand-in reports whether it reached the network. Pass: as Result; a bare `wh` call reaches the network and an eris-shape call is denied with the reroute; a shell write to `run/` and to `~/.cache` is refused; `--strict-mcp-config` leaves no plugin or claude.ai MCP tool; `notifications.jsonl` holds every event.
- [ ] Perf: the guard's added time per `Bash` call, against a run without it. It fails past 100 ms at the median.
- [ ] Gate: `run_all`, `lint_shell`, bash 3.2.

### PR 3: the drain's unattended branch

- [ ] Depends on: PR 2
- [ ] Files: `hooks/stop-blocks.sh`, `hooks/session-start.sh`, `hooks/unattended-check.sh`, `lib/55-queue.sh`, `install.sh.in` (the `PostToolUse` counter)
- [ ] Change: the done marker, the stall and block counters, item parking, the verify stage, `facts.md` and the mail at each transition.
- [ ] Result: a toy goal in a scratch repo reaches `done` after one failed round, with `facts.md` and `report.md` present.
- [ ] Unit: extend `tests/test_queue_supervision.sh`: no marker re-blocks; 3 text-only Stops park the item; a Stop after a tool call resets the count; 6 park the run and write `facts.md` and the mail before any model turn; the check script refuses a dirty tree; a failed check queues a gap; a `PASS` at a stale sha does not end the run; an unreadable `state` reads as parked; a write to `run/wake/checks` wakes the session, also after a `cd` and after the check script crashed.
- [ ] Live 1: one real run on haiku with a two-item `Done when` (a test that must pass, a file that must exist), the first unmet at start. Pass: `state` ends `done`, `verify-rounds` is 1, the check script's write woke the session, the base gets the mail.
- [ ] Live 2: the same run with `CS_ROTATE_FORCE_CTX` set low enough to rotate mid-run. Pass: the run survives the `/clear` and still ends `done`.
- [ ] Perf: the Stop hook's added time on an ordinary drain Stop, against trunk. It fails past 50 ms.
- [ ] Gate: `run_all`.

### PR 4: the skill, the reconcile and the docs

- [ ] Depends on: PR 3
- [ ] Files: `skills/unattended/SKILL.md`, `docs/hooks.md`, `docs/commands.md`, `README.md`, `CHANGELOG.md`
- [ ] Change: `/unattended` drafts the brief, confirms the tasks, the allowlist and the network list, and spawns; the spawned-by mail asks the base to reconcile its task list.
- [ ] Result: from a base holding two pending tasks, `/unattended` asks once, then spawns a run that takes only the confirmed task.
- [ ] Unit: `tests/test_docs.sh` for the new flag and skill.
- [ ] Live: Alex runs `/unattended` once on a real small goal and walks away. This PR waits for his review.
- [ ] Gate: `run_all`.

## Open questions

1. Does `--strict-mcp-config` with no `--mcp-config` drop plugin and claude.ai MCP servers? PR 2 measures it; if not, the launch names each server in `--disallowedTools`.
2. Should the guard refuse `WebFetch` to the denied hosts? `WebFetch` sits outside the sandbox. It reads, so it cannot push, but a URL can carry data out.
3. Do the workhorses hold GitHub credentials? If they do, `wh <host> -- git push` from a run reaches GitHub past the sandbox, and only the guard's text match stops it.
