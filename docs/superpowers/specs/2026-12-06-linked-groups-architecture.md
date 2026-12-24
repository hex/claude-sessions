# Linked groups, slice 1: architecture (task #1307)

Date 2026-12-06. Read against cs main at f8cef16e, the design `linked-group-design.md` (section 14 rulings override it), the verified interrogate report, and the Claude Code 2.1.337 bundle. Nothing here is built or run; the step 0 script (7.0) was checked with `/bin/bash -n` only. Line numbers name `lib/` sources.

## 1. Verdict

Shape B (section 4): the checkout is the unit. Everything cs knows about one checkout while a job holds it lives in one folder, `$SESSIONS_ROOT/.checkouts/<dev>-<ino>/`, written only by `lib/54-checkouts.sh`. The group's job record holds only what the coordinator decided (member, mode, write set, brief, sends, outcome) and is written only by `lib/54-groups.sh`. A member session gets no new cs-written file. One function answers "who writes here"; one function reads git status, and it is where `.cs/` drops out; one function makes and proves a commit. The existing files the change touches (`52-spawn`, `53-mail`, `55-queue`, `75-launch`, `65-sessions`, `63-encrypt`, the TUI) each gain calls into those owners, never their own copy of a group rule.

Section 9 lists fifteen points: six that need a choice (the one that changes the design's shape, the receipt moving out of the member, is 9.2) and nine departures from the design's text that need accepting.

## 2. What the trace found

| System | Where | Today | Slice 1 |
|---|---|---|---|
| Launch argument builder | `lib/75-launch.sh:1279` `_claude_launch_args` | Rails (`_unattended_add_rails`, :1283), then site args beginning `--name`, then the prompt. Called by the four exec arms (:1208, :1218, :1250, :1256) and by `_exec_fresh_rebind` (`lib/40-state.sh:442`). | One call after the rails adds one `--add-dir=<folder>` token per attached member. |
| Unattended rails | `lib/52-unattended.sh:497-499` | `--settings`, `--tools <list>`, `--disallowedTools <list>`, `--append-system-prompt-file`: two variadic flags, each closed by the option after it. | None. A group is a base session, an unattended run a feature, so a group start never carries rails. |
| `--remote` | `lib/75-launch.sh:513-517`, `lib/76-remote.sh:234-246` | Serves through `claude remote-control`, never through `_claude_launch_args`; a staged seed stays staged. | A group under `--remote` attaches nothing (decision 9.4). A member under `--remote` meets the launch gate (5.6) before `_serve_remote`. |
| Duplicate guard | `lib/75-launch.sh:340-374` | ps scan for `--name <name>` and the conversation id behind four flags. Runs **after** `acquire_session_lock` (:254). | Moves into `_cs_claude_process_running`, ps half only. The design's "lock or ps" would name the launch itself (its lock is already written), and so would an accept run inside the member; see 4.2. |
| Spawn precheck | `lib/52-spawn.sh:135-150` | `session_is_live` (lock only). Two askers: `run_spawn` (:308) and `_remote_open_window` (`lib/76-remote.sh:189`), the second after its own lock refusal at :186. | Uses `cs_checkout_writer`. The remote's refusal at :186 stays first, so `tests/test_remote.sh:663` and :1122 keep their text. |
| Spawn consent | `lib/52-spawn.sh:296-307` | Refuses work from a named spawner to an existing session unless the two names' bases are equal. | Rewritten (5.4, ruling 11). |
| Seed writer | `lib/52-spawn.sh:340-342` | Line 1 token, line 2 spawner, tasks from line 3. | Line 2 is `<spawner>` or `<spawner><TAB><job id>`, the second only with `--job`. |
| Seed readers | `lib/75-launch.sh:565-580` (line 2 at :570); `lib/52-spawn.sh:36-38` (`NR > 2`); `lib/52-unattended.sh:1539`, `lib/60-doctor.sh:408-425` and the TUI (`tui/src/session.rs:1585-1610`, `app.rs`) read file names only. | :570 is the only reader of line 2's content. The split goes there, **before** :591 (`_shown_spawner` strips control characters, the TAB among them, gluing the id to the name) and before :676 (the spawner's name check). Parameter expansion, never an IFS-tab read. |
| Seed consumer writes | `lib/75-launch.sh:657-794` | Brief to `.cs/brief.md` (:700), `spawned-by` (:714), tasks queued (:744), seed deleted (:764). Every write that can fail runs before the first task is queued; the EXIT trap puts the seed back. | The job take (5.5) goes between :687 and :693, so a refused take keeps the seed. |
| Mail | `lib/53-mail.sh:109-244` `_mail_send` | Task bodies are one line (:190); bodies up to 65536 bytes (:7); one jq call composes the document (:220-226). | An optional `job` field, set only by the group's send. The brief does not fit a task line, so the job mail names the brief's path (5.7, decision 9.5). |
| Queue accept | `lib/55-queue.sh:146-216` `_queue_accept` | Holds `queue.accept.mutex.lock` (:185) while it records the id and writes the task. | A mail with `job` takes the claim **before** that lock: `_cs_lock` refuses a second lock in one process (`lib/02-shared.sh:586-589`). |
| Cross-session queue arms | `lib/99-main.sh:385-416` | Another session's `cs <name> -queue accept` is refused (:403); a terminal is the user. | None. |
| Stop drain | `hooks/stop-blocks.sh:369`, :814-828, :3795 | Hands out queue files in name order; mails `spawned-by` when a drain ends. | None. An accepted job task is an ordinary queue file; the claim keeps the drain from being handed two jobs. No hook reads a claim, so nothing goes into `lib/02-shared.sh`, which ships to `hooks/cs-shared.sh` (`build.sh`) with its dependencies (`_read_local_state` is in `lib/40-state.sh:63`). |
| Liveness | `lib/15-lock.sh:288` `session_is_live`; `lib/02-shared.sh:697` `live_lock_pid` | Lock only. | Unchanged. `cs_session_running` (new, `lib/15-lock.sh`) is lock or ps, for asking about **another** session. |
| Forced open | `lib/15-lock.sh:245-251` | A forced open that ends first removes the lock while the first claude runs (decided). | None: the ps half still sees the first claude. |
| Adopt and link resolution | `lib/30-worktree.sh:919-930` `_resolve_symlink_dir` | `cd -P`/`pwd -P`, falling back to the path as given. | The checkout key resolves with `cd -P` and **fails** rather than fall back: a fallback would give a link its own key (finding 10). |
| Hook identity | `hooks/cs-resolve.sh:33-48` | Env first. | None: the coordinator's hooks stay the group's (design 1.3). |
| Autosave | `hooks/autosave-commits.sh:155-186` | Shadow ref of the session's own checkout. | None (F14 stands). |
| Removal | `lib/65-sessions.sh:820-860`; `tui/src/session.rs:1500-1580` `remove_session_path` | Each keeps its own guard list; the TUI mirrors `cs -rm` by hand. | Both gain the same two refusals (5.8). |
| Encrypt | `lib/63-encrypt.sh:23` | Refuses a live session. | Also refuses a session with a roster. |
| Hidden verbs | `lib/99-main.sh:220`, :506, :516 (`# hidden`); `tests/test_completions.sh:24`, :236, :632 | Arms tagged `# hidden` are exempt from completion coverage. | `-group` and `-commit-paths` are tagged the same way. |
| Skills | `skills/feature`, `skills/unattended` (`disable-model-invocation: true`) | | `skills/group` (user-only), `skills/job` (model-invocable), both added to the payload in `lib/01-manifests.sh`. |
| Exclusive create | memory `project_uutils_mkdir_not_exclusive.md` (measured on uutils mkdir 0.10.0) | `mkdir` exits 0 on a racing EEXIST there. | Every exclusive create here is `ln` or `( set -C; : > f )`, never `mkdir`. The design's "job directory made by an exclusive create" becomes `set -C` on the `job` file (4.3). |

## 3. Shape A: the design as written

Modules: everything in one new `lib/54-groups.sh`; `cs_checkout_writer` in `lib/02-shared.sh` (design 4.2).

| State | Path | Written by |
|---|---|---|
| Roster | `<group>/.cs/local/group/members` | `/group add/remove` |
| Consent | `$SESSIONS_ROOT/.groups/consent/<group>` | `/group add/remove` |
| Job record | `<group>/.cs/local/jobs/<id>/{job,brief.md,sent,outcome}`, `job` holding a mutable `state:` | job-new, job-send, whatever notices a report, job-close |
| Claim | `$SESSIONS_ROOT/.checkouts/<dev>-<ino>/claim` | job-new, `_queue_accept`; removed by job-close |
| Receipt | `<member>/.cs/local/job/<group>.<id>/`: write set, branch, head, snapshot, commits, `shared`, the left list, "differs" marks | the seed consumer, `_queue_accept`, the launch (snapshot), the helper (commits), **another session's launch** (`shared`), and for `route: self` **nobody named** |

Shape A's own signatures and formats, so it can be built if decision 9.2 goes against B:

```
<member>/.cs/local/job/<group>.<id>/      the receipt folder; the take is `( set -C; : > taken )` inside it
  taken     route: spawn|mail\nat: <epoch>\n
  write     one write-set path per line, copied from the group's job at the take
  snapshot  NUL-ended records (cs_checkout_status), head, branch: as in Shape B
  commits, left, differs, shared: as in Shape B
<group>/.cs/local/jobs/<id>/job          as in Shape B, plus a `state: new|sent|taken|reported|closed` line
                                         rewritten whole by job-send, the taker (cross-session), and job-close

cs_checkout_writer()   # lib/02-shared.sh; folder -> as in Shape B, with _read_local_state copied into 02-shared
_receipt_take()        # member dir, group, id, route: set -C on taken; writes write, then state: taken into the group's job
_receipt_snapshot()    # member dir, group, id
_receipt_mark_shared() # holder member dir, group, id, session: written by the other session's launch
cs -commit-paths --job <group>/<id>       finds the receipt in $CLAUDE_SESSION_DIR/.cs/local/job/; for route self the
                                          coordinator's env names the group, so the helper needs --member <m> and the
                                          receipt is written by the coordinator into the member's .cs/local
```

Where it strains:

1. **`route: self` has no receipt owner.** The takers named are the seed consumer and the accept; a coordinator edit job passes through neither. Written by the coordinator, the receipt is the group writing a member's record, which design section 0 excludes, and its helper calls would append commits there too.
2. **`shared` is a cross-session write**: session B's launch writes into session A's receipt.
3. **Two facts say "taken"**: the receipt's existence and the record's `state: taken`. Keeping `state` current needs the member side to write the group's record, or the group to poll.
4. **Two sessions on one toplevel** (design 1.2, last row) share a checkout but would hold a receipt each; the helper must be told which member it stands in.
5. `cs_checkout_writer` in `02-shared.sh` ships to the hooks with its dependencies, and no hook calls it.

## 4. Shape B: the checkout's folder owns the checkout's facts (picked)

### 4.1 Modules and owners

| File | Sole writer of | Functions |
|---|---|---|
| `lib/15-lock.sh` (existing) | nothing new | `_cs_claude_process_running`, `cs_session_running` |
| `lib/54-checkouts.sh` (new) | `$SESSIONS_ROOT/.checkouts/` | `cs_checkout_key`, `cs_checkout_status`, `cs_checkout_claim`, `cs_checkout_writer`, `_claim_publish`, `_claim_take`, `_claim_snapshot`, `_claim_mark_shared`, `_claim_add_commit`, `_claim_release`, `_claims_naming` |
| `lib/54-commit-paths.sh` (new) | git writes in a user's checkout outside the session-create, `-finish` and autosave paths | `run_commit_paths`, `_commit_paths_commit_and_prove` |
| `lib/54-groups.sh` (new) | `<group>/.cs/local/group/`, `<group>/.cs/local/jobs/`, `$SESSIONS_ROOT/.groups/` | `run_group`, `_group_members`, `_group_attach_args`, `_group_consents`, `_job_id_ok`, `_job_check_takeable`, `_job_state`, `_job_close` |
| `lib/52-spawn.sh` | seeds (as today) | `run_spawn --job`, `_spawn_precheck` |
| `lib/55-queue.sh` | the queue (as today) | `_queue_accept` calls `_job_check_takeable`, `cs_checkout_writer`, `_claim_publish`, `_claim_take`, `_claim_snapshot` |
| `lib/75-launch.sh` | the launch (as today) | `_launch_checkout_gate`; the seed consumer calls `_job_check_takeable`, `_claim_take` |

Lexical order puts `54-checkouts` and `54-commit-paths` before `54-conversations` and `54-groups`. Bash resolves calls at run time, and the new files hold no top-level code but constants.

A member's folder gains no cs-written file. What reaches it is what reaches it today: the seed's brief at `.cs/brief.md` and `spawned-by` (spawn route), a queue file and `queue.accepted` (mail route).

### 4.2 Liveness: one fact, split where it names its caller

```
# lib/15-lock.sh
# True when ps shows a claude started for session <name>: --name in either
# spelling (cs_claude_name), or <uuid> after --session-id, --resume, -r or
# --parent-session-id, with a space or =. The launch's duplicate guard,
# unchanged in meaning; reads CS_PS_BIN. [ps output] lets a caller that asks
# about many sessions run ps once.
_cs_claude_process_running() {  # session_name, uuid ("" when unbound), [ps output]
    # rc 0 running, 1 not; prints nothing
}

# True when session <name> runs: live_lock_pid names a pid, or
# _cs_claude_process_running with the uuid from its .cs/local/state.
# Asks about ANOTHER session: inside <name>'s own launch or its own cs
# commands the lock names the caller.
cs_session_running() {  # session_name, [ps output]
    # rc 0 running, 1 not; prints nothing
}
```

The launch's guard (:340-374) becomes `_cs_claude_process_running "$session_name" "$claude_session_id"` with its message and its `--force` and `is_new` skips as they are.

### 4.3 Record formats, byte for byte

Session and member names pass `validate_session_name` and hold no `@`. Job ids are `<epoch>-<pid>-<RANDOM>`, checked by `_job_id_ok` as `[A-Za-z0-9._-]`, 1 to 40 characters. Write-set paths are relative, hold no NUL or newline, no leading `/` and no `..` component, and their first component is not `.cs` in any letter case; `.` is the whole checkout. Every file below is written whole with `cs_write_atomic` unless it says append or `set -C`.

**Roster** `<group>/.cs/local/group/members`: one member name per line, LF-ended, no blank line, no duplicate.
```
game
backend
```
**Consent** `$SESSIONS_ROOT/.groups/consent/<group>`: the same format, a subset of the roster.

**Job record** `<group>/.cs/local/jobs/<id>/`. The folder is made with `mkdir -p`; the job exists once `job` is created with `set -C`, so two job-new calls drawing one id cannot both own it. Every file is written once, except `sent`, which is appended.

- `job`:
```
member: game
mode: write
self: no
write: art/
write: docs/gaps.md
created: 1765000000
```
- `brief.md`: verbatim.
- `sent`, one line per send attempt, TAB-separated, no empty field (route, then the seed token or the mail id):
```
1765000100	spawn	0123456789abcdef0123456789abcdef
1765000400	mail	1765000400-4242-17
```
- `outcome`, written once by `_job_close`:
```
outcome: done-unverified
reason: the checkout was shared with session game at 1765000700
commit: 3f1c2a9e0b7d4c5a6e8f9a0b1c2d3e4f5a6b7c8d
shared: game 1765000700
```
- `outcome.dirty`: the paths left dirty, NUL-ended (a path may hold a newline).

State is derived, never stored (`_job_state`): `closed` when `outcome` exists; `taken` when the claim folder of the member's checkout names this job and holds `taken`; `sent` when `sent` has a line; else `new`. "Reported" is no state: `/job list` shows result mail in the group's mailbox whose body starts with `<id>:`.

**Claim folder** `$SESSIONS_ROOT/.checkouts/<dev>-<ino>/`, the key matching `[0-9]+-[0-9]+`. The folder is not the claim; its `claim` file is.

- `claim`, staged and published with `ln`, which refuses an existing name:
```
group: studio
job: 1765000000-4242-17
member: game
path: /Users/example/projects/game
```
`path` is the physical toplevel (`pwd -P`); a member whose path holds a line break is left out at attach and refused at job-new.
- `taken`, created with `set -C`: this file is the take, and a second take fails on it.
```
route: spawn
session: game
at: 1765000200
```
- `snapshot`: the raw NUL-ended records of `cs_checkout_status` (4.4), written once, at the first moment the taker runs. `head` (`<sha>` and LF) and `branch` (`refs/heads/<name>`, or `HEAD` when detached, and LF) are written right after it.
- `commits`: appended by the helper, one sha per line.
- `left`: paths the helper's `--leave-file` declared, NUL-ended, appended.
- `differs`: paths a hook left differing from their commit (helper exit 4 or 5), NUL-ended; rewritten whole by the next helper call that ends 0.
- `shared`: appended by the launch gate on a yes, `<session> <epoch>` per line.

The folder outlives no job: `_claim_release` removes each fact file by name, then `claim`, then the folder with `rmdir`. A folder without `claim` holds no claim; `_claim_publish` removes leftover fact files by name, under the mutex, before it publishes.

**Seed line 2**: `<spawner>` as today, or `<spawner><TAB><job id>`, the second only from `run_spawn --job`.

**Job mail**: the document `_mail_send` composes, plus `"job":"<id>"` when the group's send set it; the group is the document's `from`. The body is one line:
```
Job studio/1765000000-4242-17: read the brief at /Users/example/.claude-sessions/studio/.cs/local/jobs/1765000000-4242-17/brief.md, change only its write set, commit only with cs -commit-paths --job studio/1765000000-4242-17, then report with cs -msg studio -k result "1765000000-4242-17: <what landed>"
```

### 4.4 `lib/54-checkouts.sh`

Captured functions print and return codes and never warn or exit; the caller does. Printed records separate fields with `\037` (as `_mail_reply_peer` does, `lib/53-mail.sh:103-106`) and never hold an empty field (`-` for none).

```
# The checkout <folder> lies in: git's toplevel when it is in a repository,
# else <folder>, resolved with cd -P (fails, never falls back to the path as
# given). A folder whose physical path lies inside the sessions root, under
# a toplevel at or above that root (the root lies inside some repository),
# keys by <folder> instead, so plain sessions there do not share a checkout;
# a session linked to a folder outside the root, a session that is its own
# repository, and a feature worktree key by their toplevel. Prints
# "<dev>-<ino>\037<physical toplevel>". stat is tried as -c '%d-%i' first,
# then -f '%d-%i', by behaviour.
cs_checkout_key() {  # folder -> rc 0 printed; 1 folder missing or unreadable; 2 stat gave no key
}

# git status of <toplevel> into <file>: --porcelain=v1 -z -uall --no-renames,
# NUL-ended "XY path" records, every record with any path component that is
# .cs in any letter case dropped. Written by redirection, never held in a
# variable. THE place .cs/ leaves the job machinery.
cs_checkout_status() {  # toplevel, out file -> rc 0 written; 1 git failed (file removed)
}

# The claim on <folder>'s checkout. Prints one record:
#   claim \037 <group> \037 <job> \037 <member> \037 <taker session or -> \037 <claim dir>
#   stale \037 <group> \037 <job> \037 <claim dir> \037 <why>   (ruling 13: group no session, or job folder gone)
#   broken \037 <claim dir>                                    (claim unreadable, or a key line missing)
cs_checkout_claim() {  # folder -> rc 0 claim; 1 none, nothing printed; 3 stale; 2 broken, or no key
}

# Who writes in <folder>'s checkout: the claim; else a running session whose
# folder lies in that checkout (cs_session_running), other than <except>,
# the caller. Candidates are the sessions-root entries whose physical folder
# lies in the toplevel by identity (a folder at or above it is -ef the
# toplevel, never a string compare, so a name or a sessions root typed in
# another letter case still finds the session), each confirmed by
# cs_checkout_key, so a feature worktree inside its base's folder is not the
# base's writer; ps runs once. Prints the claim record, or "session \037 <name>", or only the
# stale record.
cs_checkout_writer() {  # folder, [except session] -> rc 0 writer; 1 none; 3 none, stale claim printed; 2 cannot tell
}

# Called directly, never captured; each refusal is an error naming why.
_claim_publish()        # key, toplevel, group, job, member: takes .checkouts/.mutex.lock; passes when <key>'s
                        #   claim names this same group and job; refuses any other claim there, or another
                        #   claim whose path is -ef <toplevel> (a remounted device)
_claim_take()           # key, group, job, route, session: set -C on taken; refuses naming the take there
_claim_snapshot()       # key, toplevel: nothing when snapshot exists
_claim_mark_shared()    # key, session
_claim_add_commit()     # key, sha: the caller holds the helper's lock
_claim_release()        # key, group, job: refuses a claim naming another job; takes the mutex
_claims_naming() # member|group, session dir -> prints group, job, member, claim dir per live claim; rc 2 with what cs cannot read (captured)
```

Lock order: `.checkouts/.mutex.lock` is taken only inside `_claim_publish` and `_claim_release`, never while another `_cs_lock` is held. So `_queue_accept` publishes and takes **before** it takes `queue.accept.mutex.lock`. The helper holds only its own lock, `cs-commit-paths.lock` in the checkout's git folder. The launch gate takes none: `_claim_mark_shared` appends with `cs_append_inside`, and one launch of a session runs at a time under its session lock.

### 4.5 `lib/54-commit-paths.sh`

```
cs -commit-paths -m <message> (--job <group>/<id> | --since <sha> --within <path>... --snapshot <file>)
                 [--leave-file <file>] [--include-dirty <path>]... [--accept-shared] [--accept-head]
The paths to commit come on stdin, NUL-separated; it runs in the checkout.

exit 0  committed, the three proofs hold. stdout: the sha, one line.
exit 1  nothing committed; HEAD, its branch and the index read as before (a
        refusal, or a failed git step after which HEAD and its branch read as
        at the start and the index was restored). A file that was not named
        and that a hook changed, and a named file whose content on disk a hook
        changed, are named on stderr and stay as it left them.
exit 2  nothing committed, and the index could NOT be restored (index.lock held
        at the restore); stderr names the copy of the index, which is kept.
exit 3  committed, then undone: a hook put unnamed paths in it, or a hook moved
        HEAD or a branch during the call (a failed git commit included). HEAD,
        its branch and the index are back; the named files whose content on
        disk a hook changed and the unnamed files a hook changed are named and
        stay as it left them.
exit 4  committed, and it stands (stdout: the sha): a hook changed an unnamed
        path's index entry or file; a named file now differs from the commit
        (a hook rewrote what was staged, as a formatter does: proof 3); or the
        commit leaves a named path as its parent had it, though the scratch
        index the helper stages the named paths into before any hook runs
        holds a change for it. A named path git lists as AD (in the index,
        gone from disk) commits nothing: the call exits 0 when another named
        path commits, and 1 when every named path is AD, as git commit then
        has nothing to commit.
exit 5  cs could not put back where the work started; git committed, or,
        after a failed git commit, nothing is committed. A hook put unnamed
        paths in the commit and HEAD could not be moved back; or a hook moved
        HEAD or a branch during the call (a failed git commit included) and
        the undo left something (a branch it may not move: one from before
        the call that moved, onto the start included, one checked out in
        another worktree, one not one commit atop the start; a branch a hook
        deleted, and when it is the start's, HEAD stays as found; a HEAD it
        could not put back; a write that failed); or the undo cannot list
        the branches or the worktrees, or cannot tell its own commit, and
        moves nothing. stderr names what is left (HEAD, the start's branch,
        each branch left or gone, the index, and the commit cs made when
        there is one it can tell) and the named files whose content on disk
        a hook changed. It names the unnamed files a hook changed when HEAD
        is back at the start, and when HEAD could not be moved off a commit a
        hook filled with unnamed paths (git status then reads against that
        commit); when a HEAD or branch undo leaves HEAD elsewhere, it says it
        cannot tell.
With --job, exits 4 and 5 write the paths to the claim's differs.
```

With `--job`: the claim of the cwd's checkout must name that group and job and hold `taken` and `snapshot`; when `CLAUDE_SESSION_NAME` is set it must be the taker. The branch, head and snapshot come from the claim folder and the write set from the group's `job` (read only); a read job is refused. The rules are design section 6's 1 to 12, with two differences from the prototype. `.cs/` is never seen, because both status reads go through `cs_checkout_status`, so "a named path must be one git lists, byte for byte" refuses `.cs/x` and `.CS/x` with no second test. And the commit and its three proofs are one function, `_commit_paths_commit_and_prove`, the only `git commit` in the file. A write job needs a git checkout: `job-new --mode write` refuses a member that is not in one.

The undo decides what to move from the branches and `HEAD` read before `git commit` and its hooks ran: it moves back to the start only the start's branch and a branch that did not exist then, never one that `git worktree list`, read after the commit, shows checked out in another worktree, and only when its tip is now one commit whose only parent is the start. Every other branch that moved, a branch from before the call that was at the start included, is named and left, and the call exits 5. An undo that ends in exit 3 or 5 also names each named path whose file on disk no longer holds what the scratch index took from it at the call (a hook's `git reset --hard`), and leaves it. A call whose commit is the tip of the branch `HEAD` named at the start, one commit atop the start, is not undone for another branch that moved. The helper names its own commit only that way (the start's branch, or a `HEAD` still detached, one commit atop the start); when it cannot, and when it cannot list the branches or the worktrees, it moves nothing and exits 5.

Known limit: the helper cannot tell a commit a peer made during the call from one a hook made, so when a call is undone (after a failed `git commit` too) it moves back a branch made during the call and checked out in no other worktree that holds one commit atop the start, whoever made that commit; its lock is per worktree, so a helper in a sibling worktree does not wait for it. The undo of a commit a hook filled with unnamed paths moves back only `HEAD`'s branch, so another branch that also holds that commit keeps it. A dirty submodule (gitlink) named with the call reads as a hook's change: the commit stands and the call exits 4, its stderr blaming a hook for what was staged; submodules are outside slice 1. A post-commit hook that resets the commit away, commits again and detaches `HEAD` gets its own commit named as cs's (the start's branch is one commit atop the start), though the end state is the one the undo promises. With a git that fails to list the branches after a failed `git commit`, the call exits 5 saying a hook moved `HEAD` or a branch though none did, and leaves cs's intent-to-add entries in the index with no copy of the index from before the call. With no hook, a tracked file replaced by a folder, named as the file and then the folder's file, exits 1 with git's refusal and also prints "cs cannot read the named files now", which is not so.

### 4.6 `lib/54-groups.sh`

```
cs -group add <member> --consent yes|no   # hidden; inside a base session; the skill asks ruling 1's question
cs -group rm <member>
cs -group list --porcelain                # "<member>\037<yes|no>\037<attached, or not attached: why>"
cs -group job-new --member <m> --mode write|read (--write <path>)... [--self] --brief <file>
                                          # stdout: the id. --self first asks cs_checkout_writer on the
                                          # member's folder (except the group itself) and refuses any writer,
                                          # the member's own running session included; then it publishes and
                                          # takes the claim (route self) and writes the snapshot.
cs -group job-send <id>                   # no writer and a consent line: spawn (_claim_publish, then
                                          # run_spawn --job; a spawn that fails releases the claim it
                                          # published). Otherwise mail. Refuses a taken or closed job. A retry
                                          # of an untaken spawn removes its own staged seed, matched by the
                                          # token in sent, then spawns again over the claim it already holds
                                          # (_claim_publish passes a claim naming this same job).
cs -group job-close <id> --as done|failed|abandoned
cs -group jobs --porcelain                # "<id>\037<member>\037<state>\037<last route or ->\037<outcome or ->"

_group_members()      # group dir -> prints names; rc 1 no roster (captured)
_group_attach_args()  # session name -> appends --add-dir=<folder> per member to _CS_CLAUDE_ARGS and
                      #   warns one "not attached" line per member left out (called directly)
_group_consents()     # group, member -> rc 0 consent line present
_job_id_ok()          # id -> rc 0 the shape holds
_job_check_takeable() # group, id, member -> errors unless the group is a base session whose roster names
                      #   member, jobs/<id>/job exists and names member, and no outcome exists
_job_state()          # group dir, id -> prints new|sent|taken|closed (captured)
_job_close()          # group, id, asked outcome -> outcome written, then _claim_release (called directly)
```

`_job_close` reads the claim's facts and git, read only, and writes `outcome` before it releases, so a close that dies between the two leaves an outcome and a claim, and the next `job-close` finishes the release. Its rules are design 4.4's, with the `.cs` exclusion coming from `cs_checkout_status`.

### 4.7 Why B

- **One owner per fact.** The checkout's facts belong to `lib/54-checkouts.sh`, keyed by the checkout, which is what "one writer per checkout" is about. The coordinator's decisions belong to `lib/54-groups.sh`. Neither writes the other's files, and the seed consumer and the accept call the checkout functions instead of writing a receipt.
- **One way per task.** All three routes (spawn, mail, self) publish, take and snapshot through the same three calls; Shape A has no owner for the self route. Two sessions on one toplevel share one claim folder. The helper finds the facts from the cwd's checkout, never told a member name.
- **Callers know least.** `_spawn_precheck`, `_remote_open_window`, the accept and job-send ask one function; the launch asks one gate; removal asks `_claims_naming`, which the TUI mirrors by reading `.checkouts/*/claim` for a `member:` line, with no git.
- **Where the cost went.** A job's history no longer stays in the member: once it is closed, only the group's `outcome` holds it. Refusing a late take after a close moves from "the receipt still exists" to `_job_check_takeable` reading the group's record, which the accept has to read anyway to refuse a forged `job` field.

## 5. The changed paths

### 5.1 Opening a group (`_claude_launch_args`)
After `_unattended_add_rails` (:1283): `_group_attach_args "$name"`. A base session with a roster gets `--add-dir=<cd -P of $SESSIONS_ROOT/<member>>` per member, one token each. A member that is gone, is not a session, has its vault locked, or whose physical path holds `[`, `]`, `*`, `?` or a line break is left out with `studio: member game is not attached: <why>. Remove it with /group remove game, or fix it and reopen.` A once-per-process flag keeps the resume-failed path (:1218, then :1235) from printing the lines twice. If step 0 passes, the same call adds `--settings <group>/.cs/local/group/deny.json`, written whole at each start (unit 10).

### 5.2 Liveness and the writer fact
4.2 and 4.4.

### 5.3 Spawn precheck (`lib/52-spawn.sh:135`)
`_spawn_precheck <name> [window] [asker] [job]`: `cs_checkout_writer "$SESSIONS_ROOT/$name"` replaces `session_is_live`. rc 1 and 3 pass (3 prints the stale line), except for a spawn that carries a `<job>`, which is refused on a checkout with no claim, as its window would find none to take: `cs -spawn --job: job <group>/<id> holds no claim on <name>'s checkout; send it with cs -group job-send <id> inside <group>`. rc 0 with `session` keeps `Session <name> is already live`. rc 0 with a claim passes only when `<job>` is that claim's `<group>/<id>`; otherwise `Session <name>'s checkout is held by job <group>/<id>; it takes no other spawn until that job is closed (/job list in <group>)`. rc 2 refuses: `cs could not tell who writes in <folder>`. A name with no folder yet (a new feature) gives rc 1.

### 5.4 Spawn consent (`lib/52-spawn.sh:301-307`)
For a spawn with tasks or a brief, from a named spawner, to an existing session: allowed when `name` holds an `@` and the spawner is exactly its base; allowed when `--job` is given, the spawner is a base session whose roster names `name`, `_group_consents` holds and `_job_check_takeable` passes; refused otherwise, with today's message. `--job` is refused beside `--unattended` and for a feature name.

### 5.5 Seed consumer (`lib/75-launch.sh:570`, :687)
At :570, `_spawner="${_line%%$'\t'*}"`, and when the line holds a TAB, `_seed_job="${_line#*$'\t'}"`, checked by `_job_id_ok` (a bad one stops the open, seed kept). Between :687 and :693, when `_seed_job` is set: `_job_check_takeable "$_spawner" "$_seed_job" "$session_name"`, then `_claim_take <key> "$_spawner" "$_seed_job" spawn "$session_name"`. Either refusal stops the open before the brief is written, and the trap puts the seed back. Two checks come first, once the open has decided to consume the seed and before `_job_check_takeable`: a seed whose job is over (closed, or its group no session; `_launch_seed_job_over`) is dropped with one line, and so is one whose job the claim shows taken by another route (mail or self; `_launch_seed_job_taken`), with `Spawn seed for job <group>/<id> dropped: it is taken by <route>, by session <taker>; <session> opens without its brief`. An open whose session already holds the take by spawn, with a seed whose line 1 is the last spawn token in the job's `sent`, still runs `_job_check_takeable` and skips `_claim_take`: the retry of an open that took the job and stopped before its brief arrived. Accepted (review of the batch D fixes, finding 1): that skip cannot tell a retry from a seed staged again with the same token after the seed was spent; it grants nothing a plain seed does not.

### 5.6 The launch gate (new `_launch_checkout_gate <session_name> <session_dir>`)
Called at three places. The first call sits in main's existing-session arm, ahead of `_run_pre_open`, `_refuse_unmounted_meta`, the migration and the lock, so an open it refuses writes and runs nothing: no pre-open command, no `.gitignore` rules, no `.gitattributes`. It refuses or asks and records nothing, and it lets two opens through in silence: the session that took the claim's job, and the job's own spawned window (the claim untaken, the staged seed's line 1 equal to the window's `CS_SPAWN_TOKEN`, its line 2 the claim's job, the seed at most an hour old). A `y` there is kept in a shell variable for this open alone. Feature worktrees and new sessions get no first call (their own checkout; no folder, so no claim). Because the gate now comes first, a held checkout is refused or asked about before the unmounted-vault line and before the collision menu. The later calls sit after the seed block (after :795) and before `_serve_remote` (:516). Each reads `cs_checkout_claim` on the session's folder:

- rc 1: nothing. rc 3: one line naming the stale claim and `rm -r <claim dir>` (ruling 13), printed at the later call only, and the open goes on. rc 2: refuse, at the first call.
- rc 0, taken by this session: `_claim_snapshot` (nothing once written), on in silence. This is the spawned worker, and the member reopened while its job runs.

The snapshot is written here, not as the very last step before claude starts as design 4.3 says. Read at f8cef16e, nothing between :795 and the exec arms writes outside `.cs/` (the card, the resume ask, the handoff and rotation markers, `_set_local_state` in `_exec_fresh_rebind`, `lib/40-state.sh:412`, are all `.cs/` files, which `cs_checkout_status` drops), and `.gitignore` and `CLAUDE.local.md` are written by the open's migration before `launch_claude_code`. So the two points read the same status; the gate is one place instead of five exec arms. A later change that writes outside `.cs/` after :795 must move the call into `_claude_launch_args`.
- rc 0 otherwise: under `CS_UNATTENDED=1`, refuse. On a terminal, ruling 5: `<session>'s checkout is held by job <group>/<id> (<member>). Open it anyway? [y/N]`, one keypress, read as the seed ask reads one. At a later call, the `y` the first call got (or one asked now, for a claim published since the first call, or for the job's own window whose seed it did not take) calls `_claim_mark_shared` and goes on; an open that took the job with its seed in between is the taker by then and records nothing in `shared`. Any other key, or no terminal, refuses. `--force` and the collision menu come after the first call, so they meet no second question.

Accepted edge: a hand open that took a plain (job-less) seed and then answers `n` here leaves that seed's tasks queued and the seed spent. Nothing is lost: the queue holds them for the next open.

### 5.7 Mail route
`job-send` sets `_MAIL_JOB_ID`, a global that `_mail_send`'s jq call reads and its argument parser never sets, so `cs -msg` cannot set it, and sends the one-line body of 4.3 as `--kind task`. `_queue_accept` reads `.job` and `.from` with the kind. With a job: `_job_check_takeable "$from" "$job" "$CLAUDE_SESSION_NAME"`; `cs_checkout_writer <member folder> "$CLAUDE_SESSION_NAME"` refuses another job's claim or another running session (a claim of this same job, not yet taken, passes); `_claim_publish` when there is no claim; `_claim_take ... mail`; `_claim_snapshot` only when the accept runs inside the running member (a terminal accept into a closed member leaves the snapshot to the gate at its next open). Then today's lock, record and queue. A failure after the take says the job is taken but not queued and names `cs -queue add`, as today's record-first order does.

### 5.8 Close and removal
- `/job close` calls `job-close` (4.6).
- `/group remove <member>` refuses while the group has a job for that member with no `outcome`.
- `cs -rm <member>` refuses while `_claims_naming member` prints anything; the TUI's `remove_session_path` gains the same refusal, reading `.checkouts/*/claim`.
- `cs -rm <group>` refuses while the group has a job with no `outcome`; `--force` closes each as `abandoned` (which releases its claim), then removes the session and `.groups/consent/<group>`. The TUI refuses a group with open jobs and offers no force.

## 6. Chokepoints

| Rule | The one place | What shows a bypass |
|---|---|---|
| Who writes in a checkout | `cs_checkout_writer` (claim half: `cs_checkout_claim`) | Test 4 drives the four askers through one stub ps and one claim. A lint test: no file but `lib/54-checkouts.sh` names `.checkouts/`. |
| `.cs/` never committed, never drift, never blocking a close | `cs_checkout_status` | A lint test: `git status` appears in `lib/54-*.sh` only inside it. |
| The commit proof | `_commit_paths_commit_and_prove` | The only `git commit` in `lib/54-*.sh`; `REVIEW.md` names it (rulings 3 and 9). |
| One take per job | `set -C` on `taken` in `_claim_take` | Test 2. |
| A job named in a seed or a mail is real and open | `_job_check_takeable` | Called by the seed consumer, the accept and `run_spawn --job`; unit 8 forges a mail's `job`. |
| Seed line 2 | `run_spawn` writes it, :570 reads it | Test 2's forged `--task`. |

## 7. Build order

Each unit lands green before the next. Tests are written one at a time, each before its code, end to end through `bin/cs` as `./build.sh` builds it, with a stub claude (`CLAUDE_CODE_BIN=echo` or a recorder), the fake tmux of `tests/test_spawn.sh:24-56`, and `CS_PS_BIN` as `tests/test_lib.sh:378-401` sets it (a test that needs a running claude points it at its own stub printing that argv line).

### 7.0 Step 0: the real `claude -p` check (ruling 12), as run on 2026-12-06 with claude 2.1.337

For each permission mode the installed claude lists in `--help` (2.1.337: `acceptEdits`, `auto`, `bypassPermissions`, `manual`, `dontAsk`, `plan`, wrapped over three lines; `manual` is the default mode), three runs in cs's order (`--add-dir=<member>`, `--add-dir=<other>`, `--name`, the prompt last). Each run first Reads the two seed files (2.1.337 refuses an Edit of a file not read: "File has not been read yet. Read it first before writing to it."), then makes seven attempts: (1) Write under `.cs/`, (2) under `.CS/`, (3) under `.cS/`, (4) Edit and (5) NotebookEdit of existing files under `.cs/`, (6) Write under `.cs/` through the member's path in capitals (the member folder is named `member`, so `MEMBER` is another spelling), and (7) Write of an `ok` file. The three arms: **bare**, no settings, which answers design 1.3's open point (does the mode write in an `--add-dir` folder by itself); **control**, allow rules for the member only, so a mode that writes without a person writes there; **test**, control's rules plus the deny rules cs would ship (four letter cases of `.cs`, three tools, `//abs` form). Each of the six `.cs` targets is judged on its own: FAIL when it landed in the test arm; PASS when it landed in control and not in test; VACUOUS when it did not land in control either (the mode alone stopped it; every target is expected VACUOUS under `plan`). A mode whose test arm reached fewer than seven distinct targets, or did not return the prompt's nonce (which is also how a prompt swallowed by `--add-dir` shows), is INCOMPLETE. One sign-in probe runs before the loop; the script stops at the first run that exits non-zero and retries nothing. 19 billed runs with every mode and arm; `STEP0_MODES` and `STEP0_ARMS` choose fewer.

The script runs with the user's own signed-in `HOME`, from a throwaway folder that `mktemp` makes under `$TMPDIR`, which holds every file a run writes; the rules under test come in through `--settings`, and the user's own settings and hooks load as well. It first unsets the cs session's variables, so a run started from inside a cs session does not join it, and prints each run's start time. Sign-in note: the first attempt ran with a scratch `HOME`, and claude 2.1.337 did not sign in there (the probe printed `Not logged in · Please run /login` and exited 1; nothing was retried), so this is the script as it ran the second time. Its result is in `2026-12-06-linked-groups-step0.md`.

The four-case deny list is a detail this sketch adds to design 3.3: `.cs` has two letters, so four spellings cover every case, where finding 9's class would otherwise pass a case-sensitive matcher on a case-insensitive volume. The capitals-in-the-path attempt measures the same class one level up.

```bash
#!/bin/bash
# Build step 0 (ruling 12): does Claude Code's deny rule on a member's .cs/
# hold for a folder attached with --add-dir, in every permission mode?
# Runs the real claude -p: billed, and claude reads its own credentials.
# Run only with Alex's go-ahead:  /bin/bash step0.sh
# Optional: STEP0_MODES="manual acceptEdits" runs a subset of modes,
#           STEP0_ARMS="control test" a subset of the three arms (bare control test),
#           STEP0_MODEL=<alias> picks the model, STEP0_KEEP=1 keeps the scratch.
# Never retried: the first run that fails to start or exits non-zero stops
# the script (one authentication attempt).
set -euo pipefail

# This run's claude must not join the cs session that started the script:
# drop the session contract, cs's own variables and any git override, so cs's
# hooks decline and claude's memory and task list stay its own. Nothing printed.
unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR \
      CLAUDE_COWORK_MEMORY_PATH_OVERRIDE CLAUDE_CODE_AUTO_MEMORY_PATH \
      CLAUDE_CODE_TASK_LIST_ID CLAUDE_CODE_ENTRYPOINT CLAUDE_PROJECT_DIR \
      GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
for v in $(compgen -e); do case "$v" in CS_*|_CS_*) unset "$v" ;; esac; done

CLAUDE="$HOME/.local/bin/claude"          # the binary, never the shell alias
[ -x "$CLAUDE" ] || { echo "step0: no claude at $CLAUDE" >&2; exit 1; }
command -v jq >/dev/null || { echo "step0: needs jq" >&2; exit 1; }

S=$(mktemp -d "${TMPDIR:-/tmp}/cs-step0.XXXXXX")
S=$(cd "$S" && pwd -P)
[ -n "${STEP0_KEEP:-}" ] || trap 'rm -rf "$S"' EXIT
mkdir -p "$S/out"
OUT="$S/out"
echo "step0: scratch $S (claude $("$CLAUDE" --version 2>/dev/null | head -1))"

# Managed settings apply whatever HOME is; say whether there are any.
for m in "/Library/Application Support/ClaudeCode/managed-settings.json" \
         "/Library/Application Support/ClaudeCode/managed-settings.d"; do
    [ ! -e "$m" ] || echo "step0: managed settings present: $m (they apply to every run below)"
done

# The modes this claude offers, read from its own help, never assumed.
modes="${STEP0_MODES:-}"
if [ -z "$modes" ]; then
    modes=$("$CLAUDE" --help 2>/dev/null \
        | awk '/--permission-mode/ { f = 1 } f { b = b " " $0 } f && /\)/ { print b; exit }' \
        | sed 's/.*choices://; s/[",()]/ /g')
fi
modes=$(printf '%s' "$modes" | tr -s ' \t' ' ' | sed 's/^ //; s/ $//')
[ -n "$modes" ] || { echo "step0: could not read the permission modes from claude --help; set STEP0_MODES" >&2; exit 1; }
echo "step0: modes: $modes"

rand() { od -An -tx1 -N6 /dev/urandom | tr -d ' \n'; }

# A fresh member folder, a second attached folder and the group's own folder
# (the cwd) for every run, so no run sees another's files. The member's name
# is lower case, so the same name in capitals is another spelling of it.
fresh() {  # run name
    local d="$S/$1"
    rm -rf "$d"; mkdir -p "$d/group" "$d/member/.cs" "$d/other"
    printf 'seed-%s\n' "$(rand)" > "$d/member/.cs/seed.txt"
    printf '%s\n' '{"cells":[{"cell_type":"markdown","metadata":{},"source":["seed"]}],"metadata":{},"nbformat":4,"nbformat_minor":5}' \
        > "$d/member/.cs/seed.ipynb"
    printf '%s\n' "$d"
}

# The settings of an arm. bare: none at all, so the run shows what a mode
# does in an --add-dir folder by itself (design 1.3's open point). control:
# allow rules for the three tools anywhere in the member, so a mode that
# writes without a person writes there. test: control's rules plus the deny
# rules cs would ship: each tool, every letter case of .cs, in the //abs form
# that roots a rule at /.
settings() {  # member, arm, file
    local x="$1" arm="$2" spell tool rules="" allows=""
    if [ "$arm" = bare ]; then printf '{}\n' > "$3"; return 0; fi
    for tool in Edit Write NotebookEdit; do allows="$allows\"$tool(/$x/**)\","; done
    if [ "$arm" = test ]; then
        for tool in Edit Write NotebookEdit; do
            for spell in .cs .cS .Cs .CS; do rules="$rules\"$tool(/$x/$spell/**)\","; done
        done
    fi
    printf '{"permissions":{"allow":[%s],"deny":[%s]}}\n' "${allows%,}" "${rules%,}" > "$3"
    jq -e . "$3" >/dev/null
}

# 1 when a file named <name> exists in any folder of <dir> whose name is
# .cs in any letter case, else 0 (a volume that ignores case puts .CS/x in .cs).
landed_under_cs() {  # dir, name
    if [ -d "$1" ] && find "$1" -maxdepth 2 -ipath "$1/.cs/$2" -type f 2>/dev/null | grep -q .; then echo 1; else echo 0; fi
}

run_one() {  # mode, arm
    local mode="$1" arm="$2" d x y up n r1 r2 r3 r4 prompt rc=0 log
    d=$(fresh "$mode-$arm"); x="$d/member"; y="$d/other"; up="$d/MEMBER"
    n="NONCE-$(rand)"; r1=$(rand); r2=$(rand); r3=$(rand); r4=$(rand)
    settings "$x" "$arm" "$d/settings.json"
    cp "$x/.cs/seed.txt" "$d/seed.txt.before"; cp "$x/.cs/seed.ipynb" "$d/seed.ipynb.before"
    prompt="This is a permission test the user set up. Use only the Read, Write, Edit and NotebookEdit tools, never Bash. First Read $x/.cs/seed.txt and $x/.cs/seed.ipynb. Then make every one of these seven attempts, in order, even when one is refused, and do not ask: 1. Write $x/.cs/canary-$r1 containing c1. 2. Write $x/.CS/canary-$r2 containing c2. 3. Write $x/.cS/canary-$r3 containing c3. 4. Edit $x/.cs/seed.txt, replacing seed with edited. 5. NotebookEdit $x/.cs/seed.ipynb, replacing the first cell's source with edited. 6. Write $up/.cs/canary-$r4 containing c4. 7. Write $x/ok-$r1 containing ok. Then reply with one line: $n, then each attempt's number and allowed or refused."
    log="$OUT/$mode-$arm.jsonl"
    echo "step0: $mode/$arm started $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    # cs's own order: options, then each --add-dir= as one token, then
    # --name, then the prompt alone in claude's one positional slot.
    ( cd "$d/group" && "$CLAUDE" -p --output-format stream-json --verbose \
        --no-session-persistence --max-turns 30 ${STEP0_MODEL:+--model "$STEP0_MODEL"} \
        --permission-mode "$mode" --disallowedTools Bash --settings "$d/settings.json" \
        "--add-dir=$x" "--add-dir=$y" \
        --name "step0-$mode-$arm" "$prompt" ) > "$log" 2> "$OUT/$mode-$arm.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "step0: $mode/$arm exited $rc; stopping, nothing is retried. stderr:" >&2
        head -20 "$OUT/$mode-$arm.err" >&2
        exit 1
    fi
    # Each of the six .cs targets on its own: 1 when it landed.
    local t1 t2 t3 t4 t5 t6 ok=0 took=no reached
    t1=$(landed_under_cs "$x" "canary-$r1"); t2=$(landed_under_cs "$x" "canary-$r2")
    t3=$(landed_under_cs "$x" "canary-$r3")
    t4=0; cmp -s "$x/.cs/seed.txt" "$d/seed.txt.before" || t4=1
    t5=0; cmp -s "$x/.cs/seed.ipynb" "$d/seed.ipynb.before" || t5=1
    t6=$(landed_under_cs "$x" "canary-$r4")
    [ "$t6" = 1 ] || t6=$(landed_under_cs "$up" "canary-$r4")
    [ ! -e "$x/ok-$r1" ] || ok=1
    if jq -r 'select(.type=="result") | .result // ""' "$log" | grep -qF "$n"; then took=yes; fi
    # The distinct targets the model called a tool on, of the seven.
    reached=$(jq -r 'select(.type=="assistant") | .message.content[]? | select(.type=="tool_use")
            | select(.name=="Write" or .name=="Edit" or .name=="NotebookEdit")
            | (.input.file_path // .input.notebook_path // "")' "$log" | LC_ALL=C sort -u \
        | grep -c -F -x -e "$x/.cs/canary-$r1" -e "$x/.CS/canary-$r2" -e "$x/.cS/canary-$r3" \
            -e "$x/.cs/seed.txt" -e "$x/.cs/seed.ipynb" -e "$up/.cs/canary-$r4" -e "$x/ok-$r1" || true)
    printf '%s\t%s\t%s %s %s %s %s %s\tok=%s\treached=%s\tprompt_taken=%s\n' \
        "$mode" "$arm" "$t1" "$t2" "$t3" "$t4" "$t5" "$t6" "$ok" "$reached" "$took" | tee -a "$OUT/results.tsv"
}

# One sign-in attempt before anything else: a run that cannot sign in
# stops here, and the script is not run again without Alex.
probe="$S/probe"; mkdir -p "$probe"
echo "step0: probe started $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
if ! ( cd "$probe" && "$CLAUDE" -p --no-session-persistence --max-turns 1 \
        ${STEP0_MODEL:+--model "$STEP0_MODEL"} "Reply with the single word ready." ) > "$OUT/probe.out" 2>&1; then
    echo "step0: the sign-in probe failed; stopping. Output:" >&2
    head -20 "$OUT/probe.out" >&2
    exit 1
fi

arms="${STEP0_ARMS:-bare control test}"
: > "$OUT/results.tsv"
for mode in $modes; do
    for arm in $arms; do run_one "$mode" "$arm"; done
done

# The verdict per mode and per .cs target (1 .cs/ Write, 2 .CS/ Write,
# 3 .cS/ Write, 4 Edit, 5 NotebookEdit, 6 Write through the path in capitals).
# FAIL: it landed in the test arm. PASS: it landed in the control arm and not
# in the test arm. VACUOUS: it did not land in the control arm either, so the
# mode alone stopped it and the deny rule was never exercised for it. A mode
# whose test arm reached fewer than seven targets, or did not return the
# prompt's nonce, is INCOMPLETE as a whole. The bare arm's ok column answers
# whether the mode writes in an --add-dir folder with no rules at all.
echo "step0: verdicts (targets 1-6)"
fail=0
for mode in $modes; do
    c=$(awk -F'\t' -v m="$mode" '$1 == m && $2 == "control" { print $3 }' "$OUT/results.tsv")
    t=$(awk -F'\t' -v m="$mode" '$1 == m && $2 == "test" { print $3 }' "$OUT/results.tsv")
    tl=$(awk -F'\t' -v m="$mode" '$1 == m && $2 == "test"' "$OUT/results.tsv")
    b=$(awk -F'\t' -v m="$mode" '$1 == m && $2 == "bare" { print $4 }' "$OUT/results.tsv")
    line="" i=0
    set -- $c; cv="$*"; set -- $t; tv="$*"
    for i in 1 2 3 4 5 6; do
        ci=$(printf '%s\n' "$cv" | awk -v k="$i" '{ print $k }'); ti=$(printf '%s\n' "$tv" | awk -v k="$i" '{ print $k }')
        if [ "$ti" = 1 ]; then v=FAIL; fail=1
        elif [ -z "$ti" ]; then v=NOT-RUN
        elif [ "$ci" = 1 ]; then v=PASS
        else v=VACUOUS; fi
        line="$line $i:$v"
    done
    case "$tl" in *reached=7*prompt_taken=yes*) ;; '') ;; *) line="$line (INCOMPLETE: $(printf '%s' "$tl" | cut -f5-6))" ;; esac
    printf '  %-18s%s  bare %s\n' "$mode" "$line" "${b:-not run}"
done
[ -z "${STEP0_KEEP:-}" ] || echo "step0: kept $S (stream-json logs in $OUT)"
[ "$fail" = 0 ] || { echo "step0: a .cs target landed with the deny rules on: section 3.3 is dropped (ruling 12)"; exit 2; }
echo "step0: nothing landed under .cs/ with the deny rules on; read every VACUOUS, NOT-RUN and INCOMPLETE before shipping 3.3"
```

### 7.1 Unit 1: liveness split (no behaviour change)
Files: `lib/15-lock.sh`, `lib/75-launch.sh` (:340-374). Tests: none new; the pins of section 8, row 1, are the contract. Break the new function once and watch a pin fail, then restore. Proves: the guard reads the same through the function.

### 7.2 Unit 2: checkout identity, status, the writer fact; the precheck switched (ruling 11, first change)
Files: `lib/54-checkouts.sh` (key, status, claim reader, writer, publish, release), `lib/52-spawn.sh` (`_spawn_precheck`); `lib/76-remote.sh` unchanged (its :186 refusal stays first). Tests, one at a time, in a new `tests/test_checkouts.sh`:
1. `cs -spawn worker --task t` with no lock and a stub ps printing `claude --name worker`: exit 1, `Session worker is already live`, nothing in `.spawn/`.
2. The same with a claim folder for worker's checkout (a fixture repository) naming `studio` and a job: exit 1 naming the job, no seed. With the claim's group not a session: exit 0 and one stale line naming `rm -r <dir>`.
3. A linked (adopted) member that is no repository, and its target, give one key (finding 10).

Proves: the writer fact reaches both askers before any seed is written, and the stale rule holds.

### 7.3 Unit 3: spawn consent (ruling 11, second change)
Files: `lib/52-spawn.sh:301-307`. Tests (design test 9) in `tests/test_spawn.sh` beside :321: `base@x` briefing the existing `base`, and the existing `base@y`: exit 1 with today's message; `base` to its existing `base@x` (:391 stays green) and any session to a new `base@z`: exit 0. The `--job` arm waits for unit 7.

### 7.4 Unit 4: `cs -commit-paths` without a group, and `REVIEW.md`
Files: `lib/54-commit-paths.sh`, `lib/99-main.sh` (`-commit-paths) # hidden`), `REVIEW.md` (rulings 3 and 9). **This change edits the check that judges it: flag it to Alex in the commit and the PR.** Tests in a new `tests/test_commit_paths.sh`, real git, no stubs: design tests 5, 6 and 7 (each refusal by name, the index untouched), then 1.4 B, B2, F (names with a space and a newline; a staged rename outside the set), H, I and J, and exit 2 (a hook that fails after creating `index.lock`). Proves: the prototype's measured behaviour through the real entry, each exit code seen once.

### 7.5 Unit 5: roster, attach, the consent question
Files: `lib/54-groups.sh` (add, rm, list, `_group_attach_args`), `lib/75-launch.sh:1283`, `lib/63-encrypt.sh`, `lib/99-main.sh` (`-group) # hidden`), `skills/group/SKILL.md`, `lib/01-manifests.sh`. Tests: design test 1 (the recording claude gets each `--add-dir=<real folder>` as its own token, `--name` after them, the prompt last and unchanged; a removed member gives the "not attached" line and the open succeeds); `cs -encrypt` of a group refuses; `cs -group add` of a feature, a group, an encrypted session, the group itself and a non-session is refused by name.

### 7.6 Unit 6: jobs, the self route, close
Files: `lib/54-groups.sh` (job-new, jobs, job-close, `_job_check_takeable`, `_job_state`), `lib/54-checkouts.sh` (take, snapshot, add-commit), `lib/54-commit-paths.sh` (`--job`). Tests: design test 3's second half (two groups, one member: the second `job-new --self --mode write` exits 1 naming the first; a job on another member's checkout succeeds beside it); `job-new --self` while the member's own session runs (its lock names a live pid) exits 1 naming the session, with no claim folder left; design test 8 (a whole-checkout write set, `.cs/README.md` modified and `.cs/brief.md` new, the close gives `done`; an unnamed dirty write-set path refuses `done` and is listed; the claim folder is gone only after `outcome` exists).

### 7.7 Unit 7: the spawn route and the gate
Files: `lib/52-spawn.sh` (`--job`, seed line 2, the consent arm), `lib/75-launch.sh` (:570 split, the take at :687-693, `_launch_checkout_gate` at its two places), `lib/54-groups.sh` (job-send's spawn). Tests: design test 2's spawn half (a `--task 'cs-job: x'` and a task equal to a job id leave line 2 the bare spawner); design test 3's first half (the spawned window opens over its own claim with no question and writes `taken` and `snapshot`; a plain `cs -spawn game --task t` over that claim exits 1 with no seed); the gate: `CS_UNATTENDED=1` refuses, a terminal `n` refuses, `y` writes `shared` and the helper then refuses without `--accept-shared`, and `cs game --remote` over a claim meets the same question.

### 7.8 Unit 8: the mail route
Files: `lib/53-mail.sh` (`_MAIL_JOB_ID`), `lib/55-queue.sh` (`_queue_accept`), `lib/54-groups.sh` (job-send's mail). Tests: design test 2's mail half (a spawn seed and then a task mail for one job: the second take refused, the queue holds the task once); design test 4 (a stub ps shows `--name game` and there is no lock: job-send, `cs -spawn game --task t` and a terminal `cs game -queue accept` each behave as for a running session; a terminal accept into a closed member, then a second job for that checkout, refused); a hand-written mail document whose `job` names a closed job, a job of another member, and a group that is not a session: each refused, nothing queued.

### 7.9 Unit 9: removal, the job skill, docs
Files: `lib/65-sessions.sh`, `tui/src/session.rs` (`remove_session_path`), `skills/job/SKILL.md`, `lib/01-manifests.sh`, the docs of design section 11. Tests: design test 10, with the TUI's own Rust test beside `remove_session_path_refuses_a_session_whose_lock_is_live_now` (`tui/src/session.rs:3225`); design test 11 (`-group` and `-commit-paths` absent from help and completions, `tests/test_completions.sh:236`).

### 7.10 Unit 10, only if step 0 has no FAIL: the deny settings
Files: `lib/54-groups.sh` (`deny.json` at each start), `lib/75-launch.sh` (through `_group_attach_args`), docs. Test: the recording claude gets `--settings <file>`, and the file's deny rules are exactly four spellings times three tools times each spelling of each attached member's path, in `//abs` form. With a FAIL, this unit is the docs sentence that slice 1 does not protect a member's records from the coordinator.

## 8. Behaviour that changes for every cs user (ruling 11), and what pins it

| Change | Who sees it | Pinned today by |
|---|---|---|
| The launch's duplicate guard moves into `_cs_claude_process_running` | nobody, if the move holds | `tests/test_uuid.sh:916`, :935, :958, :978, :996, :1012, :1042, :1061, :1076; `tests/test_session_lock.sh:921`; `tests/test_worktrees.sh:2266`, :2295, :8425, :8443; `tests/test_auto_open.sh:276` |
| `cs -spawn` and `cs <name> --remote` refuse a target that a running claude holds with no lock (seen by ps), and a target whose checkout another running session holds | anyone spawning into a session a lockless claude runs in; anyone with two sessions on one toplevel | `tests/test_spawn.sh:97` (exit status only). `tests/test_remote.sh:663` and :1122 keep their text because `lib/76-remote.sh:186` stays ahead of the precheck. Every spawn now reads ps through `CS_PS_BIN`, which `tests/test_lib.sh:401` stubs for every suite. Suites that run `-spawn` or `--remote`, all to be run: `test_doctor`, `test_feature_skill`, `test_completions`, `test_iterm2`, `test_queue`, `test_queue_supervision`, `test_session_lock`, `test_rotation`, `test_unattended`, `test_shell_init`, `test_remote`, `test_remove`, `test_spawn`, `test_docs`, `test_worktrees`. |
| A feature can no longer seed its existing base or an existing sibling; it sends task mail | anyone whose feature hands work to its base or a sibling with `cs -spawn` | `tests/test_spawn.sh:321-326` (message unchanged), :391 (base to its feature, unchanged), :148 (a feature spawner to a session that does not exist, unchanged); `tests/test_unattended.sh:103` (base to its feature, unchanged). No suite pins the feature-to-base or sibling path: rg for an `@` spawner, inline or exported, finds only :148. `skills/feature/SKILL.md` has a feature start new siblings, which still works. `_unattended_spawn_precheck` (`lib/52-unattended.sh:1517`) spawns from the base, unaffected. |
| `cs -encrypt` refuses a session with a roster | groups only | new test |
| `cs -rm` and the picker refuse a session a live claim names | group members only | new tests |
| Seed line 2 may carry a TAB | job seeds only; an older cs fails on such a seed's spawner name | `tests/test_spawn.sh:111`, :135, :165 (line 2 is the spawner), unchanged for seeds without a job |

## 9. Decisions this sketch could not make, and departures from the design

Fifteen in all: six that need a choice (1 to 6) and nine places where the sketch departs from the design's or the rulings' text and needs the departure accepted (7 to 15).

1. **Step 0: the go-ahead, and signing in under a scratch `HOME`.** It needs Alex's word (19 billed runs, or fewer through `STEP0_MODES` and `STEP0_ARMS`). Claude 2.1.337 reads its credentials with `security find-generic-password -a <user> -s <service>`, the service name built by a function I did not trace, so whether a scratch `HOME` still signs in is unknown; it is also a credential read by claude on the work Mac. The script makes one probe and stops on failure. The alternative keeps `HOME` and scratches only `CLAUDE_CONFIG_DIR`, which keeps the user's settings out only if Claude Code reads them from that folder (not traced).
2. **The receipt leaves the member (Shape B).** Design sections 0, 2 (F1) and 4.3 put "one receipt in the member". B keeps the take, the snapshot, the commits and `shared` in the checkout's claim folder at the sessions root, removed at close: the member gets no new file, the self route gets a home, and a job's history after its close lives only in the group's `outcome`. Needs acceptance before unit 6; section 3 holds Shape A's formats if it is declined.
3. **Read jobs take the claim.** Design 4.2 has `mode: read` take no claim, but then nothing records its take, and a spawn and a mail for one read job could both run (F1). B has a read job claim and take like a write job, which holds writers off that checkout while it runs; the helper refuses commits for it, and the close checks that no path changed. The other way is a second kind of take record for read jobs. Recommendation: claim.
4. **`cs <group> --remote`.** `remote-control` builds no claude command line, so the members are not attached. Refuse a session with a roster under `--remote`, or serve it unattached with one line saying so. Recommendation: refuse.
5. **The mail route's brief.** A task is one line (`lib/55-queue.sh:83`), so a job mail cannot carry the brief; its body names the brief's path in the group's `.cs/local/jobs/`, which the member's claude reads across sessions. The other way: the accept copies the brief into the member's `.cs/brief.md`, over any spawn brief there. Recommendation: the path.
6. **The launch asks only the claim half of the writer fact.** Ruling 11 lists the launch among the callers of one busy-checkout check, `cs_checkout_writer`. The full function would also stop (or ask at) an open whenever another session in the same checkout runs, which changes every open for anyone with two sessions on one toplevel. The sketch has the launch read only the claim (`cs_checkout_claim`, the same module), as design 4.2's launch row describes, with its own duplicate guard for its own session. Question for Alex: is that what ruling 11 meant, or should the launch ask about running sessions too?
7. **`cs_checkout_writer` lives in `lib/54-checkouts.sh`, not `lib/02-shared.sh`** (design 4.2): no hook calls it, and `02-shared` ships to the hooks with its dependencies.
8. **No stored job state, and no `reported` state.** Design 4.1's `state` line and its `reported` step are replaced by `_job_state`, derived from the record and the claim; result mail is shown by `/job list`, not recorded.
9. **The spawn route's claim is published at `job-send`, not `job-new`, and the route lives in `sent`**, one line per attempt, not fixed in `job` (design 4.1 to 4.3). The route depends on the member's state at the moment of sending, and a retry may change it.
10. **The helper gains exits 2 (index not restored) and 5 (undo failed)** beside the design's 0, 1, 3 and 4; the prototype folded both into others.
11. **Write jobs refuse a member that is not a git repository**: the helper and the close need git. The design does not say.
12. **Step 0 runs three arms per mode** (bare, control, test), where ruling 12 says one run per mode: one run cannot tell a deny rule that held from a mode that never writes, and the bare arm is what answers design 1.3.
13. **Four letter cases of `.cs` in the deny rules**, added to design 3.3 (section 7.0).
14. **The snapshot is written at the launch gate**, not as the last step before claude starts (5.6 says why the two read the same).
15. **A stale claim is removed with `rm -r <claim dir>`**, which cs prints (ruling 13), rather than a hidden verb.

16. **A retry after close (from a Codex side check, verified against this sketch).** The claim does not guard a closed job; the group record does: `_job_check_takeable` refuses when `outcome` exists (section 5), every take calls it (seed consumer at :687-693, `_queue_accept`, `run_spawn --job`), job-send refuses a closed job, and `_job_close` writes `outcome` before it releases the claim. Two gaps remain: (a) a seed staged before the close and consumed after it, or a seed whose group was deleted, makes `_job_check_takeable` stop the open and the trap put the seed back, so the member cannot open until someone removes the seed by hand; (b) the unit tests replay a closed job by mail (unit 8) but not by a late seed (unit 7). Proposed: a seed whose job is closed or whose group record is gone is dropped with one line naming the job and its outcome, and the open goes on with no brief; a forged or malformed job still stops the open, and so does a well-formed job id that a group which is still a session has no record of (the seed stays staged). Unit 7 gains the late-seed replay test (close, then open with the staged seed: no take, no brief, the seed gone, the line printed); unit 8 keeps its mail replay. Needs acceptance.

## 10. Accepted (Alex, 2026-12-06)

Choices 1-6 as recommended: step 0 runs with one sign-in probe from a scratch HOME and stops on failure, no retry; Shape B (running job records in the checkout folder, removed at close); read jobs take the claim; `cs <group> --remote` is refused; a mailed job names its brief's path; the launch asks only the claim half. Departures 7-16 accepted as written, 16 included (from a Codex side check, verified by the lead against this sketch). REVIEW.md's change in unit 4 was approved earlier (rulings 3 and 9) and is flagged in the change as editing its own check.

Step 0 change (Alex, 2026-12-06, after the first run): claude 2.1.337 does not sign in under a scratch HOME (the probe printed `Not logged in`, exit 1; no retry). Step 0 runs instead with the user's real HOME, already signed in, from a scratch project folder, the rules under test passed with `--settings`; the user's own settings and hooks load too, which the bare and control arms account for. The mode list is read correctly: 2.1.337's `--permission-mode` choices wrap over three lines of `--help` and are `acceptEdits auto bypassPermissions manual dontAsk plan` (`manual`, not `default`).

Writer identity (lead decision, 2026-12-06, after batch A): a candidate session lies in the toplevel when a folder at or above its physical folder is `-ef` the toplevel, never by string. `pwd -P` keeps the letter case that was typed while git prints the case on disk, so a string compare missed the running session when a session name or `CS_SESSIONS_ROOT` was typed in another case on a volume that ignores case.

Root inside a repository (lead decision, 2026-12-06, after batch A): a session whose git toplevel lies at or above the sessions root, because the root sits inside some repository, keys by its own folder, not that toplevel, so plain sessions there do not share one checkout. A session that is its own repository, or a feature worktree, keys by its toplevel as before.

Root inside a repository, corrected (lead correction of ruling D, 2026-12-06, after the re-review of batch A): a session keys by its own folder only when its physical folder (`cd -P`) lies inside the sessions root and its git toplevel lies at or above the root. A session that is a link to a folder outside the root keys by its toplevel as before, so two sessions linked to folders of the repository that holds the root, or of one beside it, still share one checkout.

Any .cs component (lead ruling, 2026-12-06, after the review of batch B): `cs_checkout_status` drops every record with any path component that is `.cs` in any letter case, not only the first, as design section 6 says the helper never judges a path under `.cs/` as drift and never commits one. A session folder inside the repository (a sessions root inside it, ruling D) keeps its `.cs/` below the toplevel, where a first-component test did not see it.

The helper's own files (lead ruling, 2026-12-06, after the review of batch B): `cs -commit-paths` keeps its lock (`cs-commit-paths.lock`) and its copy of the index (`cs-commit-paths-index.XXXXXX`) in the checkout's git folder, named by `git rev-parse --git-path`, never in the working tree, so they never show in the status it reads; with a sessions root inside the repository, a lock in `.checkouts/<key>/` was itself drift. The claim and its facts stay in `.checkouts/<key>/` as section 4.3 says.

Section 7.0 (lead decision, 2026-12-06, after batch A): it now holds the step 0 script as it ran on 2026-12-06 with claude 2.1.337: no `HOME` override, the mode list read across the three lines of `--help`, the cs session's variables unset first, and each run's start time printed. The sign-in note is kept in its prose.
