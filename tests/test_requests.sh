#!/usr/bin/env bash
# ABOUTME: Request transport and protected receipt tests.
# ABOUTME: Each fixture isolates the worker slot from runner state.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

setup() {
    TEST_TMPDIR=$(make_temp_dir requests)
    TEST_TMPDIR=$(cd -P -- "$TEST_TMPDIR" && pwd -P)
    slot="$TEST_TMPDIR/requests"
    journal="$TEST_TMPDIR/journal"
    top="$TEST_TMPDIR/tree"
    mkdir "$slot" "$journal" "$top"
    printf 'content' > "$top/item"
    if [ -f "$SCRIPT_DIR/../lib/54-requests.sh" ]; then
        source "$SCRIPT_DIR/../lib/54-requests.sh"
    fi
}

teardown() { rm -rf -- "$TEST_TMPDIR"; }

_submit_example() {
    printf 'item\0' | _request_submit "$slot" "$top" launch gen 1 commit --job studio/game -m $'one\ntwo\n' --include-dirty item --accept-shared
}

test_request_slot() (
    local out rc=0
    out=$(_submit_example) || rc=$?
    assert_eq queued "$out" "complete submission" || return 1
    assert_eq 0 "$rc" "submission exit" || return 1
    jq -e '.version==1 and .sequence==1 and .generation=="gen" and .launch=="launch"
        and .action=="commit" and .paths==["item"] and .message=="one\ntwo\n"
        and .dirty==["item"] and .shared and (.head|not) and .leave==[]
        and (.digest|length)==64' "$slot/launch.1" >/dev/null || return 1
    if _submit_example; then return 1; fi
    if printf item | _request_submit "$slot" "$top" launch gen 2 commit --job studio/game -m m; then return 1; fi
    assert_not_exists "$slot/launch.2" "truncated input" || return 1
)

run_test test_request_slot

_accept_example() {
    _request_accept "$slot" "$top" launch gen 1 "$journal" studio/game
}

test_request_accept() (
    local out rc=0
    _submit_example >/dev/null || return 1
    out=$(_accept_example) || rc=$?
    assert_eq launch.1 "$out" "accepted operation" || return 1
    assert_eq 0 "$rc" "accept exit" || return 1
    assert_eq launch.1 "$(_accept_example)" "identical duplicate" || return 1
    cp "$slot/launch.1" "$TEST_TMPDIR/original" || return 1
    sed 's/one/other/' "$TEST_TMPDIR/original" > "$slot/launch.1"
    if _accept_example; then return 1; fi
    cmp "$TEST_TMPDIR/original" "$journal/launch.1/request" || return 1
    printf '{' > "$slot/launch.1"
    if _accept_example; then return 1; fi
    unlink "$slot/launch.1" || return 1
    ln -s "$TEST_TMPDIR/original" "$slot/launch.1" || return 1
    if _accept_example; then return 1; fi
    cmp "$TEST_TMPDIR/original" "$journal/launch.1/request" || return 1
    if _request_accept "$slot" "$top" launch stale 1 "$journal" studio/game; then return 1; fi
)

run_test test_request_accept

test_request_journal() (
    local op="$journal/launch.1" out rc=0
    _submit_example >/dev/null && _accept_example >/dev/null || return 1
    out=$(_request_sequence "$journal" launch) || rc=$?
    assert_eq 1 "$out" "initial protected sequence" || return 1
    assert_eq 0 "$rc" "sequence read" || return 1
    _request_begin "$op" abc123 || return 1
    if _request_begin "$op" other; then return 1; fi
    if _request_ack "$journal" launch 1; then return 1; fi
    _request_review "$op" abcdef peer peer.4 || return 1
    out=$(_request_status "$journal" launch 1) || return 1
    jq -e '.operation=="launch.1" and .state=="reviewed-uncertain" and .head=="abcdef"
        and .reviewer=="peer" and .reviewOperation=="peer.4"
        and (has("exit") or has("commit") | not)' <<< "$out" >/dev/null || return 1
    assert_eq 1 "$(_request_sequence "$journal" launch)" "delivery retains sequence" || return 1
    if _request_ack "$journal" peer 1; then return 1; fi
    if _request_finish "$op" 0 abcdef abcdef ok; then return 1; fi
    _request_ack "$journal" launch 1 || return 1
    assert_eq 2 "$(_request_sequence "$journal" launch)" "explicit acknowledgement" || return 1
    assert_eq "$out" "$(_request_status "$journal" launch 1)" "retained receipt" || return 1
    mkdir "$journal/launch.2" || return 1
    _request_finish "$journal/launch.2" 1 - abcdef refused || return 1
    assert_eq refused "$(_request_status "$journal" launch 2 | jq -r .diagnostic)" "stored refusal" || return 1
)

run_test test_request_journal

test_request_cli() (
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] || return 0
    export HOME="$TEST_TMPDIR/home" CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    export CLAUDE_SESSION_NAME=game CLAUDE_SESSION_DIR="$top" CS_FENCE_TOP="$top"
    export CS_FENCE_GENERATION=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    local key dir out rc=0
    key=$(perl -e 'my @s=stat shift or die; print "$s[0]-$s[1]"' "$top") || return 1
    dir="$CS_SESSIONS_ROOT/.checkouts/$key/fenced/studio@game"
    export CS_FENCE_CLAIM="$dir/claim"
    slot="$top/.cs/local/job/requests"
    mkdir -p "$HOME" "$dir" "$slot" || return 1
    printf 'path: %s\nmember: game\ngeneration: %s\n' "$top" "$CS_FENCE_GENERATION" > "$dir/claim"
    echo "$CS_FENCE_GENERATION" > "$dir/.generation"
    printf 'session: game\ngeneration: %s\nlaunch: launch\n' "$CS_FENCE_GENERATION" > "$dir/taken"
    printf '(version 1)(allow default)(deny file-write*)(allow file-write* (subpath "%s") (literal "/dev/null"))\n' "$slot" > "$TEST_TMPDIR/worker.sb"
    out=$(printf 'item\0' | /usr/bin/sandbox-exec -f "$TEST_TMPDIR/worker.sb" "$BASH" "$SCRIPT_DIR/../bin/cs" -commit-paths --job studio/game -m example) || rc=$?
    assert_eq queued "$out" "request-only CLI" || return 1
    assert_eq 0 "$rc" "sandbox submission" || return 1
    assert_file_exists "$slot/launch.1" "only published slot" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.checkouts/.operations" "no runner writes" || return 1
)

run_test test_request_cli
report_results
