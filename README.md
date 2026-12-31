<img src="https://raw.githubusercontent.com/hex/claude-sessions/main/assets/banner.svg" width="100%" alt="cs: a session manager for Claude Code">

cs creates persistent workspaces for [Claude Code](https://github.com/anthropics/claude-code), with session notes, conversation resume, and local git history.

[![Test](https://github.com/hex/claude-sessions/actions/workflows/test.yml/badge.svg)](https://github.com/hex/claude-sessions/actions/workflows/test.yml)

## Install

Requires macOS or Linux, Bash 3.2+, git, jq, perl, Claude Code (or Codex, for sessions you open only with `cs <name> --codex`), and a UTF-8 locale.
Session history needs ripgrep (`rg`), which macOS does not ship; everything else works without it.
Remote control needs Claude Code 2.1.299+.
Non-UTF-8 locales such as `ja_JP.eucJP`, `ko_KR.eucKR`, and `zh_CN.eucCN` cause syntax errors in cs and two of its hooks.

```bash
curl -fsSL https://github.com/hex/claude-sessions/releases/latest/download/install.sh | bash
```

From a checkout:

```bash
git clone https://github.com/hex/claude-sessions.git
cd claude-sessions
./install.sh
```

Review [install.sh](install.sh) before running it. The piped command always installs the release, even inside a checkout. It and `cs -update` fetch the release's source archive in one download and check every file against the digests the installer carries; with no `tar`, or when the archive cannot be downloaded or unpacked, they fetch the files one by one ([release verification](docs/configuration.md#release-verification-and-notes)).
The installer puts the commands in `~/.local/bin/`, registers hooks, and installs skills, mods, and Bash and Zsh completions.
When `rg` is not on `PATH`, the installer and `cs -update` explain what session history uses it for and, on a terminal, offer to install it with Homebrew or the Linux package manager they find, naming the command and where `rg` goes; they record a no in `~/.config/cs/ripgrep-declined` and do not ask again ([ripgrep for session history](docs/configuration.md#ripgrep-for-session-history)).
When `~/.claude/settings.json` names no spinner tips file, the installer names cs's there as `spinnerTipsOverride.tipsFile` ([spinner tip](docs/configuration.md#spinner-tip)).
Updates and prebuilt picker downloads require `ssh-keygen` with `-Y verify` support to check the [signed release manifest](docs/configuration.md#release-verification-and-notes).

## Usage

```bash
cs debug-api
```

One command, from any terminal: `cs <name>` creates the session the first time and resumes it every time after. It needs no project or git repository first. Before it creates a session from a name typed at a terminal, cs lists up to three existing sessions with close names and asks, so a mistyped name does not become a new session.

cs cannot move the shell you type it in, so a pane or tab your terminal opens from that shell starts in the shell's folder, not the session's. One line in your shell's startup file makes `cs <name>` move the shell into the session's folder. On a terminal the installer offers to add it: it shows the two lines it adds and the file, and records a no in `~/.config/cs/shell-init-declined` so it does not ask again. For zsh the file is `~/.zshrc`, or `.zshrc` in `$ZDOTDIR` when set. For bash the file is `~/.bashrc`, except on macOS, where terminals start login shells: there it goes in the login file bash reads, such as `~/.bash_profile`, unless that file sources `~/.bashrc`. With no terminal, or before `cs` is on your `PATH`, the installer prints the line instead. To add it yourself:

```bash
eval "$(command cs -shell-init)"
```

The function it loads moves the shell before Claude Code starts and again after it exits, which reaches a session that run created. While that first run is still going the shell stays in its old folder, and a pane opened then starts there. A session you choose in the bare `cs` picker moves it the same way. It moves when the arguments name an existing session to open in that terminal, so an open you cancel or cs refuses after that point (the menu of a session already open, `-finish` of a feature that does not exist) still moves it. It does not move for a verb such as `cs <name> -secrets`, for `--remote`, for a group that opens in a tmux window (`--panes`, or `CS_GROUP_PANES=all` without `--no-panes`), for a name cs refuses, or while `CS_SESSIONS_ROOT` is a relative path. The move is a `cd`, so zsh's `chpwd` hooks run before Claude Code starts. A feature you open from that menu leaves the shell in the base session's folder. `cs -uninstall` leaves the line in place and names the file that still has it.

## First run in 60 seconds

1. Run `cs debug-api` and answer `y` when cs asks to create it. cs creates a workspace and opens Claude Code.
2. Describe your task. cs records the first substantive prompt in the session's `Objective` section and keeps notes under `.cs/`.
3. Exit Claude Code. Run `cs debug-api` again and accept the prompt to resume the recorded conversation.

When you forget a name, a bare `cs` opens a picker of your sessions, and `cs .` reopens the one whose root you are in.

![Session creation banner, picker with demo focused, and picker with demo marked](https://raw.githubusercontent.com/hex/claude-sessions/main/assets/first-run.svg)

![cs statusline cycling through quiet, context warning, critical context, queued tasks and unread mail, and quota reset countdowns](https://raw.githubusercontent.com/hex/claude-sessions/main/assets/statusline.svg)

The [statusline guide](docs/statusline.md) covers the quiet default layout, the band and the capsules, colors, thresholds, font setup, and agent rows.

## Features

| Feature | What it does | Details |
|---|---|---|
| Session records | Keeps objectives, per-actor narratives, memory, plans, checkpoints, and a timeline in `.cs/`. | [Session layout](docs/session-layout.md) |
| Other sessions | The list shows up to 20 of the most recent sessions with a goal. When a request closely matches a listed goal, Claude asks whether to work here, send it there or show how to open it. When a session learns a fact that a listed session needs, Claude sends it there and says so. Set `CS_OTHER_SESSIONS_DISABLE=1` to turn both off. | [Session start](docs/hooks.md#session-startsh-sessionstart) |
| Crash recovery | Saves edits to shadow git refs without adding normal branch commits. | [Autosave hook](docs/hooks.md#autosave-commitssh-posttooluse-on-writeedit) |
| Conversation rotation | Hands work to a fresh conversation through `/rotate` and `/clear`. At the rotate mark (40% without a matching reading), a `rotate` key and a `wrap` key show beside the permission notice under the prompt, or on the band above it where that row has no room. `CS_ROTATE_DISABLE=1` hides them except for an armed handoff. | [Rotation and queue hooks](docs/hooks.md#stop-blockssh-stop-filechanged-cwdchanged) |
| Existing projects | `cs -adopt <name>` registers your project without moving it. In a [repository subfolder](docs/commands.md#adopting-a-repository-subfolder), it keeps session files out of Git through the parent repository's `info/exclude`. | [Adoption](docs/commands.md#adopt-an-existing-project) |
| Parallel worktrees | `cs <base>@<feature>` gives each feature its own checkout and session records, and copies the ignored files a `.worktreeinclude` names into it. A whole ignored directory it names, such as an editor's import cache, arrives as one clone that takes no space where the volume clones, and at a new feature of a base without the file cs offers to add each such directory of 100 MB or more. | [Worktrees](docs/commands.md#parallel-worktrees) |
| Remote control | `cs <name> --remote` serves a session for the Claude app or web. | [Remote control](docs/commands.md#remote-control) |
| Resume launch | `cs <name> --resume` resumes without asking, or starts fresh with no recorded conversation. | [Launch answers](docs/commands.md#conversation-rotation-and-wrap) |
| Codex | `cs <name> --codex` opens a session with Codex, with the same notes and secrets, and can resume its Codex conversation next time. Claude Code and Codex can have one session open together. Claude hands Codex work with `cs -msg --codex`, and cs keeps each off the other's uncommitted files. | [Codex](docs/commands.md#codex) |
| Task queue | Runs confirmed tasks at turn boundaries, with failure, context, and quota breakers. At the forced mark (80% without a matching reading), or where the context breaker would stop it, a run goes on in a fresh conversation through `/rotate` and `/clear` instead of stopping. | [Queue behavior](docs/hooks.md#stop-blockssh-stop-filechanged-cwdchanged) |
| Unattended runs | `/unattended <goal>` drafts a brief with you and asks its questions once, before you leave. A feature session then works the goal and the tasks you picked in a sandbox, without asking anything, until its checks pass or a breaker parks it. The run delivers each item the way you chose: commits on the run's branch, a written analysis, or a page of options for a choice left to you. Either way cs mails you the outcome, and the report lists the judgment calls the run made on its own. | [Unattended runs](docs/commands.md#unattended-runs) |
| Groups and jobs | A group session reads its members' folders and hands each a job: `/job` writes the brief and sends it by spawn or by task mail, and the member commits only the job's paths. One job writes in a checkout at a time, except that on a Mac fenced jobs (`--fenced`) with separate paths can run side by side. On macOS the group's claude runs in Claude Code's sandbox, so neither its file tools nor its Bash commands can write to a member's `.cs/` or `.git`. Elsewhere `Edit` deny rules keep its file tools out of each member's `.cs/`, but they do not stop a Bash command. The group's start context names each member's address for Claude Code's SendMessage, which only points a member at the mail that carries its job. `cs <group> --panes` opens the group and each member that is not open in one tmux window. A member's user gives the group control with `!cs -group control <member> yes`, which lets `/job task` queue work straight into the member's queue. | [Groups and jobs](docs/commands.md#groups-and-jobs) |
| Cross-session mail | Delivers local messages and wakes idle sessions for unread arrivals. | [Mail wakes](docs/hooks.md#stop-blockssh-stop-filechanged-cwdchanged) |
| Secrets | Uses the macOS keychain or encrypted files, with signed age exports to post-quantum keys for sync. | [Secrets guide](docs/secrets.md) |
| Encrypted sessions | Keeps notes, transcripts, plans, and private state in a vault on macOS. | [Encrypted sessions](docs/session-layout.md#encrypted-sessions) |
| Statusline | Shows session, git, model, context, queue, mail, and rate limits. | [Statusline guide](docs/statusline.md) |
| Prompt rail | With the cs setting `CS_BAND_PROMPTS` on (in `/cs`, or `cs -config set CS_BAND_PROMPTS 1`), the band above the prompt draws a bar per prompt. A press on a bar, or `/cs next`, `prev`, `first`, `last` or a prompt number, scrolls the transcript to that prompt. After `/cs `, typing a word lists the prompts whose first line holds it. | [cs mod band](docs/hooks.md#cs-not-a-hook-script--a-claude-code-mod) |
| Prompt context | Adds clarification guidance, the queue and mail digests, and lines from the session's earlier conversations to prompts. | [Scope hook](docs/hooks.md#scope-promptsh-userpromptsubmit) |
| Prompt rewriting | Ctrl+G rewrites a draft in the composer for you to review before sending. | [Prompt rewriter](docs/hooks.md#prompt-rewritersh-not-a-hook--an-editor-shim) |
| Writing skills | Judges prose or drafts from a writing profile. | [Skills](docs/hooks.md#skills) |
| Session history | The `session-history` skill searches the words of the session's earlier conversations, including ones whose transcripts Claude Code has deleted. Each prompt, and each search of the session's notes, brings matching lines from them unasked. | [Skills](docs/hooks.md#skills) |
| Session wrap | `/wrap` saves memory, summarizes the narrative, and archives completed tasks without committing. Its memory pass first lists where the session struggled and files one task per fix, applying none. It also finds references to paths, `cs` verbs and identifiers that no longer exist, and updates them or marks them gone. | [Memory checks](docs/hooks.md#memory-index-guardsh-not-a-hook--run-by-wraps-memory-pass) |
| Inline Mermaid | Draws supported flowcharts in replies, and a `show-me` skill answers "show me" with one. | [Mermaid mod](docs/hooks.md#cs-mermaid-not-a-hook-script--a-claude-code-mod)<br><img src="https://raw.githubusercontent.com/hex/claude-sessions/main/assets/mermaid.svg" width="260" alt="Reply prose, then the same prose with a drawn Mermaid chart"> |
| Inline images | Draws standalone `![name](/absolute/path.png)` lines in replies as real pixels or coloured blocks, each a line below the text above it, with a blue `▣ open image` button under it that opens the file in its default app whenever you press it. A picture takes at most `CS_IMAGE_COLUMNS` columns, 80 by default. A bundled `show-image` skill supplies the syntax and answers "show me in pictures" with a mermaid diagram and one image: a file on disk that shows the point, or else a generated one. | [Images mod](docs/hooks.md#cs-images) |
| Filter chat | While on, the chat shows what you type and what Claude answers, and nothing of the work between them. Off by default; `/filter-chat` or the cs mod's `filter chat` key switches it for that session. With it off, your prompts still draw in your colour (a bold `❯` and your text) unless `CS_PROMPT_INK_DISABLE` (`Colour my prompts` in `/cs`) is `1`. | [Filter chat mod](docs/hooks.md#cs-filter-chat-not-a-hook-script--a-claude-code-mod) |
| Release notes | A launch from your terminal offers a pending release once. In the session, `/cs-update` shows its release notes. | [Update mod](docs/hooks.md#cs-update-not-a-hook-script--a-claude-code-mod) |
| Settings | `cs -config set <KEY> <value>` keeps a cs setting in `~/.config/cs/config`, or in one session's own file, where every cs command, hook and status line repaint reads it. | [Settings file](docs/configuration.md#settings-file) |
| Questions with options | `cs -config set CS_STOP_QUESTIONS 1` prompts the attended lead to use AskUserQuestion before stopping. Off by default. It checks the last eight non-empty lines of the final reply after skipping fenced code, blockquotes, lines starting with `\|`, inline backtick spans and straight or curly double-quoted text on the same line. A code span must open and close on one line. A backslash-escaped backtick still counts as a span delimiter. Two or more sentence-ending question marks trigger it, even before closing emphasis. A run like `??` counts once. One question passes. With no `?`, it matches “tell me which”, “tell me what”, “let me know which”, “waiting on your … answer(s)” (zero to three intervening words), “reply as”, “reply with” or “your call” (even with text following). Matches ignore case and can start a line, list item or sentence after `.`, `!` or `:` and whitespace, optionally after “please”. The last 32 reminders across the session suppress repeats within each conversation. A duplicate leaves the pause for the next distinct reply. | [Settings file](docs/configuration.md#settings-file) |
| Settings pane | `/cs` opens a pane of cs's settings, its mods' `/config` rows and its own `CS_*` settings under a filter field, says what the selected one does at its foot, and changes one with Enter: on this machine, or for this session only. Its `reset all…` control removes every override from this machine's or this session's file. | [Panel mod](docs/hooks.md#cs-panel-not-a-hook-script--a-claude-code-mod) |
| Other front ends | Session hooks also work in desktop and IDE conversations opened in a `.cs/` workspace. | [Session resolution](docs/hooks.md#how-a-hook-finds-its-session-cs-resolvesh) |

## Uninstall

```bash
cs -uninstall
```

## Documentation

| Guide | Contents |
|---|---|
| [Commands](docs/commands.md) | Command reference, adoption, worktrees, queues, remote control, and completion. |
| [Configuration](docs/configuration.md) | Every environment variable you would set, the settings file that keeps them, and the values cs exports. |
| [Session layout](docs/session-layout.md) | Shared and local records, encryption, and merge policy. |
| [Hooks](docs/hooks.md) | Hook behavior, prompt rewriting, and Claude Code mods. |
| [Secrets](docs/secrets.md) | Storage backends, backups, and signed sync files. |
| [Statusline](docs/statusline.md) | Segments, the quiet, band and capsule layouts, colors, thresholds, and agent rows. |
| [Rejected designs](docs/rejected-designs.md) | Designs cs rejected or declined, each with its reason and date. |

## License

[MIT](LICENSE). Contributions can start with an issue or pull request.
