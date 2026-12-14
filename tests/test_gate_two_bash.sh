#!/usr/bin/env bash
# ABOUTME: Exercises tests/gate_two_bash.sh in temporary fixtures.
# ABOUTME: Checks selection, per-shell logs, failure aggregation and summary protection.
set -euo pipefail

case "${1:-}" in
    --help) echo "Usage: tests/test_gate_two_bash.sh"; exit 0 ;;
    "") ;;
    *) echo "test_gate_two_bash: unknown argument $1" >&2; exit 2 ;;
esac
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

test_gate_records_both_shells() {
    local dir="$TEST_TMPDIR/tests" out="$TEST_TMPDIR/output" rc=0 log
    mkdir "$dir" || return 1
    cp "$SCRIPT_DIR/gate_two_bash.sh" "$dir/" || return 1
    printf 'exit 9\n' > "$dir/test_lib.sh"
    printf 'echo red; echo error >&2; exit 3\n' > "$dir/test_a.sh"
    printf 'echo "tools=${CS_TEST_REQUIRE_TOOLS-unset}"\n' > "$dir/test_b.sh"
    CS_TEST_REQUIRE_TOOLS="jq rg" bash "$dir/gate_two_bash.sh" --out "$out" || rc=$?
    assert_eq 1 "$rc" "red gate" || return 1
    assert_eq 'test_a.sh bash=5.3 exit=3
test_a.sh bash=3.2 exit=3
test_b.sh bash=5.3 exit=0
test_b.sh bash=3.2 exit=0
DONE' "$(cat "$out/summary")" "both shells run even after failure" || return 1
    for log in 53 32; do
        assert_eq 'red
error' "$(cat "$out/test_a.sh-$log.log")" "both streams" || return 1
        assert_eq 'tools=jq rg' "$(cat "$out/test_b.sh-$log.log")" "command setting" || return 1
        assert_not_exists "$out/test_lib.sh-$log.log" "harness skipped" || return 1
    done
    (unset CS_TEST_REQUIRE_TOOLS; bash "$dir/gate_two_bash.sh" --out "$out/one" "$dir/test_b.sh") || return 1
    for log in 53 32; do
        assert_eq 'tools=unset' "$(cat "$out/one/test_b.sh-$log.log")" "no implicit tool list" || return 1
    done
    assert_eq 'test_b.sh bash=5.3 exit=0
test_b.sh bash=3.2 exit=0
DONE' "$(cat "$out/one/summary")" "explicit selection" || return 1
}

test_gate_preserves_summary() {
    local rc=0 msg
    printf 'previous\n' > "$TEST_TMPDIR/summary"
    msg=$(bash "$SCRIPT_DIR/gate_two_bash.sh" --out "$TEST_TMPDIR" "$TEST_TMPDIR/test_fake.sh" 2>&1) || rc=$?
    assert_eq 2 "$rc" "refused" || return 1
    assert_eq "gate_two_bash: $TEST_TMPDIR/summary already exists" "$msg" "names summary" || return 1
    assert_eq previous "$(cat "$TEST_TMPDIR/summary")" "preserved" || return 1
}

run_test test_gate_records_both_shells
run_test test_gate_preserves_summary
report_results
