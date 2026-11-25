# Drain rotation fix

Date: 2026-11-25
Status: bug fix design, second draft, awaiting go. Split out of the unattended runs spec (`2026-11-25-unattended-runs-design.md`), which depends on it. This draft writes the drain's Stop hook as one state table, after a third Fable review found transitions the first draft left out.
Grounding: three Fable reads of `mods/cs/hooks/register.tsx`, `hooks/stop-blocks.sh` and the Claude Code 2.1.332 bundle. Nothing here is measured yet.

## The bug

A walk-away drain blocks every Stop while items remain. The mod starts a forced rotation only from `turn.complete` (`register.tsx:584-597`), and the bundle suggests a blocked Stop continues the same turn rather than completing it (`transition: {reason: "stop_hook_blocking"}`; `turn.complete` is emitted once, in the run's `finally`). A long queue therefore parks on the 85% context breaker instead of rotating at the mark (`CS_ROTATE_FORCE_CTX`, default 80).

## The fix in one paragraph

The drain stops waiting for the mod to notice. At the mark, the hook itself asks the model to run the `rotate` skill, which writes and arms a handoff naming the item to continue. Once a handoff is armed, the hook lets that Stop through. The turn then completes, and the mod's existing armed-handoff path starts its countdown and runs `/clear` (the armed-handoff branch of `forceRotation`, `register.tsx:1976`). The rotation kick wakes the fresh conversation on the handoff. A deadline wake recovers every case where the `/clear` never comes. The hook reads every decision from its own files and from the `session_id` in its input, so it needs no record of the mod's internals.

## State

`queue.state` gains one value, `rotating`. The queue folder gains:

| File | Contents |
|---|---|
| `rotation` | The conversation id that entered `rotating`, the deadline nonce once the Stop has passed, and the count of Stops that ended without an armed handoff |
| `rotation-declined` | Conversation ids that may not rotate again; a deadline wake adds to it |

The session's `$CS_FILES/wake/` is a new watched folder. Every wake file there has a unique name (`rotation-<nonce>`), because a rewritten fixed name is not known to fire `FileChanged` each time.

The mark is read the way the mod reads it (`forceThreshold`, `register.tsx:1940`): the cs settings file first, then the environment; `off` or `0` turns rotation off; a value outside 1 to 100 is 80. The hook compares it with the context percentage it already reads for the 85% breaker. The mod does not re-check the percentage on the armed-handoff path, so the two readings cannot disagree about whether to rotate.

## The Stop hook, state by event

Rows are checked top to bottom; the first that matches acts. Rows marked "today" are the current drain, unchanged.

### `Stop` while `draining`

| # | Condition | Action |
|---|---|---|
| D1 | No usable current-task record | Park; nothing logged done (today) |
| D2 | The failure line, or tool failures past the breaker | Park; the task stays first, nothing logged done (today) |
| D3 | A background agent, workflow or cloud session runs | Let the Stop through; nothing popped (today) |
| D4 | Otherwise | Pop the task that ended and log it done (today), then go on |
| D5 | The queue is now empty | Finish: mail the spawner, delete `spawned-by` (today) |
| D6 | Context at 85%, or the five-hour window at 85% | Park before handing out the next task (today) |
| D7 | Context at or over the mark, rotation on, and this `session_id` not in `rotation-declined` | Write the next task as current, record `rotating` and this `session_id` in `rotation`, and block: "run the rotate skill now; its handoff names this task as the one to continue: <task>; then end your turn" |
| D8 | Otherwise | Hand out the next task (today) |

D7 comes after the pop, as the context trip in D6 does (`stop-blocks.sh:905-917`): the task that ended is logged done before anything else happens, so the handoff never names a finished task.

### `Stop` while `rotating`

| # | Condition | Action |
|---|---|---|
| R1 | `session_id` differs from the one in `rotation` | The rotation happened, and this Stop ends the fresh conversation's first turn, which worked the current task. Record `draining`, delete `rotation`, and run the `draining` table |
| R2 | The failure line | The rotation failed. Add this `session_id` to `rotation-declined`, record `draining`, and hand out the current task again without popping it |
| R3 | A handoff is armed | Let the Stop through. The first time, write a nonce into `rotation` and start a detached timer (`perl` and `setsid`, as the staged retire does at `stop-blocks.sh:833-841`) that writes `wake/rotation-<nonce>` after `CS_ROTATE_DEADLINE` seconds, 180 by default |
| R4 | No handoff armed, fewer than 3 such Stops | Count it in `rotation` and block: "arm the handoff, then end your turn" |
| R5 | No handoff armed, the 3rd such Stop | As R2 |

### `FileChanged` on `wake/rotation-<nonce>`

| # | Condition | Action |
|---|---|---|
| W1 | `queue.state` is `rotating`, the nonce matches `rotation`, and `session_id` is the one in `rotation` | The `/clear` never came. Add the `session_id` to `rotation-declined`, disarm the handoff so a later `/clear` by the person does not resume a stale task, record `draining`, and wake the conversation: "the rotation did not run; continue with this task: <task>" |
| W2 | Otherwise | Nothing; the wake is stale |

W1 covers every reason the mod declines: the session is not vetted, the mod does not own rotation, the countdown refuses the `/clear` (a dialog, a survey, a band that is not drawn, `register.tsx:2052-2063`), or the mod is not loaded. The cost is one wait of `CS_ROTATE_DEADLINE` per conversation. A countdown that is still running when the deadline fires is not possible while the countdown lasts 20 seconds (`register.tsx:100`) and the deadline 180. After W1, D6 parks the queue at 85% as today.

### `FileChanged` on a kick, `SessionStart`, `CwdChanged`

The kick wakes the fresh conversation on the handoff (today, `stop-blocks.sh:389-441`). `SessionStart` and the `CwdChanged` branch each return the full watch list (`session-start.sh:1160-1168`, `stop-blocks.sh:349-356`), so both add `wake/`, and the launch makes the folder before anything watches it.

## Delivery

### One PR

- [ ] Depends on: nothing
- [ ] Files: `hooks/stop-blocks.sh`, `hooks/session-start.sh`, `tests/test_queue_supervision.sh`, `docs/hooks.md`, `CHANGELOG.md`
- [ ] First: measure whether `turn.complete` fires on a blocked Stop, with the mod loaded and a drain running. If it does, the mod's own forced `/rotate` (`register.tsx:1998` on) can start mid-drain, and it must stand down while `queue.state` is `draining` or `rotating`; that adds `register.tsx` to the files.
- [ ] Change: the `rotating` state, the rows D7, R1 to R5 and W1, the `wake/` folder in both watch lists, and `CS_ROTATE_DEADLINE`.
- [ ] Result: a three-item queue that crosses the mark after the first item rotates once and logs each item done exactly once.
- [ ] Unit (a fake `claude` and real hooks, extending `tests/test_queue_supervision.sh`):
  - D7 fires at the mark after the pop, and not with rotation off, `off`, `0`, or the conversation declined.
  - D2 wins over D7: a failure at the mark parks and does not rotate.
  - R1 with a new `session_id` pops the task the fresh conversation worked, once.
  - R3 starts one timer for any number of Stops that pass; R4 and R5 decline after 3 Stops with no handoff.
  - W1 with a matching nonce and `session_id` resumes the drain, disarms the handoff and declines the conversation; a stale nonce, another `session_id`, or a state other than `rotating` does nothing.
  - `wake/` stays watched after a `cd`, and the folder exists before the first watch.
- [ ] Live 1: a real drain on haiku with the mod loaded and `CS_ROTATE_FORCE_CTX` low. Pass: one handoff, one `/clear`, every item done once.
- [ ] Live 2: the same with the mod's rotation refused (an unvetted session) and `CS_ROTATE_DEADLINE` at 30. Pass: the deadline wakes the session, the drain resumes, no second rotation is tried in that conversation.
- [ ] Gate: `run_all`, `lint_shell`, bash 3.2.
