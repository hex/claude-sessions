#!/usr/bin/env bash
# ABOUTME: Tests for who writes in a checkout: the checkout key, a job's claim on it,
# ABOUTME: and the running sessions in it, as cs -spawn's precheck asks before it stages a seed.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    TEST_TMPDIR="$(cd "$TEST_TMPDIR" && pwd -P)"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    export CLAUDE_CODE_BIN="echo"
    unset TMUX CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR 2>/dev/null || true
    # A tmux that records its argv: no session exists, and a new one or a
    # new window prints an id. A spawn refused before its window leaves no log.
    export CS_TMUX_BIN="$TEST_TMPDIR/fake-tmux"
    export FAKE_TMUX_DIR="$TEST_TMPDIR/tmux-state"
    mkdir -p "$FAKE_TMUX_DIR"
    cat > "$CS_TMUX_BIN" << 'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_TMUX_DIR/log"
case "$1" in
    has-session) exit 1 ;;
    new-session|new-window) case "$*" in *" -P "*) echo '@0' ;; esac ;;
esac
exit 0
FAKE
    chmod +x "$CS_TMUX_BIN"
    # A ps whose machine-wide scan prints the lines of $TEST_TMPDIR/ps-lines;
    # every other question goes to the real ps, as test_lib.sh's stub does.
    export CS_PS_BIN="$TEST_TMPDIR/fake-ps"
    : > "$TEST_TMPDIR/ps-lines"
    cat > "$CS_PS_BIN" << PSSTUB
#!/bin/sh
for _arg in "\$@"; do
    case "\$_arg" in
        -*A*o|-Ao|args=) exec cat "$TEST_TMPDIR/ps-lines" ;;
    esac
done
exec /bin/ps "\$@"
PSSTUB
    chmod +x "$CS_PS_BIN"
}

teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TMUX_BIN FAKE_TMUX_DIR 2>/dev/null || true
    export CS_PS_BIN="$CS_PS_STUB"
}

# cs -spawn from a terminal, so the spawn consent check (a session handing
# work to another) never decides the outcome.
_spawn_from_terminal() {  # args...
    env -u CLAUDE_SESSION_NAME "$CS_BIN" -spawn "$@"
}

# A claude started for worker runs with no lock in worker's folder: cs -spawn
# refuses it as the launch's duplicate guard would, before anything is staged.
test_spawn_refuses_a_session_a_lockless_claude_runs_in() {
    create_test_session worker > /dev/null
    printf '%s\n' "claude --name worker" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(_spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn exits 1" || return 1
    assert_eq "Error: Session worker is already live" "$out" "the refusal names the session" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "no seed staged" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no window opened" || return 1
}

run_test test_spawn_refuses_a_session_a_lockless_claude_runs_in

report_results
