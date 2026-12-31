#!/usr/bin/env bash
# ABOUTME: Tests for cs <name> --codex: opening, resuming and refusing a session in Codex,
# ABOUTME: with a fake codex that records its arguments and the variables cs gave it.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

UUID_A="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
UUID_B="bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
UUID_C="cccccccc-cccc-4ccc-8ccc-cccccccccccc"

HOLDER=""
teardown() {
    [ -z "$HOLDER" ] || { kill "$HOLDER"; wait "$HOLDER"; } 2>/dev/null || true
    HOLDER=""
    [ -z "${TEST_TMPDIR:-}" ] || rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR CS_NO_UPDATE_CHECK CS_NO_ITERM2
}

# A machine with a fake codex first on PATH, its config dir, no claude and a
# tmux that only records its calls. The fake keeps each run in a folder of
# its own, $FAKE_CODEX/<n>: args (one argument a line), vars (the variables
# below that are set), cwd, and lock (its parent's pid, then the pid in
# codex's lock). Then it reads $FAKE_CODEX/then, when a test wrote one, as its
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
printf '%s %s\n' "$PPID" "$(cat "$CLAUDE_SESSION_META_DIR/local/codex.lock")" > "$run/lock"
[ ! -f "$FAKE_CODEX/then" ] || . "$FAKE_CODEX/then"
FAKE
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$TEST_TMPDIR/tmux.log" > "$TEST_TMPDIR/bin/fake-tmux"
    chmod +x "$TEST_TMPDIR/bin/codex" "$TEST_TMPDIR/bin/fake-tmux"
    export PATH="$TEST_TMPDIR/bin:$PATH" CS_TMUX_BIN="$TEST_TMPDIR/bin/fake-tmux"
    export CLAUDE_CODE_BIN="claude-is-not-installed"
    # cs passes them on to codex where they are set.
    unset CS_SECRETS_BACKEND CS_PLATFORM_OVERRIDE
}

# Runs cs with the given arguments and standard input: its output without
# colours in $OUT, its status in $RC.
_cs() {  # cs args...
    RC=0
    OUT=$("$CS_BIN" "$@" 2>&1) || RC=$?
    OUT=$(sed $'s/\033\\[[0-9;]*m//g' <<< "$OUT")
}

# What the fake recorded in its <n>th run, nothing when it had none. cs's pid
# is another at every run: where the arguments name codex's own parent, they
# read PARENT.
_run_file() {  # n, args|vars|cwd|lock
    local parent=""
    [ ! -f "$FAKE_CODEX/$1/lock" ] || read -r parent _ < "$FAKE_CODEX/$1/lock"
    sed "s/CS_LEAD_PID=\"$parent\"/CS_LEAD_PID=\"PARENT\"/" "$FAKE_CODEX/$1/$2" 2>/dev/null || true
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
shell_environment_policy.set.CLAUDE_SESSION_META_DIR=\"$root/my \\\"odd\\\" c\\\\d/.cs\"
-c
shell_environment_policy.set.CS_LEAD_PID=\"PARENT\"
-c
shell_environment_policy.set.CS_SESSIONS_ROOT=\"$CS_SESSIONS_ROOT\"" \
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
    _set_option CS_LEAD_PID PARENT
    _set_option CS_SESSIONS_ROOT "$CS_SESSIONS_ROOT"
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
    assert_eq "$parent" "$lock" "codex's lock names cs, codex's parent" || return 1
    assert_not_exists "$dir/.cs/local/codex.lock" "the lock goes when codex ends" || return 1
    assert_not_exists "$dir/.cs/session.lock" "claude's was never taken" || return 1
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

# An interrupt during the create ends cs once the feature is there, and leaves
# it: no Claude conversation is recorded in that one either. SIGINT is reset to
# its default first: run_all.sh runs a suite as a background job, which starts
# with SIGINT ignored, and a shell cannot undo that.
test_codex_records_no_conversation_in_an_interrupted_create() {
    _codex_machine
    local base dir="$CS_SESSIONS_ROOT/base@cut"
    base=$(create_test_session_with_git base)
    printf '#!/bin/sh\nkill -INT "$(cat "%s")"\n' "$TEST_TMPDIR/cs.pid" > "$base/.git/hooks/post-checkout"
    chmod +x "$base/.git/hooks/post-checkout"
    RC=0
    OUT=$(perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or exit 127' sh -c 'echo $$ > "$1"; shift; exec "$@"' - "$TEST_TMPDIR/cs.pid" "$CS_BIN" base@cut --codex 2>&1 < /dev/null) || RC=$?
    assert_eq 130 "$RC" "cs ends as interrupted" || { printf '%s\n' "$OUT"; return 1; }
    assert_not_exists "$FAKE_CODEX/1" "codex must not start" || return 1
    assert_eq base "$(_state "$dir" cs_base)" "the feature stays" || return 1
    assert_eq "" "$(_state "$dir" claude_session_id)" "no Claude conversation is recorded" || return 1
}

# Where secrets are kept and who the actor is can come from the shell cs was
# started in. Codex's shell commands go by the same, and a password stays off
# the command line.
test_codex_gets_the_overrides_for_secrets_and_actor() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git overrides)
    CS_SECRETS_BACKEND=encrypted CS_PLATFORM_OVERRIDE=linux CS_ACTOR=jane.roe@example.com \
        CS_SECRETS_PASSWORD=never-an-argument _cs overrides --codex < /dev/null
    assert_eq "$(_options overrides "$dir")
$(_set_option CS_SECRETS_BACKEND encrypted)
$(_set_option CS_PLATFORM_OVERRIDE linux)
$(_set_option CS_ACTOR jane.roe@example.com)" "$(_run_file 1 args)" "codex's arguments" || { printf '%s\n' "$OUT"; return 1; }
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
    assert_eq "" "$(_state "$dir" claude_session_id)" "still no Claude conversation" || return 1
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

# codex resume ends with 1 within seconds for an id it has no conversation for,
# four of them on a busy machine. Any other status, and a 1 that took ten, is
# the conversation's own end.
test_codex_starts_fresh_when_it_does_not_know_the_id() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git gone)
    echo "codex_session_id: $UUID_A" > "$dir/.cs/local/state"
    echo '[ "$1" != resume ] || { sleep "$(cat "$FAKE_CODEX/wait")"; exit "$(cat "$FAKE_CODEX/status")"; }' > "$FAKE_CODEX/then"
    echo 0 > "$FAKE_CODEX/wait"
    echo 2 > "$FAKE_CODEX/status"
    _cs gone --codex --resume < /dev/null
    assert_eq "2:" "$RC:$(_run_file 2 args)" "status 2 is cs's own, and nothing starts after it" || return 1
    rm -rf "$FAKE_CODEX/1"
    echo 10 > "$FAKE_CODEX/wait"
    echo 1 > "$FAKE_CODEX/status"
    _cs gone --codex --resume < /dev/null
    assert_eq "1:" "$RC:$(_run_file 2 args)" "status 1 after ten seconds is cs's own too" || return 1
    rm -rf "$FAKE_CODEX/1"
    echo 4 > "$FAKE_CODEX/wait"
    echo 1 > "$FAKE_CODEX/status"
    _cs gone --codex --resume < /dev/null
    assert_eq "resume" "$(_run_file 1 args | head -1)" "the resume was tried" || return 1
    assert_eq "0:$(_options gone "$dir")" "$RC:$(_run_file 2 args)" "a fresh start after status 1" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq "Codex could not resume conversation $UUID_A. Starting fresh..." "$(grep "$UUID_A" <<< "$OUT")" "one line names the id" || return 1
}

# cs -msg --codex goes by the conversation on record. A resume is one from its
# start; a fresh conversation has no id until its first prompt. A codex that
# ends without a word, as a killed one does, leaves its requests to cs.
test_cs_records_the_conversation_and_ends_its_requests() {
    _codex_machine
    local dir parent
    dir=$(create_test_session_with_git talk)
    echo "codex_session_id: $UUID_A" > "$dir/.cs/local/state"
    cat > "$FAKE_CODEX/then" <<'THEN'
cat .cs/local/codex-conversation > "$run/talk" 2>/dev/null || echo none > "$run/talk"
[ "$1" != resume ] || exit 1
mkdir -p .cs/local/codex-requests
printf '{"id":"1-1-1","thread":"a1b2c3","conversation":"c","turn":"t","closed":false}\n' > .cs/local/codex-requests/1-1-1.json
THEN
    _cs talk --codex --resume < /dev/null
    read -r parent _ < "$FAKE_CODEX/1/lock"
    assert_eq "$parent $UUID_A" "$(_run_file 1 talk)" "the conversation resumed" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq none "$(_run_file 2 talk)" "a fresh conversation has none" || return 1
    assert_eq "codex:talk|talk|a1b2c3|Codex closed before it answered this request." \
        "$(jq -r '[.from, .to, .thread, .body] | join("|")' "$dir"/.cs/local/mail/new/*.json | sed 's/request\. .*/request./')" "Claude is told" || return 1
    assert_eq "" "$(ls "$dir/.cs/local/codex-requests")" "the request is over" || return 1
}

# Another codex can take the seat with --force while this open waits at its
# question. The record is that codex's then, whatever the answer is.
test_an_open_that_lost_its_seat_leaves_the_record() {
    _codex_machine
    local dir key out="$TEST_TMPDIR/out" holder
    dir=$(create_test_session_with_git lost-seat)
    echo "codex_session_id: $UUID_A" > "$dir/.cs/local/state"
    sleep 60 &
    holder=$!
    for key in y n; do
        : > "$out"
        rm -f "$dir/.cs/local/codex.lock"
        {
            for _ in $(seq 100); do
                ! grep -q 'Continue previous' "$out" || break
                sleep 0.1
            done
            echo "$holder" > "$dir/.cs/local/codex.lock"
            echo "$holder theirs" > "$dir/.cs/local/codex-conversation"
            printf '%s' "$key"
        } | "$CS_BIN" lost-seat --codex > "$out" 2>&1
        assert_eq "$holder theirs" "$(cat "$dir/.cs/local/codex-conversation" 2>&1)" "$key at the ask" || { cat "$out"; kill "$holder"; return 1; }
    done
    kill "$holder"
}

# A request that a turn has taken, as Codex's hook leaves its record. Run in the
# session's folder.
_request_of() {  # id, pid of the cs whose codex took it
    mkdir -p .cs/local/codex-requests
    printf '{"id":"%s","thread":"a1b2c3","conversation":"%s","turn":"t","owner":"%s","closed":false}\n' \
        "$1" "$UUID_A" "$2" > ".cs/local/codex-requests/$1.json"
}

# <id>:<body> of each mail Claude has in the session, without its advice.
_told() {  # dir
    local f
    for f in "$1"/.cs/local/mail/new/*.json; do
        [ ! -f "$f" ] || jq -r '"\(.in_reply_to):\(.body)"' "$f" | sed 's/request\. .*/request./'
    done
}

# --force takes the seat of a codex that runs on. The open that took it ends
# none of that codex's requests, neither when it is left at its question nor
# when its own codex ends.
test_a_forced_open_leaves_the_requests_of_the_codex_that_runs() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git forced)
    echo "codex_session_id: $UUID_A" > "$dir/.cs/local/state"
    sleep 60 &
    HOLDER=$!
    echo "$HOLDER" > "$dir/.cs/local/codex.lock"
    (cd "$dir" && _request_of 1-1-1 "$HOLDER" && _request_of 1-1-2 99999999) || return 1
    printf '\033' > "$TEST_TMPDIR/keys"
    _cs forced --codex --force < "$TEST_TMPDIR/keys"
    assert_eq "130:" "$RC:$(_run_file 1 args)" "no codex started" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq "" "$(_told "$dir")" "so none ended" || return 1
    echo "$HOLDER" > "$dir/.cs/local/codex.lock"
    _cs forced --codex --force --resume < /dev/null
    assert_eq "0:resume" "$RC:$(_run_file 1 args | head -1)" "a second codex ran" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq "1-1-2:Codex closed before it answered this request." "$(_told "$dir")" "the one of a codex that is gone ended" || return 1
    assert_eq "1-1-1.json" "$(ls "$dir/.cs/local/codex-requests")" "the one that is worked on stays" || return 1
}

# The codex that lost its seat was killed: Claude hears it from its cs, while
# the codex in the seat works on.
test_an_open_that_lost_its_seat_ends_its_own_requests() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git displaced)
    sleep 60 &
    HOLDER=$!
    {
        declare -f _request_of
        printf 'UUID_A=%s\n_request_of 1-1-1 "$PPID"\n_request_of 1-1-2 %s\n' "$UUID_A" "$HOLDER"
        printf 'echo %s > .cs/local/codex.lock\necho %s %s > .cs/local/codex-conversation\nexit 137\n' "$HOLDER" "$HOLDER" "$UUID_B"
    } > "$FAKE_CODEX/then"
    _cs displaced --codex < /dev/null
    assert_eq 137 "$RC" "codex was killed" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq "1-1-1:Codex closed before it answered this request." "$(_told "$dir")" "its own request ended" || return 1
    assert_eq "1-1-2.json" "$(ls "$dir/.cs/local/codex-requests")" "the other's stays" || return 1
}

# cs -rm --force can remove the session under a running codex: cs then ends
# with codex's status, starts nothing and does not build the folder again.
test_codex_leaves_when_its_session_was_removed() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git removed)
    echo "codex_session_id: $UUID_A" > "$dir/.cs/local/state"
    echo 'rm -rf "$CLAUDE_SESSION_DIR"; exit 1' > "$FAKE_CODEX/then"
    _cs removed --codex --resume < /dev/null
    assert_eq "resume" "$(_run_file 1 args | head -1)" "the resume was tried" || return 1
    assert_eq "1:" "$RC:$(_run_file 2 args)" "no fresh start in a folder that is gone" || return 1
    assert_not_exists "$dir" "the session stays removed" || return 1
}

# A session with a Claude conversation and an armed rotation in it: the
# recorded id, its transcript, the handoff and the marker. Copies go to
# $TEST_TMPDIR/before for _claude_side_unchanged.
_session_mid_rotation() {  # name
    local dir proj
    dir=$(create_test_session_with_git "$1")
    proj="$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$dir")"
    mkdir -p "$dir/.cs/handoffs" "$proj" "$TEST_TMPDIR/before"
    printf -- '---\nparent: %s\ncreated: 2026-07-16T10:00:00Z\npurpose: test rotation\nstatus: unconsumed\n---\n\n## 7. Next Step\nContinue.\n' \
        "$UUID_A" > "$dir/.cs/handoffs/2026-07-16-test.md"
    printf '2026-07-16-test.md\n' > "$dir/.cs/local/pending-handoff"
    printf '{"type":"user","message":{"role":"user","content":"start"}}\n' > "$proj/$UUID_A.jsonl"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$dir/.cs/local/state"
    cp "$dir/.cs/handoffs/2026-07-16-test.md" "$dir/.cs/local/pending-handoff" "$proj/$UUID_A.jsonl" "$TEST_TMPDIR/before/"
}

_claude_side_unchanged() {  # name
    local dir="$CS_SESSIONS_ROOT/$1" before="$TEST_TMPDIR/before"
    assert_eq "$UUID_A" "$(_state "$dir" claude_session_id)" "the recorded Claude conversation" || return 1
    cmp "$before/2026-07-16-test.md" "$dir/.cs/handoffs/2026-07-16-test.md" || { echo "  FAIL: the handoff changed"; return 1; }
    cmp "$before/pending-handoff" "$dir/.cs/local/pending-handoff" || { echo "  FAIL: the marker changed"; return 1; }
    cmp "$before/$UUID_A.jsonl" "$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$dir")/$UUID_A.jsonl" \
        || { echo "  FAIL: the transcript changed"; return 1; }
}

test_codex_leaves_a_pending_rotation_to_claude() {
    _codex_machine
    _session_mid_rotation both
    _cs both --codex < /dev/null
    assert_eq "$(_options both "$CS_SESSIONS_ROOT/both")" "$(_run_file 1 args)" "a fresh Codex conversation, unasked" || return 1
    _claude_side_unchanged both || return 1
    assert_eq "A rotation handoff is pending. It waits for the next open in Claude Code: cs both" \
        "$(grep handoff <<< "$OUT")" "one line says it waits" || return 1
}

# A claude Codex's shell starts (claude -p) runs cs's hooks with the variables
# it inherits: all of cs's, or those of the -c options alone when the user's
# Codex config keeps the rest from its shell. Under either it is a guest: it
# takes neither the recorded conversation, nor the rotation, nor the lock.
test_a_claude_started_by_codex_is_a_guest() {
    _codex_machine
    local shell guest dir="$CS_SESSIONS_ROOT/guest"
    cat > "$FAKE_CODEX/then" <<'THEN'
shell=(env)
if [ "$SHELL_KEEPS" = core ]; then
    shell=(env -i "HOME=$HOME" "PATH=$PATH" "CS_TEST_SYNC=1")
    for word in "$@"; do
        case "$word" in
            shell_environment_policy.set.*)
                word="${word#shell_environment_policy.set.}"
                shell+=("${word%%=*}=$(jq -r . <<< "${word#*=}")")
                ;;
        esac
    done
fi
payload() { jq -nc --arg id "$GUEST" --arg cwd "$PWD" --arg event "$1" '{session_id: $id, cwd: $cwd, hook_event_name: $event, source: "startup", reason: "other"}'; }
payload SessionStart | "${shell[@]}" CLAUDE_PID=$$ "$HOOKS/session-start.sh" > "$run/start"
echo "start $?" > "$run/statuses"
payload SessionEnd | "${shell[@]}" CLAUDE_PID=$$ "$HOOKS/session-end.sh" > "$run/end"
echo "end $?" >> "$run/statuses"
cat .cs/local/codex.lock > "$run/lock-after"
THEN
    _session_mid_rotation guest
    for shell in all core; do
        guest="$UUID_B"
        [ "$shell" = all ] || guest="$UUID_C"
        rm -rf "$FAKE_CODEX/1"
        SHELL_KEEPS="$shell" GUEST="$guest" HOOKS="$SCRIPT_DIR/../hooks" _cs guest --codex < /dev/null
        assert_eq "start 0
end 0" "$(_run_file 1 statuses)" "the guest's hooks ended well ($shell)" || return 1
        assert_output_contains "$(cat "$dir/.cs/local/session.log")" "Session started (source: startup, ID: $guest)" \
            "the guest's hook ran in the session ($shell)" || return 1
        _claude_side_unchanged guest || { echo "    with SHELL_KEEPS=$shell"; return 1; }
        assert_eq "$(cut -d' ' -f1 "$FAKE_CODEX/1/lock")" "$(_run_file 1 lock-after)" "cs still holds the lock ($shell)" || return 1
    done
}

# Job studio/paint, fenced to paint/, taken by session game: made with cs's
# own writers, as a spawned job's launch makes it.
_fenced_job_taken_by_game() (
    local folder key ref generation
    error() { printf 'fixture: %s\n' "$1" >&2; exit 1; }
    warn() { printf '%s\n' "$1" >&2; }
    cs_session_running() { return 1; }
    SESSIONS_ROOT="$CS_SESSIONS_ROOT"
    source "$SCRIPT_DIR/../lib/02-shared.sh" || return 1
    source "$SCRIPT_DIR/../lib/25-deps.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-groups.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-checkouts.sh" || return 1
    folder=$(create_test_session_with_git game) || return 1
    mkdir -p "$SESSIONS_ROOT/studio/.cs/local/jobs/paint"
    key=$(cs_checkout_key "$folder") || return 1
    key="${key%%$'\037'*}"
    printf 'paint/\0' > "$TEST_TMPDIR/grant"
    ( _claim_publish "$key" "$folder" studio paint game --fenced "$TEST_TMPDIR/grant" ) || return 1
    ref="$key/fenced/studio@paint"
    generation=$(_claim_generation "$SESSIONS_ROOT/.checkouts/$ref") || return 1
    ( _claim_take "$ref" studio paint spawn game "$generation" )
)

# Every path under the sessions root, and the checksum of every file.
_sessions_tree() {
    ( cd "$CS_SESSIONS_ROOT" && find . | sort && find . -type f -exec cksum {} + | sort )
}

# One refused open: status 1, its message, no codex and nothing written.
# Names the open when one of them is off, and leaves the table to go on.
_expect_refused() {  # message, cs args...
    local want="$1" what
    shift
    what="cs $*${CS_GROUP_PANES:+ with CS_GROUP_PANES=$CS_GROUP_PANES}"
    _sessions_tree > "$TEST_TMPDIR/tree"
    rm -rf "$FAKE_CODEX/1"
    _cs "$@" < /dev/null
    assert_eq "1: Error: $want" "$RC: $(tail -1 <<< "$OUT")" "$what" || return 1
    assert_not_exists "$FAKE_CODEX/1" "$what must not start codex" || return 1
    assert_eq "" "$(_sessions_tree | diff "$TEST_TMPDIR/tree" - | head -5)" "$what must write nothing" || return 1
}

test_codex_refuses_what_only_claude_can_open() {
    _codex_machine
    local dir failed=""
    for dir in plain team going sealed vaulted configured unsure; do
        create_test_session_with_git "$dir" > /dev/null || return 1
    done
    _fenced_job_taken_by_game || { echo "  FAIL: no fenced job to test with"; return 1; }
    mkdir -p "$CS_SESSIONS_ROOT/team/.cs/local/group" "$CS_SESSIONS_ROOT/.unattended/going"
    echo plain > "$CS_SESSIONS_ROOT/team/.cs/local/group/members"
    echo running > "$CS_SESSIONS_ROOT/.unattended/going/state"
    echo damaged > "$CS_SESSIONS_ROOT/.checkouts/.takers/unsure"
    # The pre-open command of sealed is what would mount its vault.
    ln -s vault-mnt/private "$CS_SESSIONS_ROOT/sealed/.cs/private"
    printf '#!/bin/sh\ntouch pre-open-ran\n' > "$CS_SESSIONS_ROOT/sealed/.cs/local/pre-open"
    chmod +x "$CS_SESSIONS_ROOT/sealed/.cs/local/pre-open"
    echo "backend: age" > "$CS_SESSIONS_ROOT/vaulted/.cs/local/vault"
    mkdir "$CS_SESSIONS_ROOT/configured/.cs/claude-config"

    _expect_refused "--codex cannot be used with --remote: claude remote-control serves Claude Code alone." \
        plain --codex --remote || failed=1
    _expect_refused "--codex cannot be used with --panes: a group's panes open in Claude Code." \
        plain --codex --panes || failed=1
    _expect_refused "--codex cannot be used with -finish: /finish is a command of Claude Code." \
        plain --codex -finish fix || failed=1
    _expect_refused "team is a group: its lead works with the members through Claude Code. Open it with: cs team" \
        team --codex || failed=1
    CS_GROUP_PANES=all _expect_refused "team is a group: its lead works with the members through Claude Code. Open it with: cs team" \
        team --codex || failed=1
    _expect_refused "an unattended run is going in going, and codex would work there without the run's rails. Open it with: cs going" \
        going --codex || failed=1
    _expect_refused "fenced job studio/paint is taken by game, and codex would work there without its fence. Open it with: cs game" \
        game --codex || failed=1
    _expect_refused "cannot verify the fenced take of unsure; it cannot start" \
        unsure --codex || failed=1
    for dir in sealed vaulted configured; do
        _expect_refused "$dir is encrypted, and Codex keeps its conversations outside the vault. Open it with: cs $dir" \
            "$dir" --codex || failed=1
    done
    [ -z "$failed" ]
}

# The shell function of cs -shell-init moves the shell to the folder cs
# -launch-dir names: the session's for a --codex open too, none for one cs
# refuses.
test_the_shell_follows_a_codex_open() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git walked)
    _cs -launch-dir walked --codex --resume < /dev/null
    assert_eq "0:$dir" "$RC:$OUT" "the folder of a --codex open" || return 1
    mkdir "$dir/.cs/claude-config"
    assert_eq "" "$("$CS_BIN" -launch-dir walked --codex 2>/dev/null < /dev/null)" "no folder for a refused open" || return 1
}

# The update question and the pre-open command can take a while, and what cs
# refuses can begin meanwhile. cs looks again once it holds the lock.
test_codex_refuses_what_began_during_the_open() {
    _codex_machine
    local dir group
    dir=$(create_test_session_with_git late)
    printf '#!/bin/sh\nmkdir -p ../.unattended/late\necho running > ../.unattended/late/state\n' > "$dir/.cs/local/pre-open"
    chmod +x "$dir/.cs/local/pre-open"
    _cs late --codex < /dev/null
    assert_eq "1: Error: an unattended run is going in late, and codex would work there without the run's rails. Open it with: cs late" \
        "$RC: $(tail -1 <<< "$OUT")" "a run the pre-open command started" || return 1
    assert_not_exists "$FAKE_CODEX/1" "codex must not start" || return 1
    assert_not_exists "$dir/.cs/local/codex.lock" "the refused open leaves no lock" || return 1
    # The update check asks curl before cs looks for a group's window to open.
    group=$(create_test_session_with_git gathered)
    printf '#!/bin/sh\nmkdir -p "%s"\necho late > "%s/members"\nexit 22\n' \
        "$group/.cs/local/group" "$group/.cs/local/group" > "$TEST_TMPDIR/bin/curl"
    chmod +x "$TEST_TMPDIR/bin/curl"
    CS_NO_UPDATE_CHECK="" CS_GROUP_PANES=all _cs gathered --codex < /dev/null
    assert_eq "1: Error: gathered is a group: its lead works with the members through Claude Code. Open it with: cs gathered" \
        "$RC: $(tail -1 <<< "$OUT")" "a group made during the update check" || return 1
    assert_not_exists "$FAKE_CODEX/1" "codex must not start for a group" || return 1
}

# So can a job take the session's checkout, which cs asks about on a terminal
# and refuses off one.
test_codex_refuses_a_checkout_a_job_took_during_the_open() {
    _codex_machine
    local dir job=1765000000-4242-17 key claims="$CS_SESSIONS_ROOT/.checkouts"
    dir=$(create_test_session_with_git claimed)
    create_test_session studio > /dev/null
    mkdir -p "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$job"
    dir=$(cd "$dir" && pwd -P)
    key=$(perl -e 'my @s = stat shift; print "$s[0]-$s[1]"' "$dir")
    printf '#!/bin/sh\nmkdir -p "%s"\nprintf "group: studio\\njob: %s\\nmember: claimed\\npath: %s\\n" > "%s/claim"\n' \
        "$claims/$key" "$job" "$dir" "$claims/$key" > "$dir/.cs/local/pre-open"
    chmod +x "$dir/.cs/local/pre-open"
    _cs claimed --codex < /dev/null
    assert_eq "1: Error: claimed's checkout is held by job studio/$job (claimed); open it on a terminal to be asked whether to open it anyway" \
        "$RC: $(tail -1 <<< "$OUT")" "a job that took the checkout" || { printf '%s\n' "$OUT"; return 1; }
    assert_not_exists "$FAKE_CODEX/1" "codex must not start" || return 1
}

# The lock names one open. When a --force open took it and ended first, codex
# runs on with no lock, and cs knows it by its command line as it does a claude.
# The machine's own ps looks, so the name is one no other run of this has.
test_a_codex_without_its_lock_still_holds_the_session() {
    _codex_machine
    local name="held-$$" inner live
    export OTHER_ROOT="$TEST_TMPDIR/other-root"
    mkdir "$OTHER_ROOT"
    create_test_session_with_git "$name" > /dev/null
    CS_SESSIONS_ROOT="$OTHER_ROOT" create_test_session_with_git "$name" > /dev/null
    cat > "$FAKE_CODEX/then" <<'THEN'
[ "$n" = 1 ] || exit 0
rm .cs/local/codex.lock
open_again() {
    rc=0
    "$CS_BIN" "$CLAUDE_SESSION_NAME" "$@" < /dev/null > "$run/out" 2>&1 || rc=$?
    printf '%s:%s\n' "$rc" "$(tail -1 "$run/out" | sed $'s/\033\\[[0-9;]*m//g')" >> "$run/inner"
}
open_again --codex
CS_SESSIONS_ROOT="$CS_SESSIONS_ROOT/" open_again --codex
open_again
open_again --codex --force
CS_SESSIONS_ROOT="$OTHER_ROOT" open_again --codex
THEN
    export CS_BIN
    printf '#!/bin/sh\n' > "$TEST_TMPDIR/bin/claude"
    chmod +x "$TEST_TMPDIR/bin/claude"
    CS_PS_BIN=ps CLAUDE_CODE_BIN="$TEST_TMPDIR/bin/claude" _cs "$name" --codex < /dev/null
    inner=$(cat "$FAKE_CODEX/1/inner")
    live="1:Error: Session $name is live elsewhere. Use --force to override."
    assert_eq "$live"$'\n'"$live" "$(head -2 <<< "$inner")" \
        "no second codex opens, nor one under the root spelled with a slash" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq "0"$'\n'"0"$'\n'"0" "$(tail -n 3 <<< "$inner" | cut -d: -f1)" "a claude, --force and the other root still open" || return 1
    assert_eq "$(_options "$name" "$CS_SESSIONS_ROOT/$name")" "$(_run_file 2 args)" "one more codex, the forced one" || return 1
    assert_eq "$OTHER_ROOT/$name" "$(_run_file 3 cwd)" "a session of that name under another root opens" \
        || { cat "$FAKE_CODEX/1/out"; return 1; }
    assert_not_exists "$FAKE_CODEX/4" "and no other" || return 1
}

# Codex makes its folder at its first start. Without it there is no place for
# the profile, and the open ends before it creates the session.
test_codex_creates_no_session_without_its_profile() {
    _codex_machine
    rmdir "$HOME/.codex"
    _cs unmade --codex < /dev/null
    assert_eq "1:cs: missing Codex directory $HOME/.codex" "$RC:$OUT" "cs names the folder" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/unmade" "no session is created" || return 1
}

# A spawn's seed names tasks for a claude: a --codex open leaves it for the
# next plain one, and asks about a name it would create as any open does.
test_codex_leaves_a_staged_seed_to_claude() {
    _codex_machine
    local seed="$CS_SESSIONS_ROOT/.spawn/planted.seed"
    mkdir -p "$CS_SESSIONS_ROOT/.spawn"
    printf 'token\n\nfirst task\n' > "$seed"
    cp "$seed" "$TEST_TMPDIR/seed"
    echo n > "$TEST_TMPDIR/keys"
    CS_ASSUME_TTY=1 _cs planted --codex < "$TEST_TMPDIR/keys"
    assert_eq "0:$(new_session_declined_text planted)" "$RC:$OUT" "the name is asked about" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/planted" "a declined name creates nothing" || return 1
    _cs planted --codex < /dev/null
    assert_eq "$(_options planted "$CS_SESSIONS_ROOT/planted")" "$(_run_file 1 args)" "codex gets no prompt" || return 1
    cmp "$TEST_TMPDIR/seed" "$seed" || { echo "  FAIL: the seed changed"; return 1; }
    assert_eq "A spawn seed is staged for planted; it stays staged for the next cs planted, since its tasks are for Claude Code." \
        "$(grep seed <<< "$OUT")" "one line says it stays" || return 1
}

# What cs offers for a live session opens in Codex too: the hint off a
# terminal, and the menu's feature and new feature at one.
test_a_live_session_keeps_the_codex_flag() {
    _codex_machine
    local dir live hint opened created
    dir=$(create_test_session_with_git busy)
    _cs busy@fix --codex < /dev/null
    sleep 300 &
    live=$!
    echo "$live" > "$dir/.cs/local/codex.lock"
    _cs busy --codex --resume < /dev/null
    hint="$OUT"
    printf 1 > "$TEST_TMPDIR/keys"
    CS_ASSUME_TTY=1 _cs busy --codex --resume < "$TEST_TMPDIR/keys"
    opened="$OUT"
    # The y answers for busy's uncommitted files.
    printf '3next\ny\n' > "$TEST_TMPDIR/keys"
    CS_ASSUME_TTY=1 _cs busy --codex < "$TEST_TMPDIR/keys"
    created="$OUT"
    kill "$live"
    wait "$live" 2>/dev/null || true
    assert_eq "Use --force to override: cs busy --force --codex --resume" "$(tail -1 <<< "$hint")" "the hint" || return 1
    assert_eq "$(_options busy@fix "$CS_SESSIONS_ROOT/busy@fix" busy)" "$(_run_file 2 args)" "a feature the menu lists" \
        || { printf '%s\n' "$opened"; return 1; }
    assert_eq "$(_options busy@next "$CS_SESSIONS_ROOT/busy@next" busy)" "$(_run_file 3 args)" "a feature the menu creates" \
        || { printf '%s\n' "$created"; return 1; }
}

# codex-hook.sh knows a Codex conversation by CS_AGENT=codex, and a cs run from
# Codex's shell inherits it. The claude it opens, and the session's pre-open
# command before it, must not.
test_a_plain_open_drops_the_codex_mark() {
    _codex_machine
    local dir
    dir=$(create_test_session_with_git plain)
    printf '#!/bin/sh\necho "${CS_AGENT-unset}" > "%s"\n' "$TEST_TMPDIR/pre-open-agent" > "$dir/.cs/local/pre-open"
    chmod +x "$dir/.cs/local/pre-open"
    printf '#!/bin/sh\necho "${CS_AGENT-unset}" > "%s"\n' "$TEST_TMPDIR/agent" > "$TEST_TMPDIR/bin/claude"
    chmod +x "$TEST_TMPDIR/bin/claude"
    CLAUDE_CODE_BIN="$TEST_TMPDIR/bin/claude" CS_AGENT=codex _cs plain < /dev/null
    assert_eq unset "$(cat "$TEST_TMPDIR/agent")" "claude's CS_AGENT" || { printf '%s\n' "$OUT"; return 1; }
    assert_eq unset "$(cat "$TEST_TMPDIR/pre-open-agent")" "the pre-open command's CS_AGENT" || return 1
}

# A session another process has open, with all an open would still change in
# it: a pre-open command, mail in the first version's form, a transcript no
# state records and a claude's claim. HOLDER is the process; teardown ends it.
_session_open_elsewhere() {  # name, lock file under .cs
    local dir proj
    dir=$(create_test_session_with_git "$1") || return 1
    proj="$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$dir")"
    mkdir -p "$proj" "$dir/.cs/local/mail"
    printf '{"type":"user","message":{"role":"user","content":"start"}}\n' > "$proj/$UUID_A.jsonl"
    printf '#!/bin/sh\ntouch pre-open-ran\n' > "$dir/.cs/local/pre-open"
    chmod +x "$dir/.cs/local/pre-open"
    printf '{"id":"1-1-1","ts":1,"from":"x","actor":"x","kind":"text","body":"hello"}\n' > "$dir/.cs/local/mail/inbox.jsonl"
    printf '1 2 %s\n' "$UUID_B" > "$dir/.cs/local/lead-pid"
    : > "$dir/.cs/local/state"
    sleep 300 > /dev/null 2>&1 &
    HOLDER=$!
    echo "$HOLDER" > "$dir/.cs/$2"
}

# What _session_open_elsewhere made, as it made it.
_left_as_it_was() {  # name, lock file under .cs
    local dir="$CS_SESSIONS_ROOT/$1"
    assert_eq "$HOLDER" "$(cat "$dir/.cs/$2")" "the other agent's lock" || return 1
    assert_not_exists "$dir/pre-open-ran" "no pre-open command runs" || return 1
    assert_exists "$dir/.cs/local/mail/inbox.jsonl" "the mail is not converted" || return 1
}

# With nothing open, the same session is prepared: the check that the fixture
# holds something an open changes.
test_codex_opens_beside_a_live_claude() {
    _codex_machine
    local dir
    _session_open_elsewhere pair session.lock || return 1
    dir="$CS_SESSIONS_ROOT/pair"
    _cs pair --codex < /dev/null
    assert_eq "0:$(_options pair "$dir")" "$RC:$(_run_file 1 args)" "codex opens, unasked and unforced" || { printf '%s\n' "$OUT"; return 1; }
    _left_as_it_was pair session.lock || return 1
    assert_eq "" "$(_state "$dir" claude_session_id)" "no Claude conversation is bound under the claude" || return 1
    assert_eq "1 2 $UUID_B" "$(cat "$dir/.cs/local/lead-pid")" "claude's claim on its launch" || return 1
    assert_not_exists "$dir/.cs/local/codex.lock" "codex's own lock goes with it" || return 1
    rm "$dir/.cs/session.lock"
    _cs pair --codex < /dev/null
    assert_exists "$dir/pre-open-ran" "alone, the pre-open command runs" || return 1
    assert_not_exists "$dir/.cs/local/mail/inbox.jsonl" "and the mail is converted" || return 1
    assert_eq "" "$(_state "$dir" claude_session_id)" "a --codex open still binds no conversation it finds" || return 1
}

test_claude_opens_beside_a_live_codex() {
    _codex_machine
    local dir="$CS_SESSIONS_ROOT/pair"
    _session_open_elsewhere pair local/codex.lock || return 1
    printf '#!/bin/sh\ncat .cs/session.lock > "%s"\n' "$TEST_TMPDIR/claude-lock" > "$TEST_TMPDIR/bin/claude"
    chmod +x "$TEST_TMPDIR/bin/claude"
    CLAUDE_CODE_BIN="$TEST_TMPDIR/bin/claude" _cs pair <<< y
    assert_eq 0 "$RC" "claude opens, unforced" || { printf '%s\n' "$OUT"; return 1; }
    [ -s "$TEST_TMPDIR/claude-lock" ] || { echo "  FAIL: claude did not start with its own lock taken: $OUT"; return 1; }
    _left_as_it_was pair local/codex.lock || return 1
}

# Codex has neither an unattended run's rails nor a job's fence, and a run can
# have begun while codex opened.
test_no_unattended_claude_starts_beside_codex() {
    _codex_machine
    _session_open_elsewhere going local/codex.lock || return 1
    mkdir -p "$CS_SESSIONS_ROOT/.unattended/going"
    echo running > "$CS_SESSIONS_ROOT/.unattended/going/state"
    printf '#!/bin/sh\ntouch "%s"\n' "$TEST_TMPDIR/claude-ran" > "$TEST_TMPDIR/bin/claude"
    chmod +x "$TEST_TMPDIR/bin/claude"
    CLAUDE_CODE_BIN="$TEST_TMPDIR/bin/claude" _cs going <<< y
    assert_eq "1:Error: Codex has going open (PID $HOLDER) and would work beside an unattended run's claude without its limits. Close Codex there, then open going again." \
        "$RC:$(tail -1 <<< "$OUT")" "the refusal" || return 1
    assert_not_exists "$TEST_TMPDIR/claude-ran" "claude does not start" || return 1
}

# Whatever would take a session away, or start a second worker in it, stops at
# a codex as it does at a claude; what asks for claude alone does not.
test_a_session_codex_alone_holds_is_live() {
    _codex_machine
    local dir row want args
    _session_open_elsewhere held local/codex.lock || return 1
    dir="$CS_SESSIONS_ROOT/held"
    create_test_session_with_git other > /dev/null
    while IFS='|' read -r args want; do
        [ -n "$args" ] || continue
        # shellcheck disable=SC2086  # the row's words are cs's arguments
        CS_ASSUME_TTY=1 _cs $args < /dev/null
        assert_eq "1:Error: $want" "$RC:$(tail -1 <<< "$OUT")" "cs $args" || return 1
    done <<EOF
-rm held|Session 'held' is live (Codex pid $HOLDER); use --force to remove anyway
-archive held|Session 'held' is live (Codex pid $HOLDER); use --force to archive anyway
-spawn held --task t|Session held is already live
EOF
    CLAUDE_SESSION_NAME=other _cs -rm held --force < /dev/null
    assert_eq "1:Error: session other cannot remove session held while it is live (Codex pid $HOLDER); --force does not override that from another session. Close held first." \
        "$RC:$(tail -1 <<< "$OUT")" "cs -rm --force from another session" || return 1
    printf 'v' > "$TEST_TMPDIR/value"
    CLAUDE_SESSION_NAME=other CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/other/.cs" \
        CS_SECRETS_BACKEND=encrypted CS_SECRETS_PASSWORD=test-only _cs held -secrets set KEY < "$TEST_TMPDIR/value"
    assert_eq "1:Error: session other cannot change the secrets of session held while it is live (Codex pid $HOLDER); --force does not override that from another session. Close held first." \
        "$RC:$(tail -1 <<< "$OUT")" "a secret set from another session" || return 1
    echo $$ > "$dir/.cs/session.lock"
    _cs -archive held < /dev/null
    assert_eq "1:Error: Session 'held' is live (Claude pid $$, Codex pid $HOLDER); use --force to archive anyway" \
        "$RC:$(tail -1 <<< "$OUT")" "with a claude there too, both are named" || return 1
    rm "$dir/.cs/session.lock"
    _cs -live
    assert_output_contains "$OUT" '^● held ' "cs -live lists it" || return 1
    mkdir -p "$dir/.cs/local/queue"
    echo task > "$dir/.cs/local/queue/1"
    echo draining > "$dir/.cs/local/queue.state"
    CLAUDE_SESSION_NAME=held CLAUDE_SESSION_DIR="$dir" CLAUDE_SESSION_META_DIR="$dir/.cs" _cs -queue start
    assert_eq "0:armed" "$RC:$(cat "$dir/.cs/local/queue.state")" "a drain claude left is started again beside codex" || { printf '%s\n' "$OUT"; return 1; }
    assert_dir "$dir" "the session is still there" || return 1
}

# A lock cs cannot read says nothing of who works in the session, so its
# folder stays. root reads any file.
test_an_unreadable_codex_lock_stops_a_removal() {
    [ "$(id -u)" != 0 ] || return 77
    _codex_machine
    local lock
    _session_open_elsewhere shut local/codex.lock || return 1
    lock="$CS_SESSIONS_ROOT/shut/.cs/local/codex.lock"
    chmod 000 "$lock"
    _cs -rm shut --force < /dev/null
    chmod 600 "$lock"
    assert_eq "1:Error: cs -rm: cs cannot read $lock, so it cannot tell whether session shut is live; nothing was removed. Make that file readable, or delete it if shut is closed, then remove shut" \
        "$RC:$(tail -1 <<< "$OUT")" "the refusal names codex's lock" || return 1
}

run_test test_codex_gets_the_session_as_toml_values
run_test test_codex_opens_a_session_it_creates
run_test test_codex_opens_a_feature_it_creates
run_test test_codex_records_no_conversation_in_an_interrupted_create
run_test test_codex_gets_the_overrides_for_secrets_and_actor
run_test test_codex_resumes_the_conversation_its_hook_recorded
run_test test_codex_asks_before_it_resumes
run_test test_codex_ignores_an_id_that_is_no_uuid
run_test test_codex_starts_fresh_when_it_does_not_know_the_id
run_test test_cs_records_the_conversation_and_ends_its_requests
run_test test_an_open_that_lost_its_seat_leaves_the_record
run_test test_a_forced_open_leaves_the_requests_of_the_codex_that_runs
run_test test_an_open_that_lost_its_seat_ends_its_own_requests
run_test test_codex_leaves_when_its_session_was_removed
run_test test_codex_leaves_a_pending_rotation_to_claude
run_test test_a_claude_started_by_codex_is_a_guest
run_test test_codex_refuses_what_only_claude_can_open
run_test test_the_shell_follows_a_codex_open
run_test test_codex_refuses_what_began_during_the_open
run_test test_codex_refuses_a_checkout_a_job_took_during_the_open
run_test test_a_codex_without_its_lock_still_holds_the_session
run_test test_codex_creates_no_session_without_its_profile
run_test test_codex_leaves_a_staged_seed_to_claude
run_test test_a_live_session_keeps_the_codex_flag
run_test test_a_plain_open_drops_the_codex_mark
run_test test_codex_opens_beside_a_live_claude
run_test test_claude_opens_beside_a_live_codex
run_test test_no_unattended_claude_starts_beside_codex
run_test test_a_session_codex_alone_holds_is_live
run_test test_an_unreadable_codex_lock_stops_a_removal

report_results
