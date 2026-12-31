#!/usr/bin/env bash
# ABOUTME: Bind a cs-launched Codex conversation and snapshot local patches.
# ABOUTME: A failed hook must never block a Codex turn.
set -euo pipefail
trap 'exit 0' EXIT
unset CDPATH
case "${1:-}" in pre-tool-use|stop) exec 2>/dev/null ;; esac

[ "${CS_AGENT:-}" = codex ] && [ -n "${CLAUDE_SESSION_NAME:-}" ] && [ -n "${CLAUDE_SESSION_DIR:-}" ] || exit 0
session=$CLAUDE_SESSION_DIR
meta=${CLAUDE_SESSION_META_DIR:-$session/.cs}
[ -d "$meta/local" ] && [ "$meta" -ef "$session/.cs" ] || exit 0
[ ! -L "$session/.cs" ] && [ ! -L "$meta/local" ] && [ ! -L "$meta/local/state" ] || exit 0
hooks=$(dirname "$0")
set +e
for library in "$hooks/cs-resolve.sh" "$hooks/cs-shared.sh"; do
    [ -r "$library" ] && "${BASH:-/bin/bash}" -n "$library" 2>/dev/null || exit 0
    # shellcheck disable=SC1090
    . "$library" || exit 0
done
set -e
command -v _cs_use_direct_git >/dev/null && command -v cs_resolve_session >/dev/null || exit 0
_cs_use_direct_git
cs_resolve_session "" || exit 0
input=$(cat)
id=$(jq -er '.session_id | strings | select(test("^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}\\z"))' <<< "$input")
cwd=$(jq -er '.cwd | strings | select(startswith("/") and (test("[[:cntrl:]]")|not))' <<< "$input")

record_conversation() {
    local dir
    case "${CS_LEAD_PID:-}" in ''|0*|*[!0-9]*) return 0 ;; esac
    command -v cs_local_dir >/dev/null && command -v cs_write_atomic >/dev/null && command -v cs_seat_pid >/dev/null || return 0
    # A codex that lost its seat to a --force open can still take prompts.
    [ "$(cs_seat_pid "$meta" codex)" = "$CS_LEAD_PID" ] || return 0
    dir=$(cs_local_dir "$meta") || return 0
    [ ! -L "$dir/codex-conversation" ] || return 0
    CS_WRITE_QUIET=1 cs_write_atomic "$dir/codex-conversation" printf '%s %s\n' "$CS_LEAD_PID" "$id" || true
}

start_session() {
    [ "$cwd" -ef "$session" ] || return 0
    record_conversation
    local actor slug context warning=""
    if ! command -v cs_local_state_set >/dev/null ||
        ! CS_WRITE_QUIET=1 cs_local_state_set "$meta/local/state" codex_session_id "$id"; then
        warning="Could not record the conversation ID, so cs cannot resume this conversation with --codex."
    fi
    command -v cs_actor_raw >/dev/null && command -v _slugify >/dev/null || return 0
    actor=$(cs_actor_raw "$session" "$meta")
    slug=$(_slugify "$actor")
    context="${warning:+$warning
}cs session $CLAUDE_SESSION_NAME in $session
Current actor: $slug ($actor).
Read .cs/summary.md, .cs/README.md and .cs/memory/narrative.$slug.md. Append findings to your narrative as you work.
Read CLAUDE.local.md in the session folder for the documentation protocol. Codex does not load it automatically.
Never write credentials to project files. Use file redirection to feed cs -secrets set <name> on stdin and keep retrieved secrets out of command arguments."
    jq -n --arg text "$context" '{hookSpecificOutput:{hookEventName:"SessionStart", additionalContext:$text[:1999]}}'
}

end_requests() {  # ending flag, newline-separated request ids
    local request
    [ -n "${CS_BIN:-}" ] || return 0
    while IFS= read -r request; do
        [ -n "$request" ] || continue
        "$CS_BIN" -msg --codex-answer "$request" "$1" </dev/null >/dev/null 2>&1 || true
    done <<< "$2"
}

user_prompt() {
    local turn prompt interrupted
    record_conversation
    if command -v cs_codex_requests_bind >/dev/null && command -v cs_codex_requests_of >/dev/null &&
        turn=$(jq -er '.turn_id | strings | select(length>0)' <<< "$input") &&
        prompt=$(jq -er '.prompt | strings' <<< "$input"); then
        # A failed write for one request does not invalidate the other ids.
        interrupted=$(cs_codex_requests_bind "$meta" "$id" "$turn" "$prompt") || true
        end_requests --interrupted "$interrupted"
    fi
    command -v cs_seat_news >/dev/null || return 0
    cs_seat_news "$meta" codex "$id" || return 0
    [ -n "$CS_SEAT_NEWS" ] || return 0
    jq -n --arg text "$CS_SEAT_NEWS" \
        '{hookSpecificOutput:{hookEventName:"UserPromptSubmit",additionalContext:$text}}' || return 0
    command -v cs_seat_news_told >/dev/null || return 0
    cs_seat_news_told "$meta" codex "$id" "$CS_SEAT_NEWS_PID" || true
}

stop_turn() {
    local turn request requests
    command -v cs_codex_requests_of >/dev/null && [ -n "${CS_BIN:-}" ] || return 0
    turn=$(jq -er '.turn_id | strings | select(length>0)' <<< "$input") || return 0
    requests=$(cs_codex_requests_of "$meta" "$id" "$turn") || return 0
    while IFS= read -r request; do
        [ -n "$request" ] || continue
        # Stream the answer so trailing newlines survive and its size is not
        # limited by the shell's argument list. cs consumes the request once.
        jq -j '.last_assistant_message // ""' <<< "$input" |
            "$CS_BIN" -msg --codex-answer "$request" >/dev/null || true
    done <<< "$requests"
}

handle_patch() {
    local patch line path paths=()
    patch=$(jq -er 'select(.tool_name=="apply_patch" and .tool_target_is_remote!=true)
        | .tool_input.command | strings | select(startswith("*** Begin Patch\n"))' <<< "$input")
    while IFS= read -r line; do
        case "$line" in
            "*** Add File: "*|"*** Update File: "*|"*** Delete File: "*|"*** Move to: "*) path=${line#*: } ;;
            *) continue ;;
        esac
        [ -n "$path" ] || continue
        case "$path" in /*) ;; *) path="$cwd/$path" ;; esac
        paths+=("$path")
    done <<< "$patch"
    [ "${#paths[@]}" -gt 0 ] || return 0
    case "$1" in
        pre-tool-use) claim_patch "${paths[@]}" ;;
        post-tool-use) save_patch "${paths[@]}" ;;
    esac
}

claim_patch() {
    local reason rc=0
    command -v cs_edit_claim >/dev/null || return 0
    reason=$(cs_edit_claim "$meta" codex "$@") || rc=$?
    [ "$rc" = 1 ] && [ -n "$reason" ] || return 0
    jq -n --arg reason "$reason" \
        '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$reason}}'
}

save_patch() {
    local top path parent root first=""
    top=$(git -C "$session" rev-parse --show-toplevel 2>/dev/null)
    for path in "$@"; do
        parent=${path%/*}
        # Deleting the last file can also remove its parent folders.
        while [ -n "$parent" ] && [ ! -d "$parent" ]; do
            parent=${parent%/*}
        done
        [ -n "$parent" ] || continue
        root=$(git -C "$parent" rev-parse --show-toplevel 2>/dev/null) || continue
        [ "$root" -ef "$top" ] || continue
        [ -n "$first" ] || first=$path
        if [ "${path%/*}" -ef "$meta/memory" ]; then
            case "${path##*/}" in narrative*.md) first="$meta/memory/${path##*/}"; break ;; esac
        fi
    done
    [ -n "$first" ] || return 0
    jq -n --arg id "$id" --arg path "$first" \
        '{session_id:$id,tool_name:"Edit",tool_input:{file_path:$path}}' | "$hooks/autosave-commits.sh"
}

# A conversation that ended well has no crash to recover from. Codex reports each
# one of its run by its own id, one left with /new included.
end_session() {
    local requests
    git -C "$session" update-ref -d "refs/worktree/cs/session/$id" || true
    command -v cs_codex_requests_of >/dev/null || return 0
    requests=$(cs_codex_requests_of "$meta" "$id") || return 0
    end_requests --closed "$requests"
}

case "${1:-}" in
    session-start) start_session ;;
    user-prompt) user_prompt ;;
    stop) stop_turn ;;
    pre-tool-use|post-tool-use) handle_patch "$1" ;;
    session-end) end_session ;;
esac
