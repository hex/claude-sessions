# Unattended runs: a spawned feature session that works to a verified done

Date: 2026-11-25
Status: approved by Alex on 2026-11-25; PR 1 in progress on `feat/unattended-rails`. Probes P7 to P11 and three Fable reviews are folded in; the Stop hook is written as a state table (section 5), which closes the missing transitions the third review found.
Status, 2026-11-25: Alex narrowed the guard after three review rounds; the sandbox is the local rail and wh is allowlist-only.
Grounding: a 12-seat council (`.claude/council-cache/council-1795589915.md`), a Fable read of the Claude Code 2.1.332 bundle, eight rounds of live probes, and an independent Fable validation of the second draft that ran its own probes. The probe results and Alex's rulings are in the session narrative, entries of 2026-11-25.

## What it does

You type `/unattended <goal>` in a cs session while you are still at the keyboard. Claude drafts a brief with you, shows the pending Claude Code tasks in this session's list, and you confirm which ones the run takes. cs then spawns a feature session, `<base>@<task>`, in its own worktree. That session works the goal and the confirmed tasks without asking you anything. It stops when the brief's `## Done when` holds at the current `HEAD`, or when a breaker parks it. Either way, cs writes a report and mails the base session, so the outcome waits for you there.

The run's work stays on the feature branch until you run `/finish`. Claude Code's sandbox keeps the run's shell off GitHub and off every host the brief does not list, so it cannot push to GitHub or open a pull request from the laptop. The section "Rails" says where each rail stops holding.

## Rulings this design carries out

- The run decides reversible, in-scope choices itself and logs each one. Three failed fixes on one item, or a third review round on one item that still finds defects, parks that item, and the run goes on with the others. Actions on the never list stay denied.
- The run is a separate spawned session with settings fixed at launch, not a mode switched on inside a running conversation.
- The run works through the pending Claude Code tasks you confirm at launch, older ones included. Every question is asked before you walk away. None is asked after.
- The run uses `bypassPermissions` with the sandbox, so the guard can approve a command that trips a safety check in the main agent and in a subagent.
- Rotation during a drain is fixed for every drain, as a bug fix of its own that lands first (`2026-11-25-drain-rotation-fix.md`).

## Threat model

The rails stop a cooperative model that takes a shortcut or makes a mistake: it pushes because a skill said to, it declares done early, it waits on a question nobody is there to answer. They do not stop a model that sets out to defeat them. The never list rests on no match of command text: the sandbox refuses it in the run's shell, and the guard's match on a command's first words is a courtesy that refuses early with a message the model can act on. The `wh` rule and the excluded-command rule are the rails that read command text, since the commands they name leave the sandbox, so they fail closed: the guard denies any command holding the word `wh`, as written or with its quotes and backslashes removed, unless the command is the bare listed form, any command that an entry of the user's or the managed `excludedCommands` would let out of the sandbox, read so that the guard denies at least what Claude Code lets out, and any command that asks for `dangerouslyDisableSandbox`. The table "The never list, item by item" names what the sandbox does not refuse. Three paths leave the sandbox, all listed in the rails table: a `wh` call that an `## Allowed commands` pattern lets reach a workhorse, tools outside the shell, and the `Done when` checks. The checks are the one that runs code the run wrote: the Stop hook starts them, so they run with the laptop's network and credentials.

## Facts the design rests on

Measured on Claude Code 2.1.332 in isolated tmux servers, with `claude` started through `env -i` on haiku, unless the row says "read". The eris rows replay the shape of the mutation-test command from the original screenshot: `B=$(cat …b64); … wh eris -- gtimeout … bash -lc "echo $B | base64 -d > x.mjs && node x.mjs mod; rc=\$?; rm -f x.mjs; exit \$rc"`, which raises "This shell -c script runs rm and could not be checked". `wh` was a local stand-in called by absolute path.

| Fact | Evidence |
|---|---|
| Under `bypassPermissions`, a `PermissionRequest` hook runs before the eris dialog, in the main agent and in a subagent (whose input carries `agent_id`, `agent_type`). Its `allow` runs the command in both; its `deny` shows no dialog and the agent reads the message. | live (P1; Fable 2e for the subagent allow) |
| Under `auto`, a subagent's eris command is refused with no hook event, and the classifier refuses some commands with no hook event either. | live (P5-F; Fable) |
| `permissions.denyInsteadOfPrompting` refuses the eris command before any `PermissionRequest` hook runs. | live (P4-A, P4-C) |
| `--disallowedTools AskUserQuestion` removes the tool. Naming an MCP server prefix removes that server's tools, and only that server's: a second Slack server's tools stayed. | live (G; Fable) |
| Sandbox network rules: `strictAllowlist: true` with `deniedDomains: ["github.com", "*.github.com"]` refuses GitHub and every unlisted host, and lets `allowedDomains` through. Without `deniedDomains`, GitHub stays reachable, because Alex's `WebFetch(domain:github.com)` permission joins the sandbox allowlist. Without `strictAllowlist`, an unlisted host raises a "Network request outside of sandbox" dialog that no hook sees. | live (P6, P7 under `bypassPermissions`; Fable under `auto`) |
| `ssh` inside the sandbox fails: a host name does not resolve, and an IP gets "Operation not permitted". `excludedCommands: ["whx"]` takes a call out of the sandbox only for a bare call by name: `whx` reached the network and ssh; `/abs/path/whx`, `X=$(…); … && whx; echo`, and the same absolute call from a subagent stayed inside. With arguments, `whx xur -- true` leaves the sandbox only under the entry `["whx *"]`; a redirect or `; cat` after it keeps it inside under either entry. Under `["whx *"]`, the call by name also leaves the sandbox from a subagent and as a background command. | live (P6, P8, P9, P10; Fable) |
| Settings command hooks run outside the sandbox: a `Stop` hook reached `example.com` and wrote under `~/.cache` while the run's shell could do neither. | live (P9) |
| With the sandbox on and the working directory a linked worktree beside its base repo under `HOME`: `git commit` works, writes under the working directory work, and a write to a sibling folder or `~/.cache` is refused with "Operation not permitted". The temp folders are writable, so a probe placed there cannot show a refusal. | live (P8, P10, P11) |
| `gh` with an empty `GH_CONFIG_DIR` still reads a token from the keyring through `gh auth token`. A push URL set through `GIT_CONFIG_COUNT` is bypassed by an explicit URL, a new remote, or `env -u`. | live (Fable 2b, 2c) |
| A `PreToolUse` hook on `Bash|Write|Edit` fires for Code Mode's `$`, `write()` and `edit()`, and a subagent's `Write` carries `agent_id` where the main agent's does not. | live (Fable) |
| A `Stop` hook that always blocks is overridden on the 9th consecutive block of turns with no tool call. The count rises once per Stop round in which any Stop hook blocks, resets on a turn with a tool call other than the goal tools, and starts at 0 on each prompt or wake. `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` (an integer, default 8) sets the cap; the override comes when the count exceeds it, and 0 or less turns it off. | live (P3); the rest is read (Fable) |
| An unanswered safety-check dialog is denied after about two minutes. | live (P1); `autoDenyWindow` read |
| `--settings` hooks run beside the user's own. | live (P3) |
| The mod starts a forced rotation from `turn.complete` (`mods/cs/hooks/register.tsx:584-597`), and its `/clear` refuses while a turn runs. The bundle suggests a blocked Stop continues the same turn, so a drain never reaches `turn.complete`; the drain rotation fix measures it first. | read (Fable) |
| `/goal` is a model-judged `Stop` check that `/clear` removes. | read |
| With the sandbox on and `allowUnsandboxedCommands: false` (the `--settings` file sets it; a managed `true` would override it), `sandbox.excludedCommands` is the union of the managed tier, the `--settings` file and the user's settings (`$CLAUDE_CONFIG_DIR` or `~/.claude`, `settings.json`); Claude Code drops entries in a project's `.claude/settings.json` or `settings.local.json`. The managed files are `managed-settings.json` and `managed-settings.d/*.json` in `/Library/Application Support/ClaudeCode` on macOS and `/etc/claude-code` on Linux; MDM profiles and server-managed settings join the managed tier too. An entry with no `*` and no trailing `:*` matches only when the whole command equals it once Claude Code strips safe-listed assignments (`CI=`, `TZ=` and the like) and the wrappers `env`, `timeout`, `time`, `nice`, `stdbuf`, `nohup`, `command`, `command -p`, `builtin`, `noglob` and `gtimeout`, `gnice`, `gnohup`, `gstdbuf`, `gtime`, and removes quotes and backslashes from the first word; in a compound command every simple command must match an entry, a lone safe-listed assignment such as `CI=1` counting as a match. A redirect made only of a file-descriptor duplication (`2>&1`, `0<&1`, `>&2`, `2>& 1`) is no part of what it matches, so `docker 2>&1` is the whole command `docker`. `x:*` is a prefix: the command is `x` or starts with `x `. An entry holding any other `*` is a wildcard anchored at the start. Alex's user settings hold `["docker", "container"]`, so `docker`, `env docker`, `docker 2>&1` and `docker; CI=1` leave the run's sandbox, and `docker run x` stays in it. Claude Code reads `sandbox.enabledPlatforms` from the managed tier alone (`isPlatformInEnabledList` reads `policySettings`) and runs a platform it leaves out with no sandbox, even under `failIfUnavailable`; a managed preferences plist (`/Library/Managed Preferences/com.anthropic.claudecode.plist`, or the same name under the user's folder there) joins the managed tier. The `Monitor` tool runs its command through the same sandbox decision as `Bash`. The server-managed `remote-settings.json` in the Claude config folder joins the managed tier. A skill's or slash command's inline `` !`command` `` line runs through the Bash tool's call after the `PreSkillShellCommand` hooks, never `PreToolUse`'s; `disableSkillShellExecution`, which Claude Code reads from its merged settings (`QIe()`; `dr` is `Rt`, `Np().settings`), the `--settings` file included, replaces such a line with a placeholder. Claude Code reads `sandbox.allowAppleEvents` from the first tier that sets it (the managed tiers, then the `--settings` file, then the user's); `enableWeakerNestedSandbox`, `allowNestedUserNamespaces`, `network.allowAllUnixSockets` and `network.allowLocalBinding` from the merged settings or the first of policy, `--settings` and user to set them (`jd`, `V6n`); and `enableWeakerNetworkIsolation` the same way. It joins the user's `network.allowedDomains`, `filesystem.allowWrite`, `network.allowUnixSockets` and `network.allowMachLookup` to the run's, and reads `network.httpProxyPort` and `socksProxyPort` from the first tier that sets one. Claude Code may switch a fresh start in `bypassPermissions` to auto mode, and skips the switch when the start has a prompt (positional or stdin) or resumes (`Cf()`). `--tools` names the built-in tools a session has: Claude Code turns every built-in tool off the list into a deny rule of source `toolsNarrowing`, withholds a built-in tool a later release adds unless the list names it, leaves MCP tools to the deny rules, assembles a subagent's tools through the same filter (`assembleToolPool`, `RI`, `Rzn`) with the permission context the subagent is given, which the live run measures, and replays the flag to teammates; `Bash` brings `GetTask` with it. Claude Code's hooks reader returns no hooks when the managed tier sets `disableAllHooks`, the managed hooks alone when it sets `allowManagedHooksOnly` or `strictPluginOnlyCustomization` true or a list naming `hooks`, or in safe mode (`CLAUDE_CODE_SAFE_MODE`, `--safe-mode`), none in bare mode (`CLAUDE_CODE_SIMPLE`, `--bare`), and the managed hooks alone when the merged settings set `disableAllHooks`, where a later tier wins a scalar and the `--settings` file comes after the user's, project and local settings. Claude Code copies each settings file's `env` block into its environment, filtering a project or local file's by a list of names. `permissions.disableBypassPermissionsMode` is read from the merged settings (`R0o` reads `dr()`), so a project's `.claude/settings.json` and its local `.claude/settings.local.json` turn the mode off too; the local file of a linked worktree can sit at the repository's root (`Sj`). With `allowUnsandboxedCommands: false` Claude Code drops the project and local tiers' sandbox lists (`widensUntrusted`), and reads `network.tlsTerminate` and `filesystem.disabled` from the first of the managed, `--settings` and user tiers to set them (`Od()`); its list of settings that weaken the sandbox names `network.tlsTerminate`. | read (2.1.332 bundle); the live run measures it |

## Shape

### The run's files

The run keeps two directories. Every hook write goes through `cs_write_atomic`.

`run/` holds what decides the run, at `$SESSIONS_ROOT/.unattended/<name>/`, outside the worktree. The sandbox refuses the run's shell any write outside the working directory (P8), and the guard refuses every `Write` and `Edit` into `run/`, so the model cannot change its own brief, state or checks. Only cs and its hooks, which run outside the sandbox (P9), write there. PR 1 measures the refusal at this path. The check script's wake goes to the session's `wake/` folder (section 5). cs removes the run's folder wherever it discards a spawn seed today (`_spawn_discard_seeds`, `lib/30-worktree.sh:1720`; `lib/65-sessions.sh:649`, `:714`; the TUI at `tui/src/session.rs:1540`), the doctor warns about a leftover folder as it warns about a leftover seed (`lib/60-doctor.sh:384-425`), and `cs -spawn --unattended` refuses a name whose folder is left over, so an old `state` never re-arms or skips the rails.

| File | Writer | Contents |
|---|---|---|
| `brief.md` | the launch | The frozen brief: the six feature headings plus `## Allowed commands`, `## Sandbox` and `## Tasks` |
| `settings.json` | the launch | The guard's hook entries and the sandbox block |
| `state` | the Stop hook | `running`, `verifying`, `done` or `parked`; while it rotates, the drain's `rotation` file says so |
| `start-sha` | the launch | `HEAD` when the run began |
| `excluded` | the launch, at each start | One line per entry of the user's and the managed `sandbox.excludedCommands`, `wh` left out, sorted: `exact` or `prefix`, the entry's program, and the settings file it came from; the guard denies a command the entry lets out of the sandbox |
| `stalls`, `item-stops`, `blocks` | the Stop hook | No-progress Stops on the current item, all Stops on it, and no-progress Stops across the run |
| `tools` | the guard, on `PostToolUse` | A count of tool calls, which tells the Stop hook whether a turn called one |
| `verify-rounds` | the Stop hook | A count, 0 to 3 |
| `verify/` | the Stop hook and the check script | The round: `sha`, `nonce`, `pid`, `checks/` (one result per command item: the command, its exit code, the output tail, the sha), `verifier-asked`, `blocks` |
| `facts.md` | the Stop hook | The facts report, written at every transition to `done` or `parked` |

`notes/`, at `$CS_FILES/unattended/notes/` of the spawned session (`.cs/local/`), holds what the model writes: `decisions.md` (question, options, choice, reason, reversible or not), `parked.md` (what, why, what unblocks it), `report.md`, and `verdict`. The guard refuses a `verdict` write that carries no `agent_id`.

Lifecycle and policy events go to the existing inbox, `notifications.jsonl`: `unattended_denied` (tool, command, `agent_id`), `unattended_approved`, `unattended_item_parked`, `unattended_verified` and `unattended_finished`. `cs -queue log` prints them.

### The run's states

```mermaid
graph LR
  s((spawn)) --> R[running]
  R -->|queue empty| V[verifying]
  V -->|checks pass, PASS at HEAD| D((done))
  V -->|gaps queued| R
  R -->|at the mark| T[rotation]
  T -->|fresh conversation| R
  R -->|run breaker| P((parked))
  V -->|3rd failed round| P
```

The Stop hook is the only writer of `state` after launch. It derives each step from the files that exist, so the next Stop resumes a run that crashed at any point. An unreadable `state` reads as `parked`. A `verdict` or a check file at another sha reads as missing.

## Components

### 1. The `/unattended` skill: everything that needs you happens here

A skill (`skills/unattended/SKILL.md`) runs in the base session while you are present.

1. It drafts the brief with you. `## Done when` holds one item per line. An item is a command whose exit code decides it, or a statement the verifier checks by reading the repo. The skill pushes for command items, because cs runs those itself.
2. It reads the session's task list with `TaskList`, shows every pending task, and asks with one multi-select `AskUserQuestion` which ones the run takes. The chosen tasks go into `## Tasks` with their ids.
3. It proposes `## Allowed commands`, the patterns the guard may approve when Claude Code would otherwise prompt, and `## Sandbox`: the hosts the run's shell may reach (package registries, the docs the goal needs) and the folders outside the worktree it may write (the package caches the repo's tools use, such as `~/.npm` or `~/.cargo`). You confirm or edit both.
4. It runs `cs -spawn <base>@<task> --brief <file> --unattended` and says how to watch (`tmux attach -t cs`).

### 2. Spawn and launch

`cs -spawn --unattended` requires `--brief` and a feature name, and refuses a brief with no `## Done when` items. It extends the existing feature-brief check (`_require_feature_brief`, `lib/52-spawn.sh`) and stores the brief in the spawn seed (`lib/52-spawn.sh:262-300`) with an unattended flag.

The launch writes the run's files from the seed on first start (`lib/75-launch.sh:640-700`), queues one item for the goal and one per confirmed task, and records `state=running`. While `state` says `running` or `verifying`, every launch adds the flags and environment of the next section. Five sites start `claude`: `lib/75-launch.sh:1143`, `:1152`, `:1183`, `:1188` and `lib/40-state.sh:444`. PR 1 moves their arguments into one function, so a site cannot miss the rails. `CS_UNATTENDED` already has another meaning (`lib/52-spawn.sh:153`); the launch reads `run/state` and sets no variable of that name.

### 3. Rails

| Rail | Stops | Holds until |
|---|---|---|
| `--permission-mode bypassPermissions`, with `skipDangerousModePermissionPrompt: true` in the `--settings` file | Nothing; no command waits on a prompt except a safety check, and the guard answers every one. The key skips Claude Code's Bypass Permissions warning, which would wait with "No, exit" focused: the dialog step reads it from the user, local, `--settings` and managed tiers (2.1.332 bundle, `dme()`). A settings tier the launch reads (the user's, a managed file, a drop-in, `remote-settings.json`, the worktree's `.claude/settings.json` and `.claude/settings.local.json`, and the base checkout's `.claude/settings.local.json`) that sets `permissions.disableBypassPermissionsMode` to `disable` stops the open, as the mode would be off, and so does a project or local file that is not JSON. So does `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` set to `1`, `true`, `yes` or `on` in cs's environment or in the `env` block of a settings file the launch reads, naming the variable or the file and the key, as Claude Code then forces the permission mode to `default` (2.1.332 bundle: `He(r.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)` returns `mode:"default"`, "Permission mode forced to default"). Every start, fresh or a resume, passes a prompt that starts a model turn: the kick, or, where the launch has none or only the `/color` re-apply, which runs no turn, a prompt that fits the queue (armed: read the brief and begin, as the first Stop hands out the goal; draining: work the first task `cs -queue list` shows, which the next Stop logs done; otherwise: read the brief). So Claude Code's switch of a prompt-less fresh `bypassPermissions` start to auto mode never applies, a resumed run works on with nobody there to type, and the run gets each queue item once; the session's `/color` is applied again at the first start once the run has ended | the bypass consent Claude Code requires of a background (`--bg`) worker, read from the user and managed tiers alone; cs starts no such worker; `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` set by a wrapper program `CLAUDE_CODE_BIN` names, which cs cannot read |
| Sandbox network: `strictAllowlist`, `deniedDomains` for `github.com` and `*.github.com`, `allowedDomains` from `## Sandbox`, `allowUnsandboxedCommands: false`, `failIfUnavailable`, and `false` for `allowAppleEvents`, `enableWeakerNetworkIsolation`, `enableWeakerNestedSandbox`, `allowNestedUserNamespaces`, `network.allowAllUnixSockets` and `network.allowLocalBinding`, which the `--settings` file sets ahead of the user's. A managed file (`remote-settings.json` included) that sets any of those, a proxy port, `network.allowedDomains`, `network.allowUnixSockets`, `network.allowMachLookup`, `network.tlsTerminate` or `filesystem.disabled`, and user settings that set `network.allowedDomains`, `filesystem.allowWrite`, `network.allowUnixSockets`, `network.allowMachLookup`, a proxy port, `network.tlsTerminate` or `filesystem.disabled`, stop the open, naming the file and the key; a project or local tier sets none of them past the run's settings (facts table). Claude Code joins the host of each `WebFetch(domain:<host>)` allow rule in the user's settings and the managed tier to the sandbox's hosts under `strictAllowlist` (2.1.332 bundle: the sandbox builder pushes `ruleContent.substring(7)` of each trusted tier's `WebFetch` domain rule, and drops project and local ones) and blocks `deniedDomains` whatever the allowed list says (schema: "always blocked, even if matched by allowedDomains"), a list the `WebFetch` tool does not read. So each start writes those hosts into `deniedDomains` after GitHub's (the live run at 56880926, 062231: with a user `WebFetch(domain:example.org)` rule, the run's shell was refused `example.org` as "on the deny list", while a subagent's `WebFetch` reached it), leaving out a host the brief's own hosts cover, and a rule whose host covers one of the brief's hosts (`*.<domain>` over a listed host) stops the open, naming the file and the rule, as denying it would deny that host, and so does a rule for every host (`*`, at one port too: `*:443`), whatever the brief lists; hosts are compared as Claude Code matches them (2.1.332 bundle: `hVe` lowercases host and pattern, `XAr` and `m_e` read a pattern's `:<port>` as the one port it covers, `V1` adds a `deniedDomains` host's form without trailing dots), so `API.Example.com`, `example.com.` and `example.com:8443` over a brief's `example.com` or `api.example.com` are left out, as the schema takes any string in `deniedDomains` and cs does not rely on `*` there meaning every host | `git push` to GitHub, every `gh` call, and `npm publish`, a webhook or any other request to a host the brief does not list, from the run's shell, in the main agent and subagents | a host `## Sandbox` lists; a bare excluded command; a tool outside the shell (`WebFetch`, an MCP server); the `Done when` checks, which the hook starts outside the sandbox; a `WebFetch(domain:)` rule on the command line, through an option `CLAUDE_CODE_BIN` carries; a host a sandboxed command is granted during the session (`sessionAllowedHosts`) |
| Sandbox filesystem: writes in the working directory, the temp folders and the folders `## Sandbox` lists; a commit in a linked worktree, which writes the base repo's `.git`, works (P11). Claude Code 2.1.332 also write-protects `.git/hooks` and `.git/config` (read from the bundle), and `.claude/commands` and `.claude/agents` below the working directory (`dOt()` returns `.vscode`, `.idea` and those two for the macOS deny list; `filesystem.disabled` names them as mandatory write protections). The live run at 56880926 (062231) measured the run's shell unable to create `.claude/skills`, `.claude/hooks`, `.claude/commands` or `.claude/agents` in the worktree (`mkdir`: Operation not permitted), while a plain folder beside them was made. Claude Code makes `permissions.additionalDirectories` and the path of each `Edit` allow rule a write root of the sandbox, from the user's settings and the managed tier, and a local file unless git tracks it (Claude Code holds back from the write roots the grants of the sources `G5n` names: the project file always, a local file git tracks); cs refuses the project file's too, a conservative choice, as it cannot tell whether a local file is tracked or what becomes of the grants held back: any of them, in those files, the worktree's `.claude/settings.json` and `.claude/settings.local.json` and the base checkout's `.claude/settings.local.json`, stops the open, naming the file and the key; a bare `Edit` or `Edit()` grants no folder, and Claude Code's builder of the write roots (`m_`) drops a path starting with `!` or `./!` (`bKr`), so those start; it drops `Edit(*)` only while the gate behind `E1`, which Anthropic's servers set, is on, and with it off `*` becomes a write root, so `Edit(*)` stops the open | Writes to `run/`, to the base session's files outside its `.git`, and anywhere else in `HOME`: so `install.sh` and `cs -update`, which write `~/.claude` and `~/.local/bin`, and `cs -rm` or `cs -msg` aimed at another session | a listed folder; the base repo's `.git`; the run's own session; an `--add-dir` or `Edit` rule on the command line, through an option `CLAUDE_CODE_BIN` carries |
| `excludedCommands: ["wh *"]` | Nothing; it lets a `wh` call reach the workhorses over ssh. Read from the Claude Code 2.1.332 bundle, not measured: before matching the entry, Claude Code strips safe-listed assignments (`CI=`, `NODE_ENV=`, `LANG=`, `TZ=`, `TERM=` and the like) and listed wrappers (`env`, `env -i`, `timeout N`, `time`, `nice`, `nice -n N`, `stdbuf -oL`, `nohup`, `command`, `command -p`, `builtin`, `noglob`, and `gtimeout`, `gnice`, `gnohup`, `gstdbuf`, `gtime`), and removes `'`, `"` and `\` from the program word, so `CI=1 w''h eris -- git push` leaves the sandbox too. The guard tests for the word `wh`, in any case and behind any path, as written and with quotes and backslashes removed and a backslash-newline joined, reads any command holding it as a `wh` call, and lets it run only as the whole command `wh <host> -- <command>`, with no redirect, chain or substitution, that an `## Allowed commands` pattern matches; `command -v wh`, `type wh` and `which wh`, each the whole command, also pass, and the guard denies every other command holding the word. The `wh` rule comes before the excluded rule: the command of a bare listed call runs on the workhorse, so it may name a program `run/excluded` lists. To keep a command from riding out beside a call, cs refuses at spawn and at launch an `## Allowed commands` pattern that could admit a `wh` call (its text before the first `*` is `wh` and a blank, `wh`, `w` or nothing) and holds `;` `&` `|` `<` `>` `` ` `` `$(` or a line break | the workhorse: a command run there has the host's network and credentials, and only the brief's pattern stands in front of it |
| The user's and the managed `sandbox.excludedCommands`, which Claude Code joins to the run's `wh *` | Nothing; each entry lets its command out of the sandbox, matched as the facts table says (bundle read; the live run measures it). At each start, cs writes one line per entry of the user's settings and the managed files (`managed-settings.json`, `managed-settings.d/*.json`, and the server-managed `remote-settings.json` in the Claude config folder) to `run/excluded`, `wh` left out: its kind, `exact` for an entry of one word with no `*` and `prefix` for any other (an entry of more words with no `*` is kept as a prefix of its program, which covers the one command it lets out); its first word without a trailing `:*` or its directory; and the settings file. A settings file that is not JSON, or whose `excludedCommands` is not a list of strings each starting with a program, stops the open, naming the file, and so does a managed file that sets `allowUnsandboxedCommands` to `true`, `sandbox.enabled` or `sandbox.failIfUnavailable` to `false` (the managed tier ranks above the `--settings` file) or a `sandbox.enabledPlatforms` that is not a list naming this platform (the `--settings` file cannot pin it), and a managed preferences plist for Claude Code, whose settings cs cannot read. For a prefix line the guard denies any Bash command holding the program as a whole word in any case, as written or with quotes and backslashes removed (the two texts of the `wh` rule). For an exact line it denies a command in which a word that ends a piece (split at line breaks and `;` `&` `|` `(` `)` `<` `>` `` ` `` `{` `}`) or comes before a word starting with `#` is the program, in any case and behind any directory, in either text, read with each file-descriptor duplication (`2>&1`, `>&2`, `2>&-`) taken out: each simple command of a command the entry lets out ends that way, so `docker run x`, `rg container src/` and `git add docker/Dockerfile` pass, the guard denies `docker 2>&1`, and it denies a message that ends in the word and `docker 2>&1 | tail` too, false denies the rule accepts. The denial names the settings file; it stands even when an `## Allowed commands` pattern matches, and the guard denies every Bash command when it cannot read `run/excluded` | server-managed settings Claude Code has not yet written to `remote-settings.json`; a settings change while claude runs, which `run/excluded` picks up at the next start |
| `--strict-mcp-config` with no `--mcp-config` | Every MCP tool, Slack and Gmail included | a built-in plugin's tools: the live run at 582c1e21 still had `mcp__easel__chart`, which `mcp__*` in `--disallowedTools` takes away |
| `--tools Bash Read Write Edit NotebookEdit Glob Grep Agent Skill ToolSearch TaskCreate TaskGet TaskList TaskUpdate TaskStop TodoWrite WebFetch WebSearch` | Every other built-in tool, in the main agent and its subagents, one a later release adds included: those that publish, message, schedule or start remote work (`Artifact`, `RemoteTrigger`, `SendToProject`, `PushNotification`, `CronCreate`, `DesignSync`, `SendMessage`, `ScheduleWakeup`, `Workflow`), `LSP`, which starts language servers, and the plan-mode and worktree tools. Each named tool is there for the run's work: the shell and file tools behind the guard and the sandbox, `Agent` for subagents and the verifier, `Skill`, `ToolSearch` for deferred tools, the task tools the drain asks the run to mirror its queue into, and `WebFetch` and `WebSearch` for the docs a goal needs (open question 2). `REPL` (Code Mode) is not on the list, so the run has no Code Mode and its calls go through the direct tools: Claude Code refuses Code Mode when `--tools` names tools and leaves `REPL` out (2.1.332 bundle: `HSd` returns true for `baseTools.length>0&&!ue(baseTools)`, which sets `toolsLeaveReplOut`, and the refusal check reads `if(e.toolsLeaveReplOut)return"tools"`); Code Mode is asked for only through `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE`. The live run at 56880926 (062231) measured the refusal: a start asking for Code Mode said nothing of it, had no `REPL` tool and ran its shell call through `Bash`. `EndConversation` can appear among the run's deferred tools though the list leaves it out, as the `--tools` filter exempts it (measured in the same run); it ends the conversation and needs no rail | MCP tools, which `--tools` leaves to `--disallowedTools`; `WebFetch` and `WebSearch` reaching any host from outside the sandbox, a URL that could carry data out included, which the threat model of a cooperative model accepts |
| `--disallowedTools AskUserQuestion Monitor PowerShell mcp__*` | Questions; the `Monitor` tool, which runs its command through the sandbox decision `Bash` meets (the guard holds it to the Bash rules too, so either rail alone keeps it in); the `PowerShell` tool, which runs a command under its own name, past the guard's Bash matcher, and is on off Windows wherever `CLAUDE_CODE_USE_POWERSHELL_TOOL` is set (a settings `env` block included; bundle read). `REPL` (alias `Eval`) needs no entry: `--tools` leaves it out, which turns Code Mode off (the `--tools` row), and were it on, each tool call its script makes runs that tool's `PreToolUse` hooks under the tool's own name, so its shell calls reach the guard as `Bash` (bundle read); every MCP tool, the tools built-in plugins serve (`mcp__easel__chart`) included, which `--strict-mcp-config` leaves. Claude Code 2.1.332 checks a deny rule holding `*` as a glob over the tool name and names `mcp__*` as the rule for every MCP server's tools (bundle read) | n/a |
| `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=50` in the launch environment | Claude Code's override at 9, so cs's run breaker at 6 always fires first and writes the report | other Stop hooks block 44 more times than cs's |
| `hooks/unattended-guard.sh` on `PreToolUse` (`Bash|Monitor|Write|Edit|NotebookEdit|Agent`; a `Monitor` command meets every Bash rule) and on `PreSkillShellCommand` (matcher `""`; a skill's Bash command meets every Bash rule, and the guard denies another shell tool's), beside `disableSkillShellExecution: true` and `disableAllHooks: false` in the `--settings` file, which outranks the user's, project and local `disableAllHooks`, and so turns the user's own hooks back on in the run too (the live run at 56880926, 062231: with the user's `disableAllHooks` true, the guard denied `docker 2>&1` and the user's hooks logged the run's events, while a plain session under the same settings logged none); a managed file, drop-in or `remote-settings.json` that sets `disableAllHooks` or `allowManagedHooksOnly` to `true`, or `strictPluginOnlyCustomization` to `true` or a list naming `hooks`, stops the open, naming the file and the key, as each drops the guard's hooks; so do `CLAUDE_CODE_SAFE_MODE` and `CLAUDE_CODE_SIMPLE` set to `1`, `true`, `yes` or `on` in cs's environment or in the `env` block of a settings file the launch reads, and `--safe-mode` and `--bare` anywhere among `CLAUDE_CODE_BIN`'s words, which every launch site puts first on claude's command line, a `--` there counting for nothing as it may be a program's that runs claude (`op run -- claude --bare`), which turn on safe mode (managed hooks alone) and bare mode (no hooks) (2.1.332 bundle: `ms()` reads `CLAUDE_CODE_SAFE_MODE` or `--safe-mode`, `eo()` `CLAUDE_CODE_SIMPLE` or `--bare`, through `kZt`, which counts an option ahead of the first `--`) | Writes into `run/`; a main-agent `verdict` write; writes outside the worktree and the session directory; writes into any `.git`; writes into a `.claude` folder below the session, where Claude Code loads skills, commands, agents and settings (a run whose item is the repo's own `.claude` files parks it, an accepted false deny); a Bash call that asks for `dangerouslyDisableSandbox` or carries `allowed_domains`; an `Agent` call with `isolation: "remote"`, which runs the subagent in a cloud environment, out of the run's sandbox and guard, as Claude Code has no setting that turns that isolation off (`disableRemoteAgentIsolation()` is a method, false but under `CLAUDE_CODE_REMOTE`, a diskless or a `--restricted` session); a command a line of `run/excluded` lets out of the sandbox; a command holding the word `wh` that is not one bare `wh <host> -- <command>` an `## Allowed commands` pattern matches, a mention such as `grep wh x` included, denied with a reroute that names that section; and, as a courtesy, the never list by the first words of each command (`git push`, `gh` write verbs, `npm publish`, `sudo`, `install.sh`, `cs -rm`, `cs -update`, `cs -msg`; the run's mail is the hook's), so the model reads why and parks the item | the never list: any other spelling (`env git push`, `git -C dir push`), which the sandbox refuses instead; a `wh` call: whatever the brief's pattern admits; a `PreSkillShellCommand` hook that fails or times out, after which Claude Code runs the command anyway, so the settings switch is the rail there; `--safe-mode` or `--bare` added by a wrapper program `CLAUDE_CODE_BIN` names, which cs cannot read; an agent definition whose frontmatter sets `isolation: remote` (`r??e.isolation`), which the hook input does not show |
| The same guard on `PermissionRequest` (matcher `""`) | Every prompt: allow when it matches `## Allowed commands` and its first words name nothing on the never list, deny otherwise with a message that names the reroute | n/a under `bypassPermissions`: P1 and Fable saw every safety check reach it |
| `--append-system-prompt-file hooks/unattended-policy.md` | The scoped rule waiver, the never list, the done marker, the `wh` rule for workhorse jobs, where decisions and parked items go, in the main agent | the model ignoring it; the rails above do not depend on it; every subagent and teammate, which do not see the policy: the live run at 56880926 (062231) measured a background general-purpose subagent's system prompt at the control's length, 3178 characters, with no policy phrase, under `--append-subagent-system-prompt-file`, whose hidden help says it works only with `--print`, so the run does not pass that option. The guard and the sandbox hold subagents all the same, and a denial's reroute text tells them why |

The guard reads `tool_input` with `jq` at the boundary and never `eval`s it. The guard logs every approval and denial, and the report lists them. The guard matches the never list on words and parses nothing: it splits a command at `;`, `&`, `|` and line breaks, drops each piece's leading `NAME=value` assignments, and denies a piece whose first word, with its second (its third for `gh`, the verb after the command group), names an item. A path before the program counts as the program, and case does not matter. It reads no quotes, substitutions, wrappers or options. `## Allowed commands` is Alex's authorization. A pattern matches the whole command; its `*` stands for any text holding none of `'` `"` `` ` `` `$` `\` `;` `&` `|` `<` `>` `(` `)` or a line break, and every other character is literal. `wh * -- *` approves any such command on a workhorse.

#### The never list, item by item

The sandbox is the rail for each item in the run's shell. The last column is open: the live run measures each cell.

| Item | Refused locally by | Not refused when |
|---|---|---|
| `git push` | network: the sandbox denies GitHub and every unlisted host, and ssh fails in it | the remote is on a host `## Sandbox` lists, or is a local path in a folder the run may write |
| `gh` writes | network: `api.github.com` is under `*.github.com` | `GH_HOST` names a GitHub Enterprise host `## Sandbox` lists |
| `npm publish` (`pnpm`, `yarn`, `bun`) | network | `## Sandbox` lists the registry, as a brief that installs packages does (`registry.npmjs.org`), and a token is readable in `~/.npmrc`: nothing local refuses it |
| webhooks | network | `## Sandbox` lists the webhook's host |
| `sudo` | no tty for the password prompt (unmeasured) | a `NOPASSWD` rule or a cached ticket; nobody has measured whether the sandbox lets a setuid program raise privileges |
| `install.sh`, `cs -update` | write confinement: both write `~/.claude` and `~/.local/bin`, and `cs -update` also downloads from GitHub | a `## Sandbox` folder holds one they write, such as `~/.local/bin` (`cs -spawn` refuses `~/.claude` and the hooks folder) |
| `cs -msg` | write confinement: another session's inbox is outside the worktree | the message goes to the run's own session |
| `cs -rm` | write confinement: another session and the sessions root are outside the worktree | it names the run's own session, whose worktree the run may write; nobody has measured whether its tmux calls work in the sandbox |
| any item, sent through `wh` | nothing: the call leaves the sandbox | an `## Allowed commands` pattern admits the call: under `wh * -- *`, `wh eris -- git push` passes the guard, since the never list reads `wh` as the program, and runs with the workhorse's credentials (open question 3) |
| a write to the base repo's `.git/hooks` or `.git/config` | the bundle's write protection (read, not measured) | from a linked worktree: covered by Claude Code's config builder, which follows the gitdir pointer (bundle read; the live run measures it) |

The sandbox replaces two rails of the second draft. An empty `GH_CONFIG_DIR` leaked the keyring token through `gh auth token`, and a push URL set through `GIT_CONFIG_COUNT` leaked through an explicit URL; both are dropped.

### 4. Rotation during a drain

A drain cannot rotate today, so a long run would park on the 85% context breaker. The fix is a bug fix of its own that lands before PR 1: `docs/superpowers/specs/2026-11-25-drain-rotation-fix.md`. This spec uses two things it provides. `queue.state`, `run/` and `notes/` survive `/clear`, so the fresh conversation's next Stop resumes the run with the handoff carrying the current item; and the session's `wake/` folder, with its own `FileChanged` branch, carries the check script's wake.

### 5. The run's Stop hook, state by event

The run is the drain of the rotation fix with a mode file. Rows are checked top to bottom, and the first that matches acts. "Drain row" means the row of that name in `2026-11-25-drain-rotation-fix.md`. Every row that blocks counts toward the counters of section "Breakers"; every transition to `done` or `parked` runs "The end" below before anything else.

#### `Stop` while `running`

| # | Condition | Action |
|---|---|---|
| U1 | Drain D1 (no current-task record) | Park the run |
| U2 | The failure line, or 5 tool failures on the item | Park the item: write it to `notes/parked.md`, log it parked, hand out the next item; if none is left, go to U8 |
| U3 | A background agent, workflow or cloud session runs | Let the Stop through (drain D3) |
| U4 | The five-hour window at 85% | Park the run |
| U5 | The turn ended without the line `cs-task-done`, and context is at or over the mark with rotation allowed | Start a rotation as drain D7 does, with the current item kept: the handoff names it as unfinished. `item-rotations` +1; the 3rd rotation on one item parks the item as U2 |
| U6 | The turn ended without `cs-task-done` | Count it: `item-stops` +1, and `stalls` and `blocks` +1 when the turn called no tool and `HEAD` and the diff are unchanged. 3 stalls or 40 `item-stops` park the item as U2; 6 `blocks` park the run. Otherwise block: "keep working on this item; decide, do not ask" |
| U7 | `cs-task-done` | Pop the item and log it done (drain D4); reset the item counters |
| U8 | The queue is now empty | Record `verifying` and run the `verifying` table |
| U9 | Context at or over the mark, rotation allowed | Drain D7 |
| U10 | Context at 85% | Park the run; reached only when rotation is off or declined |
| U11 | Otherwise | Hand out the next item (drain D9) |

U4 sits before the done marker: past the five-hour limit nothing is handed out, whatever the turn says. U5 sits before U6, so a run past the mark rotates instead of being told to keep working, and U9 sits before U10, so the 85% park comes only when rotation cannot run.

#### `Stop` with a drain `rotation` file

Drain rows R1 to R5, with one change: R1 runs the `running` or `verifying` table, whichever `run/state` names.

#### `Stop` while `verifying`

The round's files sit in `run/verify/`: `sha` (the `HEAD` the round checks), `nonce` and `pid` (the check run), `checks/`, `verifier-asked` (the sha the verifier was asked for), and `blocks`.

| # | Condition | Action |
|---|---|---|
| V0 | The five-hour window at 85%; or context at 85% with rotation off or declined | Park the run |
| V0r | Context at or over the mark, rotation allowed | Start a rotation as drain D7 does; the handoff says the run is verifying |
| V1 | The failure line | Park the run |
| V2 | A background agent runs | Let the Stop through; the verifier runs this way, and the hold applies with an empty queue |
| V3 | The tree, outside `.cs/`, has changes | Block: "commit first". `verify/blocks` +1; the 5th parks the run |
| V4 | `verify/sha` is not `HEAD` | Start a round: write `sha`, clear `checks/` and `verifier-asked`, start `unattended-check.sh` detached with a new nonce, and start a deadline timer for the sum of the items' timeouts plus 5 minutes. Then go on to V5 |
| V5 | No `notes/verdict` at `HEAD`, and `verifier-asked` is not `HEAD` | Write `verifier-asked` and block: "dispatch the verifier subagent; its prompt is …" |
| V6 | The check run has not written its result | Let the Stop through; its wake brings the session back |
| V7 | No `notes/verdict` at `HEAD`, though the verifier was asked and none runs | The verifier ended without a verdict: a failed round with the gap "the verifier wrote no verdict" |
| V8 | Every check at `HEAD` exited 0 and the verdict says `PASS` at `HEAD` | Record `done` |
| V9 | Otherwise | A failed round: queue each failed check and each gap line as an item (at least one: "the verifier said `FAIL`; read `notes/verdict`"), `verify-rounds` +1, record `running`, hand out the first gap. The 3rd failed round parks the run |

A commit during the round moves `HEAD`, so V4 starts a new round and the old run's wake reads as stale. `verify/blocks` counts V3 and V5 together, so a run that keeps changing the tree parks.

#### `FileChanged` on `wake/checks-<nonce>` and `wake/checks-<nonce>-late`

The check script writes `wake/checks-<nonce>` last, from an `EXIT` trap; the deadline timer writes the `-late` one.

| # | Condition | Action |
|---|---|---|
| C1 | `run/state` is `verifying` and the nonce matches `verify/nonce` | On the `-late` wake, stop the script's process group if it still runs. Then write a failed result for each item with none: "the check script died before this item", or "timed out" on the `-late` wake. Then wake the conversation: "the checks finished; end your turn" |
| C2 | Otherwise | Nothing; the wake is stale |

C1's wake starts a turn whose Stop runs the `verifying` table. A check script killed outright (`SIGKILL`, the laptop sleeping through it) writes nothing, and the `-late` wake still comes.

#### `FileChanged` on `wake/rotation-<nonce>`

Drain row W1, which then wakes the conversation on the current item.

**The verifier.** Its prompt is `brief.md`'s `## Goal` and the statement items, with fixed instructions to change nothing and to write `notes/verdict` as `PASS <sha>` or `FAIL <sha>` and one gap per line. Statement verdicts are model-attested: the `agent_id` check on the write reads one field, which a determined main agent could forge. The report says which items a command decided and which a verdict did.

**The check script.** `hooks/unattended-check.sh` runs each `Done when` command item from `run/brief.md` under `gtimeout` (30 minutes unless the item sets its own) and writes one result file per item into `verify/checks/` with the sha. The hook starts it with `perl` and `setsid`, as the staged retire starts its child (`stop-blocks.sh:833-841`), so it outlives the Stop hook's 10-second budget. It runs outside the sandbox, so a check such as `wh -- gtimeout 30m run_all` reaches its workhorse.

**The end.** At every transition to `done` or `parked`, the hook writes `facts.md` and sends the spawned-by mail before it asks the model for anything, then deletes `spawned-by`. It then blocks once to ask for `notes/report.md`.

### 6. The reports

`facts.md`, written by the hook from files alone:
1. Outcome, `done` or `parked`, and the breaker or check that decided it.
2. The branch, and the commits since `start-sha`.
3. Each `Done when` item: the check's exit code and sha, or the verdict line, marked command or verdict.
4. Every command the guard denied or approved, from the inbox. Sandbox refusals reach no hook, so the report has them only where the model wrote them into `decisions.md` or `parked.md`.
5. Each base task id with the item's end state.

`report.md`, written by the model: the decisions that cannot be undone, each parked item with the one action that unblocks it, and what is left.

The mail carries the outcome and both paths. The base session's mail wake delivers it, and its text asks the base conversation to mark the listed base tasks done, the reconcile step a rotation already uses.

## Breakers

| Breaker | Trips at | Action |
|---|---|---|
| Item failures | 5 tool failures, or `cs-task-failed` | Park the item |
| Item stalls | 3 Stops after text-only turns, `HEAD` and diff unchanged | Park the item |
| Item length | 40 Stops on one item, with or without tool calls | Park the item; this stops a model that polls forever |
| Verify blocks | 5 "commit first" or "dispatch the verifier" blocks in one run of verifying | Park the run |
| Run blocks | 6 text-only Stops across items | Park the run |
| Verify rounds | 3rd failed round | Park the run |
| Context | 85%, which a run reaches only when rotation is off or was declined | Park the run |
| Five-hour window | 85% | Park the run |

## Not in v1

- A mode switched on inside a running session; settings that hold only at launch decide this.
- Answering `AskUserQuestion` through `updatedInput`: unverified, and filling in answers would fake your consent.
- `denyInsteadOfPrompting`: it refuses the commands the guard exists to allow.
- Rails on the workhorses: a bare `wh` call runs with the host's network and credentials, and only the brief's `## Allowed commands` pattern stands in front of a push sent there.
- More than one unattended run from one base at a time.
- Unattended runs of an encrypted session: `run/` sits outside the session, where the vault does not reach.
- A status line or tab title for the run; those surfaces need consent.
- A guard on `WebFetch` to the denied hosts (open question 2).

## Delivery

Three PRs, landed in order after the drain rotation fix, each branching from the one before. Each gate runs on ghost.

### PR 1: launch, rails and guard

- [ ] Depends on: the drain rotation fix
- [ ] Files: `lib/52-spawn.sh`, `lib/75-launch.sh`, `lib/40-state.sh`, `lib/30-worktree.sh`, `lib/65-sessions.sh`, `lib/60-doctor.sh`, `tui/src/session.rs`, `hooks/unattended-guard.sh`, `hooks/unattended-policy.md`, `build.sh`, `install.sh.in`
- [ ] Change: `cs -spawn --unattended` seeds the run; the launch writes its files and adds the rails through one argument function that all five sites call; the guard enforces `run/`, writes into `.git`, the `wh` allowlist and the prompt allowlist, and refuses the never list as a courtesy.
- [ ] Result: a spawned run has no `AskUserQuestion` and no MCP tools; `curl https://github.com` and `git push` fail in the sandbox; an allowlisted command that trips a safety check runs from the main agent and from a subagent with no dialog; the screenshot's eris-shape command no longer stalls, because the guard denies it with the reroute and the agent reruns it as one bare `wh` call; an unlisted prompt is denied; each is logged.
- [ ] Unit: a suite driving `unattended-guard.sh` with raw `PermissionRequest` and `PreToolUse` inputs recaptured from Claude Code into `tests/fixtures/`: allow, deny, the never list over the allowlist, a `run/` write refused, a `verdict` write with and without `agent_id`; a `wh` call no pattern matches, or with a redirect or a chain in a pattern's `*`, denied with the reroute; a command holding the word `wh` in any other shape (assignments or a wrapper before it, quotes or backslashes in the word, a mention) denied with the same reroute; a command an exact or a prefix `excludedCommands` entry lets out denied, naming the settings file, and a bare listed `wh` call naming the program passing; a command an exact entry lets out followed by a file-descriptor duplication denied; a `Monitor` command held to the Bash rules; a call asking for `dangerouslyDisableSandbox` or carrying `allowed_domains` denied; a `wh` pattern that could chain a command refused at spawn and at launch; a managed preferences plist, a managed `enabledPlatforms` without this platform and a managed `sandbox.enabled` or `sandbox.failIfUnavailable` false stopping the open; each start's arguments carrying `--tools` with the run's eighteen built-in tools, then `--disallowedTools AskUserQuestion Monitor PowerShell mcp__*`; `cs -spawn --unattended` refused over a leftover run folder, from an encrypted base, and while the base has a run going; the shipped settings name `wh *` in `excludedCommands`, set `skipDangerousModePermissionPrompt` and `disableSkillShellExecution`, set `disableAllHooks` false, name the guard on `PreSkillShellCommand` and set the six sandbox switches false; a skill's shell command held to the Bash rules and another shell tool's denied; a write into a `.claude` folder below the session denied, and a session under a `.claude` folder writing its own files; a managed or server-managed key that weakens the sandbox (`network.tlsTerminate` included), user settings that widen it (`network.tlsTerminate` included), a managed `disableAllHooks`, `allowManagedHooksOnly` or `strictPluginOnlyCustomization` that drops the guard's hooks, safe or bare mode from the environment or a settings file's `env` block, and `permissions.disableBypassPermissionsMode` `disable` in any tier the launch reads, the worktree's project and local files and the base checkout's local file included, stopping the open; a fresh start of a going run with no kick ending with the prompt its queue state calls for, never the `/color` re-apply alone; a subagent's Bash call meeting the Bash rules and logged with its `agent_id`; the `PostToolUse` entry counts a call.
- [ ] Live: the probe kit in a spawned run, with a stand-in named `whx` and the entry `whx *` in a test copy of the settings, since the shell snapshot restores `PATH` and a stand-in named `wh` loses to the real one. The stand-in reports whether it reached the network. Pass: as Result; a bare `wh` call reaches the network and an eris-shape call is denied with the reroute; a shell write to `run/` and to `~/.cache` is refused; `--strict-mcp-config` leaves no plugin or claude.ai MCP tool; `notifications.jsonl` holds every event. The live run measures each item's local refusal and each cell of the never list's "Not refused when" column.
- [ ] Live 2: kill the spawned session's `claude` mid-run and relaunch it through `cs`. Pass: the relaunched `claude` carries every rail (no `AskUserQuestion`, GitHub refused), so a resume cannot drop them.
- [ ] Perf: the guard's added time per `Bash` call, and the `PostToolUse` counter's per tool call, against a run without them. Each fails past 100 ms at the median.
- [ ] Gate: `run_all`, `lint_shell`, bash 3.2.

### PR 2: the drain's unattended branch

- [ ] Depends on: PR 1
- [ ] Files: `hooks/stop-blocks.sh`, `hooks/unattended-check.sh`, `lib/55-queue.sh`, `tests/test_queue_supervision.sh`
- [ ] Change: the done marker, the stall and block counters, item parking, the verify stage, `facts.md` and the mail at each transition.
- [ ] Result: a toy goal in a scratch repo reaches `done` after one failed round, with `facts.md` and `report.md` present.
- [ ] Unit: extend `tests/test_queue_supervision.sh`, one test per row that can go wrong silently:
  - U2: a failure parks only the item, and the next one starts; U4 wins over the marker; U5 rotates an unfinished item and keeps it current, and its 3rd rotation parks the item; U9 rotates at 90% where U10 would park.
  - U6: no marker re-blocks; 3 text-only Stops park the item; a turn with a tool call resets the stall count; 40 Stops park the item; 6 park the run and write `facts.md` and the mail before any model turn, and `spawned-by` survives until that mail.
  - V2 holds with an empty queue; V3 blocks a dirty tree and the 5th block parks; V4 starts one round per `HEAD`; V7 turns a missing verdict into a failed round; a `PASS` at a stale sha does not end the run; the 3rd failed round parks.
  - V0 parks verifying on the five-hour window; V0r rotates it at the mark.
  - C1 with a matching nonce wakes the session and writes a failed result for each item a dead script left; a stale nonce does nothing; the `-late` wake comes when the script writes nothing, and stops a script that still runs.
  - An unreadable `state` reads as parked.
- [ ] Live 1: one real run on haiku with a two-item `Done when` (a test that must pass, a file that must exist), the first unmet at start. Pass: `state` ends `done`, `verify-rounds` is 1, the check script's write woke the session, the base gets the mail.
- [ ] Live 2: the same run with `CS_ROTATE_FORCE_CTX` set low enough to rotate mid-run. Pass: the run survives the `/clear` and still ends `done`.
- [ ] Perf: the Stop hook's added time on an ordinary drain Stop, against trunk. It fails past 50 ms.
- [ ] Gate: `run_all`.

### PR 3: the skill, the reconcile and the docs

- [ ] Depends on: PR 2
- [ ] Files: `skills/unattended/SKILL.md`, `docs/hooks.md`, `docs/commands.md`, `README.md`, `CHANGELOG.md`
- [ ] Change: `/unattended` drafts the brief, confirms the tasks, the allowlist and the network list, and spawns; the spawned-by mail asks the base to reconcile its task list.
- [ ] Result: from a base holding two pending tasks, `/unattended` asks once, then spawns a run that takes only the confirmed task.
- [ ] Unit: `tests/test_docs.sh` for the new flag and skill.
- [ ] Live: Alex runs `/unattended` once on a real small goal and walks away. This PR waits for his review.
- [ ] Gate: `run_all`.

## Open questions

1. Does `--strict-mcp-config` with no `--mcp-config` drop plugin and claude.ai MCP servers? PR 1 measures it; if not, the launch names each server in `--disallowedTools`.
2. Settled for v1: the guard leaves `WebFetch` alone. It reads and cannot push, and the threat model is a cooperative model; a URL that carries data out needs a model set on doing so. Listed under "Not in v1".
3. Do the workhorses hold GitHub credentials? If they do, `wh <host> -- git push` from a run reaches GitHub past the sandbox whenever an `## Allowed commands` pattern admits it, as `wh * -- *` does: the never list does not read past `wh`.
