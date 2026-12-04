#!/usr/bin/env bash
# ABOUTME: PostToolUse hook: when Claude searches the session's notes (Grep, or rg or grep over .cs/),
# ABOUTME: runs the same pattern over the session's earlier conversations and adds the hits as context.
#
# The work is the session-history skill's hook.sh (tool mode); this file drops
# every call that cannot be a search of the notes before it starts anything,
# resolves the session as the other hooks do, and hands hook.sh the folders:
# the transcripts are the folder of the transcript_path Claude Code passes,
# the index the session's private one, and the session's own folder, which a
# search of its notes must be in. It only reads the index; the Stop hook
# (stop-notices.sh) keeps it up to date. Registered synchronously, since an
# async hook's output never reaches the model. Never blocks or fails the
# tool: every path exits 0, and stderr is dropped.
# CS_HISTORY_MIRROR_DISABLE=1 turns it off.
exec 2> /dev/null
INPUT=$(cat) || exit 0
command -v jq > /dev/null 2>&1 || exit 0
# Only a Grep or a Bash call whose input names .cs or CLAUDE.local.md can be
# a search of the notes; what the tool printed does not count.
printf '%s' "$INPUT" | jq -e '(.tool_name == "Grep" or .tool_name == "Bash")
    and (.tool_input | tostring | test("\\.cs|CLAUDE\\.local\\.md"))' > /dev/null || exit 0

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
# The switch can be a setting (cs-shared.sh loads cs's settings files).
[ "${CS_HISTORY_MIRROR_DISABLE:-}" != "1" ] || exit 0
command -v cs_private_dir > /dev/null 2>&1 || exit 0
CS_WRITE_QUIET=1
cs_resolve_session "$INPUT" || exit 0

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
