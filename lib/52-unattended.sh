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
    local brief="$1" name="$2" items item hosts=0 folders=0 tasks=0 allowed=0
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
    tasks=$(cs_brief_items "$brief" Tasks | awk 'END { print NR }')
    allowed=$(cs_brief_items "$brief" "Allowed commands" | awk 'END { print NR }')
    _CS_UNATTENDED_SUMMARY="$name: an unattended run with $tasks base task(s), $allowed allowed command pattern(s), $hosts sandbox host(s) and $folders sandbox folder(s)"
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
    local name="$1" base="${1%%@*}" run dir sub other seed
    run=$(_unattended_run_dir "$name")
    if [ -e "$run" ] || [ -L "$run" ]; then
        error "cs -spawn --unattended: $name has a run folder left over at $run; remove it (cs -rm $name removes it with the session), then spawn again"
    fi
    for dir in "$base" "$name"; do
        [ ! -f "$SESSIONS_ROOT/$dir/.cs/local/vault" ] \
            || error "cs -spawn --unattended: $dir is encrypted, and an unattended run keeps its files outside the session, where the vault does not reach"
        for sub in $CS_VAULT_LINKS; do
            [ ! -L "$SESSIONS_ROOT/$dir/.cs/$sub" ] \
                || error "cs -spawn --unattended: $dir is encrypted, and an unattended run keeps its files outside the session, where the vault does not reach"
        done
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
