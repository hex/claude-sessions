#!/usr/bin/env bash
# ABOUTME: PostToolUse hook: when Claude searches the session's notes (Grep, or rg or grep over .cs/),
# ABOUTME: runs the same pattern over the session's earlier conversations and adds the hits as context.
#
# The work is the session-history skill's hook.sh (tool mode); this file finds
# it and drops, before starting it, every call that cannot be a search of the
# notes. Registered synchronously, since an async hook's output never reaches
# the model. Never blocks or fails the tool: every path exits 0, and stderr is
# dropped. CS_HISTORY_MIRROR_DISABLE=1 turns it off.
exec 2> /dev/null
[ "${CS_HISTORY_MIRROR_DISABLE:-}" != "1" ] || exit 0
input=$(cat) || exit 0
case "$input" in *'"Grep"'*|*.cs*) ;; *) exit 0 ;; esac
entry="$(dirname "$0")/../skills/session-history/scripts/hook.sh"
[ -f "$entry" ] || entry="$HOME/.claude/skills/session-history/scripts/hook.sh"
[ -f "$entry" ] || exit 0
printf '%s' "$input" | bash "$entry" tool
exit 0
