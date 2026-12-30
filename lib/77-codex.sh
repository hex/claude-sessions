# ABOUTME: cs <name> --codex: opens a session with codex in claude's place.
# ABOUTME: Codex's own hook (hooks/codex-hook.sh) records the conversation; cs only reads its id.

# Runs codex for the session launch_claude_code has opened. codex is a child
# of cs, never run in its place: cs holds the session lock while it runs and
# clears up after it, since Codex has no hook for its end. Never returns; cs
# ends with codex's status.
# The conversation to resume is codex_session_id in .cs/local/state, which
# Codex's hook writes at the first prompt. With one, the person is asked, on the
# keys of the ask before a Claude conversation, and <resume> answers y. For an
# id it has no conversation for, codex resume ends with status 1 at once, and
# a fresh one starts. Status and time are all cs goes by: codex draws on the
# whole terminal, so its output is never captured.
# After a clean end the conversation's autosave snapshot goes, as Claude's
# SessionEnd hook drops its own. The id is read again then, since /new
# changes it. After a fresh start it can still be the one from before: nobody
# sent a prompt, and the snapshot is the earlier conversation's.
_run_codex() {  # session_name, session_dir, [resume]
    local name="$1" dir="$2" state="$2/.cs/local/state" var value recorded resume_id response ended rc=0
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
    recorded=$(_read_local_state "$state" codex_session_id)
    resume_id="$recorded"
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
        SECONDS=0
        codex resume "${args[@]}" "$resume_id" || rc=$?
        # With .cs gone the session was removed under codex (cs -rm --force),
        # and there is nothing to start afresh in.
        if [ "$rc" = 1 ] && [ "$SECONDS" -lt 3 ] && [ -d "$dir/.cs" ]; then
            printf "${DIM}Codex has no conversation %s. Starting fresh...${NC}\n" "$resume_id"
            resume_id="" rc=0
        fi
    fi
    if [ -z "$resume_id" ]; then
        codex "${args[@]}" || rc=$?
    fi
    [ "$rc" = 0 ] || exit "$rc"
    ended=$(_read_local_state "$state" codex_session_id)
    if _is_uuid "$ended" && { [ -n "$resume_id" ] || [ "$ended" != "$recorded" ]; }; then
        git -C "$dir" update-ref -d "refs/worktree/cs/session/$ended" 2>/dev/null || true
    fi
    exit 0
}
