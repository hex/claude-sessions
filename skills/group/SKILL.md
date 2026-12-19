---
name: group
description: Manage this session's group of member sessions - add a member (asking once whether the group may start jobs in it while its user has it closed), remove one, list them, or open one in a tmux pane beside this session. At each start the group's claude gets every member's folder. Invoke when the user types /group add, /group remove, /group list or /group open.
disable-model-invocation: true
---

A group is an ordinary base session with a roster of other base sessions,
its members. Each time the group starts, cs gives its claude every member's
folder (`--add-dir`), so it can read them, and settings that deny Edit,
Write and NotebookEdit under each member's `.cs`. It hands work to a member
as a job (`/job`), never by editing the member's files on its own. Its
start context names each member's address for Claude Code's SendMessage.
Mail carries the job and a native message only points at it; a
`notify_when_idle` notice means a member's turn ended or it exited, never that its job finished.
If the member is already idle when you subscribe, the
one notice arrives immediately and reports its previous turn. If
SendMessage says the member is unreachable, the member is not open and
mail alone carries the job.
The user can run `/list-agents` to see which sessions are open; its output
reaches the user, not you.

Run every command below in this session. `cs -group` reads the group's
name from the session it runs in.

In the sandbox, receipt commands run directly. The sandbox refuses
`cs <group> --panes` and `cs <member> --resume`. Run those from a terminal.
For `--consent yes`, relay the following line word for word.
`<group>: add needs your approval; type: !cs -group add <member> --consent yes`
The user types the `!cs` command it gives.
Every other cs command in this skill queues a request,
including `cs -group list --porcelain`, and prints
`request <operation> queued; its result comes back after this command`.
The receipt arrives after the command. Its `job` field holds the job's id
and its `output` field holds the command's output. If a sub-agent ran the
command, the receipt went to that sub-agent. Read it with `cs -request-status`.
Relay any refusal or uncertain operation to the user word for word.
Acknowledge the receipt with `cs -request-ack <operation>` before the next
queued command. When asked to relay what cs printed, use the receipt's `output`.

## /group add <member>

1. Ask the user one question with AskUserQuestion, header "Consent":
   may this group start jobs in <member> on its own while nobody has
   <member> open, by opening a window for it? Options: "No (default)": a
   job for a closed <member> waits as task mail until its user accepts it;
   "Yes": the group may spawn <member> with a job. Say in the question that
   the answer is a convention the group keeps, not a lock: a session that
   ignores it can still write the file that holds it.
2. Run `cs -group add <member> --consent no`, or `--consent yes` only
   when the user picked "Yes". If the sandbox asks for approval, relay
   this line word for word.
   `<group>: add needs your approval; type: !cs -group add <member> --consent yes`
   The user types `!cs -group add <member> --consent yes` as shown.
3. Relay what cs printed. When cs refuses, relay its message word for word:
   a member must be a base session that exists, has no vault, has no
   members of its own and is not this session. To change a member's answer,
   remove it and add it again.

cs attaches the member at this session's next start, not in the claude that
runs now.

## Control of a member

A member's user can give this group control of the member, and take it
back. Control starts off for every member, and only the user gives it, by
typing `!cs -group control <member> yes`; `!cs -group control <member> no`
takes it back. Never run either command yourself. If the user asks for
control, relay this line word for word:
`<group>: control needs your approval; type: !cs -group control <member> yes`
cs refuses the command from the sandbox with that same line. Removing the
member drops its control, and adding it again starts with none. With
control, this group queues tasks straight into the member's queue
(`/job task`) and may make a self job beside the member's own open
session (`/job new` with `--self`).

## /group remove <member>

Run `cs -group rm <member>` and relay what it printed. cs refuses while
the member has a job with no outcome, naming it; close that job with
`/job close <id>` first. cs leaves the member's own folder and records as
they are. The claude that runs now keeps the member's folder until this
session starts again.

## /group open <member>

Run `cs -group open <member>` and relay what it printed. It works while this
session runs in a tmux pane, as `cs <group> --panes` opens it: cs splits one
pane for <member> off this session's pane, in the member's folder, where
`cs <member> --resume` opens the member without asking anything. When cs
refuses, relay its message word for word: a name that is not a member, a
member that is already open (`<member> is already open; no pane for it`), or
a group with no pane in tmux, which cs says to open with
`cs <group> --panes`. cs never types into a member's pane.

## /group list

Run `cs -group list --porcelain`. In the sandbox, read the porcelain lines
from the receipt's `output` field. Each line holds four fields separated by
the unit separator (`\037`): the member, `yes` or `no` for its consent,
`attached` or `not attached: <why>`, and its live state: `busy`,
`waiting` or `idle` as Claude Code reports the member's claude, `running`
when it runs with another state or none, or `closed`. Show them as a short
table. For a member cs cannot attach, say why, and that
`/group remove <member>` takes it off the roster.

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
