#!/usr/bin/env bash
# ABOUTME: Tests the question `cs <name>` asks a person at a terminal before it creates a new session:
# ABOUTME: the closest existing names it lists, no creating nothing, yes and scripts creating as before.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

# A claude that records it ran, so a test can tell a launch from a refusal.
_claude_stub() {
    local stub="$TEST_TMPDIR/claude"
    printf '#!/bin/sh\necho CLAUDE_RAN\n' > "$stub"
    chmod +x "$stub"
    printf '%s\n' "$stub"
}

# Sessions as cs -list sees them: a directory under the root holding .cs/.
_make_sessions() {  # name...
    local n
    for n in "$@"; do
        mkdir -p "$CS_SESSIONS_ROOT/$n/.cs"
    done
}

# alp, alpha and alps are one edit from alpa and alpaca two, so the list
# holds the first three in name order and alpaca falls past the cap; alpine
# (three edits) and beta are not close.
test_no_lists_the_closest_sessions_and_creates_nothing() {
    local stub out rc=0
    stub=$(_claude_stub)
    _make_sessions alpine alps alpaca beta alpha alp
    out=$(printf 'n\n' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" alpa 2>&1 >"$TEST_TMPDIR/stdout") || rc=$?
    assert_eq "0" "$rc" "declining is not an error" || { echo "$out"; return 1; }
    assert_eq "$(printf '%s\n' "No session named 'alpa'. Closest existing sessions:" \
            '  alp' '  alpha' '  alps' "Session 'alpa' was not created.")" \
        "$(printf '%s\n' "$out" | strip_ansi)" "the closest names, then one line saying nothing was created, on stderr" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/stdout")" "nothing on stdout" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/alpa" "no session directory is created" || return 1
    assert_output_not_contains "$out" "CLAUDE_RAN" "claude never starts" || return 1
}

# A name that starts with the typed one is close however long it is; a
# directory that is not a session and a feature worktree are never offered.
test_closest_sessions_take_a_longer_name_and_skip_non_sessions() {
    local stub out rc=0
    stub=$(_claude_stub)
    _make_sessions demonstration beta "demo@fix"
    mkdir -p "$CS_SESSIONS_ROOT/demo-notes"
    out=$(printf 'n\n' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" demo 2>&1) || rc=$?
    assert_eq "0" "$rc" "declining is not an error" || { echo "$out"; return 1; }
    assert_eq "$(printf '%s\n' "No session named 'demo'. Closest existing sessions:" \
            '  demonstration' "Session 'demo' was not created.")" \
        "$(printf '%s\n' "$out" | strip_ansi)" "only the session whose name starts with demo" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/demo" "no session directory is created" || return 1
}

# An empty line is no answer, so the question waits for the next line; input
# that ends with no answer creates nothing.
test_input_ending_with_only_empty_lines_creates_nothing() {
    local stub out rc=0
    stub=$(_claude_stub)
    out=$(printf '\n\n' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" alpa 2>&1) || rc=$?
    assert_eq "0" "$rc" "no answer is not an error" || { echo "$out"; return 1; }
    assert_eq "Session 'alpa' was not created." "$(printf '%s\n' "$out" | strip_ansi)" "one line saying nothing was created" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/alpa" "no session directory is created" || return 1
}

test_yes_creates_the_session_and_launches() {
    local stub out rc=0
    stub=$(_claude_stub)
    _make_sessions alpha
    out=$(printf 'y\n' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" alpa 2>&1) || rc=$?
    assert_eq "0" "$rc" "the launch succeeds" || { echo "$out"; return 1; }
    assert_dir "$CS_SESSIONS_ROOT/alpa/.cs" "the session is created" || return 1
    assert_output_contains "$out" "CLAUDE_RAN" "claude starts" || return 1
    assert_output_not_contains "$out" "was not created" "nothing says it was declined" || return 1
}

# A script or a pipe is never asked: the n it pipes is not read as an answer.
test_without_a_terminal_cs_creates_without_asking() {
    local stub out rc=0
    stub=$(_claude_stub)
    _make_sessions alpha
    out=$(printf 'n\n' | CLAUDE_CODE_BIN="$stub" "$CS_BIN" alpa 2>&1) || rc=$?
    assert_eq "0" "$rc" "the launch succeeds" || { echo "$out"; return 1; }
    assert_dir "$CS_SESSIONS_ROOT/alpa/.cs" "the session is created" || return 1
    assert_output_contains "$out" "CLAUDE_RAN" "claude starts" || return 1
    assert_output_not_contains "$out" "Closest existing sessions" "no names are listed" || return 1
    assert_output_not_contains "$out" "was not created" "nothing is declined" || return 1
}

run_test test_no_lists_the_closest_sessions_and_creates_nothing
run_test test_closest_sessions_take_a_longer_name_and_skip_non_sessions
run_test test_input_ending_with_only_empty_lines_creates_nothing
run_test test_yes_creates_the_session_and_launches
run_test test_without_a_terminal_cs_creates_without_asking

report_results
