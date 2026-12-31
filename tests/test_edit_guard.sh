#!/usr/bin/env bash
# ABOUTME: Tests for the guard that keeps Claude and Codex off each other's uncommitted files
# ABOUTME: in one session: cs_edit_claim in lib/02-shared.sh and hooks/edit-guard.sh.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

teardown() {
    jobs -p 2>/dev/null | xargs kill 2>/dev/null || true
    wait 2>/dev/null || true
    [ -z "${TEST_TMPDIR:-}" ] || rm -rf "$TEST_TMPDIR"
}

# A session both agents have open: its folder in $DIR, physical, with a.txt and
# b.txt committed, and its .cs in $META.
_shared_session() {
    DIR=$(create_test_session_with_git both) || return 1
    DIR=$(cd "$DIR" && pwd -P)
    META="$DIR/.cs"
    printf 'one\n' > "$DIR/a.txt"
    printf 'one\n' > "$DIR/b.txt"
    git -C "$DIR" add a.txt b.txt && git -C "$DIR" commit -qm files || return 1
    sleep 300 &
    echo $! > "$META/session.lock"
    sleep 300 &
    echo $! > "$META/local/codex.lock"
}

# What cs_edit_claim answers, as "<status>:<first line of its output>".
_claim() {  # seat, path...
    local out rc=0
    out=$(
        # shellcheck source=../lib/02-shared.sh
        source "$SCRIPT_DIR/../lib/02-shared.sh"
        cs_edit_claim "$META" "$@"
    ) || rc=$?
    printf '%s:%s\n' "$rc" "${out%%$'\n'*}"
}

# The path is the other's from its first edit until a commit, a revert or the
# other's leaving, and an owner is never refused its own file.
test_a_changed_file_is_its_owners_until_it_is_committed() {
    _shared_session || return 1
    assert_eq "0:" "$(_claim codex "$DIR/a.txt")" "Codex takes a clean file" || return 1
    assert_eq "0:" "$(_claim claude "$DIR/a.txt")" "a claim no edit followed protects nothing" || return 1
    assert_eq "0:" "$(_claim codex "$DIR/a.txt")" "so Codex takes it again" || return 1
    printf 'two\n' >> "$DIR/a.txt"
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$DIR/a.txt")" "Claude is refused" || return 1
    assert_eq "0:" "$(_claim codex "$DIR/a.txt")" "Codex goes on" || return 1
    git -C "$DIR" commit -qm two -- a.txt || return 1
    assert_eq "0:" "$(_claim claude "$DIR/a.txt")" "a committed file is free" || return 1
    printf 'three\n' >> "$DIR/a.txt"
    assert_eq "1:Claude Code has changed and not committed:" "$(_claim codex "$DIR/a.txt")" "now it is Claude's" || return 1
    git -C "$DIR" checkout -q -- a.txt || return 1
    assert_eq "0:" "$(_claim codex "$DIR/a.txt")" "a reverted file is free" || return 1
    printf 'four\n' >> "$DIR/a.txt"
    rm "$META/local/codex.lock"
    assert_eq "0:" "$(_claim claude "$DIR/a.txt")" "and so is one whose owner has left" || return 1
}

# One path of a call that is the other's refuses the call, and the paths
# beside it are not claimed: the edit they were for is not made.
test_a_refused_edit_claims_nothing() {
    _shared_session || return 1
    _claim codex "$DIR/a.txt" > /dev/null
    printf 'two\n' >> "$DIR/a.txt"
    cp "$META/local/edits" "$TEST_TMPDIR/before"
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$DIR/b.txt" "$DIR/a.txt")" "refused for a.txt" || return 1
    cmp "$TEST_TMPDIR/before" "$META/local/edits" || { echo "  FAIL: a claim was made"; return 1; }
}

# The two agents spell one file in their own ways, and a new file has no blob.
test_every_spelling_of_a_file_is_one_file() {
    _shared_session || return 1
    git -C "$DIR" config status.showUntrackedFiles no
    mkdir -p "$DIR/sub dir"
    ln -s "$DIR" "$TEST_TMPDIR/link"
    assert_eq "0:" "$(_claim codex "$DIR/sub dir/../sub dir/new.txt" "$DIR/not/yet/there.txt")" "Codex claims two new files" || return 1
    printf 'x\n' > "$DIR/sub dir/new.txt"
    mkdir -p "$DIR/not/yet"
    printf 'x\n' > "$DIR/not/yet/there.txt"
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$TEST_TMPDIR/link/sub dir/new.txt")" "through a link" || return 1
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$DIR/not/yet/there.txt")" "in a folder made since" || return 1
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$DIR/no such/../not/yet/there.txt")" "back out of a folder that is not there" || return 1
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$META/../not/yet/there.txt")" "back out of .cs" || return 1
    ln -s "$DIR/not" "$META/out"
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$META/out/yet/there.txt")" "through a link that leaves .cs" || return 1
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$META/no such/../out/yet/there.txt")" "and through that link after a folder that is not there" || return 1
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$DIR/sub dir/no/../../not/yet/there.txt")" "out of more folders than are missing" || return 1
    ln -s "../not/yet/there.txt" "$DIR/sub dir/first"
    ln -s "$DIR/sub dir/first" "$DIR/second"
    assert_eq "1:Codex has changed and not committed:" "$(_claim claude "$DIR/second")" "through links to the file" || return 1
    git -C "$DIR" add "not/yet/there.txt" && git -C "$DIR" commit -qm there || return 1
    assert_eq "0:" "$(_claim claude "$DIR/second")" "and it is claimed through them" || return 1
    printf 'y\n' >> "$DIR/second"
    assert_eq "1:Claude Code has changed and not committed:" "$(_claim codex "$DIR/not/yet/there.txt")" "for the file they lead to" || return 1
}

# What the guard leaves alone, and what it cannot judge: both let the edit
# through, by different statuses.
test_what_needs_no_claim_and_what_it_cannot_tell() {
    _shared_session || return 1
    mkdir "$TEST_TMPDIR/plain"
    assert_eq "0:" "$(_claim codex "$META/README.md" "$TEST_TMPDIR/plain/x.txt")" "the session's own files, and no repository" || return 1
    assert_not_exists "$META/local/edits" "neither is claimed" || return 1
    assert_eq "2:" "$(_claim codex "a.txt")" "a relative path" || return 1
    ln -s loop "$DIR/loop"
    assert_eq "0:" "$(_claim codex "$DIR/loop")" "a link to itself" || return 1
    rm "$META/local/edits"
    ln -s $'b.txt\nclaude\t-\t/x' "$DIR/lines"
    assert_eq "2:" "$(_claim codex "$DIR/lines")" "a link whose target holds a line break" || return 1
    mkdir "$DIR"/$'two\nlines'
    ln -s $'two\nlines' "$DIR/folder"
    assert_eq "2:" "$(_claim codex "$DIR/folder/x.txt")" "a link to a folder with one in its name" || return 1
    ln -s $'b.txt\n' "$DIR/ending"
    assert_eq "2:" "$(_claim codex "$DIR/ending")" "a link whose target ends in one" || return 1
    assert_not_exists "$META/local/edits" "none of them writes a line" || return 1
    mkdir "$META/local/edits"
    assert_eq "2:" "$(_claim codex "$DIR/a.txt")" "a log that cannot be written" || return 1
}

# PATH without the folders that hold a codex: this machine can have one.
_path_without_codex() {
    local dir kept="" IFS=:
    for dir in $PATH; do
        [ -x "$dir/codex" ] || kept="$kept${kept:+:}$dir"
    done
    printf '%s\n' "$kept"
}

# What the hook answers a tool call of Claude's: the decision and the first
# line of its reason, nothing when it lets the call through. Its status shows
# when it is not 0. HOOK_DIR names another copy of the hooks.
_hook() {  # tool, path [env...]
    local tool="$1" path="$2" input out rc=0
    shift 2
    input=$(jq -nc --arg tool "$tool" --arg path "$path" --arg cwd "$DIR" \
        '{tool_name: $tool, cwd: $cwd, tool_input: (if $tool == "NotebookEdit" then {notebook_path: $path} else {file_path: $path} end)}')
    # Not a pipe: the hook can end before it reads its input.
    out=$(env CLAUDE_SESSION_META_DIR="$META" CODEX_HOME="$TEST_TMPDIR/codex" PATH="$(_path_without_codex)" "$@" \
        bash "${HOOK_DIR:-$SCRIPT_DIR/../hooks}/edit-guard.sh" 2>&1 <<< "$input") || rc=$?
    [ "$rc" = 0 ] || printf 'status %s ' "$rc"
    [ -z "$out" ] || printf '%s' "$out" | jq -r '.hookSpecificOutput | "\(.hookEventName) \(.permissionDecision): \(.permissionDecisionReason)"' 2>&1 | head -1
}

test_the_hook_refuses_claude_what_codex_has_changed() {
    _shared_session || return 1
    mkdir "$TEST_TMPDIR/codex" && touch "$TEST_TMPDIR/codex/cs.config.toml"
    _claim codex "$DIR/a.txt" > /dev/null
    printf 'two\n' >> "$DIR/a.txt"
    local tool refused="PreToolUse deny: Codex has changed and not committed:"
    for tool in Write Edit MultiEdit NotebookEdit; do
        assert_eq "$refused" "$(_hook "$tool" "$DIR/a.txt")" "$tool" || return 1
    done
    assert_eq "$refused" "$(_hook Edit a.txt)" "a path in the folder the call names" || return 1
    assert_eq "" "$(_hook Edit "$DIR/a.txt" CS_AGENT=codex)" "a claude that Codex started" || return 1
    assert_eq "" "$(_hook Edit "$DIR/b.txt")" "a file nobody changed" || return 1
    printf 'two\n' >> "$DIR/b.txt"
    assert_eq "1:Claude Code has changed and not committed:" "$(_claim codex "$DIR/b.txt")" "is Claude's from there on" || return 1
}

# Claude Code starts a teammate of an agent team in a pane that has none of
# cs's variables. Its edits are Claude's.
test_the_hook_covers_a_teammate() {
    _shared_session || return 1
    mkdir "$TEST_TMPDIR/codex" && touch "$TEST_TMPDIR/codex/cs.config.toml"
    _claim codex "$DIR/a.txt" > /dev/null
    printf 'two\n' >> "$DIR/a.txt"
    perl -e 'sleep 300' -- --agent-id a1 --agent-name mate --team-name t &
    local mate=$!
    wait_until pid_args_match "$mate" team-name
    local env=(CLAUDE_SESSION_META_DIR= CLAUDE_PROJECT_DIR="$DIR" CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_PID="$mate")
    assert_eq "PreToolUse deny: Codex has changed and not committed:" "$(_hook Edit "$DIR/a.txt" "${env[@]}")" "a teammate is refused too" || return 1
    assert_eq "" "$(_hook Edit "$DIR/b.txt" "${env[@]}")" "a file nobody changed" || return 1
    printf 'two\n' >> "$DIR/b.txt"
    assert_eq "1:Claude Code has changed and not committed:" "$(_claim codex "$DIR/b.txt")" "is Claude's from there on" || return 1
}

# What Claude changes before the first cs <name> --codex ever run on a machine
# is claimed too: the codex that opens next would find it unprotected.
test_the_hook_claims_from_the_day_codex_is_installed() {
    _shared_session || return 1
    rm "$META/local/codex.lock"
    mkdir "$TEST_TMPDIR/bin"
    printf '#!/bin/sh\n' > "$TEST_TMPDIR/bin/codex" && chmod +x "$TEST_TMPDIR/bin/codex"
    assert_eq "" "$(_hook Edit "$DIR/b.txt")" "no codex on this machine" || return 1
    assert_not_exists "$META/local/edits" "nothing is recorded there" || return 1
    assert_eq "" "$(_hook Edit "$DIR/a.txt" PATH="$TEST_TMPDIR/bin:$(_path_without_codex)")" "codex is installed and was never opened" || return 1
    printf 'two\n' >> "$DIR/a.txt"
    echo $$ > "$META/local/codex.lock"
    assert_eq "1:Claude Code has changed and not committed:" "$(_claim codex "$DIR/a.txt")" "the first codex is refused it" || return 1
}

# A guard that breaks lets the edit through, and says nothing.
test_the_hook_never_stops_an_edit_by_accident() {
    _shared_session || return 1
    mkdir "$TEST_TMPDIR/codex"
    _claim codex "$DIR/a.txt" > /dev/null
    printf 'two\n' >> "$DIR/a.txt"
    assert_eq "" "$(_hook Edit "$DIR/a.txt")" "a machine without codex" || return 1
    touch "$TEST_TMPDIR/codex/cs.config.toml"
    assert_eq "" "$(_hook Edit "$DIR/a.txt" CLAUDE_SESSION_META_DIR= CLAUDE_CODE_ENTRYPOINT=cli)" "a claude started without cs" || return 1
    touch "$META/local/disabled"
    assert_eq "" "$(_hook Edit "$DIR/a.txt")" "a session that turned cs's hooks off" || return 1
    rm "$META/local/disabled"
    assert_eq "" "$(_hook Edit "")" "a call with no path" || return 1
    mkdir "$TEST_TMPDIR/hooks" && cp "$SCRIPT_DIR/../hooks/edit-guard.sh" "$TEST_TMPDIR/hooks/"
    assert_eq "" "$(HOOK_DIR="$TEST_TMPDIR/hooks" _hook Edit "$DIR/a.txt")" "no library" || return 1
    echo 'if' > "$TEST_TMPDIR/hooks/cs-shared.sh"
    assert_eq "" "$(HOOK_DIR="$TEST_TMPDIR/hooks" _hook Edit "$DIR/a.txt")" "a library cut short" || return 1
    echo 'cs_edit_claim() { exit 2; }' > "$TEST_TMPDIR/hooks/cs-shared.sh"
    assert_eq "" "$(HOOK_DIR="$TEST_TMPDIR/hooks" _hook Edit "$DIR/a.txt")" "a claim that fails" || return 1
    printf '#!/bin/sh\nexit 2\n' > "$TEST_TMPDIR/git" && chmod +x "$TEST_TMPDIR/git"
    assert_eq "" "$(_hook Edit "$DIR/a.txt" PATH="$TEST_TMPDIR:$(_path_without_codex)")" "a git that fails" || return 1
}

# The log of claims grows with every edit. An open drops it only when no line
# of it can matter: the other agent gone and each file in it as committed.
test_an_open_drops_the_claims_that_are_settled() {
    _shared_session || return 1
    rm "$META/session.lock"
    _claim codex "$DIR/a.txt" "$DIR/b.txt" > /dev/null
    export CLAUDE_CODE_BIN=true
    "$CS_BIN" both < /dev/null > /dev/null 2>&1
    assert_exists "$META/local/edits" "kept beside a live Codex" || return 1
    rm "$META/local/codex.lock"
    printf 'two\n' >> "$DIR/b.txt"
    "$CS_BIN" both < /dev/null > /dev/null 2>&1
    assert_exists "$META/local/edits" "kept while a file in it is changed" || return 1
    git -C "$DIR" checkout -q -- b.txt || return 1
    "$CS_BIN" both < /dev/null > /dev/null 2>&1
    assert_not_exists "$META/local/edits" "dropped when all is settled" || return 1
}

run_test test_the_hook_refuses_claude_what_codex_has_changed
run_test test_the_hook_covers_a_teammate
run_test test_the_hook_claims_from_the_day_codex_is_installed
run_test test_the_hook_never_stops_an_edit_by_accident
run_test test_an_open_drops_the_claims_that_are_settled
run_test test_a_changed_file_is_its_owners_until_it_is_committed
run_test test_a_refused_edit_claims_nothing
run_test test_every_spelling_of_a_file_is_one_file
run_test test_what_needs_no_claim_and_what_it_cannot_tell

report_results
