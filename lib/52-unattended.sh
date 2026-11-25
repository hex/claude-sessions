# ABOUTME: Unattended runs: the run's files, what cs -spawn --unattended checks
# ABOUTME: before it stages one, and the brief grammar the run reads.

# An unattended run is a feature session, <base>@<task>, that works its brief
# to a verified done with nobody at the keyboard. It keeps two directories:
#   run/, at $SESSIONS_ROOT/.unattended/<name>/, outside the session: what
#   decides the run. Only cs and its hooks write there; they run outside the
#   sandbox, which keeps the run's shell out, and the guard refuses every
#   Write and Edit into it.
#     brief.md       the frozen brief, the seed's brief verbatim
#     settings.json  the guard's hook entries and the sandbox block
#     state          running, verifying, done or parked
#     start-sha      HEAD when the run began
#     tools          a count of the run's tool calls, kept by the guard
#   notes/, at <session>/.cs/local/unattended/notes/: what the model writes
#   (decisions.md, parked.md, report.md, and the verifier's verdict).
#
# Beside the six feature sections (_require_feature_brief), a run reads four
# sections of its brief (cs_brief_section, cs_brief_items):
#   ## Done when          one item per non-blank line; the run ends when every
#                         item holds. At least one.
#   ## Tasks              one list item per base task the run works after its
#                         goal; each is queued as written.
#   ## Allowed commands   one list item per shell pattern (* any text, ? one
#                         character) the guard approves when Claude Code asks,
#                         matched against the whole command.
#   ## Sandbox            one list item per host the run's shell may reach
#                         (example.com, *.example.com) or folder outside the
#                         worktree it may write (/path, ~/path).

# The run's own directory, run/, for session <name>.
_unattended_run_dir() {  # name
    printf '%s/.unattended/%s\n' "$SESSIONS_ROOT" "$1"
}

# The state a run's run/state records, its first line with trailing blanks
# dropped; nothing when there is no run or no state.
_unattended_state() {  # name
    local f s=""
    f="$(_unattended_run_dir "$1")/state"
    [ -f "$f" ] || return 0
    IFS= read -r s < "$f" || true
    printf '%s\n' "${s%%[[:space:]]*}"
}

# Whether the rails are on for session <name>: its run is running or
# verifying. An unreadable state reads as off, as the run's Stop hook reads it
# as parked.
_unattended_rails_on() {  # name
    case "$(_unattended_state "$1")" in
        running|verifying) return 0 ;;
    esac
    return 1
}

# The rails of session <name>'s run, added to _CS_CLAUDE_ARGS
# (_claude_launch_args), with Claude Code's Stop-block cap raised in the
# environment, while the rails are on. --disallowedTools takes every word up to
# the next option, so an option always follows it. A rail file that is gone
# stops the launch: claude would start in bypassPermissions with no guard.
_unattended_add_rails() {  # name
    local run state file
    _unattended_rails_on "$1" || return 0
    run=$(_unattended_run_dir "$1")
    state=$(_unattended_state "$1")
    for file in "$run/settings.json" "$HOOKS_DEPLOY_DIR/unattended-guard.sh" "$HOOKS_DEPLOY_DIR/unattended-policy.md"; do
        [ -f "$file" ] \
            || error "$1: the unattended run is $state, and its file $file is missing, so claude would start without the run's rails. Restore it, or write parked into $run/state to end the run, then reopen."
    done
    _CS_CLAUDE_ARGS+=(--permission-mode bypassPermissions --settings "$run/settings.json" --strict-mcp-config
        --disallowedTools AskUserQuestion --append-system-prompt-file "$HOOKS_DEPLOY_DIR/unattended-policy.md")
    export CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=50
}

# Whether session directory <dir> keeps its files in a vault: a vault record
# in .cs/local, or a link cs -encrypt makes into the vault.
_unattended_session_encrypted() {  # session_dir
    local sub
    [ ! -f "$1/.cs/local/vault" ] || return 0
    for sub in $CS_VAULT_LINKS; do
        [ ! -L "$1/.cs/$sub" ] || return 0
    done
    return 1
}

# The kind of one ## Sandbox item: "folder" for /path or ~/path, "host" for
# example.com or *.example.com. Fails on anything else.
_unattended_sandbox_kind() {  # item
    local host='^(\*\.)?[A-Za-z0-9][A-Za-z0-9.-]*$'
    case "$1" in
        /*|\~/*) printf 'folder\n' ;;
        *)
            [[ $1 =~ $host ]] || return 1
            printf 'host\n' ;;
    esac
}

# Refuse an unattended brief no run could end or set up: one with no
# ## Done when item, or a ## Sandbox item that is neither a host nor a folder.
# Leaves in _CS_UNATTENDED_SUMMARY what the run reads from the brief, for the
# spawn to say once every check has passed.
_CS_UNATTENDED_SUMMARY=""
_require_unattended_brief() {  # file, name
    local brief="$1" name="$2" items item hosts=0 folders=0 task_count=0 allowed=0
    [ -n "$(cs_brief_section "$brief" "Done when")" ] \
        || error "cs -spawn --unattended: $brief has no item under ## Done when; an unattended run ends when its items hold, one per line"
    items=$(cs_brief_items "$brief" Sandbox)
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        case "$(_unattended_sandbox_kind "$item")" in
            host) hosts=$((hosts + 1)) ;;
            folder) folders=$((folders + 1)) ;;
            *) error "cs -spawn --unattended: the ## Sandbox item '$item' in $brief is neither a host (example.com, *.example.com) nor a folder (/path, ~/path)" ;;
        esac
    done <<EOF
$items
EOF
    task_count=$(cs_brief_items "$brief" Tasks | awk 'END { print NR }')
    allowed=$(cs_brief_items "$brief" "Allowed commands" | awk 'END { print NR }')
    _CS_UNATTENDED_SUMMARY="$name: an unattended run with $task_count base task(s), $allowed allowed command pattern(s), $hosts sandbox host(s) and $folders sandbox folder(s)"
}

# Whether a seed is an unattended run's: its flag line sits among the lines
# before the brief marker.
_seed_is_unattended() {  # seed
    awk -v flag="$SPAWN_UNATTENDED_MARK" -v mark="$SPAWN_BRIEF_MARK" '
        NR > 2 && $0 == mark { exit }
        NR > 2 && $0 == flag { found = 1; exit }
        END { exit !found }' "$1"
}

# Refuse an unattended run cs could not keep for <base>@<task>: a run folder
# left for the name, whatever its state, which would hand the new run an old
# one's files; an encrypted base or feature, since run/ sits outside the
# session, where the vault does not reach; and another run of the base that
# is running, verifying, or staged and not opened yet.
_unattended_spawn_precheck() {  # name
    local name="$1" base="${1%%@*}" run dir other seed
    run=$(_unattended_run_dir "$name")
    if [ -e "$run" ] || [ -L "$run" ]; then
        error "cs -spawn --unattended: $name has a run folder left over at $run; remove it (cs -rm $name removes it with the session), then spawn again"
    fi
    for dir in "$base" "$name"; do
        ! _unattended_session_encrypted "$SESSIONS_ROOT/$dir" \
            || error "cs -spawn --unattended: $dir is encrypted, and an unattended run keeps its files outside the session, where the vault does not reach"
    done
    for other in "$SESSIONS_ROOT/.unattended/$base@"*; do
        [ -d "$other" ] || continue
        case "$(_unattended_state "${other##*/}")" in
            running|verifying)
                error "cs -spawn --unattended: $base already has an unattended run going, ${other##*/}; one run per base at a time" ;;
        esac
    done
    for seed in "$SESSIONS_ROOT/.spawn/$base@"*.seed; do
        [ -f "$seed" ] || continue
        [ "$seed" != "$SESSIONS_ROOT/.spawn/$name.seed" ] || continue
        if _seed_is_unattended "$seed"; then
            other="${seed##*/}"
            error "cs -spawn --unattended: $base already has an unattended run going, ${other%.seed}; one run per base at a time"
        fi
    done
}

# The queue item for a run's goal, queued before the brief's ## Tasks.
# shellcheck disable=SC2034  # read by the seed consumer in lib/75-launch.sh
UNATTENDED_GOAL_ITEM='Work the goal in .cs/brief.md until every item under its ## Done when holds.'

# Refuse to take an unattended seed for session <name> that this open could
# not guard, before anything is written: the guard or the policy not
# deployed, an encrypted session, or a run already recorded for the name.
_unattended_launch_precheck() {  # name, session_dir
    local run
    [ -f "$HOOKS_DEPLOY_DIR/unattended-guard.sh" ] \
        || error "$1: the spawn seed starts an unattended run, and its guard is not deployed at $HOOKS_DEPLOY_DIR/unattended-guard.sh; run install.sh, then reopen (seed kept)"
    [ -f "$HOOKS_DEPLOY_DIR/unattended-policy.md" ] \
        || error "$1: the spawn seed starts an unattended run, and its policy is not deployed at $HOOKS_DEPLOY_DIR/unattended-policy.md; run install.sh, then reopen (seed kept)"
    ! _unattended_session_encrypted "$2" \
        || error "$1: the spawn seed starts an unattended run, and the session is encrypted; the run keeps its files outside the session, where the vault does not reach (seed kept)"
    run=$(_unattended_run_dir "$1")
    [ ! -e "$run/state" ] \
        || error "$1: the spawn seed starts an unattended run, and $run already records one; remove that folder, then reopen (seed kept)"
}

# Write run/settings.json from run/brief.md: the guard on PreToolUse for the
# tools that write (Bash, Write, Edit), on every PermissionRequest and on every
# PostToolUse, each told its role, the run folder and the session directory;
# and the sandbox, which keeps the run's shell off GitHub and every host
# ## Sandbox does not list, lets it write the folders ## Sandbox lists (~
# expanded), and lets one bare `wh <host> -- <command>` call out.
_unattended_write_settings() {  # run_dir, session_dir
    local guard="$HOOKS_DEPLOY_DIR/unattended-guard.sh" items item hosts="" folders=""
    items=$(cs_brief_items "$1/brief.md" Sandbox) || return 1
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        case "$(_unattended_sandbox_kind "$item")" in
            host) hosts="$hosts$item
" ;;
            folder)
                case "$item" in \~/*) item="$HOME/${item#\~/}" ;; esac
                folders="$folders$item
" ;;
            *) error "the ## Sandbox item '$item' in the seed's brief is neither a host (example.com, *.example.com) nor a folder (/path, ~/path) (seed kept; re-run cs -spawn --unattended with it fixed)" ;;
        esac
    done <<EOF
$items
EOF
    cs_write_atomic "$1/settings.json" jq -n \
        --arg pre "$(_sq "$guard") pre $(_sq "$1") $(_sq "$2")" \
        --arg perm "$(_sq "$guard") perm $(_sq "$1") $(_sq "$2")" \
        --arg post "$(_sq "$guard") post $(_sq "$1") $(_sq "$2")" \
        --arg hosts "$hosts" --arg folders "$folders" '
        def lines: split("\n") | map(select(length > 0));
        def hook($matcher; $command; $timeout):
            [{matcher: $matcher, hooks: [{type: "command", command: $command, timeout: $timeout}]}];
        {
            hooks: {
                PreToolUse: hook("Bash|Write|Edit"; $pre; 10),
                PermissionRequest: hook(""; $perm; 10),
                PostToolUse: hook(""; $post; 5)
            },
            sandbox: {
                enabled: true,
                failIfUnavailable: true,
                allowUnsandboxedCommands: false,
                autoAllowBashIfSandboxed: true,
                excludedCommands: ["wh *"],
                network: {
                    strictAllowlist: true,
                    allowedDomains: ($hosts | lines),
                    deniedDomains: ["github.com", "*.github.com"]
                },
                filesystem: {allowWrite: ($folders | lines)}
            }
        }'
}

# Write the run's files for session <name> from the claimed seed, all but
# state, which the launch writes once the run's items are queued: run/brief.md
# (the seed's brief from the line after <mark>), run/settings.json, start-sha
# (HEAD now) and the notes folder in <files_dir>. Each write replaces what an
# earlier open of the same seed left before it failed, so a retry converges.
_unattended_write_run() {  # name, session_dir, claim, mark, files_dir
    local run sha
    run=$(_unattended_run_dir "$1")
    mkdir -p "$run" \
        || error "could not make the run folder $run (seed kept; re-open the session to retry)"
    cs_write_atomic "$run/brief.md" tail -n +"$(($4 + 1))" "$3" \
        || error "could not write the run's brief to $run/brief.md (seed kept; re-open the session to retry)"
    _unattended_write_settings "$run" "$2" \
        || error "could not write the run's settings to $run/settings.json (seed kept; re-open the session to retry)"
    sha=$(git -C "$2" rev-parse HEAD 2>/dev/null) \
        || error "could not read HEAD in $2 for the run's start-sha (seed kept; re-open the session to retry)"
    cs_write_atomic "$run/start-sha" printf '%s\n' "$sha" \
        || error "could not write the run's start-sha to $run/start-sha (seed kept; re-open the session to retry)"
    cs_mkdir_inside "$5/unattended/notes" \
        || error "could not make the run's notes folder $5/unattended/notes (seed kept; re-open the session to retry)"
}
