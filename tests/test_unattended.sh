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
    # The launch names the guard and the policy where install.sh deploys
    # them; here that is the checkout's hooks/.
    export CS_HOOKS_DIR="$HOOKS_DIR"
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
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_HOOKS_DIR CS_TMUX_BIN 2>/dev/null || true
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

run_test test_spawn_unattended_stages_the_brief_behind_the_flag
run_test test_spawn_unattended_needs_a_feature_name_a_brief_and_no_task
run_test test_spawn_unattended_refuses_a_brief_with_no_done_when_items
run_test test_spawn_unattended_refuses_a_sandbox_item_that_is_no_host_or_folder
run_test test_spawn_unattended_refuses_a_leftover_run_folder
run_test test_spawn_unattended_refuses_an_encrypted_base
run_test test_spawn_unattended_refuses_while_the_base_has_a_run_going

report_results
