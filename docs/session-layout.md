# Session layout (`.cs/`)

Every cs session is a directory under `~/.claude-sessions/` (override with
`CS_SESSIONS_ROOT`). The directory itself is the workspace — Claude works on
project files there. All session *metadata* lives in a single `.cs/`
subdirectory, and the whole session directory is its own local git repo.

`.cs/` is kept at mode `0700` — set when the session is created and re-applied on
every open, except of a base session the other agent already has open. That covers
sessions predating the rule and fresh clones (git records no directory modes, so a clone recreates `.cs/` under the local umask). Reaching a
file inside needs execute on the directory, so one private `.cs/` covers everything
under it. A session root cs created is `0700` too; an **adopted** session's root is
not, because that directory is the user's own project and its mode is theirs to
choose.

`.spawn/` at the sessions root stages `<name>.seed` files written by
`cs -spawn`: line 1 is a random token, line 2 the spawner, then one line
per `--task` item. A `--brief <file>` rides in the same file: a line
`--- cs-spawn-brief ---` ends the tasks and the brief follows it verbatim.
A brief alone still writes a seed, since the seed carries the spawner.
`cs -spawn --unattended` puts the line `--- cs-spawn-unattended ---` just
before the brief marker; the launch reads it as the flag that starts an
unattended run, never as a task, and `cs -spawn` refuses a task equal to it.
`cs -spawn` writes the seed under its own `.<name>.seed.XXXXXX` name and
publishes it with one `ln`, which refuses an existing name, so two spawns
of one name never both publish. A spawn killed before that leaves only its
staging file, which no launch reads; `cs -rm`, the picker's delete and
`cs -doctor` see it. The tmux window `cs -spawn` opens carries the same
token in `CS_SPAWN_TOKEN`, and that window is the only open that consumes
a fresh seed unasked (tasks queued and armed behind `.cs/private` in an
encrypted session, `.cs/local` otherwise; the brief written to the
session's `.cs/brief.md`; kick prompt). Any other open of the name in Claude
Code shows the seed as data, the brief by its size, and asks `[Y/n]`: `n` or
Escape sets it aside, no terminal leaves it staged. `cs <name> --codex` and
`cs <name> --remote` ask nothing: they leave the seed staged for the next open
in Claude Code and say so in one line. An open renames the seed to
`.<name>.seed.claim.<pid>` before reading it, so a seed published while it
asks is never the one it reads, sets aside or deletes; an open that stops
before consuming it puts it back under `<name>.seed` (or sets it aside as
`.stale` when a newer seed holds that name). An open killed outright leaves
its claim, which `cs -doctor` names once the pid is gone and `cs -rm` and
the picker's delete remove. The launch sets a seed older than an hour aside
whole as `<name>.seed.stale` and never applies it silently. The spawn's own
window of an unattended run sets its seed aside the same way when the open
refuses it, once the mail to the spawner has gone out, so the seed does not
hold its base off the next spawn; when an earlier seed holds
`<name>.seed.stale`, it goes to `<name>+<n>.seed.stale`, which `cs -rm`
leaves.

`.unattended/<name>/` at the sessions root is the run folder of the
unattended run of feature session `<name>`, made by the open that takes
the seed: `brief.md` (the seed's brief, frozen), `settings.json` (the
guard's hook entries and the sandbox block, passed to claude with
`--settings`; its `filesystem.denyWrite`, written at each start, lists
the entries of the base repository's git folder the run's shell must not write), `state` (`running`, `verifying`, `done` or `parked`;
a start refused once the open has recorded it `running` leaves it
`parked`), `start-sha` (the commit the run began at), `branch` (the ref of the branch the worktree had out then: the one ref of the base the run's shell may write, read by every start and by the Stop hook), `gitdir` and `common` (the git folder of the run's worktree and its repository's, written at the first start as `pwd -P` prints them: every start builds the deny list from them and stops when the worktree names others or a level of either leads through a link, the Stop hook and the check script read the refs in `common`, the Stop hook and the autosave run git in the worktree on both, and a Stop parks the run when either is missing, leads through a link, or the `commondir` in `gitdir` names another folder), `tools` (the
guard's count of the run's tool calls) and `excluded` (the commands
Claude Code's settings let out of the sandbox, which the guard denies,
written at each start). The run's Stop hook adds `verify/` (each verify
round's exact verifier `prompt`, the `verdict` the SubagentStop guard copies from the matching transcript, and the results of its `## Done when` checks, with the
refs read before them and as their last item ended, `refs-before` and `refs-after`, and `running`, the process that supervises the item running),
`refs-moved` (the refs that moved while a round's checks ran, for `facts.md`),
`verify-rounds` (the count of failed rounds), `progress` (the tool
count, `HEAD` and a checksum of the tree outside `.cs/` at the last
Stop), its counts (`stalls`, `item-stops`, `item-rotations` and
`blocks`), `items` (each item that ended, done or parked), `taking` (an
item's end not yet finished), `rotation-timers` (the deadline timers of
the run's rotations, until the end takes them back) and `given-up` (a
run given up where it stands, when `stop-wake` cannot record it), and at
the run's end `facts.md` (the facts report), `end` (the end under way)
and `mail` (the end's mail to the spawner, until it has gone), and `kept`, the name of the folder of the base a keep wrote the run's files to, so a retry after a removal that failed part-way keeps into it, the run's files as they are now in place of the copies the earlier attempt kept. It sits outside the session so the run cannot
change what decides it: only cs and its hooks write there, the sandbox
keeps the run's shell out, and the guard refuses every Write, Edit and
NotebookEdit into it. Every start of the session while `state` reads
`running` or `verifying` carries the run's rails. `/finish` and `cs -rm`
remove the folder with the worktree once they have kept `facts.md` and
`brief.md` in the base (`unattended/<task>/` below); the picker's delete
keeps nothing, so it refuses a feature whose folder exists or whose
worktree holds the run's notes, names
`/finish <task>` and `cs -rm <base>@<task>`, and deletes nothing. A
feature whose base no longer exists has nowhere to keep them, so `cs -rm`
and the picker's delete remove them with it. `cs -doctor` names a
folder whose session no longer exists, and `cs -spawn --unattended`
refuses the name until you remove the folder.

`.usage/` at the sessions root holds `fable.<account>.json`, its `fable.<account>.json.fields` file (the fields the status line reads, one per line, written by the refresher), the machine-global cache
behind the statusline's [fable segment](statusline.md#fable-usage), plus the
`.lock` directory that serialises refreshers. It sits at the root rather than in
any one session because the rate-limit budget it draws on belongs to the
account, not the session: every cs session on the host must poll through one
file. Machine-local and disposable — deleting it costs one refresh.

`.checkouts/<key>/` at the sessions root is the claim folder of one
checkout, named by its toplevel's device and inode (`<dev>-<ino>`). Its
`claim` file holds the [job](commands.md#groups-and-jobs) that writes in
that checkout: `group`, `job`, `member` and `path` (the checkout's
physical toplevel) lines, staged and published with `ln`, so a second
claim on the checkout fails. The facts of the running job sit beside it:
`taken` (created with `set -C`: the route, the session that took the job
and when), `snapshot` (the checkout's `git status` when the taker first
ran, NUL-ended, with every path under `.cs` left out), `head` and
`branch`, `commits` (each commit `cs -commit-paths --job` made),
`left` (paths the worker declared it leaves), `differs` (paths a hook
left differing from their commit), `unrestored` (the marks of a helper
call that could not put back where it started, or whose commit stands
but whose proof git could not run) and `shared` (each
session let in at the checkout gate, with when). Publishing and releasing
a claim take turns on `.checkouts/.mutex.lock`. `cs -rm` holds it from
its last check of the claims through the removal, making a missing
`.checkouts` first, and so do the picker's delete and its rename. Closing the job removes each fact by name,
then `claim`, then the folder. A claim whose group is no longer a
session, or whose job folder no longer exists, is stale. It stops no open, but
the checkout takes no new job until you remove it: cs names it with the
`rm -r` that does, and removes nothing itself.
A fenced job's claim is a folder of its own,
`.checkouts/<key>/fenced/<group>@<id>/`, so fenced jobs with separate
paths can share a checkout. Its `claim` also lists the write set, and its
`taken` also holds the job's generation and launch. Each start writes
`fence.json`, the settings its claude gets, and `fence.launch`, the code
of its fence check; `fence.ready` appears once the check has passed.
`.checkouts/.takers/<member>` names the fenced job a member took, and
`.checkouts/.operations/<key>/` holds the records of its commit requests.
Machine-local: the key is this machine's device and inode.

`.groups/consent/<group>`, `.groups/consent-unattended/<group>` and
`.groups/control/<group>` at the sessions root are the member lists of
group `<group>`. Each folder holds one file a group, and each file one
member a line. Each member on a list is there because its user said yes
to that group by name.

`.groups/consent/<group>` lists the members of group `<group>` whose
user said yes, at `/group add`, to the group spawning them with a job. `/group remove` drops the line, and
`cs -rm <group>` and the picker's delete remove the file with the group, so
a session given the name later inherits no member's consent. Machine-local, as the
answer is this machine's user's.

`.groups/control/<group>` at the sessions root lists, one name a line,
the members whose user gave group `<group>` control by typing
`!cs -group control <member> yes`. `no` and `/group remove` drop the line,
`/group add` starts a member with none, and `cs -rm <group>` and the
picker's delete remove the file with the group. A line counts only while the roster names the member.
Machine-local, as the answer is this machine's user's.

`.groups/consent-unattended/<group>` lists the members whose user typed
`!cs -group add <member> --consent yes --unattended yes`. The group may
send these members an unattended job, and `/job send` refuses one for a
member the file does not list. A `/group add` without `--unattended yes`
drops the line, and so does `/group remove`. Machine-local, as the answer
is this machine's user's.

`cs -rm <member>` and the picker's delete take a removed member's line out
of each of the three lists of every group, under that group's
`roster.lock`. A session given the name later then has no group's consent
or control. The roster keeps the name and shows the member as not
attached. cs names each list it cannot read, lock or rewrite, with the
line to delete from it by hand. `cs -rm <group>` and the picker's delete of
a group remove its three files and its `.groups/launch/<group>` folder.

`.groups/requests/<group>/` at the sessions root holds the journal of the
requests a sandboxed group's claude made. Removing the group leaves it.

`.groups/launch/<group>/` at the sessions root holds the launch settings
of group `<group>`'s claude, on a Mac where `sandbox-exec` runs.
`settings.json` holds the sandbox, the `Edit` deny rules and the fence
guard's group hooks it starts with. `launch` holds the fresh nonce it gets
as `CS_GROUP_LAUNCH`, and each of its requests must match it. Each start
writes both files whole. See [Groups and jobs](commands.md#groups-and-jobs).
Machine-local, as the settings name this machine's paths.

The one distinction that governs everything below is **shared vs machine-local**:

- **Shared** — committed to the session's git repo. When a session is cloned or
  synced to another machine (or shared with a co-developer), these travel with
  it. Append-heavy shared files use a git merge policy (see below) so concurrent
  writers don't conflict.
- **Machine-local** — everything under `.cs/local/`, which is gitignored. This is
  per-checkout state that must *not* sync: another machine has its own copy and
  merging them would be wrong.

## Markdown notes

- The sessions root contains Markdown notes for tools such as [Obsidian](https://obsidian.md).
- Session README frontmatter contains `status`, `created`, `tags`, and `aliases`. Conversation identifiers and activity belong to [machine-local files](#machine-local-files-cslocal-gitignored).
- The [SessionEnd hook](hooks.md#session-endsh-sessionend) regenerates the sessions root's `index.md` when a Claude Code conversation ends in a session under `~/.claude-sessions` or, with `CS_SESSIONS_ROOT` set, in any session. The end of a Codex conversation writes none.

## Shared files

| Path | Purpose | Merge |
|------|---------|-------|
| `.cs/README.md` | Session objective (captured from the first prompt) and outcome. Human-edited. An [encrypted session](#encrypted-sessions) keeps only the frontmatter here. | default |
| `.cs/summary.md` | Distilled session summary, written by `/wrap`. | default |
| `.cs/features/<task>/` | A retired feature's own `README.md` and `summary.md`, carried from its worktree by `/finish`: in a session whose `.gitignore` lists `.cs`, when the feature changed them; in one where git tracks `.cs`, when the feature left changes to them uncommitted. A later feature of the same name keeps what an earlier one left and takes the next free name (`README.2.md`, `summary.2.md`). | default |
| `.cs/timeline.jsonl` | Structured event log — `started`, `ended`, `checkpoint`, `rotated`, and `narrative_rotated` events as newline-delimited JSON. A base session also records `worktree-retired` (with the feature's `task`) when a feature worktree is retired, and `feature-integrated` (with `task`, the integrated `sha` and a `result`) when `/finish` integrates one. | `union` |
| `.cs/memory/MEMORY.md` | Index of Claude Code's native auto-memory (one line per fact). | `ours` |
| `.cs/memory/reference_memory_archive.md` | Pointer lines `/wrap`'s memory pass moved out of `MEMORY.md`, in its shape, under a fixed frontmatter; a `reference_` entry `MEMORY.md` points to. The entries stay in `.cs/memory/`. | `union` |
| `.cs/memory/<bucket>_*.md` | Native auto-memory fact files (user, feedback, project, reference). Written by the harness. Shared by every actor on the session, unlike the narratives below, so a `user`/`feedback` entry may describe someone other than the person present — write facts about a person keyed to that person, never as a claim about whoever is here. | default |
| `.cs/memory/narrative.<actor>.md` | Per-actor lab notebook. Each co-developer writes their own file, reads it in full on resume, and reads a teammate's file only from the line the resume digest names; append-only. | `union` |
| `.cs/narrative-archive/<actor>/<through-date>-<blob8>.md` | Sections `cs -narrative rotate` moved out of the live narrative, verbatim. Immutable once written; the name is derived from the content, so two machines archiving the same sections produce the same file. | default |
| `.cs/task-archive/<date>/<actor>/<list>/` | Completed native task rows moved out of Claude Code's task store (`~/.claude/tasks/<list>/`) by `cs -archive-tasks run`, which `/rotate` and `/wrap` drive once the session has agreed: `json/<id>.json` holds each row byte for byte, and `tasks.md` gains a readable snapshot of the whole list per run. One directory per actor (the slug narratives use), since every machine numbers its copy of a list from 1, and under it one per task list, named as Claude Code names the store (a feature's `base@task` list is `base-task`), since every list numbers from 1 too: a feature and its base on one machine never write the same paths, so `/finish` carries the feature's archive into the base beside the base's own. The highest-numbered row always stays in the store: Claude Code numbers a new task one past the larger of the highest id in the store and its `.highwatermark`, which it raises only when it deletes a row, resets the list, writes a row under a given id or skips an id, never when a row file leaves the store another way. A run copies every row before it removes any, so one that stops part way has moved nothing. A run later the same day finishes it without a second snapshot; a run on a later day starts over in that day's folder and leaves the earlier copies. An archived row is never overwritten, and the archive never keeps a copy of a row that is still live: such a copy refuses the run, naming the row and what to do. cs leaves a task store untouched and says why when it is a link, holds anything but `<id>.json` rows, `.lock` and `.highwatermark`, or holds a row Claude Code's own task schema rejects, and it writes nothing while a link anywhere under the archive leads out of the session. An [encrypted session](#encrypted-sessions) keeps the archive in `.cs/private/task-archive/` instead. | default |
| `.cs/checkpoints/` | Labelled state snapshots from `/checkpoint` (every narrative, the first 20 lines of `git status --porcelain` and the git HEAD; no file contents). | default |
| `.cs/archived` | Archive marker written by `cs -archive` (date + actor). Tracked so the archived state syncs; removed on open or `cs -unarchive`. | default |
| `.cs/handoffs/` | Lineage-stamped conversation handoffs written by the `rotate` skill (parent UUID, purpose, continuation plan). Each carries a `status:` field — `unconsumed` while pending, flipped to `consumed` by the SessionStart that rotates into it, to `discarded` by the resume prompt's `d` answer, or to `superseded` when a later rotation retires it. The `rotate` skill also prunes as it goes, deleting `consumed`, `discarded` and `superseded` files older than 30 days by `created:` unless they are among the 10 newest, have uncommitted changes or are not tracked by git — instructions the skill follows, not a cs command; nothing in cs itself deletes a handoff. Git history retains the removed files. An [encrypted session](#encrypted-sessions) keeps them in `.cs/private/handoffs/` instead. | default |
| `.cs/plans/` | Design plans and specs kept with the session. | default |
| `.cs/brief.md` | The brief a `cs -spawn --brief` (or the `feature` skill) handed this session, written at launch from the seed; the wake-up line sends the session to it first. Written once per spawn, replacing an earlier one. A feature's brief carries the six sections `cs -spawn` requires (Goal, Done when, Constraints, Context, Review, Report back). | default |
| `.cs/age-recipients/*.pub` | Public keys (`ssh-ed25519`, or a post-quantum `age1pq1...` key added directly) of the machines allowed to decrypt the session's synced secrets, and whose signed sync files an import takes. A machine encrypts only to the keys it pinned in `~/.cs-secrets/sessions/<session>/age-trusted`, outside the checkout (see [docs/secrets.md](secrets.md)). A classic `age1...` key here makes every export refuse. | default |
| `.cs/age-recipients/<name>.pq`, `<name>.pq.sig` | The post-quantum `age1pq1...` key of the machine whose ssh key `<name>.pub` holds, and that ssh key's signature over it. An export encrypts to an ssh recipient only through this key, and only when the signature verifies. The machine's own export writes both. | default |
| `.cs/secrets.<machine-id>.age` | Per-machine encrypted secret sync file ([age](https://github.com/FiloSottile/age); preferred). Each machine writes its own so exports never collide. | default |
| `.cs/secrets.<machine-id>.age.sig` | That machine's signature over its age sync file. An import takes an age file only when a key you pinned signed it. | default |
| `.cs/secrets.<machine-id>.enc` | Per-machine encrypted secret sync file (OpenSSL + password; legacy). | default |

`<machine-id>` is `${USER}@<short-hostname>` — the same id that names age
recipients. See [secrets.md](secrets.md) for the sync model.

`.cs/session.lock` is a PID-based lock written at the session root (not under
`local/`). It is ephemeral and machine-specific; it exists only while Claude
Code has the session open and is cleaned up on exit. Codex has a lock of its
own, `.cs/local/codex.lock`, so the two can have [one session open
together](commands.md#claude-code-and-codex-side-by-side). Everything said here
holds for both. cs keeps each a regular file: an open refuses a
link, a directory or anything else in its place, naming it, and cs's own exit never
follows or removes a link there. Claude Code's SessionEnd hook removes a link at
`.cs/session.lock` that leads to no running process. Opens take turns on `.cs/session.mutex.lock`,
an empty file, while they check and write either lock. They hold it through
flock(2), so the kernel releases it when its holder dies. The file stays on
disk, like the other `*.mutex.lock` files beside the files cs rewrites
(`.cs/local/state`, `.cs/local/vault-holders`, `.cs/local/lead-pid`,
`.cs/local/edits`, `.cs/local/codex-requests`, `.cs/local/config`,
`~/.config/cs/config`, `~/.claude/settings.json`), the one `cs -queue accept` takes
beside the queue and `.cs/local/stop-notices.mutex.lock`;
`cs -uninstall` removes the `settings.json` one. The `*.lock` rule in a
session's own `.gitignore` hides `session.lock` and `session.mutex.lock`. Adopted repository
subfolders hide the whole `.cs/` through Git's common `info/exclude` and
skip the following ignore and attribute edits. For ordinary projects, adoption and open skip an
entry missing from an existing `.gitignore` when Git already ignores the path,
for example through `.cs/` or `.git/info/exclude`. A later negation in that
file can expose `.cs/session.lock` or `.cs/session.mutex.lock`, so cs repeats
the affected lock rule at the end. When Git tracks that file (an adopted project's own
`.gitignore`, or one a cs session committed), the open prints one line naming the rules it added, which
are then an uncommitted change to commit with the next one. `cs -adopt` and
the migration of a flat-layout session commit nothing either: each prints one
line naming what it left for you to commit (of `.cs/`, `.gitignore` and
`.gitattributes`, and the root files the migration moved into `.cs/`, those
git shows as changed or untracked). `.cs/.narrative-reminder-cooldown` is a
similar gitignored transient at the `.cs/` root — the narrative reminder's
5-minute cooldown stamp, read only when the `Stop` input names no transcript
the hook can read.

`CLAUDE.local.md`, also at the session root, carries the cs session protocol:
it is machine-local and gitignored, and cs regenerates it on each machine. cs adds
nothing to a `CLAUDE.md`. It moves everything from the first `<!-- cs:` marker to the
end of that file into `CLAUDE.local.md`, takes out a `## Discovered Commands` section,
and names `/wrap` in place of `/summary` in a session protocol it wrote there. The
`cs:session-commits` section of `CLAUDE.local.md` says
that cs, its skills and its commands commit files under `.cs/` only in the
commit that creates a new session and the merge `/finish` makes to integrate
a feature, and the model commits them only when the user asks: `/rotate` leaves the handoff, its
supersedings and prunes and the task archive on disk, `/wrap` leaves the memory
entries, the summary and the task archive, and `cs -narrative rotate` leaves
the trimmed narrative and its archive chunk, all uncommitted. An open adds the
section to a session that lacks it; delete its text but keep the comment to
opt out. Its Secure Secrets Handling section gives the by-hand store path: a
fresh `mktemp` file outside the session directory, stored and deleted in one
Bash command that keeps the store's exit status. An open rewrites that section
to the current text when its words still match one of the wordings cs wrote
there before, compared without carriage returns, trailing spaces and tabs, or
blank lines, and writes it in CRLF when the file is CRLF throughout. A section
edited anywhere keeps its text; one that still passes a secret as
`--token "$(cs -secrets get ...)"` gets a warning naming the file, once for a
given text (`.cs/local/secrets-section-warned`).

## Autosave and crash recovery

Each Claude Code conversation saves a snapshot under
`refs/worktree/cs/session/<uuid>` after a Write or Edit, and each Codex
conversation after an `apply_patch`. A session in a
repository subfolder saves the working files under that folder. Everything
outside it stays at the recorded commit. Its checkpoint lists changes in
that folder only. If Git ignores the member folder, autosave still records
changes to tracked files there. If `git add` fails, the hook reports the
error and keeps the previous snapshot.

A session at the repository root leaves each nested session's folder at
its committed version, even when the member has staged changes. It also
leaves out changes under vault mounts and in-repository vault targets of
both the root session and its members. Before the first commit, the
snapshot starts empty. If cs cannot check the sessions directory or an
entry in it, it skips that root snapshot. A dangling link is harmless.
If an older installed shared library lacks the nested session check, the
root snapshot can include member edits. Recovery then requires per-file
review until the library is updated.
After a case-only rename, cs excludes the member under its disk, index
and committed spellings. Ambiguous spellings stop the root snapshot and
require per-file recovery. If Git cannot determine the base commit, cs
keeps the previous snapshot.

The snapshot commit records the base commit in `cs-base:` when one exists.
Each `cs-nested:` line names an excluded member folder and each
`cs-excluded:` line names a vault target. Paths use Git's escaped exclusion
patterns. The conventional `.cs/vault-mnt` mount is always excluded.

cs offers a Claude Code conversation only its own snapshot. It never offers
the snapshot of a Codex that crashed, whose reference stays for you to inspect
with git. A Claude Code conversation that starts or resumes deletes the
snapshots of other conversations older than 14 days.

On reopening, cs compares the saved paths with HEAD, or with an empty
tree before the first commit. A failed comparison keeps the snapshot for
inspection. The restore command checks the session's history again when
you run it. A peer's commit outside the session's scope leaves the restore
available. A commit that changed the session's own paths, a first commit
after an unborn snapshot, or a change in nested membership requires
per-file review. An offline vault alone does not count as a membership
change.

Restoring can overwrite current edits in the saved scope. It leaves files
deleted in the snapshot in place and lists those deletions separately.
The command checks out the exact commit you reviewed. If a file would
have to replace a directory or vice versa, cs asks you to restore per
file. When every change is a deletion, cs offers only discard.
Discarding removes the inspected snapshot reference without changing
working files.

## Machine-local files (`.cs/local/`, gitignored)

A sandboxed group keeps its request slot in `.cs/group-requests/`.
Git ignores this machine-local directory. Never commit it. The session
refuses to open if the slot is a symlink or Git tracks a file inside it.
Its `drafts/` folder holds the files the group's claude writes for its own
use, since the sandbox denies `.cs/local/`: the briefs of `/job`, `/feature`
and `/unattended`, and the two snapshots of `/wrap`'s memory pass.

An [encrypted session](#encrypted-sessions) keeps the content files among these
in `.cs/private/` instead.
Tools may keep files in `.cs/local`, where the open checks direct links and links inside cs's directories but skips deeper links in other folders.

Git must track no file in either directory. A new session's `.gitignore` lists
`.cs/local/` and `.cs/private/` (the directory; git still takes the link an encrypted
session keeps at `.cs/private`), but `git add -f` gets past that and a clone checks
the files out. For that reason `cs` refuses to open a session, `cs -adopt` refuses a project, and
`cs <base>@<task>` refuses a feature checkout while git tracks a file under
`.cs/local` or in the directory `.cs/private` resolves to. The error names the file
and the command that untracks it. The hooks cover a session that is already open:
see [How a hook finds its session](hooks.md#how-a-hook-finds-its-session-cs-resolvesh).
While git tracks a file there, none of the writers in the table below adds, changes or
removes anything, except the prompt hook's launch mark in `scope-prompt.trace`, the
`codex_session_id` line Codex's hook writes in `state`, the edit guard's claims in
`edits`, the removal of `codex.lock` when Codex closes, and the claim and cursor of a
mid-turn context notice (`ctx-notice.*`, `ctx-warned`, `rotate-nudged`).

| File | Purpose |
|------|---------|
| `session.log` | Human-readable audit trail: session lifecycle, tool failures, autosave notes, UUID rebinds, and what became of each [automatic `/clear`](hooks.md#cs-not-a-hook-script--a-claude-code-mod). Per-checkout by nature; the shared structured record is `timeline.jsonl`. |
| `state` | Session state bound to this checkout: `claude_session_id` (the conversation UUID to resume), `codex_session_id` (the Codex conversation the next [`cs <name> --codex`](commands.md#codex) offers to resume), `claude_session_color` (the `/color` palette entry), `last_resumed` (last resume date), `session_name` for adopted sessions only (their name lives in the sessions-root symlink, which a hook resolving the directory has no way to read; an ordinary session takes its name from its directory), and, for feature worktrees, `task_branch`, `cs_base` and `cs_mode` (`tracked` when the base repo tracks `.cs/`, `ignored` when it does not; it decides how the worktree's records reach the base when the feature is integrated and retired). With `tracked`, what the feature committed under `.cs/` lands through the integrate's merge, and the retire fuses what it left uncommitted there into the base's working tree, uncommitted, as the difference from the feature's last commit; with `ignored`, the retire fuses the whole of the feature's `.cs/`. An adopted subfolder records `git_bookkeeping: exclude` and cannot serve as a feature base. A worktree adopted with `cs -adopt --worktrees` records `git_bookkeeping: exclude` and `adopted: <date>`, and no `cs_mode`. Any other adopted session records `cs_mode` too, the mode its features take, and so does a flat-layout session in a git repo once the open moves it into `.cs/`. Neither `cs -adopt` nor that open commits anything, so each writes `ignored` when the project's own rules already ignore the `.cs/` directory, and `tracked` otherwise (you may commit `.cs/` later); a `cs_mode` already in the file stays. With `tracked`, cs refuses a feature while git tracks nothing under the base's `.cs/`, until you commit it or change the line to `cs_mode: ignored`, which keeps `.cs/` out of git and has each feature hide it through `.git/info/exclude`. Once git tracks `.cs/` a feature is `tracked` whatever the line says, and a base with no `cs_mode` (one cs created, or one adopted or moved into `.cs/` before cs wrote the line) has the mode inferred from whether git tracks `.cs/`. While git tracks nothing under `.cs/`, a `cs_mode` that is neither `tracked` nor `ignored` refuses a feature, naming the line to fix. Each machine binds its own conversation, so this must not sync. Writers take turns on `state.mutex.lock` beside it. `claude_session_id` is one slot, written only by the conversation `cs` launched — see [hooks.md](hooks.md) for how a teammate or walked-in claude is kept out of it. |
| `codex.lock` | The pid of the `cs <name> --codex` that has the session open, read by the same rule as `.cs/session.lock`. |
| `codex-conversation` | One line, `<pid in codex.lock> <conversation id>`: the conversation Codex is in, for `cs -msg --codex`. Codex's hook writes it at each prompt, and `cs` writes it before it resumes one. A line with another pid is from an earlier Codex and counts for nothing. |
| `codex-requests/<id>.json` | One file for each message `cs -msg --codex` sent that has no answer yet: the message's id and thread, the Codex conversation that holds it, the turn working on it, the pid of the `cs` that runs that turn's Codex, and whether Claude heard that Codex closed first. The answer removes it. |
| `seat-told.claude`, `seat-told.codex` | What each agent last heard about the other: `<conversation id> <pid, or 0 for nobody>`. |
| `edits` | The files each agent claimed before an edit, one line each: `claude` or `codex`, the file's blob in `HEAD` (`-` for none) and its absolute path, tab separated. The last line of a path names its owner. An open deletes the file when nobody has the other seat and git shows every path in it as committed. |
| `identity` | Overrides the actor name for shared memory/narrative attribution (precedence: `$CS_ACTOR` > `local/identity` > git `user.email` > git `user.name`). |
| `config` | This session's settings, `KEY=value` lines that outrank this machine's `~/.config/cs/config` here and that your environment outranks in turn. `cs <name> -config set`, `unset` and `reset` write it, taking turns on `config.mutex.lock` beside it. See [Settings file](configuration.md#settings-file). |
| `migrated` | The migration stamp, written when every write an open's migration made succeeded. Line 1: the cs version, the actor and `1` or `0` for an encrypted session, tab separated. Line 2: the files it checked that existed then. See [Migration](#migration). |
| `worktree-imports/<feature>/` | In a base, the record of the import roots cs copied into each of its features: `roots`, the directories its `.worktreeinclude` named whole, each ended by a NUL, and `files`, each file under them as the copy left it, as its inode and status time to the microsecond, a tab and its path, each ended by a NUL. The feature does not write it. Retirement and `cs -rm` read a file under a root as unchanged only when `files` holds it unchanged, compare the rest with the base, and delete the record with the worktree. See [Parallel worktrees](commands.md#parallel-worktrees). |
| `worktree-imports-not-offered` | In a base, the directories cs measured for the offer at a new feature and does not offer, one a line: a kind, the directory's path from the base and, for every kind but `hinted`, the path of what keeps it out, with a tab between them. The kinds are `hinted` (cs named the directory where nobody could answer), `start` (the commit a feature starts from does not hold that path as the base has it: a `.gitignore` above the directory, a name on the way to it that is no directory there, or the directory itself), `repository` (that `.git` of a nested repository lies in it), `link` (that link in it leads out of the base) and `unreadable` (`du` cannot read that directory in it). cs rewrites the file at a new feature when the lines change, and deletes it when no line remains. cs neither measures nor names the directory of a `hinted` line at a create without a terminal, and measures it and asks about it at the next create at a terminal, where a yes or a no removes the line, which stays removed when the create after a yes fails and cs takes its `.worktreeinclude` back, as cs asks again at the next one; any other line counts only while what it names still holds, and cs measures the directory again at the first new feature after it stops holding. Machine-local, as it describes this machine's checkout. See [Parallel worktrees](commands.md#parallel-worktrees). |
| `worktree-imports-declined` | In a base, the directories a person declined to clone into features when cs offered them at a new feature, one path from the base a line, added at each no. cs never offers one of them again; delete its line and cs asks about it again. Machine-local, as each machine's person answers for their own disk. See [Parallel worktrees](commands.md#parallel-worktrees). |
| `secrets-section-warned` | The `cksum` of the last Secure Secrets Handling section an open warned about: one you edited that still passes a secret as `--token "$(cs -secrets get ...)"`. The open warns again only when that section reads differently. Written by the migration's secrets phase, which creates a missing `.cs/local` and says so in one line when it cannot write the file. |
| `attention` | Status-line attention marker — raised by the `Stop` hook when Claude finishes, cleared on the next prompt. |
| `remote.pid` | The pid of the `claude remote-control` server `cs <name> --remote` runs for this session. `cs` writes its own pid here and then becomes the server, so the session lock names the same pid; a background process `cs` starts first removes this file and releases the lock once the server exits. `cs -live`, `cs -doctor`, `cs -rm`, the session manager and the hooks count the session as served only while this pid runs `remote-control --name <name>`. While it does, `cs -rm` and the picker's delete refuse the session even with `--force` or `[F]`, the end of the lead conversation the server started leaves `.cs/session.lock` to the server, and that lead sets no tmux or tab title. `cs -doctor` removes with a warning a file whose pid no longer does: one that background process never got to, as after a restart, where the pid may belong to another program by now. While the server runs, `cs` refuses every other open of the session but a `--codex` one. Stop the server with Ctrl-C or by closing its window, never with SIGKILL: the session it started keeps running then. |
| `lead-pid` | The lead's claim on its launch: `<launch pid> <claude pid> <conversation id>`, written by the SessionStart hook of the claude `cs` launched, on every source. The hooks read it to tell that claude from a `claude -p` or a mod process it started when the two pids differ (the resume arm, a `CLAUDE_CODE_BIN` that forks claude). Every launch of Claude Code removes it before claude starts; a `--codex` launch leaves it. The lead's SessionEnd, other than at a `/clear` or `/resume`, marks it ended (`<launch pid> <claude pid> <conversation id> ended`) and leaves it, so a claude that another SessionEnd hook starts stays a guest, while the lead still runs and after it exits. Claimers take turns on `lead-pid.mutex.lock` beside it. See [hooks.md](hooks.md#how-a-hook-finds-its-session-cs-resolvesh). |
| `presence` | This session's advertised status (`cs -status`): a single line read by `cs -live`. Falls back to the README objective when unset. |
| `pending-handoff` | Basename of the `.cs/handoffs/` file to rotate into. Armed by the `rotate` skill through `cs -mark handoff` (for `/clear`), or at the resume prompt by `r` and, at critical context when the recorded conversation wrote the handoff and `-finish` armed no merge, by Enter or any key the prompt does not offer. Consumed and cleared by the next SessionStart whose source is `startup` or `clear` (cleared only once the handoff's `status:` flip is written; a flip the store refuses keeps the marker armed, and the next such SessionStart retries it); left armed on any other source; disarmed by every other resume-prompt answer and by `cs <name> --resume`; left untouched by Escape, which cancels the launch. |
| `narrative-cursor.<session_id>` | One per conversation, one line `<offset> <epoch>`: how far into the conversation's transcript `stop-notices.sh` has counted work for the narrative reminder, and when it set that. Written under `stop-notices.mutex.lock` after a reminder and whenever the actor's narrative was written since the epoch. |
| `rotate-nudge.<token>.json` | One local record for each rotation suggestion `stop-notices.sh` makes, with a separate token for the repeat. Stores the conversation ID, token count, effective mark in tokens, notice epoch, transcript path, device and inode, and byte offset through the last complete line at Stop. The skill uses it to check the suggestion before writing a handoff. |
| `rotate-nudged` | Conversation UUIDs `stop-notices.sh` has nudged to rotate, one per line, written under `stop-notices.mutex.lock` after the notice is printed; a `<uuid> again` line records the one repeat the hook sends when the transcript does not record the first, written before the repeat is printed. Keeps the rotation nudge to at most twice per conversation. `session-history-mirror.sh` adds the UUID for a notice it gives mid-turn, before the notice prints and without that lock. |
| `cs.heartbeat` | UTC timestamp of the cs mod's last load in this session (a launch or a reload, not a `/clear`). `cs -doctor` reports the mod from this file, never from the plugin directory being present. |
| `cs-update.heartbeat` | UTC timestamp of the cs-update mod's last load in this session, written by the mod's `session.start` when Claude Code loads it. `cs -doctor` reads it the same way it reads `cs.heartbeat`, never the plugin directory being present. |
| `cs-update.done` | Version plus `running`, the press time and the installed-version stamp (`~/.claude/hooks/cs/.version`) the press read while the pane's `cs -update` runs, version and outcome line once it finished (also written by a reloaded module that finds the stamp changed since the press), written by the mod at the press and on a clean exit, and emptied by a failed run. Read back by the reloaded module (from the pane's own render, `/cs-update`, the next `session.start`, once a second while it says `running`, or a press on an idle pane): installing the update rewrites the mod's own deployed file, Claude Code reloads it mid-conversation, and the reload drops the module state the pane was drawing from. Cleared (written empty) by the first of those reads that finds nothing pending for that version, or a `running` older than the update's ten-minute timeout. |
| `cs.forced` | The ID of the conversation the mod scheduled for forced rotation. The mod writes it before running `/rotate` so a failure does not trigger a retry every turn. A queue drain writes it too, for the conversation it asks to rotate, in an encrypted session as well, and removes one naming that conversation when the rotation ends without a `/clear`. `cs -archive-tasks plan` prints `forced: yes` while it names the conversation `state` names, and the rotate skill then skips the task-archive question. |
| `cs.pressed` | The conversation whose cs-mod rotate button was pressed, written just before the press runs `/rotate` and emptied at the end of the main loop's next turn, or at once when the engine refuses the run. `cs -archive-tasks plan` prints `forced: yes` while it names the conversation `state` names, as it does for `cs.forced`, so the one-key rotation skips the task-archive question and a `/rotate` typed later in the conversation asks. |
| `task-archive` | The session's answer to the task-archive question `/rotate` and `/wrap` ask once: `yes` or `no`, written by `cs -archive-tasks answer`. `cs -archive-tasks run` moves nothing without `yes`. |
| `wrapped` | The conversation a `/wrap` finished in (its `CLAUDE_CODE_SESSION_ID`), written by its last pass through `cs -mark wrapped`; the cs mod hides the wrap key under the prompt while it names the conversation, and the next prompt empties it. |
| `disabled` | Opts the directory out of cs's hooks entirely. Present, the hooks decline as if it were not a session, whichever front end opened it. Before hooks resolved a session from the directory, a `claude` started outside `cs` in a session folder was inert; this restores that on request instead of by accident. |
| `pre-open` | An executable `cs <name>` runs before it opens an existing session, unless the other agent already has it open, and never for a feature. It runs from the session directory on your terminal, so it can prompt (mounting the encrypted volume that `.cs/memory` and `.cs/plans` link into, for example). `cs` runs it with `CS_LIVE_LOCK_PID` set to the pid in `.cs/session.lock`, or else in `.cs/local/codex.lock`, when that pid is a running process (the lock's text, surrounding whitespace removed, is a decimal number from 1 to 2147483647 that names a running process), and to an empty value otherwise. The open has not taken the lock yet, so the pid is the conversation already running in the session, if any. A pre-open that needs to know whether the session is running reads this variable rather than the lock; run by hand, it runs with the variable unset. A non-zero exit aborts the open, and `cs` refuses a file that is not executable rather than skipping it. It lives here because this directory is never committed, so a cloned session cannot make `cs` run code: `cs` refuses to open when git tracks anything under `.cs/local`, and when `.cs` or `.cs/local` is a symlink, since git tracks a link as one path and a link to a tracked folder would hide its files from that check. A session copied by a file sync (rsync, iCloud, Dropbox) carries it along, and `cs` runs it. Afterwards, if `.cs/memory`, `.cs/plans`, `.cs/claude-config` or `.cs/private` is still a symlink to something missing, `cs` refuses to open the session and names the link, instead of creating plaintext directories in their place. |
| `vault` | The path of the container `cs -encrypt` built, written only by `cs -encrypt`. The SessionEnd hook unmounts the vault only when this file exists. |
| `unattended-brief.XXXXXX` | The brief `/unattended` drafts, made with `mktemp` run from inside this folder, so a second `/unattended` in the session gets a file of its own. The skill passes it to `cs -spawn --unattended`, which copies it into the seed, and removes it once the spawn's counts match, or when it stops on a refusal, a "do not spawn" or your denial of Claude Code's prompt on `cs -spawn`; a count that differs keeps it. A conversation that ends before then leaves it, for you to remove. It stays here in an encrypted session too, where `cs -spawn --unattended` refuses to start a run, and the skill removes it at that refusal. |
| `feature-brief.XXXXXX` | The brief `/feature` drafts, made with `mktemp` run from inside this folder, so a second `/feature` in the session gets a file of its own. The skill passes it to `cs -spawn --brief`, which copies it into place, and removes it after the spawn, or when it stops on a refusal or your denial of Claude Code's prompt on `cs -spawn`; a refusal for a missing section keeps it for the next try. A conversation that ends before then leaves it, for you to remove. |
| `vault-holders` | Process ids of every `cs` run that mounted or joined this session's vault. The volume unmounts only when none of them and no session lock is alive. A `cs` that adds or drops its line takes turns with the others through `vault-holders.mutex.lock`. |
| `vault-waiter.pid` | The background waiter the SessionEnd hook leaves to unmount the vault once the lead conversation's Claude Code exits. An open that finds the vault mounted with nothing alive behind it stops this waiter first. |
| `vault-detach.pid` | The `diskutil eject` that waiter started, so a reopen can stop an unmount in flight. |
| `unattended/notes/` | What an unattended run's model writes: `decisions.md` (one `## D<n>` entry per judgment call, with where the run made it), `parked.md`, `report.md`, and `deliver/<id>.md` (the page of an `analysis` or `options` item; an `options` page can be `deliver/<id>.html`). `/finish` and `cs -rm` keep them in the base before they remove the worktree (`unattended/<task>/`); the picker's delete refuses the feature instead. The open that takes an unattended seed makes the folder; the run's other files sit in `.unattended/<name>/` at the sessions root, described above. |
| `unattended/<task>/` | In a base session: what `/finish` or `cs -rm <base>@<task>` kept of an unattended run of `<base>@<task>` before removing the worktree and the run folder: `notes/` as the run left it, `facts.md` and `brief.md`. A later run of the same task gets `<task>@2/`, then `<task>@3/`, so none of them writes over a kept copy, and none copies a link. `/job close` reads `facts.md` here for a group's unattended job whose run folder is gone. The folder goes with the base session (`cs -rm <base>`). |
| `group/` | In a group session: `members`, the roster, one member session a line, written by `/group add` and `/group remove` under `roster.lock` beside it. Where the group's claude starts without the sandbox (off macOS, or on a Mac where `sandbox-exec` does not run), the folder also holds `deny.json`, the settings each start of the group writes whole and gives its claude with `--settings`. They are `Edit` deny rules only, as Claude Code matches no `Write` or `NotebookEdit` rule, under each attached member's `.cs` in four letter cases (`.cs`, `.cS`, `.Cs`, `.CS`), each rule rooted at `/` (`//<member folder>/.cs/**`), on the member's physical folder and, when it differs, on `<sessions root>/<member>` as the sessions root spells it. On a Mac where `sandbox-exec` runs, the group's launch settings in `.groups/launch/<group>/` at the sessions root take its place, described above. Machine-local, as a member name means a session under this machine's sessions root. See [Groups and jobs](commands.md#groups-and-jobs). |
| `job/requests/` | In a member session, the requests of a fenced job's worker, which cs runs outside the sandbox. Each fenced start makes the folder. |
| `jobs/<id>/` | In a group session, one folder per job: `job` (member, mode, whether the group's claude does it itself, whether it has a fence, an unattended job's route and task, the write set, its creation time; `job-new` creates it with `set -C`, and the job exists from then), `brief.md` (the brief, verbatim), `sent` (one line per send: when, the route, the spawn token or the mail id; appended; an unattended job has one line, whose third field is the commit the run starts from), `outcome` (written once, by `/job close`: the outcome, its reasons, the job's commits and who shared the checkout) and `outcome.dirty` (paths that changed while the job ran and were neither committed nor left, NUL-ended). cs derives the job's state from these and the checkout's claim, and stores none. Machine-local, as the claim each job takes lives in this machine's sessions root. |
| `queue/` | The walk-away task queue (`cs -queue`): one file per task, staged in `queue.tmp/` and renamed into place so the drain never reads a torn entry. The drain hands out the lexically first file and records its name in `queue.current`. When that task's turn ends, the drain pops the file `queue.current` names by moving it aside, so a second drain that races it loses the rename. |
| `queue.state` | Drain state machine for the queue: `idle`, `armed`, or `draining`. [Queue states and transitions](#queue-states-and-transitions) lists what writes and reads it. |
| `queue.mode` | How a started run hands over its tasks: `subagents` or `workflow`; absent runs them in the conversation. Written by `cs -queue start` with a mode. Removed by `cs -queue start` without one, by `cs -queue clear`, and by the drain when the run finishes. A run that parks for any reason, or loses its pop, keeps it until the next `cs -queue start` or `cs -queue clear`. The open of a `cs -spawn`ed session arms the queue without touching this file, so that run hands over its tasks in whatever mode the file still holds. |
| `queue.done` | Log of completed queued tasks, appended as each is drained. |
| `queue.current` | Name of the queue file the drain last handed out. Only that task is logged done when its turn ends, and a draining queue with no such record parks instead of guessing. Removed when the run finishes, parks, or the queue is cleared. |
| `queue.failed` | A task the agent reported as not completed (`cs-task-failed`), kept until the drain parks on it. The report otherwise lives only in one Stop's message, so a Stop that cannot record `idle` would lose it. The file goes when a breaker trip or a failure report parks the run, when an armed queue starts draining and on `cs -queue clear`. A run that parks because `queue.current` holds no usable record keeps it until the queue next starts draining. |
| `queue.accepted` | Message ids of task-kind mail already moved into the queue by `cs -queue accept`, one per line. The receipt lands before the queue file, which is named `<epoch>-accept-<id>`, and accepts run under `queue.accept.mutex.lock`, so a repeated or racing accept refuses, and a retry after a kill between the two writes refuses too (the error says to `cs -queue add` the task by hand) rather than replay a task the drain may already have run. |
| `notifications.jsonl` | Per-machine queue inbox — drain lifecycle events (`drain_started`, `task_done`, `breaker_tripped`, `drain_finished`) and an unattended run's (`unattended_item_parked`, `unattended_verified`, `unattended_finished`, `unattended_approved`, `unattended_denied`, `unattended_verdict`, `unattended_verdict_skipped`), read by `cs -queue log` and the surface-once digest. |
| `notifications.seen` | Cursor for that digest, so unseen inbox entries surface at most once. |
| `finish-progress.json` | The progress of the last `/finish` run, one JSON object that `cs <base> -integrate-feature` and `-retire-feature` replace whole at each step: `id` (one per run), `pid` (the cs process), `task`, `sha` (the captured commit), `step` and `ts` (epoch seconds of the write). `step` runs `started`, `merging`, `gate` (only for a real gate, not `-- true` or a `--ci-green` skip; it adds `gate_started`, kept on later steps), `fast-forward`, then ends at an outcome: `landed` (with `result`, the commit the base landed on), `refused` (with `reason`, the first line of the error) or `retired`. The cs mod reads it to toast `/finish`'s start and outcome and to draw the gate band. A step whose `pid` no longer runs belongs to a run a signal ended, and the mod treats it as over. `cs -doctor` names such a record while its `step` is no outcome, with the `/finish` to run again, or, when the feature's worktree is gone and no `/finish` can run, the `cs/<task>` branch to delete, and deletes nothing. Advisory: a write that fails costs one warning on stderr and nothing else. |
| `conversation-index/` | The [`session-history`](../skills/session-history/SKILL.md) skill's text index of the session's conversations: for each transcript in the session's transcript folder (`~/.claude/projects/<encoded path>/`, or the folder under `CLAUDE_CONFIG_DIR` or `.cs/claude-config`), headless runs included, `<key>~<id>.txt` holds what the person typed (a prompt, or the text beside a pasted image) and Claude's text replies, one `<timestamp> user\|assistant: <text>` line per message (`-` for a message without a time) with newlines and other control characters made spaces. It never holds a tool call, tool output or attachment, nor what Claude Code or another program records as the user's: task notifications, slash-command and bash-mode text, local command output, messages from teammates and other sessions, system reminders, interruption notices, compaction summaries and lines marked `isMeta`. `<key>` is the time of the conversation's last dated message as 17 digits (the transcript's modification time when no message has one), so the names sort newest conversation first. `manifest` records, per conversation, the bytes of its transcript indexed, the transcript's modification time, the key and the size of its index file. A refresh killed partway through a conversation leaves two index files for it, or one whose size the manifest does not hold; the next refresh indexes that conversation again from its transcript. The Stop hook (stop-notices.sh) and each manual search bring the index up to date: only the transcripts whose size or modification time changed, each read from where its index stopped (whole when the transcript shrank). In a macOS group session and in a fenced job the sandbox denies writes here, so a manual search only reads the index and keeps its work folder, `cs-session-history.*`, in `$TMPDIR` while it runs; one that a killed search left there goes with the first search a day later. `.lock` and `.work.*` exist while one runs, and `.lock.break` while one breaks a lock whose holder has not touched it for three minutes. Claude Code deletes a transcript after `cleanupPeriodDays`; its index file stays, so the index keeps the conversation's words, and nothing in cs deletes them. `cs -session-history-dirs` and the Stop hook create the folder. |
| `.advisor-nudge-cooldown` | The narrative reminder's cooldown stamp for its council-advisor nudge: at most one nudge per 30 minutes. |
| `memory-index.snapshot` | Copy of `.cs/memory/MEMORY.md` that `/wrap`'s memory pass takes before it edits the index; `memory-index-guard.sh check` compares against it and `restore` copies it back. Overwritten by the next sweep. A sandboxed group keeps it in `.cs/group-requests/drafts/`. |
| `memory-archive.snapshot` | Copy of `.cs/memory/reference_memory_archive.md` taken beside `memory-index.snapshot` (empty when there is no archive yet); `check` compares against it, so it names a pointer dropped from both files. `restore` leaves the archive alone. Overwritten by the next sweep. A sandboxed group keeps it in `.cs/group-requests/drafts/`. |
| `ctx-warned` | Conversation UUIDs already given the context heads-up (the tier below the rotation nudge), one per line, written under `stop-notices.mutex.lock` after the notice is printed; a `<uuid> again` line records the one repeat sent when the transcript does not record the first, written before the repeat is printed. `session-history-mirror.sh` adds the UUID for a mid-turn heads-up as it does in `rotate-nudged`. |
| `stop-verdict` | stop-blocks.sh's verdict for the lead's latest `Stop`, one line `<key> <word> <epoch>`, overwritten per `Stop`: the key is `cs_stop_key`'s, the `cksum` of the Stop input and after a dot the byte size of the transcript it names (the `cksum` alone when none can be read), the word `pending` while the hook runs and `approve` or `block` at its exit. stop-notices.sh reads it and prints nothing beside a block. |
| `stop-questions` | With `CS_STOP_QUESTIONS=1`: one line for each Stop that `stop-blocks.sh` blocked to ask for AskUserQuestion, tab separated: the conversation id, the SHA-256 of the message, and `1` while the pause after that block is still owed, else `0`. It keeps the last 32. |
| `stop-notices.mutex.lock` | The lock stop-notices.sh takes around its context cursors and its two cooldown stamps, held across the print, so two overlapping runs send one notice; waited for only inside the hook's 8 s budget. Never removed. |
| `context-date/` | One file per conversation, named by its id, holding the `YYYY-MM-DD` that conversation was last told; written at session start and advanced by `scope-prompt` when it emits the date note. Per conversation because a lead and a tmux teammate share this directory and each hears the date on its own. |
| `scope-prompt.trace` | One line per stage of each `scope-prompt` run, appended as that stage finishes — so a run its timeout killed still names the stage it hung on, a `launch` line written before the hook loads its library (a run killed that early leaves only this line), plus a `budget=<N>` line naming the budget the run settled on. A run that spent `CS_SCOPE_BUDGET_MS` before the search of past conversations skips the search and still exits normally. Opt out with `CS_SCOPE_TRACE_DISABLE=1`. |
| `rewrite.trace` | A `start` line for each `ctrl+g` invocation, then one line per step it reaches, the last naming the path it took. The rewriter shim draws onto a screen that is torn down and leaves the buffer unchanged on every one of its several do-nothing paths, so without this a rewrite that declined is indistinguishable from one that was never asked for. |
| `watermark` | Per-actor high-water mark for the "shared memory/narrative activity since you were last here" digest injected on resume. |
| `ctx-notice.heads-up.<conversation id>` and `ctx-notice.rotate.<conversation id>` | The first hook to claim the notice writes `mid-turn` or `stop`. Each conversation has one claim for the heads-up and one for both `rotate` and `forced`. Stop skips the retry after a mid-turn notice. The lead's Stop removes claims for other conversations. |
| `rotate-start` | Before writing the handoff, the rotate skill runs `handoff-cost.sh start`. It clears any prior reading and writes the conversation ID and starting token count from `context-marks`. When the skill arms the handoff, `handoff-cost.sh arm` measures token growth in the same conversation and removes the file on exit, even if it skips the measurement. A sandboxed group keeps no such file and records no cost. |
| `context-marks` | The status line records the verdict, current token count, heads-up, rotate and forced marks in tokens, window size and conversation ID on the first line. The second line holds samples for estimating growth. Stop, the cs mod and the resume prompt use the verdict only for the matching conversation. |
| `context-pct` | Latest context-window percentage of the launched conversation, stamped by the status line (a tmux teammate sharing the directory only touches the file, so its reading never replaces the lead's). The narrative reminder and queue context breaker read the percentage. The launch card shows it and uses 40% and 60% for resume warnings without a matching verdict. The drain falls back to 80% for rotation. cs-tui uses its mtime as the liveness heartbeat for conversations opened outside cs. A `<file>.at` beside it holds `epoch value` of the last write, so an unchanged reading is rewritten once a minute rather than every render. A teammate's touch keeps its own cadence record in `context-pct.heartbeat.at`, so neither side reads the other's write as a change. |
| `limits` | Latest 5-hour/weekly rate-limit readings, stamped by the status line; read by `cs -usage` window anchoring and the queue's rate-limit breaker. A `<file>.at` beside it holds `epoch value` of the last write, so an unchanged reading is rewritten once a minute rather than every render. |
| `statusline-width` | `<conversation id> <cells> <pid>`: how wide the line the status line last printed is and the Claude Code that drew it, for the launched conversation alone (a tmux teammate sharing the directory writes none); `<conversation id> - <pid> <pid>`, with no width, while two Claude Codes draw the conversation in two terminals. The cs mod reads it to place its keys under the prompt: at the right of the permission notice where its own status line leaves them room, otherwise in the notice's text or on the band above the prompt, and there too when the record names another conversation or another Claude Code or is absent. Written only when it changes, by a move into place; removed by the recorded Claude Code's own status line when it prints no line (turned off, unreadable stdin, no segment) or one whose width it cannot count (a character outside ASCII that is not one of its own glyphs); never touched while git tracks the session's control files. |
| `failures` | Per-task tool-failure counter written by `tool-failure-logger.sh`; feeds the queue's failures circuit breaker. The drain resets it (removes the file, which reads as zero) when an armed queue starts draining, at each drain advance, when a rotating conversation's Stop first passes on its armed handoff, when it gives up a rotation or hands its task back, when a breaker trip or a failure report parks the run, and when the run finishes. A park for want of a `queue.current` record, a lost pop and `cs -queue clear` leave it. |
| `mail/` | Cross-session mailbox, one JSON document per message: senders (`cs -msg`) write to the recipient's `tmp/` and rename into `new/` (atomic — a message is either entirely present or absent); `cs -msg` prints `new/*.json` and moves them to `cur/`; run in the session's Codex, it leaves them in `new/` for Claude. Unread is simply the count of `new/*.json`, the same basis for the prompt hook's digest, the status line, and the TUI. Filenames are `<zero-padded epoch>-<id>.json` — not a monotonic clock; nothing may treat name order as arrival order. `corrupt.jsonl` holds any legacy inbox lines that failed to parse during migration. (A legacy `inbox.jsonl` plus its `seen` cursor is converted on the next session open.) `out/` holds this session's own sent copies, so a thread can be re-read from either end. `woke` lists the filenames both mail wakes have already discharged, meaning announced by a wake. Discharged means announced, never read: the message stays in `new/` until `cs -msg` prints it, so a spent announcement costs a wake and never a message. Anything that runs the hook against a live session's mailbox, a hand-run preview included, announces whatever it finds and leaves that mail silent but intact. The list is written tmp-then-rename under a per-process name because both wakes write it and the idle one overlaps itself. `wakes` counts wakes since the last user prompt, which clears it; `CS_MAIL_WAKE_MAX` (default 5) caps it. The directory is created at session start so Claude Code's file watcher has something to arm on: a watch given a path missing two levels never fires again for that process's lifetime. |
| `rotation-kick/` | Arms the `/clear` auto-start. session-start.sh creates it (a watch given a missing path never fires again for that process's lifetime), hands it over as `watchPaths`, and leaves a detached child to write `rotation.kick` into it once Claude Code's watch is up; that `FileChanged` wakes the session into the handoff's next step. `delivered` marks the kick spent, so the unlink that cleanup fires cannot wake the session on its own tail. Cleared at the start of each rotation, since a stale marker would make the new kick look already spent. |
| `rotation` | The drain writes this file when it starts a rotation, in `.cs/private/` for encrypted sessions. Its four lines hold the conversation the drain asked to rotate, the deadline nonce, the number of its Stops that found no armed handoff, and the handoff name the last passing Stop found armed. Lines 2 and 4 stay empty until a Stop passes on an armed handoff. If SessionStart consumes a handoff while lines 4 and 5 are empty, it appends `consumed <handoff>` on line 5. At another conversation's Stop the drain removes the file. It counts the task as worked only if the handoff named on line 4 (or by the receipt when line 4 is empty) records that conversation as its consumer. Otherwise it hands the task back. The drain also removes the file when it gives up the rotation, at the deadline, when an armed queue starts draining and when the run finishes. `cs -queue clear` removes it too. |
| `rotation-declined` | Encrypted sessions keep this in `.cs/private/`. Conversation ids, one per line, that the drain no longer asks to rotate: a rotation given up or past its deadline. For these the context breaker applies. The drain removes it when an armed queue starts draining and when the run finishes; `cs -queue clear` removes it too. |
| `wake/` | Encrypted sessions keep this in `.cs/private/`. Holds `rotation-<nonce>`, the empty file a rotation's timer creates after `CS_ROTATE_DEADLINE` seconds. In an unattended run it also holds `checks-<nonce>`, which a verify round's check run writes as it ends; `checks-<nonce>-late`, which the round's timer writes when the check run writes nothing in time; and `stop-<nonce>`, which the timer a Stop of the run arms writes 45 seconds on when that Stop did not finish. session-start.sh and the `CwdChanged` answer create the folder and hand it over as `watchPaths`, in the launched conversation only; stop-blocks.sh removes each wake file as it handles it. It routes events by the filename and its immediate parent, so a sessions root containing `wake/rotation-` cannot divert mail. |
| `stop-wake` | Encrypted sessions keep this in `.cs/private/`. The wake of an unattended run's Stop that has not finished: its timer's process, its nonce and the wakes delivered in a row, one past the limit once the Stop hook gives the run up. It sits here rather than in the run folder, so a Stop that cannot write the run folder still leaves it. |
| `retire-staged/<task>` | In a base: a retire `/finish` recorded while the feature's conversation still held its worktree (`sha:` the captured commit, `force:` 0 or 1). The base's Stop hook starts the entry detached once neither lock of that worktree (`session.lock`, `codex.lock`) names a live process, keeps the run's pid in `retire-runs/<task>.run`, its output in `retire-runs/<task>.out` and cs's exit status in `retire-runs/<task>.rc`, and drops the stage and the records when it reports the outcome (the entry leaves the stage in place under `--staged` for that reason); the SessionEnd of the feature's Claude mails the base so an idle lead wakes to it, and when its Codex closes last the retire waits for the end of the base's next turn. |
| `spawned-by` | Spawner session name for a `cs -spawn`ed worker; deleted after the drain-finished notify (one-shot). A brief-only spawn writes it with no queue to drain, so it stays until a later queue in that session drains, and that drain reports to the spawner. |
| `inherited-topics/` | In a feature whose `cs_mode` is `ignored`: one file per memory topic the feature copied from its base, named like the topic and holding the copy's `<checksum> <bytes>`. `/finish` reads it to tell a topic the base deleted from one the feature wrote, and stops when it cannot read a file here. |
| `inherited/` | In the same features: one file per other record the feature took from its base (the README cs wrote, and the plans and the summary it copied), at `inherited/<path>` and holding the copy's `<checksum> <bytes>`. `/finish` reads it to tell a copy the feature edited from one it left alone. |

### Rotation cache

Sessions on the same machine share handoff measurements by context window size.

| File | Contents |
| --- | --- |
| `~/.cache/cs/rotation/<window>` | Line 1 holds the handoff cost estimate `H` in tokens. Up to 20 lines follow in chronological order, each with `h <tokens>`. The `arm` command records only positive growth. With fewer than five samples, it uses 40,000 tokens. Otherwise it uses the lower 90th percentile and keeps the estimate at or above 20,000 tokens. |
| `~/.cache/cs/rotation/last-window` | The last window size the cs status line calculated. When the conversation has no matching marks line, Stop uses this window and its handoff estimate to calculate marks from the transcript. |

### Queue states and transitions

The queue files and `failures` live in the session's cs-files directory: `.cs/private/` in an encrypted session, `.cs/local/` otherwise. `spawned-by`, `context-pct`, `context-marks`, `limits` and `statusline-width` are always in `.cs/local/`. An absent `queue.state` reads as `idle`.

The `Stop` rows run only on the lead's `Stop`, and only while `queue/` holds at least one task. A teammate's `Stop`, or a `Stop` on an empty queue, writes nothing and leaves `queue.state` unchanged, `armed` included. While an unattended run is going (its `state` reads `running` or `verifying`), the run's own `Stop` answers instead, on an empty queue too; of these rows only the `armed` one applies, after the run's five-hour check. A `Stop` on an `idle` queue that holds tasks also writes nothing. Each pop moves the task that `queue.current` names to `queue.popping.<pid>`, reads it, and removes it. Encryption moves any such files left by an interrupted Stop into `.cs/private/`.

| Trigger | Writer | State | Writes | Removes | Answer |
|---------|--------|-------|--------|---------|--------|
| `cs -queue start`, with or without `subagents` or `workflow`. The cs mod's band runs the same command when you press Start (`offerToStart` in `mods/cs/hooks/register.tsx`). | `lib/55-queue.sh:_queue_start` | any to `armed`, except `draining` while `session.lock` names a running process (`cs_seat_pid`): then it exits 1 and writes nothing. | `queue.mode` when you give a mode, then `queue.state`. | `queue.mode` when you give no mode. | The refusal names the pid, says the next `Stop` hands out the next task by itself, and that `cs -queue clear` is the stop, which removes the queued tasks with it. |
| The open of a `cs -spawn`ed session whose seed holds tasks. | `lib/75-launch.sh:launch_claude_code`, through `_queue_set_state` | any to `armed` | `spawned-by` when the seed names a spawner, one file per task in `queue/`, then `queue.state`. | Nothing. `queue.mode` keeps whatever it held. | |
| `cs -queue clear`. | `lib/55-queue.sh:_queue_clear` | any to absent | Nothing. | `queue/`, `queue.tmp/`, `queue.state`, `queue.mode`, `queue.failed`, `queue.current`, `rotation` and `rotation-declined`. With a rotation in progress, also both `pending-handoff` markers and a `cs.forced` naming its conversation. `queue.done`, `failures` and `spawned-by` stay. | |
| The lead's `Stop` while `armed`. | `hooks/stop-blocks.sh`, the armed branch (`_qcurrent_write`, `_qstate_write`) | `armed` to `draining` | `queue.current` (the first task's file name), then `queue.state`, then a `drain_started` line in `notifications.jsonl`. | `failures`, `queue.failed`, `rotation` and `rotation-declined`; over a rotation under way, also both `pending-handoff` markers and a `cs.forced` naming its conversation. | Blocks with the first task. |
| The lead's `Stop` while `draining`, when `queue.current` is missing or empty, or names `.`, `..` or a path with a `/`. | `hooks/stop-blocks.sh`, the draining branch (`_qstate_write`) | `draining` to `idle` | `queue.state`. | `queue.current`. `queue.mode`, `queue.failed`, `failures` and `spawned-by` stay. | Approves with a `systemMessage`. Logs nothing done, adds no inbox line and sends the spawner no mail. |
| The lead's `Stop` while `draining`, when `failures` is at or above `CS_QUEUE_MAX_FAILURES`, the final message carries a `cs-task-failed` line, or `queue.failed` exists. A failure report wins over every other breaker. | `hooks/stop-blocks.sh`, the draining branch (`_qstate_write`, then `_qpark`) | `draining` to `idle` | `queue.failed` when the final message carries the line, then `queue.state`, then a `breaker_tripped` line. | `failures`, `queue.failed` and `queue.current`. The task stays first in `queue/`. `queue.mode` and `spawned-by` stay. | Blocks with the debrief and mails the spawner. |
| The lead's `Stop` while `draining`, with no failure or failure report, while a background agent, workflow or cloud session runs or is pending. | `hooks/stop-blocks.sh`, the draining branch (`_qbg_pause`) | stays `draining` | Nothing. | Nothing. | Approves with a `systemMessage` that says how many are running. |
| The lead's `Stop` while `draining`, when `context-pct` is at or above `CS_QUEUE_MAX_CTX` and the run does not rotate (the next row), or the five-hour reading in `limits` is at or above `CS_QUEUE_MAX_5H`, and tasks remain after the pop. | `hooks/stop-blocks.sh`, the draining branch (`_qstate_write`, the pop, then `_qpark`) | `draining` to `idle` | `queue.state` before the pop, then a `queue.done` line, a `task_done` line and a `breaker_tripped` line. | The finished task's file, `failures`, `queue.failed` and `queue.current`. `queue.mode` and `spawned-by` stay. | Blocks with the debrief and mails the spawner. |
| The lead's `Stop` while `draining`, with no failure, failure report or five-hour trip, when the verdict is `forced`, when context reaches `CS_QUEUE_MAX_CTX` under any other verdict but `off`, or, without a matching verdict, when `context-pct` reaches 80% or `CS_QUEUE_MAX_CTX`, whichever is lower. In each case, `CS_ROTATE_DISABLE` is not 1, `CS_NO_ROTATION_WAKE` is not set, the input carries a conversation id that `rotation-declined` does not list, and tasks remain after the pop. | `hooks/stop-blocks.sh`, the draining branch (the pop, then `_qcurrent_write`) | stays `draining` | A `queue.done` line, a `task_done` line, `queue.current` (the next task's file name), `.cs/local/cs.forced`, then `rotation`. | The finished task's file, `failures`, and a `pending-handoff` armed before this Stop, in the vault and in `.cs/local`. | Blocks with the next task and asks for the rotate skill before it. |
| The lead's `Stop` while `draining`, while `rotation` names its conversation. | `hooks/stop-blocks.sh`, the draining branch | stays `draining` | With a handoff armed: the handoff's name in `rotation`, and the nonce, once (that Stop removes `failures`). With none: the count in `rotation`, or `rotation-declined` at the third such Stop or on a failure report. | `rotation`, `failures`, both `pending-handoff` markers and a `cs.forced` naming the conversation when the Stop gives the rotation up. It pops nothing. | Armed: approves, and nothing else runs; a Stop that cannot write the name or the nonce gives the rotation up instead. Not armed: blocks asking for the handoff, twice, then blocks with the current task again. |
| `FileChanged` on `wake/rotation-<nonce>`, when `rotation` holds that nonce and the event's conversation id. | `hooks/stop-blocks.sh`, the rotation deadline branch | unchanged | `rotation-declined`. | `rotation`, both `pending-handoff` markers, a `cs.forced` naming the conversation and the wake file. | Wakes the session with the current task when the queue is `draining` and that task is in `queue/`, and wakes a `verifying` unattended run to end its turn; otherwise wakes nobody. |
| The lead's `Stop` while `draining`, with no breaker tripped, when tasks remain after the pop. | `hooks/stop-blocks.sh`, the draining branch (the pop, then `_qcurrent_write`) | stays `draining` | A `queue.done` line, a `task_done` line, then `queue.current` (the next task's file name). | The finished task's file and `failures`. | Blocks with the next task. |
| The lead's `Stop` while `draining`, when the pop empties the queue, with or without a context or five-hour trip. | `hooks/stop-blocks.sh`, the draining branch | `draining` to `idle` | A `queue.done` line, a `task_done` line, `queue.state`, then a `drain_finished` line. | The last task's file, `queue.mode`, `queue.current`, `rotation`, `rotation-declined`, `spawned-by` after the mail to the spawner, and `failures`. | Blocks and asks for a summary. A trip on the last task adds no `breaker_tripped` line. |
| The lead's `Stop` while `draining`, when the pop's `mv` fails. A second drain moving the task first is the expected cause, and any other `mv` failure takes the same path. | `hooks/stop-blocks.sh`, the draining branch (`_qstate_write`) | `draining` to `idle` | `queue.state`. | `queue.current`. `queue.mode` and `failures` stay. | No answer from the drain. The `Stop` goes on to the mail wake. Adds no inbox line and sends the spawner no mail. |
| A failed tool call, in any state. | `hooks/tool-failure-logger.sh` | unchanged | `failures`, its count plus one. | Nothing. | |

When `queue.current` names a task that is no longer in `queue/`, the pop logs nothing and the `Stop` goes on as if the pop had worked. A `cs -queue start` while `draining` writes `armed` only when no running process holds `session.lock`, the state a crash or a close leaves behind, where no turn is in progress. With a live holder it exits 1 and changes nothing, because `armed` would make the next `Stop` hand out the first task again, log nothing done for the task in progress, and drop a `cs-task-failed` line from that turn.

When `_qstate_write` cannot write `idle`, it removes `queue.state` instead, which reads as `idle`. When it can do neither, or when any other `queue.state` or `queue.current` write fails, the `Stop` approves with a `cs task queue: could not write <path>` message and exits. A park writes `idle` before the pop, so a failed write there leaves `draining` with the task still queued, and the next `Stop` runs the same checks on the same task. The armed branch writes `queue.current` before `queue.state`, so a failed state write leaves `armed` with `queue.current` naming the first task. An advance writes `queue.current` after the pop, so a failed write leaves it naming the finished task, and the next `Stop` logs nothing and hands out the first task.

Eight files read `queue.state`. These four act on it only while the queue holds a task:

- `hooks/stop-blocks.sh` removes all whitespace (`tr -d '[:space:]'`). The drain hands out a task only for `armed` or `draining`. The rotation deadline on `FileChanged` wakes only for `draining` or a `verifying` unattended run. The mail wake on `FileChanged` stands down for the same two words while `queue/` holds a task. The mail wake on `Stop` reads no queue state. Every `armed` or `draining` branch of the drain exits before that wake, except a lost pop, which writes `idle` and goes on to the wake.
- `hooks/stop-notices.sh` removes all whitespace and stands its notices down for `armed` or `draining`.
- The cs mod's `queueRunning` (`mods/cs/hooks/register.tsx`) trims the line and counts `armed` or `draining` as running; while the queue runs and holds a task, the mod forces no `/rotate`. It reads `.cs/private/queue.state` first, and `.cs/local/queue.state` only when it cannot read the first.
- cs-tui's `queue_active` (`tui/src/session.rs`) trims the line and is true only for `draining`, so cs-tui shows an `armed` queue as not running.

The other four are `hooks/session-history-mirror.sh`, which gives no mid-turn context notice while the queue runs, `cs -queue start`, the prompt that starts an unattended run, and `cs -group task`, which says whether the member's queue runs.

Every reader treats an unknown word, an absent file and an unreadable file as a queue that is not running. The drain then hands out nothing, the mail wake and the notices go ahead, and the band offers its start key.

## Encrypted sessions

A session can keep its private files on an encrypted volume. Four names under
`.cs/` become symlinks into the volume's mountpoint (by convention
`.cs/vault-mnt`), and each one is opt-in: cs only checks whether the link is
there.

| Link | What lives behind it |
|------|----------------------|
| `.cs/memory` | Auto-memory and the narratives. |
| `.cs/plans` | Plans and specs. |
| `.cs/claude-config` | Claude Code's config dir for this session. cs launches Claude Code with `CLAUDE_CONFIG_DIR` pointing here, so transcripts, prompt history, `.claude.json` and its backups never reach `~/.claude`. `CLAUDE_SECURESTORAGE_CONFIG_DIR` keeps the shell's login (empty selects the default keychain entry). On every launch cs links the shell's `settings.json`, `settings.local.json`, `CLAUDE.md`, `AGENTS.md`, `rules/`, `skills/`, `commands/`, `agents/`, `hooks/`, `plugins/`, `output-styles/`, `keybindings.json` and `vale/` into it, skipping any name the session already has. A setting you change inside the session (`/model`, `/config`) writes through the link into the shell's `settings.json`. The first launch seeds `.claude.json` from the shell's copy with `projects` emptied, since each project entry keeps that project's last prompt. cs reads the session's transcripts from `projects/` here, and the picker does not rename such a session, because its links and transcripts name its path. |
| `.cs/private` | cs's own content files: `session.log`, `scope-prompt.trace`, `memory-index.snapshot`, `memory-archive.snapshot`, `mail/`, the queue files (`queue/`, `queue.tmp/`, `queue.state`, `queue.mode`, `queue.done`, `queue.current`, `queue.accepted`, `queue.failed`, `queue.migrating`, `queue.popping.<pid>`, `rotation`, `rotation-declined`, `wake/`, `stop-wake`), `notifications.jsonl`, `notifications.seen`, `failures`, `rewrite.trace`, `finish-progress.json`, the rotation handoffs (`handoffs/`), `pending-handoff`, checkpoints (`checkpoints/`), the task archive (`task-archive/`), the session-history index (`conversation-index/`) and, when `.cs/memory` is a link, the rotated narrative sections (`narrative-archive/`). A plain session keeps `handoffs/`, `checkpoints/`, `task-archive/` and `narrative-archive/` in `.cs/` and the rest in `.cs/local/`. Numbers the status line writes (`context-pct`, `limits`, `statusline-width`) and ids (`state`, `spawned-by`, `rotate-nudged`, `ctx-warned`) stay in `.cs/local/`. |

### Encrypting a session with `cs -encrypt`

On macOS, `cs -encrypt <name>` sets this up for an existing session. Run it
from a terminal, with the session closed. It:

1. Asks for a new vault password, twice, and stops if the two differ or are
   empty.
2. Creates an AES-256 encrypted sparse bundle at
   `~/.local/share/cs/vaults/<name>.sparsebundle` with `diskutil image create`.
   The bundle grows as it fills, up to 50 GB. It lives outside the session
   directory, so `cs -rm` never deletes it.
3. Mounts it at `.cs/vault-mnt` with `diskutil image attach` and turns
   Spotlight indexing off for it. cs passes the password to `diskutil` on
   stdin both times, never as an argument, and shows `diskutil`'s output only
   when a step fails.
4. Moves `.cs/memory`, `.cs/plans`, the `.cs/local/` files listed under
   `.cs/private` above, and `.cs/handoffs`, `.cs/checkpoints`,
   `.cs/narrative-archive` and `.cs/task-archive` into the volume.
5. Moves the session's conversations from your Claude Code config dir
   (`projects/<session path>/` under `$CLAUDE_CONFIG_DIR`, or `~/.claude`)
   into the volume's `claude-config/projects/`, where the encrypted session's
   Claude Code reads them, so the last conversation still resumes. Then it
   links the four names into the volume.
6. Writes `.cs/local/pre-open` and `.cs/local/vault` (the bundle's path), tags
   the session `encrypted`, and unmounts the volume with `diskutil eject`.

`cs -encrypt` needs a macOS whose `diskutil` has the `image` verbs (checked
on macOS 27.2); without them it stops at the create step with the session
unchanged. A vault that an earlier cs built with `hdiutil` opens the same
way: each open replaces a `pre-open` that cs wrote with the current one,
written from the path in `.cs/local/vault`, and leaves one written by hand
alone. To move a bundle, change the path in that file, not in `pre-open`. Where
`diskutil` has no `image` verbs, the open keeps the `pre-open` it finds.

From then on every open in Claude Code asks for the password in the terminal:
cs asks, and passes the answer to `diskutil image attach` on stdin.
`cs <name> --codex` refuses, because Codex keeps its conversations outside the
vault. The prompt shows the
session as the status line does, with `vault locked` beside it and a
`password ›` row under it. cs asks up to three times when the password is
wrong; an empty one, or Ctrl-C at the prompt, ends the open. `pre-open` refuses to
open the session without a terminal, because `diskutil`, left to ask, shows a
dialog that offers to save the password in the keychain. When the lead
conversation ends (not on `/clear` or `/resume`), the SessionEnd hook waits for
Claude Code to exit and unmounts the volume, unless the session reopened in
the meantime. The unmount is never forced: if something still holds the
volume, it stays mounted, and the next open unmounts it and asks for the
password. A second conversation opened while the session runs joins the
mounted volume without asking. `pre-open` learns that the session runs from
`CS_LIVE_LOCK_PID` (see the table above) or from `.cs/local/vault-holders`;
it never reads the lock itself. Run by hand, without the variable or with
one that names no running process (a pid that has ended, `0`), it joins
only a volume a listed holder keeps, and otherwise unmounts the volume and
asks for the password. An open that stops before Claude Code starts
(a refusal, or a cancelled prompt) unmounts the volume it mounted.

A session encrypted before cs moved conversations into the vault still keeps
them in your config dir's `projects/<session path>/`, where its Claude Code no
longer looks. The first open with the vault mounted moves them into the volume's
`claude-config/projects/` before it works out which conversation to continue,
and prints `<name>: moved this session's conversations from <folder> into its
vault.` It prints that line only when a conversation moved: cs removes a folder that
held only empty folders (Claude Code makes an empty `memory/` in every project
folder) without a word, and names anything else that moved.

The move, at an open and in `cs -encrypt`, copies every entry to a staging folder
on the volume, `claude-config/projects.cs-moving.<pid>`, renames each into the
session's folder once the last copy ends, and only then removes what is outside. If
the copy stops, as on a full disk, cs removes the staging folder, the
conversations outside are whole, the vault holds none of them cut short, and cs
stops and says so. If the removal stops, the vault holds whole copies: cs names
the folder whose contents are still in plain text and goes on. The next open
finishes that removal. An entry outside is no clash when the volume's entry of
that name holds everything in it: the same file, or a folder whose every entry the
volume's folder holds too. A folder that the removal emptied only in part counts,
so cs removes what is outside and prints `<name>: removed from <folder> what
its vault already holds: <names>.` That line names only what cs removed. An
empty folder on either side is no clash
either. The open runs the move under the lock that serialises opens of one
session, so a second open started beside the first finds nothing left to move;
an open that cannot take that lock within five seconds stops and asks you to
try again.

cs moves nothing, says why and goes on in these cases:

- The folder is a link. The open warns at every open.
- An entry outside is in the volume too, and holds something that the volume's
  entry does not (the open only).
- Claude Code lists a running claude in `sessions/<pid>.json` under your config
  dir that writes to the folder: its working directory is the session, or its
  `sessionId` names a conversation in the folder. The working directory there is
  the folder the claude started in: a `cd` leaves it unchanged, and only entering
  or leaving a worktree rewrites it, while a resumed conversation stays in its
  own folder. A claude resumed in the session that then entered a worktree has
  its working directory elsewhere, so cs reads both. cs compares the start time
  recorded there with the process the pid names now, so a file that a killed
  claude left behind does not hold the move back once another process has its
  pid. Claude Code writes the file in place, so cs reads one it cannot read a
  second time after a pause, and skips one last written more than two seconds
  before the process its pid names started. A file still unreadable and no older
  than its process holds the move back, because it rules no claude out: cs names
  it and ends with `jq said: <jq's words>` or `The file holds no JSON value.`
  The next open moves the conversations once that process has ended.
- cs cannot list or cannot enter a folder under the conversations folder, or
  under the session's folder in the volume. A folder it cannot list would read
  as an empty one, and one it cannot enter can be neither copied nor compared,
  so cs names the first such folder (`cs cannot list <folder>.` or `cs cannot
  enter <folder>.`) and moves nothing until it can read every folder.
- The folder holds a conversation of another path. Claude Code names the folder
  after the path with every character that is not a letter or digit turned into
  `-`, so session `foo-bar` and a claude run in `foo/bar` share one folder.
  Where the filesystem takes names that differ only in letter case as
  one, as a Mac's disk does unless formatted otherwise, `foo-bar` and `Foo/bar` share
  one too. cs reads the working directory each conversation recorded, names the
  conversation that belongs to the other path, and leaves the whole folder
  outside the vault, in plain text, until you move that conversation away.

`cs -encrypt` finishes in each of these cases, and its closing list of what is
still in plain text names the one that applied. The list also names what cs
could not remove from outside once the vault held whole copies.

Every open that mounts or joins the volume adds its process id to
`.cs/local/vault-holders`. A process that replaces itself with Claude Code
keeps its id, so the entry stays valid while that conversation runs. cs
unmounts the volume only when no listed process and no session lock is
still alive, so a second conversation keeps it mounted after the first one
ends. An open that finds the volume mounted with nothing alive behind it
stops the old SessionEnd unmount first, then unmounts the volume and asks
for the password.

`cs -encrypt` refuses, before it writes anything, when:

- the machine is not a Mac, or stdin is not a terminal
- the session is live in Claude Code or Codex, adopted, a group with members,
  or a feature worktree (`base@task`)
- any of the four names is already a link, or `.cs/claude-config` or
  `.cs/private` already exists as a folder or file
- `.cs/local/pre-open` already exists
- the bundle already exists
- `.cs/README.md` has no frontmatter for the tag, or its `tags:` is a block list

If a `.cs/` move fails partway, it stops, lists what moved and what did not, and
leaves the volume mounted so you can finish by hand. The conversations move
last: if that move fails, it lists what has moved and leaves the volume
mounted, since the volume may then hold the only whole copy of them. Until you unmount it,
`cs -rm` and the picker's delete refuse to remove the session. When it finishes, it lists
what is still in plaintext from before: conversations started from another folder (a subfolder of the session, say) in `projects/` and the session's
lines in `history.jsonl` under your Claude Code config dir (`$CLAUDE_CONFIG_DIR`,
else `~/.claude`), its entries in `.claude.json` (inside `$CLAUDE_CONFIG_DIR`
when you set it, else `~/.claude.json`) and that file's backups, what else Claude Code kept for its conversations there (`file-history/`, `tasks/`, `debug/`, `paste-cache/`), git history, and backups, and, when the session's conversations folder is a link, that link and the folder it points to, which `cs -encrypt` leaves where they are. The list names `~/.claude` and `~/.claude.json` even when you set `CLAUDE_CONFIG_DIR`. It lists `.cs/summary.md` and `.cs/brief.md` apart, as files that always stay in plaintext.

### Setting it up by hand

Mount the volume from `.cs/local/pre-open` (see the table above). While a link
points at a missing directory, the vault is locked, and cs writes nothing in
its place:

- `cs <name>` refuses to open the session and names the link.
- The hooks log nothing, deliver no mail wake and drain no queue.
- `cs -msg` to the session refuses the send. `cs -queue` in it refuses too.
- cs offers and consumes no rotation handoff.
- Opening a feature worktree (`base@task`) of the session refuses the same way.

A regular file at any of the four names also refuses the open. cs cannot tell
it from a locked vault, so the error names it.

Feature worktrees of an encrypted session are not supported yet. Creating or
opening one refuses even while the vault is mounted: a checkout of the links
`cs -encrypt` writes (`vault-mnt/<name>`, relative) points inside the worktree,
where nothing is mounted, and a base whose `.cs/` is ignored would give the
worktree plaintext files of its own.

Opening an encrypted session also refuses when a plaintext copy of a vault
file is still outside it: any of the `.cs/private` files above left in
`.cs/local/`, or a `.cs/handoffs/` or `.cs/checkpoints/` folder, or a plain
`.cs/narrative-archive/` beside a linked `.cs/memory`. The error names the file. Move it
into the vault or delete it. cs does not move it for you, because backups and
snapshots already hold the old copy. A session that an earlier cs encrypted can
still hold a plaintext `.cs/task-archive/`: move that folder into `.cs/private/`
yourself.

With `.cs/private` present, the session protocol changes too:

- The objective, environment and outcome go at the top of the narrative. The
  prompt hook does not copy the first prompt into `.cs/README.md`, which keeps
  only its frontmatter. The first open adds a `cs:encrypted-protocol` section
  to `CLAUDE.local.md` that says so. Delete its text but keep the comment to
  opt out.
- The rotate skill writes the handoff into `.cs/private/handoffs/`; like
  every rotation, it commits nothing.
- The launch prompt after answering `r` does not name the handoff file, and
  the `rotated` event in `timeline.jsonl` records the rotation without the
  file name. A handoff's name is its topic, and both of those are plaintext.
- `/checkpoint` saves into `.cs/private/checkpoints/`, and its `timeline.jsonl`
  event carries no label or file name.

A narrative behind a `.cs/memory` link rotates into the vault. `cs -narrative
rotate` writes through a `.cs/narrative-archive` link when there is one, and
into `.cs/private/narrative-archive/` otherwise. With neither, it refuses
rather than write plaintext. `/checkpoint` copies the narrative too, and refuses
whenever `.cs/memory` is a link and `.cs/private` is missing, even with a
`.cs/narrative-archive` link.

The mounted volume stays out of git and out of the session's removal:

- The autosave snapshot skips `.cs/vault-mnt` and every link target inside the
  session directory. cs writes `.cs/vault-mnt/` into a new `.gitignore`, and adds
  it to an existing one that lacks it when an open migrates the session.
- `cs -rm` and the picker's delete refuse while a link resolves inside the
  session directory, or while the mount table shows any volume mounted inside
  it (a `cs -encrypt` that stopped before linking leaves one), even with
  `--force`, because removing it would delete what the volume holds. Unmount
  first. `/finish` does not retire a feature worktree with a volume mounted
  inside it, and `cs -uninstall` keeps the sessions root, without asking,
  while one is mounted anywhere inside it. All three also refuse when `mount`
  cannot list the table.
- Unmounted, the session removes like any other, `.cs/` included. Keep the
  volume's container (a disk image, a cipher directory) outside the session
  directory, or at its root where `cs -rm --force` names it and asks for
  `--delete-files`.

Link all four names. With only some of them, the rest leaks: `.cs/private`
without `.cs/claude-config`, for example, keeps the handoffs in the vault, but
Claude Code's transcript in your config dir's `projects/` (`$CLAUDE_CONFIG_DIR`,
else `~/.claude`) records the start-of-session
context that names the handoff file and quotes the conversation.

Not covered: copies that backups and filesystem snapshots already made,
third-party hooks that write under `~/.claude` directly, `.cs/summary.md`
unless you link it into the vault yourself, the brief `cs -spawn --brief`
delivers (`.cs/brief.md`, staged in the sessions root's `.spawn/`), and the
conversations of earlier `cs <name> --codex` opens, which Codex keeps in its own
folder.

## Merge policy

The session repo ships a `.gitattributes` that keeps append-heavy shared files
conflict-free:

- `merge=union` — `timeline.jsonl`, `narrative.*.md`,
  `reference_memory_archive.md`: concurrent additions from different writers
  are both kept.
- `merge=ours` — `MEMORY.md`: two machines that both add pointers would conflict,
  so a machine keeps its own version. After such a pull, the pointers only the
  other side added are missing until someone adds them. `/finish` appends each
  feature pointer whose target neither the base index nor its memory archive
  names, once per target, unless the landed tree has no such topic file. It
  takes the index of a pull request merged on the remote as origin has it. When the feature merged the base in and so took its own
  index over the base's, `/finish` lands the feature's index with each base
  pointer it lacks appended, and says how many. A base pointer stays out
  when the landed tree has no such topic file, or the landed memory archive
  holds the pointer: the feature deleted the topic or archived the pointer.

Before adding a missing line to `.gitattributes`, cs checks the merge
value Git reports for the path. A matching value from a broader pattern
or `.git/info/attributes` already covers it. For the narrative pattern,
cs checks `.cs/memory/narrative.example.md`.

In a session whose `.gitignore` lists `.cs`, git merges none of these, and
`/finish` fuses them the same way: the memory archive keeps the base's lines
and gains each feature pointer whose target it does not name, and a base with
no archive takes the feature's whole. A feature that never changed the
archive it inherited brings nothing back, so the base's deletions stand.

The landing fast-forwards the base, which git refuses over an uncommitted
change to a file the feature also changed. For `timeline.jsonl` and
`narrative.*.md`, `/finish` sets the lines the base holds past its last
commit aside, lands, and appends them after the feature's, uncommitted. It
refuses, naming the paths, for any other record, and for a log whose
committed lines the base changed. Two known limits: the landing loses a line another writer appends to one of
these files in the moment between the set-aside and the fast-forward, and
lines the base had staged come back unstaged.

Git merges only what the feature committed. The retire commits nothing, so
when `/finish` retires a feature whose base tracks `.cs/`, it fuses what
the feature left uncommitted under `.cs/` into the base's working tree and
leaves it there uncommitted, for you to commit with the base's own records:

- `timeline.jsonl`: the base's file gains the lines after the feature's
  last commit.
- `narrative.*.md`: the same, and after `cs -narrative rotate` in the
  feature, the lines the feature added to those of its last commit.
- `MEMORY.md` and `reference_memory_archive.md`: the base's copy gains each
  pointer whose target it does not name.
- `README.md` and `summary.md`: the feature's copy goes to
  `.cs/features/<task>/`, and the base's own stays.
- Any other file under `.cs/` (a plan, a narrative archive section, a memory
  entry): copied when the base has no such file. When the base holds the
  version of the feature's last commit, as it does after a landing, the
  feature's version replaces it and the retire names the file. The base
  keeps a file it already holds with the same contents.

The retire refuses, and removes nothing, when the feature deleted a tracked
record without committing the deletion, rewrote `timeline.jsonl` instead of
appending to it, or changed a file whose copy in the base is neither the
version of the feature's last commit nor the same as the feature's.
The refusal names each path and what to do with it.

One known limit: after a worktree removal that fails part-way, a record line
the feature had staged with `git add` can reach the base twice when you
follow the printed steps, once fused by hand from the copy and once by the
next `/finish`; the base loses no line.

Human-authored prose (`README.md`, `summary.md`) uses the default merge — a
genuine divergence there is a real conflict a person should reconcile. In a
session whose `.gitignore` lists `.cs`, the record fuse never merges them:
once a feature changed its README or summary, `/finish` puts the feature's
copy in `.cs/features/<task>/` and leaves the base's own untouched.

Each clone has its own memory merge driver configuration:

- Launching the session with cs sets `merge.ours.driver` to `true` for that clone, except in an adopted Claude Code worktree or an adopted repository subfolder.
- A pull before that first launch uses ordinary text merging for `MEMORY.md`.
- `cs -doctor` warns when the clone lacks the driver.

Signed, per-machine secrets exports use a separate [secrets sync policy](secrets.md#syncing-secrets-across-machines).

## Migration

Legacy layouts are migrated in place on the next `cs <name>` open, via the
numbered phases in `migrate_session()`: a flat pre-`.cs/` layout is moved under
`.cs/`, a legacy `discoveries.md` is folded into the narrative, retired
command-tracker files are pruned, and machine-local fields are moved out of
shared files into `.cs/local/`. Migration is idempotent — a modern session is
left untouched.

![Migration notice header, gitignore lock rules and commit instruction, then README frontmatter added](https://raw.githubusercontent.com/hex/claude-sessions/main/assets/notice.svg)

A migration whose writes all succeed writes `.cs/local/migrated`, and
the next open skips the one-time phases while that stamp still holds: same cs
version, same actor, same encrypted state, every file it listed still there,
and none of `.gitignore`, `.gitattributes`, `CLAUDE.local.md`, `CLAUDE.md` or
`.cs/README.md` modified after it, and `merge.ours.driver` still set in a
checkout cs keeps merge attributes in, every one but an adopted Claude Code
worktree or an adopted repository subfolder (cs reads the value: git rewrites `.git/config` on
every `git config` write). When only `.cs/memory/MEMORY.md` changed,
the open re-checks the narrative pointer and nothing else. The refusals (a
tracked `.cs/local/`, an unmounted vault) run on every open. The checks that only
look for a leftover from an old layout run on every open but one beside the other
running agent, which migrates nothing. The transcript binding runs on those same
opens, in Claude Code only. `cs -doctor` reports the
stamp; `rm .cs/local/migrated` forces a full migration on the next open, for
an edit the stamp cannot see (a file restored with its old modification time,
or saved within the same second as the stamp).
