#!/usr/bin/env bash
# ABOUTME: Tests for cs unattended runs: cs -spawn --unattended, the launch that
# ABOUTME: writes the run's files and adds its rails, and the run's guard hook.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"
HOOKS_DIR="$SCRIPT_DIR/../hooks"
FIXTURES="$SCRIPT_DIR/fixtures/unattended"
export PATH="$SCRIPT_DIR/../bin:$PATH"

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    export CLAUDE_CODE_BIN="echo"
    # Where install.sh deploys the hooks: the launch names the run's guard
    # and policy there (_deploy_rail_files).
    export CS_HOOKS_DIR="$TEST_TMPDIR/deployed-hooks"
    unset TMUX 2>/dev/null || true
    # A tmux that logs each call and answers as a server with no session
    # named cs, so cs -spawn creates one.
    export CS_TMUX_BIN="$TEST_TMPDIR/fake-tmux"
    cat > "$CS_TMUX_BIN" << FAKE
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$TEST_TMPDIR/tmux.log"
case "\$1" in
    has-session) exit 1 ;;
    new-session|new-window) echo @0 ;;
esac
exit 0
FAKE
    chmod +x "$CS_TMUX_BIN"
}

teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_HOOKS_DIR CS_TMUX_BIN CLAUDE_CODE_STOP_HOOK_BLOCK_CAP 2>/dev/null || true
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR 2>/dev/null || true
}

# A brief an unattended run takes: the six feature sections, then the run's
# allowlist, its sandbox and the base tasks it works besides the goal.
_unattended_brief() {  # path
    printf '%s\n' '# feature' '' '## Goal' 'Ship it.' '' '## Done when' '- `true`' '' \
        '## Constraints' '- none' '' '## Context' '- base at abc123' '' \
        '## Review' '- independent review before the result' '' \
        '## Report back' 'The run reports itself.' '' \
        '## Allowed commands' '- `wh * -- *`' '- `npm test`' '' \
        '## Sandbox' 'Hosts and folders the run reaches:' '- registry.npmjs.org' '- ~/.npm' '' \
        '## Tasks' '- 7: tidy the README' '- 9: fix the flaky test' > "$1"
}

# cs -spawn --unattended run from the base, the way the skill runs it.
_spawn_unattended() {  # name, brief, [more args]
    local name="$1" brief="$2"
    shift 2
    CLAUDE_SESSION_NAME="${name%%@*}" "$CS_BIN" -spawn "$name" --brief "$brief" --unattended "$@"
}

# Nothing is staged under .spawn/.
_nothing_staged() {
    [ ! -e "$CS_SESSIONS_ROOT/.spawn" ] || [ -z "$(ls -A "$CS_SESSIONS_ROOT/.spawn")" ]
}

SPAWN_MARK='--- cs-spawn-brief ---'
UNATTENDED_MARK='--- cs-spawn-unattended ---'
RUN() { printf '%s' "$CS_SESSIONS_ROOT/.unattended/base@feat"; }
WT() { printf '%s' "$CS_SESSIONS_ROOT/base@feat"; }

# The run's guard and policy where install.sh deploys them. The launch checks
# that both are there and names them to claude; it never runs them.
_deploy_rail_files() {
    mkdir -p "$CS_HOOKS_DIR"
    printf '#!/bin/sh\n' > "$CS_HOOKS_DIR/unattended-guard.sh"
    printf 'the policy\n' > "$CS_HOOKS_DIR/unattended-policy.md"
}

# A claude that records each start, one line per start: the block cap it was
# given, then its arguments, each in brackets so word boundaries show.
_claude_records_its_args() {
    cat > "$TEST_TMPDIR/claude" << STUB
#!/bin/bash
printf '<%s>' "cap=\${CLAUDE_CODE_STOP_HOOK_BLOCK_CAP:-}" "\$@" >> "$TEST_TMPDIR/claude-args"
echo >> "$TEST_TMPDIR/claude-args"
STUB
    chmod +x "$TEST_TMPDIR/claude"
    export CLAUDE_CODE_BIN="$TEST_TMPDIR/claude"
}

# The rails a start of a going run carries, as the stub records them.
_rails() {
    printf '<cap=50><--permission-mode><bypassPermissions><--settings><%s><--strict-mcp-config><--disallowedTools><AskUserQuestion><--append-system-prompt-file><%s>' \
        "$(RUN)/settings.json" "$CS_HOOKS_DIR/unattended-policy.md"
}

# An unattended run of base@feat as the skill starts it: a git base, the
# brief, cs -spawn --unattended, then the spawn's own window opening the
# session, which takes the seed unasked. Prints the open's output.
_start_run() {
    local brief="$TEST_TMPDIR/brief.md" token
    create_test_session_with_git base > /dev/null
    _unattended_brief "$brief"
    _spawn_unattended base@feat "$brief" > /dev/null 2>&1 || { echo "cs -spawn --unattended failed"; return 1; }
    token=$(sed -n 1p "$CS_SESSIONS_ROOT/.spawn/base@feat.seed")
    CS_SPAWN_TOKEN="$token" "$CS_BIN" base@feat <<< "" 2>&1
}

# The task files of the run's queue, in queue order, one per line.
_queued_items() {
    local f
    for f in "$(WT)/.cs/local/queue"/*; do
        [ -f "$f" ] && cat "$f"
    done
}

# The conversation the session is bound to.
_bound_conversation() {
    sed -n 's/^claude_session_id:[[:space:]]*//p' "$(WT)/.cs/local/state" | tr -d '"'
}

# The prompt an open with no kick gives claude, as the stub records it: the
# session's color, applied again.
_color_prompt() {
    printf '</color %s>' "$(sed -n 's/^claude_session_color:[[:space:]]*//p' "$(WT)/.cs/local/state" | tr -d '"')"
}

# --- cs -spawn --unattended ---

# The seed is the one file cs -spawn publishes: the flag line sits just before
# the brief marker, so the launch that consumes the seed knows the brief is an
# unattended run's.
test_spawn_unattended_stages_the_brief_behind_the_flag() {
    local brief="$TEST_TMPDIR/brief.md" seed="$CS_SESSIONS_ROOT/.spawn/base@feat.seed" out
    _unattended_brief "$brief"
    out=$(_spawn_unattended base@feat "$brief" 2>&1) || { echo "  spawn failed: $out"; return 1; }
    assert_eq "base" "$(sed -n 2p "$seed")" "line 2 is the spawner" || return 1
    assert_eq "$UNATTENDED_MARK" "$(sed -n 3p "$seed")" "the flag is the line after the spawner" || return 1
    assert_eq "$SPAWN_MARK" "$(sed -n 4p "$seed")" "the brief marker follows the flag" || return 1
    assert_eq "$(cat "$brief")" "$(tail -n +5 "$seed")" "the brief follows verbatim" || return 1
    assert_output_contains "$out" "base@feat: an unattended run with 2 base task(s), 2 allowed command pattern(s), 1 sandbox host(s) and 1 sandbox folder(s)" \
        "the spawn says what it read from the brief" || return 1
}

# An unattended run is a feature of a base, briefed, and takes its tasks from
# the brief alone. A task line equal to the flag is refused like one equal to
# the brief marker.
test_spawn_unattended_needs_a_feature_name_a_brief_and_no_task() {
    local brief="$TEST_TMPDIR/brief.md" err
    _unattended_brief "$brief"
    err=$(CLAUDE_SESSION_NAME=base "$CS_BIN" -spawn worker --brief "$brief" --unattended 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended needs a feature name, <base>@<task>: worker" "$err" "a plain name is refused" || return 1
    err=$(CLAUDE_SESSION_NAME=base "$CS_BIN" -spawn base@feat --unattended 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended needs --brief <file>" "$err" "a run without a brief is refused" || return 1
    err=$(_spawn_unattended base@feat "$brief" --task "one more" 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended takes its tasks from the brief's ## Tasks; drop --task" "$err" "--task is refused" || return 1
    err=$(CLAUDE_SESSION_NAME=base "$CS_BIN" -spawn worker --task "$UNATTENDED_MARK" 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --task: '$UNATTENDED_MARK' marks a seed's unattended brief and cannot be a task" "$err" "the flag is not a task" || return 1
    _nothing_staged || { echo "  a refused spawn staged a seed"; return 1; }
}

# The run ends when its ## Done when items hold, so a brief with none could
# never end: refused, naming the section, with nothing staged.
test_spawn_unattended_refuses_a_brief_with_no_done_when_items() {
    local brief="$TEST_TMPDIR/brief.md" err
    _unattended_brief "$brief"
    awk '$0 == "- `true`" { print "  "; next } { print }' "$brief" > "$brief.cut" && mv "$brief.cut" "$brief"
    err=$(_spawn_unattended base@feat "$brief" 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended: $brief has no item under ## Done when; an unattended run ends when its items hold, one per line" \
        "$err" "an empty ## Done when is refused" || return 1
    _nothing_staged || { echo "  a refused spawn staged a seed"; return 1; }
}

# A ## Sandbox item is a host the run's shell may reach or a folder it may
# write; anything else would reach the settings as neither.
test_spawn_unattended_refuses_a_sandbox_item_that_is_no_host_or_folder() {
    local brief="$TEST_TMPDIR/brief.md" err
    _unattended_brief "$brief"
    awk '$0 == "## Tasks" { print "- https://example.com/docs"; print ""; } { print }' "$brief" > "$brief.cut" && mv "$brief.cut" "$brief"
    err=$(_spawn_unattended base@feat "$brief" 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended: the ## Sandbox item 'https://example.com/docs' in $brief is neither a host (example.com, *.example.com) nor a folder (/path, ~/path)" \
        "$err" "a URL is neither" || return 1
    _nothing_staged || { echo "  a refused spawn staged a seed"; return 1; }
}

# A run folder left for the name would hand its old state to the new run:
# cs -spawn --unattended refuses it, whatever the state says.
test_spawn_unattended_refuses_a_leftover_run_folder() {
    local brief="$TEST_TMPDIR/brief.md" run="$CS_SESSIONS_ROOT/.unattended/base@feat" err
    _unattended_brief "$brief"
    mkdir -p "$run"
    printf 'done\n' > "$run/state"
    err=$(_spawn_unattended base@feat "$brief" 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended: base@feat has a run folder left over at $run; remove it (cs -rm base@feat removes it with the session), then spawn again" \
        "$err" "a leftover folder is refused" || return 1
    _nothing_staged || { echo "  a refused spawn staged a seed"; return 1; }
}

# The run's files live outside the session, where a vault does not reach.
test_spawn_unattended_refuses_an_encrypted_base() {
    local brief="$TEST_TMPDIR/brief.md" base err
    _unattended_brief "$brief"
    base=$(create_test_session base)
    mkdir -p "$TEST_TMPDIR/vault/memory"
    rm -rf "$base/.cs/memory"
    ln -s "$TEST_TMPDIR/vault/memory" "$base/.cs/memory"
    err=$(_spawn_unattended base@feat "$brief" 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended: base is encrypted, and an unattended run keeps its files outside the session, where the vault does not reach" \
        "$err" "a vault link marks the base encrypted" || return 1
    _nothing_staged || { echo "  a refused spawn staged a seed"; return 1; }
}

# One run per base at a time: a run of another feature that is running or
# verifying, or one staged and not yet opened, refuses the spawn; a run that
# ended does not.
test_spawn_unattended_refuses_while_the_base_has_a_run_going() {
    local brief="$TEST_TMPDIR/brief.md" other="$CS_SESSIONS_ROOT/.unattended/base@other" err state
    _unattended_brief "$brief"
    mkdir -p "$other"
    for state in running verifying; do
        printf '%s\n' "$state" > "$other/state"
        err=$(_spawn_unattended base@feat "$brief" 2>&1 >/dev/null) && return 1
        assert_eq "Error: cs -spawn --unattended: base already has an unattended run going, base@other; one run per base at a time" \
            "$err" "a $state run refuses the spawn" || return 1
    done
    _nothing_staged || { echo "  a refused spawn staged a seed"; return 1; }
    printf 'done\n' > "$other/state"
    _spawn_unattended base@feat "$brief" >/dev/null 2>&1 || { echo "  a finished run of another feature refused the spawn"; return 1; }
    rm -rf "$CS_SESSIONS_ROOT/.spawn" "$other" "$TEST_TMPDIR/tmux.log"
    mkdir -p "$CS_SESSIONS_ROOT/.spawn"
    printf '%s\n' token base "$UNATTENDED_MARK" "$SPAWN_MARK" '# brief' > "$CS_SESSIONS_ROOT/.spawn/base@other.seed"
    err=$(_spawn_unattended base@feat "$brief" 2>&1 >/dev/null) && return 1
    assert_eq "Error: cs -spawn --unattended: base already has an unattended run going, base@other; one run per base at a time" \
        "$err" "a staged run refuses the spawn" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/base@feat.seed" "nothing staged for the refused name" || return 1
}

# --- the launch ---

# The spawn's own window writes the run's files before claude starts: the
# frozen brief, the settings, HEAD at the start, the notes folder, and the
# state last. The brief also reaches .cs/brief.md as every spawn brief does.
test_launch_writes_the_run_files_from_the_seed() {
    local out
    _deploy_rail_files
    _claude_records_its_args
    out=$(_start_run) || { echo "  $out"; return 1; }
    cmp -s "$TEST_TMPDIR/brief.md" "$(RUN)/brief.md" || { echo "  run/brief.md is not the spawned brief"; return 1; }
    cmp -s "$TEST_TMPDIR/brief.md" "$(WT)/.cs/brief.md" || { echo "  .cs/brief.md is not the spawned brief"; return 1; }
    assert_eq "running" "$(cat "$(RUN)/state")" "the run records running" || return 1
    assert_eq "$(git -C "$(WT)" rev-parse HEAD)" "$(cat "$(RUN)/start-sha")" "start-sha is HEAD at the start" || return 1
    [ -d "$(WT)/.cs/local/unattended/notes" ] || { echo "  no notes folder"; return 1; }
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/base@feat.seed" "the seed is spent" || return 1
}

# The queue holds one item for the goal and one per base task, in the
# brief's order, and the kick sends no reply instruction: the run mails its
# own outcome.
test_launch_queues_the_goal_then_each_base_task() {
    local out uuid
    _deploy_rail_files
    _claude_records_its_args
    out=$(_start_run) || { echo "  $out"; return 1; }
    assert_eq "Work the goal in .cs/brief.md until every item under its ## Done when holds.
7: tidy the README
9: fix the flaky test" "$(_queued_items)" "the goal, then each base task" || return 1
    assert_eq "armed" "$(cat "$(WT)/.cs/local/queue.state")" "the queue is armed" || return 1
    uuid=$(_bound_conversation)
    assert_eq "$(_rails)<--name><base+feat><--session-id><$uuid><Your brief is .cs/brief.md: read it first. Your walk-away queue is armed with 3 task(s); begin.>" \
        "$(cat "$TEST_TMPDIR/claude-args")" "claude starts once, with the rails and the kick" || return 1
}

# The settings name the guard on the three events it answers, with the run
# and the session it guards, and the sandbox: GitHub denied, the brief's
# hosts allowed and nothing else, its folders writable, and one bare wh call
# let out.
test_shipped_settings_hold_the_guard_and_the_sandbox() {
    local out run wt guard expected
    _deploy_rail_files
    _claude_records_its_args
    out=$(_start_run) || { echo "  $out"; return 1; }
    run=$(RUN) wt=$(WT) guard="$CS_HOOKS_DIR/unattended-guard.sh"
    assert_eq '["wh *"]' "$(jq -c .sandbox.excludedCommands "$run/settings.json")" "wh * is the one excluded command" || return 1
    expected=$(jq -S -n --arg npm "$HOME/.npm" '{
        enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false,
        autoAllowBashIfSandboxed: true, excludedCommands: ["wh *"],
        network: {strictAllowlist: true, allowedDomains: ["registry.npmjs.org"],
                  deniedDomains: ["github.com", "*.github.com"]},
        filesystem: {allowWrite: [$npm]}}')
    assert_eq "$expected" "$(jq -S .sandbox "$run/settings.json")" "the sandbox block" || return 1
    expected=$(jq -S -n --arg pre "'$guard' pre '$run' '$wt'" --arg perm "'$guard' perm '$run' '$wt'" \
        --arg post "'$guard' post '$run' '$wt'" '{
        PreToolUse: [{matcher: "Bash|Write|Edit", hooks: [{type: "command", command: $pre, timeout: 10}]}],
        PermissionRequest: [{matcher: "", hooks: [{type: "command", command: $perm, timeout: 10}]}],
        PostToolUse: [{matcher: "", hooks: [{type: "command", command: $post, timeout: 5}]}]}')
    assert_eq "$expected" "$(jq -S .hooks "$run/settings.json")" "the guard's hook entries" || return 1
    assert_eq "hooks,sandbox" "$(jq -r 'keys | join(",")' "$run/settings.json")" "nothing else in the settings" || return 1
}

# Every start of the session while the run is running or verifying carries
# the rails, whichever way claude starts: a resume, and the fresh
# conversation a declined resume rebinds to. Once the run has ended, claude
# starts as in any session.
test_every_start_of_a_going_run_carries_the_rails() {
    local out line rails
    _deploy_rail_files
    _claude_records_its_args
    out=$(_start_run) || { echo "  $out"; return 1; }
    rails=$(_rails)
    : > "$TEST_TMPDIR/claude-args"
    "$CS_BIN" base@feat <<< "" > /dev/null 2>&1 || { echo "  the resume failed"; return 1; }
    line=$(cat "$TEST_TMPDIR/claude-args")
    assert_eq "$rails<--name><base+feat><--resume><$(_bound_conversation)>$(_color_prompt)" "$line" "a resume carries the rails" || return 1
    printf 'verifying\n' > "$(RUN)/state"
    : > "$TEST_TMPDIR/claude-args"
    "$CS_BIN" base@feat <<< "n" > /dev/null 2>&1 || { echo "  the fresh start failed"; return 1; }
    line=$(cat "$TEST_TMPDIR/claude-args")
    assert_eq "$rails<--name><base+feat><--session-id><$(_bound_conversation)>$(_color_prompt)" "$line" "a declined resume's fresh start carries them while verifying" || return 1
    printf 'done\n' > "$(RUN)/state"
    : > "$TEST_TMPDIR/claude-args"
    "$CS_BIN" base@feat <<< "" > /dev/null 2>&1 || { echo "  the resume after the run failed"; return 1; }
    line=$(cat "$TEST_TMPDIR/claude-args")
    assert_eq "<cap=><--name><base+feat><--resume><$(_bound_conversation)>$(_color_prompt)" "$line" "an ended run adds nothing" || return 1
}

# A going run whose settings, guard or policy is gone would start claude in
# bypassPermissions with no guard: the open stops, naming the file, and
# claude never starts.
test_a_going_run_missing_a_rail_file_does_not_start() {
    local out err file
    _deploy_rail_files
    _claude_records_its_args
    out=$(_start_run) || { echo "  $out"; return 1; }
    for file in "$(RUN)/settings.json" "$CS_HOOKS_DIR/unattended-guard.sh" "$CS_HOOKS_DIR/unattended-policy.md"; do
        mv "$file" "$file.aside"
        : > "$TEST_TMPDIR/claude-args"
        err=$("$CS_BIN" base@feat <<< "" 2>&1 >/dev/null) && { echo "  the open went on without $file"; return 1; }
        assert_eq "Error: base@feat: the unattended run is running, and its file $file is missing, so claude would start without the run's rails. Restore it, or write parked into $(RUN)/state to end the run, then reopen." \
            "$(printf '%s\n' "$err" | tail -1)" "the open names the missing file" || return 1
        assert_eq "" "$(cat "$TEST_TMPDIR/claude-args")" "claude never starts" || return 1
        mv "$file.aside" "$file"
    done
}

# The seed waits for an open that can guard the run: with the guard or the
# policy not deployed, nothing is written or queued, and the seed stays
# staged for the next open.
test_an_unattended_seed_waits_for_the_guard_and_the_policy() {
    local err
    _claude_records_its_args
    mkdir -p "$CS_HOOKS_DIR"
    printf 'the policy\n' > "$CS_HOOKS_DIR/unattended-policy.md"
    err=$(_start_run) && { echo "  the open went on with no guard deployed"; return 1; }
    assert_eq "Error: base@feat: the spawn seed starts an unattended run, and its guard is not deployed at $CS_HOOKS_DIR/unattended-guard.sh; run install.sh, then reopen (seed kept)" \
        "$(printf '%s\n' "$err" | tail -1)" "the open names the missing guard" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.spawn/base@feat.seed" "the seed stays staged" || return 1
    assert_not_exists "$(RUN)" "no run folder" || return 1
    assert_eq "" "$(_queued_items)" "nothing queued" || return 1
    assert_not_exists "$TEST_TMPDIR/claude-args" "claude never starts" || return 1
}

# claude remote-control serves the session with none of the run's rails, so
# --remote is refused while the run is going.
test_remote_is_refused_while_the_run_is_going() {
    local out err
    _deploy_rail_files
    _claude_records_its_args
    out=$(_start_run) || { echo "  $out"; return 1; }
    : > "$TEST_TMPDIR/claude-args"
    err=$("$CS_BIN" base@feat --remote < /dev/null 2>&1 >/dev/null) && { echo "  --remote served a going run"; return 1; }
    assert_eq "Error: cs base@feat --remote: an unattended run is going in this session, and remote-control would serve it without the run's rails. Open it with cs base@feat." \
        "$err" "--remote is refused" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/claude-args")" "nothing starts" || return 1
}

run_test test_spawn_unattended_stages_the_brief_behind_the_flag
run_test test_spawn_unattended_needs_a_feature_name_a_brief_and_no_task
run_test test_spawn_unattended_refuses_a_brief_with_no_done_when_items
run_test test_spawn_unattended_refuses_a_sandbox_item_that_is_no_host_or_folder
run_test test_spawn_unattended_refuses_a_leftover_run_folder
run_test test_spawn_unattended_refuses_an_encrypted_base
run_test test_spawn_unattended_refuses_while_the_base_has_a_run_going
run_test test_launch_writes_the_run_files_from_the_seed
run_test test_launch_queues_the_goal_then_each_base_task
run_test test_shipped_settings_hold_the_guard_and_the_sandbox
run_test test_every_start_of_a_going_run_carries_the_rails
run_test test_a_going_run_missing_a_rail_file_does_not_start
run_test test_an_unattended_seed_waits_for_the_guard_and_the_policy
run_test test_remote_is_refused_while_the_run_is_going

report_results
