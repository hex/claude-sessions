#!/usr/bin/env bash
# ABOUTME: Tests for linked groups: a base session's roster of member sessions, the folders
# ABOUTME: its claude is given with --add-dir, and the jobs it hands a member's checkout.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    TEST_TMPDIR="$(cd "$TEST_TMPDIR" && pwd -P)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    export CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/claude-projects"
    mkdir -p "$CS_TRANSCRIPTS_DIR"
    unset TMUX CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_SPAWN_TOKEN 2>/dev/null || true
    # A claude that records its argv, one argument per line, so a test reads
    # where each argument begins and ends.
    cat > "$TEST_TMPDIR/claude" << STUB
#!/bin/bash
[ "\$*" != --version ] || { echo '2.1.337 (Claude Code)'; exit 0; }
printf '%s\n' "\$@" > "$TEST_TMPDIR/argv"
STUB
    chmod +x "$TEST_TMPDIR/claude"
    export CLAUDE_CODE_BIN="$TEST_TMPDIR/claude"
    # A ps whose machine-wide scan prints the lines of $TEST_TMPDIR/ps-lines;
    # every other question goes to the real ps.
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
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR CS_NO_UPDATE_CHECK CS_NO_ITERM2 2>/dev/null || true
    export CS_PS_BIN="$CS_PS_STUB"
}

# cs -group run inside the group session <group&gt;, as its skill runs it.
_in_group() {  # group, args...
    local group="$1"
    shift
    CLAUDE_SESSION_NAME="$group" CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/$group" \
        CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/$group/.cs" "$CS_BIN" -group "$@"
}

# The arguments the recording claude got at the last start, one per line.
_argv() {
    cat "$TEST_TMPDIR/argv"
}

# Opening a group gives its claude one --add-dir=<folder&gt; token per member,
# the folder where the sessions-root entry leads, before --name, and the
# launch prompt last and unchanged; a member whose folder is gone is named
# on one line and the open goes on (design test 1).
test_opening_a_group_attaches_each_member_as_its_own_token() {
    local game backend out rc=0
    create_test_session studio > /dev/null
    game=$(create_test_session_with_git game)
    mkdir -p "$TEST_TMPDIR/outside/back end/.cs/local"
    printf '# Session\n' > "$TEST_TMPDIR/outside/back end/CLAUDE.md"
    ln -s "$TEST_TMPDIR/outside/back end" "$CS_SESSIONS_ROOT/backend"
    backend="$TEST_TMPDIR/outside/back end"
    _in_group studio add game --consent no > /dev/null || return 1
    _in_group studio add backend --consent yes > /dev/null || return 1
    printf 'claude_session_color: red\n' >> "$CS_SESSIONS_ROOT/studio/.cs/local/state"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the group opens: $out" || return 1
    assert_eq "--add-dir=$game" "$(_argv | sed -n 1p)" "the first member is the first argument, one token" || return 1
    assert_eq "--add-dir=$backend" "$(_argv | sed -n 2p)" "the second member is its own token, the folder its link leads to" || return 1
    assert_eq "--name" "$(_argv | sed -n 3p)" "--name follows the members" || return 1
    assert_eq "/color red" "$(_argv | tail -n 1)" "the launch prompt is last and unchanged" || return 1
    assert_eq "2" "$(_argv | grep -c '^--add-dir=')" "one --add-dir per member" || return 1

    rm -rf "$game"
    rc=0
    out=$("$CS_BIN" studio <<< n 2>&1) || rc=$?
    assert_eq "0" "$rc" "the group opens without the removed member: $out" || return 1
    assert_eq "studio: member game is not attached: its folder is gone. Remove it with /group remove game, or fix it and reopen." \
        "$(printf '%s\n' "$out" | grep -F 'is not attached')" "one line names the member left out" || return 1
    assert_eq "--add-dir=$backend" "$(_argv | sed -n 1p)" "the other member is still attached" || return 1
    assert_eq "1" "$(_argv | grep -c '^--add-dir=')" "the removed member gets no --add-dir" || return 1
    assert_eq "/color red" "$(_argv | tail -n 1)" "the launch prompt is still last" || return 1
}

# A resume that fails starts claude a second time in the same open; the
# member left out is named once, and both starts get the other member.
test_a_member_left_out_is_named_once_when_the_resume_fails() {
    local out rc=0
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    create_test_session art > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    _in_group studio add art --consent no > /dev/null || return 1
    "$CS_BIN" studio < /dev/null > /dev/null 2>&1 || return 1
    rm -rf "$CS_SESSIONS_ROOT/game"
    cat > "$TEST_TMPDIR/claude" << STUB
#!/bin/bash
printf '%s\n' "\$@" >> "$TEST_TMPDIR/argv-all"
case "\$*" in *--resume*) exit 1 ;; esac
exit 0
STUB
    out=$("$CS_BIN" studio <<< y 2>&1) || rc=$?
    assert_eq "2" "$(grep -c -- '^--name$' "$TEST_TMPDIR/argv-all")" "claude started twice: $out" || return 1
    assert_eq "2" "$(grep -c -- "^--add-dir=$CS_SESSIONS_ROOT/art\$" "$TEST_TMPDIR/argv-all")" "both starts attach art" || return 1
    assert_eq "1" "$(printf '%s\n' "$out" | grep -c 'member game is not attached')" "the member left out is named once" || return 1
}

# cs -group add refuses, each by name and writing no roster: a feature, a
# group, an encrypted session, the group itself and a name that is no
# session.
test_group_add_refuses_what_cannot_be_a_member() {
    local out rc
    create_test_session studio > /dev/null
    create_test_session band > /dev/null
    create_test_session drums > /dev/null
    create_test_session vaulted > /dev/null
    create_test_session_with_git game > /dev/null
    _in_group band add drums --consent no > /dev/null || return 1
    : > "$CS_SESSIONS_ROOT/vaulted/.cs/local/vault"
    mkdir -p "$CS_SESSIONS_ROOT/game/.claude/worktrees/x/.cs/local"
    ln -s "$CS_SESSIONS_ROOT/game/.claude/worktrees/x" "$CS_SESSIONS_ROOT/game@x"
    mkdir -p "$CS_SESSIONS_ROOT/notes"
    local name expected
    for name in game@x band vaulted studio notes; do
        case "$name" in
            game@x) expected="Error: cs -group add: game@x is a feature; a member is a base session" ;;
            band) expected="Error: cs -group add: band is a group (it has members of its own); a member is not a group" ;;
            vaulted) expected="Error: cs -group add: vaulted is encrypted; a group takes no encrypted session as a member" ;;
            studio) expected="Error: cs -group add: studio is this group itself" ;;
            notes) expected="Error: cs -group add: notes is not a session" ;;
        esac
        rc=0
        out=$(_in_group studio add "$name" --consent yes 2>&1) || rc=$?
        assert_eq "1" "$rc" "adding $name exits 1" || return 1
        assert_eq "$expected" "$out" "the refusal names $name and why" || return 1
    done
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/group/members" "no roster written" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups/consent/studio" "no consent written" || return 1
}

# The roster and the consent file hold what /group add and /group remove
# said, byte for byte (architecture 4.3), and list reads them back.
test_group_add_and_rm_write_the_roster_and_the_consent() {
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    create_test_session backend > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    _in_group studio add backend --consent yes > /dev/null || return 1
    assert_eq "$(printf 'game\nbackend')" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "the roster, one member per line" || return 1
    assert_eq "backend" "$(cat "$CS_SESSIONS_ROOT/.groups/consent/studio")" "the consent file names only the member that said yes" || return 1
    assert_eq "$(printf 'game\037no\037attached\nbackend\037yes\037attached')" "$(_in_group studio list --porcelain)" "list reads them back" || return 1
    _in_group studio rm backend > /dev/null || return 1
    assert_eq "game" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "rm takes the member off the roster" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups/consent/studio" "and its consent line, the file going with its last line" || return 1
    local out rc=0
    out=$(_in_group studio add game --consent yes 2>&1) || rc=$?
    assert_eq "1" "$rc" "adding a member twice exits 1" || return 1
    assert_eq "Error: cs -group add: game is already a member of studio; to change its consent, remove it with /group remove game and add it again" "$out" "and says how to change the consent" || return 1
}

# claude remote-control builds no claude command line, so a group served
# with --remote would start with no member attached: cs refuses it before
# the open takes the session's lock (architecture 9.4).
test_a_group_is_not_served_with_remote() {
    local out rc=0
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    out=$("$CS_BIN" studio --remote < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "the remote open exits 1: $out" || return 1
    assert_eq "Error: studio is a group: claude remote-control attaches none of its members' folders, so cs does not serve it with --remote. Open it with: cs studio" \
        "$(printf '%s\n' "$out" | grep -F 'Error:')" "the refusal names the group and the open to use" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "claude never started" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/session.lock" "the lock was never taken" || return 1
}

run_test test_opening_a_group_attaches_each_member_as_its_own_token
run_test test_a_group_is_not_served_with_remote
run_test test_group_add_refuses_what_cannot_be_a_member
run_test test_group_add_and_rm_write_the_roster_and_the_consent
run_test test_a_member_left_out_is_named_once_when_the_resume_fails

report_results
