#!/usr/bin/env bash
# ABOUTME: Tests for cs -checkouts, the read-only rows of claims, taker tokens, fenced operations and
# ABOUTME: requests, the cs -doctor section that prints them, and cs -rm's refusal of an unresolved operation.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"
FIXTURE="$SCRIPT_DIR/fixtures/checkout-status.sh"
US=$'\037'

setup() {
    TEST_TMPDIR="$(make_temp_dir test_checkout_status)"
    TEST_TMPDIR="$(cd "$TEST_TMPDIR" && pwd -P)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    # git looks for no repository above the test folder.
    export GIT_CEILING_DIRECTORIES="$TEST_TMPDIR"
    export CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/claude-projects"
    export CS_CLAUDE_DIR="$TEST_TMPDIR/claude"
    mkdir -p "$CS_TRANSCRIPTS_DIR" "$CS_CLAUDE_DIR"
    unset TMUX CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_SPAWN_TOKEN \
        CS_GROUP_LAUNCH CS_FENCE_CLAIM 2>/dev/null || true
}

teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CS_NO_UPDATE_CHECK CS_NO_ITERM2 CS_TRANSCRIPTS_DIR CS_CLAUDE_DIR \
        GIT_CEILING_DIRECTORIES 2>/dev/null || true
}

# Builds tests/fixtures/checkout-status.sh under the test's root and reads
# back what it made: the checkout key of game, art's operation store and
# key, the operation, the bound and the pending request ids, the group
# operation, both checkouts, game's claim folder and token.
_fixture() {
    local d
    root="$CS_SESSIONS_ROOT"
    bash "$FIXTURE" "$root" "$CS_BIN" || return 1
    gk="" store="" l2="" gid=""
    for d in "$root/.checkouts"/*/fenced/studio@paint; do
        [ -d "$d" ] || continue
        gk="${d#"$root/.checkouts/"}"
        gk="${gk%%/*}"
    done
    for d in "$root/.checkouts/.operations"/*; do
        [ -d "$d" ] && store="$d"
    done
    ak="${store##*/}"
    op=$(cat "$store/active") || return 1
    l1=$(cat "$store/$op/request-id") || return 1
    l1="${l1%.1}"
    for d in "$store/requests"/*; do
        [ "${d##*/}" = "$l1.1" ] || l2="${d##*/}"
    done
    for d in "$root/.groups/requests/studio"/*; do
        [ -d "$d" ] && gid="${d##*/}"
    done
    [ -n "$gk" ] && [ -n "$ak" ] && [ -n "$op" ] && [ -n "$l2" ] && [ -n "$gid" ] \
        || { echo "  FAIL: the fixture left gk=$gk ak=$ak op=$op l2=$l2 gid=$gid"; return 1; }
    art_top="$root/art"
    game_claim="$root/.checkouts/$gk/fenced/studio@paint"
    token="$root/.checkouts/.takers/game"
}

# One row as cs -checkouts --porcelain prints it: the fields joined by \037.
_row() {  # fields...
    local IFS="$US"
    printf '%s\n' "$*"
}

_incomplete_paint="fenced take of studio/paint is incomplete. Do not retry or re-send. If the attempt has stopped and the job is not taken, run cs -group job-close paint --as abandoned in studio. This closes the job. Create it again with cs -group job-new."

_row_fenced() { _row fenced studio paint game - "$game_claim" -; }
_row_incomplete() { _row incomplete studio paint game - "$token" "$_incomplete_paint"; }
_row_unresolved() {
    _row unresolved studio sound art "$op" "$store/$op" \
        "Fenced operation $op remains unresolved. Before the next take on art, review HEAD in $art_top and run cs -commit-paths --job studio/sound --accept-head."
}
_row_pending() {
    _row pending - - - "$l2" "$store/requests/$l2" \
        "the member's cs -request-resume runs it again; cs -request-status $l2 prints its receipt once one exists"
}
_row_group() {
    _row group-uncertain studio - - "$gid" "$root/.groups/requests/studio/$gid" \
        "uncertain operation $gid requires review; type: !cs -group reconcile $gid"
}

# The five rows of the fixture as it is built, in the reader's walk order:
# claims, taker tokens, operation stores, worker journals, group journals.
_fixture_rows() {
    _row_fenced
    _row_incomplete
    _row_unresolved
    _row_pending
    _row_group
}

# cs -checkouts --porcelain: stdout in OUT, stderr in ERR, the exit in RC.
_rows() {
    RC=0
    OUT=$("$CS_BIN" -checkouts --porcelain 2>"$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}

_load_claim_libs() {
    SESSIONS_ROOT="$CS_SESSIONS_ROOT"
    source "$SCRIPT_DIR/../lib/02-shared.sh" || return 1
    source "$SCRIPT_DIR/../lib/25-deps.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-groups.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-checkouts.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-requests.sh" || return 1
    error() { printf 'Error: %s\n' "$1" >&2; exit 1; }
    warn() { printf '%s\n' "$1" >&2; }
    cs_session_running() { return 1; }
}

# cs -group run inside the group session <group>, as its skill runs it.
_in_group() {  # group, args...
    local group="$1"
    shift
    CLAUDE_SESSION_NAME="$group" CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/$group" \
        CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/$group/.cs" "$CS_BIN" -group "$@"
}

# The fixture reaches the real deciding branches before any reader runs:
# the abandoned launch refuses a send, art's parked operation refuses its
# next take, and the operation names its checkout and job (U9-T1).
test_fixture_reaches_the_deciding_branches() (
    local root gk ak store op l1 l2 gid art_top game_claim token out rc=0
    _fixture || return 1
    _load_claim_libs || return 1
    out=$(_claim_check_incomplete game 2>&1) || rc=$?
    assert_eq 1 "$rc" "the abandoned launch refuses" || return 1
    assert_eq "Error: $_incomplete_paint" "$out" "the incomplete-take sentence" || return 1
    rc=0
    out=$(_claim_member_pending art) || rc=$?
    assert_eq 0 "$rc" "art's pending operation is readable" || return 1
    assert_eq "$root/.checkouts/.operations/$ak/$op" "$out" "art has a parked operation" || return 1
    rc=0
    out=$(_claim_operation_refusal "$store/$op" 2>&1) || rc=$?
    assert_eq 1 "$rc" "the operation refuses" || return 1
    assert_eq "Error: fenced operation $op is uncertain in checkout $art_top; review HEAD there before using cs -commit-paths --job studio/sound --accept-head" \
        "$out" "the operation names its checkout and job" || return 1
)

# One row per state, in walk order, the journal entry bound to the active
# operation folded into that operation's row (U9-T2).
test_rows_name_each_unsettled_state_once() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _fixture || return 1
    _rows
    assert_eq 0 "$RC" "the rows exit 0: $ERR" || return 1
    assert_eq "" "$ERR" "nothing on stderr" || return 1
    assert_eq "$(_fixture_rows)" "$OUT" "five rows, no unsettled row for $l1.1" || return 1
)

# Every path under the root and every file's bytes, so a reader that makes,
# changes or removes anything shows.
_tree() {  # root
    ( cd -- "$1" && find . -print | env LC_ALL=C sort | while IFS= read -r f; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then
            printf '%s %s\n' "$f" "$(cksum < "$f")"
        else
            printf '%s\n' "$f"
        fi
    done )
}

# The reader writes nothing: the tree is the same before and after (U9-T3).
test_rows_change_nothing_under_the_root() (
    local root gk ak store op l1 l2 gid art_top game_claim token before
    _fixture || return 1
    before=$(_tree "$root")
    _rows
    assert_eq 0 "$RC" "the rows exit 0: $ERR" || return 1
    assert_eq 5 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "five rows" || return 1
    assert_eq "$before" "$(_tree "$root")" "the tree under the root is byte for byte as it was" || return 1
)

# The sentences the reader keeps copies of match the functions that print
# them when a close or a group request refuses (U9-T4).
test_copied_sentences_match_the_refusals() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _fixture || return 1
    _rows
    assert_eq 0 "$RC" "the rows exit 0: $ERR" || return 1
    _load_claim_libs || return 1
    assert_eq "$(_JOB_MEMBER=art _job_close_pending "$store/$op" studio sound "$TEST_TMPDIR" 2>&1)" \
        "$(printf '%s\n' "$OUT" | sed -n 3p | cut -d "$US" -f 7)" "the unresolved row's next is the close's sentence" || return 1
    assert_eq "$(_group_uncertain "$gid" 2>&1)" \
        "$(printf '%s\n' "$OUT" | sed -n 5p | cut -d "$US" -f 7)" "the group row's next is the runner's sentence" || return 1
)

# An active pointer cs cannot read is a broken row for its store; the walk
# goes on, and the entry that pointer may bind prints no row of its own
# (U9-T5).
test_unreadable_active_is_a_broken_row() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _fixture || return 1
    printf 'zz\n' > "$store/active"
    _rows
    assert_eq 0 "$RC" "the rows exit 0: $ERR" || return 1
    assert_eq "$(_row_fenced; _row_incomplete
        _row broken - - - - "$store" "cs cannot read this record; inspect it by hand"
        _row_pending; _row_group)" "$OUT" "the store is broken, every other row stays" || return 1
)

# cs -rm refuses, --force or not, a member an unresolved operation names and
# the group whose job it was, before --force abandons anything (U9-T6).
test_removal_refuses_what_an_unresolved_operation_names() (
    local root gk ak store op l1 l2 gid art_top game_claim token out rc=0 force refusal
    _fixture || return 1
    out=$("$CS_BIN" -rm game --force 2>&1 < /dev/null) || rc=$?
    assert_eq 1 "$rc" "game is refused" || return 1
    assert_eq "Error: cs -rm: job studio/paint holds game's checkout (claim $game_claim); close it with /job close paint in studio, then remove game" \
        "$out" "the live claim refuses first" || return 1
    refusal="Error: cs -rm: fenced operation $op of job studio/sound remains unresolved in $art_top; review HEAD there and run cs -commit-paths --job studio/sound --accept-head, then remove"
    rc=0
    out=$("$CS_BIN" -rm art --force 2>&1 < /dev/null) || rc=$?
    assert_eq 1 "$rc" "art is refused" || return 1
    assert_eq "$refusal art" "$out" "the member the operation names" || return 1
    assert_dir "$art_top/.git" "art's checkout stays" || return 1
    for force in "" --force; do
        rc=0
        out=$("$CS_BIN" -rm studio $force 2>&1 < /dev/null) || rc=$?
        assert_eq 1 "$rc" "studio is refused ($force)" || return 1
        assert_eq "$refusal studio" "$out" "the group whose job the operation is ($force)" || return 1
    done
    assert_not_exists "$root/studio/.cs/local/jobs/paint/outcome" "--force abandoned no job" || return 1
    rm -- "$store/$op/unresolved"
    _load_claim_libs || return 1
    source "$SCRIPT_DIR/../lib/54-checkout-status.sh" || return 1
    rc=0
    out=$(_refuse_unresolved_operation art 2>&1) || rc=$?
    assert_eq 0 "$rc" "an operation no longer unresolved refuses nothing" || return 1
    assert_eq "" "$out" "and says nothing" || return 1
)

# cs -doctor prints a Checkouts section, outside any session: a live claim
# as INFO, every other row as a WARN with its next action (U9-T7).
test_doctor_lists_each_row_with_its_next_action() (
    local root gk ak store op l1 l2 gid art_top game_claim token out
    _fixture || return 1
    out=$(NO_COLOR=1 "$CS_BIN" -doctor 2>&1) || true
    assert_eq "  Checkouts: job claims, and the operations and requests cs has not settled
  [INFO] fenced studio/paint (game)
  [WARN] incomplete studio/paint (game): $_incomplete_paint
  [WARN] unresolved studio/sound (art) $op: Fenced operation $op remains unresolved. Before the next take on art, review HEAD in $art_top and run cs -commit-paths --job studio/sound --accept-head.
  [WARN] pending $l2: the member's cs -request-resume runs it again; cs -request-status $l2 prints its receipt once one exists
  [WARN] group-uncertain studio $gid: uncertain operation $gid requires review; type: !cs -group reconcile $gid" \
        "$(printf '%s\n' "$out" | awk '/^  Checkouts: / { on = 1 } on && /^$/ { exit } on')" "the section" || return 1
)

# The coordinator's Bash, which the sandbox gate refuses every writing verb,
# reads the same rows (U9-T8).
test_rows_print_in_the_coordinator_sandbox() (
    local root gk ak store op l1 l2 gid art_top game_claim token out rc=0
    local launch=0123456789abcdef0123456789abcdef launch_dir
    _fixture || return 1
    launch_dir="$root/.groups/launch/studio"
    mkdir -p "$launch_dir" || return 1
    printf '%s\n' "$launch" > "$launch_dir/launch"
    chmod 555 "$launch_dir"
    trap 'chmod 755 "$launch_dir"' EXIT
    out=$(CS_GROUP_LAUNCH=$launch CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$root/studio" \
        CLAUDE_SESSION_META_DIR="$root/studio/.cs" "$CS_BIN" -doctor 2>&1) || rc=$?
    assert_eq 1 "$rc" "the gate is on" || return 1
    assert_eq "cs -doctor writes outside studio's sandbox; run it from a terminal" "$out" "a writing verb is refused" || return 1
    rc=0
    out=$(CS_GROUP_LAUNCH=$launch CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$root/studio" \
        CLAUDE_SESSION_META_DIR="$root/studio/.cs" "$CS_BIN" -checkouts --porcelain 2>&1) || rc=$?
    assert_eq 0 "$rc" "the rows exit 0: $out" || return 1
    assert_eq "$(_fixture_rows)" "$out" "the same rows as from a terminal" || return 1
)

# The command a row names settles it: closing the abandoned job removes its
# claim and incomplete rows, the reconcile its group row (U9-T9).
test_the_next_action_settles_its_row() (
    local root gk ak store op l1 l2 gid art_top game_claim token out
    _fixture || return 1
    out=$(_in_group studio job-close paint --as abandoned 2>&1) || { echo "  FAIL: close: $out"; return 1; }
    _rows
    assert_eq "$(_row_unresolved; _row_pending; _row_group)" "$OUT" "the close settles paint's rows" || return 1
    out=$(_in_group studio reconcile "$gid" 2>&1) || { echo "  FAIL: reconcile: $out"; return 1; }
    _rows
    assert_eq "$(_row_unresolved; _row_pending)" "$OUT" "the reconcile settles the group row" || return 1
)

# Each other kind, from one change to the fixture (U9-T10). <change> runs
# with the claim libraries sourced and the fixture's names set; the test
# then asserts the row it makes, the rows it takes away, and the count.
_kind_case() {  # change
    _fixture || return 1
    ( _load_claim_libs && "$1" ) || { echo "  FAIL: the change $1 did not apply"; return 1; }
    _rows
    assert_eq 0 "$RC" "the rows exit 0: $ERR" || return 1
    assert_eq "" "$ERR" "nothing on stderr" || return 1
}

# True when <row> is exactly one line of the last rows.
_has_row() {  # row
    [ "$(printf '%s\n' "$OUT" | grep -cFx -- "$1")" = 1 ]
}

_assert_row() {  # row, what
    _has_row "$1" || { printf '  FAIL: %s\n    expected the row: %s\n    in:\n%s\n' "$2" "$1" "$OUT"; return 1; }
}

_assert_no_row() {  # row, what
    ! _has_row "$1" || { printf '  FAIL: %s\n    unexpected row: %s\n' "$2" "$1"; return 1; }
}

_assert_count() {  # rows
    assert_eq "$1" "$(printf '%s\n' "$OUT" | grep -c .)" "$1 rows" || return 1
}

_add_mix_job() {  # member
    mkdir -p "$root/studio/.cs/local/jobs/mix" || return 1
    _job_text "$1" write no 2026-12-19T10:00:00Z yes "" "" mix/ > "$root/studio/.cs/local/jobs/mix/job"
}

_change_claim() {
    _add_mix_job art || return 1
    _claim_publish "$ak" "$art_top" studio mix art
}
test_kind_claim() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_claim || return 1
    _assert_row "$(_row claim studio mix art - "$root/.checkouts/$ak" -)" "an exclusive claim" || return 1
    _assert_count 6 || return 1
)

_change_unreleased() {
    printf 'outcome: abandoned\n' > "$root/studio/.cs/local/jobs/paint/outcome"
}
test_kind_unreleased() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_unreleased || return 1
    _assert_row "$(_row unreleased studio paint game - "$game_claim" "Job studio/paint is closed. Run cs -group job-close paint again in studio to release its claim.")" \
        "a closed job's claim" || return 1
    _assert_no_row "$(_row_incomplete)" "a closed job's take is no incomplete one" || return 1
    _assert_count 4 || return 1
)

_change_stale() {
    rm -r -- "$root/studio/.cs/local/jobs/paint"
}
test_kind_stale() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_stale || return 1
    _assert_row "$(_row stale studio paint - - "$game_claim" "after confirming all writers stopped, remove the stale claim and token with: rm -r $game_claim && rm -- $token")" \
        "a claim whose job folder is gone" || return 1
    _assert_no_row "$(_row_incomplete)" "the stale row carries the token" || return 1
    _assert_count 4 || return 1
)

_change_broken_token() {
    printf '%s\037%s\037%s\n' "$gk/fenced/studio@paint" "$(_claim_generation "$game_claim")" x > "$token"
}
test_kind_broken_token() (
    local root gk ak store op l1 l2 gid art_top game_claim token rc=0
    _kind_case _change_broken_token || return 1
    ( _load_claim_libs && _claim_token_read "$token" ) || rc=$?
    assert_eq 2 "$rc" "the token is recognizable and holds no identity" || return 1
    _assert_row "$(_row broken - - - - "$token" "Cannot read a valid taker token at $token. Only after confirming all writers stopped and the token is invalid, remove it with: rm -- $token")" \
        "a token cs cannot read" || return 1
    _assert_no_row "$(_row_incomplete)" "a broken token is no incomplete take" || return 1
    _assert_count 5 || return 1
)

_change_uncertain() {
    rm -- "$store/$op/unresolved"
}
test_kind_uncertain() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_uncertain || return 1
    _assert_row "$(_row uncertain studio sound art "$op" "$store/$op" "fenced operation $op is uncertain in checkout $art_top; review HEAD there before using cs -commit-paths --job studio/sound --accept-head")" \
        "an operation with no completion" || return 1
    _assert_count 5 || return 1
)

_change_completing() {
    rm -- "$store/$op/unresolved" && : > "$store/$op/completion"
}
test_kind_completing() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_completing || return 1
    _assert_row "$(_row completing studio sound art "$op" "$store/$op" -)" "an operation the next take replays" || return 1
    _assert_count 5 || return 1
)

_change_recovering() {
    printf '%s.1\n' "$l1" > "$store/recovering"
}
test_kind_recovering() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_recovering || return 1
    _assert_row "$(_row recovering - - - "$l1.1" "$store/recovering" "interrupted recovery in checkout $ak requires review")" \
        "an interrupted recovery" || return 1
    _assert_row "$(_row_unresolved)" "the operation still has its row" || return 1
    _assert_count 6 || return 1
)

_change_unsettled() {
    printf '%s\n' 00000000000000000000000000000000 > "$store/requests/$l1.1/intent"
}
test_kind_unsettled() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_unsettled || return 1
    _assert_row "$(_row unsettled - - - "$l1.1" "$store/requests/$l1.1" "uncertain operation $l1.1 requires review")" \
        "an entry bound to no active operation" || return 1
    _assert_count 6 || return 1
)

# A journal entry names the job, member and group of the live fenced claim
# whose take its launch is.
_change_taken_launch() {
    local dir="$root/.checkouts/$ak/fenced/studio@mix"
    _add_mix_job art || return 1
    printf 'mix/\0' > "$TEST_TMPDIR/mix.grant"
    ( _claim_publish "$ak" "$art_top" studio mix art --fenced "$TEST_TMPDIR/mix.grant" ) || return 1
    printf 'route: spawn\nsession: art\nat: 2026-12-19T10:00:00Z\ngeneration: %s\nlaunch: %s\nworker: disabled\n' \
        "$(_claim_generation "$dir")" "${l2%.1}" > "$dir/taken"
}
test_kind_pending_of_a_live_take() (
    local root gk ak store op l1 l2 gid art_top game_claim token
    _kind_case _change_taken_launch || return 1
    _assert_row "$(_row fenced studio mix art - "$root/.checkouts/$ak/fenced/studio@mix" -)" "the take's claim" || return 1
    _assert_row "$(_row pending studio mix art "$l2" "$store/requests/$l2" \
        "the member's cs -request-resume runs it again; cs -request-status $l2 prints its receipt once one exists")" \
        "the pending entry names the take" || return 1
    _assert_count 6 || return 1
)

# Without --porcelain the rows print as lines for people, as cs -doctor
# shows them; any other argument is refused.
test_lines_for_people_and_the_usage() (
    local root gk ak store op l1 l2 gid art_top game_claim token out rc=0
    _fixture || return 1
    out=$("$CS_BIN" -checkouts 2>&1) || rc=$?
    assert_eq 0 "$rc" "the lines exit 0" || return 1
    assert_eq "fenced studio/paint (game)
incomplete studio/paint (game): $_incomplete_paint
unresolved studio/sound (art) $op: Fenced operation $op remains unresolved. Before the next take on art, review HEAD in $art_top and run cs -commit-paths --job studio/sound --accept-head.
pending $l2: the member's cs -request-resume runs it again; cs -request-status $l2 prints its receipt once one exists
group-uncertain studio $gid: uncertain operation $gid requires review; type: !cs -group reconcile $gid" "$out" "one line per row" || return 1
    rc=0
    out=$("$CS_BIN" -checkouts --json 2>&1) || rc=$?
    assert_eq 1 "$rc" "another argument is refused" || return 1
    assert_eq "Usage: cs -checkouts [--porcelain]" "$out" "the usage" || return 1
)

# No claims root and no group journals: no rows, exit 0.
test_no_records_print_no_rows() {
    _rows
    assert_eq 0 "$RC" "the rows exit 0: $ERR" || return 1
    assert_eq "" "$OUT$ERR" "nothing printed" || return 1
}

run_test test_fixture_reaches_the_deciding_branches
run_test test_rows_name_each_unsettled_state_once
run_test test_rows_change_nothing_under_the_root
run_test test_copied_sentences_match_the_refusals
run_test test_unreadable_active_is_a_broken_row
run_test test_removal_refuses_what_an_unresolved_operation_names
run_test test_doctor_lists_each_row_with_its_next_action
run_test test_rows_print_in_the_coordinator_sandbox
run_test test_the_next_action_settles_its_row
run_test test_kind_claim
run_test test_kind_unreleased
run_test test_kind_stale
run_test test_kind_broken_token
run_test test_kind_uncertain
run_test test_kind_completing
run_test test_kind_recovering
run_test test_kind_unsettled
run_test test_kind_pending_of_a_live_take
run_test test_lines_for_people_and_the_usage
run_test test_no_records_print_no_rows

report_results
