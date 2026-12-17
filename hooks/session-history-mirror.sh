#!/usr/bin/env bash
# ABOUTME: PostToolUse hook: when Claude searches the session's notes (Grep, or rg or grep over .cs/),
# ABOUTME: runs the same pattern over the session's earlier conversations and adds the hits as context.
#
# Each tool can deliver a context notice. For searches of the notes the
# mirror also calls the session-history skill's hook.sh (tool mode). It
# resolves the session as the other hooks do, and hands hook.sh the folders:
# the transcripts are the folder of the transcript_path Claude Code passes,
# the index the session's private one, and the session's own folder, which a
# search of its notes must be in. It only reads the index; the Stop hook
# (stop-notices.sh) keeps it up to date. Registered synchronously, since an
# async hook's output never reaches the model. Never blocks or fails the
# tool: every path exits 0, and stderr is dropped.
# CS_HISTORY_MIRROR_DISABLE=1 turns off searches only.
exec 2> /dev/null

_session_loaded=""
_load_session() {
    [ -z "$_session_loaded" ] || return 0
# The libraries as the other hooks load them: parse-checked first, since
# sourcing a corrupt one would abort the hook partway. Without cs-shared.sh
# there is no telling whether the index belongs in a vault, so nothing runs.
_cs_lib="$(dirname "$0")/cs-resolve.sh"
_cs_shared="$(dirname "$0")/cs-shared.sh"
# shellcheck source=cs-resolve.sh
[ -r "$_cs_lib" ] && "${BASH:-/bin/bash}" -n "$_cs_lib" 2>/dev/null && . "$_cs_lib"
# shellcheck source=cs-shared.sh
[ -r "$_cs_shared" ] && "${BASH:-/bin/bash}" -n "$_cs_shared" 2>/dev/null && . "$_cs_shared"
command -v cs_resolve_session > /dev/null 2>&1 || exit 0
command -v cs_private_dir > /dev/null 2>&1 || exit 0
CS_WRITE_QUIET=1
cs_resolve_session "$INPUT" || exit 0
    _session_loaded=1
}

# Stop's queue gate (stop-notices.sh; cs_queue_runs in lib/02-shared.sh) in
# builtins: while a walk-away run drains, a call past a mark takes no claim, so
# each call would otherwise pay for jq and the libraries again (measured 200 to
# 500 ms a call, against 40 to 90 ms once claimed). The queue sits in the
# session's private files, where cs_private_dir puts them. The library's checks
# for a queue a link carries out of the session, a locked vault or a caller
# that is not the lead are left out: in those rare cases the mid-turn notice
# stays quiet too, and Stop's notice at the end of the turn still goes out.
_queue_runs_here() {  # the session's .cs folder
    local files=$1/local task state=""
    [ ! -d "$1/private" ] || files=$1/private
    for task in "$files"/queue/*; do
        [ -f "$task" ] || continue
        [ ! -f "$files/queue.state" ] || read -r state < "$files/queue.state" || :
        case $state in armed|draining) return 0 ;; esac
        return 1
    done
    return 1
}

# Most calls have no new mark. Check the first line and claim with
# builtins before paying for jq or loading session settings.
_context_notice() {
    local verdict c hu ro fo win sid mark cursor claim number dir
    case ${CLAUDE_SESSION_NAME:-} in ''|.|..|*/*) return ;; esac
    dir=${CS_SESSIONS_ROOT:-$HOME/.claude-sessions}/$CLAUDE_SESSION_NAME/.cs/local
    [ -f "$dir/context-marks" ] || return
    read -r verdict c hu ro fo win sid < "$dir/context-marks" || return
    case $verdict in
        heads-up) mark=heads-up cursor=ctx-warned ;;
        rotate|forced) mark=rotate cursor=rotate-nudged ;;
        *) return ;;
    esac
    case $sid in ''|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-]*) return ;; esac
    for number in "$c" "$hu" "$ro" "$fo" "$win"; do
        case $number in ''|*[!0123456789]*) return ;; esac
    done
    claim=$dir/ctx-notice.$mark.$sid
    [ ! -e "$claim" ] || return
    ! _queue_runs_here "${dir%/local}" || return
    command -v jq >/dev/null || return
    jq -e --arg sid "$sid" '(.agent_id // "") == "" and .session_id == $sid' <<< "$INPUT" >/dev/null || return
    _load_session
    # The switch can be a setting, which only the loaded libraries read.
    [ "${CS_ROTATE_DISABLE:-}" != 1 ] || return
    # The exclusive claim (set -C) is the guard against parallel PostToolUse
    # hooks sending the notice twice. No test drives that race, which needs a
    # timing seam the hook does not have. Accepted on review; do not re-fix.
    ( set -C; printf 'mid-turn\n' > "$claim" ) 2>/dev/null || return
    cs_append_inside "$CLAUDE_SESSION_META_DIR/local/$cursor" printf '%s\n' "$sid" || :
    case $verdict in
        heads-up) _notice="Context reached $((10#$c / 1000))k tokens during this turn, past the comfortable-headroom mark for this conversation ($((10#$hu / 1000))k; the rotate mark is $((10#$ro / 1000))k). Tell the user in one line at the end of the step in hand, so they can steer toward a natural stopping point or plan a rotation, then carry on. Sent once for this conversation; no other action is needed." ;;
        rotate) _notice="Context reached $((10#$c / 1000))k tokens during this turn, past this conversation's rotate mark ($((10#$ro / 1000))k; compaction comes near $((10#$win * 92 / 100000))k), so consider rotating this conversation. Tell the user in one line, then finish the request in hand; once it is answered, or sooner if what remains needs the headroom, invoke the rotate skill with no argument to distill a handoff and arm it; the user then runs /clear to continue in a fresh conversation. Sent once for this conversation." ;;
        forced) _notice="Context reached $((10#$c / 1000))k tokens during this turn, past this conversation's last safe mark for a handoff ($((10#$fo / 1000))k; compaction comes near $((10#$win * 92 / 100000))k), so consider rotating this conversation now. Tell the user in one line, then invoke the rotate skill with no argument before any other large step, to distill a handoff and arm it; the user then runs /clear to continue in a fresh conversation. Sent once for this conversation." ;;
    esac
}

_mirror_search() {
_tool_re='"tool_name"[[:space:]]*:[[:space:]]*"(Grep|Bash)"'
[[ $INPUT =~ $_tool_re ]] || exit 0
command -v jq > /dev/null 2>&1 || exit 0
# Only a Grep or a Bash call whose input names .cs or CLAUDE.local.md can be
# a search of the notes; what the tool printed does not count.
printf '%s' "$INPUT" | jq -e '(.tool_name == "Grep" or .tool_name == "Bash")
    and (.tool_input | tostring | test("\\.cs|CLAUDE\\.local\\.md"))' > /dev/null || exit 0

_load_session
# The switch can be a setting (cs-shared.sh loads cs's settings files).
[ "${CS_HISTORY_MIRROR_DISABLE:-}" != "1" ] || exit 0

transcripts=$(printf '%s' "$INPUT" | jq -r '.transcript_path // empty') || exit 0
case "$transcripts" in /*/*) transcripts=${transcripts%/*} ;; *) exit 0 ;; esac
[ -d "$transcripts" ] || exit 0
index=$(cs_private_dir "$CLAUDE_SESSION_META_DIR") || exit 0
index="$index/conversation-index"
[ -d "$index" ] || exit 0

entry="$(dirname "$0")/../skills/session-history/scripts/hook.sh"
[ -f "$entry" ] || entry="$HOME/.claude/skills/session-history/scripts/hook.sh"
[ -f "$entry" ] || exit 0
printf '%s' "$INPUT" | bash "$entry" tool --dirs "$transcripts" "$index" --session "$CLAUDE_SESSION_DIR"
exit 0
}

INPUT=$(cat) || exit 0
_notice=""
_context_notice
if [ -z "$_notice" ]; then
    _mirror_search
fi

# Isolate every early exit from the search once a notice has been claimed.
_history=$(_mirror_search)
jq -Rsc --arg notice "$_notice" '
    (try (fromjson | .hookSpecificOutput.additionalContext) catch null) // "" |
    {hookSpecificOutput: {hookEventName: "PostToolUse",
        additionalContext: (if . == "" then $notice else . + "\n\n" + $notice end)}}' <<< "$_history"
exit 0
