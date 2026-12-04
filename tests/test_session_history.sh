#!/usr/bin/env bash
# ABOUTME: Tests for the session-history skill's search script: the conversation index it
# ABOUTME: keeps beside the session, its refresh, newest-first search and the context mode.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
# The script asks cs where the transcripts and the index are, finding it
# through CS_BIN as a conversation cs launched does. Exported, so no test asks
# a cs installed on this machine.
export CS_BIN

SEARCH="$SCRIPT_DIR/../skills/session-history/scripts/search.sh"

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    export CLAUDE_CODE_BIN="echo" CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/claude-projects"
    SESSION_DIR="$CS_SESSIONS_ROOT/demo"
    mkdir -p "$SESSION_DIR/.cs/local" "$CS_TRANSCRIPTS_DIR"
    printf '# Session: demo\n' > "$SESSION_DIR/.cs/README.md"
    export CLAUDE_SESSION_NAME="demo"
    export CLAUDE_SESSION_DIR="$SESSION_DIR"
    TRANSCRIPTS="$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$SESSION_DIR")"
    mkdir -p "$TRANSCRIPTS"
    INDEX="$SESSION_DIR/.cs/local/conversation-index"
}

teardown() {
    if [[ -n "$TEST_TMPDIR" ]] && [[ -d "$TEST_TMPDIR" ]]; then
        rm -rf "$TEST_TMPDIR"
    fi
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_NO_UPDATE_CHECK CS_NO_ITERM2 CS_TRANSCRIPTS_DIR 2>/dev/null || true
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR 2>/dev/null || true
}

# Transcript lines in the shape Claude Code writes them, one JSON object each.
_prompt() {  # timestamp text
    jq -cn --arg ts "$1" --arg text "$2" \
        '{parentUuid: null, isSidechain: false, type: "user", message: {role: "user", content: $text}, uuid: ("u-" + $ts), timestamp: $ts}'
}
_reply() {  # timestamp text
    jq -cn --arg ts "$1" --arg text "$2" \
        '{type: "assistant", message: {role: "assistant", content: [{type: "text", text: $text}]}, uuid: ("a-" + $ts), timestamp: $ts}'
}
_tool_call() {  # timestamp command
    jq -cn --arg ts "$1" --arg cmd "$2" \
        '{type: "assistant", message: {role: "assistant", content: [{type: "tool_use", id: "toolu_01", name: "Bash", input: {command: $cmd}}]}, uuid: ("t-" + $ts), timestamp: $ts}'
}
_tool_result() {  # timestamp output
    jq -cn --arg ts "$1" --arg out "$2" \
        '{type: "user", message: {role: "user", content: [{type: "tool_result", tool_use_id: "toolu_01", content: $out}]}, toolUseResult: {stdout: $out}, uuid: ("r-" + $ts), timestamp: $ts}'
}
_search() {  # args...
    bash "$SEARCH" "$@"
}

# ============================================================================
# What the index holds
# ============================================================================

# The index keeps what the person typed and what Claude wrote back, one line
# per message with its newlines flattened, and nothing a tool printed or was
# asked to run.
test_the_index_holds_prompts_and_prose_and_no_tool_text() {
    {
        _prompt "2026-11-02T10:00:00.000Z" "Which port does the staging proxy use?"
        _tool_call "2026-11-02T10:00:01.000Z" "grep -r TOOLCALLTEXT config/"
        _tool_result "2026-11-02T10:00:02.000Z" "TOOLRESULTTEXT port=8443"
        _reply "2026-11-02T10:00:03.000Z" "The staging proxy listens on 8443.
It moved there from 8080."
    } > "$TRANSCRIPTS/conv-a.jsonl"
    local out
    out=$(_search 'staging proxy' 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "2026-11-02T10:00:00.000Z user: Which port does the staging proxy use?
2026-11-02T10:00:03.000Z assistant: The staging proxy listens on 8443. It moved there from 8080." \
        "$(cat "$INDEX/conv-a.txt")" "the index holds the prompt and the prose, flattened" || return 1
    assert_eq "conv-a 2026-11-02T10:00:00.000Z user: Which port does the staging proxy use?
conv-a 2026-11-02T10:00:03.000Z assistant: The staging proxy listens on 8443. It moved there from 8080." \
        "$out" "each hit names its conversation and time" || return 1
    out=$(_search 'TOOLCALLTEXT|TOOLRESULTTEXT' 2>/dev/null) || true
    assert_eq "" "$out" "tool input and output are never searched" || return 1
}

echo "Running test_session_history.sh"
echo ""

run_test test_the_index_holds_prompts_and_prose_and_no_tool_text

report_results
