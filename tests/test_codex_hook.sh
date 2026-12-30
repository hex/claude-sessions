#!/usr/bin/env bash
# ABOUTME: Replay Codex events against real session state and per-worktree refs.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
unset CODEX_HOME CS_AGENT
hook="$SCRIPT_DIR/../hooks/codex-hook.sh"
fixtures="$SCRIPT_DIR/fixtures/codex-hook"

_codex_session() {
    export CS_AGENT=codex CS_TEST_SYNC=1 CS_ACTOR="Test Actor" CLAUDE_SESSION_NAME=sample
    session=$(create_test_session_with_git sample) || return 1
    export CLAUDE_SESSION_DIR="$session" CLAUDE_SESSION_META_DIR="$session/.cs"
    state="$session/.cs/local/state"
    echo 'claude_session_id: keep' > "$state"
}

test_codex_binding() {
    _codex_session || return 1
    local source input output
    for source in startup resume; do
        input=$(jq --arg dir "$session" '.cwd=$dir' "$fixtures/session-start-$source.json")
        echo 'claude_session_id: keep' > "$state"
        output=$(CS_AGENT='' "$hook" session-start <<< "$input") || return 1
        assert_eq "" "$output" "plain launch" || return 1
        assert_eq 'claude_session_id: keep' "$(cat "$state")" || return 1
        output=$("$hook" session-start <<< "$input") || return 1
        assert_eq $'claude_session_id: keep\ncodex_session_id: 01a2c63b-51cd-7163-83fc-d038c6ce70fe' "$(cat "$state")" "$source binding" || return 1
        assert_eq true "$(jq 'keys==["hookSpecificOutput"] and (.hookSpecificOutput |
            keys==["additionalContext","hookEventName"] and .hookEventName=="SessionStart" and
            (.additionalContext | length<2000 and contains(".cs/memory/narrative.test-actor.md") and contains("CLAUDE.local.md")))' <<< "$output")" "context schema" || return 1
    done
    echo 'claude_session_id: keep' > "$state"
    git -C "$session" worktree add -q --detach "$TEST_TMPDIR/other" || return 1
    output=$(jq --arg dir "$TEST_TMPDIR/other" '.cwd=$dir' <<< "$input" | "$hook" session-start) || return 1
    assert_eq "" "$output" || return 1
    assert_eq 'claude_session_id: keep' "$(cat "$state")" || return 1
}

test_codex_unwritable_state() {
    _codex_session || return 1
    mv "$state" "$state.saved" && mkdir "$state" || return 1
    local output
    output=$(jq --arg dir "$session" '.cwd=$dir' "$fixtures/session-start-startup.json" | "$hook" session-start) || return 1
    assert_output_contains "$output" 'cs cannot resume this conversation with --codex' 'missing resume warning' || return 1
    assert_output_contains "$output" 'narrative.test-actor.md' || return 1
}

test_codex_checkout_snapshots() {
    _codex_session || return 1
    local other="$session/.claude/worktrees/errand" patch ref
    echo '.claude/' >> "$session/.gitignore"
    git -C "$session" commit -qm 'Ignore nested checkouts' -- .gitignore || return 1
    git -C "$session" worktree add -q --detach "$other" || return 1
    mkdir -p "$other/sub"
    jq --arg dir "$session" '.cwd=$dir | .tool_input.command |= gsub("/work/session/C";$dir)' \
        "$fixtures/post-tool-use-apply-patch-other-checkout.json" | "$hook" post-tool-use || return 1
    assert_eq "" "$(git -C "$session" for-each-ref refs/worktree/cs/session/)" "foreign patch" || return 1
    ref=refs/worktree/cs/session/01a2c63b-51cd-7163-83fc-d038c6ce70fe
    echo note > "$session/.cs/memory/notes.md"
    patch=$(jq --arg dir "$session" '.cwd=$dir | .tool_input.command |= sub("\\*\\*\\* End Patch";"*** Add File: other.txt\n+two\n*** End Patch")' "$fixtures/post-tool-use-apply-patch.json")
    echo two > "$session/other.txt"
    jq '.tool_target_is_remote=true' <<< "$patch" | "$hook" post-tool-use || return 1
    "$hook" post-tool-use <<< "$patch" || return 1
    assert_eq 1 "$(git -C "$session" rev-list --count "$ref")" "one snapshot for two files" || return 1
    assert_eq note "$(git -C "$session" show "$ref:.cs/memory/notes.md")" || return 1
    jq --arg dir "$other" '.tool_input.command="*** Begin Patch\n*** Update File: \($dir)/sub/work.txt\n@@\n-a\n+b\n*** Delete File: gone/old.txt\n*** End Patch"' <<< "$patch" | "$hook" post-tool-use || return 1
    assert_eq 2 "$(git -C "$session" rev-list --count "$ref")" "mixed patch" || return 1
    echo three > "$session/moved.txt"
    jq --arg dir "$other" '.tool_input.command="*** Begin Patch\n*** Update File: \($dir)/sub/work.txt\n*** Move to: moved.txt\n@@\n-a\n+b\n*** End Patch"' <<< "$patch" | "$hook" post-tool-use || return 1
    assert_eq three "$(git -C "$session" show "$ref:moved.txt")" "a move into the session" || return 1
    echo '## Finding' > "$session/.cs/memory/narrative.test-actor.md"
    jq '.tool_input.command |= sub("other.txt";".cs/memory/narrative.test-actor.md")' <<< "$patch" | "$hook" post-tool-use || return 1
    assert_output_contains "$(cat "$session/.cs/local/session.log")" 'Autosave: Finding$' || return 1
}

# Codex ends each conversation of a run by its own id, one left with /new
# included, and that one can have been in another folder.
test_codex_end_drops_its_own_snapshot() {
    _codex_session || return 1
    local id=01a2c63b-51cd-7163-83fc-d038c6ce70fe other=01a2c63b-0000-7000-8000-000000000000 refs
    git -C "$session" update-ref "refs/worktree/cs/session/$id" HEAD || return 1
    git -C "$session" update-ref "refs/worktree/cs/session/$other" HEAD || return 1
    CS_AGENT='' "$hook" session-end < "$fixtures/session-end.json" || return 1
    refs=$(git -C "$session" for-each-ref --format='%(refname:lstrip=4)' refs/worktree/cs/session/)
    assert_eq "$other"$'\n'"$id" "$refs" "plain launch" || return 1
    "$hook" session-end < "$fixtures/session-end.json" || return 1
    refs=$(git -C "$session" for-each-ref --format='%(refname:lstrip=4)' refs/worktree/cs/session/)
    assert_eq "$other" "$refs" "the other conversation's stays" || return 1
    assert_eq 'claude_session_id: keep' "$(cat "$state")" || return 1
}

run_test test_codex_binding
run_test test_codex_unwritable_state
run_test test_codex_checkout_snapshots
run_test test_codex_end_drops_its_own_snapshot
report_results
