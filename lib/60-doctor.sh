# ABOUTME: Health checks for keychain, hooks, shadow ref, memory, statusline, and tokens.
# ABOUTME: Backs 'cs -doctor' / 'cs -diag'.

_doctor_ok()   { printf "  ${GREEN}[ OK ]${NC} %s\n" "$1"; }
_doctor_warn() { printf "  ${YELLOW}[WARN]${NC} %s\n" "$1"; DOCTOR_WARN=$((DOCTOR_WARN+1)); }
_doctor_fail() { printf "  ${RED}[FAIL]${NC} %s\n" "$1"; DOCTOR_FAIL=$((DOCTOR_FAIL+1)); }
_doctor_info() { printf "  ${DIM}[INFO]${NC} %s\n" "$1"; }

# True when the settings file parses as JSON. Every settings check below reads
# it through jq with stderr discarded, where a parse failure is indistinguishable
# from an empty result — which is how a single syntax error produced a screen of
# OKs: no hooks missing, no hook paths broken, "0 hooks, 0 MCPs", statusline
# "not registered (optional)". Consumers ask this first and say "unreadable"
# instead of "none".
# CALLERS MUST CHECK `command -v jq` FIRST. With no jq this returns false via
# exit 127, which is indistinguishable from a parse failure — so an unguarded
# caller states, falsely and with confidence, that a perfectly good settings
# file is malformed. That is the lying-diagnostic class this whole family of
# gates exists to remove.
_doctor_settings_parse_ok() {  # settings
    jq -e . "$1" >/dev/null 2>&1
}

# A jq definition of every hook in settings.json: .hooks is event -> [{matcher,
# hooks: [{type, command, ...}]}]. Install and uninstall keep whatever else the
# user wrote there (an event that is not a list, an entry or a hook that is
# not an object), and Claude Code runs none of it as a hook, so only the
# objects in the lists are walked; anything else would stop jq mid-stream.
_DOCTOR_JQ_HOOKS='def cs_hooks: objects | .hooks | objects | .[] | arrays | .[] | objects | .hooks | arrays | .[] | objects;'

_doctor_check_settings_valid() {
    local settings="${CS_CLAUDE_DIR:-$HOME/.claude}/settings.json"
    # Something there that is not a regular file (a FIFO, a device, a
    # directory) is never opened: reading a FIFO waits for a writer. Every
    # settings check below tests -f before it reads.
    if [ -e "$settings" ] && [ ! -f "$settings" ]; then
        _doctor_fail "Settings: $settings is not a regular file, so cs did not read it"
        return 0
    fi
    # A missing file is the hooks check's story to tell, with its own advice.
    [ -f "$settings" ] || return 0
    if ! command -v jq >/dev/null 2>&1; then
        _doctor_warn "Settings: jq not installed; $settings could not be validated"
        return 0
    fi
    if _doctor_settings_parse_ok "$settings"; then
        _doctor_ok "Settings: $settings is valid JSON"
    else
        _doctor_fail "Settings: $settings is not valid JSON — fix it first; every check below that reads it is unreliable"
    fi
}

_doctor_check_keychain() {
    local script
    if ! script=$(find_secrets_script); then
        _doctor_warn "Keychain: cs-secrets binary not found on PATH"
        return
    fi
    local backend_line
    backend_line=$("$script" backend 2>/dev/null | grep '^Storage backend:' | head -1 || true)
    if [ -z "$backend_line" ]; then
        _doctor_fail "Keychain: cs-secrets backend check failed"
        return
    fi
    _doctor_ok "Keychain: ${backend_line#Storage backend: }"
}

_doctor_check_hooks_registered() {
    local hooks_dir="$HOOKS_DEPLOY_DIR"
    local settings="${CS_CLAUDE_DIR:-$HOME/.claude}/settings.json"
    if [ ! -f "$settings" ]; then
        _doctor_warn "Hooks: $settings not found (cs may not be installed via install.sh)"
        return
    fi
    if [ ! -d "$hooks_dir" ]; then
        _doctor_warn "Hooks: directory $hooks_dir not found"
        return
    fi
    local names registered missing=()
    names=$(cd -- "$hooks_dir" && ls *.sh 2>/dev/null || true)
    [ -z "$names" ] && { _doctor_warn "Hooks: no .sh files in $hooks_dir"; return; }
    if ! command -v jq >/dev/null 2>&1; then
        _doctor_warn "Hooks: jq not installed; registration in $settings could not be checked"
        return
    fi
    if ! _doctor_settings_parse_ok "$settings"; then
        _doctor_fail "Hooks: cannot read $settings (invalid JSON); registration unknown"
        return
    fi
    # The registered set is the hook COMMANDS, not the whole file. Matching the
    # file as text passed a broken install whenever a hook path lingered in an
    # unrelated permission rule or env value: the hook never fires, and doctor
    # called the install healthy.
    if ! registered=$(jq -r "$_DOCTOR_JQ_HOOKS"' cs_hooks | .command | strings' "$settings" 2>/dev/null); then
        _doctor_fail "Hooks: cannot read the hook events in $settings; registration unknown"
        return
    fi
    local name lib is_lib
    while IFS= read -r name; do
        [ -z "$name" ] && continue
        # Hook libraries are sourced by the hooks, never invoked by Claude Code,
        # so they ship into the deploy dir without ever being named in
        # settings.json. Absent this skip, the glob below reports every one of
        # them as a missing registration on a correct install.
        is_lib=0
        for lib in "${CS_HOOK_LIBS[@]}"; do
            [ "$name" = "$lib" ] && { is_lib=1; break; }
        done
        [ "$is_lib" = 1 ] && continue
        case "$registered" in
            *"/$name"*) ;;
            *) missing+=("$name") ;;
        esac
    done <<< "$names"
    if [ ${#missing[@]} -eq 0 ]; then
        _doctor_ok "Hooks: all registered in settings.json"
    else
        _doctor_fail "Hooks: missing in settings.json: ${missing[*]}"
    fi
}

_doctor_check_hook_files_executable() {
    local hooks_dir="$HOOKS_DEPLOY_DIR"
    if [ ! -d "$hooks_dir" ]; then
        _doctor_warn "Hooks: directory $hooks_dir not found"
        return
    fi
    local non_exec=()
    local f
    for f in "$hooks_dir"/*.sh; do
        [ -e "$f" ] || continue
        if [ ! -x "$f" ]; then
            non_exec+=("$(basename "$f")")
        fi
    done
    if [ ${#non_exec[@]} -eq 0 ]; then
        _doctor_ok "Hooks: all files executable"
    else
        _doctor_fail "Hooks: not executable: ${non_exec[*]}"
    fi
}

# True when the current directory is the cs source checkout that produced the
# install: it holds hooks/, install.sh and bin/cs, and its bin/cs carries the
# version install.sh stamped into the deploy directory.
_doctor_in_installed_checkout() {
    local hooks_dir="$HOOKS_DEPLOY_DIR"
    [ -d "hooks" ] && [ -f "install.sh" ] && [ -f "bin/cs" ] || return 1

    # Those three names are not proof this checkout produced the install. Any
    # directory holding them passes, and a scratch copy of the repo is an
    # ordinary thing to be standing in — comparing its hooks against the
    # deployed ones reports drift naming files nobody edited, and advises
    # `./install.sh`, which from there installs something else. install.sh
    # stamps the deploy directory with the version it shipped, so compare
    # against that and stay silent when it is a different tree.
    # Both reads are guarded on the file existing rather than leaning on 2>/dev/null:
    # a missing file makes the first stage of the pipe exit non-zero, pipefail
    # promotes that to the assignment, and errexit ends the whole run here — so
    # every check after this one would silently never print. A machine with
    # nothing installed has no stamp, which is the ordinary case, not an error.
    local src_version="" deployed_version=""
    [ -f "bin/cs" ] &&
        src_version=$(sed -n 's/^VERSION="\([^"]*\)".*/\1/p' bin/cs 2>/dev/null | head -1)
    [ -f "$hooks_dir/.version" ] &&
        deployed_version=$(tr -d '[:space:]' < "$hooks_dir/.version" 2>/dev/null)
    [ -n "$src_version" ] && [ "$src_version" = "$deployed_version" ]
}

# Compares deployable artifacts in the current directory's cs source checkout
# (hooks/*.sh, hooks/*.md, commands/*.md, skills/*/SKILL.md) against their deployed
# copies. A source edit only takes effect once install.sh deploys it, so
# silent drift between the two means the running install doesn't match what
# the source says it does. Silent outside the checkout that produced the
# install.
_doctor_check_hook_drift() {
    local hooks_dir="$HOOKS_DEPLOY_DIR"
    local commands_dir="${CS_COMMANDS_DIR:-$HOME/.claude/commands}"
    local skills_dir="${CS_SKILLS_DIR:-$HOME/.claude/skills}"
    _doctor_in_installed_checkout || return 0

    local clean=1

    # area label, deploy root, source paths — reported per artifact kind.
    # Skills deploy as <name>/SKILL.md; everything else deploys flat, keyed
    # on the source path shape so the label stays purely cosmetic. A deployed
    # copy cs did not write (_cs_owns_file, as install.sh decides) is one
    # ./install.sh keeps as the user's, so it is named apart, with advice
    # that can clear it.
    _drift_scan() {
        local label="$1" deploy_root="$2"
        shift 2
        local drifted=() users_copies=() missing=() src name deployed
        for src in "$@"; do
            [ -e "$src" ] || continue
            if [[ "$src" == */SKILL.md ]]; then
                name=$(basename "$(dirname "$src")")
                deployed="$deploy_root/$name/SKILL.md"
            elif [[ "$src" == skills/*/scripts/* ]]; then
                name="${src#skills/}"
                deployed="$deploy_root/$name"
            elif [[ "$src" == mods/* ]]; then
                name="${src#mods/}"
                deployed="$deploy_root/$name"
            else
                name=$(basename "$src")
                deployed="$deploy_root/$name"
            fi
            if [ ! -f "$deployed" ]; then
                missing+=("$name")
            elif ! cmp -s "$src" "$deployed"; then
                if _cs_owns_file "$deployed"; then
                    drifted+=("$name")
                else
                    users_copies+=("$name")
                fi
            fi
        done
        if [ ${#drifted[@]} -gt 0 ]; then
            _doctor_warn "$label drift: deployed copy differs from source: ${drifted[*]} (run ./install.sh)"
            clean=0
        fi
        if [ ${#users_copies[@]} -gt 0 ]; then
            _doctor_warn "$label drift: deployed copy differs from source: ${users_copies[*]} (kept as yours, so ./install.sh does not replace it; move it aside, then run ./install.sh to get cs's copy)"
            clean=0
        fi
        if [ ${#missing[@]} -gt 0 ]; then
            _doctor_warn "$label drift: not deployed: ${missing[*]} (run ./install.sh)"
            clean=0
        fi
    }

    _drift_scan "Hook" "$hooks_dir" hooks/*.sh hooks/*.png hooks/*.md
    _drift_scan "Command" "$commands_dir" commands/*.md
    _drift_scan "Skill" "$skills_dir" skills/*/SKILL.md skills/*/scripts/*.sh
    local mod_srcs=() kept src
    for src in mods/*/.claude-plugin/plugin.json mods/*/hooks/* mods/*/tips.json; do
        for kept in ${CS_MODS_KEPT_OUT[@]+"${CS_MODS_KEPT_OUT[@]}"}; do
            case "$src" in "mods/$kept/"*) continue 2 ;; esac
        done
        mod_srcs+=("$src")
    done
    _drift_scan "Mod" "$skills_dir" ${mod_srcs[@]+"${mod_srcs[@]}"}

    if [ "$clean" = "1" ]; then
        _doctor_ok "Deploy drift: hooks, commands, skills, and mods match checkout source"
    fi
}

# Holds the installed picker to the checkout install.sh copied it from, which
# install.sh records in the deploy directory's .tui-origin ("checkout <path>"
# or "release"), so doctor checks it from any folder. install.sh copies a
# cs-tui it never builds, so a merge that rewrites tui/src leaves both the
# cargo build and the installed copy where they were, and the picker runs
# stale with nothing to say so. Two facts are read: the build is older than a
# file cargo would rebuild it from (cargo's own test is an mtime test too),
# and the installed bytes are not the build's. Silent with no installed
# picker, a release picker, a picker that is a symlink (install.sh keeps a
# link to content it did not write, so the picker is the user's own), and a
# recorded checkout with no build. With no usable record, or a recorded
# checkout that no longer holds the TUI, one untagged line says the picker was
# not checked and what fixes that.
_doctor_check_tui_build() {
    local installed="$HOME/.local/bin/cs-tui" origin_file="$HOOKS_DEPLOY_DIR/.tui-origin"
    [ -f "$installed" ] || return 0
    [ ! -L "$installed" ] || return 0

    local origin="" checkout shown
    [ -f "$origin_file" ] && { origin=$(cat "$origin_file" 2>/dev/null) || origin=""; }
    # install.sh writes one line; a record of more is not one it wrote, so no
    # line of it is taken for the checkout.
    case "$origin" in
        release) return 0 ;;
        *$'\n'*) checkout="" ;;
        "checkout /"*) checkout="${origin#checkout }" ;;
        *) checkout="" ;;
    esac
    if [ -z "$checkout" ]; then
        printf '  %s\n' "cs-tui: not checked: nothing in $origin_file says where $installed came from; the next ./install.sh from your checkout records it, and cs -update records it where a release picker exists for this platform (and replaces a checkout-built picker with the release one)"
        return 0
    fi
    # One trailing slash is dropped, so the rows join the path to tui/ with one.
    [ "$checkout" = / ] || checkout="${checkout%/}"
    # The checkout path as cs prints any name (_printable_name), so a control
    # character in it cannot drive the terminal; the advice commands quote it
    # with %q instead, so they paste back as the same path.
    shown=$(_printable_name "$checkout")
    if [ ! -f "$checkout/tui/Cargo.toml" ]; then
        printf '  %s\n' "cs-tui: not checked: $installed came from $shown, which holds no tui/Cargo.toml now; run ./install.sh from your checkout, or cs -update"
        return 0
    fi

    # The build install.sh ships: tui/target/release/cs-tui, unless bin/cs-tui
    # is newer. install.sh, the advice below, must be able to clear the row.
    local build="bin/cs-tui"
    if [ -f "$checkout/tui/target/release/cs-tui" ] && { [ ! -f "$checkout/$build" ] || [ "$checkout/tui/target/release/cs-tui" -nt "$checkout/$build" ]; }; then
        build="tui/target/release/cs-tui"
    fi
    [ -f "$checkout/$build" ] || return 0

    # Cargo rebuilds only from the files rustc reads, so under tui/src only
    # *.rs counts: a .DS_Store or a merge's .orig newer than the build is no
    # reason to rebuild, and a rebuild would not clear a row that counted it.
    # Paths are relative to the checkout, so its name never reaches -path.
    local inputs=() input newer quoted
    printf -v quoted '%q' "$checkout"
    if ! newer=$(
        cd -- "$checkout" || exit 1
        for input in tui/src tui/Cargo.toml tui/Cargo.lock tui/build.rs tui/.cargo/config.toml; do
            [ -e "$input" ] && inputs+=("$input")
        done
        find "${inputs[@]}" -type f \( ! -path 'tui/src/*' -o -name '*.rs' \) -newer "$build" 2>/dev/null
    ); then
        _doctor_warn "cs-tui: could not read the TUI source under $shown/tui to compare it with the build $shown/$build"
        return 0
    fi
    if [ -n "$newer" ]; then
        _doctor_warn "cs-tui: the TUI source under $shown/tui changed after the build $shown/$build, so the installed picker may be stale (run cargo build --release --manifest-path $quoted/tui/Cargo.toml, then $quoted/install.sh)"
    elif ! cmp -s "$checkout/$build" "$installed"; then
        _doctor_warn "cs-tui: the installed $installed differs from the build $shown/$build (run $quoted/install.sh)"
    else
        _doctor_ok "cs-tui: the installed picker matches the build $shown/$build"
    fi
}

# The session-history skill's search, the past-conversations block and the
# search mirror all run ripgrep; installed without it, they do nothing, and
# the hooks say so to no one. Reported only when the skill is installed, with
# the command the installer would offer (one for root when this user has no
# sudo), or ripgrep's page when this machine has no package manager cs knows.
# An rg that is not an executable file counts as missing: nothing can run it.
_doctor_check_session_history() {
    [ -f "${CS_SKILLS_DIR:-$HOME/.claude/skills}/session-history/scripts/search.sh" ] || return 0
    if _cs_rg_on_path > /dev/null; then
        _doctor_ok "Session history: ripgrep (rg) found"
        return 0
    fi
    # Only the words in _CS_RG_HOW are wanted, whichever status the plan has.
    _cs_ripgrep_install_plan || true
    _doctor_warn "Session history: ripgrep (rg) is not on PATH, so the session-history search, the past-conversations block and the search mirror do nothing (to install it, $_CS_RG_HOW)"
}

# iTerm2 awareness, reported only when running inside iTerm2: the tab title
# ships via native escapes regardless; the attention dock bounce needs the
# it2 utilities from iTerm2 shell integration (~/.iterm2, not on PATH).
_doctor_check_iterm2() {
    [ "${TERM_PROGRAM:-}" = "iTerm.app" ] || return 0
    if [ -n "${CS_NO_ITERM2:-}" ]; then
        _doctor_ok "iTerm2: integrations disabled (CS_NO_ITERM2)"
    elif [ -x "${CS_IT2_DIR:-$HOME/.iterm2}/it2attention" ]; then
        _doctor_ok "iTerm2: attention bounce active (it2 utilities found)"
    else
        _doctor_ok "iTerm2: attention bounce off (shell integration not installed)"
    fi
}

# One row per session `cs <name> --remote` serves or served: cs records the
# server's pid in .cs/local/remote.pid, and a process it starts beside the
# server removes the file once the server exits. A file whose pid no longer
# runs that server (_remote_server_pid) means that process never got to (it
# was killed, or the machine restarted), and the pid is gone or belongs to
# another program by now. The doctor removes such a file and says so.
_doctor_check_remote() {
    local f meta name pid
    for f in "$SESSIONS_ROOT"/*/.cs/local/remote.pid; do
        [ -e "$f" ] || continue
        meta="${f%/local/remote.pid}"
        name="$(basename "$(dirname "$meta")")"
        if pid=$(_remote_server_pid "$meta" "$name"); then
            _doctor_ok "Remote: $name is served by claude remote-control (PID $pid)"
            continue
        fi
        pid=$(head -n 1 "$f" 2>/dev/null | tr -d '[:space:]') || pid=""
        if rm -f "$f" 2>/dev/null && [ ! -e "$f" ]; then
            _doctor_warn "Remote: $name's .cs/local/remote.pid named PID ${pid:-(none)}, which is no longer $name's claude remote-control server, and nothing removed it when that server ended; removed it now."
        else
            _doctor_warn "Remote: $name's .cs/local/remote.pid named PID ${pid:-(none)}, which is no longer $name's claude remote-control server, and could not be removed: $f"
        fi
    done
}

# Spawn hygiene, all best-effort warnings:
#   - .seed.stale and .brief.md.stale files accumulate in .spawn/ (the launch
#     path sets aged-out seeds aside but never deletes them),
#   - a cs -spawn killed before it published leaves its .<name>.seed.XXXXXX
#     staging file, which no launch reads and nothing else removes,
#   - an open killed outright leaves the seed it claimed under
#     .<name>.seed.claim.<pid>, which no later open reads,
#   - a pending .seed for a session that does not exist blocks re-spawning
#     that name until it is removed,
#   - a spawned-by pointer at a deleted session sends the drain notify nowhere,
#   - a tmux session named 'cs' without the @cs_managed stamp is one cs -spawn
#     will refuse to reuse.
_doctor_check_spawn() {
    local spawn_dir="$SESSIONS_ROOT/.spawn"
    local stale=() orphan=() dangling=() abandoned=() clean=1
    local f name suffix now

    if [ -d "$spawn_dir" ]; then
        # The aged-out suffixes are the .stale ones in cs -spawn's own list.
        for suffix in $(_spawn_staging_suffixes); do
            case "$suffix" in *.stale) ;; *) continue ;; esac
            for f in "$spawn_dir"/*"$suffix"; do
                [ -e "$f" ] || continue
                stale+=("$(basename "$f")")
            done
        done
        for f in "$spawn_dir"/*.seed; do
            [ -e "$f" ] || continue
            name=$(basename "$f" .seed)
            is_session_dir "$SESSIONS_ROOT/$name" || orphan+=("$name")
        done
        # A spawn runs for well under a minute; an older staging file is one
        # whose spawn was killed before it published.
        now=$(date +%s)
        for f in "$spawn_dir"/.*.seed.??????; do
            [ -e "$f" ] || continue
            [ $(( now - $(_epoch_mtime "$f") )) -gt 60 ] || continue
            abandoned+=("$(basename "$f")")
        done
        # A claim is held by an open still at the consent ask while its pid
        # runs; once the pid is gone, nothing puts the seed back. Another
        # user's open holds its claim too, so only a pid this process can
        # see is gone counts, as for the retire and finish rows below.
        for f in "$spawn_dir"/.*.seed.claim.[0-9]*; do
            [ -e "$f" ] || continue
            [ "$(_doctor_pid_verdict "${f##*.}")" = stale ] || continue
            abandoned+=("$(basename "$f")")
        done
    fi
    if [ ${#abandoned[@]} -gt 0 ]; then
        _doctor_warn "Spawn staging: ${#abandoned[@]} file(s) left in .spawn/ by an interrupted cs -spawn or open (never read; safe to delete): ${abandoned[*]}"
        clean=0
    fi
    if [ ${#stale[@]} -gt 0 ]; then
        _doctor_warn "Spawn seeds: ${#stale[@]} aged-out .stale file(s) in .spawn/ (nothing prunes them; safe to delete): ${stale[*]}"
        clean=0
    fi
    if [ ${#orphan[@]} -gt 0 ]; then
        _doctor_warn "Spawn seeds: pending seed(s) with no session: ${orphan[*]} (cs -spawn refuses these names until the seed is removed)"
        clean=0
    fi

    # An unattended run's folder outlives a session removed by hand, and
    # cs -spawn --unattended refuses the name while it is there.
    local leftover=()
    for f in "$SESSIONS_ROOT/.unattended"/*; do
        [ -d "$f" ] || continue
        name=$(basename "$f")
        is_session_dir "$SESSIONS_ROOT/$name" || leftover+=("$name")
    done
    if [ ${#leftover[@]} -gt 0 ]; then
        _doctor_warn "Unattended runs: run folder(s) in .unattended/ with no session: ${leftover[*]} (cs -spawn --unattended refuses these names until the folder is removed)"
        clean=0
    fi

    local dir sb spawner
    while IFS= read -r -d '' dir; do
        is_session_dir "$dir" || continue
        sb="$dir/.cs/local/spawned-by"
        [ -s "$sb" ] || continue
        IFS= read -r spawner < "$sb" || true
        spawner=$(printf '%s' "$spawner" | tr -d '[:space:]')
        [ -n "$spawner" ] || continue
        is_session_dir "$SESSIONS_ROOT/$spawner" || dangling+=("$(basename "$dir") -> $spawner")
    done < <(find "$SESSIONS_ROOT" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -print0 2>/dev/null | sort -z)
    if [ ${#dangling[@]} -gt 0 ]; then
        _doctor_warn "Spawn links: spawned-by names a missing session: ${dangling[*]} (the drain notify goes nowhere)"
        clean=0
    fi

    if command -v "${CS_TMUX_BIN:-tmux}" >/dev/null 2>&1 && _tmux has-session -t =cs 2>/dev/null; then
        if ! _cs_tmux_managed; then
            _doctor_warn "tmux: a session named 'cs' exists but is not cs-managed (@cs_managed unset); cs -spawn will refuse to use it"
            clean=0
        fi
    fi

    # An `if` (not `[ ... ] && ...`) so the function returns 0 even when a
    # warning fired: under `set -e` a non-zero return here would abort the
    # whole `cs -doctor` run before its later checks and the summary.
    if [ "$clean" = "1" ]; then
        _doctor_ok "Spawn: no stale seeds, dangling spawned-by links, or foreign 'cs' tmux session"
    fi
}

# Compares the version stamped into the deployed hooks directory at install
# time against this binary's VERSION. A mismatch means cs was updated without
# re-deploying its artifacts (or vice versa). Skips silently when no stamp
# exists.
_doctor_check_deployed_version() {
    local stamp="$HOOKS_DEPLOY_DIR/.version"
    [ -f "$stamp" ] || return 0
    local deployed
    deployed=$(cat "$stamp" 2>/dev/null || true)
    [ -n "$deployed" ] || return 0
    if [ "$deployed" = "$VERSION" ]; then
        _doctor_ok "Deployed version: artifacts stamped $deployed match cs $VERSION"
    else
        _doctor_warn "Deployed version: artifacts stamped $deployed but cs is $VERSION (run install.sh)"
    fi
}

# Inverse of _doctor_check_hooks_registered: walks every hook command in
# settings.json and warns when its `command` path doesn't exist on disk.
# Catches orphans left behind by feature branches that registered a hook
# without ever shipping the corresponding file.
_doctor_check_settings_hooks_resolve() {
    local claude_dir="${CS_CLAUDE_DIR:-$HOME/.claude}"
    local settings="$claude_dir/settings.json"
    if [ ! -f "$settings" ]; then
        return
    fi
    if ! command -v jq >/dev/null 2>&1; then
        _doctor_warn "Hook paths: jq not installed; $settings could not be read"
        return
    fi
    if ! _doctor_settings_parse_ok "$settings"; then
        _doctor_fail "Hook paths: cannot read $settings (invalid JSON)"
        return
    fi
    local commands
    if ! commands=$(jq -r "$_DOCTOR_JQ_HOOKS"' cs_hooks | .command | strings' "$settings" 2>/dev/null); then
        _doctor_fail "Hook paths: cannot read the hook events in $settings"
        return
    fi
    if [ -z "$commands" ]; then
        _doctor_ok "Hook paths: no hooks registered in settings.json"
        return
    fi
    local missing=() cmd resolved
    while IFS= read -r cmd; do
        [ -z "$cmd" ] && continue
        resolved="${cmd/#~/$HOME}"
        resolved="${resolved%% *}"
        # Only validate commands that reference a script by absolute path. Inline
        # shell snippets (e.g. `if [ -z "$TMUX" ]; then ...`) and wrapped commands
        # (`bash ...`) are valid hooks, not file paths — skip them so they are not
        # mis-reported as missing files.
        case "$resolved" in
            /*) ;;
            *) continue ;;
        esac
        if [ ! -f "$resolved" ]; then
            missing+=("$(basename "$resolved")")
        fi
    done <<< "$commands"
    if [ ${#missing[@]} -eq 0 ]; then
        _doctor_ok "Hook paths: all registered hooks resolve to existing files"
    else
        _doctor_warn "Hook paths: ${#missing[@]} registered hook(s) point at missing files: ${missing[*]}"
    fi
}

_doctor_check_worktrees() {
    local root="$SESSIONS_ROOT"
    local d name base_name base_dir d_real pinned head_branch
    for d in "$root"/*@*; do
        [ -d "$d" ] || continue
        name=$(basename "$d")
        base_name="${name%%@*}"
        base_dir=$(_resolve_session_dir "$base_name")
        if [ ! -d "$base_dir" ]; then
            _doctor_warn "Worktrees: $name has no base session '$base_name'"
            continue
        fi
        # Ask git for the path so both sides of the comparison come from the
        # same binary; a shell's own spelling of the directory need not match
        # git's.
        d_real=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) \
            || d_real=$(cd -- "$d" 2>/dev/null && pwd -P || echo "$d")
        if ! git -C "$base_dir" worktree list --porcelain 2>/dev/null \
            | grep -qx "worktree $d_real"; then
            _doctor_warn "Worktrees: $name is not a registered worktree of $base_name (pruned or created by hand?)"
            continue
        fi
        pinned=$(_read_local_state "$d/.cs/local/state" task_branch)
        head_branch=$(git -C "$d" branch --show-current 2>/dev/null || echo "")
        if [ -n "$pinned" ] && [ "$head_branch" != "$pinned" ]; then
            _doctor_warn "Worktrees: $name HEAD is '$head_branch', expected '$pinned'"
            continue
        fi
        # "Fully merged" needs the tip strictly behind base HEAD: a fresh
        # worktree's branch sits AT base HEAD, where is-ancestor is also true.
        if [ -n "$pinned" ] \
            && git -C "$base_dir" merge-base --is-ancestor "$pinned" HEAD 2>/dev/null \
            && [ "$(git -C "$base_dir" rev-parse "$pinned" 2>/dev/null)" != "$(git -C "$base_dir" rev-parse HEAD 2>/dev/null)" ]; then
            _doctor_warn "Worktrees: $name branch $pinned is fully merged; retire it with: /finish ${name#*@} in $base_name"
        else
            _doctor_ok "Worktrees: $name on ${head_branch:-<detached>}"
        fi
    done
}

# The rows cs -checkouts prints, under the sessions root and so outside any
# session's checks, each with its next action (D1): a live claim, and an
# operation the next take or commit replays, as INFO; every other row as a
# WARN. Prints nothing when there are no rows.
_doctor_check_checkouts() {
    local rows row
    rows=$(_checkout_status_rows)
    [ -n "$rows" ] || return 0
    echo ""
    echo "  Checkouts: job claims, and the operations and requests cs has not settled"
    while IFS= read -r row; do
        case "${row%%$'\037'*}" in
            claim | fenced | completing) _doctor_info "$(_checkout_status_line "$row")" ;;
            *) _doctor_warn "$(_checkout_status_line "$row")" ;;
        esac
    done <<< "$rows"
}

_doctor_check_codex_profile() {
    local file script folder prefix line event="" trusted="" entry untrusted=""
    file=$(_codex_profile_file)
    [ -e "$file" ] || [ -L "$file" ] || return 0
    script=$(_codex_hook_file)
    if ! _codex_profile check 2>/dev/null; then
        _doctor_warn "Codex profile: missing or changed cs hooks in $file. Delete any codex-hook.sh definition there, open the session with --codex and trust all six hooks in /hooks."
        return
    fi
    if [ ! -f "$script" ] || [ ! -x "$script" ]; then
        _doctor_warn "Codex profile: $script is missing or not executable. Run cs -update."
        return
    fi
    # Codex numbers the groups within each event. Other hooks may precede
    # ours, so report the presence of entries without claiming a hash match.
    # An entry names the file by its real path, also when CODEX_HOME is a link.
    folder=$(cd -- "${file%/*}" && pwd -P) || return 1
    prefix=$(jq -nr --arg file "$folder/${file##*/}" '$file | @json') || return 1
    prefix="[hooks.state.${prefix%\"}:"
    local key='^(session_start|user_prompt_submit|pre_tool_use|post_tool_use|stop|session_end):[0-9]+:[0-9]+"\]$'
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "$prefix"*)
                event=""
                if [[ ${line#"$prefix"} =~ $key ]]; then
                    event=${BASH_REMATCH[1]}
                fi ;;
            "["*) event="" ;;
            'trusted_hash = "'?*'"')
                trusted="$trusted $event" ;;
        esac
    done < "$file"
    for entry in session_start:SessionStart user_prompt_submit:UserPromptSubmit pre_tool_use:PreToolUse \
        post_tool_use:PostToolUse stop:Stop session_end:SessionEnd; do
        case "$trusted " in
            *" ${entry%%:*} "*) ;;
            *) untrusted="${untrusted:+$untrusted, }${entry#*:}" ;;
        esac
    done
    if [ -n "$untrusted" ]; then
        _doctor_warn "Codex profile: no trust entry for $untrusted. Open the session with --codex and trust the hooks in /hooks."
    else
        _doctor_ok "Codex profile: $file has all six trust entries and $script is executable"
    fi
}

_doctor_check_shadow_ref() {
    local dir="${CLAUDE_SESSION_DIR:-$PWD}"
    if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        _doctor_warn "Shadow ref: session directory is not a git repo"
        return
    fi
    # Autosave is per-conversation: refs/worktree/cs/session/<uuid>, keyed on
    # the session_id of the conversation that made the edit. The caller's own
    # id comes first: .cs/local/state holds one id per checkout, rebound by the
    # lead only, so a teammate would be judged by the lead's ref. The recorded
    # id covers a plain shell in the session; CS_CLAUDE_SESSION_ID is the
    # launch id and goes stale after the first /clear, so it comes last.
    local uuid ref=""
    if [ "${CS_AGENT:-}" = codex ]; then
        uuid=$(_read_local_state "${CLAUDE_SESSION_META_DIR:-$dir/.cs}/local/state" codex_session_id)
    else
        uuid="${CLAUDE_CODE_SESSION_ID:-}"
        [ -n "$uuid" ] || uuid=$(_read_local_state "${CLAUDE_SESSION_META_DIR:-$dir/.cs}/local/state" claude_session_id)
        [ -n "$uuid" ] || uuid="${CS_CLAUDE_SESSION_ID:-}"
    fi
    if [[ "$uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        ref="refs/worktree/cs/session/$uuid"
    fi
    local shadow_sha=""
    [ -n "$ref" ] && shadow_sha=$(git -C "$dir" show-ref --verify "$ref" 2>/dev/null | awk '{print $1}' || true)
    # No ref is not evidence of a broken hook: autosave fires on Edit/Write
    # only, and SessionEnd deletes a conversation's ref on a clean /clear, so a
    # dirty tree with no ref is the normal state before the first Edit/Write.
    # What doctor can still check is that the hook which would write it is
    # registered: the file and registration rows enumerate what IS deployed or
    # registered, so a hook missing from both is invisible to them. An absent
    # or unreadable settings file is reported by those rows already.
    if [ -z "$ref" ]; then
        _doctor_ok "Shadow ref: no conversation id to check"
    elif [ -n "$shadow_sha" ]; then
        local ts now age
        ts=$(git -C "$dir" log -1 --format=%ct "$shadow_sha" 2>/dev/null || echo 0)
        now=$(date +%s)
        age=$((now - ts))
        _doctor_ok "Shadow ref: $ref present (${age}s old)"
    elif [ "${CS_AGENT:-}" = codex ]; then
        _doctor_ok "Shadow ref: no snapshot for this conversation yet (autosave runs on apply_patch)"
    else
        local settings="${CS_CLAUDE_DIR:-$HOME/.claude}/settings.json" commands
        if [ -f "$settings" ] && command -v jq >/dev/null 2>&1 && _doctor_settings_parse_ok "$settings"; then
            # A registration counts only if it runs the hook on both Write and
            # Edit (the hook exits at once for any other tool) and the command
            # is the hook itself, not a script whose name merely ends the same
            # way. The matcher is a regex, as Claude Code reads it; an empty or
            # "*" matcher covers every tool. An invalid regex counts as no
            # match for its own entry only, since a registration under it
            # cannot fire; the entries after it are still read. As for every
            # hook doctor reads, only the objects in the lists are walked.
            if ! commands=$(jq -r '
                objects | .hooks | objects | .PostToolUse | arrays | .[] | objects
                | select((.matcher // "") as $m
                    | $m == "" or $m == "*"
                      or (try (("Write" | test("^(" + $m + ")$")) and ("Edit" | test("^(" + $m + ")$"))) catch false))
                | .hooks | arrays | .[] | objects | .command | strings
                | select(test("(^|[ /])autosave-commits\\.sh$"))
            ' "$settings" 2>/dev/null); then
                _doctor_warn "Shadow ref: cannot read the PostToolUse hooks in $settings; autosave's registration unknown"
                return
            fi
            if [ -z "$commands" ]; then
                _doctor_warn "Shadow ref: autosave-commits.sh is not registered for PostToolUse on Write and Edit in $settings; edits are not snapshotted"
                return
            fi
        fi
        _doctor_ok "Shadow ref: no snapshot for this conversation yet (autosave runs on Edit/Write)"
    fi
}

_doctor_check_claude_audit() {
    local claude_dir="${CS_CLAUDE_DIR:-$HOME/.claude}"
    local settings="$claude_dir/settings.json"
    if [ ! -f "$settings" ]; then
        _doctor_warn "Audit: $settings not found"
        return
    fi
    if ! command -v jq >/dev/null 2>&1; then
        _doctor_warn "Audit: jq not installed; $settings could not be read"
        return
    fi
    if ! _doctor_settings_parse_ok "$settings"; then
        _doctor_fail "Audit: cannot read $settings (invalid JSON)"
        return
    fi
    # Hooks are counted as cs_hooks walks them, one per hook object.
    local counts hooks_count mcps_count perms_count env_count
    if ! counts=$(jq -r "$_DOCTOR_JQ_HOOKS"'
        "\([cs_hooks] | length) " +
        "\(.mcpServers // {} | length) " +
        "\(((.permissions.allow // []) + (.permissions.deny // [])) | length) " +
        "\(.env // {} | length)"
    ' "$settings" 2>/dev/null); then
        _doctor_warn "Audit: cannot count the hooks, MCPs, permission rules and env vars in $settings"
        return
    fi
    read -r hooks_count mcps_count perms_count env_count <<< "$counts"
    _doctor_ok "Audit: ${hooks_count} hooks, ${mcps_count} MCPs, ${perms_count} perm rules, ${env_count} env vars in settings.json"
}

# Twin: _statusline_chains_to_cs in install.sh.in.
# Follows a bare path (~-prefixed or absolute) with optional arguments; interpreters, quoted paths and $HOME fall through to the doctor's hedged WARN.
_statusline_chains_to_cs() {
    local file rest
    read -r file rest <<< "$1"
    file="${file/#\~/$HOME}"
    [ -f "$file" ] && [ -r "$file" ] && grep -qF -- cs-statusline "$file" 2>/dev/null
}

_doctor_statusline_caps_row() {
    # The rounded caps are drawn only once this machine has answered
    # the font question; until then the bar shows square ends.
    local caps_file caps=""
    if ! caps_file=$(_statusline_caps_file); then
        _doctor_warn "Statusline caps: square, and no answer can be recorded: $CS_NO_CONFIG_DIR"
        return 0
    fi
    [ -f "$caps_file" ] && [ -r "$caps_file" ] && { IFS= read -r caps < "$caps_file"; } 2>/dev/null
    case "$caps" in
        on)  _doctor_ok "Statusline caps: rounded (this machine's font has the Powerline caps)" ;;
        off) _doctor_ok "Statusline caps: square (answered off; cs -statusline caps ask to revisit)" ;;
        *)   _doctor_warn "Statusline caps: square until answered — run: cs -statusline caps ask" ;;
    esac
}

_doctor_check_statusline() {
    local claude_dir="${CS_CLAUDE_DIR:-$HOME/.claude}"
    local settings="$claude_dir/settings.json"
    local cmd=""
    if [ -f "$settings" ]; then
        cmd=$(jq -r '.statusLine.command // ""' "$settings" 2>/dev/null) || cmd=""
    fi
    # The queue breaker needs context-pct even when Stop can read the transcript.
    local gating="context-pct is not updated for the queue breaker and Stop falls back to the transcript for rotation notices"
    if [ -z "$cmd" ]; then
        _doctor_warn "Statusline: not registered — $gating (enable with: cs -statusline enable)"
        return
    fi
    case "$cmd" in
        */cs-statusline)
            local bin="${cmd/#\~/$HOME}"
            if [ -x "$bin" ]; then
                _doctor_ok "Statusline: cs-statusline registered and executable"
            else
                _doctor_fail "Statusline: registered as $cmd but the binary is missing or not executable"
            fi
            _doctor_statusline_caps_row
            ;;
        *)
            # A foreign command can chain to cs-statusline (a bridge that runs
            # the original), so inside a session the file itself decides: a
            # context-pct inside the heartbeat window means the gates are fed.
            # An empty or non-numeric file feeds no gate, however fresh.
            local meta="${CLAUDE_SESSION_META_DIR:-}" now age reading="" chains=""
            _statusline_chains_to_cs "$cmd" && chains=1
            now=$(date +%s)
            [ -z "$meta" ] || reading=$(tr -d '[:space:]' < "$meta/local/context-pct" 2>/dev/null) || reading=""
            case "$reading" in ''|*[!0-9]*) reading="" ;; esac
            if [ -n "$reading" ] && session_heartbeat_alive "$meta" "$now"; then
                age=$(( (now - $(_epoch_mtime "$meta/local/context-pct")) / 60 ))
                [ "$age" -ge 0 ] || age=0
                _doctor_ok "Statusline: context-pct written $age min ago through $cmd"
            elif [ -n "$chains" ]; then
                _doctor_ok "Statusline: $cmd chains to cs-statusline"
            else
                _doctor_warn "Statusline: using a non-cs status line ($cmd) — $gating, unless it chains to cs-statusline"
            fi
            [ -z "$chains" ] || _doctor_statusline_caps_row
            ;;
    esac
}

# The Ctrl+X bindings the installer offers: the answer this
# machine gave, and whether keybindings.json still holds cs's keys. Not asked
# and declined are healthy; a key the user binds to something else (or a bare
# ctrl+x a chord would shadow), a yes whose keys are gone, sit outside the
# context Claude Code wants them in, or are still an earlier cs's Option+1 /
# Option+2, and a file Claude Code cannot read either are warnings. A file
# that holds every cs key but has one outside its context is a warning
# whatever the answer: the installer rewrites the file only on a recorded
# yes, so under any other answer the advice is the move to make by hand.
_doctor_check_rotate_wrap_keys() {
    local file answer_file answer status state key action prefix retired bound=0 misplaced=0 total=0 commands_bound=0
    file="$(_cs_keybindings_file)"
    # No folder for cs's records means no recorded answer: answer reads empty.
    if ! answer_file=$(_cs_rotate_wrap_keys_answer_file); then answer_file=""; fi
    if ! command -v jq >/dev/null 2>&1; then
        _doctor_warn "Rotate/wrap keys: jq not installed; $file could not be read"
        return
    fi
    if [ -e "$file" ] && ! _cs_keybindings_shape_ok "$file"; then
        _doctor_warn "Rotate/wrap keys: $file is unparseable (not JSON with a \"bindings\" array)"
        return
    fi
    if [ -e "$file" ]; then
        status=$(_cs_rotate_wrap_keys_status < "$file") || status=""
    else
        status=$(printf '{"bindings":[]}\n' | _cs_rotate_wrap_keys_status) || status=""
    fi
    while IFS=$'\t' read -r state key action prefix; do
        [ -n "$state" ] || continue
        total=$((total + 1))
        case "$state" in
            bound) bound=$((bound + 1)) ;;
            misplaced) misplaced=$((misplaced + 1)) ;;
        esac
    done <<< "$status"
    answer=$(cat "$answer_file" 2>/dev/null) || answer=""
    if [ "$total" -gt 0 ] && [ "$((bound + misplaced))" = "$total" ]; then
        while IFS=$'\t' read -r state key action prefix; do
            [ "$state" = misplaced ] || continue
            if [ "$answer" = yes ]; then
                _doctor_warn "Rotate/wrap keys: $key is bound outside the $action context in $file (run cs -update to move it)"
            else
                _doctor_warn "Rotate/wrap keys: $key is bound outside the $action context in $file (move it into a block with \"context\": \"$action\")"
            fi
        done <<< "$status"
        retired=$(_cs_keybindings_held "$CS_RETIRED_OPTION_KEYS" < "$file") || retired=""
        if [ -n "$retired" ]; then
            _doctor_warn "Rotate/wrap keys: $retired still hold cs's earlier bindings in $file (run cs -update to remove them)"
        elif [ "$misplaced" = 0 ]; then
            _doctor_ok "Rotate/wrap keys: bound (Ctrl+X R runs /rotate, Ctrl+X W runs /wrap, Ctrl+X 1 and Ctrl+X 2 press the cs band)"
        fi
        return
    fi
    case "$answer" in
        yes)
            while IFS=$'\t' read -r state key action prefix; do
                case "$state $key" in
                    "bound ctrl+x r"|"bound ctrl+x w") commands_bound=$((commands_bound + 1)) ;;
                esac
                case "$state" in
                    conflict)
                        if [ -n "$prefix" ]; then
                            _doctor_warn "Rotate/wrap keys: conflict on $key ($prefix is bound to $action in $file)"
                        else
                            _doctor_warn "Rotate/wrap keys: conflict on $key (bound to $action in $file)"
                        fi
                        ;;
                    free) _doctor_warn "Rotate/wrap keys: $key not bound (run cs -update to bind it)" ;;
                    misplaced) _doctor_warn "Rotate/wrap keys: $key is bound outside the $action context in $file (run cs -update to move it)" ;;
                esac
            done <<< "$status"
            # With /rotate and /wrap on their chords, the next update takes
            # cs's Option keys back whatever a band chord holds.
            if [ "$commands_bound" = 2 ]; then
                retired=$(_cs_keybindings_held "$CS_RETIRED_OPTION_KEYS" < "$file") || retired=""
                if [ -n "$retired" ]; then
                    _doctor_warn "Rotate/wrap keys: $retired still hold cs's earlier bindings in $file (run cs -update to remove them)"
                fi
            fi
            ;;
        no)
            _doctor_ok "Rotate/wrap keys: declined (to be asked again, remove $answer_file and run cs -update in a terminal)"
            ;;
        *)
            _doctor_ok "Rotate/wrap keys: not asked (run cs -update in a terminal to be asked)"
            ;;
    esac
}

_doctor_check_subagent_statusline() {
    local claude_dir="${CS_CLAUDE_DIR:-$HOME/.claude}"
    local settings="$claude_dir/settings.json"
    local cmd=""
    if [ -f "$settings" ]; then
        cmd=$(jq -r '.subagentStatusLine.command // ""' "$settings" 2>/dev/null) || cmd=""
    fi
    if [ -z "$cmd" ]; then
        _doctor_ok "Subagent statusline: not registered (optional; enable with: cs -statusline enable)"
        return
    fi
    case "$cmd" in
        */cs-subagent-statusline)
            local bin="${cmd/#\~/$HOME}"
            if [ -x "$bin" ]; then
                _doctor_ok "Subagent statusline: cs-subagent-statusline registered and executable"
            else
                _doctor_fail "Subagent statusline: registered as $cmd but the binary is missing or not executable"
            fi
            ;;
        *)
            _doctor_ok "Subagent statusline: using a non-cs row renderer ($cmd)"
            ;;
    esac
}

_doctor_check_token_cost() {
    local proj_dir
    proj_dir=$(_claude_project_dir "${CLAUDE_SESSION_DIR:-$PWD}")

    local files=("$proj_dir"/*.jsonl)
    if [ ! -e "${files[0]:-}" ]; then
        _doctor_ok "Tokens (this project): no transcripts found yet"
        return
    fi
    local sums in_l out_l
    sums=$(_usage_scan "" "" "${files[@]}")
    in_l=$(printf '%s' "$sums" | awk '{print $7}')
    out_l=$(printf '%s' "$sums" | awk '{print $9}')
    _doctor_ok "Tokens (this project): $(_usage_fmt "$in_l") input, $(_usage_fmt "$out_l") output"
}

_doctor_check_auto_memory() {
    local dir="$CLAUDE_SESSION_META_DIR/memory"
    if [ ! -d "$dir" ]; then
        _doctor_warn "Auto-memory: $dir does not exist"
        return
    fi
    if [ -w "$dir" ]; then
        _doctor_ok "Auto-memory: $dir writable"
    else
        _doctor_fail "Auto-memory: $dir not writable"
    fi
}

# A narrative past CS_NARRATIVE_MAX_BYTES is what `cs -narrative rotate` exists
# for; doctor only reports, it never rotates.
_doctor_check_narrative_size() {
    local dir="$CLAUDE_SESSION_META_DIR/memory"
    local max over=0 f sz
    max=$(_narrative_budget "${CS_NARRATIVE_MAX_BYTES:-}" "$CS_NARRATIVE_MAX_DEFAULT")
    for f in "$dir"/narrative*.md; do
        [ -f "$f" ] || continue
        sz=$(wc -c < "$f" 2>/dev/null | tr -d ' ' || echo 0)
        if [ "$sz" -gt "$max" ]; then
            # .cs/memory is tracked, so a clone chooses the file name.
            _doctor_warn "Narrative: $(_cs_plain_name "$(basename "$f")" 160) is $((sz / 1024)) KB (budget $((max / 1024)) KB) — run cs -narrative rotate"
            over=$((over + 1))
        fi
    done
    [ "$over" -gt 0 ] || _doctor_ok "Narrative: all within the $((max / 1024)) KB budget"
}

# Cross-check the session UUID recorded in .cs/local/state against
# the live $CLAUDE_CODE_SESSION_ID (set by Claude Code inside its own session).
# A mismatch means the running claude conversation is not the one cs thinks
# it is — usually because the user launched claude outside cs in this dir,
# or because migrate_session backfilled a UUID after Claude Code had already
# resolved its own session ID. The recorded UUID is the source of truth for
# cs and hooks; doctor surfaces the divergence so the user can decide whether
# to relaunch via cs or accept the drift.
# Advice is per key even if both files and the shell mention it. The
# caller keeps the set of keys already reported for this doctor run.
_doctor_rotation_advice() {  # key, value
    local value="$2"
    case "$1" in
        CS_ROTATE_FORCE_CTX)
            value="${value#"${value%%[![:space:]]*}"}"
            value="${value%"${value##*[![:space:]]}"}"
            case "$value" in [oO][fF][fF]) ;; ''|*[!0]*) return 0 ;; esac
            ;;
        CS_CTX_WARN_CTX|CS_ROTATE_NUDGE_CTX)
            case "$value" in ''|*[!0-9]*) return 0 ;; esac
            value=${value#"${value%%[!0]*}"}
            [ "${#value}" -gt 3 ] || [ "${value:-0}" -gt 100 ] || return 0
            ;;
        *) return 0 ;;
    esac
    case "$advised" in *" $1 "*) return 0 ;; esac
    advised="$advised$1 "
    _doctor_warn "config: $1=${2//[[:cntrl:]]/?} no longer turns anything off; set CS_ROTATE_DISABLE=1 to turn rotation off"
}

# cs's settings files, as the loader bin/cs ran when it started read them
# (with this session's file when CLAUDE_SESSION_DIR names one): how many
# settings each holds, every line the readers skip and why, and every value
# the environment hides, which no edit of the file can change. CS_SCOPE_DISABLE
# is not a cs setting: a file that holds it is a skipped line, and the
# environment, where no file shows it, gets a line of its own.
_doctor_check_config() {
    local mlabel slabel row rec key scope n text why v advised=" "
    _config_label "$_CS_CONFIG_MACHINE"
    mlabel=$_CONFIG_LABEL
    _config_label "" "$(_config_session_name)"
    slabel=$_CONFIG_LABEL
    if [ ! -f "$_CS_CONFIG_MACHINE" ]; then
        row="no $mlabel (cs -config set keeps one)"
    elif [ "$_CS_CONFIG_COUNT_M" = 1 ]; then
        row="1 setting in $mlabel"
    else
        row="$_CS_CONFIG_COUNT_M settings in $mlabel"
    fi
    [ -z "$_CS_CONFIG_SESSION" ] || row="$row, $_CS_CONFIG_COUNT_S in this session's"
    _doctor_ok "config: $row"
    while IFS=$'\t' read -r scope n text why; do
        [ -n "$scope" ] || continue
        if [ "$scope" = M ]; then v=$mlabel; else v=$slabel; fi
        _doctor_warn "config: $v line $n: $text: $why (skipped)"
        if [ "$why" = "not a cs setting" ]; then
            _doctor_rotation_advice "${text%%=*}" "${text#*=}"
        fi
    done <<< "$_CS_CONFIG_IGNORED"
    for rec in "${_CS_CONFIG_SPEC[@]}"; do
        key=${rec%%|*}
        cs_config_source "$key"
        [ "$_CS_CFG_SOURCE" = shell ] || continue
        if _config_listed "$_CS_CFG_READ_S" "$key"; then
            v="_CS_CFG_S_$key"
            _doctor_info "config: $key=${!key//[[:cntrl:]]/?} in your environment hides ${!v} in $slabel"
        elif _config_listed "$_CS_CFG_READ_M" "$key"; then
            v="_CS_CFG_M_$key"
            _doctor_info "config: $key=${!key//[[:cntrl:]]/?} in your environment hides ${!v} in $mlabel"
        fi
    done
    for key in CS_SCOPE_DISABLE CS_CTX_WARN_CTX CS_ROTATE_NUDGE_CTX CS_ROTATE_FORCE_CTX \
        CS_STATUSLINE_CTX_WARN CS_STATUSLINE_CTX_CRIT CS_ROTATE_BUTTON_CTX; do
        [ -n "${!key+x}" ] || continue
        _doctor_warn "config: $key=${!key//[[:cntrl:]]/?} in your environment is not a cs setting and does nothing; remove it where your shell sets it"
        _doctor_rotation_advice "$key" "${!key}"
    done
}

# Every place cs changes what the model sees, with the switch that turns
# it off. The consent rule covers what the user looks at — status line, titles —
# but a hook that injects context installs silently, so this is where that
# authority is made visible. State is read live, not from config: a switch that
# is set shows the injection as off.
_doctor_check_hook_authority() {
    echo ""
    echo "  Authority — instructions cs adds to the model's context:"
    local disabled_all=""
    if [ -n "${CLAUDE_SESSION_META_DIR:-}" ] && [ -f "${CLAUDE_SESSION_META_DIR}/local/disabled" ]; then
        disabled_all=1
    fi
    # The hooks read their switch as `= "1"`, so the row must too: an exported
    # 0 leaves the injection on and has to read as on here. A row whose switch
    # is a setting names where its value comes from, when something sets it.
    _doctor_authority_row() {  # label hook switch value [setting]
        local state="on" from=""
        if [ -n "$disabled_all" ] || [ "$4" = "1" ]; then state="off"; fi
        if [ -n "${5:-}" ]; then
            cs_config_source "$5"
            case "$_CS_CFG_SOURCE" in
                shell) from=" (your environment)" ;;
                session) from=" (this session's config)" ;;
                machine) from=" (this machine's config)" ;;
            esac
        fi
        printf "    %-4s %-22s %-20s off: %s%s\n" "$state" "$1" "$2" "$3" "$from"
    }
    _doctor_authority_row "other sessions" "session-start"     'CS_OTHER_SESSIONS_DISABLE=1'    "${CS_OTHER_SESSIONS_DISABLE:-}" CS_OTHER_SESSIONS_DISABLE
    _doctor_authority_row "clarify"       "scope-prompt"       'CS_CLARIFY_DISABLE=1'           "${CS_CLARIFY_DISABLE:-}" CS_CLARIFY_DISABLE
    _doctor_authority_row "date reminder" "scope-prompt"       'CS_DATE_REMINDER_DISABLE=1'     "${CS_DATE_REMINDER_DISABLE:-}" CS_DATE_REMINDER_DISABLE
    _doctor_authority_row "objective"     "scope-prompt"       'CS_OBJECTIVE_CAPTURE_DISABLE=1' "${CS_OBJECTIVE_CAPTURE_DISABLE:-}" CS_OBJECTIVE_CAPTURE_DISABLE
    _doctor_authority_row "narrative line" "scope-prompt"      'CS_NARRATIVE_PROMPT_DISABLE=1'  "${CS_NARRATIVE_PROMPT_DISABLE:-}" CS_NARRATIVE_PROMPT_DISABLE
    _doctor_authority_row "past conversations" "scope-prompt"  'CS_HISTORY_PROMPT_DISABLE=1'    "${CS_HISTORY_PROMPT_DISABLE:-}" CS_HISTORY_PROMPT_DISABLE
    _doctor_authority_row "search mirror" "session-history-mirror" 'CS_HISTORY_MIRROR_DISABLE=1' "${CS_HISTORY_MIRROR_DISABLE:-}" CS_HISTORY_MIRROR_DISABLE
    _doctor_authority_row "rewrite"       "prompt-rewriter"    'CS_REWRITE_DISABLE=1'           "${CS_REWRITE_DISABLE:-}" CS_REWRITE_DISABLE
    _doctor_authority_row "narrative"     "stop-notices"       '.cs/local/disabled'             ""
    _doctor_authority_row "council nudge" "stop-notices"       '.cs/local/disabled or uninstall the plugin' ""
    _doctor_authority_row "ctx warning"   "stop-notices"       'CS_ROTATE_DISABLE=1'            "${CS_ROTATE_DISABLE:-}" CS_ROTATE_DISABLE
    _doctor_authority_row "rotate nudge"  "stop-notices"       'CS_ROTATE_DISABLE=1'            "${CS_ROTATE_DISABLE:-}" CS_ROTATE_DISABLE
    _doctor_authority_row "subagent ctx"  "subagent-context"   '.cs/local/disabled'             ""
    _doctor_authority_row "session ctx"   "session-start"      '.cs/local/disabled'             ""
    # Local instructions remain in the prompt even when session hooks are disabled.
    disabled_all=""
    local diagrams_off=1
    local dir="${CLAUDE_SESSION_DIR:-$PWD}"
    if [ -n "$dir" ] && [ -f "$dir/CLAUDE.local.md" ] && awk '
        /^<!-- cs:mermaid-diagrams -->$/ { section=1; next }
        section == 1 && /^## Diagrams$/ { section=2; next }
        /^<!-- cs:/ || /^## / { section=0 }
        section && /[^[:space:]]/ && !/^[[:space:]]*(#|<!--)/ { prose=1 }
        END { exit !prose }
    ' "$dir/CLAUDE.local.md"; then
        diagrams_off=""
    fi
    _doctor_authority_row "diagrams" "CLAUDE.local.md" 'delete the prose under cs:mermaid-diagrams' "$diagrams_off"
    echo "    .cs/local/disabled turns the hook rows off; CLAUDE.local.md still applies."
}

# setup_merge_attributes writes the per-clone merge driver with `|| true`, so a
# clone where that write failed keeps a .gitattributes that says merge=ours with
# nothing behind it, and MEMORY.md text-merges on the next pull. The driver is
# deliberately per-clone and never global — cs does not write to ~/.gitconfig —
# so a clone cs has not launched in is out of reach; this names the one it can see.
_doctor_check_merge_driver() {
    local dir="${CLAUDE_SESSION_DIR:-}"
    [ -n "$dir" ] || return 0
    git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || return 0
    grep -q 'merge=ours' "$dir/.gitattributes" 2>/dev/null || return 0
    if [ "$(git -C "$dir" config --get merge.ours.driver 2>/dev/null)" = "true" ]; then
        _doctor_ok "Merge driver: merge.ours.driver set for this clone"
    else
        _doctor_warn "Merge driver: merge.ours.driver not set in this clone — MEMORY.md will text-merge on pull. Launch the session once with cs, or: git config merge.ours.driver true"
    fi
}

# The stamp an open trusts to skip the one-time migration phases, judged by
# the same probe the open runs (_migration_stamp_state). Read-only. A feature
# worktree never runs the migration, so it has no stamp to report.
_doctor_check_migration_stamp() {
    local dir="${CLAUDE_SESSION_DIR:-}" state
    [ -n "$dir" ] || return 0
    # A worktree open never migrates, so never stamps. cs_base or task_branch
    # marks one; task_branch is the key the worktree open itself reads.
    if [ -n "$(_read_local_state "$dir/.cs/local/state" cs_base)" ] \
        || [ -n "$(_read_local_state "$dir/.cs/local/state" task_branch)" ]; then
        return 0
    fi
    state=$(_migration_stamp_state "$dir" "$(cs_actor_raw "$dir" "$dir/.cs")")
    case "$state" in
        fresh)
            _doctor_ok "Migration stamp: current for cs $VERSION; opens skip the one-time migration checks. To force them: rm .cs/local/migrated" ;;
        narrative)
            _doctor_ok "Migration stamp: current but for MEMORY.md; the next open re-checks the narrative pointer and restamps. To force every check: rm .cs/local/migrated" ;;
        *)
            _doctor_ok "Migration stamp: stale (${state#stale: }); the next open runs the full migration and restamps. Reset by hand: rm .cs/local/migrated" ;;
    esac
}

# `cs <base> -integrate-feature` takes <git-dir>/cs/integrate.lock for the
# length of a landing, and the autosave hook skips its snapshot while it
# exists. A lock left behind by a killed integrate silences this checkout's
# autosave with nothing on screen to say why, so name it and the one command
# that clears it.
# Whether the process a record names is running: held, eperm, stale, or
# "unknown <why>". kill -0, not ps: kill(2) sees a process that a restricted
# /proc hides from ps, and its errno tells a holder owned by another user
# (EPERM) from a pid that is gone (ESRCH). Only ESRCH is evidence of absence;
# anything else the check cannot read is unknown, and an unknown must not come
# with removal advice. LC_ALL=C pins the message kill prints, which is the only
# channel for the errno. env runs the kill on PATH (/bin/kill on macOS) with
# that locale in its own environment, so the shell never changes its own
# locale in this forked copy, which can crash a bash linked against libintl.
# That kill prints "kill: <pid>: No such process" or "kill: <pid>: Operation
# not permitted" and exits 1, and refuses a pid it cannot parse with "kill:
# illegal process id: <pid>", which is unknown. A number past the pid range
# never reaches kill: procps kill on Linux would truncate it to a pid_t and
# answer for another process (ESRCH for most values, and 4294967297 is pid 1,
# which is held), so the range is screened by cs's own rule first and the
# number is unknown.
_doctor_pid_verdict() {  # pid (digits)
    local pid="$1" why
    pid="${pid#"${pid%%[!0]*}"}"
    if ! _cs_pid_in_range "$pid"; then
        echo "unknown no process can have that pid"
    elif why=$(env LC_ALL=C kill -0 "$pid" 2>&1); then
        echo held
    else
        case "$why" in
            *"No such process"*)         echo stale ;;
            *"Operation not permitted"*) echo eperm ;;
            *)                           echo "unknown ${why#kill: }" ;;
        esac
    fi
}

# Beside "branch -d" in a row for a retire that is gone: doctor does not read
# whether that retire ran with --force, which deletes its branch with -D.
_DOCTOR_FORCED_BRANCH_NOTE="(git refuses -d when the base does not hold every commit of the branch, as after a squash merge that /finish retired with --force; -D deletes it then)"

# The row for a retire's directory marked as a copy, by what it holds and
# what the worktree is now. Returns 1, having said nothing, for a copy with
# records whose worktree is gone: the row of records set aside fits it.
# - No record copied: the directory is only deleted, with rm -r, since rmdir
#   fails on one holding the mark.
# - A checkout: /finish runs there again, once the tracked files a removal
#   killed part-way deleted are back; before that, what only the copy holds
#   is fused by hand, unless the worktree holds each record as the copy does.
# - A directory git reads no checkout in: no /finish runs there, and nothing
#   tells which records it still holds, so all the copy and its .cs hold go
#   to the base by hand before either is deleted.
_doctor_retire_copy_row() {  # aside worktree_name pid
    local d="$1" wt="$2" pid="$3"
    local base="${wt%%@*}" task="${wt#*@}" wt_dir="$SESSIONS_ROOT/$wt" spare=0
    local base_dir="$SESSIONS_ROOT/$base" copied lead held="" known
    copied=$(find "$d/cs" -type f 2>/dev/null) || true
    lead="Retire leftovers: $d holds a copy of the session records of $wt, captured by a /finish retire (pid $pid), which this process cannot see; that retire is probably gone."
    [ -n "$copied" ] \
        || lead="Retire leftovers: $d was made by a /finish retire of $wt (pid $pid) to hold a copy of its session records, which this process cannot see; that retire is probably gone, and it copied none. Delete it with: rm -r \"$d\""
    local rerun="Then put back any tracked file that retire's removal deleted, which leaves every other file as it is, and run /finish $task in $base again: git -C \"$wt_dir\" ls-files -z --deleted | xargs -0 git -C \"$wt_dir\" checkout --"
    local by_hand="Then run git -C \"$base_dir\" worktree prune and delete the branch with: git -C \"$base_dir\" branch -d cs/$task $_DOCTOR_FORCED_BRANCH_NOTE"
    local lacks
    lacks="$base_dir/.cs lacks (a file it has no copy of, or the lines of one that its copy lacks), $(_hand_fuse_rules "$base_dir" "$task")"
    if [ ! -d "$wt_dir" ]; then
        [ -z "$copied" ] || return 1
        _doctor_warn "$lead"
    elif _worktree_is_checkout "$wt_dir"; then
        if [ -z "$copied" ]; then
            _doctor_warn "$lead. $rerun"
            return 0
        fi
        _retire_copy_is_spare "$wt_dir" "$base_dir/.cs" "$task" "$d" || spare=$?
        case "$spare" in
            0) _doctor_warn "$lead The worktree holds each of them as the copy does, so delete $d. $rerun"
               return 0 ;;
            1) known="The worktree no longer holds each of them as the copy does" ;;
            *) known="cs could not copy the worktree's session records again to compare" ;;
        esac
        _doctor_warn "$lead $known, so the copy may be the only one: fuse into $base_dir/.cs by hand what $d/cs holds and neither $base_dir/.cs nor $wt_dir/.cs does, $(_hand_fuse_rules "$base_dir" "$task"), then delete $d. $rerun"
    elif [ -n "$copied" ]; then
        held="$d/cs holds"
        [ ! -d "$wt_dir/.cs" ] || held="$d/cs or $wt_dir/.cs holds"
        _doctor_warn "$lead $wt_dir is no longer a git checkout, so /finish $task cannot run there again and cs cannot tell which of those records it still holds: fuse into $base_dir/.cs by hand what $held and $lacks, then delete $d and what is left of $wt_dir. $by_hand"
    else
        [ ! -d "$wt_dir/.cs" ] || held="fuse into $base_dir/.cs by hand what $wt_dir/.cs holds and $lacks, then "
        _doctor_warn "$lead. $wt_dir is no longer a git checkout, so /finish $task cannot run there again: ${held}delete what is left of $wt_dir. $by_hand"
    fi
}

# /finish's retire makes $SESSIONS_ROOT/.retire-<worktree>.<pid>, moves the
# worktree's .cs into it as cs, removes the worktree, fuses the records into
# the base from there, deletes the directory and then the branch; a retire
# killed anywhere in that run leaves the directory, and nothing else reads
# it. Which step it reached shows in what is there: an empty directory means
# nothing moved, and a missing worktree, or what a removal that failed
# part-way left of one, which git reads no checkout in, means /finish cannot
# run again. For
# a feature whose repo tracks .cs the retire copies the records it will fuse
# and marks the directory with a file named copy first: such a directory
# gets its row from _doctor_retire_copy_row, except one holding records
# whose worktree is gone, which gets the row of records set aside. Only
# a directory whose retire is gone is reported: a live one is a retire in
# progress, and one cs cannot judge gets no remedy. The pid is hedged as the
# integrate lock's is: ESRCH is absence only in this pid namespace.
_doctor_check_retire_asides() {
    local d name wt pid base task verdict
    for d in "$SESSIONS_ROOT"/.retire-*.*; do
        [ -d "$d" ] || continue
        name=$(basename "$d")
        wt="${name#.retire-}"
        pid="${wt##*.}"
        wt="${wt%.*}"
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        verdict=$(_doctor_pid_verdict "$pid")
        [ "$verdict" = stale ] || continue
        base="${wt%%@*}" task="${wt#*@}"
        if [ -e "$d/copy" ] && _doctor_retire_copy_row "$d" "$wt" "$pid"; then
            continue
        elif [ ! -d "$d/cs" ]; then
            if [ -d "$SESSIONS_ROOT/$wt" ]; then
                _doctor_warn "Retire leftovers: $d was made by a /finish retire of $wt (pid $pid), which this process cannot see; that retire is probably gone, and it moved nothing: the worktree keeps its .cs. Delete the empty directory with rmdir and run /finish $task in $base again"
            else
                _doctor_warn "Retire leftovers: $d was made by a /finish retire of $wt (pid $pid), which this process cannot see; that retire is probably gone, and the directory holds no records. Delete it with rmdir"
            fi
        elif [ -d "$SESSIONS_ROOT/$wt" ] && ! _worktree_is_checkout "$SESSIONS_ROOT/$wt"; then
            _doctor_warn "Retire leftovers: $d holds the session records of $wt, set aside by a /finish retire (pid $pid), which this process cannot see; that retire is probably gone. $SESSIONS_ROOT/$wt is no longer a git checkout, so /finish $task cannot run there again: fuse into $SESSIONS_ROOT/$base/.cs by hand what $d/cs holds and $SESSIONS_ROOT/$base/.cs lacks (a file it has no copy of, or the lines of one that its copy lacks), $(_hand_fuse_rules "$SESSIONS_ROOT/$base" "$task"), then delete $d and what is left of $SESSIONS_ROOT/$wt. Then run git -C \"$SESSIONS_ROOT/$base\" worktree prune and delete the branch with: git -C \"$SESSIONS_ROOT/$base\" branch -d cs/$task $_DOCTOR_FORCED_BRANCH_NOTE"
        elif [ -d "$SESSIONS_ROOT/$wt" ]; then
            _doctor_warn "Retire leftovers: $d holds the session records of $wt, set aside by a /finish retire (pid $pid), which this process cannot see; that retire is probably gone. The worktree is still there, so move $d/cs back to $SESSIONS_ROOT/$wt/.cs by hand, delete the empty $d, and run /finish $task in $base again"
        else
            _doctor_warn "Retire leftovers: $d holds the session records of $wt, set aside by a /finish retire (pid $pid), which this process cannot see; that retire is probably gone. The worktree is gone, and /finish $task cannot run again without it, so finish the retire by hand: fuse what is missing from $d/cs into $SESSIONS_ROOT/$base/.cs, $(_hand_fuse_rules "$SESSIONS_ROOT/$base" "$task"), delete $d, then run git -C \"$SESSIONS_ROOT/$base\" worktree prune and delete the branch the retire would have removed with: git -C \"$SESSIONS_ROOT/$base\" branch -d cs/$task $_DOCTOR_FORCED_BRANCH_NOTE"
        fi
    done
}

# /finish's landing sets aside the lines the base's narrative and timeline
# hold uncommitted, in $SESSIONS_ROOT/.landing-<worktree>.<pid>, when the
# feature changed those files too, and puts them back once the feature's are
# in; a landing that exits puts them back first, so the directory outlives
# only a landing killed outright, or one that could not put them back and
# said so. Its cs holds the lines, one file per record, and
# appears once all are copied: without it no record was touched. Reported
# under the same rule as a retire's directory: only when the pid is gone.
_doctor_check_landing_asides() {
    local d name wt pid base task
    for d in "$SESSIONS_ROOT"/.landing-*.*; do
        [ -d "$d" ] || continue
        name=$(basename "$d")
        wt="${name#.landing-}"
        pid="${wt##*.}"
        wt="${wt%.*}"
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        [ "$(_doctor_pid_verdict "$pid")" = stale ] || continue
        base="${wt%%@*}" task="${wt#*@}"
        if [ -d "$d/cs" ]; then
            _doctor_warn "Landing leftovers: $d holds the lines the session records of $base held uncommitted, set aside by a /finish landing of $task (pid $pid), which this process cannot see; that landing is probably gone. Each file under $d/cs holds the lines of the file at the same path under $SESSIONS_ROOT/$base/.cs: append those that file lacks, then delete $d"
        else
            _doctor_warn "Landing leftovers: $d was made by a /finish landing of $task into $base (pid $pid), which this process cannot see; that landing is probably gone, and it set no line aside. Delete $d"
        fi
    done
}

# finish-progress.json ends at landed, refused or retired (the outcomes the cs
# mod's FINISH_OUTCOMES names); a record left at any other step by a pid that
# is gone belongs to a /finish a signal ended before it wrote one. A live pid
# is a run in progress, and one cs cannot judge gets no remedy.
_doctor_check_finish_progress() {
    local dir f step pid task verdict
    dir=$(cs_private_dir "$CLAUDE_SESSION_META_DIR") || return 0
    f="$dir/finish-progress.json"
    [ -f "$f" ] || return 0
    step=$(jq -r '.step // empty' "$f" 2>/dev/null) || return 0
    case "$step" in ''|landed|refused|retired) return 0 ;; esac
    pid=$(jq -r '.pid // empty' "$f" 2>/dev/null) || return 0
    case "$pid" in ''|*[!0-9]*) return 0 ;; esac
    verdict=$(_doctor_pid_verdict "$pid")
    [ "$verdict" = stale ] || return 0
    task=$(jq -r '.task // empty' "$f" 2>/dev/null)
    # Both /finish entries refuse without the feature's worktree, so a record
    # whose worktree is gone is a retire ended after the removal: the Retire
    # leftovers row above carries the remedy while the aside exists, and
    # running /finish is no part of it.
    local remedy="Run /finish $task again; the next run replaces the record"
    if [ -n "${CLAUDE_SESSION_NAME:-}" ] && [ ! -d "$SESSIONS_ROOT/$CLAUDE_SESSION_NAME@$task" ]; then
        remedy="Its worktree is gone, so /finish $task cannot run again: a Retire leftovers row, when there is one, says what is left to do by hand; without one the records are fused, and only the branch cs/$task may remain, deleted with: git -C \"$SESSIONS_ROOT/$CLAUDE_SESSION_NAME\" branch -d cs/$task. The next /finish of any feature replaces the record"
    fi
    _doctor_warn "Finish progress: $f records /finish $task at step '$step' from pid $pid, which this process cannot see; that run probably ended without landing, refusing or retiring. $remedy"
}

_doctor_check_integrate_lock() {
    local dir="${CLAUDE_SESSION_DIR:-}"
    [ -n "$dir" ] || return 0
    local git_dir lock
    git_dir=$(_git_path_abs "$dir" --git-dir) || return 0
    lock="$git_dir/cs/integrate.lock"
    [ -d "$lock" ] || return 0
    # The integrate writes its pid into the lock; that pid is the evidence, not
    # a process listing, which would answer for any integrate on the machine.
    #
    # A lock with no pid is not a stale lock. The autosave hook takes this same
    # directory and records nothing in it, for as long as a snapshot takes (its
    # registration allows ten seconds), so a doctor run inside that window sees
    # exactly this. Removing it would not stop that worker either: it would let
    # an integrate take the directory while autosave keeps committing, which is
    # the interleaving the lock exists to prevent. So an absent pid is reported
    # as a thing cs cannot judge, and carries no removal command.
    # (The worker cannot simply record its own pid: on stock bash 3.2 `$$`
    # inside the backgrounded subshell is the parent, which has already exited,
    # and BASHPID does not exist there — cs would write a pid that is dead on
    # arrival and doctor would call a live worker stale.)
    local pid
    pid=$(cat "$lock/pid" 2>/dev/null || true)
    case "$pid" in
        *[!0-9]*) pid="" ;;
    esac
    pid="${pid#"${pid%%[!0]*}"}"
    local verdict="unrecorded" why=""
    if [ -n "$pid" ]; then
        verdict=$(_doctor_pid_verdict "$pid")
        case "$verdict" in
            unknown\ *) why="${verdict#unknown }" verdict=unknown ;;
        esac
    fi
    case "$verdict" in
        held)    _doctor_ok "Integrate lock: $lock held by a running integrate (pid $pid)" ;;
        eperm)   _doctor_ok "Integrate lock: $lock held by a running integrate (pid $pid; signalling it is not permitted here, which is a process that exists)" ;;
        unknown) _doctor_warn "Integrate lock: $lock records pid $pid and cs cannot tell whether it is running ($why)" ;;
        # ESRCH is absence only in this process's pid namespace, and pids are
        # recycled, so the removal stays conditional on what the person can see.
        stale)   _doctor_warn "Integrate lock: $lock records pid $pid, which this process cannot see; the lock is probably stale. Autosave skips while it exists. Once nothing is using this checkout, clear it with: rm -r \"$lock\"" ;;
        *)       _doctor_warn "Integrate lock: $lock has no holder pid, so cs cannot tell an active autosave or integrate from a lock left behind. Autosave skips while it exists. Recheck once nothing is working in this checkout." ;;
    esac
}

_doctor_check_session_id_match() {
    local state="$CLAUDE_SESSION_META_DIR/local/state"
    local recorded
    recorded=$(_read_local_state "$state" claude_session_id)
    if [ -z "$recorded" ]; then
        _doctor_warn "Session UUID: not recorded in .cs/local/state — the next cs launch binds the folder's newest conversation, or starts one and records it"
        return
    fi
    local current="${CLAUDE_CODE_SESSION_ID:-}"
    if [ -z "$current" ]; then
        _doctor_ok "Session UUID: $recorded (\$CLAUDE_CODE_SESSION_ID unset, cannot verify)"
        return
    fi
    if [ "$recorded" = "$current" ]; then
        _doctor_ok "Session UUID: $recorded matches \$CLAUDE_CODE_SESSION_ID"
    else
        _doctor_warn "Session UUID mismatch: recorded $recorded, but \$CLAUDE_CODE_SESSION_ID=$current"
    fi
}

# A mod (cs, cs-update; cs-mermaid, cs-images, cs-panel and cs-filter-chat write no heartbeat) is a Claude Code function-hooks plugin the
# installer deploys under ~/.claude/skills. Absent, it is not news. Present, the
# row reads the heartbeat the mod writes when Claude Code loads it, never the
# directory: the loader sits behind CLAUDE_CODE_ENABLE_FUNCTION_HOOKS, which a
# cs launch exports and CS_NO_FUNCTION_HOOKS withholds, and a managed machine's
# policy can load a mod and never run it, so presence proves nothing.
# The heartbeat is per session, hence the session guard around the call. It is
# written once, as the mod loads, so the row says "loaded": an old stamp in a
# long conversation is no sign the mod stopped. A teammate process with the
# flag on writes it too, so OK says the mod loaded in this directory, not that
# the lead's shell carries the flag.
_doctor_check_mod() {  # mod name
    local mod="$1" claude_dir="${CS_CLAUDE_DIR:-$HOME/.claude}"
    [ -d "$claude_dir/skills/$mod" ] || return 0
    local beat="$CLAUDE_SESSION_META_DIR/local/$mod.heartbeat" stamp=""
    if [ -f "$beat" ] && [ -r "$beat" ]; then
        { IFS= read -r stamp < "$beat"; } 2>/dev/null || stamp=""
    fi
    if [ -n "$stamp" ]; then
        _doctor_ok "$mod mod: last loaded $stamp in this session"
    else
        _doctor_warn "$mod mod: installed but has not run in this session — no cs launch since the install, function hooks withheld (CS_NO_FUNCTION_HOOKS, or CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=0), or Claude Code no longer loads mods behind that flag"
    fi
}

run_doctor() {
    local DOCTOR_FAIL=0
    local DOCTOR_WARN=0

    echo "cs doctor - running health checks"
    echo ""

    _doctor_check_settings_valid
    _doctor_check_keychain
    _doctor_check_hooks_registered
    _doctor_check_codex_profile
    _doctor_check_hook_files_executable
    _doctor_check_hook_drift
    _doctor_check_tui_build
    _doctor_check_deployed_version
    _doctor_check_settings_hooks_resolve
    _doctor_check_claude_audit
    _doctor_check_statusline
    _doctor_check_subagent_statusline
    _doctor_check_rotate_wrap_keys
    _doctor_check_iterm2
    _doctor_check_session_history
    _doctor_check_spawn
    _doctor_check_retire_asides
    _doctor_check_landing_asides
    _doctor_check_remote
    _doctor_check_config
    _doctor_check_checkouts
    _doctor_check_hook_authority

    if [ -n "${CLAUDE_SESSION_META_DIR:-}" ] && [ -d "${CLAUDE_SESSION_META_DIR:-}" ]; then
        _doctor_check_shadow_ref
        _doctor_check_merge_driver
        _doctor_check_migration_stamp
        _doctor_check_integrate_lock
        _doctor_check_finish_progress
        _doctor_check_worktrees
        _doctor_check_auto_memory
        _doctor_check_narrative_size
        _doctor_check_session_id_match
        _doctor_check_token_cost
        _doctor_check_mod cs
        _doctor_check_mod cs-update
    fi

    echo ""
    if [ "$DOCTOR_FAIL" -gt 0 ]; then
        echo -e "${RED}Failed: $DOCTOR_FAIL  Warnings: $DOCTOR_WARN${NC}"
        return 1
    elif [ "$DOCTOR_WARN" -gt 0 ]; then
        echo -e "${YELLOW}Complete with $DOCTOR_WARN warning(s).${NC}"
    else
        echo -e "${GREEN}All checks OK.${NC}"
    fi
    return 0
}

# Search across all sessions' metadata
