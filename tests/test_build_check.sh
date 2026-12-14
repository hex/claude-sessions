#!/usr/bin/env bash
# ABOUTME: Exercises tests/build_check.sh in temporary fixtures.
# ABOUTME: Verifies index-only builds, precise stale paths and scratch cleanup.
set -euo pipefail

case "${1:-}" in
    --help) echo "Usage: tests/test_build_check.sh"; exit 0 ;;
    "") ;;
    *) echo "test_build_check: unknown argument $1" >&2; exit 2 ;;
esac
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

check_index() {
    local rc=0 output
    output=$(cd "$repo" && TMPDIR="$scratch" bash "$SCRIPT_DIR/build_check.sh" 2>&1) || rc=$?
    assert_eq "$1" "$rc" "build check exit ($output)" || return 1
    assert_eq "$2" "$output" "exact generated file diagnostics" || return 1
    assert_eq "" "$(ls -A "$scratch")" "no scratch tree remains" || return 1
}

test_build_check_uses_only_the_index() {
    local repo="$TEST_TMPDIR/clone" scratch="$TEST_TMPDIR/build scratch"
    mkdir "$scratch" || return 1
    git clone --quiet --no-local --depth 1 "$SCRIPT_DIR/.." "$repo" || return 1
    check_index 0 "" || return 1
    printf '\n# staged library change\n' >> "$repo/lib/05-term.sh"
    git -C "$repo" add lib/05-term.sh || return 1
    # Undo the working copy edit only. A build of the checkout would pass.
    git -C "$repo" show HEAD:lib/05-term.sh > "$repo/lib/05-term.sh" || return 1
    check_index 1 'build_check: bin/cs is stale; run ./build.sh and stage it.
build_check: install.sh is stale; run ./build.sh and stage it.' || return 1
}

run_test test_build_check_uses_only_the_index
report_results
