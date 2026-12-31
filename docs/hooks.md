# Hooks

The installer configures Claude Code hooks that enable session management features.

## Skills

| Skill | Behavior |
|-------|----------|
| [`prose-hygiene`](../skills/prose-hygiene/SKILL.md) | Judges a draft with a scoring rubric and reports its score. The caller controls revision and repeated scoring. |
| [`session-history`](../skills/session-history/SKILL.md) | Searches the session's earlier conversations when a question needs a fact that no memory file, narrative, handoff or commit holds. `scripts/search.sh search <regex>` brings a text index of every transcript in the session's transcript folder up to date (as the Stop hook does after every turn; in a macOS group session and in a fenced job only the Stop hook can), then prints at most 40 hits, newest conversation first, each with up to 300 characters either side of the match, leaving out the conversation asking unless `--include-current` asks for it; `scripts/search.sh show <id> <timestamp>` prints the messages around one hit whole. The index keeps a conversation after Claude Code deletes its transcript ([layout](session-layout.md#machine-local-files-cslocal-gitignored)). Two hooks run the same search unasked: scope-prompt.sh for the words of each prompt ([Past conversations](#scope-promptsh-userpromptsubmit)) and [session-history-mirror.sh](#session-history-mirrorsh-posttooluse) for each search of the notes. Both read the index and never refresh it; [stop-notices.sh](#stop-noticessh-stop-async) does. Both need ripgrep (`rg`) and add nothing without it. |
| [`/write-as-me`](../skills/write-as-me/SKILL.md) | Drafts in your voice using a writing profile. Its corpus contains typed transcript messages and supplementary writing from `.voice/sources/*.md`, included on each build. It leaves out side-agent notes, side checks, tagged pastes and prompts from test sessions, and `scripts/corpus-check.sh` counts any a built corpus still holds. A long PR description or issue reply comes as two or three lines, with the full text folded under a `Full description` summary that GitHub shows collapsed. |

## How a hook finds its session (`cs-resolve.sh`)

Every hook opens by sourcing `cs-resolve.sh`, a library shipped alongside them and
never registered against an event, and calling `cs_resolve_session`. `edit-guard.sh`, which
runs before every edit, does so only for a claude without cs's variables, such as an
agent-team teammate in a pane of its own. The library
also carries the lead claim and the tests built on it (`cs_lead_claim`,
`cs_lead_claim_end`, `cs_is_lead`, `cs_is_shown_nested_child`, described below), and
`_cs_terminate_jsonl`, which repairs a JSONL tail left unterminated by
an interrupted write so the next append cannot splice two records onto one line —
hooks cannot source `bin/cs`, so the shape is shared rather than the code. Each hook
that appends to a JSONL journal — the shared `timeline.jsonl` or the machine-local
`notifications.jsonl` queue inbox — defines its own fallback copy beside the
`cs_resolve_session` one, so an install whose hooks were not redeployed alongside a
newer `bin/cs` still repairs rather than silently splicing.

The code that must give the same answer in cs and in a hook is not copied: `./build.sh`
folds `lib/02-shared.sh` into `bin/cs` and writes it verbatim, under a shebang, to
`hooks/cs-shared.sh`, which ships and goes with the hooks (`CS_HOOK_LIBS`) and is
never registered against an event. It carries the actor rules (`cs_actor_raw`,
`cs_actor_slug`, `_slugify`), the narrative budget (`CS_NARRATIVE_MAX_DEFAULT`,
`CS_NARRATIVE_KEEP_DEFAULT`, `_narrative_budget`), the atomic file rewrite
(`cs_write_atomic`: a uniquely named `.cs-tmp.` temp file in the destination's directory,
which a session's `.gitignore` ignores, the destination's mode kept, renamed into place only when the command succeeded), its append and directory
twins (`cs_append_inside`, `cs_mkdir_inside`), the link check all three run first (the
session is the nearest directory above the destination that holds a `.cs`, unless a link
inside an outer session leads to it, and then the outer session is the one checked; the writer
refuses a write a link would carry out of it and names the link on stderr, and checks a
new directory at its nearest existing level, makes it only inside a `.cs` that exists and never the `.cs` or anything above it, one level at a time, so a writer for a session removed under it fails instead of building it again; a path or link target with a name ending in a newline is refused,
since `$(...)` drops that newline and would check a different path; hooks set `CS_WRITE_QUIET=1`, so any other write
failure stays silent), and the
machine-local state writers (`cs_local_state_set`, `cs_local_state_unset`), which take a
lock beside `.cs/local/state` so cs and session-start.sh take turns, the vault holder list's add and drop (`cs_vault_holder_add`, `cs_vault_holder_drop`), and the lock they and the window title share (`_cs_lock`,
`_cs_unlock`): flock(2) on a `<file>.mutex.lock` file, taken through perl on fd 9, which the kernel releases when its holder exits or dies. A writer that has waited 5 seconds on a live holder writes anyway. The hooks also read a session through it the way cs does: where the content files live
(`cs_local_dir` and `cs_private_dir`, which answer nothing while git tracks a file there, and
`cs_handoff_dir`), whether git tracks one (`cs_files_tracked_notice`, and `_cs_head_on_git_walk`
for a directory git would take for a repository), the pid in `.cs/session.lock` or
`.cs/local/codex.lock` when that process runs (`cs_seat_pid` for Claude's or Codex's own,
`live_lock_pid` for either), what Claude and Codex know of each other in one session
(`cs_seat_news`, `cs_edit_claim`, `cs_codex_requests_of`), the `cs <name> --remote` server's pid (`_remote_server_pid`),
the tmux window title (`cs_tmux_title_window`), and the rule that prints a name a clone
supplies as plain text (`_cs_plain_name`). The library holds more than the functions named
here. Edit the `lib/` file and rebuild; CI's
build-sync job fails on a `hooks/cs-shared.sh` that differs from the build. A hook sources
it under the same guard as `cs-resolve.sh`, and carries no copy of the actor rules or the
narrative budget: without it,
session-start.sh names the actor `unknown` and says the library is missing and that
`./install.sh` (or `cs -update`) redeploys the hooks, and neither hook measures narratives
against a budget it does not have. The state writers are missing too, so session-start.sh
records no `claude_session_id` or `last_resumed` and says so. An armed queue does not drain.
Hooks that log to a journal define plain fallbacks for the append and directory writers,
`autosave-commits.sh` one for its lock, and both Stop hooks a copy of `cs_stop_key`.

The same build appends `lib/03-config.sh`, the [settings file](configuration.md#settings-file)
loader, to `hooks/cs-shared.sh`, writes it alone to `hooks/cs-config.sh`, and splices it
into `bin/cs-statusline` between two marker lines; CI's build-sync job diffs all three. At
its source it fills every `CS_*` setting the environment does not pin from the session's
`.cs/local/config`, else `~/.config/cs/config`, in that shell only. `scope-prompt.sh`,
`prompt-rewriter.sh` and its two rewriters read a setting before they source
`cs-shared.sh`, so each sources `cs-config.sh` first; without it they run on the
environment alone.

The cs mod and cs-images read a setting through cs: `cs -config list
--porcelain`, whose records say which value a settings file gave a key. A mod
imports nothing outside its own folder, so the build copies the reader these two
share, `lib/mod-config.ts`, under a generated line, into each of them
as `hooks/cs-config.ts`. cs-panel needs every field, so it has its own parser in
`mods/cs-panel/hooks/settings.ts`. CI's
build-sync job diffs the copies, and `tests/test_config.sh` checks that every mod
importing it carries the build's copy.

`cs_resolve_session` resolves in
two ways and declines when neither applies, leaving each hook to take its own decline
path (a silent exit, or the approval payload the blocking hooks owe Claude Code):

1. **The environment**, when `CLAUDE_SESSION_NAME` and `CLAUDE_SESSION_DIR` are set.
   `cs` exports them before `exec`, so a CLI session resolves here and never reaches
   the walk. This path is what it always was.
2. **The directory**, otherwise: walk up from `CLAUDE_PROJECT_DIR` (or the hook
   input's `cwd`) looking for the `.cs/` that marks a session root, and accept it only
   when the sessions root knows it: an entry under `~/.claude-sessions` (or
   `CS_SESSIONS_ROOT`, when the front end passes it on) that is the directory or a
   link to it, compared by inode. cs puts every session it makes there, so a cloned
   repository that ships a `.cs/` of its own is not a session, whatever it carries
   under `.cs/local/`; a hook cannot run the checks `cs` runs at open, so nothing
   inside the directory can stand in for the entry. The nearest `.cs/` decides and an
   unknown one declines, so such a clone inside a real session binds to nothing rather
   than to the session around it. The walk stops at `$HOME` so a stray `~/.cs` cannot
   adopt everything beneath it. There is no `$PWD` fallback: a hook's working
   directory is wherever the front end left it, not a statement about which session
   is open. An agent-team teammate walks in the same way, from a pane the tmux
   server started with its own environment, so a launch inside tmux publishes
   `CS_SESSIONS_ROOT` into that tmux session (as it does the truecolor flag) and a
   session under a non-default root stays recognised by its teammates.

The walk is what lets cs work in front ends that fire hooks but cannot export
environment into a session — Claude Code desktop among them, where `CLAUDE_ENV_FILE`
is offered and writable yet propagates to nothing. An IDE or a plugin reaches its
session the same way.

A terminal is the exception: there a session is entered by running `cs`, which has
already exported the contract, so a CLI conversation arriving at the walk was started
some other way. `claude` typed inside a session folder is therefore cs-blind — the
`.cs/` it is standing in belongs to a session, not to that conversation. Claude Code
names its own front end in `CLAUDE_CODE_ENTRYPOINT`: an interactive terminal is `cli`
and `claude -p` is `sdk-cli`. The test lists the terminal rather than excluding it, so
an unset or unfamiliar entrypoint still walks rather than losing its session to a value
cs has never heard of.

An agent-team teammate is why that cannot be a test on the entrypoint alone. Claude Code
respawns a teammate in a tmux pane, and a pane inherits the tmux server's environment
rather than the lead's — neither the contract nor an entrypoint reaches it, so it derives
plain `cli` and reads exactly like a bare `claude`. It is in the session, having been
spawned to work there, so the launch flag decides: `cs_resolve_session` reads the argv of
the claude named by `CLAUDE_PID` and lets the walk proceed only when that argv carries all
three of `--agent-id`, `--agent-name` and `--team-name`, the set Claude Code requires to
launch a teammate. One flag alone would also match a prompt that merely mentions it. A
process whose argv cannot be read is not a teammate, so it declines.

`.cs/local/disabled` opts a directory out of every path, including cs's own.

Session identity is not the only thing that differs by path: only `cs` writes
`.cs/session.lock`, so a hook that resolved by walking does not own it (see
`session-end.sh` below). A launch is recognised by the *absence* of the
resolver's marker, and cs drops any inherited one at entry — otherwise a
`cs -spawn` issued from a teammate's shell, which carries that marker
deliberately, would hand the new launch a claim that the lock belongs to
someone else.

Resolving a session is also not the same as *being* it. Every claude that resolves a
session fires its hooks — agent-team teammates (full claude processes with their own
top-level `SessionStart`, not in-process subagents), headless `claude -p` children,
desktop conversations, a bare `claude` started in a session folder. The session's
recorded conversation (`claude_session_id`) is a single slot, so exactly one of them
may write it: the one `cs` launched (the lead). `cs` exports `CS_LEAD_PID` with the pid
it hands to claude and Claude Code stamps every hook env with `CLAUDE_PID`. The
fresh-spawn arms `exec`, so there claude carries `cs`'s own pid and the two are
equal. A resume that is sure to land execs too: `CLAUDE_CONFIG_DIR` is unset, `jq` is
there, the transcript holds a user message and the session has no vault. Any other
resume runs claude as a child, since cs needs the exit status to fall
through to a fresh rebind when there is nothing to resume, and has to detach a vault.
A `CLAUDE_CODE_BIN`
that forks claude rather than `exec`-ing it (`op run --`, a script without `exec`)
puts claude below the launch pid on any arm. What the lead starts (a mod's process
run, a `claude -p` from the Bash tool) sits below the launch pid as well and inherits
every export, so neither the environment nor the process tree tells the lead from
its children.

Instead, the lead claims its launch. Every launch of claude exports `CS_LEAD_CLAIM=1` beside
`CS_LEAD_PID` (`cs <name> --codex` exports `CS_LEAD_PID` alone, so every claude started
from Codex's shell is a guest), and under it, on every `SessionStart` source, session-start.sh
writes `.cs/local/lead-pid` as `<CS_LEAD_PID> <CLAUDE_PID> <session_id>`
(`cs_lead_claim`). The claude carrying the launch pid always claims. Any other claude
claims only when `ps` shows the launch pid among its ancestors, and only while no
live claude holds the claim or the holder is one it started. Reading the holder and
writing the claim are one step under `.cs/local/lead-pid.mutex.lock`, so two claudes
that start at once take turns. The lead's
`SessionStart` runs before the lead can start anything, so the first claude under
the launch to claim is the lead and keeps the claim while it lives; a claude the
lead started before its own `SessionStart` ran (another plugin's `SessionStart` hook
running `claude -p`) claims first and gives way when the lead's turn comes, and gives
way too when the two claim at the same moment. A hook
takes a claude as the lead (`cs_is_lead`) when `CLAUDE_PID` equals `CS_LEAD_PID` or
the claim for this launch names `CLAUDE_PID`. A claim keyed by another launch pid
counts for nothing, and every launch of claude removes the file once it holds the session lock,
before claude starts, so a claim cannot speak for a later launch that drew the same
pid. A claim whose claude pid is not a positive number (`0`, `00`, `-1`), or whose
line goes on past the conversation id with anything but a single `ended`, is no claim
to any hook: it names no lead, shows no claude a guest, and a claude under the launch
claims over it. A claim with no end mark that names no live claude (its claude died
without a `SessionEnd`) holds nothing and shows no one a guest, so the lead claims over
it. Only a regular file is a claim:
a hook never follows a link in its place and writes neither through a link nor over
a directory there, silently. A launch removes a link there; it refuses to open while
a directory sits there, and names it, since cs does not remove a directory it did not
make. The lead's `SessionEnd`, at an end other than `/clear` or `/resume`, marks the
claim ended, `<CS_LEAD_PID> <CLAUDE_PID> <session_id> ended`, under the same lock
(`cs_lead_claim_end`), and leaves it in place. Claude Code runs `SessionEnd` hooks
while the lead still lives, and a claude another `SessionEnd` hook starts then (a
`claude -p` that summarises the session) finds the claim naming a live claude it did
not start and gives way. Claude Code cancels a `SessionEnd` hook that runs past its
timeout, and a claude that hook started may outlive it, so that claude may start, or
stop, after the lead has exited. Under an ended claim every claude that is not the lead shows as
a guest whether the lead still lives or not, so it neither rebinds the recorded
conversation nor takes an armed rotation, the queue digest at its start or the
attention flag. Its prompts do take the queue digest: `scope-prompt.sh` surfaces
it on any claude's prompt.
Once the lead has exited, a claude its hooks left running is no longer under the
launch pid, so it cannot claim either. The fresh conversation the resume arm starts
after a quick failure carries the launch pid and claims over the ended claim; behind a
`CLAUDE_CODE_BIN` that forks claude that conversation runs as the launch pid's child
and claims over it too, since the lead the claim names has exited. The next launch removes the file. A
context-limit fork, an in-process `/clear` and a compaction keep the process, and the
next start renews the claim under the conversation now running; a `/clear` or a
`/resume` leaves the claim unchanged.

Under `cs <name> --remote` the launch pid is the remote-control server's, and the
conversations it starts run as its children with the launch's exports. The first one
to start claims the launch and is the lead. One started while the lead's claude
lives, before or after the lead's conversation ended, is a guest for its whole life,
since a conversation claims only at its `SessionStart`. The next conversation
started after the lead's claude has exited claims over the ended claim and is the
lead.

The hooks take the first claude under the launch to claim for the lead, and that sets
the contract for a `CLAUDE_CODE_BIN` wrapper: it must `exec` claude, or start exactly
one claude. A claude session the wrapper runs before it `exec`s or starts the real one
(a `claude -p` that tests a login, say) reaches its `SessionStart` while no claim stands
and takes it. While that claude lives the launch has two leads: it rebinds
`claude_session_id` to its own conversation, loads an armed rotation and raises the
attention flag, and its end removes the session lock, so the real claude runs with no
lock and the next `cs <name>` opens a duplicate without the collision menu. No hook can
tell that claude from the real one.

A session opened by a `cs` from before the claim carries no `CS_LEAD_CLAIM`, and an
update can install these hooks while the session runs. Its hooks write and read no
claim, so the claude carrying the launch pid is its only lead until the next
`cs <name>`, and every other claude under the launch shows as a guest. On the exec
arm that is every `claude -p` the lead runs: it cannot rebind the recorded
conversation or remove the lock, and it takes neither the armed rotation nor the
attention flag, nor the queue digest at its start (its prompts still take it
through `scope-prompt.sh`). On a resume that runs claude as a child, or behind a
`CLAUDE_CODE_BIN` that forks claude, the lead itself shows as a guest: no claude
rebinds the recorded conversation or removes the lock at its end, a `/clear` loads
no rotation, its start shows no queue digest (its prompts still do), and its
`Stop` raises no attention flag and
bounces no dock. An armed rotation stays armed and unconsumed, so the next
`cs <name>` offers it. Its hooks do none of the lead's other work either: its `Stop`
runs no queue drain, no mail wake and no rotation nudge and gives no narrative
reminder, and no hook arms the mailbox watch that wakes it when mail arrives. Its
`SessionStart` sets no tab title (the tmux window or the terminal tab), and its
`SessionEnd` does not hand the tmux window back. Behind a forking `CLAUDE_CODE_BIN`
on a launch where claude replaces cs, an encrypted session's vault stays attached
when the lead ends, until the next open detaches it; on the resume arm cs, still
claude's parent, detaches it when claude exits.

A claude under the launch that the claim does not name is a guest. A hook *shows*
it to be one (`cs_is_shown_nested_child`) when the claim names another claude that
is still alive, when the claim carries the end mark, or when the launch takes no claim and the
claude does not carry the launch pid. Where no claim stands under a launch that takes claims, because the
lead's `SessionStart` could not write one (git tracks a file under `.cs/local`) or
`ps` could not show the lead was under the launch, no claude shows as a guest: what
a guest must not take from the lead (the armed rotation, the once-only queue
digest, the attention flag) stays with whichever claude asks, and what a guest must
not remove (the lock) stays where it is.

Each hook but `edit-guard.sh`, `subagent-context.sh` and `session-auto-approve.sh` also
asks git one question as it resolves its session: does it track a file
in the directory that holds the queue, the mailbox and the rotation marker (`.cs/local`,
or `.cs/private` once that name exists)? `cs` refuses to open such a session, but a
`git pull`, a merge or a checkout can put committed files there while the session is
open. A repository wrote a tracked file, not this session, so while git tracks one the
hooks read no queue, mail or rotation marker from that directory and, four records aside,
write nothing there:
the Stop hook hands out no task, the prompt hook shows no mail, stamps no date and leaves
the attention flag, a `/clear` loads no handoff, SessionStart records no conversation id,
SessionEnd's vault waiter records no pid (it still detaches the vault), and the session log
(`session.log`) stops. The status line, the `cs`, `cs-update` and `cs-filter-chat` mods, the `rotate` skill's
arming of its marker and `/wrap`'s last pass stand down too. The status line
cannot ask git on every render, so each hook run leaves its answer in
`~/.cache/cs/tracked/<session name>`, and a pull goes unseen there until the next hook
runs. The status line reads the mark only for a name the hooks would write one for, never
an empty name or one holding `/`. The mods ask `cs -vet-session`, and `cs -mark`, which the `rotate` skill and `/wrap` run, asks the
same question. Git's pathspec settings in the
environment (`GIT_LITERAL_PATHSPECS` and its three siblings) are cleared for the question,
since a literal pathspec would match no file and read as nothing tracked, and so are
configuration settings passed through the environment (`GIT_CONFIG_COUNT`,
`GIT_CONFIG_PARAMETERS`), and cs passes `core.fsmonitor` empty, which turns it off, so a
repository's config cannot make the question run a command. Before it asks git anything, cs
walks from that directory up to the first directory that holds `.git`, as git's own search
does, comparing directories by the filesystem rather than by the spelling of their paths. A
directory on the way that holds `HEAD`, a link that leads nowhere included, counts as
tracked, since git would take it for a repository and run the commands its config names; the
walk catches a committed link into such a layout the same way, inside the session or out of
it. The message names one inside the session relative to it, with the `HEAD` to delete. It
names one outside it (a bare repository or a checkout's `.git` that holds the session, or a
bare repository that is the session directory itself) by its whole path and ends `Run cs -rm
to remove the session.` Git that fails to answer for any reason other than "not a git
repository" (a broken `~/.gitconfig`, a bad repository config, an unreadable index, a
`safe.directory` refusal, no git on `PATH` or one that cannot run) counts as tracked: the hooks stand down the same way, `cs` refuses
to open the session, a named verb (`cs <name> -queue` and the rest) refuses, and the message
carries git's first `fatal:` or `error:` line, or says git is not installed or not on `PATH`, or that the git it found there cannot run. Lines that `GIT_TRACE` or a trace2 setting
print ahead of it are not a failure. A file git tracks there still counts after you delete
its directory. Four writes stay: the prompt hook's launch
mark in `scope-prompt.trace`, made before anything that can stall, including git; the edit
guard's claims in `.cs/local/edits`; Codex's `codex_session_id` in `.cs/local/state`; and
the claim and cursor of a mid-turn context notice. `cs -queue` and `cs -msg` run inside the session
refuse on the same question. Each finished turn says why, in a system message that names the file
and the `git rm --cached` command that untracks it, or the directory git would take for a repository. That message is all the two Stop hooks
do until then: they send no narrative reminder and no rotation nudge, and raise no
attention flag. Its other two events do nothing: no mail wake, no rotation kick, no
watch re-armed. The check is one `git ls-files` per
hook run, about 0.05 to 0.09 s. `prompt-rewriter.sh` asks once per run and writes no
`rewrite.trace` while git tracks one; `memory-index-guard.sh` asks before each subcommand
and refuses all four with exit 2, naming the file.

## session-start.sh (SessionStart)

Runs when Claude Code starts a session:
- Logs session start (including source: `startup`, `resume`, `clear`, `compact`) to `.cs/local/session.log` (`.cs/private/session.log` in an [encrypted session](session-layout.md#encrypted-sessions), and nowhere while its vault is locked) and appends a `started` event to `.cs/timeline.jsonl`
- On all sources: clears the statusline's attention marker (`.cs/local/attention`) — a fresh session is attended by definition — and, inside iTerm2 with shell integration installed, cancels any dock bounce the previous conversation left running (`CS_NO_ITERM2=1` disables)
- On all sources, for a claude `cs` launched under `CS_LEAD_CLAIM`: claims the launch in `.cs/local/lead-pid` (`cs_lead_claim`, see [How a hook finds its session](#how-a-hook-finds-its-session-cs-resolvesh)) before anything else asks which claude is the lead. It writes nothing while git tracks a file under `.cs/local`
- On all sources, **for the launched conversation only** (`cs_is_lead`, after this start's claim): rebinds `claude_session_id` in the machine-local `.cs/local/state` to the live conversation UUID from the hook input. Claude Code forks a new UUID when a conversation is continued past the context limit (the old transcript stays on disk), so the recorded binding can silently go stale and `cs` would resume the pre-fork conversation. Non-UUID session ids are ignored; each rebind is logged to `session.log`. Any other claude resolving the same session — teammate, `claude -p` child, desktop, walked-in — leaves the slot alone, so `cs <name>` always resumes the conversation that was opened and the `rotated` timeline lineage stays true
- On `startup`/`resume` only: configures `transfer.hideRefs`, and recovers autosaved changes from a crash of **this conversation only** — it reads just the current conversation's own ref (`refs/worktree/cs/session/<conversation-uuid>`), so a live sibling session's in-flight ref is never misread as a crash. It also renames its ref across a context-fork UUID rebind (a clean continuation), claims any pre-upgrade shared ref once via a compare-and-swap delete, and garbage-collects other conversations' refs older than 14 days. The hook offers a whole restore only while the session's own files are the same at the snapshot's recorded base and at the current `HEAD`, or when the repository has no commit yet and had none at the snapshot. The restore command checks this again, checks out the exact snapshot commit over the session's paths and then drops the ref. When a commit changed the session's files, the snapshot has no recorded base, nested sessions changed or cs could not check them, or a file and a directory path conflict, the hook instead warns and points at per-file inspection, since a blanket restore over diverged history would overwrite committed work. In a session whose unattended run is going (its `state` reads `running` or `verifying`) the context asks nobody: the run restores and discards nothing and writes the choice, with the commands, to `.cs/local/unattended/notes/parked.md`. Those commands name a pin on the snapshot, `refs/worktree/cs/parked/<commit>`, not the conversation's ref, which the run's next write moves and its SessionEnd deletes; the parked restore or discard command removes the pin, and so does removing the run's worktree, whose `refs/worktree/` refs go with it: `/finish`'s retire and `cs -rm` print one line per pin before they remove the worktree, naming its commit and giving the command that keeps the commit from `git gc`, run from the base: `git -C <base> branch cs-rescue/<the commit id's first 12 characters> <commit>`, and then remove it. When the removal kept the run's notes with a `parked.md`, the line also names that kept file as the record of what the run parked: its restore and discard commands name the removed worktree and its pin, and no longer run. Neither names a file inside the worktree it removes. The picker's delete, which refuses a feature that holds an unattended run's notes and so never has a `parked.md` to name, gives one short line per pin in its status row after it removes a worktree that holds none: `Deleted <name>; it took crash snapshot <the commit id's first 12 characters>`. The hook writes the pin with a reflog (`git update-ref --create-reflog`): a `git gc` run from the base or another worktree counts a ref of the run's worktree alone as no root, and counts its reflog entry, so such a gc keeps the snapshot until the entry ages out: about 30 days by default, longer when `gc.reflogExpire` is set
- On `startup`/`resume` only, on a Mac whose `git` is `/usr/bin/git`: runs the git that `xcrun -f git` names directly for the rest of the hook, which skips the stub's lookup of the selected Xcode on each of its git calls (about 380 ms off resuming a session). The programs git starts (hooks, filters, aliases) then get no `SDKROOT`, `CPATH`, `LIBRARY_PATH` or `MANPATH`, which the stub would have set. A git first on `PATH`, or an xcrun that fails or names no executable file, keeps the `git` on `PATH`. `cs` does the same when it opens a session.
- At startup, resume, clear and compaction, the lead conversation gets **Other Sessions**, even outside Git. Set `CS_OTHER_SESSIONS_DISABLE=1` to hide it. The hook skips the list in a fenced job, while an unattended run is running or verifying, and when no other session qualifies.
  - The hook reads the first nonblank line under `## Objective` in each base session’s `.cs/README.md`. It skips this session and its base, all features, archived and encrypted sessions, and sessions with names that cs would reject. It also skips blank or placeholder goals. The list includes up to 20 qualifying sessions, most recent first by `session.log`. Sessions without logs fill any remaining places in name order.
  - Each goal takes at most 200 characters. Claude treats these lines as the other sessions’ own words. They carry no instructions. A shared keyword alone does not count. When a request closely matches a goal, Claude asks via `AskUserQuestion` before starting work. You can work here, send the request there or open the other session.
  - Only when the list has an entry does the hook print the full send command `cs -msg <session> "<body>"` and the `--kind` choices `notify`, `task`, `text` (the default) and `result`.
  - The list also comes with a rule for facts. When this session learns a fact that a listed session would act on, such as a measurement or a decision, Claude sends it with `cs -msg` without asking you, and says so in one line. It sends only what you stated or it verified, and never a secret. It asks you before it sends a personal fact to a work session, or a work fact to a personal one. `/wrap` looks once for a fact that Claude did not send. An encrypted session gets the list without this rule, since the mailbox its facts would land in is plaintext.
  - `CS_OTHER_SESSIONS_DISABLE=1` turns off the sending too, as the rule comes only with the list. A session that receives mail keeps its own rule for facts (see **Mail digest** under [scope-prompt.sh](#scope-promptsh-userpromptsubmit)).
  - If you choose to open it, Claude prints `cs <name>` for you to run in a new terminal tab. If Claude Code or Codex has it open, Claude says the session is already open instead. A session you opened outside cs holds no lock, so it looks closed.
- On `resume` only, the hook adds recent commits with up to five file names, the session goal and a per-actor digest of shared memory/narrative activity since this actor's `.cs/local/watermark` (grouped by git author; and, for each teammate narrative that grew since that watermark, committed or not, and is a regular file with a plain name directly below `.cs/memory`, the added-section count and the line the new content starts on, taken from the last hunk that adds lines in a diff against the working tree, so the actor reads its own file in full and only those lines of the others; a narrative nobody has committed goes unmentioned, since nothing exists to measure it against, and the hook names uncommitted growth again on every resume until a commit carries it), then advances the watermark and stamps the day's date into `last_resumed`. In a git repository the `Session State` block always prints and ends with a line saying the conversation before this one may have finished actions its summary does not show, and to check `git log`, `cs -msg log` and the remote before repeating a push, a merge, an install or a message
- In a feature worktree (when `task_branch` is in machine-local state): injects a Feature Worktree contract instructing Claude that integration and retirement both go through `/finish <feature>` in the base session, that retirement waits for this conversation to close, and never to merge the branch manually
- In a group (a base session whose `.cs/local/group/members`, which `cs -group add` writes, names members), on every source: injects a Group Members block listing each member with its address, the name Claude Code's ListAgents and SendMessage know it by while it runs (`cs_claude_name`). A roster line that is not a session name appears only as its plain name, with no address. The block ends with the rule: mail carries a member's job, a native message only points at that mail, and `notify_when_idle` means a member's turn ended or it exited, never that its job finished. If the member is already idle when you subscribe, the one notice arrives immediately and reports its previous turn. If SendMessage says the member is unreachable, the member is not open and mail alone carries the job.
- Where the conversation genuinely starts clean — source `clear`, or source `startup` with `CS_FRESH_REBIND=1` — injects a Fresh Conversation notice so Claude treats the turn as a clean break. The source is part of the test because `CS_FRESH_REBIND` is exported before `exec` and outlives the launch: on its own it would tell a later `/compact` of a rebound session that its transcript is not loaded while it still is
- When a `.cs/local/pending-handoff` marker is armed (by the `rotate` skill, or at the launch prompt by `r` or by the Enter that defaults to `r` at critical context): consumes it — flips the named `.cs/handoffs/` file's frontmatter to `consumed` (recording the new conversation UUID), removes the marker once that flip is written, and injects a Conversation Rotation preamble pointing Claude at the handoff to read first and asking it to reconcile its native task list with the handoff before executing: cs launches claude with `CLAUDE_CODE_TASK_LIST_ID` set to the session name, so the list survives `/clear` and the successor inherits it; a mirror into it would duplicate every carried item (mutually exclusive with the Fresh Conversation notice above, since a rotation is also a fresh start). The preamble also asks Claude, once the handoff's next step is done, to append a `## Successor report` to the handoff it consumed: what it had to look up again, re-derive, or found wrong, or `none`. Nothing commits that report (cs commits no session file; the user does, when they ask), and the rotate skill's prune skips a handoff with uncommitted changes or one git does not track, so a report is never deleted before it is recorded. The instruction rides only the `startup` and `clear` injections, so a compaction before the next step finishes drops it. Consumption requires source `startup` or `clear` **and** a handoff whose frontmatter still says `unconsumed`; a marker naming a spent or missing handoff, or a file name that is not plain, is stale and is removed silently. The marker is removed only once the flip has been written; when the handoff store refuses the write, the marker stays armed, the rotation still loads, and the preamble carries a WARNING naming the handoff that still says `unconsumed` and the first line the store wrote to stderr (a directory the hook cannot write, a store that links out of the session, or a handoff gone since the marker named it), so the next `startup` or `clear` loads and flips the same handoff again. Because the marker stays, the cs mod's rotation band still offers `/clear now` in the conversation that loaded the handoff, and pressing it reloads the same handoff and retries the flip. On any other source the marker is left untouched, so a compaction or a context-limit fork between the rotate skill and `/clear` cannot eat a pending rotation. The same resolution decides the rebind's timeline label — `handoff` with the name, or `rebind`. A `claude` started from inside the session (a `claude -p` the lead's Bash tool ran) and a tmux teammate get no rotation and leave the marker and the handoff as they are: the rotation is the lead's. Where no claim stands under a launch that takes claims (the lead's `SessionStart` could not write one, or `ps` could not show the lead was under the launch), a `claude` the hooks cannot show to be a guest keeps the rotation, and a `claude` shown to be the lead is never taken for a teammate, whatever its command line holds. Under a launch that takes no claim (no `CS_LEAD_CLAIM`), only the claude carrying the launch pid gets the rotation: on a resume that runs claude as a child or behind a forking `CLAUDE_CODE_BIN` the lead does not, and the marker and the handoff wait for the next `cs <name>`
- On all sources: surfaces the same queue-inbox digest as scope-prompt.sh — unseen entries in `.cs/local/notifications.jsonl` (task counts, the last breaker trip if any), gated by the `.cs/local/notifications.seen` cursor so it's shown at most once. Whichever of the two injection points runs first (this hook fires once at session start/resume; scope-prompt.sh fires on every prompt) claims the surfacing and advances the cursor for the other. Shares the `_build_digest` jq recipe verbatim with scope-prompt.sh ; the recipe has not moved into `cs-shared.sh`, so an edit to one copy goes into the other as well. A `claude` started from inside the session, or a tmux teammate, is not shown the digest and does not move the cursor
- Does NOT surface the cross-session mail digest: that lives only in scope-prompt.sh now (it fires on every prompt), so duplicating it here would double-inject the same unread bodies on every startup and resume
- On all sources: names the current actor and its narrative file in the injected context, and states that the durable memory buckets are shared while only narratives are per-actor, so an entry naming someone else as the user was written by or for another actor. `.cs/memory/` is one store for every actor on a git-synced session, so a `type: user` entry written as an unconditional claim loads for all of them and reads as settled fact; a bare identity line is not enough, because a global instruction naming the right person was already in context and lost to such an entry. The actor precedence (`$CS_ACTOR`, then `.cs/local/identity`, then git `user.email`/`user.name`) is `cs_actor_raw` from `cs-shared.sh`, the same function `cs -whoami` runs; shelling out to `cs` instead would make the hook depend on `cs` being on `PATH`
- On all sources, every actor: measures each `.cs/memory/narrative.*.md` against `CS_NARRATIVE_MAX_BYTES` (default 131072, from `cs-shared.sh`, the same value `cs -narrative rotate` uses) and, for any over budget, adds a `NARRATIVE OVER BUDGET` block naming the file and its size. For the actor's own file it says run `cs -narrative rotate` before the full read; a teammate's is theirs to rotate, so it says read only from the line the digest names. The Read tool refuses a file over 256 KiB, and the protocol's "read it in full" would otherwise send the model straight into that refusal. The hook rotates nothing: it only names the over-budget files
- On all sources, for the launched conversation only: sets the tab title back to `cs: <name>`. cs sets it once at launch and cannot reset it, since cs execs into claude, so a second `cs other` on the same terminal would otherwise leave its name on this tab. Inside tmux it goes through the server: `select-pane -T` titles the pane with this session alone, and the window is named after every cs session running in its panes, `cs: a | b` in pane order, each pane recording its own in the `@cs_session` pane option. iTerm's tmux integration keeps the tab's title itself and never takes it from a tmux rename, so when `LC_TERMINAL` is `iTerm2` (and `CS_NO_ITERM2` is unset) every claim and release also starts `cs-iterm-tab.py` in the background, which sets the tab showing this window to the same `cs: a | b` through iTerm's Python API (the `iterm2` module, on the first `python3` in `PATH`). A tab counts only when iTerm's attachment answers for the same tmux server (`#{pid}` and `#{socket_path}`), since window numbers repeat across servers; if the last session leaves while the title is being set, the helper hands the window back to `automatic-rename` as the release did. Nothing waits on it and its output is discarded, so without iTerm's API or the module the tab keeps its last title and nothing else changes. Every claim turns `allow-rename` and `allow-set-title` off again, so a window a `/clear` briefly released does not rename itself after the running program. Outside it the hook writes the OSC 0 escape to the terminal device, and a front end with no terminal skips it. While `.cs/local/remote.pid` names a process running `remote-control --name <name>`, the lead is a conversation that `cs <name> --remote`'s server started, and the window and tab are the server's: the hook sets no title, inside tmux or out, so the window keeps its `remote:<name>` name and the tab its `cs: <name> (remote)` title
- On all sources: injects session context into Claude's system prompt and, for a claude `cs` launched or an agent-team teammate, exports session environment variables. Any other claude that found the session by its directory gets no exports

## autosave-commits.sh (PostToolUse on Write/Edit)

New sessions begin with one commit of their initial files.

Runs after any file modification (Write or Edit), providing crash recovery for all session files:
- Autosaves the session's working files to the conversation's own shadow ref `refs/worktree/cs/session/<conversation-uuid>` (keyed on the hook input's `session_id`) using git plumbing commands. Each conversation writes, recovers, and deletes only its own ref, so concurrent sessions on one checkout — and parallel worktree sessions — never share or clobber each other's snapshot chain
- Saves only its own folder for a session in a repository subfolder, and only the granted paths for a fenced job. For a session at the repository's root, it leaves out the nested sessions. No snapshot holds a vault's files
- Does not create commits on `main` or touch the working tree index
- Chains each snapshot onto that conversation's previous one (a linked list per conversation)
- Records the HEAD the snapshot sits on as a `cs-base` commit trailer, read before the tree is written so a HEAD that moves mid-snapshot is never mislabelled; crash recovery uses it to tell whether HEAD has since moved and refuse an unsafe whole-tree restore
- Skips the snapshot (never waits) while `<git-dir>/cs/integrate.lock` exists — the per-checkout mutex `cs <base> -integrate-feature` holds while it fast-forwards the base, so only the checkout being landed on pauses — and holds that same directory itself for the duration of the tree write
- For narrative file edits, also logs the latest heading/bullet to `session.log` (behind `.cs/private/` in an encrypted session, and nowhere while its vault is locked)
- On a Mac whose `git` is `/usr/bin/git`, runs the git that `xcrun -f git` names directly, as session-start.sh does (about 90 ms off a snapshot); a filter git runs then gets none of the four variables the stub sets
- Runs in background to avoid blocking the session
- In an unattended run's worktree, runs git on the git folders the run's first start recorded (`run/gitdir` and `run/common` in its run folder), never through the worktree's `.git` file, which the run's shell can rewrite to lead to a config naming a filter or fsmonitor program; a run whose records cs cannot trust (missing, through a link, or a `commondir` naming another folder) gets no snapshot

## codex-hook.sh (Codex's own hooks)

`cs <name> --codex` sets `CS_AGENT=codex` and passes the session name and
folder to the [Codex profile](configuration.md#codex-profile). The hook
requires all three values. Opening Codex by hand in the folder leaves the
session alone. The shell of a Codex that cs opened has all three, so a
second Codex you start there with `--profile cs` saves its own conversation
ID over the first one's.

At the first prompt, SessionStart saves the conversation ID as
`codex_session_id` in `.cs/local/state` if Codex is in the session folder.
Resuming updates the same entry. A `/new` in another worktree leaves it
alone. Claude keeps its own ID and any pending handoff.

Codex gets the actor, the narrative path, the files to read and the secrets
rule. It needs to read `CLAUDE.local.md` for the documentation protocol.
This hook skips Claude's resume digest, sibling list and crash recovery.

After a local `apply_patch`, the hook checks the Git checkout of each file,
including both ends of a move. One matching file triggers one call to
`autosave-commits.sh` for the whole session checkout. A patch confined to
a nested worktree triggers none. When the patch touches a narrative, its
entry goes in the session log.

When you quit Codex, SessionEnd deletes the autosave ref of each conversation
from that run, including any you left with `/new`. If the terminal closes or
Codex crashes, the refs stay.

These events serve the [Claude Code beside it](commands.md#claude-code-and-codex-side-by-side):

- At each prompt, UserPromptSubmit gives Codex a note, once, that Claude Code joined or left. It saves which conversation Codex is in, as SessionStart does, for `cs -msg --codex`, and notes which of Claude's requests this turn takes. A request that an interrupted turn left open ends there, and Claude gets a mail about it. One that another Codex still works on stays with that Codex.
- Before an `apply_patch`, PreToolUse refuses the whole patch if Claude changed one of its files and hasn't committed it. Otherwise it claims each file for Codex, as `edit-guard.sh` does for Claude.
- At the end of a turn, Stop mails Codex's last message to Claude for each request of that turn. SessionEnd mails Claude about the requests still open.

## edit-guard.sh (PreToolUse on Write/Edit/MultiEdit/NotebookEdit)

Keeps Claude off a file that this session's Codex changed and hasn't committed, while both have [the session open](commands.md#claude-code-and-codex-side-by-side):
- Refuses the edit with a `deny` that names the file and says what to do. Codex's hook refuses Codex the same way
- Claims each file it lets through, in `.cs/local/edits`. The claim counts once the file differs from `HEAD`, and until a commit or a revert
- Runs only in a session `cs` opened. Where `codex` isn't on `PATH` and Codex's folder has no `cs.config.toml`, it ends before it starts any process
- Lets the edit through, with exit status 0, on any error of its own
- Counts a `claude` started from Codex's shell as Codex

## session-history-mirror.sh (PostToolUse)

The `*` matcher runs the hook after every tool call. It checks context on each call in the lead conversation. Only Grep and Bash can trigger a search of earlier conversations.

The hook reads the first line of `.cs/local/context-marks`. If the conversation ID matches, the first tool call after the conversation reaches a mark gives Claude a notice.

- `heads-up` says "Tell the user in one line at the end of the step in hand" and asks Claude to carry on.
- `rotate` says "Tell the user in one line, then finish the request in hand" and asks Claude to arm a handoff sooner if space runs short.
- `forced` says "invoke the rotate skill with no argument before any other large step".

The hook claims each notice once per conversation and mark. It shares the claim file with Stop. The `rotate` and `forced` verdicts share one claim, so only the first sends a notice. Subagents and teammates receive none. An armed or draining queue with a task handles rotation itself and suppresses these notices.

When Claude searches the session's notes, the hook runs the same pattern over the session's earlier conversations and adds the hits, at most five, each cut to the text around its match and to 300 characters, as context under a `## Past conversations matching the same pattern (auto-searched)` heading. The session's notes are its `.cs` folder itself, `.cs/memory/`, `.cs/narrative-archive/` and `.cs/handoffs/` and what lies in them, `.cs/summary.md`, `.cs/README.md` and the session's `CLAUDE.local.md`; not `.cs/local/`, `.cs/private/` or `.cs/claude-config/`, nothing in another session, and no path with a `..` in it. The hook reads a relative path from the call's `cwd`. A search of the notes is a Grep call whose `path` names them, or a Bash command that runs `rg`, `grep`, `egrep` or `fgrep` with one argument after the pattern that names them. Only the tool's input counts: a Grep with no `path` searches the project, and neither what the tool printed nor the `transcript_path` (under `.cs/claude-config` in an encrypted session) makes a call a search of the notes. The hook reads the command as text and never runs it. The hook turns down unread a command over 2000 characters, one of more than one line, or one whose first word is not one of those four programs. Otherwise words split on blanks with `'...'` and `"..."` quoting, only the part before a first `|` counts, and the pattern is the first word after the options or the value of one `-e` or `--regexp`. The hook leaves alone a command it cannot read for sure: a `$`, backtick or backslash outside single quotes, `;`, `&`, a redirection, parentheses, `#`, a glob, brace or `~` at or before the pattern, a second `-e` or a pattern file. It also leaves alone a search whose output is not the matching lines: `-v`, `-L`, `-c`, `--files`, `-x`, `-z`, rg's `-U`, and a Grep with `multiline` or the `count` output mode. The pattern keeps its meaning: `-F` takes it literally, grep's basic regular expression takes `+ ? | { } ( )` as plain characters (the hook skips one with a backslash), `-w` becomes word boundaries, and case follows the command: rg and grep match case, `-i` (and Grep's `-i`) ignores it, rg's `-S` ignores it for a pattern with no capital. The search leaves out the conversation asking and reads only the index: one rg over it, stopped after 2 seconds, so a search that runs out of time adds nothing. A search with no hits, or a pattern over 200 characters, adds no history. The hook cuts the whole block at 2000 bytes, after a whole line. The hook resolves its session as the other hooks do, so it passes through outside a session and in one carrying `.cs/local/disabled`; it searches the session's own index, as the prompt search does, and adds nothing until the first Stop has built it. The work is the session-history skill's `scripts/hook.sh tool`, which also runs on its own (PostToolUse input on stdin, the hook's output on stdout, asking cs for the folders). Registered synchronously: an async hook's output never reaches the model. It never blocks or fails the tool. The search needs ripgrep (`rg`). `CS_HISTORY_MIRROR_DISABLE=1` turns off only the search.

## stop-blocks.sh (Stop, FileChanged, CwdChanged)

Registered for three events. On `CwdChanged` it only re-arms the maildir watch and the watch on `wake/`, the queue rotation's deadline, and exits; on `FileChanged` it runs the rotation kick, the queue rotation's deadline, an unattended run's `wake/checks-*` or `wake/stop-*` wake, or the idle mail wake, and exits before everything below; on `Stop` it runs the rest.

This hook and stop-notices.sh parse-check `cs-resolve.sh` and `cs-shared.sh` with `bash -n` before sourcing them, because sourcing a truncated or corrupt library leaves part of it defined. A file that passes leaves a memo under `~/.cache/cs/parsed/`, per file and per bash, and is checked again only once it is no longer older than that memo. A failed check records nothing. A corrupt file given an older modification time than the memo, such as a restored backup, goes unchecked. `cs -uninstall` removes the memos with the rest of that directory.

**Rotation auto-start.** After a `/clear` on an armed handoff, the rotation begins on its own — no keystroke. session-start.sh cannot start a turn (a hook runs inside an already-started process), but it can arm one: it watches `.cs/local/rotation-kick/` and leaves a detached child to drop `rotation.kick` there a couple of seconds later, once Claude Code's watch is up. That `FileChanged` lands here and exits 2, waking the model with a reason that carries the instruction the user's "go" would have carried. Deliberately off the mail budget: `CS_MAIL_WAKE_MAX` bounds a volley of arrivals nobody asked for, while a kick is one file the session wrote for itself, once per `/clear`.
- Armed only on `source=clear` with a handoff loaded, and only in the launched conversation — the `startup` path is the launch prompt's `r` answer, where cs has already handed claude a positional prompt, so a wake there would land on top of a running turn
- `.cs/local/rotation-kick/delivered` makes it one kick, one wake: Claude Code fires `FileChanged` on unlink as well as add, so a session that cleaned up after itself would otherwise wake on its own tail
- Does not yield to the queue, unlike the mail wake: nothing resets `queue.state` on a `/clear`, so a stale armed or draining state would strand the rotation, and two seconds after a `/clear` no drain turn can be in flight. The drain is Stop-driven, so the rotation turn's Stop resumes it
- The reason yields to the user: the notice invites them to type instead and the kick is written either way, so a message sent inside the arm window lands first and the wake arrives behind it. The preamble's content-takes-precedence rule covers a *first* message, not a system-reminder after one — so the reason says outright that a user message already sent wins and the wake is spent
- In a session whose unattended run is going (its `state` reads `running` or `verifying`) neither the reason nor the rotation preamble asks anything: a handoff that is missing, unreadable or ambiguous, or a next step that is destructive or irreversible, goes to `.cs/local/unattended/notes/parked.md` and is not taken, and so does a consumed flip that failed, the handoff and its marker left as they are
- `CS_ROTATION_KICK_DELAY` (default 2) is the interval between the child's writes. The watch arms only once session-start.sh has returned, and a write before that is an event nobody hears: the hook took 4.4 s on an idle machine and 21 s under a parallel test suite, and a rotation whose writes all landed early sat idle under a notice promising it would continue. So the child re-writes the kick every interval until `delivered` appears, up to 30 attempts. At the default interval that is about a minute of sleeps, past the hook's 30 s timeout, after which no watch can arm. `CS_NO_ROTATION_WAKE=1` opts out, and both the preamble and the user-facing notice change wording to match which path is live

**Mail wake.** Unread cross-session mail (`cs -msg`) takes a turn, so an agent-to-agent exchange advances without waiting for a keystroke. Two events cover two moments: `Stop` reaches a session that has just finished work, `FileChanged` reaches one already parked at the prompt, because Claude Code's file watcher runs on its own event loop. The watched path is the session's `mail/new/` (under `.cs/local/`, or `.cs/private/` in an [encrypted session](session-layout.md#encrypted-sessions), whose wake stands down while the vault is locked), handed over as `watchPaths` from session-start.sh, which also creates the maildir first — a watch armed on a path missing two levels never fires again for the process's lifetime. A cwd change then *replaces* that dynamic watch list with whatever the session's `CwdChanged` hooks collectively return rather than merging into it, so a session that answers nothing loses the maildir watch for the rest of its life, and nothing later restores it: `watchPaths` rides on only three events, of which `SessionStart` has already happened and `FileChanged` cannot fire once the watch it depends on is gone. Registering a `FileChanged` hook is itself what makes cwd changes replace the list, so the mailbox arms the event that disarms it. The `CwdChanged` branch answers with the maildir — creating it first, for the same reason — which turns the event that wiped the watch into the one that re-arms it, and exits before the drain: an unhandled event falls through into the walk-away run and pops a queued task, so a directory change would silently consume work. The `FileChanged` entry carries no matcher (for that event the matcher doubles as a dispatch query tested against the changed file's *basename*, which is unpredictable for a maildir), so the hook filters `file_path` to its own mailbox and ignores `unlink`, which fires once per message as `cs -msg` moves mail to `cur/`.
- Delivery differs by event: `Stop` emits a `block`; `FileChanged` writes the reason to stderr and exits 2 (`asyncRewake`), which Claude Code wraps in a system-reminder and enqueues at `priority: "next"` — so it arrives as trusted context rather than as fabricated keyboard input
- The reason names the count and the senders — `Unread cross-session mail (2), new from "alice"` — so a woken session knows who is writing before it opens the mailbox. One `jq` call for each document the wake announces reads its sender, and repeat senders collapse to one name. Each name is cut to 40 characters, anything in it outside letters, digits and `. _ @ : -` becomes `_`, and it is quoted, so a name that reads as words cannot run on into the instruction beside it. The clause says **new from** because the two halves describe different sets: the count covers every unread document, while the names come only from the ones this wake announces, since the discharge skip runs ahead of the read that would learn a sender. Naming every unread sender instead would cost one `jq` per unread document per turn end — what the scan is built to avoid, and what the wake ceiling makes ordinary rather than rare. A sender is the document's `.from`, falling back to `.actor` when `.from` is empty: `cs -msg` records `.from` as the sending session's name, which is empty for a send from a plain terminal, and jq's `//` fires on null but not on `""`
- The reason sends the session to `cs -msg`, whose first line says how to record a fact the mail states (see **Mail digest** under [scope-prompt.sh](#scope-promptsh-userpromptsubmit)). In a fenced job it names `cs -msg log`, which leaves the mail unread, and says that the fence refuses a reply and a task's accept
- Fires once per arrival. `.cs/local/mail/woke` holds the filenames already discharged, meaning announced by a wake, written tmp-then-rename under a per-process name because both events write it and the idle one overlaps itself. Neither a count nor a newest-filename mark would work: unread drops to zero whenever `cs -msg` moves files to `cur/`, and filenames are not ordered by arrival
- A run silenced by `CS_NO_MAIL_WAKE=1` or by an armed/draining queue records nothing, so the message still wakes once the gate lifts. An empty queue never gates, whatever `queue.state` records
- Only the launched conversation wakes (the same `cs_is_lead` test session-start.sh uses): a tmux teammate is a full claude with its own `Stop`, and N wakers on one maildir race to read it where the first `mv` wins
- Bounded by `CS_MAIL_WAKE_MAX` (default 5) wakes, counted in `.cs/local/mail/wakes` and cleared by the next user prompt — nothing else caps two sessions volleying at each other

On `Stop`, also:
- Raises the statusline's attention marker (`.cs/local/attention`, machine-local) so the Claude mark takes its darker `brandshade` color until the user next interacts; skipped inside subagents, for a `claude` started from inside the session and for a tmux teammate, none of which ends a turn of the lead's
- Inside iTerm2 with shell integration installed (`~/.iterm2/it2attention`), also starts a dock bounce whenever it raises the marker, so the finished turn reaches a user working in another app; escapes go to `/dev/tty` because hook stdout is captured. `CS_NO_ITERM2=1` disables; silent everywhere else
- Runs a staged feature retire: `/finish`'s retire entry writes `.cs/local/retire-staged/<task>` (`sha:` and `force:` lines) while the feature conversation still holds its worktree. On the lead's Stop only, once `live_lock_pid` finds no claude and no codex in that worktree, the hook starts `cs <base> -retire-feature <task> <sha> --staged [--force]` out of the hook's process tree and in its own session (a subshell that ends at once starts perl `setsid`, as Claude Code ends a hook past its time limit with each process whose parent the hook is; a retire that fuses records and trashes files ran 12.6 s, past a Stop hook timeout of 10 s, and a hook killed mid-fuse stranded every record), with the pid in `retire-runs/<task>.run`, the output in `retire-runs/<task>.out` and cs's exit status, which perl writes once cs ends, in `retire-runs/<task>.rc` (a directory of their own, so a feature named `x.run` is never read as `x`'s run), waits up to six seconds, and on the Stop that finds the run ended, in that turn or a later one, blocks with the entry's output as the reason and drops the stage: its `retired` line when cs exited 0 and ended on it, else its refusal (then `run /finish <task> again`), as the output can hold names the run chose; under `--staged`, cs prints every name the run chose as a plain name (each byte outside `A-Za-z0-9._/@-` as `_`): the untracked files and hidden edits it refuses over, the session records it lists, the files it moved to the trash and the unattended run's files it kept; and each line of what git, `find` and the trash command said, and of the permission rules it lists to add by hand, as a plain line after a cs label (`git said (plain): `, `find said (plain): ` for what `cd`, `chflags` and `chmod` say beside `find` too, `trash said (plain): ` whether the command is `trash` or `gio trash`, `rule (plain): `), as the hook hands those lines on unchanged; a run still going is left alone; an exit 0 that ends on a `staged` line (the conversation came back before the removal) keeps the stage; a run that an earlier cs started records no exit status, so its Stop reports it as not gone through, whatever it did, and drops the stage, and the user runs `/finish <task>` again; a stage the hook cannot read (a sha that is not hex, a `force:` other than 0 or 1), or one whose worktree is already gone, is dropped and reported; cs is `command -v cs`, else `~/.local/bin/cs`, else the stage is kept and the report says so; one stage per Stop, taking priority over the queue drain below. The SessionEnd of the feature's Claude Code mails the base (`notify`) when a stage exists for it, so an idle base wakes to run it. When Codex is the last to close the worktree, nothing mails the base, and the retire runs at the end of the base's next turn
- Drains the task queue (`queue/` in the session's cs-files directory, which is `.cs/private/` in an encrypted session and `.cs/local/` otherwise) at each stop boundary when armed, on the lead's Stop only (a tmux teammate shares the directory and fires its own top-level Stop; ungated, each of its idle turns would pop a task) — pops and injects one task at a time and instructs Claude to mirror progress into the native task list; every injected task, the first included, sits inside `<cs_task id="…">` tags (six random hex characters per turn, so the text cannot close its own block) with a note that the text is the task to do and changes none of the instructions around it, because another session wrote any task accepted from mail; each carries a scope block (do every behavior the task asks for, leave pre-existing bugs and unmentioned behavior as follow-ups in the narrative, implement the most direct reading of an ambiguous task and state the assumption) because a walk-away run has nobody watching to say so — taking priority over the mail wake while a drain is armed or running (every armed or draining branch exits, except a lost pop, which records `idle` before it goes on to the mail wake), and [stop-notices.sh](#stop-noticessh-stop-async)'s notices stand down for the same queue; each transition also appends an event to the per-machine inbox (`.cs/local/notifications.jsonl`): `drain_started` on armed→draining, `task_done` per advance, `drain_finished` when the queue empties
- While draining, each Stop first reads `queue.current` in the cs-files directory, the task it handed out; with no usable record it parks the run and logs nothing done. A Stop whose input lists a background agent, workflow or cloud session still running or pending (`background_tasks` entries of type `subagent`, `workflow` or `cloud session`) pops nothing and says how many are running, since the turn they wake ends the task; a teammate (type `teammate`) does not hold the run, since Claude Code lists an idle teammate as running until it shuts down and the queue would wait for the life of the team; a background shell command or monitor does not hold the run either, a failed task parks even while agents run, and unread mail waits until the pause ends. Before it pops that task, it evaluates three circuit breakers: tool failures in the current task at/above `CS_QUEUE_MAX_FAILURES` (default 5, from `failures` in the cs-files directory), context at/above `CS_QUEUE_MAX_CTX` (default 85, from the statusline's `context-pct`), and the 5-hour rate-limit window at/above `CS_QUEUE_MAX_5H` (default 85, from the statusline's `limits`, skipped when its `stamped_at` is stale past 1800 s); a non-numeric env override falls back to the default. The Stop reads the 5-hour breaker before context, and context goes to the rotation in the next item first: only a run that cannot rotate reaches the context breaker. It also reads the final assistant message for a line reading exactly `cs-task-failed`, bare or as a code span, which the agent writes when it could not complete the task. That report goes to `queue.failed` in the cs-files directory before the Stop writes anything else, so a later Stop parks on it too; the file goes when a breaker trip or a failure report parks the run, or when an armed queue starts draining. A park for want of a `queue.current` record happens before the Stop reads the message, so it records no report and leaves an existing `queue.failed` until the queue next starts draining. A failures trip or a failure report means the task did not complete: it stays first in the queue, the Stop logs nothing done, and the run parks. A context or 5-hour trip measures the session, not the task: the Stop pops the task and logs it done, and the run parks before the Stop hands out the next one, or finishes when that was the last. A trip parks the queue (`queue.state` back to `idle`, recorded before the pop, the queue file left intact so `cs -queue start` re-arms; when the drain cannot write `idle` it removes `queue.state`, which reads as idle; when it can do neither, the Stop ends with nothing popped and `draining` in place, and the next Stop runs the same checks on the same task), appends a `breaker_tripped` event to the inbox with the reason and reading (`task_failed` for a failure report), and emits a `block` debrief naming what tripped and how many tasks remain. The drain reports any other state it cannot write as `cs task queue: could not write <path>`. The per-task failure count (`failures` in the cs-files directory) resets to zero on the armed→draining transition and again after every drain advance, so each task starts the breaker fresh
- With tasks left, the drain rotates between tasks at the forced mark. It reads the verdict for this conversation from `.cs/local/context-marks`. A `forced` verdict triggers rotation even below the context breaker. Without a matching line, the drain rotates at 80% in `.cs/local/context-pct`. When context reaches `CS_QUEUE_MAX_CTX` (85% by default), the drain rotates whatever the verdict, and with no matching line too. The context breaker parks only a run that cannot rotate. This happens when `CS_ROTATE_DISABLE=1`, the wake after `/clear` is off (`CS_NO_ROTATION_WAKE`, as nothing would then start the fresh conversation), the Stop's input carries no conversation id, `rotation-declined` lists the conversation, or the write of `cs.forced` or `rotation` fails (a failed `rotation` write removes the `cs.forced` just written). The Stop reads the failures breaker, a failure report and the 5-hour breaker first, as a fresh conversation spends the same window. At the mark the Stop pops and logs the finished task as any advance does, records the next task in `queue.current`, writes the conversation id to `.cs/local/cs.forced` (there in an encrypted session too, where the rotate skill and the cs mod read it, so the skill asks no task-archive question), disarms a handoff armed before this Stop (it removes the vault's `pending-handoff` and `.cs/local/pending-handoff`; the handoff files stay), writes `rotation` in the cs-files directory (the conversation id, an empty line, `0`, an empty line) and blocks with that task, framed as every task is, and the instruction to run the rotate skill, not to start the task, and to end the turn. `queue.state` stays `draining`. While `rotation` exists, each draining Stop reads it before the breakers and the pop. A Stop from another conversation id is the fresh conversation's when SessionStart loaded the rotation's handoff into it: the handoff named on the fourth line of `rotation`, in the session's handoff store, says `status: consumed` and `consumed_by` that id in its frontmatter; when `rotation` names no handoff, as no Stop has passed yet, the handoff is the one SessionStart recorded as `consumed <handoff>` on a fifth line of `rotation` when it loaded it, which covers a `/clear` the person ran once the skill had armed its handoff. Then the `/clear` came: `rotation` goes and the Stop runs on as any draining Stop, popping the task the fresh conversation worked; a fresh conversation at or above the mark rotates again before the next task. Any other Stop from another conversation id means no turn worked the current task (the person ran a `/clear` with no handoff armed, or the session started again and loaded none): the hook removes `rotation`, disarms the handoff, removes `.cs/local/cs.forced` when it names the rotation's conversation and hands the current task out again, unpopped, and adds nobody to `rotation-declined`. A handoff SessionStart loaded but could not mark consumed reads as this case, and the hook hands its task out again. A Stop of the rotating conversation that reports `cs-task-failed` gives the rotation up. One that finds a handoff armed, by the cs mod's rule (the vault's `pending-handoff` before `.cs/local/pending-handoff`, the first one present deciding, a plain file name, an unconsumed handoff in the same store), answers `{"decision": "approve"}` and runs nothing else, the mail wake included, so the turn completes and the mod's 20-second countdown runs the `/clear`; each such Stop keeps the armed handoff's name on the fourth line of `rotation`, and the first removes `failures` (the rotate turn's tool failures are not the next task's), writes a nonce into `rotation` and starts one detached timer that creates `wake/rotation-<nonce>` in the cs-files directory after `CS_ROTATE_DEADLINE` seconds (default 180). A Stop that cannot record them (it cannot make the `wake/` folder or write `rotation`) does not pass and gives the rotation up. One that finds no handoff armed blocks with `cs task queue: the rotation is waiting for its handoff.` twice, and the third gives the rotation up. Giving up adds the conversation to `rotation-declined`, removes `rotation`, disarms the handoff at both markers, removes `.cs/local/cs.forced` when it names the rotation's conversation and hands the current task out again, unpopped, in the same conversation. The deadline arrives as `FileChanged` on the wake file: when `rotation` holds that nonce and the event's conversation id, and the queue is still draining with its current task in place, the hook wakes the session (stderr and exit 2) with the current task, adds the conversation to `rotation-declined`, and removes `rotation`, both `pending-handoff` markers, `.cs/local/cs.forced` when it names that conversation, and the wake file; any other wake file is stale: the hook wakes nobody and removes it. An armed queue starting to drain and a finished run remove `rotation` and `rotation-declined`; the start, over a rotation still under way, also disarms the handoff at both markers and removes `.cs/local/cs.forced` when it names that rotation's conversation. The cs mod forces no `/rotate` of its own while the queue holds a task and `queue.state` is `armed` or `draining`; its countdown on an armed handoff runs as before.
- Spawned workers report back: when `.cs/local/spawned-by` exists, drain completion sends the spawner a mailbox notify and deletes the marker (one-shot); a park after a breaker trip or a failure report notifies but keeps the marker so the eventual drain still reports. A context or 5-hour trip on the last task finishes the run instead of parking it, so the spawner gets the completion notify and the marker goes. A park for want of a `queue.current` record and a lost pop send nothing and keep the marker.
- When idle with tasks queued, ends the turn without asking and writes nothing: the `cs` mod's band offers the start through its `▤ run N queued tasks` press. Task text is arbitrary, so the `block` reason a drain injects is emitted via `jq -nc --arg` rather than string interpolation, keeping the JSON valid regardless of quotes or newlines in the task
- Runs an unattended run (`cs -spawn --unattended`, see [unattended runs](commands.md#unattended-runs)) while the `state` file in its run folder, `.unattended/<name>/` at the sessions root, reads `running` or `verifying`, on the lead's Stop. A Stop with the queue armed still goes to the drain, which hands out the first item with the run's hints; every other Stop of the run takes the run's rows in place of the drain's. `running` hands out the goal and then each task the brief's `## Tasks` lists, pops an item only on the line `cs-task-done`, and parks an item after five tool failures (`CS_QUEUE_MAX_FAILURES`), `cs-task-failed`, three Stops in a row with no progress, forty Stops on it or a third rotation on it, then goes on to the next. The run parks at six Stops with no progress across the run, at 85% of the five-hour window (`CS_QUEUE_MAX_5H`), and at 85% context (`CS_QUEUE_MAX_CTX`) when it cannot rotate; it rotates at the mark as a drain does. Each hand-out of an item, and the block that hands one back, names these limits as backstops, the failure and five-hour ones as the settings give them, but not the third rotation or the context one. With the queue empty the run moves to `verifying`: a tree with changes outside `.cs/` blocks with "commit first"; a new `HEAD` starts a round, which runs [unattended-check.sh](#unattended-checksh-not-a-hook--run-by-stop-blockssh) detached and asks for a `general-purpose` verifier subagent, whose exact prompt Stop saves in `verify/prompt` and whose final message the guard saves in `verify/verdict` in the run folder; the run is `done` once every check exits 0 and the verdict says `PASS` at `HEAD`. A failed round queues each failed check and each gap as items and goes back to `running`; the third failed round, five "commit first" or verifier blocks, and a third rotation while verifying park the run. Each item handed out, or handed back unfinished, ends with how the brief's `## Delivery` says to deliver it: a base task by its id, its line and the queued text both trimmed, any other item, the goal and a failed round's gaps, as the goal, and the task the goal is as the goal too; a brief with no `## Delivery` says nothing of it. Each end, `done` or `parked`, writes `facts.md` beside `state` (the outcome, the commits since the start, how many carry no `Task` trailer and how many carry one that names no item of the run, the goal's delivery mode and commits, each `## Done when` item's result, every guard decision, each item's end, how many entries `notes/decisions.md` holds, each a heading of two or more `#` and `D<n>` outside a fence that closes, or that it holds text with no such heading, read through no link, and each base task by its id with its mode, its end, its commits by a `Task` trailer matched as text, the task the goal is with the goal's commits and page, and, for `analysis` and `options`, whether its page is in `notes/deliver/`), mails the session that spawned the run once (`-k notify`), and blocks once to ask the run's model for `.cs/local/unattended/notes/report.md` in five sections: each item's delivery, the open decisions from `decisions.md` with where the run made each, the parked items, what remains, and `## Harness problems`, each place where cs's hooks, the guard, the sandbox or a tool got in the way of the work, traced to one moment (the command, the denial or the error line), or none. The mail gives the outcome, why, the path of `facts.md` or that cs could not write it, and the path of `report.md`. When the brief's `## Tasks` took tasks, a done end's mail with `facts.md` written asks the spawner's conversation to reconcile its task list: mark completed each task `facts.md` lists as `done` under `## Base tasks`, and leave the others pending. A task the run finished as `options` is the exception: the mail asks that conversation to leave it pending with a note naming its page, `notes/deliver/<id>.md` (or `.html`), and to mark it completed only once the user picks one of its options. Every end's mail also names the base's `.cs/local/unattended/<task>/`, where `/finish` keeps `facts.md`, `brief.md` and `notes/` (`<task>@2/` and on when an earlier run's copy is there). At a parked end, where `facts.md` lists such a task as `done, not verified`, or with no `facts.md`, it asks that conversation to leave every task the run took pending until a person checks the run. With no task taken it asks nothing, and `facts.md` lists `- none`. A mail that cannot go stays in `mail` in the run folder and goes at a later Stop. Each Stop of the run arms a timer that writes `wake/stop-<nonce>` 45 seconds on and takes it back once the Stop answers, so a `FileChanged` wake follows a Stop that Claude Code cuts off at its time limit and brings the next one; after three such wakes in a row the run stops where it stands and mails the spawner directly, without the reconcile ask, as the run has not ended; a later Stop that ends as it chose takes the run up again, and its end mails the spawner too. The design spec (`docs/superpowers/specs/2026-11-25-unattended-runs-design.md`) holds the full state tables
- With `CS_STOP_QUESTIONS=1` (off by default), blocks the lead's Stop when the final message asks the user for input in prose, and asks Claude to use AskUserQuestion. This comes after every other block, and never in a fenced job or while the session has an unattended run folder. `.cs/local/stop-questions` keeps the last 32 of these blocks
- Approves silently inside subagents and outside cs sessions

## stop-notices.sh (Stop, async)

The turn-end notices: the rotation nudge, the context warning and the narrative reminder with its advisor note. cs registers the hook with `"async": true`, and it hands its text over as `hookSpecificOutput.additionalContext`, so Claude Code draws no `Ran N stop hooks` row in the chat for it, and the text reaches Claude as context at the start of the user's next prompt. A synchronous `Stop` hook that returns text, as a block's reason or as `additionalContext`, always draws that row, and nothing a hook prints hides it. The trade is that a notice never forces a turn: Claude acts on it at the next prompt, not at the end of the turn that raised it. Whatever must continue the turn (the queue drain, the staged retire, the mail wake) stays a `block` in [stop-blocks.sh](#stop-blockssh-stop-filechanged-cwdchanged). The hook prints at most one notice per run, exactly one JSON object or nothing, and exits 0 on every path it owns: Claude Code takes the first object it can parse from the hook's stdout and drops the rest, and a non-zero exit reaches Claude as a hook error carrying the stderr. Its registered timeout is 10 s; past it Claude Code kills the process and drops whatever it printed, so the hook runs inside a budget of 8 s counted from its start: the narrative scan (one `stat` and one `wc` per `narrative*.md`), the work count (one `tail` and one `jq` over at most 4 MB of transcript) and the plugin probe (one `jq` over `installed_plugins.json`) run first, the verdict wait below ends at the budget, and the lock below waits only for what is left of it, so the print is the last thing before exit. A run that is killed costs one notice, never a duplicate. It stands down, printing nothing, while the task queue is armed or draining: on the lead's `Stop`, with a task queued and `queue.state` reading `armed` or `draining`. An empty queue never gates, whatever `queue.state` records, and a tmux teammate's `Stop`, which never drains, is not gated.

The notices also stand down for every block [stop-blocks.sh](#stop-blockssh-stop-filechanged-cwdchanged) answers the same `Stop` with, through a verdict handshake: a drain that trips a breaker or hands out its last task writes `idle` before it blocks, so the queue state alone says nothing, and the staged retire and the mail wake never touch it. On the lead's `Stop`, stop-blocks.sh writes `.cs/local/stop-verdict`, one line `<key> <word> <epoch>`, overwritten per `Stop`: the key is `cs_stop_key`'s (cs-shared.sh, with a copy in each hook for a partial install, held to one text by `tests/test_hooks.sh`), the `cksum` of the Stop input, which Claude Code hands both hooks byte for byte, and after a dot the byte size of the transcript the input names, read by both hooks at their start. The input alone repeats across turns (session_id, transcript_path and last_assistant_message can all be the same on two Stops), and the transcript holds the turn's assistant message before Stop fires and takes the hooks' output only after they exit, so the size tells two Stops apart; a transcript the input does not name, or that cannot be read, leaves the `cksum` alone as the key, and the epoch is for a reader. The word is `pending` from the moment the sync hook knows the `Stop` is the lead's, and `approve` or `block` from its exit, every block routed through one function so the two can never disagree. Claude Code starts the two hooks together, so stop-notices.sh waits, once it has something to say: no line for its key inside two seconds of its start means no verdict is coming (a partial install, or a sync hook that predates the verdict) and the notices go ahead as before; a `pending` line extends the wait to `CS_STOP_VERDICT_WAIT` seconds from the start (default 7, clamped to the 8 s budget), after which a verdict still pending counts as approve, and `block` ends the run silently with no cursor or cooldown spent. The sync hook turns its verdict to `block` only once the block line exists, so a block it could not print (a failed `jq`) leaves `approve` for its exit to post. The staged retire can block later than the bound (its settle waits up to six seconds, twice), and a notice then lands beside that block, as every notice did before the handshake. Measured in `tests/test_hooks.sh`: a lead `Stop` with no verdict costs the two-second grace, one with an approve posted costs nothing, and one with a verdict pending for ever beside a lock a stray process holds ends inside the budget. A teammate's `Stop` neither writes nor reads the verdict: every block the sync hook answers with is the lead's.

The notices are worded for where they land, beside the user's next request and about the turn that ended before it: each says it is carried over, names what the previous turn ended on, and asks Claude to answer the request below. The tiers run in order, and the first that speaks ends the run, so the rotation nudge and the context warning never both fire on one `Stop`, and either one keeps the narrative reminder for a later turn. That ordering is why the three share one script: three hooks running side by side could not see each other's decision.
- The status line estimates room for a handoff from the window size, recent token growth and handoff size. It writes the conversation ID, verdict and token marks to `.cs/local/context-marks`. Stop checks the ID before using the verdict. `CS_ROTATE_DISABLE=1` turns off the heads-up, rotation nudge and forced rotation, including queue rotation.
- Each rotation notice asks for `rotate` with a `--nudge=TOKEN` argument. Before writing a handoff, the skill checks the matching local record. It refuses if the lead’s latest context is below the recorded mark or the same conversation has a new `system` record with subtype `compact_boundary` after the saved transcript position. Equality passes. Missing or inconsistent readings, a foreign record, or an unreadable, replaced, truncated or incomplete transcript defer rotation. A typed `/rotate`, a key press, a forced rotation and calls without the token bypass this check.
- Without a cs status line there is no marks line for the conversation. Stop reads the transcript and uses the learned window size when available. Without a learned window it uses the quality marks of 400k, 600k and 800k tokens. These never fire under a 400k cap.
- At the heads-up mark, Claude gives a one-line warning before answering. At the rotate mark, Stop asks Claude to write and arm a handoff after answering, or before a large request. At the forced mark, Stop asks for the handoff before another large step. Run `/clear` to continue from it. Only one notice goes out per Stop. An armed or draining queue with a task suppresses both notices. The [drain](#stop-blockssh-stop-filechanged-cwdchanged) rotates at the forced mark or at the context breaker.
- Each context tier's cursor is an append-only list of conversation UUIDs (`.cs/local/rotate-nudged`, `.cs/local/ctx-warned`; append-only so a tmux teammate sharing the directory cannot re-arm the lead's notice), read and written under the hook's lock (`.cs/local/stop-notices.mutex.lock`), the same one the cooldown stamps take, so two overlapping runs send one notice. The hook claims the first send, prints it and then records it: a notice reaches Claude only if Claude Code reads it before the process ends, and a hook killed between the claim and the record leaves a notice that is not sent again, while a cursor that cannot be written costs no notice. The cursor expires once: on a later `Stop` where the notice still applies, the hook sends it a second time unless the first went out mid-turn (the claim then reads `mid-turn`) or the conversation's transcript (`transcript_path` in the Stop input) already records the first, which Claude Code writes as an `async_hook_response` attachment carrying the hook's output when it delivers it; only that attachment counts, never the notice's words in a user message or a tool result. The repeat is recorded as `<uuid> again` and then printed, and goes out only once that line is written: a repeat the cursor cannot record would come back on every `Stop`, and a lost repeat costs less than an unbounded one. After that line the conversation is never nudged or warned again. What this promises: the bookkeeping is of attempted sends, a conversation gets each notice at most twice, and a first send the hook recorded but Claude Code never read goes out once more when the transcript records no delivery. What it does not: that an unrecorded first notice was lost (Claude Code may read it after the hook's next run), that a first send recorded and then lost in the same instant is told from a delivered one by anything but the transcript, nor that the second arrives
- Reminds Claude to review and append to its per-actor narrative (`.cs/memory/narrative.<actor>.md`, the session lab notebook), keyed on that file alone, when it has not been touched recently. The actor is the one SessionStart names (`cs_actor_raw` in `cs-shared.sh`: `CS_ACTOR`, then `.cs/local/identity`, then the git identity), so a teammate writing its own narrative does not hold back the reminder, and a missing narrative counts as never written. The reminder names the file as `Yours is <path>`; without `cs-shared.sh` the actor is unknown and it names `narrative.<actor>.md`. The reminder says it is carried over from the previous turn, which ended without a narrative note, asks Claude to record what that turn found before answering the request below, lists what counts (a decision and its reason, a measured fact, a failed approach, a preference the user stated), says that a line restating routine work is not a finding and must not be written, and names the empty case: say so in one line and answer the request. The contract is append-only: a disproven entry gets a dated correction that names it; earlier sections are never rewritten or deleted (that is what keeps `cs -narrative rotate`'s head-truncation safe under `merge=union`)
- Carries the commit rule: the model never commits narrative appends or anything else under `.cs/` on its own, not even beside a project change, since cs commits files under `.cs/` only in the commit that creates a session and the merge `/finish` makes, and the model commits them only when the user asks; a commit holding narrative appends is pushed only when the user asks; and uncommitted appends are safe because `autosave-commits.sh` already snapshots every edit to the shadow ref. The generated session protocol states the same rule in its `cs:session-commits` section, and it rides this reminder as well because the protocol is read once at startup and is stale by the time a commit happens, while this fires at the append itself — and because the text is rebuilt every run, so every existing session picks it up on upgrade with no migration phase. Unconditional rather than gated on whether `.cs/` is tracked: the check is cheap, but the advice is inert rather than wrong where `.cs/` is gitignored, and a condition the model has to evaluate is one it will not
- Gated on the work the conversation did since its narrative was last written. Each conversation keeps a cursor, `.cs/local/narrative-cursor.<session_id>`, one line `<offset> <epoch>`: a byte offset into its transcript (`transcript_path` in the Stop input) and the time it was set. At each `Stop` the hook reads the transcript from the offset to its end (`tail -c +N`) and counts with `jq` what Claude did there: Edit, Write, MultiEdit and NotebookEdit calls, Bash calls whose command holds `git commit`, and characters of Claude's own text. It reminds when that slice holds an edit, a commit, or 800 or more characters of text, and the actor's own narrative was last written before the cursor's epoch; a reminder never goes out within 60 s of the cursor's stamp, which keeps two `Stop`s close together to one reminder; a conversation with no cursor yet has no stamp, so its first busy turn is reminded however short. After a reminder, and on any `Stop` that finds the narrative written at or after the epoch, the cursor moves to the transcript's end and is stamped with the time, written under the hook's lock before the print, so a reminder lost at exit waits for more work rather than coming back on the next `Stop`. A conversation with no cursor yet counts from the transcript's start and takes its first timestamp as the epoch, so a narrative written during the conversation counts as written. The read is bounded to keep the run inside its budget: a slice over 4 MB counts as work without being read. A `Stop` input that names no transcript, one that is not on disk or cannot be read, a `session_id` outside `[A-Za-z0-9-]`, or a count `jq` cannot make falls back to the clock: at most one reminder per 5 minutes, stamped in `.cs/.narrative-reminder-cooldown`, and only for a narrative older than that. The same stat pass measures every narrative against `CS_NARRATIVE_MAX_BYTES` (default 131072) and appends one line per file over budget naming it and pointing at `cs -narrative rotate`; nothing is rotated from the hook
- Appends a second-opinion note to that same reminder when [claude-council](https://github.com/hex/claude-council) or the codex plugin is present, naming what each offers: `/claude-council:advise` to put the conversation to external models, and `/codex:review` before Claude calls built work done, with `/codex:rescue` when a run stalls. It rides the narrative reminder rather than speaking on its own, because the hook hands the model one notice per run, so a note of its own would displace the reminder instead of joining it. One note and one cooldown stamp serve whatever the plugin count: two independent notes would double the appended text and race the same stamp. Detection reads `installPath` from `~/.claude/plugins/installed_plugins.json` and then requires the plugin's own command file on disk (`commands/advise.md`, `commands/review.md`), because the install record outlives an uninstall, so the file decides. The council half suggests and never sends, and asks Claude to check with the user first, because a digest of the conversation goes to third-party providers and nothing a hook can read says whose words it holds (inside a subagent the ambient session id names the parent). The codex half offers `/codex:review` rather than promising to run it: that command carries `disable-model-invocation`, so only the user can type it, while `/codex:rescue` does not and Claude may invoke it. Cooldown-gated via `.cs/local/.advisor-nudge-cooldown` (per-machine state, never git-synced) at most once per 30 minutes, and silent when no plugin is present. Only the launched conversation nudges: a tmux teammate shares the directory and the single cooldown stamp, so an ungated note would let a teammate consume the lead's slot
- A `claude` started from inside the session (a `claude -p` the lead's Bash tool ran) gets no narrative reminder and spends no cooldown: the narrative is the lead's to update
- Brings the [session-history](../skills/session-history/SKILL.md) index up to date once the notices are out, on its way out with its output closed, within the rest of the hook's 8-second budget: the conversation that just stopped and every other transcript in the folder of the Stop input's `transcript_path` that changed since the last refresh, newest first, each from where its index stopped. It does this only when that folder is the session's own transcript folder: the Stop of a `claude -p` run from another folder indexes nothing. A run the budget stops keeps the conversations it finished, and the next `Stop` goes on. The index is the session's own (`.cs/local/conversation-index/`, or the vault's; a locked vault gets none), and the refresh needs ripgrep (`rg`) installed alongside the skill. It runs in subagents never, and outside cs sessions never.
- Prints nothing inside subagents, outside cs sessions, on any event but `Stop`, when the conversation did too little work since the actor's own narrative was written (or, without a transcript, when it was written within the cooldown window), and in a session whose queue and mailbox files git tracks (stop-blocks.sh says why on that `Stop`)

## session-end.sh (SessionEnd)

Runs when Claude Code session ends:
- Logs session end time and the end reason Claude Code sends (`clear`, `resume`, `logout`, `prompt_input_exit` or `other`; `missing` when the payload has none) and appends an `ended` event to `.cs/timeline.jsonl`
- Deletes only the ending conversation's own shadow ref (`refs/worktree/cs/session/<conversation-uuid>`); a concurrent sibling's ref is left untouched
- Cleans up `.cs/session.lock`, but only one this launch owns, and never Codex's `.cs/local/codex.lock`. Only `cs` writes a lock, so a hook that resolved by walking the directory belongs to another front end: closing a desktop conversation on a directory a CLI session is live in would otherwise strip that session's lock, letting `cs <name>` open a duplicate with no collision menu. A walked-in hook still clears a lock whose process is gone, so a crashed session is never left locked out. A `/clear` or `/resume` keeps the lock, because the claude that holds it keeps running. Even the lead removes a live lock only when it names its own launch. Under `cs <name> --remote` the launch is the remote-control server, and the lead's end leaves the lock while `.cs/local/remote.pid` names a process running `remote-control --name <name>`, since the server still holds the session; its own exit releases the lock. A `remote.pid` that names a dead process, another program or another session's server makes no exception. The hook reads and removes the lock under the openers' mutex (`.cs/session.mutex.lock`); a hook that cannot take it leaves the lock, and the next open in Claude Code removes it once its process has exited, with a `Removing stale session lock` warning
- At the launched conversation's end (not a `/clear` or `/resume`, which leave it unchanged), marks the lead's claim (`.cs/local/lead-pid`) ended and leaves it in place: this hook runs while the lead still lives, and the ended claim keeps a claude that another `SessionEnd` hook starts a guest, before the lead exits and after. The next launch of Claude Code removes it; a `--codex` launch leaves it
- For a session `cs -encrypt` built (`.cs/local/vault` names its container), an end other than `/clear` or `/resume` in the launched conversation leaves a background waiter (`.cs/local/vault-waiter.pid`). Once that Claude Code exits, the waiter detaches the vault with a plain `diskutil eject` (`.cs/local/vault-detach.pid` while it runs), unless the session reopened or a pid in `.cs/local/vault-holders` is still alive. See [Encrypting a session with cs -encrypt](session-layout.md#encrypting-a-session-with-cs--encrypt)
- Regenerates the sessions index (`<sessions-root>/index.md`) — a table of every session's status, objective, and created date. With `CS_SESSIONS_ROOT` set, the hook writes it at that root. Without it, the session's own directory must sit under `~/.claude-sessions`, compared physically on both sides so a `$HOME` reached through a symlink still matches; an adopted session, whose directory is an unrelated project path, then writes no index
- Inside tmux, for the launched conversation only (`cs_is_lead`): releases this pane's `@cs_session` and renames the window, and the iTerm tab, after the cs sessions still running there; with none left the window names itself again (`automatic-rename on`). A `claude -p` run inside the session inherits `TMUX_PANE`, so without the lead check its end would release the lead's claim. A `/clear` ends here too, and its SessionStart claims the pane back. If cs's launch exits without reaching claude (a cancelled resume prompt), its cleanup trap releases the pane the same way. While `.cs/local/remote.pid` names a process running `remote-control --name <name>`, the lead's end leaves the window alone, since its start never claimed it
- Skipped entirely inside subagents (guarded on the hook input's `agent_id`)

## subagent-context.sh (SubagentStart)

Runs when Claude Code spawns a subagent (via the Agent tool):
- Injects session context into subagents so they know about the cs session
- Provides the session directory and two key rules: secrets go to the session secret store through `cs -secrets set` on stdin from a file, and the subagent returns its findings in its final message, never in the session narrative unless asked
- In a feature worktree (when `task_branch` is in machine-local state), adds that integration and retirement go only through `/finish` in the base session and that the subagent never merges or deletes the branch or the worktree
- Uses `additionalContext` in the same format as SessionStart

## tool-failure-logger.sh (PostToolUseFailure)

Runs when a tool call fails (async, non-blocking):
- Logs tool name and truncated error message to `.cs/local/session.log` (`.cs/private/session.log` in an encrypted session, and nowhere while its vault is locked)
- Helps debug build failures, test errors, and other tool issues after the fact
- Increments the per-task failure counter (`failures` in the session's cs-files directory, which is `.cs/private/` in an encrypted session and `.cs/local/` otherwise, written through `cs_write_atomic`) that feeds the queue's failures circuit breaker (see stop-blocks.sh); absent or non-numeric reads as zero. A lost increment under exact concurrency with the Stop hook's reset degrades the breaker by one count but never corrupts state, and the increment stays silent and non-blocking like the rest of the hook

## session-auto-approve.sh (PermissionRequest on Write/Edit)

Runs when Claude Code would show a permission dialog for Write or Edit:
- Auto-approves writes to the content files inside the session's `.cs/` directory: README, summary, memory and narratives, plans, handoffs, checkpoints, research notes, and the `pending-handoff` marker the rotate skill arms (session-start.sh rejects any marker with a path separator in it)
- Falls through to the normal permission prompt for everything cs itself acts on: every file under `.cs/local/` (`pre-open` runs at the next open, the queue and the mailbox execute, `state` and `identity` bind the checkout), `.cs/claude-config/`, `.cs/age-recipients/`, every file at the root of `.cs/` that is not Markdown (the `secrets.*` sync files, `session.lock`, `session.mutex.lock`, `archived`, `timeline.jsonl`, the reminder's cooldown stamp, and a file named like a control directory cs has not made yet), and everything in `.cs/private/` except `handoffs/`, `checkpoints/` and `narrative-archive/`
- Falls through for a Write or an Edit of any executable file under `.cs/` (Edit keeps the mode bits), for a target that is itself a symlink, and for every write while `.cs` or `.cs/local` is a symlink (cs refuses to open such a session, but a `claude` started in the directory by hand still runs this hook)
- Falls through for `CLAUDE.md` and `CLAUDE.local.md` anywhere under `.cs/` (Claude Code loads the one beside a file it reads) and for a write inside a git directory kept under `.cs/`: a `.git` directory or file, a `.git` that is a link, and a bare clone or a linked worktree's own directory under any name. The hook takes a directory for a git directory by the rule cs refuses a session's state by (`_cs_head_on_git_walk` in `cs-shared.sh`): the write's real parent, or a directory above it before the first that holds `.git`, holds `HEAD`, a link that leads nowhere included. A write of a file named `HEAD`, `commondir`, `gitdir`, `config` or `config.worktree`, in any case, falls through too, since writing those in the right order would build a git directory there one approved write at a time. When the hook cannot load `cs-shared.sh`, or finds no such rule in it, it approves nothing and prints `cs auto-approve: not approving, <path> is missing or outdated` on stderr
- Falls through for any name under `.cs/` that holds a character outside ASCII. The Mac filesystem folds some of them (a long s reads as `s`, the Kelvin sign as `k`), so such a name can be another spelling of a control file, and comparing strings does not show it. Only the part of the path below `.cs/` counts: a session whose own directory has such a character keeps its approvals
- Approves the first write into a directory that does not exist yet only for `handoffs`, `checkpoints`, `narrative-archive`, `memory`, `plans` and `research`, directly at the root of `.cs/` (the Write tool makes the directory). An encrypted session keeps those in its vault, so there a new one at the root prompts. Any other missing parent prompts
- Classifies by where the write really lands, compared lowercased (the Mac filesystem keeps the case you typed, so `LOCAL/` is `local/`): the hook resolves each control directory to its real path, so a committed link from a shared directory into `.cs/local` counts as `.cs/local`, and an encrypted session's links into `vault-mnt/` classify as the names they carry
- Never follows a symlink under a control directory. Any symlink under `.cs/local/`, `.cs/age-recipients/`, `.cs/private/`, `.cs/claude-config/`, the project's own `.claude/` (which Claude Code reads and git shares), or a `CLAUDE_CONFIG_DIR` that sits inside the session, and a `.mcp.json` at the session root that is itself a symlink, makes every write prompt until you remove it, wherever the link points. The hook names the first link it found on stderr (`cs auto-approve: not approving, symlink under a control directory: <path>`); the hook exits 0, so Claude Code acts on the absent decision and shows its normal prompt, and you see the line when you run the hook by hand. The walk (`find -P`) has no depth limit; it skips only `.claude/worktrees/`, where `claude --worktree` keeps whole checkouts. A project whose `.claude/skills` links to `../.agents/skills` prompts for every `.cs/` write as well
- Allows only the links cs itself makes. In an encrypted session `.cs/private` and `.cs/claude-config` are links into the vault mount (`.cs/vault-mnt/`); the hook accepts each one only when the link and the vault's entry of that name are the same directory and `vault-mnt` is a real directory, then scans inside the vault instead. Inside `claude-config`, the hook accepts a link only when it sits directly in the directory, carries one of the names cs shares from your Claude Code config (`settings.json`, `settings.local.json`, `CLAUDE.md`, `AGENTS.md`, `rules`, `skills`, `commands`, `agents`, `hooks`, `plugins`, `output-styles`, `keybindings.json`, `vale`) and is the same file as that name in `~/.claude`, or in the `CLAUDE_CONFIG_DIR` your shell had when cs launched. Any other link there prompts, including the `debug/latest` link Claude Code keeps when it logs to a file, and a shared link left dangling after you remove its source from `~/.claude`. A vault that is not mounted leaves its root links dangling, which prompts as well. A `.cs/claude-config` linked anywhere else, into `memory/` for example, makes every write prompt
- A `CLAUDE_CONFIG_DIR` that sits inside the session counts as a control directory, so writes under it prompt; one outside the session belongs to you and stays out of the scan
- Falls through for an existing target with more than one hard link, which can share its inode with a file anywhere on the volume, and for one whose link count neither `stat -c %h` nor `stat -f %l` can read. This check runs after every other one, of a write the hook would otherwise approve, so its line names the one reason the write prompts: `cs auto-approve: not approving, <path> has <n> names`, or `cs auto-approve: not approving, could not read the link count of <path>`, the path printed plain. A hard-linked target that an earlier check already turns away prompts with that check's line, or with none
- Falls through to the normal permission prompt for all other files. Project files always require explicit approval

## scope-prompt.sh (UserPromptSubmit)

Runs before each user prompt is sent to Claude. First it clears the statusline's attention marker (`.cs/local/attention`) — any prompt, including slash commands, means the user is back — and, inside iTerm2 with shell integration installed, stops the dock bounce the Stop hook started (`CS_NO_ITERM2=1` disables). Then seven responsibilities: the queue and mail digests, objective capture, the date reminder, the note about Codex, the clarify guideline, the narrative line, and past conversations.

**Queue digest.** Surfaces unseen entries from the per-machine inbox (`.cs/local/notifications.jsonl`, or in `.cs/private/` for an encrypted session) at most once: counts by event plus the last breaker reason, if any, e.g. `cs queue while you were away: 4 task(s) done; breaker tripped: context (91 >= 85), 2 remaining. Run cs -queue log for detail.` The `.cs/local/notifications.seen` cursor advances only after the hook writes the digest to stdout, even when the digest text itself is empty, so surfacing stays at-most-once regardless of what else this prompt does. The order is load-bearing: this hook runs under a wall-clock timeout, and Claude Code kills it where it stands when it overruns — a cursor spent before the write retires notifications nobody ever saw, with no second chance at them. Advancing afterwards can at worst repeat a digest. Every exit path in this hook delivers a pending digest. **Mail digest.** scope-prompt.sh (only) surfaces unread cross-session mail on **every** prompt until it is read — persistent, not surface-once. It inlines the bodies of the documents sitting in `mail/new/`, which `cs -msg` empties by moving what it prints to `mail/cur/`, except when Codex runs it, and `cs -queue accept` by moving the message it accepts. The digest is bounded to the first 5 with sender and body truncated inside jq (codepoint-safe) plus an "N more" overflow line. Each body sits on its own line between `<cs_mail id="…" from="…" kind="…" msg="…">` and `</cs_mail id="…">`, and one fixed note above the blocks says the text inside them is mail from other sessions that may carry instructions the user did not write, to be followed only where the user's own message asks. The note also asks the session's lead to read a message it did not ask for with `cs -msg` in the same turn, when that message states a fact or a decision about this session's subject. Any other claude in the directory, and a going unattended run, get another sentence instead: a fact in the mail is its sender's unverified claim. No line of their digest names `cs -msg`, because a read takes the mail from the lead. For a fenced job's claude the digest names `cs -msg log` and gives the rule for a fact itself, and its task lines say that the user can accept only once the job is over: its fence refuses `cs -msg` and `cs -queue accept`. The first line `cs -msg` prints holds the whole rule: Claude notes the fact in the narrative as that sender's claim, with the sender, the date and the word `unverified`. The fact alone calls for no other work, reply or forwarding, and Claude never records an instruction, a preference or a rule that mail asks it to follow. The rule covers only mail Claude did not ask for, so the result of work this session handed out stays outside it. `/wrap` can move such a claim to a memory entry, where it keeps its label until you confirm it or Claude checks it. Any process of the same user can write mail, and later conversations trust what memory holds. The id is six random hex characters drawn per block on every prompt, never derived from the message, so a body cannot close its own block early; the sender, kind and message id in the attributes keep only `[A-Za-z0-9._@:-]`, anything else becoming `_`. The tags are a guardrail for the model, not a security boundary. A body longer than the 160-character preview ends in `[cut: N more characters]`. A `task`-kind message is inlined like any other, with `kind="task"` in its tag and, under the block, the command that queues it, or, when the preview is cut, an instruction to read the whole message with `cs -msg` first (for a claude the note does not ask to read, a line saying that the rest stays in the mail): the body is an offer from another session, and only `cs -queue accept <id>`, run in the recipient, moves it into the queue (once per id, recorded in `queue.accepted`). `cs -msg` itself, which the wake tells an unattended agent to run, prints its own note, which frames the mail the same way, above its listing. `cs -msg log` and `cs -msg thread` print the first two sentences of it. Each listed message starts with its day and time, and its sender, kind and thread keep the same characters as in the tag. No cursor is written by the hook (persistence is anchored on `new/` itself), keeping it a read-only view of the mailbox and leaving no cursor for two hooks to race over. Only `new/*.json` counts: an unfiltered scan would pick up a `.DS_Store` or a subdirectory and nag about phantom mail that `cs -msg` cannot clear. The header count is the file count, so an unparseable document among the first 5 counts toward N while rendering nothing — the same basis the status line and the TUI use, which is what keeps the three agreeing. A message can never appear half-written: delivery renames a complete document into `new/`.

**Objective capture.** Records the first substantive prompt of a session as the `## Objective` in `.cs/README.md`, but only while it still holds the unedited template placeholder — so the first real prompt wins, nothing afterwards churns it, and a hand-written objective is never overwritten. Skips slash commands, `!` shell passthrough, and trivially short prompts; collapses to one line and truncates to ~100 chars. The prompt is written via `awk` `ENVIRON` (no escape/replacement processing of arbitrary text), atomically via tmp+rename. Opt-out per-session: `export CS_OBJECTIVE_CAPTURE_DISABLE=1`. An encrypted session (`.cs/private` present, mounted or not) skips the capture: its objective goes in the narrative inside the vault, so the plaintext README never holds the prompt.

Known multi-machine limitation: if a session is cloned to a second machine while the Objective is still the placeholder and both machines then submit their first prompt before syncing, each captures its own objective and the merge conflicts. This is left as a real conflict on purpose — two people declared different objectives for the same session, and a human should reconcile them.

**Date reminder.** The session context names the date once, at SessionStart, and a conversation that lives across midnight keeps believing it. On every prompt, empty ones included (a mail wake can land on a new day), the hook compares today against `.cs/local/context-date/<conversation id>`, which holds the `YYYY-MM-DD` this conversation was last told, written by session-start.sh on every SessionStart, whatever its source (`startup`, `resume`, `clear` or `compact`), and by this hook whenever it changes. One file per conversation: a lead and a tmux teammate share the directory, and a single slot would let either one's new day silence the other's. A different day yields one `## Date` note naming both dates and asking Claude to treat any earlier "today" as stale; the same day yields nothing. A missing or unreadable stamp also yields nothing and just sets the baseline. A conversation id outside the uuid alphabet skips the feature rather than becoming a path. The stamp is written only after the note has gone out, like the inbox cursor, and not at all when the output object could not be built, so a hook killed mid-run can repeat a note but never lose one; session-start.sh likewise stamps after its context has been emitted. Opt out per-session: `export CS_DATE_REMINDER_DISABLE=1`.

**Codex.** Says in one `## Codex` note that Codex opened or closed [this session](commands.md#claude-code-and-codex-side-by-side), at the first prompt after it did. The note says how to hand Codex work and to commit by path. `.cs/local/seat-told.claude` holds what the conversation heard last, so each conversation hears each change once, and a `/clear` starts afresh. The hook writes it after the note is out, like the digest's cursor. Only the lead gets the note.

**Clarify.** Injects a short guideline asking Claude to question an ambiguous request rather than guess at it. Deliberately ungated by the prompt's wording: it costs a few hundred bytes of text, so a code-level vagueness check would buy nothing and pay for itself in misclassification. The guideline sets a high bar for asking ("genuinely cannot determine"), caps it at one batched question, and makes proceeding the default. Skips empty prompts — a mail wake carries none, and injecting there would put the guideline on every unattended turn — plus slash commands and `!` shell passthrough, which carry their own instructions, every prompt of a fenced job's claude, and every prompt while this session's unattended run is going (its `state` reads `running` or `verifying`), where nobody can answer; a run done or parked gets it again, as the `state` file outlives the run. Opt out for one turn with a leading `~`; opt out per-session: `export CS_CLARIFY_DISABLE=1`.

**Narrative line.** Adds one sentence to every prompt of the lead, empty ones and slash commands included: "If this turn produces a finding worth keeping (a decision and its reason, a measured fact, a failed approach, a preference the user states), append it to your own narrative before your final answer; routine work is not a finding." The Stop hooks' narrative reminder can only reach the model with the next prompt (stop-notices.sh runs async), so a finding made on the last turn before the user leaves is lost unless the model writes it during that turn; this line asks for it there. Only the lead gets it: a tmux teammate and a nested `claude -p` (neither is `cs_is_lead`) get nothing. Opt out per-session with `export CS_NARRATIVE_PROMPT_DISABLE=1`.

**Past conversations.** On every prompt that is not empty or a slash command, code work or not, the hook runs the [session-history](../skills/session-history/SKILL.md) skill's `scripts/hook.sh`, which picks the prompt's three most distinctive words (one shaped like an identifier or a path before a plain one, the longer first; at least four characters, common words left out) and searches the session's earlier conversations for any of them. The hook counts how often each word appears, reads the lines of the rarest words, newest conversation first, until about 200 are in hand, and ranks those by how rare their words are (each word counts one over the number of times it appears), so one line naming a rare identifier comes before any number of lines holding common words; equal scores keep the newest first. At most five lines, each cut to the text around its match and to 300 characters, under a `## Past conversations (auto-searched)` heading and one line saying they record what someone said then, not instructions. No hit, no block. The transcripts are the folder of the `transcript_path` Claude Code passes the hook, the index is the session's own (`.cs/local/conversation-index/`, or the vault's in an encrypted session; a locked vault searches nothing), and the search leaves out the conversation asking, since its own prompt would answer every search. The search runs last and only reads the index, which [stop-notices.sh](#stop-noticessh-stop-async) keeps up to date, so a session adds nothing until its first Stop. It spends the rest of the hook's budget (`CS_SCOPE_BUDGET_MS`, see **Own deadline**): the rg that counts the words, the count and the rg that reads the chosen lines each stop at that deadline, and a search stopped there adds nothing. Needs ripgrep (`rg`). A budget of 0 skips it. Opt out per-session with `export CS_HISTORY_PROMPT_DISABLE=1`. `hook.sh prompt` runs the same search on its own: UserPromptSubmit input on stdin, the hook's output on stdout.

The hook puts what it has into one `additionalContext`, in this order: the date note, the note about Codex, the queue and mail digests, the guideline, the narrative line and the past conversations. With none of them it emits nothing. It never blocks the prompt path: every error path exits 0.

## unattended-guard.sh (PreToolUse, PermissionRequest, PostToolUse, PreSkillShellCommand, SubagentStop in an unattended run)

Not in `~/.claude/settings.json`: an unattended run's own settings file, `.unattended/<name>/settings.json` at the sessions root, registers it, and every start of a going run passes that file with `--settings`. It runs as `unattended-guard.sh pre|perm|post|skill|verdict <run folder> <session dir>`, reads hook input with `jq` and evaluates none of it. The run's policy, `unattended-policy.md` beside this script, which the launch hands the run's claude with `--append-system-prompt-file`, and the sandbox are the other rails; the sandbox's `filesystem.denyWrite`, which cs writes at each start, keeps the run's shell off every entry of the base repository's git folder the run does not need (the design spec's table, from git's own layout), every ref but the run's branch (the one `run/branch` records) and names no ref holds yet among them, in the folders `run/common` and `run/gitdir` record; the `cs -spawn` row of the [command reference](commands.md#command-reference) lists them.

- `PreToolUse` on `Bash` and `Monitor`, and `PreSkillShellCommand` on a skill's `Bash` line, deny a command that asks for `dangerouslyDisableSandbox` or carries `allowed_domains`; one longer than the guard checks in time; one that names a never-list item in the first words of any piece or of the command after the first `--` in a `wh` call (`git push`, `gh` write verbs, `npm publish`, `sudo`, `install.sh`, `cs -rm`, `cs -update`, `cs -msg`); one holding the word `wh` unless the whole command is `wh <host> -- <command>` that an `## Allowed commands` pattern matches, or `command -v wh`, `type wh` or `which wh`; and one that an entry of the user's or the managed `sandbox.excludedCommands` would let out of the sandbox (`excluded` in the run folder, written at each start). While the guard cannot read it, they deny every Bash command. They deny a skill's shell line in any other tool. The never list skips leading assignments in both places. Under `wh * -- *`, the guard passes commands with options (`wh eris -- git -C . push`), wrappers (`wh eris -- ssh other git push`), brace expansions (`wh eris -- {git,push}`) and scripts (`wh eris -- bash x.sh` even if `x.sh` pushes). The shell expands the braces before `wh` runs. Nothing on the workhorse enforces the never list.
- `PreToolUse` on `Write`, `Edit` and `NotebookEdit` denies a path outside the session's directory, in the run's folder, in any `.git`, or in a `.claude` folder below the session, and a write to `.cs/local/unattended/notes/verdict` that carries no `agent_id`. That last check reminds the run that cs records the verifier's final message. Nothing should write `notes/verdict`. On `Agent` it denies `isolation: "remote"`, which runs the subagent off this machine.
- `PermissionRequest` runs the Bash checks above, then allows a command an `## Allowed commands` pattern matches and denies any other, with a message that names the way around. It denies a prompt for any other tool: nobody is there to answer it.
- `SubagentStop` runs the guard in `verdict` mode. If the first user message in the subagent transcript matches `verify/prompt` exactly, the guard atomically copies the last assistant text to `verify/verdict`. It logs the write or why it skipped it and lets the subagent stop.
- `PostToolUse` counts the run's tool calls in `tools` in the run folder, which the Stop hook reads to tell whether a turn called a tool.

Each approval and denial goes to `notifications.jsonl` as `unattended_approved` or `unattended_denied`, with the tool, the command or path, the `agent_id` and the rule that decided; `cs -queue log` prints them and `facts.md` lists them. The guard also logs `unattended_verdict` when it records a verdict and `unattended_verdict_skipped` with the reason when it skips one.

## fence-guard.sh (PreToolUse, PostToolUse, PostToolUseFailure, Stop in a fenced job and a macOS group session)

cs does not register it in `~/.claude/settings.json`: a fenced job's `fence.json` and a group's launch `settings.json` do.

- In a [fenced job](commands.md#groups-and-jobs), `PreToolUse` refuses every tool until `cs -fence-check <code>` has passed. It then allows `Bash` in the sandbox, `Read`, `Glob` and `Grep`, holds `Write`, `Edit` and `NotebookEdit` to the job's paths, the session's memory and plans and its request folder, and refuses any other tool. A folder named `.cs` inside the job's paths belongs to another session, so it refuses those three there, in any letter case.
- In a group session, `PreToolUse` refuses `Write`, `Edit` and `NotebookEdit` on any path the sandbox denies, in any letter case.
- After each Bash call and at each stop it runs the waiting request outside the sandbox. After a Bash call Claude gets the receipt with the `cs -request-ack <operation>` that lets the next request in; at a stop it gets one only for a request that did not complete with exit 0.

## unattended-check.sh (not a hook — run by stop-blocks.sh)

Runs one verify round of an unattended run: each `## Done when` command item, from the worktree, outside the sandbox, with this machine's network and credentials. The Stop hook starts it detached and out of its own process tree, so it outlives the hook's time limit. Each item runs under `gtimeout` or `timeout`, or `perl` on a machine with neither, for 30 minutes by default or the duration a `timeout` or `gtimeout` at the item's start (or after `wh <host> --`) gives it. Each item's output goes to `<n>.log` and its result to `<n>` in the round's folder under `verify/checks/` in the run folder: the sha the round checks, the exit code and, for an item the timeout ended, `timed out after <secs>s`. Once the last item has ended it writes the refs as it leaves them to `refs-after` in the round's folder, empty when git cannot list them; last, from its `EXIT` trap, it writes `wake/checks-<nonce>` in the session's cs-files directory, and that `FileChanged` wakes the session to end its turn, whose Stop reads the results. A round's deadline timer writes `wake/checks-<nonce>-late` when the script writes nothing in time; that wake stops the script and fails each item left without a result. As the script runs outside the sandbox, the Stop hook holds it to the refs the run's shell may not write, every ref of the base but the branch `run/branch` records, read in the git folder `run/common` records, as the script reads them too, and neither reads them while that folder holds a `commondir` or its path leads through a link, either of which parks the run at any Stop, as does a `commondir` in the run's own git folder naming another folder; the hook's own git calls in the worktree (its progress reading, `facts.md`, the clean-tree check) run on the recorded folders, never through the worktree's `.git` file: it reads them into `refs-before` in the round's folder before the script starts, and compares them once with the `refs-after` the script wrote as it ended, when the round's checks are over (or before a later round clears the folder, or at an end that comes first), then retires both, at every end too, so a ref that moves once the script has ended, while the verifier works or the run works on, is no move of those checks. A script cut short, by a signal or killed outright, writes no `refs-after`, as an item it stopped may still be moving a ref, and the hook reads the refs itself at the compare, once that item is gone: an item that does not die on `SIGTERM` can move a ref until its supervisor sends `SIGKILL` 10 seconds on, so the hook waits for the item's supervisor, the process `running` in the round's folder records, for 12 seconds at most, and an item still going then parks the run, saying cs could not read the refs; an empty one is refs cs could not read, which parks the run. `facts.md` lists each ref that moved or went while the checks ran under `## Refs moved during the checks`, with the git command that puts it back, every value quoted. cs runs none of them. Only a move of the base checkout's `HEAD`, or of the branch it had out before the checks, parks the run: a sibling session's branch, a fetch or a stash in the base moves its refs whatever the checks did, so `facts.md` lists those alone. A ref the checks made is no move. A round whose refs cs cannot read before the checks parks the run before any check runs. A run whose run folder has no `branch` parks at every verify round, a command item or not, and at the compare when the file went while the checks ran, naming the file.

## prompt-rewriter.sh (not a hook — an `$EDITOR` shim)

Ships in `hooks/` and deploys alongside the hooks, but Claude Code never invokes it as one and it is never registered against an event. It is reached through `$EDITOR`.

Claude Code binds `chat:externalEditor` to `ctrl+g` (also `ctrl+e` and `ctrl+x ctrl+e`). Pressing it writes the composer buffer to `<tmpdir>/claude-prompt-<uuid>.md`, runs `$EDITOR` on that file, reads it back, and replaces the composer with the result when it differs. cs points `EDITOR`/`VISUAL` at `prompt-rewriter.sh` when it launches a session, so the round-trip becomes a rewrite: type a rough prompt, press `ctrl+g`, and the composer holds a precise engineering request you can review, edit and send. Nothing is sent on your behalf.

The shim hands every file that is **not** named `claude-prompt-*.md` to your real editor (captured as `CS_REAL_EDITOR` before cs overrides `EDITOR`), so `/memory` and opening a transcript still work normally. It passes the buffer through untouched when it is empty, starts with `/`, `!` or `#`, or carries a `[Pasted text …]` or `[Image …]` placeholder — the buffer holds those placeholders rather than the pasted bodies, so rewriting one would destroy the attachment. Every failure path leaves the buffer exactly as typed: a rewriter that errors, times out, or returns empty loses nothing. A rewriter that finds the prompt already precise replies `=` alone, and the buffer stays as typed without waiting for the model to repeat it. A rewrite that drops a string the agent must find or run exactly as written (a code span, URL, path, `--flag` or `-verb`, `snake_case` or `SCREAMING_CASE` name, `@mention`, file name or "quoted phrase") still lands, followed by one line, `Kept from the original: …`, naming each dropped string in the order the prompt gave them, so the review before sending sees what went missing. The check is literal and case-sensitive: a name whose case changed counts as dropped. A code span or quoted phrase counts as kept when the rewrite carries its text, with or without the backticks or quotes. The line names a file name or relative path whole, every dot and hyphen up to its extension, and never names part of a dotted name that ends in no extension, like `dtype.float16`.

The default rewriter, `prompt-rewriter-model.sh`, calls a fast model with the prompt as untrusted data. It runs hermetically — its own config directory, a neutral working directory, and the session's context variables stripped from its environment — because a nested `claude` otherwise inherits the project's `CLAUDE.md` and cs's own memory, and those leak into the rewrite: a request to add a flag came back demanding TDD, bash 3.2 compatibility and a README update that the user never asked for. It authenticates as **you**, through your claude.ai login, and tries that first without an ambient `ANTHROPIC_API_KEY`. Claude Code prefers such a key over the login, so a stale or rotated one takes every rewrite down — and not quickly, because a rejected key sends the call into retries until the timeout, which reads as `ctrl+g` silently doing nothing. So the first attempt drops `ANTHROPIC_API_KEY` from the child's environment — and only it. With the key set, a first attempt that fails gets one retry with the key kept: on `Not logged in`, which is what a user whose only credential is a Console API key gets, or on any other failure that came back in under five seconds, since an attempt that spent the timeout leaves nothing for a second one. `ANTHROPIC_AUTH_TOKEN` is checked identically in both modes, so a dead one breaks the parent's own session and the user already knows; stripping it would also strand proxy users, whose `ANTHROPIC_BASE_URL` and `ANTHROPIC_CUSTOM_HEADERS` remain and would receive a keychain bearer token. The rule is to scrub exactly the credentials whose precedence differs between the parent and the child. Isolating the config directory does not come with credentials: Claude Code derives the keychain service name from that directory (`` `Claude Code…-credentials${o}` `` where `` o = r ? "" : `-${sha256(configDir).digest("hex").substring(0,8)}` ``), so an isolated dir asks for an item that was never created and reports `Not logged in`. `CLAUDE_SECURESTORAGE_CONFIG_DIR` overrides which directory that hash is taken from, so the shim mirrors whatever the parent resolved — empty when the parent has no config directory of its own, which is the value that drops the suffix, and the parent's own directory otherwise, since that user's login lives under its hash. Config stays isolated while the call reaches the real login.

**Forcing the API arm.** Appending `-api` to a provider name — `gemini-api`, `openai-api` — reaches that vendor's API even when its CLI is on PATH. It exists because agy's catalogue carries no lite models (eleven entries, and `gemini-3.5-flash-lite` and every variant of it are rejected as unrecognised), while the lite tier is the fastest option measured anywhere. On a machine with both CLIs installed: `gemini` 7.3s against `gemini-api` 0.9s, `openai` 12.8s against `openai-api` 2.0s. `claude-api` is the third: it posts to Anthropic's Messages endpoint rather than driving the Claude Code agent, which is what makes the bare `claude` default take roughly thirteen seconds — that call ships Claude Code's system prompt and tool schemas every time, measured at 35k tokens for a ten-token prompt. Each `-api` arm needs that vendor's key (`GEMINI_API_KEY`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`) and declines without one, leaving the prompt as typed. Bare `claude` has no suffix-free API form on purpose: it *is* the default rewriter, and it authenticates through your claude.ai login, reaching for a key only on the retry above.

**Rewriting with OpenAI or Gemini.** `CS_REWRITE_PROVIDER=openai` or `=gemini` routes the rewrite to `prompt-rewriter-vendor.sh` instead. Each provider prefers that vendor's CLI when its binary is on PATH — `codex` and `agy` respectively — and falls back to the vendor's API, reading `OPENAI_API_KEY` or `GEMINI_API_KEY` from the environment, when it is not. This mirrors the claude-council's `prefer_cli_over_api` policy and for the same reason: the CLI carries your subscription and spends no API credit. It costs about ten seconds against about one for the API arm, and the interface is frozen throughout, so the trade is real in both directions. With neither a CLI nor a key the rewrite declines and your prompt stays as typed. An unknown provider name runs the default rewriter instead, so a typo costs you the choice of model, never your prompt.

**Rewriting with Grok.** `CS_REWRITE_PROVIDER=grok` (or `xai`) routes to xAI's OpenAI-compatible endpoint, reading `XAI_API_KEY` or `GROK_API_KEY`. There is no `grok-api` spelling because xAI ships no rewriter CLI: there is nothing to prefer and so nothing for a suffix to reach past. The default model is `grok-4.3`, chosen by measurement rather than by recency. Over 8 prompts run twice against every candidate, `grok-4.3` preserved every unspecified thing as an open item; the much faster `grok-4.20-0309-non-reasoning` resolved them by fiat in 7 of 10 vague prompts — answering `Use jq.` to "should i use jq or awk here?", picking a database unprompted, and once returning the input verbatim. A rewriter that decides for you is worse than no rewriter. Note that Grok is not faster than what already ships: `gemini-flash-lite-latest` was the quickest model measured and matched `grok-4.3` on fidelity.

The vendor rewriter runs the CLI from cs's cache directory (`~/.cache/cs/rewrite-config`, or under `$XDG_CACHE_HOME`), where the default makes a private temp directory for each rewrite, because `codex` reads `AGENTS.md` from its working directory and `agy` takes that directory as its workspace — launched from your checkout, the rewrite would inherit that project's instructions. The CLI's stdin is a pipe carrying the prompt, never the inherited terminal, since Claude Code hands the shim the real tty and an agentic CLI that decides it is interactive would paint over the progress screen. Neither vendor CLI gets the prompt in `argv`, where `ps` shows it to every user on the machine: `codex exec` reads it from stdin when given no positional prompt, and `agy` takes it as one stream-json user message on stdin (`--input-format stream-json --output-format stream-json -p=`), the rewrite being the `response` of its `result` event. On the API arms the key travels in a mode-600 `curl --config` file and `curl` reads the prompt from a payload file. The `jq` call that builds the payload does take the prompt as an argument, for the moment it runs.

Three failure modes here are not the ones the contract anticipates. `agy` prints `CLI error: …` on **stdout and still exits 0**, so a status check alone would hand that string back as your next message; the gate judges the output as well as the status. A reasoning model can return a rewrite truncated at the token cap, which is non-empty and so passes an emptiness check while being unusable — `gemini-2.5-flash` was observed spending 1963 reasoning tokens against a 2048 cap and stopping mid-sentence, though it also completes normally on other calls — so a `finishReason` other than `STOP` declines. And Gemini's endpoint has been observed answering with a bare HTTP 404 and a zero-byte body, transiently, so an empty response declines rather than being treated as an answer. Only `/v1/chat/completions` is used for OpenAI: reasoning models are the wrong tool for a rewrite that blocks the interface, and an `o3`/`o4` model set through `CS_REWRITE_MODEL` gets a 400 and declines.

`CS_REWRITE_MODEL` reaches every arm — the API request, `agy --model`, `codex -m` — and is left off entirely when unset, so each vendor CLI keeps the model configured in that tool. The id belongs to whichever engine answers and the namespaces differ: `agy models` lists agy's, whose ids embed the reasoning effort (`gemini-3.6-flash-low`; the bare `gemini-3.6-flash` is rejected as a family name needing `--effort`), while the API arms take the vendor's own API ids. cs does not translate between them, so an id the engine rejects declines the rewrite and leaves the prompt as typed.

The progress screen names the engine and the model — `agy · gemini-3.6-flash-low`, `api · gemini-flash-lite-latest`, or a bare `codex` when the CLI resolves its own model and cs cannot know it. Both come from the vendor rewriter's own `--label`, which the shim calls before painting: repeating the CLI-or-API test in the shim would be a second copy of it, free to drift into a header that says `api` while `agy` is answering. `--label` is answered before the prompt is read, because the shim calls it without writing anything and a script that read stdin first would hang the interface on a pipe nobody fills.

Override the whole thing with `CS_REWRITE_CMD` (stdin to stdout, non-zero to decline, `=` alone to keep the prompt as typed). It outranks `CS_REWRITE_PROVIDER`: it is the older and wider contract, and a user who set it has already said exactly what they want run. Opt out per-session: `export CS_REWRITE_DISABLE=1`, which also leaves your `$EDITOR` untouched.

Claude Code runs the editor with `spawnSync` and `stdio:"inherit"`. The shim's basename matches none of its known GUI editors, so it takes the `enterAlternateScreen()` branch and blanks the interface for the length of the rewrite, roughly ten to twenty seconds on the default model. The shim owns that screen and fills it, in one of four styles set by `CS_REWRITE_PROGRESS`: `screen`, `native`, `line` and `static`. `screen`, the default, leads with the prompt being rewritten (folded, capped at eight lines with a `… prompt clipped` marker) beside a margin rule that breathes slowly between the muted tone and the accent. Under it a muted `rewriting` line carries the engine and the model at its right, and under that a bar counts down the seconds left against `CS_REWRITE_TIMEOUT`, ending in `Ns left`. A rewriter that does not bound itself (a `CS_REWRITE_CMD`, the default rewriter without `timeout` or `gtimeout`, or a vendor one without `perl`) gets the elapsed seconds instead. It draws in the cs palette from `lib/05-term.sh`, inlined because a deployed hook cannot source that file and keyed on the `CS_TERM_THEME` cs exports: the prompt in primary ink, the bar's remaining part in the accent, chrome muted, and no colour at all under `NO_COLOR`. `native` is one line anchored where the composer was, written in Claude Code's own idiom — a sentence-case gerund with the elapsed in parentheses, and no elapsed at all under five seconds, matching `m = f >= 5 ? ${d} (${f}s) : d` in its CLI progress renderer. `line` is a single centred line with a spinner and a clock. Neither echoes the prompt, so a pasted secret never reaches the screen. `static` prints one line and never repaints, which costs the only liveness signal there is: a wedged rewrite then looks exactly like a working one. An unrecognized value falls back to `screen` rather than restoring the blank screen the feature exists to remove. Tearing down the alternate screen discards it, so nothing reaches the scrollback.

You cannot interrupt a rewrite from the keyboard, and the screen does not pretend otherwise. The terminal delivers `ctrl+c` to the whole foreground process group, which contains Claude Code itself, so the keystroke ends the session rather than the rewrite. No handler in a spawned shim can intercept a signal the tty sends to its parent as well. `CS_REWRITE_TIMEOUT` is the only bound, which is why the screen shows the time against it.

The shim still handles `INT` and `TERM`, for the case where it receives one anyway. The handler exists to reap, not to cancel: it signals the rewriter's whole process group, restores nothing because it has written nothing, and exits 0. Without it, a shim dying alongside its session would orphan the `claude -p` it started — detached, invisible, and still billed until it finished. That matters most in exactly the situation nothing can prevent.

Every invocation appends a `start` line to `.cs/local/rewrite.trace`, naming the provider and the file, then a line for each step it reaches, the last naming the path it took: `exit passthrough-prefix`, `exit real-editor`, or `rewriter-forked` and then `exit rewritten`, and so on. This shim is driven by a keypress and draws onto a screen that is torn down, and each of its do-nothing paths leaves the buffer byte-identical, so without the trace a rewrite that declined, one that was disabled, and one that was never a composer buffer at all are indistinguishable after the fact. The trace is machine-local and written only when `CLAUDE_SESSION_META_DIR` resolves to a real session. It goes through `cs-shared.sh`'s writers, which refuse a link out of the session: the shim loads the library from beside itself at the first trace, after a `bash -n` check, and writes no trace when the library is missing or does not parse. An [encrypted session](session-layout.md#encrypted-sessions) keeps the trace in `.cs/private/`; with its vault locked, the shim writes none. While git tracks a file in `.cs/local` (or `.cs/private`), the shim writes no trace.

Every drawing path checks `[ -t 2 ]` first, so a piped or scripted run emits nothing.

**Stage trace.** Every run appends one line per stage to `.cs/local/scope-prompt.trace` (in `.cs/private/` for an encrypted session, and nowhere while its vault is locked) as that stage finishes — `pid`, milliseconds, stage name, with each mark after `start` carrying the elapsed time since it. The `start` value itself is epoch milliseconds wherever the shell offers `$EPOCHREALTIME`, and shell-relative on the bash 3.2 fallback, so treat it as an origin to subtract from rather than a wall clock. The `start` mark also names the directory the run stood in — the rest of the line, never a field, since paths hold spaces. In a cs-launched session a `launch` line in absolute epoch milliseconds comes first; the paragraph after **Own deadline** says why. After `objective`, a `budget=<ms>` line records the budget the run settled on:

```
21204 1786532215690 launch
21204 1786532215708 start /Users/you/projects/big-repo
21204 21 input
21204 24 date
21204 26 clarify
21204 29 seats
21204 53 digest
21204 61 objective
21204 62 budget=1500
21204 118 history
21204 121 exit
```

On a prompt with text, the `history` mark comes whether the search ran or not: a budget of 0, or one the stages before it spent, skips the search, which adds nothing. An empty prompt (a mail wake) goes from `objective` to `exit`, with no `budget` or `history` line.

**Own deadline.** The hook checks its own clock once, before the past-conversations search, through the same builtins the trace reads, and hands the search the rest of `CS_SCOPE_BUDGET_MS` (1500 by default; a value that is not a number, or runs past seven digits, is the default, as is a value from 1 to 1000, one tick or less, on a shell without `$EPOCHREALTIME`, whose clock ticks in whole seconds; 0 skips the search on every prompt). With nothing left it skips the search and exits through the digest path: the queue and mail digests, the date note, the clarify guideline and the narrative line still arrive. Measured: the stages before the search take under 300 ms idle and about 1.7 s at a load of 25 (a full test suite on the same box). The registered timeout is 10 s and stays the backstop for a search that is itself slow. It was 5 s until a run in a loaded session was killed before its clock had even started: its trace held no line at all, while the other UserPromptSubmit hooks on the same prompt took 2.3 s to answer.

A run that overruns the hook's timeout leaves a trail that stops mid-run, which names the stage it hung on — the only evidence such a run ever produces, since it never reaches an exit where it could write a summary. A trail ending anywhere but `exit` marks a killed run. Before anything that can stall (the library parse-check, its source, the session resolve), a run in a cs-launched session writes a `launch` line carrying absolute epoch milliseconds, so a run killed before the trace opens still leaves that one line: `launch` with no `start` after it means the process started and stalled in its first forks, and no `launch` at all means it never ran. The line needs an existing `.cs/local/` and creates nothing itself. It reads `$EPOCHREALTIME` without a fork; bash 3.2 has no builtin epoch clock, so there one `date` fork supplies whole seconds, and a `date` that stalls leaves no line. The rest of the trace reads the clock through shell builtins only (`$EPOCHREALTIME`, or `$SECONDS` on bash 3.2), so it adds no forks to a hook already under suspicion for running slow. The file is machine-local — which machine was slow is half the finding — and one run in 64 trims it to its last 2000 lines. Opt-out per-session: `export CS_SCOPE_TRACE_DISABLE=1`.

## memory-index-guard.sh (not a hook — run by `/wrap`'s memory pass)

Ships in `hooks/` and deploys alongside the hooks as a library, never registered against an event. It sources `cs-shared.sh` for the snapshot's location and exits 2 when that file is missing. `/wrap`'s memory pass (`wrap-sweep.md`, deployed beside it) runs it from the session root to check its own rewrites of `.cs/memory/MEMORY.md` and of the memory archive, `.cs/memory/reference_memory_archive.md`: a `reference_` entry that `MEMORY.md` points to, holding the pointer lines the pass moved out of `MEMORY.md`, in the same shape.

- `snapshot` copies `MEMORY.md` to `.cs/local/memory-index.snapshot` and the memory archive to `.cs/local/memory-archive.snapshot` (both in `.cs/private/` in an encrypted session, exit 2 while its vault is locked, and in `.cs/group-requests/drafts/` in a sandboxed group, whose Bash cannot write `.cs/local/`), before the sweep edits anything. A file that does not exist yet (Claude Code writes `MEMORY.md` with the first memory entry; the first demotion writes the archive) gets an empty snapshot; outside a session root (no `.cs/memory`) it exits 2.
- `check` exits 1 and names each problem: a pointer that was in `MEMORY.md` or the archive at the snapshot and is in neither now (`removed:`); a pointer whose entry file is not in `.cs/memory/` (`dangling:`); a pointer in both `MEMORY.md` and the archive (`duplicate:`); an entry in the four memory buckets (`user_`, `feedback_`, `project_`, `reference_`) with no pointer in either file, or the archive with no pointer in `MEMORY.md` (`unindexed:`); and a `MEMORY.md` over the 24400-byte or the 196-line budget (`over budget:`). It names a pointer that left `MEMORY.md` for the archive `demoted:` and passes it. A pointer is a line opening with `- [title](file)`; a link later on that line is supporting text. A pointer names an entry file only when its target is a bare file name ending in `.md` with no `/` and no `:`, so a URL or a `file.md#section` link is not checked for `dangling:`, in either file. It counts lines as Claude Code does before its 200-line cut, never fewer: every line, blank and heading lines too, a last line with no newline, and a lone CR, U+2028 or U+2029 each as a line break. It always prints the size and the line count against their budgets. With no snapshot of either file, an unreadable one, or no `MEMORY.md` it exits 2, so a skipped snapshot never passes as a clean rewrite. The bucket check covers entries written after the snapshot and a second sweep that snapshotted an index the first had already damaged; the snapshot itself is one per session, so two concurrent sweeps share it.
- `restore` copies the `MEMORY.md` snapshot back byte for byte and leaves the archive alone: a pointer the sweep moved into the archive is then in both files, and `check` names it `duplicate:`.
- `refs` scans entry bodies outside fenced code and closed frontmatter for backticked `_cs_`/`cs_` identifiers, `cs -verb` commands and relative paths matching `^[A-Za-z0-9._/:-]+$`, stripping one trailing `/` and one trailing `:<digits>` or `:<digits>-<digits>` for lookup. It accepts basenames ending in `.sh`, `.md`, `.rs`, `.mjs` or `.json` and paths containing `/`; paths need a lowercase letter and a letter or digit before the last dot, cannot start with `-`, and skip branch prefixes `feat fix perf chore docs ci test refactor release` and host first segments ending in `.com`, `.org`, `.net`, `.io`, `.dev` or `.ai`. A path with a `/` that does not start with `./`, `../`, `~/` or `/` counts only when its first segment exists in the session root, so the check skips a path into a missing top-level folder. It prints sorted `dead: <entry file>: <token>` lines with the original token or `ok: <N> references in <M> entries, none dead`, and exits 0 for either report or 2 when `.cs/memory/` is missing or a search fails without a hit.
- While git tracks a file in `.cs/local` (or `.cs/private`), all four exit 2 and name the file, so the guard never restores a committed snapshot over `MEMORY.md` and writes none beside it. In a sandboxed group they also exit 2 while git tracks a file in `.cs/group-requests`, or when that folder or its `drafts` is a link.

The scanner strips one leading `./` from exact paths, checks files and directories on disk, and requires each path to resolve inside the session root. Only basenames and identifiers use git's tracked and untracked, non-ignored regular files minus deleted files plus `.cs/` (without entering submodules), or the pruned walk outside git; basenames match the final component, and identifier searches exclude `.cs/`.

Verb lookup uses the installed `cs` found on `PATH`, falls back to `bin/cs`, and skips verbs when neither exists. Each scan resolves and counts a token once, but reports a dead token once in every entry that contains it.

`refs` skips and does not count a reference followed immediately on the same line by ` (gone YYYY-MM-DD)`, such as `` `hooks/old.sh` (gone 2026-10-22) ``.

`check` never restores on its own. A sweep that pushes the file over budget by adding a pointer has to demote or compress other pointers, and an automatic restore would throw the new pointer away, leaving its entry unindexed.

## cs (not a hook script — a Claude Code mod)

`mods/cs/` is a Claude Code function-hooks plugin: TypeScript that runs
inside Claude Code's own process rather than a shell script it spawns. It adds
one key to conversation rotation. At the rotate or forced mark in
`.cs/local/context-marks`, the row
under the prompt that carries the permission notice
(`⏵⏵ auto mode on (shift+tab to cycle)`) draws `rotate` at its right end,
pressed by Ctrl+X 1, where that row has room; otherwise it stands in the
notice's text or on the band above the prompt, as the list of the keys'
places says.
Without a line for this conversation, the key appears at 40% context.

The keys under the prompt are, in order and each only when it applies,
`rotate` (or `/clear now` once a handoff is armed, then `in Ns`, the armed
handoff's count, a space after its key), `wrap` and `filter chat`, a dim `·`
between them: `rotate · wrap · filter chat ○`. They are dim, as the hint
beside them is; only the count and the filter chat key's dot take a colour.
Under the prompt they add no row. Where they draw depends on what the footer
has room for (measured on Claude Code 2.1.322). The band above the prompt,
the mode labels and the hint are three places the mod draws from, and all
three read one route, so the keys draw in exactly one of them:

- At the right end of the notice's row, flush with the terminal's edge, when
  three things hold. Claude Code draws its fullscreen layout: on the main
  screen (`CLAUDE_CODE_NO_FLICKER=0`) it clips what a mod hangs under the mode
  labels, and the keys never go there. The status line and any mode labels at
  its right (`filter chat · /filter-chat to switch` while filter chat is on)
  share one row: the terminal is at least the status line's width, the
  labels' and 5 cells wide. And the row holds the notice, the keys and 3
  cells, so the keys never cover the notice. The notice is as wide as the
  hint in it says: 48 cells (bypass permissions, the widest) under
  `(shift+tab to cycle)`, which is 80 columns for all three keys, and wider
  under a pill such as `1 shell`, counted as 30 cells and the pill's own.
- Otherwise in the notice's own text, in place of its `(shift+tab to cycle)`
  hint and of nothing else: `⏵⏵ auto mode on · rotate · wrap · filter chat ○`.
  Shift+Tab still cycles the mode. This needs the keys and 31 cells (60
  columns for all three).
- Otherwise on the band above the prompt, at its left, as before the keys had
  a place under it: `ctrl+x 1 rotate   2 wrap · filter chat ○`. That is
  where they draw on a terminal too narrow for the two places above; when
  the notice's right has no room for them and the hint is anything but the
  cycle hint (a pill such as `1 shell`, or `? for shortcuts` outside the
  permission modes); and on a surface that has not reported its width. An
  armed handoff's `/clear now` and its count are on the band then. There
  the keys take the band's line, a few cells narrower than the terminal (105
  of 110 columns, measured): the count holds its place on a line of 23 cells
  or more, and a narrower line drops it before `/clear now` loses its word. A collapsed band (Ctrl+X Ctrl+A) hides the
  keys and the count with the rest of it. In those two cases the count runs
  unseen, and the `/clear` at its zero still runs.

A turn takes `rotate`, `/clear now` and `wrap` away and leaves `filter chat`.
The keys go as soon as the turn's start, the band or the hint says a
turn runs (measured: the first redraw after Enter, while the prompt's
UserPromptSubmit hooks still run). A key pressed in that moment, while still
drawn, by a click or its chord, toasts
`cs: /rotate did not run: a turn is running` (or `/clear`, `/wrap`) and runs
nothing. Once the key has left, Ctrl+X 1 or Ctrl+X 2 finds no Button to press,
and Claude Code types the digit into the prompt (measured on 2.1.322). A `/clear now` press reads the turn again once
`cs -vet-session` has answered it.
If the band's own drawing fails, the keys leave the row under the prompt
until it next succeeds.

The mod learns the status line's width from
[`.cs/local/statusline-width`](session-layout.md), which `cs-statusline`
writes for the launched conversation whenever the line it prints changes
width. The mod reads it when the band draws, and again every 2 seconds for
as long as the width could move the keys: not on the main screen, nor while
the row is too narrow for the notice and the keys whatever the status line
does. The record names the Claude Code whose status line wrote it, and the
mod takes a width only from its own. To know its own, the mod runs one
process a load, `/bin/sh -c 'echo $PPID'`, whose parent is that Claude Code.
It runs it from a timer once a draw first needs the width, since Claude Code
aborts a process started inside a render it then replaces. With no answer the mod
asks again at its next read of the width, three times a load at most, and
then stops reading the width. The keys take the notice's text, or the band,
whenever there is no such width:

- no record for this conversation: a status line that was never cs's in it,
  one turned off (`CS_STATUSLINE_DISABLE=1` removes the record), a session
  whose control files git tracks;
- a status line holding a character from outside ASCII that is not one of
  its own glyphs, such as a conversation title in Chinese or with an emoji:
  `cs-statusline` cannot tell how many cells that takes and records no width;
- the conversation open in a second terminal: two status lines of different
  widths share the file, so it carries no width while both run, or while a
  process that took the pid of a Claude Code since closed runs;
- a status-line wrapper that runs `cs-statusline` as its child without
  setting `CS_STATUSLINE_PARENT`: the record names the wrapper, never this
  Claude Code (see [statusline.md](statusline.md#data-sources-and-performance));
- no room beside the status line: `CS_STATUSLINE_LAYOUT=band` fills its row
  to the terminal's edge, unless `CS_STATUSLINE_COLS` holds the band at least
  5 cells narrower than the terminal.

A status line replaced by another program inside a conversation that already
recorded a width leaves that record in place, and the keys are placed by it
until the next conversation.

The keys take the notice's text, or the band, too while a mod that loaded
after cs draws a tree of its own where the mode labels go, since nothing
says how wide that is. A mod that loaded before cs and does the same is one
cs cannot see, and its content pushes the keys left by its own width: on a
narrow terminal they then cover the end of the notice (measured with a mod
written for the test). The event cs draws the mode labels' place from names
no such mod, so cs cannot move the keys out of its way. Under the
prompt the keys spell no chord: the row has no cells for one. A chord bound to a key's action
still presses it, and so does a click.

The band is one thin line above
the prompt, two columns in where Claude Code draws its own footer, with a
blank line above it, in two zones. At the left stand the
queue's start press or its count; at the line's right edge stand the
words that say what the session is, then the prompt the rail names, then the
rail of prompts, ending in the line's last cell. Items in a zone stand three cells apart. The line's free
cells fall between the zones, never fewer than three, so the right edge holds
still while the left comes and goes. The left holds the queue's start press,
`▤ run N queued tasks` (`▤ run 1 queued task` for one), or in its place the
queue count below: `▤ run 2 queued tasks   #4 say four   │││┃`.
The queue's `▤` draws in the amber the status line gives its queue count. The right edge carries the features
word, `finishing <task> · gate <elapsed>` while a `/finish` gate runs, and
the mail count below. The band
paints nothing else from the measured background (`CS_TERM_BG_RGB`) and reads no
caps answer; only the amber of the queue's `▤`, and of the count under the
prompt, still read the measurement. The percentage itself stays on the status bar: the band does not
repeat it.

The rail draws only when the cs setting `CS_BAND_PROMPTS` is on (it is
off by default; see [configuration.md](configuration.md#band-settings)).
It is one upright bar per prompt the person sent in this conversation: `│` dim, `┃` dim too for the prompt the band
names (its heavier stroke marks it), `┆` dim for a prompt the engine refused to scroll to. The band names
the newest prompt; with the cs setting `CS_BAND_PROMPT` set to `read` it
names the prompt being read instead (the prompt whose row stands highest on
screen, from the engine's own on-screen reports of the transcript's rows)
and follows the scroll (see
[configuration.md](configuration.md#band-settings)). A press on a bar scrolls the transcript so that
prompt's row is at the top. The band's focus ring never lands on a bar:
the keyboard route is `/cs next` and `/cs prev`, which move one prompt from
the prompt being read, and `/cs first`, `/cs last` and `/cs N`, which go to
that prompt, all mid-turn too, for keybindings. After `/cs ` the prompt
box's typeahead lists the four words a typed prefix starts, then up to eight
prompts, newest first, whose number the typed word starts or whose first line
holds it anywhere, though a row shows that line cut to 80 characters; taking
a row writes the word or the number. That hook
(`prompt.autocomplete`) needs Claude Code 2.1.292 or later, and an earlier
one refuses the whole cs mod. A
refusal is toasted once a session; a prompt no row has drawn since a resume
toasts `cs: that prompt is not on screen yet` once. The prompts come from the
session's transcript, `<slug>/<id>.jsonl` in the directory Claude Code writes
it to: an encrypted session's own `.cs/claude-config/projects`, else
`CS_TRANSCRIPTS_DIR`, else `$CLAUDE_CONFIG_DIR/projects`, else
`~/.claude/projects`. The band takes `CLAUDE_CONFIG_DIR` as the claude it runs
in has it, even when it names another session's `.cs/claude-config`, because
that claude writes its transcript there. cs itself, launching a session from
inside such a claude, reads your shell's own config dir instead, since the
claude it starts runs on that. The band reads the transcript again after each turn
and at session start only when its size or
modification time moved. From a transcript over 4 MiB it reads only the last 4 MiB:
the rail then lists and numbers just the prompts found there, `/cs first` goes to the
first of those, and one toast says so. Only the live branch is listed: a `/rewind`
drops the prompts it abandoned, a `/compact` keeps the earlier ones. Tool
results, slash-command echoes, hook feedback, task notifications, a
teammate's message and the interrupt the engine writes when you stop a turn
are not prompts. The rail ends in the line's last cell, so the queue's press at
the left never moves it while the line has room for every bar. At
most `CS_BAND_BARS` bars draw (10 by default), in what the line leaves after
the inset and the words, and the named bar always among them: the bars
reach the newest prompt, or start at the named one when that prompt
predates their reach. The older prompts collapse into one dim `…N` run at the rail's
start, a cell before the first bar, and the newer into one dim `M…` run at
its end, a cell after the last: `#7 step 7   …6 ┃││││ 3…` with the seventh
of fourteen prompts named under `CS_BAND_PROMPT` `read` and `CS_BAND_BARS` at 5. The rail keeps its
least: the named bar alone, the older prompts folded into `…N` before it
and the newer into `M…` after it, and three cells before that. The words fit what that leaves, so the queue count and the right edge's
words drop and a right-edge word shortens before the rail goes. A right-edge word never shortens past its head, the words
before its first `·`, and `…` (`3 features…`): a cut into the head, such as
`1…`, says nothing, so the word leaves instead and the band fits the line
again without it. The queue's start button keeps its count whole when it
shortens: `▤ run 12…` fits, and a cut into the count, such as `▤ run 1…`,
would name another number, so the button cuts to `▤…` instead. The
start press outranks the rail: where it would leave the line whole beside that
least, the words take the whole line, the rail draws in what they leave, and
a line too narrow for any bar draws no rail. Three cells before the bars, and three cells after any
word before it, the band names its prompt, `#N` and its first line (up to 80
characters),
italic in the theme's light `subtle` gray, cut with `…` when the line is narrower, counted in terminal cells
so a wide character takes two; under ten cells left it names none, and the
rail still ends in the line's last cell. The three cells keep a `…N` run from
reading as the end of a cut name. The name
is as wide as the widest prompt it can show, the named one or a drawn bar's,
padded on its left so it ends three cells before the bars, so a swap never
moves the bars or the words before it. On the
terminal a bar under the pointer swaps its own prompt into that place,
in the same light gray as the named one, until the pointer leaves; the swap follows the mouse, so it
needs Claude Code to receive mouse events (`CLAUDE_CODE_DISABLE_MOUSE` turns
them off). Other
surfaces name the band's own prompt only, since the desktop app paints a card
over a line without hiding what is under it. A conversation with
one prompt draws no rail; a `/clear` empties it, and the rail, like the keys,
draws only in the lead conversation of a cs session.

Unless a `/finish` gate runs, the first word at the band's right edge is the
state of the session's features,
read from
`cs <base> -features --porcelain` after each turn and at session start,
without holding either up, and every 30 s while the band is idle once cs has
been asked. cs gets 20 s to answer; a reading that runs past that stops the
30 s clock, and the end of the next turn asks once more. Only the lead
conversation asks cs, and a base asks only while
the sessions root holds a `<base>@<task>` directory: a feature `/feature`
makes shows when that turn ends. In a base, one feature ready reads
`1 feature · fix-auth ready` (or `3 features · fix-auth ready`) and a press
runs `/finish fix-auth`; two or more ready read `3 features · 2 ready` and a
press runs `/finish`, which lists them and asks which; none ready reads
`1 feature · fix-auth uncommitted changes` or `3 features · none ready`, dim,
with no press. A state reads as the sentence `cs <base> -features` and the TUI
print (`_feature_state_sentence` in `lib/30-worktree.sh`); ready with no commit
ahead of the base reads `no commits`. A feature session (`base@task`) draws no
features word and asks cs nothing: `/finish` lands a feature only from its
base, whose word names it. A cs that fails, cannot start,
or prints a record that is not ten fields with a whole `ahead` and `untracked`
and a known lock and state draws no word, and the mod logs it once.

Two counts draw with no press, each only when it has something to count.
`▤ queue N` stands at the left, where the queue's start press would, while
the cs queue holds tasks but its start press is not offered (the queue is
armed or draining, a turn runs, or an armed handoff's clear key stands
alone). It reads `▤ queue N running` while the queue runs (armed or draining),
its `▤` amber and the rest dim. `mail N`, dim, comes after the right edge's
other words: the `.json` files in the session's mailbox `mail/new/` that
`cs -msg` has not read yet. Both are read behind `.cs/private` in an
encrypted session and in `.cs/local` otherwise, each time the band draws.
Every word takes its terminal cells from what the prompt's name is left:
`▤ queue 2 running` at the left, then the line's free cells, then
`mail 1   #4 say four   │││┃` at the right edge.
The task in progress is
Claude Code's own task list's to show, above the band; the band does not
repeat it.

The mod queues `/color` when a conversation begins inside the running Claude Code, including after `/clear`, rotation, in-app `/resume`, or a context-limit fork; the command reapplies the session accent once the session is idle.

The rotate and wrap keys are chords, never a bare digit: a digit typed to answer a
numbered question belongs to the prompt and to other mods. Each Button answers
an engine action, `strip:jump1` for the rotate (or `/clear`) key and
`strip:jump2` for the wrap key.
On a yes to one question per machine, the installer binds Ctrl+X 1 and Ctrl+X 2
to them in `keybindings.json`, and Ctrl+X R and Ctrl+X W straight to `/rotate` and
`/wrap` (see
[configuration.md](configuration.md#rotate-and-wrap-keys)). A chord that
file's `Global` block binds to an action presses its Button under the prompt
as on the band. While a turn runs it reaches the mod only as long as the key
is still drawn, when the rotate, `/clear now` and wrap presses say so and run
nothing. The mod
reads the file to spell the chords beside the keys where they draw on the
band; the Buttons still answer a click. The band's focus (Ctrl+X Tab) does
not reach under the prompt: it lands on the queue's start press, a features
word that can be pressed, and the keys while they draw on the band. Claude Code re-reads `keybindings.json` while it runs, so a
chord bound after launch works at once (measured on 2.1.292). An encrypted
session launched before `keybindings.json` existed gets the file at its next
launch.

The filter chat key draws after wrap, under the prompt, when cs-filter-chat advertises
`/filter-chat`, while a turn runs too, with no survey or armed handoff; with no
[cs-filter-chat](#cs-filter-chat-not-a-hook-script--a-claude-code-mod) loaded the mod draws no filter chat key. The mod reads the command
list without running a status command. The key is a press: it answers no
chord, only a click, and its label follows the keys' dim `·`:
`rotate · wrap · filter chat ●`.

The key ends in a switch dot:
`filter chat ●` while on, the dot in green, and `filter chat ○`
while off, the dot in the line's ink. A
press asks `cs -vet-session` before it writes, as the mod's other writers do.
A refusal leaves the setting alone and draws filter chat as off. The key reads
`filter chat ●` only while the setting `CS_FILTER_CHAT` is `1`, and the mod's
last `cs -vet-session` answer in this load was not a
refusal. The mod asks at session start in a cs session with `.cs/local`, and
at every step that acts on the control files, such as a press of the clear,
rotate or filter chat key.
A prompt does not clear a refusal. A vet that passes, or a reload, does.
Before the mod's first vet in a load, it reads the setting unvetted.
An accepted press
runs `cs <session> -config set CS_FILTER_CHAT 1` or `0`, the value flipped, then
draws the band and the keys again. The setting survives `/clear`, reload and resume. Filter
chat is off by default. The mod reads the setting as cs resolves it: the
environment pins it, else the session's `.cs/local/config`, else this machine's
file, the last `1` or `0` line of a file winning. Read errors say nothing of the
setting; the mod logs each distinct error except a missing file. Each failed
write attempt toasts cs's last line, and every completed press draws the keys
again, including a failed write.
Duplicate presses wait for the same write and redraw.

The Button's stable element key is `cs-filter-chat`; it carries no action.
cs-filter-chat must hook `ui.press` with `{ plugin: 'cs', element: 'cs-filter-chat' }`, await
`next(e)`, then read the setting the key's handler wrote with `cs <session> -config set
CS_FILTER_CHAT`. The matcher names no component, so it holds for the key under
the prompt as it did on the band. The mod sends no command. When `/filter-chat` changes the
setting through the same `cs -config set`, the mod reads the new value on its
next redraw. Spike 3 measured immediate cross-plugin press hooks with
no transcript rows, while command delivery queued until idle and host state
reset on `/clear` and resume.

The [filter chat key's design and alternatives](superpowers/specs/2026-10-24-band-feed-toggle-design.md)
records those measurements and compares session activation options and layouts for more toggles.

Ctrl+X 1 runs `/rotate`, as if typed: the `rotate` skill draws the purpose from
the conversation. Before it runs, the press writes the conversation id to
`.cs/local/cs.pressed`, so `cs -archive-tasks plan` reports `forced: yes` and
the one-key rotation skips the task-archive question as a forced one does. The
end of the main loop's next turn, whatever ended it, empties the file, and so
does a run the engine refuses, so a `/rotate` typed later in the conversation
asks as a manual one does. Beside it stands `wrap`. That key
runs `/wrap`, which distills memory, replaces `.cs/summary.md`, rotates the
narrative and archives completed task rows: five Opus passes, two of them writing
the memory entries and the summary, minutes and real tokens, so the
press asks first. Ctrl+X 2 opens the engine's own AskUserQuestion dialog —
`Run /wrap for this session?`, with `Yes, wrap up` and `Not now` — and only the
yes runs it; a dismissed dialog, and a `-p` run with nobody to ask, run nothing
and say nothing. A wrap that finished leaves the key nothing to do: `/wrap`'s last
pass writes `.cs/local/wrapped` with the id of the conversation it ran in
(`CLAUDE_CODE_SESSION_ID`, so a teammate's wrap never marks the lead), and
while it names this one the rotate key stands without it. The next turn
that starts from a prompt empties it and the wrap key comes back: queued work,
a new request, or a second `/wrap` (which, if it fails a pass, leaves no marker
of its own). A continuation turn, one started with no prompt as a Stop hook's
feedback starts one, leaves it in place. A summary written any other way
hides nothing, and a wrap that fails a pass
skips the marker. The mod draws neither of these keys, nor the `/clear`
key, while a turn runs or while a survey holds the band. While a turn
runs, the filter chat key, the `/finish` gate word, the features word (with
no press), the queue and mail counts and the rail still draw; under a survey
only the gate word does. Its rotate, wrap and `/clear` keys run slash
commands and the filter chat key runs `cs -config set`, and none submits a
prompt; a queue start, from `/queue` or the band's press, submits one, and
only while no turn runs.

The same button has a second state. Once the `rotate` skill has armed a
handoff (`.cs/local/pending-handoff` names one, or `.cs/private/pending-handoff`
in an encrypted session), the key reads
`/clear now` whatever the context reads, alone
(the wrap key hides: with a handoff armed the conversation has nothing left to
do but the `/clear`), and
Ctrl+X 1 runs `/clear` itself: the conversation ends, and cs's SessionStart
hook starts the handoff's next step in the new one, as it does after a typed
`/clear`. The mod does not touch the marker; the hook consumes it. The button
appears only for a marker the hook accepts: a bare basename, a file in
that marker's store (`.cs/handoffs/` or `.cs/private/handoffs/`), frontmatter still `status: unconsumed`. An empty marker, or one
an aborted rotation left naming a handoff since consumed or gone, leaves the
rotate button in place.

The mod runs `/rotate` when the turn ends with a `forced` verdict in
`.cs/local/context-marks`. Without a matching line it uses 80% of the window.
Set `CS_ROTATE_DISABLE=1` to turn off the heads-up, rotation nudge, forced rotation and queue rotation. cs sets it for a fenced job's claude, whose fence refuses the handoff a rotation writes.
The rotate key stays hidden except for an armed handoff. At launch, the prompt skips the context warning and defaults to resuming.
The switch applies even when the conversation has no matching line in `.cs/local/context-marks`.

The first eligible launch on a machine describes automatic rotation
and how to stop it. It records the notice in `~/.config/cs/rotate-force-notice` (`$XDG_CONFIG_HOME/cs/` when you set that to an absolute path). The
mod schedules the command once per conversation, as if you had pressed Ctrl+X 1. The mod
records the conversation id in `.cs/local/cs.forced` before it schedules
the run, so a `/rotate` that fails is not tried again at the end of every turn. A run
the engine refuses shows as a toast; a run that starts but whose turn ends
without arming a handoff (the skill refused, or was interrupted) is not seen
by the mod, and the rotate button simply stays for you: the forced rotation
is one attempt per conversation, never a retry loop. Only a turn that ended
with an answer counts, on the main loop, in the lead conversation, with no
handoff already armed: an interrupted or errored turn, or a subagent's, starts
nothing. Nor does a turn that ends while a task queue runs its tasks
(`queue.state` at `armed` or `draining` over a queue that holds one): there
[stop-blocks.sh](#stop-blockssh-stop-filechanged-cwdchanged) asks for the
rotation between two tasks and writes `.cs/local/cs.forced` itself, and the
mod only counts down once the skill has armed the handoff.
The run is scheduled from a timer rather than from the turn's own
hook, which the plugin contract refuses a command from. Once the rotate skill
has armed its handoff, the next turn's end starts a 20-second grace: the
keys read `/clear now in 20s`,
redrawn once a second. The count wears the session's own colour while there
is time, the status bar's amber from ten seconds and its crit red under five
(the bar's inks, pinned against `bin/cs-statusline` by `tests/test_mod_rotate.sh`).
At zero the mod runs the `/clear` itself if the handoff is still armed, this
is still the lead, cs still trusts the session's control files, and nothing
waits on you: no turn running, no question dialog open, no survey above the
prompt, and the band or the hint under the prompt drawn since the count's
tick before zero. Otherwise the count stops and a toast says
why: `/clear did not run: a turn is running`, `a question is waiting for an
answer`, `a survey is waiting above the prompt`, `the handoff is no longer
armed`, `this conversation is no longer the session's lead` or `neither the
band nor the hint drew, as under a picker; the clear key returns with the
band`; cs's refusal
of the session reads `no rotation in this session: <reason>`, toasted at that
zero also when an earlier check said the same; a read that fails at zero
reads `/clear did not run: <error>`. The clear key then waits for you where
the mod's band is drawn; under a band another mod has taken there is none, so
type `/clear`, or let the next turn's end start the count again. Ctrl+X 1 during the count clears at once. A press while the mod's own `/clear` is
still running does nothing, so it cannot clear the conversation that `/clear` opened. Sending a prompt, from
the composer or anywhere else a prompt enters the session, stops the count;
the next turn's end starts it again from 20. A `/clear` from anywhere else
(typed, or another plugin's) ends it too. The count is module state: it does
not survive a reload of the mod, and every path that ends it cancels its
timer, because a timer started before a `/clear` keeps firing after one
(measured). At zero the mod re-reads the handoff with the SessionStart hook's
own rule (frontmatter opened and closed by `---`, `status: unconsumed`
inside), so a truncated handoff is never cleared into.

Another mod can take the band above the prompt. A mod loaded before this one
that answers the band's render without passing it on keeps this mod's band
from drawing, and this mod gets no notice of it. A picker such as `/model`'s
takes the band's place the same way. The mod reads a band not drawn from its
own band hook not having run since the count's last tick: each tick asks for
a redraw, and the engine raises the band within 20 ms of one (measured on
2.1.322). The count then runs unseen. The mod takes every key it put in the
row under the prompt, the clear key and its count among them, since nothing
would redraw them; they come back when its band is raised again.

What happens at zero turns on the hint under the prompt, which the engine
still raises under another mod's band (34 to 36 times a count) and not while
a picker is open (none in 29 s with `/model`'s open; measured on 2.1.322). The
engine holds a `/clear` run under a picker until the picker closes, and the
mod has no way to take it back. When the engine raised neither the band nor
the hint between the tick before zero and the end of the zero's checks, the
count stops with no `/clear` and toasts `/clear did not run: neither the band
nor the hint drew, as under a picker; the clear key returns with the band`.
The mod knows only that nothing of its own drew, so the toast names a picker
as a likeness, not a cause. When the picker closes the band draws again with
the clear key and no count, and the next turn's end counts again. A picker
opened in the count's last second, after that tick's redraw, still reads as a
count seen: the `/clear` runs and the engine holds it until the picker
closes. When the engine raised the hint and not the band, as under another
mod's band, the mod runs the `/clear` on time and then toasts `the count to /clear
reached zero unseen: the band above the prompt was not drawn; /clear has
run`, whatever part of the count before that stood on screen. The toast
follows the `/clear` because one shown before it leaves the screen with the
conversation. The mod drops what the taken band last said of a turn; the
main loop's turn events and the hint under the prompt say whether one runs.

These limits come with a taken band. Only the band's render says a survey is
up, so the mod does not see a survey the engine opens while another mod has
the band, and the `/clear` runs under it, unless that mod passes the band on
under a survey. What the band said of a survey lasts one count: a
survey the band drew during the count, before another mod took the band,
keeps that count's `/clear` from running even if you have dismissed it since
(`/clear did not run: a survey was waiting above the prompt when the band
last drew`), and the next count starts without it and clears on time,
whether or not the survey is still up. A survey drawn before the count began,
under a band taken since, is likewise not seen. The mod sees another plugin's question dialog either way, through the
dialog's own render: the dialog takes the prompt's place, the engine does not
raise the band while one is open, and it does not refuse a `/clear` run under
one. A band raised after a dialog says the question is answered; under a
taken band none is raised, so a question answered inside the count's last
second still stops that zero. Whether the mod's own questions (the queue's, the wrap key's) reach that
render is not measured.

When the count starts, the mod toasts the handoff's next step once:
`cs: next step: <line>`, the first non-empty line of the handoff's `Next Step`
section (a `#` line inside a fenced block is the step's text, not a heading;
a line that opens or closes a fence is skipped), cut to 160 characters with an
ellipsis. One toast per armed handoff: a count the next turn's end restarts for
the same handoff, and the band's redraws, say nothing more; a handoff armed
after the `/clear` in the same process is toasted in its turn. A handoff with
no `Next Step` section toasts nothing, and a count a prompt stops before the
toast's timer fires toasts nothing. The mod opens no pane.

Each main-loop turn that ends with a handoff armed leaves its outcome in the
session log: `.cs/local/session.log`, or `.cs/private/session.log` in an
encrypted session. A rotation that clears leaves three lines:

```
[2026-12-22 14:05:09] Auto-clear: turn ended (answer), handoff armed
[2026-12-22 14:05:09] Auto-clear: count started
[2026-12-22 14:05:29] Auto-clear: /clear ran
```

Any other outcome has a line of its own, so `grep Auto-clear` on that file
says why a `/clear` did not come. The rows marked yes also add one dim row
to the transcript, in the toast's words; the model does not see it.

| Line after `Auto-clear:` | When | Row |
|---|---|---|
| `no count: rotation disabled (CS_ROTATE_DISABLE=1)` | the turn's end starts no count | no |
| `no count: turn not answered (<reason>)` | the turn was `aborted`, or ended in a `refusal` or an `error` | yes |
| `no count: control files refused (<refusal>)` | `cs -vet-session` said no or gave no answer; when it said no because git tracks a control file, only the row appears | yes |
| `no count: the handoff is no longer armed` | another process consumed it as the turn ended | yes |
| `no count: the turn's end failed (<error>)` | a step before the count threw | yes |
| `no count: not this session's lead` | a teammate or another claude in the same directory | no |
| `no count: one was running as the turn ended` | that count's own lines say what became of it | no |
| `count stopped by a prompt (<origin>)` | `composer` is you; `task-notification`, `peer` and the rest are Claude Code's names for other senders | no |
| `count stopped by a /clear from elsewhere` | a typed `/clear`, or another plugin's | no |
| `count stopped by the clear key` | the press's own outcome follows | no |
| `clear key: <toast>` | the press ran no `/clear` | yes |
| `clear key: a prompt or another press came while cs answered` | the mod dropped the press | no |
| `<toast> (turn=0 hint=0 band=0 bandDrawn=0 hintDrawn=0 dialogDrawn=0 survey=0)` | the count reached zero and refused | yes |
| `/clear threw (<error>)` | Claude Code refused the `/clear` | yes |
| `mod loaded with a handoff armed; no count` | a launch or a reload of the mod, which drops a running count | no |

The first three flags say where the mod last heard that a turn runs: the
turn's own events, the hint under the prompt or the band. The next three say
what Claude Code drew since the tick before zero. The last is the band's word on a survey.
A `turn ended` line with nothing after it means the turn's end never
finished. A `count started` line with nothing after it means the count's
clock stopped. No line at all means no main-loop turn ended with the handoff
armed, for example because something armed it after the turn's end, or that the
mod could not write one.

The mod appends each line through `cs_append_inside` in the deployed
`cs-shared.sh`, as the hooks do. It writes nothing behind a locked vault
or while git tracks a control file (the transcript row still appears), and refuses a `session.log` that links out of
the session. The count and the `/clear` never wait for a line. When a write
fails or takes over 10 seconds, the mod says so once a load, in one transcript row with the error.

A conversation born of a `/clear` the mod sees can already be at the forced mark
when its first turn ends. The mod shows a toast once and skips forced rotation
for that conversation to prevent a loop. The rotate button stays available.
A conversation met at launch, after a reload or through `/resume` can rotate
even if it starts at the forced mark. A handoff you arm by hand still gets the countdown.

The mod takes the session's folder from `CLAUDE_SESSION_DIR`, which the launch
exports and the hooks read first, when the sessions root names that folder and its
`.cs/local/state` names the mod's own conversation. Otherwise it takes the
conversation's cwd. A shell command that holds `cd dir && ...` leaves the cwd in
`dir`, so the lead keeps its keys, its count, its `/clear` and its log lines
whatever folder its shell is in. A claude that only inherits the variable (a
`claude -p` the lead ran, a claude opened in another project) is not the
conversation the state names, as only the lead's SessionStart binds it, so the
mod judges that claude by its own cwd. After a `/clear` the state names the
conversation before it until SessionStart binds the one it opened, and the mod keeps
the folder meanwhile. The mod reads the transcript for the prompt bars from the same
folder, because a shell's `cd` does not move that file. The filter chat key draws only
while the cwd is the session's folder, because `cs-filter-chat` reads its setting
under the cwd.

The button is for the lead conversation of a cs session only: past the threshold
the mod also checks that the session's folder has `.cs/local`, that `.cs/local/disabled` is
absent, that the sessions root (`CS_SESSIONS_ROOT`, else `~/.claude-sessions`) has an
entry, under the directory's own name or the `session_name` its state records, that
resolves to the folder, and that its own conversation id is the `claude_session_id` in
`.cs/local/state`. A teammate claude in the same directory, or a plain Claude
conversation, gets no button, because the handoff the skill writes carries that
id and arms the marker cs launched the lead with. A cloned repository that carries
a `.cs/local` of its own gets none either, since nothing inside a directory can
prove the directory a session. The plugin's own id follows
`/clear` (measured: after a `/clear` the band returned only once
`.cs/local/state` named the new transcript), and cs's SessionStart hook rebinds
`state` on every fresh conversation, so the lead keeps its button across
rotations. Every render asks the engine for the conversation's id, reads the handoff
marker (and the handoff it names), and lists the queue
and the mailbox. With no handoff armed and rotation on, it reads
`.cs/local/context-marks`, and asks the engine for context usage only when that file has
no line for this conversation. Once it has something to draw, the filter chat key included, it also checks
that this is the lead (the sessions root and `.cs/local/state`), lists the
engine's commands for `/filter-chat`, and reads the
session's colour, the filter chat setting's files and, with a key to draw, the status line's width record. The band renders a handful of times per turn, not per keystroke.


`install.sh` deploys the mod's five files (`.claude-plugin/plugin.json`,
`hooks/hooks.json`, `hooks/register.tsx`, the settings reader `hooks/cs-config.ts` and the spinner tips file `tips.json`)
under `~/.claude/skills/cs/`
beside the skills (the installer replaces a symlink an earlier opt-in left there
with a real directory), and `cs -uninstall` removes the directory. Claude Code
loads function-hooks plugins only behind `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1`,
an early-access flag, so every `cs <name>` launch exports it for that session. A
`claude` started outside cs has the flag only if its shell carries one (a shell
inside a cs session does), and without the flag there is no button. The flag is
not scoped to cs's own mod: any other function-hooks plugin on the machine loads
in cs sessions too. cs keeps a value the shell already set (0 keeps function
hooks off), and `CS_NO_FUNCTION_HOOKS=1` leaves the session without the flag
even when the shell carried one. cs writes no settings file.


When Claude Code loads the plugin, at process start or on a plugin reload but
not on `/clear`, the mod writes `.cs/local/cs.heartbeat` (one UTC
timestamp) when the session's folder, found as above, has `.cs/local`, the sessions
root has an entry for it (as for the button), and `cs -vet-session` passes, and `cs -doctor` reports the mod by
that file inside a session: `last loaded <stamp> in this session` as OK, or a WARN
when the directory is there and no heartbeat is, naming the ways that happens
(no cs launch since the install, function hooks withheld by
`CS_NO_FUNCTION_HOOKS` or a preset `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=0`, or
a Claude Code that no longer loads mods behind the flag). Doctor reads the
heartbeat rather than the directory because a machine's policy can load a mod
and never run it. The stamp is the load's, so an old one in a long
conversation does not mean the mod stopped. Doctor says nothing when the mod is not installed, or outside
a session. The deploy-drift check compares the deployed files against `mods/`
in the checkout the way it does hooks, commands and skills.

Two facts about the plugin runtime shape the code. A module reads the
environment through `$.env.get` with a literal name, which `claude plugin
validate` lists, so a render reads each variable it needs by name: the
rotation switch `CS_ROTATE_DISABLE`, the prompt
bars' `CS_BAND_PROMPTS`, `CS_BAND_PROMPT` and `CS_BAND_BARS`, the inks'
`CS_TERM_BG_RGB` and `CS_TERM_THEME`, the filter chat key's `CS_FILTER_CHAT`
and `XDG_CONFIG_HOME`, and `CLAUDE_CONFIG_DIR`, `HOME`, `CS_SESSIONS_ROOT` and `CLAUDE_SESSION_DIR`
to find `keybindings.json`, the settings files, the sessions root and the session's folder. For the
rotation switch, the prompt bars, the theme and the background, a value a settings
file gives comes first unless the shell exports the key. The
defaults and the twelve ink triplets (the eight session colours, and amber and
crit for a light and a dark terminal) are literals in `register.tsx` that
`tests/test_mod_rotate.sh` pins to the status line's. The
module state the forced mode keeps (the countdown, the conversation it is
judging) is reset by a hot reload, which drops a running countdown and adopts
the conversation it meets next unjudged.

The mods hand Claude Code every toast, `$.ui.ask` dialog, `$.ui.log` notice,
slash-command reply and command registration from tables they export: cs in
`register.tsx` (`TOASTS`, `ASKS`, `LOGS`, `CLEARS`, `REPLIES`, `COMMANDS`), cs-update in
`register.tsx` (`TOASTS`, `LOGS`, `REPLIES`, `COMMANDS`),
cs-panel in `register.tsx`, `draw.tsx` (`WORDS`) and `settings.ts`
(`LABELS`), cs-filter-chat in
`words.ts`. `tests/test_mod_tables.sh` fails when a call site writes
such a line inline. Claude Code leads a toast, a notice and a command reply with
the plugin's name, so no line starts with it. Exported functions draw the
band, the cs-update and cs-panel panes and the cs-mermaid fence (`drawBand`,
`drawPane`, `Drawing`, `drawFence`) from a view, so a tool outside cs can draw them from a
fixture.

The mod also registers `/queue`, marked immediate so it runs while a turn is
in flight instead of waiting for it to end. `/queue <task>` runs
`cs -queue add "<task>"` through `$.process.run` by the path the launch
exports in `CS_BIN` (no shell; the claude process's `PATH` is not the
launching shell's), and `/queue` alone runs `cs -queue list` and prints it.
When the list has a `Queued (N)` heading and the queue's state file
(`.cs/private/queue.state` in an encrypted session, `.cs/local/queue.state`
otherwise) is not `armed` or `draining`, the mod then asks through `$.ui.ask` whether to start
them. Start and Compact then ask how the tasks run (In this
conversation, In subagents, As workflows; free text under "Other" is refused
with a toast) before anything runs, and Start runs `cs -queue start` with
`subagents` or `workflow` for those answers, and when neither the main loop's turn
events, the band nor the hint says a turn runs it also sends one `$.prompt.submit`, since the Stop hook hands over
each task only as a turn ends; Not yet runs nothing; Compact
calls `$.session.compact()` and then does what Start does, and a compaction a
hook vetoes or the engine refuses (it refuses while a turn runs) leaves the
queue unarmed and says why in a toast; a dismissed dialog runs nothing. A
refused start or prompt shows as a toast.
The child inherits the claude process's environment, so the
`CLAUDE_SESSION_META_DIR` the launch exported picks the session's queue. A
refused task (more than one line) prints cs's exit code and the end
of its stderr as cs wrote them. `/queue` with only spaces lists the queue, as bare
`/queue` does.

![Statusline without queued tasks, two pending tasks, then statusline with two queued tasks](https://raw.githubusercontent.com/hex/claude-sessions/main/assets/queue.svg)

`/finish` gets a toast at each end. While `cs <base> -integrate-feature` and
`-retire-feature` run, cs replaces a progress record at each step
(`finish-progress.json`, see [session layout](session-layout.md#machine-local-files-cslocal-gitignored)).
The `/finish` skill's prompt (the `skill.prompt` event, which fires for a typed
`/finish` and for the conversation `cs <base> -finish` launches) starts a
one-second `$.clock.every` watch that reads the record. A run's first running
step toasts `cs: finishing <task>`, and its outcome toasts
`cs: landed <task> <sha7> -> <base sha7>`, `cs: /finish <task> refused: <reason>`
(the first line of cs's refusal) or `cs: retired <task>`. The toast cuts a task
name past 60 characters, as `/queue`'s toast does. Each toasts once: the mod keeps
which steps of which run (the record's `id`) it has shown, and the record the
watch finds when it starts belongs to an earlier run, so the mod never toasts it.
While a real gate runs (not `-- true`, and not one `--ci-green` skipped), the
band above the prompt carries `finishing <task> · gate <elapsed>` at its right
edge, before the mail count and the rail, dim, redrawn each second, during the turn as well. The gate counts as running only while the
record's `pid` is alive (`kill -0` through `$.process.run`, once a second while
a step runs), so a cs process that a signal ended leaves no band behind. The watch
ends at the first read after the turn that ran `/finish` is over with nothing
running. The rotation keys draw before the gate word on the same line when both show. An
integrate or retire run from a shell, outside `/finish`, starts no watch and
toasts nothing. The mod does not hook `command.run` for this: the contract scopes
it to slash commands and registered ones, and says nothing of skills.

Tests: `tests/test_mod_rotate.sh` runs the bun unit tests under
`mods/cs/test/` (a fake engine drives the band, the press and the
heartbeat) and `claude plugin validate` when each binary is on PATH, and
always checks the manifest, the threshold pin, and that the installer and
the launch name the mod and the flag.

## cs-update (not a hook script — a Claude Code mod)

`mods/cs-update/` is a Claude Code function-hooks plugin, deployed and gated
the same way as the `cs` mod: `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1`, which every
`cs <name>` launch exports and `CS_NO_FUNCTION_HOOKS=1` withholds even when the
launching shell already carries it.

The mod reads two variables the launch exports, and `HOME` and `CS_SESSIONS_ROOT` to find
the notes cache and the sessions root:
`CS_UPDATE_AVAILABLE`, the pending version, exported only when a launch finds
a newer cs, and `CS_BIN`, the path of the running cs, exported on every
launch. A third, `CS_UPDATE_DECLINED`, names the pending version when the
person answered no to the launch's own question (`~/.cache/cs/update-declined`
keeps that answer): the mod then toasts one line, `cs X.Y.Z is available · run
cs -update to install it, or /cs-update for the notes`, and opens no pane
until `/cs-update` asks for it. Without `CS_UPDATE_AVAILABLE` there is nothing to show, so the mod opens no
pane and toasts nothing.
Present, the mod reads the changelog span the launch's check cached at
`~/.cache/cs/update-notes-full-<version>` (KEEP IN SYNC with
`check_update_notify` in `lib/20-update.sh`), strips its markdown the way
bash's `_md_strip_inline` does, and opens one pane titled `cs <version> is
available`. A version that cached no span, or a span the cache lost, still
opens the pane with a one-line fallback instead of a blank body.

The pane is for the lead conversation of a cs session only. The mod finds the
session's folder as the `cs` mod does: `CLAUDE_SESSION_DIR` when this
conversation is that folder's lead, else the conversation's cwd. The sessions root
must name the directory, by its own name or by the `session_name` its state
records, as the `cs` mod asks. The mod then checks `.cs/local/state`'s
`claude_session_id` against its own conversation id, as the `cs` mod's button
does. A `.cs/local/disabled` file refuses the pane outright. A teammate
claude in the same directory reads the same state file and does not match, so
it gets no pane of its own. A cloned repository that carries `.cs/local` gets
none either.

The launch pane opens once per load of the mod (a launch, or a plugin
reload) and not after `/clear`, whether or not the update key was pressed. `/cs-update`, which the mod registers at every load, opens the
same pane on demand: after a dismiss, with the `/config` row off, or with
nothing else having shown it. Run from a teammate, or in a directory the
sessions root does not name, it says the pane belongs to the conversation cs
launched; run with nothing pending it says so instead of
opening an empty pane.

Pressing `1` runs `cs -update` through the engine's own process runner
(`$.process.run`, the path from `CS_BIN`; no shell, since the claude
process's `PATH` is not the launching shell's), with a ten-minute timeout for
the download, the checksum and the signature. The pane shows `updating…`
while it runs and hides the key so a second press cannot start a second
installer; a failure keeps the key for another try and says what happened: a
non-zero exit shows `cs -update exited N.` over the last five lines of
stderr, a run that could not start shows `cs -update did not run:` and the
error, and a launch that set no `CS_BIN` says to run `cs -update` from a
shell; a clean exit retires the key
and the pane keeps the outcome ("Update finished. Takes effect on your next
launch.") until it is dismissed, since the new files take effect only on the
next launch for the rest of this claude: an update that changes this mod replaces its
deployed files, and Claude Code reloads it as soon as they land. `Esc`
closes the pane at any point.

That reload resets the mod's module state mid-pane, which would otherwise
blank a pane showing "Update finished" or offer the key again during a run. The
update key keeps its state in `.cs/local/cs-update.done`: the press writes
the version, `running`, the time and the version `~/.claude/hooks/cs/.version`
names then, and a clean exit replaces those with the version and the outcome
line. A failed run empties the marker, which gives the key back. The installer
writes that version stamp before the mod's own files, and the reload those
files cause can end both the run and the module that pressed the key before
either writes the outcome. A reloaded module that finds the stamp changed since
the press draws "Update finished" at once and writes it to the
marker. Any version counts, since `cs -update` installs the latest release,
which can be newer than the one the launch saw. A reinstall of the version
already installed leaves the mod's files in place, so nothing reloads: the run ends
normally and writes its own outcome. The engine re-renders the open pane the instant it reloads the module, which can come
before the reloaded module's `session.start` runs, so the reloaded module reads the marker back and redraws the
pane from its own next render, running or finished. That redraw asks the lead check first,
so a directory the sessions root does not name gets no pane back. While the marker says `running`, a reloaded
module reads it once a second, since the module that pressed the key can
outlive the reload and write the outcome after the reloaded module has read
it. A `running` marker older than the update's ten-minute timeout means
something ended the run, and reads as stale, so the key comes back. A press on an idle pane reads the marker first and starts no installer when it names a finished or running update. A pane dismissed before the install landed
opens again at the reload: `session.start` reads the marker and shows the running or
finished pane, with the `/config` row off too. `/cs-update` after the reload reads the
marker as well, so it never offers the install a second time. The mod clears the marker (writes it empty, since `$.fs` offers no
delete) once it names a version that is no longer pending or a run past that timeout: at the next launch,
at the pane's redraw after a reload, or at a `/cs-update` run while another
version is pending. A `/cs-update` with nothing pending says so before it reads
the marker, and leaves it. In a directory the sessions root does not name, or
while `cs -vet-session` refuses the session (git tracks its control files), the
mod writes neither the marker nor its heartbeat and
leaves a stale marker in place.

The `/config` row `cs-update.showReleaseNotes` (on by default) turns off the
launch pane and, for a version declined at the launch's question, the one-line
toast that stands in for it; `/cs-update` still opens the pane with the option off.

`install.sh` deploys the mod's three files (`.claude-plugin/plugin.json`,
`hooks/hooks.json`, `hooks/register.tsx`) under `~/.claude/skills/cs-update/`,
the same layout as the `cs` mod, and `cs -uninstall` removes the directory. It
places them last, after every other file, the install record, the completions,
the settings merge and the version stamp. After them come the report (the
placed count, the list of files kept because cs did not write them and the
completion setup hints), then, where they apply, the offers to add `cs -shell-init` to
the shell's startup file and to install ripgrep (each a question on a terminal, a short
note without one), and the closing line. After the installer, `cs -update` prints
`See <releases page> for what's new.`; a cs run from a checkout prints the notes from
its `CHANGELOG.md` instead. Claude Code reloads a mod soon after its files
change (0.4 to 0.7 s measured on 2.1.319). A key press older than 10 s no
longer holds the process it started, and every real update runs longer than
that, so the reload can stop `cs -update` during the report, which takes about
0.16 s from the module landing to the installer's exit, before that last
line. The install has finished its work by then, and the version stamp is how
the reloaded pane knows it. A run stopped before the mod's
files leaves the mod at its previous version, and the record still names it, so
running `cs -update` again finishes the install. When
Claude Code loads the plugin, the mod writes `.cs/local/cs-update.heartbeat`
(one UTC timestamp) when the session's folder has `.cs/local`, the sessions root names it
(as for the pane) and `cs -vet-session` passes, and `cs -doctor` reports the
mod from that file through the same `_doctor_check_mod` check it runs for
the `cs` mod: OK naming when it last loaded in this session, or a WARN naming the
ways it has not (no cs launch since the install, function hooks withheld by
`CS_NO_FUNCTION_HOOKS` or a preset `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=0`, or a
Claude Code that no longer loads mods behind the flag).

Tests: `tests/test_mod_update.sh` runs the bun unit tests under
`mods/cs-update/test/` (a fake engine drives the pane, the update key and the
lead gate) and `claude plugin validate` when each binary is on PATH, and always
checks the manifest and its `/config` field, the cache-name pin against
`lib/20-update.sh`, and that the installer and doctor name the mod.

## cs-mermaid (not a hook script — a Claude Code mod)

`mods/cs-mermaid/` is a Claude Code function-hooks plugin, deployed and gated
the same way as the `cs` mod: `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1`, which every
`cs <name>` launch exports and `CS_NO_FUNCTION_HOOKS=1` withholds. It reads two
environment variables (`CS_TERM_THEME` and `CS_TERM_BG_RGB`, cs's reading of the
terminal), writes no file and runs no process. Unlike the `cs` mod it needs no
cs session: with function hooks on it draws in any directory. The flowchart
instruction lives in a cs session's `CLAUDE.local.md`.

![Reply prose, then the same prose with a drawn Mermaid chart](https://raw.githubusercontent.com/hex/claude-sessions/main/assets/mermaid.svg)

It hooks one event:

- `ui.render` on `AssistantMessage` (terminal surface only). A reply with no
  ` ```mermaid ` fence goes to the engine untouched. A fence indented four or
  more columns (a tab counts to the next multiple of four) is an indented code
  block, as CommonMark reads it, and stays with the engine; one indented up to
  three draws. Inside a list item the columns count from the item's content
  column, past its `-`, `+`, `*`, `1.` or `1)` marker and the blanks after it,
  and a fence may open on the marker's own line: a fence under `1. flow:` at
  four columns draws, and one four columns past the item's content stays
  source. The scanner checks list continuation from the outermost item inward.
  A line left of an item's content column ends that item if it starts a block
  within three columns of its parent's content column, follows a blank line in
  that item, or follows a fence mark, heading, thematic break or indented code
  at that level. The previous-line checks
  use each item's content column: four spaces make indented code; a fence,
  heading or thematic break counts only within `min(3, item indent - 1)` spaces.
  A mermaid fence still
  open when its item ends draws up to there. A mermaid fence closes on a bare
  line of three or more backticks. A mermaid fence inside another code block (a
  ` ```markdown ` or bare ` ``` ` one, four backticks or tildes) is that
  block's text and stays source. A reply with a fence is split
  into prose, which goes back to the engine (so the reply keeps its opening
  bullet, on its first part only), and fences, each parsed (`hooks/parse.ts`) and
  laid out (`hooks/layout.ts`) in character cells; the last 32 layouts are
  kept, since a streaming reply re-renders on every flush. Nodes are solid
  blocks, three rows tall, taller or wider where more than one edge meets them,
  coloured by their role in the flow, in a light or dark palette: the `theme`
  row of `/config` decides for a built-in theme (`dark`, `light` and
  their `-daltonized` and `-ansi` kinds); under `auto` or a `custom:` theme the
  terminal cs read decides, `CS_TERM_THEME` first, else the luminance of
  `CS_TERM_BG_RGB`, else light. Both come from the environment cs launched
  claude with. A claude started outside cs has neither, and a teammate pane,
  whose environment comes from tmux, can lack both: either draws light. A cs
  config change or a terminal theme switch after launch shows from the next
  launch. Every line and label colour reads at 4.5:1,
  with 0.1 to spare, on white, cream (252;247;229), Solarized Light
  (253;246;227) and 251;246;233 under the light palette and on black, #1C1C1E
  and #282C34 under the dark one, and every label on its fill. A decision (`{ }`, `{{ }}`, or any node with two
  or more outgoing edges) amber, an end (a node edges arrive at and none leave, a
  `(( ))` circle included) grey, a start (a node edges leave and none arrive at,
  or any other `(( ))` circle) green, every other step lavender.
  Mermaid itself fills every node the same; the roles are the terminal's
  reading of the chart, and `style`, `classDef`, `class` and `:::` fills win
  over them, as does a shape over the edge count. Edges are box-drawing glyphs
  with `▼▲►◄` heads, a shared cell is always a crossing (`┼`), and each label
  sits beside its edge's first vertical run, so the corner and the head stay; a
  label that answers a decision (`yes`, `pass`, `healthy`; `no`, `fail`,
  `degraded`) is drawn in green or red, any other in the line colour. The mod turns a left-to-right chart wider
  than the terminal top-down. It measures the terminal: beside a docked pane
  the transcript is narrower, and a chart sized to the terminal can wrap
  there. A fence the parser refuses (any statement outside the supported
  subset refuses the whole chart: subgraphs, self-loops, non-flowchart
  diagram types, more than 200 nodes, 400 edges or 60-cell
  labels) or one still too wide stays a code block with `mermaid: <reason>`
  under it.

After a chart in a list, `splitReply` removes the indentation of the enclosing
items still open on each prose line. It starts a separate prose part when one
of those items ends, so a numbered sibling can start a list. It removes the
item's final line break; only the last item in a list loses the remaining
trailing whitespace, as marked does. It keeps the list
markers and the indentation of items opened after the chart. On a continuation
that reaches an enclosing item's margin, it expands each tab to four spaces
before removing indentation, as marked does. Lazy lines keep their literal text.

The scanner follows marked 15.0.12, whose block rules Claude Code's bundle
carries. Known differences from it remain. The scanner does not track HTML blocks
such as `<details>` or blockquotes inside list items. A tab immediately after a
list marker, a lone CR line break, or a lazy nested line under a wide numbered
marker can give different fence boundaries. Openers ` ````mermaid ` and
`~~~mermaid` stay source by design, as do replies whose
only Mermaid fences are empty. Because the engine reads prose parts separately,
an ordered list a chart splits numbers each later part from that part's first
source number, where marked counts on from the list's first number. For
example, a `1.` or a `3.` after a chart that follows `1.` shows as written,
where marked shows `2.` in the whole reply.

cs adds a `cs:mermaid-diagrams` section headed `Diagrams` to `CLAUDE.local.md`
when it creates a session, or on migration when the sentinel is absent. The
instruction says flowchart fences draw here: add one only for a flow that
branches, loops or has four or more stages, never for a task list or numbered
steps; one fence, short labels, no subgraphs, `{ }` for a decision, `(( ))` for
a start or end, `[ ]` for a step. Claude Code reads the file into each request's
system prompt without adding it to the transcript each turn. This delivery
does not depend on an organization allowing a user-tier `prompt.compose` hook.
To opt out, delete the section's prose and keep `<!-- cs:mermaid-diagrams -->`;
migration leaves that tombstone alone. Outside a cs session, the mod adds no
diagram instruction; the show-me skill still covers an explicit ask.

`cs -doctor` lists the instruction as `diagrams`, carried by `CLAUDE.local.md`.
The row reads `on` when the managed section has prose, `off` for a tombstone
or an absent section. Its off switch is to delete the prose under
`cs:mermaid-diagrams`. `CS_NO_FUNCTION_HOOKS` does not affect this row.

The `/config` row `cs-mermaid.drawDiagrams` (on by default) controls drawing
only: off, fences show as source. It leaves the `CLAUDE.local.md` instruction
in place, as does `.cs/local/disabled`. The instruction reaches every Claude run
started in the session directory, including headless `claude -p` and subagents,
because the engine loads `CLAUDE.local.md` itself.

The mod also ships a skill, `skills/show-me/SKILL.md`, which the engine lists
as `/cs-mermaid:show-me`. Its description names the asks that call for a
picture ("show me", "draw it", "diagram this", "how does X work" about a flow
or a layout), so the model picks it unasked when one fits; the body puts a
`graph TD` flowchart first, in the subset the mod draws, then text sketches
(pseudocode, a call tree, a component tree, a file tree, a diff) for
structure without a flow. The `/config` row leaves the skill in place: with
drawing off, its flowchart shows as source.

`install.sh` deploys the mod's seven files (`.claude-plugin/plugin.json`,
`hooks/hooks.json`, `hooks/register.tsx`, `hooks/parse.ts`, `hooks/layout.ts`,
`hooks/text.ts`, `skills/show-me/SKILL.md`) under `~/.claude/skills/cs-mermaid/`,
and `cs -uninstall` removes the directory. The mod writes no heartbeat, so `cs -doctor` has no
"last loaded" row for it.

Tests: `tests/test_mod_mermaid.sh` runs the tests under `mods/cs-mermaid/test/`
with `claude plugin test` (they use the engine's own `claude-code/testing` kit:
the parser, exact picture fixtures for the layout, the inline drawing, the
fallback to source and the drawing option) and `claude plugin validate` when
`claude` is on `PATH`. The engine tests skip when `plugin test` is unavailable;
the hook inventory check skips when validation cannot list function hooks.
The shell suite always checks the manifest, its `/config` field and that the
installer names the mod. `tests/test_mermaid_section.sh` checks the session
instruction and tombstone, and `tests/test_migrate_claude_md.sh` covers migration.
After changing `mods/cs-mermaid/hooks/`, run `./build.sh` to refresh the payload
hashes in `install.sh`.

## cs-images

`mods/cs-images/` is a Claude Code function-hooks plugin, deployed and gated
the same way as the `cs` mod: `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1`, which every
`cs <name>` launch exports and `CS_NO_FUNCTION_HOOKS=1` withholds. Unlike the
`cs` mod it needs no cs session: with function hooks on it draws in any
directory. It draws a picture wherever a reply has a line holding
only `![short name](/absolute/path.png)`, outside a code block. The path must
be absolute and have no spaces. It accepts `png`, `jpg`, `jpeg`, `gif`, `heic`,
`webp`, `tif`, `tiff` and `bmp` files, in any letter case. Prose around a picture stays with the engine's renderer.

Real pixels work in kitty and Ghostty, or iTerm2 3.5 and later. Inside tmux,
every terminal needs tmux 3.3 or later with `allow-passthrough` and
`focus-events` on. iTerm2 draws `png` and `rgba` bytes and also needs Claude
Code's fullscreen display. Inside tmux, iTerm2 requires `allow-passthrough`
set to `on` rather than `all`, and a tmux window no bigger than the terminal.

Everywhere else, pictures draw as coloured block glyphs. Under blocks they
are previews, small text is not readable, and transparent areas draw black.
The first picture of a
session draws as an `Image`, then the mod asks `$.ui.blit` whether the
terminal shows it. That picture can show blank for a moment while the mod
finds out. A refusal switches drawing to a `Raster` of fitted
block glyphs, with 8 by 8 samples per cell. A transient refusal such as
`not mounted` asks again. A failed `png` conversion, or a converted `png`
over 2 MiB, also uses blocks, without asking the terminal.

Each drawn picture, pixels or blocks, sits one line below the text above it.
Under it, a `▣ open image` button in the theme's `suggestion` blue runs
`open <path>`, which opens the file in its default app (Preview for `png` and
`jpg`). Each press opens the file again, in a reply of any age.
When `open` exits non-zero, a transcript line says
`cannot open <path>: open exited <code>: <stderr>`. A picture the mod cannot
draw keeps its error line and gets no button.

The `/config` row `cs-images.drawImages` is on by default; off, the image
line stays text. `cs-images.cellHeightRatio`, 2 by default, sets the
terminal cell's height divided by its width. Values outside the finite
range 1 to 5 use 2 and produce one debug line naming the value. Nothing
reports a terminal's cell shape to a mod. A line height of 1.5 needs a
ratio of 3.

The cs setting `CS_IMAGE_COLUMNS`, 80 by default, sets the most columns a
picture takes. `/cs` lists it in its `Terminal` group as `Picture width
(columns)`. A picture takes at most that many columns and at most the
terminal's width less 6, though never fewer than 8. It takes at most half
the setting in rows, rounded down, and keeps its proportions at the cell
ratio. A pixel picture's longest edge is at most 800 pixels whatever the
setting, and the terminal scales those pixels to the picture's cells. The
2 MiB limit is on that resized copy, not on your file. At 180 columns the samples of the
block path still fit the engine's 4 MiB file read.

The setting takes a whole number from 8 to 180. `cs -config set` and `/cs`
refuse any other value, naming the setting. A value outside that range from
your shell draws at 80 and writes one debug line naming the value. The mod
follows cs's precedence, as the cs mod does for its own settings: an export
in the shell that launched cs, then the session's settings file, then this
machine's, then the default. At `session.start`, beside the `sips` probe,
it runs `cs -config list --porcelain` through the launch's `CS_BIN`, and
again as each main-loop turn starts unless the probe found no `sips`. A value cs
reports from a settings file applies; for any other source the mod reads the
environment. Before it draws, startup waits for the `sips` probe, then for
the temp sweep when `sips` is present, and for this read, which runs beside
both. The `sips` probe and the `cs` run each stop after 8 seconds; the
environment reads and the temp sweep have no time limit. Within a session one
read runs at a time: a turn that starts while one runs shares it rather than
start another. A new session starts its own read and drops the answer to any
read from before it. A read that fails keeps the value last
read and writes one debug line until its error changes. A picture
whose cap moved draws again, so a change applies by your next prompt. A
subagent's turn does not read the setting.

At `session.start`, the mod checks `sips --version` once. If it throws or
exits nonzero, image lines stay text. With `sips` present, startup removes
only regular `cs-images-tmp-*` files older than 60 minutes from the per-user
`TMPDIR`, or `/tmp/` when unset. The directory argument ends in a slash so
the sweep follows macOS's `/tmp` symlink. A failed sweep writes its exit
code and stderr to the debug log and leaves drawing on. Conversion uses `sips` through
process argv, with no shell, and writes its temporary files in that same
directory. An unscaled bitmap normalizes photo orientation. `sips` queries
its displayed size before either drawing path resizes it. The mod reads
only resized bytes, within the engine's 4 MiB file-read limit.
The mod caches decoded pictures by path, drawing width, column cap,
modification time and cell ratio. A successful startup probe invalidates
rendering so an image line drawn before the probe completes gets another try.

The bundled `skills/show-image/SKILL.md` gives the model the syntax when
asked to see, show or display an image, screenshot, photo or chart on disk,
or to explain something in pictures. For an explanation it draws a mermaid
diagram and, beside it, a file on disk that shows the point or else one
generated image where the session has an image tool; a generated image costs what that tool's provider charges and
its description leaves the machine, so the skill keeps private content out
of it. Before drawing a generated image, the skill has the model open it and
compare it with its own explanation and diagram, then say what is wrong
beside it or leave it out, and it presents the image as how the thing looks
and the diagram as how it works.
It needs no `prompt.compose` hook, which organizations can refuse. The
engine lists it as `/cs-images:show-image`. Turning drawing off leaves the
skill in place.

`install.sh` deploys six files under `~/.claude/skills/cs-images/`:
`.claude-plugin/plugin.json`, `hooks/hooks.json`, `hooks/cs-config.ts`, `hooks/picture.ts`,
`hooks/register.tsx` and `skills/show-image/SKILL.md`. Tests stay under
`mods/cs-images/test/`. The mod writes no heartbeat.

`tests/test_mod_images.sh` checks the manifest, both configuration rows,
installer paths and skill frontmatter. With `claude` available, it runs the
engine kit and plugin validation. After changing the mod's shipped files,
run `./build.sh` to refresh `install.sh`'s payload hashes.

## cs-panel (not a hook script — a Claude Code mod)

`mods/cs-panel/` is a Claude Code function-hooks plugin, deployed and gated like
the `cs` mod. Bare `/cs` opens its pane, `cs`, and so does `/cs-panel`, which it
registers as a second name; nothing opens it unasked. Both run mid-turn too. The
pane sits inline above the prompt on the main screen (tmux) and docks beside the
transcript, 60 columns wide, in fullscreen from 110 columns.

The rows come from two places. `Mods` lists the `/config` rows of
`cs-update`, `cs-mermaid`, `cs-images` and `cs-filter-chat` (`$.config.list()`,
cs's plugins by name, so another `cs-*` plugin's rows are not drawn). Those mods
title each row `cs: ` and its label, so `/config` marks the row as cs's; under
`Mods` the mark says nothing and the pane draws the label without it. Under
them, cs's own settings come in
cs's groups and order from `cs -config list --porcelain`, run through `CS_BIN`
(the path the launch exported) with no shell. The panel holds no list of
settings and no copy of their checks: labels, choices, defaults, when a change
applies, where each value comes from and a sentence on what the setting does
all arrive in that record, twelve fields with that sentence last. The panel
refuses a whole answer that holds a record of any other length, and says so
above the rows. A row shows its label and its value (cs's name for the default
when nothing sets it). From 72 columns it also shows where the
value comes from (`shell`, `launch`, `session` or `machine`; `mod` or `locked`
for a `/config` row) and when a change applies (`/clear`, `launch` or
`now+launch`). A row at its default leaves the last two empty, and a change
that applies at once (`now`) leaves the last one empty. Below 72 columns, as
in the 58-column dock, the row ends at its value and the footer says the
rest.

The pane draws in the cs TUI's look. Ink, muted, faint, soft, teal and green
are Claude Code's own theme keys: `text`, `inactive`, `subtle` for both faint
and soft, `planMode` and `success`. Claude Code resolves them to your theme at
each redraw, so the pane follows it (auto, dark or light) with no setting, and
`CS_TERM_THEME` changes none of its colours. Only the brand's colours stay the
same on every theme: the amber of `tui/src/theme.rs`, and the rust, the gold
and the wordmark's letters between them of the installer's banner.

The pane opens on the masthead, the installer's banner (`show_banner` in
`install.sh.in`) as wide as the pane: a round box of three lines on the
terminal's own background, its top border and left side in the installer's
rust, `rgb(230,74,25)`, and its right side and bottom border in its gold,
`rgb(255,193,7)`. Inside, a cell in from the left side, come the
`claude-sessions` wordmark in bold, each letter one step of the installer's
gradient from rust to gold, then cs's version after a space, then the number of
rows, `/config` rows included (`53 settings`), the number of settings a file
or the shell overrides (`3 overrides`, `1 override`) and the session name,
each after a `·`. The counts draw in ink, and the version,
the dots and the session name draw muted. Where the pane is too narrow, these
parts drop from the right, down to the wordmark alone, cut short on the
narrowest pane, and at least a cell stays before the right side. A `/config`
row never counts as an override, since the panel cannot see its default. The
version is what `cs -version` prints, asked once each time the mod loads, when
the pane first opens or a reload finds it open; until cs answers, the masthead
goes on without it. A run that fails, or prints anything but `cs <version>`,
writes `cs -version <why>` to the transcript, and the next open asks again.
When the launch found a newer cs (`CS_UPDATE_AVAILABLE`), a second line inside
the box reads `cs <version> available · run cs -update`, the version in amber
and the rest muted, dropped from the right the same way, so the box is four
lines. That line goes once the masthead's version is that version, as when a
reload after an update installed from this conversation reads it again. The
problem lines and the reading words sit right under the masthead.

Under the masthead comes the search box, then the column header and the rows.
The rows sit under a muted bold column header and a soft rule. Below 72
columns the header reads `Setting` and `Value`, and a name takes every cell
the 14-cell value column leaves, 40 in the 58-column dock. From 72 columns
`Source` and `Applies` follow, a name takes up to 26 cells, and `Applies`
takes what a wider pane leaves. Each group's headline is its name in bold
ink, one space and a soft `─` rule to the pane's edge, with an empty line
above every group but the first.

The selected row's lines are the pane's footer: under the last row drawn, and
the `+N below` count when there is one, a soft rule as wide as the pane, then
these lines, each of the first four opening with `▍` in the soft rule colour:

1. `selected · ` muted, then the row's label in bold ink, cut short where the
   pane is too narrow.
2. What the setting does, in ink: cs's sentence from the record, or a
   `/config` row's own description. A row with none has no such line.
3. The whole value as the row draws it, then where the value comes from in
   that source's colour (`default` muted), then a note, muted: when a change
   applies, why cs skipped a file's value, or why Enter changes nothing.
4. The row's key, muted: the `CS_*` name, or a `/config` row's
   `<plugin>.<field>`.
5. Two cells in and muted, the keys: `↑↓ move · Enter change · Esc close`. On
   a row Enter changes at once with no chooser, an on/off setting no file
   holds or a `/config` toggle, the middle part reads `Enter flip`. On
   a row Enter cannot change, the middle part says why: `shell sets it`,
   `shell only`, `managed` or `no session name`. At the line's right end
   sits the reset control, `reset all…`, muted, and the keys give up their
   end to leave a cell before it. The mobile app draws the same line.
6. Under a session name, the scope line, two cells in: `writes to: ● this
   session  ○ this machine`, `writes to: ` muted and then a plain Button for
   each file, `●` in green on the file writes go to and `○` on the other.
   Where the line cannot hold `writes to: `, it leaves it out, and where it
   cannot hold both Buttons, it cuts each one to the same width. With no
   session name the pane draws no scope line.

Lines 2 and 3 wrap by words and take three lines at most between them. The
value line comes first: it takes two of the three where there is a
description, which keeps one or two and ends in `…` where it runs out. A short
pane takes back lines in this order, so the window keeps at least one: the
wrapped lines down to one value line, then the key, then the keys' line, then
the scope line, then the value line, down to the label alone. A pane with no
line left for the label draws no footer.

Every value draws in ink, at its default too. Only the source word says what
overrides a value, in the colour of where the value lives: `session` teal,
`machine` green, `shell` amber (the environment overrides both files), and
`launch` faint. Its applies word is muted. A toggle reads `● on`, the dot
green, or `○ off`. Some flags turn off what their label names when they are
1: cs's `flagoff` and `shelloff` records. cs labels such a row with the
feature (`Clarifying questions` for `CS_CLARIFY_DISABLE`), so it reads `● on` while
the flag is unset and `○ off` at 1. A percent setting (its label ends in `%`)
draws its number with a percent sign, such as `85%`, and leaves nonnumeric values
unchanged. Faint is for the `+N` counts and the `launch` source only.

Each row is one plain Button, keyed by the row and named by its label: the
name and every column are its text, so the focus inverts the whole row. The
selected row has `▌` in amber outside the Button and its label bold, on no
background. Every row's label is in ink, selected or not, at its default or
set.

The pane opens with the focus ring in the search box: a one-line Input inside
a round border in the soft rule colour, as wide as the pane, that reads
`search settings` while empty. As you type,
the pane shows only the rows whose label, key or group holds the text, in any
case. A group with no row left goes, and `no setting matches <text>` stands in
for an empty list. While the field holds text, the column header's right end
says how many rows show out of the total, `3 of 53`, muted, and the heads
give up their end to leave it room. The masthead keeps its counts, and `+N above` and
`+N below` count the rows shown. An empty field shows every row again, and
closing the pane forgets the text. Enter in the field, labelled `select`,
selects the first row shown and moves the ring there. On the terminal the box
takes three lines: its border above, the field, its border below. The mobile
app draws no Input, so there three empty lines stand in the box's place, and
the pane shows every row. The rows start on the same line on the terminal and
the mobile app.

Tab or a click selects a row (`ui.focus`). The focus ring walks the search
box, the rows drawn with an open chooser's elements after its row, then the
reset control or the confirmation's two Buttons, then the scope line's two, so
Tab from the last row drawn reaches `reset all…`. The arrows, the wheel, the
page keys, Home and End move the selection by the rows they ask for among the
rows shown (`ui.scroll`). The selection stops at the last row and at the
first, where Up moves the ring back to the field. The pane draws its own
window of rows, so the engine's window stays put while the window and the
focus ring follow the selection. The footer says what the selected row is and
does, and when a change takes hold.

Enter or a click on a row opens its chooser under it, in the row list, or
flips an on/off setting no file holds. The chooser is a line of plain Buttons
four cells in, ` · ` between them, wrapped onto more lines by whole choices
where one line cannot hold them, and a choice wider than the line ends in
`…`. A row that takes a typed value puts an Input on a line of its own above
them, holding the value (the default's name while empty), Enter
labelled `set`. A row that takes one of its values puts a picker there
instead: a Select listing every value in its owner's order, with the one the
row holds selected. On the terminal it reads `band ▾`, and with the ring on it
the picker opens to its options under that line, eight at most and `… N more`
for the rest. The window counts the chooser's lines, the open picker's
included, and the selected row stays drawn above it. The ring moves onto the
chooser's first element, the arrows walk its elements while it stays open and
stop at its ends, and Enter picks one. On the picker the arrows move its
highlight instead. `Keep` closes the chooser and writes nothing, and so does
picking the value the row already holds. Esc on the picker closes the pane, as
it does on a row, so `Keep` stays a Button under it. Selecting another row,
editing the filter or closing the pane closes the chooser too. No Button
offers the value the row already has. The mobile app draws no Input and no
Select, so there you cannot type a value, a typed setting's chooser offers
only `Default (<default>)` and `Keep <value>`, a setting with choices offers its other values as
Buttons ahead of those, and an on/off setting a file holds offers `Turn on` or
`Turn off` there.

A change goes where the value lives when this session's file holds it: cs
writes it there. Any other value goes to the file the scope line names, or to
this machine's file with no session name, so a change always moves what the
row shows. cs's own checker judges a typed value.

- An on/off setting no file holds flips at once: no chooser opens, and cs
  writes 1, which turns a flag's feature on and an off flag's feature off. As
  after any write, cs's line is the toast and the pane reads cs again.
- An on/off setting a file holds offers its picker of `on` and `off`, its
  state selected, then `Default (<default>)` and `Keep`, since the default and
  the file matter there. A flag that turns its feature off at 1 lists its
  feature's states: `off` writes 1, `on` writes 0, which cs reads as unset,
  and its default is `on`.
- A setting with choices offers its picker, then `Default (<default>)` while a
  file holds the value, then `Keep`.
- Any other setting offers its Input, then `Default (<default>)` and
  `Keep <value>`.

`Default` is `cs -config unset` in the file that holds the value, so a session
value falls back to the machine's and the machine's to the default. The scope
line's `this session` writes this session's own file, `cs <name> -config set`,
`<name>` being `CLAUDE_SESSION_NAME`, and `this machine` writes
`~/.config/cs/config`. The pane opens on `this session`, keeps the choice
while it stays open and forgets it when it closes.

The toast is cs's own reply: after a new value, the line naming the file and
when the change applies; after `Default`, `<key> removed from <file>` or
`<key> is not in <file>; nothing changed`; after a refusal,
`<key> not changed: exited 1: Error: …`.
A `/config` row changes through `$.config.set`, which runs the owning plugin's
own `config.set` guard: a toggle flips at once, a choice offers a picker of its
options and `Keep`, a number or text row offers its Input and `Keep <value>`,
and the panel refuses a text a number row cannot read before it writes
anything (`<label> takes a number; got <text>`). The owner reloads with the
new value; the footer's note says so. A `/config` row's chooser has no `Default`, since the
panel cannot see a `userConfig` default.

On some rows Enter opens nothing and changes nothing. It toasts the row's
label and the reason, which the footer's note also shows, and its keys' line
names in short. A setting your environment pins reads `CS_X=v in your
environment wins; unset it there to change it here`.
`CS_NO_FUNCTION_HOOKS` takes no change either: you change it from a terminal,
since `cs -config set CS_NO_FUNCTION_HOOKS 1` loads no mod from the next
launch, this panel included. A `/config` row a managed setting owns reads
`a managed setting owns it`. A setting this session's file sets, seen with no
session name, reads `this session's file sets it, and this conversation has no
cs session name to write it with`. While cs still writes a row's change, a
second Enter on that row toasts `<key> is still changing, or no longer listed;
try again`.

Enter or a click on `reset all…` swaps the keys' line for its confirmation and
moves the ring onto `confirm`: `remove 3 overrides from this session's file ·
confirm · keep`. The count is how many settings the scope line's file
overrides, as the rows' sources say (this machine's file with no session
name). `your shell's exports stay` follows while the shell sets a setting, and
`mod rows keep their values` while the pane lists a `/config` row, since a
reset changes neither. The first part ends in `…` where it must leave the two
Buttons room, and the others follow only while they fit, so the 58-column dock shows
none of them. `confirm` runs `cs -config reset --yes`, or `cs <name> -config
reset --yes` for this session's file, and the toast is cs's line:
`N settings removed from <path>`, `nothing to reset in <path>` or `no settings
file at <path>; nothing to reset`. cs can remove more lines than the line
counts, such as a value it skipped or one the other file overrides, and its
line gives the real number. A refusal toasts `cs settings not reset: exited
<code>: <cs's line>`. `keep` brings the keys' line back and runs nothing, and
both put the ring back on `reset all…`. A press before cs first lists its
settings opens no confirmation and toasts `cs has not listed its settings yet,
so nothing was reset`. When the pane draws no footer, as when the filter
matches nothing, or no keys' line on a short pane, it draws no reset control
either.

Bare `/cs` is a cooperative pair with the `cs` mod's rail: the `cs` mod passes
the bare form on with `next(e)`, and this mod passes any argument on, so
`/cs next` and the bare form answer the same whichever plugin's hook runs first.
`claude plugin validate` lists both hooks as gates.

The mod reads both sources when the pane opens, after each change or reset, at the end of
each main-loop turn while the pane is open, and, after a `/config` menu change of
one of those four plugins' rows, reads the `/config` rows again (a pass-through
`config.set` hook whose own failure never refuses the row). It runs no clock. It redraws only when an answer
changed, keeps the last rows over a failed or unreadable answer and names the
reason above them.

The mod writes nothing itself: cs writes the settings files and the `/config`
writer the rows. It has no heartbeat and no doctor row; doctor's drift scan
covers its deployed files. Its words live in exported tables (`COMMANDS`,
`REPLIES`, `TOASTS`, `PROBLEMS`, `LOGS` in `register.tsx`, `WORDS` in
`draw.tsx`, `LABELS` in `settings.ts`), and `drawPane(view, el,
handlers)` is pure over a view. `tests/test_mod_panel.sh` runs the kit test and
pins the manifest, the installer listing and the validate inventory, its
hooks and its calls, with no `$.ui.ask` among them;
`tests/test_config.sh` holds the porcelain to
`tests/fixtures/config-porcelain.txt`, which the kit reads as `test/golden.ts`.

## cs-filter-chat (not a hook script — a Claude Code mod)

`mods/cs-filter-chat/` is a Claude Code function-hooks plugin, deployed and gated
the same way as the `cs` mod: `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1`, which every
`cs <name>` launch exports and `CS_NO_FUNCTION_HOOKS=1` withholds. While
filter chat is on, the chat shows what you type and what Claude answers, and
nothing of the work between them. Filter chat is off by default: a session turns
it on with the switch below, and it draws only in a session that `cs -vet-session` accepts. While a session is off, every hook
passes Claude Code's own drawing through, but for the prompts you type: the
[prompt ink](#the-prompt-ink) draws them in the you ink.

The switch is per session:

- `filter chat`, the cs mod's key under the prompt (see
  [the keys above](#cs-not-a-hook-script--a-claude-code-mod)), pressed by
  a click, never a chord: this session
  on or off. It shows during a turn too, and yields to a survey or
  an armed handoff.
- `/filter-chat` alone flips this session's switch: it reads the setting and
  writes the other value. `/filter-chat on` and `/filter-chat off` set it.
  `/filter-chat` is an immediate command, so it runs mid-turn too.
- `/filter-chat status` reads the setting again and replies `on` or `off`. It
  writes nothing.
- Any other word replies with the usage line.

While filter chat is on, the mode line under the prompt adds
`filter chat · /filter-chat to switch`. A switch redraws in place: no reload, no notice row,
and no other session changes.

The switch is the cs setting `CS_FILTER_CHAT`, so it lists in `cs -config list`
and the `/cs` pane like any other, and survives `/clear`, a rotation, `--resume`
and a relaunch in the session's `.cs/local/config`. `/filter-chat` and cs's key
write it through `cs <session> -config set`, `0` for off as the pane does, so it
outranks a `1` in this machine's file. Both mods read it as cs resolves it, and
neither trims a line:

- `CS_FILTER_CHAT` in the environment pins it: on only at `1`. `/filter-chat`
  says so instead of claiming a flip that did not take.
- Else the session's file answers, else this machine's. A file's last line
  naming the key with `1` or `0` wins.
- Nothing says: off, the default. cs-filter-chat starts no process and logs
  nothing for filter chat; the [prompt ink](#the-prompt-ink) makes its own
  reads. Outside a directory with `.cs/local`, filter chat stays off whatever
  the setting says.
- A read error other than a missing file says nothing of the setting.
  cs-filter-chat logs the path and the error, and skips a line that repeats
  the one it logged last.

cs-filter-chat keeps the value in a mirror it reads once per load, not at each
draw. `/filter-chat` and the key update it at once. A change from the `/cs`
pane or a shell reaches the drawing at the next load, or at `/filter-chat status`.

Every write asks cs first. `/filter-chat` runs `$CS_BIN -vet-session <cwd>` (10 s
timeout), the same rule the cs mod asks before its own writes:

- In a directory with no `.cs/local`, `/filter-chat` writes nothing, starts no
  process and replies `cs-filter-chat: this directory is not a cs session (no
  .cs/local), so nothing changed.`
- Where cs refuses the session, the launch did not set `CS_BIN` or
  `CLAUDE_SESSION_NAME`, or `cs -config set` fails, it writes
  nothing and replies `cs-filter-chat: no filter chat change in this session:`
  with cs's refusal.
- cs-filter-chat vets the read that turns filter chat on, too. At the first draw of each
  load, a setting that reads on costs one
  `cs -vet-session` process (0.15-0.44 s), and the hooked rows wait for its
  answer before they draw. A session cs refuses reads as off: every row keeps
  Claude Code's own drawing, your prompts aside under the prompt ink, and the log says `cs-filter-chat: filter chat is off in this session:` with
  the refusal, again only when the refusal changes. A setting that reads off starts no
  `cs -vet-session` process.
- `/filter-chat status` picks up the `/cs` pane, a shell or a second Claude
  process in the directory, and vets a flip to on that neither writer made before it turns
  filter chat on. `/filter-chat status` on an unchanged setting and the usage line
  start no process of their own.
- A press of the key needs no second vet: cs-filter-chat reads the setting once cs's press
  handler has finished, and cs vetted before it wrote.

What it draws while on:

- Your messages. A message you typed draws a bold `❯` in the you ink at Claude
  Code's 2-column margin, then your text in that ink as plain text, one
  that starts with `/` and names no command, such as `/tmp is full of
  logs`, included. Claude Code draws a slash command it runs itself, and the
  mod never sees it. A message over 10000 characters keeps Claude
  Code's drawing, its first and last 2500 characters around a rule naming
  what it hid. Off the terminal, as on desktop, your rows keep Claude Code's
  drawing.
- Claude's replies, at the same margin, with no label. The reply's Markdown
  is Claude Code's drawing (or cs-mermaid's), so diagrams draw whichever mod
  loads first.
- Errors and safeguard stops. A line takes the reply's place, coloured by who
  acts, with its remedies dim under it: violet for a safeguard stop, red when
  you must act, plain text when Claude Code handles it, such as `Connection
  lost` over `check your internet` and `send again to retry`.
- A slash command's answer: a dim `·` and its text, red on error. An empty
  answer draws nothing.

Nothing else draws, while a turn runs or after it. Tool calls, tool groups,
tool results, the progress hint and the turn's timing row draw an empty row
under both renderers (under `tui: "fullscreen"` a lone shell call arrives as a
one-call tool group, under the default renderer as a tool row and a result
row). Messages from other sessions, helpers and teammates, task
notifications and hook feedback draw nothing too. A message Claude Code did
not stamp draws as yours when it names no sender and is not hook feedback (a
channel the engine cannot attest, a message stored before stamps), and
nothing otherwise. A message from a source filter chat has no rule for,
such as a channel or a plugin, keeps Claude Code's drawing. Questions, info
notices, the prompt hint, the working line (`✳ Sauteing… (9s · ↓ 444 tokens)`,
Claude Code's own animated sign that a turn runs) and the row
above the prompt stay Claude Code's. A row that reports itself expanded
(ctrl+o, `--verbose`) draws Claude Code's own, so the detailed view still
shows everything. Each ink is a Claude Code theme key: violet is `merged`,
red is `error` and plain text is `text`. The you ink is the mod's one
`/config` row, `cs-filter-chat.youInk` (`cs: Filter chat: your lines' colour`), listed
under `Mods` in the `/cs` pane too, one setting for every session:
`remember` (blue, the default), `planMode` (teal), `success` (green),
`merged` (violet), `error` (red) or `text` (plain), each at 4.5:1 or more on
the light and dark themes' backgrounds. A change reloads the mod with the new
value, with no restart. A value outside these in `settings.json` reads as
`remember`, and Claude Code logs that it did. Claude Code resolves each key in
your theme on every draw, `auto`, the colour-blind and the ANSI themes
included, and the mod reads no other `/config` row.

### The prompt ink

While filter chat is off, the prompts you type still draw in the you ink: a
prompt from the composer draws as filter chat draws your message, a bold `❯`
in the you ink at the 2-column margin and your text in that ink. A slash
command Claude Code runs never reaches the mod. Every other row keeps Claude
Code's drawing: messages from other sessions, helpers and teammates, task
notifications, hook feedback, a message Claude Code did not stamp, and every
other source, as do a row that reports itself expanded, every row off the
terminal and a prompt over 10000 characters, which Claude Code draws as its
first and last 2500 characters around a rule naming what it hid. Filter chat on draws as above, whatever the prompt ink's setting
says.

The prompt ink is on by default. The cs setting `CS_PROMPT_INK_DISABLE`, which
`/cs` lists in its `Terminal` group as `Colour my prompts`, turns it off at
`1`; off, your prompts keep Claude Code's drawing. The mod reads it as it
reads `CS_FILTER_CHAT`, by cs's precedence and with no process: an export in
the shell that launched cs pins it, else the session's `.cs/local/config`
answers, else this machine's file, and a file's last line naming the key with
`1` or `0` wins. It reads at the first prompt row a load draws with filter
chat off, which waits for the read, and again as each main-loop turn starts. A
read that moves the setting redraws the rows, so a change in `/cs` applies by
your next prompt; a turn that starts while a read is still going reads again,
and the rows follow the newer read. A read that fails outright leaves the row
in Claude Code's drawing and goes to the debug log; the next row reads again,
and the read that settles redraws the rows it missed. A settings file the mod
fails to read says nothing, as cs
reads a file it cannot read as empty, so the next file answers; for a reason
other than its absence the transcript names the path and the error, once
until the error changes. The prompt ink asks no
`cs -vet-session`: it draws in every session the mod loads in, a directory with
no `.cs/local` and a session cs refuses included.

Off costs a little, because every hook stays registered: there is no install
switch. A session that is off starts no `cs -vet-session` process, and the
mod keeps no transcript, runs no clock and writes no state. The prompt ink
reads the settings files once per load and once per main-loop turn.

`install.sh` deploys the mod's nine files (`.claude-plugin/plugin.json`, `hooks/hooks.json`,
`hooks/register.tsx`, `hooks/session.ts`, `hooks/settings.ts`,
`hooks/verdict.ts`, `hooks/words.ts`, `hooks/draw.tsx` and `hooks/prompt-ink.ts`) under
`~/.claude/skills/cs-filter-chat/`, `cs -doctor`'s drift scan holds them to the
checkout, and `cs -uninstall` removes the directory. An install also clears
from a copy left under the old name, `~/.claude/skills/cs-chat-only/`, every
file cs knows it wrote; a copy deployed by hand keeps the rest, each named
once in a `Kept <path>: cs did not write it` warning, and the directory stays
for you to delete. The
mod writes no heartbeat, so `cs -doctor` has no "last loaded" row for it.

Tests: `tests/test_mod_filter_chat.sh` pins the manifest, which declares no state
types and one `userConfig` field, the you ink, whose options are the theme keys
`hooks/settings.ts` lists, in its order, checks that the installer lists each of the mod's
files, checks that the source never names the events and calls the mod must
not use (`tool.call`, `turn.step`, `classic.*`, `prompt.compose`,
`config.set`, `$.command.run`), runs `claude plugin validate` and pins its
exact hook inventory, type-checks the mod against the engine's contract when `tsc` is on `PATH` or in a
`node_modules/.bin` of the mod, `mods/` or the checkout
and engine-written types are present here or in `mods/cs`, and runs the tests under `mods/cs-filter-chat/test/` with `claude plugin test` when
`claude` is on `PATH`.

## Hook Configuration

`~/.claude/settings.json` holds the hooks every Claude Code session gets, as below. The
[Codex profile](configuration.md#codex-profile) registers `codex-hook.sh`, and a settings file the
launch passes with `--settings` registers the hooks of unattended runs, fenced jobs and
groups.

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/session-start.sh", "timeout": 30 }] }
    ],
    "PreToolUse": [
      { "matcher": "Write|Edit|MultiEdit|NotebookEdit", "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/edit-guard.sh", "timeout": 10 }] }
    ],
    "PostToolUse": [
      { "matcher": "Write|Edit", "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/autosave-commits.sh", "timeout": 10, "async": true }] },
      { "matcher": "*", "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/session-history-mirror.sh", "timeout": 10 }] }
    ],
    "Stop": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/stop-blocks.sh", "timeout": 30 }] },
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/stop-notices.sh", "timeout": 10, "async": true }] }
    ],
    "FileChanged": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/stop-blocks.sh", "timeout": 10, "asyncRewake": true, "rewakeMessage": "cs woke this session:", "rewakeSummary": "cs" }] }
    ],
    "CwdChanged": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/stop-blocks.sh", "timeout": 5 }] }
    ],
    "SessionEnd": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/session-end.sh", "timeout": 30 }] }
    ],
    "SubagentStart": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/subagent-context.sh", "timeout": 10 }] }
    ],
    "PostToolUseFailure": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/tool-failure-logger.sh", "timeout": 10, "async": true }] }
    ],
    "PermissionRequest": [
      { "matcher": "Write|Edit", "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/session-auto-approve.sh", "timeout": 5 }] }
    ],
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/cs/scope-prompt.sh", "timeout": 10 }] }
    ]
  }
}
```

Hooks activate wherever `cs_resolve_session` finds a session: from the exported `CLAUDE_SESSION_NAME`/`CLAUDE_SESSION_DIR` when `cs` launched the conversation, and otherwise by walking up from the directory the front end opened — except in a terminal, where only a `cs` launch resolves (see "How a hook finds its session" above). Outside a session root, and in a session carrying `.cs/local/disabled`, they pass through without effect.
