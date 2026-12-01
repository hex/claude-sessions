#!/usr/bin/env bash
# ABOUTME: Tests for cs -archive/-unarchive: the tracked .cs/archived marker,
# ABOUTME: idempotency, the live-lock guard, and listing/search/launch effects

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"


# A minimal session dir with the frontmatter README the tag filter reads.
_archive_session() {  # name, tags_line ("" = default empty tags)
    local dir="$CS_SESSIONS_ROOT/$1"
    mkdir -p "$dir/.cs/local"
    touch "$dir/.cs/local/session.log"
    {
        echo "---"
        echo "status: active"
        echo "${2:-tags: []}"
        echo "---"
        echo ""
        echo "## Objective"
        echo "archive test session $1"
    } > "$dir/.cs/README.md"
}

# "$SESSIONS_ROOT/$name" is the whole path construction, so a name carrying a
# path separator writes the marker wherever it points. -rm guards this; the
# archive verbs did not, and the marker is created AND removed by these paths.
test_archive_refuses_a_traversing_name() {
    local outside="$CS_SESSIONS_ROOT/../outside-session"
    mkdir -p "$outside/.cs"

    local out status
    out=$("$CS_BIN" -archive "../outside-session" 2>&1)
    status=$?

    if [ "$status" -eq 0 ]; then
        echo "  FAIL: a traversing name must be refused"
        rm -rf "$outside"
        return 1
    fi
    if [ -f "$outside/.cs/archived" ]; then
        echo "  FAIL: wrote a marker outside the sessions root"
        rm -rf "$outside"
        return 1
    fi
    rm -rf "$outside"
}

# The worktree form must still work: it is a real session name, and the
# canonical validate_session_name rejects @, so a guard borrowed wholesale from
# there would refuse every worktree session.
test_archive_accepts_a_worktree_name() {
    _archive_session "wtbase@feat"
    "$CS_BIN" -archive "wtbase@feat" >/dev/null 2>&1 || {
        echo "  FAIL: a worktree session name must still archive"
        return 1
    }
    [ -f "$CS_SESSIONS_ROOT/wtbase@feat/.cs/archived" ] || {
        echo "  FAIL: no marker written for the worktree session"
        return 1
    }
}

test_archive_subcommand_exists() {
    local output
    output=$("$CS_BIN" -archive 2>&1) || true
    assert_output_not_contains "$output" "Unknown command" "cs -archive should be a recognized verb" || return 1
    output=$("$CS_BIN" -unarchive 2>&1) || true
    assert_output_not_contains "$output" "Unknown command" "cs -unarchive should be a recognized verb" || return 1
}

test_archive_roundtrip_and_marker_content() {
    _archive_session "rt"
    "$CS_BIN" -archive rt >/dev/null 2>&1 || { echo "  FAIL: archive exited non-zero"; return 1; }
    [ -f "$CS_SESSIONS_ROOT/rt/.cs/archived" ] || { echo "  FAIL: marker not created"; return 1; }
    assert_file_contains "$CS_SESSIONS_ROOT/rt/.cs/archived" "archived: " "marker carries the advisory prefix" || return 1
    assert_file_contains "$CS_SESSIONS_ROOT/rt/.cs/archived" " by " "marker names an actor" || return 1
    "$CS_BIN" -unarchive rt >/dev/null 2>&1 || { echo "  FAIL: unarchive exited non-zero"; return 1; }
    [ ! -f "$CS_SESSIONS_ROOT/rt/.cs/archived" ] || { echo "  FAIL: marker not removed"; return 1; }
}

test_archive_is_idempotent() {
    _archive_session "idem"
    "$CS_BIN" -archive idem >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -archive idem 2>&1) || { echo "  FAIL: re-archive must exit 0"; return 1; }
    assert_output_contains "$output" "Already archived" "re-archive says so" || return 1
    "$CS_BIN" -unarchive idem >/dev/null 2>&1 || return 1
    output=$("$CS_BIN" -unarchive idem 2>&1) || { echo "  FAIL: re-unarchive must exit 0"; return 1; }
    assert_output_contains "$output" "Not archived" "re-unarchive says so" || return 1
}

test_archive_unknown_session_errors() {
    local output
    if output=$("$CS_BIN" -archive no-such-session 2>&1); then
        echo "  FAIL: unknown session should error"
        return 1
    fi
    assert_output_contains "$output" "No such session" "error names the problem" || return 1
    if output=$("$CS_BIN" -unarchive no-such-session 2>&1); then
        echo "  FAIL: unknown session should error"
        return 1
    fi
}

test_archive_no_name_errors_with_usage() {
    local output
    if output=$("$CS_BIN" -archive 2>&1); then
        echo "  FAIL: bare -archive should error"
        return 1
    fi
    assert_output_contains "$output" "Usage" "bare form shows usage" || return 1
}

# The live refusal names the pid live_lock_pid reads: whitespace and leading
# zeros around a running pid are not part of it.
test_archive_live_refusal_names_the_pid_the_lock_rule_reads() {
    _archive_session "livesess"
    printf '  00%s\n\n' "$$" > "$CS_SESSIONS_ROOT/livesess/.cs/session.lock"
    local out rc=0
    out=$("$CS_BIN" -archive livesess 2>&1) || rc=$?
    assert_eq "1" "$rc" "the archive exits 1" || return 1
    assert_eq "Error: Session 'livesess' is live (pid $$); use --force to archive anyway" "$out" \
        "the refusal names the pid alone" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/livesess/.cs/archived" "no marker written" || return 1
}

test_archive_refuses_live_session_without_force() {
    _archive_session "livesess"
    sleep 300 &
    local live_pid=$!
    echo "$live_pid" > "$CS_SESSIONS_ROOT/livesess/.cs/session.lock"

    local output rc=0
    output=$("$CS_BIN" -archive livesess 2>&1) || rc=$?
    if [ "$rc" -eq 0 ]; then
        kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
        echo "  FAIL: live session must refuse archive without --force"
        return 1
    fi
    assert_output_contains "$output" "--force" "refusal names the override" || {
        kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null; return 1; }
    [ ! -f "$CS_SESSIONS_ROOT/livesess/.cs/archived" ] || {
        kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
        echo "  FAIL: refused archive must not write the marker"; return 1; }

    "$CS_BIN" -archive livesess --force >/dev/null 2>&1
    rc=$?
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    [ "$rc" -eq 0 ] || { echo "  FAIL: --force should archive a live session"; return 1; }
    [ -f "$CS_SESSIONS_ROOT/livesess/.cs/archived" ] || { echo "  FAIL: --force marker missing"; return 1; }
}

test_list_hides_archived_and_prints_trailer() {
    _archive_session "visible-a"
    _archive_session "hidden-a"
    "$CS_BIN" -archive hidden-a >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -list 2>&1) || true
    assert_output_contains "$output" "visible-a" "plain session listed" || return 1
    assert_output_not_contains "$output" "hidden-a" "archived session hidden" || return 1
    assert_output_contains "$output" "1 archived (cs -list --archived)" "trailer counts the hidden" || return 1
}

test_list_archived_shows_only_archived() {
    _archive_session "plain-b"
    _archive_session "arch-b"
    "$CS_BIN" -archive arch-b >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -list --archived 2>&1) || true
    assert_output_contains "$output" "arch-b" "archived session listed" || return 1
    assert_output_not_contains "$output" "plain-b" "plain session excluded" || return 1
    # No trailer in the --archived view — nothing is hidden by the archive rule.
    assert_output_not_contains "$output" "cs -list --archived)" "no trailer when showing archived" || return 1
}

test_list_archived_composes_with_tag() {
    _archive_session "arch-tagged" "tags: [api]"
    _archive_session "arch-untagged" "tags: []"
    "$CS_BIN" -archive arch-tagged >/dev/null 2>&1 || return 1
    "$CS_BIN" -archive arch-untagged >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -list --archived --tag api 2>&1) || true
    assert_output_contains "$output" "arch-tagged" "archived+tagged listed" || return 1
    assert_output_not_contains "$output" "arch-untagged" "archived without the tag excluded" || return 1
}

test_list_trailer_prints_even_when_all_sessions_archived() {
    _archive_session "only-one"
    "$CS_BIN" -archive only-one >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -list 2>&1) || true
    assert_output_contains "$output" "No sessions found" "empty default view says so" || return 1
    assert_output_contains "$output" "1 archived (cs -list --archived)" "trailer still points at the archive" || return 1
}

test_search_skips_archived_by_default() {
    _archive_session "srch-plain"
    _archive_session "srch-arch"
    echo "needle-xyzzy in plain" >> "$CS_SESSIONS_ROOT/srch-plain/.cs/README.md"
    echo "needle-xyzzy in archived" >> "$CS_SESSIONS_ROOT/srch-arch/.cs/README.md"
    "$CS_BIN" -archive srch-arch >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -search "needle-xyzzy" 2>&1) || true
    assert_output_contains "$output" "srch-plain" "plain session searched" || return 1
    assert_output_not_contains "$output" "srch-arch" "archived session skipped" || return 1
    output=$("$CS_BIN" -search "needle-xyzzy" --include-archived 2>&1) || true
    assert_output_contains "$output" "srch-plain" "plain still found with flag" || return 1
    assert_output_contains "$output" "srch-arch" "archived found with flag" || return 1
}

test_search_empty_query_still_errors() {
    local output
    if output=$("$CS_BIN" -search --include-archived 2>&1); then
        echo "  FAIL: flag without a query should error"
        return 1
    fi
    assert_output_contains "$output" "Usage" "usage error preserved" || return 1
}

run_test test_archive_subcommand_exists
run_test test_archive_roundtrip_and_marker_content
run_test test_archive_is_idempotent
run_test test_archive_unknown_session_errors
run_test test_archive_no_name_errors_with_usage
run_test test_archive_refuses_live_session_without_force
run_test test_archive_live_refusal_names_the_pid_the_lock_rule_reads
run_test test_list_hides_archived_and_prints_trailer
run_test test_list_archived_shows_only_archived
run_test test_list_archived_composes_with_tag
run_test test_list_trailer_prints_even_when_all_sessions_archived
test_open_auto_unarchives_with_notice() {
    local dir="$CS_SESSIONS_ROOT/reopen"
    mkdir -p "$dir/.cs/local"
    touch "$dir/.cs/local/session.log"
    echo "# test" > "$dir/CLAUDE.md"
    # Machine-local state must never be committed, as a real session's
    # .gitignore ensures; otherwise cs_assert_local_untracked refuses to open.
    printf '.cs/local/\n' > "$dir/.gitignore"
    (cd "$dir" && git init -q 2>/dev/null && git add -A 2>/dev/null && git commit -q -m "init" 2>/dev/null) || true

    "$CS_BIN" -archive reopen >/dev/null 2>&1 || return 1
    [ -f "$dir/.cs/archived" ] || { echo "  FAIL: setup: marker missing"; return 1; }

    cat > "$TEST_TMPDIR/claude-stub" << 'SCRIPT'
#!/bin/bash
exit 0
SCRIPT
    chmod +x "$TEST_TMPDIR/claude-stub"
    export CLAUDE_CODE_BIN="$TEST_TMPDIR/claude-stub"

    # Reopening an existing session dir means is_new=false, which triggers the
    # "Continue previous conversation?" prompt (see tests/test_session_lock.sh
    # for the same pattern); answer "n" so the launch proceeds non-interactively.
    local output rc=0
    output=$(echo "n" | "$CS_BIN" reopen 2>&1) || rc=$?
    unset CLAUDE_CODE_BIN
    [ "$rc" -eq 0 ] || { echo "  FAIL: open exited non-zero: $output"; return 1; }
    [ ! -f "$dir/.cs/archived" ] || { echo "  FAIL: marker should be removed at launch"; return 1; }
    assert_output_contains "$output" "^  \.cs/archived     removed, so the session is active again$" "launch names the marker it removed" || return 1
}

test_unarchive_rejects_flags() {
    _archive_session "ua1"
    "$CS_BIN" -archive ua1 >/dev/null 2>&1 || return 1
    local output
    if output=$("$CS_BIN" -unarchive --force ua1 2>&1); then
        echo "  FAIL: flag must be rejected"
        return 1
    fi
    assert_output_contains "$output" "Unknown unarchive option" "flag rejection names the option" || return 1
    [ -f "$CS_SESSIONS_ROOT/ua1/.cs/archived" ] || { echo "  FAIL: refused call must not unarchive"; return 1; }
    "$CS_BIN" -unarchive ua1 >/dev/null 2>&1 || return 1
    [ ! -f "$CS_SESSIONS_ROOT/ua1/.cs/archived" ] || { echo "  FAIL: single-name unarchive must still work"; return 1; }
}

test_archive_rejects_empty_name_before_acting() {
    _archive_session "ea1"
    ! "$CS_BIN" -archive ea1 "" >/dev/null 2>&1 || return 1
    [ ! -f "$CS_SESSIONS_ROOT/ea1/.cs/archived" ] || { echo "  FAIL: archived before empty-name rejection"; return 1; }
    ! "$CS_BIN" -unarchive "" >/dev/null 2>&1 || return 1
}

test_archive_multiple_names() {
    _archive_session "ma1"
    _archive_session "ma2"
    "$CS_BIN" -archive ma1 ma2 >/dev/null 2>&1 || return 1
    [ -f "$CS_SESSIONS_ROOT/ma1/.cs/archived" ] || { echo "  FAIL: ma1 not archived"; return 1; }
    [ -f "$CS_SESSIONS_ROOT/ma2/.cs/archived" ] || { echo "  FAIL: ma2 not archived"; return 1; }
}

test_unarchive_multiple_names() {
    _archive_session "mu1"
    _archive_session "mu2"
    "$CS_BIN" -archive mu1 mu2 >/dev/null 2>&1 || return 1
    "$CS_BIN" -unarchive mu1 mu2 >/dev/null 2>&1 || return 1
    [ ! -f "$CS_SESSIONS_ROOT/mu1/.cs/archived" ] || { echo "  FAIL: mu1 still archived"; return 1; }
    [ ! -f "$CS_SESSIONS_ROOT/mu2/.cs/archived" ] || { echo "  FAIL: mu2 still archived"; return 1; }
}

test_list_tag_trailer_counts_only_tagged_archived() {
    _archive_session "tagged-arch" "tags: [api]"
    _archive_session "untagged-arch" "tags: []"
    _archive_session "tagged-live" "tags: [api]"
    "$CS_BIN" -archive tagged-arch >/dev/null 2>&1 || return 1
    "$CS_BIN" -archive untagged-arch >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -list --tag api 2>&1) || true
    assert_output_contains "$output" "tagged-live" "unarchived tagged session listed" || return 1
    assert_output_not_contains "$output" "tagged-arch" "archived tagged session hidden" || return 1
    assert_output_contains "$output" "1 archived (cs -list --archived)" "trailer counts only the tag-matching archived session" || return 1
}

# From inside one session, --force does not archive another session whose
# claude is running; an idle one archives as it does from anywhere.
test_archive_live_other_session_refused_even_with_force() {
    _archive_session "receiver"
    sleep 300 &
    local live_pid=$!
    echo "$live_pid" > "$CS_SESSIONS_ROOT/receiver/.cs/session.lock"
    local out rc=0
    out=$(CLAUDE_SESSION_NAME=sender "$CS_BIN" -archive receiver --force 2>&1) || rc=$?
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    assert_eq "1" "$rc" "the archive exits 1" || return 1
    assert_eq "Error: session sender cannot archive session receiver while it is live (pid $live_pid); --force does not override that from another session. Close receiver first." \
        "$out" "the refusal names both sessions" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/receiver/.cs/archived" "no marker written" || return 1
}

# From inside any session but the base itself, a base is not archived while
# one of its features is live, --force or not: not from another base, not
# from a sibling feature, and not from the live feature itself.
test_archive_base_refused_while_its_feature_is_live() {
    _archive_session "receiver"
    _archive_session "receiver@x"
    sleep 300 &
    local live_pid=$! caller flag out rc
    echo "$live_pid" > "$CS_SESSIONS_ROOT/receiver@x/.cs/session.lock"
    for caller in sender receiver@y receiver@x; do
        for flag in "" --force; do
            rc=0
            # shellcheck disable=SC2086 # an empty flag is no argument
            out=$(CLAUDE_SESSION_NAME="$caller" "$CS_BIN" -archive receiver $flag 2>&1) || rc=$?
            assert_eq "1" "$rc" "archiving receiver from $caller ${flag:-without --force} exits 1" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
            assert_eq "Error: session $caller cannot archive session receiver while its feature receiver@x is live (pid $live_pid); --force does not override that from another session. Close receiver@x first." \
                "$out" "the refusal from $caller names the live feature" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
            assert_not_exists "$CS_SESSIONS_ROOT/receiver/.cs/archived" "no marker written" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
        done
    done
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    return 0
}

# The base itself and a plain terminal archive an idle base whose feature is
# live, as they always have.
test_archive_base_with_a_live_feature_from_itself_and_a_plain_shell() {
    local caller out rc
    sleep 300 &
    local live_pid=$!
    for caller in receiver ""; do
        rm -rf "$CS_SESSIONS_ROOT/receiver"
        _archive_session "receiver"
        _archive_session "receiver@x"
        echo "$live_pid" > "$CS_SESSIONS_ROOT/receiver@x/.cs/session.lock"
        rc=0
        out=$(CLAUDE_SESSION_NAME="$caller" "$CS_BIN" -archive receiver 2>&1) || rc=$?
        assert_eq "0" "$rc" "archiving receiver from '${caller:-a plain shell}' exits 0: $out" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
        assert_file_exists "$CS_SESSIONS_ROOT/receiver/.cs/archived" "receiver is archived from '${caller:-a plain shell}'" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
    done
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    return 0
}

# A volume that ignores letter case finds receiver under RECEIVER, so the base
# named in another case is the same base and is refused the same way, from
# another base and from a sibling feature, under its name on disk.
test_archive_base_named_in_another_case_refused_while_its_feature_is_live() {
    _archive_session "receiver"
    _archive_session "receiver@x"
    [ -d "$CS_SESSIONS_ROOT/RECEIVER" ] || { echo "    SKIP: the sessions root tells letter case apart"; return 77; }
    sleep 300 &
    local live_pid=$! caller out rc
    echo "$live_pid" > "$CS_SESSIONS_ROOT/receiver@x/.cs/session.lock"
    for caller in sender receiver@y; do
        rm -f "$CS_SESSIONS_ROOT/receiver/.cs/archived"
        rc=0
        out=$(CLAUDE_SESSION_NAME="$caller" "$CS_BIN" -archive RECEIVER --force 2>&1) || rc=$?
        assert_eq "1" "$rc" "archiving RECEIVER from $caller exits 1" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
        assert_eq "Error: session $caller cannot archive session receiver while its feature receiver@x is live (pid $live_pid); --force does not override that from another session. Close receiver@x first." \
            "$out" "the refusal from $caller names the live feature" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
        assert_not_exists "$CS_SESSIONS_ROOT/receiver/.cs/archived" "no marker written" || { kill "$live_pid"; wait "$live_pid" 2>/dev/null; return 1; }
    done
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    return 0
}

# Only the base's own features hold it: another base's live feature does not,
# even when that base's name starts with this one's.
test_archive_base_not_held_by_another_base_live_feature() {
    _archive_session "receiver"
    _archive_session "receiver2@x"
    sleep 300 &
    local live_pid=$! out rc=0
    echo "$live_pid" > "$CS_SESSIONS_ROOT/receiver2@x/.cs/session.lock"
    out=$(CLAUDE_SESSION_NAME=sender "$CS_BIN" -archive receiver --force 2>&1) || rc=$?
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    assert_eq "0" "$rc" "archiving receiver exits 0: $out" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/receiver/.cs/archived" "receiver is archived" || return 1
}

test_archive_idle_other_session_from_inside_a_session() {
    _archive_session "receiver"
    CLAUDE_SESSION_NAME=sender "$CS_BIN" -archive receiver >/dev/null 2>&1 || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/receiver/.cs/archived" "the idle session is archived" || return 1
}

# Every name is checked before any marker is written.
test_archive_from_inside_a_session_checks_every_name_first() {
    _archive_session "idle1"
    _archive_session "receiver"
    sleep 300 &
    local live_pid=$!
    echo "$live_pid" > "$CS_SESSIONS_ROOT/receiver/.cs/session.lock"
    local out rc=0
    out=$(CLAUDE_SESSION_NAME=sender "$CS_BIN" -archive idle1 receiver --force 2>&1) || rc=$?
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    assert_eq "1" "$rc" "the archive exits 1" || return 1
    assert_eq "Error: session sender cannot archive session receiver while it is live (pid $live_pid); --force does not override that from another session. Close receiver first." \
        "$out" "the refusal names the live session" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/idle1/.cs/archived" "the idle session listed first is not archived" || return 1
}

# A base owns its own features; a feature does not own its base.
test_archive_live_own_feature_from_its_base_with_force() {
    _archive_session "sender@feat"
    sleep 300 &
    local live_pid=$!
    echo "$live_pid" > "$CS_SESSIONS_ROOT/sender@feat/.cs/session.lock"
    local out rc=0
    out=$(CLAUDE_SESSION_NAME=sender "$CS_BIN" -archive sender@feat --force 2>&1) || rc=$?
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    assert_eq "0" "$rc" "the base archives its own live feature (output: $out)" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/sender@feat/.cs/archived" "the feature is archived" || return 1
}

test_archive_from_a_feature_refuses_its_live_base() {
    _archive_session "sender"
    sleep 300 &
    local live_pid=$!
    echo "$live_pid" > "$CS_SESSIONS_ROOT/sender/.cs/session.lock"
    local out rc=0
    out=$(CLAUDE_SESSION_NAME=sender@feat "$CS_BIN" -archive sender --force 2>&1) || rc=$?
    kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
    assert_eq "1" "$rc" "the archive exits 1" || return 1
    assert_eq "Error: session sender@feat cannot archive session sender while it is live (pid $live_pid); --force does not override that from another session. Close sender first." \
        "$out" "the refusal names both sessions" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/sender/.cs/archived" "no marker written" || return 1
}

test_search_flag_before_query() {
    _archive_session "ffq"
    echo "needle-ffq here" >> "$CS_SESSIONS_ROOT/ffq/.cs/README.md"
    "$CS_BIN" -archive ffq >/dev/null 2>&1 || return 1
    local output
    output=$("$CS_BIN" -search --include-archived "needle-ffq" 2>&1) || true
    assert_output_contains "$output" "ffq" "flag-first order finds the archived session" || return 1
}

run_test test_search_skips_archived_by_default
run_test test_search_empty_query_still_errors
run_test test_open_auto_unarchives_with_notice
run_test test_unarchive_rejects_flags
run_test test_archive_live_other_session_refused_even_with_force
run_test test_archive_idle_other_session_from_inside_a_session
run_test test_archive_from_inside_a_session_checks_every_name_first
run_test test_archive_live_own_feature_from_its_base_with_force
run_test test_archive_from_a_feature_refuses_its_live_base
run_test test_archive_base_refused_while_its_feature_is_live
run_test test_archive_base_with_a_live_feature_from_itself_and_a_plain_shell
run_test test_archive_base_named_in_another_case_refused_while_its_feature_is_live
run_test test_archive_base_not_held_by_another_base_live_feature
run_test test_archive_rejects_empty_name_before_acting
run_test test_archive_multiple_names
run_test test_unarchive_multiple_names
run_test test_list_tag_trailer_counts_only_tagged_archived
run_test test_archive_refuses_a_traversing_name
run_test test_archive_accepts_a_worktree_name
run_test test_search_flag_before_query
report_results
