#!/usr/bin/env bash
# ABOUTME: Fenced launch policy, hook protocol and recovery scope.
# ABOUTME: No worker or host sandbox runs in these fixtures.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

setup() {
    TEST_TMPDIR=$(make_temp_dir fence)
    TEST_TMPDIR=$(cd "$TEST_TMPDIR" && pwd -P)
}

teardown() {
    rm -rf "${TEST_TMPDIR:?}"
}

_fixture() {
    local f
    for f in 02-shared 25-deps 54-groups 54-checkouts 52-unattended 54-fence 75-launch; do
        source "$SCRIPT_DIR/../lib/$f.sh" || return 1
    done
    error() { echo "$*" >&2; exit 1; }
    export HOME="$TEST_TMPDIR/home" SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    export CS_CLAUDE_MANAGED_DIR="$HOME/managed" CS_CLAUDE_MANAGED_PREFS_DIR="$HOME/prefs"
    top="$TEST_TMPDIR/repo"
    member="$top/game"
    mkdir -p "$top" || return 1
    ref=$(_claim_identity "$top")/fenced/studio@paint
    claim=$(_claim_dir "$ref") || return 1
    job="$SESSIONS_ROOT/studio/.cs/local/jobs/paint"
    mkdir -p "$TEST_TMPDIR/pm" "$HOME/.claude" "$member/.cs/local/job/requests" "$member/art" "$claim" "$job" || return 1
    _stub_uname "$TEST_TMPDIR" "${1:-Darwin}" || return 1
    if [ "${1:-Darwin}" = Darwin ]; then
        printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/pm/sandbox-exec" || return 1
        chmod +x "$TEST_TMPDIR/pm/sandbox-exec" || return 1
    fi
    export PATH="$TEST_TMPDIR/pm:$PATH"
    ln -s "$member" "$SESSIONS_ROOT/game" || return 1
    git init -q "$top" || return 1
    printf 'game/art/\0' > "$TEST_TMPDIR/writes" || return 1
    _claim_descriptor "$top" studio paint game aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$TEST_TMPDIR/writes" > "$claim/claim" || return 1
    printf "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n" > "$claim/.generation"
}

test_fence_platform() (
    _fixture Linux || return 1
    local out rc=0 before
    cs_checkout_claims() { echo fixture; }
    _launch_fenced_seed() { _CS_FENCED_REF=1-2/fenced/studio@paint; _CS_FENCED_OPEN=studio/paint; }
    before=$(find "$TEST_TMPDIR" -print | sort) || return 1
    out=$(_launch_checkout_gate game "$member" "" first token 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse before take" || return 1
    assert_eq "game: fenced jobs require working sandbox-exec on macOS (platform Linux)" "$out" "platform" || return 1
    assert_eq "$before" "$(find "$TEST_TMPDIR" -print | sort)" "no writes" || return 1
)

run_test test_fence_platform

test_fence_policy() (
    _fixture || return 1
    local out rc=0
    mkdir "$member/.cs/claude-config" || return 1
    out=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq "game: cannot verify ownership of .cs/claude-config" "$out" "config" || return 1
    rmdir "$member/.cs/claude-config" || return 1
    echo '{"sandbox":{"excludedCommands":[]}}' > "$HOME/.claude/settings.json"
    assert_eq "game: sandbox.excludedCommands in $HOME/.claude/settings.json" "$(_fence_refusal game "$member" "$ref")" "excluded commands" || return 1
    echo '{}' > "$HOME/.claude/settings.json"
    rc=0
    out=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "clean policy $out" || return 1
    mkdir "$member/.git" || return 1
    assert_eq "game: intervening .git at $member" "$(_fence_refusal game "$member" "$ref")" "nested root" || return 1
)

run_test test_fence_policy

test_fence_drain() (
    _fixture || return 1
    local mode requests="$member/.cs/local/job/requests" guard="$SCRIPT_DIR/../hooks/fence-guard.sh"
    source "$SCRIPT_DIR/../lib/01-manifests.sh" || return 1
    assert_eq fence-guard.sh "$(printf '%s\n' "${CS_HOOK_LIBS[@]}" | grep '^fence-guard.sh$')" "deploy guard" || return 1
    printf '#!/bin/sh\necho "$*" >> "$HOME/drained"\n' > "$TEST_TMPDIR/pm/cs"
    chmod +x "$TEST_TMPDIR/pm/cs" || return 1
    : > "$requests/.stage"
    for mode in post stop; do
        "$BASH" "$guard" "$mode" game "$requests" "$claim/claim" <<< '{}' || return 1
        assert_not_exists "$HOME/drained" "no idle drain" || return 1
        : > "$requests/one"
        "$BASH" "$guard" "$mode" game "$requests" "$claim/claim" <<< '{}' || return 1
        assert_eq "-commit-requests game" "$(cat "$HOME/drained")" "trusted session" || return 1
        rm "$requests/one" "$HOME/drained" || return 1
    done
)

run_test test_fence_drain
report_results
