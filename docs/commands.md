# Commands

Run `cs -h` for help and `cs -v` for the version.
Aliases include `-help`, `-version`, `-ls`, `-diag`, and `-remove`.

## Command reference

| Command | Purpose |
|---|---|
| `cs -- <name>` | Ends option parsing before creating or resuming a session. |
| `cs -tui` | Opens the picker from any directory. |
| `cs -list [--tag <tag>] [--archived]` | Lists sessions, filters a tag, or lists only archived sessions. |
| `cs -search <query> [--include-archived]` | Searches session narratives, memory, and README files. |
| `cs -whoami`, `cs -who` | Shows your actor name or contributors from git history. |
| `cs -checkpoint "<label>"` | Saves narrative, changes, and the current git revision. Use `list` or `show <name>` to inspect snapshots. |
| `cs -narrative rotate` | Archives the oldest narrative sections past the size budget. `cs <name> -narrative rotate` targets a named session. |
| `cs -queue add "<task>"` | Adds a task. Other actions are `accept <id>`, `list`, `start [subagents\|workflow]`, `rm <n>`, `clear`, and `log`. |
| `cs -msg <session> "note"` | Sends mail. Bare `cs -msg` reads unread mail. Use `log`, `thread <id>`, or `--reply <thread> "note"` for history and replies. |
| `cs -spawn <name> [--brief <file> [--unattended]] [--task "..."]` | Opens a cs tmux window with a first-turn brief or an armed task queue. Attach with `tmux attach -t cs`. A feature's brief (`<base>@<task>`) carries `## Goal`, `## Done when`, `## Constraints`, `## Context`, `## Review` and `## Report back`, each heading on its own line; one missing refuses the spawn, which names it. `--unattended` starts a feature that works its brief to a verified done with nobody at the keyboard, inside a guard and a sandbox. It takes no `--task`. The brief needs at least one item under `## Done when` and a `## Delivery` (below), and may add `## Tasks`, `## Allowed commands` (patterns the guard approves when Claude Code asks, and the only way a `wh` call runs: each matches the whole command, a `*` stands for text with no quote, `$`, backslash, `;`, `&`, `|`, `<`, `>`, `(`, `)` or line break, and every other character stands for itself; a pattern that could admit a `wh` call holds none of `;`, `&`, `|`, `<`, `>`, a backtick, `$(` or a line break, or the spawn refuses it) and `## Sandbox` (hosts the run may reach, folders it may write). Each start of the run reads `sandbox.excludedCommands` from Claude Code's user settings and the machine's managed settings, and the guard denies a command one of those entries would let out of the sandbox: for an entry of one word with no `*`, a command that comes to that program alone, a trailing file-descriptor duplication such as `2>&1` included; for any other, a command naming its program. A settings file cs cannot read, a managed one that sets `sandbox.allowUnsandboxedCommands` to true, `sandbox.enabled` or `sandbox.failIfUnavailable` to false or a `sandbox.enabledPlatforms` that leaves this platform out, or a managed preferences plist for Claude Code, whose settings cs cannot read, stops the open, and the guard denies a command that asks for `dangerouslyDisableSandbox` or carries `allowed_domains`. The server-managed `remote-settings.json` in the Claude config folder counts as a managed file. A managed file that weakens the sandbox (Apple events, weaker isolation, nested sandboxing, hosts, Unix sockets, local binding, Mach services, a proxy port, `network.tlsTerminate`, `filesystem.disabled`) or turns hooks off (`disableAllHooks` or `allowManagedHooksOnly` true, `strictPluginOnlyCustomization` true or naming `hooks`), user settings that add hosts, writable folders, Unix sockets, Mach services, a proxy port, `network.tlsTerminate` or `filesystem.disabled`, and `permissions.disableBypassPermissionsMode` set to `disable` in any of them, in the feature's `.claude/settings.json` or `.claude/settings.local.json`, or in the base's `.claude/settings.local.json`, stop the open too, naming the file and the key, and so do `permissions.additionalDirectories` and an `Edit` allow rule with a path (not `*`, nor one starting with `!` or `./!`, which Claude Code leaves out) in the user's or managed settings, the feature's `.claude/settings.json` or `.claude/settings.local.json`, or the base's `.claude/settings.local.json`, which Claude Code makes folders the sandbox lets commands write. The hosts of `WebFetch(domain:...)` allow rules in the user's or managed settings, which Claude Code adds to the sandbox's hosts, are denied to the run's shell at each start (the `WebFetch` tool still reaches them). Hosts are compared as Claude Code compares them, in any case, at any port and with trailing dots dropped: a rule a `## Sandbox` host matches so is left out, and a rule whose host covers a `## Sandbox` host, or that names every host (`*`, at one port too), stops the open. The run's own settings keep its hooks on whatever the user's, project or local `disableAllHooks` says, and so turn the user's own hooks back on in the run too. `CLAUDE_CODE_SAFE_MODE` or `CLAUDE_CODE_SIMPLE` turned on in cs's environment or in a settings file's `env` block stops the open too, as Claude Code's safe and bare modes drop the run's hooks, and so do `--safe-mode` or `--bare` among `CLAUDE_CODE_BIN`'s words and `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` turned on, which forces Claude Code's permission mode to default. A skill's inline shell commands do not run, and the guard holds one to the Bash rules if they do; Write, Edit and NotebookEdit never land in a `.claude` folder in the session, and the run's shell cannot create `.claude/skills`, `.claude/hooks`, `.claude/commands` or `.claude/agents` in the worktree. The run starts in `bypassPermissions` with Claude Code's bypass warning skipped by its own settings file. The run's built-in tools are `Bash`, `Read`, `Write`, `Edit`, `NotebookEdit`, `Glob`, `Grep`, `Agent`, `Skill`, `ToolSearch`, the task tools, `TodoWrite`, `WebFetch` and `WebSearch`, and it has no `AskUserQuestion`, `Monitor`, `PowerShell` or MCP tool, a built-in plugin's included, and the guard holds a `Monitor` command to the same rules as a Bash one and denies a subagent with `isolation: "remote"`, which would run off this machine. Claude Code may still offer `EndConversation`, which its tool list does not filter and which needs nothing. The run has no Code Mode: Claude Code turns it off without a word, and the run calls the tools directly. The run's policy reaches its main agent only; the guard and the sandbox hold its subagents all the same, and a denial tells them why. Every start of a going run, a resume included, starts with a prompt that fits its queue instead of the session's `/color`, so the run works on with nobody there. The spawn refuses an encrypted session, a second run for the same base, a run folder left over for the name, and a `## Sandbox` folder that is, holds or lies inside the sessions root, the cs hooks folder or `~/.claude`, or that has a `..` component or a wildcard (`*`, `?` or `[`); the open that starts the run checks its seed's `## Sandbox` folders the same way before it writes anything. |
| `cs -conversations` | Shows the conversation chain. `cs <name> -conversations` targets another session. |
| `cs -tag add\|rm <tag>` | Edits README frontmatter tags. Use `-tag list` or `cs <name> -tag ...` to inspect or target another session. |
| `cs -archive <name>...`, `cs -unarchive <name>...` | Hides or restores sessions. Opening an archived session restores it. |
| `cs -live` | Lists local live sessions with actor, uptime, agent state, and status. |
| `cs -status "<text>"` | Sets advertised status. Bare `-status` reads it. `--clear` restores the `Objective` fallback. |
| `cs -usage [--all] [<name>]` | Reports session token usage over the 5-hour and weekly windows. |
| `cs -doctor` | Checks installation, session state, recovery, settings, and sources of model context. |
| `cs -vet-session <dir>` | Exits 0 if git tracks no `.cs/local` or `.cs/private` files. Otherwise names the files and how to untrack them. |
| `cs -encrypt <name>` | Moves a closed session's private files into a vault on macOS. Asks for a password at each open. |
| `cs -statusline enable\|disable` | Registers or removes the statusline and agent rows. Restart Claude Code after enabling. |
| `cs -statusline caps on\|off\|ask` | Records whether your font displays rounded capsule ends. |
| `cs -config list\|get\|set\|unset\|reset` | Lists every cs setting with its value, source and when a change applies, reads one, keeps or removes one in `~/.config/cs/config`, or removes every one after asking (`--yes` skips the question). `cs <name> -config ...` uses that session's own file. `list --porcelain` prints one tab-separated record per setting for tools. See [Settings file](configuration.md#settings-file). |
| `cs -detect-theme` | Reports terminal theme detection. |
| `cs -shell-init` | Prints a shell function that moves your shell into the folder of the session `cs <name>` opens, before Claude Code starts and after it exits. Load it with `eval "$(command cs -shell-init)"` in the startup file your shell reads; `cs -update` in a terminal offers to add that line and shows which file. |
| `cs -rm <name>...` | Confirms each removal and names user files, including untracked worktree files. |
| `cs -update [--check\|--force]` | Updates cs after SSH verification of `SHA256SUMS` and the installer's digest. `--check` checks without installing, and `--force` reinstalls the latest release with the same verification. |

Updates require `ssh-keygen -Y verify` and refuse missing signatures, missing
manifest entries, digest mismatches, and releases that drop revoked keys.
See [release verification](configuration.md#release-verification-and-notes).

A launch on a terminal that finds a newer release asks once, before the
session opens: `cs X.Y.Z is available (you have A.B.C). Update now? [y/N]`.
`y` runs `cs -update` and then starts the same launch again on the new cs; an
update that does not finish is a warning and the launch goes on. Any other key
records that version in `~/.cache/cs/update-declined`: the launch does not ask
about it again, and in the session the
[update mod](hooks.md#cs-update-not-a-hook-script--a-claude-code-mod) says in
one line that it is available and to run `cs -update`, instead of opening its
pane (`/cs-update` still opens the notes). The launch banner still names it. A
newer release is asked about afresh. Off a terminal nothing is asked.

## Sessions, locks, and safety

### Open and resume

- `cs <name>` creates or resumes a session. Names such as `cs homeassistant`, `cs router-config`, and `cs research-llms` work for home automation, network setup, and research.
- Before `cs <name>` creates a session from a terminal, it says `No session named <name>`, lists up to three existing sessions with close names under `closest existing sessions`, and asks `Create <name>?  [Y/n]`. A name is close when one edit separates it from a typed name under five characters, or at most two edits from a longer one, ignoring letter case. A name is also close when one name starts with the other and the shorter has three or more characters. The list includes archived sessions and leaves out feature sessions. `y`, `Y` or an empty line creates the session. On a launch that asked the update offer, the keys read `[y/n]` and an empty line is no answer: the question shows again, so the Enter you press after the one-key answer to the offer does not create the session. Any other answer, or the end of input, exits with `Session '<name>' was not created.` and creates nothing. The list, the question and that line go to stderr. A script, a pipe, and the tmux window that `cs -spawn` opens create the session without asking, and so does a name from the picker's New Session, which has asked already. A name `cs -spawn` staged a seed for is not asked about either, since the launch asks before it takes the seed. `--remote` leaves the seed staged and asks nothing about it, so cs asks about the name first. `cs <name> --remote` typed inside tmux asks before it opens the server's window, and a declined name opens no window. A feature name, `<base>@<task>`, is not asked about.
- On a volume that ignores letter case, `cs Alpha` opens the session `alpha` under its own name: the lock and the name claude gets say `alpha`.
- `cs <name>` refuses an adopted session whose project no longer exists. The error names the link and the missing project, and cs creates nothing under that name.
- `cs .` requires the exact root of a known session, adopted project, or feature worktree. It refuses subdirectories and unrelated directories with adoption guidance.
- cs resumes the [recorded conversation](session-layout.md#machine-local-files-cslocal-gitignored) with `claude --resume`, rather than `--continue`. Launches pass `--name` and a per-session `/color`, which a going unattended run's launch replaces with a prompt for its queue.
- `cs <name> --resume` and `cs . --resume` resume the recorded conversation without asking, at any context reading, or start fresh when the session has none recorded. A pending handoff stays pending, and with `-finish` the merge's `/finish` still runs. They refuse `--remote`. See [launch answers](#conversation-rotation-and-wrap).
- The duplicate-conversation guard recognizes identifiers after `--session-id`, `--resume`, `-r`, and `--parent-session-id`. A leftover shell child carrying the identifier does not block a launch. `--force` overrides that guard and the ordinary process lock.
- See [session commit rules](hooks.md#stop-noticessh-stop-async) for the initial commit and [autosave](hooks.md#autosave-commitssh-posttooluse-on-writeedit) for later crash recovery.
- See [session resolution](hooks.md#how-a-hook-finds-its-session-cs-resolvesh) for desktop and IDE hooks, their contribution without rebinding the launched conversation, and the plain-terminal `claude` exception.
- A newer conversation opened outside cs produces a launch warning with its identifier and `claude --resume <identifier>`.

### Liveness and removal

- A running lock process or a statusline heartbeat under 900 seconds old makes a session live. Presence is local, includes conversations opened outside cs, and uses no network presence service.
- Destructive guards use the process lock. A heartbeat alone does not block removal.
- From inside a session, `--force` cannot remove or archive another live session, except the base's own features. It also cannot target a base with a live feature unless run from that base.
- Force with user files requires `--delete-files`. For a feature, an ignored file the base holds byte for byte at the same path, such as an unchanged `.worktreeinclude` copy, is not a user file: `cs -rm` does not list it, and `--force` removes it without `--delete-files`. One inside a recreated build directory such as `node_modules` is still listed.
- Removing a base also removes its age pins in `~/.cs-secrets/sessions/<name>/`. Removing a feature or adopted link keeps them.
- [Remote-server protection](session-layout.md#machine-local-files-cslocal-gitignored) blocks opening and removal, including forced removal, until the server stops.
- See [encrypted-session safeguards](session-layout.md#encrypted-sessions) for mounted-vault removal refusal and finish/uninstall protection.
- Archived sessions stay out of normal listing and search. [The archive marker](session-layout.md#shared-files) carries that state through git.
- Named narrative rotation refuses another live session except a base's own features. `--force` does not bypass that guard.
- See [secrets commands and live-session write restrictions](secrets.md) for `cs my-project -secrets list`, backend selection, and the write guards that `--force` cannot bypass.

## Usage and health

### Token usage

| Reading | Meaning |
|---|---|
| Input and output | Sums tokens after deduplicating API requests, excluding cache reads. |
| Nested work | Includes subagent and workflow transcripts at every depth. |
| Model | Describes the parent conversation. |
| Named session | Adds per-conversation and lifetime totals. |
| Windows | Uses the [statusline's reset stamps](statusline.md#data-sources-and-performance) for reset boundaries. |

| `READS>350L` detail | Meaning |
|---|---|
| Count | Untargeted/all Read results over 350 lines. |
| Token estimate | Untargeted characters divided by four. |
| Targeted read | The Read call explicitly supplied an offset or limit. |
| Harness truncation | Does not make a read targeted. |
| Record shapes | Counts both file records and inline subagent results. |
| Shell reads | Does not count `cat` or `head`. |

### Agent state

- `busy`, `waiting`, and `idle` come from `~/.claude/sessions/`.
- cs trusts a state only while its process identifier and start time still match.
- Hosts before Claude Code 2.1.224, or the shell reader without jq, show no state.

### Health checks

| Doctor area | Checks |
|---|---|
| Installation | Secrets backend, hooks, and statusline registration. |
| Session | Shadow refs, memory writability, project tokens, and migration stamp. `/finish` leftovers it names but never deletes, once their pid is gone: a `.retire-<base>@<task>.<pid>` or `.landing-<base>@<task>.<pid>` directory at the sessions root and a `finish-progress.json` stopped before an outcome. |
| Claude Code | Settings counts and cs/cs-update runtime markers. |
| Settings files | How many settings this machine's and this session's files hold, each line they skip and why, and each value your environment hides from a file. |
| Authority | Context-injecting hooks and their opt-outs, and where each switch your environment or a settings file sets comes from. |
| Checkout picker | Rust/Cargo input timestamps and installed bytes against the checkout build, from any directory. Release downloads skip this build check. |

- Build the picker with `cd tui && cargo build --release`.
- Installation takes the newer of `tui/target/release/cs-tui` and `bin/cs-tui`.
- See [installation records](configuration.md#installation-updates-and-settings) for the picker's recorded origin.

## Adopt an existing project

| Command | Result |
|---|---|
| `cs -adopt my-project` | Adopts the current project without moving it, adds `.cs/`, and links it into the sessions root. |
| `cs -adopt my-project --yes` | Confirms reuse of orphaned `.cs/` records without asking. `-y` is an alias. |
| `cs -adopt --worktrees` | Registers this repository's `.claude/worktrees/*` with conversations as `<repo>.<worktree>`. |
| `cs -adopt --worktrees --dry-run` | Prints the plan without writing. |

- Adoption preserves an existing git index. Without git, it initializes branch `main`.
- See [session protocol and pending files](session-layout.md#shared-files) for gitignored `CLAUDE.local.md`, the untouched user `CLAUDE.md`, adoption's no-commit rule, and the pending `.cs/`, `.gitignore`, and `.gitattributes` changes.
- Before creating features, check the [recorded tracked/ignored mode](session-layout.md#machine-local-files-cslocal-gitignored), its commit prerequisite, and `.git/info/exclude` handling.
- Before writing, adoption refuses outward symlinks at `.gitignore`, `.gitattributes`, or `CLAUDE.local.md`. It also refuses [tracked control files](session-layout.md#machine-local-files-cslocal-gitignored).
- Orphaned `.cs/` records need confirmation. Without a terminal or `--yes`, adoption refuses them.
- Adoption offers the newest native conversation in the unchanged directory, or starts fresh when none exists.
- It seeds `Objective` from the first eligible prompt, skips slash commands and prompts under eight characters, and clips at 100 characters. Without a conversation it leaves the placeholder.
- Worktree adoption retains each conversation and `Objective`, hides cs files through local exclusions, commits nothing, and leaves tracked `CLAUDE.md` alone.
- It skips missing conversations, tracked `CLAUDE.local.md` or `.claude/settings.local.json`, non-worktrees, and repository layouts with `HEAD` before `.git`.
- Reruns finish partial adoptions, add new worktrees, and prune deleted links.

## Parallel worktrees

| Command | Result |
|---|---|
| `cs myproj@fix-auth` | Creates a feature on branch `cs/fix-auth`, from the base's current commit. An existing `cs/fix-auth` is reused from its own tip, and the launch says how far behind the base that is. A detached base is refused: the feature would have no branch to land on. |
| `cs myproj@perf` | Opens another independent feature. |
| `cs <base> -features [--porcelain]` | Lists each feature's branch, commits ahead and readiness: `ready`, `no commits`, `merged`, `retire staged`, `uncommitted changes`, `N files untracked`, `base session is live` or `worktree session is live`, `base has uncommitted changes`, or `base vault is locked`. `--porcelain` prints one tab-separated record per feature with the raw state key. |
| `cs <base> -finish <feature>` | Opens the base with `/finish <feature>`. Refuses a base session that does not exist and creates nothing. |
| `cs -rm myproj@fix-auth` | Abandons the feature. |

- A live base offers existing features, a new feature, a forced launch, the picker, or cancellation.
- Each feature has its own conversation, color, task list, and recovery refs, and shares the base's secrets.
- Claude Code is told the feature's name with a `+` for the `@` (`myproj+fix-auth`), since its SendMessage tool refuses an address with an `@`; that is the name ListAgents and the `/resume` picker show, and the one a peer session messages. Everywhere in cs, `CLAUDE_SESSION_NAME` and `cs -msg` included, the feature keeps its `@` name; the `+` form typed into cs is refused by name with the `@` form, and the session's context names both. A feature or its `--remote` server launched before this spelling still counts as running under its `@` name.
- The base needs a commit. See [tracked-mode prerequisites](session-layout.md#machine-local-files-cslocal-gitignored) before creating a feature.
- A dirty base asks before branching from its last commit, or refuses without a terminal.
- A `.worktreeinclude` in the base names ignored files, such as `.env` or a local config, for cs to copy into a new feature. It reads as a `.gitignore` does, as it does for the worktrees Claude Code makes itself. cs copies only files git ignores, leaves a file the feature already has, and names any file it did not copy. A `.worktreeinclude` git cannot read refuses the feature with git's error, before cs creates anything. When git can read it but says anything while it lists the files, as it does for each directory of the base it cannot read, cs still creates the feature, and the launch prints `git said this while it listed the files that <base>/.worktreeinclude names, so a file it names may not be copied:` above git's own words. It copies no link, and never `.claude/settings.local.json`: cs writes the feature's own, and `/finish` adds the permission rules granted there to the base's.
- With ignored `.cs/`, the feature inherits memory topics, `MEMORY.md`, plans, and summary, but not narratives, local state, or timeline.
- [`/feature <name>`](../skills/feature/SKILL.md) writes a brief and runs `cs -spawn <base>@<name> --brief <file>`. The feature reads `.cs/brief.md` first, while the base keeps working and receives the result by mail. The model may invoke it, and the spawn permission prompt remains.
- Only the user invokes [`/finish <feature>`](../skills/finish/SKILL.md).

### Integration and gates

- Finish captures the feature commit, merges in a detached temporary worktree, fast-forwards the base, and reports any GitHub pull request.
- Ordinary feature branches use a merge with `--no-ff`.
- Finish runs no gate unless requested with `--gate`.
- Where the feature committed lines to the base's `timeline.jsonl` or a `narrative.*.md` and the base holds lines of its own there uncommitted, the landing sets the base's lines aside in `<sessions root>/.landing-<base>@<task>.<pid>`, fast-forwards, and appends them after the feature's, still uncommitted. A landing that fails puts the files back as they were. One killed before it puts them back leaves the directory; `cs -doctor` names it once that pid is gone and says which lines to append by hand. Any other record both sides changed, and a log whose committed lines the base rewrote, still refuses by name.
- It reports `gate skipped` only for an already-merged pull request with passing recorded merge checks and no extra base commits.
- A clean gate checkout lacks ignored dependencies, environment files, and build output. A gate needing them must install them, for example `-- sh -c 'npm ci && npm test'`.
- See [merge policy](session-layout.md#merge-policy) for record fusion, the memory index a landing keeps, and `.cs/features/<task>/` outcomes.

### Retirement

- Finish can land work while the feature conversation runs. Retirement then waits for it to close: the retire entry writes `.cs/local/retire-staged/<task>` in the base (the captured commit and whether `--force` applied) and answers `staged <task> <sha>: ...`. When that conversation ends, its SessionEnd mails the base, and the base's Stop hook starts the entry detached (`--staged`, the stage standing in for the base's own ancestry), waits up to six seconds for it, and reports `retired` or the refusal in the turn that finds it ended. The entry re-reads the feature's lock under its openers' mutex right before the removal, so a conversation reopened meanwhile stages the retire again instead of losing its directory. `cs <base> -features` reads `retire staged` for it. No keystroke or signal closes the other session; the user does, when they are done there.
- Retirement commits nothing and refuses dirty or untracked work.
- Before removing the worktree, retirement moves its `.cs` to `<sessions root>/.retire-<base>@<task>.<pid>/cs`, and fuses the records into the base from there once the worktree is gone. A retire killed anywhere from making that directory to deleting it leaves it behind; `cs -doctor` names it once that pid is gone, and deletes nothing. An empty directory moved nothing, so beside its worktree it says to remove it and run `/finish` again, and with the worktree gone only to remove it; one holding `cs` beside a worktree says to move the records back and run `/finish` again; one holding `cs` with the worktree gone says to fuse by hand, run `git worktree prune` and delete the `cs/<task>` branch, since `/finish` cannot run again without the worktree; one holding `cs` beside a directory git no longer reads as a checkout, which a removal that failed part-way leaves, says to fuse by hand, delete it and the rest of that directory, prune and delete the branch. For a feature whose base tracks `.cs/` the directory holds a copy of the records the feature left uncommitted, marked by a file named `copy`. Beside a worktree that still holds each of them it says to delete the copy and run `/finish` again; beside one that does not, or whose records cs cannot copy again to compare, it says to fuse by hand what only the copy holds before deleting it. Both rows give the command that puts back the tracked files a removal killed part-way deleted (`git -C <worktree> ls-files -z --deleted | xargs -0 git -C <worktree> checkout --`), which the next `/finish` would refuse over. Beside a directory git no longer reads as a checkout, where no `/finish` can run, it says to fuse by hand what the copy or that directory's `.cs` holds and the base lacks, then to delete both, run `git worktree prune` and delete the branch. For a marked directory that holds no record it says to delete it with `rm -r`. Where a row names `git branch -d`, it says that a branch `/finish` retired with `--force` needs `-D`. The retire's own refusal after a failed removal gives the same steps for its own case, and names `-D` itself when it ran with `--force`; where the worktree still holds every record it deletes the copy, then gives the put-back command alone when the removal deleted tracked files, and says `nothing was fused or deleted` when it deleted none. With ignored `.cs/`, a removal that fails after git forgot the worktree leaves the records whole in `.retire-<base>@<task>.<pid>/cs`, and the refusal gives the steps of that row; one that deleted tracked files and left a checkout moves the records back and gives the put-back command. Every row and refusal that says to fuse by hand says what to leave out (`session.lock`, `session.mutex.lock`, `.narrative-reminder-cooldown`, every `.DS_Store`, everything under `local` but `session.log`, and the frontmatter that opens a narrative the base holds too), that the lines of `logs/session.log` and then of `local/session.log` go after the base's own `session.log`, and that the feature's `README.md` and `summary.md` go to `<base>/.cs/features/<task>/`, never into the base's own. A record line the feature had staged can reach the base twice when the removal deleted its file and you follow the steps: once by hand from the copy, once from the next `/finish`. The base loses none.
- Recreated build directories such as `node_modules`, `target`, and `.venv` go with the checkout.
- Other ignored files go to system trash, with each file or whole-directory count listed. An ignored file the base holds byte for byte at the same path, such as an unchanged `.worktreeinclude` copy, goes with the checkout instead and is not counted; a copy the feature changed goes to the trash.
- Retirement refuses if neither `trash` on macOS nor `gio trash` on Linux can preserve those files. Special files can also block retirement.

## Task queue and mail

| Action | Command |
|---|---|
| List pending and completed tasks | `cs -queue` or `cs -queue list` |
| Remove a pending task | `cs -queue rm <n>` |
| Empty the queue and stop draining | `cs -queue clear` |
| Add from outside a session | `cs <session> -queue add "..."` |
| Accept task mail from another session | `cs -queue accept <id>` |
| Start without the cs mod | `cs -queue start [subagents\|workflow]` |
| Show the run journal | `cs -queue log` |

- Adding from another session sends task mail requiring acceptance.
- `cs -queue start` while the queue drains in a running session exits 1 and changes nothing; the next turn end hands out the next task by itself. `cs -queue clear` stops the run and removes the queued tasks with it. A drain left behind by a crashed or closed session re-arms.
- See [queue controls](hooks.md#cs-not-a-hook-script--a-claude-code-mod) for mid-turn `/queue`, Start/Not yet/Compact, and conversation/subagent/workflow execution. Choosing workflows authorizes that tool.
- Bare `/cs` opens the settings pane; see [the panel mod](hooks.md#cs-panel-not-a-hook-script--a-claude-code-mod). `/cs next|prev|first|last|<n>` scrolls the transcript along the band's rail of prompts (one tick per prompt the person sent), mid-turn too; see [the rail](hooks.md#cs-not-a-hook-script--a-claude-code-mod).
- See [queue drain and breakers](hooks.md#stop-blockssh-stop-filechanged-cwdchanged) for listed-order turn boundaries, native-task mirroring, the default five-failure/85%-context/85%-quota limits, rearming, and the return digest.
- Mail uses `--kind notify|task|text|result`. Task mail enters the queue only after acceptance.
- Bodies are at most 65,536 bytes. A lone `-` reads stdin.
- Unread bodies repeat in prompt context until read, at most five and truncated. This is same-machine mail without authenticated sender attribution.
- Each message has a thread and a sender copy. Replies infer the peer and reject a conflicting named target. Thread views order by reply relationships rather than timestamps.
- See [message files and spawn staging](session-layout.md) for atomic delivery, the spawned-window-only seed exception, and confirmation on other opens within an hour.
- See [completion notifications](hooks.md#stop-blockssh-stop-filechanged-cwdchanged) for mail after a spawned session's queue drains, and [mail wake settings](configuration.md) for wake limits.

## Unattended runs

An unattended run is a feature session that works a brief to a verified done with nobody at the keyboard. The `cs -spawn` row of the [command reference](#command-reference) lists what `--unattended` checks and the rails the run starts behind; [session layout](session-layout.md) describes the run's folder.

- Only the user invokes [`/unattended <goal>`](../skills/unattended/SKILL.md). It drafts the brief with you, then asks one round of questions: whether the run takes the brief and its name, the goal's delivery mode among it, which of this session's pending tasks the run takes after its goal, each with the mode the skill proposes for it (another one goes in Other), which `## Allowed commands` patterns the run's guard may approve, and which `## Sandbox` hosts the run's shell may reach and folders it may write. Then it runs `cs -spawn <base>@<task> --brief <file> --unattended`. Claude Code shows a permission prompt on that command only where no allow rule in its settings matches it. The answer to the first question is the consent to the run. A refusal about the brief's own text, such as a missing section or an item cs refuses, sends the skill back to fix the brief and spawn again, with one more question only when the fix changes an answer. The skill prints any other refusal and stops. After the spawn it compares the counts cs prints (`N base task(s), N allowed command pattern(s), N sandbox host(s) and N sandbox folder(s); delivery: the goal as <mode>, and the tasks as N branch, N analysis and N options`) with the brief you confirmed, and when one differs it stops and keeps the brief file. That round is the only ask for a clear goal; a goal too thin to write `## Done when` from gets one question first. The skill offers a name already used only when a refused start left it: the session and its `cs/<task>` branch, a seed set aside under the name (`.spawn/<base>@<task>.seed.stale` or `<base>@<task>+<n>.seed.stale`), no run folder, no staged seed, and a session that is not open and holds no work of its own: its `HEAD` on `cs/<task>` with no commit the base lacks, no change or untracked file outside its `.cs/` files, no stash on `cs/<task>`, and no conversation of its own, which the run would resume. The run then forks from that session's `HEAD`. A seed staged under the name stops the skill before its questions, since `cs -spawn` refuses the name while the seed waits, and every name of the base when the seed starts an unattended run. The skill drafts the brief in a file of its own, `.cs/local/unattended-brief.XXXXXX` in the session it runs in, and removes it once the spawn's counts match, or when it stops on a refusal, a "do not spawn" or a denied prompt on `cs -spawn`.
- Besides `cs -spawn`, Claude Code can ask before the skill's other commands in the base: the name check and the check of a session a refused start left, `mktemp`, the Write and the `rm -f` of the brief file, and, once the run ends, each `cs -msg` and the read of `facts.md`. The walk-away starts at the spawn.
- `cs -spawn` returns once the run's window opens. Before claude starts, the open in that window checks the seed's brief again and checks Claude Code's settings for the first time. Nobody watches that window, and it closes when the open refuses, so cs mails the refusal to the session that spawned the run, as one line: `unattended run <base>@<task> did not start, and its window has closed:` and the refusal, which names what to fix, then what the refusal left and how to start the run again. The refusal is cs's message without the `Error: ` cs prints before it, and without the advice to reopen or the `(seed kept; ...)` cs gives an open by hand, as the window keeps no seed for a reopen. The mail is where the refusal stays readable; it asks nothing of the task list. With no spawner, or a mail cs cannot send, the refusal shows only in the window, gone when it closes, so cs keeps the seed staged and the next open shows the refusal again. An open by hand shows its refusal where it runs and mails nobody.
- A refusal once the open has recorded the run as running, which is where cs checks Claude Code's settings, parks the run: its `state` reads `parked`, cs takes back the items the open queued for it, its queue goes idle, and `cs -queue log` shows the end with the refusal as its reason. An open that stops there with no refusal, its window killed or an error that names nothing, parks the run the same way, and the mail gives `the open stopped before claude started` in place of the refusal. When cs cannot write `parked` into `state`, the run still reads `running` and its items stay queued, so the base cannot spawn; the mail and the window say so, and `cs -rm <base>@<task>` clears it. Once parked, the base can spawn its next run, and a reopen of `<base>@<task>` opens the session without starting the run. The session, its worktree, its `cs/<task>` branch and its run folder stay, and the run's brief is `brief.md` in the run folder. `cs -rm <base>@<task>` deletes the run folder, so copy the brief out first to spawn the run again. It asks two questions: whether to remove the worktree session, which takes the run folder with it, then whether to delete the branch. With all four gone you can spawn the name again. The refusal mail says so after the refusal, and an open by hand prints it under the refusal. This park writes no `facts.md`, asks for no `report.md` and sends no end mail; the refusal mail is the only one.
- A refusal earlier in the spawn's window, once the open has read the seed, sets the seed aside as `.spawn/<base>@<task>.seed.stale` under the sessions root, as `n` at the seed's question does, so the base can spawn its next run. When an earlier seed holds that name, the seed goes to `<base>@<task>+<n>.seed.stale` instead, which the mail names and `cs -rm` leaves. That covers the seed's brief items, a seed with no brief, the guard or policy not deployed, and a run file, task or state the open cannot write; an open that stops while it queues the run's items takes back the ones it queued. cs sets the seed aside only once the mail to the spawner has gone out: with no spawner, or a mailbox cs cannot write, the seed stays staged, as at an open by hand, and the next open shows the refusal again. The mail says the brief is the text after the `--- cs-spawn-brief ---` line of that file, which `cs -rm <base>@<task>` deletes, and what the open leaves: the session and its worktree, which a spawn of the same name takes again, and the run folder when the open had made it, which that spawn refuses until `rm -rf` removes it. An open by hand keeps the seed staged instead, and its refusal ends `(seed kept; ...)`: fix what it names and open again.
- Some failures mail nobody, as they come before the open reads the seed and its spawner: git cannot make the feature's worktree, the session is already open or locked, or cs cannot read the seed. A seed that names a spawner that is no session name stays staged too, as cs has nobody to mail. `cs -spawn` itself can fail once it has staged the seed, with `tmux new-window failed`, which it prints as it exits non-zero. Each leaves the seed staged at `.spawn/<base>@<task>.seed` under the sessions root, and the next `cs -spawn --unattended` from the base refuses: under another name with `already has an unattended run going`, under the same name with `A pending spawn for <base>@<task> exists`. Open the session in a terminal (`cs <base>@<task>`): it shows the seed and asks, `y` takes it and starts the run there, and `n` sets it aside as `<base>@<task>.seed.stale`. Removing the seed file clears it too.
- A run that has ended, `done` or `parked`, does not block the next `cs -spawn --unattended` from the same base; only a run that is running or verifying, or one staged and not opened yet, does. The spawn refuses the same name while its run folder remains.
- Each `## Tasks` item reads `- <id>: <subject>`, with the id of the task in the task list of the session that runs `/unattended`.
- `## Delivery` gives the goal and each `## Tasks` id one delivery mode, one item each: `- goal: <mode>`, `- <id>: <mode>`, the id being the text before the task's first colon, or the whole item, blanks around it dropped. `branch` commits the work to the run's branch, each commit with the trailer `Task: <id>` (`Task: goal` for the goal). `analysis` writes what the run found and recommends to `.cs/local/unattended/notes/deliver/<id>.md` and changes no code. `options` lays out two to four alternatives in that file as Markdown, or in `deliver/<id>.html` as HTML that loads nothing from the network, recommends one and applies none; nothing hosts the page. No mode merges, pushes or opens a pull request: the branch lands, whole, when you run `/finish <task>`. The run hands out each item with how to deliver it. `cs -spawn --unattended`, and the open that takes the seed, refuse a `## Delivery` with no item, an item that is not `<id>: <mode>`, another mode, an id no `## Tasks` item holds, an id given twice, the goal or a task given none, a `## Tasks` id of `goal` or an empty one, a `/` in the id of an `analysis` or `options` task, a goal that names as its own a task no `## Tasks` item holds, and the task the goal is (the skill's "Task <id> under the Tasks section is this goal", read across line breaks) given a mode other than the goal's, naming what is wrong; a refusal that names a task's id says how to rewrite its `## Tasks` line. The run delivers the task the goal is as the goal: its commits carry `Task: goal` and its page is the goal's.
- The run records each judgment call it makes on its own in `.cs/local/unattended/notes/decisions.md`, one `## D<n>` entry each with where the run made it, and the commit that carries one out has the trailer `Decision: D<n>`.
- The `## Done when` commands run from the worktree, outside the sandbox, with this machine's network and credentials, on code the run may change. Each runs for 30 minutes unless a `timeout` or `gtimeout` at its start gives it its own time. `facts.md` lists each ref of the base repository the run's shell may not write that moved or went while the checks ran, with the git command that puts it back, which cs leaves to you. Only a move of the base checkout's `HEAD`, or of the branch it has out, parks the run; `facts.md` only lists a sibling session's branch, which its own session may have moved.
- The run's shell writes no ref of the base repository but its `cs/<task>` branch, the one its first start records in `run/branch` in the run folder, and branch names that do not exist yet, and nothing else of the base's git folder the run does not need. Each start builds the run's `sandbox.filesystem.denyWrite` from git's own layout of that folder (`gitrepository-layout(5)` for git 2.54 and the names git reads there; the design spec's table gives each entry, denied or needed and why): every top-level name but `objects`, `refs`, `logs`, `worktrees`, `packed-refs.lock` and `lfs` (git-lfs writes an LFS-tracked file's object and temporary files there), so the base checkout's `HEAD`, index, reflog, pseudo-refs (`MERGE_HEAD`, `ORIG_HEAD`, `FETCH_HEAD` and the rest), `sequencer/`, `rebase-merge/` and `rebase-apply/`, `packed-refs`, `config`, `config.worktree`, `hooks/`, `info/` (its grafts rewrite history), `rr-cache/` (git rerere applies what it records there to the base's next merge), `shallow` and every name git has not made yet; every ref namespace but `heads` (tags, notes, replace, remotes, git stash's ref and any other) with its reflogs; every branch but the run's; `objects/info` (alternates, commit-graph) and the multi-pack index; `modules/`, the git folders of the base checkout's submodules, whole, nested ones and their objects included; and the folder under `worktrees/` of each other worktree that exists at the start. The run's own merge, rebase and fetch state and its own submodules live in its worktree's folder and stay writable. A worktree made after a start stays writable until the next start lists it, as Claude Code makes one for a subagent started with isolation "worktree", which commits there from the run's sandbox. A shallow base keeps `shallow` and `shallow.lock` writable, as a deepening fetch (`--deepen`, `--unshallow`), prune and repack rewrite them, and `packed-refs.lock` stays writable, as git takes it for the run's own commits. The objects stay writable too, as the run's commits write them: git does not check an object against its name when it reads it, so a run that replaces an object file, or an LFS object under `lfs/`, changes what the base shows, which `git fsck` reports for an object and no deny list can stop. The first start also records the git folder of the run's worktree and its repository's, from `git rev-parse`, in `run/gitdir` and `run/common`; every start builds the list from those records, and stops the open, naming both, when the worktree's `.git` or its `commondir` names another folder, and when a level of either record leads through a link; every Stop of the run parks it then, and when the `commondir` in the worktree's git folder names another folder. The Stop hook and the check script read the refs in the folder `run/common` records, and the Stop hook and the autosave run git in the worktree on the recorded folders, never through its `.git` file. This guard is partial: the design spec names what it leaves for a redesign, among them replaced objects, entries a Linux start cannot list, branches whose names shadow the base's (`origin/master`, `v1.0`, a branch file holding `ref: refs/heads/master`), a folder the run makes under `worktrees/` that locks a base branch, and the session-start, session-end and scope hooks, which still run git through the worktree's `.git` file. A `commondir` in that folder has git read another folder's refs and objects in its place, the base checkout's included: a start over a base whose git folder holds one stops the open, naming it, and every Stop of the run parks it then, as a Linux start cannot deny the name while it does not exist. On macOS globs deny the names a folder does not hold yet, Claude Code turning them into sandbox rules; a name that parts from one the run needs at a character outside ASCII stays writable, a ref namespace included. On Linux the list holds only the paths that exist, since Claude Code's Linux sandbox mounts a placeholder at a missing one (read from its code, not measured), which could leave an empty ref or lock file in the base, so there an entry the list would deny stays writable while it does not exist at a start: a branch only `packed-refs` holds, a namespace no ref has made, git stash's ref, a `packed-refs`, `rr-cache/` or `shallow` the base does not have. Measured under `sandbox-exec` with the list a macOS start writes (git 2.54, macOS 27): the run's own commits, merges, rebases, cherry-picks, resets, new branches, new worktrees, `git log --remerge-diff`, `git submodule update --init --recursive` for submodules the base checkout initialised and commits in them work; `git fetch` exits 255 at the remote-tracking refs but writes `FETCH_HEAD`, which `git merge FETCH_HEAD` takes; `git checkout -b`, `git switch -c` and `git branch` from a remote-tracking ref exit 1 with the branch made and the run's branch still out, and `git worktree add -b` from one exits 255 with the branch made and no folder, all at the upstream's config write (`--no-track` avoids it); `git branch -u` and `--track` exit 1 and set no upstream; `git branch -m` fails at the reflog and renames nothing; `git branch -D` of a branch the run made deletes it and exits 0 but warns that it could not update the config; `git gc` and `git pack-refs` exit 128, `git maintenance run` exits 1, and `git repack` exits 0 but prints errors for `info/refs` and `objects/info/packs`; `git stash` fails; `git submodule update --init` fails ("Failed to register url") for a submodule the base checkout never initialised; `git fetch --depth` fails in a base that is not shallow; and with `rerere.enabled` a merge that conflicts exits 128 in a base with no `rr-cache/` (`git -c rerere.enabled=false merge` works) and records nothing in one that has it, though git prints "Recorded resolution". With the list a Linux start writes, under the same emulation: a branch from a remote-tracking ref, `git branch -u` and `--track` exit 0 with config errors and set no upstream, `git checkout -b` leaving the new branch out and `git worktree add -b` making its folder; `git branch -m` renames the branch, then exits 128 at the config write; `git pack-refs` exits 0 with errors and writes a `packed-refs` the base did not have; `git stash` works while the base has no stash; `git fetch --depth` makes the base shallow; and rerere records into an `rr-cache/` it makes. In a live run `git submodule update --init --recursive` also stops at a submodule that holds a `.gitmodules`, which Claude Code's sandbox write-protects (Claude Code's sandbox write-protects the config too, read from its 2.1.337 code). A start that cannot list the base's refs stops the open, naming the repository, and so does a start over a base that keeps its refs in reftable, which has no ref files to deny, over a base whose git folder lies at a path holding `[`, `]`, `*` or `?`, which Claude Code would read in the deny list as a pattern, over a base where an entry the list names one by one holds one of them (a submodule's or a worktree's folder, a branch holding `]`), naming it, or one whose run folder has no `branch`, `gitdir` or `common`. A run started by an earlier cs has none of them: its next start stops the open naming the file, its next Stop parks it without `gitdir` or `common`, and every `## Done when` round parks it without `branch`, a command item or not. Write the branch's ref into `.unattended/<name>/branch` at the sessions root (`refs/heads/cs/<task>`, or the branch the worktree has out), and the path `git rev-parse --absolute-git-dir` and `git rev-parse --path-format=absolute --git-common-dir` print in the worktree into `gitdir` and `common` beside it, then reopen the session.
- The run hands out its goal, then each task it took, and an item ends when its turn ends on the line `cs-task-done`, committed or not; the run holds out for a committed tree only when it verifies. With its queue empty the run verifies: a clean tree at `HEAD`, the `## Done when` commands, and a verifier subagent's verdict on the statements. A failed round queues its gaps. A third failed round parks the run, and so do the breakers on stalls, context and the five-hour window.
- At its end, `done` or `parked`, the run writes `facts.md` to `.unattended/<base>@<task>/` at the sessions root, asks the run's model for `.cs/local/unattended/notes/report.md`, and mails the session that spawned it. `facts.md` gives the goal and each base task with its delivery mode, its commits by their `Task` trailer matched as text and, for `analysis` and `options`, whether its page is there; how many commits carry no `Task` trailer, and how many carry one that names no item of the run; and how many entries `decisions.md` holds, each a heading of two or more `#` and `D<n>` outside a fence that closes, or that it holds text with no such heading, which you then read. `report.md` has four sections: each item's delivery, the open decisions with where the run made each, the parked items with what unblocks each, and what remains. Both sit in the run's worktree, which `/finish` removes, so read them, and the pages under `notes/deliver/`, before you run it. The mail gives the outcome and both paths, or says cs could not write `facts.md`. When the run took tasks, a done end's mail asks that session's conversation to reconcile its task list: mark completed each task `facts.md` lists as `done` under `## Base tasks`, and leave the others pending. A task the run finished as `options` is the exception: the mail asks that conversation to leave it pending with a note naming its page, `notes/deliver/<id>.md` (or `.html`), and to mark it completed only once the user picks one of its options. `/finish` removes that page with the worktree, as it removes the rest of `notes/`. At a parked end `facts.md` lists such a task as `done, not verified`, and the mail asks that conversation to leave every task the run took pending until a person checks the run. A mail whose `facts.md` cs could not write asks the same. That conversation acts on the mail, and reading it there can raise a permission prompt, so the reconcile waits for a person where one shows; cs does not edit its task list.
- When the run's Stops keep getting cut off at Claude Code's time limit, or cannot write a file the run keeps, cs gives the run up where it stands and mails the spawner that it stopped, with nothing about its tasks, as the run has not ended. A later Stop that ends as it chose takes the run up again, and its end sends the end mail as well.
- The run's work stays on its `cs/<task>` branch until `/finish <task>` lands it.

## Conversation rotation and wrap

- Invoke `/rotate`, then `/clear` to continue from the handoff.
- See [rotation controls](hooks.md#cs-not-a-hook-script--a-claude-code-mod) for automatic wake, context thresholds, Ctrl+X actions, wrap confirmation, and the forced-rotation countdown.

| Launch answer | Result |
|---|---|
| `y` | Resumes the recorded conversation. |
| Enter | Resumes the recorded conversation. At critical context, starts fresh, from the handoff when the recorded conversation wrote it and `-finish` armed no merge. With no recorded conversation, starts fresh. |
| `r` | Starts from the handoff. |
| `n` | Starts fresh. |
| `d` | Discards the handoff, then resumes. With no recorded conversation, discards the handoff, then starts fresh. |
| Escape | Cancels the launch and leaves the marker untouched. An arrow key sends Escape first, so it cancels too. |

For launchers that cannot press a key, `cs <name> --resume` answers `y` without asking.

- Every answer that does not start from the handoff, Escape aside, disarms an armed marker with a notice. Resume and fresh leave the handoff pending, and `d` retires it. Starting from the handoff, with `r` or, at critical context, with Enter or any key the table does not list, arms the marker, so the fresh conversation's SessionStart consumes the handoff.
- The launch card shows the last context reading the statusline recorded in the session, when it recorded one and the conversation to resume has replied. A conversation left before its first reply has a transcript with no reply in it, and the reading beside it belongs to its predecessor, so the card shows no figure for it and the prompt keeps its resume default. The figure is bold red from `CS_STATUSLINE_CTX_WARN` (default 40) and white on red from `CS_STATUSLINE_CTX_CRIT` (default 60), both in the status line's crit red.
- From `CS_STATUSLINE_CTX_WARN` up to critical context, a bold red line above the resume prompt gives the reading and says that `n` starts a fresh conversation. The prompt still defaults to resuming: the plain prompt reads `[Y/n]`, Enter resumes, and the handoff menu marks `y` as the default.
- Context is critical at or above `CS_STATUSLINE_CTX_CRIT`. There the resume prompt defaults to a fresh conversation, and a bold red line above it gives the reading and says that `y` resumes. The plain prompt reads `[y/N]`. When the recorded conversation wrote the pending handoff, the menu marks `r` as the default, so the fresh conversation picks up the handoff, and `n` still leaves the handoff for later. Any other pending handoff, one from another checkout or from an earlier conversation, waits, and the menu marks `n` as the default. Every handoff waits the same way when `cs <session> -finish <feature>` armed a merge, and `n` keeps the merge. Enter and any key the table does not list take the default. A spawned launch still resumes.
- Cross-checkout handoffs carry a label and remain usable. Choosing one consumes it under the successor's identifier.
- Names must contain only letters, digits, `._@-`, and at most 160 characters. cs skips invalid names with a notice.
- A valid armed marker wins. Otherwise, the last unconsumed basename in lexical order wins.
- The rotate skill supersedes its own earlier pending handoffs.
- See [handoff records](session-layout.md#shared-files) for lineage, encrypted storage, and pruning after 30 days while retaining the newest ten. The [SessionStart hook](hooks.md#session-startsh-sessionstart) documents clean/tracked pruning safeguards and marker survival across compaction or a context-limit fork.
- Handoffs redact credentials, identifying data, and sensitive personal detail. They put blockers first, reference committed work by path, and keep the user's words while condensing agent reasoning.
- `cs -conversations` folds starts with resume counts and marks the current conversation. [Rotation events](session-layout.md#shared-files) name old/new identifiers and a reason, `handoff`, `declined-resume`, `resume-failed`, or `rebind`.
- `/wrap` lists where the session struggled and files one task per fix without applying any, saves durable memory, sweeps findings into the narrative, writes the summary, rotates the narrative, and archives completed tasks with consent. It commits nothing.
- The wrap pass moves pointers for finished subjects or enforced rules to the memory archive before rewording. It keeps entries while adding tasks for checks that could enforce them.
- `/checkpoint <label>` saves a snapshot mid-session.
- See [memory checks](hooks.md#memory-index-guardsh-not-a-hook--run-by-wraps-memory-pass), [summary and task archives](session-layout.md#shared-files), and [narrative budgets](configuration.md).

## Remote control

| Command | Purpose |
|---|---|
| `cs <name> --remote [--permission-mode <mode>]` | Serves the session through `claude remote-control --name <name>` for the Claude app or claude.ai/code. |

- Requires Claude Code 2.1.299+ and a full login. cs clears `ANTHROPIC_API_KEY`.
- App and web children use the session's hooks, memory, tasks, and secrets.
- cs checks that the first word of `CLAUDE_CODE_BIN` identifies Claude Code.
- Explicit permission mode wins. Otherwise, cs carries the configured mode, maps `--dangerously-skip-permissions` to `bypassPermissions`, or uses `default`.
- cs drops `--allow-dangerously-skip-permissions` with a notice. It refuses other options and wrappers such as `op run -- claude` by name.
- Inside tmux, the server gets `remote:<name>` in the cs tmux session and preserves the invoking root and Claude command. Otherwise it uses the current terminal.
- First-run trust questions require a terminal. `--spawn=same-dir` keeps child sessions in this directory. An encrypted session has its own config trust prompt.
- The first child leads, simultaneous children remain guests, and a later child becomes lead after the lead exits.
- Children keep the remote window or `cs: <name> (remote)` tab title. A staged spawn seed waits for the next ordinary open.
- Stop with Ctrl+C or close the window. A forced kill can leave a child running. Restart can reattach the old cloud session with its old title.
- See [remote state](session-layout.md#machine-local-files-cslocal-gitignored) for live listings, doctor reporting and stale-marker cleanup, and protection against opening or removing a served session.

## Shell completion

1. For Bash, add this to `~/.bashrc`:

   ```bash
   [[ -f ~/.bash_completion.d/cs.bash ]] && source ~/.bash_completion.d/cs.bash
   ```

2. For Zsh, add this before `compinit` in `~/.zshrc`:

   ```bash
   fpath=(~/.zsh/completions $fpath)
   autoload -Uz compinit && compinit
   ```

3. Restart the shell or source its configuration.

| Input | Completion |
|---|---|
| `cs <TAB>` | Sessions and global flags. |
| `cs home<TAB>` | A matching session name. |
| `cs -<TAB>` | Global flags. |
| `cs session -secrets <TAB>` | Secrets actions. |

Names come from cs and include adopted symlink sessions, matching `cs -list`.
