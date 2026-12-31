#!/usr/bin/env bash
# ABOUTME: Tests for linked groups: a base session's roster of member sessions, the folders
# ABOUTME: its claude is given with --add-dir, and the jobs it hands a member's checkout.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"

setup() {
    TEST_TMPDIR="$(make_temp_dir test_groups)"
    TEST_TMPDIR="$(cd "$TEST_TMPDIR" && pwd -P)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    # git looks for no repository above the test folder, so a folder that is
    # no checkout stays none wherever the suite runs.
    export GIT_CEILING_DIRECTORIES="$TEST_TMPDIR"
    export CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/claude-projects"
    mkdir -p "$CS_TRANSCRIPTS_DIR"
    unset TMUX CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_SPAWN_TOKEN 2>/dev/null || true
    # A claude that records its argv, one argument per line, so a test reads
    # where each argument begins and ends, and the CS_GROUP_LAUNCH it got.
    cat > "$TEST_TMPDIR/claude" << STUB
#!/bin/bash
[ "\$*" != --version ] || { echo '2.1.337 (Claude Code)'; exit 0; }
printf '%s\n' "\$@" > "$TEST_TMPDIR/argv"
printf '%s\n' "\${CS_GROUP_LAUNCH-unset}" > "$TEST_TMPDIR/launch-env"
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
    # A tmux that records its argv: no session exists, and a new one or a
    # new window prints an id. A spawn refused before its window leaves no log.
    export CS_TMUX_BIN="$TEST_TMPDIR/fake-tmux"
    export FAKE_TMUX_DIR="$TEST_TMPDIR/tmux-state"
    mkdir -p "$FAKE_TMUX_DIR"
    cat > "$CS_TMUX_BIN" << 'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_TMUX_DIR/log"
case "$1" in
    has-session) exit 1 ;;
    new-session|new-window) case "$*" in *" -P "*) echo '@0' ;; esac ;;
esac
exit 0
FAKE
    chmod +x "$CS_TMUX_BIN"
}

teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR CS_NO_UPDATE_CHECK CS_NO_ITERM2 CS_TMUX_BIN FAKE_TMUX_DIR 2>/dev/null || true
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

# Pins the platform a group start sees to Linux, where its claude gets
# deny.json, whatever host runs the suite. A test that calls it has a (
# body, so the PATH it exports ends with the test.
_on_linux() {
    mkdir -p "$TEST_TMPDIR/pm" && _stub_uname "$TEST_TMPDIR" Linux || return 1
    export PATH="$TEST_TMPDIR/pm:$PATH"
}

# Pins the platform a group start sees to macOS with a working
# sandbox-exec, where its claude starts under its launch settings, and
# gives cs the repository's fence guard to name, no managed settings, no
# CS_GROUP_LAUNCH and a per-user cache folder $TEST_TMPDIR/cache/, which
# getconf prints with its trailing slash. A test that calls it has a ( body.
_on_a_mac() {
    local real
    mkdir -p "$TEST_TMPDIR/pm" && _stub_uname "$TEST_TMPDIR" Darwin || return 1
    printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/pm/sandbox-exec" && chmod +x "$TEST_TMPDIR/pm/sandbox-exec" || return 1
    real=$(command -v getconf) || return 1
    cat > "$TEST_TMPDIR/pm/getconf" << STUB
#!/bin/sh
if [ "\$1" = DARWIN_USER_CACHE_DIR ]; then echo '$TEST_TMPDIR/cache/'; exit 0; fi
exec '$real' "\$@"
STUB
    chmod +x "$TEST_TMPDIR/pm/getconf" || return 1
    export PATH="$TEST_TMPDIR/pm:$PATH"
    CS_HOOKS_DIR=$(cd "$SCRIPT_DIR/../hooks" && pwd -P) || return 1
    export CS_HOOKS_DIR CS_CLAUDE_MANAGED_DIR="$HOME/managed" CS_CLAUDE_MANAGED_PREFS_DIR="$HOME/prefs"
    unset CLAUDE_CONFIG_DIR CS_GROUP_LAUNCH
}

# Opening a group gives its claude one --add-dir=<folder&gt; token per member,
# the folder where the sessions-root entry leads, before --name, and the
# launch prompt last and unchanged; a member whose folder is gone is named
# on one line and the open goes on (design test 1).
test_opening_a_group_attaches_each_member_as_its_own_token() (
    local game backend out rc=0
    _on_linux || return 1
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
    assert_eq "--name" "$(_argv | sed -n 5p)" "--name follows the members and the group's --settings <file>" || return 1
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
)

# Off macOS, each start of a group writes .cs/local/group/deny.json whole:
# its deny rules are Edit rules under each attached member's .cs, in four
# letter cases, rooted at / (the //abs form), and claude gets the
# file with --settings, two tokens after the --add-dir tokens and before
# --name. A member left out gets no rule, and the next start rewrites the
# file without it (architecture 5.1, 7.10; step 0).
test_a_group_start_denies_its_claude_each_members_records() (
    local game backend file out
    _on_linux || return 1
    create_test_session studio > /dev/null
    game=$(create_test_session_with_git game)
    backend=$(create_test_session backend)
    _in_group studio add game --consent no > /dev/null || return 1
    _in_group studio add backend --consent no > /dev/null || return 1
    printf 'claude_session_color: red\n' >> "$CS_SESSIONS_ROOT/studio/.cs/local/state"
    file="$CS_SESSIONS_ROOT/studio/.cs/local/group/deny.json"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf '%s\n' "--add-dir=$game" "--add-dir=$backend" --settings "$file" --name)" "$(_argv | sed -n 1,5p)" \
        "the members, then --settings and its file as two tokens, then --name" || return 1
    assert_eq "/color red" "$(_argv | tail -n 1)" "the launch prompt is last and unchanged" || return 1
    assert_eq "$(printf '%s\n' \
        "Edit(/$game/.cs/**)" "Edit(/$game/.cS/**)" "Edit(/$game/.Cs/**)" "Edit(/$game/.CS/**)" \
        "Edit(/$backend/.cs/**)" "Edit(/$backend/.cS/**)" "Edit(/$backend/.Cs/**)" "Edit(/$backend/.CS/**)")" \
        "$(jq -r '.permissions.deny[]' "$file")" "four rules per member, each path rooted at / by a leading //" || return 1
    case "$(sed -n 1p "$file" | cut -c1-1)$(jq -r '.permissions.deny[0]' "$file" | cut -c1-7)" in
        '{Edit(//') ;;
        *) echo "  FAIL: the rules are not in the //abs form: $(cat "$file")"; return 1 ;;
    esac
    assert_eq '{"permissions":{}}' "$(jq -c 'del(.permissions.deny)' "$file")" "the file holds the deny rules and nothing else" || return 1

    rm -rf "$backend"
    out=$("$CS_BIN" studio <<< n 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf '%s\n' "--add-dir=$game" --settings "$file" --name)" "$(_argv | sed -n 1,4p)" \
        "the member left out has no --add-dir, and --settings stays" || return 1
    assert_eq "$(printf '%s\n' \
        "Edit(/$game/.cs/**)" "Edit(/$game/.cS/**)" "Edit(/$game/.Cs/**)" "Edit(/$game/.CS/**)")" \
        "$(jq -r '.permissions.deny[]' "$file")" "the next start rewrites the file whole, with no rule for the member left out" || return 1
)

# A sessions root reached through a link spells a member's folder two ways:
# by the link and by the physical path. Each start denies both, the physical
# folder's four rules first, and --add-dir keeps the physical folder
# (design 3.3, architecture 7.10).
test_a_group_start_denies_both_spellings_of_a_member_behind_a_linked_root() (
    local real="$TEST_TMPDIR/sessions" link="$TEST_TMPDIR/root" file out
    _on_linux || return 1
    ln -s "$real" "$link"
    CS_SESSIONS_ROOT="$link"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    file="$link/studio/.cs/local/group/deny.json"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "0" "$(printf '%s\n' "$out" | grep -c -e 'is not attached' -e 'by their physical paths only')" "the open names no member left out and no rule left out: $out" || return 1
    assert_eq "$(printf '%s\n' "--add-dir=$real/game" --settings "$file" --name)" "$(_argv | sed -n 1,4p)" \
        "the member is attached by its physical folder, then --settings and its file" || return 1
    assert_eq "$(printf '%s\n' \
        "Edit(/$real/game/.cs/**)" "Edit(/$real/game/.cS/**)" "Edit(/$real/game/.Cs/**)" "Edit(/$real/game/.CS/**)" \
        "Edit(/$link/game/.cs/**)" "Edit(/$link/game/.cS/**)" "Edit(/$link/game/.Cs/**)" "Edit(/$link/game/.CS/**)")" \
        "$(jq -r '.permissions.deny[]' "$file")" "eight rules: the physical folder's four, then the linked root's four" || return 1
)

# A linked root whose path holds [, ], *, ? or a line break would make its
# rules patterns: the member keeps its physical folder's four rules, and
# the open says on one line that its records are denied there only.
test_a_linked_root_that_reads_as_a_pattern_keeps_the_physical_rules() (
    local real="$TEST_TMPDIR/sessions" link="$TEST_TMPDIR/ro[ot]" file out
    _on_linux || return 1
    ln -s "$real" "$link"
    CS_SESSIONS_ROOT="$link"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    file="$link/studio/.cs/local/group/deny.json"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "studio: the sessions root $link holds [, ], *, ? or a line break, so its claude is denied its members' .cs folders by their physical paths only. Reach the sessions root by a path without them." \
        "$(printf '%s\n' "$out" | grep -F 'or a line break, so')" "one line says the linked spelling gets no rule" || return 1
    assert_eq "$(printf '%s\n' "--add-dir=$real/game" --settings "$file" --name)" "$(_argv | sed -n 1,4p)" \
        "the member is still attached by its physical folder" || return 1
    assert_eq "$(printf '%s\n' \
        "Edit(/$real/game/.cs/**)" "Edit(/$real/game/.cS/**)" "Edit(/$real/game/.Cs/**)" "Edit(/$real/game/.CS/**)")" \
        "$(jq -r '.permissions.deny[]' "$file")" "the physical folder's four rules and no rule on the linked spelling" || return 1
)

# A member whose physical folder's path is not valid UTF-8 is left out,
# named on one line, as jq would write its deny rules for another path
# (each byte that is not UTF-8 turned into U+FFFD). Only a filesystem that
# takes such a name can stage it (APFS refuses one).
test_a_member_whose_path_is_not_utf8_is_left_out() (
    local odd file out
    _on_linux || return 1
    odd="$TEST_TMPDIR/$(printf 'g\377me')"
    if ! mkdir "$odd" 2> /dev/null; then
        SKIP_REASON="this filesystem refuses a name that is not valid UTF-8"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    rmdir "$odd"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    mv "$CS_SESSIONS_ROOT/game" "$odd" || return 1
    ln -s "$odd" "$CS_SESSIONS_ROOT/game"
    file="$CS_SESSIONS_ROOT/studio/.cs/local/group/deny.json"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "studio: member game is not attached: its path is not valid UTF-8. Remove it with /group remove game, or fix it and reopen." \
        "$(printf '%s\n' "$out" | grep -F 'member game is not attached')" "one line names the member left out" || return 1
    assert_eq "$(printf '%s\n' --settings "$file" --name)" "$(_argv | sed -n 1,3p)" "no folder is attached" || return 1
    assert_eq "" "$(jq -r '.permissions.deny[]' "$file")" "no rule names a path the member's is not" || return 1
)

# A sessions root reached through a link whose path is not valid UTF-8
# gets no rule on that spelling, as jq would write it as another path; the
# member keeps its physical folder's rules, and one line says so.
test_a_linked_root_that_is_not_utf8_keeps_the_physical_rules() (
    local real="$TEST_TMPDIR/sessions" link file out
    _on_linux || return 1
    link="$TEST_TMPDIR/$(printf 'r\377oot')"
    if ! ln -s "$real" "$link" 2> /dev/null; then
        SKIP_REASON="this filesystem refuses a name that is not valid UTF-8"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    CS_SESSIONS_ROOT="$link"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    file="$link/studio/.cs/local/group/deny.json"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "studio: the sessions root $link is not valid UTF-8, so its claude is denied its members' .cs folders by their physical paths only. Reach the sessions root by a path that is." \
        "$(printf '%s\n' "$out" | grep -a -F 'is not valid UTF-8, so')" "one line says the linked spelling gets no rule" || return 1
    assert_eq "$(printf '%s\n' "--add-dir=$real/game" --settings "$file" --name)" "$(_argv | sed -n 1,4p)" \
        "the member is still attached by its physical folder" || return 1
    assert_eq "$(printf '%s\n' \
        "Edit(/$real/game/.cs/**)" "Edit(/$real/game/.cS/**)" "Edit(/$real/game/.Cs/**)" "Edit(/$real/game/.CS/**)")" \
        "$(jq -r '.permissions.deny[]' "$file")" "the physical folder's four rules and no rule on the linked spelling" || return 1
)

# A resume that fails starts claude a second time in the same open; the
# member left out is named once, and both starts get the other member.
test_a_member_left_out_is_named_once_when_the_resume_fails() (
    local out rc=0
    _on_linux || return 1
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
)

# On macOS each start of a group writes its launch settings whole in
# $SESSIONS_ROOT/.groups/launch/<group>/settings.json, beside a fresh nonce
# in launch that its claude gets as CS_GROUP_LAUNCH, and claude gets them
# with --settings in deny.json's place. The sandbox denies writes to each
# member checkout's .git and each member's .cs, to the folders cs keeps
# group state in, to the group's protected set and to its whole .cs/local,
# and allows the two cache folders; the deny rules are Edit rules only, and
# the hooks run the fence guard's group modes with the sessions root, the
# group and the nonce (design 3.3, T1).
test_a_mac_group_starts_under_its_launch_settings() (
    local R="$CS_SESSIONS_ROOT" settings launch nonce first out p
    _on_a_mac || return 1
    _studio_with_game || return 1
    settings="$R/.groups/launch/studio/settings.json"
    launch="$R/.groups/launch/studio/launch"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf '%s\n' "--add-dir=$R/game" --settings "$settings" --name)" "$(_argv | sed -n 1,4p)" \
        "the member, then --settings and the launch settings, then --name" || return 1
    assert_not_exists "$R/studio/.cs/local/group/deny.json" "no deny.json is written" || return 1
    nonce=$(cat "$launch")
    [[ "$nonce" =~ ^[0-9a-f]{32}$ ]] || { echo "  FAIL: the nonce is not 32 hex digits: $nonce"; return 1; }
    assert_eq "$nonce" "$(cat "$TEST_TMPDIR/launch-env")" "claude gets the nonce in launch as CS_GROUP_LAUNCH" || return 1
    assert_eq "hooks permissions sandbox" "$(jq -r 'keys | join(" ")' "$settings")" "the file holds the sandbox, the deny rules and the hooks" || return 1
    assert_eq "$(jq -nS --arg R "$R" --arg H "$HOME" --arg C "$TEST_TMPDIR/cache" '
        {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false,
         filesystem: {allowWrite: [$H+"/Library/Caches", $C],
                      denyWrite: [$R+"/game/.git", $R+"/game/.cs", $R+"/.checkouts", $R+"/.groups", $R+"/.spawn",
                                  $R+"/studio/.cs/local/group", $R+"/studio/.cs/local/jobs",
                                  $R+"/studio/.cs/local/pre-open", $R+"/studio/.cs/claude-config",
                                  $R+"/studio/.claude", $R+"/studio/.cs/session.lock", $R+"/studio/.cs/private", $R+"/studio/.cs/local"]}}')" \
        "$(jq -S .sandbox "$settings")" "the sandbox, its denyWrite in order, and no network key" || return 1
    assert_eq "$({
        for p in "$R/game/.git" "$R/game/.cs" "$R/.checkouts" "$R/.groups" "$R/.spawn" \
            "$R/studio/.cs/local/group" "$R/studio/.cs/local/jobs" "$R/studio/.cs/local/pre-open" \
            "$R/studio/.cs/claude-config" "$R/studio/.claude" "$R/studio/.cs/session.lock" "$R/studio/.cs/private" "$R/studio/.cs/local"; do
            printf 'Edit(/%s)\nEdit(/%s/**)\n' "$p" "$p"
        done
        printf 'Edit(/%s/%s/**)\n' "$R/game" .cS "$R/game" .Cs "$R/game" .CS
    } | env LC_ALL=C sort)" "$(jq -r '.permissions.deny[]' "$settings" | env LC_ALL=C sort)" \
        "29 Edit rules, each once: two per denyWrite path and the other letter cases of game's .cs" || return 1
    assert_eq "$(jq -cnS --arg c "'$CS_HOOKS_DIR/fence-guard.sh' group-" --arg a " '$R' 'studio' '$nonce'" '
        def hook($matcher; $mode; $timeout): [{matcher: $matcher, hooks: [{type: "command", timeout: $timeout, command: ($c+$mode+$a)}]}];
        {PreToolUse: hook("Edit|Write|NotebookEdit"; "pre"; 10), PostToolUse: hook("Bash"; "post"; 60),
         PostToolUseFailure: hook("Bash"; "failure"; 60), Stop: hook(""; "stop"; 60)}')" \
        "$(jq -cS .hooks "$settings")" "the four hooks run the guard's group modes with the root, the group and the nonce" || return 1

    first=$nonce
    out=$("$CS_BIN" studio <<< n 2>&1) || { printf '%s\n' "$out"; return 1; }
    nonce=$(cat "$launch")
    [ "$nonce" != "$first" ] || { echo "  FAIL: the next start kept the nonce $first"; return 1; }
    assert_eq "$nonce" "$(cat "$TEST_TMPDIR/launch-env")" "the next start's claude gets the next nonce" || return 1
    assert_eq "'$CS_HOOKS_DIR/fence-guard.sh' group-pre '$R' 'studio' '$nonce'" \
        "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$settings")" "the next start rewrites the hooks with the next nonce" || return 1
)

# The user types /group's add and remove beside a group's claude that runs,
# with its nonce in the environment and no sandbox around the command. Each
# changes the roster and says it counts from the next start: both launch
# files stay byte for byte, and the next start attaches and denies what the
# roster then names (design 3.5, T12).
test_a_roster_change_waits_for_the_groups_next_start() (
    local R="$CS_SESSIONS_ROOT" launch out
    _on_a_mac || return 1
    _studio_with_game || return 1
    create_test_session game2 > /dev/null || return 1
    launch="$R/.groups/launch/studio"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    cp "$launch/settings.json" "$launch/launch" "$TEST_TMPDIR/" || return 1

    out=$(CS_GROUP_LAUNCH=$(cat "$launch/launch") _in_group studio add game2 --consent yes 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "studio: added game2 (consent to be spawned with a job: yes). It is attached at studio's next start." "$out" "add says when it counts" || return 1
    assert_eq "$(printf 'game\ngame2')" "$(cat "$R/studio/.cs/local/group/members")" "the roster names game2 at once" || return 1
    cmp "$TEST_TMPDIR/settings.json" "$launch/settings.json" || return 1
    cmp "$TEST_TMPDIR/launch" "$launch/launch" || return 1

    out=$("$CS_BIN" studio <<< n 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf '%s\n' "--add-dir=$R/game" "--add-dir=$R/game2" --settings "$launch/settings.json")" "$(_argv | sed -n 1,4p)" \
        "the next start attaches game2" || return 1
    assert_eq "[\"$R/game/.cs\",\"$R/game2/.cs\"]" "$(jq -c --arg R "$R/game" '[.sandbox.filesystem.denyWrite[] | select(startswith($R) and endswith("/.cs"))]' "$launch/settings.json")" \
        "and its sandbox closes game2's records" || return 1
    cp "$launch/settings.json" "$launch/launch" "$TEST_TMPDIR/" || return 1

    out=$(CS_GROUP_LAUNCH=$(cat "$launch/launch") _in_group studio rm game2 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "studio: removed game2. A claude of studio that runs keeps its folder until its next start." "$out" "rm says when it counts" || return 1
    cmp "$TEST_TMPDIR/settings.json" "$launch/settings.json" || return 1
    cmp "$TEST_TMPDIR/launch" "$launch/launch" || return 1
    out=$("$CS_BIN" studio <<< n 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf '%s\n' "--add-dir=$R/game" --settings "$launch/settings.json")" "$(_argv | sed -n 1,3p)" \
        "the start after it attaches game alone" || return 1
)

# A group at the top of a checkout whose members are folders in it (Q6(a))
# shares its .git with them, so its launch settings deny that .git once.
test_a_mac_root_group_denies_its_own_git_once() (
    local R="$CS_SESSIONS_ROOT" m out
    _on_a_mac || return 1
    create_test_session_with_git studio > /dev/null || return 1
    for m in art paint; do
        mkdir -p "$R/studio/$m/.cs/local" && printf '# Session\n' > "$R/studio/$m/CLAUDE.md" &&
            ln -s "$R/studio/$m" "$R/$m" || return 1
        _in_group studio add "$m" --consent yes > /dev/null || return 1
    done
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "[\"$R/studio/.git\"]" "$(jq -c '[.sandbox.filesystem.denyWrite[] | select(endswith("/.git"))]' "$R/.groups/launch/studio/settings.json")" \
        "the shared .git is denied once" || return 1
)

# A member folder at or under a .git that git cannot read (here a .git file
# naming no repository) has a checkout cs cannot name, so a macOS start
# refuses rather than leave that .git writable by the group's claude.
test_a_mac_group_start_refuses_a_member_git_cannot_place() (
    local R="$CS_SESSIONS_ROOT" out rc=0
    _on_a_mac || return 1
    create_test_session studio > /dev/null || return 1
    create_test_session game > /dev/null || return 1
    _in_group studio add game --consent no > /dev/null || return 1
    printf 'gitdir: %s\n' "$TEST_TMPDIR/nowhere" > "$R/game/.git" || return 1
    out=$("$CS_BIN" studio < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "the start is refused: $out" || return 1
    assert_eq "Error: studio: git cannot name the checkout of member folder $R/game, though $R/game/.git exists, so cs cannot deny its claude that .git. Run git rev-parse --show-toplevel there to see why, fix it, then reopen." \
        "$(printf '%s\n' "$out" | grep -F 'git cannot name')" "the refusal names the folder and its .git" || return 1
    assert_not_exists "$R/.groups/launch/studio/settings.json" "no launch settings are written" || return 1
)

# Off macOS a group's claude starts with deny.json alone, as before the
# launch settings: Edit rules on each member's .cs, no sandbox key, no
# launch folder and no CS_GROUP_LAUNCH (T3).
test_a_linux_group_starts_with_its_deny_rules_only() (
    local R="$CS_SESSIONS_ROOT" file out
    _on_linux || return 1
    unset CS_GROUP_LAUNCH
    _studio_with_game || return 1
    file="$R/studio/.cs/local/group/deny.json"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf '%s\n' "--add-dir=$R/game" --settings "$file" --name)" "$(_argv | sed -n 1,4p)" \
        "the member, then --settings and deny.json, then --name" || return 1
    assert_eq '{"permissions":{"deny":["Edit(/'"$R"'/game/.cs/**)","Edit(/'"$R"'/game/.cS/**)","Edit(/'"$R"'/game/.Cs/**)","Edit(/'"$R"'/game/.CS/**)"]}}' \
        "$(jq -c . "$file")" "deny.json holds the Edit rules and no sandbox key" || return 1
    assert_not_exists "$R/.groups/launch" "no launch folder" || return 1
    assert_eq "unset" "$(cat "$TEST_TMPDIR/launch-env")" "claude gets no CS_GROUP_LAUNCH" || return 1
)

# A macOS group start first reads each settings tier its claude would load,
# the managed ones, the user's and the two in the group's own .claude, with
# a fenced start's tier reader and the group's folder and the two cache
# folders as the roots, and refuses a tier that would widen the sandbox: a
# project tier whose sandbox.filesystem.allowWrite names a member's .git
# refuses the start with the reader's line, and no launch settings are
# written and no claude starts (M3).
test_a_mac_group_start_refuses_a_tier_that_widens_its_sandbox() (
    local R="$CS_SESSIONS_ROOT" file out rc=0
    _on_a_mac || return 1
    _studio_with_game || return 1
    file="$R/studio/.claude/settings.json"
    mkdir -p "$R/studio/.claude" || return 1
    jq -n --arg git "$R/game/.git" '{sandbox: {filesystem: {allowWrite: [$git]}}}' > "$file" || return 1
    out=$("$CS_BIN" studio < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "the start is refused: $out" || return 1
    assert_eq "Error: studio: sandbox.filesystem.allowWrite in $file" "$(printf '%s\n' "$out" | grep -F 'allowWrite')" \
        "the reader's line names the key and the tier" || return 1
    assert_not_exists "$R/.groups/launch/studio/settings.json" "no launch settings are written" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "no claude starts" || return 1
)

# A user tier shaped as an owner's runs (Q2(b)): its sandbox.enabled false
# is accepted, as the launch settings' true wins, and the commands its
# sandbox.excludedCommands lists, which would run outside the sandbox, are
# denied to the group's claude by a Bash rule each and one for each with
# arguments, named on one line on stderr.
test_a_mac_group_start_denies_its_claude_the_commands_a_tier_excludes() (
    local R="$CS_SESSIONS_ROOT" settings out
    _on_a_mac || return 1
    _studio_with_game || return 1
    settings="$R/.groups/launch/studio/settings.json"
    mkdir -p "$HOME/.claude" || return 1
    printf '%s\n' '{"permissions":{"defaultMode":"auto"},"sandbox":{"enabled":false,"autoAllowBashIfSandboxed":true,"excludedCommands":["docker","container"]},"env":{"EXAMPLE":"1"}}' \
        > "$HOME/.claude/settings.json" || return 1
    out=$("$CS_BIN" studio < /dev/null 2> "$TEST_TMPDIR/err") || { printf '%s\n' "$out"; cat "$TEST_TMPDIR/err"; return 1; }
    assert_eq "$(printf '%s\n' "--add-dir=$R/game" --settings "$settings")" "$(_argv | sed -n 1,3p)" \
        "the group starts under its launch settings" || return 1
    assert_eq "$(printf '%s\n' 'Bash(docker)' 'Bash(docker *)' 'Bash(container)' 'Bash(container *)')" \
        "$(jq -r '.permissions.deny[] | select(startswith("Bash"))' "$settings")" "a Bash rule per excluded command and one for it with arguments" || return 1
    assert_eq "studio: sandbox.excludedCommands in $HOME/.claude/settings.json would run outside the sandbox, so studio's claude is denied them: docker, container" \
        "$(grep -F 'excludedCommands' "$TEST_TMPDIR/err")" "one line on stderr names the tier and the commands" || return 1
    assert_eq "" "$(printf '%s\n' "$out" | grep -F 'excludedCommands')" "and none on stdout" || return 1
)

# An excluded command a Bash rule cannot hold (a parenthesis, a control
# character, an empty name, a value that is no string, a list that is no
# array) refuses the start with the tier reader's line, and so does a
# sandbox.enabled false in any tier but the user's. Each open after the
# first is asked whether to continue the conversation, and n answers it.
test_a_mac_group_start_refuses_a_tier_it_cannot_hold() (
    local R="$CS_SESSIONS_ROOT" value out rc file
    _on_a_mac || return 1
    _studio_with_game || return 1
    mkdir -p "$HOME/.claude" || return 1
    file="$HOME/.claude/settings.json"
    for value in '["docker (x)"]' '["dock\ter"]' '[""]' '[1]' '"docker"'; do
        printf '{"sandbox":{"excludedCommands":%s}}\n' "$value" > "$file" || return 1
        rc=0
        out=$("$CS_BIN" studio <<< n 2>&1) || rc=$?
        assert_eq "1|Error: studio: sandbox.excludedCommands in $file" "$rc|$(printf '%s\n' "$out" | grep -F 'excludedCommands')" \
            "excludedCommands $value refuses the start" || { printf '%s\n' "$out"; return 1; }
    done
    rm -f "$file"
    mkdir -p "$HOME/managed" || return 1
    printf '{"sandbox":{"enabled":false}}\n' > "$HOME/managed/managed-settings.json" || return 1
    rc=0
    out=$("$CS_BIN" studio <<< n 2>&1) || rc=$?
    assert_eq "1|Error: studio: sandbox.enabled in $HOME/managed/managed-settings.json" "$rc|$(printf '%s\n' "$out" | grep -F 'sandbox.enabled')" \
        "a managed tier's sandbox.enabled false refuses the start" || return 1
    assert_not_exists "$R/.groups/launch/studio/settings.json" "no launch settings are written" || return 1
)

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
    assert_eq "$(printf 'game\037no\037attached\037closed\nbackend\037yes\037attached\037closed')" "$(_in_group studio list --porcelain)" "list reads them back" || return 1
    _in_group studio rm backend > /dev/null || return 1
    assert_eq "game" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "rm takes the member off the roster" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups/consent/studio" "and its consent line, the file going with its last line" || return 1
    local out rc=0
    out=$(_in_group studio add game --consent yes 2>&1) || rc=$?
    assert_eq "1" "$rc" "adding a member twice exits 1" || return 1
    assert_eq "Error: cs -group add: game is already a member of studio; to change its consent, remove it with /group remove game and add it again" "$out" "and says how to change the consent" || return 1
}

# Writes a Claude Code session record, templated from the fixture the cs -live
# tests and the TUI's parser read, as <file>.json in $HOME/.claude/sessions,
# where agent_states reads with CS_CLAUDE_DIR unset: the claude named <name>,
# with <status>. Its pid is this suite's own shell, which runs for the whole
# test; its start time is the one ps reports for that pid, or <start> to stand
# in for a pid the kernel has since handed to another process.
_claude_record() {  # file, name, status, [start]
    local start dir="$HOME/.claude/sessions"
    if [ $# -ge 4 ]; then
        start="$4"
    else
        start=$(TZ=UTC ps -o lstart= -p "$$" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    fi
    mkdir -p "$dir"
    sed -e 's|"pid":70260|"pid":'"$$"'|' \
        -e 's|/tmp/cc-socks/70260\.sock|/tmp/cc-socks/'"$$"'.sock|' \
        -e 's|"name":"demo"|"name":"'"$2"'"|' \
        -e 's|"status":"busy"|"status":"'"$3"'"|' \
        -e 's|"procStart":"Sat Aug  8 07:11:34 2026"|"procStart":"'"$start"'"|' \
        "$SCRIPT_DIR/fixtures/claude-session-record.json" > "$dir/$1.json"
}

# list --porcelain gives each member's live state as a fourth field. A Claude
# Code session record for the member's claude, whose pid runs with the start
# time the record holds, decides first, over a live session lock: busy,
# waiting and idle as the record says, any other status running. Without
# such a record, a live session lock reads running; with neither, closed.
# The machine-wide ps scan (ps-lines) shows no claude. The suite's own shell
# stands in for each claude, so every record and lock names a pid that runs.
test_group_list_gives_each_members_live_state() {
    require_tool jq || return $?
    local m out rc=0
    create_test_session studio > /dev/null
    for m in game art sound docs music level story; do
        create_test_session "$m" > /dev/null
        _in_group studio add "$m" --consent no > /dev/null || return 1
    done
    for m in game art sound music; do
        printf '%s\n' "$$" > "$CS_SESSIONS_ROOT/$m/.cs/session.lock"
    done
    _claude_record game game waiting
    _claude_record art art busy
    _claude_record sound sound idle
    _claude_record docs docs compacting
    _claude_record level level busy "Mon Jan  1 00:00:00 2001"
    out=$(_in_group studio list --porcelain 2>&1) || rc=$?
    assert_eq "0" "$rc" "list exits 0: $out" || return 1
    assert_eq "$(printf 'game\037no\037attached\037waiting\n'
        printf 'art\037no\037attached\037busy\n'
        printf 'sound\037no\037attached\037idle\n'
        printf 'docs\037no\037attached\037running\n'
        printf 'music\037no\037attached\037running\n'
        printf 'level\037no\037attached\037closed\n'
        printf 'story\037no\037attached\037closed\n')" \
        "$out" "each member's state: a record's status, a live lock, or closed" || return 1
}

# A member's record is found by the name its claude is given (cs_claude_name),
# a '+' for the '@' of a feature, so a record named game+task gives the state
# of game@task. cs -group add refuses a feature, so the roster is written here
# by hand, as only an edit of the file could make it.
test_group_list_finds_a_members_record_under_its_claude_name() {
    require_tool jq || return $?
    local out rc=0
    create_test_session studio > /dev/null
    mkdir -p "$CS_SESSIONS_ROOT/studio/.cs/local/group"
    printf 'game@task\n' > "$CS_SESSIONS_ROOT/studio/.cs/local/group/members"
    _claude_record game-task game+task busy
    out=$(_in_group studio list --porcelain 2>&1) || rc=$?
    assert_eq "0" "$rc" "list exits 0: $out" || return 1
    assert_eq "$(printf 'game@task\037no\037not attached: its name is not a base session name\037busy')" \
        "$out" "the record named game+task gives game@task's state" || return 1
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

# A group studio with the member game, a repository with one commit.
_studio_with_game() {
    create_test_session studio > /dev/null
    create_test_session_with_git game > /dev/null
    _in_group studio add game --consent no > /dev/null
}

# job-new writes the job record of architecture 4.3 byte for byte and prints
# its id; the job's state is new until something takes it. A write job with
# no --write takes the member's whole checkout.
test_job_new_writes_the_record_and_jobs_lists_it() {
    local id id2 before after created jobdir
    _studio_with_game || return 1
    printf '# Brief\n\nPaint the night sky.\n' > "$TEST_TMPDIR/brief.md"
    before=$(date +%s)
    id=$(_in_group studio job-new --member game --mode write --write art/ --write docs/gaps.md --brief "$TEST_TMPDIR/brief.md") || return 1
    after=$(date +%s)
    case "$id" in
        [0-9]*-[0-9]*-[0-9]*) ;;
        *) echo "  FAIL: job-new printed no id of the shape <epoch>-<pid>-<random>: $id"; return 1 ;;
    esac
    jobdir="$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id"
    created=$(sed -n 's/^created: //p' "$jobdir/job")
    [ "$created" -ge "$before" ] && [ "$created" -le "$after" ] \
        || { echo "  FAIL: created is $created, not between $before and $after"; return 1; }
    assert_eq "$(printf 'member: game\nmode: write\nself: no\nwrite: art/\nwrite: docs/gaps.md\ncreated: %s' "$created")" \
        "$(cat "$jobdir/job")" "the job record" || return 1
    cmp -s "$TEST_TMPDIR/brief.md" "$jobdir/brief.md" || { echo "  FAIL: brief.md is not the brief, byte for byte"; return 1; }
    assert_not_exists "$jobdir/sent" "nothing sent yet" || return 1
    id2=$(_in_group studio job-new --member game --mode write --brief "$TEST_TMPDIR/brief.md") || return 1
    assert_eq "write: ." "$(grep '^write: ' "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id2/job")" "the default write set is the whole checkout" || return 1
    assert_eq "$(printf '%s\037game\037new\037-\037-\n%s\037game\037new\037-\037-' "$id" "$id2" | env LC_ALL=C sort)" \
        "$(_in_group studio jobs --porcelain | env LC_ALL=C sort)" "jobs lists both as new" || return 1
}

# job-new refuses, by name and writing no job: a member not on the roster,
# a write set that leaves the checkout, holds a . or an empty component (git
# lists no path so spelled, so the helper could match nothing), or names
# .cs in any case at any depth, a read job given a write set, and a write
# job for a member that is no repository.
test_job_new_refuses_a_job_it_cannot_record() {
    local out rc args expected member mode write
    _studio_with_game || return 1
    create_test_session notes > /dev/null
    ! git -C "$CS_SESSIONS_ROOT/notes" rev-parse --show-toplevel > /dev/null 2>&1 \
        || { echo "  notes is inside a repository"; return 1; }
    _in_group studio add notes --consent no > /dev/null || return 1
    create_test_session other > /dev/null
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    for args in "other|write|art/" "game|write|../x" "game|write|/abs" "game|write|.CS/x" "game|write|./art/" "game|write|./" "game|write|art/./x" "game|write|art//x" "game|write|art/.cs/x" "game|read|art/" "notes|write|"; do
        case "$args" in
            other*) expected="Error: cs -group job-new: other is not a member of studio" ;;
            *'|../x') expected="Error: cs -group job-new: ../x leaves the member's checkout; a write-set path is relative, with no .. component" ;;
            *'|/abs') expected="Error: cs -group job-new: /abs leaves the member's checkout; a write-set path is relative, with no .. component" ;;
            *'|.CS/x') expected="Error: cs -group job-new: .CS/x lies under .cs, the session's own records, which a job never commits" ;;
            *'|./art/' | *'|./' | *'|art/./x' | *'|art//x')
                expected="Error: cs -group job-new: ${args##*|} has a . or an empty component; write a write-set path from the checkout's top without one (the whole checkout is .)" ;;
            *'|art/.cs/x') expected="Error: cs -group job-new: art/.cs/x lies under .cs, the session's own records, which a job never commits" ;;
            *'|read|'*) expected="Error: cs -group job-new: a read job has no write set; drop --write" ;;
            notes*) expected="Error: cs -group job-new: notes is not in a git checkout; a write job needs one" ;;
        esac
        IFS='|' read -r member mode write <<< "$args"
        rc=0
        if [ -n "$write" ]; then
            out=$(_in_group studio job-new --member "$member" --mode "$mode" --write "$write" --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
        else
            out=$(_in_group studio job-new --member "$member" --mode "$mode" --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
        fi
        assert_eq "1" "$rc" "job-new $args exits 1" || return 1
        assert_eq "$expected" "$out" "job-new $args says why" || return 1
    done
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs" "no job written" || return 1
}

# The key cs gives a checkout: its toplevel's device and inode.
_checkout_key() {  # physical toplevel
    local k
    k=$(stat -c '%d-%i' "$1" 2>/dev/null) || k=""
    case "$k" in
        '' | *[!0-9-]*) k=$(stat -f '%d-%i' "$1") ;;
    esac
    printf '%s' "$k"
}

# The claim folder of the checkout whose physical toplevel is <folder>.
_claim_dir() {  # folder
    printf '%s/.checkouts/%s' "$CS_SESSIONS_ROOT" "$(_checkout_key "$1")"
}

# Starts a process that holds <lock file> by flock, the lock _cs_lock
# takes, for up to 30 s, and waits until it does; its pid goes in HOLDER.
_hold_lock() {  # lock file
    local i=0
    rm -f "$TEST_TMPDIR/held"
    perl -e 'use Fcntl qw(:flock); open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX) or die; open(my $h, ">", $ARGV[1]) or die; close $h; sleep 30' \
        "$1" "$TEST_TMPDIR/held" &
    HOLDER=$!
    until [ -e "$TEST_TMPDIR/held" ]; do
        i=$((i + 1))
        if [ "$i" -gt 100 ]; then
            kill "$HOLDER" 2> /dev/null
            echo "  FAIL: the holder never took $1"
            return 1
        fi
        sleep 0.1
    done
}

# job-new holds the group's roster lock from its membership check to the
# job record, as cs -group rm holds it from its open-job check to the
# roster, so neither can slip between the other's check and write: while
# another cs -group holds the lock, job-new waits, then refuses, and makes
# no job.
test_job_new_waits_for_the_roster_lock_and_refuses_without_it() {
    local lock out rc=0
    _studio_with_game || return 1
    lock="$CS_SESSIONS_ROOT/studio/.cs/local/group/roster.lock"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    _hold_lock "$lock" || return 1
    out=$(_in_group studio job-new --member game --mode read --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    kill "$HOLDER" 2> /dev/null
    wait "$HOLDER" 2> /dev/null
    assert_eq "1" "$rc" "job-new exits 1: $out" || return 1
    assert_eq "Error: cs -group job-new: another cs -group holds $lock; try again" "$out" "the refusal names the lock" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/studio/.cs/local/jobs" 2> /dev/null)" "no job is made" || return 1
}

# A roster lock cs -group add, job-new or rm cannot take for a reason
# other than another cs holding it is named as such, after the line that
# says why: with the roster lock no regular file, each refuses, and nothing
# changes.
test_group_verbs_name_a_roster_lock_they_cannot_take() {
    local lock out rc=0
    _studio_with_game || return 1
    lock="$CS_SESSIONS_ROOT/studio/.cs/local/group/roster.lock"
    rm -f "$lock" && mkdir "$lock" || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    out=$(_in_group studio job-new --member game --mode read --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq "1" "$rc" "job-new exits 1: $out" || return 1
    assert_eq "cs: cannot lock $lock: not a regular file
Error: cs -group job-new: cs cannot take $lock; no job made" "$out" "job-new names the lock it cannot take" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/studio/.cs/local/jobs" 2> /dev/null)" "no job is made" || return 1
    rc=0
    out=$(_in_group studio rm game 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -group rm exits 1: $out" || return 1
    assert_eq "cs: cannot lock $lock: not a regular file
Error: cs -group rm: cs cannot take $lock; game stays a member of studio" "$out" "cs -group rm names the lock it cannot take" || return 1
    assert_eq "game" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "game stays on the roster" || return 1
    create_test_session_with_git art > /dev/null
    rc=0
    out=$(_in_group studio add art --consent no 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -group add exits 1: $out" || return 1
    assert_eq "cs: cannot lock $lock: not a regular file
Error: cs -group add: cs cannot take $lock; art is not added to studio" "$out" "cs -group add names the lock it cannot take" || return 1
    assert_eq "game" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "art is not on the roster" || return 1
}

# A claims' mutex a claim cannot be placed under for a reason other than
# another cs holding it is named as such: with .checkouts/.mutex.lock no
# regular file, job-new --self refuses and makes no job.
test_claim_publish_names_a_claims_lock_it_cannot_take() {
    local lock out rc=0
    _studio_with_game || return 1
    lock="$CS_SESSIONS_ROOT/.checkouts/.mutex.lock"
    mkdir -p "$lock" || return 1
    out=$(_self_job_on_game 2>&1) || rc=$?
    assert_eq "1" "$rc" "job-new exits 1: $out" || return 1
    assert_eq "cs: cannot lock $lock: not a regular file
Error: cs cannot take $lock; it publishes no claim
Error: cs -group job-new: no job made" "$out" "the refusal names the lock" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/studio/.cs/local/jobs" 2> /dev/null)" "no job is made" || return 1
}

# A coordinator edit job (--self) publishes and takes the claim on the
# member's checkout and writes the snapshot at once; a second group's edit
# job on that checkout is refused naming the first, while one on another
# member's checkout goes ahead beside it (design test 3, second half).
test_job_new_self_holds_the_checkout_for_one_job() {
    local game backend id id2 id3 claim out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    backend=$(create_test_session_with_git backend)
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    _in_group band add backend --consent no > /dev/null || return 1
    printf 'local edit\n' > "$game/notes.txt"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md") || return 1
    claim=$(_claim_dir "$game")
    assert_eq "$(printf 'group: studio\njob: %s\nmember: game\npath: %s' "$id" "$game")" "$(cat "$claim/claim")" "the claim" || return 1
    assert_eq "route: self" "$(sed -n 1p "$claim/taken")" "taken by the self route" || return 1
    assert_eq "session: studio" "$(sed -n 2p "$claim/taken")" "taken by the group's own session" || return 1
    assert_eq "$(git -C "$game" rev-parse HEAD)" "$(cat "$claim/head")" "head is the commit HEAD names" || return 1
    assert_eq "$(git -C "$game" symbolic-ref HEAD)" "$(cat "$claim/branch")" "branch is the ref HEAD names" || return 1
    assert_eq "?? notes.txt" "$(tr '\0' '\n' < "$claim/snapshot")" "the snapshot holds the checkout's status" || return 1
    assert_eq "$(printf '%s\037game\037taken\037self\037-' "$id")" "$(_in_group studio jobs --porcelain)" "jobs shows the job taken by the self route" || return 1

    out=$(_in_group band job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq "1" "$rc" "a second group's edit job on game exits 1" || return 1
    assert_eq "Error: cs -group job-new: game's checkout is held by job studio/$id; a coordinator edit job waits until that job is closed" \
        "$out" "the refusal names the first job" || return 1
    id3=$(_in_group band job-new --member backend --mode write --self --brief "$TEST_TMPDIR/brief.md") || return 1
    assert_eq "$(printf 'group: band\njob: %s\nmember: backend\npath: %s' "$id3" "$backend")" "$(cat "$(_claim_dir "$backend")/claim")" "a job on another checkout goes ahead" || return 1
    assert_eq "$id3" "$(ls "$CS_SESSIONS_ROOT/band/.cs/local/jobs")" "the refused job left no record" || return 1
    assert_eq "$(printf 'group: studio\njob: %s\nmember: game\npath: %s' "$id" "$game")" "$(cat "$claim/claim")" "the first claim stands" || return 1
}

# An edit job needs the member's own session closed: with its lock naming a
# live process, job-new --self exits 1 naming the session and leaves no
# claim folder and no job.
test_job_new_self_refuses_while_the_members_session_runs() {
    local out rc=0
    _studio_with_game || return 1
    printf '%s\n' "$$" > "$CS_SESSIONS_ROOT/game/.cs/session.lock"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    out=$(_in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq "1" "$rc" "job-new --self exits 1" || return 1
    assert_eq "Error: cs -group job-new: session game runs in game's checkout; a coordinator edit job needs it closed first, or game's control (type: !cs -group control game yes)" "$out" "the refusal names the session" || return 1
    assert_not_exists "$(_claim_dir "$CS_SESSIONS_ROOT/game")" "no claim folder" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs" "no job" || return 1
}

# cs -commit-paths --job run in the member's checkout as the job's taker,
# the paths on stdin.
_commit_for_job() {  # session, job, message, path...
    local session="$1" job="$2" msg="$3"
    shift 3
    (cd "$CS_SESSIONS_ROOT/game" && printf '%s\0' "$@" \
        | CLAUDE_SESSION_NAME="$session" "$CS_BIN" -commit-paths -m "$msg" --job "$job")
}

# With --job, the helper takes the branch, the head, the snapshot and the
# write set from the job and its claim: with the whole checkout as the write
# set it commits a named path while .cs/README.md is modified and
# .cs/brief.md is new, records each commit in the claim, and takes a second
# commit atop the first (design test 8, first half).
test_commit_paths_with_a_job_commits_and_records_each_commit() {
    local game id claim sha1 sha2 out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md") || return 1
    claim=$(_claim_dir "$game")
    printf 'worker notes\n' >> "$game/.cs/README.md"
    printf 'the brief\n' > "$game/.cs/brief.md"
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha1=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    assert_eq "$(git -C "$game" rev-parse HEAD)" "$sha1" "the helper prints the commit it made" || return 1
    assert_eq "art/a.txt" "$(git -C "$game" diff-tree -r --no-commit-id --name-only "$sha1")" "the commit holds the named path alone" || return 1
    assert_eq "$(printf ' M .cs/README.md\n?? .cs/brief.md')" "$(git -C "$game" status --porcelain=v1 -uall)" "the session's records stay as they were" || return 1
    printf 'moon\n' > "$game/art/b.txt"
    sha2=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt) || return 1
    assert_eq "$sha1" "$(git -C "$game" rev-parse "$sha2^")" "the second commit sits atop the first" || return 1
    assert_eq "$(printf '%s\n%s' "$sha1" "$sha2")" "$(cat "$claim/commits")" "the claim records both commits" || return 1

    printf 'stars\n' > "$game/art/c.txt"
    out=$(_commit_for_job game "studio/$id" "Stars" art/c.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "a session that did not take the job exits 1" || return 1
    assert_eq "Error: job studio/$id was taken by session studio, not game; nothing committed" "$out" "the refusal names the taker" || return 1
    rc=0
    out=$(_commit_for_job studio "studio/0000000000-1-1" "Stars" art/c.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "a job the claim does not name exits 1" || return 1
    assert_eq "Error: the claim on $game is not job studio/0000000000-1-1's; nothing committed" "$out" "the refusal names the job" || return 1
    assert_eq "$sha2" "$(git -C "$game" rev-parse HEAD)" "nothing more was committed" || return 1
}

# A coordinator edit job on game's whole checkout; prints its id.
_self_job_on_game() {
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    _in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md"
}

# A worker that follows the session protocol writes .cs/README.md, and the
# launch wrote .cs/brief.md: neither blocks the close, which gives done with
# the job's commit, writes outcome, and only then releases the claim (design
# test 8, second half).
test_job_close_gives_done_and_releases_the_claim() {
    local game id sha
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    printf 'worker notes\n' >> "$game/.cs/README.md"
    printf 'the brief\n' > "$game/.cs/brief.md"
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome.dirty" "nothing left dirty" || return 1
    assert_not_exists "$(_claim_dir "$game")" "the claim folder is gone" || return 1
    assert_eq "$(printf '%s\037game\037closed\037self\037done' "$id")" "$(_in_group studio jobs --porcelain)" "jobs shows the job closed as done" || return 1
}

# A path in the write set that changed after the snapshot and is neither
# committed nor left refuses done and is listed; the job stays open and
# holds its claim. Closed as failed, the path is kept in outcome.dirty.
test_job_close_refuses_done_over_an_unnamed_dirty_path() {
    local game id sha out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    printf 'stray\n' > "$game/art/stray.txt"
    out=$(_in_group studio job-close "$id" --as "done" 2>&1) || rc=$?
    assert_eq "1" "$rc" "the close as done exits 1" || return 1
    assert_eq "$(printf 'cs -group job-close: these paths in job studio/%s'"'"'s write set changed after it started and are neither committed nor left:\n  art/stray.txt\nError: job studio/%s cannot close as done; commit those paths, or close it as failed or abandoned' "$id" "$id")" \
        "$out" "the refusal lists the path" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome" "no outcome" || return 1
    assert_file_exists "$(_claim_dir "$game")/claim" "the claim stays" || return 1
    _in_group studio job-close "$id" --as failed > /dev/null || return 1
    assert_eq "$(printf 'outcome: failed\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome" || return 1
    assert_eq "art/stray.txt" "$(tr '\0' '\n' < "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome.dirty")" "outcome.dirty keeps the path" || return 1
    assert_not_exists "$(_claim_dir "$game")" "the claim folder is gone" || return 1
}

# A hook that rewrote a named file after it was staged leaves it differing
# from the commit (helper exit 4): the helper writes it to the claim's
# differs, and the close gives done-unverified with the reason.
test_job_close_gives_done_unverified_when_a_hook_left_a_path_differing() {
    local game id sha rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    printf '#!/bin/sh\nprintf "formatted\\n" >> art/a.txt\n' > "$game/.git/hooks/pre-commit"
    chmod +x "$game/.git/hooks/pre-commit"
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>/dev/null) || rc=$?
    assert_eq "4" "$rc" "the helper exits 4" || return 1
    assert_eq "art/a.txt" "$(tr '\0' '\n' < "$(_claim_dir "$game")/differs")" "differs names the path" || return 1
    assert_eq "$sha" "$(cat "$(_claim_dir "$game")/commits")" "the standing commit is recorded" || return 1
    assert_eq "$sha" "$(cat "$(_claim_dir "$game")/head")" "head moves to the standing commit" || return 1
    rm -f "$game/.git/hooks/pre-commit"
    git -C "$game" checkout -q -- art/a.txt
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: cs -commit-paths named 1 path a hook left differing from the job'"'"'s commits\ncommit: %s' "$sha")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome says why it is unverified" || return 1
}

# outcome is written before the claim is released: a close that cannot write
# outcome leaves the claim; a close that wrote outcome and cannot release
# leaves both, and the next close finishes the release.
test_job_close_writes_the_outcome_before_it_releases_the_claim() {
    local game id jobdir claim out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    jobdir="$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id"
    claim=$(_claim_dir "$game")
    _deny_writes "$jobdir" || return 77
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
    _allow_writes "$jobdir"
    assert_eq "1" "$rc" "a close that cannot write outcome exits 1: $out" || return 1
    assert_not_exists "$jobdir/outcome" "no outcome" || return 1
    assert_file_exists "$claim/claim" "the claim stays" || return 1
    _deny_writes "$claim" || return 77
    rc=0
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
    _allow_writes "$claim"
    assert_eq "1" "$rc" "a close that cannot release exits 1: $out" || return 1
    assert_eq "outcome: abandoned" "$(cat "$jobdir/outcome")" "the outcome is written" || return 1
    assert_file_exists "$claim/claim" "the claim stays" || return 1
    assert_eq "Error: job studio/$id is closed as abandoned, but its claim on game's checkout stays; run cs -group job-close $id again to release it" \
        "$(printf '%s\n' "$out" | tail -n 1)" "the close says how to finish" || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    assert_not_exists "$claim" "the next close releases the claim" || return 1
    assert_eq "outcome: abandoned" "$(cat "$jobdir/outcome")" "the outcome stays as written" || return 1
}

# /group remove refuses a member while the group has a job for it with no
# outcome, naming the job; once the job is closed the member goes.
test_group_rm_refuses_a_member_with_an_open_job() {
    local id out rc=0
    _studio_with_game || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --brief "$TEST_TMPDIR/brief.md") || return 1
    out=$(_in_group studio rm game 2>&1) || rc=$?
    assert_eq "1" "$rc" "rm exits 1" || return 1
    assert_eq "Error: cs -group rm: job studio/$id for game is open; close it with /job close $id first" "$out" "the refusal names the job" || return 1
    assert_eq "game" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "game stays on the roster" || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    _in_group studio rm game > /dev/null || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/group/members" "game is off the roster" || return 1
}

# A coordinator read job holds the checkout like an edit job; any path that
# changed after it started refuses done and is listed, and once the checkout
# is back as it was the close gives done with no commit.
test_job_close_of_a_read_job_refuses_done_over_a_changed_path() {
    local game id out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    assert_file_exists "$(_claim_dir "$game")/snapshot" "the read job holds a snapshot" || return 1
    printf 'scratch\n' > "$game/scratch.txt"
    out=$(_in_group studio job-close "$id" --as "done" 2>&1) || rc=$?
    assert_eq "1" "$rc" "the close as done exits 1" || return 1
    assert_eq "$(printf 'cs -group job-close: these paths changed after read job studio/%s started:\n  scratch.txt\nError: job studio/%s cannot close as done, as a read job changes nothing; undo those changes, or close it as failed or abandoned' "$id" "$id")" \
        "$out" "the refusal lists the path" || return 1
    rm "$game/scratch.txt"
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "outcome: done" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome" || return 1
    assert_not_exists "$(_claim_dir "$game")" "the claim folder is gone" || return 1
}

# A claim that holds shared (a second session was let into the checkout)
# refuses the helper unless --accept-shared; the commit made with it stands,
# and the close gives done-unverified, naming the session in a reason line
# and a shared line.
test_a_shared_checkout_needs_accept_shared_and_closes_done_unverified() {
    local game id claim sha out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    printf 'helper 1796000000\n' > "$claim/shared"
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    out=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "the helper without --accept-shared exits 1" || return 1
    assert_eq "Error: another session was let into the checkout while job studio/$id holds it ($claim/shared); nothing committed. Pass --accept-shared only on the user's word: the job then closes as done-unverified" \
        "$out" "the refusal says why" || return 1
    sha=$(cd "$game" && printf 'art/a.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Paint the sky" --job "studio/$id" --accept-shared) || return 1
    assert_eq "$sha" "$(git -C "$game" rev-parse HEAD)" "--accept-shared commits" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: the checkout was shared with session helper at 1796000000\ncommit: %s\nshared: helper 1796000000' "$sha")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome names the session" || return 1
}

# A coordinator edit job beside the member's own running session, once the
# member gave the group control and no other session runs in its checkout
# (S3-7): job-new prints the id alone and the notice on stderr, the claim is
# marked shared with the member, the helper refuses a commit until
# --accept-shared, and the close is done-unverified, naming the member. With
# control given, a second session in the checkout still refuses the job,
# named, and leaves no claim.
test_job_new_self_shares_the_checkout_with_the_members_own_session() {
    local game id claim at head sha out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '%s\n' "$$" > "$game/.cs/session.lock"
    _in_group studio control game yes > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2> "$TEST_TMPDIR/notice") || return 1
    [[ "$id" =~ ^[0-9]+-[0-9]+-[0-9]+$ ]] || { echo "  FAIL: job-new printed '$id', not a job id"; return 1; }
    assert_eq "job $id shares game's checkout with game's open session: commits need --accept-shared and the job closes as done-unverified. Tell game which paths the job writes: cs -msg game -k text \"...\"" \
        "$(cat "$TEST_TMPDIR/notice")" "the notice" || return 1
    claim=$(_claim_dir "$game")
    assert_eq "route: self" "$(sed -n 1p "$claim/taken")" "taken by the self route" || return 1
    assert_eq game "$(cut -d' ' -f1 "$claim/shared")" "the claim is shared with game" || return 1
    at=$(cut -d' ' -f2 "$claim/shared")
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    head=$(git -C "$game" rev-parse HEAD)
    out=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq 1 "$rc" "a commit without --accept-shared exits 1" || return 1
    assert_eq "Error: another session was let into the checkout while job studio/$id holds it ($claim/shared); nothing committed. Pass --accept-shared only on the user's word: the job then closes as done-unverified" \
        "$out" "the refusal says why" || return 1
    assert_eq "$head" "$(git -C "$game" rev-parse HEAD)" "nothing committed" || return 1
    sha=$(cd "$game" && printf 'art/a.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Paint the sky" --job "studio/$id" --accept-shared) || return 1
    assert_eq "$sha" "$(git -C "$game" rev-parse HEAD)" "--accept-shared commits" || return 1
    assert_eq art/a.txt "$(git -C "$game" diff-tree -r --no-commit-id --name-only "$sha")" "the commit holds art/a.txt alone" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: the checkout was shared with session game at %s\ncommit: %s\nshared: game %s' "$at" "$sha" "$at")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome names game" || return 1

    # paint, a session whose folder lies inside game's checkout, runs there too.
    create_test_session paint > /dev/null
    mv "$CS_SESSIONS_ROOT/paint" "$game/paint" && ln -s "$game/paint" "$CS_SESSIONS_ROOT/paint" || return 1
    printf '%s\n' "$$" > "$game/paint/.cs/session.lock"
    rc=0
    out=$(_in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq 1 "$rc" "a self job beside paint exits 1" || return 1
    assert_eq "Error: cs -group job-new: session paint runs in game's checkout; a coordinator edit job needs it closed first" "$out" "the refusal names paint" || return 1
    assert_not_exists "$(_claim_dir "$game")" "no claim folder" || return 1
    assert_eq "$id" "$(ls "$CS_SESSIONS_ROOT/studio/.cs/local/jobs")" "no job" || return 1
}

# A job's commit that HEAD no longer reaches (the branch was reset past it)
# closes the job as done-unverified, naming the commit; so does a recorded
# commit that changes a path outside the write set, a merge and a root commit
# included, whose changes git lists only when asked for them. The helper never
# records such a commit (its first proof undoes one), so the test writes its
# sha into the claim's commits as a commit made outside cs would stand there.
test_job_close_gives_done_unverified_for_a_commit_off_head_or_outside_the_write_set() {
    local game id sha sha2 merge root
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    git -C "$game" reset -q --hard HEAD^ || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: commit %s is not reachable from HEAD\ncommit: %s' "$sha" "$sha")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome names the commit HEAD does not reach" || return 1

    id=$(_in_group studio job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    mkdir -p "$game/art" "$game/docs"
    printf 'moon\n' > "$game/art/b.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt) || return 1
    printf 'gap\n' > "$game/docs/gaps.md"
    git -C "$game" add docs/gaps.md || return 1
    git -C "$game" -c user.name=tester -c user.email=tester@example.com commit -q -m "Note a gap" || return 1
    sha2=$(git -C "$game" rev-parse HEAD)
    printf '%s\n' "$sha2" >> "$(_claim_dir "$game")/commits"
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: commit %s changes paths outside the write set\ncommit: %s\ncommit: %s' "$sha2" "$sha" "$sha2")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome names the commit that leaves the write set" || return 1

    id=$(_in_group studio job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    printf 'comet\n' > "$game/art/c.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint a comet" art/c.txt) || return 1
    git -C "$game" checkout -q -b side || return 1
    printf 'side\n' > "$game/docs/side.md"
    git -C "$game" add docs/side.md || return 1
    git -C "$game" -c user.name=tester -c user.email=tester@example.com commit -q -m "Note a side" || return 1
    git -C "$game" checkout -q - || return 1
    git -C "$game" -c user.name=tester -c user.email=tester@example.com merge -q --no-ff -m "Merge the side" side || return 1
    merge=$(git -C "$game" rev-parse HEAD)
    root=$(git -C "$game" rev-list --max-parents=0 HEAD)
    printf '%s\n%s\n' "$merge" "$root" >> "$(_claim_dir "$game")/commits"
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: commit %s changes paths outside the write set\nreason: commit %s changes paths outside the write set\ncommit: %s\ncommit: %s\ncommit: %s' "$merge" "$root" "$sha" "$merge" "$root")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome names the merge and the root commit that leave the write set" || return 1
}

# The helper commits nothing for a read job, and nothing while HEAD names
# another branch than the one the job started on.
test_commit_paths_with_a_job_refuses_a_read_job_and_another_branch() {
    local game id branch out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    out=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "the helper for a read job exits 1" || return 1
    assert_eq "Error: job studio/$id is a read job; it commits nothing" "$out" "the refusal says why" || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    rm -rf "$game/art"

    branch=$(git -C "$game" symbolic-ref HEAD)
    id=$(_self_job_on_game) || return 1
    git -C "$game" checkout -q -b other || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    rc=0
    out=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "the helper on another branch exits 1" || return 1
    assert_eq "Error: HEAD names refs/heads/other, not $branch, where job studio/$id started; nothing committed" "$out" "the refusal names both branches" || return 1
    assert_eq "" "$(git -C "$game" log --oneline "$branch"..other)" "nothing was committed" || return 1
}

# A job whose member folder is gone still closes: one never taken has no
# claim, and one whose claim names a checkout that is gone closes as failed
# or abandoned, releasing that claim, though not as done, which nothing can
# show; then the member leaves the roster.
test_a_job_whose_member_folder_is_gone_closes() {
    local game id0 id1 claim out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id0=$(_in_group studio job-new --member game --mode write --brief "$TEST_TMPDIR/brief.md") || return 1
    id1=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    rm -rf "$game"
    _in_group studio job-close "$id0" --as abandoned > /dev/null || return 1
    assert_eq "outcome: abandoned" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id0/outcome")" "the job never taken closes" || return 1
    out=$(_in_group studio job-close "$id1" --as "done" 2>&1) || rc=$?
    assert_eq "1" "$rc" "the close as done exits 1" || return 1
    assert_eq "Error: job studio/$id1 cannot close as done: the checkout its claim names, $game, is gone; close it as failed or abandoned" "$out" "the refusal says why" || return 1
    assert_file_exists "$claim/claim" "the claim stays" || return 1
    _in_group studio job-close "$id1" --as abandoned > /dev/null || return 1
    assert_eq "outcome: abandoned" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id1/outcome")" "the taken job closes as abandoned" || return 1
    assert_not_exists "$claim" "its claim is released" || return 1
    _in_group studio rm game > /dev/null || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/group/members" "game leaves the roster" || return 1
}

# A member folder deleted and made again at the same path is another
# checkout: the close of the job that held the first one releases that
# claim, and a new job on the folder made again goes ahead.
test_a_job_close_releases_its_claim_after_the_member_folder_is_made_again() {
    local game id claim id2
    _studio_with_game || return 1
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    rm -rf "$game"
    create_test_session_with_git game > /dev/null
    if [ "$(_claim_dir "$game")" = "$claim" ]; then
        SKIP_REASON="the folder made again got the first one's device and inode"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    assert_not_exists "$claim" "the first checkout's claim is released" || return 1
    id2=$(_in_group band job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md") || return 1
    assert_eq "$(printf 'group: band\njob: %s\nmember: game\npath: %s' "$id2" "$game")" "$(cat "$(_claim_dir "$game")/claim")" "a new job holds the folder made again" || return 1
}

# A repository with one commit at <folder>, its identity in its own config.
_repo_with_a_commit() {  # folder
    mkdir -p "$1"
    git -C "$1" init -q || return 1
    git -C "$1" config user.name tester
    git -C "$1" config user.email tester@example.com
    git -C "$1" commit -q --allow-empty -m init
}

# With the sessions root inside a repository (ruling D), the claim's own
# files under the root's .checkouts are never a changed path: a read job on
# a plain session there closes as done.
test_a_read_job_closes_as_done_with_the_sessions_root_inside_a_repository() {
    local host="$TEST_TMPDIR/host" id
    _repo_with_a_commit "$host" || return 1
    export CS_SESSIONS_ROOT="$host/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    assert_eq "" "$(tr '\0' '\n' < "$(_claim_dir "$CS_SESSIONS_ROOT/game")/snapshot" | grep -F .checkouts)" "the snapshot holds no claim file" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "outcome: done" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the read job closes as done" || return 1
}

# With the sessions root inside the member's own checkout, a job on the
# whole checkout commits through the helper and closes as done: the
# claim's files are neither drift nor dirty.
test_a_whole_checkout_job_commits_with_the_sessions_root_inside_the_members_checkout() {
    local host="$TEST_TMPDIR/host" id sha
    _repo_with_a_commit "$host" || return 1
    export CS_SESSIONS_ROOT="$host/sessions"
    mkdir -p "$CS_SESSIONS_ROOT" "$host/.cs/local"
    printf '# Session\n' > "$host/CLAUDE.md"
    ln -s "$host" "$CS_SESSIONS_ROOT/game"
    create_test_session studio > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    id=$(_self_job_on_game) || return 1
    assert_eq "write: ." "$(grep '^write: ' "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/job")" "the write set is the whole checkout" || return 1
    mkdir -p "$host/art"
    printf 'sky\n' > "$host/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the job closes as done" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome.dirty" "nothing left dirty" || return 1
}

# cs -group add compares sessions by the folders they are, never by how the
# name is spelled: a link to the group's own folder is the group itself, a
# link to a member's folder is that member, and on a volume that ignores
# letter case the group or a member typed in capitals is the same session.
# The roster records the name on disk.
test_group_add_compares_sessions_by_identity() {
    local out rc=0
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    ln -s "$CS_SESSIONS_ROOT/studio" "$CS_SESSIONS_ROOT/alias"
    ln -s "$CS_SESSIONS_ROOT/game" "$CS_SESSIONS_ROOT/gamelink"
    out=$(_in_group studio add alias --consent no 2>&1) || rc=$?
    assert_eq "1" "$rc" "adding a link to the group's folder exits 1" || return 1
    assert_eq "Error: cs -group add: alias is this group itself" "$out" "the link is the group itself" || return 1
    _in_group studio add game --consent no > /dev/null || return 1
    rc=0
    out=$(_in_group studio add gamelink --consent yes 2>&1) || rc=$?
    assert_eq "1" "$rc" "adding a link to a member's folder exits 1" || return 1
    assert_eq "Error: cs -group add: gamelink is already a member of studio, as game; to change its consent, remove it with /group remove game and add it again" "$out" "the link is that member" || return 1
    if [ ! -d "$CS_SESSIONS_ROOT/GAME" ]; then
        SKIP_REASON="the volume tells letter case apart"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    rc=0
    out=$(_in_group studio add STUDIO --consent no 2>&1) || rc=$?
    assert_eq "1" "$rc" "adding the group in capitals exits 1" || return 1
    assert_eq "Error: cs -group add: studio is this group itself" "$out" "the group in capitals is the group itself" || return 1
    rc=0
    out=$(_in_group studio add GAME --consent yes 2>&1) || rc=$?
    assert_eq "1" "$rc" "adding a member in capitals exits 1" || return 1
    assert_eq "Error: cs -group add: game is already a member of studio; to change its consent, remove it with /group remove game and add it again" "$out" "the member in capitals is that member" || return 1
    create_test_session art > /dev/null
    _in_group studio add Art --consent yes > /dev/null || return 1
    assert_eq "$(printf 'game\nart')" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "the roster records the name on disk" || return 1
    assert_eq "art" "$(cat "$CS_SESSIONS_ROOT/.groups/consent/studio")" "and so does the consent file" || return 1
}

# awk reads both spellings as the same number in a numeric comparison.
test_group_add_keeps_the_spelling_of_a_numeric_member() {
    create_test_session studio > /dev/null || return 1
    create_test_session 3e8 > /dev/null || return 1
    if [ ! -d "$CS_SESSIONS_ROOT/3E8" ]; then
        SKIP_REASON="the volume tells letter case apart"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    _in_group studio add 3E8 --consent no > /dev/null || return 1
    assert_eq "3e8" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/group/members")" "the roster keeps the numeric member's spelling on disk" || return 1
}

# A session that is a member of a group does not become a group: its first
# add is refused, naming the group it belongs to.
test_group_add_refuses_in_a_session_that_is_a_member() {
    local out rc=0
    create_test_session studio > /dev/null
    create_test_session band > /dev/null
    create_test_session drums > /dev/null
    _in_group studio add band --consent no > /dev/null || return 1
    out=$(_in_group band add drums --consent no 2>&1) || rc=$?
    assert_eq "1" "$rc" "the add in a member exits 1" || return 1
    assert_eq "Error: cs -group add: band is a member of the group studio; a member is not a group" "$out" "the refusal names the group" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/band/.cs/local/group/members" "band gets no roster" || return 1
}

# An encrypted session is no group: its jobs' briefs would sit in plaintext
# under .cs/local/jobs (design F15), so cs -group add refuses in one.
test_group_add_refuses_in_an_encrypted_session() {
    local out rc=0
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    : > "$CS_SESSIONS_ROOT/studio/.cs/local/vault"
    out=$(_in_group studio add game --consent no 2>&1) || rc=$?
    assert_eq "1" "$rc" "the add in an encrypted session exits 1" || return 1
    assert_eq "Error: cs -group add: studio is encrypted; an encrypted session is no group, as its jobs' briefs would be kept in plaintext" "$out" "the refusal says why" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/group/members" "studio gets no roster" || return 1
}

# A helper call for a job holds the checkout's helper lock until its commit
# is recorded, and a close of that job waits for the lock: a close tried
# from inside the commit's hook cannot release the claim under the call, so
# no other job takes the checkout and the commit lands in its own job's
# claim. A claim that no longer names the call's job gets nothing recorded.
test_a_job_commit_is_recorded_only_in_its_own_jobs_claim() {
    local game id claim sha out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    cat > "$game/.git/hooks/pre-commit" << HOOK
#!/bin/bash
cd "$TEST_TMPDIR"
rc=0
CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/studio" CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/studio/.cs" \
    "$CS_BIN" -group job-close "$id" --as abandoned > "$TEST_TMPDIR/close.out" 2>&1 || rc=\$?
echo "\$rc" > "$TEST_TMPDIR/close.rc"
rc=0
CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/studio" CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/studio/.cs" \
    "$CS_BIN" -group job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" > "$TEST_TMPDIR/new.out" 2>&1 || rc=\$?
echo "\$rc" > "$TEST_TMPDIR/new.rc"
exit 0
HOOK
    chmod +x "$game/.git/hooks/pre-commit"
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    rm -f "$game/.git/hooks/pre-commit"
    assert_eq "1" "$(cat "$TEST_TMPDIR/close.rc")" "the close under the call exits 1" || return 1
    assert_eq "Error: cs -group job-close: a cs -commit-paths call holds $game/.git/cs-commit-paths.lock in game's checkout; job studio/$id stays open, try again once it ends" \
        "$(cat "$TEST_TMPDIR/close.out")" "the close says the helper holds the checkout" || return 1
    assert_eq "1" "$(cat "$TEST_TMPDIR/new.rc")" "no other job takes the checkout under the call" || return 1
    assert_eq "$sha" "$(cat "$claim/commits")" "the commit is recorded in its job's claim" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the job closes as done with its commit" || return 1

    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    printf '#!/bin/sh\nprintf "group: studio\\njob: 0000000000-1-1\\nmember: game\\npath: %s\\n" > "%s/claim"\n' "$game" "$claim" > "$game/.git/hooks/pre-commit"
    chmod +x "$game/.git/hooks/pre-commit"
    printf 'moon\n' > "$game/art/b.txt"
    out=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2>&1) || rc=$?
    assert_eq "0" "$rc" "the commit stands: $out" || return 1
    sha=$(git -C "$game" rev-parse HEAD)
    assert_eq "$(printf '%s\ncs recorded nothing in %s: its claim no longer names job studio/%s, so the commit %s is not among the job'"'"'s commits' "$sha" "$claim" "$id" "$sha")" \
        "$out" "the helper says it recorded nothing" || return 1
    assert_not_exists "$claim/commits" "nothing was recorded in the other job's claim" || return 1
}

# The release removes the stage files a killed cs writer leaves in a claim
# folder (.claim.*, .snapshot.*, .cs-tmp.<fact>.*), so the folder goes. A
# file cs did not write keeps the folder: the close says the claim is
# released and names the file, and the next job published there says so.
test_a_claim_release_removes_cs_stage_files_and_names_a_foreign_file() {
    local game id claim out id2
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    : > "$claim/.claim.Ab12Cd"
    : > "$claim/.snapshot.Ef34Gh"
    : > "$claim/.cs-tmp.head.Ij56Kl"
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    assert_not_exists "$claim" "the stage files went with the claim folder" || return 1

    id=$(_self_job_on_game) || return 1
    : > "$claim/notes.txt"
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || return 1
    assert_eq "$(printf 'cs released the claim of job studio/%s; %s stays, as it holds notes.txt, which cs did not write\nstudio: job %s closed as abandoned.' "$id" "$claim" "$id")" \
        "$out" "the close says what is true" || return 1
    assert_eq "notes.txt" "$(ls -A "$claim")" "only the foreign file is left" || return 1
    id2=$(_in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2> "$TEST_TMPDIR/new.err") || return 1
    assert_eq "cs publishes the claim of job studio/$id2 in $claim, which holds notes.txt, a file cs did not write" \
        "$(cat "$TEST_TMPDIR/new.err")" "the publish names the file it finds" || return 1
    assert_eq "studio" "$(sed -n 's/^group: //p' "$claim/claim")" "the new claim is published" || return 1
}

# A stale claim is printed, never obeyed and never removed by cs (ruling
# 13): an edit job on a checkout that holds one is refused with one line
# naming the stale job, why it is stale and the rm -r that removes it; the
# claim and its facts stay as they were.
test_job_new_self_refuses_a_stale_claim() {
    local game id claim before out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    printf '0123456789abcdef0123456789abcdef01234567\n' > "$claim/commits"
    rm -rf "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id"
    before=$(cd "$claim" && cat claim commits taken head branch)
    out=$(_in_group studio job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq "1" "$rc" "job-new over a stale claim exits 1" || return 1
    assert_eq "$(printf "Error: the claim of job studio/%s on %s is stale (its job folder is gone), and cs removes no claim, so it takes no job until that claim is gone; remove it with: rm -r '%s'\nError: cs -group job-new: no job made" "$id" "$game" "$claim")" \
        "$out" "job-new names the stale claim and how to remove it" || return 1
    assert_eq "$before" "$(cd "$claim" && cat claim commits taken head branch)" "the stale claim and its facts stay" || return 1
    assert_eq "" "$(ls "$CS_SESSIONS_ROOT/studio/.cs/local/jobs")" "no job made" || return 1
}

# A group whose folder is away for a moment (moved aside) reads as no
# session, so its open job's claim reads as stale:
# another group's edit job is refused with the rm -r line and removes
# nothing, so once the folder is back the first job still holds its claim
# and its commit, and closes as done with it.
test_a_stale_looking_claim_keeps_its_commits_through_another_groups_job_new() {
    local game id claim sha before out rc=0
    create_test_session studio > /dev/null
    create_test_session_with_git game > /dev/null
    create_test_session band > /dev/null
    game="$CS_SESSIONS_ROOT/game"
    _in_group studio add game --consent no > /dev/null || return 1
    _in_group band add game --consent no > /dev/null || return 1
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    before=$(cd "$claim" && cat claim commits taken head branch snapshot)
    mv "$CS_SESSIONS_ROOT/studio" "$TEST_TMPDIR/studio.away"
    out=$(_in_group band job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    mv "$TEST_TMPDIR/studio.away" "$CS_SESSIONS_ROOT/studio"
    assert_eq "1" "$rc" "the second group's job-new exits 1" || return 1
    assert_eq "$(printf "Error: the claim of job studio/%s on %s is stale (studio is not a session), and cs removes no claim, so it takes no job until that claim is gone; remove it with: rm -r '%s'\nError: cs -group job-new: no job made" "$id" "$game" "$claim")" \
        "$out" "the refusal names the claim and how to remove it" || return 1
    assert_eq "$before" "$(cd "$claim" && cat claim commits taken head branch snapshot)" "the first job's claim and commit stay" || return 1
    assert_eq "" "$(ls "$CS_SESSIONS_ROOT/band/.cs/local/jobs")" "the second group made no job" || return 1
    assert_eq "$(printf '%s\037game\037taken\037self\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the first job is still taken" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the first job closes as done with its commit" || return 1
}

# A stale claim found under another key (the member folder was deleted and
# made again, and the claim's group is gone) is refused the same way, with
# the rm -r of the folder it lies in, never with an order to close a job
# that cannot be closed.
test_job_new_self_names_a_stale_claim_under_another_key() {
    local game id claim out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    rm -rf "$game"
    create_test_session_with_git game > /dev/null
    if [ "$(_claim_dir "$game")" = "$claim" ]; then
        SKIP_REASON="the folder made again got the first one's device and inode"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    rm -rf "$CS_SESSIONS_ROOT/studio"
    out=$(_in_group band job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq "1" "$rc" "job-new exits 1" || return 1
    assert_eq "$(printf "Error: the claim of job studio/%s on %s is stale (studio is not a session), and cs removes no claim, so it takes no job until that claim is gone; remove it with: rm -r '%s'\nError: cs -group job-new: no job made" "$id" "$game" "$claim")" \
        "$out" "the refusal names the stale claim under the other key" || return 1
    assert_file_exists "$claim/claim" "the stale claim stays" || return 1
    rm -r "$claim"
    _in_group band job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" > /dev/null || return 1
}

# A close runs git status, and an fsmonitor hook leaves a child running in
# the background each time git runs it: the child must not inherit the
# helper's lock the close holds, so after a refused close the helper takes
# the lock at once.
test_a_refused_close_leaves_no_child_holding_the_helpers_lock() {
    local game id t0 t1 rc=0 out
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    mkfifo "$TEST_TMPDIR/fifo"
    printf '#!/bin/sh\n(cat %s > /dev/null 2>&1 &)\nexit 1\n' "'$TEST_TMPDIR/fifo'" > "$TEST_TMPDIR/fsmonitor"
    chmod +x "$TEST_TMPDIR/fsmonitor"
    git -C "$game" config core.fsmonitor "$TEST_TMPDIR/fsmonitor"
    _in_group studio job-close "$id" --as "done" > /dev/null 2>&1 && { echo "  FAIL: the close over a dirty path gave done"; return 1; }
    t0=$(date +%s)
    out=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    t1=$(date +%s)
    git -C "$game" config --unset core.fsmonitor
    : <> "$TEST_TMPDIR/fifo"
    assert_eq "0" "$rc" "the helper is not held off by the close's git child: $out" || return 1
    [ $((t1 - t0)) -lt 10 ] || { echo "  FAIL: the helper took $((t1 - t0)) s"; return 1; }
}

# A close that cannot make the helper's lock file (the checkout's git folder
# takes no new file) is no close under a running helper call, as no call
# can hold that file either: it goes ahead, says on stderr which file it
# could not make and why, and the member can then leave the roster.
test_job_close_goes_ahead_when_it_cannot_make_the_helpers_lock() {
    local game id out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    chmod a-w "$game/.git"
    if { : > "$game/.git/probe"; } 2> /dev/null; then
        rm -f "$game/.git/probe"
        chmod u+w "$game/.git"
        SKIP_REASON="this user writes in a folder with no write permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
    chmod u+w "$game/.git"
    assert_eq "0" "$rc" "the close exits 0: $out" || return 1
    assert_eq "$(printf 'cs -group job-close: cs cannot make %s (Permission denied), so no cs -commit-paths call holds it; the close goes on without it\nstudio: job %s closed as abandoned.' "$game/.git/cs-commit-paths.lock" "$id")" \
        "$out" "the close names the file it could not make and why" || return 1
    assert_eq "outcome: abandoned" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the outcome" || return 1
    assert_not_exists "$(_claim_dir "$game")" "the claim is released" || return 1
    _in_group studio rm game > /dev/null || return 1
}

# With the sessions root inside a repository (ruling D), every record cs
# keeps in an entry right under the root (_CS_ROOT_RECORDS) is never a
# changed path: the consent file an add writes
# after a read job started, a run's file under .unattended, or a file
# right under the root, lets it
# close as done. Another session's files still block it, a dot folder
# inside a session's folder included.
test_a_read_job_closes_as_done_over_cs_records_under_a_sessions_root_in_a_repository() {
    local host="$TEST_TMPDIR/host" id id2 out rc=0
    _repo_with_a_commit "$host" || return 1
    export CS_SESSIONS_ROOT="$host/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    create_test_session art > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio add art --consent yes > /dev/null || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.groups/consent/studio" "the add wrote the consent file after the job started" || return 1
    mkdir -p "$CS_SESSIONS_ROOT/.unattended"
    printf 'run\n' > "$CS_SESSIONS_ROOT/.unattended/run.log"
    printf 'aside\n' > "$CS_SESSIONS_ROOT/.landing-aside.4242"
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "outcome: done" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the read job closes as done" || return 1

    id2=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    mkdir -p "$CS_SESSIONS_ROOT/art/.notes"
    printf 'note\n' > "$CS_SESSIONS_ROOT/art/.notes/x"
    printf 'note\n' > "$CS_SESSIONS_ROOT/studio/notes.md"
    out=$(_in_group studio job-close "$id2" --as "done" 2>&1) || rc=$?
    assert_eq "1" "$rc" "another session's files refuse done" || return 1
    assert_eq "$(printf 'cs -group job-close: these paths changed after read job studio/%s started:\n  sessions/art/.notes/x\n  sessions/studio/notes.md\nError: job studio/%s cannot close as done, as a read job changes nothing; undo those changes, or close it as failed or abandoned' "$id2" "$id2")" \
        "$out" "the refusal lists both" || return 1
}

# The group's own name, read from CLAUDE_SESSION_NAME, is the name its
# folder has on disk: on a volume that ignores letter case, a job made with
# the name typed in capitals records the claim under the on-disk name, so
# the group finds it, and its close releases it.
test_a_group_named_in_another_letter_case_records_its_on_disk_name() {
    local game id claim
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    if [ ! -d "$CS_SESSIONS_ROOT/STUDIO" ]; then
        SKIP_REASON="this volume tells letter case apart"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group STUDIO job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    claim=$(_claim_dir "$game")
    assert_eq "group: studio" "$(sed -n 1p "$claim/claim")" "the claim records the on-disk name" || return 1
    assert_eq "session: studio" "$(sed -n 2p "$claim/taken")" "the take records the on-disk name" || return 1
    assert_eq "$(printf '%s\037game\037taken\037self\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the group finds its job taken" || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    assert_not_exists "$claim" "the close releases the claim" || return 1
    _in_group band job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md" > /dev/null || return 1
}

# A claim folder or a claim cs cannot read makes the job's state unknown,
# wherever it sorts among the claims: jobs (printing no row, not even a
# closed job's) and job-close both refuse, naming the path cs cannot read,
# and the job stays open.
test_a_claim_cs_cannot_read_makes_the_job_state_unknown() {
    local game id0 id claim bad out rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id0=$(_self_job_on_game) || return 1
    _in_group studio job-close "$id0" --as abandoned > /dev/null || return 1
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    for bad in "$CS_SESSIONS_ROOT/.checkouts/1-1/claim" "$CS_SESSIONS_ROOT/.checkouts/9999999999-9/claim"; do
        mkdir -p "$bad"
        rc=0
        out=$(_in_group studio jobs --porcelain 2>&1) || rc=$?
        assert_eq "1" "$rc" "jobs exits 1 over $bad" || return 1
        assert_eq "Error: cs -group jobs: cs cannot read the claims, as $bad cannot be read, so the state of job $id is unknown" \
            "$out" "jobs names $bad" || return 1
        rc=0
        out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
        assert_eq "1" "$rc" "the close exits 1 over $bad" || return 1
        assert_eq "Error: cs -group job-close: cs cannot read the claims, as $bad cannot be read; job studio/$id stays open" \
            "$out" "the close names $bad" || return 1
        assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome" "the job stays open" || return 1
        rmdir "$bad" "${bad%/claim}"
    done
    chmod 000 "$claim"
    if [ -r "$claim" ]; then
        chmod 755 "$claim"
        SKIP_REASON="this user reads a folder with no read permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    rc=0
    out=$(_in_group studio jobs --porcelain 2>&1) || rc=$?
    assert_eq "1:Error: cs -group jobs: cs cannot read the claims, as $claim cannot be read, so the state of job $id is unknown" \
        "$rc:$out" "jobs names the claim folder it cannot enter" || { chmod 755 "$claim"; return 1; }
    rc=0
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
    chmod 755 "$claim"
    assert_eq "1" "$rc" "the close exits 1 over a claim folder it cannot enter" || return 1
    assert_eq "Error: cs -group job-close: cs cannot read the claims, as $claim cannot be read; job studio/$id stays open" \
        "$out" "the close names the folder" || return 1
    assert_file_exists "$claim/claim" "the claim stays" || return 1
    assert_eq "$(printf '%s\037game\037closed\037self\037abandoned\n%s\037game\037taken\037self\037-' "$id0" "$id" | env LC_ALL=C sort)" \
        "$(_in_group studio jobs --porcelain | env LC_ALL=C sort)" "the job is still taken" || return 1
}

# Two claims naming one job (a claim folder copied by hand): the close
# judges the job by the claim on its checkout, releases both and says how
# many, so no claim of a closed job holds a checkout; a close that finds the
# job closed already does the same.
test_job_close_releases_every_claim_that_names_the_job() {
    local game id claim out sha
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    cp -R "$claim" "$CS_SESSIONS_ROOT/.checkouts/1-1"
    out=$(_in_group studio job-close "$id" --as "done" 2>&1) || return 1
    assert_eq "$(printf 'studio: job %s closed as done.\nstudio: cs released the 2 claims that named job %s.' "$id" "$id")" \
        "$out" "the close says how many claims it released" || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" \
        "the facts come from the claim on game's checkout, not the copy that sorts first" || return 1
    assert_not_exists "$claim" "the claim on game's checkout is released" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.checkouts/1-1" "the copy is released" || return 1
    _in_group band job-new --member game --mode write --self --brief "$TEST_TMPDIR/brief.md" > /dev/null || return 1

    _in_group band job-close "$(ls "$CS_SESSIONS_ROOT/band/.cs/local/jobs")" --as abandoned > /dev/null || return 1
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    cp -R "$claim" "$CS_SESSIONS_ROOT/.checkouts/1-1"
    printf 'outcome: failed\n' > "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome"
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || return 1
    assert_eq "$(printf "studio: job %s was closed as failed; cs released its claim on game's checkout now.\nstudio: cs released the 2 claims that named job %s." "$id" "$id")" \
        "$out" "the second close says how many claims it released" || return 1
    assert_not_exists "$claim" "the claim on game's checkout is released" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.checkouts/1-1" "the copy is released" || return 1
}

# HEAD moved off where a job's work stands (here onto another branch made
# where the job started, so its first commit is off HEAD): cs -commit-paths
# --job refuses, and with --accept-head starts from the checkout as it is
# now, keeps the recorded commits, commits, and records head (its commit)
# and branch anew. A done
# close still checks every recorded commit from the new HEAD. --accept-head
# re-records nothing for a read job, which the helper refuses, and is no
# flag of a call without --job.
test_accept_head_re_records_head_and_branch_and_keeps_the_commits() {
    local game id claim head0 sha1 sha2 out rc=0 rid
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    head0=$(git -C "$game" rev-parse HEAD)
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha1=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    git -C "$game" checkout -q -b side "$head0" || return 1
    mkdir -p "$game/art"
    printf 'moon\n' > "$game/art/b.txt"
    out=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "the helper exits 1 with HEAD moved" || return 1
    assert_eq "Error: HEAD is $head0, not $sha1, where the work started; nothing committed" "$out" "the refusal names both commits" || return 1
    sha2=$(cd "$game" && printf 'art/b.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Paint the moon" --job "studio/$id" --accept-head) || return 1
    assert_eq "$sha2" "$(git -C "$game" rev-parse HEAD)" "--accept-head commits" || return 1
    assert_eq "$head0" "$(git -C "$game" rev-parse "$sha2^")" "the commit sits atop HEAD as it was" || return 1
    assert_eq "$sha2" "$(cat "$claim/head")" "head is re-recorded, at the commit" || return 1
    assert_eq "refs/heads/side" "$(cat "$claim/branch")" "branch is re-recorded" || return 1
    assert_eq "$(printf '%s\n%s' "$sha1" "$sha2")" "$(cat "$claim/commits")" "the recorded commits are kept" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: commit %s is not reachable from HEAD\ncommit: %s\ncommit: %s' "$sha1" "$sha1" "$sha2")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close checks the commits from the new HEAD" || return 1

    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    rid=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    git -C "$game" commit -q --allow-empty -m "moved" || return 1
    rc=0
    out=$(cd "$game" && printf 'art/b.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Read" --job "studio/$rid" --accept-head 2>&1) || rc=$?
    assert_eq "1" "$rc" "a read job is refused" || return 1
    assert_eq "Error: job studio/$rid is a read job; it commits nothing" "$out" "the refusal says why" || return 1
    assert_eq "$sha2" "$(cat "$claim/head")" "the read job's head is not re-recorded" || return 1
    rc=0
    out=$(cd "$game" && printf 'art/b.txt\0' \
        | "$CS_BIN" -commit-paths -m "Plain" --since HEAD --within art/ --snapshot "$claim/snapshot" --accept-head 2>&1) || rc=$?
    assert_eq "1" "$rc" "--accept-head without --job exits 1" || return 1
    assert_eq "Error: Usage: cs -commit-paths -m <message> (--job <group>/<id> | --since <sha> --within <path>... --snapshot <file>) [--leave-file <file>] [--include-dirty <path>]... [--accept-shared] [--accept-head, with --job only], the paths on stdin, NUL-separated" \
        "$out" "the usage says --accept-head goes with --job" || return 1
}

# Each commit a job's call makes moves the claim's head to it, and every
# call starts there (design section 6, rule 12). An --accept-head call
# records head and branch anew only with the commit it makes: refused, with
# no commit recorded yet and with one, it leaves head, branch and commits
# byte for byte, and the plain call after it is refused again.
test_a_job_commit_moves_head_and_a_refused_accept_head_records_nothing() {
    local game id claim head0 branch moved moved2 sha1 sha2 out rc f
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    head0=$(git -C "$game" rev-parse HEAD)
    branch=$(git -C "$game" symbolic-ref HEAD)
    git -C "$game" commit -q --allow-empty -m "moved" || return 1
    moved=$(git -C "$game" rev-parse HEAD)
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    for f in head branch; do cp "$claim/$f" "$TEST_TMPDIR/$f.before"; done
    rc=0
    out=$(cd "$game" && printf 'art/typo.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Typo" --job "studio/$id" --accept-head 2>&1) || rc=$?
    assert_eq "1" "$rc" "the accepting call naming no changed path exits 1" || return 1
    assert_eq "Error: git does not list art/typo.txt as changed under that exact name, and lists nothing under .cs/; nothing committed" \
        "$out" "the refusal names the path" || return 1
    for f in head branch; do
        cmp -s "$TEST_TMPDIR/$f.before" "$claim/$f" || { echo "  FAIL: the refused accepting call changed $f, with no commit recorded"; return 1; }
    done
    assert_not_exists "$claim/commits" "no commit recorded" || return 1
    rc=0
    out=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "the plain call after it exits 1" || return 1
    assert_eq "Error: HEAD is $moved, not $head0, where the work started; nothing committed" "$out" "the plain call starts from head" || return 1

    sha1=$(cd "$game" && printf 'art/a.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Paint the sky" --job "studio/$id" --accept-head) || return 1
    assert_eq "$sha1" "$(cat "$claim/head")" "head moves to the accepting call's commit" || return 1
    assert_eq "$branch" "$(cat "$claim/branch")" "branch is the one HEAD names" || return 1
    printf 'moon\n' > "$game/art/b.txt"
    sha2=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt) || return 1
    assert_eq "$sha1" "$(git -C "$game" rev-parse "$sha2^")" "the next call starts from head" || return 1
    assert_eq "$sha2" "$(cat "$claim/head")" "head moves to each commit" || return 1

    git -C "$game" commit -q --allow-empty -m "moved again" || return 1
    moved2=$(git -C "$game" rev-parse HEAD)
    printf 'stars\n' > "$game/art/c.txt"
    for f in head branch commits; do cp "$claim/$f" "$TEST_TMPDIR/$f.before"; done
    rc=0
    out=$(cd "$game" && printf 'art/typo.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Typo" --job "studio/$id" --accept-head 2>&1) || rc=$?
    assert_eq "1" "$rc" "the accepting call exits 1 with commits recorded" || return 1
    for f in head branch commits; do
        cmp -s "$TEST_TMPDIR/$f.before" "$claim/$f" || { echo "  FAIL: the refused accepting call changed $f, with commits recorded"; return 1; }
    done
    rc=0
    out=$(_commit_for_job studio "studio/$id" "Stars" art/c.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "the plain call after it exits 1 with commits recorded" || return 1
    assert_eq "Error: HEAD is $moved2, not $sha2, where the work started; nothing committed" "$out" "the plain call starts from head" || return 1
}

# A call that exits 5 (cs could not put back where the work started: here a
# post-commit hook commits again, so cs cannot name its own commit) leaves
# a mark in the claim naming the call; the job's close then cannot say
# done, even after a later call commits: done-unverified, naming that call.
test_a_job_call_that_exits_5_keeps_the_close_from_saying_done() {
    local game id claim before after at sha rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    printf '#!/bin/sh\ngit update-ref HEAD "$(git commit-tree "HEAD^{tree}" -p HEAD -m extra)"\n' > "$game/.git/hooks/post-commit"
    chmod +x "$game/.git/hooks/post-commit"
    mkdir -p "$game/art"
    printf 'moon\n' > "$game/art/b.txt"
    before=$(date +%s)
    _commit_for_job studio "studio/$id" "Paint the moon" art/b.txt > /dev/null 2>&1 || rc=$?
    after=$(date +%s)
    assert_eq "5" "$rc" "the helper exits 5" || return 1
    at=$(cut -d ' ' -f 1 "$claim/unrestored")
    [ "$at" -ge "$before" ] && [ "$at" -le "$after" ] \
        || { echo "  FAIL: the mark's time is $at, not between $before and $after"; return 1; }
    assert_eq "$at -" "$(cat "$claim/unrestored")" "the mark names the call's time, and no commit cs could name" || return 1
    assert_not_exists "$claim/commits" "no commit recorded" || return 1
    rm -f "$game/.git/hooks/post-commit"
    printf 'stars\n' > "$game/art/c.txt"
    sha=$(cd "$game" && printf 'art/c.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Stars" --job "studio/$id" --accept-head) || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: the cs -commit-paths call at %s could not put back where the work started (exit 5), and named no commit of its own\ncommit: %s' "$at" "$sha")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close names the call that exited 5" || return 1
    assert_not_exists "$claim" "the claim is released, the mark with it" || return 1
}

# A --job call whose commit stands but whose proof git cannot run (its
# post-commit hook spoils the index, so git fails at the first proof)
# exits 4 and turns its mark into a line naming the commit; a later call
# that exits 0 keeps it, so the job's close names that call and gives
# done-unverified.
test_a_job_call_that_cannot_prove_its_commit_keeps_the_close_from_saying_done() {
    local game id claim before after at sha sha2 rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    printf '#!/bin/sh\nprintf spoiled > .git/index\n' > "$game/.git/hooks/post-commit"
    chmod +x "$game/.git/hooks/post-commit"
    mkdir -p "$game/art"
    printf 'moon\n' > "$game/art/b.txt"
    before=$(date +%s)
    sha=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2> "$TEST_TMPDIR/err") || rc=$?
    after=$(date +%s)
    assert_eq "4" "$rc" "the helper exits 4: $(cat "$TEST_TMPDIR/err")" || return 1
    assert_eq "committed $sha, but git cannot list what it holds" "$(tail -n 1 "$TEST_TMPDIR/err")" "stderr says the proof could not run" || return 1
    assert_eq "$sha" "$(cat "$claim/commits")" "the standing commit is recorded" || return 1
    at=$(cut -d ' ' -f 1 "$claim/unrestored")
    [ "$at" -ge "$before" ] && [ "$at" -le "$after" ] \
        || { echo "  FAIL: the mark's time is $at, not between $before and $after"; return 1; }
    assert_eq "$at ! $sha" "$(cat "$claim/unrestored")" "the mark names the call's time and its commit" || return 1
    rm -f "$game/.git/hooks/post-commit" "$game/.git/index"
    git -C "$game" read-tree HEAD || return 1
    printf 'stars\n' > "$game/art/c.txt"
    sha2=$(_commit_for_job studio "studio/$id" "Stars" art/c.txt) || return 1
    assert_eq "$at ! $sha" "$(cat "$claim/unrestored")" "a later call that exits 0 keeps the line" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: the cs -commit-paths call at %s committed %s, but cs could not prove what it holds or leaves (exit 4)\ncommit: %s\ncommit: %s' "$at" "$sha" "$sha" "$sha2")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close names the call it could not prove" || return 1
}

# A --job call writes a mark in the claim's unrestored before it changes
# anything; a call that cannot write it is refused, with nothing committed.
# A call that exits 5 and then cannot write how it ended (its post-commit
# hook commits again, so cs cannot name its own commit, and makes the claim
# folder read-only) leaves that mark, so the job's close still cannot say
# done once a later call commits.
test_a_job_call_whose_end_cs_cannot_record_keeps_the_close_from_saying_done() {
    local game id claim head before after line at pid sha out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    mkdir -p "$game/art"
    printf 'moon\n' > "$game/art/b.txt"
    head=$(git -C "$game" rev-parse HEAD)
    chmod 555 "$claim"
    if { : > "$claim/probe"; } 2> /dev/null; then
        rm -f "$claim/probe"
        chmod 755 "$claim"
        SKIP_REASON="this user writes in a folder with no write permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    out=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2>&1) || rc=$?
    chmod 755 "$claim"
    assert_eq "1" "$rc" "a call that cannot write its mark exits 1" || return 1
    assert_eq "Error: cs cannot write $claim/unrestored, where a --job call marks that it has begun; nothing committed" \
        "$(printf '%s\n' "$out" | tail -n 1)" "the refusal, after the OS's, names the mark" || return 1
    assert_eq "$head" "$(git -C "$game" rev-parse HEAD)" "nothing committed" || return 1
    assert_not_exists "$claim/unrestored" "no mark written" || return 1
    ln -s "$TEST_TMPDIR/elsewhere" "$claim/unrestored"
    rc=0
    out=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2>&1) || rc=$?
    rm "$claim/unrestored"
    assert_eq "1" "$rc" "a call whose unrestored is a link exits 1" || return 1
    assert_eq "Error: cs cannot write $claim/unrestored, where a --job call marks that it has begun; nothing committed" \
        "$out" "the refusal names the mark" || return 1
    assert_eq "$head" "$(git -C "$game" rev-parse HEAD)" "nothing committed through the link" || return 1
    assert_not_exists "$TEST_TMPDIR/elsewhere" "nothing written where the link leads" || return 1

    printf '#!/bin/sh\ngit update-ref HEAD "$(git commit-tree "HEAD^{tree}" -p HEAD -m extra)"\nchmod 555 %s\n' "'$claim'" > "$game/.git/hooks/post-commit"
    chmod +x "$game/.git/hooks/post-commit"
    before=$(date +%s)
    rc=0
    _commit_for_job studio "studio/$id" "Paint the moon" art/b.txt > /dev/null 2> "$TEST_TMPDIR/err" || rc=$?
    after=$(date +%s)
    chmod 755 "$claim"
    assert_eq "5" "$rc" "the helper exits 5: $(cat "$TEST_TMPDIR/err")" || return 1
    assert_eq "cs could not record in $claim/unrestored how this call ended; the mark it wrote there before it began stays, so the job's close still cannot say done" \
        "$(grep -F "$claim/unrestored" "$TEST_TMPDIR/err" | tail -n 1)" "the warning says the mark stays" || return 1
    line=$(cat "$claim/unrestored")
    at="${line%% *}"
    pid="${line##* }"
    assert_eq "$at ? $pid" "$line" "unrestored holds the mark alone" || return 1
    case "$pid" in
        '' | *[!0-9]*) echo "  FAIL: the mark names no pid: $line"; return 1 ;;
    esac
    [ "$at" -ge "$before" ] && [ "$at" -le "$after" ] \
        || { echo "  FAIL: the mark's time is $at, not between $before and $after"; return 1; }
    rm -f "$game/.git/hooks/post-commit"
    printf 'stars\n' > "$game/art/c.txt"
    sha=$(cd "$game" && printf 'art/c.txt\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Stars" --job "studio/$id" --accept-head) || return 1
    assert_eq "$line" "$(cat "$claim/unrestored")" "a later call keeps the mark" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: the cs -commit-paths call at %s (pid %s) did not record how it ended (it was killed, or cs could not write its end), so cs cannot tell what it committed or whether it put back where the work started\ncommit: %s' "$at" "$pid" "$sha")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close names the call whose end is unknown" || return 1
    assert_not_exists "$claim" "the claim is released, the mark with it" || return 1
}

# A --job call that cannot read back the mark it would write in the claim's
# unrestored (the file is there but write-only) is refused with nothing
# committed and leaves no line of its own there, so once unrestored can be
# read again the job's close names no call of those that committed nothing.
test_a_job_call_that_cannot_read_its_mark_back_leaves_no_line_of_its_own() {
    local game id claim head sha out n rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    mkdir -p "$game/art"
    printf 'moon\n' > "$game/art/b.txt"
    head=$(git -C "$game" rev-parse HEAD)
    # A last line with no newline end: the mark appended to it is no line
    # of its own, so the reader does not find it, and the call takes it
    # back, leaving the line as it was.
    printf '1796000000 -' > "$claim/unrestored"
    rc=0
    out=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "a call that does not find its mark exits 1" || return 1
    assert_eq "Error: cs cannot write $claim/unrestored, where a --job call marks that it has begun; nothing committed" \
        "$out" "the refusal names the mark" || return 1
    assert_eq "$head" "$(git -C "$game" rev-parse HEAD)" "the call commits nothing" || return 1
    assert_eq "1796000000 -" "$(cat "$claim/unrestored")" "the line is as it was, with no mark joined to it" || return 1
    : > "$claim/unrestored"
    chmod 200 "$claim/unrestored"
    if cat "$claim/unrestored" > /dev/null 2>&1; then
        chmod 644 "$claim/unrestored"
        SKIP_REASON="this user reads a file with no read permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    for n in 1 2; do
        rc=0
        out=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2>&1) || rc=$?
        assert_eq "1" "$rc" "call $n, which cannot read unrestored, exits 1" || { chmod 644 "$claim/unrestored"; return 1; }
        assert_eq "Error: cs cannot write $claim/unrestored, where a --job call marks that it has begun; nothing committed" \
            "$(printf '%s\n' "$out" | tail -n 1)" "the refusal of call $n, after the OS's, names the mark" || { chmod 644 "$claim/unrestored"; return 1; }
        assert_eq "$head" "$(git -C "$game" rev-parse HEAD)" "call $n commits nothing" || { chmod 644 "$claim/unrestored"; return 1; }
    done
    chmod 644 "$claim/unrestored"
    assert_eq "" "$(cat "$claim/unrestored")" "neither refused call left a line in unrestored" || return 1
    sha=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt) || return 1
    assert_not_exists "$claim/unrestored" "the call that commits takes its own mark back" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close says done and names no refused call" || return 1
}

# A call killed after its commit (its post-commit hook kills the call's
# whole process group, with SIGKILL, which no trap sees, and with SIGTERM)
# never says how it ended: its mark stays in the claim's unrestored, so the
# job's close cannot say done, though the one commit the claim records is
# reachable and the checkout is clean.
test_a_killed_job_call_keeps_the_close_from_saying_done() {
    local game id claim sha1 sha2 line at pid sig code rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    mkdir -p "$game/art"
    for sig in KILL TERM; do
        id=$(_self_job_on_game) || return 1
        claim=$(_claim_dir "$game")
        printf 'sky %s\n' "$sig" > "$game/art/a.txt"
        sha1=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
        assert_not_exists "$claim/unrestored" "a call that exits 0 takes its mark back" || return 1
        printf '#!/bin/sh\nkill -%s 0\n' "$sig" > "$game/.git/hooks/post-commit"
        chmod +x "$game/.git/hooks/post-commit"
        printf 'moon %s\n' "$sig" > "$game/art/b.txt"
        rc=0
        (cd "$game" && printf 'art/b.txt\0' \
            | CLAUDE_SESSION_NAME=studio TMPDIR="$TEST_TMPDIR" perl -e 'setpgrp(0, 0); exec @ARGV or die' \
                "$CS_BIN" -commit-paths -m "Paint the moon" --job "studio/$id") > "$TEST_TMPDIR/killed" 2>&1 || rc=$?
        rm -f "$game/.git/hooks/post-commit"
        code=137
        [ "$sig" = KILL ] || code=143
        assert_eq "$code" "$rc" "the call is ended by SIG$sig: $(cat "$TEST_TMPDIR/killed")" || return 1
        sha2=$(git -C "$game" rev-parse HEAD)
        assert_eq "$sha1" "$(git -C "$game" rev-parse "$sha2^")" "the commit of the call ended by SIG$sig stands atop the first" || return 1
        assert_eq "$sha1" "$(cat "$claim/commits")" "the claim records the first commit alone (SIG$sig)" || return 1
        line=$(cat "$claim/unrestored")
        at="${line%% *}"
        pid="${line##* }"
        assert_eq "$at ? $pid" "$line" "the mark of the call ended by SIG$sig stays" || return 1
        _in_group studio job-close "$id" --as "done" > /dev/null || return 1
        assert_eq "$(printf 'outcome: done-unverified\nreason: the cs -commit-paths call at %s (pid %s) did not record how it ended (it was killed, or cs could not write its end), so cs cannot tell what it committed or whether it put back where the work started\ncommit: %s' "$at" "$pid" "$sha1")" \
            "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close names the call ended by SIG$sig" || return 1
    done
}

# A call without --job that a signal ends dies by that signal, as before
# --job calls trapped signals: a post-commit hook that sends INT, TERM or
# HUP to the call's process group leaves a caller that sees the signal, not
# an exit code. A perl parent outside that group reads the wait status; the
# call starts with each signal at its default, whatever the suite inherited.
test_a_call_without_a_job_dies_by_the_signal_that_ends_it() {
    local game since sig n want cs_bash
    game=$(create_test_session_with_git game)
    # cs starts with #!/usr/bin/env bash, so the bash on PATH runs it,
    # which need not be the bash running this suite.
    cs_bash=$(env bash -c 'printf %s "$BASH_VERSION"') || return 1
    for sig in INT TERM HUP; do
        since=$(git -C "$game" rev-parse HEAD)
        (cd "$game" && git status --porcelain=v1 -z) > "$TEST_TMPDIR/snap"
        printf '#!/bin/sh\nkill -%s 0\n' "$sig" > "$game/.git/hooks/post-commit"
        chmod +x "$game/.git/hooks/post-commit"
        printf '%s\n' "$sig" > "$game/$sig.txt"
        (cd "$game" && printf '%s.txt\0' "$sig" \
            | perl -e 'my $f = shift; my $pid = fork; defined $pid or die "fork: $!";
                if (!$pid) { $SIG{$_} = "DEFAULT" for qw(INT HUP TERM); setpgrp(0, 0); exec @ARGV or die "exec: $!" }
                alarm 60; waitpid($pid, 0) == $pid or die "wait: $!";
                open my $o, ">", $f or die "$f: $!"; printf $o "signaled=%d exit=%d\n", $? & 127, $? >> 8;' \
                "$TEST_TMPDIR/wait" "$CS_BIN" -commit-paths -m "$sig" --since "$since" \
                --snapshot "$TEST_TMPDIR/snap" --within .) > "$TEST_TMPDIR/out" 2> "$TEST_TMPDIR/err" \
            || { echo "  FAIL: the perl parent failed: $(cat "$TEST_TMPDIR/err")"; return 1; }
        rm -f "$game/.git/hooks/post-commit"
        case "$sig" in INT) n=2 ;; TERM) n=15 ;; HUP) n=1 ;; esac
        assert_eq "signaled=$n exit=0" "$(cat "$TEST_TMPDIR/wait")" "the call is ended by SIG$sig itself" || return 1
        # bash 3.2 reports the git child the signal ended, as a shell with no
        # trap of its own does; a later bash dies without a word.
        case "$sig $cs_bash" in
            INT* | *" "[4-9].*) want="" ;;
            TERM*) want="$CS_BIN: line L: P Terminated: 15" ;;
            HUP*) want="$CS_BIN: line L: P Hangup: 1" ;;
        esac
        assert_eq "$want" "$(sed -E 's/: line [0-9]+: +[0-9]+ (Terminated: 15|Hangup: 1) .*$/: line L: P \1/' "$TEST_TMPDIR/err")" \
            "stderr when SIG$sig ends the call" || return 1
    done
}

# A call of a job that waits for the helper's lock behind another call of
# the same job reads the claim's facts once it holds the lock, so it starts
# from the head the first call left and commits atop its commit. A perl
# first on the second call's PATH says when that call reaches the lock.
test_a_job_call_that_waits_for_the_lock_starts_from_the_head_the_call_before_it_left() {
    local game id claim real_perl sha1 sha2 t="$TEST_TMPDIR"
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    real_perl=$(type -P perl) || { echo "  FAIL: no perl"; return 1; }
    mkfifo "$t/ready1" "$t/ready2" "$t/go"
    printf '#!/bin/sh\n[ ! -e %s ] || exit 0\n: > %s\nprintf x > %s\ncat %s > /dev/null\n' \
        "'$t/hook-held'" "'$t/hook-held'" "'$t/ready1'" "'$t/go'" > "$game/.git/hooks/pre-commit"
    chmod +x "$game/.git/hooks/pre-commit"
    mkdir -p "$t/perlbin"
    printf '#!/bin/sh\ncase "$*" in *cs-commit-paths.lock*) [ -e %s ] || { : > %s; printf x > %s; } ;; esac\nexec %s "$@"\n' \
        "'$t/lock-reached'" "'$t/lock-reached'" "'$t/ready2'" "'$real_perl'" > "$t/perlbin/perl"
    chmod +x "$t/perlbin/perl"
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    printf 'moon\n' > "$game/art/b.txt"
    printf 'art/b.txt\0' > "$t/leave"
    (cd "$game" && printf 'art/a.txt\0' | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Paint the sky" \
        --job "studio/$id" --leave-file "$t/leave" > "$t/out1" 2>&1; echo "$?" > "$t/rc1") &
    perl -e 'alarm 30; exec @ARGV' sh -c 'cat "$1" > /dev/null' _ "$t/ready1" \
        || { echo "  FAIL: the first call never reached its hook: $(cat "$t/out1")"; return 1; }
    (cd "$game" && printf 'art/b.txt\0' | PATH="$t/perlbin:$PATH" CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths \
        -m "Paint the moon" --job "studio/$id" > "$t/out2" 2>&1; echo "$?" > "$t/rc2") &
    perl -e 'alarm 30; exec @ARGV' sh -c 'cat "$1" > /dev/null' _ "$t/ready2" \
        || { echo "  FAIL: the second call never reached the lock: $(cat "$t/out2")"; return 1; }
    perl -e 'alarm 30; exec @ARGV' sh -c 'printf x > "$1"' _ "$t/go" \
        || { echo "  FAIL: the first call's hook never took the go"; return 1; }
    wait
    assert_eq "0" "$(cat "$t/rc1")" "the first call commits: $(cat "$t/out1")" || return 1
    assert_eq "0" "$(cat "$t/rc2")" "the call that waited commits: $(cat "$t/out2")" || return 1
    sha1=$(cat "$t/out1")
    sha2=$(cat "$t/out2")
    assert_eq "$sha2" "$(git -C "$game" rev-parse HEAD)" "HEAD is the second commit" || return 1
    assert_eq "$sha1" "$(git -C "$game" rev-parse "$sha2^")" "the second commit sits atop the first" || return 1
    assert_eq "$(printf '%s\n%s' "$sha1" "$sha2")" "$(cat "$claim/commits")" "the claim records both" || return 1
    assert_eq "$sha2" "$(cat "$claim/head")" "head is the second commit" || return 1
}

# The taker is checked by name: a CLAUDE_SESSION_NAME that is no session
# name (a path that leads to the taker's folder included) is refused before
# it is resolved, and nothing is committed; a feature's name is a session
# name, refused as one that did not take the job.
test_commit_paths_with_a_job_refuses_a_taker_that_is_no_session_name() {
    local game id name out rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    for name in studio/ ./studio studio/. game/../studio; do
        rc=0
        out=$(_commit_for_job "$name" "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
        assert_eq "1" "$rc" "the taker $name exits 1" || return 1
        assert_eq "Error: cs -commit-paths: CLAUDE_SESSION_NAME is not a session name: $name; nothing committed" \
            "$out" "the refusal names $name" || return 1
    done
    rc=0
    out=$(_commit_for_job game@x "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "a feature that did not take the job exits 1" || return 1
    assert_eq "Error: job studio/$id was taken by session studio, not game@x; nothing committed" "$out" "a feature is a session name, refused as no taker" || return 1
    assert_not_exists "$(_claim_dir "$game")/commits" "nothing committed" || return 1
}

# The append to commits and the move of head are one step (design section
# 6, rule 12): when the append fails, the commit stands and the call exits
# 0, but head stays where it was and the warning says so, so the next plain
# call is refused, as HEAD no longer reads as head.
test_a_commit_the_claim_cannot_record_leaves_head_where_it_was() {
    local game id claim sha1 sha2 out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha1=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt) || return 1
    chmod 444 "$claim/commits"
    if { : >> "$claim/commits"; } 2> /dev/null; then
        chmod 644 "$claim/commits"
        SKIP_REASON="this user writes a file with no write permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    printf 'moon\n' > "$game/art/b.txt"
    out=$(_commit_for_job studio "studio/$id" "Paint the moon" art/b.txt 2> "$TEST_TMPDIR/err") || rc=$?
    chmod 644 "$claim/commits"
    sha2=$(git -C "$game" rev-parse HEAD)
    assert_eq "0" "$rc" "the commit stands: $(cat "$TEST_TMPDIR/err")" || return 1
    assert_eq "$sha2" "$out" "the helper prints the commit" || return 1
    assert_eq "cs could not record the commit $sha2 in $claim/commits, so the job's close will not see it, and $claim/head stays at $sha1: the job's next call is refused unless it passes --accept-head" \
        "$(tail -n 1 "$TEST_TMPDIR/err")" "the warning, after the OS's, says head stays" || return 1
    assert_eq "$sha1" "$(cat "$claim/head")" "head stays where it was" || return 1
    assert_eq "$sha1" "$(cat "$claim/commits")" "commits holds the first commit alone" || return 1
    printf 'stars\n' > "$game/art/c.txt"
    rc=0
    out=$(_commit_for_job studio "studio/$id" "Stars" art/c.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "the next plain call exits 1" || return 1
    assert_eq "Error: HEAD is $sha2, not $sha1, where the work started; nothing committed" "$out" "the next plain call is refused" || return 1
}

# A group opened through a link to its folder is one group with one name:
# the claim, the take and the consent file record the name of the
# sessions-root entry that is the folder itself (no link), so the group finds
# its job whatever it was opened as, the job's own calls made under the
# link's name commit, and the close releases the claim.
test_a_group_opened_through_a_link_records_its_folders_name() {
    local game id claim sha
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    ln -s studio "$CS_SESSIONS_ROOT/alias"
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    create_test_session art > /dev/null
    _in_group alias add art --consent yes > /dev/null || return 1
    assert_eq "art" "$(cat "$CS_SESSIONS_ROOT/.groups/consent/studio")" "the consent file has the folder's name" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups/consent/alias" "and none under the link's" || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group alias job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    claim=$(_claim_dir "$game")
    assert_eq "group: studio" "$(sed -n 1p "$claim/claim")" "the claim records the folder's name" || return 1
    assert_eq "session: studio" "$(sed -n 2p "$claim/taken")" "the take records the folder's name" || return 1
    assert_eq "$(printf '%s\037game\037taken\037self\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the group finds its job by its folder's name" || return 1
    assert_eq "$(printf '%s\037game\037taken\037self\037-' "$id")" "$(_in_group alias jobs --porcelain)" "and by the link's" || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    sha=$(_commit_for_job alias "alias/$id" "Paint the sky" art/a.txt) || return 1
    _in_group alias job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close judges the job" || return 1
    assert_not_exists "$claim" "the close releases the claim" || return 1
    _in_group band job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md" > /dev/null || return 1
    _in_group band job-close "$(ls "$CS_SESSIONS_ROOT/band/.cs/local/jobs")" --as abandoned > /dev/null || return 1
}

# A session whose folder has no entry of its own under the sessions root,
# only links to it, has no one name a claim could record: every group verb
# refuses it, as does cs -commit-paths --job naming it, each naming the
# folder; nothing is written for it.
test_a_group_whose_folder_only_links_reach_is_refused() {
    local ext game out rc args expected
    create_test_session_with_git game > /dev/null
    game="$CS_SESSIONS_ROOT/game"
    ext="$TEST_TMPDIR/elsewhere/crew"
    mkdir -p "${ext%/*}"
    mv "$(create_test_session crew)" "$ext"
    ln -s "$ext" "$CS_SESSIONS_ROOT/zeta"
    ln -s "$ext" "$CS_SESSIONS_ROOT/beta"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    expected="Error: cs -group: zeta is a link to $ext, a folder with no entry of its own under $CS_SESSIONS_ROOT; a group must be a session under the sessions root"
    for args in "add game --consent no" "rm game" "list --porcelain" \
        "job-new --member game --mode write --write art/ --self --brief $TEST_TMPDIR/brief.md" \
        "jobs --porcelain" "job-close 1765000000-1-1 --as abandoned"; do
        rc=0
        # shellcheck disable=SC2086 # each verb's words, split on purpose
        out=$(_in_group zeta $args 2>&1) || rc=$?
        assert_eq "1" "$rc" "cs -group $args exits 1" || return 1
        assert_eq "$expected" "$out" "cs -group $args names the folder" || return 1
    done
    assert_not_exists "$ext/.cs/local/group" "no roster written" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups" "no consent written" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.checkouts" "no claim written" || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    rc=0
    out=$(_commit_for_job zeta "zeta/1765000000-1-1" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -commit-paths --job zeta/... exits 1" || return 1
    assert_eq "Error: cs -commit-paths: the group zeta is a link to $ext, a folder with no entry of its own under $CS_SESSIONS_ROOT; a group must be a session under the sessions root; nothing committed" \
        "$out" "cs -commit-paths names the folder" || return 1
}

# An open job whose group's folder has become one only a link reaches (the
# folder moved out of the sessions root, a link left in its place) is
# finished by putting the folder back: jobs, job-close and cs -commit-paths
# --job each refuse the link-only group as before and also say so, naming
# the open job; a verb that does not deal with jobs refuses as before. With
# the folder back under the root, the close finishes and releases the claim.
test_an_open_job_of_a_group_that_became_link_only_says_how_to_finish() {
    local game id claim ext why args out rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    ext="$TEST_TMPDIR/elsewhere/studio"
    mkdir -p "${ext%/*}"
    mv "$CS_SESSIONS_ROOT/studio" "$ext"
    ln -s "$ext" "$CS_SESSIONS_ROOT/studio"
    why="studio is a link to $ext, a folder with no entry of its own under $CS_SESSIONS_ROOT; a group must be a session under the sessions root"
    for args in "jobs --porcelain" "job-close $id --as abandoned"; do
        rc=0
        # shellcheck disable=SC2086 # each verb's words, split on purpose
        out=$(_in_group studio $args 2>&1) || rc=$?
        assert_eq "1" "$rc" "cs -group $args exits 1" || return 1
        assert_eq "Error: cs -group: $why; job $id is open: to finish it, put the folder back under the sessions root, then close the job" \
            "$out" "cs -group $args says how to finish the job" || return 1
    done
    rc=0
    out=$(_in_group studio list --porcelain 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -group list exits 1" || return 1
    assert_eq "Error: cs -group: $why" "$out" "list refuses as before" || return 1
    mkdir -p "$game/art"
    printf 'sky\n' > "$game/art/a.txt"
    rc=0
    out=$(_commit_for_job studio "studio/$id" "Paint the sky" art/a.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -commit-paths --job exits 1" || return 1
    assert_eq "Error: cs -commit-paths: the group $why; job $id is open: to finish it, put the folder back under the sessions root, then close the job; nothing committed" \
        "$out" "cs -commit-paths says how to finish the job" || return 1
    rm "$CS_SESSIONS_ROOT/studio"
    mv "$ext" "$CS_SESSIONS_ROOT/studio"
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    assert_eq "outcome: abandoned" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close finishes" || return 1
    assert_not_exists "$claim" "the close releases the claim" || return 1
}

# With the sessions root at a repository's top, the user's own dot files
# there (.gitignore, .github/, .env) are changed paths like any other: a read
# job is refused done over them, and a write job whose write set is .github/
# commits there and closes as done. Only the records cs keeps under the
# root leave the job machinery.
test_the_users_own_dot_files_at_a_sessions_root_at_a_repositorys_top_stay_changed_paths() {
    local root="$TEST_TMPDIR/top" id out rc=0 sha
    _repo_with_a_commit "$root" || return 1
    mkdir -p "$root/.github"
    printf '*.log\n' > "$root/.gitignore"
    printf 'ci\n' > "$root/.github/ci.yml"
    git -C "$root" add .gitignore .github/ci.yml && git -C "$root" commit -q -m dots || return 1
    export CS_SESSIONS_ROOT="$root"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    printf 'changed\n' >> "$root/.gitignore"
    printf 'changed\n' >> "$root/.github/ci.yml"
    printf 'new\n' > "$root/.env"
    out=$(_in_group studio job-close "$id" --as "done" 2>&1) || rc=$?
    assert_eq "1" "$rc" "the user's dot files refuse done" || return 1
    assert_eq "$(printf 'cs -group job-close: these paths changed after read job studio/%s started:\n  .env\n  .github/ci.yml\n  .gitignore\nError: job studio/%s cannot close as done, as a read job changes nothing; undo those changes, or close it as failed or abandoned' "$id" "$id")" \
        "$out" "the refusal lists them" || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    git -C "$root" checkout -q -- .gitignore .github/ci.yml || return 1
    rm -f "$root/.env"

    id=$(_in_group studio job-new --member game --mode write --write .github/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    printf 'more\n' >> "$root/.github/ci.yml"
    sha=$(cd "$CS_SESSIONS_ROOT/game" && printf '.github/ci.yml\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "CI" --job "studio/$id") || return 1
    assert_eq ".github/ci.yml" "$(git -C "$root" diff-tree -r --no-commit-id --name-only "$sha")" "the commit holds the named path" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the write job closes as done" || return 1
}

# With the sessions root at a repository's top, only the names cs makes
# there leave the job machinery: a user's .landing-page/ and
# .retire-notes.md (and a name that only looks like cs's, its pid empty)
# are changed paths, while the folders /finish sets aside
# (.landing-<worktree>.<pid>, .retire-<worktree>.<pid>), index.md and .voice
# are cs's. A write set that names one of cs's records is refused, saying
# cs keeps it; one that names the user's .landing-page/ commits there.
test_only_the_names_cs_makes_at_a_sessions_root_at_a_repositorys_top_are_cs_records() {
    local root="$TEST_TMPDIR/top" id out rc=0 sha w
    _repo_with_a_commit "$root" || return 1
    mkdir -p "$root/.landing-page" "$root/.voice"
    printf 'home\n' > "$root/index.md"
    printf 'page\n' > "$root/.landing-page/a.html"
    printf 'notes\n' > "$root/.retire-notes.md"
    printf 'mine\n' > "$root/.voice/mine.txt"
    git -C "$root" add index.md .landing-page/a.html .retire-notes.md .voice/mine.txt \
        && git -C "$root" commit -q -m "user files" || return 1
    export CS_SESSIONS_ROOT="$root"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    for w in index.md .landing-page/a.html .retire-notes.md .voice/mine.txt; do
        printf 'changed\n' >> "$root/$w"
    done
    mkdir -p "$root/.landing-feat.4242" "$root/.retire-feat.4243" "$root/.landing-feat.4244."
    printf 'user\n' > "$root/.landing-feat.4244./z.txt"
    printf 'aside\n' > "$root/.landing-feat.4242/x.txt"
    printf 'aside\n' > "$root/.retire-feat.4243/y.txt"
    out=$(_in_group studio job-close "$id" --as "done" 2>&1) || rc=$?
    assert_eq "1" "$rc" "the user's files refuse done" || return 1
    assert_eq "$(printf 'cs -group job-close: these paths changed after read job studio/%s started:\n  .landing-feat.4244./z.txt\n  .landing-page/a.html\n  .retire-notes.md\nError: job studio/%s cannot close as done, as a read job changes nothing; undo those changes, or close it as failed or abandoned' "$id" "$id")" \
        "$out" "the refusal lists the user's files alone" || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    git -C "$root" checkout -q -- index.md .landing-page/a.html .retire-notes.md .voice/mine.txt || return 1

    for w in index.md .voice/ .voice/mine.txt .landing-feat.4242/x.txt; do
        rc=0
        out=$(_in_group studio job-new --member game --mode write --write "$w" --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
        assert_eq "1" "$rc" "a write set naming $w exits 1" || return 1
        assert_eq "Error: cs -group job-new: $w lies in a record cs keeps under the sessions root ($root), which a job never commits" \
            "$out" "the refusal says cs keeps $w" || return 1
    done
    assert_eq "$id" "$(ls "$CS_SESSIONS_ROOT/studio/.cs/local/jobs")" "no job made but the closed one" || return 1
    id=$(_in_group studio job-new --member game --mode write --write .landing-page/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    printf 'more\n' >> "$root/.landing-page/a.html"
    sha=$(cd "$CS_SESSIONS_ROOT/game" && printf '.landing-page/a.html\0' \
        | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Page" --job "studio/$id") || return 1
    assert_eq ".landing-page/a.html" "$(git -C "$root" diff-tree -r --no-commit-id --name-only "$sha")" "the commit holds the user's file" || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done\ncommit: %s' "$sha")" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the write job closes as done" || return 1
}

# With the sessions root at a repository's top, a write set that names a
# record cs keeps there through a link (lnk/index.md, lnk a link to the
# root), or, on a volume that ignores letter case, in another case
# (INDEX.md, .VOICE/), names that record, told by identity, and is refused
# as one naming it by its own name is; the user's own link to a record,
# named as the link itself, is the user's file and is no record of cs's,
# while the same link named as a folder (cfg/) names the record.
test_job_new_refuses_a_record_cs_keeps_named_through_a_link_or_another_case() {
    local root="$TEST_TMPDIR/top" w out rc id
    _repo_with_a_commit "$root" || return 1
    mkdir -p "$root/.voice"
    printf 'home\n' > "$root/index.md"
    printf 'mine\n' > "$root/.voice/mine.txt"
    ln -s . "$root/lnk"
    ln -s .voice "$root/cfg"
    git -C "$root" add index.md .voice/mine.txt lnk cfg \
        && git -C "$root" commit -q -m "user files" || return 1
    export CS_SESSIONS_ROOT="$root"
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    set -- lnk/index.md lnk/.voice/ lnk/.voice/mine.txt cfg/ cfg/mine.txt
    if [ -e "$root/INDEX.md" ]; then
        set -- "$@" INDEX.md .VOICE/ .VOICE/mine.txt
    fi
    for w in "$@"; do
        rc=0
        out=$(_in_group studio job-new --member game --mode write --write "$w" --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
        assert_eq "1" "$rc" "a write set naming $w exits 1" || return 1
        assert_eq "Error: cs -group job-new: $w lies in a record cs keeps under the sessions root ($root), which a job never commits" \
            "$out" "the refusal says cs keeps $w" || return 1
    done
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/studio/.cs/local/jobs" 2> /dev/null)" "no job made" || return 1
    id=$(_in_group studio job-new --member game --mode write --write cfg --self --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
}

# A copy of a claim folder under a name that is no checkout key holds no
# claim: no reader of the claims reads it, so the close releases the job's
# own claim alone, and another group's job on the checkout goes ahead.
test_a_claim_folder_under_a_name_that_is_no_key_holds_nothing() {
    local game id claim out
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    claim=$(_claim_dir "$game")
    cp -R "$claim" "$claim.bak"
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || return 1
    assert_eq "studio: job $id closed as abandoned." "$out" "the close releases one claim" || return 1
    assert_not_exists "$claim" "the job's claim is released" || return 1
    _in_group band job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md" > /dev/null || return 1
}

# A claim under another key that cs cannot read may hold the checkout: a
# job-new on it refuses, naming the claim file or the claim folder it cannot
# read, and publishes no second claim beside it.
test_job_new_refuses_beside_a_claim_under_another_key_it_cannot_read() {
    local game id moved out rc bad
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    moved="$CS_SESSIONS_ROOT/.checkouts/1-1"
    mv "$(_claim_dir "$game")" "$moved"
    chmod 000 "$moved/claim"
    if [ -r "$moved/claim" ]; then
        chmod 644 "$moved/claim"
        SKIP_REASON="this user reads a file with no read permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    for bad in "$moved/claim" "$moved"; do
        chmod 000 "$bad"
        rc=0
        out=$(_in_group band job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
        chmod u+rwx "$bad"
        assert_eq "1" "$rc" "job-new exits 1 beside $bad" || return 1
        assert_eq "$(printf 'Error: cs cannot read the claims, as %s cannot be read, so it cannot tell whether one holds %s; it publishes no claim\nError: cs -group job-new: no job made' "$bad" "$game")" \
            "$out" "job-new names $bad" || return 1
        assert_not_exists "$(_claim_dir "$game")" "no second claim" || return 1
        assert_eq "" "$(ls "$CS_SESSIONS_ROOT/band/.cs/local/jobs")" "no job made" || return 1
    done
    chmod 644 "$moved/claim"
    assert_eq "$(printf 'group: studio\njob: %s\nmember: game\npath: %s' "$id" "$game")" "$(cat "$moved/claim")" "the claim stays" || return 1
}

# A helper's lock file that exists but cs cannot open is a lock cs cannot
# judge, as a call that opened it earlier may hold it: the close refuses,
# naming the file and the OS error, and the job stays open. A folder where
# the lock file goes is refused the same way; once the lock file is one cs
# can open, the close goes ahead.
test_job_close_refuses_over_a_helpers_lock_it_cannot_open() {
    local game id lock out rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    lock="$game/.git/cs-commit-paths.lock"
    : > "$lock"
    chmod 000 "$lock"
    if { : < "$lock"; } 2> /dev/null; then
        chmod 644 "$lock"
        SKIP_REASON="this user reads a file with no read permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    rc=0
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
    chmod 644 "$lock"
    assert_eq "1" "$rc" "the close exits 1 over a lock file it cannot open" || return 1
    assert_eq "Error: cs -group job-close: cs cannot open $lock in game's checkout (Permission denied), so it cannot tell whether a cs -commit-paths call holds it; job studio/$id stays open" \
        "$out" "the close names the file and the OS error" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome" "the job stays open" || return 1
    rm -f "$lock"
    mkdir "$lock"
    rc=0
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
    rmdir "$lock"
    assert_eq "1" "$rc" "the close exits 1 over a folder where the lock goes" || return 1
    assert_eq "$(printf "cs: cannot lock %s: not a regular file\nError: cs -group job-close: %s in game's checkout is no regular file, so cs cannot tell whether a cs -commit-paths call holds it; job studio/%s stays open" "$lock" "$lock" "$id")" \
        "$out" "the close says the lock is no regular file" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome" "the job stays open" || return 1
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
}

# A link where the helper's lock file goes is no lock file: the close's
# probe follows no link and makes nothing through it, and the close refuses
# saying it is a link, whether it leads to a file that is not there or into
# a folder that is not there; the job stays open.
test_job_close_refuses_a_link_where_the_helpers_lock_goes() {
    local game id lock target out rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    lock="$game/.git/cs-commit-paths.lock"
    for target in "$TEST_TMPDIR/elsewhere.txt" "$TEST_TMPDIR/nowhere/x"; do
        ln -s "$target" "$lock"
        rc=0
        out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
        rm -f "$lock"
        assert_eq "1" "$rc" "the close exits 1 over a link to $target" || return 1
        assert_eq "$(printf "cs: cannot lock %s: not a regular file\nError: cs -group job-close: %s in game's checkout is a link, not the helper's lock file, and cs follows no link there; job studio/%s stays open" "$lock" "$lock" "$id")" \
            "$out" "the close says the lock is a link" || return 1
        assert_not_exists "$target" "nothing is made through the link" || return 1
        assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome" "the job stays open" || return 1
    done
}

# A claim on the member's own checkout that cs cannot read leaves job-new
# unable to tell who writes there: it refuses in words, naming the claim
# folder, and makes no job.
test_job_new_names_a_claim_on_the_checkout_it_cannot_read() {
    local game id claim out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    create_test_session band > /dev/null
    _in_group band add game --consent no > /dev/null || return 1
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    chmod 000 "$claim/claim"
    if [ -r "$claim/claim" ]; then
        chmod 644 "$claim/claim"
        SKIP_REASON="this user reads a file with no read permission"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    out=$(_in_group band job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    chmod 644 "$claim/claim"
    assert_eq "1" "$rc" "job-new exits 1" || return 1
    assert_eq "Error: cs -group job-new: cs could not tell who writes in $game: the claim in $claim is unreadable or lacks a line" \
        "$out" "job-new names the claim folder in words" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/band/.cs/local/jobs" "no job made" || return 1
}

# A group studio with the members game, which said yes at /group add to
# being spawned with a job, and backend, which said no; both repositories
# with one commit.
_studio_with_consenting_game() {
    create_test_session studio > /dev/null
    create_test_session_with_git game > /dev/null
    create_test_session_with_git backend > /dev/null
    _in_group studio add game --consent yes > /dev/null && _in_group studio add backend --consent no > /dev/null
}

# cs -spawn --job from the group puts the job on line 2 of the seed, after
# a TAB, only for a member on the group's roster that consented and a job
# of that member that is open and holds its claim (job-send publishes it);
# a member that did not consent is refused
# with the message any session gets for handing work to an existing one,
# and a job of another member, an id of the wrong shape, an unattended
# run, a feature and a job with no brief are refused by name; none stages
# a seed or opens a window (architecture 5.4).
test_a_job_spawn_carries_its_job_on_seed_line_2_with_the_members_consent() {
    local id idb out rc seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tab=$'\t' args expected member job extra
    _studio_with_consenting_game || return 1
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    idb=$(_in_group studio job-new --member backend --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    for args in "backend|$idb" "game|$idb" "game|bad/id" "game@x|$id" "game|$id|--unattended" "game|$id|nobrief"; do
        case "$args" in
            "backend|"*) expected="Error: session studio cannot hand work to the existing session backend; send it as task mail for backend's user to accept: cs -msg backend --kind task \"<task>\"" ;;
            "game|$idb") expected="Error: job studio/$idb is for backend, not game" ;;
            *"|bad/id") expected="Error: cs -spawn --job: bad/id is not a job id" ;;
            "game@x|"*) expected="Error: cs -spawn --job: game@x is a feature; a job goes to a base session on the group's roster" ;;
            *"|--unattended") expected="Error: cs -spawn --job: a job is no unattended run; drop --unattended" ;;
            *"|nobrief") expected="Error: cs -spawn --job needs --brief <file>, the job's brief" ;;
        esac
        IFS='|' read -r member job extra <<< "$args"
        rc=0
        case "$extra" in
            nobrief) out=$(CLAUDE_SESSION_NAME=studio "$CS_BIN" -spawn "$member" --job "$job" --task t 2>&1) || rc=$? ;;
            --unattended) out=$(CLAUDE_SESSION_NAME=studio "$CS_BIN" -spawn "$member" --job "$job" --unattended --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$? ;;
            *) out=$(CLAUDE_SESSION_NAME=studio "$CS_BIN" -spawn "$member" --job "$job" --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$? ;;
        esac
        assert_eq "1" "$rc" "cs -spawn $args exits 1: $out" || return 1
        assert_eq "$expected" "$out" "cs -spawn $args says why" || return 1
        assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn" 2> /dev/null)" "cs -spawn $args stages no seed" || return 1
        assert_not_exists "$FAKE_TMUX_DIR/log" "cs -spawn $args opens no window" || return 1
    done
    rc=0
    out=$(CLAUDE_SESSION_NAME=studio "$CS_BIN" -spawn game --job "$id" --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq "1|Error: cs -spawn --job: job studio/$id holds no claim on game's checkout; send it with cs -group job-send $id inside studio" \
        "$rc|$out" "a job with no claim on the member is refused, as its window could not take it" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn" 2> /dev/null)" "and stages no seed" || return 1
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    assert_eq "studio${tab}$id" "$(sed -n 2p "$seed")" "line 2 is the spawner, a TAB and the job" || return 1
    assert_eq "--- cs-spawn-brief ---" "$(sed -n 3p "$seed")" "the brief marker follows" || return 1
    assert_eq "$(cat "$TEST_TMPDIR/brief.md")" "$(sed -n '4,$p' "$seed")" "the brief rides in the seed" || return 1
    assert_file_contains "$FAKE_TMUX_DIR/log" "'CS_SPAWN_TOKEN=$(sed -n 1p "$seed")'" "the window carries the seed's token" || return 1
}

# job-send to a member that is closed and said yes to being spawned with a
# job: the group publishes the job's claim on the member's checkout, stages
# a seed whose line 2 is the group, a TAB and the job, opens the member's
# window, and records the send in sent, its token the seed's; the job is
# then sent, by spawn. A plain cs -spawn of the member over that claim is
# refused before it stages anything (design test 3, first half).
test_job_send_spawns_a_consenting_closed_member_over_the_jobs_claim() {
    local id game claim seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tab=$'\t' tok out rc=0 before after at
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    before=$(date +%s)
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    after=$(date +%s)
    claim=$(_claim_dir "$game")
    assert_eq "$(printf 'group: studio\njob: %s\nmember: game\npath: %s' "$id" "$game")" "$(cat "$claim/claim")" "the job's claim is published" || return 1
    assert_not_exists "$claim/taken" "nobody has taken it yet" || return 1
    assert_eq "studio${tab}$id" "$(sed -n 2p "$seed")" "the seed carries the job" || return 1
    tok=$(sed -n 1p "$seed")
    at=$(cut -f 1 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent")
    [ "$at" -ge "$before" ] && [ "$at" -le "$after" ] || { echo "  FAIL: the send's time $at is not between $before and $after"; return 1; }
    assert_eq "$at${tab}spawn${tab}$tok" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent")" "sent records the spawn and its token" || return 1
    assert_file_contains "$FAKE_TMUX_DIR/log" "'CS_SPAWN_TOKEN=$tok'" "the member's window is opened" || return 1
    assert_eq "$(printf '%s\037game\037sent\037spawn\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is sent, by spawn" || return 1
    out=$(env -u CLAUDE_SESSION_NAME "$CS_BIN" -spawn game --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "a plain spawn over the claim exits 1" || return 1
    assert_eq "Error: Session game's checkout is held by job studio/$id; it takes no other spawn until that job is closed (/job list in studio)" "$out" "and names the job" || return 1
    assert_eq "studio${tab}$id" "$(sed -n 2p "$seed")" "the job's seed stays as it was" || return 1
}

# The window job-send opened takes the job with no question: the launch
# writes taken (route spawn, by the member) before the brief, delivers the
# brief, and the gate then writes the snapshot, head and branch of the
# member's checkout; claude starts kicked with the brief (design test 3,
# first half).
test_a_spawned_members_window_takes_its_job_and_writes_the_snapshot() {
    local id game claim seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tok out
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    tok=$(sed -n 1p "$seed")
    printf 'mine\n' > "$game/notes.txt"
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    claim=$(_claim_dir "$game")
    assert_eq "route: spawn" "$(sed -n 1p "$claim/taken")" "taken by the spawn route" || return 1
    assert_eq "session: game" "$(sed -n 2p "$claim/taken")" "by the member's own session" || return 1
    assert_eq "$(git -C "$game" status --porcelain=v1 -uall --no-renames | grep -v ' \.cs/')" "$(tr '\0' '\n' < "$claim/snapshot")" \
        "the snapshot is the checkout's status as the open left it, .cs/ left out" || return 1
    assert_eq "1" "$(tr '\0' '\n' < "$claim/snapshot" | grep -c -x '?? notes.txt')" "the user's file is in it" || return 1
    assert_eq "$(git -C "$game" rev-parse HEAD)" "$(cat "$claim/head")" "head is the commit HEAD names" || return 1
    assert_eq "$(git -C "$game" symbolic-ref HEAD)" "$(cat "$claim/branch")" "branch is the ref HEAD names" || return 1
    cmp -s "$TEST_TMPDIR/brief.md" "$game/.cs/brief.md" || { echo "  FAIL: .cs/brief.md is not the job's brief"; return 1; }
    assert_not_exists "$seed" "the seed is spent" || return 1
    assert_output_not_contains "$out" "Open it anyway" "no question" || return 1
    assert_eq "Spawned by studio. Your brief is .cs/brief.md: read it first. Then begin. Send results with: cs -msg studio -k result \"...\"" \
        "$(_argv | tail -n 1)" "claude starts kicked with the brief" || return 1
    assert_eq "$(printf '%s\037game\037taken\037spawn\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is taken" || return 1
    cp "$claim/snapshot" "$TEST_TMPDIR/snapshot-first"
    mkdir -p "$game/art" && printf 'sky\n' > "$game/art/sky.txt"
    out=$(CS_UNATTENDED=1 "$CS_BIN" game <<< "" 2>&1) || { printf '%s\n' "$out"; return 1; }
    cmp -s "$TEST_TMPDIR/snapshot-first" "$claim/snapshot" || { echo "  FAIL: the taker's reopen rewrote the snapshot"; return 1; }
}

# A job's seed whose job is over by the time it is opened (closed, or its
# group no session) is dropped with one line, and the open goes on with no
# brief and no take; a seed whose job is another member's, whose job is no
# job id, or whose job its group, still a session, has no record of, stops
# the open and stays staged (architecture 9.16).
test_a_seed_whose_job_is_over_is_dropped_and_a_wrong_one_stops_the_open() {
    local id idb game seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tok out rc tab=$'\t' line2 expected
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    tok=$(sed -n 1p "$seed")
    _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "Spawn seed for job studio/$id dropped: it is closed as abandoned; game opens without its brief" \
        "$(printf '%s\n' "$out" | grep -F 'dropped')" "one line names the job and its outcome" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn")" "the seed is gone, not set aside" || return 1
    assert_not_exists "$game/.cs/brief.md" "no brief" || return 1
    assert_not_exists "$(_claim_dir "$game")" "no take" || return 1
    assert_not_exists "$game/.cs/local/spawned-by" "no report-back wiring" || return 1
    assert_output_not_contains "$(_argv | tail -n 1)" "Spawned by" "claude starts with no kick" || return 1

    idb=$(_in_group studio job-new --member backend --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    for line2 in "studio${tab}$idb" "studio${tab}bad/id" "studio${tab}1765000000-1-1" "gone${tab}$idb"; do
        mkdir -p "$CS_SESSIONS_ROOT/.spawn"
        printf '%s\n%s\n%s\n%s' "$tok" "$line2" "--- cs-spawn-brief ---" "brief" > "$seed"
        rc=0
        out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game <<< "" 2>&1) || rc=$?
        case "$line2" in
            gone*)
                assert_eq "0" "$rc" "a seed of a group that is no session is dropped: $out" || return 1
                assert_eq "Spawn seed for job gone/$idb dropped: gone is no session; game opens without its brief" \
                    "$(printf '%s\n' "$out" | grep -F 'dropped')" "one line says the group is gone" || return 1
                assert_not_exists "$seed" "the seed is gone" || return 1
                continue
                ;;
            *bad/id) expected="Error: Spawn seed $seed names a job that is no job id: bad/id (seed kept; remove it with rm '$seed', then re-open the session)" ;;
            *1765000000-1-1) expected="$(printf 'Error: job studio/1765000000-1-1: studio has no such job\nError: Spawn seed %s: job studio/1765000000-1-1 cannot be taken here (seed kept)' "$seed")" ;;
            *) expected="$(printf 'Error: job studio/%s is for backend, not game\nError: Spawn seed %s: job studio/%s cannot be taken here (seed kept)' "$idb" "$seed" "$idb")" ;;
        esac
        assert_eq "1" "$rc" "the open over $line2 exits 1" || return 1
        assert_eq "$expected" "$(printf '%s\n' "$out" | grep -F 'Error:')" "the open over $line2 says why" || return 1
        assert_eq "$line2" "$(sed -n 2p "$seed")" "the seed over $line2 stays staged" || return 1
        assert_not_exists "$game/.cs/brief.md" "no brief over $line2" || return 1
        assert_not_exists "$(_claim_dir "$game")" "no take over $line2" || return 1
        rm -f "$seed"
    done
}

# cs <args> on a terminal: the checkout gate reads a keypress from a tty,
# never from redirected stdin, so cs runs on a pty and <keys> are typed once
# the question appears (or after 8 s when it never does). Prints what the
# terminal showed, CRLF folded, with the terminal's escape sequences taken
# out; exits as cs did.
_cs_on_tty() {  # keys, cs args...
    local keys="$1"
    shift
    python3 - "$keys" "$CS_BIN" "$@" << 'PY'
import os, pty, re, select, sys, time
keys = sys.argv[1].encode()
cmd = sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
out = b""
sent = False
start = time.time()
while True:
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready:
        try:
            data = os.read(fd, 65536)
        except OSError:
            break
        if not data:
            break
        out += data
    if not sent and (b"[y/N]" in out or time.time() - start > 8):
        if keys:
            os.write(fd, keys)
        sent = True
    if time.time() - start > 30:
        os.killpg(pid, 9)
        break
_, status = os.waitpid(pid, 0)
out = re.sub(rb"\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b\[[0-9;?]*[A-Za-z]", b"", out)
sys.stdout.buffer.write(out.replace(b"\r\n", b"\n"))
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
PY
}

# An open of a member whose checkout a job holds, other than the job's own
# taker's, asks on a terminal whether to open it anyway (ruling 5): n, or
# any key but y, refuses and starts no claude; with no terminal, and under
# CS_UNATTENDED (every window cs opens) even on a terminal where y is
# typed, it refuses without asking. Nothing is written to the claim.
test_the_checkout_gate_refuses_an_open_of_a_member_a_job_holds() {
    local game id claim held out rc
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    held="game's checkout is held by job studio/$id (game)"
    rc=0
    out=$(CS_UNATTENDED=1 _cs_on_tty y game) || rc=$?
    assert_eq "1" "$rc" "an unattended open exits 1: $out" || return 1
    assert_eq "Error: $held; an open nobody sits at asks no question, so cs does not open it" \
        "$(printf '%s\n' "$out" | grep -F 'Error:')" "it refuses without asking, though y was typed" || return 1
    assert_output_not_contains "$out" "Open it anyway" "no question" || return 1
    rc=0
    out=$("$CS_BIN" game < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "an open with no terminal exits 1: $out" || return 1
    assert_eq "Error: $held; open it on a terminal to be asked whether to open it anyway" \
        "$(printf '%s\n' "$out" | grep -F 'Error:')" "it says where it would ask" || return 1
    rc=0
    out=$(_cs_on_tty n game) || rc=$?
    assert_eq "1" "$rc" "n on a terminal exits 1: $out" || return 1
    assert_eq "1" "$(printf '%s\n' "$out" | grep -c -F "$held. Open it anyway? [y/N]")" "the question names the job" || return 1
    assert_eq "Error: $held; not opened" "$(printf '%s\n' "$out" | grep -F 'Error:')" "n refuses" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "claude never started" || return 1
    assert_not_exists "$claim/shared" "nothing is shared" || return 1
    assert_not_exists "$game/.cs/session.lock" "the open let its lock go" || return 1
}

# y opens the member and records in the claim that the session shares the
# checkout; the helper then refuses the job's commit unless
# --accept-shared, and the close says done-unverified (ruling 5).
test_the_checkout_gate_shares_the_checkout_on_y() {
    local game id claim out before after line sha rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md") || return 1
    claim=$(_claim_dir "$game")
    before=$(date +%s)
    out=$(_cs_on_tty y game) || { printf '%s\n' "$out"; return 1; }
    after=$(date +%s)
    assert_file_exists "$TEST_TMPDIR/argv" "claude started" || return 1
    line=$(cat "$claim/shared")
    [ "${line% *}" = game ] && [ "${line##* }" -ge "$before" ] && [ "${line##* }" -le "$after" ] \
        || { echo "  FAIL: shared is '$line', not game and a time between $before and $after"; return 1; }
    mkdir -p "$game/art" && printf 'sky\n' > "$game/art/sky.txt"
    out=$(cd "$game" && printf 'art/sky.txt\0' | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Paint the sky" --job "studio/$id" 2>&1) || rc=$?
    assert_eq "1" "$rc" "the helper refuses without --accept-shared: $out" || return 1
    assert_eq "Error: another session was let into the checkout while job studio/$id holds it ($claim/shared); nothing committed. Pass --accept-shared only on the user's word: the job then closes as done-unverified" \
        "$out" "and says the checkout was shared" || return 1
    sha=$(cd "$game" && printf 'art/sky.txt\0' | CLAUDE_SESSION_NAME=studio "$CS_BIN" -commit-paths -m "Paint the sky" --job "studio/$id" --accept-shared) || return 1
    _in_group studio job-close "$id" --as "done" > /dev/null || return 1
    assert_eq "$(printf 'outcome: done-unverified\nreason: the checkout was shared with session game at %s\ncommit: %s\nshared: %s' "${line##* }" "$sha" "$line")" \
        "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the close says done-unverified" || return 1
}

# Every file, folder and link of <folder> but its .git, by name, with the
# checksum of each file, and the status git gives the checkout.
_folder_as_it_is() {  # folder
    (cd "$1" && find . -path ./.git -prune -o -print | env LC_ALL=C sort \
        && find . -path ./.git -prune -o -type f -exec cksum {} + | env LC_ALL=C sort \
        && git status --porcelain=v1 -uall --no-renames)
}

# Every path under <folder> and the checksum of each file in it, for a
# folder that is no git checkout.
_files_as_they_are() {  # folder
    (cd "$1" && find . -print | env LC_ALL=C sort \
        && find . -type f -exec cksum {} + | env LC_ALL=C sort)
}

# An open the checkout gate refuses writes nothing in the member: the
# refusal comes before the open's own writes (the .gitignore rules and
# .gitattributes a first open adds, its records under .cs/, its lock), so a
# read job on a member this cs never opened still closes as done after an
# unattended open, an open with no terminal and an n on a terminal were
# each refused. An open that passes the gate writes both files as before.
test_an_open_the_checkout_gate_refuses_writes_nothing_in_the_member() {
    local game id before out rc mode
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode read --self --brief "$TEST_TMPDIR/brief.md") || return 1
    before=$(_folder_as_it_is "$game")
    for mode in unattended no-terminal n; do
        rc=0
        case "$mode" in
            unattended) out=$(CS_UNATTENDED=1 _cs_on_tty y game) || rc=$? ;;
            no-terminal) out=$("$CS_BIN" game < /dev/null 2>&1) || rc=$? ;;
            n) out=$(_cs_on_tty n game) || rc=$? ;;
        esac
        assert_eq "1" "$rc" "the $mode open is refused: $out" || return 1
        assert_eq "1" "$(printf '%s\n' "$out" | grep -c -F "Error: game's checkout is held by job studio/$id (game)")" "the $mode open names the job: $out" || return 1
        assert_eq "$before" "$(_folder_as_it_is "$game")" "the refused $mode open wrote nothing in game" || return 1
    done
    assert_not_exists "$TEST_TMPDIR/argv" "claude never started" || return 1
    out=$(_in_group studio job-close "$id" --as "done" 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "outcome: done" "$(sed -n 1p "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/outcome")" "the read job closes as done" || return 1
    out=$("$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf ' M .gitignore\n?? .gitattributes')" "$(git -C "$game" status --porcelain=v1 -uall --no-renames -- .gitignore .gitattributes)" \
        "an open that passes the gate writes .gitignore and .gitattributes" || return 1
}

# A hand open of a member whose job's seed is staged and not yet taken is
# asked about the held checkout first, before the open writes anything, and
# then about the seed: taking the seed takes the job, so the session is the
# job's taker and nothing records it as sharing the checkout.
test_a_hand_open_that_takes_the_jobs_seed_shares_nothing() {
    local id game claim seed="$CS_SESSIONS_ROOT/.spawn/game.seed" out gate_at seed_at
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    out=$(_cs_on_tty yy game) || { printf '%s\n' "$out"; return 1; }
    gate_at=$(printf '%s\n' "$out" | grep -n -F "game's checkout is held by job studio/$id (game). Open it anyway? [y/N]" | cut -d : -f 1)
    seed_at=$(printf '%s\n' "$out" | grep -n -F "Take the seed? [Y/n]" | cut -d : -f 1)
    [ -n "$gate_at" ] && [ -n "$seed_at" ] && [ "$gate_at" -lt "$seed_at" ] \
        || { echo "  FAIL: the held checkout is not asked about before the seed (lines '$gate_at', '$seed_at'): $out"; return 1; }
    claim=$(_claim_dir "$game")
    assert_eq "route: spawn|session: game" "$(sed -n 1p "$claim/taken")|$(sed -n 2p "$claim/taken")" "the hand open took the job with the seed" || return 1
    assert_not_exists "$claim/shared" "the taker is not recorded as sharing the checkout" || return 1
    assert_file_exists "$claim/snapshot" "the taker's snapshot is written" || return 1
    assert_not_exists "$seed" "the seed is spent" || return 1
    cmp -s "$TEST_TMPDIR/brief.md" "$game/.cs/brief.md" || { echo "  FAIL: the brief was not delivered"; return 1; }
}

# cs <member> --remote over a job's claim meets the same question before
# it serves: n refuses and remote-control never starts.
test_the_checkout_gate_asks_before_a_remote_serve() {
    local game id out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    out=$(_cs_on_tty n game --remote) || rc=$?
    assert_eq "1" "$rc" "the remote open exits 1: $out" || return 1
    assert_eq "1" "$(printf '%s\n' "$out" | grep -c -F "game's checkout is held by job studio/$id (game). Open it anyway? [y/N]")" "the question is asked" || return 1
    assert_eq "Error: game's checkout is held by job studio/$id (game); not opened" "$(printf '%s\n' "$out" | grep -F 'Error:')" "n refuses" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "remote-control never started" || return 1
}

# A stale claim on the member's checkout holds nothing (ruling 13): the open
# names it and how to remove it, once, and goes on; a claim cs cannot read
# refuses the open, naming the claim folder.
test_the_checkout_gate_names_a_stale_claim_and_refuses_a_broken_one() {
    local game id claim out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    mv "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id" "$TEST_TMPDIR/job-aside"
    out=$("$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "The claim of job studio/$id on game's checkout is stale (its job folder is gone); remove it with: rm -r '$claim'" \
        "$(printf '%s\n' "$out" | grep -F 'is stale')" "one line names the stale claim" || return 1
    assert_file_exists "$TEST_TMPDIR/argv" "claude started" || return 1
    rm -f "$TEST_TMPDIR/argv"
    mv "$TEST_TMPDIR/job-aside" "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id"
    printf 'group: studio\n' > "$claim/claim"
    out=$("$CS_BIN" game < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "an open over a broken claim exits 1: $out" || return 1
    assert_eq "Error: cs could not tell whether a job holds game's checkout: the claim in $claim is unreadable or lacks a line" \
        "$(printf '%s\n' "$out" | grep -F 'Error:')" "the refusal names the claim folder" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "claude never started" || return 1
}

# job-send to a member that runs (here seen by ps alone, with no lock), or
# that never said yes to being spawned with a job, sends the job as task
# mail: from the group, carrying the job, with the one-line body that names
# the brief, the helper and the report; sent records the mail's id, and the
# job is sent, by mail. No claim is published and no seed staged until the
# member's user accepts it; a plain spawn of the running member is refused
# as live (architecture 4.6, 5.7; design test 4).
test_job_send_mails_a_running_or_unconsenting_member() {
    local id idb game doc tab=$'\t' out rc=0 at mid member j
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    idb=$(_in_group studio job-new --member backend --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    printf '%s\n' "claude --name game" > "$TEST_TMPDIR/ps-lines"
    for member in game backend; do
        j="$id"
        [ "$member" = game ] || j="$idb"
        out=$(_in_group studio job-send "$j" 2>&1) || { printf '%s\n' "$out"; return 1; }
        doc=$(cat "$CS_SESSIONS_ROOT/$member/.cs/local/mail/new"/*.json)
        mid=$(printf '%s' "$doc" | jq -r .id)
        assert_eq "studio|$member|task|$j" "$(printf '%s' "$doc" | jq -r '[.from, .to, .kind, .job] | join("|")')" "the mail to $member is the group's task, carrying the job" || return 1
        assert_eq "Job studio/$j: read the brief at $CS_SESSIONS_ROOT/studio/.cs/local/jobs/$j/brief.md, change only its write set, commit only with cs -commit-paths --job studio/$j, then report with cs -msg studio -k result \"$j: <what landed>\"" \
            "$(printf '%s' "$doc" | jq -r .body)" "the body names the brief, the helper and the report" || return 1
        at=$(cut -f 1 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$j/sent")
        assert_eq "$at${tab}mail${tab}$mid" "$(cat "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$j/sent")" "sent records the mail's id" || return 1
        assert_not_exists "$(_claim_dir "$CS_SESSIONS_ROOT/$member")" "no claim on $member until it is accepted" || return 1
        assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn" 2> /dev/null)" "no seed for $member" || return 1
    done
    assert_eq "$(printf '%s\037game\037sent\037mail\037-\n%s\037backend\037sent\037mail\037-' "$id" "$idb" | env LC_ALL=C sort)" \
        "$(_in_group studio jobs --porcelain | env LC_ALL=C sort)" "both jobs are sent, by mail" || return 1
    out=$(env -u CLAUDE_SESSION_NAME "$CS_BIN" -spawn game --task t 2>&1) || rc=$?
    assert_eq "1|Error: Session game is already live" "$rc|$out" "a plain spawn of the running member is refused as live" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "and opens no window" || return 1
}

# Codex takes no mail, so a job for a member open in Codex alone would wait
# there unread; with a claude beside it the job goes by mail as ever.
test_job_send_refuses_a_member_open_in_codex_alone() {
    local id holder out rc=0 game="$CS_SESSIONS_ROOT/game"
    _studio_with_consenting_game || return 1
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    mkdir -p "$game/.cs/local"
    sleep 120 > /dev/null 2>&1 &
    holder=$!
    echo "$holder" > "$game/.cs/local/codex.lock"
    out=$(_in_group studio job-send "$id" 2>&1) || rc=$?
    assert_eq "1:Error: cs -group job-send: game is open in Codex alone, which takes no job. Open it in Claude Code beside it (cs game), or close Codex there; job $id is not sent" \
        "$rc:$out" "the refusal" || { kill "$holder"; return 1; }
    assert_not_exists "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent" "the job stays unsent" || { kill "$holder"; return 1; }
    assert_eq "" "$(find "$game/.cs/local/mail/new" "$CS_SESSIONS_ROOT/.spawn" -type f 2> /dev/null)" "no mail and no seed" || { kill "$holder"; return 1; }
    printf '%s\n' "claude --name game" > "$TEST_TMPDIR/ps-lines"
    _in_group studio job-send "$id" > /dev/null 2>&1
    kill "$holder" 2> /dev/null
    assert_eq "mail" "$(cut -f 2 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent")" "with claude there, it is sent by mail" || return 1
}

# Only job-send puts a job on a mail: cs -msg, with _MAIL_JOB_ID in its
# environment, sends a plain task (architecture 5.7).
test_cs_msg_never_takes_a_job_from_the_environment() {
    _studio_with_consenting_game || return 1
    _MAIL_JOB_ID=1765000000-4242-17 CLAUDE_SESSION_NAME=studio "$CS_BIN" -msg game -k task "paint the sky" > /dev/null 2>&1 || return 1
    assert_eq "studio|task|paint the sky|false" \
        "$(jq -r '[.from, .kind, .body, has("job")] | map(tostring) | join("|")' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new"/*.json)" \
        "the mail carries no job" || return 1
}

# The member's user accepts the job mail on a terminal: the accept checks
# the job, publishes its claim, takes it by the mail route for the member
# and queues the task; into a running member (seen by ps alone) it writes
# the snapshot too, while into a closed one it leaves the snapshot to the
# gate at the next open. The claim then holds the closed member's checkout
# against a coordinator edit job (architecture 5.7; design test 4).
test_accepting_job_mail_takes_the_job_before_it_queues_the_task() {
    local id idb game backend claim mid out rc=0
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    backend="$CS_SESSIONS_ROOT/backend"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    printf '%s\n' "claude --name game" > "$TEST_TMPDIR/ps-lines"
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    mid=$(jq -r .id "$game/.cs/local/mail/new"/*.json)
    out=$(env -u CLAUDE_SESSION_NAME "$CS_BIN" game -queue accept "$mid" 2>&1) || { printf '%s\n' "$out"; return 1; }
    claim=$(_claim_dir "$game")
    assert_eq "$(printf 'group: studio\njob: %s\nmember: game\npath: %s' "$id" "$game")" "$(cat "$claim/claim")" "the accept publishes the job's claim" || return 1
    assert_eq "route: mail|session: game" "$(sed -n 1p "$claim/taken")|$(sed -n 2p "$claim/taken")" "and takes it by mail, for game" || return 1
    assert_eq "$(git -C "$game" rev-parse HEAD)" "$(cat "$claim/head")" "the running member's snapshot is written: head" || return 1
    assert_file_exists "$claim/snapshot" "the running member's snapshot is written" || return 1
    assert_eq "$(jq -r .body "$game/.cs/local/mail/cur"/*.json)" "$(cat "$game/.cs/local/queue"/*)" "the task is queued as mailed" || return 1
    assert_eq "$(printf '%s\037game\037taken\037mail\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is taken, by mail" || return 1

    : > "$TEST_TMPDIR/ps-lines"
    idb=$(_in_group studio job-new --member backend --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-send "$idb" > /dev/null 2>&1 || return 1
    mid=$(jq -r .id "$backend/.cs/local/mail/new"/*.json)
    out=$(env -u CLAUDE_SESSION_NAME "$CS_BIN" backend -queue accept "$mid" 2>&1) || { printf '%s\n' "$out"; return 1; }
    claim=$(_claim_dir "$backend")
    assert_eq "route: mail|session: backend" "$(sed -n 1p "$claim/taken")|$(sed -n 2p "$claim/taken")" "the closed member's job is taken" || return 1
    assert_not_exists "$claim/snapshot" "with no snapshot until the gate's open" || return 1
    out=$(_in_group studio job-new --member backend --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq "1|Error: cs -group job-new: backend's checkout is held by job studio/$idb; a coordinator edit job waits until that job is closed" \
        "$rc|$out" "a coordinator edit job on the closed member is refused" || return 1
}

# Mail a session writes by hand cannot take a job: one naming a closed job,
# a job of another member, a group that is no session, or no job id at all
# is refused by the accept with nothing queued, nothing recorded as
# accepted and no claim (architecture 5.7, chokepoint _job_check_takeable).
test_accepting_forged_job_mail_is_refused_with_nothing_queued() {
    local idc idb game n=0 from job expected out rc mail="$CS_SESSIONS_ROOT/game/.cs/local/mail/new"
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    idc=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-close "$idc" --as abandoned > /dev/null || return 1
    idb=$(_in_group studio job-new --member backend --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    mkdir -p "$mail"
    for from in "studio|$idc" "studio|$idb" "gone|$idb" "studio|../x"; do
        n=$((n + 1))
        job="${from#*|}"
        from="${from%%|*}"
        jq -cn --arg id "1765000000-4242-$n" --arg from "$from" --arg job "$job" \
            '{id:$id, ts:1765000000, thread:$id, in_reply_to:null, to:"game", from:$from, actor:"x", kind:"task", body:"paint", job:$job}' \
            > "$mail/1765000000-1765000000-4242-$n.json"
        case "$job" in
            "$idc") expected="Error: job studio/$idc is closed" ;;
            "$idb")
                if [ "$from" = gone ]; then
                    expected="Error: job gone/$idb: gone is not a session"
                else
                    expected="Error: job studio/$idb is for backend, not game"
                fi
                ;;
            *) expected="Error: message 1765000000-4242-$n names a job that is no job id: ../x; nothing queued" ;;
        esac
        case "$job" in
            ../x) ;;
            *) expected="$expected
Error: message 1765000000-4242-$n carries job $from/$job, which game cannot take; nothing queued" ;;
        esac
        rc=0
        out=$(env -u CLAUDE_SESSION_NAME "$CS_BIN" game -queue accept "1765000000-4242-$n" 2>&1) || rc=$?
        assert_eq "1" "$rc" "the accept of a mail from $from naming $job exits 1: $out" || return 1
        assert_eq "$expected" "$out" "and says why" || return 1
        assert_eq "" "$(ls -A "$game/.cs/local/queue" 2> /dev/null)" "nothing is queued" || return 1
        assert_not_exists "$game/.cs/local/queue.accepted" "nothing is recorded as accepted" || return 1
        assert_not_exists "$(_claim_dir "$game")" "no claim" || return 1
    done
}

# One job reaches a member by both routes, mail while it runs and a spawn
# once it is closed, and it is taken once: after an accept of the mail, the
# spawned window drops its seed with one line naming the job and the mail
# route, and opens with no brief, the queue holding the task once; a window
# that opened first leaves the mail's accept refused with nothing queued
# (design test 2, mail half; one take per job, set -C on taken).
test_a_job_sent_by_mail_and_by_spawn_is_taken_once() {
    local id game seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tok mid out rc claim
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    for order in mail-first spawn-first; do
        id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
        printf '%s\n' "claude --name game" > "$TEST_TMPDIR/ps-lines"
        _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
        mid=$(jq -r --arg id "$id" 'select(.job == $id) | .id' "$game/.cs/local/mail/new"/*.json)
        : > "$TEST_TMPDIR/ps-lines"
        _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
        tok=$(sed -n 1p "$seed")
        claim=$(_claim_dir "$game")
        rc=0
        if [ "$order" = mail-first ]; then
            env -u CLAUDE_SESSION_NAME "$CS_BIN" game -queue accept "$mid" > /dev/null 2>&1 || return 1
            cp "$claim/taken" "$TEST_TMPDIR/taken-by-mail"
            out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game <<< "" 2>&1) || rc=$?
            assert_eq "0" "$rc" "the spawned window over a job taken by mail opens: $out" || return 1
            assert_eq "Spawn seed for job studio/$id dropped: it is taken by mail, by session game; game opens without its brief" \
                "$(printf '%s\n' "$out" | grep -F 'dropped')" "one line names the job and the route that took it" || return 1
            assert_eq "" "$(printf '%s\n' "$out" | grep -F 'Error:')" "and nothing is refused" || return 1
            assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn")" "the seed is gone, not staged" || return 1
            assert_not_exists "$game/.cs/brief.md" "no brief" || return 1
            cmp -s "$TEST_TMPDIR/taken-by-mail" "$claim/taken" || { echo "  FAIL: the mail's take did not stand as written"; return 1; }
            assert_eq "route: mail" "$(sed -n 1p "$claim/taken")" "the mail's take stands" || return 1
            assert_eq "1" "$(ls -A "$game/.cs/local/queue" | wc -l | tr -d ' ')" "the queue holds the task once" || return 1
            assert_output_not_contains "$(_argv | tail -n 1)" "Spawned by" "claude starts with no kick" || return 1
            _in_group studio job-close "$id" --as abandoned > /dev/null || return 1
            rm -f "$game/.cs/local/queue"/*
        else
            out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game <<< "" 2>&1) || { printf '%s\n' "$out"; return 1; }
            out=$(env -u CLAUDE_SESSION_NAME "$CS_BIN" game -queue accept "$mid" 2>&1) || rc=$?
            assert_eq "1" "$rc" "the accept of the mail of a job the spawn took exits 1: $out" || return 1
            assert_eq "$(printf 'Error: job studio/%s is already taken (route spawn, by session game)\nError: message %s carries job studio/%s, which is not taken; nothing queued' "$id" "$mid" "$id")" \
                "$out" "it names the take that won" || return 1
            assert_eq "" "$(ls -A "$game/.cs/local/queue" 2> /dev/null)" "nothing is queued" || return 1
            assert_eq "1" "$(grep -c . "$game/.cs/local/queue.accepted")" "only the first round's accept is recorded" || return 1
            assert_eq "route: spawn" "$(sed -n 1p "$claim/taken")" "the spawn's take stands" || return 1
        fi
    done
}

# An accept that loses the take leaves the winner's claim alone. Between the
# accept's read of who writes in the checkout and its publish, the group
# sends the job again by spawn and the member's window takes it (run here
# from inside the accept's own ps scan): the accept is refused, and the
# window's claim, take, snapshot, head and branch stand, so the worker's
# commit for the job still lands.
test_an_accept_that_loses_the_take_keeps_the_winners_claim() {
    local id game claim mid out rc=0 sha
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    printf '%s\n' "claude --name game" > "$TEST_TMPDIR/ps-lines"
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    mid=$(jq -r .id "$game/.cs/local/mail/new"/*.json)
    : > "$TEST_TMPDIR/ps-lines"
    cat > "$TEST_TMPDIR/racing-ps" << PSSTUB
#!/bin/bash
for _arg in "\$@"; do
    case "\$_arg" in
        -*A*o|-Ao|args=)
            if [ ! -e "$TEST_TMPDIR/raced" ]; then
                : > "$TEST_TMPDIR/raced"
                (
                    export CS_PS_BIN="$TEST_TMPDIR/fake-ps"
                    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR
                    CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/studio" \\
                        CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/studio/.cs" "$CS_BIN" -group job-send "$id" || exit 1
                    CS_UNATTENDED=1 CS_SPAWN_TOKEN="\$(sed -n 1p "$CS_SESSIONS_ROOT/.spawn/game.seed")" "$CS_BIN" game < /dev/null
                ) > "$TEST_TMPDIR/raced.log" 2>&1 || echo "failed: \$?" >> "$TEST_TMPDIR/raced.log"
            fi
            exec cat "$TEST_TMPDIR/ps-lines" ;;
    esac
done
exec /bin/ps "\$@"
PSSTUB
    chmod +x "$TEST_TMPDIR/racing-ps"
    out=$(CS_PS_BIN="$TEST_TMPDIR/racing-ps" env -u CLAUDE_SESSION_NAME "$CS_BIN" game -queue accept "$mid" 2>&1) || rc=$?
    assert_file_exists "$TEST_TMPDIR/raced" "the send and the window ran inside the accept" || return 1
    assert_output_not_contains "$(cat "$TEST_TMPDIR/raced.log")" "failed:" "and both went through" || return 1
    assert_eq "1" "$rc" "the accept exits 1: $out" || return 1
    assert_eq "$(printf 'Error: job studio/%s is already taken (route spawn, by session game)\nError: message %s carries job studio/%s, which is not taken; nothing queued' "$id" "$mid" "$id")" \
        "$out" "it names the take that won" || return 1
    claim=$(_claim_dir "$game")
    assert_eq "branch claim head snapshot taken" "$(ls "$claim" | tr '\n' ' ' | sed 's/ $//')" "the window's claim and its facts stand" || return 1
    assert_eq "route: spawn|session: game" "$(sed -n 1p "$claim/taken")|$(sed -n 2p "$claim/taken")" "the take is the window's" || return 1
    assert_eq "$(printf '%s\037game\037taken\037spawn\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is taken, by spawn" || return 1
    assert_eq "" "$(ls -A "$game/.cs/local/queue" 2> /dev/null)" "nothing is queued" || return 1
    mkdir -p "$game/art" && printf 'sky\n' > "$game/art/sky.txt"
    sha=$(_commit_for_job game "studio/$id" "Paint the sky" art/sky.txt) || return 1
    assert_eq "$sha" "$(git -C "$game" rev-parse HEAD)" "the worker's commit for the job lands" || return 1
}

# A member cs -adopt made is a link at the sessions root to a folder outside
# it, so that folder has no entry of its own there: the take records the
# link's name, and the worker's commits for the job land. A second link to
# the folder is a session of its own, which did not take the job.
test_an_adopted_members_worker_commits_its_job() {
    local id game sha out rc=0
    _studio_with_consenting_game || return 1
    game="$TEST_TMPDIR/project"
    mv "$CS_SESSIONS_ROOT/game" "$game" && ln -s "$game" "$CS_SESSIONS_ROOT/game" || return 1
    ln -s "$game" "$CS_SESSIONS_ROOT/another" || return 1
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$(sed -n 1p "$CS_SESSIONS_ROOT/.spawn/game.seed")" "$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "session: game" "$(sed -n 2p "$(_claim_dir "$game")/taken")" "the take records the link's name" || return 1
    mkdir -p "$game/art" && printf 'sky\n' > "$game/art/sky.txt"
    out=$(_commit_for_job another "studio/$id" "Paint the sky" art/sky.txt 2>&1) || rc=$?
    assert_eq "1" "$rc" "another link's session exits 1" || return 1
    assert_eq "Error: job studio/$id was taken by session game, not another; nothing committed" "$out" "the refusal names the taker" || return 1
    sha=$(_commit_for_job game "studio/$id" "Paint the sky" art/sky.txt) || return 1
    assert_eq "$sha" "$(git -C "$game" rev-parse HEAD)" "the worker's commit for the job lands" || return 1
}

# An open that took its job with a seed and then stopped before the brief
# arrived (here .cs/brief.md is a directory) keeps the seed, and the retry
# its error names delivers the brief under the take it already holds: the
# seed is the one job-send staged last (its token is the last in sent), so
# taken is not written a second time. Another seed naming the same job is
# still refused, as any second take is (design 4.3, design test 2).
test_an_open_that_took_its_job_and_stopped_delivers_the_brief_on_the_retry() {
    local id game claim seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tab=$'\t' tok out rc=0
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    _in_group studio job-send "$id" > /dev/null 2>&1 || return 1
    tok=$(sed -n 1p "$seed")
    mkdir "$game/.cs/brief.md"
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "the open whose brief cannot be written exits 1: $out" || return 1
    assert_eq "Error: Spawn brief could not be delivered: $game/.cs/brief.md is a directory (seed kept; remove it and re-open the session to retry)" \
        "$(printf '%s\n' "$out" | grep -F 'Error:')" "it says how to retry" || return 1
    claim=$(_claim_dir "$game")
    assert_eq "route: spawn|session: game" "$(sed -n 1p "$claim/taken")|$(sed -n 2p "$claim/taken")" "the job is taken by then" || return 1
    assert_eq "studio${tab}$id" "$(sed -n 2p "$seed")" "and the seed is kept" || return 1
    cp "$claim/taken" "$TEST_TMPDIR/taken-first"
    rmdir "$game/.cs/brief.md"
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    cmp -s "$TEST_TMPDIR/brief.md" "$game/.cs/brief.md" || { echo "  FAIL: the retry did not deliver the job's brief: $out"; return 1; }
    cmp -s "$TEST_TMPDIR/taken-first" "$claim/taken" || { echo "  FAIL: the retry wrote taken again"; return 1; }
    assert_not_exists "$seed" "the seed is spent" || return 1
    assert_file_exists "$claim/snapshot" "the gate wrote the taker's snapshot" || return 1
    assert_eq "Spawned by studio. Your brief is .cs/brief.md: read it first. Then begin. Send results with: cs -msg studio -k result \"...\"" \
        "$(_argv | tail -n 1)" "claude starts kicked with the brief" || return 1
    assert_eq "$(printf '%s\037game\037taken\037spawn\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is taken once, by spawn" || return 1

    mkdir -p "$CS_SESSIONS_ROOT/.spawn"
    printf '%s\n%s\n%s\n%s' "00000000000000000000000000000000" "studio${tab}$id" "--- cs-spawn-brief ---" "another brief" > "$seed"
    rc=0
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="00000000000000000000000000000000" "$CS_BIN" game < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "another seed for the taken job exits 1: $out" || return 1
    assert_eq "$(printf 'Error: job studio/%s is already taken (route spawn, by session game)\nError: Spawn seed %s: this open does not take job studio/%s (seed kept)' "$id" "$seed" "$id")" \
        "$(printf '%s\n' "$out" | grep -F 'Error:')" "it names the take that stands" || return 1
    assert_eq "studio${tab}$id" "$(sed -n 2p "$seed")" "that seed stays staged" || return 1
    cmp -s "$TEST_TMPDIR/brief.md" "$game/.cs/brief.md" || { echo "  FAIL: the refused seed's brief replaced the job's"; return 1; }
    cmp -s "$TEST_TMPDIR/taken-first" "$claim/taken" || { echo "  FAIL: the refused seed wrote taken"; return 1; }
}

# A group opened through a link sends a job by either route in its folder's
# name: the seed's line 2 and the mail's from are studio, so the spawned
# window and the mail's accept each take the job for the real group.
test_a_group_opened_through_a_link_sends_jobs_in_its_folders_name() {
    local id idb game backend seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tab=$'\t' tok mid out
    create_test_session studio > /dev/null
    create_test_session_with_git game > /dev/null
    create_test_session_with_git backend > /dev/null
    ln -s studio "$CS_SESSIONS_ROOT/alias"
    _in_group alias add game --consent yes > /dev/null && _in_group alias add backend --consent no > /dev/null || return 1
    game="$CS_SESSIONS_ROOT/game"
    backend="$CS_SESSIONS_ROOT/backend"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group alias job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    idb=$(_in_group alias job-new --member backend --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    out=$(_in_group alias job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "studio${tab}$id" "$(sed -n 2p "$seed")" "the seed names the group by its folder's name" || return 1
    tok=$(sed -n 1p "$seed")
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok" "$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "route: spawn|session: game" "$(sed -n 1p "$(_claim_dir "$game")/taken")|$(sed -n 2p "$(_claim_dir "$game")/taken")" "the window takes the job" || return 1
    assert_eq "studio" "$(cat "$game/.cs/local/spawned-by")" "and reports to the group's folder name" || return 1
    _in_group alias job-send "$idb" > /dev/null 2>&1 || return 1
    assert_eq "studio|$idb" "$(jq -r '[.from, .job] | join("|")' "$backend/.cs/local/mail/new"/*.json)" "the mail is from the group's folder name" || return 1
    mid=$(jq -r .id "$backend/.cs/local/mail/new"/*.json)
    out=$(env -u CLAUDE_SESSION_NAME "$CS_BIN" backend -queue accept "$mid" 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "group: studio" "$(sed -n 1p "$(_claim_dir "$backend")/claim")" "the accept's claim names the group's folder" || return 1
    assert_eq "$(printf '%s\037game\037taken\037spawn\037-\n%s\037backend\037taken\037mail\037-' "$id" "$idb" | env LC_ALL=C sort)" \
        "$(_in_group studio jobs --porcelain | env LC_ALL=C sort)" "both jobs are taken" || return 1
}

# A send again of a job nobody has taken takes back the seed its last spawn
# staged and spawns once more over the claim it already holds; a spawn that
# fails releases the claim the call published, so the job holds nothing,
# and stays in sent as the attempt it was (architecture 4.3, 4.6).
test_job_send_again_replaces_its_own_seed_and_a_failed_spawn_releases_its_claim() {
    local id game seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tab=$'\t' tok0 tok1 tok2 claim1 out rc=0
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    rc=0
    out=$(CS_TMUX_BIN="$TEST_TMPDIR/no-tmux" _in_group studio job-send "$id" 2>&1) || rc=$?
    assert_eq "1" "$rc" "a send whose spawn fails exits 1: $out" || return 1
    assert_eq "$(printf 'Error: cs -spawn needs tmux\nError: cs -group job-send: the spawn of game failed; job %s is not taken, and job-send %s sends it again' "$id" "$id")" \
        "$out" "it says the job is not taken" || return 1
    assert_not_exists "$(_claim_dir "$game")" "the claim it published is released" || return 1
    tok0=$(cut -f 3 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent")
    assert_eq "spawn${tab}$tok0|32" "$(cut -f 2,3 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent")|${#tok0}" "the attempt is recorded in sent with its token" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn" 2> /dev/null)" "a spawn refused before its seed stages none" || return 1
    assert_eq "$(printf '%s\037game\037sent\037spawn\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is sent, by spawn, and not taken" || return 1
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    tok1=$(sed -n 1p "$seed")
    claim1=$(cat "$(_claim_dir "$game")/claim")
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    tok2=$(sed -n 1p "$seed")
    [ -n "$tok2" ] && [ "$tok1" != "$tok2" ] || { echo "  FAIL: the second send staged no seed of its own ($tok1, $tok2)"; return 1; }
    assert_eq "game.seed" "$(ls -A "$CS_SESSIONS_ROOT/.spawn")" "one seed is staged" || return 1
    assert_eq "$claim1" "$(cat "$(_claim_dir "$game")/claim")" "the claim stays as published" || return 1
    assert_not_exists "$(_claim_dir "$game")/taken" "and untaken" || return 1
    assert_eq "$(printf 'spawn %s\nspawn %s\nspawn %s' "$tok0" "$tok1" "$tok2")" \
        "$(cut -f 2,3 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent" | tr '\t' ' ')" "sent records each spawn's token" || return 1
    rc=0
    out=$(CS_SPAWN_TOKEN="$tok1" CS_UNATTENDED=1 "$CS_BIN" game < /dev/null 2>&1) || rc=$?
    assert_not_exists "$(_claim_dir "$game")/taken" "the first spawn's window takes nothing: $out" || return 1
}

# A spawn that fails once its seed is staged (a tmux that opens no window)
# leaves its attempt in sent, with the seed's token, takes that seed back
# by its token, and releases the claim the call published: the job is sent
# and not taken. The send again the error names stages a seed of its own
# and spawns once more, and the window of that spawn takes the job
# (architecture 4.3, 4.6).
test_job_send_again_follows_a_spawn_that_failed_after_staging_its_seed() {
    local id game seed="$CS_SESSIONS_ROOT/.spawn/game.seed" tab=$'\t' tok1 tok2 out rc=0
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    cat > "$TEST_TMPDIR/tmux-no-window" << 'FAKE'
#!/usr/bin/env bash
case "$1" in
    has-session | new-session) exit 1 ;;
    new-window) head -1 "$CS_SESSIONS_ROOT/.spawn/game.seed" > "$FAKE_TMUX_DIR/attempt"; exit 1 ;;
esac
exit 0
FAKE
    chmod +x "$TEST_TMPDIR/tmux-no-window"
    # A sent cs cannot write stops the send before anything is staged.
    mkdir "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent"
    out=$(_in_group studio job-send "$id" 2>&1) || rc=$?
    assert_eq "1" "$rc" "a send that cannot record its attempt exits 1: $out" || return 1
    assert_eq "Error: cs -group job-send: cs cannot write $CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent; job $id is not sent" \
        "$(printf '%s\n' "$out" | grep -F 'Error:')" "it says the job is not sent" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn" 2> /dev/null)" "no seed is staged" || return 1
    assert_not_exists "$(_claim_dir "$game")" "the claim the send published is released" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "and no window is opened" || return 1
    rmdir "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent"
    rc=0
    out=$(CS_TMUX_BIN="$TEST_TMPDIR/tmux-no-window" _in_group studio job-send "$id" 2>&1) || rc=$?
    assert_eq "1" "$rc" "a send whose window does not open exits 1: $out" || return 1
    assert_eq "$(printf 'Error: tmux new-window failed for game\nError: cs -group job-send: the spawn of game failed; job %s is not taken, and job-send %s sends it again' "$id" "$id")" \
        "$out" "it says the job is not taken and how to send it again" || return 1
    assert_not_exists "$seed" "failed job spawn retires its seed" || return 1
    tok1=$(cat "$FAKE_TMUX_DIR/attempt") || return 1
    [ -n "$tok1" ] || return 1
    assert_eq "spawn${tab}$tok1" "$(cut -f 2,3 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent")" "sent holds the attempt and its seed's token" || return 1
    assert_not_exists "$(_claim_dir "$game")" "the claim the send published is released" || return 1
    assert_eq "$(printf '%s\037game\037sent\037spawn\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is sent, by spawn, and not taken" || return 1
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    tok2=$(sed -n 1p "$seed")
    [ -n "$tok2" ] && [ "$tok1" != "$tok2" ] || { echo "  FAIL: the send again staged no seed of its own ($tok1, $tok2)"; return 1; }
    assert_eq "game.seed" "$(ls -A "$CS_SESSIONS_ROOT/.spawn")" "one seed is staged" || return 1
    assert_eq "$(printf 'spawn %s\nspawn %s' "$tok1" "$tok2")" \
        "$(cut -f 2,3 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent" | tr '\t' ' ')" "sent holds both attempts" || return 1
    assert_file_contains "$FAKE_TMUX_DIR/log" "'CS_SPAWN_TOKEN=$tok2'" "the member's window is opened" || return 1
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$tok2" "$CS_BIN" game < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "route: spawn|session: game" "$(sed -n 1p "$(_claim_dir "$game")/taken")|$(sed -n 2p "$(_claim_dir "$game")/taken")" "that window takes the job" || return 1
    assert_eq "$(printf '%s\037game\037taken\037spawn\037-' "$id")" "$(_in_group studio jobs --porcelain)" "the job is taken" || return 1
}

# A member that runs while its job's own untaken claim holds its checkout
# (a spawn staged, then the member opened by hand) gets the job by mail on a
# send again, and the seed is taken back: a second window would only meet
# the running session (architecture 4.6).
test_job_send_mails_a_member_that_runs_behind_its_jobs_claim() {
    local id game out mid tab=$'\t'
    _studio_with_consenting_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    printf '%s\n' "claude --name game" > "$TEST_TMPDIR/ps-lines"
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    mid=$(jq -r --arg id "$id" 'select(.job == $id) | .id' "$game/.cs/local/mail/new"/*.json)
    [ -n "$mid" ] || { echo "  FAIL: no job mail reached game: $out"; return 1; }
    assert_eq "mail$tab$mid" "$(tail -n 1 "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent" | cut -f 2,3)" "the send again is by mail" || return 1
    assert_eq "" "$(ls -A "$CS_SESSIONS_ROOT/.spawn")" "the staged seed is taken back" || return 1
    assert_eq "1" "$(grep -c 'CS_SPAWN_TOKEN=' "$FAKE_TMUX_DIR/log")" "no second window is opened" || return 1
    out=$(CLAUDE_SESSION_NAME=studio "$CS_BIN" -spawn game --job "$id" --brief "$TEST_TMPDIR/brief.md" 2>&1) && return 1
    assert_eq "Error: Session game is already live" "$out" "a spawn with the job of a running member is refused as live" || return 1
}

# Runs hooks/session-start.sh for a startup of the group studio, as its
# claude fires it, and prints what the hook printed on stdout; its stderr
# goes to $TEST_TMPDIR/hook.err. The hook reads the clock twice for its
# context, and a date first on PATH answers both, so the whole output is
# fixed. CS_FRESH_REBIND, which a launch exports and which adds a block to a
# startup, and CLAUDE_ENV_FILE, which the hook would write the session's
# exports into, are left out of its environment.
_studio_session_start() {
    local session="$CS_SESSIONS_ROOT/studio" clock="$TEST_TMPDIR/clock"
    mkdir -p "$clock" || return 1
    printf '%s\n' '#!/bin/sh' 'case "$*" in' \
        "    '+%Y-%m-%d %H:%M:%S %Z') echo '2026-12-17 11:32:00 UTC' ;;" \
        "    '-u +%Y-%m-%dT%H:%M:%SZ') echo '2026-12-17T11:32:00Z' ;;" \
        '    *) exec /bin/date "$@" ;;' 'esac' > "$clock/date" || return 1
    chmod +x "$clock/date" || return 1
    printf '{"session_id":"s","source":"startup","cwd":"%s","hook_event_name":"SessionStart"}\n' "$session" \
        | env -u CS_FRESH_REBIND -u CLAUDE_ENV_FILE -u CLAUDE_PROJECT_DIR PATH="$clock:$PATH" CS_ACTOR=alice \
            CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$session" CLAUDE_SESSION_META_DIR="$session/.cs" \
            bash "$SCRIPT_DIR/../hooks/session-start.sh" 2> "$TEST_TMPDIR/hook.err"
}

# A group's start context lists each member with its address, the name
# Claude Code's own tools know an open member by (cs_claude_name), and the
# rule for a native message beside mail: mail carries the job, a native
# message only points at it, and notify_when_idle tells of a turn that ended
# or a member that exited, never of a job done. ListAgents and SendMessage
# use a dotted name as written. The roster is the one cs -group add writes.
test_a_groups_start_context_names_each_members_address() {
    local session="$CS_SESSIONS_ROOT/studio" out ctx
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    create_test_session art.v2 > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    _in_group studio add art.v2 --consent no > /dev/null || return 1
    out=$(_studio_session_start) || { cat "$TEST_TMPDIR/hook.err"; return 1; }
    ctx="You are working in a managed Claude Code session: studio
Context loaded: 2026-12-17 11:32:00 UTC (2026-12-17T11:32:00Z)

Session directory: $session

Session metadata is in the .cs/ directory. The session root is your workspace.

Current actor: alice (alice). Your narrative is .cs/memory/narrative.alice.md.
.cs/memory/ is shared by multiple actors, but only narratives are partitioned: a durable memory entry naming someone else as the user was written by or for another actor and does not describe who you are talking to. Identity comes from this line and the live environment, never from a memory entry.

Key files to maintain:
- .cs/README.md: Update objective and outcome
- .cs/memory/narrative.alice.md: append findings as you go; on resume read it in full; of a teammate narrative only the lines the resume digest names (older sections: .cs/narrative-archive/<actor>/, grep on demand)
- Earlier conversations: for a fact only one of them holds, search them with the session-history skill

Secrets: never write credentials to project files — feed the value to 'cs -secrets set <name>' on stdin via a file redirect (an argument, an echo/printf pipe or a heredoc puts it in the logged command). Pass a retrieved value to a command, never in its arguments; see CLAUDE.local.md, Secure Secrets Handling.

See CLAUDE.local.md in the session directory for complete documentation protocol.

--- Group Members ---
This session is the group studio. Claude Code's own tools (ListAgents, SendMessage) know an open member by its address:
- game: address game
- art.v2: address art.v2
Mail carries a member's job (/job send); a native message (SendMessage) only points at that mail and never carries the job. notify_when_idle tells you a member's turn ended or it exited, never that its job is done: the result mail and the job record say that. If the member is already idle when you subscribe, the one notice arrives immediately and reports its previous turn. If SendMessage says the member is unreachable, the member is not open and mail alone carries the job."
    assert_eq "$(jq -n --arg context "$ctx" '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $context, statusMessage: "Loading session..."}}')" \
        "$out" "the whole output: the session's context, then the group's members and the rule" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/hook.err")" "the hook prints nothing on stderr" || return 1
}

# A roster line that is not a session name, which cs -group add never
# writes, reaches the context only as its plain name (_cs_plain_name), with
# no address.
test_a_roster_line_that_is_no_session_name_gets_no_address() {
    local out block
    create_test_session studio > /dev/null
    create_test_session game > /dev/null
    _in_group studio add game --consent no > /dev/null || return 1
    printf 'two words\n' >> "$CS_SESSIONS_ROOT/studio/.cs/local/group/members"
    out=$(_studio_session_start) || { cat "$TEST_TMPDIR/hook.err"; return 1; }
    block=$(printf '%s' "$out" | jq -r .hookSpecificOutput.additionalContext \
        | awk 'done { next } /^--- Group Members ---$/ { f = 1 } f && /^$/ { done = 1; next } f')
    assert_eq "$(printf '%s\n' '--- Group Members ---' \
        "This session is the group studio. Claude Code's own tools (ListAgents, SendMessage) know an open member by its address:" \
        '- game: address game' \
        '- two_words: no address, as its name is not a session name' \
        "Mail carries a member's job (/job send); a native message (SendMessage) only points at that mail and never carries the job. notify_when_idle tells you a member's turn ended or it exited, never that its job is done: the result mail and the job record say that. If the member is already idle when you subscribe, the one notice arrives immediately and reports its previous turn. If SendMessage says the member is unreachable, the member is not open and mail alone carries the job.")" \
        "$block" "the line is the plain name with no address" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/hook.err")" "the hook prints nothing on stderr" || return 1
}

# After a send, job-send prints the member's address for Claude Code's
# SendMessage: below the spawn's lines when it spawned the member, and below
# the mail's line when it sent task mail (design S3-4).
test_job_send_prints_the_members_address_after_the_send() {
    local id idb out doc
    _studio_with_consenting_game || return 1
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$(printf '%s\n' "spawned game in tmux session cs (window @0). Attach: '$CS_TMUX_BIN' attach -t cs" \
        "studio: job $id sent to game by spawn." \
        "game's address for SendMessage: game")" \
        "$out" "the spawn's lines, then game's address" || return 1
    idb=$(_in_group studio job-new --member backend --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    out=$(_in_group studio job-send "$idb" 2>&1) || { printf '%s\n' "$out"; return 1; }
    doc=$(cat "$CS_SESSIONS_ROOT/backend/.cs/local/mail/new"/*.json)
    assert_eq "$idb" "$(printf '%s' "$doc" | jq -r .job)" "the mail carries the job" || return 1
    assert_eq "$(printf '%s\n' "sent to backend (thread $(printf '%s' "$doc" | jq -r .thread)); queued only once its user accepts it (cs -queue accept $(printf '%s' "$doc" | jq -r .id))" \
        "backend's address for SendMessage: backend")" \
        "$out" "the mail's line, then backend's address" || return 1
}

# The job goes by mail and job-send prints the dotted address.
test_job_send_prints_the_address_for_a_dotted_member() {
    local id out doc
    create_test_session studio > /dev/null
    create_test_session_with_git art.v2 > /dev/null
    _in_group studio add art.v2 --consent no > /dev/null || return 1
    printf '# Brief\n\nPaint the sky.\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member art.v2 --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    out=$(_in_group studio job-send "$id" 2>&1) || { printf '%s\n' "$out"; return 1; }
    doc=$(cat "$CS_SESSIONS_ROOT/art.v2/.cs/local/mail/new"/*.json)
    assert_eq "$id" "$(printf '%s' "$doc" | jq -r .job)" "the mail carries the job" || return 1
    assert_eq "$(printf '%s\n' "sent to art.v2 (thread $(printf '%s' "$doc" | jq -r .thread)); queued only once its user accepts it (cs -queue accept $(printf '%s' "$doc" | jq -r .id))" \
        "art.v2's address for SendMessage: art.v2")" \
        "$out" "the mail's line, then the address for art.v2" || return 1
}

# cs -rm of a member that a live claim names is refused, --force or not,
# naming the job and its claim folder, and the member's folder stays as it
# was; a stale claim (its job folder gone) holds nothing, and the member
# goes (design test 10, architecture 5.8).
test_cs_rm_refuses_a_member_a_live_claim_names() {
    local game id claim before out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    before=$(_folder_as_it_is "$game")
    out=$("$CS_BIN" -rm game --force --delete-files 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -rm of the member exits 1: $out" || return 1
    assert_eq "Error: cs -rm: job studio/$id holds game's checkout (claim $claim); close it with /job close $id in studio, then remove game" \
        "$out" "the refusal names the job and the claim folder" || return 1
    assert_eq "$before" "$(_folder_as_it_is "$game")" "the refused removal left game as it was" || return 1
    assert_file_exists "$claim/claim" "the claim stays" || return 1
    mv "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id" "$TEST_TMPDIR/job-aside"
    out=$("$CS_BIN" -rm game --force --delete-files 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_not_exists "$game" "a stale claim holds nothing, and game goes" || return 1
}

# A claim holding a NUL byte reads as "member: game" to bash 5 and as
# "member: ga" to bash 3.2, so cs -rm counts it as broken and refuses the
# removal, --force or not, naming its folder; the member stays.
test_cs_rm_refuses_a_member_while_a_claim_holds_a_nul() {
    local game claim out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    _self_job_on_game > /dev/null || return 1
    claim=$(_claim_dir "$game")
    { grep -v '^member: ' "$claim/claim"; printf 'member: ga\000me\n'; } > "$TEST_TMPDIR/claim" || return 1
    mv "$TEST_TMPDIR/claim" "$claim/claim" || return 1
    out=$("$CS_BIN" -rm game --force --delete-files 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -rm exits 1: $out" || return 1
    assert_eq "Error: cs -rm: cs cannot read the claims ($claim), so it cannot tell whether a job holds game's checkout; nothing was removed" \
        "$out" "the refusal names the claim folder" || return 1
    assert_file_exists "$game/.cs/README.md" "game stays" || return 1
}

# A claim published on a member while cs -rm's confirm waits refuses the
# removal once the answer comes, as one published before the question does:
# the member stays. The listing of the files cs did not create is printed
# just before the question, so the claim lands after the first check.
test_cs_rm_refuses_a_member_a_claim_names_once_its_confirm_is_answered() {
    local game id claim pid out i=0 rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    printf 'mine\n' > "$game/notes.txt"
    mkfifo "$TEST_TMPDIR/answer" || return 1
    CS_ASSUME_TTY=1 "$CS_BIN" -rm game < "$TEST_TMPDIR/answer" > "$TEST_TMPDIR/rm.out" 2>&1 &
    pid=$!
    exec 7> "$TEST_TMPDIR/answer"
    until grep -q -F "Also deletes files cs did not create:" "$TEST_TMPDIR/rm.out"; do
        i=$((i + 1))
        if [ "$i" -gt 100 ]; then
            exec 7>&-
            wait "$pid"
            echo "  FAIL: cs -rm never reached its confirm: $(cat "$TEST_TMPDIR/rm.out")"
            return 1
        fi
        sleep 0.1
    done
    id=$(_self_job_on_game) || { exec 7>&-; wait "$pid"; return 1; }
    claim=$(_claim_dir "$game")
    printf 'y\n' >&7
    exec 7>&-
    wait "$pid" || rc=$?
    out=$(cat "$TEST_TMPDIR/rm.out")
    assert_eq "1" "$rc" "cs -rm exits 1: $out" || return 1
    assert_eq "Error: cs -rm: job studio/$id holds game's checkout (claim $claim); close it with /job close $id in studio, then remove game" \
        "$(printf '%s\n' "$out" | tail -n 1)" "the refusal after the answer names the job and the claim folder" || return 1
    assert_file_exists "$game/notes.txt" "game stays" || return 1
    assert_file_exists "$claim/claim" "the claim stays" || return 1
}

# cs -rm checks the claims holding .checkouts/.mutex.lock, the lock a claim
# is placed under, and keeps it through the removal, so no claim lands
# between the check and the delete: while another cs holds it, cs -rm
# waits, then refuses, and the session stays.
test_cs_rm_waits_for_the_claims_lock_and_refuses_without_it() {
    local game lock out rc=0
    _studio_with_game || return 1
    game="$CS_SESSIONS_ROOT/game"
    mkdir -p "$CS_SESSIONS_ROOT/.checkouts" || return 1
    lock="$CS_SESSIONS_ROOT/.checkouts/.mutex.lock"
    _hold_lock "$lock" || return 1
    out=$("$CS_BIN" -rm game --force 2>&1) || rc=$?
    kill "$HOLDER" 2> /dev/null
    wait "$HOLDER" 2> /dev/null
    assert_eq "1" "$rc" "cs -rm exits 1: $out" || return 1
    assert_eq "Error: cs -rm: another cs holds $lock; game stays, try again" "$out" "the refusal names the lock" || return 1
    [ -d "$game/.cs" ] || { echo "  FAIL: game was removed"; return 1; }
}

# The worktree arm of cs -rm checks the claims again once its confirm is
# answered, as the base arm does: a member link that leads to the worktree
# folder and a claim placed on it while the confirm waits refuse, and the
# worktree stays.
test_cs_rm_refuses_a_worktree_a_claim_names_once_its_confirm_is_answered() {
    local wt id claim pid out i=0 rc=0
    create_test_session studio > /dev/null
    create_test_session_with_git wb > /dev/null
    wt="$CS_SESSIONS_ROOT/wb@t"
    git -C "$CS_SESSIONS_ROOT/wb" worktree add -q "$wt" -b cs/t || return 1
    mkdir -p "$wt/.cs/local"
    ln -s "$wt" "$CS_SESSIONS_ROOT/scene"
    _in_group studio add scene --consent no > /dev/null || return 1
    printf 'mine\n' > "$wt/notes.txt"
    mkfifo "$TEST_TMPDIR/answer" || return 1
    CS_ASSUME_TTY=1 "$CS_BIN" -rm wb@t < "$TEST_TMPDIR/answer" > "$TEST_TMPDIR/rm.out" 2>&1 &
    pid=$!
    exec 7> "$TEST_TMPDIR/answer"
    until grep -q -F "git does not track:" "$TEST_TMPDIR/rm.out"; do
        i=$((i + 1))
        if [ "$i" -gt 100 ]; then
            exec 7>&-
            wait "$pid"
            echo "  FAIL: cs -rm never reached its confirm: $(cat "$TEST_TMPDIR/rm.out")"
            return 1
        fi
        sleep 0.1
    done
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id=$(_in_group studio job-new --member scene --mode write --self --brief "$TEST_TMPDIR/brief.md") || { exec 7>&-; wait "$pid"; return 1; }
    claim=$(_claim_dir "$wt")
    printf 'y\n' >&7
    exec 7>&-
    wait "$pid" || rc=$?
    out=$(cat "$TEST_TMPDIR/rm.out")
    assert_eq "1" "$rc" "cs -rm exits 1: $out" || return 1
    assert_eq "Error: cs -rm: job studio/$id holds wb@t's checkout (claim $claim); close it with /job close $id in studio, then remove wb@t" \
        "$(printf '%s\n' "$out" | tail -n 1)" "the refusal after the answer names the job and the claim folder" || return 1
    assert_file_exists "$wt/notes.txt" "the worktree stays" || return 1
    assert_file_exists "$claim/claim" "the claim stays" || return 1
}

# cs -rm that cannot open the claims' lock says why: with .checkouts a
# folder it cannot write and no lock file in it, the removal refuses with
# the OS's reason, and the session stays.
test_cs_rm_names_why_it_cannot_take_the_claims_lock() {
    local lock out rc=0
    create_test_session s2 > /dev/null
    mkdir -p "$CS_SESSIONS_ROOT/.checkouts" || return 1
    chmod 555 "$CS_SESSIONS_ROOT/.checkouts"
    if [ -w "$CS_SESSIONS_ROOT/.checkouts" ]; then
        chmod 755 "$CS_SESSIONS_ROOT/.checkouts"
        return 77
    fi
    lock="$CS_SESSIONS_ROOT/.checkouts/.mutex.lock"
    out=$("$CS_BIN" -rm s2 --force 2>&1) || rc=$?
    chmod 755 "$CS_SESSIONS_ROOT/.checkouts"
    assert_eq "1" "$rc" "cs -rm exits 1: $out" || return 1
    assert_eq "Error: cs -rm: cs cannot take $lock (Permission denied); s2 stays" "$out" "the refusal says why" || return 1
    [ -d "$CS_SESSIONS_ROOT/s2/.cs" ] || { echo "  FAIL: s2 was removed"; return 1; }
}


# The worktree arm takes the claims' mutex once its confirm is answered,
# before it keeps, unlocks or warns about anything: while another cs holds
# it, cs -rm refuses with that one line, and the worktree stays.
test_cs_rm_of_a_worktree_takes_the_claims_lock_before_anything_else() {
    local wt lock out rc=0
    create_test_session_with_git wb > /dev/null
    wt="$CS_SESSIONS_ROOT/wb@t"
    git -C "$CS_SESSIONS_ROOT/wb" worktree add -q "$wt" -b cs/t || return 1
    mkdir -p "$wt/.cs/local"
    git -C "$wt" update-ref "refs/worktree/cs/parked/$(git -C "$wt" rev-parse HEAD)" HEAD || return 1
    mkdir -p "$CS_SESSIONS_ROOT/.checkouts" || return 1
    lock="$CS_SESSIONS_ROOT/.checkouts/.mutex.lock"
    _hold_lock "$lock" || return 1
    out=$("$CS_BIN" -rm wb@t --force 2>&1) || rc=$?
    kill "$HOLDER" 2> /dev/null
    wait "$HOLDER" 2> /dev/null
    assert_eq "1" "$rc" "cs -rm exits 1: $out" || return 1
    assert_eq "Error: cs -rm: another cs holds $lock; wb@t stays, try again" "$out" "the refusal is its one line" || return 1
    [ -d "$wt/.cs" ] || { echo "  FAIL: the worktree was removed"; return 1; }
}

# cs -rm of a group that has jobs with no outcome is refused, naming each,
# before it asks anything; the group, its jobs and every member folder stay
# as they were (design test 10, architecture 5.8).
test_cs_rm_refuses_a_group_with_open_jobs() {
    local game art id1 id2 game_before art_before studio_before out rc=0 listed d
    _studio_with_game || return 1
    art=$(create_test_session_with_git art)
    game="$CS_SESSIONS_ROOT/game"
    _in_group studio add art --consent yes > /dev/null || return 1
    id1=$(_self_job_on_game) || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id2=$(_in_group studio job-new --member art --mode read --brief "$TEST_TMPDIR/brief.md") || return 1
    game_before=$(_folder_as_it_is "$game")
    art_before=$(_folder_as_it_is "$art")
    studio_before=$(_files_as_they_are "$CS_SESSIONS_ROOT/studio")
    out=$("$CS_BIN" -rm studio <<< y 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -rm of the group exits 1: $out" || return 1
    # The jobs in the order the folder lists them.
    listed=""
    for d in "$CS_SESSIONS_ROOT/studio/.cs/local/jobs"/*; do
        case "${d##*/}" in
            "$id1") listed="${listed:+$listed, }studio/$id1 (game)" ;;
            "$id2") listed="${listed:+$listed, }studio/$id2 (art)" ;;
        esac
    done
    assert_eq "Error: cs -rm: studio has jobs with no outcome: $listed; close each with /job close <id> in studio, or add --force to close each as abandoned" \
        "$out" "the refusal names each open job" || return 1
    assert_eq "$studio_before" "$(_files_as_they_are "$CS_SESSIONS_ROOT/studio")" "the group stays as it was" || return 1
    assert_eq "$game_before" "$(_folder_as_it_is "$game")" "game stays as it was" || return 1
    assert_eq "$art_before" "$(_folder_as_it_is "$art")" "art stays as it was" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.groups/consent/studio" "the consent file stays" || return 1
    # A link to the group's folder goes alone: the group stays, and so do
    # its jobs and its consent file.
    ln -s "$CS_SESSIONS_ROOT/studio" "$CS_SESSIONS_ROOT/alias"
    out=$("$CS_BIN" -rm alias --force < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_not_exists "$CS_SESSIONS_ROOT/alias" "the link is removed" || return 1
    assert_eq "$studio_before" "$(_files_as_they_are "$CS_SESSIONS_ROOT/studio")" "the group and its open jobs stay as they were" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.groups/consent/studio" "the consent file stays" || return 1
}

# A job whose outcome is a folder is no closed job (job-close writes
# outcome as a file): cs -rm refuses its group, naming it, as it refuses any
# job with no outcome; --force cannot close it, so the removal stops at the
# close's refusal and the group stays.
test_cs_rm_refuses_a_group_whose_job_outcome_is_a_folder() {
    local id jobdir out rc=0
    _studio_with_game || return 1
    id=$(_self_job_on_game) || return 1
    jobdir="$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id"
    mkdir "$jobdir/outcome" || return 1
    out=$(printf 'y\n' | CS_ASSUME_TTY=1 "$CS_BIN" -rm studio 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -rm of the group exits 1: $out" || return 1
    assert_eq "Error: cs -rm: studio has jobs with no outcome: studio/$id (game); close each with /job close <id> in studio, or add --force to close each as abandoned" \
        "$out" "the refusal names the job" || return 1
    assert_file_exists "$jobdir/job" "the group stays" || return 1
    rc=0
    out=$("$CS_BIN" -rm studio --force < /dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -rm --force of the group exits 1: $out" || return 1
    assert_eq "Error: cs -group job-close: cannot write $jobdir/outcome; job studio/$id stays open and holds its claim" \
        "$(printf '%s\n' "$out" | tail -n 1)" "the close's refusal stops the removal" || return 1
    assert_file_exists "$jobdir/job" "the group stays after --force" || return 1
}

# cs -rm --force of a group closes each job with no outcome as abandoned,
# which releases its claim, then removes the group with its member lists
# and its launch folder, and leaves another group's; every member folder is
# byte for byte as before (design test 10, architecture 5.8).
test_cs_rm_force_abandons_a_groups_open_jobs() {
    local game art id1 id2 claim game_before art_before out g
    _studio_with_game || return 1
    art=$(create_test_session_with_git art)
    game="$CS_SESSIONS_ROOT/game"
    _in_group studio add art --consent yes > /dev/null || return 1
    _in_group studio control game yes > /dev/null || return 1
    id1=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$game")
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    id2=$(_in_group studio job-new --member art --mode read --brief "$TEST_TMPDIR/brief.md") || return 1
    assert_file_exists "$claim/taken" "the edit job holds game's checkout" || return 1
    for g in studio crew; do
        mkdir -p "$CS_SESSIONS_ROOT/.groups/launch/$g" && printf '{}\n' > "$CS_SESSIONS_ROOT/.groups/launch/$g/settings.json" || return 1
    done
    game_before=$(_folder_as_it_is "$game")
    art_before=$(_folder_as_it_is "$art")
    out=$("$CS_BIN" -rm studio --force < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "1" "$(printf '%s\n' "$out" | grep -c -F "studio: job $id1 closed as abandoned.")" "the edit job is closed as abandoned: $out" || return 1
    assert_eq "1" "$(printf '%s\n' "$out" | grep -c -F "studio: job $id2 closed as abandoned.")" "the read job is closed as abandoned: $out" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/studio" "the group is removed" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups/consent/studio" "its consent file is removed" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups/control/studio" "its control file is removed" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.groups/launch/studio" "its launch folder is removed" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.groups/launch/crew/settings.json" "another group's launch folder stays" || return 1
    assert_not_exists "$claim" "the edit job's claim is released" || return 1
    assert_eq "$game_before" "$(_folder_as_it_is "$game")" "game is as it was" || return 1
    assert_eq "$art_before" "$(_folder_as_it_is "$art")" "art is as it was" || return 1
}

# A close killed between outcome and release leaves a closed job's claim on
# its checkout. cs -rm refuses the group then, before it asks and once the
# answer is in, naming the job once however many claims name it; jobs with no
# outcome are named first. A claim cs cannot read refuses --force too, before
# it closes any job, and so do a job whose record cs cannot read and a group
# only a link leads to, whose jobs nothing can close. --force releases every
# claim, then removes the group.
test_cs_rm_refuses_a_group_whose_closed_job_kept_its_claim() {
    local studio="$CS_SESSIONS_ROOT/studio" copy="$CS_SESSIONS_ROOT/.checkouts/1-1" id claim refusal out rc=0 pid i=0
    _studio_with_game || return 1
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$CS_SESSIONS_ROOT/game")
    printf 'outcome: failed\n' > "$studio/.cs/local/jobs/$id/outcome"
    cp -R "$claim" "$copy" || return 1
    refusal="Error: cs -rm: studio has jobs that still hold a checkout: studio/$id (game); end each member's session, then close each again with /job close <id> in studio, or add --force"
    out=$("$CS_BIN" -rm studio <<< y 2>&1) || rc=$?
    assert_eq "1 $refusal" "$rc $out" "the refusal names the closed job once" || return 1
    mkdir "$studio/.cs/local/jobs/1-1-1" || return 1
    printf 'member: game\nmode: read\nself: no\ncreated: 1\n' > "$studio/.cs/local/jobs/1-1-1/job"
    rc=0
    out=$("$CS_BIN" -rm studio <<< y 2>&1) || rc=$?
    assert_eq "1 Error: cs -rm: studio has jobs with no outcome: studio/1-1-1 (game); close each with /job close <id> in studio, or add --force to close each as abandoned" \
        "$rc $out" "a job with no outcome is named first" || return 1
    rm -r "$studio/.cs/local/jobs/1-1-1" || return 1

    # The claims stand again while the confirm waits.
    mkdir "$TEST_TMPDIR/aside" && mv "$claim" "$copy" "$TEST_TMPDIR/aside" || return 1
    printf 'mine\n' > "$studio/notes.txt"
    mkfifo "$TEST_TMPDIR/answer" || return 1
    CS_ASSUME_TTY=1 "$CS_BIN" -rm studio < "$TEST_TMPDIR/answer" > "$TEST_TMPDIR/rm.out" 2>&1 &
    pid=$!
    exec 7> "$TEST_TMPDIR/answer"
    until grep -q -F "Also deletes files cs did not create:" "$TEST_TMPDIR/rm.out"; do
        i=$((i + 1))
        if [ "$i" -gt 100 ]; then
            exec 7>&-
            wait "$pid"
            echo "  FAIL: cs -rm never reached its confirm: $(cat "$TEST_TMPDIR/rm.out")"
            return 1
        fi
        sleep 0.1
    done
    mv "$TEST_TMPDIR/aside"/* "$CS_SESSIONS_ROOT/.checkouts" || { exec 7>&-; wait "$pid"; return 1; }
    printf 'y\n' >&7
    exec 7>&-
    rc=0
    wait "$pid" || rc=$?
    assert_eq "1 $refusal" "$rc $(tail -n 1 "$TEST_TMPDIR/rm.out")" "the check after the answer refuses too" || return 1
    rm "$studio/notes.txt" || return 1

    cp "$claim/claim" "$TEST_TMPDIR/claim" && grep -v '^path: ' "$TEST_TMPDIR/claim" > "$claim/claim" || return 1
    mkdir "$studio/.cs/local/jobs/1-1-1" || return 1
    printf 'member: game\nmode: read\nself: no\ncreated: 1\n' > "$studio/.cs/local/jobs/1-1-1/job"
    rc=0
    out=$("$CS_BIN" -rm studio --force < /dev/null 2>&1) || rc=$?
    assert_eq "1 Error: cs -rm: cs cannot read the claims ($claim), so it cannot tell whether a job of studio still holds a checkout; nothing was removed; repair that claim by hand, or delete it once no job uses it, then remove studio" \
        "$rc $out" "a claim of the group cs cannot read refuses --force" || return 1
    assert_not_exists "$studio/.cs/local/jobs/1-1-1/outcome" "and no job is closed first" || return 1
    rm -r "$studio/.cs/local/jobs/1-1-1" && cp "$TEST_TMPDIR/claim" "$claim/claim" || return 1

    local record="$studio/.cs/local/jobs/$id" force
    mv "$record" "$TEST_TMPDIR/record" && mkdir "$record" && printf 'garbage\n' > "$record/job" || return 1
    for force in "" --force; do
        rc=0
        out=$("$CS_BIN" -rm studio $force <<< y 2>&1) || rc=$?
        assert_eq "1 Error: cs -rm: job studio/$id (game) still holds a checkout, and cs cannot read its record $record/job; nothing was removed; repair that record and close the job, or remove $record by hand once no claude works for it" \
            "$rc $out" "a job whose record cs cannot read keeps the group (${force:-no --force})" || return 1
    done
    rm -r "$record" && mv "$TEST_TMPDIR/record" "$record" || return 1

    mv "$studio" "$TEST_TMPDIR/elsewhere" && ln -s "$TEST_TMPDIR/elsewhere" "$studio" || return 1
    rc=0
    out=$("$CS_BIN" -rm studio --force < /dev/null 2>&1) || rc=$?
    assert_eq "1 Error: cs -rm: studio is a link to $TEST_TMPDIR/elsewhere, a folder with no entry of its own under $CS_SESSIONS_ROOT; a group must be a session under the sessions root; its jobs still hold a checkout: studio/$id (game); put the folder back under the sessions root, then close each again with /job close <id>" \
        "$rc $out" "a group only a link leads to is refused, with the way out" || return 1
    rm "$studio" && mv "$TEST_TMPDIR/elsewhere" "$studio" || return 1

    out=$("$CS_BIN" -rm studio --force < /dev/null 2>&1) || { echo "  FAIL: --force did not remove the group: $out"; return 1; }
    assert_not_exists "$studio" "the group is removed" || return 1
    assert_not_exists "$claim" "the claim on game's checkout is released" || return 1
    assert_not_exists "$copy" "and so is its copy" || return 1
}

_fold_in_c() {
    /usr/bin/env -i PATH="$PATH" LC_ALL=C /bin/bash -c 'source "$1"; _cs_fold "$2"' \
        bash "$SCRIPT_DIR/../lib/54-checkouts.sh" "$1"
}

test_fold_normalization() {
    local expected=$'cafe\314\201'
    assert_eq "$expected" "$(_fold_in_c café)" || return 1
    assert_eq "$expected" "$(_fold_in_c "$expected")" || return 1
}

test_fold_case() {
    local expected=$'a\314\210rt'
    assert_eq "$expected" "$(_fold_in_c Ärt)" || return 1
    assert_eq "$expected" "$(_fold_in_c ärt)" || return 1
}

_group_add_refused() {
    local rc=0 out
    out=$(_in_group studio add "$1" --consent no 2>&1) || rc=$?
    assert_eq 1 "$rc" "$out" || return 1
    assert_eq "Error: cs -group add: $1 $2" "$out" || return 1
}

test_group_folder_aliases() {
    create_test_session studio >/dev/null
    create_test_session game >/dev/null
    ln -s "$CS_SESSIONS_ROOT/studio" "$CS_SESSIONS_ROOT/team" || return 1
    ln -s "$CS_SESSIONS_ROOT/game" "$CS_SESSIONS_ROOT/play" || return 1
    _group_add_refused team "is this group itself" || return 1
    _in_group studio add game --consent no >/dev/null || return 1
    _group_add_refused play "is already a member of studio, as game; to change its consent, remove it with /group remove game and add it again" || return 1
}

test_group_folded_transcripts() {
    local root="$CS_SESSIONS_ROOT"
    create_test_session studio >/dev/null
    create_test_session game >/dev/null
    create_test_session art >/dev/null
    mv "$root/game" "$TEST_TMPDIR/Game-Art" && ln -s "$TEST_TMPDIR/Game-Art" "$root/game" || return 1
    mv "$root/art" "$TEST_TMPDIR/game_art" && ln -s "$TEST_TMPDIR/game_art" "$root/art" || return 1
    _in_group studio add game --consent no >/dev/null || return 1
    _group_add_refused art "shares a transcript folder with game." || return 1
}

test_group_linked_transcripts() {
    local root="$CS_SESSIONS_ROOT" base
    create_test_session studio >/dev/null
    create_test_session game >/dev/null
    create_test_session art >/dev/null
    base="$CS_TRANSCRIPTS_DIR/${root//[^A-Za-z0-9]/-}"
    mkdir "$base-game" && ln -s "$base-game" "$base-art" || return 1
    _in_group studio add game --consent no >/dev/null || return 1
    _group_add_refused art "shares a transcript folder with game." || return 1
}

test_group_member_line_break() {
    local folder="$TEST_TMPDIR/"$'game\nart'
    create_test_session studio >/dev/null
    create_test_session game >/dev/null
    mv "$CS_SESSIONS_ROOT/game" "$folder" && ln -s "$folder" "$CS_SESSIONS_ROOT/game" || return 1
    _group_add_refused game "has a line break in its folder path." || return 1
}

test_group_subfolder_checkout_key() {
    create_test_session studio >/dev/null
    create_test_session game >/dev/null
    git init -q "$TEST_TMPDIR" || return 1
    printf 'git_bookkeeping: exclude\n' > "$CS_SESSIONS_ROOT/game/.cs/local/state"
    _group_add_refused game "uses a different checkout key because the sessions root is inside the repository." || return 1
}

test_group_bracket_member_job() {
    local repo="$TEST_TMPDIR/repo" out rc=0
    create_test_session studio >/dev/null
    git init -q "$repo" && mkdir "$repo/art[1]" || return 1
    (cd "$repo/art[1]" && "$CS_BIN" -adopt art) || return 1
    _in_group studio add art --consent no >/dev/null || return 1
    printf 'brief\n' > "$TEST_TMPDIR/brief.md"
    out=$(_in_group studio job-new --member art --mode read --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq 1 "$rc" || return 1
    assert_eq "Error: cs -group job-new: art cannot take a job: its path holds [, ], *, ? or a line break" "$out" || return 1
}

run_test test_group_folder_aliases
run_test test_group_folded_transcripts
run_test test_group_linked_transcripts
run_test test_group_member_line_break
run_test test_group_subfolder_checkout_key
run_test test_group_bracket_member_job
run_test test_fold_normalization
run_test test_fold_case
run_test test_opening_a_group_attaches_each_member_as_its_own_token
run_test test_a_group_start_denies_its_claude_each_members_records
run_test test_a_group_start_denies_both_spellings_of_a_member_behind_a_linked_root
run_test test_a_linked_root_that_reads_as_a_pattern_keeps_the_physical_rules
run_test test_a_member_whose_path_is_not_utf8_is_left_out
run_test test_a_linked_root_that_is_not_utf8_keeps_the_physical_rules
run_test test_a_group_is_not_served_with_remote
run_test test_group_add_refuses_what_cannot_be_a_member
run_test test_group_add_and_rm_write_the_roster_and_the_consent
run_test test_group_list_gives_each_members_live_state
run_test test_group_list_finds_a_members_record_under_its_claude_name
run_test test_a_member_left_out_is_named_once_when_the_resume_fails
run_test test_a_mac_group_starts_under_its_launch_settings
run_test test_a_roster_change_waits_for_the_groups_next_start
run_test test_a_mac_root_group_denies_its_own_git_once

# A member whose .git is a file naming its git folder elsewhere, a linked
# worktree or a folder git init --separate-git-dir made (as a submodule's
# is), has its launch settings deny that git folder, and the common one a
# worktree shares, as well as the file.
test_a_mac_group_denies_the_git_folders_a_member_git_file_names() (
    local R="$CS_SESSIONS_ROOT" out want
    _on_a_mac || return 1
    create_test_session studio > /dev/null || return 1
    create_test_session_with_git base > /dev/null || return 1
    git -C "$R/base" worktree add -q -b game "$R/game" > /dev/null 2>&1 || { echo "  FAIL: cannot add the worktree game"; return 1; }
    mkdir -p "$R/game/.cs/local" "$R/studio/art/.cs/local" "$TEST_TMPDIR/gitdirs" || return 1
    git init -q --separate-git-dir "$TEST_TMPDIR/gitdirs/art" "$R/studio/art" || { echo "  FAIL: cannot make art's git folder"; return 1; }
    printf '# Session\n' > "$R/game/CLAUDE.md" && printf '# Session\n' > "$R/studio/art/CLAUDE.md" &&
        ln -s "$R/studio/art" "$R/art" || return 1
    _in_group studio add game --consent no > /dev/null || return 1
    _in_group studio add art --consent no > /dev/null || return 1
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    want=$(jq -cn --arg R "$R" --arg T "$TEST_TMPDIR" \
        '[$R+"/game/.git", $R+"/base/.git/worktrees/game", $R+"/base/.git", $R+"/studio/art/.git", $T+"/gitdirs/art"]')
    assert_eq "$want" "$(jq -c '[.sandbox.filesystem.denyWrite[] | select(test("/[.]git$|/[.]git/|/gitdirs/"))]' "$R/.groups/launch/studio/settings.json")" \
        "each member's .git file, its git folder and the common one are denied" || return 1
)

# An exported CDPATH whose entry holds a .git leaves a member's git folders
# as they are: git names a plain checkout's common folder as the relative
# .git, which cd would look up in CDPATH first.
test_a_mac_group_denies_a_plain_checkout_members_own_git_under_a_cdpath() (
    local R="$CS_SESSIONS_ROOT" out rc=0
    _on_a_mac || return 1
    create_test_session studio > /dev/null || return 1
    create_test_session_with_git game > /dev/null || return 1
    git init -q "$TEST_TMPDIR/elsewhere" || { echo "  FAIL: cannot make the repository elsewhere"; return 1; }
    _in_group studio add game --consent no > /dev/null || return 1
    out=$(CDPATH="$TEST_TMPDIR/elsewhere" "$CS_BIN" studio < /dev/null 2>&1) || rc=$?
    assert_eq 0 "$rc" "the start succeeds: $out" || return 1
    assert_eq "[\"$R/game/.git\"]" "$(jq -c '[.sandbox.filesystem.denyWrite[] | select(test("/[.]git$|/[.]git/"))]' "$R/.groups/launch/studio/settings.json")" \
        "the member's own .git is denied, and no .git in the CDPATH entry" || return 1
)

run_test test_a_mac_group_denies_the_git_folders_a_member_git_file_names
run_test test_a_mac_group_denies_a_plain_checkout_members_own_git_under_a_cdpath

# A member's git folder or common folder that holds [, ], *, ? or a line
# break refuses the start, as the sessions root does: its claude's sandbox
# would read the first as a pattern for other paths and split the second.
test_a_mac_group_start_refuses_a_git_folder_its_sandbox_would_misread() (
    local R="$CS_SESSIONS_ROOT" group member main out rc
    _on_a_mac || return 1
    for group in studio crew; do
        case "$group" in
            studio) member=game main="$TEST_TMPDIR/main [v2]" ;;
            crew) member=play main="$TEST_TMPDIR/main"$'\n'"two" ;;
        esac
        create_test_session "$group" > /dev/null || return 1
        git init -q "$main" && git -C "$main" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init ||
            { echo "  FAIL: cannot make the repository $main"; return 1; }
        git -C "$main" worktree add -q -b "$member" "$R/$member" > /dev/null 2>&1 || { echo "  FAIL: cannot add the worktree $member"; return 1; }
        mkdir -p "$R/$member/.cs/local" && printf '# Session\n' > "$R/$member/CLAUDE.md" || return 1
        _in_group "$group" add "$member" --consent no > /dev/null || return 1
        rc=0
        out=$("$CS_BIN" "$group" < /dev/null 2>&1) || rc=$?
        assert_eq "1" "$rc" "$group: the start is refused: $out" || return 1
        assert_eq "Error: $group: the git folder $main/.git/worktrees/$member of member folder $R/$member holds [, ], *, ? or a line break, which its claude's sandbox would read as a pattern. Move it to a path without them, then reopen." \
            "Error: ${out#*Error: }" "$group: the refusal names the git folder and its member" || return 1
        assert_not_exists "$R/.groups/launch/$group/settings.json" "$group: no launch settings are written" || return 1
    done
)

run_test test_a_mac_group_start_refuses_a_git_folder_its_sandbox_would_misread
run_test test_a_mac_group_start_refuses_a_member_git_cannot_place
run_test test_a_linux_group_starts_with_its_deny_rules_only
run_test test_a_mac_group_start_refuses_a_tier_that_widens_its_sandbox
run_test test_a_mac_group_start_denies_its_claude_the_commands_a_tier_excludes
run_test test_a_mac_group_start_refuses_a_tier_it_cannot_hold
run_test test_job_new_writes_the_record_and_jobs_lists_it
run_test test_job_new_refuses_a_job_it_cannot_record
run_test test_job_new_waits_for_the_roster_lock_and_refuses_without_it
run_test test_group_verbs_name_a_roster_lock_they_cannot_take
run_test test_claim_publish_names_a_claims_lock_it_cannot_take
run_test test_job_new_self_holds_the_checkout_for_one_job
run_test test_job_new_self_refuses_while_the_members_session_runs
run_test test_commit_paths_with_a_job_commits_and_records_each_commit
run_test test_job_close_gives_done_and_releases_the_claim
run_test test_job_close_refuses_done_over_an_unnamed_dirty_path
run_test test_job_close_gives_done_unverified_when_a_hook_left_a_path_differing
run_test test_job_close_writes_the_outcome_before_it_releases_the_claim
run_test test_group_rm_refuses_a_member_with_an_open_job
run_test test_job_close_of_a_read_job_refuses_done_over_a_changed_path
run_test test_a_shared_checkout_needs_accept_shared_and_closes_done_unverified
run_test test_job_new_self_shares_the_checkout_with_the_members_own_session
run_test test_job_close_gives_done_unverified_for_a_commit_off_head_or_outside_the_write_set
run_test test_commit_paths_with_a_job_refuses_a_read_job_and_another_branch
run_test test_a_job_whose_member_folder_is_gone_closes
run_test test_a_job_close_releases_its_claim_after_the_member_folder_is_made_again
run_test test_a_read_job_closes_as_done_with_the_sessions_root_inside_a_repository
run_test test_a_whole_checkout_job_commits_with_the_sessions_root_inside_the_members_checkout
run_test test_group_add_compares_sessions_by_identity
run_test test_group_add_keeps_the_spelling_of_a_numeric_member
run_test test_group_add_refuses_in_a_session_that_is_a_member
run_test test_group_add_refuses_in_an_encrypted_session
run_test test_a_job_commit_is_recorded_only_in_its_own_jobs_claim
run_test test_a_claim_release_removes_cs_stage_files_and_names_a_foreign_file
run_test test_job_new_self_refuses_a_stale_claim
run_test test_a_stale_looking_claim_keeps_its_commits_through_another_groups_job_new
run_test test_job_new_self_names_a_stale_claim_under_another_key
run_test test_a_refused_close_leaves_no_child_holding_the_helpers_lock
run_test test_job_close_goes_ahead_when_it_cannot_make_the_helpers_lock
run_test test_a_read_job_closes_as_done_over_cs_records_under_a_sessions_root_in_a_repository
run_test test_a_group_named_in_another_letter_case_records_its_on_disk_name
run_test test_a_claim_cs_cannot_read_makes_the_job_state_unknown
run_test test_job_close_releases_every_claim_that_names_the_job
run_test test_accept_head_re_records_head_and_branch_and_keeps_the_commits
run_test test_a_job_commit_moves_head_and_a_refused_accept_head_records_nothing
run_test test_a_job_call_that_waits_for_the_lock_starts_from_the_head_the_call_before_it_left
run_test test_a_job_call_that_exits_5_keeps_the_close_from_saying_done
run_test test_a_job_call_that_cannot_prove_its_commit_keeps_the_close_from_saying_done
run_test test_a_job_call_whose_end_cs_cannot_record_keeps_the_close_from_saying_done
run_test test_a_job_call_that_cannot_read_its_mark_back_leaves_no_line_of_its_own
run_test test_a_killed_job_call_keeps_the_close_from_saying_done
run_test test_a_call_without_a_job_dies_by_the_signal_that_ends_it
run_test test_commit_paths_with_a_job_refuses_a_taker_that_is_no_session_name
run_test test_a_commit_the_claim_cannot_record_leaves_head_where_it_was
run_test test_a_group_opened_through_a_link_records_its_folders_name
run_test test_a_group_whose_folder_only_links_reach_is_refused
run_test test_an_open_job_of_a_group_that_became_link_only_says_how_to_finish
run_test test_the_users_own_dot_files_at_a_sessions_root_at_a_repositorys_top_stay_changed_paths
run_test test_only_the_names_cs_makes_at_a_sessions_root_at_a_repositorys_top_are_cs_records
run_test test_job_new_refuses_a_record_cs_keeps_named_through_a_link_or_another_case
run_test test_a_claim_folder_under_a_name_that_is_no_key_holds_nothing
run_test test_job_new_refuses_beside_a_claim_under_another_key_it_cannot_read
run_test test_job_close_refuses_over_a_helpers_lock_it_cannot_open
run_test test_job_close_refuses_a_link_where_the_helpers_lock_goes
run_test test_job_new_names_a_claim_on_the_checkout_it_cannot_read
run_test test_a_job_spawn_carries_its_job_on_seed_line_2_with_the_members_consent
run_test test_job_send_spawns_a_consenting_closed_member_over_the_jobs_claim
run_test test_a_spawned_members_window_takes_its_job_and_writes_the_snapshot
run_test test_a_seed_whose_job_is_over_is_dropped_and_a_wrong_one_stops_the_open
run_test test_the_checkout_gate_refuses_an_open_of_a_member_a_job_holds
run_test test_the_checkout_gate_shares_the_checkout_on_y
run_test test_an_open_the_checkout_gate_refuses_writes_nothing_in_the_member
run_test test_a_hand_open_that_takes_the_jobs_seed_shares_nothing
run_test test_the_checkout_gate_asks_before_a_remote_serve
run_test test_the_checkout_gate_names_a_stale_claim_and_refuses_a_broken_one
run_test test_job_send_mails_a_running_or_unconsenting_member
run_test test_job_send_refuses_a_member_open_in_codex_alone
run_test test_cs_msg_never_takes_a_job_from_the_environment
run_test test_accepting_job_mail_takes_the_job_before_it_queues_the_task
run_test test_accepting_forged_job_mail_is_refused_with_nothing_queued
run_test test_a_job_sent_by_mail_and_by_spawn_is_taken_once
run_test test_an_accept_that_loses_the_take_keeps_the_winners_claim
run_test test_an_adopted_members_worker_commits_its_job
run_test test_an_open_that_took_its_job_and_stopped_delivers_the_brief_on_the_retry
run_test test_a_group_opened_through_a_link_sends_jobs_in_its_folders_name
run_test test_job_send_again_replaces_its_own_seed_and_a_failed_spawn_releases_its_claim
run_test test_job_send_again_follows_a_spawn_that_failed_after_staging_its_seed
run_test test_job_send_mails_a_member_that_runs_behind_its_jobs_claim
run_test test_a_groups_start_context_names_each_members_address
run_test test_a_roster_line_that_is_no_session_name_gets_no_address
run_test test_job_send_prints_the_members_address_after_the_send
run_test test_job_send_prints_the_address_for_a_dotted_member
run_test test_cs_rm_refuses_a_member_a_live_claim_names
run_test test_cs_rm_refuses_a_member_a_claim_names_once_its_confirm_is_answered
run_test test_cs_rm_waits_for_the_claims_lock_and_refuses_without_it
run_test test_cs_rm_refuses_a_worktree_a_claim_names_once_its_confirm_is_answered
run_test test_cs_rm_names_why_it_cannot_take_the_claims_lock
run_test test_cs_rm_of_a_worktree_takes_the_claims_lock_before_anything_else
run_test test_cs_rm_refuses_a_member_while_a_claim_holds_a_nul
run_test test_cs_rm_refuses_a_group_with_open_jobs
run_test test_cs_rm_force_abandons_a_groups_open_jobs
run_test test_cs_rm_refuses_a_group_whose_job_outcome_is_a_folder
run_test test_cs_rm_refuses_a_group_whose_closed_job_kept_its_claim
test_fenced_job_record() (
    local out rc=0 id
    _studio_with_game || return 1
    # job-new --fenced reads the managed settings; this machine's are not
    # the test's.
    export CS_CLAUDE_MANAGED_DIR="$HOME/managed" CS_CLAUDE_MANAGED_PREFS_DIR="$HOME/prefs"
    out=$(_in_group studio job-new --member game 2>&1) || rc=$?
    assert_eq "1 Error: Usage: cs -group job-new --member <m> --mode write|read (--write <path>)... [--self] [--fenced] --brief <file>" "$rc $out" "usage names the option" || return 1
    rc=0
    printf 'Paint\n' > "$TEST_TMPDIR/brief.md" || return 1
    local -a args=(studio job-new --member game --mode write --fenced --brief "$TEST_TMPDIR/brief.md")
    out=$(_in_group "${args[@]}" --write . 2>&1) || rc=$?
    assert_eq 1 "$rc" "root refused" || return 1
    assert_eq "Error: cs -group job-new: a fenced job cannot reserve the whole checkout (.)" "$out" "explicit root" || return 1
    rc=0
    id=$(_in_group "${args[@]}" --write art/ 2>&1) || rc=$?
    if [ "$(uname -s)" != Darwin ] || ! sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; then
        assert_eq 1 "$rc" "unsupported platform" || return 1
        assert_eq "Error: cs -group job-new: fenced jobs require working sandbox-exec on macOS (platform $(uname -s))" "$id" "platform named" || return 1
        return 0
    fi
    assert_eq 0 "$rc" "supported platform" || return 1
    assert_eq "fenced: yes" "$(grep '^fenced:' "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/job")" "job declares the fence" || return 1
    out=$(_in_group studio job-send "$id" 2>&1) || rc=$?
    assert_eq 1 "$rc" "dispatch disabled" || return 1
    assert_eq "Error: cs -group job-send: game has not consented to spawn for fenced job studio/$id. In studio, close all open jobs for game, including this one (cs -group job-close $id), then cs -group rm game. Run cs -group add game --consent yes and recreate this job with cs -group job-new." "$out" "no fallback to exclusive" || return 1
)

run_test test_fenced_job_record

# job-new --fenced reads the whole fence policy before it makes anything, so
# a job whose claude could never start leaves no job to close.
test_fenced_job_new_applies_the_policy() (
    local out rc=0 game="$CS_SESSIONS_ROOT/game" jobs="$CS_SESSIONS_ROOT/studio/.cs/local/jobs"
    _on_a_mac && _studio_with_game || return 1
    printf 'Paint\n' > "$TEST_TMPDIR/brief.md" || return 1
    local -a args=(studio job-new --member game --mode write --fenced --write art/ --brief "$TEST_TMPDIR/brief.md")
    mkdir "$game/ProjectSettings" && : > "$game/ProjectSettings/ProjectVersion.txt" || return 1
    out=$(_in_group "${args[@]}" 2>&1) || rc=$?
    assert_eq 1 "$rc" "a Unity member is refused: $out" || return 1
    assert_eq "Error: game: Unity projects take exclusive jobs; recreate the job without --fenced" "$out" "name the Unity rule" || return 1
    assert_not_exists "$jobs" "no job made for a Unity member" || return 1
    rm -r "$game/ProjectSettings" && mkdir -p "$HOME/.claude" || return 1
    echo '{"sandbox":{"excludedCommands":["git"]}}' > "$HOME/.claude/settings.json"
    rc=0
    out=$(_in_group "${args[@]}" 2>&1) || rc=$?
    assert_eq 1 "$rc" "excluded commands are refused: $out" || return 1
    assert_eq "Error: game: sandbox.excludedCommands in $HOME/.claude/settings.json" "$out" "name key and file" || return 1
    assert_not_exists "$jobs" "no job made beside excluded commands" || return 1
    echo '{}' > "$HOME/.claude/settings.json"
    rc=0
    out=$(_in_group "${args[@]}" 2>&1) || rc=$?
    assert_eq 0 "$rc" "the same job is made once nothing stands against it: $out" || return 1
    assert_eq "fenced: yes" "$(grep '^fenced:' "$jobs/$out/job")" "it declares the fence" || return 1
)

run_test test_fenced_job_new_applies_the_policy

# Hand-build a supported job record so the routing test also runs on Linux.
_fenced_game_job() {
    _on_a_mac || return 1
    local job="$CS_SESSIONS_ROOT/studio/.cs/local/jobs/paint"
    _studio_with_consenting_game || return 1
    # The canary needs a disjoint member in the same checkout as game.
    mkdir -p "$CS_SESSIONS_ROOT/game/peer/.cs" || return 1
    ln -s "$CS_SESSIONS_ROOT/game/peer" "$CS_SESSIONS_ROOT/peer" || return 1
    printf 'peer\n' >> "$CS_SESSIONS_ROOT/studio/.cs/local/group/members" || return 1
    mkdir -p "$job" || return 1
    printf 'member: game\nmode: write\nself: no\nfenced: yes\nwrite: art/\ncreated: 1\n' > "$job/job" || return 1
    printf 'Paint\n' > "$job/brief.md"
}

# The claude started last got the fence of the take in <claim dir> as its
# only settings, no member folder and no permission mode.
_started_fenced() {  # claim dir, what
    assert_eq "$(printf '%s\n' --settings "$1/fence.json" --name)" "$(_argv | sed -n 1,3p)" "$2: the fence, then --name" || return 1
    assert_eq 1 "$(_argv | grep -c -e '^--settings' -e '^--add-dir' -e '^--permission-mode')" "$2: no other settings, folder or permission mode" || return 1
    assert_file_exists "$1/fence.json" "$2: the fence is written" || return 1
}

test_fenced_send_and_gate() (
    local out rc=0 dir game="$CS_SESSIONS_ROOT/game" seed="$CS_SESSIONS_ROOT/.spawn/game.seed" token
    _fenced_game_job || return 1
    # Each start also records whether claude finds the folder its guard's
    # first command writes in.
    echo "if [ -d '$game/.cs/local/job/requests' ]; then echo there; else echo absent; fi >> '$TEST_TMPDIR/slot'" >> "$TEST_TMPDIR/claude"
    dir="$(_claim_dir "$game")/fenced/studio@paint"
    out=$(_in_group studio job-send paint 2>&1) || rc=$?
    assert_eq 0 "$rc" "consenting member receives fenced spawn" || return 1
    assert_file_exists "$dir/claim" "published to fenced ref" || return 1
    assert_eq $'studio\tpaint' "$(sed -n 2p "$seed")" "matching seed" || return 1
    token=$(sed -n 1p "$seed") || return 1
    assert_not_exists "$game/.cs/local/job" "no request folder before the start" || return 1
    out=$(CS_UNATTENDED=1 CS_SPAWN_TOKEN="$token" "$CS_BIN" game </dev/null 2>&1) || rc=$?
    assert_eq 0 "$rc" "the job's own window opens: $out" || return 1
    _started_fenced "$dir" "spawned window" || return 1
    assert_eq there "$(cat "$TEST_TMPDIR/slot")" "the request folder as claude starts" || return 1
    assert_eq "Spawned by studio. Before anything else, run cs's fence check, as one Bash call: cs -fence-check $(cat "$dir/fence.launch"). Your brief is .cs/brief.md: read it first. Then begin. Send results with: cs -msg studio -k result \"...\". cs answers each commit or result with a receipt. Acknowledge it with cs -request-ack <operation>; until then cs refuses the next request." \
        "$(_argv | tail -n 1)" "the prompt gives the fence check and says how to go on after a request" || return 1
    assert_eq "session: game" "$(sed -n 2p "$dir/taken")" "member is taker" || return 1
    assert_eq "launch: $token" "$(grep '^launch:' "$dir/taken")" "launch bound" || return 1
    assert_file_exists "$dir/snapshot" "snapshot before the start" || return 1
    assert_not_exists "$seed" "spent seed" || return 1
    # Its window closed, and the member is opened again by hand.
    rm -r "$TEST_TMPDIR/argv" "$game/.cs/local/job" || return 1
    grep -v '^claude_session_color:' "$game/.cs/local/state" > "$TEST_TMPDIR/state" || return 1
    { cat "$TEST_TMPDIR/state" && echo 'claude_session_color: red'; } > "$game/.cs/local/state" || return 1
    out=$("$CS_BIN" game <<< y 2>&1) || rc=$?
    assert_eq 0 "$rc" "the taker opens again: $out" || return 1
    _started_fenced "$dir" "reopened by hand" || return 1
    assert_eq "Before anything else, run cs's fence check, as one Bash call: cs -fence-check $(cat "$dir/fence.launch"). Then wait for my next message." \
        "$(_argv | tail -n 1)" "the reopened claude gets the fence check, not the color" || return 1
    assert_eq $'there\nthere' "$(cat "$TEST_TMPDIR/slot")" "the request folder as the reopened claude starts" || return 1
    # That resume fails, and the same open starts a second claude.
    cat > "$TEST_TMPDIR/claude" << STUB
#!/bin/bash
printf '%s\n' "\$@" >> "$TEST_TMPDIR/argv-all"
case "\$*" in *--resume*) exit 1 ;; esac
exit 0
STUB
    out=$("$CS_BIN" game <<< y 2>&1) || rc=$?
    assert_eq 0 "$rc" "the second claude ends well: $out" || return 1
    assert_eq "$(printf '%s\n' --settings "$dir/fence.json" --name --settings "$dir/fence.json" --name)" \
        "$(grep -A 2 '^--settings' "$TEST_TMPDIR/argv-all" | grep -v '^--$')" "both starts carry the fence" || return 1
    assert_eq 2 "$(grep -o 'cs -fence-check [0-9a-f]\{32\}' "$TEST_TMPDIR/argv-all" | sort -u | wc -l | tr -d ' ')" "each start has a check of its own" || return 1
    assert_eq "cs -fence-check $(cat "$dir/fence.launch")" "$(grep -o 'cs -fence-check [0-9a-f]\{32\}' "$TEST_TMPDIR/argv-all" | tail -n 1)" "the second claude is given its own" || return 1
    # A roster written while the first claude ran would put other settings
    # beside the fence of the second, so the second does not start.
    cp "$TEST_TMPDIR/claude" "$TEST_TMPDIR/claude-plain" && mkdir -p "$game/.cs/local/group" || return 1
    sed "s|exit 1 ;;|echo backend > '$game/.cs/local/group/members'; exit 1 ;;|" "$TEST_TMPDIR/claude-plain" > "$TEST_TMPDIR/claude"
    out=$("$CS_BIN" game <<< y 2>&1) || rc=$?
    assert_eq "1 cannot start with the fence of $dir/claim beside --add-dir=$CS_SESSIONS_ROOT/backend --settings $CS_SESSIONS_ROOT/.groups/launch/game/settings.json
Error: cannot prepare fenced settings for game" "$rc $(printf '%s\n' "$out" | tail -2)" "the fence takes no other settings beside it" || return 1
    cp "$TEST_TMPDIR/claude-plain" "$TEST_TMPDIR/claude" && rm -r "$game/.cs/local/group" || return 1
    # Nor is there a start with no folder for the worker's requests.
    rm -r "$TEST_TMPDIR/argv-all" "$game/.cs/local/job" && : > "$game/.cs/local/job" || return 1
    rc=0
    out=$("$CS_BIN" game <<< y 2>&1) || rc=$?
    assert_eq "1 Error: cannot prepare fenced settings for game" "$rc $(printf '%s\n' "$out" | tail -1)" "no request folder, no start" || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c '^mkdir: .*Not a directory$')" "mkdir says why: $out" || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c "^cannot make .*$game/.cs/local/job/requests$")" "cs names the folder: $out" || return 1
    assert_not_exists "$TEST_TMPDIR/argv-all" "claude never started" || return 1
    rm "$game/.cs/local/job" || return 1
    rc=0
    # A fence cs cannot write is no fence, so nothing starts.
    rm "$dir/fence.json" && ln -s "$TEST_TMPDIR/elsewhere" "$dir/fence.json" || return 1
    out=$("$CS_BIN" game <<< y 2>&1) || rc=$?
    assert_eq "1 Error: cannot prepare fenced settings for game" "$rc $(printf '%s\n' "$out" | tail -1)" "no fence, no start" || return 1
    assert_not_exists "$TEST_TMPDIR/argv-all" "claude never started" || return 1
)

run_test test_fenced_send_and_gate

# A closed fenced job keeps its reservation while its worker's claude runs,
# as that claude started with the job's write grant.
test_fenced_close_waits_for_the_worker() (
    local out rc=0 dir token
    _fenced_game_job && _in_group studio job-send paint > /dev/null || return 1
    dir="$(_claim_dir "$CS_SESSIONS_ROOT/game")/fenced/studio@paint"
    token=$(sed -n 1p "$CS_SESSIONS_ROOT/.spawn/game.seed") || return 1
    # The worker's claude is up while studio closes the job.
    cat > "$TEST_TMPDIR/claude" << STUB
#!/bin/bash
[ "\$*" != --version ] || { echo '2.1.337 (Claude Code)'; exit 0; }
export CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/studio" CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/studio/.cs"
"$CS_BIN" -group job-close paint --as abandoned > "$TEST_TMPDIR/close" 2>&1
echo "exit \$?" >> "$TEST_TMPDIR/close"
STUB
    out=$(CS_SPAWN_TOKEN="$token" "$CS_BIN" game < /dev/null 2>&1) || { echo "  FAIL: the job's window did not open: $out"; return 1; }
    assert_eq "Error: session game still runs with the fence of studio/paint; its reservation stays until that session is closed
Error: job studio/paint is closed as abandoned, but its claim on game's checkout stays; run cs -group job-close paint again to release it
exit 1" "$(cat "$TEST_TMPDIR/close")" "the close names the session to end" || return 1
    assert_file_exists "$dir/claim" "the reservation stays" || return 1
    assert_file_exists "$dir/fence.json" "so does the fence the claude started with" || return 1
    # Its session lock is gone, but the process list shows a claude of game.
    local stays="Error: job studio/paint is closed as abandoned, but its claim on game's checkout stays; run cs -group job-close paint again to release it" what
    printf 'claude --name game\n' > "$TEST_TMPDIR/ps-lines"
    out=$(_in_group studio job-close paint --as abandoned 2>&1) || rc=$?
    assert_eq "1 Error: session game still runs with the fence of studio/paint; its reservation stays until that session is closed
$stays" "$rc $out" "a claude in the process list alone keeps the reservation" || return 1
    # Neither a take that names no session nor a process list cs cannot read
    # shows that the worker stopped.
    cp "$dir/taken" "$TEST_TMPDIR/taken" || return 1
    for what in session processes; do
        : > "$TEST_TMPDIR/ps-lines"
        case "$what" in
            session) grep -v '^session: ' "$TEST_TMPDIR/taken" > "$dir/taken" || return 1 ;;
            processes) rm "$TEST_TMPDIR/ps-lines" || return 1 ;;
        esac
        rc=0
        out=$(_in_group studio job-close paint --as abandoned 2>&1) || rc=$?
        assert_eq "1 Error: cannot confirm that all writers of studio/paint stopped; its reservation stays
$stays" "$rc $out" "no $what to read keeps the reservation" || return 1
        cp "$TEST_TMPDIR/taken" "$dir/taken" || return 1
    done
    : > "$TEST_TMPDIR/ps-lines"
    rc=0
    out=$(_in_group studio job-close paint --as abandoned 2>&1) || rc=$?
    assert_eq 0 "$rc" "the next close releases it: $out" || return 1
    assert_not_exists "$dir" "the reservation is gone" || return 1
)

run_test test_fenced_close_waits_for_the_worker

# A closed job keeps its group while its worker's claude runs, as the claim
# of a group that is no session holds nothing: cs -rm refuses, and --force
# is refused by the release, however often it runs. A link to the group's
# folder goes alone. Once that claude has ended, --force releases the claim
# and removes the group.
test_cs_rm_waits_for_the_worker_of_a_closed_job() (
    local out rc dir token try studio="$CS_SESSIONS_ROOT/studio"
    _fenced_game_job && _in_group studio job-send paint > /dev/null || return 1
    dir="$(_claim_dir "$CS_SESSIONS_ROOT/game")/fenced/studio@paint"
    token=$(sed -n 1p "$CS_SESSIONS_ROOT/.spawn/game.seed") || return 1
    out=$(CS_SPAWN_TOKEN="$token" "$CS_BIN" game < /dev/null 2>&1) || { echo "  FAIL: the job's window did not open: $out"; return 1; }
    printf 'claude --name game\n' > "$TEST_TMPDIR/ps-lines"
    for try in first second; do
        rc=0
        out=$("$CS_BIN" -rm studio --force < /dev/null 2>&1) || rc=$?
        assert_eq "1 Error: session game still runs with the fence of studio/paint; its reservation stays until that session is closed
Error: job studio/paint is closed as abandoned, but its claim on game's checkout stays; run cs -group job-close paint again to release it" \
            "$rc $out" "the $try --force names the session to end" || return 1
        assert_file_exists "$studio/.cs/local/jobs/paint/job" "the group stays after the $try --force" || return 1
        assert_file_exists "$dir/claim" "and so does the reservation" || return 1
    done
    rc=0
    out=$("$CS_BIN" -rm studio <<< y 2>&1) || rc=$?
    assert_eq "1 Error: cs -rm: studio has jobs that still hold a checkout: studio/paint (game); end each member's session, then close each again with /job close <id> in studio, or add --force" \
        "$rc $out" "without --force the refusal names the job" || return 1
    ln -s "$studio" "$CS_SESSIONS_ROOT/alias" || return 1
    out=$("$CS_BIN" -rm alias --force < /dev/null 2>&1) || { echo "  FAIL: a link to the group does not go alone: $out"; return 1; }
    assert_file_exists "$dir/claim" "the link took no reservation with it" || return 1
    : > "$TEST_TMPDIR/ps-lines"
    out=$("$CS_BIN" -rm studio --force < /dev/null 2>&1) || { echo "  FAIL: --force did not remove the group: $out"; return 1; }
    assert_not_exists "$dir" "the reservation is released" || return 1
    assert_not_exists "$studio" "the group is removed" || return 1
)

run_test test_cs_rm_waits_for_the_worker_of_a_closed_job

# claude remote-control takes no settings file, so no fenced take is served:
# not by the window spawned for the job, nor by its taker opened by hand.
test_fenced_take_is_not_served_remotely() (
    local out rc=0 seed="$CS_SESSIONS_ROOT/.spawn/game.seed" token
    _fenced_game_job && _in_group studio job-send paint > /dev/null || return 1
    cp "$seed" "$TEST_TMPDIR/seed" && token=$(sed -n 1p "$seed") || return 1
    out=$(CS_SPAWN_TOKEN="$token" "$CS_BIN" game --remote < /dev/null 2>&1) || rc=$?
    assert_eq 1 "$rc" "the spawned window is not served" || return 1
    assert_eq "Error: game's checkout is reserved by fenced job studio/paint" "$(printf '%s\n' "$out" | tail -1)" "the job is not taken" || return 1
    cmp -s "$seed" "$TEST_TMPDIR/seed" || { echo "  FAIL: the seed is not staged as it was"; return 1; }
    out=$(CS_SPAWN_TOKEN="$token" "$CS_BIN" game < /dev/null 2>&1) || { echo "  FAIL: the job's window did not open: $out"; return 1; }
    rm "$TEST_TMPDIR/argv" || return 1
    rc=0
    out=$("$CS_BIN" game --remote < /dev/null 2>&1) || rc=$?
    assert_eq 1 "$rc" "the taker is not served" || return 1
    assert_eq "Error: fenced job studio/paint is taken by game, and claude remote-control starts without its fence; open it with: cs game" \
        "$(printf '%s\n' "$out" | tail -1)" "the refusal names the open to use" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "claude never started" || return 1
)

run_test test_fenced_take_is_not_served_remotely

# /finish merges and removes a worktree, all in the .git the fence closes to
# the taker's claude, so the open that would run it says so.
test_fenced_take_finishes_no_feature() (
    local out rc=0 token
    _fenced_game_job && _in_group studio job-send paint > /dev/null || return 1
    token=$(sed -n 1p "$CS_SESSIONS_ROOT/.spawn/game.seed") || return 1
    out=$(CS_SPAWN_TOKEN="$token" "$CS_BIN" game < /dev/null 2>&1) || { echo "  FAIL: the job's window did not open: $out"; return 1; }
    rm "$TEST_TMPDIR/argv" || return 1
    out=$("$CS_BIN" game -finish sky < /dev/null 2>&1) || rc=$?
    assert_eq 1 "$rc" "the open is refused" || return 1
    assert_eq "Error: fenced job studio/paint is taken by game, and its fence closes .git, where /finish merges; close the job, then run: cs game -finish sky" \
        "$(printf '%s\n' "$out" | tail -1)" "the refusal names the job and the way on" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "claude never started" || return 1
)

run_test test_fenced_take_finishes_no_feature

test_fenced_send_running_member() (
    local game="$CS_SESSIONS_ROOT/game" out rc=0
    _fenced_game_job || return 1
    printf 'claude --name game\n' > "$TEST_TMPDIR/ps-lines" || return 1
    out=$(_in_group studio job-send paint 2>&1) || rc=$?
    assert_eq 0 "$rc" "running member receives mail" || return 1
    assert_eq "Fenced job studio/paint: close and reopen game to take it. Ask studio to resend after you close game." \
        "$(jq -r .body "$game/.cs/local/mail/new"/*.json)" "reopen instructions" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/game.seed" "no seed staged" || return 1
    assert_not_exists "$(_claim_dir "$game")/fenced/studio@paint/claim" "not reserved while running" || return 1
)

run_test test_fenced_send_running_member

test_job_new_describes_fenced_file() (
    local base out rc=0
    _studio_with_game || return 1
    printf "Paint\n" > "$TEST_TMPDIR/brief.md" || return 1
    base=$(_claim_dir "$CS_SESSIONS_ROOT/game") || return 1
    mkdir -p "$base" || return 1
    : > "$base/fenced" || return 1
    out=$(_in_group studio job-new --member game --mode write --write art/ --self --brief "$TEST_TMPDIR/brief.md" 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse the malformed container" || return 1
    assert_eq "Error: cs -group job-new: cs could not tell who writes in $CS_SESSIONS_ROOT/game: $base/fenced is not a folder cs can list" \
        "$out" "name the unlistable fenced folder" || return 1
)

run_test test_job_new_describes_fenced_file

test_job_send_describes_fenced_file() (
    local base out rc=0 id
    _studio_with_game || return 1
    printf "Paint\n" > "$TEST_TMPDIR/brief.md" || return 1
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    base="$CS_SESSIONS_ROOT/.checkouts/1-2"
    mkdir -p "$base" || return 1
    : > "$base/fenced" || return 1
    out=$(_in_group studio job-send "$id" 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse the malformed container" || return 1
    assert_eq "Error: cs -group job-send: cs cannot read the claims, as $base/fenced is not a folder cs can list, so the state of job $id is unknown" \
        "$out" "name the unlistable fenced folder" || return 1
)

run_test test_job_send_describes_fenced_file

test_job_close_describes_fenced_file() (
    local base out rc=0 id
    _studio_with_game || return 1
    printf "Paint\n" > "$TEST_TMPDIR/brief.md" || return 1
    id=$(_in_group studio job-new --member game --mode write --write art/ --brief "$TEST_TMPDIR/brief.md") || return 1
    base="$CS_SESSIONS_ROOT/.checkouts/1-2"
    mkdir -p "$base" || return 1
    : > "$base/fenced" || return 1
    out=$(_in_group studio job-close "$id" --as abandoned 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse the malformed container" || return 1
    assert_eq "Error: cs -group job-close: cs cannot read the claims, as $base/fenced is not a folder cs can list; job studio/$id stays open" \
        "$out" "name the unlistable fenced folder" || return 1
)

run_test test_job_close_describes_fenced_file

test_fenced_failed_take_recovery() (
    local dir out token rc=0 seed="$CS_SESSIONS_ROOT/.spawn/game.seed" hint
    _fenced_game_job || return 1
    _in_group studio job-send paint >/dev/null || return 1
    dir="$(_claim_dir "$CS_SESSIONS_ROOT/game")/fenced/studio@paint"
    token=$(sed -n 1p "$seed") || return 1
    mkdir "$TEST_TMPDIR/fail-snapshot" || return 1
    export REAL_MKTEMP
    REAL_MKTEMP=$(type -P mktemp) || return 1
    cat > "$TEST_TMPDIR/fail-snapshot/mktemp" <<'SH'
#!/bin/sh
case "$PWD/$1" in */studio@paint/.snapshot.XXXXXX) exit 1 ;; esac
exec "$REAL_MKTEMP" "$@"
SH
    chmod +x "$TEST_TMPDIR/fail-snapshot/mktemp" || return 1
    out=$(PATH="$TEST_TMPDIR/fail-snapshot:$PATH" CS_UNATTENDED=1 CS_SPAWN_TOKEN="$token" "$CS_BIN" game </dev/null 2>&1) || rc=$?
    assert_not_exists "$dir/taken" "snapshot failed before taken" || return 1
    assert_eq 1 "$rc" "failed after token" || return 1
    hint="Error: fenced take of studio/paint is incomplete. Do not retry or re-send. If the attempt has stopped and the job is not taken, run cs -group job-close paint --as abandoned in studio. This closes the job. Create it again with cs -group job-new."
    assert_eq "$hint" "$(printf '%s\n' "$out" | tail -1)" "recovery on failure" || return 1
    rc=0
    out=$(_in_group studio job-send paint 2>&1) || rc=$?
    assert_eq 1 "$rc" "no futile re-send" || return 1
    assert_eq "$hint" "$out" "same recovery" || return 1
    assert_eq "$token" "$(sed -n 1p "$seed")" "seed unchanged" || return 1
    _in_group studio job-close paint --as abandoned >/dev/null || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.checkouts/.takers/game" "close clears token" || return 1
    assert_not_exists "$seed" "abandon clears the failed spawn" || return 1
)

run_test test_fenced_failed_take_recovery

test_fenced_incomplete_other_job() (
    local out rc=0 base dir jobs="$CS_SESSIONS_ROOT/studio/.cs/local/jobs"
    _fenced_game_job || return 1
    _in_group studio job-send paint >/dev/null || return 1
    base=$(_claim_dir "$CS_SESSIONS_ROOT/game") || return 1
    dir="$base/fenced/studio@paint"
    mkdir -p "$CS_SESSIONS_ROOT/.checkouts/.takers" "$jobs/other" || return 1
    printf '%s\037%s\037%s\n' "${base##*/}/fenced/studio@paint" "$(cat "$dir/.generation")" "$(sed -n 's/^member-id: //p' "$dir/claim")" > "$CS_SESSIONS_ROOT/.checkouts/.takers/game" || return 1
    sed 's|write: art/|write: docs/|' "$jobs/paint/job" > "$jobs/other/job" || return 1
    cp "$jobs/paint/brief.md" "$jobs/other/brief.md" || return 1
    out=$(_in_group studio job-send other 2>&1) || rc=$?
    assert_eq 1 "$rc" "other job refused" || return 1
    assert_eq "Error: fenced take of studio/paint is incomplete. Do not retry or re-send. If the attempt has stopped and the job is not taken, run cs -group job-close paint --as abandoned in studio. This closes the job. Create it again with cs -group job-new." "$out" "recover the job owning the token" || return 1
    assert_not_exists "$base/fenced/studio@other/claim" "no second reservation" || return 1
)

run_test test_fenced_incomplete_other_job

test_abandon_keeps_replacement_seed() (
    local seed="$CS_SESSIONS_ROOT/.spawn/game.seed"
    _fenced_game_job || return 1
    _in_group studio job-send paint >/dev/null || return 1
    printf 'replacement\nstudio\tpaint\n' > "$seed" || return 1
    _in_group studio job-close paint --as abandoned >/dev/null || return 1
    assert_eq replacement "$(head -1 "$seed")" "different spawn preserved" || return 1
)

run_test test_abandon_keeps_replacement_seed

test_abandon_unremovable_seed() (
    local seed="$CS_SESSIONS_ROOT/.spawn/game.seed" out rc=0
    _fenced_game_job || return 1
    _in_group studio job-send paint >/dev/null || return 1
    chmod 555 "${seed%/*}" || return 1
    out=$(_in_group studio job-close paint --as abandoned 2>&1 >/dev/null) || rc=$?
    chmod 755 "${seed%/*}" || return 1
    assert_eq 0 "$rc" "abandon succeeds" || return 1
    assert_file_exists "$seed" "seed remains" || return 1
    assert_eq "Cannot remove $seed for studio/paint. Restore write access to its directory. Only if the seed still matches the abandoned job and its last spawn token, run rm -- $(printf '%q' "$seed")" "$out" "one actionable warning" || return 1
)

run_test test_abandon_unremovable_seed

test_fenced_send_damaged_identity() (
    local base dir token gen out rc damage file
    local seed="$CS_SESSIONS_ROOT/.spawn/game.seed" sent="$CS_SESSIONS_ROOT/studio/.cs/local/jobs/paint/sent"
    _fenced_game_job || return 1
    _in_group studio job-send paint >/dev/null || return 1
    base=$(_claim_dir "$CS_SESSIONS_ROOT/game") || return 1
    dir="$base/fenced/studio@paint"
    token="$CS_SESSIONS_ROOT/.checkouts/.takers/game"
    mkdir -p "${token%/*}" || return 1
    gen=$(cat "$dir/.generation") || return 1
    for damage in missing malformed; do
        if [ "$damage" = missing ]; then
            printf '%s\037%s\n' "${base##*/}/fenced/studio@paint" "$gen" > "$token" || return 1
        else
            printf '%s\037%s\037bad\n' "${base##*/}/fenced/studio@paint" "$gen" > "$token" || return 1
        fi
        for file in "$seed" "$sent" "$dir/claim" "$dir/.generation" "$token"; do
            cp "$file" "$TEST_TMPDIR/${file##*/}.before" || return 1
        done
        rc=0
        out=$(_in_group studio job-send paint 2>&1) || rc=$?
        assert_eq 1 "$rc" "$damage identity blocks resend" || return 1
        assert_eq "Cannot read a valid taker token at $token. Only after confirming all writers stopped and the token is invalid, remove it with: rm -- $(printf '%q' "$token")" "$out" "$damage token recovery" || return 1
        for file in "$seed" "$sent" "$dir/claim" "$dir/.generation" "$token"; do
            cmp -s "$file" "$TEST_TMPDIR/${file##*/}.before" || return 1
        done
    done
)

run_test test_fenced_send_damaged_identity

_coordinator() {
    _studio_with_game || return 1
    export CS_GROUP_LAUNCH=0123456789abcdef0123456789abcdef
    export CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/studio"
    export CLAUDE_SESSION_META_DIR="$CLAUDE_SESSION_DIR/.cs"
    launch_dir="$CS_SESSIONS_ROOT/.groups/launch/studio"
    slot="$CLAUDE_SESSION_META_DIR/group-requests"
    journal="$CS_SESSIONS_ROOT/.groups/requests/studio"
    op="$CS_GROUP_LAUNCH.1"
    mkdir -p "$launch_dir" || return 1
    echo "$CS_GROUP_LAUNCH" > "$launch_dir/launch"
    trap 'chmod 755 "$launch_dir"' EXIT
    chmod 555 "$launch_dir"
}

_group_codec() {
    _request_codec "$1" "$slot" "$CLAUDE_SESSION_DIR" "$CS_GROUP_LAUNCH" "" 1 group "${@:2}"
}

_group_bad_envelope() (
    _coordinator || return 1
    source "$SCRIPT_DIR/../lib/54-requests.sh"
    mkdir -p "$slot" "$journal" || return 1
    local out rc=0
    printf '{"action":"group","fields":{},"launch":"%s","sequence":1,"verb":"list","version":1}' "$CS_GROUP_LAUNCH" |
        perl -0777 -pe "$1" > "$slot/$op" || return 1
    out=$(_group_codec accept "$journal" 2>&1) || rc=$?
    assert_eq "$op: $2" "$out" "reject $3" || return 1
    assert_eq 1 "$rc" "refusal status" || return 1
    assert_not_exists "$journal/$op" "no journal entry" || return 1
)

test_group_envelope() (
    _coordinator || return 1
    source "$SCRIPT_DIR/../lib/54-requests.sh"
    mkdir -p "$slot" "$journal" || return 1
    assert_eq queued "$(_group_codec submit list 2>&1)" "canonical group submission" || return 1
    assert_eq "$op" "$(_group_codec accept "$journal")" "accepted group request" || return 1
    cmp "$slot/$op" "$journal/$op/request"
)
run_test test_group_envelope
test_group_bad_verb() { _group_bad_envelope 's/list/jobs/' 'invalid group request' verb; }
run_test test_group_bad_verb
test_group_bad_extra() { _group_bad_envelope 's/1}$/1,"x":1}/' 'invalid group request' extra; }
run_test test_group_bad_extra
test_group_bad_missing() { _group_bad_envelope 's/"fields":{},//' 'invalid group request' missing; }
run_test test_group_bad_missing
test_group_bad_field() { _group_bad_envelope 's/{}/{"x":1}/' 'invalid group request' field; }
run_test test_group_bad_field
test_group_bad_required() { _group_bad_envelope 's/list/rm/' 'invalid group request' required; }
run_test test_group_bad_required
test_group_bad_duplicate() { _group_bad_envelope 's/1}$/1,"version":1}/' 'invalid group request' duplicate; }
run_test test_group_bad_duplicate
test_group_bad_trailing() { _group_bad_envelope 's/$/ /' 'invalid group request' trailing; }
run_test test_group_bad_trailing
test_group_bad_version() { _group_bad_envelope 's/1}$/2}/' 'invalid group request' version; }
run_test test_group_bad_version
test_group_bad_nul() { _group_bad_envelope 's/list/rm/;s/{}/{"member":"\\u0000"}/' 'invalid group request' nul; }
run_test test_group_bad_nul
test_group_bad_consent() { _group_bad_envelope 's/list/add/;s/{}/{"consent":"yes","member":"game"}/' 'invalid group request' consent; }
run_test test_group_bad_consent
test_group_bad_size() { _group_bad_envelope '$_="x"x1048577' 'oversized request' size; }
run_test test_group_bad_size
test_group_bad_body() { _group_bad_envelope 's/list/msg/;s/{}/qq|{"body":"|.("x"x8193).qq|","kind":"text","reply":"","to":"game"}|/e' 'invalid group request' body; }
run_test test_group_bad_body
test_group_bad_brief() { _group_bad_envelope 's/list/job-new/;s/{}/qq|{"brief":"|.("x"x65537).qq|","fenced":false,"member":"game","mode":"read","self":false,"writes":[]}|/e' 'invalid group request' brief; }
run_test test_group_bad_brief
test_group_bad_utf8() { _group_bad_envelope 's/list/\xff/' 'invalid request JSON' utf8; }
run_test test_group_bad_utf8

# A self job's commit carries the worker's commit options with no head and
# no digest: the paths on stdin, the leave file's paths, each dirty path.
test_group_commit_envelope() (
    _coordinator || return 1
    source "$SCRIPT_DIR/../lib/54-requests.sh"
    mkdir -p "$slot" "$journal" || return 1
    printf 'art/a.txt\0' > "$TEST_TMPDIR/paths"
    printf 'art/build.log\0' > "$TEST_TMPDIR/leave"
    assert_eq queued "$(_group_codec submit commit -m 'Paint the sky' --job studio/paint --include-dirty art/b.txt \
        --accept-shared --leave-file "$TEST_TMPDIR/leave" < "$TEST_TMPDIR/paths" 2>&1)" "self commit submission" || return 1
    assert_eq "$(printf '{"action":"group","fields":{"dirty":["art/b.txt"],"job":"studio/paint","leave":["art/build.log"],"message":"Paint the sky","paths":["art/a.txt"],"shared":true},"launch":"%s","sequence":1,"verb":"commit","version":1}' "$CS_GROUP_LAUNCH")" \
        "$(cat "$slot/$op")" "commit envelope" || return 1
    assert_eq "$op" "$(_group_codec accept "$journal")" "accepted commit request" || return 1
    cmp "$slot/$op" "$journal/$op/request"
)
run_test test_group_commit_envelope
test_group_bad_commit_head() { _group_bad_envelope 's/list/commit/;s/{}/{"dirty":[],"head":false,"job":"studio\/paint","leave":[],"message":"m","paths":[],"shared":false}/' 'invalid group request' head; }
run_test test_group_bad_commit_head
test_group_bad_commit_paths() { _group_bad_envelope 's/list/commit/;s/{}/{"dirty":[],"job":"studio\/paint","leave":[],"message":"m","paths":"art\/a.txt","shared":false}/' 'invalid group request' paths; }
run_test test_group_bad_commit_paths
test_group_bad_commit_git() { _group_bad_envelope 's/list/commit/;s/{}/{"dirty":[],"job":"studio\/paint","leave":[],"message":"m","paths":[".git\/config"],"shared":false}/' 'invalid group request' git; }
run_test test_group_bad_commit_git

test_group_worker_action() (
    _coordinator || return 1
    source "$SCRIPT_DIR/../lib/54-requests.sh"
    mkdir -p "$slot" "$journal" || return 1
    echo '{"action":"commit"}' > "$slot/$op"
    local out rc=0
    out=$(_group_codec accept "$journal" 2>&1) || rc=$?
    assert_eq "$op: unsupported action \"commit\"" "$out" "group rejects worker action" || return 1
    assert_eq 1 "$rc" "wrong runner" || return 1
    assert_not_exists "$journal/$op" "no accepted worker request" || return 1
)
run_test test_group_worker_action

_drain() { "$BASH" "$CS_BIN" -group-requests studio "$CS_GROUP_LAUNCH"; }

_group_refusal() {
    local expected="$1" out rc=0
    shift
    out=$("$@" 2>&1) || rc=$?
    assert_eq "$expected" "$out" "group refusal" || return 1
    assert_eq 1 "$rc" "refusal exit" || return 1
}

_stage_group() {
    source "$SCRIPT_DIR/../lib/54-requests.sh"
    mkdir -p "$slot" || return 1
    _group_codec submit "$@" >/dev/null
}

test_group_superseded() (
    _coordinator || return 1
    _stage_group list || return 1
    CS_GROUP_LAUNCH=fedcba9876543210fedcba9876543210
    _group_refusal "studio request $CS_GROUP_LAUNCH.1: superseded launch" _drain || return 1
    assert_not_exists "$journal" "no stale journal" || return 1
)

test_group_drain_wrong_action() (
    _coordinator || return 1
    mkdir "$slot"
    echo '{"action":"commit"}' > "$slot/$op"
    _group_refusal "$op: unsupported action \"commit\"" _drain || return 1
    assert_not_exists "$journal/$op" "no worker operation" || return 1
)

_lock_group_op() {
    exec 7< "$journal/$op"
    perl -e 'open my $d,"<&=7" or die; flock $d,6 or die'
}

test_group_drain_lock() (
    _coordinator || return 1
    _stage_group list || return 1
    mkdir -p "$journal/$op" || return 1
    _lock_group_op || return 1
    _group_refusal pending _drain 7<&- || return 1
    assert_not_exists "$journal/$op/request" "no acceptance while locked" || return 1
    assert_not_exists "$journal/$op/receipt" "no locked receipt" || return 1
    exec 7<&-
    _drain | jq -e '.exit==0 and (.output|startswith("game"))' >/dev/null || return 1
    assert_file_exists "$journal/$op/receipt" "group journal" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.checkouts/.operations" "no worker journal" || return 1
)

run_test test_group_superseded
run_test test_group_drain_wrong_action
run_test test_group_drain_lock

_load_runner() {
    sed '$d' "$CS_BIN" > "$TEST_TMPDIR/runner.sh" || return 1
    source "$TEST_TMPDIR/runner.sh"
}

_stage_new() {
    printf 'paint\n\n' > "$TEST_TMPDIR/brief.md"
    _stage_group job-new "$TEST_TMPDIR/brief.md" game write no no art/ notes
}

test_group_request_new() (
    _coordinator && _stage_new || return 1
    local receipt id jobdir created
    cp "$TEST_TMPDIR/brief.md" "$TEST_TMPDIR/original"
    echo changed > "$TEST_TMPDIR/brief.md"
    receipt=$(_drain) || return 1
    id=$(jq -r .job <<< "$receipt")
    assert_eq "$(jq -cn --arg id "$id" --arg op "$op" '{operation:$op,state:"completed",exit:0,head:"-",diagnostic:"",output:($id+"\n"),job:$id}')" "$receipt" "created job receipt" || return 1
    jobdir="$CLAUDE_SESSION_META_DIR/local/jobs/$id"
    created=$(sed -n 's/^created: //p' "$jobdir/job")
    assert_eq "$(printf 'member: game\nmode: write\nself: no\nwrite: art/\nwrite: notes\ncreated: %s' "$created")" "$(cat "$jobdir/job")" "job and grants" || return 1
    cmp "$TEST_TMPDIR/original" "$jobdir/brief.md"
)

test_group_request_retry_new() (
    _coordinator && _stage_new || return 1
    local rc=0 id
    (
        _load_runner || exit 1
        _job_new() { exit 143; }
        _group_request_run studio "$CS_GROUP_LAUNCH"
    ) || rc=$?
    assert_eq 143 "$rc" "stop before job creation" || return 1
    assert_not_exists "$journal/$op/receipt" "signal leaves no receipt" || return 1
    id=$(cat "$journal/$op/intent")
    assert_eq "$id" "$(_drain | jq -er .job)" "retry uses reserved id" || return 1
    assert_eq "$id" "$(ls "$CLAUDE_SESSION_META_DIR/local/jobs")" "one job" || return 1
)
run_test test_group_request_new
run_test test_group_request_retry_new

_submit_guard() {
    local guard="$TEST_TMPDIR/guard"
    mkdir -p "$guard" || return 1
    cat > "$guard/ps" <<'STUB'
#!/bin/sh
: > "$CS_SUBMIT_SENTINEL"
exit 1
STUB
    chmod +x "$guard/ps" || return 1
    cp "$guard/ps" "$guard/tmux" || return 1
}

_coordinator_submit() {
    local id="$CS_GROUP_LAUNCH.$1" out rc=0
    shift
    find "$CS_SESSIONS_ROOT" "$HOME" | sort > "$TEST_TMPDIR/before"
    local guard="$TEST_TMPDIR/guard"
    _submit_guard || return 1
    out=$(PATH="$guard:$PATH" CS_PS_BIN="$guard/ps" CS_TMUX_BIN="$guard/tmux" \
        CS_SUBMIT_SENTINEL="$guard/called" "$@" 2>&1) || rc=$?
    assert_not_exists "$guard/called" "submission never calls ps or tmux" || return 1
    assert_eq "request $id queued; its result comes back after this command" "$out" "queue $id" || return 1
    assert_eq 0 "$rc" "submission exit" || return 1
    find "$CS_SESSIONS_ROOT" "$HOME" | grep -Fxv "$slot/$id" | sort > "$TEST_TMPDIR/after"
    if [ "$id" = "$op" ]; then
        grep -Fxv "$slot" "$TEST_TMPDIR/after" > "$TEST_TMPDIR/first"
        mv "$TEST_TMPDIR/first" "$TEST_TMPDIR/after"
    fi
    diff "$TEST_TMPDIR/before" "$TEST_TMPDIR/after" || return 1
    assert_file_exists "$slot/$id" "only the slot" || return 1
    _group_refusal "slot occupied" "$CS_BIN" -msg game hi || return 1
    assert_eq submitted "$("$CS_BIN" -request-status)" "awaiting drain" || return 1
    out=$(_drain) || return 1
    assert_eq 0 "$(jq -r .exit <<< "$out")" "completed $out" || return 1
    assert_eq "$out" "$("$CS_BIN" -request-status "$id")" "receipt lookup" || return 1
    "$CS_BIN" -request-ack "$id" >/dev/null && _drain || return 1
    assert_not_exists "$slot/$id" "retired request" || return 1
}

_lookup_refusal() {
    local rc=0 out
    out=$("$CS_BIN" -request-status "$1" 2>"$TEST_TMPDIR/diagnostic") || rc=$?
    assert_eq "cs -request-status: $2" "$(cat "$TEST_TMPDIR/diagnostic")" "lookup diagnostic" &&
        assert_eq "" "$out" "no receipt output" && assert_eq 1 "$rc" "lookup exit"
}

test_group_lookup_pending() (
    _coordinator && "$CS_BIN" -msg game hi >/dev/null || return 1
    _lookup_refusal "$op" "no receipt for $op yet"
)
test_group_lookup_bad_id() (
    _coordinator || return 1
    _lookup_refusal nope "nope is not an operation id" &&
        _lookup_refusal $'no\npe\t' "no?pe? is not an operation id"
)
test_group_lookup_linked_receipt() (
    _coordinator && mkdir -p "$journal/$op" || return 1
    jq -cn --arg op "$op" '{operation:$op,state:"completed"}' > "$TEST_TMPDIR/notes"
    ln -s "$TEST_TMPDIR/notes" "$journal/$op/receipt" || return 1
    _lookup_refusal "$op" "cannot verify receipt for $op"
)
run_test test_group_lookup_linked_receipt

test_group_lookup_invalid_receipt() (
    _coordinator && mkdir -p "$journal/$op" || return 1
    echo '{}' > "$journal/$op/receipt"
    _lookup_refusal "$op" "cannot read receipt for $op"
)
test_group_lookup_duplicate() (
    _coordinator && mkdir -p "$journal/$op" "$CS_SESSIONS_ROOT/.groups/requests/art/$op" || return 1
    touch "$journal/$op/receipt" "$CS_SESSIONS_ROOT/.groups/requests/art/$op/receipt"
    _lookup_refusal "$op" "multiple receipts for $op"
)
run_test test_group_lookup_pending
run_test test_group_lookup_bad_id
run_test test_group_lookup_invalid_receipt
run_test test_group_lookup_duplicate

test_group_submit_sequence() (
    _coordinator || return 1
    create_test_session notes >/dev/null || return 1
    echo paint > "$TEST_TMPDIR/brief.md"
    _coordinator_submit 1 _in_group studio job-new --member game --mode read --brief "$TEST_TMPDIR/brief.md" || return 1
    _coordinator_submit 2 "$CS_BIN" -msg game hi || return 1
    _coordinator_submit 3 _in_group studio add notes --consent no || return 1
    grep -Fxq notes "$CLAUDE_SESSION_META_DIR/local/group/members" || return 1
    jq -e '.body=="hi" and .from=="studio"' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null
)

test_group_submit_consent() (
    _coordinator || return 1
    create_test_session notes >/dev/null || return 1
    _group_refusal "studio: add needs your approval; type: !cs -group add notes --consent yes" _in_group studio add notes --consent yes || return 1
    assert_eq game "$(cat "$CLAUDE_SESSION_META_DIR/local/group/members")" "unchanged roster" || return 1
    assert_not_exists "$slot" "no consent request" || return 1
)

_bad_brief() (
    _coordinator || return 1
    perl -e "$1" > "$TEST_TMPDIR/brief.md"
    _group_refusal "$op: $2" _in_group studio job-new --member game --mode read --brief "$TEST_TMPDIR/brief.md" || return 1
    assert_not_exists "$journal/$op" "no bad brief" || return 1
    assert_not_exists "$slot/$op" "no submission" || return 1
)
test_group_brief_size() { _bad_brief 'print "x"x65537' 'brief exceeds 65536 bytes'; }
test_group_brief_utf8() { _bad_brief 'print "\xff"' 'brief is not UTF-8'; }

run_test test_group_submit_sequence
run_test test_group_submit_consent
run_test test_group_brief_size
run_test test_group_brief_utf8

test_group_message_literal() (
    _coordinator || return 1
    _stage_group msg game text "" --reply || return 1
    assert_eq 0 "$(_drain | jq -r .exit)" "message body stays data" || return 1
    jq -e '.body=="--reply"' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null
)
run_test test_group_message_literal

_interrupt_group_mail() (
    _load_runner || exit 1
    _group_request_finish() { exit 143; }
    _group_request_run studio "$CS_GROUP_LAUNCH"
)

test_group_reconcile() (
    _coordinator || return 1
    local rc=0 first="$op" expected receipt
    "$CS_BIN" -msg game hi >/dev/null || return 1
    _interrupt_group_mail || rc=$?
    assert_eq 143 "$rc" "stop after mail" || return 1
    _group_refusal "uncertain operation $first requires review; type: !cs -group reconcile $first" _drain || return 1
    jq -es 'length==1 and .[0].body=="hi"' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null || return 1
    CS_GROUP_LAUNCH=fedcba9876543210fedcba9876543210
    echo "$CS_GROUP_LAUNCH" > "$launch_dir/launch"
    _in_group studio list --porcelain >/dev/null || return 1
    _group_refusal "uncertain operation $first requires review; type: !cs -group reconcile $first" _drain || return 1
    assert_not_exists "$journal/$CS_GROUP_LAUNCH.1/intent" "no other intent" || return 1
    _group_refusal "studio: reconcile needs your approval; type: !cs -group reconcile $first" _in_group studio reconcile "$first" || return 1
    assert_not_exists "$journal/$first/receipt" "no sandboxed review" || return 1
    chmod 755 "$launch_dir"
    expected=$(jq -cn --arg op "$first" '{operation:$op,state:"reviewed-uncertain",head:"-",reviewer:"user",found:"msg"}')
    receipt=$(_in_group studio reconcile "$first") || return 1
    assert_eq "$expected" "$receipt" "reviewed intent" || return 1
    assert_eq "$expected" "$(cat "$journal/$first/receipt")" "durable review" || return 1
    _group_refusal "cs -group reconcile: operation $first has a receipt; nothing to reconcile" _in_group studio reconcile "$first" || return 1
    _drain | jq -e '.exit==0' >/dev/null
)

test_group_reconcile_lock() (
    _coordinator || return 1
    chmod 755 "$launch_dir"
    _group_refusal "cs -group reconcile: studio has no operation $op" _in_group studio reconcile "$op" || return 1
    mkdir -p "$journal/$op"
    echo msg > "$journal/$op/intent"
    _lock_group_op || return 1
    _group_refusal "cs -group reconcile: operation $op is running; nothing to reconcile" _in_group studio reconcile "$op" 7<&- || return 1
    assert_not_exists "$journal/$op/receipt" "no review while running" || return 1
)
run_test test_group_reconcile
run_test test_group_reconcile_lock

# A member's control is the user's to give: from the group's sandbox, cs
# -group control refuses with the line to type and writes nothing; typed
# outside the sandbox, yes writes the grant and no takes it back, while a
# session that is no member and a word that is neither yes nor no are
# refused. Removing the member drops its line, and an add starts with no
# control, whatever line a missed delete left.
test_group_control_is_the_users_to_give() (
    _coordinator || return 1
    local file="$CS_SESSIONS_ROOT/.groups/control/studio" out
    _group_refusal "studio: control needs your approval; type: !cs -group control game yes" _in_group studio control game yes || return 1
    assert_not_exists "$file" "no grant from the sandbox" || return 1
    assert_not_exists "$slot" "no request queued" || return 1
    chmod 755 "$launch_dir"
    out=$(_in_group studio control game yes) || return 1
    assert_eq "game gives studio control: studio may queue tasks in game's queue and edit beside game's open session. Take it back with: !cs -group control game no" \
        "$out" "the grant says what it allows" || return 1
    assert_eq game "$(cat "$file")" "the grant names game" || return 1
    _group_refusal "Error: cs -group control: art is not a member of studio" _in_group studio control art yes || return 1
    _group_refusal "Error: Usage: cs -group control <member> yes|no" _in_group studio control game maybe || return 1
    assert_eq game "$(cat "$file")" "a refusal leaves the grant" || return 1
    out=$(_in_group studio control game no) || return 1
    assert_eq "studio has no control of game" "$out" "no takes the grant back" || return 1
    assert_not_exists "$file" "the file goes with its last line" || return 1
    _in_group studio control game yes > /dev/null || return 1
    _in_group studio rm game > /dev/null || return 1
    assert_not_exists "$file" "removing game drops its grant" || return 1
    printf 'game\n' > "$file"
    _in_group studio add game --consent no > /dev/null || return 1
    assert_not_exists "$file" "an add starts with no control" || return 1
)
run_test test_group_control_is_the_users_to_give

_retry_close() (
    _coordinator || return 1
    local id claim rc=0 receipt
    chmod 755 "$launch_dir"
    id=$(_self_job_on_game) || return 1
    claim=$(_claim_dir "$CS_SESSIONS_ROOT/game")
    chmod 555 "$launch_dir"
    _in_group studio job-close "$id" --as abandoned >/dev/null || return 1
    (
        _load_runner || exit 1
        if [ "$1" = release ]; then _job_close_release_all() { exit 143; }
        else _group_request_finish() { exit 143; }; fi
        _group_request_run studio "$CS_GROUP_LAUNCH"
    ) || rc=$?
    assert_eq 143 "$rc" "stop before $1" || return 1
    assert_file_exists "$CLAUDE_SESSION_META_DIR/local/jobs/$id/outcome" "outcome before retry" || return 1
    if [ "$1" = release ]; then assert_file_exists "$claim/claim" "claim still held" || return 1; fi
    receipt=$(_drain) || return 1
    assert_eq 0 "$(jq -r .exit <<< "$receipt")" "retry close before $1" || return 1
    assert_eq "$id" "$(jq -r .job <<< "$receipt")" "closed job" || return 1
    assert_not_exists "$claim" "release finished" || return 1
)
test_group_close_release() { _retry_close release; }
test_group_close_receipt() { _retry_close receipt; }
run_test test_group_close_release
run_test test_group_close_receipt

# T11: a self job commits by request. The runner checks the job, then runs
# cs -commit-paths --job outside the sandbox under the committer profile,
# which needs the real sandbox-exec, so the commit tests run on macOS only.
_self_commit_platform() {
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] && return 0
    SKIP_REASON="the committer profile needs macOS and /usr/bin/sandbox-exec"
    echo "  SKIP: $SKIP_REASON"
    return 77
}

# A job on game's art/ made by request from the sandboxed coordinator, with
# its receipt acknowledged, and a sky in art/a.txt; sets art_id and
# commit_op, the operation the next request gets.
_art_job_by_request() {  # [--self]
    printf 'paint\n' > "$TEST_TMPDIR/brief.md"
    _in_group studio job-new --member game --mode write --write art/ "$@" --brief "$TEST_TMPDIR/brief.md" > /dev/null || return 1
    art_id=$(_drain | jq -er 'select(.exit==0) | .job') || return 1
    "$CS_BIN" -request-ack "$op" > /dev/null && _drain > /dev/null || return 1
    commit_op="$CS_GROUP_LAUNCH.2"
    mkdir -p "$CS_SESSIONS_ROOT/game/art" && printf 'sky\n' > "$CS_SESSIONS_ROOT/game/art/a.txt"
}

_art_commit() {
    printf 'art/a.txt\0' | "$CS_BIN" -commit-paths -m 'Paint the sky' --job "studio/$art_id"
}

_art_commit_shared() {
    printf 'art/a.txt\0' | "$CS_BIN" -commit-paths -m 'Paint the sky' --job "studio/$art_id" --accept-shared
}

# The receipt of a commit request cs refused, nothing committed.
_art_commit_refused() {  # head, diagnostic
    local head
    head=$(git -C "$CS_SESSIONS_ROOT/game" rev-parse HEAD) || return 1
    assert_eq "request $commit_op queued; its result comes back after this command" "$(_art_commit)" "queue the commit" || return 1
    assert_eq "$(jq -cn --arg op "$commit_op" --arg head "$1" --arg d "$2" \
        '{operation:$op,state:"completed",exit:1,head:$head,diagnostic:($d+"\n"),output:""}')" "$(_drain)" "refused commit receipt" || return 1
    assert_eq "$head" "$(git -C "$CS_SESSIONS_ROOT/game" rev-parse HEAD)" "nothing committed" || return 1
}

test_group_self_commit() (
    _self_commit_platform || return $?
    _coordinator && _art_job_by_request --self || return 1
    local game="$CS_SESSIONS_ROOT/game" head
    _coordinator_submit 2 _art_commit || return 1
    head=$(git -C "$game" rev-parse HEAD)
    assert_eq "$(jq -cn --arg op "$commit_op" --arg head "$head" \
        '{operation:$op,state:"completed",exit:0,head:$head,diagnostic:"",output:($head+"\n")}')" \
        "$(cat "$journal/$commit_op/receipt")" "self commit receipt" || return 1
    assert_eq art/a.txt "$(git -C "$game" diff-tree -r --no-commit-id --name-only HEAD)" "the commit holds the one file" || return 1
    assert_eq "$head" "$(cat "$(_claim_dir "$game")/commits")" "the claim records the commit" || return 1
)

test_group_self_commit_closed() (
    _coordinator && _art_job_by_request --self || return 1
    chmod 755 "$launch_dir"
    _in_group studio job-close "$art_id" --as abandoned > /dev/null || return 1
    chmod 555 "$launch_dir"
    _art_commit_refused - "Error: job studio/$art_id is closed; nothing committed"
)

test_group_self_commit_not_self() (
    _coordinator && _art_job_by_request || return 1
    _art_commit_refused - "Error: job studio/$art_id is not a self job; nothing committed"
)

# A shared self job commits by request: the request carries --accept-shared
# as its shared field, and the runner's commit lands.
test_group_shared_self_commit() (
    _self_commit_platform || return $?
    _coordinator || return 1
    local game="$CS_SESSIONS_ROOT/game" head
    printf '%s\n' "$$" > "$game/.cs/session.lock"
    chmod 755 "$launch_dir"
    _in_group studio control game yes > /dev/null || return 1
    chmod 555 "$launch_dir"
    _art_job_by_request --self || return 1
    assert_eq game "$(cut -d' ' -f1 "$(_claim_dir "$game")/shared")" "the job shares game's checkout" || return 1
    _coordinator_submit 2 _art_commit_shared || return 1
    assert_eq true "$(jq -r .fields.shared "$journal/$commit_op/request")" "the request is shared" || return 1
    head=$(git -C "$game" rev-parse HEAD)
    assert_eq "$(jq -cn --arg op "$commit_op" --arg head "$head" \
        '{operation:$op,state:"completed",exit:0,head:$head,diagnostic:"",output:($head+"\n")}')" \
        "$(cat "$journal/$commit_op/receipt")" "the commit lands" || return 1
    assert_eq art/a.txt "$(git -C "$game" diff-tree -r --no-commit-id --name-only HEAD)" "the commit holds the one file" || return 1
)

# H2: a hook under an in-tree core.hooksPath, which the coordinator's Bash
# can edit, runs under the profile, which refuses its write outside art/.
test_group_self_commit_hook() (
    _self_commit_platform || return $?
    _coordinator || return 1
    local game="$CS_SESSIONS_ROOT/game"
    mkdir -p "$game/hooks" || return 1
    printf '#!/bin/sh\n/usr/bin/touch outside.txt 2>/dev/null || { echo "pre-commit: outside.txt refused" >&2; exit 1; }\n' > "$game/hooks/pre-commit"
    chmod +x "$game/hooks/pre-commit" && git -C "$game" add hooks && git -C "$game" commit -qm hooks &&
        git -C "$game" config core.hooksPath hooks || return 1
    _art_job_by_request --self || return 1
    _art_commit_refused "$(git -C "$game" rev-parse HEAD)" \
        "pre-commit: outside.txt refused"$'\n'"Error: git commit failed; the index is as it was; nothing committed" || return 1
    assert_not_exists "$game/outside.txt" "the hook wrote nothing outside the write set"
)

# A kill after the commit and before its receipt: the replay commits nothing,
# even with a new change in the write set, and the operation awaits review.
test_group_self_commit_replay() (
    _self_commit_platform || return $?
    _coordinator && _art_job_by_request --self || return 1
    local game="$CS_SESSIONS_ROOT/game" rc=0 head
    assert_eq "request $commit_op queued; its result comes back after this command" "$(_art_commit)" "queue the commit" || return 1
    _interrupt_group_mail || rc=$?
    assert_eq 143 "$rc" "stop before the receipt" || return 1
    assert_not_exists "$journal/$commit_op/receipt" "no interrupted receipt" || return 1
    head=$(git -C "$game" rev-parse HEAD)
    printf 'moon\n' > "$game/art/a.txt"
    _group_refusal "uncertain operation $commit_op requires review; type: !cs -group reconcile $commit_op" _drain || return 1
    assert_eq "$head" "$(git -C "$game" rev-parse HEAD)" "the replay commits nothing" || return 1
)

# Q7: a fenced self job stays refused when the sandboxed coordinator asks,
# on any platform the fence takes.
test_group_self_fenced_refused() (
    _coordinator || return 1
    mkdir -p "$TEST_TMPDIR/pm" && _stub_uname "$TEST_TMPDIR" Darwin || return 1
    printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/pm/sandbox-exec" && chmod +x "$TEST_TMPDIR/pm/sandbox-exec" || return 1
    export PATH="$TEST_TMPDIR/pm:$PATH"
    printf 'paint\n' > "$TEST_TMPDIR/brief.md"
    _in_group studio job-new --member game --mode write --write art/ --self --fenced --brief "$TEST_TMPDIR/brief.md" > /dev/null || return 1
    local receipt
    receipt=$(_drain) || return 1
    assert_eq "$(jq -cn --arg op "$op" --arg job "$(cat "$journal/$op/intent")" \
        '{operation:$op,state:"completed",exit:1,head:"-",diagnostic:"Error: cs -group job-new: fenced self jobs need a dedicated launch and are disabled\n",output:"",job:$job}')" \
        "$receipt" "fenced self refusal" || return 1
    assert_not_exists "$CLAUDE_SESSION_META_DIR/local/jobs" "no job made" || return 1
)
run_test test_group_self_commit
run_test test_group_self_commit_closed
run_test test_group_self_commit_not_self
run_test test_group_self_commit_hook
run_test test_group_self_commit_replay
run_test test_group_shared_self_commit
run_test test_group_self_fenced_refused

test_group_direct_message() (
    _coordinator || return 1
    chmod 755 "$launch_dir"
    "$CS_BIN" -msg game hi >/dev/null || return 1
    assert_not_exists "$slot" "direct send has no slot" || return 1
    assert_eq launch "$(ls -A "$launch_dir")" "no leftover probe" || return 1
    jq -es 'length==1 and .[0].body=="hi"' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null
)
run_test test_group_direct_message

test_group_probe_under_sandbox_exec() (
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] || return 0
    _coordinator || return 1
    chmod 755 "$launch_dir"
    printf '(version 1)(allow default)(deny file-write* (subpath "%s"))\n' "$launch_dir" > "$TEST_TMPDIR/group.sb"
    /usr/bin/sandbox-exec -f "$TEST_TMPDIR/group.sb" "$BASH" "$CS_BIN" -msg game hi >/dev/null || return 1
    assert_eq "$op" "$(ls -A "$slot")" "one sandbox request" || return 1
    jq -e '.verb=="msg" and .fields.to=="game" and .fields.body=="hi"' "$slot/$op" >/dev/null || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/game/.cs/local/mail" "mail awaits drain" || return 1
)
run_test test_group_probe_under_sandbox_exec

test_group_steps() (
    _coordinator || return 1
    _load_runner || return 1
    local _GROUP_STEPS="$TEST_TMPDIR/steps"
    _spawn_window game paint >/dev/null || return 1
    assert_eq $'begun window\ndone window @0' "$(cat "$_GROUP_STEPS")" "window boundaries" || return 1
    _GROUP_STEPS="$TEST_TMPDIR/missing/steps"
    local rc=0
    ( _spawn_window game paint ) >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "failed append stops spawn" || return 1
    assert_eq 1 "$(grep -c '^new-session ' "$FAKE_TMUX_DIR/log")" "one window" || return 1
)
run_test test_group_steps

_request_tmux() {
    # Force the existing-session path so the log names the window creation.
    sed '/^case "\$1" in$/a\
    new-session) exit 1 ;;\
    list-panes) echo "%1 studio"; exit 0 ;;
' "$CS_TMUX_BIN" > "$TEST_TMPDIR/request-tmux" || return 1
    chmod +x "$TEST_TMPDIR/request-tmux" || return 1
    export CS_TMUX_BIN="$TEST_TMPDIR/request-tmux"
}

_send_fixture() {
    _coordinator || return 1
    chmod 755 "$launch_dir"
    if [ "$1" = window ]; then
        _request_tmux || return 1
        _in_group studio rm game >/dev/null || return 1
        _in_group studio add game --consent yes >/dev/null || return 1
    fi
    echo paint > "$TEST_TMPDIR/brief.md"
    send_id=$(_in_group studio job-new --member game --mode write --brief "$TEST_TMPDIR/brief.md") || return 1
    chmod 555 "$launch_dir"
}

_stop_step() (
    local stop="$1"
    _load_runner || exit 1
    _group_step() {
        [ "$1 $2" != "$stop" ] || exit 143
        printf '%s %s%s\n' "$1" "$2" "${3:+ $3}" >> "$_GROUP_STEPS" || exit 1
        [ "after $1 $2" != "$stop" ] || exit 143
    }
    _group_request_run studio "$CS_GROUP_LAUNCH"
)

_check_stop() {
    local rc=0
    _stop_step "$1" || rc=$?
    assert_eq 143 "$rc" "interrupted $1" || return 1
    assert_not_exists "$journal/$op/receipt" "no interrupted receipt" || return 1
}

_check_uncertain() {
    _group_refusal "uncertain operation $op requires review; type: !cs -group reconcile $op" _drain || return 1
    chmod 755 "$launch_dir"
    _in_group studio reconcile "$op" | jq -e '.state=="reviewed-uncertain"' >/dev/null || return 1
}

_check_sent_mail() {
    local mid
    mid=$(jq -esr --arg job "$send_id" 'select(length==1 and .[0].job==$job and .[0].to=="game") | .[0].id' \
        "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json) ||
        { echo "  FAIL: game received one job mail"; return 1; }
    assert_eq "mail"$'\t'"$mid" "$(cut -f2- "$CLAUDE_SESSION_META_DIR/local/jobs/$send_id/sent")" "single matching sent line" || return 1
}

test_group_send_request() (
    _send_fixture mail || return 1
    _coordinator_submit 1 _in_group studio job-send "$send_id" || return 1
    assert_eq "$send_id" "$(jq -r .job "$journal/$op/receipt")" "job-send receipt" || return 1
    _check_sent_mail || return 1
)

_send_stop() (
    _send_fixture "$1" || return 1
    local mid
    assert_eq "request $op queued; its result comes back after this command" "$(_in_group studio job-send "$send_id")" "submit before $2" || return 1
    _check_stop "$2" || return 1
    if [ "$2" = "after done mail" ]; then
        _drain | jq -e '.exit==0' >/dev/null || return 1
        mid=$(jq -r .id "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json)
        assert_eq "mail"$'\t'"$mid" "$(cut -f2- "$CLAUDE_SESSION_META_DIR/local/jobs/$send_id/sent")" "repair sent once" || return 1
    else
        _check_uncertain || return 1
    fi
    if [ "$1" = mail ]; then
        jq -es 'length==1' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null
    else
        assert_eq 1 "$(grep -c '^new-window ' "$FAKE_TMUX_DIR/log")" "one job window"
    fi
)
test_group_send_mail_begun() { _send_stop mail "done mail"; }
test_group_send_mail_done() { _send_stop mail "after done mail"; }
test_group_send_window_begun() { _send_stop window "done window"; }
run_test test_group_send_request
run_test test_group_send_mail_begun
run_test test_group_send_mail_done
run_test test_group_send_window_begun

test_group_spawn_approval() (
    _coordinator || return 1
    _group_refusal "studio: an unattended spawn needs your approval; type: !cs -spawn game@t --unattended" "$CS_BIN" -spawn game@t --unattended || return 1
    _group_refusal "studio: cs -spawn --job is job-send's own step; send the job with cs -group job-send paint" "$CS_BIN" -spawn game --job paint || return 1
    assert_not_exists "$slot" "no gated submission" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn" "no seed staged" || return 1
)

_group_approval_brief() {  # path, Done when lines[, Sandbox lines]
    printf '%s\n' '## Goal' paint '## Done when' "$2" '## Constraints' notes '## Context' notes \
        '## Review' notes '## Report back' notes '## Delivery' '- goal: branch' \
        '## Allowed commands' '- `wh * -- make test`' '- `npm test`' '' ${3:+'## Sandbox' "$3"} > "$1"
}

test_group_spawn_approval_digest() (
    _coordinator || return 1
    local brief="$TEST_TMPDIR/paint brief.md" digest quoted
    _group_approval_brief "$brief" '1. [ ] `make check`
- The paint is dry.' || return 1
    digest=$(shasum -a 256 < "$brief") || return 1
    printf -v quoted ' %q' game@t --brief "$brief" --unattended
    _group_refusal "Outside the sandbox:
Done when: make check
Allowed commands: wh * -- make test
studio: an unattended spawn needs your approval; type: !cs -spawn$quoted --brief-digest ${digest%% *}" \
        "$CS_BIN" -spawn game@t --brief "$brief" --brief-digest "$(printf '%064d' 0)" --unattended || return 1
    assert_not_exists "$slot" "no submission" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn" "no seed staged" || return 1
)

# The list names each host and folder the run's sandbox opens, also for a
# brief that starts nothing outside it, and shows them as they are.
test_group_spawn_approval_names_the_sandbox() (
    _coordinator || return 1
    local brief="$TEST_TMPDIR/brief.md" grants digest
    grants='- ~/Library/LaunchAgents
- `*.example.com`
Prose about the grants.'
    _group_approval_brief "$brief" '- `make check`' "$grants" || return 1
    digest=$(shasum -a 256 < "$brief") || return 1
    _group_refusal "Outside the sandbox:
Done when: make check
Allowed commands: wh * -- make test
The sandbox opens:
folder: ~/Library/LaunchAgents
host: *.example.com
studio: an unattended spawn needs your approval; type: !cs -spawn game@t --brief $brief --unattended --brief-digest ${digest%% *}" \
        "$CS_BIN" -spawn game@t --brief "$brief" --unattended || return 1
    _group_approval_brief "$brief" '- The paint is dry.' "$grants" || return 1
    sed '/^- `wh /d' "$brief" > "$brief.new" && mv "$brief.new" "$brief" || return 1
    digest=$(shasum -a 256 < "$brief") || return 1
    _group_refusal "This brief starts nothing outside the sandbox.
The sandbox opens:
folder: ~/Library/LaunchAgents
host: *.example.com
studio: an unattended spawn needs your approval; type: !cs -spawn game@t --brief $brief --unattended --brief-digest ${digest%% *}" \
        "$CS_BIN" -spawn game@t --brief "$brief" --unattended || return 1
    _group_approval_brief "$brief" '- The paint is dry.' $'- /opt/pa\342\200\256int' || return 1
    sed '/^- `wh /d' "$brief" > "$brief.new" && mv "$brief.new" "$brief" || return 1
    _group_refusal "Error: cs -spawn: an item of the brief holds U+202E, which the list the user approves would not show; remove it" \
        "$CS_BIN" -spawn game@t --brief "$brief" --unattended || return 1
)

test_group_spawn_approval_invalid_brief() (
    _coordinator || return 1
    local brief="$TEST_TMPDIR/brief.md"
    _group_approval_brief "$brief" '' || return 1
    _group_refusal "Error: cs -spawn --unattended: $brief has no item under ## Done when; an unattended run ends when its items hold, one per line" \
        "$CS_BIN" -spawn game@t --brief "$brief" --unattended || return 1
)

# The user approves what the list shows. A control byte, a mark that turns
# the reading order and a byte that is no text would show another command
# than the run starts, so cs lists nothing and gives no line to type.
test_group_spawn_approval_refuses_hidden_characters() (
    _coordinator || return 1
    local brief="$TEST_TMPDIR/brief.md" case_ held
    for case_ in $'\033[2J|U+001B' $'\r|U+000D' $'\037|U+001F' $'\302\233|U+009B' $'\342\200\256|U+202E' \
        $'\342\200\213|U+200B' $'\342\200\250|U+2028' $'\302\240|U+00A0' $'\315\217|U+034F' \
        $'\343\205\244|U+3164' $'\342\240\200|U+2800' $'\342\200\215|U+200D' $'\357\270\217|U+FE0F' \
        $'\377|bytes that are not UTF-8'; do
        held=${case_#*|}
        _group_approval_brief "$brief" "- \`echo ${case_%|*}paint\`" || return 1
        _group_refusal "Error: cs -spawn: an item of the brief holds $held, which the list the user approves would not show; remove it" \
            "$CS_BIN" -spawn game@t --brief "$brief" --unattended || return 1
    done
    # Persian writes a non-joiner inside a word; an emoji holds joiners and
    # variation selectors.
    local out text=$'echo pânză\t1 می\342\200\214خواهم 👩\342\200\215💻 ❤\357\270\217'
    _group_approval_brief "$brief" "- \`$text\`" || return 1
    out=$(PERL_UNICODE=SDA "$CS_BIN" -spawn game@t --brief "$brief" --unattended 2>&1)
    assert_eq "Done when: $text" "$(sed -n 2p <<< "$out")" "text that shows is listed" || return 1
)


test_group_spawn_fields() (
    _coordinator || return 1
    mkdir "$slot" || return 1
    local field
    for field in job unattended; do
        jq -cnSj --arg launch "$CS_GROUP_LAUNCH" --arg field "$field" \
            '{action:"group",version:1,launch:$launch,sequence:1,verb:"spawn",fields:{name:"game",brief:"",tasks:[],($field):"paint"}}' > "$slot/$op" || return 1
        _group_refusal "$op: invalid group request" _drain || return 1
        assert_not_exists "$journal/$op" "no $field accepted" || return 1
    done
    jq -cSj 'del(.fields.unattended)' "$slot/$op" > "$TEST_TMPDIR/plain" || return 1
    mv "$TEST_TMPDIR/plain" "$slot/$op" || return 1
    assert_eq 0 "$(_drain | jq -r .exit)" "plain spawn accepted" || return 1
)

test_group_spawn_submit() (
    _coordinator && _request_tmux || return 1
    _coordinator_submit 1 "$CS_BIN" -spawn game@t --task one || return 1
    assert_eq 1 "$(grep -c '^new-window ' "$FAKE_TMUX_DIR/log")" "one spawn" || return 1
)

_spawn_interrupted() (
    _coordinator && _request_tmux || return 1
    local seed="$CS_SESSIONS_ROOT/.spawn/game@t.seed"
    assert_eq "request $op queued; its result comes back after this command" "$("$CS_BIN" -spawn game@t --task one)" "queue before $1" || return 1
    _check_stop "$1" || return 1
    if [ "$1" = "begun window" ]; then
        assert_eq "$(cat "$journal/$op/intent")" "$(head -1 "$seed")" "seed staged" || return 1
        _drain | jq -e '.exit==0' >/dev/null || return 1
        assert_eq game@t.seed "$(ls -A "$CS_SESSIONS_ROOT/.spawn")" "only one seed" || return 1
        assert_eq "$(cat "$journal/$op/intent")" "$(head -1 "$seed")" "same token" || return 1
    else
        _check_uncertain || return 1
    fi
    assert_eq 1 "$(grep -c '^new-window ' "$FAKE_TMUX_DIR/log")" "spawn once" || return 1
)
test_group_spawn_seed() { _spawn_interrupted "begun window"; }
test_group_spawn_window() { _spawn_interrupted "done window"; }
run_test test_group_spawn_approval
run_test test_group_spawn_fields
run_test test_group_spawn_approval_digest
run_test test_group_spawn_approval_names_the_sandbox
run_test test_group_spawn_approval_invalid_brief
run_test test_group_spawn_approval_refuses_hidden_characters
run_test test_group_spawn_submit
run_test test_group_spawn_seed
run_test test_group_spawn_window

test_group_open_request() (
    _coordinator && _request_tmux || return 1
    _coordinator_submit 1 _in_group studio open game || return 1
    assert_eq 1 "$(grep -c '^split-window ' "$FAKE_TMUX_DIR/log")" "one split" || return 1
)

test_group_open_interrupted() (
    _coordinator && _request_tmux || return 1
    assert_eq "request $op queued; its result comes back after this command" "$(_in_group studio open game)" "queue before pane" || return 1
    _check_stop "done pane" || return 1
    _check_uncertain || return 1
    assert_eq 1 "$(grep -c '^split-window ' "$FAKE_TMUX_DIR/log")" "never repeat split" || return 1
)
run_test test_group_open_request
run_test test_group_open_interrupted

_check_group_send() (
    local kind="$1" body="$2"
    shift 2
    _coordinator || return 1
    _coordinator_submit 1 "$CS_BIN" -msg game "$@" || return 1
    assert_eq "$body" "$(jq -r .body "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json)" "submitted mail body" || return 1
    jq -es --arg kind "$kind" --arg body "$body" 'length==1 and .[0].kind==$kind and .[0].body==$body' \
        "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null
)
test_group_msg_words() { _check_group_send text 'hello world' hello world; }
test_group_msg_task() { _check_group_send task 'one two' -k task one two; }
test_group_msg_stdin() { printf ' x \n' | _check_group_send text x -; }

_mail_studio() {
    CLAUDE_SESSION_NAME=game CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/game" \
        CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/game/.cs" CS_GROUP_LAUNCH="" \
        "$CS_BIN" -msg studio "$1" >/dev/null
}

test_group_msg_reply() (
    _coordinator && _mail_studio paint || return 1
    local thread parent
    thread=$(jq -r .thread "$CLAUDE_SESSION_META_DIR/local/mail/new/"*.json)
    parent=$(jq -r .id "$CLAUDE_SESSION_META_DIR/local/mail/new/"*.json)
    _coordinator_submit 1 "$CS_BIN" -msg --reply "$thread" ok || return 1
    jq -e --arg t "$thread" --arg p "$parent" \
        '.to=="game" and .from=="studio" and .thread==$t and .in_reply_to==$p and .body=="ok"' \
        "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null
)

test_group_mail_read() (
    _coordinator || return 1
    local word
    for word in paint art notes; do _mail_studio "$word" || return 1; done
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    jq -e '.output | startswith("Mail from other sessions") and contains("paint") and contains("art") and contains("notes")' "$journal/$op/receipt" >/dev/null || return 1
    assert_eq "" "$(ls -A "$CLAUDE_SESSION_META_DIR/local/mail/new")" "all three read" || return 1
)

test_group_mail_bound() (
    _coordinator || return 1
    local i remaining body out
    for i in 1 2 3 4; do
        body=$(printf 'paint%s%03000d' "$i" 0)
        _mail_studio "$body" || return 1
    done
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    out="$journal/$op/receipt"
    jq -e '.output | utf8bytelength<=8192 and endswith("2 more unread; run cs -msg again\n") and
        (split("\n") | map(select(contains("paint"))) | length==2 and all(length>3000))' "$out" >/dev/null || return 1
    remaining="$CLAUDE_SESSION_META_DIR/local/mail/new"
    jq -es --slurpfile receipt "$out" 'length==2 and all(.body as $b | $receipt[0].output | contains($b) | not)' "$remaining/"*.json >/dev/null
)

test_group_msg_log() (
    _coordinator && _mail_studio paint || return 1
    "$CS_BIN" -msg log >/dev/null || return 1
    assert_not_exists "$slot" "log stays direct" || return 1
)
run_test test_group_msg_words
run_test test_group_msg_task
run_test test_group_msg_stdin
run_test test_group_msg_reply
run_test test_group_mail_read
run_test test_group_mail_bound
run_test test_group_msg_log

_mark_fixture() {
    _coordinator || return 1
    mkdir -p "$CLAUDE_SESSION_META_DIR/handoffs" || return 1
    printf -- '---\nstatus: unconsumed\n---\n' > "$CLAUDE_SESSION_META_DIR/handoffs/next.md"
    marker="$CLAUDE_SESSION_META_DIR/local/pending-handoff"
}

_receipt() { jq -r '"\(.exit) \(.output)\(.diagnostic)"' <<< "$1"; }

_group_ack() {  # sequence
    "$CS_BIN" -request-ack "$CS_GROUP_LAUNCH.$1" > /dev/null && _drain
}

# <args> queues request <sequence> from inside the sandbox, not yet drained.
_group_queued() {  # sequence, args...
    local id="$CS_GROUP_LAUNCH.$1"
    shift
    assert_eq "request $id queued; its result comes back after this command" "$("$CS_BIN" "$@" 2>&1)" "queue $*"
}

# A group's sandbox denies .cs/local, so the runner writes the mark. A
# receipt nobody acknowledged is handed out again after a /clear, and arms
# nothing a second time.
test_group_mark_request() (
    _mark_fixture || return 1
    local first
    _group_queued 1 -mark handoff next.md || return 1
    first=$(_drain) || return 1
    assert_eq "0 armed: next.md" "$(_receipt "$first")" "the receipt" || return 1
    assert_eq next.md "$(cat "$marker")" "armed by the runner" || return 1
    rm "$marker" || return 1
    assert_eq "$first" "$(_drain)" "the same receipt again" || return 1
    assert_not_exists "$marker" "armed once" || return 1
)

# The runner died between the intent and the receipt. The mark may have been
# written and used since, so the replay looks at it and never writes.
test_group_mark_replay() (
    _mark_fixture || return 1
    _group_queued 1 -mark handoff next.md && _drain > /dev/null || return 1
    rm "$journal/$op/receipt" "$marker" || return 1
    assert_eq "1 Error: cs -mark handoff next.md was interrupted before the mark was written, or the mark is gone since; run it again" \
        "$(_receipt "$(_drain)")" "a missing mark" || return 1
    assert_not_exists "$marker" "a replay arms nothing" || return 1
    rm "$journal/$op/receipt" && echo next.md > "$marker" || return 1
    assert_eq "0 armed: next.md" "$(_receipt "$(_drain)")" "a mark that stands" || return 1
)

# The sandboxed claude can write any request, so the runner checks the name
# again.
test_group_mark_forged() (
    _mark_fixture || return 1
    _stage_group mark handoff ../handoffs/next.md || return 1
    assert_eq "1 Error: cs -mark handoff: '../handoffs/next.md' is not a plain file name" \
        "$(_receipt "$(_drain)")" "refused by the runner" || return 1
    assert_not_exists "$marker" "nothing armed" || return 1
    ! _stage_group mark other next.md 2>/dev/null || { echo "  FAIL: an unknown mark was queued"; return 1; }
)

# The runner works out the task store from its own environment. One that
# differs from the claude's would archive another list.
test_group_archive_request() (
    _coordinator || return 1
    export CLAUDE_CODE_TASK_LIST_ID=studio CS_ACTOR=alice
    unset CLAUDE_CONFIG_DIR
    local store="$HOME/.claude/tasks/studio" id status
    mkdir -p "$store" && : > "$store/.lock" || return 1
    for id in 1 2; do
        status=completed
        [ "$id" = 1 ] || status=pending
        printf '{\n  "id": "%s",\n  "subject": "row %s",\n  "description": "d",\n  "activeForm": "a",\n  "status": "%s",\n  "blocks": [],\n  "blockedBy": []\n}' \
            "$id" "$id" "$status" > "$store/$id.json"
    done
    _group_queued 1 -archive-tasks answer yes || return 1
    assert_eq "0 " "$(_receipt "$(_drain)")" "the answer's receipt" || return 1
    assert_eq yes "$(cat "$CLAUDE_SESSION_META_DIR/local/task-archive")" "the answer" || return 1
    _group_ack 1 || return 1
    _group_queued 2 -archive-tasks run || return 1
    assert_eq "1 Error: cs -archive-tasks: the task list here is $HOME/.claude/tasks/other, and the request names $store; nothing archived" \
        "$(_receipt "$(CLAUDE_CODE_TASK_LIST_ID=other _drain)")" "another store" || return 1
    assert_file_exists "$store/1.json" "the row stays" || return 1
    _group_ack 2 || return 1
    _group_queued 3 -archive-tasks run || return 1
    assert_eq "0 Archived 1 completed task row to .cs/task-archive/$(date +%Y-%m-%d)/alice/studio" \
        "$(_receipt "$(_drain)")" "the run's receipt" || return 1
    assert_not_exists "$store/1.json" "the row moved" || return 1
    assert_file_exists "$store/2.json" "the open row stays" || return 1
)

# tmux hands a window the environment its server started with, so a plain
# session can inherit a group's launch. Scripts read that name as "this
# claude's shell is sandboxed".
test_plain_launch_drops_a_groups_launch() (
    _studio_with_game || return 1
    printf '#!/bin/bash\nprintf "%%s\\n" "${CS_GROUP_LAUNCH-none}" > "%s"\n' "$TEST_TMPDIR/seen" > "$TEST_TMPDIR/claude-env"
    chmod +x "$TEST_TMPDIR/claude-env"
    CS_GROUP_LAUNCH=0123456789abcdef0123456789abcdef CLAUDE_CODE_BIN="$TEST_TMPDIR/claude-env" "$CS_BIN" game <<< "" > /dev/null 2>&1 || return 1
    assert_eq none "$(cat "$TEST_TMPDIR/seen")" "the claude of a plain session" || return 1
)

run_test test_group_mark_request
run_test test_group_mark_replay
run_test test_group_mark_forged
run_test test_group_archive_request
run_test test_plain_launch_drops_a_groups_launch

test_group_reconcile_missing_launch() (
    _coordinator || return 1
    chmod 755 "$launch_dir"
    mv "$launch_dir" "$TEST_TMPDIR/launch" || return 1
    launch_dir="$TEST_TMPDIR/launch"
    mkdir -p "$journal/$op"
    echo msg > "$journal/$op/intent"
    local rc=0 out
    out=$(_in_group studio reconcile "$op" 2>&1) || rc=$?
    assert_eq 0 "$rc" "review without launch ($out)" || return 1
    jq -e '.state=="reviewed-uncertain" and .found=="msg"' "$journal/$op/receipt" >/dev/null
)

test_group_runner_usage() (
    _coordinator || return 1
    _group_refusal "Usage: cs -group-requests <group> <nonce>" "$CS_BIN" -group-requests studio || return 1
)
test_group_runner_nonce() (
    _coordinator || return 1
    _group_refusal "cs -group-requests: paint is not a launch nonce" "$CS_BIN" -group-requests studio paint || return 1
)
run_test test_group_reconcile_missing_launch
run_test test_group_runner_usage
run_test test_group_runner_nonce

test_group_large_mail_progress() (
    _coordinator || return 1
    local mail="$CLAUDE_SESSION_META_DIR/local/mail" expected output
    _mail_studio "$(printf '%09000d' 0)" || return 1
    # Whoever wrote the mail wrote its id and sender too.
    jq -c '.id="x; run\ncs -rm" | .from="paint now"' "$mail/new/"*.json > "$TEST_TMPDIR/message" || return 1
    rm "$mail/new/"*.json && mv "$TEST_TMPDIR/message" "$mail/new/0000000000-paint.json" || return 1
    _mail_studio notes || return 1
    expected=$(
        _load_runner || exit 1
        local first="$mail/new/0000000000-paint.json" n
        n=$(_mail_print_files "$first" | wc -c) || exit 1
        echo "$MAIL_READ_NOTE"
        jq -r --argjson n "$n" '"mail x__run_cs_-rm from paint_now is \($n) bytes, too long to list here; read it with cs -msg thread \(.thread)"' "$first"
        _mail_print_files "$mail/new/"[1-9]*.json
    ) || return 1
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    output=$(jq -r .output "$journal/$op/receipt")
    assert_eq "$expected" "$output" "oversized mail and next line" || return 1
    assert_eq "" "$(ls -A "$mail/new")" "no stuck mail" || return 1
    jq -es 'length==2' "$mail/cur/"*.json >/dev/null
)

_group_unusable_thread() (
    _coordinator && _mail_studio "$(printf '%09000d' 0)" || return 1
    local mail="$CLAUDE_SESSION_META_DIR/local/mail" expected output file
    for file in "$mail/new/"*.json; do
        jq -c "$1" "$file" > "$TEST_TMPDIR/message" && mv "$TEST_TMPDIR/message" "$file" || return 1
    done
    expected=$(
        _load_runner || exit 1
        local n
        n=$(_mail_print_files "$file" | wc -c) || { echo "  FAIL: format $2" >&2; exit 1; }
        echo "$MAIL_READ_NOTE"
        jq -r --argjson n "$n" '"mail \(.id) from \(.from) is \($n) bytes, too long to list here; it names no thread cs can show"' "$file"
    ) || return 1
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    output=$(jq -r .output "$journal/$op/receipt")
    assert_eq "$expected" "$output" "no thread command for $2" || return 1
    assert_eq "" "$(ls -A "$mail/new")" "no stuck mail" || return 1
    assert_file_exists "$mail/cur/$(basename "$file")" "mail retired"
)
test_group_thread_40() (
    _coordinator && _mail_studio "$(printf '%09000d' 0)" || return 1
    local thread=0123456789012345678901234567890123456789 file
    for file in "$CLAUDE_SESSION_META_DIR/local/mail/new/"*.json; do
        jq -c --arg thread "$thread" '.thread=$thread' "$file" > "$TEST_TMPDIR/message" &&
            mv "$TEST_TMPDIR/message" "$file" || return 1
    done
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    assert_eq true "$(jq --arg t "$thread" '.output | endswith("read it with cs -msg thread " + $t + "\n")' "$journal/$op/receipt")" "40-character thread"
)
test_group_thread_41() { _group_unusable_thread '.thread="01234567890123456789012345678901234567890"' "41 characters"; }
test_group_thread_empty() { _group_unusable_thread '.thread=""' "empty thread"; }
test_group_thread_newline() { _group_unusable_thread '.thread="abc\n"' "trailing newline"; }
run_test test_group_thread_40
run_test test_group_thread_41
run_test test_group_thread_empty
run_test test_group_thread_newline

test_group_unsafe_thread() { _group_unusable_thread '.thread="x; touch /tmp/p #"' "unsafe thread"; }
test_group_missing_thread() { _group_unusable_thread 'del(.thread)' "missing thread"; }
run_test test_group_unsafe_thread
run_test test_group_missing_thread

test_group_numeric_thread() { _group_unusable_thread '.thread=123' "numeric thread"; }
run_test test_group_numeric_thread

test_group_mail_prefix() (
    _coordinator && _mail_studio paint || return 1
    local mail="$CLAUDE_SESSION_META_DIR/local/mail" expected
    mv "$mail/new/"*.json "$mail/new/1.json" || return 1
    expected=$(
        _load_runner || exit 1
        local overhead
        # The note, the middle line with an empty body and the reserved
        # footer use this many bytes, including all three newlines.
        # Pad to exactly 8192 so even one preceding line forces a stop.
        jq -c '.body=""' "$mail/new/1.json" > "$mail/new/2.json" || exit 1
        overhead=$( { echo "$MAIL_READ_NOTE"; _mail_print_files "$mail/new/2.json"; echo "1 more unread; run cs -msg again"; } | wc -c)
        jq -c --arg body "$(printf '%0*d' "$((8192-overhead))" 0)" '.body=$body' "$mail/new/1.json" > "$mail/new/2.json" || exit 1
        jq -c '.body="notes"' "$mail/new/1.json" > "$mail/new/3.json" || exit 1
        echo "$MAIL_READ_NOTE"
        _mail_print_files "$mail/new/1.json"
        echo "2 more unread; run cs -msg again"
    ) || return 1
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    assert_eq "$expected" "$(jq -r .output "$journal/$op/receipt")" "stop at first non-fitting line" &&
        assert_eq $'2.json\n3.json' "$(ls -A "$mail/new")" "later messages stay unread"
)
run_test test_group_mail_prefix

_group_mail_field() (
    _coordinator || return 1
    local mail="$CLAUDE_SESSION_META_DIR/local/mail" output
    mkdir -p "$mail/new" || return 1
    jq -cn "{from:\"game\",body:\"paint\"} | $1" > "$mail/new/1.json" || return 1
    echo '{"from":"game","body":"notes"}' > "$mail/new/2.json"
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    output=$(jq -r .output "$journal/$op/receipt")
    assert_eq "--:--  <- game  [text]  (------)  $2
--:--  <- game  [text]  (------)  notes" "$(tail -n 2 <<< "$output")" "read past $1" &&
        assert_eq "" "$(ls -A "$mail/new")" "no stuck mail"
)
test_group_numeric_kind() { _group_mail_field '.kind=5' paint; }
test_group_object_body() { _group_mail_field '.body={"a":1}' ""; }
run_test test_group_numeric_kind
run_test test_group_object_body

test_group_bad_mail_progress() (
    _coordinator && _mail_studio paint || return 1
    local mail="$CLAUDE_SESSION_META_DIR/local/mail"
    echo 'not json' > "$mail/new/0000000000-1-2-3.json"
    _coordinator_submit 1 "$CS_BIN" -msg || return 1
    assert_eq true "$(jq '.output | contains("paint") and (contains("more unread")|not)' "$journal/$op/receipt")" "no phantom unread count" || return 1
    assert_eq "" "$(ls -A "$mail/new")" "unprintable mail retired" || return 1
    assert_file_exists "$mail/cur/0000000000-1-2-3.json" "preserve malformed mail" || return 1
)
run_test test_group_large_mail_progress
run_test test_group_bad_mail_progress

_fail_done_append() (
    _load_runner || exit 1
    # Retain the real effects and deny only the write that follows them.
    eval "$(declare -f _mail_send | sed '1s/_mail_send/_deliver_mail/')"
    eval "$(declare -f _cs_tmux_window | sed '1s/_cs_tmux_window/_make_window/')"
    _mail_send() { _deliver_mail "$@" && chmod 444 "$_GROUP_STEPS"; }
    _cs_tmux_window() { _make_window "$@" && chmod 444 "$_GROUP_STEPS"; }
    _group_request_run studio "$CS_GROUP_LAUNCH"
)

_unrecorded_send() (
    _send_fixture "$1" || return 1
    _in_group studio job-send "$send_id" >/dev/null || return 1
    local runner
    for runner in _fail_done_append _drain; do
        _group_refusal "uncertain operation $op requires review; type: !cs -group reconcile $op" "$runner" || return 1
        assert_not_exists "$journal/$op/receipt" "no $1 receipt" || return 1
        assert_eq "begun $1" "$(cat "$journal/$op/steps")" "missing done $1" || return 1
        if [ "$1" = mail ]; then
            jq -es 'length==1' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null || return 1
        else
            assert_eq 1 "$(grep -c '^new-window ' "$FAKE_TMUX_DIR/log")" "one window despite append failure" || return 1
        fi
    done
    chmod 600 "$journal/$op/steps"
)

test_group_unrecorded_mail() { _unrecorded_send mail; }
test_group_unrecorded_window() { _unrecorded_send window; }
test_group_invalid_mail_detail() (
    _send_fixture mail || return 1
    _in_group studio job-send "$send_id" >/dev/null || return 1
    _check_stop "after done mail" || return 1
    printf 'begun mail\ndone mail 17\n' > "$journal/$op/steps"
    _group_refusal "uncertain operation $op requires review; type: !cs -group reconcile $op" _drain || return 1
    assert_not_exists "$journal/$op/receipt" "no invalid detail receipt" || return 1
)
run_test test_group_unrecorded_mail
run_test test_group_unrecorded_window
run_test test_group_invalid_mail_detail

# A delegated task (S3-6): without the member's control the group's request
# is refused before anything is queued, naming task mail and the control
# line; with it, the runner sends game task mail from studio and accepts it
# into game's queue once, its receipt saying whether that queue runs, and
# nothing writes queue.state. Control taken back before the drain refuses
# the task the request carried.
test_group_task_queues_once_into_a_member_that_gave_control() (
    _coordinator || return 1
    local files="$CS_SESSIONS_ROOT/game/.cs/local" refusal mid queued receipt
    refusal="Error: cs -group task: game has not given studio control; send the task as mail for game's user to accept (cs -msg game -k task \"<task>\"), or ask the user to type: !cs -group control game yes"
    _group_refusal "$refusal" _in_group studio task game "-k paint the sky" || return 1
    assert_not_exists "$slot" "nothing queued without control" || return 1
    assert_not_exists "$files/queue" "game's queue untouched" || return 1
    chmod 755 "$launch_dir"
    _in_group studio control game yes > /dev/null || return 1
    chmod 555 "$launch_dir"
    _group_refusal "Error: task bodies must be a single line (the queue's done log and listing are line-oriented)" \
        _in_group studio task game $'paint\nthe sky' || return 1
    assert_not_exists "$slot" "nothing queued for two lines" || return 1

    _coordinator_submit 1 _in_group studio task game "-k paint the sky" || return 1
    assert_eq 1 "$(find "$files/mail/cur" -type f | wc -l | tr -d ' ')" "game has one mail" || return 1
    mid=$(jq -er 'select(.from=="studio" and .kind=="task" and .to=="game" and .body=="-k paint the sky") | .id' "$files/mail/cur/"*.json) || return 1
    assert_eq "$(printf "queued: -k paint the sky\ngame's queue is not running; game's user starts it with cs -queue start\n|")" \
        "$(jq -r '.output + "|"' "$journal/$op/receipt")" "the receipt" || return 1
    queued=$(ls -A "$files/queue")
    [[ "$queued" =~ ^[0-9]{10}-accept-$mid$ ]] || { echo "  FAIL: game's queue holds '$queued', not the one accepted task"; return 1; }
    assert_eq "-k paint the sky" "$(cat "$files/queue/$queued")" "the queued task" || return 1
    assert_eq "$mid" "$(cat "$files/queue.accepted")" "accepted once" || return 1
    assert_not_exists "$files/queue.state" "the group starts no queue" || return 1
    assert_eq "$(printf 'begun mail\ndone mail %s\nbegun queue\ndone queue %s' "$mid" "$mid")" "$(cat "$journal/$op/steps")" "the steps" || return 1

    printf 'draining\n' > "$files/queue.state"
    _coordinator_submit 2 _in_group studio task game "paint the moon" || return 1
    assert_eq "$(printf "queued: paint the moon\ngame's queue runs now; game takes this task after the ones before it\n|")" \
        "$(jq -r '.output + "|"' "$journal/$CS_GROUP_LAUNCH.2/receipt")" "the receipt of a task for a running queue" || return 1
    assert_eq draining "$(cat "$files/queue.state")" "the queue state is as it was" || return 1

    _in_group studio task game "paint the stars" > /dev/null || return 1
    chmod 755 "$launch_dir"
    _in_group studio control game no > /dev/null || return 1
    chmod 555 "$launch_dir"
    receipt=$(_drain)
    assert_eq "$(jq -cn --arg d "$refusal" '[1, ($d + "\n")]')" "$(jq -c '[.exit, .diagnostic]' <<< "$receipt")" "control taken back refuses the task: $receipt" || return 1
    assert_eq "" "$(ls -A "$files/mail/new")" "no mail waits" || return 1
    assert_eq 2 "$(find "$files/mail/cur" -type f | wc -l | tr -d ' ')" "no new mail" || return 1
)

# A task whose steps were torn is not run again: a record that stops before
# the accept's outcome awaits the user's review, and one ending in failed
# queue gives the failure's receipt, with nothing sent or queued again.
test_group_task_torn_steps_are_reviewed() (
    _coordinator || return 1
    local files="$CS_SESSIONS_ROOT/game/.cs/local" receipt
    chmod 755 "$launch_dir"
    _in_group studio control game yes > /dev/null || return 1
    chmod 555 "$launch_dir"
    _in_group studio task game "paint the sky" > /dev/null || return 1
    _check_stop "begun mail" || return 1
    printf 'begun mail\ndone mail 17-1-1\nbegun queue\n' > "$journal/$op/steps"
    _group_refusal "uncertain operation $op requires review; type: !cs -group reconcile $op" _drain || return 1
    assert_not_exists "$journal/$op/receipt" "no receipt for a torn record" || return 1
    assert_not_exists "$files/queue" "game's queue is as it was" || return 1
    printf 'begun mail\ndone mail 17-1-1\nbegun queue\nfailed queue\n' > "$journal/$op/steps"
    receipt=$(_drain)
    assert_eq 1 "$(jq -r .exit <<< "$receipt")" "the failed accept's receipt: $receipt" || return 1
    assert_eq "" "$(ls -A "$files/mail/new" 2> /dev/null)" "no mail sent" || return 1
    assert_not_exists "$files/queue" "nothing queued" || return 1
)
run_test test_group_task_queues_once_into_a_member_that_gave_control
run_test test_group_task_torn_steps_are_reviewed

test_group_read_replay() (
    _coordinator && _mail_studio paint || return 1
    "$CS_BIN" -msg >/dev/null || return 1
    local rc=0 first
    _interrupt_group_mail || rc=$?
    assert_eq 143 "$rc" "stop between move and receipt" || return 1
    assert_not_exists "$journal/$op/receipt" "no receipt yet" || return 1
    assert_eq "" "$(ls -A "$CLAUDE_SESSION_META_DIR/local/mail/new")" "mail moved" || return 1
    first=$(cat "$journal/$op/out") || return 1
    grep -q paint "$journal/$op/out" || return 1
    assert_eq "$first" "$(_drain | jq -er 'select(.exit==0) | .output')" "replay preserves first listing" || return 1
)
run_test test_group_read_replay

test_group_message_size() (
    _coordinator || return 1
    perl -e 'print "x"x9000' | _group_refusal "cs -msg: the body is 9000 bytes; a sandboxed group sends at most 8192" "$CS_BIN" -msg game - || return 1
    assert_not_exists "$slot/$op" "no oversized submission" || return 1
)
run_test test_group_message_size

test_group_steps_ignored() (
    _coordinator && _request_tmux || return 1
    chmod 755 "$launch_dir"
    _GROUP_STEPS="$TEST_TMPDIR/steps" "$CS_BIN" -spawn game@t >/dev/null || return 1
    assert_not_exists "$TEST_TMPDIR/steps" "direct spawn ignores inherited steps" || return 1
)

test_group_sent_replay() (
    _send_fixture mail || return 1
    _in_group studio job-send "$send_id" >/dev/null || return 1
    local rc=0
    _interrupt_group_mail || rc=$?
    assert_eq 143 "$rc" "stop after sent" || return 1
    _check_sent_mail || return 1
    assert_eq 0 "$(_drain | jq -r .exit)" "already recorded mail" || return 1
    _check_sent_mail || return 1
)

_replay_finished_effect() (
    local step=window call=new-window
    if [ "$1" = job-send ]; then
        _send_fixture window || return 1
        _in_group studio job-send "$send_id" >/dev/null || return 1
    else
        _coordinator && _request_tmux || return 1
        if [ "$1" = spawn ]; then
            "$CS_BIN" -spawn game@t --task one >/dev/null || return 1
        else
            step=pane call=split-window
            _in_group studio open game >/dev/null || return 1
        fi
    fi
    _check_stop "after done $step" || return 1
    assert_eq 1 "$(grep -c "^$call " "$FAKE_TMUX_DIR/log")" "$1 happened before replay" || return 1
    assert_eq 0 "$(_drain | jq -r .exit)" "$1 replay completed" || return 1
    assert_eq 1 "$(grep -c "^$call " "$FAKE_TMUX_DIR/log")" "$1 effect not repeated" || return 1
)
test_group_sent_window_replay() { _replay_finished_effect job-send; }
test_group_spawn_window_replay() { _replay_finished_effect spawn; }
test_group_open_pane_replay() { _replay_finished_effect open; }

_failed_tmux_request() (
    local step=window call=new-window count=1 expected out working="$CS_TMUX_BIN"
    if [ "$1" = job-send ]; then
        _send_fixture window || return 1
        _in_group studio job-send "$send_id" >/dev/null || return 1
        expected="no space for new window
Error: tmux new-window failed for game
Error: cs -group job-send: the spawn of game failed; job $send_id is not taken, and job-send $send_id sends it again"
    else
        _coordinator && _request_tmux || return 1
        if [ "$1" = spawn ]; then
            "$CS_BIN" -spawn game@t --task one >/dev/null || return 1
            expected="no space for new window
Error: tmux new-window failed for game@t"
        else
            # A full pane gets one retry after tiling.
            step=pane call=split-window count=2
            _in_group studio open game >/dev/null || return 1
            expected="Error: cs -group open: no pane for game: tmux split-window failed: no space for new pane"
        fi
    fi
    sed '/^case "\$1" in$/a\
    new-session) if [ "$CS_TEST_TERM" = session ]; then kill -TERM $$; fi ;;\
    new-window|split-window) if [ "$CS_TEST_TERM" = yes ]; then echo "@7"; kill -TERM $$; fi ;;\
    esac\
    case "$1" in\
    split-window) echo "no space for new pane" >&2; exit 1 ;;\
    new-window) echo "no space for new window" >&2; exit 1 ;;
' "$CS_TMUX_BIN" > "$TEST_TMPDIR/full-tmux" || return 1
    chmod +x "$TEST_TMPDIR/full-tmux" || return 1
    export CS_TMUX_BIN="$TEST_TMPDIR/full-tmux" CS_TEST_TERM=""
    case "${2:-}" in
        signal | session-signal)
            # A tmux killed by a signal may already have made its window or
            # pane, whether the call was new-window, split-window or the
            # new-session a window is tried with first.
            if [ "$2" = signal ]; then export CS_TEST_TERM=yes; else export CS_TEST_TERM=session; call=new-session; fi
            local rc=0
            _drain >/dev/null || rc=$?
            assert_eq 143 "$rc" "$1 preserves tmux signal" || return 1
            if [ "$1" = spawn ]; then assert_file_exists "$CS_SESSIONS_ROOT/.spawn/game@t.seed" "keep uncertain seed" || return 1; fi
            assert_eq "begun $step" "$(cat "$journal/$op/steps")" "$1 stays uncertain" || return 1
            _group_refusal "uncertain operation $op requires review; type: !cs -group reconcile $op" _drain || return 1
            assert_not_exists "$journal/$op/receipt" "$1 no signal receipt" || return 1
            assert_eq 1 "$(grep -c "^$call " "$FAKE_TMUX_DIR/log")" "$1 no signal retry" || return 1
            [ "$call" != new-session ] || assert_eq 0 "$(grep -c '^new-window ' "$FAKE_TMUX_DIR/log")" "$1 opens no window after a signalled new-session"
            return ;;
        before)
            _check_stop "failed $step" || return 1
            assert_eq "$expected" "$(cat "$journal/$op/err")" "diagnostic before failure record" || return 1
            _check_uncertain
            return ;;
        after)
            _check_stop "after failed $step" || return 1
            # The stop precedes job-send's own explanation of the failed spawn.
            if [ "$1" = job-send ]; then
                expected="no space for new window
Error: tmux new-window failed for game"
            fi ;;
    esac
    out=$(_drain) || { echo "  FAIL: $1 failure needs a receipt"; return 1; }
    assert_eq 1 "$(jq -r .exit <<< "$out")" "$1 failure exit" || return 1
    assert_eq "$(printf '%s\n' "$expected" | jq -Rs .)" "$(jq -c .diagnostic <<< "$out")" "$1 diagnostic" || return 1
    assert_eq "begun $step"$'\n'"failed $step" "$(cat "$journal/$op/steps")" "$1 failed step" || return 1
    assert_eq "$out" "$(_drain)" "$1 same receipt" || return 1
    assert_eq "$count" "$(grep -c "^$call " "$FAKE_TMUX_DIR/log")" "$1 no retry on drain" || return 1
    if [ "$1" = spawn ]; then
        assert_not_exists "$CS_SESSIONS_ROOT/.spawn/game@t.seed" "failed request retires its seed" || return 1
        if [ -z "${2:-}" ]; then
            "$CS_BIN" -request-ack "$op" >/dev/null && _drain || return 1
            CS_TMUX_BIN="$working"
            _coordinator_submit 2 "$CS_BIN" -spawn game@t --task one || return 1
        fi
    fi
)
test_group_spawn_signal() { _failed_tmux_request spawn signal; }
test_group_send_signal() { _failed_tmux_request job-send signal; }
test_group_open_signal() { _failed_tmux_request open signal; }
test_group_spawn_session_signal() { _failed_tmux_request spawn session-signal; }
run_test test_group_spawn_signal
run_test test_group_send_signal
run_test test_group_open_signal
run_test test_group_spawn_session_signal

test_group_open_failure() { _failed_tmux_request open; }
test_group_spawn_failure() { _failed_tmux_request spawn; }
test_group_send_failure() { _failed_tmux_request job-send; }
test_group_spawn_failure_replay() { _failed_tmux_request spawn after; }
test_group_send_failure_replay() { _failed_tmux_request job-send after; }
run_test test_group_spawn_failure_replay
run_test test_group_send_failure_replay

test_group_pane_failure_replay() { _failed_tmux_request open after; }
test_group_pane_failure_interrupted() { _failed_tmux_request open before; }
run_test test_group_open_failure
run_test test_group_spawn_failure
run_test test_group_send_failure
run_test test_group_pane_failure_replay
run_test test_group_pane_failure_interrupted

test_group_spawn_payload() (
    _coordinator && _request_tmux || return 1
    local brief="$TEST_TMPDIR/brief.md" seed="$CS_SESSIONS_ROOT/.spawn/game@t.seed"
    printf '## Goal\npaint\n## Done when\n## Constraints\n## Context\n## Review\n## Report back\n\n' > "$brief"
    _coordinator_submit 1 "$CS_BIN" -spawn game@t --task one --task two --brief "$brief" || return 1
    { printf 'one\ntwo\n--- cs-spawn-brief ---\n'; cat "$brief"; } > "$TEST_TMPDIR/expected"
    tail -n +3 "$seed" > "$TEST_TMPDIR/payload" || return 1
    cmp -s "$TEST_TMPDIR/expected" "$TEST_TMPDIR/payload" || { echo "  FAIL: seed preserves tasks and brief bytes"; return 1; }
)
run_test test_group_steps_ignored
run_test test_group_sent_replay
run_test test_group_sent_window_replay
run_test test_group_spawn_window_replay
run_test test_group_open_pane_replay
run_test test_group_spawn_payload

_group_hook() {
    local empty='{}'
    PATH="${hook_bin:-$SCRIPT_DIR/../bin}:$PATH" "$BASH" "$SCRIPT_DIR/../hooks/fence-guard.sh" \
        "group-$1" "$CS_SESSIONS_ROOT" studio "$CS_GROUP_LAUNCH" <<< "${2:-$empty}"
}

_hook_silent() {
    local out rc=0
    out=$(_group_hook "$2" "${3-}" 2>&1) || rc=$?
    assert_eq "$1" "$rc" "$2 status" && assert_eq "" "$out" "$2 silent"
}

_hook_stub() {
    hook_bin="$TEST_TMPDIR/hook"
    mkdir "$hook_bin" || return 1
    printf '#!/bin/sh\n: > "$0.called"\n' > "$hook_bin/cs"
    chmod +x "$hook_bin/cs"
}

test_group_hook_idle() (
    _coordinator && _hook_stub || return 1
    mkdir "$slot" && touch "$slot/fedcba9876543210fedcba9876543210.1" || return 1
    local mode
    for mode in post failure stop; do _hook_silent 0 "$mode" || return 1; done
    assert_not_exists "$hook_bin/cs.called" "idle callback starts no cs"
)

test_group_hook_link() (
    _coordinator && _hook_stub || return 1
    ln -s "$TEST_TMPDIR" "$slot" || return 1
    local mode
    for mode in post failure stop; do _hook_silent 1 "$mode" || return 1; done
    assert_not_exists "$hook_bin/cs.called" "linked slot starts no cs"
)

# The /job skill has the group's claude write a brief into the slot's
# drafts/ folder, the one place in its .cs its sandbox lets it write. A
# drafts/ folder with a brief in it is no request: an idle callback stays
# silent and starts no cs.
test_group_hook_drafts() (
    _coordinator && _hook_stub || return 1
    mkdir -p "$slot/drafts" && printf '## Goal\npaint\n' > "$slot/drafts/paint.md" || return 1
    _hook_silent 0 post || return 1
    assert_not_exists "$hook_bin/cs.called" "a drafts folder starts no cs"
)
run_test test_group_hook_drafts

test_group_hook_linked_meta() (
    _coordinator && _hook_stub || return 1
    mkdir "$slot" && touch "$slot/$op" || return 1
    mv "$CLAUDE_SESSION_META_DIR" "$TEST_TMPDIR/notes" &&
        ln -s "$TEST_TMPDIR/notes" "$CLAUDE_SESSION_META_DIR" || return 1
    _hook_silent 1 post && assert_not_exists "$hook_bin/cs.called" "linked metadata starts no cs"
)
run_test test_group_hook_linked_meta

test_group_hook_arguments() (
    local out rc mode
    for mode in group-post group-pre; do
        rc=0
        out=$("$BASH" "$SCRIPT_DIR/../hooks/fence-guard.sh" "$mode" "$CS_SESSIONS_ROOT" studio 2>&1) || rc=$?
        assert_eq 2 "$rc" "$mode: missing nonce" && assert_eq "fence guard: invalid callback arguments" "$out" "$mode: argument diagnostic" || return 1
    done
)

# The hook input of a Write of <path>.
_write_input() {  # path
    jq -nc --arg path "$1" '{tool_name: "Write", tool_input: {file_path: $path, content: "x"}}'
}

# group-pre denies the file tool of hook input <input> for <reason>.
_pre_denied() {  # input, reason
    local out
    out=$(_group_hook pre "$1") || { echo "  FAIL: group-pre exits non-zero on $1"; return 1; }
    assert_eq "$(jq -cnS --arg why "$2" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $why}}')" \
        "$(jq -cS . <<< "$out")" "group-pre denies $1"
}

# Before each file tool of a group's claude, the guard's group-pre mode
# denies a write into any path the sandbox of the group's launch settings
# denies, as file tools ignore the sandbox. It goes by identity, so on a
# filesystem that ignores letter case another case of a denied folder is
# denied too, and elsewhere it is another folder; and by name, case-folded,
# for a denied path that does not exist. A write elsewhere gets no output
# and exit 0. A write through a second hard link, and any write while the
# launch settings are missing or a link, is denied (F68).
test_group_hook_pre_denies_what_the_launch_sandbox_denies() (
    local R="$CS_SESSIONS_ROOT" settings out
    _on_a_mac || return 1
    _studio_with_game || return 1
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    settings="$R/.groups/launch/studio/settings.json"
    CS_GROUP_LAUNCH=$(cat "$R/.groups/launch/studio/launch") || return 1
    _hook_silent 0 pre "$(_write_input "$R/studio/notes.md")" || return 1
    if [ "$R/.groups" -ef "$R/.GROUPS" ]; then
        _pre_denied "$(_write_input "$R/.GROUPS/approvals/studio/x")" \
            "$R/.GROUPS/approvals/studio/x lies in $R/.groups, which studio's claude may not write" || return 1
        _pre_denied "$(_write_input "$R/studio/.CS/LOCAL/x")" \
            "$R/studio/.CS/LOCAL/x lies in $R/studio/.cs/local, which studio's claude may not write" || return 1
    else
        _hook_silent 0 pre "$(_write_input "$R/.GROUPS/approvals/studio/x")" || return 1
        _hook_silent 0 pre "$(_write_input "$R/studio/.CS/LOCAL/x")" || return 1
    fi
    assert_not_exists "$R/.spawn" "the sessions root has no .spawn" || return 1
    _pre_denied "$(_write_input "$R/.SPAWN/x")" "$R/.SPAWN/x lies in $R/.spawn, which studio's claude may not write" || return 1
    _pre_denied "$(jq -nc --arg path "$R/game/.cs/x.ipynb" '{tool_name: "NotebookEdit", tool_input: {notebook_path: $path}}')" \
        "$R/game/.cs/x.ipynb lies in $R/game/.cs, which studio's claude may not write" || return 1
    ln "$R/.groups/launch/studio/launch" "$R/studio/nonce" || return 1
    _pre_denied "$(_write_input "$R/studio/nonce")" "$R/studio/nonce is a file with more than one link, so studio's claude may not write it" || return 1
    mv "$settings" "$TEST_TMPDIR/settings.json" || return 1
    _pre_denied "$(_write_input "$R/studio/notes.md")" \
        "studio's launch settings $settings are missing or a link, so its claude may write no file" || return 1
    ln -s "$TEST_TMPDIR/settings.json" "$settings" || return 1
    _pre_denied "$(_write_input "$R/studio/notes.md")" \
        "studio's launch settings $settings are missing or a link, so its claude may write no file" || return 1
)
run_test test_group_hook_pre_denies_what_the_launch_sandbox_denies

_hook_text() {
    printf 'cs request %s: %s\nAcknowledge it with cs -request-ack %s; until then cs refuses the next request.' \
        "$op" "$("$CS_BIN" -request-status "$op")" "$op"
}

_hook_mail() (
    _coordinator || return 1
    "$CS_BIN" -msg game hi >/dev/null || return 1
    local out
    out=$(_group_hook "$1") || { echo "  FAIL: $1 callback"; return 1; }
    assert_eq "$2" "$(jq -r .hookSpecificOutput.hookEventName <<< "$out")" "mail event" || return 1
    assert_eq "$(_hook_text)" "$(jq -r .hookSpecificOutput.additionalContext <<< "$out")" "mail receipt" || return 1
    local twice
    for twice in no yes; do
        if [ "$twice" = yes ]; then _hook_silent 0 stop || return 1; fi
        jq -es 'length==1 and .[0].body=="hi"' "$CS_SESSIONS_ROOT/game/.cs/local/mail/new/"*.json >/dev/null || return 1
    done
    "$CS_BIN" -request-ack "$op" >/dev/null && _hook_silent 0 post && assert_not_exists "$slot/$op" "ack drained"
)
test_group_hook_post() { _hook_mail post PostToolUse; }
test_group_hook_failure() { _hook_mail failure PostToolUseFailure; }

test_group_hook_pending() (
    _coordinator && _stage_group list && mkdir -p "$journal/$op" && _lock_group_op || return 1
    _hook_silent 0 post 7<&- && _hook_silent 0 stop 7<&-
)

test_group_hook_write() (
    _coordinator && mkdir "$slot" || return 1
    printf '{"action":"group","fields":{},"launch":"%s","sequence":1,"verb":"list","version":1}' "$CS_GROUP_LAUNCH" > "$slot/$op"
    _hook_silent 0 stop && assert_file_exists "$journal/$op/receipt" "stop drained direct write"
)

test_group_hook_refusal() (
    _coordinator && _in_group studio job-send paint >/dev/null || return 1
    local out expected
    out=$(_group_hook post) || { echo "  FAIL: refused post callback"; return 1; }
    expected=$(_hook_text)
    assert_eq "$expected" "$(jq -r .hookSpecificOutput.additionalContext <<< "$out")" "refusal receipt" || return 1
    assert_eq "$expected" "$(_group_hook stop | jq -r 'select(.decision=="block").reason')" "stop blocks" || return 1
    _hook_silent 0 stop '{"stop_hook_active":true}'
)

test_group_hook_uncertain() (
    _coordinator && "$CS_BIN" -msg game hi >/dev/null || return 1
    local rc=0
    _interrupt_group_mail || rc=$?
    assert_eq 143 "$rc" "interrupt" || return 1
    assert_eq "{\"state\":\"refused\",\"diagnostic\":\"uncertain operation $op requires review; type: !cs -group reconcile $op\"}" \
        "$(_group_hook post | jq -r .hookSpecificOutput.additionalContext)" "uncertain diagnostic"
)
run_test test_group_hook_idle
run_test test_group_hook_link
run_test test_group_hook_arguments
run_test test_group_hook_post
run_test test_group_hook_failure
run_test test_group_hook_pending
run_test test_group_hook_write
run_test test_group_hook_refusal
run_test test_group_hook_uncertain

_sandbox_snapshot() {
    find "$CS_SESSIONS_ROOT" "$HOME" -exec perl -e 'for (@ARGV) { print "$_ ", (lstat $_)[7], "\n" }' {} + | sort
}

_sandbox_fixture() {
    _coordinator && _submit_guard || return 1
    local guard="$TEST_TMPDIR/guard"
    export PATH="$guard:$PATH" CS_PS_BIN="$guard/ps" CS_TMUX_BIN="$guard/tmux" CS_SUBMIT_SENTINEL="$guard/called"
    export CS_ACTOR=studio
    mkdir -p "$CLAUDE_SESSION_META_DIR/memory"
    echo hello > "$CLAUDE_SESSION_META_DIR/memory/narrative.studio.md"
}

_sandbox_unchanged() {
    assert_not_exists "$CS_SUBMIT_SENTINEL" "no ps or tmux for $*" || return 1
    _sandbox_snapshot > "$TEST_TMPDIR/after"
    diff "$TEST_TMPDIR/before" "$TEST_TMPDIR/after"
}

_local_form() {
    local expected=0 rc=0
    CS_GROUP_LAUNCH='' "$CS_BIN" "$@" >/dev/null 2>&1 || expected=$?
    _sandbox_snapshot > "$TEST_TMPDIR/before"
    "$BASH" "$TEST_TMPDIR/probed" "$@" >/dev/null 2>&1 || rc=$?
    assert_eq "$expected" "$rc" "local $*" && assert_not_exists "$TEST_TMPDIR/probe" "no probe for $*" &&
        _sandbox_unchanged "$@"
}

test_group_local_forms() (
    _sandbox_fixture || return 1
    sed '/^_group_request_sandboxed() {/a\
    : > "$TEST_TMPDIR/probe"
' "$CS_BIN" > "$TEST_TMPDIR/probed" || return 1
    export TEST_TMPDIR
    local flag
    for flag in -h -help --help -v -version --version -whoami -conversations; do _local_form "$flag" || return 1; done
    _local_form -vet-session "$CLAUDE_SESSION_DIR" && _local_form -search hello &&
        _local_form -narrative rotate && _local_form -group jobs &&
        _local_form -checkpoint list && _local_form -archive-tasks plan &&
        _local_form -msg log && _local_form -msg thread &&
        _local_form -queue list && _local_form -queue log &&
        _local_form -config list && _local_form -config get CS_STATUSLINE_LAYOUT &&
        _local_form -session-history-dirs &&
        _local_form -msg --help && _local_form -group -help && _local_form -spawn -h
)

_sandbox_refuses() (
    _sandbox_fixture || return 1
    local words="$1"
    shift
    _sandbox_snapshot > "$TEST_TMPDIR/before"
    _group_refusal "cs${words:+ $words} writes outside studio's sandbox; run it from a terminal" "$CS_BIN" "$@" </dev/null &&
        _sandbox_unchanged "$@"
)

test_group_refuse_bare() { _sandbox_refuses ""; }
test_group_refuse_session() { _sandbox_refuses game game; }
test_group_refuse_session_mail() { _sandbox_refuses game game -msg hello; }
test_group_refuse_list() { _sandbox_refuses -list -list; }
test_group_refuse_rm() { _sandbox_refuses -rm -rm game; }
test_group_refuse_config() { _sandbox_refuses "-config set" -config set CS_QUEUE_MAX_CTX 55; }
test_group_refuse_queue() { _sandbox_refuses "-queue accept" -queue accept 1; }
test_group_refuse_who() { _sandbox_refuses -who -who; }
test_group_refuse_paths() { _sandbox_refuses -commit-paths -commit-paths --job studio/x --accept-head; }
test_group_refuse_paths_without_job() { _sandbox_refuses -commit-paths -commit-paths -m m --since HEAD --within art/ --snapshot s; }
test_group_refuse_control() { _sandbox_refuses "-group a?b?" -group $'a\nb\t'; }

test_group_secrets_help() (
    _sandbox_fixture || return 1
    # find_secrets_script checks the executable beside cs first.
    local bin="$TEST_TMPDIR/bin"
    mkdir "$bin" && cp "$CS_BIN" "$bin/cs" || return 1
    printf '#!/bin/sh\n: > "$0.called"\n' > "$bin/cs-secrets" || return 1
    chmod +x "$bin/cs-secrets" || return 1
    _sandbox_snapshot > "$TEST_TMPDIR/before"
    _group_refusal "cs -secrets writes outside studio's sandbox; run it from a terminal" "$bin/cs" -secrets --help &&
        assert_not_exists "$bin/cs-secrets.called" "no secrets helper" && _sandbox_unchanged -secrets --help
)
run_test test_group_secrets_help

test_group_terminal_list() (
    _coordinator && chmod 755 "$launch_dir" || return 1
    local expected out
    expected=$(CS_GROUP_LAUNCH='' "$CS_BIN" -list) && out=$("$CS_BIN" -list) &&
        assert_eq "$expected" "$out" "terminal list"
)
run_test test_group_local_forms

test_group_checkpoint_saves_from_the_sandbox() (
    _coordinator || return 1
    local out
    out=$("$CS_BIN" -checkpoint live 2>&1) || { echo "  FAIL: $out"; return 1; }
    assert_eq 1 "$(find "$CLAUDE_SESSION_META_DIR/checkpoints" -mindepth 1 -maxdepth 1 -name '*live*' | grep -c .)" "one checkpoint" || return 1
    assert_not_exists "$slot" "no request" || return 1
)
run_test test_group_checkpoint_saves_from_the_sandbox

# The folders of a group's .cs/local as its sandbox leaves them: readable, and
# closed to writes.
_deny_local() {
    trap 'chmod 755 "$launch_dir" "$CLAUDE_SESSION_META_DIR/local"; [ ! -d "$index" ] || chmod 755 "$index"' EXIT
    [ ! -d "$index" ] || chmod 555 "$index" || return 1
    chmod 555 "$CLAUDE_SESSION_META_DIR/local"
}
_said() {  # conversation timestamp text
    jq -cn --arg ts "$2" --arg text "$3" '{type: "user", message: {role: "user", content: $text}, timestamp: $ts}' \
        >> "$transcripts/$1.jsonl"
}
_history() {  # search.sh args...
    "$BASH" "$SCRIPT_DIR/../skills/session-history/scripts/search.sh" "$@"
}
_history_fixture() {
    _sandbox_fixture || return 1
    transcripts="$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$CLAUDE_SESSION_DIR")"
    index="$CLAUDE_SESSION_META_DIR/local/conversation-index"
    export CS_BIN TMPDIR="$TEST_TMPDIR/tmp"
    unset CLAUDE_CODE_SESSION_ID
    mkdir -p "$transcripts" "$TMPDIR" "$CLAUDE_SESSION_META_DIR/local"
}
# Two conversations, indexed as a group's are: by its Stop hook, which runs
# outside the sandbox.
_indexed_group() {
    _history_fixture || return 1
    _said conv-a 2026-11-02T10:00:00.000Z "the heron nests" || return 1
    _said conv-now 2026-11-03T10:00:00.000Z "the heron flies" || return 1
    jq -cn --arg tp "$transcripts/conv-now.jsonl" '{hook_event_name: "Stop", session_id: "conv-now", transcript_path: $tp}' \
        | bash "$SCRIPT_DIR/../hooks/stop-notices.sh" > /dev/null || return 1
    _deny_local
}

# A search killed before it could clean up, its work folder made to look old.
_killed_search() {
    mkdir "$TEST_TMPDIR/kill-bin" || return 1
    printf '#!/bin/sh\nkill -9 "$PPID"\n' > "$TEST_TMPDIR/kill-bin/rg" && chmod +x "$TEST_TMPDIR/kill-bin/rg" || return 1
    { PATH="$TEST_TMPDIR/kill-bin:$PATH" _history search heron; } > /dev/null 2>&1 || true
    left=$(ls -A "$TMPDIR") && [ -n "$left" ] || { echo "  FAIL: the killed search left no work folder"; return 1; }
    touch -t 202001011200 "$TMPDIR/$left"
}

test_group_history_reads_the_index() (
    require_tool rg || return $?
    _indexed_group || return 1
    _sandbox_snapshot > "$TEST_TMPDIR/before"
    local out left own
    _killed_search || return 1
    own="$TMPDIR/${left%.*}"
    # The folder of a search that has been running for two hours.
    cp -R "$TMPDIR/$left" "$own.running" || return 1
    touch -t "$(date -v-2H '+%Y%m%d%H%M' 2> /dev/null || date -d '2 hours ago' '+%Y%m%d%H%M')" "$own.running" || return 1
    # Old entries of the person's own whose names only look like a work
    # folder's, one with a link where a work folder has its mark.
    mkdir "$own.backup" "$own.linked" || return 1
    echo keep > "$own.backup/keep" && echo keep > "$own.linked/keep" && echo keep > "$own.notes" || return 1
    ln -s "$own.notes" "$own.linked/.cs-session-history-work" || return 1
    touch -t 202001011200 "$own.backup" "$own.linked" "$own.notes" || return 1
    out=$(_history search heron 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "conv-now 2026-11-03T10:00:00.000Z user: the heron flies
conv-a 2026-11-02T10:00:00.000Z user: the heron nests" "$out" "both conversations" || return 1
    out=$(_history show conv-a 2026-11-02T10:00:00.000Z 2>&1) || { echo "  FAIL: show failed: $out"; return 1; }
    assert_eq "> 2026-11-02T10:00:00.000Z user: the heron nests" "$out" "the message in place" || return 1
    _group_refusal "session-history: this sandbox cannot update the index; cs does when a turn ends" _history refresh || return 1
    assert_eq "${left%.*}.backup
${left%.*}.linked
${left%.*}.notes
${left%.*}.running" "$(ls -A "$TMPDIR")" "no dead work folder left, and nothing else gone" || return 1
    assert_file_exists "$own.backup/keep" "the person's folder is whole" || return 1
    assert_file_exists "$own.linked/keep" "the person's folder with the link is whole" || return 1
    _sandbox_unchanged search
)

test_group_history_names_what_the_index_lacks() (
    require_tool rg || return $?
    _indexed_group || return 1
    export CLAUDE_CODE_SESSION_ID=conv-now
    local out line="session-history: this sandbox cannot update the index; conversations whose newest lines it lacks until a turn ends:"
    local hit="conv-a 2026-11-02T10:00:00.000Z user: the heron nests"
    touch -t 202601011200 "$transcripts/conv-a.jsonl" || return 1
    _said conv-now 2026-11-03T10:00:01.000Z "and the heron lands" || return 1
    out=$(_history search heron 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "$hit" "$out" "neither the asking conversation counts nor one that only has a later time" || return 1
    out=$(_history show conv-a 2026-11-02T10:00:00.000Z 2>&1) || { echo "  FAIL: show failed: $out"; return 1; }
    assert_eq "> 2026-11-02T10:00:00.000Z user: the heron nests" "$out" "a conversation indexed whole" || return 1
    _group_refusal "$line 1
session-history: no message at 2026-11-03T10:00:01.000Z in conversation conv-now" \
        _history show conv-now 2026-11-03T10:00:01.000Z || return 1
    # A line Claude Code is still writing, then its end.
    _said half 2026-11-02T10:00:01.000Z "the heron left" || return 1
    printf '%s' "$(cat "$transcripts/half.jsonl")" >> "$transcripts/conv-a.jsonl" && rm "$transcripts/half.jsonl" || return 1
    out=$(_history search heron 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "$hit" "$out" "a half-written line is not a line the index lacks" || return 1
    echo >> "$transcripts/conv-a.jsonl"
    out=$(_history search heron 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "$line 1
$hit" "$out" "one conversation behind" || return 1
    chmod 000 "$transcripts/conv-a.jsonl"
    out=$(_history search heron 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "$line 1
$hit" "$out" "a transcript that cannot be read may hold newer lines" || return 1
    chmod 600 "$transcripts/conv-a.jsonl"
    out=$(_history search --include-current nests 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "$line 2
$hit" "$out" "two with the asking one" || return 1
    # Rewritten shorter, then empty.
    : > "$transcripts/conv-a.jsonl"
    _said conv-a 2026-11-02T10:00:02.000Z "gone" || return 1
    out=$(_history search zebra 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "$line 1" "$out" "a transcript that shrank holds other lines" || return 1
    : > "$transcripts/conv-a.jsonl"
    out=$(_history search zebra 2>&1) || { echo "  FAIL: search failed: $out"; return 1; }
    assert_eq "" "$out" "an emptied transcript has no line the index lacks" || return 1
)

test_group_history_before_the_first_index() (
    require_tool rg || return $?
    _history_fixture && _deny_local || return 1
    _sandbox_snapshot > "$TEST_TMPDIR/before"
    _group_refusal "Error: no conversation of this session is indexed yet; cs indexes them when a turn ends" _history search heron &&
        _sandbox_unchanged search
)
run_test test_group_history_reads_the_index
run_test test_group_history_names_what_the_index_lacks
run_test test_group_history_before_the_first_index
run_test test_group_refuse_bare
run_test test_group_refuse_session
run_test test_group_refuse_session_mail
run_test test_group_refuse_list
run_test test_group_refuse_rm
run_test test_group_refuse_config
run_test test_group_refuse_queue
run_test test_group_refuse_who
run_test test_group_refuse_paths
run_test test_group_refuse_paths_without_job
run_test test_group_refuse_control
run_test test_group_terminal_list

_group_skill_receipt() {
    local token file="$SCRIPT_DIR/../skills/$1/SKILL.md"
    for token in 'request <operation> queued; its result comes back after this command' \
        'cs -request-ack <operation>' 'cs -request-status' '`job`' '`output`'; do
        grep -Fq "$token" "$file" || { echo "  FAIL: /$1 missing $token"; return 1; }
    done
}

test_group_skill_consent() {
    local file="$SCRIPT_DIR/../skills/group/SKILL.md"
    local line='<group>: add needs your approval; type: !cs -group add <member> --consent yes'
    assert_eq 1 "$(sed '/^## /,$d' "$file" | grep -Fc "$line")" "sandbox approval line" &&
        assert_eq 1 "$(sed -n '/^## \/group add /,/^## \/group remove /p' "$file" | grep -Fc "$line")" "add approval line"
}
run_test test_group_skill_consent

test_group_skill_receipt() { _group_skill_receipt group; }
test_job_skill_receipt() { _group_skill_receipt job; }
run_test test_group_skill_receipt
run_test test_job_skill_receipt

_run_job_fixture() {
    mkdir -p "$TEST_TMPDIR/pm" || return 1
    _stub_uname "$TEST_TMPDIR" "${1:-Darwin}" || return 1
    export PATH="$TEST_TMPDIR/pm:$PATH"
    brief="$TEST_TMPDIR/brief.md"
    printf '%s\n' '## Goal' paint '## Done when' '- notes' '## Constraints' notes '## Context' notes \
        '## Review' notes '## Report back' notes '## Delivery' '- goal: branch' > "$brief"
}

# _group_refusal forwards the optional arguments.
# shellcheck disable=SC2120
_new_run_job() {
    _in_group studio job-new --unattended --member game --task paint --brief "$brief" "$@"
}

test_run_job_record() (
    _studio_with_game && _run_job_fixture || return 1
    local id dir
    id=$(_new_run_job) || { echo "  FAIL: unattended job creation"; return 1; }
    dir="$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id"
    _load_runner && _job_record "$CS_SESSIONS_ROOT/studio" "$id" || return 1
    assert_eq 'read unattended paint 0' "$_JOB_MODE $_JOB_ROUTE $_JOB_TASK ${#_JOB_WRITES[@]}" "unattended fields" || return 1
    local bad
    cp "$dir/job" "$dir/original"
    for bad in '/^task:/d' 's/task: paint/task: ./' 's/self: no/self: yes/' 's/mode: read/fenced: yes/' 's/created:/write: notes/'; do
        sed "$bad" "$dir/original" > "$dir/job"
        printf 'created: 1\n' >> "$dir/job"
        if _job_record "$CS_SESSIONS_ROOT/studio" "$id"; then echo "  FAIL: accepted $bad"; return 1; fi
    done
)

test_run_job_request() (
    _coordinator && _run_job_fixture || return 1
    _coordinator_submit 1 _new_run_job || return 1
    local id
    id=$(jq -r .job "$journal/$op/receipt")
    assert_file_contains "$CLAUDE_SESSION_META_DIR/local/jobs/$id/job" 'task: paint' "runner task" || return 1
    jq -cSj '.sequence=2 | .fields.task="../paint"' "$journal/$op/request" > "$slot/$CS_GROUP_LAUNCH.2"
    _group_refusal "$CS_GROUP_LAUNCH.2: invalid group request" _drain
)

test_run_job_options() (
    _studio_with_game && _run_job_fixture || return 1
    local opt
    local -a args
    for opt in '--mode read' '--write notes' --self --fenced; do
        read -r -a args <<< "$opt"
        _group_refusal 'Error: Usage: cs -group job-new --unattended --member <m> --task <t> --brief <file>' _new_run_job "${args[@]}" || return 1
    done
    _group_refusal 'Error: Worktree feature name cannot start with a dot' _new_run_job --task . || return 1
    echo notes > "$brief"
    _group_refusal "Error: cs -spawn --unattended: $brief has no item under ## Done when; an unattended run ends when its items hold, one per line" _new_run_job
)

test_run_job_platform() (
    _studio_with_game && _run_job_fixture Linux || return 1
    _group_refusal 'Error: cs -group job-new: unattended jobs require macOS (platform Linux)' _new_run_job
)

test_run_job_subfolder() (
    _studio_with_game && _run_job_fixture || return 1
    create_test_session art >/dev/null
    mkdir "$TEST_TMPDIR/repo" && git init -q "$TEST_TMPDIR/repo" || return 1
    mv "$CS_SESSIONS_ROOT/art" "$TEST_TMPDIR/repo/art" && ln -s "$TEST_TMPDIR/repo/art" "$CS_SESSIONS_ROOT/art" || return 1
    _in_group studio add art --consent no >/dev/null || return 1
    _group_refusal 'Error: cs -group job-new: art is a subfolder member; an unattended job needs a whole-repository member' _new_run_job --member art
)
run_test test_run_job_record
run_test test_run_job_request
run_test test_run_job_options
run_test test_run_job_platform
run_test test_run_job_subfolder

_run_job_open() {
    _studio_with_game && _run_job_fixture || return 1
    id=$(_new_run_job) || return 1
    group_dir="$CS_SESSIONS_ROOT/studio"
    job="$group_dir/.cs/local/jobs/$id"
    run="$CS_SESSIONS_ROOT/.unattended/game@paint"
    start=$(git -C "$CS_SESSIONS_ROOT/game" rev-parse HEAD) || return 1
    mkdir -p "$run" && _load_runner
}

_run_job_facts() (
    local CLAUDE_SESSION_NAME=game@paint RUN_DIR="$run" RUN_VERIFY="$run" CS_FILES="$run" QREFUSED="" QUEUE="$run/queue" NL=$'\n'
    sed -n '/^_run_facts() {/,/^}/p' "$SCRIPT_DIR/../hooks/stop-blocks.sh" > "$run/helper.sh"
    export RUN_DIR RUN_VERIFY CS_FILES QREFUSED QUEUE NL
    source "$run/helper.sh"
    _run_git() { git -C "$CS_SESSIONS_ROOT/game" "$@"; }
    _run_round_load() { :; }
    _run_goal_task() { :; }
    _run_base_tasks() { :; }
    _run_commits_tagged() { :; }
    _run_delivery_mode() { :; }
    _run_delivered() { :; }
    _run_done_items() { :; }
    _run_open_decisions() { :; }
    echo "$start" > "$run/start-sha"
    echo "$1" > "$run/state"
    _run_facts "$1" "$2" > "$run/facts.md"
)

test_run_job_state() (
    _run_job_open || return 1
    assert_eq new "$(_job_state "$group_dir" "$id")" "new" || return 1
    printf '1\tunattended\t%s\n' "$start" > "$job/sent"
    assert_eq sent "$(_job_state "$group_dir" "$id")" "sent" || return 1
    _run_job_facts "done" notes || return 1
    assert_eq taken "$(_job_state "$group_dir" "$id")" "run took job" || return 1
    _job_close studio "$id" "done" || return 1
    assert_file_contains "$job/outcome" 'outcome: done-unverified' "branch" &&
        assert_file_contains "$job/outcome" 'reason: work on cs/paint until /finish' "finish" &&
        assert_eq closed "$(_job_state "$group_dir" "$id")" "closed"
)

test_run_job_live() (
    _run_job_open || return 1
    cs_session_running() { [ "$1" = game@paint ]; }
    local state
    for state in running verifying; do
        echo "$state" > "$run/state"
        _group_refusal 'Error: cs -group job-close: game@paint is still running' _job_close studio "$id" "done" || return 1
    done
    echo running > "$run/state"
    cs_session_running() { return 1; }
    for state in failed abandoned; do
        _job_close studio "$id" "$state" || return 1
        assert_file_contains "$job/outcome" "outcome: $state" "given up" || return 1
        mv "$job/outcome" "$job/$state"
    done
    _job_close studio "$id" "done" && assert_file_contains "$job/outcome" 'outcome: done-unverified' "dead run"
)

test_run_job_kept() (
    _run_job_open || return 1
    local kept="$CS_SESSIONS_ROOT/game/.cs/local/unattended/paint"
    _run_job_facts parked notes || return 1
    _job_close studio "$id" "done" || { echo "  FAIL: parked run"; return 1; }
    assert_file_contains "$job/outcome" 'reason: notes' "park reason" || return 1
    mv "$job/outcome" "$job/parked"
    mkdir -p "$kept" && cp "$run/facts.md" "$kept/"
    _run_job_facts "done" notes && mv "$run" "$kept@2" || return 1
    sed '7s/since .*/since 0123:/' "$kept@2/facts.md" > "$job/copy"
    mv "$job/copy" "$kept@2/facts.md"
    _group_refusal "Error: cs -group job-close: no matching run for studio/$id" _job_close studio "$id" "done" || return 1
    printf '1\tunattended\t%s\n' "$start" > "$job/sent"
    _job_close studio "$id" "done" && assert_file_contains "$job/outcome" 'outcome: failed' "kept park" || return 1
    mv "$job/outcome" "$job/failed"
    printf '1\tunattended\t0123\n' > "$job/sent"
    _job_close studio "$id" "done" && assert_file_contains "$job/outcome" 'outcome: done-unverified' "second run"
)
run_test test_run_job_state
run_test test_run_job_live
run_test test_run_job_kept

test_run_job_consent() (
    _studio_with_game || return 1
    local file="$CS_SESSIONS_ROOT/.groups/consent-unattended/studio" before
    before=$(_in_group studio list --porcelain) || return 1
    _in_group studio rm game >/dev/null || return 1
    _in_group studio add game --consent no --unattended yes || { echo "  FAIL: grant unattended consent"; return 1; }
    assert_eq "$before" "$(_in_group studio list --porcelain)" "stable roster" || return 1
    assert_file_contains "$file" game "consent" || return 1
    _in_group studio rm game && assert_not_exists "$file" "removed consent" || return 1
    _in_group studio add game --consent yes --unattended no || return 1
    assert_not_exists "$file" "independent consent" || return 1
    _load_runner && _group_forget studio && assert_not_exists "$file" "forgot consent"
)

test_run_job_approval() (
    _coordinator || return 1
    _group_refusal 'studio: add needs your approval; type: !cs -group add notes --consent no --unattended yes' _in_group studio add notes --consent no --unattended yes || return 1
    assert_not_exists "$slot" "no submission" || return 1
    _stage_group add notes no || return 1
    jq -cSj '.fields.unattended="yes"' "$slot/$op" > "$slot/bad" && mv "$slot/bad" "$slot/$op" || return 1
    _group_refusal "$op: invalid group request" _drain
)
run_test test_run_job_consent
run_test test_run_job_approval

test_run_job_send_approval() (
    _coordinator && _run_job_fixture && _coordinator_submit 1 _new_run_job || return 1
    local id
    id=$(jq -r .job "$journal/$op/receipt")
    _group_refusal "studio: job-send needs your approval; type: !cs -group job-send $id" _in_group studio job-send "$id" || return 1
    assert_not_exists "$slot/$CS_GROUP_LAUNCH.2" "no submission" || return 1
    jq -cSj --arg id "$id" '.sequence=2 | .verb="job-send" | .fields={id:$id}' "$journal/$op/request" > "$slot/$CS_GROUP_LAUNCH.2"
    _group_refusal "$CS_GROUP_LAUNCH.2: invalid group request" _drain &&
        assert_not_exists "$CS_SESSIONS_ROOT/.spawn/game@paint.seed" "no seed"
)

test_run_job_send() (
    _studio_with_game && _run_job_fixture || return 1
    local game="$CS_SESSIONS_ROOT/game" seed="$CS_SESSIONS_ROOT/.spawn/game@paint.seed" id
    id=$(_new_run_job) || return 1
    _group_refusal 'Error: cs -group job-send: game has not consented to unattended runs for studio' _in_group studio job-send "$id" || return 1
    assert_not_exists "$seed" "no consent" || return 1
    _in_group studio job-close "$id" --as abandoned && _in_group studio rm game &&
        _in_group studio add game --consent yes --unattended yes || return 1
    id=$(_new_run_job) || return 1
    echo notes > "$game/notes"
    git -C "$game" add notes || return 1
    _group_refusal 'Error: cs -group job-send: game has uncommitted tracked changes; an unattended run starts from a clean base' _in_group studio job-send "$id" || return 1
    assert_not_exists "$seed" "dirty" || return 1
    git -C "$game" reset -q HEAD -- notes || return 1
    _in_group studio job-send "$id" || return 1
    assert_eq studio "$(sed -n 2p "$seed")" "no job" &&
        assert_eq '--- cs-spawn-unattended ---' "$(sed -n 3p "$seed")" "run" &&
        assert_eq "$(printf 'unattended\t%s' "$(git -C "$game" rev-parse HEAD)")" "$(cut -f2- "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$id/sent")" "start" &&
        assert_eq 'studio notify' "$(jq -r '.from+" "+.kind' "$game/.cs/local/mail/new"/*.json)" "one notify"
)

test_run_job_spawn_invariant() (
    _studio_with_game && _run_job_fixture || return 1
    _group_refusal 'Error: cs -spawn --job: a job is no unattended run; drop --unattended' "$CS_BIN" -spawn game --job x --unattended --brief "$brief"
)
run_test test_run_job_send_approval
run_test test_run_job_send
run_test test_run_job_spawn_invariant

test_run_job_skills() (
    local skill token
    for skill in group job; do
        for token in 'cs -group job-new --unattended --member <m> --task <t> --brief <f>' \
            '!cs -group add <m> --consent yes --unattended yes' '!cs -group job-send <id>' \
            'done-unverified' 'parked' 'taken' 'abandoned'; do
            grep -Fq "$token" "$SCRIPT_DIR/../skills/$skill/SKILL.md" || { echo "  FAIL: /$skill missing $token"; return 1; }
        done
    done
)
run_test test_run_job_skills

report_results
