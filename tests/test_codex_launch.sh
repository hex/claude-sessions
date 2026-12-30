#!/usr/bin/env bash
# ABOUTME: Tests for cs <name> --codex: opening, resuming and refusing a session in Codex,
# ABOUTME: with a fake codex that records its arguments and the variables cs gave it.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

UUID_A="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
UUID_B="bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"

# A machine with a fake codex first on PATH, its config dir, no claude and a
# tmux that only records its calls. The fake keeps each run in a folder of
# its own, $FAKE_CODEX/<n>: args (one argument a line), vars (the variables
# below that are set), cwd, and lock (its parent's pid, then the pid in the
# session lock). Then it reads $FAKE_CODEX/then, when a test wrote one, as its
# own code: what happens in the conversation, and the status codex ends with.
_codex_machine() {
    export FAKE_CODEX="$TEST_TMPDIR/codex-runs"
    mkdir -p "$FAKE_CODEX" "$TEST_TMPDIR/bin" "$HOME/.codex"
    cat > "$TEST_TMPDIR/bin/codex" <<'FAKE'
#!/bin/bash
n=1
while [ -d "$FAKE_CODEX/$n" ]; do n=$((n + 1)); done
run="$FAKE_CODEX/$n"
mkdir "$run"
printf '%s\n' "$@" > "$run/args"
for name in CS_AGENT CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_SECRETS_SESSION \
    CLAUDE_PID CLAUDE_CODE_SESSION_ID CS_CLAUDE_SESSION_ID; do
    [ -z "${!name+set}" ] || printf '%s=%s\n' "$name" "${!name}"
done > "$run/vars"
pwd > "$run/cwd"
printf '%s %s\n' "$PPID" "$(cat "$CLAUDE_SESSION_META_DIR/session.lock")" > "$run/lock"
[ ! -f "$FAKE_CODEX/then" ] || . "$FAKE_CODEX/then"
FAKE
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$TEST_TMPDIR/tmux.log" > "$TEST_TMPDIR/bin/fake-tmux"
    chmod +x "$TEST_TMPDIR/bin/codex" "$TEST_TMPDIR/bin/fake-tmux"
    export PATH="$TEST_TMPDIR/bin:$PATH" CS_TMUX_BIN="$TEST_TMPDIR/bin/fake-tmux"
    export CLAUDE_CODE_BIN="claude-is-not-installed"
}

# Runs cs with the given arguments and standard input: its output without
# colours in $OUT, its status in $RC.
_cs() {  # cs args...
    RC=0
    OUT=$("$CS_BIN" "$@" 2>&1) || RC=$?
    OUT=$(sed $'s/\033\\[[0-9;]*m//g' <<< "$OUT")
}

# What the fake recorded in its <n>th run, nothing when it had none.
_run_file() {  # n, args|vars|cwd|lock
    cat "$FAKE_CODEX/$1/$2" 2>/dev/null || true
}

# The value of a -c option is TOML: a quote or a backslash of the session's
# path must reach Codex escaped, or its shell commands get another folder.
test_codex_gets_the_session_as_toml_values() {
    _codex_machine
    local root
    root=$(cd "$TEST_TMPDIR" && pwd -P)
    mkdir "$root/my \"odd\" c\\d"
    ( cd "$root/my \"odd\" c\\d" && "$CS_BIN" -adopt odd ) > "$TEST_TMPDIR/adopt.out" 2>&1 \
        || { cat "$TEST_TMPDIR/adopt.out"; return 1; }
    _cs odd --codex < /dev/null
    assert_eq "--profile
cs
-c
shell_environment_policy.set.CS_AGENT=\"codex\"
-c
shell_environment_policy.set.CLAUDE_SESSION_NAME=\"odd\"
-c
shell_environment_policy.set.CLAUDE_SESSION_DIR=\"$root/my \\\"odd\\\" c\\\\d\"
-c
shell_environment_policy.set.CLAUDE_SESSION_META_DIR=\"$root/my \\\"odd\\\" c\\\\d/.cs\"" \
        "$(_run_file 1 args)" "codex's arguments" || { printf '%s\n' "$OUT"; return 1; }
}

# One -c option of codex, as cs passes a variable to its shell commands: the
# option and its value, a line each.
_set_option() {  # variable, value without quotes or backslashes
    printf -- '-c\nshell_environment_policy.set.%s="%s"\n' "$1" "$2"
}

# codex's options for a session, a line each, as Codex's own usage takes them.
_options() {  # name, dir, [base]
    printf -- '--profile\ncs\n'
    _set_option CS_AGENT codex
    _set_option CLAUDE_SESSION_NAME "$1"
    _set_option CLAUDE_SESSION_DIR "$2"
    _set_option CLAUDE_SESSION_META_DIR "$2/.cs"
    [ -z "${3:-}" ] || _set_option CS_SECRETS_SESSION "$3"
}

# The value of a key in a session's machine-local state, empty without one.
_state() {  # dir, key
    sed -n "s/^$2: //p" "$1/.cs/local/state"
}

# A new session, opened from a shell of a claude of another session: codex
# gets this session alone. No Claude conversation is recorded, since none ran
# and the next plain open would ask to continue it.
test_codex_opens_a_session_it_creates() {
    _codex_machine
    local dir="$CS_SESSIONS_ROOT/fresh" parent="" lock=""
    CLAUDE_PID=4242 CLAUDE_CODE_SESSION_ID="$UUID_A" CS_CLAUDE_SESSION_ID="$UUID_A" _cs fresh --codex < /dev/null
    assert_eq 0 "$RC" "codex's status is cs's" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq "$(_options fresh "$dir")" "$(_run_file 1 args)" "a fresh start" || return 1
    assert_eq "CS_AGENT=codex
CLAUDE_SESSION_NAME=fresh
CLAUDE_SESSION_DIR=$dir
CLAUDE_SESSION_META_DIR=$dir/.cs" "$(_run_file 1 vars)" "codex's variables" || return 1
    assert_eq "$dir" "$(_run_file 1 cwd)" "codex's folder" || return 1
    read -r parent lock < "$FAKE_CODEX/1/lock" || return 1
    [ -n "$parent" ] || { echo "  FAIL: the fake recorded no parent"; return 1; }
    assert_eq "$parent" "$lock" "the session lock names cs, codex's parent" || return 1
    assert_not_exists "$dir/.cs/session.lock" "the lock goes when codex ends" || return 1
    assert_file_contains "$HOME/.codex/cs.config.toml" 'codex-hook.sh' "the profile holds cs's hooks" || return 1
    [ -n "$(_state "$dir" claude_session_color)" ] || { echo "  FAIL: the state holds no key this test can read"; return 1; }
    assert_eq "" "$(_state "$dir" claude_session_id)" "no Claude conversation is recorded" || return 1
}

# A feature's secrets are its base's, so codex's shell commands get that name.
test_codex_opens_a_feature_it_creates() {
    _codex_machine
    create_test_session_with_git base > /dev/null
    local dir="$CS_SESSIONS_ROOT/base@fix"
    _cs base@fix --codex < /dev/null
    assert_eq "$(_options base@fix "$dir" base)" "$(_run_file 1 args)" "a fresh start of a feature" \
        || { printf '%s\n' "$OUT"; return 1; }
    [ -n "$(_state "$dir" cs_base)" ] || { echo "  FAIL: the state holds no key this test can read"; return 1; }
    assert_eq "" "$(_state "$dir" claude_session_id)" "no Claude conversation is recorded" || return 1
}

# Codex's hook records the conversation from the variables cs gives codex, and
# the next open resumes that one: the seam between the two parts.
test_codex_resumes_the_conversation_its_hook_recorded() {
    _codex_machine
    local dir="$CS_SESSIONS_ROOT/seam" id="01a2c63b-51cd-7163-83fc-d038c6ce70fe"
    cat > "$FAKE_CODEX/then" <<'THEN'
jq --arg dir "$PWD" '.cwd = $dir' "$FAKE_CODEX/payload" | "$FAKE_CODEX/codex-hook" session-start > "$run/hook"
THEN
    ln -s "$SCRIPT_DIR/fixtures/codex-hook/session-start-startup.json" "$FAKE_CODEX/payload"
    printf '#!/bin/sh\nexec "%s/../hooks/codex-hook.sh" "$@"\n' "$SCRIPT_DIR" > "$FAKE_CODEX/codex-hook"
    chmod +x "$FAKE_CODEX/codex-hook"
    _cs seam --codex < /dev/null
    assert_eq "$id" "$(_state "$dir" codex_session_id)" "the hook records the conversation" \
        || { printf '%s\n' "$OUT"; return 1; }
    rm "$FAKE_CODEX/then"
    _cs seam --codex --resume < /dev/null
    assert_eq "resume
$(_options seam "$dir")
$id" "$(_run_file 2 args)" "the next open resumes it" || { printf '%s\n' "$OUT"; return 1; }
}

# The ask takes the keys the one before a Claude conversation takes.
test_codex_asks_before_it_resumes() {
    _codex_machine
    local dir row key bytes want
    dir=$(create_test_session_with_git asked)
    echo "codex_session_id: $UUID_A" > "$dir/.cs/local/state"
    for row in 'Enter|\n|resume' 'y|y|resume' 'n|n|fresh' 'Esc|\033|leave' 'EOF||leave'; do
        IFS='|' read -r key bytes want <<< "$row"
        case "$want" in
            resume) want="0:resume
$(_options asked "$dir")
$UUID_A" ;;
            fresh) want="0:$(_options asked "$dir")" ;;
            leave) want="130:" ;;
        esac
        rm -rf "$FAKE_CODEX/1"
        printf "$bytes" > "$TEST_TMPDIR/keys"
        _cs asked --codex < "$TEST_TMPDIR/keys"
        assert_eq "$want" "$RC:$(_run_file 1 args)" "$key at the ask" || { printf '%s\n' "$OUT"; return 1; }
        assert_output_contains "$OUT" '^Continue previous Codex conversation? \[Y/n\]' "$key is asked for" || return 1
    done
}

# The id goes onto codex's command line, and a state file can hold anything.
test_codex_ignores_an_id_that_is_no_uuid() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git odd-id)
    echo "codex_session_id: --yolo" > "$dir/.cs/local/state"
    _cs odd-id --codex --resume < /dev/null
    assert_eq "ignoring codex_session_id in .cs/local/state: not a UUID, so it names no conversation" \
        "$(grep codex_session_id <<< "$OUT")" "cs says what it ignores" || return 1
    assert_eq "$(_options odd-id "$dir")" "$(_run_file 1 args)" "a fresh start" || return 1
}

# codex resume ends with 1 at once for an id it has no conversation for. Any
# other status is the conversation's own end.
test_codex_starts_fresh_when_it_does_not_know_the_id() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git gone)
    echo "codex_session_id: $UUID_A" > "$dir/.cs/local/state"
    echo '[ "$1" != resume ] || exit "$(cat "$FAKE_CODEX/status")"' > "$FAKE_CODEX/then"
    echo 2 > "$FAKE_CODEX/status"
    _cs gone --codex --resume < /dev/null
    assert_eq "2:" "$RC:$(_run_file 2 args)" "status 2 is cs's own, and nothing starts after it" || return 1
    rm -rf "$FAKE_CODEX/1"
    echo 1 > "$FAKE_CODEX/status"
    _cs gone --codex --resume < /dev/null
    assert_eq "resume" "$(_run_file 1 args | head -1)" "the resume was tried" || return 1
    assert_eq "0:$(_options gone "$dir")" "$RC:$(_run_file 2 args)" "a fresh start after status 1" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq "Codex has no conversation $UUID_A. Starting fresh..." "$(grep "$UUID_A" <<< "$OUT")" "one line names the id" || return 1
}

run_test test_codex_gets_the_session_as_toml_values
run_test test_codex_opens_a_session_it_creates
run_test test_codex_opens_a_feature_it_creates
run_test test_codex_resumes_the_conversation_its_hook_recorded
run_test test_codex_asks_before_it_resumes
run_test test_codex_ignores_an_id_that_is_no_uuid
run_test test_codex_starts_fresh_when_it_does_not_know_the_id

report_results
