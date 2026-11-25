# Drain rotation fix

Date: 2026-11-25
Status: bug fix design, second draft, awaiting go. Split out of the unattended runs spec (`2026-11-25-unattended-runs-design.md`), which depends on it. This draft writes the drain's Stop hook as one state table, after a third Fable review found transitions the first draft left out. No reviewer has seen this design; its first box tests the premise it rests on.
Grounding: three Fable reads of `mods/cs/hooks/register.tsx`, `hooks/stop-blocks.sh`, `skills/rotate/SKILL.md` and the Claude Code 2.1.332 bundle, and the hand test below (measured 2026-11-25, two runs).

## The bug

A walk-away drain blocks every Stop while items remain. The mod starts a forced rotation only from `turn.complete` (`register.tsx:584-597`), and the bundle suggests a blocked Stop continues the same turn rather than completing it (`transition: {reason: "stop_hook_blocking"}`; `turn.complete` is emitted once, in the run's `finally`). A long queue then parks on the 85% context breaker instead of rotating at the mark (`CS_ROTATE_FORCE_CTX`, default 80).

## The fix in one paragraph

During a drain, the hook owns rotation and the mod stands down from its own forced `/rotate`. At the mark, the hook asks the model to run the `rotate` skill, which writes and arms a handoff naming the item to continue. Once a handoff is armed, the hook lets that Stop through. The turn then completes, and the mod's existing armed-handoff branch starts its countdown and runs `/clear` (`forceRotation`, `register.tsx:1976`). The rotation kick wakes the fresh conversation on the handoff. A deadline wake recovers every case where the `/clear` never comes. The hook reads every decision from its own files and from the `session_id` in its input.

## The premise, tested first

The design holds only if a handoff the model armed, followed by a Stop the hook lets through, makes the mod count down and run `/clear` in a spawned tmux window with nobody watching. `countZero` (`register.tsx:2049`) refuses when anything waits on the person and when neither the band nor the hint is drawn (`countHidden`). If a spawned window always refuses, every rotation ends in the deadline wake and the fix is only a delay. Before any hook code, then, comes a hand test in a spawned cs window: the model runs the `rotate` skill, ends its turn, and the countdown, the `/clear` and the kick are watched for. The same run captures a `Stop` input before and after the `/clear` (R1 needs `session_id` to change) and a `FileChanged` input (W1 needs `session_id`), into `tests/fixtures/`. It also measures whether `turn.complete` fires on a blocked Stop.

Measured, two runs in a detached tmux pane with no client, the installed cs 2026.11.8 and Claude Code 2.1.332: the premise holds. With a handoff armed and the Stop let through, the hint row counted from 19 seconds and `SessionStart` with `source: clear` came about 21.5 seconds after the Stop; the kick's `FileChanged` came 3.7 seconds later and the fresh conversation answered from the handoff. `session_id` in `Stop` input changes across the `/clear`, and `FileChanged` input carries the current one. `turn.complete` did not fire on a hook-blocked Stop (one run, read through `cs.pressed`, which the mod clears on every main-loop `turn.complete`): it fired 1.4 seconds after the Stop that passed. The mod's stand-down below is still needed, because a Stop that passes at the mark for another reason (D3) completes a turn. Not exercised: the rotate skill's forced path, where it asks nothing (step 8).

## State

`queue.state` keeps its values (`idle`, `armed`, `draining`); its readers (`hooks/stop-notices.sh:157-171`, `lib/55-queue.sh:295`, `tui/src/session.rs:560`, `register.tsx:2564`, `stop-blocks.sh:471`) see a rotating drain as `draining`. The sub-state lives in files in the queue folder:

| File | Contents |
|---|---|
| `rotation` | Present while a rotation is under way: the `session_id` that started it, the deadline nonce once a Stop has passed, the count of Stops that ended without an armed handoff, and the name of the handoff the last Stop to pass found armed |
| `rotation-declined` | Conversation ids that may not rotate; the deadline wake and a rotation given up add to it |

The session's `$CS_FILES/wake/` is a new watched folder. Every wake file there has a unique name (`rotation-<nonce>`), because a rewritten fixed name is not known to fire `FileChanged` each time.

The mark is read the way the mod reads it (`forceThreshold`, `register.tsx:1940`): the environment pins it, and the cs settings files fill it when the environment does not; `off` or `0` turns rotation off; a value outside 1 to 100 is 80. The hook compares it with the context percentage it already reads for the 85% breaker. The mod does not re-check the percentage on the armed-handoff branch, so the two readings cannot disagree about whether to rotate. "Rotation allowed" below means: rotation on, `CS_NO_ROTATION_WAKE` unset (without the kick nothing starts the fresh conversation), a `session_id` in the Stop input, this `session_id` not in `rotation-declined`, and no `rotation` file.

Before it asks for the skill, the hook writes `.cs/local/cs.forced` with this `session_id`, in an encrypted session too, where the skill (`lib/61-task-archive.sh`) and the mod's `FORCED` read it. It also disarms any handoff already armed (both markers; the handoff files stay), so R3 passes only on a handoff the rotate skill armed after D7. Once the hook gives a rotation up (R2, R5, R1b), W1 fires, D7 cannot write `rotation`, or an armed queue starts draining over a rotation under way, it removes `cs.forced` when it names the rotating conversation, so the mod's own forced rotation and a `/rotate` the person types later are not read as already forced. The skill then reads the run as forced and asks no question (`skills/rotate/SKILL.md`, step 8); a question would stall the drain, since nobody answers it.

## The Stop hook, state by event

Rows are checked top to bottom; the first that matches acts. Rows marked "today" are the current drain, unchanged.

### `Stop` while `draining`, no `rotation` file

| # | Condition | Action |
|---|---|---|
| D1 | No usable current-task record | Park; nothing logged done (today) |
| D2 | The failure line, or tool failures past the breaker | Park; the task stays first, nothing logged done (today) |
| D3 | A background agent, workflow or cloud session runs | Let the Stop through; nothing popped (today) |
| D4 | Otherwise | Pop the task that ended and log it done (today), then go on |
| D5 | The queue is now empty | Finish: mail the spawner, delete `spawned-by` (today) |
| D6 | The five-hour window at 85% | Park before handing out the next task (today) |
| D7 | Context at or over the mark, rotation allowed | Write the next task as current, write `cs.forced` and `rotation` with this `session_id`, and block: "run the rotate skill now; its handoff names this task as the one to continue: <task>; then end your turn" |
| D8 | Context at 85% | Park before handing out the next task (today). Reached only when rotation is off or declined |
| D9 | Otherwise | Hand out the next task (today) |

D7 comes after the pop, as the context trip does today (`stop-blocks.sh:905-917`), so the handoff never names a finished task. It comes before the 85% trip, because a drain Stops only between tasks and one task can move context past both marks at once.

### `Stop` while `draining`, with a `rotation` file

| # | Condition | Action |
|---|---|---|
| R1 | `session_id` differs from the one in `rotation`, and `SessionStart` loaded the rotation's handoff into this conversation: the handoff `rotation` names says `status: consumed` with `consumed_by` this `session_id` (`session-start.sh` writes both as it loads one). When `rotation` names no handoff, as no Stop passed, any handoff in the store that says so and is not older than `rotation` counts (SessionStart rewrites the handoff it consumes; an older one was consumed by an earlier conversation, resumed since) | The rotation happened, and this Stop ends the fresh conversation's first turn, which worked the current task. Delete `rotation`, then run the table above. A fresh conversation at or over the mark is not declined: D7 rotates it again after its task, and each task is still done once |
| R1b | `session_id` differs, and R1 does not hold | No handoff of the rotation's was loaded into this conversation (a `/clear` by hand with none armed, a relaunch that disarmed it), whether or not a Stop passed. Delete `rotation`, disarm the handoff, and hand out the current task again without popping it or declining the new conversation |
| R2 | The failure line | The rotation failed. Add this `session_id` to `rotation-declined`, delete `rotation`, disarm the handoff, and hand out the current task again without popping it |
| R3 | A handoff is armed | Let the Stop through, with the hook's own approve (nothing below it runs, the mail wake included). Each such Stop keeps the armed handoff's name in `rotation`. The first time, remove `failures` (the rotate turn's tool failures are not the next task's), write a nonce into `rotation` and start a detached timer (`perl` and `setsid`, as the staged retire does at `stop-blocks.sh:833-841`) that writes `wake/rotation-<nonce>` after `CS_ROTATE_DEADLINE` seconds, 180 by default. A Stop that cannot record the name or the nonce (the `wake/` folder cannot be made, `rotation` cannot be written) does not pass: as R2 |
| R4 | No handoff armed, fewer than 3 such Stops | Count it in `rotation` and block: "arm the handoff, then end your turn" |
| R5 | No handoff armed, the 3rd such Stop | As R2 |

### `FileChanged` on `wake/rotation-<nonce>`

| # | Condition | Action |
|---|---|---|
| W1 | A `rotation` file holds this nonce, and `session_id` is the one in it | The `/clear` never came. Add the `session_id` to `rotation-declined`, delete `rotation`, disarm the handoff by removing both `pending-handoff` markers (the vault's and the plaintext one, as `_disarm_rotation_marker` does for the first, `lib/75-launch.sh:154`) so a later `/clear` by the person does not resume a stale task, and wake the conversation: "the rotation did not run; continue with this task: <task>" |
| W2 | Otherwise | Nothing but removing the wake file; the wake is stale. A W1 match on a queue no longer draining, or whose current task is gone, clears the rotation and wakes nobody |

W1 covers every reason the mod declines: the session is not vetted, the mod does not own rotation, the countdown refuses the `/clear`, or the mod is not loaded. The cost is one wait of `CS_ROTATE_DEADLINE` per conversation. A countdown still running when the deadline fires is not possible while the countdown lasts 20 seconds (`register.tsx:100`) and the deadline 180.

### The mod

`forceRotation` keeps its armed-handoff branch and skips its own forced `/rotate` while `queue.state` is `armed` or `draining` over a queue that holds a task; a state left at `draining` over an empty queue, which the hook never rewrites, does not stop the mod's rotation for good. Without that, any Stop that passes at the mark (D3, a background agent) completes a turn, the mod runs `/rotate` itself, and the next Stop pops a task the model never worked.

### `FileChanged` on a kick, `SessionStart`, `CwdChanged`

The kick wakes the fresh conversation on the handoff (today, `stop-blocks.sh:389-441`). `SessionStart` and the `CwdChanged` branch each return the full watch list (`session-start.sh:1160-1168`, `stop-blocks.sh:349-356`), so both add `wake/`, and the launch makes the folder before anything watches it.

## Delivery

### One PR

- [ ] Depends on: nothing
- [ ] Files: `hooks/stop-blocks.sh`, `hooks/session-start.sh`, `mods/cs/hooks/register.tsx`, `mods/cs/test/register.test.ts`, `tests/test_queue_supervision.sh`, `tests/fixtures/`, `docs/hooks.md`, `CHANGELOG.md`
- [ ] First: the hand test of "The premise, tested first". If the spawned window refuses the countdown, stop and bring the result to Alex before writing hook code.
- [ ] Change: the `rotation` files, the rows D7, D8's new place, R1 to R5 and W1, the `cs.forced` write, the `wake/` folder in both watch lists, `CS_ROTATE_DEADLINE`, and the mod's stand-down.
- [ ] Result: a three-item queue that crosses the mark after the first item rotates once and logs each item done exactly once.
- [ ] Unit (a fake `claude` and real hooks, extending `tests/test_queue_supervision.sh`, with the inputs captured by the hand test):
  - D7 fires at the mark after the pop, and at 90% with rotation allowed; it does not fire with rotation off, `off`, `0`, or the conversation declined. D8 parks at 85% only then.
  - D2 wins over D7: a failure at the mark parks and does not rotate.
  - R1 with a new `session_id` pops the task the fresh conversation worked, once; a fresh conversation over the mark is not declined, and D7 fires for it.
  - R3 starts one timer for any number of Stops that pass; R4 and R5 decline after 3 Stops with no handoff.
  - W1 with a matching nonce and `session_id` resumes the drain, removes `pending-handoff` and declines the conversation; a stale nonce or another `session_id` does nothing.
  - `wake/` stays watched after a `cd`, and the folder exists before the first watch.
- [ ] Mod unit (`register.test.ts`): with `queue.state` `draining` at the mark, no forced `/rotate` runs; with a handoff armed, the countdown starts.
- [ ] Live 1: a real drain on haiku with the mod loaded. Set the mark above the context a fresh conversation starts at and below the context after one item. Pass: one handoff, one `/clear`, every item done once.
- [ ] Live 2: the same with the mod's rotation refused (an unvetted session) and `CS_ROTATE_DEADLINE` at 30. Pass: the deadline wakes the session, the drain resumes, no second rotation is tried in that conversation.
- [ ] Gate: `run_all`, `lint_shell`, bash 3.2, the mod's tests.
