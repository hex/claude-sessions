#!/usr/bin/env bash
# ABOUTME: Tests for cs -mark, which writes the two marks the hooks and the cs mod act on after a skill ran
# ABOUTME: Covers the handoff a /clear loads, the conversation a finished /wrap ran in, and what each refuses

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"

HERE=11111111-1111-4111-8111-111111111111
ELSEWHERE=22222222-2222-4222-8222-222222222222

setup() {
    TEST_TMPDIR="$(make_temp_dir test_mark)"
    export HOME="$TEST_TMPDIR/home"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    export CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
    SESSION_DIR="$CS_SESSIONS_ROOT/demo"
    META="$SESSION_DIR/.cs"
    mkdir -p "$HOME" "$META/local" "$META/handoffs"
    printf '# Session: demo\n' > "$META/README.md"
    printf 'claude_session_id: %s\n' "$HERE" > "$META/local/state"
    export CLAUDE_SESSION_NAME=demo CLAUDE_SESSION_DIR="$SESSION_DIR" CLAUDE_SESSION_META_DIR="$META"
    _handoff "$META/handoffs/next.md" unconsumed
}

teardown() {
    [ -z "$TEST_TMPDIR" ] || rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CS_NO_UPDATE_CHECK CS_NO_ITERM2 CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR
}

_handoff() {  # file, status
    printf -- '---\nparent: %s\nstatus: %s\n---\n\n## 1. Next Step\n' "$HERE" "$2" > "$1"
}

_mark_refused() {  # expected line, args...
    local expected="$1" out rc=0
    shift
    out=$("$CS_BIN" -mark "$@" 2>&1) || rc=$?
    assert_eq "$expected" "$out" "cs -mark $*" || return 1
    assert_eq 1 "$rc" "cs -mark $* exits 1" || return 1
}

test_mark_handoff_arms_the_handoff_a_clear_loads() {
    local out
    out=$("$CS_BIN" -mark handoff next.md 2>&1) || { echo "  FAIL: $out"; return 1; }
    assert_eq "armed: next.md" "$out" "says what it armed" || return 1
    assert_eq next.md "$(cat "$META/local/pending-handoff")" "the marker names the handoff" || return 1
}

# An encrypted session keeps its handoffs, and so the mark, in its vault.
test_mark_handoff_arms_in_the_vault() {
    mkdir -p "$META/private/handoffs" && _handoff "$META/private/handoffs/vault.md" unconsumed || return 1
    "$CS_BIN" -mark handoff vault.md > /dev/null 2>&1 || return 1
    assert_eq vault.md "$(cat "$META/private/pending-handoff")" "the vault's marker" || return 1
    assert_not_exists "$META/local/pending-handoff" "no marker outside the vault" || return 1
}

# Hooks and the mod load what the marker names, so a name that reaches
# another file, a link, or a handoff a /clear already used is not armed, and
# the marker that was there stays.
test_mark_handoff_refuses_what_a_clear_must_not_load() {
    _handoff "$TEST_TMPDIR/outside.md" unconsumed
    _handoff "$META/handoffs/used.md" consumed
    ln -s "$TEST_TMPDIR/outside.md" "$META/handoffs/link.md" || return 1
    echo before > "$META/local/pending-handoff"
    _mark_refused "Error: cs -mark handoff: '../handoffs/next.md' is not a plain file name" handoff ../handoffs/next.md || return 1
    _mark_refused "Error: cs -mark handoff: missing.md is no file in .cs/handoffs" handoff missing.md || return 1
    _mark_refused "Error: cs -mark handoff: link.md is no file in .cs/handoffs" handoff link.md || return 1
    _mark_refused "Error: cs -mark handoff: used.md is not an unconsumed handoff" handoff used.md || return 1
    _mark_refused "Error: Usage: cs -mark handoff <file name> | wrapped <conversation id>" other next.md || return 1
    # The store itself can be a link, into another session's handoffs.
    mkdir "$TEST_TMPDIR/other" && _handoff "$TEST_TMPDIR/other/foreign.md" unconsumed && rm -r "$META/handoffs" &&
        ln -s "$TEST_TMPDIR/other" "$META/handoffs" || return 1
    _mark_refused "Error: cs -mark handoff: .cs/handoffs is a link; cs arms only a handoff in the session's own folder" handoff foreign.md || return 1
    assert_eq before "$(cat "$META/local/pending-handoff")" "the earlier marker stays" || return 1
}

# While git tracks a file in .cs/local a pull can rewrite the marks.
test_mark_refuses_while_git_tracks_a_control_file() {
    git -C "$SESSION_DIR" init -q && git -C "$SESSION_DIR" add -f .cs/local/state || return 1
    _mark_refused "Error: .cs/local/state is tracked in git (per-actor state must stay local). Fix with: git -C $SESSION_DIR --literal-pathspecs rm -r --cached -- .cs/local && git -C $SESSION_DIR commit -m 'stop tracking .cs/local'" \
        handoff next.md || return 1
    assert_not_exists "$META/local/pending-handoff" "nothing armed" || return 1
}

# The mod stops offering /wrap for the conversation the mark names, so it
# names the session's own conversation or nothing.
test_mark_wrapped_names_the_sessions_conversation_only() {
    _mark_refused "Error: cs -mark wrapped: $ELSEWHERE is not this session's conversation, $HERE" wrapped "$ELSEWHERE" || return 1
    _mark_refused "Error: cs -mark wrapped: '$HERE/x' is not a conversation id" wrapped "$HERE/x" || return 1
    assert_not_exists "$META/local/wrapped" "nothing marked" || return 1
    assert_eq "wrapped: $HERE" "$("$CS_BIN" -mark wrapped "$HERE" 2>&1)" "says what it marked" || return 1
    assert_eq "$HERE" "$(cat "$META/local/wrapped")" "the mark" || return 1
}

run_test test_mark_handoff_arms_the_handoff_a_clear_loads
run_test test_mark_handoff_arms_in_the_vault
run_test test_mark_handoff_refuses_what_a_clear_must_not_load
run_test test_mark_refuses_while_git_tracks_a_control_file
run_test test_mark_wrapped_names_the_sessions_conversation_only

report_results
