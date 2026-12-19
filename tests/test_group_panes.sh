#!/usr/bin/env bash
# ABOUTME: Tests for a group's tmux window: cs <group> --panes opens the group in one window with a pane
# ABOUTME: per member that is not open, and cs -group open <member> splits one more pane beside the group.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"
# The path a pane command names cs by: the running cs's own folder, cd'd into.
CS_SELF="$(cd "$SCRIPT_DIR/../bin" && pwd)/cs"

# The sh inside the group's pane command: it runs the rest and, when that
# fails, keeps the pane open on its error until Enter.
PANE_WRAP='sh -c '\''"$@" || { s=$?; printf "\ncs exited with status %s. Press Enter to close this pane.\n" "$s"; read -r _; exit "$s"; }'\'' cs-pane'

# The sh inside a member's pane command: it runs the rest and, when that
# fails, prints the status and starts a shell in the member's folder.
MEMBER_WRAP='sh -c '\''"$@" || { s=$?; printf "\ncs exited with status %s. Opening a shell in the member folder.\n" "$s"; exec "${SHELL:-/bin/sh}" -i; }'\'' cs-pane'

setup() {
    TEST_TMPDIR="$(make_temp_dir test_group_panes)"
    TEST_TMPDIR="$(cd "$TEST_TMPDIR" && pwd -P)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    # A macOS group start writes this checkout's fence guard into its launch
    # settings and admits the managed settings tiers, which live under HOME.
    CS_HOOKS_DIR=$(cd "$SCRIPT_DIR/../hooks" && pwd -P) || return 1
    export CS_HOOKS_DIR CS_CLAUDE_MANAGED_DIR="$HOME/managed" CS_CLAUDE_MANAGED_PREFS_DIR="$HOME/prefs"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    export GIT_CEILING_DIRECTORIES="$TEST_TMPDIR"
    export CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/claude-projects"
    mkdir -p "$CS_TRANSCRIPTS_DIR"
    unset TMUX TMUX_PANE CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_SPAWN_TOKEN \
        CS_GROUP_PANES CS_PANES_WINDOW CS_UNATTENDED FAKE_CLAUDE_EXIT 2>/dev/null || true
    # A claude that records its argv, one argument per line, and exits with
    # FAKE_CLAUDE_EXIT (0 when unset).
    cat > "$TEST_TMPDIR/claude" << STUB
#!/bin/bash
[ "\$*" != --version ] || { echo '2.1.337 (Claude Code)'; exit 0; }
printf '%s\n' "\$@" > "$TEST_TMPDIR/argv"
exit "\${FAKE_CLAUDE_EXIT:-0}"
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
    # A tmux that logs each call as a line "tmux" and then one argument per
    # line. Its state lives in FAKE_TMUX_DIR: the file cs-session makes the
    # cs session exist (has-session answers yes, show-option prints its
    # @cs_managed stamp, new-session fails as a duplicate); new-session makes
    # it and prints window @1, new-window prints @2; fail-split names the
    # split-window call, counted from 1, that fails; each line of
    # no-space-splits names one that fails for want of room; list-panes prints
    # the file panes.
    export CS_TMUX_BIN="$TEST_TMPDIR/fake-tmux"
    export FAKE_TMUX_DIR="$TEST_TMPDIR/tmux-state"
    mkdir -p "$FAKE_TMUX_DIR"
    cat > "$CS_TMUX_BIN" << 'FAKE'
#!/usr/bin/env bash
d="$FAKE_TMUX_DIR"
printf '%s\n' tmux "$@" >> "$d/log"
case "$1" in
    has-session) [ -e "$d/cs-session" ]; exit ;;
    show-option) [ ! -e "$d/cs-session" ] || echo 1 ;;
    new-session)
        if [ -e "$d/cs-session" ]; then echo "duplicate session: cs" >&2; exit 1; fi
        : > "$d/cs-session"
        echo '@1'
        ;;
    new-window) echo '@2' ;;
    split-window)
        n=$(( $(cat "$d/splits" 2>/dev/null || echo 0) + 1 ))
        echo "$n" > "$d/splits"
        if [ "$n" = "$(cat "$d/fail-split" 2>/dev/null)" ]; then echo "cannot create pane" >&2; exit 1; fi
        if grep -qx "$n" "$d/no-space-splits" 2>/dev/null; then echo "no space for new pane" >&2; exit 1; fi
        ;;
    list-panes) cat "$d/panes" 2>/dev/null ;;
esac
exit 0
FAKE
    chmod +x "$CS_TMUX_BIN"
    BG_PIDS=""
}

teardown() {
    local pid
    for pid in ${BG_PIDS:-}; do
        kill "$pid" 2>/dev/null || true
    done
    if [ -n "${PT_NAME:-}" ]; then
        _pt_stop
    fi
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR CS_NO_UPDATE_CHECK CS_NO_ITERM2 CS_TMUX_BIN FAKE_TMUX_DIR \
        GIT_CEILING_DIRECTORIES 2>/dev/null || true
    export CS_PS_BIN="$CS_PS_STUB"
}

# cs -group run inside the group session <group>, as its skill runs it.
_in_group() {  # group, args...
    local group="$1"
    shift
    CLAUDE_SESSION_NAME="$group" CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/$group" \
        CLAUDE_SESSION_META_DIR="$CS_SESSIONS_ROOT/$group/.cs" "$CS_BIN" -group "$@"
}

# The group studio with the members named, each a session of its own, added
# in that order.
_studio_with() {  # member...
    local m
    create_test_session studio > /dev/null
    for m in "$@"; do
        create_test_session "$m" > /dev/null
        _in_group studio add "$m" --consent no > /dev/null || return 1
    done
}

# One tmux call as the stub logs it.
_call() {  # args...
    printf '%s\n' tmux "$@"
}

# The command the group's own pane runs: cs <group> again, marked so it opens
# the group there instead of building another window, with the sessions root
# and the claude of the caller.
_group_pane_command() {  # group
    printf '%s' "env 'CS_SESSIONS_ROOT=$CS_SESSIONS_ROOT' 'CLAUDE_CODE_BIN=$CLAUDE_CODE_BIN' $PANE_WRAP env CS_PANES_WINDOW=1 '$CS_SELF' '$1'"
}

# The command a member's pane runs: cs <member> --resume, asking nothing,
# with the sessions root and the claude of the caller.
_member_pane_command() {  # member
    printf '%s' "env 'CS_SESSIONS_ROOT=$CS_SESSIONS_ROOT' 'CLAUDE_CODE_BIN=$CLAUDE_CODE_BIN' $MEMBER_WRAP env CS_UNATTENDED=1 '$CS_SELF' '$1' --resume"
}

# The last argument of the <n>th logged call whose verb is <verb>: the
# command a window or a pane was given.
_logged_command() {  # verb, n
    awk -v verb="$1" -v want="$2" '
        $0 == "tmux" { if (hit) { found = 1; exit } at_verb = 1; next }
        at_verb { at_verb = 0; if ($0 == verb && ++n == want) hit = 1 }
        { last = $0 }
        END { if (hit) print last }' "$FAKE_TMUX_DIR/log"
}

# A live process that is neither cs nor its parent, standing in for the
# claude a session's lock names.
_hold_lock() {  # session
    sleep 60 > /dev/null 2>&1 &
    BG_PIDS="$BG_PIDS $!"
    printf '%s\n' "$!" > "$CS_SESSIONS_ROOT/$1/.cs/session.lock"
}

# cs studio --panes builds one window in the cs tmux session: the group's own
# pane first, then one split for each member that is not open, in roster
# order, each started in its member's folder, then one tiled layout. A member
# already open gets no pane and one line on the caller's terminal. The window
# is built outside tmux, so the invoking process starts no claude and prints
# how to attach. Nothing sends keys.
test_panes_open_one_window_with_a_pane_per_member_not_open() {
    local out rc=0
    _studio_with game art music || return 1
    : > "$FAKE_TMUX_DIR/cs-session"
    printf '%s\n' "claude --name art --settings x" > "$TEST_TMPDIR/ps-lines"
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the window is built: $out" || return 1
    assert_eq "$(printf '%s\n' "art is already open; no pane for it" \
        "studio opens in tmux session cs (window @2). Attach: '$CS_TMUX_BIN' attach -t cs")" "$out" \
        "one line for the member already open, then where the window is and how to attach" || return 1
    assert_eq "$(_call has-session -t =cs
        _call show-option -t cs -v @cs_managed
        _call list-windows -t =cs -F '#{window_name}'
        _call new-session -d -s cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
        _call new-window -t =cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
        _call split-window -d -t @2 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
        _call split-window -d -t @2 -c "$CS_SESSIONS_ROOT/music" "$(_member_pane_command music)"
        _call select-layout -t @2 tiled)" "$(cat "$FAKE_TMUX_DIR/log")" \
        "the group's window, a pane for game and music, none for art, one tiled layout" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "the invoking process started no claude" || return 1
}

# A session linked to the folder studio/<name> inside studio's repository,
# as tests/test_checkouts.sh links one into another session's checkout.
_session_in_studio() {  # name
    local dir="$CS_SESSIONS_ROOT/studio/$1"
    mkdir -p "$dir/.cs/local" && printf '# Session\n' > "$dir/CLAUDE.md" && ln -s "$dir" "$CS_SESSIONS_ROOT/$1"
}

# The group studio as a repository of its own, with members game, art and
# music added in that order: art a subfolder member, a session linked to
# studio/art inside studio's repository, game and music sessions of their
# own.
_studio_repo_with_subfolder_art() {
    local m
    create_test_session_with_git studio > /dev/null || return 1
    _session_in_studio art || return 1
    create_test_session game > /dev/null
    create_test_session music > /dev/null
    for m in game art music; do
        _in_group studio add "$m" --consent no > /dev/null || return 1
    done
}

# The window cs studio --panes builds with no cs session yet: the group's
# pane, then a split for game and one for music, none for art, then one
# tiled layout.
_window_without_art() {
    _call has-session -t =cs
    _call new-session -d -s cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
    _call set-option -t cs @cs_managed 1
    _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
    _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/music" "$(_member_pane_command music)"
    _call select-layout -t @1 tiled
}

# A subfolder member that runs inside the group's checkout is a member
# already open: it gets its line and no pane, the other members get theirs,
# and the open exits 0.
test_panes_pass_over_a_subfolder_member_open_in_the_groups_checkout() {
    local out rc=0
    _studio_repo_with_subfolder_art || return 1
    printf '%s\n' "claude --name art --settings x" > "$TEST_TMPDIR/ps-lines"
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the window is built: $out" || return 1
    assert_eq "$(printf '%s\n' "art is already open; no pane for it" \
        "studio opens in tmux session cs (window @1). Attach: '$CS_TMUX_BIN' attach -t cs")" "$out" \
        "one line for art, then where the window is and how to attach" || return 1
    assert_eq "$(_window_without_art)" "$(cat "$FAKE_TMUX_DIR/log")" \
        "the group's window, a pane for game and music, none for art, one tiled layout" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "the invoking process started no claude" || return 1
}

# CS_GROUP_PANES=all makes a plain cs studio build the same window with the
# subfolder member open.
test_the_setting_passes_over_a_subfolder_member_open_in_the_groups_checkout() {
    local out rc=0
    _studio_repo_with_subfolder_art || return 1
    printf '%s\n' "claude --name art --settings x" > "$TEST_TMPDIR/ps-lines"
    out=$(CS_GROUP_PANES=all "$CS_BIN" studio < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the window is built: $out" || return 1
    assert_eq "$(printf '%s\n' "art is already open; no pane for it" \
        "studio opens in tmux session cs (window @1). Attach: '$CS_TMUX_BIN' attach -t cs")" "$out" \
        "one line for art, then where the window is and how to attach" || return 1
    assert_eq "$(_window_without_art)" "$(cat "$FAKE_TMUX_DIR/log")" \
        "the group's window, a pane for game and music, none for art, one tiled layout" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "the invoking process started no claude" || return 1
}

# A session that is no member of the group, linked to a folder inside the
# group's repository and running there, refuses the panes open before any
# tmux call, whether or not a member runs in that checkout too.
test_panes_refuse_a_session_no_member_running_in_the_groups_checkout() {
    local out rc=0
    _studio_repo_with_subfolder_art || return 1
    _session_in_studio paint || return 1
    printf '%s\n' "claude --name paint --settings x" > "$TEST_TMPDIR/ps-lines"
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: Session paint is live in studio's checkout" "$rc|$out" \
        "the session that is no member is refused" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no tmux call was made" || return 1
    printf '%s\n' "claude --name art --settings x" "claude --name paint --settings x" > "$TEST_TMPDIR/ps-lines"
    rc=0
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: Session paint is live in studio's checkout" "$rc|$out" \
        "art open there too still leaves paint refused" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no tmux call was made with art open" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "and no claude started" || return 1
}

# A split tmux refuses costs that member its pane alone: cs names it, the
# members after it still get theirs, and the open exits 0 since the group's
# pane exists. With no cs session yet, the window is the new session's, and
# cs stamps the session as its own.
test_a_failing_split_names_its_member_and_the_others_get_theirs() {
    local out rc=0
    _studio_with game art music || return 1
    printf '2\n' > "$FAKE_TMUX_DIR/fail-split"
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the group's pane exists, so the open succeeds: $out" || return 1
    assert_eq "$(printf '%s\n' "cs: no pane for art: tmux split-window failed: cannot create pane" \
        "studio opens in tmux session cs (window @1). Attach: '$CS_TMUX_BIN' attach -t cs")" "$out" \
        "the member whose split failed is named" || return 1
    assert_eq "$(_call has-session -t =cs
        _call new-session -d -s cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
        _call set-option -t cs @cs_managed 1
        _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
        _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/art" "$(_member_pane_command art)"
        _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/music" "$(_member_pane_command music)"
        _call select-layout -t @1 tiled)" "$(cat "$FAKE_TMUX_DIR/log")" \
        "music is split after art's split failed" || return 1
}

# A split tmux refuses for want of room is tried once more after the window
# is tiled; when the second try fails too, cs names the member with tmux's
# reason and the members after it still get theirs.
test_a_crowded_split_is_tried_again_after_tiling() {
    local out rc=0
    _studio_with game art || return 1
    printf '1\n' > "$FAKE_TMUX_DIR/no-space-splits"
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "0|studio opens in tmux session cs (window @1). Attach: '$CS_TMUX_BIN' attach -t cs" "$rc|$out" \
        "the retried split gives game its pane" || return 1
    assert_eq "$(_call has-session -t =cs
        _call new-session -d -s cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
        _call set-option -t cs @cs_managed 1
        _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
        _call select-layout -t @1 tiled
        _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
        _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/art" "$(_member_pane_command art)"
        _call select-layout -t @1 tiled)" "$(cat "$FAKE_TMUX_DIR/log")" \
        "game's split is tried again after tiling, then art's" || return 1

    rm -f "$FAKE_TMUX_DIR/log" "$FAKE_TMUX_DIR/splits" "$FAKE_TMUX_DIR/cs-session"
    printf '1\n2\n' > "$FAKE_TMUX_DIR/no-space-splits"
    rc=0
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the group's pane exists, so the open succeeds: $out" || return 1
    assert_eq "$(printf '%s\n' "cs: no pane for game: tmux split-window failed: no space for new pane" \
        "studio opens in tmux session cs (window @1). Attach: '$CS_TMUX_BIN' attach -t cs")" "$out" \
        "a second refusal names game with tmux's reason" || return 1
    assert_eq "3" "$(grep -cx split-window "$FAKE_TMUX_DIR/log")" "game twice, then art once" || return 1
}

# A group that is live is refused on the caller's terminal before any tmux
# call: a second window would only meet the group's lock in a pane nobody
# watches.
test_panes_refuse_a_live_group_before_any_tmux_call() {
    local out rc=0 pid
    _studio_with game || return 1
    _hold_lock studio
    pid=$(cat "$CS_SESSIONS_ROOT/studio/.cs/session.lock")
    out=$("$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: Session studio is live (PID $pid); cs studio --panes opens only a group that is not live. Close it first." \
        "$rc|$out" "the live group is refused" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no tmux call was made" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "and no claude started" || return 1
}

# Without --panes a group opens as it always has, in the caller's terminal.
# CS_GROUP_PANES=all in the group's own settings file makes --panes the
# default, and --no-panes opens one time without them.
test_the_setting_opens_panes_and_no_panes_keeps_the_plain_open() {
    local out rc=0
    _studio_with game || return 1
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_not_exists "$FAKE_TMUX_DIR/log" "a plain open makes no tmux call" || return 1
    assert_eq "--add-dir=$CS_SESSIONS_ROOT/game" "$(sed -n 1p "$TEST_TMPDIR/argv")" "the group's claude started here" || return 1

    rm -f "$TEST_TMPDIR/argv"
    printf 'CS_GROUP_PANES=all\n' > "$CS_SESSIONS_ROOT/studio/.cs/local/config"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || rc=$?
    assert_eq "0|studio opens in tmux session cs (window @1). Attach: '$CS_TMUX_BIN' attach -t cs" "$rc|$out" \
        "the setting opens the group's window" || return 1
    assert_eq "$(_call has-session -t =cs
        _call new-session -d -s cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
        _call set-option -t cs @cs_managed 1
        _call split-window -d -t @1 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
        _call select-layout -t @1 tiled)" "$(cat "$FAKE_TMUX_DIR/log")" "the window and game's pane" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "no claude started here" || return 1

    # The first open recorded a conversation, so this one asks whether to
    # continue it; n starts a new one.
    rm -f "$FAKE_TMUX_DIR/log" "$FAKE_TMUX_DIR/cs-session"
    out=$("$CS_BIN" studio --no-panes <<< n 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_not_exists "$FAKE_TMUX_DIR/log" "--no-panes makes no tmux call" || return 1
    assert_eq "--add-dir=$CS_SESSIONS_ROOT/game" "$(sed -n 1p "$TEST_TMPDIR/argv")" "--no-panes opens the group here" || return 1
}

# CS_GROUP_PANES=all makes --panes the default of a plain open only. An open
# that carries a flag of an open in this terminal (--resume, --force) opens
# here as always, and so does a launch in a window cs opened itself
# (CS_UNATTENDED), such as cs -spawn's, so no flag and no seed is dropped
# on the way to a pane.
test_the_setting_leaves_an_open_with_its_own_flags_or_in_a_window_cs_opened_here() {
    local out rc
    _studio_with game || return 1
    printf 'CS_GROUP_PANES=all\n' > "$CS_SESSIONS_ROOT/studio/.cs/local/config"
    out=$("$CS_BIN" studio --resume < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "--add-dir=$CS_SESSIONS_ROOT/game" "$(sed -n 1p "$TEST_TMPDIR/argv")" "--resume opens the group here" || return 1
    rm -f "$TEST_TMPDIR/argv"
    out=$("$CS_BIN" studio --force <<< n 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "--add-dir=$CS_SESSIONS_ROOT/game" "$(sed -n 1p "$TEST_TMPDIR/argv")" "--force opens the group here" || return 1
    rm -f "$TEST_TMPDIR/argv"
    out=$(CS_UNATTENDED=1 "$CS_BIN" studio <<< n 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "--add-dir=$CS_SESSIONS_ROOT/game" "$(sed -n 1p "$TEST_TMPDIR/argv")" "a window cs opened opens the group there" || return 1
    rc=0; out=$("$CS_BIN" -launch-dir studio --resume 2>/dev/null) || rc=$?
    assert_eq "0|$CS_SESSIONS_ROOT/studio" "$rc|$out" "-launch-dir names the folder of an open with --resume" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no tmux call was made" || return 1
}

# Inside tmux the window is built the same way and then selected, and the
# hint says to switch the client to the cs session.
test_panes_inside_tmux_select_the_window() {
    local out rc=0
    _studio_with game || return 1
    : > "$FAKE_TMUX_DIR/cs-session"
    out=$(TMUX="/tmp/tmux-test/default,1,0" TMUX_PANE=%9 "$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "0|studio opens in tmux session cs (window @2). Attach: '$CS_TMUX_BIN' switch-client -t cs" "$rc|$out" \
        "the hint switches the client" || return 1
    assert_eq "$(_call has-session -t =cs
        _call show-option -t cs -v @cs_managed
        _call list-windows -t =cs -F '#{window_name}'
        _call new-session -d -s cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
        _call new-window -t =cs -n panes:studio -P -F '#{window_id}' "$(_group_pane_command studio)"
        _call split-window -d -t @2 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
        _call select-layout -t @2 tiled
        _call select-window -t @2)" "$(cat "$FAKE_TMUX_DIR/log")" "the window is selected after its layout" || return 1
}

# The commands cs gives the panes do what they say when run. The group's
# pane opens the group there and builds no second window, even with the
# setting on. A member's pane opens the member; when that open fails, the
# pane shows the status and starts a shell in the member folder, with the
# caller's sessions root and claude, so a cs typed there opens the same member.
test_the_pane_commands_open_the_group_once_and_keep_a_failed_member_open_readable() {
    local out rc=0 before group_command member_command
    _studio_with game || return 1
    printf 'CS_GROUP_PANES=all\n' > "$CS_SESSIONS_ROOT/studio/.cs/local/config"
    out=$("$CS_BIN" studio < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    group_command=$(_logged_command new-session 1)
    member_command=$(_logged_command split-window 1)
    assert_eq "$(_group_pane_command studio)" "$group_command" "the group's pane command, read back from the log" || return 1
    before=$(cat "$FAKE_TMUX_DIR/log")

    out=$(sh -c "$group_command" < /dev/null 2>&1) || { printf '%s\n' "$out"; return 1; }
    assert_eq "$before" "$(cat "$FAKE_TMUX_DIR/log")" "the group's pane builds no window of its own" || return 1
    assert_eq "--add-dir=$CS_SESSIONS_ROOT/game" "$(sed -n 1p "$TEST_TMPDIR/argv")" "the group's claude started in its pane" || return 1

    rm -f "$TEST_TMPDIR/argv"
    rc=0
    cat > "$TEST_TMPDIR/member-shell" <<'STUB'
#!/bin/sh
printf 'shell %s in %s root=%s claude=%s unattended=%s\n' "$*" "$PWD" "${CS_SESSIONS_ROOT:-}" "${CLAUDE_CODE_BIN:-}" "${CS_UNATTENDED:-}"
exit 17
STUB
    chmod +x "$TEST_TMPDIR/member-shell"
    # A pane starts with the tmux server's environment, which holds neither
    # the caller's sessions root nor its claude.
    out=$(cd "$CS_SESSIONS_ROOT/game" && env -u CS_SESSIONS_ROOT -u CLAUDE_CODE_BIN SHELL="$TEST_TMPDIR/member-shell" FAKE_CLAUDE_EXIT=3 \
        sh -c "$member_command" 2>&1 < /dev/null) || rc=$?
    assert_eq "17" "$rc" "the recovery shell controls when the member pane closes" || return 1
    assert_eq "cs exited with status 3. Opening a shell in the member folder.
shell -i in $CS_SESSIONS_ROOT/game root=$CS_SESSIONS_ROOT claude=$CLAUDE_CODE_BIN unattended=" "$(printf '%s\n' "$out" | tail -n 2)" \
        "status, then an interactive shell in game with the caller's root and claude, attended" || return 1
    assert_eq "$(_member_pane_command game)" "$member_command" "game's pane command, read back from the log" || return 1
    assert_eq "game" "$(grep -A1 -x -- --name "$TEST_TMPDIR/argv" | sed -n 2p)" "the member's claude started under its name" || return 1
}

# Exercise the real offer and exec. Only the update command and the
# signature download are stubs, so the launch cannot install anything.
test_group_pane_survives_an_update() {
    local out cache="$HOME/.cache/cs" bin="$TEST_TMPDIR/update"
    _studio_with game || return 1
    mkdir -p "$cache" "$bin"
    printf '%s 2026.99.3\n' "$(date +%s)" > "$cache/update-check"
    : > "$cache/update-notes-2026.99.3"
    : > "$cache/update-notes-full-2026.99.3"
    printf '#!/bin/sh\ncase "$*" in *SHA256SUMS.sig*) exit 0 ;; *) exit 22 ;; esac\n' > "$bin/curl"
    cat > "$bin/cs" << STUB
#!/usr/bin/env bash
if [ "\$1" = -update ]; then
    : > "$bin/updated"
    exit 0
fi
if [ -n "\${CS_UPDATE_PROMPTED:-}" ]; then
    printf '%s\\n' "\$*" > "$bin/relaunch"
fi
source "$CS_BIN"
STUB
    chmod +x "$bin/cs" "$bin/curl"
    out=$(CS_NO_UPDATE_CHECK='' CS_ASSUME_TTY=1 PATH="$bin:$PATH" CS_GROUP_PANES=all CS_PANES_WINDOW=1 \
        "$bin/cs" studio <<< y 2>&1) || { echo "$out"; return 1; }
    assert_file_exists "$bin/updated" "the pane accepted the update" || return 1
    assert_eq "studio" "$(cat "$bin/relaunch")" "the same launch ran again" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "the relaunch built no second window" || return 1
    assert_eq "--add-dir=$CS_SESSIONS_ROOT/game" "$(sed -n 1p "$TEST_TMPDIR/argv")" "the group opened in its pane" || return 1
}

test_panes_refuse_a_missing_session() {
    local rc=0 out
    out=$("$CS_BIN" nosuch --panes < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: No such session: nosuch" "$rc|$out" "a missing session gets the usual refusal" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/nosuch" "the open created no session" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "the open made no tmux call" || return 1
}

# --panes opens a group: a session with no members, a feature, --remote,
# --no-panes and the flags of an open in this terminal are refused by name
# before anything opens.
test_panes_refuse_what_is_no_group() {
    local out rc
    _studio_with game || return 1
    create_test_session solo > /dev/null
    rc=0; out=$("$CS_BIN" solo --panes < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: cs solo --panes: solo has no members; add one with /group add <member> in solo" "$rc|$out" "a session with no members" || return 1
    rc=0; out=$("$CS_BIN" studio --panes --remote < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: --panes cannot be used with --remote: a served session opens no window of panes." "$rc|$out" "--remote" || return 1
    rc=0; out=$("$CS_BIN" studio --panes --no-panes < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: --panes and --no-panes cannot be used together." "$rc|$out" "both flags" || return 1
    rc=0; out=$("$CS_BIN" studio --panes --resume < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: --panes cannot be used with --force, --resume or -finish: the group opens in its own pane of the window, which asks as any open does." \
        "$rc|$out" "--resume, which the group's own pane does not carry" || return 1
    rc=0; out=$("$CS_BIN" studio@art --panes < /dev/null 2>&1) || rc=$?
    assert_eq "1|Error: cs studio@art --panes: studio@art is a feature; a group is a base session" "$rc|$out" "a feature" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no tmux call was made" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "and no claude started" || return 1
}

# The function cs -shell-init prints moves the shell into the folder an open
# in this terminal starts in, which cs -launch-dir prints. A group that opens
# in a tmux window starts nothing here, so no folder is printed for it:
# --panes, or CS_GROUP_PANES=all without --no-panes.
test_launch_dir_names_a_group_only_when_it_opens_here() {
    local out rc
    _studio_with game || return 1
    rc=0; out=$("$CS_BIN" -launch-dir studio --no-panes 2>/dev/null) || rc=$?
    assert_eq "0|$CS_SESSIONS_ROOT/studio" "$rc|$out" "--no-panes opens the group here" || return 1
    rc=0; out=$("$CS_BIN" -launch-dir studio --panes 2>/dev/null) || rc=$?
    assert_eq "0|" "$rc|$out" "--panes opens it in a window" || return 1
    printf 'CS_GROUP_PANES=all\n' > "$CS_SESSIONS_ROOT/studio/.cs/local/config"
    rc=0; out=$("$CS_BIN" -launch-dir studio 2>/dev/null) || rc=$?
    assert_eq "0|" "$rc|$out" "the setting opens it in a window" || return 1
    rc=0; out=$("$CS_BIN" -launch-dir studio --no-panes 2>/dev/null) || rc=$?
    assert_eq "0|$CS_SESSIONS_ROOT/studio" "$rc|$out" "--no-panes over the setting opens it here" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "-launch-dir makes no tmux call" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "and starts no claude" || return 1
}

# /group open <member> runs cs -group open <member> in the group's claude. It
# finds the group's pane by the @cs_session option a cs launch sets on its
# pane, an exact match, splits one pane there for the member with the
# command a member's pane of cs <group> --panes runs, started in the
# member's folder, and tiles that window.
test_group_open_splits_one_pane_beside_the_groups_pane() {
    local out rc=0
    _studio_with game art || return 1
    printf '%s\n' '%1 other' '%2 studios' '%4 studio' '%7 ' > "$FAKE_TMUX_DIR/panes"
    out=$(_in_group studio open game 2>&1) || rc=$?
    assert_eq "0|game opens in a pane beside studio" "$rc|$out" "the member's pane is split" || return 1
    assert_eq "$(_call list-panes -a -F '#{pane_id} #{@cs_session}'
        _call split-window -d -t %4 -c "$CS_SESSIONS_ROOT/game" "$(_member_pane_command game)"
        _call select-layout -t %4 tiled)" "$(cat "$FAKE_TMUX_DIR/log")" \
        "one split off the group's own pane, then its window tiled" || return 1
    assert_not_exists "$TEST_TMPDIR/argv" "no claude started in the caller" || return 1

    rm -f "$FAKE_TMUX_DIR/log"
    printf '%s\n' "$(( $(cat "$FAKE_TMUX_DIR/splits") + 1 ))" > "$FAKE_TMUX_DIR/no-space-splits"
    rc=0
    out=$(_in_group studio open art 2>&1) || rc=$?
    assert_eq "0|art opens in a pane beside studio" "$rc|$out" "a crowded split is tried again" || return 1
    assert_eq "$(_call list-panes -a -F '#{pane_id} #{@cs_session}'
        _call split-window -d -t %4 -c "$CS_SESSIONS_ROOT/art" "$(_member_pane_command art)"
        _call select-layout -t %4 tiled
        _call split-window -d -t %4 -c "$CS_SESSIONS_ROOT/art" "$(_member_pane_command art)"
        _call select-layout -t %4 tiled)" "$(cat "$FAKE_TMUX_DIR/log")" \
        "the window of the group's pane is tiled before the second split" || return 1
}

# cs -group open refuses, saying why, a name that is not on the roster, a
# member already open, and a group with no pane in tmux, and splits nothing.
test_group_open_refuses_a_stranger_an_open_member_and_a_group_without_a_pane() {
    local out rc
    _studio_with game || return 1
    create_test_session art > /dev/null
    printf '%s\n' '%4 studio' > "$FAKE_TMUX_DIR/panes"
    rc=0; out=$(_in_group studio open 2>&1) || rc=$?
    assert_eq "1|Error: Usage: cs -group open <member>" "$rc|$out" "no member named" || return 1
    rc=0; out=$(_in_group studio open art 2>&1) || rc=$?
    assert_eq "1|Error: cs -group open: art is not a member of studio" "$rc|$out" "not on the roster" || return 1
    printf '%s\n' "claude --name game" > "$TEST_TMPDIR/ps-lines"
    rc=0; out=$(_in_group studio open game 2>&1) || rc=$?
    assert_eq "1|Error: game is already open; no pane for it" "$rc|$out" "the member is open" || return 1
    : > "$TEST_TMPDIR/ps-lines"
    printf '%s\n' '%1 other' '%2 studios' > "$FAKE_TMUX_DIR/panes"
    rc=0; out=$(_in_group studio open game 2>&1) || rc=$?
    assert_eq "1|Error: cs -group open: studio has no pane in tmux; open the group with cs studio --panes" "$rc|$out" \
        "no pane carries the group's name" || return 1
    assert_eq "$(_call list-panes -a -F '#{pane_id} #{@cs_session}')" "$(cat "$FAKE_TMUX_DIR/log")" \
        "only the last refusal asked tmux, and nothing was split" || return 1
}

# Real tmux on a private server, so the developer's own server is never
# touched. TMPDIR is the test's own directory, which teardown removes: tmux
# keeps it for the panes, and the window titles take lock files under it.
PT_NAME=""
PT_SOCK=""
# A private directory keeps the socket name short enough for macOS.
# Record the path before startup so teardown needs no live server query.
_pt_prepare() {
    PT_NAME="p$$"
    PT_SOCK="$TEST_TMPDIR/tmux-$(id -u)/$PT_NAME"
}
_pt() { TMUX_TMPDIR="$TEST_TMPDIR" tmux -L "$PT_NAME" -f /dev/null "$@"; }
# Stops the private server and removes its socket, which tmux leaves in its
# socket folder when the server is killed.
_pt_stop() {
    _pt kill-server 2>/dev/null || true
    [ -z "$PT_SOCK" ] || rm -f "$PT_SOCK"
    PT_NAME="" PT_SOCK=""
}
# A suite stopped by a signal runs no teardown, and the tmux server is a
# daemon that outlives it: on HUP, INT or TERM the suite stops its own server
# and then dies of that signal.
_pt_stop_on_signal() {  # signal
    if [ -n "${PT_NAME:-}" ]; then
        _pt_stop
    fi
    trap - "$1"
    kill -s "$1" "$$"
}
trap '_pt_stop_on_signal HUP' HUP
trap '_pt_stop_on_signal INT' INT
trap '_pt_stop_on_signal TERM' TERM

test_private_socket_cleanup_before_any_lookup() {
    require_tool tmux || return $?
    _pt_prepare
    local sock="$PT_SOCK"
    _pt new-session -d -s cs 'sleep 60' || return 1
    [ -S "$sock" ] || { echo "  FAIL: private socket absent at $sock"; return 1; }
    _pt_stop
    assert_not_exists "$sock" "cleanup removes the socket without a lookup" || return 1
}

# Every claude the window started has made its mark.
_pt_all_started() {
    local name
    for name in studio game art music film sound; do
        [ -e "$TEST_TMPDIR/started-$name" ] || return 1
    done
}

# In real tmux, cs studio --panes makes one window holding the group's pane
# and one per member, six in all: the group's own pane opens the group in
# place and builds no second window. Each claude stays up until the test has
# counted, then the server is stopped.
test_panes_in_real_tmux_make_one_window_with_a_pane_per_member() {
    require_tool tmux || return $?
    local out rc=0 real
    real=$(command -v tmux)
    _studio_with game art music film sound || return 1
    _pt_prepare
    printf '#!/bin/sh\nexec %s -L %s -f /dev/null "$@"\n' "'$real'" "'$PT_NAME'" > "$TEST_TMPDIR/private-tmux"
    chmod +x "$TEST_TMPDIR/private-tmux"
    cat > "$TEST_TMPDIR/claude-waits" << STUB
#!/bin/bash
[ "\$*" != --version ] || { echo '2.1.337 (Claude Code)'; exit 0; }
name="" prev=""
for a in "\$@"; do [ "\$prev" != --name ] || name="\$a"; prev="\$a"; done
: > "$TEST_TMPDIR/started-\$name"
n=0
while [ ! -e "$TEST_TMPDIR/release" ] && [ "\$n" -lt 600 ]; do sleep 0.1; n=\$((n + 1)); done
STUB
    chmod +x "$TEST_TMPDIR/claude-waits"
    out=$(TMPDIR="$TEST_TMPDIR" TMUX_TMPDIR="$TEST_TMPDIR" CS_TMUX_BIN="$TEST_TMPDIR/private-tmux" CLAUDE_CODE_BIN="$TEST_TMPDIR/claude-waits" \
        "$CS_BIN" studio --panes < /dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" "the window is built: $out" || return 1
    assert_eq "$PT_SOCK" "$(_pt display-message -p '#{socket_path}')" "the socket path matches the teardown path" || return 1
    assert_eq "6" "$(_pt list-panes -s -t cs -F '#{pane_id}' | wc -l | tr -d ' ')" "one pane per member plus the group: $out" || return 1
    wait_until _pt_all_started || {
        local f started=""
        for f in "$TEST_TMPDIR"/started-*; do [ ! -e "$f" ] || started="$started ${f##*/}"; done
        echo "  FAIL: not every claude started; marks:${started:- none}"
        _pt list-panes -s -t cs -F '#{pane_id} #{pane_dead} #{pane_current_command}' 2>&1 | sed 's/^/    /'
        return 1
    }
    assert_eq "1" "$(_pt list-windows -t cs -F '#{window_id}' | wc -l | tr -d ' ')" "one window in the cs session" || return 1
    assert_eq "6" "$(_pt list-panes -s -t cs -F '#{pane_id}' | wc -l | tr -d ' ')" "the group's pane and one per member" || return 1
    : > "$TEST_TMPDIR/release"
    local sock="$PT_SOCK"
    _pt_stop
    assert_not_exists "$sock" "the private server's socket is gone" || return 1
}

run_test test_panes_open_one_window_with_a_pane_per_member_not_open
run_test test_panes_pass_over_a_subfolder_member_open_in_the_groups_checkout
run_test test_the_setting_passes_over_a_subfolder_member_open_in_the_groups_checkout
run_test test_panes_refuse_a_session_no_member_running_in_the_groups_checkout
run_test test_a_failing_split_names_its_member_and_the_others_get_theirs
run_test test_a_crowded_split_is_tried_again_after_tiling
run_test test_panes_refuse_a_live_group_before_any_tmux_call
run_test test_the_setting_opens_panes_and_no_panes_keeps_the_plain_open
run_test test_the_setting_leaves_an_open_with_its_own_flags_or_in_a_window_cs_opened_here
run_test test_panes_inside_tmux_select_the_window
run_test test_the_pane_commands_open_the_group_once_and_keep_a_failed_member_open_readable
run_test test_group_pane_survives_an_update
run_test test_panes_refuse_a_missing_session
run_test test_panes_refuse_what_is_no_group
run_test test_launch_dir_names_a_group_only_when_it_opens_here
run_test test_group_open_splits_one_pane_beside_the_groups_pane
run_test test_group_open_refuses_a_stranger_an_open_member_and_a_group_without_a_pane
run_test test_private_socket_cleanup_before_any_lookup
run_test test_panes_in_real_tmux_make_one_window_with_a_pane_per_member

report_results
