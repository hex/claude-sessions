# ABOUTME: The deploy manifests (hooks, commands, skills, mods, and what past versions
# ABOUTME: left behind), the settings-strip filter and the rotate/wrap key bindings; build.sh
# ABOUTME: folds this into bin/cs and splices it into install.sh, so both read one list.

# Files a past version deployed into the hooks directory and this one does not:
# retired hooks, and any support file that went with them. Removed on install
# and on uninstall, wherever an older cs left them.
# install.sh and run_uninstall both clean these up.
# When retiring a hook in a release, add its filename here.
# The three retired lists only ever grow and none may be emptied: bash 3.2
# under set -u fails on an empty array expansion, and their loops expand them bare.
RETIRED_HOOKS=(
    narrative-precompact.sh   # retired: PreCompact cannot inject context (no hookSpecificOutput/additionalContext); Stop reminder covers capture
    discovery-commits.sh      # renamed to autosave-commits.sh (general all-file crash recovery, not discoveries-specific)
    discoveries-reminder.sh   # retired: session narrative moved to .cs/memory/narrative.md (native lazy-load, no size budget)
    discoveries-archiver.sh   # retired in v2026.4.7 (archive flow replaced by size-budget compaction)
    aboutme-prereader.sh      # retired: source-file ABOUTME-header nudge experiment
    gotcha-prewriter.sh       # retired: brief pre-write gotcha-surfacing experiment; approach was rethought
    aboutme-validator.sh      # retired: never-shipped PostToolUse-on-Write experiment from a feature branch that registered the hook in settings.json without the file ever landing in source
    command-tracker.sh        # retired: CLI command capture; @-included payload did not influence model behaviour at a rate justifying its context cost
    cs-logo.png               # retired: the icon source for the finished-turn notification, which the iTerm2 sidebar owns now (not a hook; a file the hooks directory carried)
    files-scan.sh             # retired: workspace file indexer for .cs/files.md (assumption that the agent can't introspect file sizes has expired)
    files-context.sh          # retired: PreToolUse:Read context injector that surfaced files.md token estimates
    changes-tracker.sh        # retired: PostToolUse change log re-narrating git history into .cs/changes.md; git log/diff/status is authoritative
    artifact-tracker.sh       # retired: PreToolUse:Write redirect was inert (updatedInput path rewrite is not honored by the harness); tracking removed entirely
    prose-lint.sh             # retired with the `cs -lint` verb it called; MUST stay listed, because a deployed copy calling the removed verb reads error()'s exit 1 as "violations found" and blocks every turn-end
    bash-logger.sh            # retired: PreToolUse:Bash command log cost every Bash call a hook process (~1.4 s), and nothing read the BASH: lines it wrote
    narrative-reminder.sh     # retired: renamed stop-blocks.sh, since every answer it gives is a block and the narrative reminder lives in stop-notices.sh; settings.json entries under this name are stripped and registered under the name it has
)

# Hook scripts cs ships; deployed to ~/.claude/hooks/cs/ and registered in
# settings.json.
CS_HOOKS=(
    session-start.sh
    autosave-commits.sh
    stop-blocks.sh
    stop-notices.sh
    session-end.sh
    subagent-context.sh
    tool-failure-logger.sh
    session-auto-approve.sh
    scope-prompt.sh
    session-history-mirror.sh
    edit-guard.sh
)

# Files under hooks/ that the hooks source, or that cs points other tools at,
# rather than files Claude Code invokes as hooks. Deployed and removed alongside
# the hooks, never registered against an event. The prompt-rewriter scripts are
# reached through $EDITOR, not through any hook event; memory-index-guard.sh is
# run by /wrap's memory pass. wrap-sweep.md and wrap-summary.md are the memory
# and summary passes /wrap reads: under ~/.claude/hooks/cs/ no slash menu lists
# them, where a file under ~/.claude/commands/ answers as a command of its own.
# unattended-guard.sh is registered only in an unattended run's own settings,
# run/settings.json, which the launch writes; unattended-policy.md is the
# system prompt file the launch hands that run's claude; unattended-check.sh
# runs a run's checks, started by stop-blocks.sh in a session of its own.
CS_HOOK_LIBS=(
    codex-hook.sh
    cs-resolve.sh
    cs-shared.sh
    cs-config.sh
    cs-iterm-tab.py
    memory-index-guard.sh
    prompt-rewriter.sh
    prompt-rewriter-model.sh
    prompt-rewriter-vendor.sh
    wrap-sweep.md
    wrap-summary.md
    unattended-guard.sh
    fence-guard.sh
    unattended-policy.md
    unattended-check.sh
)

# Slash commands cs ships; deployed to ~/.claude/commands/.
CS_COMMANDS=(
    checkpoint.md
    wrap.md
)

# Slash commands past versions deployed to ~/.claude/commands/ and this one
# does not. A command file left behind keeps answering its name, so install.sh
# and run_uninstall both remove each one cs wrote; a user's own file of the
# same name is kept. When retiring a command, add its filename here.
# shellcheck disable=SC2034  # read by install.sh and run_uninstall
RETIRED_COMMANDS=(
    compact-discoveries.md  # retired with the discoveries machinery; the session narrative replaced it
    skillify.md             # retired with CLI command capture (command-tracker.sh), whose log it promoted to skills
    learn.md                # wrapped cs -learn, removed with the learnings log; deployed only by an install from a checkout
    store-secret.md         # moved to skills/store-secret; deployed only by an install from a checkout
    sweep.md                # /wrap's memory pass, deployed as hooks/cs/wrap-sweep.md; /wrap is the one command that runs it
    summary.md              # /wrap's summary pass, deployed as hooks/cs/wrap-summary.md; its standalone prose critic went with the command
)

# Skills cs ships; each deploys as ~/.claude/skills/<name>/SKILL.md.
CS_SKILLS=(
    store-secret
    prose-hygiene
    rotate
    finish
    feature
    unattended
    group
    job
    write-as-me
    session-history
)

# Skills retired or renamed in past versions but possibly still installed from
# older cs versions. install.sh and run_uninstall both delete these directories.
# When retiring or renaming a skill in a release, add its OLD name here: a skill
# directory left behind keeps answering its slash command forever, and nothing
# else ever removes it.
#
# Do not add a doctor row for a leftover directory; it cannot report one. The
# only cs that could still hold it is one older than the retirement, and that cs
# has no entry here to check against; the upgrade that gives it the entry is the
# same install that deletes the directory. So the row would warn about a state
# it can never observe.
RETIRED_SKILLS=(
    voice   # renamed to write-as-me; Claude Code 2.1.227 ships a built-in /voice (Toggle voice mode)
    merge   # replaced by finish: integrate and report, never remove
    cs-hint # a mod (deployed under skills/ like every mod): the hint line under the prompt, retired
    cs-rotate # a mod: renamed to cs, cs's in-session mod (the rotate band, forced rotation, the wrap key)
    cs-chat-only # a mod: renamed to cs-filter-chat, which ships; it was only ever deployed by hand
)

# install.sh and run_uninstall join each entry of the three retired lists
# onto one directory (a hook or command file name, a skill directory name),
# so an entry holding a path component would reach outside it, and '..' as a
# skill would name all of ~/.claude. Both call this before they change
# anything: it stops with an error naming the list and the first such entry.
_check_retired_names() {
    _check_retired_entries RETIRED_HOOKS file "${RETIRED_HOOKS[@]}"
    _check_retired_entries RETIRED_COMMANDS file "${RETIRED_COMMANDS[@]}"
    _check_retired_entries RETIRED_SKILLS directory "${RETIRED_SKILLS[@]}"
}

# Stop with an error naming list $1 and the first of its entries ($3...) that
# is not a plain $2 name: empty, '.', '..', or holding a '/'.
_check_retired_entries() {  # list name, kind (file or directory), entries...
    local list="$1" kind="$2" entry
    shift 2
    for entry in "$@"; do
        case "$entry" in
            ''|.|..|*/*) error "$list entry '$entry' is not a $kind name" ;;
        esac
    done
}

# Support files skills ship beyond SKILL.md, as skills/<skill>/<path> entries.
CS_SKILL_FILES=(
    write-as-me/scripts/build-corpus.sh
    write-as-me/scripts/corpus-check.sh
    finish/scripts/finish.sh
    rotate/scripts/nudge.sh
    rotate/scripts/handoff-cost.sh
    session-history/scripts/search.sh
    session-history/scripts/hook.sh
)

# Mod directories under mods/ the installer keeps out: experimental, their
# source and tests in the checkout only. Every file under mods/ outside these and their test/ is in
# CS_MOD_FILES below (tests/test_install.sh holds the two lists to that), and
# cs -doctor's drift scan skips them.
# shellcheck disable=SC2034  # read by cs -doctor and tests/test_install.sh
CS_MODS_KEPT_OUT=(
)

# Mods cs ships: Claude Code function-hooks plugins, deployed file by file as
# ~/.claude/skills/<mod>/<path> (the mod's bun tests stay in the checkout).
CS_MOD_FILES=(
    cs/.claude-plugin/plugin.json
    cs/hooks/hooks.json
    cs/hooks/cs-config.ts
    cs/hooks/register.tsx
    cs/tips.json
    cs-update/.claude-plugin/plugin.json
    cs-update/hooks/hooks.json
    cs-update/hooks/register.tsx
    cs-mermaid/.claude-plugin/plugin.json
    cs-mermaid/hooks/hooks.json
    cs-mermaid/hooks/layout.ts
    cs-mermaid/hooks/parse.ts
    cs-mermaid/hooks/register.tsx
    cs-mermaid/hooks/text.ts
    cs-mermaid/skills/show-me/SKILL.md
    cs-images/.claude-plugin/plugin.json
    cs-images/hooks/hooks.json
    cs-images/hooks/cs-config.ts
    cs-images/hooks/picture.ts
    cs-images/hooks/register.tsx
    cs-images/skills/show-image/SKILL.md
    cs-panel/.claude-plugin/plugin.json
    cs-panel/hooks/hooks.json
    cs-panel/hooks/register.tsx
    cs-panel/hooks/settings.ts
    cs-panel/hooks/draw.tsx
    cs-filter-chat/.claude-plugin/plugin.json
    cs-filter-chat/hooks/hooks.json
    cs-filter-chat/hooks/prompt-ink.ts
    cs-filter-chat/hooks/register.tsx
    cs-filter-chat/hooks/session.ts
    cs-filter-chat/hooks/settings.ts
    cs-filter-chat/hooks/verdict.ts
    cs-filter-chat/hooks/words.ts
    cs-filter-chat/hooks/draw.tsx
)

# The cs tips file as install.sh names it in settings.json's
# spinnerTipsOverride.tipsFile: Claude Code reads that one file for its spinner
# tips, and cs's says how to turn on the band's prompt bars. Deployed with the
# cs mod as cs/tips.json under ~/.claude/skills.
# shellcheck disable=SC2034,SC2088  # read by install.sh and run_uninstall; Claude Code expands the ~
CS_TIPS_FILE="~/.claude/skills/cs/tips.json"

# The folder of this machine's cs records: $XDG_CONFIG_HOME/cs, or
# ~/.config/cs when XDG_CONFIG_HOME is unset, empty or relative. The XDG spec
# calls a relative value invalid; read as given, it would name a folder under
# wherever cs or the installer runs, and a record written there would be
# missed from anywhere else. With HOME unset or empty too there is no folder:
# it prints nothing and returns 1, and each caller records nothing (a path
# built from the empty capture would land under /). KEEP IN SYNC with
# _cs_config_dir_resolve in
# lib/03-config.sh (the hooks and the status line read these files without
# this fragment), machineConfigPath in mods/cs-filter-chat/hooks/session.ts,
# readFilterChat in mods/cs/hooks/register.tsx and config_dir in
# tui/src/session.rs.
_cs_config_dir() {
    case "${XDG_CONFIG_HOME:-}" in
        /*) printf '%s\n' "$XDG_CONFIG_HOME/cs" ;;
        *)
            [ -n "${HOME:-}" ] || return 1
            printf '%s\n' "$HOME/.config/cs"
            ;;
    esac
}

# Why a record went unkept when _cs_config_dir names no folder, for the
# messages that say so.
# shellcheck disable=SC2034  # read by lib/70-statusline.sh and lib/60-doctor.sh
CS_NO_CONFIG_DIR="HOME is not set and XDG_CONFIG_HOME is not an absolute path"

# Whether cs named its tips file, as install.sh records it: "named", or
# "declined" once the person took the pointer out, so cs -update leaves it out.
_cs_tips_record_file() {
    local dir
    dir=$(_cs_config_dir) || return 1
    echo "$dir/tips-file"
}

# Every file install.sh deploys from the repo, one repo path per line: the
# binaries, then the files deployed under ~/.claude. The web install
# downloads exactly these.
_cs_payload_files() {
    printf '%s\n' bin/cs bin/cs-secrets bin/cs-statusline bin/cs-subagent-statusline
    _cs_claude_payload_files
}

# The files install.sh deploys under ~/.claude, one repo path per line: the
# hook files (libraries first), commands, skills, skill support files and mod
# files. build.sh --add-release-hashes adds their sha256s to CS_KNOWN_SHA256.
_cs_claude_payload_files() {
    local f
    for f in "${CS_HOOK_LIBS[@]}" "${CS_HOOKS[@]}"; do printf 'hooks/%s\n' "$f"; done
    for f in "${CS_COMMANDS[@]}"; do printf 'commands/%s\n' "$f"; done
    for f in "${CS_SKILLS[@]}"; do printf 'skills/%s/SKILL.md\n' "$f"; done
    for f in "${CS_SKILL_FILES[@]}"; do printf 'skills/%s\n' "$f"; done
    for f in "${CS_MOD_FILES[@]}"; do printf 'mods/%s\n' "$f"; done
}

# The shell completions install.sh deploys. A web install that cannot fetch
# one warns and goes on without it.
# shellcheck disable=SC2034  # read by install.sh
CS_COMPLETION_FILES=(
    completions/cs.bash
    completions/_cs
)

# The events install.sh registers a cs hook under: the first column of
# _register_cs_hooks, which a test compares with this list. install.sh reads
# it before it deploys anything, to refuse a settings.json that holds one of
# them as something other than a list.
# shellcheck disable=SC2034  # read by install.sh
CS_HOOK_EVENTS=(
    SessionStart
    PreToolUse
    PostToolUse
    Stop
    SessionEnd
    SubagentStart
    PostToolUseFailure
    PermissionRequest
    UserPromptSubmit
    FileChanged
    CwdChanged
)

# Remove a hook registration from any event in a settings JSON string,
# matching either path spelling; drops wrappers that empty out. An entry with
# no .hooks array (its command at the top level, or not an object at all)
# passes through untouched, and so does an element of a .hooks array that is
# not an object: neither can be cs's registration. An event whose value is
# not a list is the user's and stays as it is.
# A wrapper whose .hooks array is empty goes whether the strip emptied it or
# the user wrote it that way; the filter cannot tell the two apart and an
# empty one does nothing in Claude Code. Deliberate: not a defect to fix.
# Prints the updated JSON.
_strip_hook_registration() {
    local settings="$1" p="$2" t="$3"
    echo "$settings" | jq --arg p "$p" --arg t "$t" '
        if .hooks then
            .hooks |= with_entries(
                .value |= (
                    if type == "array" then
                        map(if type == "object" and (.hooks | type) == "array" then .hooks |= map(select(type != "object" or (.command != $p and .command != $t))) else . end)
                        | map(select(type != "object" or (.hooks | type) != "array" or (.hooks | length > 0)))
                    else . end
                )
            )
        else . end
    '
}

# The Claude Code keybindings cs offers to add. Ctrl+X R and Ctrl+X W are
# "command:<name>" actions, which submit /<name>. Ctrl+X 1 and Ctrl+X 2 bind
# the engine actions behind the cs mod's rotate (or /clear) and wrap Buttons. KEEP IN SYNC with ROTATE_ACTION and
# WRAP_ACTION in mods/cs/hooks/register.tsx. install.sh
# asks once per machine and binds each in the context block Claude Code wants
# it in (home, below): the command keys in Chat, the chords in Global, where
# the mod reads them. cs -uninstall takes back only the keys that still hold
# these values, and cs -doctor reports them.
CS_ROTATE_WRAP_KEYS='{"ctrl+x r":"command:rotate","ctrl+x w":"command:wrap","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}'

# Option+1 and Option+2 on the same two commands, as cs 2026.10.6 bound them.
# iTerm2 selects panes with Option+number, so there they never reach Claude
# Code. Wherever they still hold these values, an install that binds the
# chords takes them back, and so does cs -uninstall.
# shellcheck disable=SC2034  # read by install.sh's _bind_rotate_wrap_keys, cs -uninstall and cs -doctor
CS_RETIRED_OPTION_KEYS='{"alt+1":"command:rotate","alt+2":"command:wrap"}'

# The jq definitions shared by the filters below. keynorm follows Claude
# Code's key parser (2.1.291) as far as the keys cs compares need: case
# ignored, control is ctrl, opt and option are alt, command, super and win
# are cmd, esc, return and del are escape, enter and delete, modifiers in
# any order, and a chord's keys split on any run of spaces. It keeps meta
# apart from alt and leaves space and arrow glyphs as typed, which no cs key
# uses. cs's own keys are already in that form. ours: whether a to_entries pair from a context block is one of
# the bindings in $cs, key and value both. home: the context block an action
# belongs in, as Claude Code rules it (2.1.310 warns of a "command:" binding
# in any named context but "Chat"): Chat for a command, Global for anything
# else.
_CS_KEYBINDING_DEFS='
    def keynorm:
        ["alt", "cmd", "ctrl", "meta", "shift"] as $mods
        | [splits("\\s+") | select(length > 0) | ascii_downcase | split("+")
            | map({"control": "ctrl", "opt": "alt", "option": "alt", "command": "cmd",
                   "super": "cmd", "win": "cmd", "esc": "escape", "return": "enter",
                   "del": "delete"}[.] // .)
            | ([.[] | select(. as $p | any($mods[]; . == $p))] | unique)
              + [.[] | select(. as $p | any($mods[]; . == $p) | not)]
            | join("+")]
        | join(" ");
    def ours: . as $e | ($e.key | keynorm) as $k | $cs | has($k) and .[$k] == $e.value;
    def home: if type == "string" and startswith("command:") then "Chat" else "Global" end;
'

# Claude Code reads its keybindings from its config dir. Inside an encrypted
# session that dir is the session's .cs/claude-config, which no other session
# reads; it links the shell's keybindings.json instead, so cs's keys belong in
# the shell's config dir, which launch records in
# CLAUDE_SECURESTORAGE_CONFIG_DIR (empty for ~/.claude).
_cs_keybindings_file() {
    local dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    case "$dir" in
        */.cs/claude-config) dir="${CLAUDE_SECURESTORAGE_CONFIG_DIR:-$HOME/.claude}" ;;
    esac
    printf '%s\n' "$dir/keybindings.json"
}

# This machine's answer to the installer's question, yes or no; absent until
# it has been asked on a terminal. The file keeps the name it had when the
# keys were Option+1 / Option+2, so a machine that said yes then gets the
# chords on its next install.
_cs_rotate_wrap_keys_answer_file() {
    local dir
    dir=$(_cs_config_dir) || return 1
    printf '%s\n' "$dir/option-keys"
}

# The startup file an interactive shell of the user's reads, where the line
# that loads cs's shell function (cs -shell-init) belongs. zsh: .zshrc in
# ZDOTDIR as zsh itself sets it, so a ZDOTDIR that .zshenv sets without
# exporting counts. bash: ~/.bashrc, except on macOS, whose terminals start
# login shells that read the first of ~/.bash_profile, ~/.bash_login and
# ~/.profile; when that file sources ~/.bashrc, ~/.bashrc is still the one.
_cs_shell_startup_file() {  # zsh|bash
    local dir f
    case "$1" in
        zsh)
            dir=$(zsh -c 'printf "%s\n" "${ZDOTDIR:-$HOME}"' < /dev/null 2> /dev/null | tail -n 1) || dir=""
            [ -n "$dir" ] || dir="${ZDOTDIR:-$HOME}"
            printf '%s\n' "$dir/.zshrc"
            ;;
        bash)
            if [ "$(uname -s)" = Darwin ]; then
                for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
                    [ -f "$f" ] || continue
                    if grep -qsE '^[^#]*\.bashrc' "$f"; then
                        printf '%s\n' "$HOME/.bashrc"
                    else
                        printf '%s\n' "$f"
                    fi
                    return 0
                done
                printf '%s\n' "$HOME/.bash_profile"
            else
                printf '%s\n' "$HOME/.bashrc"
            fi
            ;;
    esac
}

# Whether startup file $1 runs cs -shell-init on a line that is not a comment.
_cs_runs_shell_init() {  # file
    grep -qsE '^[^#]*cs -shell-init' "$1"
}

# Whether an interactive zsh or bash of the user's loads cs's shell function:
# the startup file it reads runs cs -shell-init, or, for a macOS login file
# that sources ~/.bashrc, ~/.bashrc does. A line in a file the shell does
# not read does not count.
_cs_shell_loads_shell_init() {  # zsh|bash
    local file
    file=$(_cs_shell_startup_file "$1")
    _cs_runs_shell_init "$file" && return 0
    [ "$1" = bash ] && [ "$(uname -s)" = Darwin ] && [ "$file" = "$HOME/.bashrc" ] || return 1
    for file in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        [ -f "$file" ] || continue
        _cs_runs_shell_init "$file"
        return
    done
    return 1
}

# Where the installer records a no to its offer of the cs -shell-init line;
# cs -uninstall removes it.
_cs_shell_init_declined_file() {
    local dir
    dir=$(_cs_config_dir) || return 1
    printf '%s\n' "$dir/shell-init-declined"
}

# Where the installer records a no to its offer of ripgrep; cs -uninstall
# removes it.
_cs_ripgrep_declined_file() {
    local dir
    dir=$(_cs_config_dir) || return 1
    printf '%s\n' "$dir/ripgrep-declined"
}

# ripgrep's own page on installing it, for a machine with no package manager
# cs knows.
# shellcheck disable=SC2034  # read by install.sh and cs -doctor
CS_RIPGREP_INSTALL_PAGE="https://github.com/BurntSushi/ripgrep#installation"

# The one command that installs ripgrep with the package manager this machine
# has, set in _CS_RG_INSTALL, with the manager's name in _CS_RG_MANAGER, where
# it puts rg in _CS_RG_PATH, _CS_RG_SUDO set to 1 when the command runs
# through sudo, and in _CS_RG_HOW the words that finish "To install it, ":
# "run: <command>", "run as root: <command>" or "see <ripgrep's page>".
# macOS: Homebrew, which puts rg beside brew. Linux: the first of apt-get,
# dnf, pacman, zypper and apk found, through sudo unless run as root.
# Returns 0 when this user can run the command; 2 when only root can, a user
# who is not root having no sudo; 1 when there is no manager cs knows:
# another system, or neither uname nor a manager on PATH.
_cs_ripgrep_install_plan() {
    local system manager brew
    _CS_RG_INSTALL=() _CS_RG_MANAGER="" _CS_RG_PATH="" _CS_RG_SUDO=""
    _CS_RG_HOW="see $CS_RIPGREP_INSTALL_PAGE"
    # No uname answers as no system cs knows, which has no manager either.
    system=$(uname -s 2>/dev/null) || system=""
    case "$system" in
        Darwin)
            brew=$(command -v brew 2>/dev/null) || return 1
            _CS_RG_INSTALL=(brew install ripgrep)
            _CS_RG_MANAGER=Homebrew
            _CS_RG_PATH="${brew%/*}/rg"
            _CS_RG_HOW="run: ${_CS_RG_INSTALL[*]}"
            return 0
            ;;
        Linux) ;;
        *) return 1 ;;
    esac
    for manager in apt-get dnf pacman zypper apk; do
        command -v "$manager" > /dev/null 2>&1 && break
        manager=""
    done
    case "$manager" in
        apt-get) _CS_RG_INSTALL=(apt-get install -y ripgrep); _CS_RG_MANAGER=apt ;;
        dnf) _CS_RG_INSTALL=(dnf install -y ripgrep); _CS_RG_MANAGER=dnf ;;
        pacman) _CS_RG_INSTALL=(pacman -S --noconfirm ripgrep); _CS_RG_MANAGER=pacman ;;
        zypper) _CS_RG_INSTALL=(zypper --non-interactive install ripgrep); _CS_RG_MANAGER=zypper ;;
        apk) _CS_RG_INSTALL=(apk add ripgrep); _CS_RG_MANAGER=apk ;;
        "") return 1 ;;
        *) echo "cs: no install command for package manager $manager" >&2; return 1 ;;
    esac
    _CS_RG_PATH=/usr/bin/rg
    if [ "$(id -u 2>/dev/null)" = 0 ]; then
        _CS_RG_HOW="run: ${_CS_RG_INSTALL[*]}"
        return 0
    fi
    if ! command -v sudo > /dev/null 2>&1; then
        _CS_RG_HOW="run as root: ${_CS_RG_INSTALL[*]}"
        return 2
    fi
    _CS_RG_INSTALL=(sudo "${_CS_RG_INSTALL[@]}")
    _CS_RG_SUDO=1
    _CS_RG_HOW="run: ${_CS_RG_INSTALL[*]}"
    return 0
}

# Prints the rg a command lookup finds, and fails when there is none or it is
# not an executable file: with no other rg on PATH, the lookup still names a
# mode-644 one, which cannot run.
_cs_rg_on_path() {
    local rg
    rg=$(command -v rg 2>/dev/null) || return 1
    [ -f "$rg" ] && [ -x "$rg" ] || return 1
    printf '%s\n' "$rg"
}

# Whether a keybindings file has the shape cs reads and merges into: one JSON
# object whose "bindings" is an array of context blocks, each an object whose
# own "bindings", when present, is an object. Slurped, so a file holding two
# documents is refused rather than read as two; -e turns invalid JSON, an
# empty file and a false answer alike into a non-zero exit. Only a regular
# file (or a link to one) is read: a FIFO waits for a writer that never comes
# and a device may never end, so one of those, a directory or a link to any of
# them fails the check unread, and every caller asks this before it reads.
_cs_keybindings_shape_ok() {  # file
    [ -f "$1" ] || return 1
    jq -se 'length == 1 and (.[0] | type == "object" and (.bindings | type == "array")
        and all(.bindings[]; type == "object" and ((.bindings // {}) | type == "object")))' \
        "$1" > /dev/null 2>&1
}

# Reads a keybindings document that passed the shape check on stdin and prints
# one line per cs key: "bound<TAB>key" when every binding of it holds cs's
# value and sits in a block of the action's home context; "misplaced<TAB>key<TAB>home"
# when every binding holds cs's value but one sits in a block of another
# context (a block with no context counts as another); "free<TAB>key" when
# nothing binds it; and "conflict<TAB>key<TAB>action" when something else
# does, in any context. A chord also conflicts when its first key is bound on
# its own to an action, which Claude Code would stop reaching once it waits
# for the chord's second key: "conflict<TAB>key<TAB>action<TAB>prefix". Keys
# compare as keynorm spells them. An action that is not a non-empty string (a
# null that unbinds the key, an empty "") prints as JSON, so no field is ever
# empty; a null on the prefix is no conflict, as it binds nothing.
_cs_rotate_wrap_keys_status() {
    jq -r --argjson cs "$CS_ROTATE_WRAP_KEYS" "$_CS_KEYBINDING_DEFS"'
        def show: if type == "string" and length > 0 then . else tojson end;
        [.bindings[] | .context as $ctx | (.bindings // {}) | to_entries[] | .key |= keynorm | .ctx = $ctx] as $all
        | $cs | to_entries[] | . as $c
        | [$all[] | select(.key == $c.key)] as $hits
        | [$hits[] | .value] as $vals
        | ($c.key | split(" ") | if length > 1 then .[0] else null end) as $prefix
        | [$all[] | select(.key == $prefix and .value != null) | .value] as $pvals
        | if any($vals[]; . != $c.value) then
            "conflict\t\($c.key)\t\([$vals[] | select(. != $c.value)][0] | show)"
          elif ($pvals | length) > 0 then "conflict\t\($c.key)\t\($pvals[0] | show)\t\($prefix)"
          elif ($vals | length) == 0 then "free\t\($c.key)"
          elif any($hits[]; .ctx != ($c.value | home)) then "misplaced\t\($c.key)\t\($c.value | home)"
          else "bound\t\($c.key)"
          end'
}

# Prints, comma-separated, the keys of a keybindings document on stdin that
# hold one of the bindings in the JSON object $1, spelled as the file spells
# them; empty when none does.
_cs_keybindings_held() {  # bindings-json
    jq -r --argjson cs "$1" "$_CS_KEYBINDING_DEFS"'
        [.bindings[] | (.bindings // {}) | to_entries[] | select(ours) | .key] | unique | join(", ")'
}

# Prints a keybindings document on stdin, compact, without the bindings in the
# JSON object $1 (key and value both; a key bound to anything else stays). A
# block that held one of them and is left empty goes, whatever its context; a
# block that held none is never touched, so a user's own empty block stays.
_cs_keybindings_strip() {  # bindings-json
    jq -c --argjson cs "$1" "$_CS_KEYBINDING_DEFS"'
        .bindings |= map(
            if any((.bindings // {}) | to_entries[]; ours) then
                .bindings |= with_entries(select(ours | not))
                | select(.bindings != {})
            else . end)'
}

# Which files under ~/.claude are cs's is decided by content, never by name:
# a user's own hook, command or skill may share a name with one cs ships or
# once shipped. A file is cs's when its sha256 is the one the install record
# holds for its path, the one of the payload being deployed there, or one in
# CS_KNOWN_SHA256. install.sh overwrites and removes, and cs -uninstall
# removes, only such files; any other is kept and named in a warning.

# The install record: one "<sha256>  <path under $HOME>" line for each file
# install.sh last wrote under ~/.claude, beside the hooks' .version stamp.
_cs_install_record() {
    printf '%s\n' "$HOME/.claude/hooks/cs/.installed"
}

# Prints the sha256 of file $1. Fails when $1 is not a regular file or a
# link to one, without reading it: a FIFO or a device can keep a read
# waiting forever. Fails too when the file cannot be read or there is no
# sha256sum or shasum to compute it.
_cs_sha256_file() {  # file, or stdin with no arguments
    local out
    if [ "$#" -gt 0 ]; then
        [ -f "$1" ] || return 1
        _cs_sha256_file < "$1"
        return
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        out=$(sha256sum) || return 1
    elif command -v shasum >/dev/null 2>&1; then
        out=$(shasum -a 256) || return 1
    else
        return 1
    fi
    out="${out%% *}"
    [[ "$out" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "$out"
}

# Whether file $1 holds content cs wrote: the sha256 the install record
# holds for its path, $2 (the sha256 of the payload the caller deploys at
# that path, so a file already equal to it is cs's), or one in
# CS_KNOWN_SHA256. A file whose sha256 cannot be computed is not cs's. The
# record holds one path per line, so a path holding a newline is never
# looked up there: it is judged by its content alone.
_cs_owns_file() {  # file, [payload-sha256]
    local digest record
    digest=$(_cs_sha256_file "$1") || return 1
    if [ -n "${2:-}" ] && [ "$digest" = "$2" ]; then
        return 0
    fi
    record=$(_cs_install_record)
    if [ -f "$record" ] && [[ "$1" != *$'\n'* ]] && grep -qxF "$digest  ${1#"$HOME"/}" "$record"; then
        return 0
    fi
    case " ${CS_KNOWN_SHA256[*]} " in
        *" $digest "*) return 0 ;;
    esac
    return 1
}

# Paths a removal or an install left in place because cs did not write them.
CS_KEPT_PATHS=()

# Removes file $1 when cs wrote it ($2 as for _cs_owns_file) and returns 0;
# otherwise keeps it, warns once naming it, adds it to CS_KEPT_PATHS and
# returns 1.
_cs_remove_if_owned() {  # file, [payload-sha256]
    if _cs_owns_file "$1" "${2:-}"; then
        rm -f "$1"
        return 0
    fi
    warn "Kept $1: cs did not write it"
    CS_KEPT_PATHS+=("$1")
    return 1
}

# Removes the files under directory $1 that cs wrote, then every directory
# that leaves empty; keeps the rest as _cs_remove_if_owned does, or as
# function $2 does when given one (it takes a file and removes it or keeps
# it). Returns 0 when the directory is gone. Names come from find
# NUL-separated, so a name holding a newline is judged whole.
_cs_remove_tree_if_owned() {  # dir, [remove-function]
    local f remove="${2:-_cs_remove_if_owned}"
    while IFS= read -r -d '' f; do
        "$remove" "$f" || true
    done < <(find "$1" ! -type d -print0)
    find "$1" -depth -type d -exec rmdir {} \; 2>/dev/null || true
    [ ! -e "$1" ]
}

# The sha256 of the files cs deployed under ~/.claude (hooks, commands,
# skills and their scripts, mods), retired names included: every version
# committed before install.sh wrote an install record, plus each release's
# payload, which the release build (./build.sh --add-release-hashes) adds. A
# file holding content listed here is cs's even when the install record that
# names it is gone, as after ~/.claude/hooks/cs is deleted by hand. One
# sha256 per line, sorted, no repeats. Content committed after install.sh
# began writing the record, between releases, is not listed.
CS_KNOWN_SHA256=(
    0007ced8c46eb1ba6a56c5102f144c3bdf4f7fa66537eafa79cdcec10ae04935
    007fe70b85b0e2dcd341109783f086804bce8b59987df6f67bc941782baef1f6
    0085db8f4d6ab90546e82fd7e80de6d51c1478debc7b8177d1e5a4dfd2130381
    0100adc92245b2911edb0d77cc230a27289aeaeabfb6129552783d2c23e68d11
    014182f33bc549250e76d9cc635cd767d058f3cddaab2459ea01037a09301431
    015576e2388195a123cb8a7a0cf3589b10d899f641af7affb566d370246c29b4
    01c7d4aa68361f5d54bdd1c647bddb73f1e822f67ee35a968250ccce95a2bcb3
    0202455687b8c8a584cfc1ecf0439de03e8f70fcb0062e479484fdfeb4b83147
    023f9b1e89e8b5762435004a7307da0cec17f0d3cc11d7b2a01d596553f464d4
    025f4821769d0e149680bbfbe5dd69d4e471530a25de6a5699516e3d0e873c79
    02e57aae18a75e92932a08ce8fa2547ab179c0d6fbe8cf344c1498258aaee7f3
    0304ba31d57c74adcd5405e163235489dea1c81b0a662aa47eeb9cd199d7c817
    031d1f1d3bc28b555ef2dcb0bbdd57df2d5819b800a01d0384d017335d299d14
    0321362c2f76929b668bb632546f2a2b9e1cb36b8f120dee5ed03ef891fc5114
    040a8e113cb8bb934ee9dd46c5e9009b218becb0c1d242e197d027aca21b3401
    0428a8eeb58089c168c6328dcc436de9cbb39257c6d67fcdfc8a8adfcd6269a2
    0482cb10fb7f9b2b7414be54b7cc06be725c213e641baa506ce6e7edc5055bd1
    054454213cef99daeec0a56bc2b39496b7044e46795b0fca29be59101941e18a
    05687630e164cf75b205a5a2db9def56e2342aed97f50f6171684138fabef2ef
    056886a6278fe7f88bb706abab1132f87055f8fab2591cd8ee40875c6f54539a
    05d95894ecbb41b2cd8b53465b976b3b9f5838c9da2aaaa56ab0f9314173e192
    06030c70725f932051685ea087391c9aecd958d512190c366b34c82f224686b9
    062dd1b138c5f95d6c745b000085c369fc37d93193282ab885098f07d822514e
    06cb1ae8be084113c75115137fe0edcfa9b72787f22b70ea13fcfd6b402ad9e8
    070e20400a0c27afacf9ecc037dfe35458a2f846a1809dc2e38175933cc71657
    077589127bb7d01ce71f48de0657ec9982732d075856603477fe6696d4ac32e5
    07c84d915b672a437515ac5f8a9f8dc889f91be6b59457d63c925527c5f5970b
    085c01996ee39e1835df4de94ee2b26f94780607ea2af0d1eccb527d17f9ac26
    08df61bcc17a61d45d8fabd46d05b1e8ee5dc39d23b788684a13d5854b08ee1e
    08e07ff51dfba6a4bc38028156c2f22d50fae2635afab840f63a872347c5c62f
    08f416f3d67c183d466d02f3909c79f8cc00da9b9a396d3cafd77c438f33e898
    08f52948b12164d62fe277241d17e3cb5e9b3d0ee2ca9a858e80cd0162dee7b6
    093947b03dacae2fe103c4c41757cf908201312b9ddaacdb104736dffea97131
    094e763ec30c7f096d19de5e4058452d958e1b9aa16a7292c2f15a8291c5615a
    0974dd01895f06c0bd3f8dbb90d89cce9bb8143ef8bc68b90c262e8aac633692
    098ea3d3b5965806d5a4b57e5163496fffe0ed32a6e7d3041de38650ef597905
    09c0b31012936f2f8b08829549b33c35ae8bb76bbbfa3d16cb99306f9e5a87b7
    0a7693d12a8eaf4852f68b8022494f2fb44507352324c18ba21e28a702c990cf
    0a9ec3757fa5a7e88aa3a6b900e647d0c32f8c494277985704ca4314fd406fb1
    0b396877264f71e1fe8df9f5593d67551d883891218dab902354768c2e2cacc1
    0b823b29bcb59ec3afa7ac718ed6f8aa283c0e07ed665d0792dbad989606cc28
    0be35ba2e55dc49d4af2b48b84596201f4acefe43323ee6b4adcb187021e67c8
    0c624924c224fdce48f9552f25dc5d1f98b9f7b658a4eabbdb5248d361c4df7a
    0c6e9999b32befb4dc6829aaa8da394905917c5ed543a65bf36969e942f5b31c
    0d304935cf53b79ffa4fe35b1dc2eb7d64952f40f4bb632f642c494760e7ab9c
    0d3d60f2f308f236b2561f56ca0f1de1ac872b950a3c81de7ceec9080ccd68b3
    0d7b28c0e06eea53144a32cc5da08950353f7d77178459342e73162709a9c820
    0d88656291eb6078b08187204807c72bd926b93c360041767cdbc26e64567353
    0df2fc779a4db019d983d6db8da4ec2be7603289be08273a9f503695b5265e72
    0e586a783f0f533b35bb89e49279ae91299499be0a662a69be0c4adadc18e96f
    0e799629448d7f631d416cd04d2a63b47aa4e75abfe14a76948d2e18cf2bb8f4
    0eb842afa385a746c64a058cdba8b6682291ac33d2330c587e9bb1fabdd667db
    0ee1e60311e2ba12f20af360252e24fb57f5b98ec05869c55ebc6d4c44d10a34
    0ef497b7edec0c278dc410b13762739f84c3d3fa49e8edf01e22f3ba9618530d
    0f1e182b3ac2d0455eca7b4c796cbe8a0e7ff466e6ac72eaaca7b7f17226a445
    0fd3e92677d367a1a78108acbbe6edea55272646583ccbb9f4ad94d868df58ab
    103439e73af5175eaa55293ec22eede314f7223c080e5e46a3bdecfb4ff4c472
    1047d832a7287d8c719c92c35061b69ba7840469ac8f537ec4b19613bedc4b37
    107fb0561039282fa7c858037a3c368000b35c9e717ed6fc0213949f6c59fb1e
    10aa9a48cf58dcb6982f7dab143fc08b2a48b4ca9b1c655ef90dd25aae1f928c
    1107b6a28dd6b75e3b0231ce0f986692f67de1867f9e93055f2a339e37d71a16
    1122a693aacdcdc34dd1fcde1096da303d22ec5ebf4875bce3b81f31b6c642f3
    113f23badc5b50d0b902b47f9814935335a2b208b8bb909ad85a9a25b3f93628
    11611d7d730cbaa0730ede5ab968c4c1a757d3b6db866ad3422b00bce97e29ce
    1237e35391769ac8ee3284a2203f37287bec86257907d732b6f71d4e6919eb00
    123a9a1e3088c85e89f541d74b69ffa98c9943e2224a2d952774ceaeba528254
    126df803fe1adb9d53327d884bbb3c9c2585b7fac2262abaf8521768980b778b
    1277de4f00c78fcfb13aaf8a40461fb6010d0022d3576bc0af4e59415cc024c9
    12d02893d6f2e95a06e13a700d0dda495acfd503c555ef20280d12974614aae8
    12d9604997a1b72088df338d259fbb475c13c3bedb0b611d91d50ebbab2914c5
    12dca7f6d02f19f75865fa2f6e91384a5c8e727b0962e269a6adbb491a95971f
    12f652d5dde509f2d6ed9922153210509e1dc3a809a6fe8abaca8d429b9f5910
    12f70805836b5a2f74001196f27c3725a915d4526a931af3f1efdac39238b34e
    12fe62d3e76ace5f5fa96cab0abf9c8822159640d0ac8b7d23df77d7f981d168
    138cb03c6210ee1837d6599af471e8a3a179564aeea2c093f0856de524ca08b8
    13910fa0d6ece796a56ece9b9b21a43a41acc4a81c70ce45bd9bd5d4ce80d82b
    13dfafa0db3d8dde0c3151bda6888b3fbc211226fac8b89d1c74579e92cfc1c0
    13e145d35e410c22963e961551e3e5f2436389ab8ced6249b3748ab1a4b6966b
    13f387cb787f4b66110cad8aca438be122dec035a88dbcfc13e6ae533c596216
    140c660ed4ef21d7891e58bd751d60d3d710f2c5fdda95c05552ad26fff25921
    144391d7d2df6a89742528729ee8da1e51063b3783023a656571bec0f2235458
    14f5ce0ead8854039f2dce9b29b678f1c1409301e97124317ca2dcc0b3bf0570
    156cc6b527ca817cabb25a18dbea76c27535016ce678e22737d693706a98279c
    157f392e27942f2c2ec42a84b88c7d2dc2fb6190ebd9ccca94333b892442f6cc
    15cd2366d0f3ac31853b22ac49ca06701ecd09977f5aae54bf9c719843556825
    15d4f998c94b8a676528d112b51a790ad73d784e7672b88fb4dd0a2c395c73df
    163319d23f7268b16303fb50532222d65649f2c23b931895933b0befbc757c23
    16e06e61bbe3bc249795f018e494cb3f4a6b4b841b8153bcbcc94dfa51593db8
    17318e4bdf2cb936c9d61ba75e515bf01b1a189f7926299a5dfaec0cff14e995
    17c130c067f7138bf4a665348573684b6c18e72a8d85b18ad7da51b309eb8fff
    17da2be16d499abdf6c3b5ce664cb0d5088b63b4ae08a98e256c25f82f7824f6
    17ded962d4bda355fb9f4c6e3707aab94062b42361df695e79a6e1702a8e8cf8
    17e19c42b55f4a24e013e18312358434df36f47a13e53fc3d666a1f9b7f2ddf1
    18085843c79b110297389053a94799f8beff5d17cb050f99e5b7b252ca52f7af
    18742a86e7b95212570fef6da45af678b70f87f40b60fd89b72b960e30b1bd81
    19054cea6cc33280d342a7aa4955d66a62c6ff433424ccca18fcf4f6a8ddb070
    1994852c4a8f4a227257997a002c427e892b88187276c14cb9274865a0121417
    19c0aa30798f8e960021ee9b1d9ee961f099c5494664b6b7d15bfc2cdeb9a943
    19e13d7b8bf453dd6e96e966c5ab4c51de5bef359b8966f5195cb4db51863044
    1a21027dbee067df945cc17aeb245d7073bb5a2e9c9ef6b0182148a8976a1456
    1a25e8c42a5002f8475847ed27895c542653f18685df1b6db2003c7681738776
    1a5634fd3257aa635b46cd6a3a57c7fb3dd4f69a2e4ef4d24cd1f767c0c5d7b2
    1aeb49db67252dc8eb17c276a5913255da32b7bf4eeea35bd78f78866af9a29b
    1b34d81278b6b20a0cfdb6bb8bfae18510057b5bdee7e4ce165513b9716f5ba9
    1b4169fa144f6958dee9010282c15289aafb6898ddb06807777bb0129d4f9532
    1b4544e54e867948ddf52df6a22e489586f886c752d91e0fecde933fa6133d26
    1b5eb88dd64272285498abb1e4589213141d9f1a6d9a3ada0feec2ea5535e359
    1b61028cfc4fbd2dc3e3ba09220775cdbdd0acc64d86419abb8ca75ae3b25a60
    1b8afeb622f6370e078cc2631d8130b8d896824061cee4e98af49c577985d3d4
    1ba7880224d7964135e4ff966a7c3c33a43ee4d4c7d92f0759e1f0b368155493
    1bf9166dbb0a3c50b2e99ba263d0ac37652c17bb0fea36d2cec96496c0651ff4
    1c1110bdffbc5fc25f57dfeb68f8ce29870fb03a8471a9b68381927dde2f670c
    1c2ed33c5b21f19caeda9fd239d8771586da11daaff072fa9f0e884b7dee912a
    1c6c5a55fc4180b0afe33b4fbb930de2db8c251d1262b1c7916c11f20a7951db
    1c732abb24f0b903c28f080ea41e47f08fc61236179a2ada559d6deb3d438604
    1c81fcc9e38c9ba2cf78eb1888cf5dbe2db74657bdaaa0be316c4a88338af819
    1cab80859bd4342a591d3750029109c4e8e2ac434b7e4c48eba692698cbacffe
    1cb25088f0d411830355c81cdaa0a7137b70eba4553b2f68fc1e9db80610ebef
    1d9136791c90efc9c107725dd1b2222877dc956f12d4add436639abb37cd968d
    1d9c4d596a3188b8d6479165b7a8500765a3e44adcc573fbcd700579dd91a3cd
    1dc33aaf1e55152ee02847065c4036c10ed41065d2a5249c624dd90733b9824b
    1dd82c43b926826091bbdf82b05384ef1dbaa8a5483108442ecae6e9e3ebc629
    1e4acc72345786a71a0b5a6ce90f548244461d58e62900f63107f23f14b07844
    1e7c8bad72a05236a0e6f5105ddda4c039cfb32968be3201632e87b3e60770bf
    1eaad7ffaff943e06f5457c37298ad8ecf49ecde58a09ee39ad9793febd051cb
    1ee148f2a662c70f25f7a76d0b38ce0a613613c738a77f54d48b5691a738a083
    1f549cd11c1de9844b5be3dd812915d980eb9dcced03e2ae3eb14ca079551b76
    1fa475982564ec70f12bf5295b874989dd95f89224f27bb6be4854cc5b8674e3
    204b2d932f67a7466dfea7693788be0f3d58ff4da4e5c28aa7672320cf159290
    216948bb2f857258ee53ae78e60e9d7df32ab01f6207aa149688afa9cc3f3806
    21988bf58bb6fea15c6435445f4abc3a38f4c4a9a7db78c4ff4797650709ba3f
    21fb7eb420f27d31852065fadd4e5c95d5fd1a5f3eea492c36e90fc9b850571a
    22004c7b13bf5e590c5fa6ad503f4ecdb7f669716d3040f31ba2f1e44d98fc9d
    224d290a440af47aee9e4a9f5da3c3171d7ef552cefef4036b3f4c795cdd4941
    229c045e7c1697f687ebf703a12d38df7e92bd8676dc20ab8025679ad668aca0
    22b71e41908561041085211dcfada4593909edf0e20955ac4a807c46c5da216d
    233ad86d2c6058aaea27f70b72a53721e5a2c4a3c4c92dfe3e1bbd2abf631767
    23b8526bb1c0a29dcc6c5d3de88d355c7b02deb6a775815cde0087a20c751706
    23ee28d8639dbe0fdc8ea1b7c528f9a322c6ac278e07b64778b5f1cf0ee6aeed
    24238fa2c422635fd5cda72393cd42f6d6be5701e80193d1c26559373f2805d8
    24562bb8bd36b92883e5699ba1135a2ddc97c55741dc3e854b178903b5a507f9
    248aa2d2ab7386bc5fac4426a0a7d0bd9b82fdb38cd6dce8c354dbf7c2060daf
    249fdff466059bbf8ba3075e46f659c75f575954708b3b79a84f32c9efcc145c
    24a173a7705879c5f7835e7154a6b694a6ba23320e19ffd8fbfa7e15506d2a39
    24a1a5e44a2a88a6444403d285649d2118da68d88c168c5bf32ad36aa2497306
    24cd5b852e02f3471d383f9adc7c6e9afd587bd22f9300fba097ca1caec367d8
    24ce7ad83c765b019d8861c82d13ed6d50123f22a6efe3ef7731295b8a785414
    25080167ef4783fed0222f082b84198de3221332062cf651beb0f6ea66a7239e
    25188aaa3e7d070f75c2f1b8bbdcd1211a27c4cce1ede9e0d294d8bbfcdd698f
    2520a6d54d75e3e9f1768160826a8b9f21e38e2234538cc62e3ec6337008fc28
    2585266b55ab05e201507ac292e817b5ba14f84419a6562e761c520b995c8aed
    2596f76eb666c99280e3217311aaf5637451451bfd869fb6d4cdad19c0a41341
    2622d7683ad84be61cfe3a3504f375c3be3b840f0127215b4b6e6020d170d813
    264d8b4032bdf68d46e27a91eb7eea99de6dba23c467f41b493910497c3139fd
    271be4bc1607706ea82ca610eacc49d7f527880431a24a2a28d03963f3212c91
    2736fd914673827102dd9e1ec60b1c385d8cfef56bac3b8579fde953d22fdbcb
    2768b7ca1b4bfdc449930f44a2867ee5df624997e24e82ece1bc3746c18641f8
    277e14fe4fa01102a4f0388450a4962de4691e0a1cd62cc792d9b51b9313030c
    27bf48da5012a0cf9fc67277a53b70e527d23669c2c6d2a5524eb8e927225934
    28473fdc38b8fad0b9e9999840c67b602a77ebd0f2e476b18b8946eb6cf46cee
    284d10f448552e896b17df6e2b74e71a9c0fe494c5c5509f945590acfe8fd476
    28664088be243080b706804caa305b5d58a0b35466f1c84af8f9b2d29428379a
    286958e5c6e7f9c436c6ab384b5bf007b35a2b3cb30a63eb0da74e7c57c0d874
    286f75d0b3aa3871751db2d3b6d5590b8e1c28bac58ea993f99d06e0238539cf
    287bc6c368e8b625db8ea12e78c6f4ee7268aefa9cec4d3fce563ef56d20ca11
    2914a0ed30fbf76b9e362151ac3abf7137b10e52ed81257839683f995f33f0d7
    293b6da5250820f2247d1ba122cf4c732f0e987bc80cb8e7fe3500917d4f373f
    296ecfe833395f88e4a5eff36f0ce39267f51bd33abc1329295bc9b5871e9b42
    29ac06fdebc523b5c2a4de15dcf47e47a486f4c043f22615172318ba80714b51
    29b05b58ef8049d9a36a75af3d747c15fa7bcd5b9fed9e65558e78d78441e2f1
    29e7abbdc826263d5bb62dc1d09cff7c90b7a21a13ddba04116b9dd4de9e48be
    29eb3da7cb839228b07bd6ddeb35c551b4ec0d42633b7fec9d68f0b81626eb60
    2ab644f66e9ef38772c7e8dd195f198f183f4b985fdad6b3ca0c7660208773d1
    2ae3d6cd2229f809fae6682aa6736afbf4ceae98b652c7f9949a3ea6554d5900
    2b00f626623f3da472b4c9616bd76e5a2a5299ec023b774c31cf361d48c2d228
    2b0d7ce6873d4b62ca3ed52d5f6c7ffa98bdeda7e9bb5d393e70ab516b943cd7
    2b30c9ecc0cbc5299f6a30acc1ed7529eb9718599c63eb681496e47b519276f7
    2c31f90f9bc790547ea62c2e3053e04f0e0542d1ae2a0fe098ecd0e71e380b8d
    2d24e2758eb1b80a3173dfc87fe4c2b82ca01b028bf8c70791279a6ddc97c99d
    2d6d4b92f875441b5df280e799ec258bae747d24c069cf5a3b05e0ebeebbd3a3
    2de438e2b927432c2999edb5145734e852a3844c3bafca4b14257cf703a38e93
    2e36662820f6fe8d93d36d1d58ae65d908f8fa3a7a29b99111a016f4b79ac966
    2e5bd54fe0d202640d647656e61977285d892323a4deba69c3cfaee87f4aa424
    2e656c7cd75e75b3c6298d7658c78eb445b5f74f1c2842c9256d2ae10ec05da1
    2eb337dfcc6a7b574d83b72d6696b4a5e6174e36cb629a4080151a3371117b84
    2ed9473378ba6ef8a6dc90fbfb85bd3b46d4b9d0af9add56be2e079a7290047a
    2f14a322de3390618f9479443f94d9beb906b98b2776297c87c28b3b37196169
    2f256672f347530bc6824c8bc2e6a9f0272dd08b1839e198eff0e1b3d5a787ae
    2f858fd0587edeb5f6e3bbbb6f57c825ed7575494ac34b2e20fd54a8c941e771
    2f8d4b45beddd0b27b050f1c2eb08ebb25552b4dea5f33b9398318a2ef636985
    2fa96af71094ce6e314556165cb9bed368024605086804f57f4c98f790a26c6b
    2fb334068971d9ac2a8ce9a18c649ff37d7cd9bb298bcb62fe476b1a831a63c9
    2fb75a9069d6e74efa48e4cae5e106b9540362d5cb92ac0ac6c8b956a0ea9b86
    307b5f46cbbadaef9748123b54fb3fdbcfce1bc098a3dfcea402b382dc903a5a
    30c34245829beadf46ad44eb35a0dc52879012aeecbc4140a21dc60dc501ded5
    311c5ff675f3a3292c9ebaf220a72ae1544d9bd08a1d0b17fd692b383866a7d0
    312732cd58116d8f34791db068d8709bdc045f4a361400089ab9f0d25bae5ffe
    31a4e95f517c28fa17d68f731d8adaefc5825872c654ab63f0d04d2f963e109c
    32546a235493972956a6eecda433e4406a10b97704347d12251c4b2b3f7ba48c
    3260a5c69fbc3867fd46c2e56f1821227aa1c6135dfe5a9f8f0749c2891c30d6
    32668a6eab6bb8b57e7bfec1b5cacb4a51d877daf961f629bb81dcd0194266f5
    32ab4c327fd1ac808c74b9caf2d3797fd7171eb64c071ee8792b62d3ec067bf8
    32d85a9ffe8461feb9e4dc5de640fbf12ed16c7d53918c7929ad73537ddd31d9
    32f0b66573299beb28f2f59f2c26c3495dd74fc2990fca6d5bfb9e50caba4e4c
    335f11e1e5d002675b4506150b747edffbe71a8ab0c995de86d065e61c734b7b
    336f7d477e1a0bb204b2eac4c460b5e67dc6486e7b6c161f23733b3e8eefb9a6
    33765ffdfea558eb43dd6130862af86362c2d8bd39643bc470ae2e25ee31d54b
    33ba7025ea84d6fb0349e58bd2669b4da34247f1544b626bf33c4f30dd79cd73
    341545358509061f3ec9906cebfc6e47f0c0fd9ae411c4fcef4c07b666cf14c6
    343016f4d62029a85cfae3c0911b8a7a2bff99a31bd868e04ca83ec4002d6f48
    3449835309c77b8b3cb7f1023401591e38cad230ae124161f1cde2b7bbe6e798
    34f6402e2f786213bbd1c4222e2ef187f215fe2f9fdfd49d28d205467f1abdf7
    3517c4d85ffa8710da326661e65bd3eb46d84f657fb723c0e562bc5c6a33fc08
    3542f04b3400bf34cda2ea3ceaabe135ee36c3c7e4c82bf745f0637ff57c2ebe
    358488277d27eedb52eff8242c4a02a998b0d5d7796312b9d3566d3a6c846e84
    358b975281d1221ba77d6a44152731a1acf510c33512b16e65ebde9c257a7737
    362767dec9cf96deb73561b439889f9d452844b9173081ccd3703aaf288a8be0
    36e3dbc1780e19f402172c9fb7e973d6c844244cd8a0b952a109de60aeba43b1
    36e42e481e58ec04544c4e61f9aff5e3a4c84b4e4ae8fd478e27ab1ccce4eda6
    3743e8581c2b86361fe006929da1662571bf89b4bf35601684c86d2ad8cc6c7f
    377026e7b87462e407b6f03179a40a51006005539466bd8565fc0a4171fde619
    379e5e1d5bc919236890c85ec5372c9bb07e4be0b991fa95aec4623842d34e6f
    3802bae45a3ab2f19670dc050dca4b27a2e45bc3f207229e826521e38beb9c0d
    38552b36244dbfce8e579f9f53f86ff66f5e7661414b73498db2a20446efd7a7
    38d26f03a61dd4e8e73cc4c04bbf48f7fcef394fd6cc994760120d9ec3b5a84a
    391b390a23a2aef59c69c976e271150a07b534f9d7fea095008e3f64c03c7fdb
    397f71caaa863ec6c1659a24a88f2faa1e824a05ce2a6c386e15586e535ae7de
    399c7df8140efa2a67824693fa2e90c720ff98e00a72575243223c7857692add
    39e94a5b98088ed150d91f50de425cf9ab5d32c6af34833207bb19cd2e52a066
    3a2bd4a3d88bdb4c72b4a85d24120742fdb7fd81a16c610262d529bebe851d94
    3a713400ba0a7d845fc59cfc97f9895f7ec36a5dc255435b22c5b4b5a3a3ac17
    3aa4385f65c2de8251df196a11907412ea44668e2ff64eb618f69a54cc6df091
    3af9dda496de47065b25d7e66bc8e5ed470eeea99b970f5764204ff3d14024be
    3b3164ac89cd9aa56b926debce880e0cec2726bae2c8ee7f5f98b1e73e1420df
    3b39c67b7c88f598024388340b97f282539a91250add1ed01b10a49efb37b68c
    3b6f9dcee73020f87d2738ee08eeaeb9eb6f88d6c8035ab340f3189aa6aba3c8
    3bb05d1f53a22286fe02a4eedc1ce2ff883a6fd529e4789b3f097c09d1e679cb
    3c03217bc75b895b18af2d4e86694e113f4e7c81b8dc1fe2fc39db3f0270190c
    3c1bd37c45539d05f44ac13fc16b615ee7433feb93dec304eae2baf80b139fb2
    3c731007dd402e305673d021c5e87e5918abd671b18e54707f5bb9484608a96a
    3c8a14cb4a25e968b2863c654fa3116dd2fa73a693b45590e32815b2e8c9d506
    3caf5cef053642d036aa5191ecd53aebe98b5397471e3267ddd55d3d3ef10a8a
    3cc7ab170b8049e4faab9b9c3927e97862065aed4a1566a425c2466a894b3f67
    3cf215125547af6a5827707a090e70d2d3fe9f9b459913dbb8efc9c418b95384
    3d4785117e0aaa510d67bd5e0ad63c0a67fb4b37b78b6699797a862f08d5d6e9
    3d86350a1435fc1d6bd6ffc8c1c3a799134ea23585ae99856e9ffa412c714139
    3d8e2904d6cf437db11191200f442ecc30711aec490924205e57cfd5cc0c4257
    3da261996d10561cae6a12e7a7cdf44ab4cb8a5c6d96b5d7c6de9ea9462f9fed
    3dc17bb99560802f3257932ce64b7c6186f160e53ba884dec52394ca83890f80
    3dd4d548de914371e709655b353b303c6e290f7c42a99ce19a6ee9f1ea7cf614
    3df2e20f640de9b099a8c5c6801a06260d3916a2b94e55c2519e47ba47b1ee4e
    3e1a556e756c0fdc07b9d0caf6944d5f09403f313a79ee75a852c0790cec438a
    3e7a61a2fdfd10fbbd9ffe90b283ea62b2c2775c1eea0052697f31a8a74742e1
    3ed00e68ac1111cf0db71f672e97f68b89cf98725e617ba7ba4915bcd866ddd1
    3eeac7bb07e1ce70889cdb5dc1cbdfd16115390ffecc414a699ce99166dd40b1
    3f08e5d65530b3d1caa8c70c417b0f8c7a11f489cd41752ce67ef5bb3fb069c8
    3f2356756760f7e9c513a6d66583c038727f68c0df5bb8dcb8ceb2b53579c944
    4020c115666453b992fd188e42b785d756478143b7624d44b7f6f1127eba5b12
    407675c29dc55bd1537b3b271019e0aac30cd8a8231edb122a38c1240877ec74
    4134c63969def92b2909db7605f2961ac63c4aa47f205ce67fb69e281df22e96
    4136810298973e2882e4052d6f67eb3e088ac4e3fb2c8e455b7bb391b0a1bfbb
    4165678d322f068f89a9d92521923557ec994e2ba2f797b239a9913e014ff139
    41ff203c4f76724258dcd17e58b0a9c2065121acc0ea26f55b4919ae4de97fcd
    41ff2ab7567664a5423b8d863292ae2b88d51964636cd80e9172d989f8fbe80d
    4258a64c8eb8a2a172fb0680c578204f90ad97f344e82b25b4ff1ff9be701633
    426b2cc21275aa4e1744dc6aec7637e28252376575888abb75a80f36fd4e1220
    4294cda40ff089f6cc15058daa1db6e488f93baaf4555478c9cda4a91d652a20
    42a14da239b23981c7d266ec0a263a26b1f718a753609c40cc0ebc3ede323f19
    42c11ba435180ff88af18b4a0b6cb873915e33d2bd730667b8e867b8f049f638
    42e81979965715204eb41428c1a227f170a14ab3919f2a6122cddd688425377f
    434c341cb8869cd3db897bf26d18d99734eb338eae9074ad6962d5ea46461a7a
    4365c08a58d5f8e516f616b2e6f50cbe74fd5e79c7b702a15cd2f16e94f88cf0
    437556e188d3eb18f1ea91b6d110ecc8ff9421e0ece220150cb7d5918fafdd5f
    43b072a74474cae16d76a88f5d56de596d7c5d1134b8cce1f8df5b012087ecfb
    43b65c8b83466a904245c46a2436c7e1c9a19615a106d8f3d3bac4f352341f9c
    43c7c4e3d25d0b80b5cd320a571e11594705d142151656abaec85e5346b5727c
    43c816562a1da3f2232bc560a1d26c99e508da1c94619fd548f56e6a70a9673c
    4413bbcb9aa4b2e29a4ae93c114da3336d016e423c7d5f084ab631a067fc3751
    44666a77580e02ee0e114752e9fe62041a285a283e722ac7c37192cbab2f8420
    44b734db2cc84adc0c3b1ba727bffc243710bfe44ebd4d674fc8f6e704c2919a
    45ea912f5a8f3f6981e28b9c5a6fe4fb7cbbfc723f31ae71080814072adab6c4
    4612206e98344e6410ef601b440e4fc9ac3096a7aab8b0716fb92c234640953e
    46259bf89f4c04183fad6da2fc601b10929e91d0ed93fa1f6ec1fd1167e93f75
    46cefad3fb6cefa6038e857e50391bda8af5f2d5b199c5d039b03d65a1473231
    470bbdd41fe312195f002bd68ef833b299c0bc2eae8ccb9f6891bfaac07c58c9
    47173c201095a39878c134f43d2c219cfaa7c00145b3346d6d871451b1a2d32b
    47281a709e318983a0e2b1ce9f430a5e0b4cff43debc7a7f91c1f8e8526cabbf
    474bf684eb9238d9e763e41839b0ed18b0c67f6e1953fedaf7bf6c9afc474734
    47bbc881a190c0c9b1223ea621f49b404e1949cddf230fa9dcc9674a05fbb583
    4827196f19733b35b5d4d1ace00ef9bded98942d119e60207d99c5c81fe408ae
    48e2483fbf45b4931936f6590f4dc0cda60c6ca5ba41d144ba309ebd446601a5
    48e90a670143a3c0ced35b2f968d716a8ef2474bd4120716edfe87b0c9dafd00
    49024336b5bf38416fa36e3e1409a46f3dd31293209fd1eb7cfcbca80e713ab2
    49166a918116124fdf344d9c495d39a48965607f728af8cef6fb4fe894c15691
    4921f94d2ea8026f2d335a17c6bc356d150adbe49dfb9bc907448bc77382936d
    49620fc028fc4cbfb39031a01268fd0d9df8cd64b5ba57427d023be3a12e1a32
    4990a5494dd131ac01125fd4d961860b37a849d72ee5bf1c697c2a8ab1f03be6
    49e2c393949c5ffa7bb873e136f8e08d4827768bc9e6702278ad60cf1267038d
    4b7107f36627497921fb4138f9d9211b10481a749a5cc95fb1e48c52b997641d
    4bc97f88f3c817d04cd56f153f141ce4a30a5631bb85e1e2b2e78da9c1ebf337
    4d542258413e483fe4c8fbcf25825fef6470e3a161c3e36ac6998810c554ee23
    4dc82da7181c60dfe5358899b35cc70630091ce3f0e5777c026b8bae1cd95382
    4e16bcaea3e8d60971b2e2d0df13ad9bcf8ea840fc2e2da636a74af1f9bf2d66
    4e2b401564b2757e83fd3a56af1c29a7261dd9371adcfe781f4f041bdeb9ed7e
    4ec1d5cf5cb78e90174aea1cda1726cde8d180bc81a59934338f36c3d53475ce
    4f1521de3276e7706e234cb2eb66869ad3a51a147dea2568c613b57a1798635e
    4f6dbff9af43bca68a8ef3db83051f2e08947b76002bd8000cbb7ab59ef1e986
    4f840af3a1ed7b8a8cd0c9a5d8ffbcfb0c47ef2b25761b312e5c5114dcec2973
    4fd9a31ccbaccf7d7806faa2dfa02b02fe545570b3800481c71ff0d31c4e354b
    4fdea31f58473aeaa47838b2bb312c34eabfe50f28c44c2fd06c17ccd51dfff8
    4feff6d5d693ed547c753fc1073b7b34dde4c2f7d95eb70db649c9fb2c8e5fdb
    501d1d4c56c7c2108ff3808e78af3e5af724e4d409fd22d36bd04caed8826ebc
    50955bbe0c211707a30d54cb0f215686d2128fc1ad6f9e6cc200916b344ee874
    50d63ce0995e68fddd8503700c15f9585d11938c9cd3872a883146de7707c765
    50fdaf38780882182c4941e11d66c3f60962f8109c9a401fb825038f2070afc5
    51d54f145574999ee82a845f5beb83fdb44f0686250197a93a570e0ba758203a
    51ee7702502dbb74f462aa0da814cf058c958c350442b772ca89e4eb46906673
    529fd7aa9b22d012870c0a106899b65f6a37eac022c7ffb77898042038e03167
    52c72db4dd0b940a8a84a57818e87d97a613e9e066d6f8b4cd72fa298bb72463
    531a46cb4bc246ffc6f1734b8aaca0b30258104223f3df6faae9ae5e23a408ab
    53aea9ba9716661c01a89511c5bdfbc6b083d44c567b233ba90ccf66e5e5dc36
    53b16016dd6d087c3cc3db7e4acf8de6629e149e3b7f326f0731b36809574156
    5402b578b3f9623db446eeb6b74bd02380b16a27f428245c8e30c3a7853af872
    54788efec85ce057301161f50c4c2997b98f7c3a5cccdc775600ccf6a722d378
    5480c1b0411db9caa65a4f297a079986eb9a517dc80ead2b47c3364ceb20f016
    550843202b70116027f91559820725403eaf7c20b9225e7200e6be6301e4d5ab
    5523537406fcafe1fc176d345f75696f618ea1337133deba110816e1695160d1
    5537fd6b53fba089815b7f7e85f867bd33c772e2b0bdff24db473d4b2f122416
    55636bbef968950a6cecdb4da1c4a01128ca1c9d9a926023bb6273c132ac9b7d
    55677ae3e1f7042bbd01eafcd086f91796bfe620f468f8cf202da1c6f443fa4c
    558f40caee9c9b0ea95e6bf30af8299511638d505452f2be1d628ee353a0926f
    559bb287c23782527e36b26d6c5a8b1da488955263b333487a4b788ebe170fc2
    55ae529819be0d2921b3d1c2ef37824f42757a6f6ba0f81792773cb0bd8082ad
    560dda6b6a482b42ccbd4d49e9c8289bec99484ccc19fbd53776620f3422ff5c
    562178fcf7c507791833069cb453df8749267b563f0666fa369145e77873c289
    56eb3b809c4e772f901a63b4130ce022f0d40dc801e096fba0c53d9f0bd42a1f
    57b11a23b9eaba0c4487db3e4e294f1b7e1c339fdec2551163c0a9b9f5e55dd5
    57de68f2ef5018795e838ff74e56e612e14ce9a36163b32460d972bd227018e2
    57dfa07fad29450b172ecbaa948b34bc7427e0ec6ec321039cd628df20c4cb0e
    58586e3b38262ff06056bdf9f0cc0495f2c0a4de1c3fb0ec1d3ec8663eaf4852
    5860bb2ea5ce7059f687cb70882510db5b7a0d05bc254fc82f1d761f0a40e2d2
    5867b448d3d36742bd92f254d5dd15634c326e780683225014f43b26801d1eda
    5892cb01c78b1307e676ab4384ec9648e47f91343f384548477fab7180dda035
    5895f7ecb7586a3315e3f9104653f00d139204f59bf07bd19fd085338770828c
    58a427956cf4b030c455383610f6d8965a829f92ea145d21c59b33c031664cc1
    58c0c24b30d9696235eb6ff0b9db5e42300aa13724525da344d9412c62f5ae56
    5931d6e6d31df2842ef60f90e2c5c208db4823e39b6f35865a64fa2b709c6ab6
    599001046dae37eaca005d9e4dfa451c5e8d14e9523a7660459141bc101ad726
    59a45222ec8106787e9e97c7c48acc32b754831ecdc5247fdc40d992f36ee009
    5a2a853bf2da5170e2e2a9e7865f4070db58354ac8e70e4684856acc3d1a6dbb
    5a61c589f8e2a1e7c38aba026244c2ab1864f36035648872595de40fe6fe4cbc
    5ad3fbbb202ed1f118940970ad0ac7764105442ff487b4448b41398243e7a3b9
    5af6498c03539cc5c116ca87df9e785c1b86609b1054de6ccd8b6f7599d7ecd8
    5bbc8415a3560cd4cb28710d3c2a99ef12fd7515a9509925a685c92b1963c71c
    5bde32ac6641f9775159dbc6e4a16bac5c60aac4d21222f26c852abbfa439667
    5c328fb547c7874b5fde446f8b333a70ddbcfdf354b86d99d2f9b4f4c17f307f
    5c77b343097cf6e2593e8711fe2a44e2b851dc9a8bcdaff8dbb73f3d71e3a149
    5ca67d285943a589aed3e928b3b4fc9c1fec261bd0fa144d336ef6714fc6dfea
    5cf7063b197810dac48087880266e13830a6c049823012ed3ff2bfe8d83f0a87
    5d4ef723adff8fa8731f28c11d85564aa8ecdf289a9cba5b21e5e28941e8364b
    5d5a289944d88a3b255095d9341172f893690a205fa77f486d3f812967b3133c
    5d68a36006f7de3b41197fff595ccadfbe03156b522fb957df54040cbea414db
    5d6fd0c8f276a375a81ef901169bf5089b44acd3b21effd6e6a8ad3f797df716
    5d931edefcafb3f8b878ed1329cfdd88a7b3629c9748e83c613e2e5e11c660dd
    5e0ef916d9cc2cb171f104edcb0f4ab7767b13e2d867dd236e74e68798f70fb3
    5e275bba3498c648c648132d31efb4481335a2ee5c3cdf38d0af40ada01d680f
    5e2d95e69e5a6fe849ec7301f0f4c5844a308f14564af6089e25cb49763390cb
    5e3e0f38ff158b53194f7ae4c7fe41461752e2ff62082c6d08bb8578cf5b5a68
    5e3fb3a9b5ba649d0c5b02db87a27bacd73afef1bd1033ddf9ab5da5612f92cf
    5ebd2dad6ee41950c1a60577b22f459f5b4a1d199afce389498100ea72a76ad6
    5ec4bee955576fe7aa105abcffbf1126e97eee129267edb42d672741e1908f60
    5f34183b1082edef2ebd27176f1474cac88647b5d8578fccbb548fc262c0694f
    5f626af7bd4cf3f0d988e7b2f40c76c706f490fcc9416428c0d90c63fc4f0a7b
    60e89bcbb287158ddd07a643fefe97c45898e4dfa35ba00c8173a310a3a587c8
    617c872440ddb2c60fe6b417fffe96811a135dc46e9d86645c6d9b0c8fe1714d
    617db56b234ef7fc2fa044ebfa12f0d754b111db3b09d7e494dd2a881eaff297
    61842684b399ce4d2a0f878466e940a99a4776266d4d34ad477a232137c63eca
    618a900db9af05434ab3461c22082cda1238fb2f10ca00e642630050d193fcba
    6198a8b9b4bdfcfdcb0225eeff56051790070e22fd2007691aa3ef68c8c60f13
    619d56883163017efe3ca807461e11f9a9450ca6bfff941d6c916fa3c9797d94
    61e806627be3fb283a67baeff124a73b268b5d947e2713a0d982d90b4df0b2cf
    62615a295dc4c49ce6c5eac6e711920d3927ff4e2ecdbb7c82eb6da38a1aa6e2
    627f8cdbb3a200950899e39427b62e8bcf750bec9e5482d36490c29265bbdde9
    62f0023e1e5a5a3a590affb1166ce57295dc7d82e36a96939a936c1bfc2624e4
    62f23b2228fac0dfd263626760f1c8e1dd068e296f7ed297d278aae1c320f4bd
    63000ea004a07f293ff631a597ab4274123c1b49be1cd3607637b4785ec8ab84
    63554abf6153b131ff53ff5771e6477362535bbf9cff478568e0fb5a8d370df9
    6358266fee510d7c17a55d5b26e4fe3109c46a7ce6bab316893a7ecee2860af7
    63db6214c1afcb6b3f107383ff77dd0a738802e11ae8f7ed120988c496b9f431
    6408179dd64b714bd44ff999008c2c567b0d7aa78174449628a9db44a104b1f7
    6438392790d857c00f29b3922040651831eda25145c2f9098392dd421ebcba59
    645f7d6946a9412f7557673e9c432f9a675714e3f70f3e604555dc70b829c318
    646b5213131a39a76e7d469e70a8e891566bd3e2158cb4fba316425f3898d072
    649dc9532cc24255df4cbeb199b070fbd4b2e40aaebcbe5a409189ed6256b18d
    64a8860cb69fb180f87e0216c9106e846f927978f94dde490216bfbc458e10ae
    6521b8a09d5c8045010996b76b4990a83c7135b410c2500ad53adb72f6443e00
    652d1f12f5f660731ef1ce6871334f2bcbf493a3324587d725e59a7447fe3441
    655adf28d85f80744c23b900c47ac78c627d611ee3b32651eb0753e42b185a3a
    66b48fdbc0c6dca56dc31d91ad81e6f8e9f2b308e2d6ebdaf262a68f60083e1d
    66fb01c30208cd1c1f34d59ba69498a3a49f6524b2cd3356eac9b453bd96db4b
    672c7562ba1fac150dc58f6877029fcd84d17b208dc206dc56da04e9beb8f420
    6738befaf5452478a9637867c82ed071227db6f75afffdd7c9cf1c7113800a0c
    67a9ab5ec1a5ee108d1a9b24dcd7464108880fc919d8bdb3cd26f8dd5cdc79d0
    67c3217e96ce069a27d2f8af84944f1aaf18aeab29f8a570bf0cb0f96fc61519
    68555977d90fb0b7e91b2651893435c071f08b0d68454240ec01211659447760
    6883c1514567332c76c6d44dc5803313da628e38ef03e3c6a2032a79efc70c78
    68c76099cba2c4cff85321b35745bf148df18f6cc538743a31a424d250ef478d
    68eab27103d1c58fe1f884b4dff2f9f2fd5338043f7358cebdb733d460b1a375
    6909b481962cddcd80bf35f3c2424bedf5861549f7fd490b9791e352ac7c640f
    69348c57a7230066d20af9cad4b97d89caa431f4fa9e94a31fd07456bd1aa756
    69966c4af0cbac7b5466552da6c5cae12de50f81938a5752d8635d27c7128566
    69a2fb0a617f7c32f7fde9235bb55050b9b9d39a8b2ba27af3e8094b7090404f
    69b235a1793eacf9a06df13ad9a4125e9d5258fb903d7746ed0739013bb47e72
    6a319959fb9c6e2817b9557a3a8d04d935de737e6f56036b0f2b8c96ea619d91
    6a47be149bfd8aab500ed071860ff9fa923ec0e764b82b0f56c2e08a9683c50c
    6aa489261b3448946752ce20431ce39d5be316f3f03124e976608aedb7fa51d8
    6b09484827972277543a49258b122c5f26714193c62f327b4a3777d66bb58d10
    6b9c09da082cf58135264a80fe7f52566787ad1281c739118c8bb226846eac22
    6bf05cb4f830a761e8471a83b754ecc0cfd7799ecb0bb5a8ddfadf41da834260
    6bf228085e2ad430aacaac8ba4c782103e87b316ad61118856555d23cb2858be
    6c0b985972ef62fcfaa3cad38df41f0152192da98773a41deb2d9977701f387a
    6c0ebfb9fd72b236506e780c5ceb8539c6f377fecdd3f8b6c48e7e0da91f0a9b
    6c665043bc054a73eba479eeb052d1d8aa9d4be550b5492f91af6e13fcac29f6
    6c76a609a0f2500b88cd1db921a6458a8a714ad1e1cf0c12e1984bc828ef6513
    6c9a9db966b02d1d99c24a4358abdcf005a0e56e1c7c2defc7c75d9fde516612
    6cca574728693b2fa8072182015e17d9dce47a3ca8118b41ca0e09928546aa41
    6d26297cedd67f596fe5d45ba088f2545ba4a35de7ffa554db8ae015fa4023fe
    6d587cac24a039bb062d5d875bf70ef2bf2024aa682f5a5edc101bc27ea67e7f
    6e1b3bef5439651ca4fc2dcabd0eca941d0d4b496cdc92b4467c17d3e7b87db7
    6e8c47488563ac1ae95bb5a626761ff4e2691643846beea3607a9e03ebfa71d6
    6ee7903b4c99d6e01888693635f430b40f42a82d7008fd285feee6f810585c9b
    6fe836fa1e6a52f1ddeeb612f908ab84dcc2417fb0012c2fe5b8eb2135fbfc01
    6ff2d54be9f64fd00b203ea917b90caebf23b420efed6dba201771e114d5ede5
    6ffe93b65c909c1a07348b4adcc1fe057540c98bbafd4cbd8d87de24bc56cb5b
    70b8a6a1d97343caf8f68a4ee50be79d1a0b09683c2bb289550867753c4d3303
    70cdf69758d383a1a49a9dabb44ba4e43fd15ad4d64eb70d1f77f6b5deca7d32
    718017eb54e0c56f1b5bd1a681b4f90f08873caad36ddd4a55da434c29873580
    71c90c837b40c2f4b7233603fc471d4dfd8547f80182a8607dd3167fee71400d
    726e880331059685191f89e5a92b69635f004da6fa5b825b7beb260c15e8937c
    727727c232ded2f3a0e94c2730b3072da401d3b5a3517a90a18140fdac66bc29
    728501429907f4eb7954a67cabce9392ee6bc89477f3d0466eeb533beb413c86
    729c618089bdc751030b70b3e725bfa600f1e37fec72f3fae1628dfd67a42ecd
    730aee4603d037a9850710a1c10b07b03c001453c13665ae1d840e1ba5d5aa95
    73120d77ee7208e5a76e25298862cbb2df2b6da67780636bb774221121eacdbf
    7315781abcbd308221aa92d6ce2ac7d74afb3b29bb99aac4a18dcab41f06c397
    73733088a8a86b2f7c3b367e0f6fb699dbf428c3421f7cd6d4daa02eac4b60a2
    73a51ada2bc4070c48e5132eae6780c978230391699da80f7a4818dd7a079340
    7422aa602a01ede7eeb11a64d025e0ede0a05273f397bf2fab35521d150ac989
    743a94ca320f51c91cd51c2f0debe9789b5ba62f7e496290a02471ca42da196b
    74603f12ac88925cae9ec2d4d9721d42b6794d8382e012fd99afca06b6544d54
    74e088afb47dac4c03802f66a5dfd04af466ba78c70ac454bfaf77dd778ae26f
    74ef4854271268223a395468d21992e1fae52d6c6fc3d9fe8f01421bde343463
    752d60bfae43fd1b95fe4a03dfaeb7b76639804480038ff3f97d05423b66bf6b
    75337e6d710599ffd2859124b86455109bf72d27c9109fa19858f30eb79dcd76
    754028d7dd38c51bd5c061b59d77ecd7024708a6c6269ad2d52f99404a4309e8
    759cec3ef6aaa37c8f74a8f9985a308927621cce25bc13c9a6cdcd083728a813
    75d044fa73178088bc84e951a67c3791b889496ca429703f8f7bce3d6decc628
    75f7755e4e2b0ab5a215d573a6ed1d15d7dd159297800cff6179fad92252dbdd
    762ea9875fda791fd4f31fee1af5a6522a7fa5287f496eee267a561847a626bf
    763074080791755d588b7227060448ca38536a7ee894207e3747f776888acc4c
    764ac53eaec73661a38bca4dde1ff68748b2f94595a3aee847aeb7d1ad682f5b
    76bf25376f8b5499df4d39a694f4ce536d4cf38fc305527a3c7652e38401c896
    77087584b6ea2557b4d10d834e7438ba9696667adcfc7ff65a72b838405b9bcc
    7709e7d4a45e074b73880f203957cfe10b99760835015093bdfa87ae858fdb1f
    7710e311b213a88b6582d21a46257d7cd41b309e483b1122827085d59a7ee14e
    7727af041972b9eb7379b9a99e3c3741f5a5a259b84f7b71f99b46a6eb87290a
    77a206d36ec0081215de23274999ed54f92d8d2c920253a1069fd4085e1cc084
    77d28d2de360759d5c53e919e2ffbd3a4f280d5e16a24ca45b3cb601ee515ec6
    78923b486ec6e119b2690077c5270355a7b6609ff13be7507fdcb725040c396f
    7915ca859bf53215b4f5c41833dca3a0c661921523eb5424d1f146befefae922
    791aaa9ced0e11217737f37510cbe7551268ca917561570f226d3c01ba6e65c3
    7a411a4df4a13c509ad2fee5a28bcda9f708895a4e966b515c9c54d933866504
    7a4ada7f32585832f0e04c4d2695743024b7204b65affcd248d9c3ca56ef07eb
    7a6026c05cf20b0fb992fe9e2643805efeee042fcb54d58d9188d5ce04adf773
    7a6921c29006b8b152dd2e3e62a861aa79ac1592d890b3b2dce4efc1ce243f15
    7a8e82a9cfb1a2a7cdf314230b7d4687d3a469538265d4bd542dca2c050233d7
    7a97c18b6ae755d8ec7862532eb15bbf627170a1fab8cc90dd2f8f77a57164be
    7bf7337418655ac7eadef3bdc12fa777b8e45f5ae31530fa799e06fe9b4de6e8
    7c3164a5d5e41306ece483a34adac355ea10e165294e461fcac261988cbf0653
    7c3f2c1826d0a859cbac4f3b766b7ba629e8c71e9135f7192f0482dd02febd5e
    7ca977c9aaef11d11a8dfe8c362e6e2f899aa15e4703b89f19d7a9192af2c8f9
    7cb63558185d58775c64eb1db8623ac7a4f1d04c6fcf464701a1bbee894f3b4d
    7cbd3db82eb1d91d958da5ddbc9312c425ad5d53942983d1fded006a6efacafd
    7d4dc2bcd87b1835c30f8a48a04f57997852e6527fc59a062245c96251f9e1f4
    7d7f41e3b80ca8aabdb847b98c8ba5e1abfe4abfe33dd98d1a784f2fb9c53d10
    7d81e1e616788e31798b492cee89cf85cac6ab8b67a814a231aa6200fa41976b
    7dac1005695ca3a5b3f1259645f569c3284f68a4113973b082e635a8f750fe8b
    7de94351d7d928db87df8e6d79c1fb1e1dc36f57dc9a3a29da941f17fb86222c
    7e0a88df4dd5e86966221728ed435cf5f2448c124f73dec75742c894a1f84f87
    7e2b3c1c677e12ec99a3b5f16bca42f1d7b8fc31b3a764c83d0b8ff48a87cad4
    7e9942e417d4b5c874891bf393439a373f642ac195b57b08a5f71a2dd80dbd65
    7ea0dbfd60e084637c372b137fa1562755722674b3dfb3ac550a0a4c91b553cf
    7ee58dc93b76b60753a08b4704bd29a22c87f63c7f78109569af73c7e41ab231
    7eeec2fee23e8ea2e5bf8d9a4fbc127d1591b2b30006923e24d50d3d9590d13b
    7f1561d04e5b22dad3338bcb8c2b95ad14f2d3ea66c5153dc74fcdf2889e1cb1
    7f317dc632bd12ded4ea5e13dd5adfdd65b0614a2a7514cbdbeffc325e4c1da0
    7f551c5c817917c455a9850811a7ad7aa98666d8af9446f00a508a7900c4f8bf
    7f81b5c6da67ad9dfe3b89b7a57a2096d9a37280a24bc0c5754dbb6e676efcce
    7f99acc15c93134c5f0b8dc4330820e97881827ed9d5320618ef8e46c46bd9c9
    7f9abe50672ce7cb1c5f72f087b2e4b5fae6f96fde9db04d6168dce22fbaf0b7
    80504f386e7aecee9667998e832bbd254f7f9fdea2a1724a4553667f06bcd0e9
    80511091dd4d9124c23ce014e2309dbc7ede27cd2d6829925e5629a31d71c39c
    8078079bd2ec3a5643918c95b326ce5c557aa32d7e19492e1a1f0cb23f5d882e
    80793c29d05058d3c43b5cc4b2b4e681fddfe1e37c8015eaaabec5b1dd7f36fc
    80911139953bdcaa848484cf77a1dd355ec62d90711e96b0e36d8c67c8b2d0f0
    80bef30f9c289e10a747d756ab359d8f2f4f34c2c6d31de090e85956a30cf2ce
    80f778565c32152c2fd67e84822a8c4b0bb4096c92f1fda569c7337c1f99a491
    817994f63860ab72133997546571d1ed9b67f6f6c92fef34b2765376ce019157
    8186df308d68abf1ca14f5bd3a9e59c3b799ab0c65693826de08c8618d5b4bc2
    81a13835a65f4b4b35bb87493da0df9848de68375ca7ab1525d2d5079cf52bf1
    81b671949b3cf2c82a519689612a7c6276e18ad989dea68c706755ae5f8dcaf4
    81f814fdb3e12c5c4d171eaa19de36cd98a36052e933df670e54499803377aea
    8205baffaa49541819c3d1332d09bb3c8d2350e5581a9e985cd7b510abdae915
    8215e7edcd39a00908c680efe267e8c8e3406848028ea88c6efb86e703c6915a
    821a90a9d8d12faee67f0bb5f02b523dd9d26faf5f1e59a7584f78c779249914
    82317d0619150e8323c6b80d6ddbaaa17463ab225e128d9081d0d3e165249c21
    82562272acd4229914b3df4610dda33fa4959a10f4adbbdc7c2f9102ba1cea5c
    828ab9b4321b7d94ab91a12f73ff04a8376ad56dda500bc6e8613e435b0eb8bc
    82ee7999f35577e940ccaf8d0d0ad6e35fc85d1921f0cc08309e166b7174ef3e
    82f39a577629a00c02ff690ee1658932eec10600db8b946f2b2c91378d1b6341
    833807fa71c0b4d6acfd7530ab5c770fe03b433aedc4d6a6a1ca5885e8bfc526
    8374df476483cc2c2d08525d368880796c095505dc4ed57232fc8ff10fa43465
    8377b722bd856d5ca918bb9ffea2cfb3e0a0077ee0b9441a1f52461fd7282739
    838b1be43a8cfaa0403c4124018d911d2f8ca1f94947df9e221ec3a3dd525e19
    83a89eb2a476d67c4282c867f740ff62d04aa81f0045fb39ba970ed76d85a085
    8453f115c8074712bfeb17db0b78103f8372bac8307a8e0a9d921676f17b5777
    8476a03e11c9a86e2d8e6d9c4b87b8daf3514bb9181fe9900ee3ffb9ed08f0a9
    84f1aa5ff1891164aa705a086b40b135c065fab27a1dc86b0d5517119cfb7189
    855718f4de58685684c57676168c473e4789d1ee1fb87adb53fbe916ba8176b6
    857f8f99f445977770250660a0970de8d27795998013700f86afc7f0b4170fa1
    85a1e25d7953943ec6fbd53b65765a928b06a59595abaf71e2d86e7888c8dd8c
    85c0b95b6d2f26b307f1b5f02afd1d7be75deacbf8372013a5bd70c6ed22f5dd
    85eed2ed78ad31901e690f600aa10b13b5e600cd181c67cf30224c271ca06eb2
    862f4e1c5d4f98ddce0f443f65e3ffb95e0efd942e7bf1bf757729f1186d4e84
    8633892d3412405dfe993c349699bae65b68b73e95bb08dbb831d90005730b04
    86585c88b5cba0ce93f2fa9f78cacf63e4583434887d5efe8957a54f48b958cf
    870fdf53f8c39c31c504e1ac395749fa47218b8457361e0009ba63de091c20ec
    871b08e716cf6866649bfe7e2cb5f5a3883c97ea4576febd18f315a25a977c13
    8722c48ffead6d52ce091812eab2feb2e82c487bea7a27bfd1bca2ed69aa7144
    872b435f6fb8b24ea26a37ca4f142da9d297efc0eae5195af49ef82698c51dca
    8782012a77789368321bc4afd2f80f4fe0b7aced32bace0ad76fc8c861afe1d3
    87de8613d5e58f0ca3fa15505feb64cbc73e4ef286f60c43094e487089c69e09
    87f8339d269d6f29d89f383d7bf4302b0dddf511fa3d8f8bf1724c0233dc99ca
    88067e5dae9d7f1a4ecf0e92ccd0cb5ace525b3beab1df2eb7517cc56e2ab8d1
    8897362f19132d94ddfd5171f734a4458349a5f8072f4e7a3b539396e83f7d66
    891402f842c04443ffbd9c6b96251ce66a1b92a8aeba7715368c55c9733943cd
    89a55b297d5ce25f4c6aa0556f542af453092ddbf6636080eabc96fa01cf9016
    8a1520ab9b3e11c96c4c66261862fc130f21d1c1fa21134f232d12162caceb5a
    8a249f960e484dafa1bc7fc28da997f47aac907b1fd2eeafa8b7c868b774cb3d
    8a74658e38b4641fd39083dab19a217b88bb17edcad7b1589aedefa65683c749
    8aaadea0975e0ccbeadb995515245a9b3a2651f84626c9ba6806a57da3b5ac53
    8ab34ae5a038fada5e1566985657e70d7146c1aed370dfe7737fdc5da51a1acb
    8af4a66149d7184157044fd9768f0ff9a0941057f95ae5c3e08bb091f89bca73
    8b0d0853373b664cc2b830805d4c46cbe8ab1290fac9116315b4b92529d2d016
    8b254af4a81324941f34c4e2a9cb86bfdd8321a34ed8570caa9f9864d50b782c
    8b8aa42b47d25d9784de90a7dc2117f46d09489a6d96db563fd1e74eb773d3f2
    8be7cf198e9e950cb11eeb5d02231bb3e168aa078018495a1a8832186334bbc2
    8c6ab8e4427ac43b1a61f4bdc9955a8b1feab0316a3182252ff983e94276ddc0
    8c923dfe5a1e54907a7e0cb0afc868dc4f4c14ce58385d9522d23c6eb9448345
    8d13d193cc9187dba1fe37237a0b745756c6dc3ac333c5f86c8b0a3fe3d36a67
    8d685eaad30fb421eb4e5dc93a081f2574f5a3315d3e874dea7f95c4421a3b49
    8d68c831f964f24ad3eb9e8e2a5417257f74455b58b6d657dec067bf8d3eeb5e
    8d7e96097c1559716c760585a4cee20fe219ee83d38912d9493b652c6e8fbf1a
    8da12449f3607f9c942a8a9d40e23bfbac45da442eedc385a378ad1194460b72
    8dcc4796afff56cb4f705eb50d04a8e20d6ee642c612c3eb40365849884fcb92
    8de41999f6035d8ec0c1eb1c0e7871221379da9b9f33037f13bea39a8cd641b2
    8e19bcc32f085302c67a52eb2b2efe51483562a00daba8c6fcdf4a4a47114660
    8e2613a762baad5c0d336262f6127e6048997331112dbbd5560726cf78b0a06b
    8e4c93e404bcc99dc8a2651ac1dd5d064779216e44a40c1250e88c7a52d9d81d
    8eae23e70f8beb9093d2d50ac2e38653b696b1a431a0456bffac36579ba0f6bb
    8f1d91ea88758660427516a7f21fa5a6f103e4d6fe0faa701f6b5bf3f6c5f286
    8f3a4ed524b5394135490ecfbe9dab188a6862be0bc5bb95123ef07072be9722
    8f4ba6c0a57abe88f42bca281e83b5b55f5c03a202cb8ea5c0b7835e78e8edba
    8f55615e2e62a3c8ad238616ef5913c147e8905d0352ddb4702818d4db97911e
    8f625ecb9ecfa1b58d62a1c8bf3c28567fbee53b1ded94706110bffc5cc75dcb
    8fa1e49f6495e929657b17d4d2e1363a6c6d76d02570b683e0835123a5124a81
    8faa6f4b66eca22b81120262f36ca96798cb043fb648f46f6885ce535812dc23
    8fb93e147c6a039e5e2f894cd8b47d6f97e5e3c22ede3e39b7bda8bc7dd6ad25
    8ffa3249cadb8017e5e0809326fc22f3ec0e2c1f9e3dd70c049782888190727f
    901de4ef794f18d507eeb9ace66fdcde1916a0c91b30d936d89be70a1c7728eb
    9095b5959a41bfc59d99f31bef728913eed4d64aa117dcc0b27a4e8759591504
    914f201c6ea2083a433fe6f816d77c94c74d2e63b941a409e5c38fcc2813054f
    919de3573a871a679c241f7f34ca32c35eff5650095d8aa9fe8f3fa9142ad744
    91a64d819d4d38b41aec4dcf6bb108722f2d6d079c8b2985daf7671eff3e1b30
    91ad6cd4d3139bdda41b54f9331cd6ea6f7904efe5361e2f0fc7682455519a83
    9264d780f4c2f5f2a3b2e218a1975c522c60bb180d672bf381a9a14eda308e5a
    92e19eac45e426f101b07cdb0c2f2e1facd9f2581400e48c0be4e3052744a565
    930601dc27024ea0ab22a202ac1df2bc43fd284393ef2de6d064aa592ab955e5
    938985c6dbc9166170d1e0d7e632cd3c4a4089d5cdd5b2cf5f0702600f29110f
    939d047fa7a9f94da1ee23caefea27369b79a3ad9afdefbbb16362792fbbfdb5
    93c1470f66c95f6670c00e0a23eaa725829c088da2a4722b136129f9a24cf70d
    93eb4075b5ac830053b77ec95c4751364650276adbb30690a31b9198846a771f
    93fb6d63c08660ae4ee8549e63876d41b83dbe6b6ba1094e460f72a6cb47294a
    93ff2dee45bd443aabf3001f48942e5ac3718b7e08581f5c9808f6f9fb723657
    943b6e4b2eb7fce29416652acc57d86b920becddce280de063c65aa39d410a5b
    9440959c4e8bf8d22fa77346122b117943f9f438b2def812ef482f7b47e681a2
    94b09921206713b27366c9f06aed2d1a0fa85b5dd6535792fb84229b5bc5f6a4
    94da964f6690f3535837c5730277a1209b73c3a9e108052d33ae9f874e7e83e3
    95a36b126accdf78cd8575cd041d83d25b5b5a658f4c13b188e35f218fd824cb
    95d0711bb9301c58272e755f817a0d397e38b47ea10148206bdc4e0e7c38da6e
    96013e6e1cf49737188a79b162449002a5cee9139f51648b348e93d3a9ecc410
    960fc63256f4c72647a51ff5993bc5c1f0fc1c7f5350a0b7490d0b98d08682e2
    961e4c844acd86f0ab2224dc4f3c127b43bc8cd80f3985fa73850e30d9286aab
    96303c15c581673ca3e36d6df87b8390b18264f360aa247d91e91b4beee330bc
    96456fdef85868b4473ffd483a6ee97a4cede8bdda026d3f67ed431cdab635a3
    96607e33613b509f43149af0cbd96cbf5d708216ca0658832fcf5667b9678a50
    966440e05707a828f0d84999d9a1865fe3f175add63058ec0d356d19ccc7be9a
    96cc4d5a8511904fe972fb1b47c35c970d6367485828c6cad0b89926528d7917
    9775221ab90f92f35063ce76bafd073666db4a56f91ebb5abcd662e03be5ea11
    9783681f6400ac60d9b6cfb70405fbb40e9fff2a5021aa63dbeb42b262688a44
    986a751ca603299289428c398266babd67cf173f001861a6f7aad5528ccc5c01
    9875bdfd1fa2e55260dc6e8abc73eefe852fc5c005540abefb6412e5bfe0fbba
    98afdd0e5dbfac89aa8b596c1de8a604b8d215632c687d9a5f1eda99807e12ea
    98b342aad40c47445ed0960b5fb98ec29abe27b2e2cbe80e348f63c521922b40
    9957dd61df1e8f3626a6f0bbd88c4bea0b9f259731d892b5f724d80cd24acc61
    999c28db5e9326be6253fac712fcc0572dd39aea6aca08f487a72a835bdabf26
    99f5a7454138f61e1326996dd73ac1281733c8b577d61a58c0620d7d9c2ded59
    9a704f710da04aa9330b9d4a81a2709eaa096d1e243448c8c9e3d73bea44754d
    9a7775eb1eee0fc3eb4ad602dacc4a2a6e0348e0c03ac33c56abcca37e807216
    9ac64200aaa0baa8adff9ad1e16bc7c356dda3611a5d3c9557fa377c14c9c0fe
    9af25297b0ffbf982b92b27145f2154a2b8a0ce3b2dddba4a465afe2d3fa78dc
    9bd879cd58ae992da1f22789f59fa5e65ad9c296e26a2548d258ad8e735326dd
    9c2ed0d3e031753069e3623744e10dbca6921edcfbb2ba611d047012556047c3
    9c5d46b375c59c3a3bb14fe26004665de7fddf7d21ae12dbd1f9234d32b0f4e3
    9cab3c1d85a5292b5fc9b99e8a703db7bc663f42c57e66ebb83308da0aabeeed
    9cb8108b4382926d91929703a73cfa07304de0e0f6f8fcc01004010d8cac1fd8
    9d42a50e396f05c53d62f13f4a6e21ba20ee04abf7b532023e0d8e5be988e2d3
    9d79fbf2a3371ea8341940a294d7c5080b5eedf84635c816d2e6e7ee453fc1a4
    9e06eaa16960dff49881234c8a479c2f8d2dd8d672283056e1591c4528e755ab
    9ea538412fa42b4684dd3eab7d6d511800efe185cf7b75f1d117b68091c5aeca
    9f0076e1878a54179ff60673f9c4be812c4fa5cd3835b0f7c625ed439ba17143
    9f6e0880a8c536b16a6f1f4f00f1b3cb8f916076629c7329ccfa74bf62d89960
    9f9740151c0b1f0c6701ea7f1f68c83db383e6688fdc1ebdcc17199a27088cc5
    a00909e8f5da97f473cb703c5f6160716875640a03d4a11c32af0ed9a867b780
    a023106422b7da72b416e657a69a14f11228c3d83ecbf5014c89de3de8830d1f
    a044d10d8318387cfd8bb32c139091441e4e212ac86de555a19e51243a8d261b
    a0dab6b308937978b9667d2a2e637147e4964f3bca13f8a88a3b019bd8d8a787
    a0e341d4bdc60072b25354256e751b320733cdcc31b91ac3d4a4f661c73b611e
    a1c982069b82b0f7ddfcca4aaceecb816956b1d5cb24201b04b250fba21fdd42
    a1d2c2be60ba9898eda0d093883860c64b86286c90916d7aec2f36a5d0f79e9c
    a1d8b9b5021ba8071bebdb7e47d3da458629435c64603b7b0afd92dba94572bd
    a1f33c0808b2c007a208004216ed73c9a050ff87cd43963654fd7037d74498e5
    a1f447397392344fb8d34ee980a3db0a519e745373469f8d1321f1b2da118076
    a211c66c4e84e38230eeec676e0a473e275438616f416254f256e9f8fcd29465
    a21e3a70b4c4c1bd6832dfc57e5948ab9fecf50784a0cae45860d394c42e84f3
    a26a419020e94463e962ef9540828086184ce45752f79bd326cf92e8917a2931
    a2e9ab1bb9d885c85c8d7fa5fa60cf00cc442be27acbca1196099a0f593ee5f0
    a32f4b8384c3f4349136c69c500f864a7d425b7d7a440ef9170f526ed0f71303
    a3759ead8eda81f8aa016655a70173e90738a97853523704f72398e6ae82b9d3
    a3a16d366d4d7e5268a6ef7c026f8b13b7452e8ccac66836b598f30a5c604626
    a3b10cb4611988111b070309cc51d823569c7ffacb9e35d2f2cb8e21eb711225
    a3c03c9b744a0a8daea9fa081a0622ade38ecf5a4d82d7abc8035c4feea8cdcb
    a3c49a03923b0229fcb316cbef98e8028a6f3c5037ff0bcbace384d91cda3d0d
    a3e3d24f6ff2394336e5c54bb0755198b7f8af3e6f440c756aecf80e58131f86
    a3faacf9d06adcc0127b6dacbf9f360488f0d1695add299aaa94cdb7541649bd
    a4486c60d3db91c0a466fb154602eec888ffeb5a9942d74d2c8aac92b8dd7c32
    a47433266497d2a7c77c58e626448cb3732b00101447864e47662a9e7730ca50
    a4a0978846dd5f6cca361977b6c8b4b951d475734af234cbe78aae1f3bf8148a
    a4fa7ea3be9dd335f8959abbd3adf71e18f7eea563b49305ceb715090b7a2bf7
    a4fef399d4c84c5b30e2a13c1f6b9a3a062c78136d3365b131aa0f041f455a98
    a50a8af3a643632a27181ccc0507994c51167974a55b5bd3b3acd6706d1de334
    a51b158574547d0560e254653d04d0ec069c1b911152f8da0c4615fd59c452c4
    a5540d6098772508987b5f8919ad00662706d352e6f324593ddcb0fbbe028e33
    a5559ef37221d283ffbfcbeeed118126aca8d707e096bd159deeb1ab1d1902a8
    a56e579e12839d35e969e7f44f99f6938a898abe05504f37f54e01975b8f80a1
    a57e3bdb4fd68482578c1b1d1f07090072284bd2b7a05a5720f02782f00eb43d
    a5d9864215c3f7b99a49bd59524b72bbc2a75d8df15c97caa23c1aba31ddb428
    a633bd92c5dda03d164420ee7950640eaab25fa0b854cedf743c156b17184f26
    a6e7e9848c2a508127cc2e93726a1528d91ce9525e352c867421f76ce81e0143
    a6fc8ed09021cb0709789037eadc2b15db9558502273a66cc548f67b37f3497a
    a7ca7145e6f4fc1a7163dd5dc2f0ee59046e11d687cbe8e8a6a6b56eae9d0cb1
    a80f6b1cb709a8805f77c61ec31e107ddeb38af5c07888faf13c720635043c9d
    a8a14c22510b49f89557b401730875996064682af719a85322215b61d046b054
    a8abe8e196ab085c28a30db08b3a52781d14c14ed1134cea5464a75ef03486b6
    a8dd51579409ffdab6852f5995188114f50d3268294df4e290b5857eca08fda5
    a96c77d8f13d893e46116b7d61e517f72bba7f8e10b790517934004be21ae43a
    a999b85473187e2d79fa94f8e3f5532a4510939114032f692e2e9003a155f40b
    a99cfc8ef3f705c55287512c8f86d27b89c85e45b6f254a5158f6f8ea46c93c0
    a99e9216b51e87a7abf32b7b7810ab2eedde1333a29ae6104cb9c04d35212234
    a9de31342d33fd17c3783d4af4b2ceaeb1c802e3428685029f64642a1af09102
    a9eefde40687bf937ff480bd198c8de9f9d6da6cc6046ff2c828df0a50b2c769
    a9ef9ae8e2769dcf087e429b2c0cedaf654757149846125aa7a6936460caed13
    aa5ad9d02015272f48e3ea810eeef348aa487822d99ea6cd9d6d8a38be4a1dc2
    aa79a9c2181b964583f39d209d2a2df96a8733e441bf3062b501cad47b6c2bcc
    aab5636af0b393ed2e9443c83039e0889ad79f5643e0998619d20ed71ba5ab1f
    ab06b3a51f318e7bbb2208ff092d24edcbd19f288827bacdb06dacbc44287d05
    ab2c2083750be6bafb4b6a4a8f0c23fc2b363701b388cc1e74e0573d02fa20bc
    ab9bd6ffdcdf0f1030b925a6a501302250f7def4f2a4581a53716319865c1de8
    ac0f559071f5857b5245789a376bd0cdc5a216e1fa9f87d9d35bf541c5df827b
    ac0f7f057e2be94717ab40a6a59f8576dc104a8ad157f1533e9c7329f7a89549
    ac6a6cc5467259b0eb4d502a82b06db930158ab82585c9ded70b7625edf40e61
    ac8907fb54363d8144ad1ed930146901864b38f997203f178c96a008069a347f
    ac99da57f8de3f0017a7b6688309b990bef37ce9ba0e0dbc6c1bdab348d37d6a
    ac9a4c08e13b107f20a5c5a396e6d7aa05e2808d7e183703d4d9d8253e730ced
    ac9e0caccdce1654f92c9f34d73822d6c4ef937460bced6246d4a0ee9a41b057
    acacda49392d2cf9b8ad3db8d7cafa8badf1d6bb1eaa04546a0ed6a7c958cfbc
    acf1bbb3334ce6b4fd9b6e4041608bf4d58110ed4df6e336e799a6a4c49f57a7
    adf22f019b086fa63b67226b8622df0f033c4185c79a938e7780e4a0bfb73812
    aee4de76f789e0224a4ba452d47d49393f6b8025fe6ec9dcd9b684d5b9fcab01
    aef77395c3ddc6f9a4bfe0a66992451b52e9a29e55d3338de3988d02b8c9d946
    af8fbe5a8c50bcc5099b07fdf3fafee87d14f99291a60428e938b6d6e1606df6
    afa0a6b437c1625bdd9f47827c8d68759a96e8f56f184ce363ad6e9b3ff82a83
    aff28ed20c622ff6d9607be2c8f757780305052178578962870dd7e52ac5d8fc
    b013b359c49eadea594d9e1d20814fc40087db2955fb7de3303ad14f72bff862
    b074b4aa6be28f2aa64893bc14bf0e65a8e101bc46903f826ca0841cf1b70c38
    b0a267be5660cf330c266dc030ce0900472ce4427943e3b5b6428b0fbe565b43
    b1092bad7ccb756c224d455d70565f284d04ba0a7914261a91591ee0b47d613f
    b113f53f75f22d73b013aae3dc27c3c0e873a9e7384ee5be6d673baf9e6cb026
    b11ad469c5f5ba2a8576bd85b917e7791af65a4aa1e07431aef8b66bc7e3be55
    b18c2e41bc6564b8dc30788f5dc82f5edd28b415e7649b12cd429494f9551829
    b1a95c2b89ec7c36e1d7c9ae7484114d6ee5c4b2583290dc963e6210feb793b7
    b1f82329fa573b8c6acd820758ec27d922c66c19af8ee9f1e6456f215bcb97a3
    b245a1bb7edaaf853f8e3bfc856eeb7655ca380b503469627055e18f92e005db
    b2ab2b0ef792601fefec6688e5bc5f0c94269a4ab92f807a098c852d7d1fa144
    b2ad9da662c649feb6c3cdcd16003ac36081e3daa1463e87d4266917ddf867dd
    b2f1a3dce8cdb5ff4b037729c949871eccdef187ffb528695074509c08322b77
    b39d17a1e81a160ea035d14ff2af6422cbabcf9af25c12a6c72699a32339caf1
    b3c2ce73ee08959008c2640b150cf386143121ed8a4d51dedd0dc0a9035435c2
    b50987e474a08308fa032de62adb60dde8b2550ece2f19bc27877bb39f65f840
    b587acc9f6327d6645d2b0baa389ab1542de5205ab07e269d9d7b8cdd26c5228
    b5883461f7f1f76a8d5869dbd0f05259936f60524cf1fe4a25698efc97a25845
    b646217cd411867382085e3aa6ee1e66a209ed1d2c94052bbd4fcad951e40c16
    b696fa5a353f5b5c1e98d34c519da5fb8fd0afd6e6ea6670f65813e51181922a
    b6a9dd7054ca8a0f2dbe10dfcc16bf89c57f2f9d067aca323b17486281f92f9e
    b6baaffad8880c5934d6122f9f6c98a99019d790a6c8dffe711624f95f0b0ad3
    b6eb9ffe2160e43bb95100b850427d2ae28d4c5e0e719564ba2f4b8d3c14a20a
    b763bfb586a334212c8cb947b04698faace290bf52bcb0299eec042a5271bbe0
    b769c510f33f6884ac04a14384efa0cf57cfaf523effd2d51fecf5f626b5e368
    b76a8cc421673926685894d73fde0ae97172cb4018777cf2d4b8d4fff4a056e4
    b7f47c3499f8a4288471c2f53ccbf2b8b2490c6a658f45b668236e4154a43342
    b83fce618bafba3e7bb9bc80949d3ab0c2aace9a78159c12bc776ac9210224bb
    b8629c775376dd9c1e9deb9fa31f5806bf1a517761b32ed9f1fd1d3ea1078200
    b8a90c9724ae5bab536d306235a0e76292c7a4fb56b0af13a4a2b1217e52e479
    b90358007cb445d36cdf7f104e83b80e534855aaafafb7abf3019a44866401e3
    b9545d02cce45b70b9b0d7d1c1975bc0f05d012194350a40d29cadd1909d5aba
    b957bb233e075260b6b7db61dd59a92ae1f7218cc361b36e5ed8406ddd61dfeb
    b9aedeb54e0694f369c0fd36c8fedd50a4fa53991707ef8215fd89e92e24f5d6
    ba5115f7f2fe927823b5653a399e6b8a5aea72621a883fb49775130381746639
    ba550b1702037429dc94a6a8c9b7168108142f3eb9fdc3e65d508162944b8576
    baf18cdf143cf6e805fc14e2351f61e27ff7d913f7cadbd0686d3b55ad51e856
    bb9dc7e36945f5d69635e2d90aec2786ac0be7fceb2b283af5b43a51b16ca37b
    bbbf2b6bd943eaa5a3290adb5cd7191d2c0b63db8437ea32506c24b953148850
    bbf8f30c686ae4aeaaa89512dbc2c8973d467cf6b41f75a1a41f4e7ae7d700a6
    bbfd4f9832c8ee140f08b186ce9c36559db2473b948667eb36ca1a965144aae8
    bc4a4d81951a7391e4702aeb43ae2cc42fa6ad060546adc3e6075a9e55033caa
    bd556754c59fcb73067597b57aa865d1bedda958bb16747bee2164b73f1ca95f
    bd6ff074a8bce66725dc7068b2c686a260a49fa42ab7d8d83f244c37b0cf83da
    bd99e120c472dbbed0028da0a5cd2dda62073459ad9e4c74fecf41e1187d5dc2
    bdc2c96d8a0b495e9687c8137756e6cdc1966d786143a64cf72488b55fc6c4e0
    be0916d4fd74d3b0226c641ebf62cdb93398387a3b77f850377cd4a3e0d45534
    be71758cfbd2c01b168490b5bdeed4597620ec0b82341ec3a864e0209a402035
    beee3d64f398ac404e31f2c9d95575ef7e1ed11ea6f6d569d34a90634fb71c19
    befa42b9f94d17af369eb802a8399a221d5a7ba37672a6ff157607b792cc2531
    bf1cdbf270093f926a8cae23742f24d5b02b44322529cc33f22c7e99a0103bbd
    bf39d9f3606fbd777f0d9bcab8619b08095464c80a18e7d1c6e6b593ab3b107d
    bf44a1a2dc551a7dda432c9b01228b8119ff66b62e177d9a9336b8f9fd5b6242
    bf4e25d996e11a81a3191ddad97950dacb5b89dd20a3702625bb2a9406823db7
    bf586d2ce0616d9ac3146e75359963033c0801f42c3c76d894b83a61007b5e87
    bf9294c167c424f3da9bf4c6137c7c7002e5e78c7dcd88440c50a1c646f6e3ec
    c026ffd369f5a126e6c2e0f7d356d22e26e3cc6eff1bb0067b3d594d65fcb28e
    c056989b3ddb66e7d6dd1e5304a7d7b31eb230a64f00917411b9cf32c3641089
    c065328fc027e2b01ddf6030d1d49039fc18fc1dcba2e33509ec5418108c469c
    c07b83ead6a2acaf28969110857b47be1afabd10104757a84d818a337ad52483
    c0c45730ddcbdbe4df72d26aa536b311b4e5fb9f4ef9e6f12d0b062a792520fb
    c113a70669bc95e4d89a6942250d3ed5d10abe1a8a5a8a9612580ae44d937ae6
    c1332eb1a285ad2971a0284fffd36800366f21f3d7e5a218e64a5789f7f12809
    c1450c23d8f32b94f05565600a7e64932186208ea465a83559f60d35fff04e2c
    c14f4a99d73b5c0c22fd95fc70bb4cf3204cb8f4a9a91b4d9c0987eab5a32e1c
    c1ce68d61570ce34feb49b7956aeb2f0258c62fb288d160ee9ac89c6185b5abb
    c207c0bac0f5d4870a72e192862117af59f7cdbbb012d36e237b3106e0cec9db
    c24183ee25fdd41cada613b2829b2a2ae86e3ee7837392aa1cfb41d4c7952a37
    c256ccde30abcb1fa303c031107de458e3c93698127cf2ca7c5efee62ec6a80e
    c265f33ee7863e4d5ce2691c62f7eda90c6f7b6b315f7a864781ff9ceee40d3c
    c2af6154d1152c7ea99ae879bf09dc33f6fe05e4690675f2f54df73110eb77d1
    c3abc90866d30594959e68f8259d5155bbf0b9ed3d27b69da63fe78a116c712d
    c44867e1f7f1fe6107d1d6d10232888d538402387da5ad0fbe29e9a8fa046978
    c4688a9bc8cfb8f906a73aebc4ecf8d81fb70db4e2f0bfb4a15ce7c1df1aa01e
    c48345ba1cb8d6b70c50dc7031fc66f4d180df819e8f735639e13780d0d51cc1
    c4ae534bddc7da9415fe8b184344cf095ea99cc3f9027ee3fa4cfcaf2ce34d62
    c4de1714b0d16e5d9524c0e9a827fbfb6a70084bee975b573834ceac17f91705
    c4df3965534ca8fb4337b22fb07482fee52feec4c06fc4be66c6604ec266ef03
    c50976e1f3c21dd1f50731287278ec57eedb9a88170b59fa9563702eb333fccf
    c5212fc5822c770b3da9f56ba6712c720bc3d60b841b623fed7d75a145348dc8
    c56a4f57c7236c0a07b34ba11cd9aec81425bc2a6e7c1d681f79a461b3adb483
    c591644117d9a870c4631ecb40c7fc47f7cbab7b74849feb07b318784ba85367
    c6c2d60670c919ba30bdbc18744f28479fa3d6798286131b885bbef25822442a
    c6c82c458f41ccdf039e8125c068e4eeca2f2006316d7bcbacdf9939f0a44504
    c6dd9d00576254dd6c3cc4ac8d6fe567adc1eb23466d1c2fec9fa11db14d68ff
    c7231b8971334b6539db9c24de82bc4ebd74db045070d5f8fd66934253bf0b6c
    c79c28ff613cbe6bcbd79c29839bbd37915673fe34cbeff590ad6fca8a07c733
    c79cdac2be1d4f260fdc502e3c319be8b0e707fa7a17208a18ca77979144b904
    c79f23fa4befa558ee910d86f564940fe3dbc64480845cd6676b6dc8589b8606
    c7a89ad65d1619f1200c2658698b1f3d8890023c9457660b9f2e4df2481b23fb
    c81ded10c7c594b03a2f0e7505a8819f80c969e685379f0f59c25a21bec82a62
    c923b319764dd6eca668138053f88ade0a4747caeea93d5d1bdaf0a94cedea32
    c950d39153d0550b071dc8cf64de7e7d20ce7edb5882833de322531123f22dee
    c9742691e4714d70f6c8293d857d5dbde14da8384bd9f3e661f3db807d79ed36
    c9c48de571777b2e2e948770b4e43fce1f4f84f86547496772a5021fc3380757
    c9d442882b52ae328c603677a1f6284467543e3163b8b878beb418bd614def2d
    ca60246d6ebe881a79b5f40a843b71cf1655eae178444296bb026bd552d55c78
    caa1d32940b2a16921f89aadcb2c6d097d47734a8f5b182018ef023fa4328b5d
    cae9775702513f11b1abff031928047766ab69714e3a9b1db82ff080e186f20b
    cb38e20f67dd45a986d942791b35dabe982e4694aad202ad1a8613c236bffe72
    cbcd3c42df0da913522d06ccf5bdd524adc8d3b36bbd93037dba8a99dc40228a
    cc0f37d6aae70b256fd24b1a2f77d74bc44440131722e9db7ad6764cd6e77e64
    cc34939c470679a8a9aec93d11a96806c4fdd83a55224cd530c587d9b8b398f1
    cccf3b78360eead88706a93054b4de8535bd6644098e341eea204fb55c056037
    cd41c4d361874cfc167518dbefd4f6fe67a970cc07a351018fe8f398fd19000a
    cd4652ffe78ecf4e307e0acabf37f84cdff59eef9fd7867d0c7c27581ca0d478
    cd7bdb7640403cfa9a9b1c600d1626ba943a609e7ef7ebf3feb6f0ab7af03112
    ce3ad400eb5a77f308d1536096adc1fb813747a048cb9529ced97cc0eb05d932
    ce3ff07914355b0b0649bcff99808ab71ae63331fef6d167eacf0bd560d84477
    cef22e562812a337d9c8c75e353402bbcd27efff07453b14b590eb1e23e1d183
    cf72ff75f4e148c320670dfd68ccfb184a34d7e832c40acacf3d75449c9a4310
    cf9a1df777a17e3357afa961119d4679e278d601eae1be9a9f669dffa804de6b
    cfa6e2a49680a2ceaad9b83680f4a237a5fe3e4ceb3d5e13c329e6676a334c69
    cfe8c63090aeb6d585b47ef65cae403fa214d8e466036eebb2e1b8ef654ee764
    d02a72080f391a3c3a43abac5c2e6c970740f81d0ec2806f91a2e79edf7a23e6
    d08d59e89b945b670e0f8de873a6ee8d312df3c92cc9b4c5d27c91bde04ed04f
    d10f43e48dbd9f1f8237312a8b57a35f9c37643ec3fccc39718193c569fdc643
    d14d476ae8397aec87695fb720a0835a5374fe639b3a036d7caac218a5e5ac03
    d1b0051b093a3c62b75d76a1d81bbedc5ae6ddcb3e24e01968383ef8e91d9788
    d1b17b6d68e55ed2a88c5127abebf18e38b1e718a3c9976f22668882f0ff6447
    d1ba620fde301d5b7d11de96a79303eb392626f3e33a067fc6eaa05d9e37aed2
    d1d7bc470680663d918dc7bc1c38402358de2010afcc60d856da7f07e59b540b
    d2211a0814db82373d621155a753a21be1beff486d78b79700fc6d0e83e27c1a
    d22ebd5a106135b9e5d2d5c5be232951ddc8a91c491c28efda4c27e87b45b022
    d25e6d176a030f4724931ab929265c790828b8cd4ddb0ceca7b05d05a98ede87
    d267e7420ba1863aad905f864e5e7f202e9cc075c5bd6907c16c4164e9ec21ef
    d26c9590295085bb809bc90202c55e7d3a41e83415d191016cba9baa3211c751
    d2bb54211d793860b8fd6fd106dff837a5818c72dca124849449f3a8372c07ae
    d2e76a81ae3667835d7a189194ff168d8375287a522f42ad252e203683f8eba1
    d36ce0fea3a23b36b45ce388b94353f6c1cb8d37d00414714cac645be98e8733
    d383e617f0cd5dc84772f09cfc5462e7bfbec70f2363b8add6084d50e3e10f31
    d3c9d5f2c73051c8a8692a726f015c0d01c5b16b7f9db6a6f83fbc968577cd3e
    d4a7e30bede82be253fea1e31cfe0bd89abcc43512111fda0e42943cbf130065
    d4d6d9909fb1266f35744866622d53beb4c9a3ad5919b6cd162d681cd0edba4f
    d4e0ffbf1542acc1ce2a824d7056878edce1058ffeb6bb3fc4183b339191c4d9
    d5f130d55a1f55126544b9c749b4f339d3a5ae213dfde389f4cc9be51bfeaf2b
    d6308d08b3709634ff82c260535ae77ccce3aa8344e2c9e01429a43d331ec632
    d682b1b96a1940550b86d3c609d06b7cf22cef6d859431563ba425aecf37bd1f
    d6949d7b397a87156042934b0c0d93f1f92f9952bdee7beec365d0fc450185d0
    d6a92b92050fe3d3c3ea6c587a7885b02a8e649f0ee44d4e2755e1f0c6706819
    d6c9876b6d1f1abf0ad6e7e8418ad1d08349f595837031f13272453f6d9e53bb
    d762a976133f610aba4034e68e2bbb49fe3c2d060eb9cd3b6ca99e3ebd4b124e
    d786babec5dfe679ab0e5d8b5a7769eb3cc951898cd0c436393617dfeafbd78a
    d854318f33be26afd52a10224f342085ae95eb268f5ad1e8d0fc673a47dbc15a
    d884bc6e9f8a3b8e2970f4e77b5f9b4fb415176b00b3e085aac43e4ac409b906
    d9155d4699501bea35ca483d40906151e32c4a1b4bca94132ecc0fe983edf89b
    d9cd57929b4f8a3d3b3c456fff08c20be36163a7b78768dbc54ca30f20f8bd75
    d9e699d128a419a9a2922bbf5ec63dbc52126f98f1d57b4ed2bd64c9b08ebf7a
    d9ec87d4bff7412166ff457038db0e978c4017a75b47e0dd25d49fa2b8ca0f72
    daa3a9531a1d700bb2a58ffa169a843c60d1cb4d68366c840830e368cb92871f
    db307b1fd3af975c7026e045af99f04ca2b23eb78f9d2623c90bd1c817e424bf
    dba06743b29408b059d253697dac6e789cfadfdd31061e8dcc6a9650b1c72c44
    dbc05a71307125218d4823b56506faebfae1ff3bbe33968cc7e57f8ac08291e0
    dbea12f3c4290e7a36bfcad8350cc468d3d2851ce2d3434ee7be94426900131b
    dcc40c15f138c126be1bdede237a92204da52332c5b549ac1d53b37ea9942583
    dcd6e2df69b125543c4819836fa6753e8c517d4a10efcf27556a6f39d38aa3e9
    dd051a750c6b42a4d403c2952566a6620fe82c7f47c967214011a562c35fa578
    dd0e02c302d3bce9478b30cc13091c12ab4e755b6d3c2f270d836d463b94f652
    ddbee535b1ae0243e1cd915c883a33cf71b225d176cfbd8bf73d409f556092d8
    ddc4b7d1eac6fd6c81dad80bcf8af19833ac2e4f62a32cce8beffec39d1b64f1
    ddf6e0503c35d183785dc09cd07f2aa8ebd326205b43b13879eeb94b8e2d550e
    de10a81f5e1ee8897c9655e3eb0883638f1b65dabac0745a58c6577212e1c560
    de80ccc7659620b3b850f4cee8af8d1b6e8982dba08a1dafed51e73c04b3107c
    de96a1c318ec697dd6234af6da9af2c42f707030d848f062e7f2e9bb84980c31
    deae0d7d28048178999a88cb84e657e6bbed0b18a4fab6f671db472dce64d370
    deae56185be18652a7b16311a71b5ad321445dddecd81694ea5aa299505d410a
    df25f247581101c5bae35dd28e0da1d2cba19588a35c4871a34ccdac830ccd08
    df9db21017a995e93fdab7135ee2c6d3d7ce0ff660f76bd6d29015854b3a1aa3
    dfe308bbd64274d52e10431b0b640e7a898ba5b553a6622fee81bc2dcac4bc68
    e041a10fd7f99b825fa340a5148302da6aada2dae9840258d9699f2fb9d22869
    e064a3f323ea96b2b47cf1e5b7ee1810d374b9807b8f04923a32af42a80fe352
    e1d127ff4b828a434a3ddc4b57e3274f2d3ac94a7675680e44fda6eedf006553
    e209d54d089fea0a64f8bfb6f75d0edf224aa6711abb567b2063742d42d54063
    e27adef4f90f2b42d0be3b3c03180f32844e82884b3608bc1ed971c51e444ab6
    e29be4c968f48400458a1d6625be931e6910820fede0ce7e0dedacedbd130366
    e2af3787bbe2b388935eaf3fecf78cb1ffbe6f5f7378cd31ed591a1332342654
    e2b6c941d81d92e86aff4d52ff20ae67f684fa2768e7523894ea7e69f16de813
    e31756429720365401dd7382d2950624eb50785fa5289b522ae7e356d64a355e
    e31c75e10bc0cc8490691c61862c7865e7cda831f1ac1ec841e5ebe831204ea2
    e37ee1992d0e21c0367aa4f343d4731336e85b6485b53c4f98800e0e188b6d9c
    e391cc894446ae6df04a74458858a48a28621939d1af6968bf1a785c3e88fc06
    e39739a76769350d67a4b7c54cf8ae86acdf18816e33a49c1a683e87a53f6f75
    e3a3063740a947db9a681ef0e5c0f90c3965dbc02345eb10312bb69273a1e54a
    e43197a6fa09f2743d431b3ca7f0c38ebae9a0df13d24224b25833884852e78c
    e4371a3527f7cca0afaf3d37d53ef901621268d23aa9e2f74c6019876e354fd3
    e4db6176bdf8a92884a0fbd278b2ee56af16880be4e71de7897628735daf636a
    e4efa6a2b3127895b94cffe1b94662f43569ad1bee5bad7fd7e6538d0af7c6d0
    e5e270de1eb6283c691a75ad25134a0fbab50ec778be8c0303327b5846460963
    e6003b91d10d8ea8bddd0b5defa6b9e4562a70c1a612dd378ae89772cc429100
    e63e01810a76e64a1ddf729aa21b7ae46ad689de0a5ecfebdaf944edf6ee1b9d
    e6948287d4d14b58f89dd4c4eb23b122334af1a03b21a210dddbc6e700beffc8
    e6a9a79ff1b7342171f69c406d601d1bbd8dc631293e368ab8deaafef2d9d27a
    e6ad1820b0c10238df8b0ab0873a4c4eea9276ada2737d9143f256bc2b885181
    e6ee168cc49eb9d9bb2bd9d5031d3b949f1ce28acd260118de4a9c92bd247b4c
    e72558004fe09cd10f0273a25178e8c6374bed8a1da79cca21c83828b31c5592
    e72bd0eb10c455664d7da8cc9501295d16029f9ded31ade89781606b7e77b346
    e7cac247fd79c191603b8103ceedfec52b023114e32fb962bbb10047c7771a56
    e83a339d01e80a484eb9dfa7beb6c4ea541386c39d5ef64988d797baf7c33a48
    e85d793a420ff7de280fefbd94eb14720e6fc5ecc59c673f32a3e3327fd73f92
    e885037d73de30a373865837ee5426bacdd4802659431e7b6170c01d4d096977
    e8eade91e7b0af64031e76263bd70b5aa8171cd984747f94ccd6fc5146046d90
    e96db24992b591f972e2cff86fbd0c11ef24ea55b60d74c3f11d3009a98d7ea7
    e973e98e4b79d6b8df7db6dfe1e5f295d43bad7a718eb8767e33a8f1b4aa1c87
    e97be173ea53ac981f7dd3f79e677e089f2a581ea3f5f352ac154b335829cd33
    ea16e965541694e7155b0856dc622cda32ab74ef031db9c2462f7d64a31ee8d3
    eab92f56f20b68ea7af3abfede47b18776637970e2282ba4fd243ec25866ba4f
    eae5cc7bf6d9e6bd5d6e9a6f28aca87d39f0b2dd4584fc16854cef3ba3a30838
    eaf2ade4ce76f74b8d6ab979f536007606e77308a0c33dfedf28d31befd1eaec
    eb10294a1ea23043b20460606c9b378bfbd657180da55d9e446b29cf116df0dc
    eb759b3997c6d33a521db009c1f14c5c979fde3dfeaa4f8ef3ee986ebacd9dd3
    ec237c913535794b11ba4aac0956ca8eda747d8f282f227bf14f57deb39f9a51
    ed3c9c69ba165c625100ec2ce356907d81638b15df6adae98c64094bb3936481
    ed5dd94ede41b680552e2228843df3fa7d81b3336c4e90d16356fad0bc79c9d3
    edaa0106552abf60b8058e6dc98fcd53dd08f058c894cd6471570821a3509614
    edc197e02eda123a0398dc0c6c5ac366e4b58f99421bdc05b4a6cc2f67e5b2e0
    ee28867512ad7a392b536d26c67148b3c1c5089dd2fda4c027549675b9a51ba3
    ee3cd0af241b0b3d6e4ba5e212bd6679a2a3e7247da220978bcaa29e4d4c9b8b
    eeaf1d48a1a11b0a5968d36431c69e9ff7d739031f8f9e3acd894b7fc4800802
    eef06e1c528836f0ced7e7f50d448e7feb5b61638068819694d578d6966d3b18
    ef00fec10761cfe05d396b5fb94ed425c1ca48b1b3ae63b89c2ec967426aad54
    ef2434b735efc6c5727d230eac9d4f439a9439d59946289b024b6e1bcd8f2c80
    ef3141dad7c2adc740f851c50022dc4c2a3a3250162134ff879645978149d6f6
    ef3872904a9f26f79fe86d6ba3f1ecd9ad586ee8c3422667af3f28e15de645e5
    ef8919b2b8eb32d126fbde185ae5169c66d59d2620487d1dbb68beb351bbca3a
    efe726a833564b7d3cf3a0e3f3682ba028e9fae6a845e7167fb4da45d7bd9e96
    f03ff75abd5a5c2e87411c14a30d192d76a54f866ba3af87d50d4db5f521c504
    f04ad3e570f010f1a72a25abe5d621e20fcb3afd79f113b01137bb160509d0b2
    f0aba9d05c5f895409b97c0647ba3593aa72dc02f1bc531cce702b26e743fbf7
    f0e216306cf0e603fb021ac28afffa50d194c8f0e1ea1e9d87ce2a15076f7812
    f1f33132cceb2adc8307ae09dbb2697822d709d63fec4ffa583a1787a993dade
    f1fac4337e18c5305350f4162bd00a60ed25321ee79c9211a053df9d66ff3f84
    f22604b7d6b19b96438528d08de74547c472f3e5de5c30a112d2d4a071bad282
    f2337c628452cf47f3ed2f9cf7faf09190f958ff9301f6f28b4b8d4b33c70431
    f271c43221d9a296f8cd70e66cf3d870469cc47ca41bdb8490dd5272b6c273f4
    f35e3e6b2215a9df177da26f1ee976d4051a634934497b3d7fb753efc1e41c38
    f370e68cd5c943a021b3ecb4e5974b07567ace4a0d917012017819894b100fa4
    f42ed846df8821172cc6bcfc34a284934e1fa2d6584b9dfa0626ae15a47902da
    f46093e3e467e3c82cde943dd93a2a6a1622a4087e89c701fc193ee254108834
    f4638a3e5d3b8090f803e6194f2c29045a40bec0a5b75d8ebb051710f9cb8550
    f4a07c5417c6d966b128cc4faa7c21098e46688d7ab25f8107ab1c06c2e6ac42
    f4eb98dede6b1b704bccc5c57b08c9b6875f3cc4e2a4c53f4cc01224d0ad4142
    f58ee2dfef20f978f286ee12e4723ddc418bb169c541e0691c714479aaa089ef
    f5df22546ae0a51339d71ab7551cccb45c897cfdb5b769f8e3050aa975d9da7a
    f70b1b66b45227d70f4313bd2c82701bf2eccd29301da28f3dfa015c2e8fa0ae
    f74fb16d05ddb76fa4911316cc00baa5e5290304e813f494445ab2989494dd45
    f7f7f0a7d02bb3d33ef03a93bda2cbaf4bc1576e98619bd7b423af052c11927b
    f8070db302a21fcc3f76890379ad48a1b1c4b586aa60960e1755b2ec806923f6
    f8202c20e7f98a8b6b349098e2c506277eb4216334ee2b55f77a158ff7b2eb83
    f841609ed354ab29bf0076a2c1e86c7179c9de47301f5732a7c690d6e809303e
    f84b42e11a850d734890099ebef7a91f9851b016e24736c0f344e6149140f06c
    f89a953b96b7869fcf27973120976f7a97f2095980b4bee010b1bb83abea6104
    f8d03e72b9208f5ba2f3c696b4878602c8a15807b2bed6a39275f5f9cc81b5e8
    f8d17475fba1caaee5334e3499bd4ce4c7e02fead896803c3b8220cafefc3922
    f9137ad8a832a14788a49e1c26947d3b31d7d3415c62b69dc529df5684cf419b
    f9676aed5844a47c7236af97dfcc7e0e515bd1dda7927d8ed01579773101b4fd
    f9709294dc631f68b0cfef00fa20f347405c098c5070dbee8b95a574a4f749c4
    f99cc1fbfb7f3eca9391678ad3ac1aae05196be4db6f08d9b3fda00ab1fc89ab
    f9b3c3bffd4d6578915e6f11cc4a675f8b722880e7695d8e6234b6c164982e59
    f9f8dea356e0e2b5174c91f3997e63df7f2825d06e0237bc2e87768648cd829c
    fa735258afce45203ea9561ce3a515ab6cc976a9860b85c369141f8b337d83b9
    fb0e8187671a15daa8246d3f677adb948b09ea6ce39a2eaf4f21ead6148b307d
    fb33250d3abde8e902bcea4cf47e972b886dcbfe377e1a052b933017677b6432
    fb469f4c48f7f5349d37de997fc49db00f1fc34ecabdc7f9f3aa970d65966921
    fba40610714fd7201f496d3e1d7a7a6553b06c0da937710f6da3fcf8f4409054
    fbafc4d45025e225947bc1ef8215cbaabbffe92aeebb729487b9a1504d911708
    fbb3ca4863c2032e0e2bbe9a409cb0a515f2b5d308519f2b5e2111423331764b
    fc0c2b4db8af8da64c52cd4f65b52785ed0a1b2113f5fea196f69d84f83ae5f3
    fc0f047f5cec5ba2ff999c7c16275df474ea7c364ba5fee76306da11d8addbff
    fc2a73985eab32b26946f2501cfc6d124d280fcdc6097dca768f880adedcfaf3
    fce7a2abdb941a6291d1f2d01b042cc5a9b4b97fbdc9d559e80ee84884d8106f
    fd8600ddef53112fd271d9065325fa403395836083f43a580f38e3bb91777e2c
    fd92221ccb9f8cc6c0b7de0d2cc0e09159ef4246589b6c1326c059782d10b483
    fe423a8391cdcbabb8c922af4639cdf83ec9ae1a926880943bd2d21f6f55e483
    fe9e97159340be9d91c691a094b3da5ef38f10fd184f341a015b54a6d33d4426
    fe9ecd27dfdf79130d17adeaae9637c3b0b20861d95eec3080a5216d74462bb7
    fedb3f71baf20f2120f6e41d956d58da2c4c358479d9eb68b2eacec7d3106fbe
    fee623948d68a5a9cf993bcadb1aa13c9a047745e0be6294dd31390af89f9225
    ff269e1c99f0413b6e97141e3f93deaae64c8edb78f0ab1c8d4a6dabd1a7f70c
    ff91329324aa409b803d670114b155804b4c92fa9262d37ac2abf7a4fa22567b
)
