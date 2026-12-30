#!/usr/bin/env bash
# ABOUTME: PreToolUse hook: refuses Claude an edit of a file that this session's Codex changed and has not committed,
# ABOUTME: and claims for Claude each file it goes on to edit, so that Codex is refused it the same way (cs_edit_claim)

# It fails open: the answer that refuses an edit is JSON on stdout with status
# 0, and an error of the hook's own, which Claude Code could read as a refusal,
# ends with status 0 and no answer.
trap 'exit 0' EXIT
set -u

# Outside a session cs opened there is no other agent to tell apart, and none
# can come where codex is not installed. Neither check starts a process, and
# this runs before every edit. The profile `cs <name> --codex` writes counts
# too, for a hook whose PATH lacks codex; it alone is not enough, since a file
# changed before the first such open needs its claim when Codex comes.
[ -n "${CLAUDE_SESSION_META_DIR:-}" ] || exit 0
command -v codex >/dev/null 2>&1 || [ -f "${CODEX_HOME:-${HOME:-}/.codex}/cs.config.toml" ] || exit 0

# Parse-checked before it is sourced: a truncated library is readable, and
# sourcing it ends the hook at the syntax error.
case "$0" in */*) _shared="${0%/*}/cs-shared.sh" ;; *) _shared=cs-shared.sh ;; esac
# shellcheck source=cs-shared.sh
[ -r "$_shared" ] && "${BASH:-/bin/bash}" -n "$_shared" 2>/dev/null && . "$_shared" 2>/dev/null
command -v cs_edit_claim >/dev/null 2>&1 || exit 0

path=$(jq -r '
    (.tool_input | .file_path // .notebook_path // "") as $path
    | if $path == "" or ($path | startswith("/")) then $path else "\(.cwd)/\($path)" end' 2>/dev/null) || exit 0
[ -n "$path" ] || exit 0

# A claude started from Codex's shell works for Codex.
seat=claude
[ "${CS_AGENT:-}" != codex ] || seat=codex

claimed=0
reason=$(cs_edit_claim "$CLAUDE_SESSION_META_DIR" "$seat" "$path" 2>/dev/null) || claimed=$?
[ "$claimed" = 1 ] && [ -n "$reason" ] || exit 0
jq -n --arg reason "$reason" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $reason}}' 2>/dev/null
