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
    export CS_LEAD_PID=$$
    echo "$$" > "$session/.cs/local/codex.lock"
    local source input output
    for source in startup resume; do
        input=$(jq --arg dir "$session" '.cwd=$dir' "$fixtures/session-start-$source.json")
        echo 'claude_session_id: keep' > "$state"
        output=$(CS_AGENT='' "$hook" session-start <<< "$input") || return 1
        assert_eq "" "$output" "plain launch" || return 1
        assert_eq 'claude_session_id: keep' "$(cat "$state")" || return 1
        output=$("$hook" session-start <<< "$input") || return 1
        assert_eq "$$ $(jq -r .session_id <<< "$input")" "$(cat "$session/.cs/local/codex-conversation")" "launch conversation" || return 1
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

_request() {  # request id, turn or empty
    mkdir -p "$session/.cs/local/codex-requests" || return 1
    jq --arg request "$1" --arg turn "$2" \
        '{id:$request, thread:"a1b2c3", conversation:.session_id, turn:($turn | if .=="" then null else . end)}' \
        "$fixtures/user-prompt.json" > "$session/.cs/local/codex-requests/$1.json"
}

test_codex_prompt_binds_and_interrupts() {
    _codex_session || return 1
    export CS_LEAD_PID=$$ CS_BIN
    local dir="$session/.cs/local" input
    echo "$$" > "$dir/codex.lock"
    input=$(jq --arg dir "$session" '.cwd=$dir' "$fixtures/user-prompt.json") || return 1
    _request 1-1-1 "" || return 1
    _request 1-1-2 prior || return 1
    "$hook" user-prompt <<< "$input" || return 1
    assert_eq "$(jq -r .turn_id <<< "$input") $$" "$(jq -r '"\(.turn) \(.owner)"' "$dir/codex-requests/1-1-1.json")" "queued request lost its turn or its codex" || return 1
    assert_eq "$$ $(jq -r .session_id <<< "$input")" "$(cat "$dir/codex-conversation")" "wrong conversation" || return 1
    assert_eq "1-1-2" "$(jq -r 'select(.body|startswith("Codex was interrupted")) | .in_reply_to' "$dir"/mail/new/*.json)" "interrupted request lost" || return 1
}

run_test test_codex_prompt_binds_and_interrupts

# A codex that lost its seat to a --force open can still run. Its prompts leave
# the record of the codex in the seat alone, which cs -msg --codex sends by.
test_codex_out_of_its_seat_leaves_the_record() {
    _codex_session || return 1
    local input holder
    input=$(jq --arg dir "$session" '.cwd=$dir' "$fixtures/user-prompt.json") || return 1
    sleep 60 &
    holder=$!
    echo "$holder" > "$session/.cs/local/codex.lock"
    echo "$holder theirs" > "$session/.cs/local/codex-conversation"
    CS_LEAD_PID=$$ "$hook" user-prompt <<< "$input" > /dev/null || return 1
    kill "$holder"
    assert_eq "$holder theirs" "$(cat "$session/.cs/local/codex-conversation")" "the record of the seat's holder" || return 1
}

run_test test_codex_out_of_its_seat_leaves_the_record
test_codex_seat_news() {
    _codex_session || return 1
    local input output
    input=$(jq --arg dir "$session" '.cwd=$dir' "$fixtures/user-prompt.json") || return 1
    echo "$$" > "$session/.cs/session.lock"
    output=$("$hook" user-prompt <<< "$input") || return 1
    assert_eq true "$(jq '.hookSpecificOutput | .hookEventName=="UserPromptSubmit" and (.additionalContext|startswith("Claude Code has this session open"))' <<< "$output")" "Claude joined without notice" || return 1
    assert_eq "" "$("$hook" user-prompt <<< "$input")" "join repeated" || return 1
    rm "$session/.cs/session.lock" || return 1
    output=$("$hook" user-prompt <<< "$input") || return 1
    assert_output_contains "$output" "Claude Code has closed this session" "departure lost" || return 1
}

run_test test_codex_seat_news

test_codex_stop_answers_only_its_turn_once() {
    _codex_session || return 1
    export CS_BIN
    local dir="$session/.cs/local" input turn output
    input=$(jq --arg dir "$session" '.cwd=$dir' "$fixtures/stop-answer.json") || return 1
    turn=$(jq -r .turn_id <<< "$input") || return 1
    _request 1-1-1 "$turn" || return 1
    _request 1-1-2 "$turn" || return 1
    _request 1-1-3 another || return 1
    output=$("$hook" stop <<< "$input") || return 1
    assert_eq "" "$output" "stop printed a decision" || return 1
    output=$("$hook" stop <<< "$input") || return 1
    assert_eq "" "$output" "repeated stop printed a decision" || return 1
    assert_eq '["1-1-1","1-1-2"]' "$(jq -cs 'map(.in_reply_to)|sort' "$dir"/mail/new/*.json)" "stop lost or repeated an answer" || return 1
    assert_eq true "$(jq -s 'all(.[]; .body=="Done.\n\nSecond line with \"quotes\" and $text.")' "$dir"/mail/new/*.json)" "answer changed" || return 1
    assert_file_exists "$dir/codex-requests/1-1-3.json" "another turn lost its request" || return 1
}

run_test test_codex_stop_answers_only_its_turn_once

test_codex_end_closes_only_its_conversation() {
    _codex_session || return 1
    export CS_BIN
    local dir="$session/.cs/local"
    _request 1-1-1 active || return 1
    _request 1-1-2 "" || return 1
    printf '%s\n' '{"thread":"a1b2c3","conversation":"other","turn":"active"}' > "$dir/codex-requests/1-1-3.json"
    "$hook" session-end < "$fixtures/session-end.json" || return 1
    assert_eq '["1-1-1","1-1-2"]' "$(jq -cs 'map(select(.body|startswith("Codex closed")) | .in_reply_to)|sort' "$dir"/mail/new/*.json)" "close notices missed or crossed conversations" || return 1
    assert_file_exists "$dir/codex-requests/1-1-3.json" "closed a different conversation" || return 1
}

run_test test_codex_end_closes_only_its_conversation

test_codex_patch_claims_all_paths_together() {
    _codex_session || return 1
    local input output root log="$session/.cs/local/edits"
    root=$(cd "$session" && pwd -P) || return 1
    mkdir "$session/src" || return 1
    input=$(jq --arg dir "$session" '.cwd=$dir | .tool_input.command |= sub("gone.txt"; $dir+"/gone.txt")' "$fixtures/pre-tool-use-apply-patch.json") || return 1
    echo "$$" > "$session/.cs/session.lock"
    printf 'claude\t-\t%s/src/moved.txt\n' "$root" > "$log"
    echo pending > "$session/src/moved.txt"
    output=$("$hook" pre-tool-use <<< "$input") || return 1
    assert_eq true "$(jq '.hookSpecificOutput | .hookEventName=="PreToolUse" and .permissionDecision=="deny" and
        (.permissionDecisionReason | contains("Claude Code") and contains("src/moved.txt"))' <<< "$output")" "move overwrote Claude work" || return 1
    assert_eq 1 "$(awk 'END {print NR}' "$log")" "denied patch claimed some paths" || return 1
    output=$(jq '.tool_target_is_remote=true' <<< "$input" | "$hook" pre-tool-use) || return 1
    assert_eq "" "$output" "remote edit denied" || return 1
    rm "$session/.cs/session.lock" || return 1
    output=$("$hook" pre-tool-use <<< "$input") || return 1
    assert_eq "" "$output" "local edit denied after Claude left" || return 1
    assert_eq "$root/new note.md
$root/src/old.txt
$root/src/moved.txt
$root/gone.txt" "$(awk -F '\t' '$1=="codex" {print $3}' "$log")" "missing patch paths" || return 1
}

run_test test_codex_patch_claims_all_paths_together

test_codex_unreadable_patch_allows_silently() {
    _codex_session || return 1
    local output
    output=$("$hook" pre-tool-use 2>&1 <<< '{') || return 1
    assert_eq "" "$output" "malformed payload leaked a hook error" || return 1
}

run_test test_codex_unreadable_patch_allows_silently
report_results
