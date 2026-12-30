# ABOUTME: cs <name> --codex: opens a session with codex in claude's place.
# ABOUTME: Codex's own hook (hooks/codex-hook.sh) records the conversation; cs only reads its id.

# Runs codex for the session launch_claude_code has opened. codex is a child
# of cs, never run in its place: cs holds the session lock while it runs and
# clears up after it, since Codex has no hook for its end. Never returns; cs
# ends with codex's status.
# The conversation to resume is codex_session_id in .cs/local/state, which
# Codex's hook writes at the first prompt. With one, the person is asked, on the
# keys of the ask before a Claude conversation, and <resume> answers y.
_run_codex() {  # session_name, session_dir, [resume]
    local name="$1" dir="$2" var value resume_id response rc=0
    # It says itself why it cannot write the profile.
    _codex_profile_ensure || exit 1
    export CS_AGENT=codex
    # They name the claude cs was run from and this session's Claude
    # conversation, never the one that starts here.
    unset CLAUDE_PID CLAUDE_CODE_SESSION_ID CS_CLAUDE_SESSION_ID
    # A user's Codex config can keep all but a few core variables from its
    # shell commands, so the ones cs and its hooks go by are set there by
    # name. Codex reads the value as TOML, whose strings take JSON's escapes.
    local args=(--profile cs)
    for var in CS_AGENT CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_SECRETS_SESSION; do
        [ -n "${!var:-}" ] || continue
        value=$(jq -nr --arg value "${!var}" '$value | @json') || error "jq could not encode $var for codex"
        args+=(-c "shell_environment_policy.set.$var=$value")
    done
    set_tab_title "cs: $name" "$name"
    cd -- "$dir" || error "could not enter $dir"
    resume_id=$(_read_local_state "$dir/.cs/local/state" codex_session_id)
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
        codex resume "${args[@]}" "$resume_id" || rc=$?
    else
        codex "${args[@]}" || rc=$?
    fi
    exit "$rc"
}
