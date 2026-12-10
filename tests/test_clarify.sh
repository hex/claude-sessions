#!/usr/bin/env bash
# ABOUTME: Tests for the clarify guideline folded into the scope-prompt UserPromptSubmit hook
# ABOUTME: Validates always-on injection, the prefix and env opt-outs, and single-emission composition

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

HOOK="$SCRIPT_DIR/../hooks/scope-prompt.sh"

# --- Hook-specific setup / teardown (overrides test_lib's) ---

setup() {
    TEST_TMPDIR="$(make_temp_dir test_clarify)"
    # Drop ambient cs/Claude env FIRST, so running these tests from inside a live
    # cs session can't leak a value the hook reads.
    local _v
    while IFS='=' read -r _v _; do
        case "$_v" in CS_*|CLAUDE_*) unset "$_v" 2>/dev/null || true ;; esac
    done < <(env)
    export CLAUDE_SESSION_NAME="test-clarify"
    export CLAUDE_SESSION_DIR="$TEST_TMPDIR/session"
    export CLAUDE_SESSION_META_DIR="$CLAUDE_SESSION_DIR/.cs"
    mkdir -p "$CLAUDE_SESSION_META_DIR/local"
    # git init and the identity live in setup, matching tests/test_scope_prompt.sh.
    # The identity is not optional: a bare CI runner auto-detects an empty ident
    # name and every commit here fails.
    git -C "$CLAUDE_SESSION_DIR" init -q
    git -C "$CLAUDE_SESSION_DIR" config user.email "test@cs.local"
    git -C "$CLAUDE_SESSION_DIR" config user.name "cs test"
}

teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && rm -rf "$TEST_TMPDIR"
}

# Track the named files in the session's repository.
seed_repo() {
    local f
    for f in "$@"; do
        mkdir -p "$CLAUDE_SESSION_DIR/$(dirname "$f")"
        printf 'placeholder content for %s\n' "$f" > "$CLAUDE_SESSION_DIR/$f"
    done
    git -C "$CLAUDE_SESSION_DIR" add -A >/dev/null 2>&1
    git -C "$CLAUDE_SESSION_DIR" commit -q -m "seed" >/dev/null 2>&1
}

# Feed a prompt to the hook as the harness would (JSON on stdin).
run_hook() {
    # Herestring, not a live `jq | hook` pipe: the hook can exit before draining
    # stdin, which would leave jq writing into a closed fd (SIGPIPE) and
    # `set -o pipefail` would surface that as a non-zero exit.
    # The prompt goes in on jq's STDIN, never as an argv value: a leading-slash
    # argument can be rewritten before jq sees it.
    local prompt="$1" _in
    _in=$(printf '%s' "$prompt" | jq -Rs '{prompt: ., hook_event_name: "UserPromptSubmit"}')
    "$HOOK" <<< "$_in"
}

# The additionalContext string the hook emitted (empty if it emitted nothing).
emitted_context() {
    jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null
}

# --- Tests ---

test_guideline_injected_on_code_work_prompt() {
    seed_repo "src/api.ts"
    local ctx
    ctx=$(run_hook "implement a retry wrapper in src/api.ts" | emitted_context)
    assert_output_contains "$ctx" "Before acting on this request" \
        "a code-work prompt carries the clarify guideline"
}

test_guideline_injected_on_vague_prompt() {
    seed_repo "src/api.ts"
    # The canonical vague prompt this feature exists for.
    local ctx
    ctx=$(run_hook "make it better" | emitted_context)
    assert_output_contains "$ctx" "Before acting on this request" \
        "a vague prompt still carries the guideline"
}

test_short_prompt_is_not_filtered() {
    seed_repo "src/api.ts"
    # Objective capture skips prompts under 8 chars; clarify must not, or it
    # misses exactly the prompts it exists for.
    local ctx
    ctx=$(run_hook "fix it" | emitted_context)
    assert_output_contains "$ctx" "Before acting on this request" \
        "a six-character prompt still carries the guideline"
}

test_tilde_prefix_opts_out() {
    seed_repo "src/api.ts"
    local ctx
    ctx=$(run_hook "~implement a retry wrapper in src/api.ts" | emitted_context)
    assert_output_not_contains "$ctx" "Before acting on this request" \
        "a leading tilde suppresses the guideline"
}

test_leading_whitespace_before_tilde_still_opts_out() {
    seed_repo "src/api.ts"
    local ctx
    ctx=$(run_hook "  ~implement a retry wrapper in src/api.ts" | emitted_context)
    assert_output_not_contains "$ctx" "Before acting on this request" \
        "leading whitespace does not defeat the tilde opt-out"
}

test_slash_command_skipped() {
    seed_repo "src/api.ts"
    local ctx
    ctx=$(run_hook "/color red" | emitted_context)
    assert_output_not_contains "$ctx" "Before acting on this request" \
        "slash commands carry their own instructions"
}

test_bang_passthrough_skipped() {
    seed_repo "src/api.ts"
    local ctx
    ctx=$(run_hook "!printenv CS_TERM_THEME" | emitted_context)
    assert_output_not_contains "$ctx" "Before acting on this request" \
        "shell passthrough is not a request to clarify"
}

test_empty_prompt_skipped() {
    seed_repo "src/api.ts"
    # An empty prompt is a mail wake, not vague input. Injecting here would put
    # the guideline on every unattended wake turn.
    local ctx
    ctx=$(run_hook "" | emitted_context)
    assert_output_not_contains "$ctx" "Before acting on this request" \
        "a wake turn carries no prompt and gets no guideline"
}

test_opt_out_via_disable_env() {
    seed_repo "src/api.ts"
    local ctx
    ctx=$(CS_CLARIFY_DISABLE=1 run_hook "implement a retry wrapper in src/api.ts" | emitted_context)
    assert_output_not_contains "$ctx" "Before acting on this request" \
        "CS_CLARIFY_DISABLE suppresses the guideline"
}

test_emits_exactly_one_object_with_all_parts() {
    seed_repo "src/api.ts"
    # Seed a pending queue digest so both components are live at once.
    printf '%s\n' '{"event":"task_done"}' \
        > "$CLAUDE_SESSION_META_DIR/local/notifications.jsonl"

    local raw
    raw=$(run_hook "implement a retry wrapper in src/api.ts")

    # One object, not a stream: jq -s wraps the whole input in an array.
    local count
    count=$(printf '%s' "$raw" | jq -s 'length' 2>/dev/null)
    assert_eq "1" "$count" "the hook emits exactly one JSON object" || return 1

    local ctx
    ctx=$(printf '%s' "$raw" | emitted_context)
    assert_output_contains "$ctx" "cs queue while you were away" \
        "the digest is present" || return 1
    assert_output_contains "$ctx" "Before acting on this request" \
        "the guideline is present" || return 1

    # Order: the news, then the instruction.
    printf '%s\n' "$ctx" \
        | awk '/^cs queue while you were away/{d=NR} /^## Clarify/{c=NR}
               END{exit !(d && c && d < c)}' \
        || { echo "  FAIL: components out of order (want digest, clarify)"; return 1; }
}

# A going unattended run has nobody to answer a question, so the guideline
# stays out while this session's run/state reads running or verifying. A run
# done or parked keeps it, as the state file outlives the run and a person may
# be back; so do a state cs cannot read (a link, text that is no state),
# another session's going run, and no run at all.
test_guideline_stays_out_while_this_sessions_run_is_going() {
    seed_repo "src/api.ts"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    local run="$CS_SESSIONS_ROOT/.unattended/test-clarify" state ctx
    mkdir -p "$run" "$CS_SESSIONS_ROOT/.unattended/other"
    printf 'running\n' > "$CS_SESSIONS_ROOT/.unattended/other/state"
    printf 'running\n' > "$TEST_TMPDIR/running-state"
    for state in running verifying 'done' parked bogus link none; do
        rm -f "$run/state"
        case "$state" in
            link) ln -s "$TEST_TMPDIR/running-state" "$run/state" ;;
            none) ;;
            *) printf '%s\n' "$state" > "$run/state" ;;
        esac
        # The lead's narrative line rides every prompt, run or not: it shows
        # the hook ran.
        ctx=$(CS_LEAD_PID=4242 CLAUDE_PID=4242 run_hook "implement a retry wrapper in src/api.ts" | emitted_context)
        assert_output_contains "$ctx" "append it to your own narrative" "$state: fixture: the hook ran" || return 1
        case "$state" in
            running|verifying)
                assert_output_not_contains "$ctx" "## Clarify" "$state: a going run gets no clarify ask" || return 1 ;;
            *)
                assert_output_contains "$ctx" "## Clarify" "$state: the clarify ask stays" || return 1 ;;
        esac
    done
}

run_test test_guideline_injected_on_code_work_prompt
run_test test_guideline_injected_on_vague_prompt
run_test test_short_prompt_is_not_filtered
run_test test_tilde_prefix_opts_out
run_test test_leading_whitespace_before_tilde_still_opts_out
run_test test_slash_command_skipped
run_test test_bang_passthrough_skipped
run_test test_empty_prompt_skipped
run_test test_opt_out_via_disable_env
run_test test_emits_exactly_one_object_with_all_parts
run_test test_guideline_stays_out_while_this_sessions_run_is_going

report_results
