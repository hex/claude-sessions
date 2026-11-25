# Drain rotation fix

Date: 2026-11-25
Status: bug fix design, awaiting go. Split out of the unattended runs spec (`2026-11-25-unattended-runs-design.md`), which depends on it.
Grounding: two Fable reads of `mods/cs/hooks/register.tsx`, `hooks/stop-blocks.sh` and the Claude Code 2.1.332 bundle. Nothing here is measured yet.

## The bug

A walk-away drain blocks every Stop while items remain. The mod starts its forced rotation from `turn.complete`, so a long queue parks on the 85% context breaker instead of rotating at 80% (`CS_ROTATE_FORCE_CTX`).

One fact is unsettled and comes first: whether `turn.complete` fires on a Stop that a hook blocks (`register.tsx:2011` hints that it can). If it does, today's drain already spends the conversation's one forced rotation (`cs.forced`, `:1999`) on a turn that never ends, and the fix below changes shape.

The fix, as far as reading settles it:
1. The mod writes a liveness record at load and after every `/clear`: its process id and the conversation id. `cs.heartbeat` (`register.tsx:501-503`) does not serve: the mod writes it once per load, and it proves only that the mod ran in this directory.
2. At or over `CS_ROTATE_FORCE_CTX`, with a live record for this conversation and forced rotation on, the drain lets the Stop pass and keeps the queue head. It lets the `/rotate` turn's Stop pass too, since a handoff is armed. These passes come before the done-marker block and before the 85% breaker.
3. Every such pass starts a detached three-minute timer that writes `wake/rotation` in the session's `$CS_FILES`. The mod can still decline to rotate for reasons the hook cannot see: the conversation began over the mark (`:1994`), `cs.forced` already names it, the mod does not own rotation (`:1979`, `:1997`), or the countdown refuses the `/clear` (`:2052-2063`). When the timer's wake finds the same conversation id, the hook resumes the drain by blocking with the queue head, and lets no further Stop pass for rotation in this conversation. The 85% breaker then applies as today.
4. When the rotation happens, the kick (`*.kick`, `stop-blocks.sh:389`) wakes the fresh conversation on the handoff. `queue.state` and the session's `.cs/local/` survive `/clear`, so its next Stop resumes the drain, and the handoff carries the current item.


## The wake folder

The deadline needs a wake path today's hooks lack. `stop-blocks.sh:30-37` exits 0 for any `FileChanged` path that is not mail or a kick, and a `Stop` hook cannot add a watch path. The fix adds `wake/` under the session's `$CS_FILES`: a `FileChanged` branch that acts only on its own files, the folder in the watch list of both emitters (`session-start.sh:1160-1168` and the `CwdChanged` branch at `stop-blocks.sh:349-356`, since each replaces the list), and the folder made before anything watches it. The unattended runs reuse it for their checks.

## Delivery

### One PR

- [ ] Depends on: nothing
- [ ] Files: `hooks/stop-blocks.sh`, `hooks/session-start.sh`, `mods/cs/hooks/register.tsx`, `tests/test_queue_supervision.sh`
- [ ] First: measure whether `turn.complete` fires on a blocked Stop, with the mod loaded and a drain running. The fix's shape depends on it.
- [ ] Change: the mod's liveness record; the drain's pass at the mark or with a handoff armed, only with a live record, keeping the queue head; the deadline wake; the `wake/` folder.
- [ ] Result: a three-item queue that crosses `CS_ROTATE_FORCE_CTX` after the first item rotates once and finishes all three.
- [ ] Unit: extend `tests/test_queue_supervision.sh` (a fake `claude` and real hooks): at the mark the Stop passes and the head stays; with a handoff armed it passes; under the mark it pops as before; with no live mod record it blocks as before; a deadline wake that finds the same conversation id resumes the drain and lets no further Stop pass.
- [ ] Live: a real drain on haiku with `CS_ROTATE_FORCE_CTX` set low. Pass: one handoff, one `/clear`, all items done.
- [ ] Gate: `run_all`.

