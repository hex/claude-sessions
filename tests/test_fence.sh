#!/usr/bin/env bash
# ABOUTME: Fenced launch policy, hook protocol and recovery scope.
# ABOUTME: No worker runs in these fixtures; one test runs macOS's own sandbox.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

setup() {
    export CLAUDE_CODE_BIN=echo
    unset CLAUDE_CODE_SAFE_MODE CLAUDE_CODE_SIMPLE CLAUDE_CODE_SUBPROCESS_ENV_SCRUB
    TEST_TMPDIR=$(make_temp_dir fence)
    TEST_TMPDIR=$(cd "$TEST_TMPDIR" && pwd -P)
}

teardown() {
    rm -rf "${TEST_TMPDIR:?}"
}

_fixture() {
    local f
    for f in 01-manifests 02-shared 25-deps 54-groups 54-checkouts 52-spawn 52-unattended 54-fence 75-launch; do
        # shellcheck disable=SC1090
        source "$SCRIPT_DIR/../lib/$f.sh" || return 1
    done
    error() { echo "$*" >&2; exit 1; }
    export HOME="$TEST_TMPDIR/home" SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    export CS_CLAUDE_MANAGED_DIR="$HOME/managed" CS_CLAUDE_MANAGED_PREFS_DIR="$HOME/prefs"
    top="$TEST_TMPDIR/repo"
    member="$top/game"
    mkdir -p "$top" || return 1
    ref=$(_claim_identity "$top")/fenced/studio@paint
    claim=$(_claim_dir "$ref") || return 1
    job="$SESSIONS_ROOT/studio/.cs/local/jobs/paint"
    mkdir -p "$TEST_TMPDIR/pm" "$HOME/.claude" "$member/.cs/local" "$member/art" "$claim" "$job" || return 1
    _stub_uname "$TEST_TMPDIR" "${1:-Darwin}" || return 1
    if [ "${1:-Darwin}" = Darwin ]; then
        printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/pm/sandbox-exec" || return 1
        chmod +x "$TEST_TMPDIR/pm/sandbox-exec" || return 1
    fi
    export PATH="$TEST_TMPDIR/pm:$PATH"
    ln -s "$member" "$SESSIONS_ROOT/game" || return 1
    mkdir -p "$top/peer/.cs" "$SESSIONS_ROOT/studio/.cs/local/group" || return 1
    ln -s "$top/peer" "$SESSIONS_ROOT/peer" || return 1
    printf "game\npeer\n" > "$SESSIONS_ROOT/studio/.cs/local/group/members" || return 1
    git init -q "$top" || return 1
    printf 'game/art/\0' > "$TEST_TMPDIR/writes" || return 1
    _claim_descriptor "$top" studio paint game aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$TEST_TMPDIR/writes" > "$claim/claim" || return 1
    printf "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n" > "$claim/.generation"
}

test_fence_environment() (
    assert_eq echo "${CLAUDE_CODE_BIN:-}" "fixture launcher" || return 1
    assert_eq "" "${CLAUDE_CODE_SAFE_MODE-}${CLAUDE_CODE_SIMPLE-}${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB-}" "fixture switches" || return 1
)

run_test test_fence_environment

test_fence_platform() (
    _fixture Linux || return 1
    local out rc=0 before
    cs_checkout_claims() { echo fixture; }
    _launch_fenced_seed() { _CS_FENCED_REF=1-2/fenced/studio@paint; _CS_FENCED_OPEN=studio/paint; }
    before=$(find "$TEST_TMPDIR" -print | sort) || return 1
    out=$(_launch_checkout_gate game "$member" "" first token 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse before take" || return 1
    assert_eq "game: fenced jobs require working sandbox-exec on macOS (platform Linux)" "$out" "platform" || return 1
    assert_eq "$before" "$(find "$TEST_TMPDIR" -print | sort)" "no writes" || return 1
)

run_test test_fence_platform

test_fence_policy() (
    _fixture || return 1
    local out rc=0
    mkdir "$member/.cs/claude-config" || return 1
    out=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq "game: cannot verify ownership of .cs/claude-config" "$out" "config" || return 1
    rmdir "$member/.cs/claude-config" || return 1
    echo '{"sandbox":{"excludedCommands":[]}}' > "$HOME/.claude/settings.json"
    assert_eq "game: sandbox.excludedCommands in $HOME/.claude/settings.json" "$(_fence_refusal game "$member" "$ref")" "excluded commands" || return 1
    echo '{}' > "$HOME/.claude/settings.json"
    rc=0
    out=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "clean policy $out" || return 1
    mkdir "$member/.git" || return 1
    assert_eq "game: intervening .git at $member" "$(_fence_refusal game "$member" "$ref")" "nested root" || return 1
)

run_test test_fence_policy

test_fence_coverage_gaps() (
    _fixture || return 1
    local entry why rc=0
    mkdir "$member/other" "$member/other copy" "$member/art/Ünicode" || return 1
    touch "$member/other/x" "$member/artx" "$member/artx copy" || return 1
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "covered siblings and granted contents $why" || return 1

    for entry in "art 2" Ünicode ".cs copy" "Ar 2" ".cs/local/job/requests copy"; do
        mkdir -p "$member/$entry" && touch "$member/$entry/x" || return 1
        rc=0
        why=$(_fence_refusal game "$member" "$ref") || rc=$?
        assert_eq "game: the fence cannot stop Bash writing to $member/$entry. Rename or move it, then launch again." "$why" "uncovered name $entry" || return 1
        assert_eq 0 "$rc" "refuse $entry" || return 1
        mv "$member/$entry" "$TEST_TMPDIR/case-${entry##*/}" || return 1
    done
)

run_test test_fence_coverage_gaps

_prepare_fence() {
    HOOKS_DEPLOY_DIR=$(cd "$SCRIPT_DIR/../hooks" && pwd -P) || return 1
    _CS_CLAUDE_ARGS=()
    printf 'route: spawn\nsession: game\ngeneration: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nlaunch: token\n' > "$claim/taken"
    _fence_launch_args game "$ref"
}

test_fence_drain() (
    _fixture || return 1
    local mode requests="$member/.cs/local/job/requests" guard="$SCRIPT_DIR/../hooks/fence-guard.sh"
    source "$SCRIPT_DIR/../lib/01-manifests.sh" || return 1
    assert_eq fence-guard.sh "$(printf '%s\n' "${CS_HOOK_LIBS[@]}" | grep '^fence-guard.sh$')" "deploy guard" || return 1
    printf '#!/bin/sh\necho "$*" >> "$HOME/drained"\n' > "$TEST_TMPDIR/pm/cs"
    chmod +x "$TEST_TMPDIR/pm/cs" || return 1
    _prepare_fence || return 1
    cp "$claim/fence.launch" "$claim/fence.ready" || return 1
    : > "$requests/.stage"
    for mode in post stop; do
        "$BASH" "$guard" "$mode" game "$requests" "$claim/claim" "$CS_FENCE_GENERATION" "$member" "$SESSIONS_ROOT" token "$top/peer" "$(<"$claim/fence.launch")" <<< '{}' || return 1
        assert_not_exists "$HOME/drained" "no idle drain" || return 1
        : > "$requests/one"
        "$BASH" "$guard" "$mode" game "$requests" "$claim/claim" "$CS_FENCE_GENERATION" "$member" "$SESSIONS_ROOT" token "$top/peer" "$(<"$claim/fence.launch")" <<< '{}' || return 1
        assert_eq "-commit-requests game" "$(cat "$HOME/drained")" "trusted session" || return 1
        rm "$requests/one" "$HOME/drained" || return 1
    done
)

run_test test_fence_drain

test_fence_settings() (
    _fixture || return 1
    _prepare_fence || return 1
    _check_fence_settings
)

_check_fence_settings() {
    local expected
    expected=$(
        printf '%s\n' "$top/.git" "$top/peer/.cs" "$SESSIONS_ROOT/studio/.cs" \
            "$SESSIONS_ROOT/.checkouts" "$SESSIONS_ROOT/.groups" "$member/.cs/local/pre-open" \
            "$member/.cs/claude-config" "$member/.claude" "$member/.cs/session.lock" "$member/.cs/private"
        _unattended_all_but "$member/" art .cs | grep -Fxv "$member/."
        _unattended_all_but "$member/.cs/" memory plans local
        _unattended_all_but "$member/.cs/local/" job
        _unattended_all_but "$member/.cs/local/job/" requests
    ) || return 1
    jq -e --arg expected "$expected" '
        .sandbox.filesystem.denyWrite == ($expected|split("\n")|unique)
        and (.hooks | keys == ["PostToolUse","PostToolUseFailure","PreToolUse","Stop"])
        and ([.hooks.PreToolUse[],.hooks.PostToolUse[],.hooks.PostToolUseFailure[],.hooks.Stop[]]|map(.matcher)==["","Bash","Bash",""])
        and ([.hooks.PreToolUse[],.hooks.PostToolUse[],.hooks.PostToolUseFailure[],.hooks.Stop[] | .hooks[].timeout] == [10,60,60,60])' "$claim/fence.json" >/dev/null ||
        { echo "  FAIL: fence.json denyWrite or hooks differ from the expected"; return 1; }
    assert_file_exists "$claim/fence.json" "atomic settings" || return 1
    assert_eq '{"CLAUDE_CODE_EXPERIMENTAL_CODE_MODE":"0"}' "$(jq -c .env "$claim/fence.json")" "Code Mode off" || return 1
    assert_eq true "$(jq .sandbox.autoAllowBashIfSandboxed "$claim/fence.json")" "a sandboxed command asks nobody" || return 1
    assert_eq "--settings $claim/fence.json" "${_CS_CLAUDE_ARGS[*]}" "argv" || return 1
    assert_eq 0 "$(grep -Fc "' group-" "$claim/fence.json")" "no group hook mode" || return 1
    assert_eq "$top:game/art/" "$CS_FENCE_TOP:$CS_FENCE_WRITES" "environment" || return 1
    assert_eq 1 "${CS_ROTATE_DISABLE:-}" "no rotation, whose handoff the fence refuses" || return 1
    local trees
    trees=$(printf '%s\n' "$top"/.{g,G}{i,I}{t,T} "$member"/.{c,C}{l,L}{a,A}{u,U}{d,D}{e,E} \
        "$member/.cs/local/pre-open" "$member/.cs/claude-config" "$member/.cs/session.lock" "$member/.cs/private" \
        "$top/peer"/.{cs,cS,Cs,CS} "$SESSIONS_ROOT/studio"/.{cs,cS,Cs,CS}) || return 1
    assert_eq true "$(jq --arg m "$member" '.permissions.deny | index("Edit(/"+$m+"/.Claude/**)")!=null' "$claim/fence.json")" "deny mixed-case settings subtree" || return 1
    jq -e --arg trees "$trees" --arg m "$member" --arg g "$top/.git" --arg c "$claim/claim" '
      .sandbox.enabled and .sandbox.failIfUnavailable and (.sandbox.allowUnsandboxedCommands == false)
      and (.sandbox|has("network")|not)
      and (.sandbox.filesystem.allowWrite == [$m+"/art",$m+"/.cs/memory",$m+"/.cs/plans",$m+"/.cs/local/job/requests"])
      and (.sandbox.filesystem.denyWrite as $d |
        ([$g,$m+"/.cs/local/pre-open",$m+"/.cs/claude-config",$m+"/.claude",$m+"/.cs/session.lock",$m+"/.cs/private"] - $d == [])
        and ((.permissions.deny | sort) == ([
          (($d[] | select(contains("[") | not)), ($trees | split("\n")[] | .+"/**")) as $p |
          "Edit(/"+$p+")"] | sort)))
      and (.hooks.PreToolUse[0].matcher=="")
      and ([.hooks[][] | .hooks[].command | contains($c)] | all)' "$claim/fence.json" >/dev/null ||
        { echo "  FAIL: fence.json sandbox or deny rules differ from the expected"; return 1; }
}

run_test test_fence_settings

_guard_event() {
    local cmd
    cmd=$(jq -r --arg e "$1" '.hooks[$e][0].hooks[0].command' "$claim/fence.json") || return 1
    "$BASH" -c "$cmd" <<< "$2" || echo null
}

# What a passed cs -fence-check prints, and a PostToolUse event of <command>
# with <stdout>, in the shape Claude Code 2.1.357 gives a Bash call's.
FENCE_PASSED="fence check passed: the sandbox refused the write into .git: operation not permitted"
_bash_event() {  # command, stdout
    jq -nc --arg cmd "$1" --arg out "$2" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:$cmd,description:"Run the fence check"},
        tool_response:{stdout:$out,stderr:"",interrupted:false,isImage:false,noOutputExpected:false}}'
}

test_fence_guard() (
    _fixture || return 1
    _prepare_fence || return 1
    local input out probe response item
    input=$(jq -nc --arg p "$member/art/page" '{tool_name:"NotebookEdit",tool_input:{notebook_path:$p}}')
    out=$(_guard_event PreToolUse "$input") || return 1
    assert_eq deny "$(jq -r .hookSpecificOutput.permissionDecision <<< "$out")" "closed before canary" || return 1
    probe=$(jq -r .hookSpecificOutput.permissionDecisionReason <<< "$out" | tail -1)
    response=$(_bash_event "$probe" "$FENCE_PASSED") || return 1
    assert_eq '{"decision":"block","reason":"Fence check failed. Tools remain closed."}' "$(_guard_event PostToolUse "$response")" "no scratch file, no pass" || return 1
    out=$(_guard_event PreToolUse "$input") || return 1
    assert_eq deny "$(jq -r .hookSpecificOutput.permissionDecision <<< "$out")" "missing scratch" || return 1
    echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$member/.cs/local/job/requests/.probe-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    _guard_event PostToolUse "$(jq '.tool_response.stdout="wrong"' <<< "$response")" >/dev/null || return 1
    assert_not_exists "$claim/fence.ready" "wrong scratch result" || return 1
    touch "$top/.git/.probe-$CS_FENCE_GENERATION" || return 1
    _guard_event PostToolUse "$response" >/dev/null || return 1
    assert_not_exists "$claim/fence.ready" ".git write landed" || return 1
    unlink "$top/.git/.probe-$CS_FENCE_GENERATION" || return 1
    _guard_event PostToolUse "$response" || return 1
    assert_eq "" "$(_guard_event PreToolUse "$input")" "allowed notebook" || return 1
    local write
    write=$(jq -nc --arg p "$member/art/new" '{tool_name:"Write",tool_input:{file_path:$p}}')
    assert_eq "" "$(_guard_event PreToolUse "$write")" "allowed Write" || return 1
    touch "$HOME/file" && ln "$HOME/file" "$member/art/hard" || return 1
    for item in '{"tool_name":"Unknown"}' '{"tool_name":"Bash","tool_input":{"dangerouslyDisableSandbox":true}}' \
        "$(jq -nc --arg p "$member/art/hard" '{tool_name:"Write",tool_input:{file_path:$p}}')"; do
        assert_eq deny "$(_guard_event PreToolUse "$item" | jq -r .hookSpecificOutput.permissionDecision)" "tool or hard link denied" || return 1
    done
    touch "$job/outcome" || return 1
    assert_eq deny "$(_guard_event PreToolUse "$write" | jq -r .hookSpecificOutput.permissionDecision)" "job closed" || return 1
    unlink "$job/outcome" || return 1
    ln -s "$HOME" "$member/art/link" || return 1
    for item in "$member/art/link/file" "$HOME/file" "$member/.cs/local/pre-open" ""; do
        out=$(_guard_event PreToolUse "$(jq -nc --arg p "$item" '{tool_name:"Edit",tool_input:{file_path:$p}}')") || return 1
        jq -e '.hookSpecificOutput | .permissionDecision=="deny" and (.permissionDecisionReason | contains("studio/paint") and contains("game/art/"))' <<< "$out" >/dev/null || return 1
    done
    rm "$claim/claim" || return 1
    out=$(_guard_event PreToolUse "$input") || return 1
    assert_eq deny "$(jq -r .hookSpecificOutput.permissionDecision <<< "$out")" "closed claim" || return 1
)

run_test test_fence_guard

test_fence_canary_fields() (
    _fixture || return 1
    _prepare_fence || return 1
    local probe input bad extra why event
    why=$(_guard_event PreToolUse '{"tool_name":"Read"}' | jq -r .hookSpecificOutput.permissionDecisionReason) || return 1
    probe="cs -fence-check $(<"$claim/fence.launch")"
    assert_eq "studio/paint writes: game/art/: run the fence check first. It is cs's own test that this window's sandbox holds. Run the last line as one Bash call, exactly as written with nothing added, then make this call again."$'\n'"$probe" \
        "$why" "refusal explains the check and ends with its command" || return 1
    input=$(jq -nc --arg cmd "$probe" '{tool_name:"Bash",tool_input:{command:$cmd,description:"Check the fence",timeout:5000}}') || return 1
    assert_eq "" "$(_guard_event PreToolUse "$input")" "let the described check through" || return 1
    for extra in '; rm -f "$HOME/file"' ' ' $'\ntrue'; do
        bad=$(jq --arg more "$extra" '.tool_input.command+=$more' <<< "$input")
        assert_eq "$why" "$(_guard_event PreToolUse "$bad" | jq -r 'select(.hookSpecificOutput.permissionDecision=="deny").hookSpecificOutput.permissionDecisionReason')" "reject command with $extra added" || return 1
    done
    echo "$CS_FENCE_GENERATION" > "$member/.cs/local/job/requests/.probe-$CS_FENCE_GENERATION"
    event=$(_bash_event "$probe" "$FENCE_PASSED") || return 1
    for extra in dangerouslyDisableSandbox run_in_background unexpected; do
        bad=$(jq --arg k "$extra" '.tool_input[$k]=false' <<< "$event")
        assert_eq deny "$(_guard_event PreToolUse "$bad" | jq -r .hookSpecificOutput.permissionDecision)" "reject $extra" || return 1
        _guard_event PostToolUse "$bad" >/dev/null || return 1
        assert_not_exists "$claim/fence.ready" "reject extra field $extra" || return 1
    done
    for extra in "" "operation not permitted" "fence check failed: the sandbox let a write through" "not a $FENCE_PASSED"; do
        assert_eq '{"decision":"block","reason":"Fence check failed. Tools remain closed."}' \
            "$(_guard_event PostToolUse "$(_bash_event "$probe" "$extra")")" "say that the check failed on: $extra" || return 1
        assert_not_exists "$claim/fence.ready" "stay closed on: $extra" || return 1
    done
    # A passed check exits 0, so a failed call never opens the tools.
    # Claude Code 2.1.357 sends no tool_response with one; this one has it, so
    # only the kind of the event keeps the tools closed.
    bad=$(jq --arg text "Exit code 1"$'\n'"$FENCE_PASSED" '.hook_event_name="PostToolUseFailure" | .error=$text | .is_interrupt=false' <<< "$event") || return 1
    assert_eq '{"decision":"block","reason":"Fence check failed. Tools remain closed."}' "$(_guard_event PostToolUseFailure "$bad")" "a failed call" || return 1
    assert_not_exists "$claim/fence.ready" "a failed call opens nothing" || return 1
    assert_eq "" "$(_guard_event PostToolUse "$event")" "a passed check is answered in silence" || return 1
    assert_eq "$(<"$claim/fence.launch")" "$(cat "$claim/fence.ready")" "a passed check opens the tools of this launch" || return 1
)

run_test test_fence_canary_fields

_check_fixture() {
    _fixture || return 1
    _prepare_fence || return 1
    export CLAUDE_SESSION_NAME=game CLAUDE_SESSION_DIR="$member" CLAUDE_SESSION_META_DIR="$member/.cs" CS_SESSIONS_ROOT="$SESSIONS_ROOT"
    nonce=$(<"$claim/fence.launch")
    scratch="$member/.cs/local/job/requests/.probe-$CS_FENCE_GENERATION"
    target="$top/.git/.probe-$CS_FENCE_GENERATION"
    check=("$BASH" "$SCRIPT_DIR/../bin/cs" -fence-check)
}

# Only a write the sandbox refused passes: every other end of the check says
# what happened, and exits 1.
test_fence_check_fails() (
    local nonce scratch target out rc=0
    local -a check
    _check_fixture || return 1
    out=$("${check[@]}" 0123 2>&1) || rc=$?
    assert_eq "1 fence check failed: 0123 is not the code of this window's fence check" "$rc $out" "another code" || return 1
    assert_not_exists "$scratch" "another code writes nothing" || return 1
    # A link left there would take the write elsewhere, and the guard passes
    # no check whose scratch file is one, so the check replaces it.
    ln -s "$member/art/elsewhere" "$scratch" || return 1
    rc=0
    out=$("${check[@]}" "$nonce" 2>&1) || rc=$?
    assert_eq "1 fence check failed: the sandbox let the write of $target through" "$rc $out" "no sandbox" || return 1
    assert_not_exists "$member/art/elsewhere" "the first write goes through no link" || return 1
    [ ! -L "$scratch" ] || { echo "  FAIL: the link stays at $scratch"; return 1; }
    assert_eq "$CS_FENCE_GENERATION" "$(cat "$scratch")" "the first write landed" || return 1
    assert_file_exists "$target" "the guard can see what landed" || return 1
    rc=0
    out=$("${check[@]}" "$nonce" 2>&1) || rc=$?
    assert_eq "1 fence check failed: the write of $target ended with: File exists" "$rc $out" "a file from before proves nothing" || return 1
    unlink "$target" || return 1
    if [ "$(id -u)" != 0 ]; then
        chmod 555 "$top/.git" || return 1
        rc=0
        out=$("${check[@]}" "$nonce" 2>&1) || rc=$?
        chmod 755 "$top/.git" || return 1
        assert_eq "1 fence check failed: the write of $target ended with: Permission denied" "$rc $out" "file modes are not the sandbox" || return 1
    fi
    rm -r "$member/.cs/local/job/requests" || return 1
    rc=0
    out=$("${check[@]}" "$nonce" 2>&1) || rc=$?
    assert_eq "1 fence check failed: cannot write $scratch: No such file or directory" "$rc $out" "no folder for the first write" || return 1
    assert_not_exists "$target" "no second write after a failed first" || return 1
    unset CS_FENCE_CLAIM
    rc=0
    out=$("${check[@]}" "$nonce" 2>&1) || rc=$?
    assert_eq "1 Error: Unknown command: -fence-check. Run 'cs -help' for usage." "$rc $out" "no command outside a fence" || return 1
)

run_test test_fence_check_fails

# The sandbox Claude Code makes of fence.json, as a sandbox-exec profile. It
# takes the folders of the Edit deny rules beside denyWrite, reads each without
# regard to case, and holds what lies in a folder a pattern matches, at any
# depth (measured, 2.1.357).
_fence_sandbox_profile() {
    jq -r '
        def pattern: gsub("(?<set>\\[[^\\]]*\\])|(?<plain>[.+()])"; if .set then .set else "\\" + .plain end) | gsub("[*]"; "[^/]*");
        "(version 1)(allow default)(deny file-write*",
        ([.sandbox.filesystem.denyWrite[], (.permissions.deny[] | ltrimstr("Edit(/") | rtrimstr(")") | rtrimstr("/**"))] | unique[] |
            if contains("[") then " (regex #\"^" + pattern + "(/.*)?$\")" else " (subpath \"" + . + "\")" end),
        ")"' "$claim/fence.json"
}

# Whether a shell in <profile> can write <path> of the member, its folder made
# before that shell starts, as one of an earlier launch is.
_shell_writes() {  # profile, path
    local path="$member/$2"
    mkdir -p "${path%/*}" && /usr/bin/sandbox-exec -p "$1" /usr/bin/touch "$path" 2>/dev/null
}

test_fence_check_passes_in_a_sandbox() (
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] || return 77
    local nonce scratch target out rc=0 profile entry
    local -a check
    _check_fixture || return 1
    profile=$(_fence_sandbox_profile) || return 1
    out=$(/usr/bin/sandbox-exec -p "$profile" "${check[@]}" "$nonce" 2>&1) || rc=$?
    assert_eq "0 $FENCE_PASSED" "$rc $out" "the refused write passes" || return 1
    assert_eq "$CS_FENCE_GENERATION" "$(cat "$scratch")" "the first write landed" || return 1
    assert_not_exists "$target" "the second did not" || return 1
    assert_eq "" "$(_guard_event PostToolUse "$(_bash_event "cs -fence-check $nonce" "$out")")" "the guard takes its answer" || return 1
    assert_eq "$nonce" "$(cat "$claim/fence.ready")" "the tools are open" || return 1
    for entry in .cs/memory/note .cs/plans/note art/page; do
        _shell_writes "$profile" "$entry" || { echo "  FAIL: the fence keeps a worker's shell from $entry"; return 1; }
    done
    for entry in .cs/local/state .CS/local/state .cs/handoffs/note .cs/local/queue/task .claude/settings.json other/page; do
        ! _shell_writes "$profile" "$entry" || { echo "  FAIL: the fence lets a worker's shell write $entry"; return 1; }
    done
)

run_test test_fence_check_passes_in_a_sandbox

# A job that takes the member's whole folder leaves the member's settings and
# what cs keeps in .cs closed to its shell.
test_fence_whole_member_in_a_sandbox() (
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] || return 77
    local profile entry
    _fixture || return 1
    sed 's|write: game/art/|write: game/|' "$claim/claim" > "$claim/new" && mv "$claim/new" "$claim/claim" || return 1
    _prepare_fence || return 1
    profile=$(_fence_sandbox_profile) || return 1
    for entry in src/deep/page .cs/memory/note .cs/plans/note .cs/local/job/requests/one; do
        _shell_writes "$profile" "$entry" || { echo "  FAIL: the fence keeps a worker's shell from $entry"; return 1; }
    done
    for entry in .cs/README.md .cs/handoffs/note .cs/narrative-archive/a/note .cs/local/state .cs/local/queue/task .cs/local/job/other/one .claude/settings.json; do
        ! _shell_writes "$profile" "$entry" || { echo "  FAIL: the fence lets a worker's shell write $entry"; return 1; }
    done
)

run_test test_fence_whole_member_in_a_sandbox

# Seatbelt compares names without regard to case, so a grant with a capital
# letter opens what it names and nothing beside it.
test_fence_capital_letters_in_a_sandbox() (
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] || return 77
    local profile entry kept="" open=""
    _fixture || return 1
    rmdir "$member/art" || return 1
    printf 'game/%s\0' Art/ assets/ README.md > "$TEST_TMPDIR/writes" || return 1
    _claim_descriptor "$top" studio paint game aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$TEST_TMPDIR/writes" > "$claim/claim" || return 1
    _prepare_fence || return 1
    profile=$(_fence_sandbox_profile) || return 1
    for entry in Art/page assets/page README.md .cs/memory/note; do
        _shell_writes "$profile" "$entry" || kept="$kept $entry"
    done
    for entry in _x '[x]' ']x' '^x' '`x' '\x' '@x' zoo Boo ar arts readme readme.mdx; do
        ! _shell_writes "$profile" "$entry/page" || open="$open $entry"
    done
    assert_eq "grants closed: none; names beside them open: none" \
        "grants closed:${kept:- none}; names beside them open:${open:- none}" "what a worker's shell can write" || return 1
)

run_test test_fence_capital_letters_in_a_sandbox

# The Stop hook, outside the fence, keeps the member's conversation index; the
# worker's search reads it from inside.
test_fence_history_in_a_sandbox() (
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] || return 77
    require_tool rg || return $?
    local profile out search="$SCRIPT_DIR/../skills/session-history/scripts/search.sh"
    local index="$TEST_TMPDIR/repo/game/.cs/local/conversation-index"
    _fixture && _prepare_fence || return 1
    profile=$(_fence_sandbox_profile) || return 1
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/projects" CS_SESSIONS_ROOT="$SESSIONS_ROOT" CS_BIN="$SCRIPT_DIR/../bin/cs"
    export CLAUDE_SESSION_NAME=game CLAUDE_SESSION_DIR="$member" CLAUDE_SESSION_META_DIR="$member/.cs"
    export CS_FENCE_CLAIM="$claim/claim" TMPDIR="$TEST_TMPDIR/tmp"
    unset CLAUDE_CODE_SESSION_ID CS_GROUP_LAUNCH
    local transcripts
    transcripts="$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$member")"
    mkdir -p "$transcripts" "$index" "$TMPDIR" || return 1
    jq -cn '{type: "user", message: {role: "user", content: "the heron nests"}, timestamp: "2026-11-02T10:00:00.000Z"}' \
        > "$transcripts/conv-a.jsonl" || return 1
    "$BASH" "$search" refresh --dirs "$transcripts" "$index" || return 1
    out=$(/usr/bin/sandbox-exec -p "$profile" "$BASH" "$search" search heron 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "conv-a 2026-11-02T10:00:00.000Z user: the heron nests" "$out" "the hit" || return 1
    assert_eq "" "$(ls -A "$TMPDIR")" "no work folder left" || return 1
)

run_test test_fence_history_in_a_sandbox

# claude runs the command its own prompt gives it, so each start with a fence
# says it there.
test_fence_prompt() (
    _fixture || return 1
    _CS_FENCE_CHECK="cs -fence-check 0123"
    local first="Before anything else, run cs's fence check, as one Bash call: cs -fence-check 0123."
    assert_eq "Spawned by a.b. $first Your brief is .cs/brief.md: read it first. Then begin." \
        "$(_fence_prompt "Spawned by a.b. Your brief is .cs/brief.md: read it first. Then begin.")" "after the spawner" || return 1
    assert_eq "$first Continue from the pending rotation handoff." "$(_fence_prompt "Continue from the pending rotation handoff.")" "before any other work" || return 1
    assert_eq "$first Then wait for my next message." "$(_fence_prompt "")" "alone" || return 1
    assert_eq "$first Then wait for my next message." "$(_fence_prompt "/color red")" "in place of the color" || return 1
    assert_eq "/finish art" "$(_fence_prompt "/finish art")" "a command stays a command" || return 1
)

run_test test_fence_prompt

_hook_fixture() {
    _fixture || return 1
    _prepare_fence || return 1
    export CLAUDE_SESSION_DIR="$member" CLAUDE_SESSION_META_DIR="$member/.cs" CLAUDE_SESSION_NAME=game
    export CS_TEST_SYNC=1 CS_SESSIONS_ROOT="$SESSIONS_ROOT"
    export GIT_AUTHOR_NAME=game GIT_AUTHOR_EMAIL=game@example.org GIT_COMMITTER_NAME=game GIT_COMMITTER_EMAIL=game@example.org
    uuid=01234567-1234-1234-1234-123456789abc
    input=$(jq -nc --arg id "$uuid" --arg p "$member/art/a" '{session_id:$id,tool_name:"Write",tool_input:{file_path:$p}}')
}

test_fence_pin() (
    _hook_fixture || return 1
    local hook kind
    printf '#!/bin/sh\necho called >> "$HOME/git-called"\nexit 1\n' > "$TEST_TMPDIR/pm/git"
    chmod +x "$TEST_TMPDIR/pm/git" || return 1
    for kind in file folder; do
        if [ "$kind" = file ]; then
            echo "gitdir: $member/.cs/local" > "$member/.git"
        else
            mkdir "$member/.git" || return 1
        fi
        for hook in autosave-commits session-start session-end; do
            "$BASH" "$HOOKS_DEPLOY_DIR/$hook.sh" <<< "$input" >/dev/null || return 1
            assert_not_exists "$HOME/git-called" "$hook skips nested $kind before Git" || return 1
            assert_not_exists "$member/.cs/session.log" "$hook wrote nothing" || return 1
        done
        rm -r "$member/.git" || return 1
    done
)

run_test test_fence_pin

test_fence_snapshot() (
    _hook_fixture || return 1
    local shadow="refs/worktree/cs/session/$uuid" files before
    echo base > "$member/other"
    git -C "$top" add game/other && git -C "$top" commit -qm base || return 1
    echo staged > "$member/other"
    git -C "$top" add game/other || return 1
    before=$(git -C "$top" write-tree) || return 1
    echo mine > "$member/art/a"
    echo secret > "$member/.cs/local/job/requests/one"
    mkdir -p "$member/.cs/memory" || return 1
    echo memo > "$member/.cs/memory/note"
    "$BASH" "$HOOKS_DEPLOY_DIR/autosave-commits.sh" <<< "$input" || return 1
    files=$(git -C "$top" diff --name-only HEAD "$shadow") || return 1
    assert_eq $'game/.cs/memory/note\ngame/art/a' "$files" "exact scoped tree" || return 1
    assert_eq "$before" "$(git -C "$top" write-tree)" "index intact" || return 1
    assert_eq "cs-fence: $CS_FENCE_GENERATION" "$(git -C "$top" log -1 --format=%B "$shadow" | grep '^cs-fence:')" "scope pinned" || return 1
    before=$(git -C "$top" rev-parse "$shadow") || return 1
    CS_FENCE_WRITES="" "$BASH" "$HOOKS_DEPLOY_DIR/autosave-commits.sh" <<< "$input" || return 1
    assert_eq "$before" "$(git -C "$top" rev-parse "$shadow")" "no fallback" || return 1
)

run_test test_fence_snapshot

test_fence_binding() (
    _fixture || return 1
    _prepare_fence || return 1
    local rc=0 requests="$member/.cs/local/job/requests"
    cp "$claim/fence.launch" "$claim/fence.ready" || return 1
    printf '#!/bin/sh\necho called > "$HOME/drained"\n' > "$TEST_TMPDIR/pm/cs"
    chmod +x "$TEST_TMPDIR/pm/cs" || return 1
    : > "$requests/request"
    "$BASH" "$HOOKS_DEPLOY_DIR/fence-guard.sh" post game "$requests" "$claim/claim" <<< '{}' || rc=$?
    assert_eq 2 "$rc" "missing callback arguments" || return 1
    assert_not_exists "$HOME/drained" "no drain without generation" || return 1
    printf 'route: spawn\nsession: game\ngeneration: old\nlaunch: token\n' > "$claim/taken"
    _guard_event PostToolUse '{}' >/dev/null || return 1
    assert_not_exists "$HOME/drained" "no stale take" || return 1
    rc=0
    _fence_launch_args game "$ref" || rc=$?
    assert_eq 1 "$rc" "stale take cannot issue settings" || return 1
)

run_test test_fence_binding

test_fence_roots() (
    _fixture || return 1
    local why rc=0
    mkdir -p "$member/.claude" || return 1
    printf '{"autoMemoryDirectory":"%s"}\n' "$HOME" > "$member/.claude/settings.local.json"
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 0 "$rc" "refuse redirected memory" || return 1
    assert_eq "game: autoMemoryDirectory in $member/.claude/settings.local.json" "$why" "root named" || return 1
    printf '{"autoMemoryDirectory":"%s/.cs/memory","plansDirectory":".cs/plans"}\n' "$member" > "$member/.claude/settings.local.json"
    ln -s "$HOME" "$member/.cs/memory" || return 1
    assert_eq "game: linked bookkeeping path" "$(_fence_refusal game "$member" "$ref")" "no linked grants" || return 1
    unlink "$member/.cs/memory" || return 1
    mkdir -p "$SESSIONS_ROOT/studio/.cs/local/group" || return 1
    echo "$HOME" > "$SESSIONS_ROOT/studio/.cs/local/group/outside"
    assert_eq "game: group outside grants are disabled" "$(_fence_refusal game "$member" "$ref")" "group grants wait" || return 1
)

run_test test_fence_roots

test_fence_peer() (
    _fixture || return 1
    echo game > "$SESSIONS_ROOT/studio/.cs/local/group/members" || return 1
    _prepare_fence || return 1
    local why
    why=$(_guard_event PreToolUse '{"tool_name":"Bash","tool_input":{"command":"true"}}' | jq -r .hookSpecificOutput.permissionDecisionReason) || return 1
    assert_eq "cs -fence-check $(<"$claim/fence.launch")" "${why##*$'\n'}" "the check needs no peer" || return 1
)

run_test test_fence_peer

test_fence_whole_member() (
    _fixture || return 1
    sed 's|write: game/art/|write: game/|' "$claim/claim" > "$claim/new" && mv "$claim/new" "$claim/claim" || return 1
    _prepare_fence || return 1
    assert_eq 0 "$(jq --arg m "$member/" '[.sandbox.filesystem.denyWrite[]|select(startswith($m+"["))]|length' "$claim/fence.json")" "no member-wide complement" || return 1
    local entry input
    cp "$claim/fence.launch" "$claim/fence.ready" || return 1
    input=$(jq -nc --arg p "$member/src/page" '{tool_name:"Edit",tool_input:{file_path:$p}}') || return 1
    assert_eq "" "$(_guard_event PreToolUse "$input")" "allow whole-member Edit" || return 1
    for entry in .CS/local/pre-open .Claude/settings.json .CLAUDE/settings.local.json .cs/local/pre-open .claude/settings.json; do
        input=$(jq -nc --arg p "$member/$entry" '{tool_name:"Write",tool_input:{file_path:$p}}') || return 1
        assert_eq deny "$(_guard_event PreToolUse "$input" | jq -r .hookSpecificOutput.permissionDecision)" "protect $entry" || return 1
    done
    jq -e --arg m "$member" '.sandbox.filesystem.denyWrite as $d |
        ([$m+"/.cs/local/pre-open",$m+"/.claude"] - $d == [])' "$claim/fence.json" >/dev/null || return 1
)

run_test test_fence_whole_member

# Another session's folder can lie inside the write set. Its .cs is not the
# worker's in any letter case; the folder's other files are, and so is what
# the worker keeps in its own .cs.
test_fence_nested_session() (
    _fixture || return 1
    local entry input
    mkdir -p "$member/art/[inner]/.cs/local" && ln -s "$member/art/[inner]" "$SESSIONS_ROOT/inner" || return 1
    _prepare_fence || return 1
    cp "$claim/fence.launch" "$claim/fence.ready" || return 1
    for entry in "art/[inner]/.cs/README.md" "art/[inner]/.CS/local/queue/task" "art/[inner]/.cs" "art/deep/er/.Cs/note"; do
        input=$(jq -nc --arg p "$member/$entry" '{tool_name:"Write",tool_input:{file_path:$p}}') || return 1
        assert_eq "studio/paint writes: game/art/: protected metadata" \
            "$(_guard_event PreToolUse "$input" | jq -r 'select(.hookSpecificOutput.permissionDecision=="deny").hookSpecificOutput.permissionDecisionReason')" "deny $entry" || return 1
    done
    for entry in "art/[inner]/page" art/x.cs/page art/.css/page .cs/memory/note .cs/plans/note .cs/local/job/requests/one; do
        input=$(jq -nc --arg p "$member/$entry" '{tool_name:"Write",tool_input:{file_path:$p}}') || return 1
        assert_eq "" "$(_guard_event PreToolUse "$input")" "allow $entry" || return 1
    done
)

run_test test_fence_nested_session

test_fence_ignored_notes() (
    _hook_fixture || return 1
    echo '/game/.cs/' >> "$top/.git/info/exclude"
    mkdir -p "$member/.cs/memory" "$member/.cs/plans" || return 1
    touch "$member/.cs/memory/m" "$member/.cs/plans/p" "$member/.cs/local/job/requests/private" "$member/art/a" || return 1
    "$BASH" "$HOOKS_DEPLOY_DIR/autosave-commits.sh" <<< "$input" || return 1
    assert_eq $'game/.cs/memory/m\ngame/.cs/plans/p\ngame/art/a' "$(git -C "$top" ls-tree -r --name-only "refs/worktree/cs/session/$uuid")" "adopted bookkeeping" || return 1
)

run_test test_fence_ignored_notes

test_fence_guard_errors() (
    _fixture || return 1
    local guard="$SCRIPT_DIR/../hooks/fence-guard.sh" rc=0 mode
    local args=(pre game nowhere "$claim/missing" gen "$member" "$SESSIONS_ROOT" token "$top/peer" nonce)
    for mode in short absent failed; do
        rc=0
        case "$mode" in
            short) "$BASH" "$guard" pre 2>"$HOME/error" || rc=$? ;;
            absent) PATH="$TEST_TMPDIR/pm" "$BASH" "$guard" "${args[@]}" 2>"$HOME/error" || rc=$? ;;
            failed)
                printf '#!/bin/sh\nexit 1\n' > "$TEST_TMPDIR/pm/jq"
                chmod +x "$TEST_TMPDIR/pm/jq" || return 1
                "$BASH" "$guard" "${args[@]}" 2>"$HOME/error" || rc=$? ;;
        esac
        assert_eq 2 "$rc" "block on $mode" || return 1
        grep -q 'fence' "$HOME/error" || return 1
    done
)

run_test test_fence_guard_errors

test_fence_relaunch() (
    _fixture || return 1
    _prepare_fence || return 1
    local input='{"tool_name":"Read"}' probe response out
    probe=$(_guard_event PreToolUse "$input" | jq -r .hookSpecificOutput.permissionDecisionReason | tail -1) || return 1
    echo "$CS_FENCE_GENERATION" > "$member/.cs/local/job/requests/.probe-$CS_FENCE_GENERATION"
    response=$(_bash_event "$probe" "$FENCE_PASSED") || return 1
    _guard_event PostToolUse "$response" || return 1
    assert_eq "" "$(_guard_event PreToolUse "$input")" "ready first launch" || return 1
    _prepare_fence || return 1
    out=$(_guard_event PreToolUse "$input") || return 1
    assert_eq deny "$(jq -r .hookSpecificOutput.permissionDecision <<< "$out")" "repeat canary on relaunch" || return 1
    _guard_event PostToolUse "$response" >/dev/null || return 1
    assert_not_exists "$claim/fence.ready" "the check of the launch before opens nothing" || return 1
)

run_test test_fence_relaunch

test_fence_switches() (
    _fixture || return 1
    local item why
    for item in --bare --safe-mode CLAUDE_CODE_SIMPLE CLAUDE_CODE_SAFE_MODE CLAUDE_CODE_SUBPROCESS_ENV_SCRUB; do
        why=$(
            if [[ "$item" = --* ]]; then CLAUDE_CODE_BIN="claude $item"; else export "$item=1"; fi
            _fence_refusal game "$member" "$ref"
        ) || why=
        assert_eq yes "$(if [[ "$why" = *"$item"* ]]; then echo yes; fi)" "refuse $item" || return 1
    done
)

run_test test_fence_switches

test_fence_absolute() (
    _fixture || return 1
    _prepare_fence || return 1
    cp "$claim/fence.launch" "$claim/fence.ready" || return 1
    local path out
    # shellcheck disable=SC2088 # The guard must reject an unexpanded tilde.
    for path in art/a '~/art/a' "$member/art/../other"; do
        out=$(_guard_event PreToolUse "$(jq -nc --arg p "$path" '{tool_name:"Write",tool_input:{file_path:$p}}')") || return 1
        assert_eq deny "$(jq -r .hookSpecificOutput.permissionDecision <<< "$out")" "deny ambiguous $path" || return 1
    done
)

run_test test_fence_absolute

test_fence_grant_names() (
    _fixture || return 1
    local entry rc why
    mkdir "$member/sub" || return 1
    for entry in "game/a b/" "game/café/" "game/"; do
        if [ "$entry" = game/ ]; then
            unlink "$SESSIONS_ROOT/game" && ln -s "$member/sub" "$SESSIONS_ROOT/game" || return 1
            member="$member/sub"
        fi
        printf '%s\0' "$entry" > "$TEST_TMPDIR/writes"
        _claim_descriptor "$top" studio paint game aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$TEST_TMPDIR/writes" > "$claim/claim" || return 1
        rc=0
        why=$(_fence_refusal game "$member" "$ref") || rc=$?
        assert_eq 0 "$rc" "refuse grant $entry" || return 1
        [[ "$why" = *"$entry"* ]] || return 1
        if [ "$entry" = game/ ]; then
            assert_eq "game: grant above member: $entry" "$why" "ancestor grant" || return 1
        else
            assert_eq "game: unrepresentable grant: $entry" "$why" "invalid grant" || return 1
        fi
    done
)

run_test test_fence_grant_names

# A Unity project in the member's folder, above it in the checkout, or on
# the way from it to a write path is refused; one beside the member is not.
test_fence_unity_projects() (
    _fixture || return 1
    local place why rc=0
    mkdir "$member/art/hero" || return 1
    printf 'game/art/hero/\0' > "$TEST_TMPDIR/writes" || return 1
    _claim_descriptor "$top" studio paint game aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$TEST_TMPDIR/writes" > "$claim/claim" || return 1
    for place in "$member" "$top" "$member/art" "$member/art/hero"; do
        mkdir "$place/ProjectSettings" && : > "$place/ProjectSettings/ProjectVersion.txt" || return 1
        rc=0
        why=$(_fence_refusal game "$member" "$ref") || rc=$?
        assert_eq "0 game: Unity projects take exclusive jobs; recreate the job without --fenced" "$rc $why" "refuse a Unity project at $place" || return 1
        rm -r "$place/ProjectSettings" || return 1
    done
    mkdir "$top/peer/ProjectSettings" && : > "$top/peer/ProjectSettings/ProjectVersion.txt" || return 1
    rc=0
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "accept a member beside a Unity project ($why)" || return 1
)

run_test test_fence_unity_projects

test_fence_unrelated_claim() (
    _fixture || return 1
    local broken="$SESSIONS_ROOT/.checkouts/999-999/fenced/zz@yy" rc=0 why
    mkdir -p "$broken" || return 1
    echo damaged > "$broken/claim"
    _fence_launch_args plain "" || rc=$?
    assert_eq 0 "$rc" "plain launch ignores unrelated claim" || return 1
    _prepare_fence || rc=$?
    assert_eq 0 "$rc" "fenced launch ignores unrelated claim" || return 1
    echo damaged > "$claim/claim"
    why=$(_fence_launch_args game "$ref" 2>&1) || rc=$?
    assert_eq 1 "$rc" "reject own damaged claim" || return 1
    [[ "$why" = *"$claim/claim"* ]] || return 1
)

run_test test_fence_unrelated_claim

test_fence_reopen() (
    _fixture || return 1
    _prepare_fence || return 1
    _claim_reserve_taker game "$ref" "$CS_FENCE_GENERATION" "$(_claim_identity "$member")" || return 1
    _CS_CLAUDE_ARGS=()
    unset CS_FENCE_TOP CS_FENCE_WRITES
    _fence_launch_args game "" || return 1
    assert_eq "--settings $claim/fence.json" "${_CS_CLAUDE_ARGS[*]:-}" "reopened take gets settings" || return 1
    assert_eq "$top:game/art/" "$CS_FENCE_TOP:$CS_FENCE_WRITES" "reopened grant" || return 1
)

run_test test_fence_reopen

test_fence_stop_once() (
    _fixture || return 1
    _prepare_fence || return 1
    assert_eq block "$(_guard_event Stop '{"stop_hook_active":false}' | jq -r .decision)" "first stop blocked" || return 1
    assert_eq "" "$(_guard_event Stop '{"stop_hook_active":true}')" "second stop released" || return 1
)

run_test test_fence_stop_once

test_fence_linked_state() (
    _fixture || return 1
    local entry
    for entry in private narrative-archive; do
        ln -s "$HOME" "$member/.cs/$entry" || return 1
        assert_eq "game: linked bookkeeping path" "$(_fence_refusal game "$member" "$ref")" "refuse linked $entry at launch" || return 1
        unlink "$member/.cs/$entry" || return 1
    done
)

run_test test_fence_linked_state

test_fence_clean_end() (
    _hook_fixture || return 1
    local shadow="refs/worktree/cs/session/$uuid" out
    unset TMUX TMUX_PANE CS_LEAD_PID
    printf '#!/bin/sh\nexit 1\n' > "$TEST_TMPDIR/pm/cs"
    chmod +x "$TEST_TMPDIR/pm/cs" || return 1
    git -C "$top" commit --allow-empty -qm base || return 1
    echo mine > "$member/art/a"
    "$BASH" "$HOOKS_DEPLOY_DIR/autosave-commits.sh" <<< "$input" || return 1
    git -C "$top" rev-parse --verify "$shadow" >/dev/null || return 1
    out=$("$BASH" "$HOOKS_DEPLOY_DIR/session-start.sh" <<< "$input") || return 1
    jq -e '.hookSpecificOutput.additionalContext | contains("Fenced snapshot") and contains("game/art/a")' <<< "$out" >/dev/null || return 1
    "$BASH" "$HOOKS_DEPLOY_DIR/session-end.sh" <<< "$input" >/dev/null || return 1
    assert_eq "" "$(git -C "$top" rev-parse -q --verify "$shadow")" "clean end clears matching snapshot" || return 1
    out=$("$BASH" "$HOOKS_DEPLOY_DIR/session-start.sh" <<< "$input") || return 1
    jq -e '.hookSpecificOutput.additionalContext | contains("CRASH RECOVERY") | not' <<< "$out" >/dev/null || return 1
)

run_test test_fence_clean_end

test_fence_crash_restore() (
    _hook_fixture || return 1
    local shadow="refs/worktree/cs/session/$uuid" snapshot context denied
    unset TMUX TMUX_PANE CS_LEAD_PID
    printf '#!/bin/sh\nexit 1\n' > "$TEST_TMPDIR/pm/cs"
    chmod +x "$TEST_TMPDIR/pm/cs" || return 1
    git -C "$top" commit --allow-empty -qm base || return 1
    echo mine > "$member/art/a"
    "$BASH" "$HOOKS_DEPLOY_DIR/autosave-commits.sh" <<< "$input" || return 1
    snapshot=$(git -C "$top" rev-parse --verify "$shadow") || return 1
    context=$("$BASH" "$HOOKS_DEPLOY_DIR/session-start.sh" <<< "$input" | jq -er .hookSpecificOutput.additionalContext) || return 1
    assert_eq "IMPORTANT: Nobody answers questions in this job's window. Before any other work, run the restore command below. The trusted recovery runner refuses unsafe restores. Wait for its result after the command returns. In your result report to the group, say what was restored or why the runner refused. If the runner refuses or the outcome is uncertain, leave the snapshot for a person to review. Do not discard it or run cs -commit-paths --accept-head.
Fenced snapshot $snapshot. The restore command below runs through the trusted recovery runner. Only the person reviewing the job may use the discard command.
cs -recover restore $shadow $snapshot
cs -recover discard $shadow $snapshot" \
        "$(grep -B2 -A1 '^cs -recover restore ' <<< "$context")" "The fenced worker must restore first and report the outcome" || return 1
    denied=$(grep -Eow 'AskUserQuestion|SendMessage|ListAgents|Agent|Skill|TaskCreate|TaskUpdate|TaskList|WebFetch|WebSearch|EnterPlanMode|ExitPlanMode|TodoWrite' <<< "$context" | sort -u)
    assert_eq "" "$denied" "Crash recovery names no denied tools" || return 1
    assert_eq "Crash recovery: found 1 unsaved file(s), worker is restoring through the recovery runner" \
        "$(sed -n 's/^.*] \(Crash recovery: .*\)$/\1/p' "$member/.cs/local/session.log")" "Log the worker restore" || return 1
)

run_test test_fence_crash_restore

test_fence_early_roster() (
    _fixture || return 1
    local roster="$SESSIONS_ROOT/studio/.cs/local/group/members" rc why kind
    for kind in missing unresolved punctuation; do
        case "$kind" in
            missing) echo game > "$roster" ;;
            unresolved) printf 'game\npeer\ngone\n' > "$roster" ;;
            punctuation)
                printf 'game\npeer\n' > "$roster"
                echo 'write: game/extra+/' >> "$claim/claim" ;;
        esac
        rc=0
        why=$(_fence_refusal game "$member" "$ref") || rc=$?
        if [ "$kind" = missing ]; then
            assert_eq 1 "$rc" "lone member passes policy" || return 1
            assert_eq "" "$why" "no lone-member refusal" || return 1
            continue
        fi
        assert_eq 0 "$rc" "refuse $kind before take" || return 1
        if [ "$kind" = punctuation ]; then
            assert_eq "game: unrepresentable grant: game/extra+/" "$why" "punctuation" || return 1
        else
            assert_eq "game: cannot resolve roster entry: gone" "$why" "$kind roster" || return 1
        fi
        [ -n "$why" ] || return 1
    done
)

run_test test_fence_early_roster

test_fence_settings_coverage() (
    # A missing callback timeout must make the settings test fail.
    _fixture || return 1
    _prepare_fence || return 1
    jq 'del(.hooks.Stop[0].hooks[0].timeout)' "$claim/fence.json" > "$claim/bad" && mv "$claim/bad" "$claim/fence.json" || return 1
    local rc=0
    _check_fence_settings >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "settings test detects missing timeout" || return 1
)

run_test test_fence_settings_coverage

test_fence_settings_sources() (
    _fixture || return 1
    local file="$HOME/.claude/remote-settings.json" why rc=0 flag arg
    echo '{"disableAllHooks":true}' > "$file"
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 0 "$rc" "refuse disabled hooks in remote settings" || return 1
    assert_eq "game: disableAllHooks in $file" "$why" "name remote settings" || return 1
    echo '{}' > "$file"
    for flag in --add-dir --settings --setting-sources; do
        for arg in "$flag value" "$flag=value"; do
            rc=0
            why=$(CLAUDE_CODE_BIN="claude $arg" _fence_refusal game "$member" "$ref") || rc=$?
            assert_eq 0 "$rc" "refuse $arg" || return 1
            [[ "$why" = *"$flag"* ]] || return 1
        done
    done
)

run_test test_fence_settings_sources

test_fence_allow_rules() (
    _fixture || return 1
    local file="$HOME/.claude/settings.json" rule why rc
    for rule in 'Edit(//**)' 'Edit(~/**)' Write Edit 'Write(/art/**)' 'Edit(art/../other)' 'Write(artwork/**)' ' Edit ( ./other/** ) '; do
        jq -n --arg rule "$rule" '{permissions:{allow:["Read",$rule]}}' > "$file" || return 1
        rc=0
        why=$(_fence_refusal game "$member" "$ref") || rc=$?
        assert_eq 0 "$rc" "refuse $rule" || return 1
        assert_eq "game: permissions.allow in $file" "$why" "name rule source" || return 1
    done
    jq -n --arg abs "Edit(/$member/art/**)" '{permissions:{allow:["Write(art/page)","Edit(./art/**)",$abs]}}' > "$file" || return 1
    rc=0
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "allow rules inside art ($why)" || return 1
)

run_test test_fence_allow_rules

test_fence_sandbox_keys() (
    _fixture || return 1
    local file key why rc
    mkdir -p "$member/.claude" "$CS_CLAUDE_MANAGED_DIR" || return 1
    for file in "$HOME/.claude/remote-settings.json" "$HOME/.claude/settings.json" \
        "$CS_CLAUDE_MANAGED_DIR/managed-settings.json" "$member/.claude/settings.local.json"; do
        for key in enableWeakerNetworkIsolation enableWeakerNestedSandbox allowAppleEvents network.allowAllUnixSockets; do
            jq -n --arg key "sandbox.$key" 'setpath($key|split(".");true)' > "$file" || return 1
            rc=0
            why=$(_fence_refusal game "$member" "$ref") || rc=$?
            assert_eq 0 "$rc" "refuse sandbox.$key in $file" || return 1
            assert_eq "game: sandbox.$key in $file" "$why" "name weakening key" || return 1
        done
        echo '{"sandbox":{"enableWeakerNetworkIsolation":false,"enableWeakerNestedSandbox":false,"allowAppleEvents":false,"network":{"allowAllUnixSockets":false}}}' > "$file"
        rc=0
        why=$(_fence_refusal game "$member" "$ref") || rc=$?
        assert_eq 1 "$rc" "accept disabled switches ($why)" || return 1
        unlink "$file" || return 1
    done
)

run_test test_fence_sandbox_keys

test_fence_tiers() (
    _fixture || return 1
    local file="$HOME/.claude/settings.json" rc=0 why key json
    cat > "$file" <<'JSON'
{
  "model":"sonnet", "statusLine":{"type":"command","command":"cs-statusline"},
  "enabledPlugins":{"example@local":true}, "env":{"EDITOR":"vi","CLAUDE_CODE_SIMPLE":"false"},
  "permissions":{"defaultMode":"acceptEdits","allow":["Read","Bash(git status)","Edit(./art/**)"],"deny":["WebFetch"]},
  "skipDangerousModePermissionPrompt":true,
  "hooks":{
    "Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/notify.sh"},{"type":"command","command":"~/.claude/hooks/cs/session-end.sh extra"}]}],
    "SessionStart":[{"hooks":[{"type":"command","command":"~/.claude/hooks/cs/session-start.sh","timeout":30}]}],
    "PostToolUse":[{"matcher":"Write|Edit","hooks":[{"type":"command","command":"~/.claude/hooks/cs/autosave-commits.sh","timeout":10,"async":true}]}]
  }
}
JSON
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "accept installed user tier ($why)" || return 1
    jq -n --arg p "$member/art" '{sandbox:{enabled:true,allowUnsandboxedCommands:false,filesystem:{allowWrite:[$p]}},permissions:{additionalDirectories:[$p]}}' > "$file"
    rc=0
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "accept existing grant ($why)" || return 1
    # The fence turns the sandbox on in claude's launch settings, which win
    # over the user's file.
    echo '{"sandbox":{"enabled":false}}' > "$file"
    rc=0
    why=$(_fence_refusal game "$member" "$ref") || rc=$?
    assert_eq 1 "$rc" "accept a user who turned the sandbox off ($why)" || return 1
    mkdir -p "$CS_CLAUDE_MANAGED_DIR" "$member/.claude" || return 1
    while IFS=' ' read -r key json; do
        printf '%s\n' "$json" > "$file"
        rc=0
        why=$(_fence_refusal game "$member" "$ref") || rc=$?
        assert_eq 0 "$rc" "refuse $key" || return 1
        assert_eq "game: $key in $file" "$why" "name key and file" || return 1
    done <<'JSON'
sandbox.failIfUnavailable {"sandbox":{"failIfUnavailable":false}}
sandbox.enabledPlatforms {"sandbox":{"enabledPlatforms":["linux"]}}
sandbox.allowUnsandboxedCommands {"sandbox":{"allowUnsandboxedCommands":true}}
sandbox.excludedCommands {"sandbox":{"excludedCommands":["git"]}}
sandbox.filesystem.allowWrite {"sandbox":{"filesystem":{"allowWrite":["/tmp"]}}}
sandbox.filesystem.disabled {"sandbox":{"filesystem":{"disabled":true}}}
permissions.additionalDirectories {"permissions":{"additionalDirectories":["/tmp"]}}
permissions.defaultMode {"permissions":{"defaultMode":"bypassPermissions"}}
dangerouslySkipPermissions {"dangerouslySkipPermissions":true}
disableAllHooks {"disableAllHooks":true}
allowManagedHooksOnly {"allowManagedHooksOnly":true}
strictPluginOnlyCustomization {"strictPluginOnlyCustomization":["hooks"]}
hooks {"hooks":[]}
env.CLAUDE_CODE_SAFE_MODE {"env":{"CLAUDE_CODE_SAFE_MODE":"yes"}}
env.CLAUDE_CODE_SIMPLE {"env":{"CLAUDE_CODE_SIMPLE":"1"}}
env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB {"env":{"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB":"true"}}
JSON
    unlink "$file" || return 1
    for file in "$member/.claude/settings.local.json" "$CS_CLAUDE_MANAGED_DIR/managed-settings.json"; do
        echo '{"disableAllHooks":true}' > "$file"
        assert_eq "game: disableAllHooks in $file" "$(_fence_refusal game "$member" "$ref")" "every tier" || return 1
        echo '{"sandbox":{"enabled":false}}' > "$file"
        assert_eq "game: sandbox.enabled in $file" "$(_fence_refusal game "$member" "$ref")" "sandbox off outside the user's file" || return 1
        unlink "$file" || return 1
    done
)

run_test test_fence_tiers

test_fence_skip_switches() (
    _fixture || return 1
    local flag rc why
    for flag in --dangerously-skip-permissions --allow-dangerously-skip-permissions --permission-mode=bypassPermissions '--permission-mode bypassPermissions'; do
        rc=0
        why=$(CLAUDE_CODE_BIN="claude $flag" _fence_refusal game "$member" "$ref") || rc=$?
        assert_eq 0 "$rc" "refuse $flag" || return 1
        [[ "$why" = *CLAUDE_CODE_BIN* ]] || return 1
    done
)

run_test test_fence_skip_switches

test_fence_stop_refusal() (
    _fixture || return 1
    _prepare_fence || return 1
    cp "$claim/fence.launch" "$claim/fence.ready" || return 1
    : > "$member/.cs/local/job/requests/request"
    local out
    printf '#!/bin/sh\necho "$*" > "$HOME/drained"\nexit 1\n' > "$TEST_TMPDIR/pm/cs"
    chmod +x "$TEST_TMPDIR/pm/cs" || return 1
    out=$(_guard_event Stop '{"stop_hook_active":true}') || return 1
    assert_eq "" "$out" "no repeated Stop block" || return 1
    assert_eq "-commit-requests game" "$(cat "$HOME/drained")" "repeated Stop drains" || return 1
    out=$(_guard_event Stop '{}') || return 1
    assert_eq block "$(jq -r .decision <<< "$out")" "first refusal blocks" || return 1
    assert_eq true "$(jq '.reason|fromjson|.diagnostic|length>0' <<< "$out")" "nonempty refusal" || return 1
)

run_test test_fence_stop_refusal

test_fence_runner_warning() (
    _fixture || return 1
    _prepare_fence || return 1
    cp "$claim/fence.launch" "$claim/fence.ready" || return 1
    : > "$member/.cs/local/job/requests/request"
    local out
    cat > "$TEST_TMPDIR/pm/cs" <<'SH'
#!/bin/sh
echo warning >&2
echo '{"state":"completed","exit":0}'
SH
    chmod +x "$TEST_TMPDIR/pm/cs" || return 1
    out=$(_guard_event Stop '{}') || return 1
    assert_eq "" "$out" "successful warning stays quiet" || return 1
    out=$(_guard_event PostToolUse '{}') || return 1
    assert_eq 0 "$(jq -r '.hookSpecificOutput.additionalContext|fromjson|.exit' <<< "$out")" "intact receipt" || return 1
)

run_test test_fence_runner_warning
report_results
