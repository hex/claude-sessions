---
name: job
description: Hand a piece of work to a member of this group session as a job, send it, list the jobs, or close one. A job writes in one member's checkout only, and only one job holds a checkout at a time, except for fenced jobs. Invoke when the user asks to hand work to a member of this group, or types /job new, /job send, /job list or /job close.
---

A group is a base session with a roster of member sessions (`/group`). The
group's claude can read every member's folder, but it changes a member's
files only through a job. A job names one member, a mode (`write` or
`read`), a write set of paths in the member's checkout, and a brief. While
a job holds a member's checkout, no other job, spawn or session writes
there, and the worker commits only the paths of the write set, with
`cs -commit-paths`.

Run every command below in this session. `cs -group` reads the group's
name from the session it runs in, and refuses to run anywhere else.

In the sandbox, `cs -group jobs --porcelain` and `cs -msg log` run directly.
A self job's `cs -commit-paths --job <group>/<id>` queues a request like the
commands below, and when its receipt's `exit` is 0, the receipt's `head` field
holds the commit it made. The sandbox refuses every other `cs -commit-paths`
form, `--accept-head` included. Run those from a terminal.
Receipt commands run directly. Every other cs command in this skill queues
a request, including `cs -group list --porcelain` and `cs -group task`, and prints
`request <operation> queued; its result comes back after this command`.
The receipt arrives after the command. Its `job` field holds the job's id
and its `output` field holds the command's output. If a sub-agent ran the
command, the receipt went to that sub-agent. Read it with `cs -request-status`.
Relay any refusal or uncertain operation to the user word for word.
Acknowledge the receipt with `cs -request-ack <operation>` before the next
queued command. When asked to relay what cs printed, use the receipt's `output`.

## /job new <member> "<goal>"

1. Write the brief to `.cs/group-requests/drafts/<name>.md` in this
   session, where your sandbox lets you write. The worker has
   nothing else of this conversation: the goal, what done looks like, the
   constraints decided here, and the paths it may change. cs copies the
   file into the job, so the original can go afterwards.
2. Choose the mode. `write` when the worker changes files, `read` when it
   only reads and reports; a read job changes nothing and has no write set.
3. Choose the write set for a write job: one `--write <path>` per path,
   relative to the top of the member's checkout. A path ending in `/` is a
   folder. With no `--write`, the write set is the member's whole folder.
   cs refuses a path under `.cs/`: a job never commits a session's records.
4. Run:
   `cs -group job-new --member <member> --mode write|read [--write <path>]... [--fenced] --brief <file>`
   In the sandbox, read the job's id from the receipt's `job` field.
   Outside the sandbox, the command prints the id directly.
   When cs refuses, relay its message word for word. It names a member
   that is not on the roster, a write-set path cs
   cannot take, or a checkout another job holds.
5. Send it with `/job send <id>` below, unless the user asked to wait.

An edit this group's own claude makes in a member's checkout is a job too:
add `--self` to job-new. It holds the checkout at once, refusing if any
session writes there now, and the group's claude does the work and
commits with `cs -commit-paths`. Name the paths on stdin, relative to the
top of the member's checkout:
`printf '%s\0' <path>... | cs -commit-paths --job <group>/<id> -m "<message>"`
In the sandbox, this command queues a request, and when the receipt's
`exit` is 0, its `head` field holds the commit it made. To commit a self
job from the sandbox, give it `--write` paths: when its write set is the
member's whole folder, the receipt's diagnostic ends in
`committer profile unavailable`.

To let two or more members of one checkout work at the same time, add
`--fenced` to a write job and name its paths with `--write`. It works on
macOS only. The worker's claude then runs in Claude Code's sandbox and can
write only those paths, so fenced jobs whose paths do not overlap can run
side by side, one per member. Close the member's session before you send
the job: cs starts a fenced job only in a window it spawns. cs refuses
`--fenced` with `--self`, for a read job, for the whole checkout, and for a
Unity project, which takes a job without `--fenced`. It also refuses when a
settings file or `CLAUDE_CODE_BIN` would weaken the sandbox, and names it.
Relay the refusal, and do not change the user's settings to get past it.

When only the member's own session runs in its checkout and the member gave
this group control (`/group`), the self job shares the checkout with it, and
cs says so on one line. Then send the member a text note (below) that names
the write set and asks it to leave those paths alone, and not to stash,
reset or check out, until the job closes. Commit each finished path at
once. Read each path's diff before you commit it. The member's session can
edit the same file, and the commit takes the whole file. Tell the user
about lines you did not write. When your edit is gone from the disk, the
member's session may have stashed it. Run `git -C <folder> stash list`,
tell the user what you found, and ask before you write it again.
Pass `--accept-shared` only on the user's word, as cs says when it
refuses the commit. The job closes as `done-unverified`. Taking control
back does not close a job it let in; `/job close` does.

## /job send <id>

Run `cs -group job-send <id>` and relay what it printed. cs picks the
route:

- spawn: the member is not running, and its user said yes, at `/group add`,
  to this group spawning it. cs opens a window for the member that starts from
  the brief.
- mail: otherwise. cs sends the member task mail that names the brief. The
  job starts when the member's user accepts the mail in that session.

cs refuses a job a session already took, and a closed job. When the window
a spawn opened never took the job, send it again.

After the send cs prints the member's address, the name Claude Code's
SendMessage takes for it while it runs. Mail carries the job and a native
message only points at it; a `notify_when_idle` notice means a member's
turn ended or it exited, never that its job finished.
If the member is already idle when you subscribe, the
one notice arrives immediately and reports its previous turn. If
SendMessage says the member is unreachable, the member is not open and
mail alone carries the job.
The user can run `/list-agents` to see which sessions are open; its output
reaches the user, not you.

## /job task <member> "<task>"

A member whose user gave this group control (`/group`) takes tasks
straight into its queue. Run `cs -group task <member> "<task>"` and relay
what it printed. The task is one line of at most 8192 bytes. cs sends the
member task mail from this group, queues it, and says whether the member's
queue runs now: a running queue takes the task after the ones before it,
and the member's user starts a stopped one with `cs -queue start`. This
group never starts a member's queue. Without control cs refuses: send the
task as task mail instead (`cs -msg <member> -k task "<task>"`), which the
member's user accepts, or ask the user to give control. cs checks control
again when it runs the request, so it refuses a task once the member's
user takes control back.

## /job list

Run `cs -group jobs --porcelain`. Each line holds five fields separated by
the unit separator (`\037`): the id, the member, the state (`new`,
`sent`, `taken`, `closed`, or `broken` for a record cs cannot read), the
route of its last send (`spawn`, `mail`, `self` or `-`), and the outcome
(`-` while open). Show them as a short table with each job's write set,
which `.cs/local/jobs/<id>/job` lists as `write:` lines.

Run `cs -group list --porcelain` too. In the sandbox, read the member
porcelain lines from the receipt's `output` field. The job lines above
print directly. Show beside each job its
member's live state, the fourth field of the member's line (fields
separated by `\037`): `busy`, `waiting` or `idle` as Claude Code reports
the member's claude, `running` when it runs with another state or none, or
`closed`.

A worker reports with result mail whose body starts with `<id>:`. Run
`cs -msg log` and show, beside each job, the last such mail.

## A note for a member

To leave a member a note, send it text mail:
`cs -msg <member> -k text "<note>"`. The member reads it as mail from this
group. In the sandbox it queues a request like the commands above.

## /job close <id>

Run `cs -group job-close <id> --as done|failed|abandoned` and relay what
it printed. Ask the user which outcome when the conversation does not
settle it.

- `done` needs the job taken and, for a write job, at least one commit
  from the worker. cs refuses it while a path in the write set changed and
  is not committed, and lists those paths; the worker commits them, or the
  job closes as `failed` or `abandoned`. cs records `done-unverified`, with
  the reason, when a commit is not reachable from the member's `HEAD`,
  changes a path outside the write set, or when another session opened
  the checkout while the job ran, among other reasons cs names.
- `failed` and `abandoned` close the job whatever its state.

A fenced job keeps its paths while the member's claude runs. cs then records
the outcome, exits 1 and says `session <member> still runs with the fence of
<group>/<id>`. The outcome stands, but the paths stay reserved. Ask the user to
close that session, then run the same command again to release them.

Closing writes the outcome, then releases the member's checkout. The
member's own files and commits stay as they are.

## Unattended member jobs

On macOS, use a whole-repository member with a clean tracked tree. The user
types both approval commands themselves. Never queue either command.

1. At enrollment the user types `!cs -group add <m> --consent yes --unattended yes`.
   Unattended consent defaults to no and is separate from ordinary spawn consent.
2. Run `cs -group job-new --unattended --member <m> --task <t> --brief <f>`.
   Use an unattended brief. Omit mode, write paths, self and fenced flags.
3. Give the user the job id so they can type `!cs -group job-send <id>`.
   The job starts `new`, becomes `sent` when staged and `taken` once the run
   has a state. The member gets a notification. Work happens on `cs/<t>`.
4. Close with `cs -group job-close <id> --as done|failed|abandoned`.
   Failed and abandoned always close, even after a worker gives up. For done,
   wait while a worker holds a running or verifying run. A parked run closes
   as failed with its recorded reason. Otherwise done becomes `done-unverified`
   until /finish. If the run folder is gone, done requires kept facts matching
   the recorded start. An outcome makes the job `closed`.
