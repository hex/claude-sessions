#!/usr/bin/env bash
# ABOUTME: Bind a cs-launched Codex conversation and snapshot local patches.
# ABOUTME: A failed hook must never block a Codex turn.
set -euo pipefail
trap 'exit 0' EXIT
unset CDPATH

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
_cs_use_direct_git
cs_resolve_session "" || exit 0
input=$(cat)
id=$(jq -er '.session_id | strings | select(test("^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}\\z"))' <<< "$input")
cwd=$(jq -er '.cwd | strings | select(startswith("/") and (test("[[:cntrl:]]")|not))' <<< "$input")

start_session() {
    [ "$cwd" -ef "$session" ] || return 0
    local actor slug context warning=""
    if ! CS_WRITE_QUIET=1 cs_local_state_set "$meta/local/state" codex_session_id "$id"; then
        warning="Could not record the conversation ID, so cs cannot resume this conversation with --codex."
    fi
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

save_patch() {
    local patch top line path parent root first=""
    patch=$(jq -er 'select(.tool_name=="apply_patch" and .tool_target_is_remote!=true)
        | .tool_input.command | strings | select(startswith("*** Begin Patch\n"))' <<< "$input")
    top=$(git -C "$session" rev-parse --show-toplevel 2>/dev/null)
    while IFS= read -r line; do
        case "$line" in
            "*** Add File: "*|"*** Update File: "*|"*** Delete File: "*|"*** Move to: "*) path=${line#*: } ;;
            *) continue ;;
        esac
        [ -n "$path" ] || continue
        case "$path" in /*) ;; *) path="$cwd/$path" ;; esac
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
    done <<< "$patch"
    [ -n "$first" ] || return 0
    jq -n --arg id "$id" --arg path "$first" \
        '{session_id:$id,tool_name:"Edit",tool_input:{file_path:$path}}' | "$hooks/autosave-commits.sh"
}

# A conversation that ended well has no crash to recover from. Codex reports each
# one of its run by its own id, one left with /new included.
end_session() {
    git -C "$session" update-ref -d "refs/worktree/cs/session/$id"
}

case "${1:-}" in
    session-start) start_session ;;
    post-tool-use) save_patch ;;
    session-end) end_session ;;
esac
