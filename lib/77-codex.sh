# ABOUTME: cs <name> --codex: opens a session with codex in claude's place.
# ABOUTME: Codex's own hook (hooks/codex-hook.sh) records the conversation; cs only reads its id.

# Refuses cs <name> --codex where the session needs what only Claude Code has:
# remote-control, a group's window and members, /finish, a run's rails, a fence
# or a conversation kept in the vault. Called before the open creates,
# migrates, mounts, locks or asks anything, and once more under the lock.
# Called directly, never in $(...), so the error ends cs.
_codex_refuse() {  # session_name, session_dir, remote flag, panes flag, feature to finish
    local name="$1" dir="$2" fenced
    [ -z "$3" ] || error "--codex cannot be used with --remote: claude remote-control serves Claude Code alone."
    [ "$4" != on ] || error "--codex cannot be used with --panes: a group's panes open in Claude Code."
    [ -z "$5" ] || error "--codex cannot be used with -finish: /finish is a command of Claude Code."
    ! _group_members "$dir" > /dev/null \
        || error "$name is a group: its lead works with the members through Claude Code. Open it with: cs $name"
    ! _unattended_rails_on "$name" \
        || error "an unattended run is going in $name, and codex would work there without the run's rails. Open it with: cs $name"
    # Any damaged taker token makes the answer for a name with no folder
    # unknown, and a session yet to be created has taken no job.
    if [ -d "$dir" ]; then
        fenced=$(_claim_fenced_job_of "$name") || error "cannot verify the fenced take of $name; it cannot start"
        [ -z "$fenced" ] \
            || error "fenced job $fenced is taken by $name, and codex would work there without its fence. Open it with: cs $name"
    fi
    if _unattended_session_encrypted "$dir" || [ -e "$dir/.cs/claude-config" ]; then
        error "$name is encrypted, and Codex keeps its conversations outside the vault. Open it with: cs $name"
    fi
}

# True when the next open in Claude Code offers a rotation handoff: an
# unconsumed one with a plain name, as that open looks for it.
_codex_handoff_waits() {  # meta_dir
    local dir file
    dir=$(cs_handoff_dir "$1") || return 1
    for file in "$dir"/*.md; do
        [ -f "$file" ] && _cs_is_plain_name "${file##*/}" && _handoff_is_unconsumed "$file" || continue
        return 0
    done
    return 1
}

# The last word on each request this open's codex was sent and never answered,
# so its sender hears that nothing is coming. Codex's own hook says it at a
# normal end; this covers a codex that was killed. Runs from cs's EXIT trap,
# after the seat is let go: a cs -msg --codex that put its record down before
# that is answered here, and one that did it later finds the seat empty and
# says it itself. With another codex in the seat by then (--force) the
# requests can be its own.
_codex_close_requests() {
    local meta="$_CS_LOCK_META_DIR" file
    [ -n "${_CS_CODEX_RAN:-}" ] && [ -z "$(cs_seat_pid "$meta" codex)" ] || return 0
    for file in "$meta"/local/codex-requests/*.json; do
        [ -f "$file" ] && [ ! -L "$file" ] || continue
        file=${file##*/}
        ( _mail_codex_answer "${file%.json}" --closed ) || true
    done
}

# Runs codex for the session launch_claude_code has opened. codex is a child
# of cs, never run in its place: cs holds the session lock while it runs and
# starts a fresh conversation when a resume finds none. Never returns; cs ends
# with codex's status. The autosave snapshots are for Codex's hook to drop.
# The conversation to resume is codex_session_id in .cs/local/state, which
# Codex's hook writes at the first prompt. With one, the person is asked, on the
# keys of the ask before a Claude conversation, and <resume> answers y. For an
# id it has no conversation for, codex resume ends with status 1 after two or
# three seconds, more on a busy machine, and a fresh one starts. Status and
# time are all cs goes by: codex draws on the whole terminal, so its output is
# never captured, and the line cs prints names no reason.
# The conversation resumed is on record for cs -msg --codex before codex
# starts, since its hook first runs at a prompt. A fresh one has no id until
# then, so the one on record is removed. Both only while this cs has the seat:
# another open can have taken it with --force while the question waited.
_run_codex() {  # session_name, session_dir, [resume]
    local name="$1" dir="$2" state="$2/.cs/local/state" talk="$2/.cs/local/codex-conversation" var value resume_id response rc=0
    export CS_AGENT=codex
    # They name the claude cs was run from and this session's Claude
    # conversation, never the one that starts here.
    unset CLAUDE_PID CLAUDE_CODE_SESSION_ID CS_CLAUDE_SESSION_ID
    # No claude leads this launch. With the claim on offer, a claude -p from
    # Codex's shell would take it, and with it the recorded conversation, an
    # armed rotation and the session lock. Without it the hooks know every
    # claude under this launch for a guest.
    unset CS_LEAD_CLAIM
    _CS_CODEX_RAN=1
    # A user's Codex config can keep all but a few core variables from its
    # shell commands, so the ones cs and its hooks go by are set there by
    # name. CS_LEAD_PID is one: without it the hooks take a claude -p from that
    # shell for one a person started here, and give it a pending rotation.
    # CS_SESSIONS_ROOT is another, where one is set: a cs typed there would look
    # for its sessions under the default root. So are the ones that choose where
    # secrets are kept and who the actor is. CS_SECRETS_PASSWORD is left out,
    # since the command line of a process is no secret.
    # Codex reads the value as TOML, whose strings take JSON's escapes.
    local args=(--profile cs)
    for var in CS_AGENT CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_SECRETS_SESSION \
        CS_LEAD_PID CS_SESSIONS_ROOT CS_SECRETS_BACKEND CS_PLATFORM_OVERRIDE CS_ACTOR; do
        [ -n "${!var:-}" ] || continue
        value=$(jq -nr --arg value "${!var}" '$value | @json') || error "jq could not encode $var for codex"
        args+=(-c "shell_environment_policy.set.$var=$value")
    done
    set_tab_title "cs: $name" "$name"
    cd -- "$dir" || error "could not enter $dir"
    if _codex_handoff_waits "$dir/.cs"; then
        printf "${DIM}A rotation handoff is pending. It waits for the next open in Claude Code: cs %s${NC}\n" "$name"
    fi
    resume_id=$(_read_local_state "$state" codex_session_id)
    if [ -n "$resume_id" ] && ! _is_uuid "$resume_id"; then
        warn "ignoring codex_session_id in .cs/local/state: not a UUID, so it names no conversation"
        resume_id=""
    fi
    if [ -n "$resume_id" ] && [ -z "${3:-}" ]; then
        printf "${DIM}Continue previous Codex conversation?${NC} [Y/n] "
        IFS= read -rsn1 response || { echo; exit 130; }
        echo
        case "$response" in
            $'\e') exit 130 ;;
            [nN]) resume_id="" ;;
        esac
    fi
    if [ -n "$resume_id" ]; then
        [ "$(cs_seat_pid "$dir/.cs" codex)" != "$$" ] \
            || cs_write_atomic "$talk" printf '%s %s\n' "$$" "$resume_id" \
            || warn "could not write $talk; cs -msg --codex works from the first prompt on"
        SECONDS=0
        codex resume "${args[@]}" "$resume_id" || rc=$?
        # With .cs gone the session was removed under codex (cs -rm --force),
        # and there is nothing to start afresh in.
        if [ "$rc" = 1 ] && [ "$SECONDS" -lt 10 ] && [ -d "$dir/.cs" ]; then
            printf "${DIM}Codex could not resume conversation %s. Starting fresh...${NC}\n" "$resume_id"
            resume_id="" rc=0
        fi
    fi
    if [ -z "$resume_id" ]; then
        [ "$(cs_seat_pid "$dir/.cs" codex)" != "$$" ] || rm -f "$talk"
        codex "${args[@]}" || rc=$?
    fi
    exit "$rc"
}
