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

strip_ansi() {
    sed $'s/\033\\[[0-9;]*m//g'
}

# Sessions as cs -list sees them: a directory under the root holding .cs/.
_make_sessions() {  # name...
    local n
    for n in "$@"; do
        mkdir -p "$CS_SESSIONS_ROOT/$n/.cs"
    done
}

# alp, alpha and alps are one edit from alpa, so the list holds them in
# name order and alpaca, which starts with alpa and is two edits away, falls
# past the cap of three; alpine (three edits) and beta are not close.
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

# An empty line is yes: Enter creates the session and launches.
test_an_empty_line_creates_the_session() {
    local stub out rc=0
    stub=$(_claude_stub)
    _make_sessions alpha
    out=$(printf '\n' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" alpa 2>&1) || rc=$?
    assert_eq "0" "$rc" "the launch succeeds" || { echo "$out"; return 1; }
    assert_dir "$CS_SESSIONS_ROOT/alpa/.cs" "the session is created" || return 1
    assert_output_contains "$out" "CLAUDE_RAN" "claude starts" || return 1
    assert_output_not_contains "$out" "was not created" "nothing says it was declined" || return 1
}

# Input that ends with no answer at all creates nothing.
test_input_ending_with_no_answer_creates_nothing() {
    local stub out rc=0
    stub=$(_claude_stub)
    out=$(printf '' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" alpa 2>&1) || rc=$?
    assert_eq "0" "$rc" "no answer is not an error" || { echo "$out"; return 1; }
    assert_eq "Session 'alpa' was not created." "$(printf '%s\n' "$out" | strip_ansi)" "one line saying nothing was created" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/alpa" "no session directory is created" || return 1
}

# What cs prints, ANSI stripped, when a person declines creating <name>.
_declined_output() {  # name
    local stub
    stub=$(_claude_stub)
    printf 'n\n' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" "$1" 2>&1 | strip_ansi
}

# A typed name under five characters is close to names one edit away, and
# one of five or more to names two edits away. A name that starts with the
# other counts only when the shorter of the two has three characters or more.
test_close_names_allow_one_edit_under_five_characters_and_two_from_five() {
    _make_sessions aplha dmeo xy qq ui abc zzz abcdef
    assert_eq "$(printf '%s\n' "No session named 'alpha'. Closest existing sessions:" '  aplha' "Session 'alpha' was not created.")" \
        "$(_declined_output alpha)" "five characters: aplha, two edits away, is close" || return 1
    assert_eq "Session 'demo' was not created." \
        "$(_declined_output demo)" "four characters: dmeo, two edits away, is not close" || return 1
    assert_eq "$(printf '%s\n' "No session named 'ab'. Closest existing sessions:" '  abc' "Session 'ab' was not created.")" \
        "$(_declined_output ab)" "two characters: only abc, one edit away; abcdef starts with ab, which is too short to count" || return 1
}

# Letter case is no edit, on either side: ALPHA is two edits from aplha, as
# alpha is, and the session ALPS is one edit from alpa, as alps is.
test_close_names_ignore_letter_case() {
    _make_sessions aplha
    assert_eq "$(printf '%s\n' "No session named 'ALPHA'. Closest existing sessions:" '  aplha' "Session 'ALPHA' was not created.")" \
        "$(_declined_output ALPHA)" "aplha is listed for ALPHA" || return 1
    _make_sessions ALPS
    assert_eq "$(printf '%s\n' "No session named 'alpa'. Closest existing sessions:" '  ALPS' "Session 'alpa' was not created.")" \
        "$(_declined_output alpa)" "ALPS is listed for alpa" || return 1
}

# A typed name that starts with an existing one is close however far apart
# the two are, when the existing one has three characters or more.
test_close_names_take_an_existing_name_the_typed_one_starts_with() {
    _make_sessions notes no
    assert_eq "$(printf '%s\n' "No session named 'notes-archive'. Closest existing sessions:" '  notes' "Session 'notes-archive' was not created.")" \
        "$(_declined_output notes-archive)" "notes is listed; no is too short to count" || return 1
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

# The picker asked its New Session question already: the name it hands cs
# is created without a second question, and the mark that says so never
# reaches claude.
test_a_name_the_picker_hands_over_is_created_without_asking_again() {
    local fake="$TEST_TMPDIR/fake-tui" stub="$TEST_TMPDIR/mark-claude" out rc=0
    mkdir -p "$fake"
    printf '#!/bin/sh\necho alpa\n' > "$fake/cs-tui"
    chmod +x "$fake/cs-tui"
    printf '#!/bin/sh\nif [ -n "${_CS_CREATE_CONFIRMED+x}" ]; then echo MARK_SET; else echo MARK_UNSET; fi\n' > "$stub"
    chmod +x "$stub"
    _make_sessions alpha
    out=$(printf 'n\n' | PATH="$fake:$PATH" CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" -tui 2>&1) || rc=$?
    assert_eq "0" "$rc" "the launch succeeds" || { echo "$out"; return 1; }
    assert_dir "$CS_SESSIONS_ROOT/alpa/.cs" "the picker's name is created" || return 1
    assert_output_not_contains "$out" "Closest existing sessions" "no names are listed" || return 1
    assert_output_not_contains "$out" "was not created" "the piped n answers nothing" || return 1
    assert_output_contains "$out" "MARK_UNSET" "claude starts without the mark" || return 1
}

# On a volume that ignores letter case, Alpha finds the session alpha, and
# cs opens it under the name it has on disk.
test_a_name_in_other_letter_case_opens_the_session_under_its_name_on_disk() {
    local stub="$TEST_TMPDIR/args-claude" out rc=0
    printf '#!/bin/sh\necho "ARGS $*"\n' > "$stub"
    chmod +x "$stub"
    create_test_session alpha > /dev/null
    if [ ! -d "$CS_SESSIONS_ROOT/ALPHA" ]; then
        SKIP_REASON="the sessions root tells letter case apart"
        return 77
    fi
    out=$(CLAUDE_CODE_BIN="$stub" "$CS_BIN" Alpha < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the launch succeeds" || { echo "$out"; return 1; }
    assert_eq "ARGS --name alpha" "$(printf '%s\n' "$out" | sed -n 's/^\(ARGS --name [^ ]*\).*/\1/p')" \
        "claude is named after the session on disk" || return 1
    assert_eq "alpha" "$(ls "$CS_SESSIONS_ROOT")" "no other session appears" || return 1
}

# -finish lands a feature in an existing session: on a missing one it is
# refused before any question, and nothing is created.
test_finish_on_a_missing_session_refuses_and_creates_nothing() {
    local stub out rc=0
    stub=$(_claude_stub)
    out=$(printf 'y\n' | CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" nobase -finish feat 2>&1) || rc=$?
    assert_eq "1" "$rc" "the launch is refused" || { echo "$out"; return 1; }
    assert_eq "Error: No session 'nobase' to finish feature 'feat' into. List sessions with: cs -list" \
        "$(printf '%s\n' "$out" | strip_ansi)" "the refusal names the session" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/nobase" "no session directory is created" || return 1
}

# An adopted session whose project is gone leaves a link to nowhere: cs
# names it and creates nothing in its place. The command it prints removes
# the link from a sessions root whose path holds a space.
test_a_dangling_adopted_link_is_named_and_nothing_is_created() {
    local stub out rc=0 root="$TEST_TMPDIR/my sessions"
    stub=$(_claude_stub)
    mkdir -p "$root"
    ln -s "$TEST_TMPDIR/gone-project" "$root/gonee"
    out=$(printf 'y\n' | CS_SESSIONS_ROOT="$root" CS_ASSUME_TTY=1 CLAUDE_CODE_BIN="$stub" "$CS_BIN" gonee 2>&1) || rc=$?
    assert_eq "1" "$rc" "the launch is refused" || { echo "$out"; return 1; }
    assert_eq "Error: Session 'gonee' links to $TEST_TMPDIR/gone-project, which does not exist. Restore the project there, or remove the link: rm '$TEST_TMPDIR/my sessions/gonee'" \
        "$(printf '%s\n' "$out" | strip_ansi)" "the refusal names the link and its target, and quotes the path to remove" || return 1
    assert_symlink "$root/gonee" "the link is left as it was" || return 1
    assert_not_exists "$TEST_TMPDIR/gone-project" "nothing is created at its target" || return 1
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
run_test test_an_empty_line_creates_the_session
run_test test_input_ending_with_no_answer_creates_nothing
run_test test_close_names_allow_one_edit_under_five_characters_and_two_from_five
run_test test_close_names_ignore_letter_case
run_test test_close_names_take_an_existing_name_the_typed_one_starts_with
run_test test_yes_creates_the_session_and_launches
run_test test_without_a_terminal_cs_creates_without_asking
run_test test_a_name_the_picker_hands_over_is_created_without_asking_again
run_test test_a_name_in_other_letter_case_opens_the_session_under_its_name_on_disk
run_test test_finish_on_a_missing_session_refuses_and_creates_nothing
run_test test_a_dangling_adopted_link_is_named_and_nothing_is_created

report_results
