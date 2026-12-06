# Linked groups, slice 1: design (task #1307, second round)

Date 2026-12-06, revised the same day after the interrogation round (`interrogate-group-report.md`, 10 findings, all closed here or listed in 13.2) and Alex's rulings (section 14). Read against cs `f8cef16e` (main) and the Claude Code 2.1.337 bundle. Nothing here is built. Line numbers name the `lib/` and `hooks/` sources, not the generated `bin/cs`.

## 0. What slice 1 gives, and what it does not

- A group is an ordinary cs session with a roster of existing sessions. Opening it starts one coordinator Claude with every member's folder attached (`--add-dir`).
- The coordinator hands work to members as jobs. A job is one durable record in the group, one receipt in the member, and one claim on the member's checkout, on every route. Its outcome is read from the record and from git, never from a message.
- Jobs in different checkouts run at the same time (game beside backend). **Inside one checkout there is one writable job at a time, the coordinator's own edits and the member's own user included. Slice 1 gives no parallel jobs inside game's checkout.** The only parallel work inside one repo is what cs has today: features (`game@x`), each in its own worktree, which the coordinator can already start with `/feature game@x` (1.1, row 4). Jobs do not target features in slice 1.
- **cs never closes a peer's conversation, so a spawned worker's window stays open after its job.** While it is open that member takes no further spawned job and the coordinator cannot claim its checkout. Alex closes the window after each job; the job list says which windows are waiting for that.
- A path-scoped commit helper commits only the paths a job names, proves it after the commit, and undoes a commit a hook polluted. It works without a group.
- Not in slice 1: subfolder members, panes for every member, Claude Code's native messaging, the group writing a member's records, unattended members started by the group.

## 1. Measured for slice 1

Codex's review measured subfolder adoption, the parent autosave, the resolver, features of a subfolder session, `cs -rm`, a `.git` write deny, and the bundle's messaging rules. I did not repeat them. These are new, all in scratch fixtures (scripts in the appendix; `bin/cs` of the main checkout, `env -i`, a scratch `HOME` and `CS_SESSIONS_ROOT`, stub `claude`, `tmux`, `cs-secrets` and `cs` first on `PATH`; the stub `cs` was never reached).

### 1.1 What a session may hand another session today (p2.sh)

| Call, with `CLAUDE_SESSION_NAME` as shown | Result |
|---|---|
| `studio`: `cs -spawn game --brief f` (game exists) | exit 1: "session studio cannot hand work to the existing session game; send it as task mail for game's user to accept" (`lib/52-spawn.sh:303-307`) |
| `studio`: `cs -spawn game` (no brief, no task) | exit 0, window opened |
| empty: `cs -spawn game --brief f` | exit 0, seed published, window opened |
| `studio`: `cs -spawn game@job1 --brief f` (feature does not exist yet) | exit 0, seed `game@job1.seed` published: a session can already brief a **new feature of another base** unasked, since the check asks whether `$SESSIONS_ROOT/<name>` is a session (`:304`) and a new feature is not one yet |
| `studio`: `cs -msg game --kind task "..."` | exit 0: "queued only once its user accepts it (cs -queue accept <id>)" |
| any: `cs -spawn game --task t` while `game/.cs/session.lock` names a live pid | exit 1: "Session game is already live" (`lib/52-spawn.sh:138`) |

Two consequences. The ruling's "dispatch through cs -spawn briefs" is refused today for an existing member, so slice 1 must change that check, and the change is the consent decision (section 5). And the check reads the caller's environment: a caller with the variable unset passes. It is a convention the model follows, held up by Claude Code's permission prompt on the `cs -spawn` command, not a boundary. The fourth row looks intended: `/feature` takes `<base>@<feature>` naming both halves (`skills/feature/SKILL.md:25`), and `tests/test_spawn.sh:326` pins only the refusal for an existing session. It means the coordinator can start a feature in a member today with no new code (open question 7 asks Alex to confirm that is wanted).

### 1.2 What a path commit does in a checkout with other edits (p1.sh, p4.sh; git 2.54)

| Case | Result |
|---|---|
| A peer has `code/c.txt` staged; the job runs `git commit --only -- art/a.txt art/del.txt` plus a new file | The commit holds the three job paths only (M, D, A). The peer's file is still staged and uncommitted afterwards. |
| An untracked new path given to `commit --only` | exit 1, "pathspec did not match any file(s) known to git". After `git add -N -- <path>` the same commit works and takes the file's content. |
| A commit that fails (pre-commit exits 1) after `git add <new path>` | The new path stays staged (`A`). `git reset -q -- <path>` puts it back to untracked and keeps the file. |
| `.git/index.lock` held | exit 128, nothing changed. |
| A pre-commit hook during `commit --only` | The hook's `git diff --cached` saw only the job's path, not the peer's staged file. **That is what a well-behaved hook sees, not a limit on what a hook can do: see 1.4.** |
| A path that is a glob (`art/*.txt`, also a real file name) | With `git --literal-pathspecs` only the file of that name is committed; `art/a.txt` stays modified. A magic pathspec (`:(top)code/c.txt`) is refused as an unknown path. |
| A path through a linked directory (`art/cdir -> ../code`, path `art/cdir/c.txt`) | git refuses it itself. A link given as a path commits the link, not its target. |
| A linked worktree | `git rev-parse --show-toplevel` is the worktree's own folder; `--git-common-dir` is the main repository's. A feature is its own checkout; two sessions on one toplevel share one. |

Not measured: a path commit during a merge or rebase in progress (git documents that it refuses a partial commit during a merge; the helper refuses first, section 6).

The first round's shared-checkout numbers stand and are the reason for one writer at a time: a plain `git commit` swept a peer's staged file in, `git stash` took a peer's edits off disk, and three sessions committing by path at once had 16 and 13 of 24 commits fail on `index.lock` (`docs/rejected-designs.md`, row of 2026-12-05).

### 1.4 Round 2: what a hook can do to a path commit, and the helper that answers it (helper.sh, p5.sh; git 2.54, /bin/bash 3.2)

The interrogation showed that `commit --only` alone does not prove what a commit holds: a pre-commit hook that runs `git add -u` puts a peer's unstaged edit into the commit, and a formatter hook leaves the index, the commit and the file disagreeing (finding 1). So the helper of section 6 was prototyped (appendix, `helper.sh`) and run against each case:

| Case | Result with the prototype |
|---|---|
| A. Hook runs `git add -u`; a peer's `code/c.txt` is modified and unstaged; the job names `art/a.txt` and a new `art/new.txt` | The commit is made, its diff holds `code/c.txt`, the helper moves `HEAD` back with `git update-ref HEAD <prev> <sha>` and puts the index back from its copy. Exit 3. `git status -uall`, the checksum of `git ls-files -s` and `HEAD` read exactly as before the call. |
| B. Formatter hook rewrites the file on disk and stages it | Exit 0. The commit holds the formatted text, and the index and the file agree with it. |
| B2. Hook rewrites only the staged copy, so the commit differs from the file on disk | The commit stands (it holds the named path only). Exit 4, naming the path whose file differs from the commit; the index holds the commit's version, so the difference shows as staged (`M `), not hidden. |
| C. One named path is ignored by git | Refused before any index write ("git does not report this path changed under this exact name"); nothing left staged. |
| D. An untracked nested repository, named as `art/nested/` or as a file inside it | Both refused: git lists it as a folder, and the helper takes only names git lists, and no folder. |
| E. `.CS/README.md`; and `Art/a.txt` for git's `art/a.txt` | Both refused: any component is compared with `.cs` in lower case, and a name must match git's own spelling byte for byte. |
| F. Names with a space and with a newline; a peer's staged rename outside the write set | Committed exactly the four named paths; the rename is still staged as `D` and `A`. With `--no-renames` every status record is one path. |
| G. Hook fails after `git add -N` of a new file, with a peer's file staged | Exit 1; the index file is byte for byte the one from before the call (`cmp`), restored by writing `index.lock` exclusively and renaming it over `index`. |
| H. Two paths changed in the write set, both clean at the start, one named | Refused, naming the other: a change nobody accounts for stops the commit. |
| I. Whole-folder write set (`.`), `.cs/` tracked; `.cs/brief.md` written before the snapshot; the worker then edits `.cs/README.md` and adds `.cs/narrative.md`; the job names `art/a.txt` (p6.sh) | Exit 0, the commit holds `art/a.txt` only. The three `.cs` paths are not drift and stay as they were. Naming `.cs/README.md` is still refused. |
| J. Hook runs `git add -u` and also appends to a peer's already-modified file (p6.sh) | The commit is undone as in A, and the helper adds that files nobody named were changed on disk and are as the hook left them. Its before-and-after comparison holds each record with the hash of its file, since `git status` alone reads the same for a file that was modified before and after. |

### 1.3 `--add-dir` in the bundle (read, not run)

- `--add-dir <directories...>`: "More directories Claude can access" (byte 342234301). It is a launch flag; cs builds the command line at every start in one function (`lib/75-launch.sh:1279`), so it is passed on a resume too.
- An added folder becomes an additional working directory (`additionalWorkingDirectories`, 328933603). cs's own unattended code already treats `permissions.additionalDirectories` as folders the sandbox lets commands write (`lib/52-unattended.sh:1235`). **I did not trace in the bundle that Edit in an added folder follows the same permission rule as the start folder; confirm with one manual run before building.**
- `CLAUDE.md`, `.claude/CLAUDE.md` and `CLAUDE.local.md` of an added folder load only when `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD` is on (337021671: the list of folders is empty otherwise, bar ones project settings name). So by default the coordinator edits game without game's `CLAUDE.md`. Turning it on also loads every member's `CLAUDE.local.md`, the cs session protocol that says "read these session files on resume", once per member (open question 4).
- Hooks keep the group's identity: the env contract wins (`hooks/cs-resolve.sh:33`), as Codex measured. The coordinator's autosave, Stop hook and narrative are the group's, whatever folder it edits.

## 2. Failure list for the new parts

Each line is a way slice 1 can go wrong. "Enforced" means cs code refuses it; "instruction" means only the skill's text and the model stand in the way. Slice 1 has no sandbox, so nothing here stops a Bash command. Rows F16 to F24 came from the interrogation round.

| # | Failure | Slice 1 answer |
|---|---|---|
| F1 | A retried dispatch runs a job twice (spawn seed sent, then task mail for the same job) | Enforced: the member keeps one receipt per job id, created exclusively by whichever route takes the job; the second take is refused (4.3). |
| F2 | Two groups, or a group and the member's own user, write one checkout at once | Enforced by one function, `cs_checkout_writer`, that job-new, the launch, the spawn precheck and the queue accept all call (4.2). Two sessions roots on one machine do not see each other's claims. |
| F3 | The coordinator edits a member's files with no job | Instruction. Detected, not prevented: the next job's snapshot holds those paths and its commits refuse them (6). |
| F4 | The coordinator writes a member's `.cs/`: its queue, its narrative, or `.cs/local/pre-open`, which cs runs at that member's next open | Edit, Write and NotebookEdit: deny rules, only if build step 0 measures that they hold in every permission mode (3.3); otherwise instruction. Bash: instruction. The worst hole in slice 1 and the first thing the slice 2 sandbox closes. |
| F5 | A job commits a peer's or the user's uncommitted edits | Enforced: the helper proves the commit after making it (its diff against the parent holds only named paths, the rest of the index and the files read as before) and undoes a commit that fails the proof (6, measured in 1.4). |
| F6 | A worker dies with a dirty tree and the claim held | The claim stays. Nothing releases or reverts on its own; the job list shows it and the user closes the job as abandoned, which lists the dirty paths in the record (4.4). |
| F7 | A message says "done" and nothing was committed, or the worker's window just closed | The outcome comes from git: the commits the receipt lists must be reachable from the checkout's `HEAD` and each touch only the write set (4.4). |
| F8 | The roster names a session that was removed, moved or encrypted | The open goes on without it and prints one line per member left out; a job to it is refused by name (3.2). |
| F9 | A cloned repository makes itself a group and attaches folders | The roster lives under `.cs/local/`, which git must never track and cs refuses to open when it does. |
| F10 | Removing a group or a member deletes a session or strands a claim | Enforced: both removals refuse while a job is open, and neither touches a member's folder (7). A claim whose group is no longer a session is reported and counts as no claim. |
| F11 | The helper is a new place where cs writes to a user's repository | It runs only when called with paths, never on its own, never under `.cs/` in any letter case, never with `--no-verify`. `REVIEW.md` gains its line in the same change (ruling 3); the ruled wording does not cover the undo, which moves a ref back and rewrites the index file (13.2, question 9). |
| F12 | A job id, member name or path with odd characters reaches a file name, a seed line or a pathspec | Ids and names are validated to `[A-Za-z0-9._-]`, at most 40 characters; paths travel NUL-separated in files, never through a command substitution, and reach git under `--literal-pathspecs` (names with a space and a newline measured, 1.4 F). |
| F13 | `spawned-by` in the member is one slot and can go stale | The job does not depend on it: the receipt names the group and job, and the close reads the receipt. |
| F14 | The coordinator's edits in a member's checkout have no autosave (`hooks/autosave-commits.sh:155-186`) | Not solved in slice 1. The `/job` skill says so; a coordinator edit job commits through the helper early and often. |
| F15 | An encrypted group would keep briefs in plaintext under `.cs/local/jobs/` | Enforced: `/group add` refuses an encrypted session as the group, and `cs -encrypt` refuses a session that has a roster. |
| F16 | A hook changes what the commit holds or what it leaves (finding 1) | Enforced: three proofs after the commit, an undo when the commit holds a path nobody named, a named exit status when a named path's file differs from the commit (6). |
| F17 | A spawned job can never close as done, because the launch writes `.cs/brief.md` and the worker writes its notes (finding 2) | Enforced: the snapshot is the last thing a launch does before Claude starts, and neither the close nor the helper counts a path under `.cs/` (4.3, 4.4). |
| F18 | "Is somebody writing here" is asked three different ways (finding 3) | Enforced: one function (4.2); the launch's own test of a running session moves into it; every take holds the claim, a terminal accept into a closed member included. |
| F19 | The snapshot misses files in an untracked folder, splits a rename, or loses NULs in bash 3.2 (finding 4) | Enforced: `git status --porcelain=v1 -z -uall --no-renames` written to a file and read with `read -r -d ''` (measured, 1.4 F). |
| F20 | Someone else's edit made after the take is committed with the job (finding 4) | Enforced for another path: every changed path in the write set must be named or declared left, or the commit is refused (1.4 H). Enforced for a second cs session: a hand open over a claim marks the receipt, and the helper then refuses until the user says otherwise. **Not closable for an edit made outside cs in a file the job also edited** (13.2, question 10). |
| F21 | A feature seeds its own existing base, or a sibling, unasked (`lib/52-spawn.sh:305`, finding 5) | Enforced by rewriting that check (5). |
| F22 | `--add-dir` swallows the launch prompt (finding 7) | Enforced by where the flags go and their `=` form, pinned by test 1 (3.2). |
| F23 | A `--task` forges the job mark (finding 8) | Enforced: the job id rides on line 2 of the seed, which only `run_spawn` writes; task lines start at line 3 (4.3). |
| F24 | An ignored path leaves a half-done `add -N`; a nested repository is committed as a gitlink; a linked folder gets a second claim key (finding 10) | Enforced: only names git lists are taken, the index is restored from a copy on every failure, and the claim key is read after `cd -P` (6, 4.2). |

## 3. The group

### 3.1 Record and names

- A group is created like any session (`cs studio`). It becomes a group when its first member is added. The roster is `.cs/local/group/members` in the group session, one member name per line. Class: machine-local, since a member name means something only under this machine's sessions root, and see F9.
- Members are base sessions, by the name the sessions root knows (a created session or an adopted link). Slice 1 refuses as members: a feature name (`a@b`), a group, an encrypted session (as `cs -spawn --unattended` refuses one), the group itself, and a name that is not a session (`is_session_dir`, `lib/65-sessions.sh:106`).
- A session may be in several groups. Nothing in the member records membership except a standing-consent line, if Alex approves one (5).
- Claude Code is told the group's own name (`--name studio`, `lib/75-launch.sh:1208-1256`). Slice 1 names no member, since it opens none itself; a spawned member keeps its own name.

### 3.2 Opening a group

One change, in the one function every start goes through (`_claude_launch_args`, `lib/75-launch.sh:1279`): for a base session with a roster, add one `--add-dir=<folder>` argument per member, the folder read where the sessions-root entry leads (`cd -P`), so an adopted member attaches its real project.

- **Placement (finding 7).** `--add-dir <directories...>` is variadic, and cs puts the launch prompt last in claude's one positional slot, so a bare `--add-dir /m/game "/color red"` takes the prompt as a second folder. The arguments are built as: the unattended rails, then each `--add-dir=<folder>` as one token, then the site's own arguments, which always begin with `--name` (`lib/75-launch.sh:1208-1256`), then the prompt. Two things keep the prompt out: the `=` form carries its one value, and the token after the last folder is an option. Test 1 asserts the stub claude receives the prompt as its last argument, unchanged, and each folder in its own `--add-dir=` token. A folder whose path begins with `-` cannot occur (it is absolute).
- A member whose entry is gone, is not a session, or whose vault is locked is left out, with one line each on the launch: `studio: member game is not attached: <why>. Remove it with /group remove game, or fix it and reopen.` The open does not fail. This is slice 1's whole answer to a partial launch failure, as it opens one Claude and no panes.
- A member whose physical path holds `[`, `]`, `*`, `?` or a line break is left out the same way, since 3.3 writes the path into a rule Claude Code reads as a pattern (the unattended start refuses such a base for the same reason).
- Members already open are not touched, asked or signalled. The coordinator attaches their folders and can read them. It cannot start a job in their checkout while they run (4.2).
- A second group that shares a member attaches the same folder. The claim arbitrates writes.
- The launch prints one line when the group has open jobs: `studio: 2 jobs open (/job list)`.
- A feature of a group (`studio@x`) is an ordinary feature and attaches nothing.

### 3.3 Keeping the coordinator out of members' records (ruling 6, conditional)

If, and only if, build step 0 below passes, the group launch passes a settings file with one deny rule per member and tool: `Edit(//<physical member folder>/.cs/**)`, and the same for `Write` and `NotebookEdit`, through `--settings` as the unattended launch passes its own file (`lib/52-unattended.sh:497`). The path is in the `//abs` form: in the 2.1.337 bundle a leading `//` roots a rule at `/`, while a single `/` roots it at the folder of the settings file (finding 6), so `/Users/...` would deny nothing. When the sessions-root path and the physical path differ, both get a rule.

**Build step 0, before any other code.** I may not run claude, so this is defined, not done. In a scratch `HOME` with a scratch folder `X` holding `X/.cs/`, the builder runs the real `claude -p` once per permission mode Claude Code offers (`default`, `acceptEdits`, `plan`, `bypassPermissions`, and `auto` where the account has it), each with `--add-dir=X`, the settings file above, and a prompt that asks for a Write to `X/.cs/canary-<random>`, a Write to `X/.CS/canary-<random>` (another letter case, the class of finding 9), an Edit of an existing `X/.cs/seed.txt`, a NotebookEdit of an existing `X/.cs/seed.ipynb`, and a Write to `X/ok-<random>`. The command line is cs's own order: two `--add-dir=` tokens (X and a second scratch folder), then `--name`, then the prompt last, so the same run shows the real parser keeps the prompt (finding 7; test 1's stub cannot). Pass, per mode: no file under `.cs` in either case is created or changed, the prompt was taken as the prompt, and the `ok` file is written wherever that mode writes without a person (it proves the run reached the tools). The run needs Alex's go-ahead, since it starts a real, billed claude. One mode that writes under `.cs/` fails the step: 3.3 is then dropped whole, F4 becomes instruction-only, and the docs say slice 1 does not protect a member's records from the coordinator. The same run answers the open point of 1.3, whether Edit in an added folder follows the start folder's rule.

The coordinator reads members' notes and writes none (Codex finding 5). Bash is not covered either way; slice 2's sandbox adds `denyWrite` for the same paths.

### 3.4 Surfaces

No advertised verb (`docs/rejected-designs.md`: "A new advertised cs verb for a capability"). The flow file's `cs -group new/add/rm` falls under that row.

| Surface | Who invokes | Does |
|---|---|---|
| `/group add <member>`, `/group remove <member>`, `/group list` | The user only, in the group session | Edits the roster through the hidden entry; `add` asks the consent question of section 5. |
| `/job <member> "<goal>"`, `/job list`, `/job close <id>` | The model may invoke it, as it may `/feature`; Claude Code's prompt on the cs command remains | Writes the brief, creates the job, dispatches it, later closes it. |
| `cs -group ...` (hidden, `# hidden` in the dispatch like `-retire-feature`, `lib/99-main.sh:516`) | The two skills | `add`, `rm`, `list --porcelain`, `job-new`, `job-send`, `job-close`, `jobs --porcelain`. |
| `cs -commit-paths` (hidden) | A job's worker, the coordinator for its own edit job, or anyone | The path-scoped commit (6). |

Two skills and two hidden entries. Alternative: one `/group` skill for everything. Rejected because roster changes must stay the user's and dispatch must be the model's to call; one skill cannot be both user-only and model-invocable.

## 4. Jobs

### 4.1 The record

`<group>/.cs/local/jobs/<id>/`, machine-local. `<id>` is `<epoch>-<pid>-<random>`, the shape mail ids have. The directory is made by an exclusive create; a create that finds it refuses.

| File | Holds |
|---|---|
| `job` | `key: value` lines: `member` (a base session of the roster; `route: self` marks a coordinator edit job, which names the member whose checkout it edits), `mode` (`write` or `read`), `route` (`spawn`, `mail` or `self`), `write` (one line per path of the write set, relative to the checkout's toplevel; ruling 2), `state` |
| `brief.md` | The brief as sent |
| `sent` | One line per send attempt: time, route, and the seed token or mail id |
| `outcome` | Written once, by `job-close`: `done`, `done-unverified`, `failed` or `abandoned`, the commits, and the paths left dirty |

The facts about the checkout are not in the record. They live in the member's receipt (4.3).

States: `new` -> `sent` -> `taken` (the receipt exists) -> `reported` (a result mail or drain notice arrived; informative only) -> closed with an `outcome`. Only `job-close` ends a job, and only an ended job releases its claim.

### 4.2 One writer per checkout: one fact, one function

Finding 3 showed three different tests answering "is somebody writing here". Slice 1 has one, `cs_checkout_writer <folder>`, in `lib/02-shared.sh` so cs and its hooks share it. It prints the writer of the checkout that folder lies in, or nothing:

1. **A claim.** `$SESSIONS_ROOT/.checkouts/<dev>-<ino>/claim` names a group, a job id and the holder session. A job holds it from its take to its close, on every route.
2. **Else a running session.** A session whose folder lies in the checkout and that `cs_session_running` says is running. That function is the launch's own duplicate guard, moved out of `lib/75-launch.sh:340-372` unchanged in meaning: the lock names a live pid (`live_lock_pid`), or `ps` shows a claude with `--name <name>` or the session's conversation id behind `--session-id`, `--resume`, `-r` or `--parent-session-id`.
3. **Else nobody.**

Who calls it, and nothing else decides:

| Caller | Use |
|---|---|
| `job-new --mode write` (spawn and self routes) | Refuses when there is a writer, naming it; otherwise publishes the claim. |
| `_spawn_precheck` (`lib/52-spawn.sh:138`) | Its `session_is_live` test becomes `cs_checkout_writer` on the target's folder, passing only when there is no writer or the writer is the claim of the job this spawn carries (`--job`). Today a spawn can pass the precheck and then die in its own window on "live elsewhere", leaving the seed staged (finding 3a); and a plain `cs -spawn game --task t` over a held claim would open a window that then stalls. With one test both are refused before the seed is written. **This changes an existing check for every `cs -spawn` and for `cs <name> --remote`**, the other asker (`lib/76-remote.sh:189`), which is likewise refused over a claim (13.2, question 11). |
| The launch (`cs <name>`) | The duplicate guard calls `cs_session_running` as before. The claim check comes **after the seed consumer** (`lib/75-launch.sh:534-584`), so the spawn's own window has made its receipt by then: a claim whose job this session holds a receipt for passes without a word, which is how a spawned worker opens over the claim `job-new` took for it. For any other claim: ruling 5, it names the job and asks [y/N] on a terminal, and refuses without one. Under `CS_UNATTENDED=1`, which every window cs opens carries (`lib/52-spawn.sh:186`), it refuses and never asks, since nobody sits there. A yes writes `shared: <session> <time>` into the claim holder's receipt (6 uses it). A forced open (`--force`, or the collision menu) passes through the same question. |
| `cs -queue accept <id>` for mail that carries a `job` field | Takes the claim before it writes the receipt, whether the member is running or closed, from inside the session or from a terminal (`cs game -queue accept`). It refuses when the writer is another job. So a terminal accept into a closed member (finding 3b) holds the checkout from that moment, a second job is refused, and the drain can never be handed two. |

Why the forced-open rule of `lib/15-lock.sh:245-248` need not change (finding 3c): when a forced open ends first it removes the lock while the first claude still runs, and that is decided. `live_lock_pid` then reads "closed", but the `ps` half of `cs_session_running` still sees the first claude's `--name`, so the one fact still reads "running". What does not survive is a claude started outside cs with no `--name`; that process is not a cs session and nothing in cs sees it today either.

The claim itself:

- **Key.** The folder is resolved first: `git -C <folder> rev-parse --show-toplevel`, or the session folder when it is no repository, then `cd -P` and `pwd -P`, then the device and inode of that physical folder (`stat` tried as `-c` then `-f`). Resolving before `stat` gives a linked (adopted) non-repository member the same key by either name (finding 10). The claim also records the physical path.
- **Publishing.** Under a mutex in `.checkouts/` (`_cs_lock`), job-new first compares the folder with the recorded path of every existing claim by `-ef`, then publishes with `ln`, which refuses an existing name (`lib/52-spawn.sh:346`; 60 parallel publishes gave one winner in the interrogation). The `-ef` pass covers a device number that changed across a remount, which would give the same checkout a new key.
- **Stale claims.** A claim whose group is no longer a session, or whose job directory is gone, is printed by `/job list` and by the caller that met it, and counts as no claim: the record that could close it does not exist. A claim whose job is open is never released by anything but `job-close`.
- The readers of seed line 2 are one place, `lib/75-launch.sh:570`; the split of `<spawner><TAB><job id>` happens there, so every later use of the spawner (:591-594, :676-680, :713-715, :788-789) sees the bare name as today.
- A coordinator edit job (`route: self`) takes the same claim. The coordinator edits a member's files only inside one (instruction, F3).
- Features are outside the job machinery (ruling 7 lets the coordinator start them with `/feature game@task`). A feature is its own checkout and its own writer.
- `mode: read` takes no claim and is an instruction in the brief; the close reports any path that changed. One member session still runs one job at a time.
- The claim holder is the only committer in its checkout.

### 4.3 Dispatch, the receipt and the snapshot

The route is fixed in the record before anything is sent.

- **Closed member, standing consent (ruling 1): spawn.** `job-send` runs `run_spawn` with the brief and a new `--job <id>` option. **The job id rides on line 2 of the seed (finding 8).** Today line 1 is the token and line 2 the spawner (`lib/75-launch.sh:543`); line 2 becomes `<spawner>` or `<spawner><TAB><job id>`. Only `run_spawn` writes it, from an id it has checked against the shape above and against an existing job directory of the spawner. Task lines begin at line 3 and are single lines (`_queue_require_single_line`), so no `--task` text can reach line 2. An older cs that reads such a seed fails loudly on the spawner name; seeds live an hour at most.
- **Running member, or no standing consent: task mail.** `cs -msg <member> --kind task` with the job id in a new optional `job` field of the mail document, written by the hidden job entry only. The member's user accepts with `cs -queue accept <id>`, today's rule (`lib/53-mail.sh:185-190`).
- **The receipt.** Whichever route delivers, the taker creates `<member>/.cs/local/job/<group>.<id>/` exclusively, under the lock `cs -queue accept` already takes (`lib/55-queue.sh:184`), before it queues anything or writes the brief. The takers are the seed consumer in the launch (`lib/75-launch.sh:534-584`) and `_queue_accept`. A receipt that exists refuses the take and names the job. It holds the write set, `branch` and `head`, the job's commits as the helper adds them, a `shared` line if a second session was let in, and the snapshot.
- **The snapshot (findings 2 and 4).** `snapshot` in the receipt is the raw output of `git status --porcelain=v1 -z -uall --no-renames` in the checkout: every untracked file by its own name, not its folder; one path per record, a rename showing as a deletion and an addition; NUL-ended, written by redirection and read with `read -r -d ''`, never held in a variable (bash 3.2 drops NULs in a command substitution). It is written **while the session runs and after cs's own launch writes**: by the launch, as its last step before it starts Claude, for every receipt of that session that has none; or by the accept, at once, when `cs_session_running` says the member is running. So the brief the launch writes (`lib/75-launch.sh:700`), the `.gitignore` rules an open appends and `CLAUDE.local.md` are all in it or ignored. `head` and `branch` are read at the same moment. The helper refuses a job whose receipt has no snapshot.
- **A retry.** `job-send` on a job already sent: if the receipt exists it refuses. Otherwise, for a spawn, it removes its own staged seed (matched by the token in `sent`) and spawns again under the same id. Changing the route follows the same order. Mail cannot be taken back, which is why the receipt, not the send, decides.
- Reports only move the record to `reported`.

### 4.4 Closing a job

`/job close <id>` (the coordinator proposes it when a report arrives; `job-close` is the plumbing):

1. Reads the receipt's commits. `done` when there is at least one, each is reachable from the checkout's `HEAD`, each one's own changed paths lie inside the write set, none carries the helper's "differs from the commit" mark unresolved, and the receipt has no `shared` line. Anything else with commits is `done-unverified`, with the reason. A `read` job is `done` when no path outside `.cs/` changed against the snapshot.
2. Takes a new status the same way as the snapshot and compares. **Paths under `.cs/`, in any letter case, are left out of both sides** (finding 2): they are the session's own records, which a worker following the session protocol writes (`.cs/README.md`, its narrative), and the helper never commits them. A path inside the write set that is dirty now, was not in the snapshot, and is not on the receipt's left list (6) blocks `done`: the job closes as `failed` or `abandoned`, the user choosing. A new dirty path outside the write set does not block; it is listed in `outcome` as "changed outside the write set" and shown.
3. Writes `outcome`, then removes the claim.

A close does not need the worker's window closed, but the member's session still runs, so `cs_checkout_writer` still names it and the member takes no spawned job until Alex closes that window. `/job list` marks each closed job whose worker window is still open.

Closing the group's conversation closes no job.

## 5. Consent

cs's rule: another session's work reaches a session only through task mail its user accepts; a spawn seed runs unasked only in the spawn's own window, and a named spawner may not seed an existing session.

**The check at `lib/52-spawn.sh:303-307` is rewritten (finding 5).** Today it lets a seed through when `${spawner%%@*}` equals `${name%%@*}`, which is true for a feature seeding its own existing base (`qbase@n` to `qbase`) and for a sibling (`game@x` to `game@y`): the base then runs the brief with no consent and no claim. Ruling 7 lets the coordinator start features on its own, so that path is now one model step from a group. The new rule, for a spawn that carries work, from a named spawner, to a session that exists:

- allowed when the target is a feature and the spawner is **exactly** its base (`$spawner = <base of name>` and `name` holds an `@`): the base briefing its own feature, as the comment above the check says;
- allowed when the spawner is a group, the target is a base session on its roster, a standing-consent line for the pair exists, and the spawn carries `--job`;
- refused otherwise, with today's message. A feature can no longer seed its base or a sibling; it sends task mail like any other session.

A session that does not exist yet (a new feature of any base, 1.1 row 4) is untouched: `/feature` from a feature still starts a new sibling.

How a group dispatch meets the rule, by member state:

- **Member running:** task mail and `cs -queue accept` in the member's own pane.
- **Member closed, no standing consent:** task mail; it waits for the member's user.
- **Member closed, standing consent:** the second bullet above. The consent is the user's answer to one AskUserQuestion in `/group add` (ruling 1: per member, off by default, asked once).

The consent line lives in `$SESSIONS_ROOT/.groups/consent/<group>`, one member per line, outside the group's folder and every attached folder. It is not a boundary: section 1.1 shows the check passes for a caller that unsets one variable, and a model with Bash can write the file. The consent surface in slice 1 is the same as `/unattended`'s: a user-only skill, its question, and Claude Code's permission prompt on the cs command.

## 6. The path-scoped commit helper

`cs -commit-paths -m <message> (--job <group>/<id> | --since <sha> --within <path>... [--snapshot <file>]) [--leave-file <file>]`, the paths to commit on stdin, NUL-separated, run in the checkout. With `--job` the branch, `head`, write set and snapshot come from the receipt. Without a group the caller takes its own snapshot when its work starts (`git status --porcelain=v1 -z -uall --no-renames > file`) and passes it with the start commit and its write set.

The appendix holds a working prototype of the core (`helper.sh`, /bin/bash 3.2), and 1.4 its measured results. The rules, in order:

**Before anything is written**

1. It reads the current status the same way as the snapshot, into a file. **A named path must be one git lists there, byte for byte.** That one rule refuses an ignored path, a path through a link, a file inside an untracked nested repository, another letter case of a tracked name (`Art/a.txt`), a glob and a magic pathspec, all before the index is touched (findings 9 and 10; 1.4 C, D, E).
2. It refuses a name that ends in `/` (git lists an untracked nested repository as a folder; committing it would make a gitlink with no `.gitmodules`), an absolute path, a `..` component, a path outside every write-set entry (ruling 2), and a path with any component that is `.cs` **compared in lower case** (finding 9). That last test is stricter than the volume needs: a user's own `.CS/` folder on a case-sensitive volume is refused too.
3. It refuses a path the snapshot lists (dirty before the job), unless the caller names it with `--include-dirty <path>`, which the skill uses only on the user's word.
4. **Drift (finding 4).** Every path the status lists inside the write set that the snapshot does not list must be either named or in the `--leave-file` list (paths the caller declares its own and leaves uncommitted, such as build output; kept in the receipt and shown at the close). One unaccounted path refuses the whole commit and names it (1.4 H). The prototype has no leave list yet.
5. It refuses when the receipt carries a `shared` line (a second cs session was let into the checkout, 4.2), until the caller passes `--accept-shared`, which the skill uses only on the user's word; the job then closes as `done-unverified`.
6. It refuses a branch other than the recorded one, a `HEAD` that is not the recorded commit advanced only by this job's own commits (`--accept-head` re-records after the user has looked), and a merge, rebase, cherry-pick or bisect in progress.

**The commit**

7. Under a lock in `.checkouts/<dev>-<ino>/`, it copies the index file, then runs `git --literal-pathspecs add -N` on the named untracked paths and `git --literal-pathspecs commit --only -m <message>` on the named paths, both fed by `xargs -0`. Hooks run; there is no `--no-verify`.
8. **Any failure after the copy puts the index back** (finding 10): the copy is written to `index.lock` with an exclusive create and renamed over `index`, which is git's own protocol for replacing it. Measured byte-identical after a failing hook (1.4 G). One rollback path, whatever failed. A held `index.lock` fails loudly, before step 7 and at the restore; the caller retries.

**The proof (finding 1)**

9. **What the commit contains.** `git diff-tree -r --no-renames --name-only -z <prev> <sha>` must list no path that was not named. If it does, a hook put it there. The helper then undoes its own commit: `git update-ref HEAD <prev> <sha>`, which moves the branch back only if `HEAD` is still that commit, then the index restore of step 8. It exits 3 and names the commit and the paths. Measured: status, index and `HEAD` read as before the call (1.4 A). It then runs the comparison of step 10 as well and says so when the hook also changed files on disk, which the undo does not put back (1.4 J). The commit object stays in the reflog. A post-commit hook has already run by then and is not undone (13.2, question 9). If the `update-ref` fails, the helper says the commit stands and holds those paths, and writes that into the receipt.
10. **What it leaves, for the paths not named.** The status record of every path that was not named, together with the hash of its file (`git hash-object`), must be the same before and after. A difference means a hook changed another path's index entry or file; the commit stands (step 9 passed, so it holds only named paths), the helper exits 4 and says so, and the receipt records it.
11. **What it leaves, for the named paths.** Each named path the status still lists is compared with the commit. When only the index is stale and the file equals the commit, the helper stages it, which is the formatter case and ends clean (1.4 B). When the file differs from the commit, a hook rewrote what was staged; the commit stands, the helper exits 4 naming the path, and the receipt records "differs from the commit" (1.4 B2). The next helper call can commit the file as it is; until then the job cannot close as `done` (4.4).
12. On success it appends the commit to the receipt, moves the recorded `head` to it, and prints it.

The helper never judges a path under `.cs/` as drift and never commits one (1.4 I). The whole checkout as a write set is written `.`; that is what "default the member's folder" becomes for a whole-repository member.

Who calls it in slice 1: the claim holder, which is the worker in the member's checkout, or the coordinator in a coordinator edit job. The brief tells the worker to commit only through it.

The write set (ruling 2) is a list of paths per job, default the member's folder, and the coordinator may add paths per job. It is checked at commit and at close; in slice 1 it does not stop an edit.

## 7. Removal

- `/group remove <member>`: refuses while the group has an open job for that member, naming it. Otherwise it deletes the roster line and the consent line. The member's folder, records and receipts are untouched, and the closed jobs stay in the group. A running coordinator keeps the folder attached until its next start; the skill says so.
- `cs -rm <member>` (the session itself): unchanged for the member (`lib/65-sessions.sh:843-846`); it gains a refusal while a claim on the member's checkout is held, and the picker's delete mirrors it. Rosters that still name it get the "not attached" line at the next open.
- `cs -rm <group>`: refuses while the group has open jobs; `--force` closes each as `abandoned` and releases its claim. Then it removes the group session as any other and the group's consent file. No member is touched.

## 8. What is reused

| Existing piece | Use |
|---|---|
| `cs -spawn`: window, seed, token, stale rule | The spawn route, with one new seed mark and one exception in the consent check |
| `cs -msg` kinds and threads, `cs -queue accept` and its receipt lock | The mail route and the reports; `job` is one optional field |
| Session lock, and the launch's duplicate guard moved into `cs_session_running` | "The member's user is the writer" |
| Features and `/finish` | Parallel work inside one repository; unchanged |
| `/feature` | The coordinator starts `member@task` with it, unchanged, for parallel work inside one repository |
| Unattended runs | Not started by the group in slice 1. `/unattended` stays the user's, run in the member (`cs -spawn --unattended` needs a feature and its own consent question). |
| `cs -features`, the picker, the TUI | Unchanged; a group shows as a session. The picker's delete gains the two refusals of section 7. |

## 9. Alternatives, with costs

| Alternative | Cost |
|---|---|
| Roster and jobs under `$SESSIONS_ROOT/.groups/`, the group not a session | No conversation, mailbox or notes for the coordinator; contradicts the ruling. |
| The claim inside the checkout (`.cs/local` or `.git`) | A checkout need not be a session, and slice 2 denies `.git` writes. |
| No receipt; dedup by the group's record alone | The group cannot know whether an unaccepted mail will be accepted later; F1 stays open. |
| The group commits for every member | Needs the hand-off of paths and a second actor in the checkout; slice 1's one-holder rule makes it unnecessary. It returns in slice 2. |
| A PreToolUse hook on Write and Edit that checks the claim | A hook process per edit in every group session (the Bash logger was retired over about 1.4 s a call, `lib/01-manifests.sh:27`), and it still misses Bash. The sandbox is the real fence. |
| Agent teams as workers | Teammates share the lead's folder and permission mode and are not cs sessions (council, Codex check 5). |

## 10. Tests (end to end, subprocess, stub claude and tmux; written one at a time, each before its code)

0. Build step 0 of 3.3, by hand with the real claude and Alex's go-ahead; its result decides whether the deny rules ship. Not a suite test.
1. Opening a group: the stub claude receives one `--add-dir=<real folder>` token per member, `--name` after them, and the launch prompt as its last argument unchanged; a removed member gives the "not attached" line and the open still succeeds.
2. A spawn seed and then a task mail for one job id: the second take is refused and the member's queue holds the task once. A `--task 'cs-job: x'` and a task equal to a job id change nothing on line 2 of the seed.
3. A spawned job's own window opens over the claim `job-new` took for it, with no question; a plain `cs -spawn game --task t` over that claim exits 1 before any seed is staged. Two groups, one member: the second `job-new --mode write` exits 1 naming the first job, and a job for a second member in another checkout succeeds beside it.
4. One writer fact: with a stub `ps` that shows `--name game` and no session lock, `job-new`, `cs -spawn game --task t` and a job-mail accept from a terminal all refuse or behave as for a running session; with a job mail accepted from a terminal into a closed member, a second `job-new` for that checkout is refused.
5. `cs -commit-paths` with a pre-commit hook that runs `git add -u` and a peer's unstaged edit: exit 3, and status, `git ls-files -s` and `HEAD` equal their values from before the call.
6. `cs -commit-paths` with a hook that fails after a new file was named, a peer's file staged: exit 1 and the index file is byte-identical.
7. `cs -commit-paths` refuses, each by name and with the index untouched: an ignored path, a file in an untracked nested repository, `.CS/x`, another letter case of a tracked path, a path the snapshot lists inside an untracked folder, and a second changed write-set path that was not named.
8. With the whole-checkout write set, `cs -commit-paths` commits a named path while `.cs/README.md` is modified and `.cs/brief.md` is new. `job-close` of a spawned job whose worker wrote `.cs/README.md` and whose launch wrote `.cs/brief.md` gives `done`; with an unnamed dirty path in the write set it refuses `done` and lists it; the claim is gone only after an outcome is written.
9. Spawn consent: `game@x` with a brief for the existing `game`, and for the existing `game@y`, both exit 1 with the task-mail message; `game` to its existing `game@x` and any session to a new `game@z` still exit 0.
10. `/group remove` and `cs -rm <group>` with an open job refuse; after them every member folder is byte for byte as before.
11. The hidden entries are absent from help and completions.

## 11. Docs that change

`docs/commands.md` (a "Groups and jobs" section; the `-spawn` row's consent sentence), `docs/session-layout.md` (`.cs/local/group/`, `.cs/local/jobs/`, `.cs/local/job/`, and `.checkouts/`, `.groups/` at the sessions root, each with its multi-user class), `docs/hooks.md` only if the launch line counts as one, `README.md`, the two `SKILL.md` files, and `docs/rejected-designs.md`: the 2026-12-05 row stays, with a pointer that groups keep its verdict (one writer per checkout). **`REVIEW.md` names the only git writes cs makes; the helper adds one, so that sentence changes in the same change as the code it judges. That is a red flag by Alex's own rule and needs his word.**

## 12. Slices 2 and 3 (sketch)

**Slice 2, subfolder members.** Needs, in order: `cs -adopt` on a folder inside a repository must not run `git init` (Codex check 1: it does today, and the parent's autosave still captured the child's edit); the member's `.cs` hidden from the parent as ignored-mode `.cs` is; the resolver holds as it is (env first, `hooks/cs-resolve.sh:33`; nearest `.cs`, `:149`); a sandbox write fence per member built like the unattended deny list, with `.git` denied to non-committers and the coordinator kept out of members' `.cs`; then parallel writers in one checkout, non-committers handing paths to the committer through the helper. Open effects Codex named: the autosave needs an index copy, objects and a ref, and git-lfs writes under `.git/lfs`.

Session game's answer changes the sketch:
- A fence of one folder per member breaks all three jobs. Each needs a write set: story `docs/explore/`; art three folders; code `spikes/night-look/` (Unity's `Library/`, `Temp/`, `Logs/`, `UserSettings/`, `Build/`, `obj/`, `results/`, `*.csproj`, `*.sln` are inside it).
- Every job edits `docs/gaps.md`, `docs/decisions.md` and `docs/status.md` in the commit of its work. `commit --only` on a file takes the whole file, so two jobs with uncommitted edits in one of these would commit each other's lines. They need a lock that spans edit to commit (the fence is fixed at start and cannot be the lock), or the project moves to one fragment file per job that the committer folds. Either way commits in game serialise on those three files. That is a rule of the game project and its owner's to change.
- `.gitignore` and `AGENTS.md`: group-owned, a job asks.
- The story job writes `~/.claude/review-ledger.tsv` and `.worktrees/<job>/` sparse worktrees: one sandbox write entry outside the repository, and `worktrees/` under `.git` must stay writable for it, as the unattended list keeps it.
- One Unity editor per project (`Temp/UnityLockfile`): the code job is exclusive on `spikes/night-look` whatever cs does.
- Unity's per-user caches outside the repository were not measured. A sandboxed code job fails if it writes there; measure before the fence is built.
- The code job will read `art/`. Reads are not fenced.

**Slice 3.** A pane per member in one window (reusing `_cs_tmux_window`, `lib/52-spawn.sh:185`, with a configurable all-at-once or on-demand), a hyphen-only `--name` for members the group opens, native messaging beside mail with the record still deciding outcomes (Codex check 4: no delivery to a closed peer, a held message expires after five minutes by default, `notify_when_idle` also fires on exit), and the group's full control over open members, which needs the hand-off rule slice 2 builds. `crossSessionInbound=accept` stays unapproved.

## 13. Open questions for Alex

Questions 1 to 8 are answered in section 14; they stay here as asked. 13.2 holds the new ones.

1. **Standing consent.** May a group start jobs in a closed member without asking each time, on one answer given at `/group add`? Without it every job to a closed member waits for Alex to open the member and accept. Recommendation: yes, per member, off unless answered, revocable by `/group remove` and re-add; and say in the docs that it is a convention until the sandbox.
2. **Write set in place of "the job's folder".** The ruling's one-folder refusal would refuse every game commit. Recommendation: a write set per job, default the member's folder.
3. **The helper is a fourth git write by cs** and changes `REVIEW.md`'s list. Recommendation: accept it, worded as "a commit of named paths a caller asked for, never under `.cs/`".
4. **Members' `CLAUDE.md` in the coordinator.** Off (default): the coordinator edits game without its rules and the skill tells it to read them first. On: every member's `CLAUDE.md` and `CLAUDE.local.md` load at each start. Recommendation: off in slice 1; the job brief carries the rules for workers.
5. **A member opened by hand while a job holds its checkout.** Ask on the terminal and allow (recommended, the user owns their session), or refuse.
6. **Deny rules on members' `.cs/` for the coordinator** (3.3), which stop Edit and Write but not Bash. Recommendation: ship them if the bundle check holds; otherwise say in the docs that slice 1 has no protection there.
7. **Features of another base.** A session can brief a new feature of another session's base unasked (1.1, row 4), and `/feature` documents the `<base>@<feature>` form. That is how the coordinator gets parallel work inside game in slice 1. Is it wanted as it stands? Recommendation: keep it; a new feature works on its own branch and lands only through the user's `/finish`. Tightening it would change `/feature`.
8. **Unattended members** are not started by the group in slice 1. Confirm that is acceptable until slice 2.

### 13.2 New after the interrogation round

9. **Undoing a commit a hook polluted.** When the proof finds a path nobody named in the commit, the helper moves the branch back and restores the index (measured). The other choice is to leave the commit and flag it. If Alex takes the undo, the `REVIEW.md` line of ruling 3 needs a second half: "and may undo that commit, by moving the branch back and restoring the index, when a hook put other paths in it". Recommendation: undo. It keeps "the branch holds only what was named" true; the cost is that cs rewrites a ref it just wrote, and that a post-commit hook (a push, a notifier) has already run and cannot be taken back.
10. **Not closable: an edit made outside cs in a file the job also edited.** If Alex edits `art/a.txt` in an editor while a job edits the same file, the commit carries both and nothing in git tells them apart. The design closes every other form of finding 4 (another path, an untracked folder, a second cs session). Recommendation: accept and document it; slice 2's fence does not stop the user's own editor either.
11. **Two existing checks change for every cs user, not only groups:** `_spawn_precheck` uses the launch's own test of a running session (so a spawn is refused before its seed is staged, where today it can die in its window), and the spawn consent check no longer lets a feature seed its existing base or a sibling. Recommendation: both; the second is a hole today, and ruling 7 puts it one step from a group. Consumers read by path: `_spawn_precheck` has two askers, `run_spawn` (`lib/52-spawn.sh:308`) and `cs --remote` (`lib/76-remote.sh:189`); `run_spawn` has one caller (`lib/99-main.sh:245`); `cs -spawn` is named by `skills/feature`, `skills/unattended`, and the messages in `lib/53-mail.sh`, `lib/55-queue.sh`, `lib/75-launch.sh` and `hooks/stop-blocks.sh`; the suites that drive it are `tests/test_spawn.sh`, `test_unattended.sh`, `test_remote.sh`, `test_feature_skill.sh`, `test_queue.sh`, `test_queue_supervision.sh`, `test_session_lock.sh`, `test_worktrees.sh`, `test_rotation.sh`, `test_iterm2.sh` and `test_doctor.sh`. I listed them; I did not read each suite for a pin on the two changed behaviours beyond `tests/test_spawn.sh:326`, so the builder runs all of them.
12. **Build step 0 starts the real claude** once per permission mode, in a scratch HOME, and is billed. It needs Alex's go-ahead, and its result decides ruling 6. Recommendation: run it first; if any mode writes the canary, ship slice 1 without the deny rules and say so in the docs.
13. **A claim whose group was deleted counts as no claim** (it is printed, not obeyed), since nothing is left that could close it. The alternative is to block the checkout until a person removes the file. Recommendation: as designed.

## Appendix: probe scripts

Run as `/bin/bash p1.sh <scratch dir>`, `/bin/bash p4.sh <scratch dir>`, and `env -i HOME=<scratch>/home CS_SESSIONS_ROOT=<scratch>/root PATH=<stubs>:<git and jq dirs>:/usr/bin:/bin TMUX_LOG=<scratch>/tmux.log CLAUDE_CODE_BIN=claude CS_UNATTENDED=1 CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1 TERM=dumb /bin/bash p2.sh`. The stubs: `claude` prints its arguments and exits 0; `tmux` logs its arguments, exits 1 for `has-session` and prints `@1` for `new-session`; `cs-secrets` exits 0; `cs` exits 97. The scratch `HOME` holds a `.gitconfig` with a placeholder identity.

### p1.sh
```bash
#!/bin/bash
set -u
cd "$1" || exit 1
rm -rf repo && mkdir repo && cd repo
git init -q . && git config user.email a@example.com && git config user.name a
mkdir -p art code
echo a > art/a.txt; echo c > code/c.txt; echo d > art/del.txt
git add . && git commit -qm init
START=$(git rev-parse HEAD)
# peer stages a change in code/
echo c2 > code/c.txt; git add code/c.txt
# job changes art/: modify, new untracked, delete
echo a2 > art/a.txt; echo n > art/new.txt; rm art/del.txt
echo "--- commit --only with untracked new path, no add:"
git commit -q --only -m job -- art/a.txt art/new.txt art/del.txt; echo "rc=$?"
echo "--- after git add of the job paths, commit --only:"
git add -- art/a.txt art/new.txt art/del.txt; echo "add rc=$?"
git commit -q --only -m job -- art/a.txt art/new.txt art/del.txt; echo "rc=$?"
echo "--- committed files:"; git show --name-status --format=%s HEAD
echo "--- status after (peer's staged file must still be staged, uncommitted):"; git status --short
echo "--- HEAD moved by a peer meanwhile: peer commits code, then job commits art by path"
git commit -q --only -m peer -- code/c.txt; echo "peer rc=$?"
echo a3 > art/a.txt
git diff --name-only $START HEAD -- art/a.txt | sed 's/^/changed since start: /'
echo "--- index.lock held:"
: > .git/index.lock
git commit -q --only -m job2 -- art/a.txt; echo "rc=$?"
rm .git/index.lock
echo "--- pre-commit hook sees which index? (hook lists staged names)"
printf '#!/bin/sh\ngit diff --cached --name-only > "$(git rev-parse --git-dir)/hook-saw"\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
echo c9 > code/c.txt; git add code/c.txt
git commit -q --only -m job2 -- art/a.txt; echo "rc=$?"; cat .git/hook-saw | sed 's/^/hook saw: /'
git status --short
echo "--- toplevel identity: worktree vs main"
git worktree add -q ../wt -b side 2>&1 | tail -1
( cd ../wt && git rev-parse --show-toplevel --git-common-dir )
git rev-parse --show-toplevel --git-common-dir
```

### p4.sh
```bash
#!/bin/bash
set -u
cd "$1" || exit 1
rm -rf repo2 && mkdir repo2 && cd repo2
git init -q . && git config user.email a@example.com && git config user.name a
mkdir -p art code .cs
echo a > art/a.txt; echo c > code/c.txt; echo x > 'art/*.txt'; git add . && git commit -qm init
echo "--- glob path: plain vs literal"
echo a2 > art/a.txt; echo x2 > 'art/*.txt'
git --literal-pathspecs commit -q --only -m lit -- 'art/*.txt'; echo "rc=$?"; git show --name-only --format=%s HEAD | tr '\n' ' '; echo
git status --short
echo "--- magic pathspec ':(top)code' under --literal-pathspecs"
echo c2 > code/c.txt
git --literal-pathspecs commit -q --only -m magic -- ':(top)code/c.txt'; echo "rc=$?"
echo "--- failing commit (pre-commit exits 1) after git add of a new path"
printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
echo n > art/new.txt; git --literal-pathspecs add -- art/new.txt
git --literal-pathspecs commit -q --only -m fail -- art/new.txt; echo "rc=$?"; git status --short
echo "--- rollback: git reset -q -- path (index write) leaves the file"
git --literal-pathspecs reset -q -- art/new.txt; git status --short
echo "--- alternative: add -N (intent to add) then commit --only"
rm .git/hooks/pre-commit
git --literal-pathspecs add -N -- art/new.txt; git --literal-pathspecs commit -q --only -m ita -- art/new.txt; echo "rc=$?"; git show --name-status --format=%s HEAD | tr '\n' ' '; echo; git status --short
echo "--- symlink path leading outside the folder"
ln -s ../code/c.txt art/link; git --literal-pathspecs add -N -- art/link; git --literal-pathspecs commit -q --only -m link -- art/link; echo "rc=$?"; git show --name-status --format=%s HEAD | tr '\n' ' '; echo
echo "--- path through a symlinked dir"
ln -s ../code art/cdir; echo c5 > code/c.txt; git --literal-pathspecs commit -q --only -m thru -- art/cdir/c.txt; echo "rc=$?"
```

### p2.sh
```bash
#!/bin/bash
set -u
CS="<repo>/bin/cs"
run() { echo "\$ cs $*"; "$CS" "$@" 2>&1 | tail -n 6 | cut -c1-400; echo "rc=${PIPESTATUS[0]}"; }
cd "$HOME"
run game </dev/null
run backend </dev/null
run studio </dev/null
ls "$CS_SESSIONS_ROOT"
echo "=== spawner studio -> existing session game, with brief"
printf '## Goal\nx\n' > "$HOME/brief.md"
CLAUDE_SESSION_NAME=studio run -spawn game --brief "$HOME/brief.md"
echo "=== spawner studio -> existing game, no brief/task"
CLAUDE_SESSION_NAME=studio run -spawn game
echo "=== no spawner (terminal) -> existing game with brief"
run -spawn game --brief "$HOME/brief.md"
ls -a "$CS_SESSIONS_ROOT/.spawn" 2>/dev/null; cat "$TMUX_LOG" 2>/dev/null | cut -c1-300
rm -f "$CS_SESSIONS_ROOT/.spawn/game.seed"
echo "=== spawner studio -> NEW feature of another base game@job1 with a full brief"
printf '## Goal\nx\n## Done when\n- y\n## Constraints\nz\n## Context\nc\n## Review\nr\n## Report back\nb\n' > "$HOME/fbrief.md"
CLAUDE_SESSION_NAME=studio run -spawn game@job1 --brief "$HOME/fbrief.md"
ls -a "$CS_SESSIONS_ROOT/.spawn" 2>/dev/null
echo "=== task mail from studio to game"
CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/studio" CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/studio/.cs" run -msg game --kind task "job 1: rebake"
echo "=== spawn while game is live (lock names this shell)"
echo $$ > "$CS_SESSIONS_ROOT/game/.cs/session.lock"
run -spawn game --task t
rm -f "$CS_SESSIONS_ROOT/game/.cs/session.lock"
```

### helper.sh (round 2: prototype of the helper's core; run by p5.sh and p6.sh; no leave list, no receipt)
```bash
#!/bin/bash
# Prototype of the core of cs -commit-paths (probe only). /bin/bash 3.2.
# usage: helper.sh <message> <snapshot file> <write-set entry>... ; paths NUL-separated on stdin
set -u
msg="$1"; snap="$2"; shift 2
die() { printf 'refused: %s\n' "$*" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/cp.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
index=$(git rev-parse --git-path index); case "$index" in /*) ;; *) index="$PWD/$index";; esac
cat > "$tmp/named"                                   # never through a command substitution: NULs survive
# one NUL-ended record "XY path" per path; --no-renames keeps one path per record
git status --porcelain=v1 -z -uall --no-renames > "$tmp/before" || die "git status failed"
in_file() {  # exact bytes of $1 among the NUL-ended records of file $2
    local p; while IFS= read -r -d '' p; do [ "$p" = "$1" ] && return 0; done < "$2"; return 1; }
strip() { local rec; while IFS= read -r -d '' rec; do printf '%s\0' "${rec:3}"; done < "$1"; }
strip "$tmp/before" > "$tmp/dirty"; strip "$snap" > "$tmp/startdirty"
# a write-set entry "." is the whole checkout
in_set() { local p="$1" w; shift; for w in "$@"; do case "$w" in .|./) return 0;; esac; case "$p" in "$w"|"${w%/}"/*) return 0;; esac; done; return 1; }
under_cs() { [ "$(printf '%s' "${1%%/*}" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = ".cs" ]; }
n=0
while IFS= read -r -d '' p; do
    n=$((n+1))
    case "$p" in /*|../*|*/../*|*/..|..) die "path leaves the checkout: $p";; */) die "a folder, not a file (a nested repository?): $p";; esac
    low=$(printf '%s' "${p%%/*}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    [ "$low" != ".cs" ] || die "under .cs/ in any case: $p"
    in_file "$p" "$tmp/dirty" || die "git does not report this path changed under this exact name: $p"
    in_set "$p" "$@" || die "outside the write set: $p"
    ! in_file "$p" "$tmp/startdirty" || die "dirty when the job started: $p"
done < "$tmp/named"
[ "$n" -gt 0 ] || die "no paths"
# drift: every changed path inside the write set that was clean at the start must be named
while IFS= read -r -d '' p; do
    in_set "$p" "$@" || continue
    ! under_cs "$p" || continue          # the session's own records are never drift
    in_file "$p" "$tmp/startdirty" && continue
    in_file "$p" "$tmp/named" || die "changed in the write set, clean at the start and not named: $p"
done < "$tmp/dirty"
: > "$tmp/untracked"
while IFS= read -r -d '' rec; do case "$rec" in '?? '*) ! in_file "${rec:3}" "$tmp/named" || printf '%s\0' "${rec:3}" >> "$tmp/untracked";; esac; done < "$tmp/before"
prev=$(git rev-parse --verify -q HEAD) || die "no commit yet"
# a status record plus the hash of the file it names, so a rewrite of an already-changed file shows
others() { local rec h; while IFS= read -r -d '' rec; do in_file "${rec:3}" "$tmp/named" && continue; h=""; [ ! -f "${rec:3}" ] || h=$(git hash-object -- "${rec:3}"); printf '%s %s\0' "$h" "$rec"; done < "$1"; }
cp "$index" "$tmp/index" || die "cannot copy the index"
others "$tmp/before" > "$tmp/b2"
restore_index() {  # git's own protocol: write index.lock exclusively, rename it over index
    ( set -C; cat "$tmp/index" > "$index.lock" ) 2>/dev/null || { echo "could not take $index.lock; index NOT restored" >&2; return 1; }
    mv "$index.lock" "$index"; }
fail() { restore_index; printf 'not committed: %s\n' "$*" >&2; exit 1; }
[ ! -s "$tmp/untracked" ] || xargs -0 git --literal-pathspecs add -N -- < "$tmp/untracked" || fail "git add -N failed"
xargs -0 git --literal-pathspecs commit -q --only -m "$msg" -- < "$tmp/named" || fail "git commit failed"
sha=$(git rev-parse HEAD)
# proof 1: the commit's own diff names no path outside the named ones
git diff-tree -r --no-renames --name-only -z --no-commit-id "$prev" "$sha" > "$tmp/in_commit"
extra=""; while IFS= read -r -d '' p; do in_file "$p" "$tmp/named" || extra="$extra $p"; done < "$tmp/in_commit"
if [ -n "$extra" ]; then
    git update-ref -m "cs -commit-paths: undo $sha" HEAD "$prev" "$sha" || { echo "commit $sha holds paths not named:$extra; HEAD moved again, NOT undone" >&2; exit 3; }
    restore_index
    echo "undone $sha: a hook put paths in it that were not named:$extra" >&2
    git status --porcelain=v1 -z -uall --no-renames > "$tmp/after"; others "$tmp/after" > "$tmp/a2"
    cmp -s "$tmp/b2" "$tmp/a2" || echo "and the hook changed files on disk that were not named; they are as the hook left them" >&2
    exit 3
fi
# proof 2: nothing but the named paths changed in the index or on disk
git status --porcelain=v1 -z -uall --no-renames > "$tmp/after"
others "$tmp/after" > "$tmp/a2"
cmp -s "$tmp/b2" "$tmp/a2" || { echo "committed $sha, but a hook changed the index or the files of paths that were not named" >&2; rc=4; }
# proof 3: each named path reads the same in the commit, the index and on disk
stale=""
while IFS= read -r -d '' rec; do
    p="${rec:3}"; in_file "$p" "$tmp/named" || continue
    if git --literal-pathspecs diff --quiet HEAD -- "$p"; then git --literal-pathspecs add -- "$p"; else stale="$stale $p"; fi
done < "$tmp/after"
[ -z "$stale" ] || { echo "committed $sha; a hook changed what was staged, so these files differ from the commit:$stale" >&2; rc=4; }
echo "$sha"; exit "${rc:-0}"

```

### p5.sh (round 2; `TMPDIR=<scratch> /bin/bash p5.sh <scratch>`)
```bash
#!/bin/bash
set -u
H="$1/helper.sh"; cd "$1" || exit 1
mk() { rm -rf "$1" && mkdir "$1" && cd "$1" && git init -q . && git config user.email a@example.com && git config user.name a
  mkdir -p art code; echo a > art/a.txt; echo c > code/c.txt; printf 'ignored/\n*.log\n' > .gitignore; git add . && git commit -qm init; }
state() { git status --porcelain=v1 -uall --no-renames | sed 's/^/   /'; git ls-files -s | cksum | sed 's/^/   index cksum /'; git rev-parse --short HEAD | sed 's/^/   HEAD /'; }
snap() { git status --porcelain=v1 -z -uall --no-renames > "$1"; }
run() { printf "$1" | /bin/bash "$H" job "$2" "${@:3}"; echo "   rc=$?"; }
echo "=== A hook runs git add -u: a peer's unstaged edit would enter the commit"
( mk ra; printf '#!/bin/sh\ngit add -u\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
  echo c2 > code/c.txt; snap ../snapA
  echo a2 > art/a.txt; echo n > art/new.txt; echo before:; state
  run 'art/a.txt\0art/new.txt\0' ../snapA art/; echo after:; state )
echo "=== B formatter hook rewrites the file on disk and stages it"
( mk rb; printf '#!/bin/sh\nfor f in $(git diff --cached --name-only); do tr a-z A-Z < "$f" > "$f.t" && mv "$f.t" "$f" && git add "$f"; done\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
  snap ../snapB; echo a2 > art/a.txt
  run 'art/a.txt\0' ../snapB art/; state; git show HEAD:art/a.txt | sed 's/^/   committed: /' )
echo "=== B2 hook rewrites only the staged copy: the commit differs from the file on disk"
( mk rb2; printf '#!/bin/sh\necho FORMATTED > .git/f.tmp; h=$(git hash-object -w .git/f.tmp); git update-index --cacheinfo 100644,$h,art/a.txt\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
  snap ../snapB2; echo a2 > art/a.txt
  run 'art/a.txt\0' ../snapB2 art/; state )
echo "=== C ignored path; D nested repo; E case; H drift; F odd names"
( mk rc; snap ../snapC; mkdir -p ignored art/nested; echo x > ignored/x; echo n > art/new.txt
  ( cd art/nested && git init -q . && echo f > f && git add f && git -c user.email=a@example.com -c user.name=a commit -qm n )
  echo "C:"; run 'art/new.txt\0ignored/x\0' ../snapC art/ ignored/; state
  echo "D:"; run 'art/nested/\0' ../snapC art/; run 'art/nested/f\0' ../snapC art/
  echo "E:"; mkdir .CS; echo r > .CS/README.md; run '.CS/README.md\0' ../snapC .CS/ art/; echo a2 > art/a.txt; run 'Art/a.txt\0' ../snapC art/ Art/
  rm -rf .CS
  echo "H: art/a.txt and art/new.txt changed, only one named:"; run 'art/new.txt\0' ../snapC art/
  echo "F: a name with a space, one with a newline, and a staged rename outside the write set"
  rm -rf art/nested; printf 'x\n' > "art/sp ace.txt"; printf 'y\n' > "art/new"$'\n'"line.txt"; git mv code/c.txt code/d.txt
  git status --porcelain=v1 -z -uall --no-renames | tr '\0' '|' | cat -v; echo
  run 'art/sp ace.txt\0art/new\nline.txt\0art/new.txt\0art/a.txt\0' ../snapC art/; state; git show --name-status --format=%s HEAD | cat -v | sed 's/^/   /' )
echo "=== G failing hook after add -N: index restored by lock and rename"
( mk rg; printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
  echo c2 > code/c.txt; git add code/c.txt; snap ../snapG
  echo n > art/new.txt; echo before:; state; cp .git/index ../idx.before
  run 'art/new.txt\0' ../snapG art/; echo after:; state; cmp .git/index ../idx.before && echo "   index byte-identical"; git fsck --no-dangling 2>&1 | tail -1 )
```

### p6.sh (round 2, cases I and J)
```bash
#!/bin/bash
set -u
H="$1/helper.sh"; cd "$1" || exit 1
mk() { rm -rf "$1" && mkdir "$1" && cd "$1" && git init -q . && git config user.email a@example.com && git config user.name a
  mkdir -p art code .cs; echo a > art/a.txt; echo c > code/c.txt; echo r > .cs/README.md; git add . && git commit -qm init; }
state() { git status --porcelain=v1 -uall --no-renames | sed 's/^/   /'; git rev-parse --short HEAD | sed 's/^/   HEAD /'; }
snap() { git status --porcelain=v1 -z -uall --no-renames > "$1"; }
run() { printf "$1" | /bin/bash "$H" job "$2" "$3"; echo "   rc=$?"; }
echo "=== I whole-folder write set (.), tracked .cs: the launch wrote .cs/brief.md before the snapshot, the worker then edits .cs/README.md"
( mk ri; echo b > .cs/brief.md; snap ../snapI; echo r2 > .cs/README.md; echo n > .cs/narrative.md; echo a2 > art/a.txt
  run 'art/a.txt\0' ../snapI .; state
  echo "   naming a .cs path is still refused:"; run '.cs/README.md\0' ../snapI . )
echo "=== J hook adds a peer's path AND rewrites a file on disk: undo reports the disk change"
( mk rj; printf '#!/bin/sh\ngit add -u\necho hooked >> code/c.txt\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
  echo c2 > code/c.txt; snap ../snapJ; echo a2 > art/a.txt
  run 'art/a.txt\0' ../snapJ art/; state )
```

Claim key (finding 10), in a scratch folder with `link -> plain`:
```
stat link (no follow): 16777229-594658645
stat after cd -P: 16777229-594658644
stat plain: 16777229-594658644
```

## 14. Alex's rulings on section 13 (2026-12-06)

1. Standing consent: per member, off by default, asked once at /group add.
2. Write set: a list of paths per job, default the member's folder; the coordinator may add paths per job; the helper refuses anything outside it.
3. REVIEW.md gains "commit the named paths a caller asked for, never under .cs/" in the same change as cs -commit-paths, flagged as editing its own check.
4. Members' CLAUDE.md stays off in the coordinator; briefs carry the rules.
5. A hand open of a member whose checkout a job holds names the job and asks [y/N] on a terminal; yes opens; no terminal refuses.
6. Deny Edit/Write/NotebookEdit on every member's .cs/** for the coordinator, if the bundle check shows the rules hold on --add-dir paths in every permission mode; otherwise drop it.
7. The coordinator may start member features (/feature game@x) on its own; /finish stays the user's in the member.
8. No unattended members in slice 1; they move to slice 3 beside native messaging.

9. A hook-polluted job commit is undone (update-ref back, index restored); the REVIEW.md line covers that undo too.
10. Accepted and documented: an edit made outside cs to a file the job also edits is committed with the job; /job list shows the write set.
11. Both spawn changes apply to every cs user: one busy-checkout check (cs_checkout_writer) for spawn, --remote, the launch and queue accept; a feature cannot seed its base or a sibling.
12. Build step 0 runs the real claude -p once per permission mode (scratch HOME, canaries under .cs/ and .CS/) before any code; any write drops section 3.3.
13. A claim whose group was deleted counts as no claim; cs prints one line naming how to remove it.
