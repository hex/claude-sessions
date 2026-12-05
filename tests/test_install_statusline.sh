#!/usr/bin/env bash
# ABOUTME: Tests for the installer's status line question and the cs-statusline deploy and registration.
# ABOUTME: Isolates HOME to a tmpdir per install; kept apart from test_install.sh so neither outgrows run_all's suite time limit.

# Each test runs a whole install, so run_all.sh weighs this suite as
# test_install.sh does when it splits shards and orders its queue.
# run_all-weight: 2

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"

INSTALL_SH="$SCRIPT_DIR/../install.sh"
# The installer's rotate/wrap keys question, as an expect -re pattern.
_ROTATE_WRAP_ASK_RE='Ctrl\+X R.*\[y/n\]'
# The installer's offer to add the cs -shell-init line, as an expect -re pattern.
_SHELL_INIT_ASK_RE='Add them to .*\[y/n\]'
# The installer's offer to install ripgrep, which asks only on a host with no
# rg on PATH, as an expect -re pattern.
_RIPGREP_ASK_RE='Install ripgrep\? \[y/n\]'

# Override teardown: also reset HOME if a test set it.
teardown() {
    if [[ -n "$TEST_TMPDIR" ]] && [[ -d "$TEST_TMPDIR" ]]; then
        rm -rf "$TEST_TMPDIR"
    fi
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR XDG_CONFIG_HOME
}

# The settings.json backups beside the file, one name per line.
_settings_backups() {  # settings file
    local f
    for f in "$1".cs-bak*; do
        [ -e "$f" ] && basename "$f"
    done
    return 0
}

# The declined marker is a preference memo, and a memo that cannot be written
# must never take the install down with it. install.sh runs under errexit and
# the marker write ends its && list, so a failing touch aborts before
# settings.json is written: hooks land on disk unregistered, the version stamp
# is missing, and the run ends with no completion message. An unwritable
# ~/.config/cs is enough to trigger it — an earlier root-run install leaves
# exactly that.
test_install_survives_an_unwritable_declined_marker_dir() {
    require_tool expect || return $?
    local fake_home="$TEST_TMPDIR/home-nowrite"
    mkdir -p "$fake_home/.claude" "$fake_home/.config/cs"
    printf '{"statusLine":{"command":"/opt/other/bar"}}\n' > "$fake_home/.claude/settings.json"
    chmod 500 "$fake_home/.config/cs"
    # The decline only happens on a tty, and the pty helper cannot answer a
    # prompt (see test_lib.sh) — so drive it with expect. Answering N is what
    # reaches the marker write; a non-interactive run never does, which is why
    # asserting this without a tty would pass while testing nothing.
    local exp="$TEST_TMPDIR/decline.exp"
    cat > "$exp" <<EXPECT
set timeout 120
spawn env HOME=$fake_home bash $INSTALL_SH
expect {
    -re {status line.*\[y/N\]} { send "n"; exp_continue }
    -re {status line.*\[Y/n\]} { send "n"; exp_continue }
    -re {$_ROTATE_WRAP_ASK_RE} { send "n"; exp_continue }
    -re {$_SHELL_INIT_ASK_RE} { send "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { send "n"; exp_continue }
    eof
}
catch wait result
exit [lindex \$result 3]
EXPECT
    local rc=0
    expect -f "$exp" >/dev/null 2>&1 || rc=$?
    chmod 700 "$fake_home/.config/cs"
    assert_eq "0" "$rc" "declining must not abort the install when the memo cannot be written" || return 1
    # The properties that matter: the user's own bar survived, and the install
    # actually finished rather than dying before it wrote settings.json.
    local sl
    sl=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json" 2>/dev/null)
    assert_eq "/opt/other/bar" "$sl" "a foreign status line must be kept" || return 1
    jq -e '.hooks.SessionStart' "$fake_home/.claude/settings.json" >/dev/null 2>&1 \
        || { echo "  FAIL: hooks were not registered; the install aborted before finishing"; return 1; }
}

# Declining is permanent, and that has to read as its own statement rather than
# a clause at the end of a sentence about what did not happen. The [y/N] branch
# is where it matters most: the DEFAULT answer opts the user out for good, so
# someone pressing enter to skip one release is making a decision they did not
# know they were making.
test_declining_says_permanence_on_its_own_line() {
    require_tool expect || return $?
    local fake_home="$TEST_TMPDIR/home-declinemsg"
    mkdir -p "$fake_home/.claude"
    printf '{"statusLine":{"command":"/opt/other/bar"}}\n' > "$fake_home/.claude/settings.json"
    local exp="$TEST_TMPDIR/declinemsg.exp" out="$TEST_TMPDIR/declinemsg.out"
    cat > "$exp" <<EXPECT
set timeout 120
log_file -noappend $out
spawn env HOME=$fake_home bash $INSTALL_SH
expect {
    -re {status line.*\[y/N\]} { send "n"; exp_continue }
    -re {$_ROTATE_WRAP_ASK_RE} { send "n"; exp_continue }
    -re {$_SHELL_INIT_ASK_RE} { send "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { send "n"; exp_continue }
    eof
}
EXPECT
    expect -f "$exp" >/dev/null 2>&1 || true
    # The permanence must be a line of its own, not a trailing clause.
    grep -q "won't be asked again" "$out" \
        || { echo "  FAIL: the decline must state plainly that it is remembered"; return 1; }
    local line
    line=$(grep "won't be asked again" "$out" | head -1)
    case "$line" in
        *"Keeping current status line"*)
            echo "  FAIL: permanence must not ride on the same line as the outcome"; return 1 ;;
    esac
    # And the way back stays with it.
    grep -q "cs -statusline enable" "$out" \
        || { echo "  FAIL: the decline must name the command that undoes it"; return 1; }
}

# Asking someone to install a status bar they have never seen is a weak prompt.
# The installer renders a sample first, built from a fixed payload so the
# preview is the same everywhere and never reads the machine it runs on: the
# real segments pull git state, mail counts and rate limits from whatever
# session is live, which would put a stranger's branch name and unread count
# into an installer preview.
test_install_previews_the_status_line_before_asking() {
    require_tool expect || return $?
    local fake_home="$TEST_TMPDIR/home-preview"
    mkdir -p "$fake_home/.claude"
    local exp="$TEST_TMPDIR/preview.exp" out="$TEST_TMPDIR/preview.out"
    cat > "$exp" <<EXPECT
set timeout 120
log_file -noappend $out
spawn env HOME=$fake_home bash $INSTALL_SH
expect {
    -re {status line.*\[Y/n\]} { send "n"; exp_continue }
    -re {Complete|complete} { exp_continue }
    -re {$_ROTATE_WRAP_ASK_RE} { send "n"; exp_continue }
    -re {$_SHELL_INIT_ASK_RE} { send "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { send "n"; exp_continue }
    eof
}
EXPECT
    expect -f "$exp" >/dev/null 2>&1 || true
    # Read the transcript as the screen shows it: the band layout colours
    # every cell on its own, so a word's letters sit between colour escapes.
    local esc; esc=$(printf '\033')
    sed "s/${esc}\[[0-9;:]*m//g" "$out" > "$out.plain"
    out="$out.plain"
    # A sample renders, and it renders BEFORE the question. The sample is the
    # line with the context capsule's reading, a number and its %, not any
    # line naming ctx: the spawn line carries the checkout's path, which may
    # hold the word. The rate-limit capsule is its weekly reading on that same
    # line, never a bare wk anywhere in the transcript.
    local sample_line prompt_line
    sample_line=$(grep -n 'ctx [0-9][0-9]*%' "$out" | head -1 | cut -d: -f1)
    prompt_line=$(grep -n 'as the Claude Code status line' "$out" | head -1 | cut -d: -f1)
    [ -n "$sample_line" ] || { echo "  FAIL: no status line sample rendered"; return 1; }
    [ -n "$prompt_line" ] || { echo "  FAIL: no prompt"; return 1; }
    sed -n "${sample_line}p" "$out" | grep -q 'wk [0-9][0-9]*%' \
        || { echo "  FAIL: no rate-limit capsule in the sample"; return 1; }
    [ "$sample_line" -lt "$prompt_line" ] \
        || { echo "  FAIL: the sample must render before the question"; return 1; }
    # Labelled: position alone leaves a cold reader with a coloured strip and
    # no statement of what it is, sitting among the installer's own output.
    local label_line
    label_line=$(grep -n 'what it looks like' "$out" | head -1 | cut -d: -f1)
    # The preview must be drawn for the terminal it appears in. The statusline
    # falls back to its DARK palette whenever it can measure nothing, and a
    # subprocess of the installer measures nothing — so a light terminal got a
    # dark bar, which is the one thing a "this is what it looks like" sample
    # must not get wrong. install.sh owns the tty and has just installed the
    # binary that can answer, so it asks.
    grep -q 'CS_TERM_THEME' "$SCRIPT_DIR/../install.sh" \
        || { echo "  FAIL: the preview must render in the terminal's own theme"; return 1; }
    # And it must not PROBE for it: an OSC query writes to /dev/tty, which no
    # capture intercepts, so the escape and its reply paint over the installer.
    # The invocation, not the word: the code comments explain why the probe is
    # avoided, and matching prose would fail on its own rationale.
    if grep -qE '(cs|\$INSTALL_DIR/cs)" *-detect-theme|cs -detect-theme\)' "$SCRIPT_DIR/../install.sh"; then
        echo "  FAIL: the preview must not run the OSC probe; it leaks onto the screen"
        return 1
    fi
    if grep -q ']11;?' "$out" 2>/dev/null; then
        echo "  FAIL: a raw OSC escape reached the installer output"; return 1
    fi
    [ -n "$label_line" ] \
        || { echo "  FAIL: the sample must say what it is"; return 1; }
    [ "$label_line" -lt "$sample_line" ] \
        || { echo "  FAIL: the label must precede the sample it names"; return 1; }
    # And it lines up with the block above it. Every installed-line carries
    # three leading spaces; a flush-left label reads as output that escaped the
    # formatting rather than as part of the run. The bar itself cannot be
    # indented (its opening reset eats leading spaces), so the label is what
    # carries the alignment.
    local label_text
    label_text=$(sed -n "${label_line}p" "$out" | sed 's/\x1b\[[0-9;]*m//g')
    case "$label_text" in
        "   "*) ;;
        *) echo "  FAIL: the label must align with the installer's other lines"; return 1 ;;
    esac
    # Fixed payload: the sample line itself must carry the placeholder session,
    # not whatever is live. Checked on the RENDERED LINE rather than the whole
    # transcript — the installer legitimately prints its own paths, and a
    # transcript-wide grep matches those instead of a leak.
    local sample
    sample=$(sed -n "${sample_line}p" "$out")
    case "$sample" in
        *my-session*) ;;
        *) echo "  FAIL: the sample must use the fixed placeholder session"; return 1 ;;
    esac
    # The live-only segments must not appear: they read git, mail and limits
    # from the running machine.
    case "$sample" in
        *"⎇ "*) echo "  FAIL: the preview rendered the live git branch"; return 1 ;;
    esac
}

# Enter declines exactly as n does. The whole point of the change is that
# cs -update stops asking, so a default that left the question open would
# re-prompt the very people the feature was written for. The decline states
# plainly that it is remembered, and cs -statusline enable reverses it.
test_enter_declines_the_same_as_an_explicit_n() {
    require_tool expect || return $?
    local ans
    for ans in "" "n"; do
        local fake_home="$TEST_TMPDIR/home-ans${ans:-enter}"
        mkdir -p "$fake_home/.claude"
        printf '{"statusLine":{"command":"/opt/other/bar"}}\n' > "$fake_home/.claude/settings.json"
        local exp="$TEST_TMPDIR/ans${ans:-enter}.exp" key='\r'
        # One key: Enter alone, or n with no Enter after it.
        [ -z "$ans" ] || key="$ans"
        cat > "$exp" <<EXPECT
set timeout 120
spawn env HOME=$fake_home bash $INSTALL_SH
expect {
    -re {status line.*\[y/N\]} { send "$key"; exp_continue }
    -re {$_ROTATE_WRAP_ASK_RE} { send "n"; exp_continue }
    -re {$_SHELL_INIT_ASK_RE} { send "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { send "n"; exp_continue }
    -re {Complete|complete} { exp_continue }
    eof
}
EXPECT
        expect -f "$exp" >/dev/null 2>&1 || true
        [ -f "$fake_home/.config/cs/statusline-declined" ] \
            || { echo "  FAIL: answer '${ans:-enter}' must be remembered"; return 1; }
        local sl
        sl=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json" 2>/dev/null)
        assert_eq "/opt/other/bar" "$sl" "answer '${ans:-enter}' must keep the current bar" || return 1
    done
}

test_install_asks_caps_for_a_chaining_statusline() {
    require_tool expect || return $?
    local state home exp caps rc output staged="$TEST_TMPDIR/path-caps"
    # With no rg on PATH the ripgrep offer comes last, so the arm that answers
    # it is seen to fire; nothing else here sends a key that could answer it.
    _stage_ripgrep_offer_path "$staged" || return 1
    for state in unrelated chains; do
        home="$TEST_TMPDIR/home-$state"
        exp="$TEST_TMPDIR/$state.exp"
        mkdir -p "$home/.claude"
        case "$state" in
            unrelated) printf '%s\n' '#!/bin/sh' 'printf bar' > "$home/bridge.sh" ;;
            chains) printf '%s\n' '#!/bin/sh' 'exec cs-statusline' > "$home/bridge.sh" ;;
        esac
        printf '%s\n' '{"statusLine":{"command":"~/bridge.sh --example"}}' \
            > "$home/.claude/settings.json"
        cat > "$exp" <<EXPECT
set timeout 120
log_file -noappend $TEST_TMPDIR/$state.out
spawn env -u CLAUDE_CONFIG_DIR HOME=$home XDG_CONFIG_HOME=$home/config bash $INSTALL_SH
expect {
    -re {status line.*\[y/N\]} { send "n"; exp_continue }
    -re {rounded shapes.*\[y/n\]} { send "y"; exp_continue }
    -re {$_ROTATE_WRAP_ASK_RE} { send "n"; exp_continue }
    -re {$_SHELL_INIT_ASK_RE} { send "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { send "n"; exp_continue }
    timeout { exit 124 }
    eof
}
catch wait result
exit [lindex \$result 3]
EXPECT
        rc=0
        PATH="$staged/pm:$staged/bin" expect -f "$exp" > /dev/null 2>&1 || rc=$?
        assert_eq 0 "$rc" "$state bridge install completes (124: a question went unanswered)" || return 1
        assert_file_exists "$home/config/cs/ripgrep-declined" "$state: the ripgrep offer showed and took the no" || return 1
        output=$(sed $'s/\033\\[[0-9;]*m//g' "$TEST_TMPDIR/$state.out" | tr -d '\r')
        # shellcheck disable=SC2088  # the literal path is the value under test
        assert_eq '~/bridge.sh --example' \
            "$(jq -r '.statusLine.command' "$home/.claude/settings.json")" \
            "$state bridge registration stays unchanged" || return 1
        caps="$home/config/cs/statusline-caps"
        if [ "$state" = chains ]; then
            assert_eq "" "$(printf '%s\n' "$output" | grep -F 'Replace current status line' || true)" \
                "a chaining bridge must not be offered replacement" || return 1
            assert_eq '   · Keeping current status line: ~/bridge.sh --example runs cs-statusline.' \
                "$(printf '%s\n' "$output" | grep -F 'Keeping current status line')" \
                "the installer explains why it keeps the bridge" || return 1
            assert_output_not_contains "$output" "To switch to cs-statusline" \
                "a chaining bridge needs no switch hint" || return 1
            assert_not_exists "$home/config/cs/statusline-declined" \
                "keeping a chaining bridge must not record a decline" || return 1
            assert_eq "" "$(printf '%s\n' "$output" | grep -F "     You won't be asked again." || true)" \
                "keeping a chaining bridge needs no permanence hint" || return 1
            assert_eq '   Do the ends of that capsule render as rounded shapes (not boxes)? [y/n] y' \
                "$(printf '%s\n' "$output" | grep -F 'Do the ends of that capsule')" \
                "the retained bridge still gets the caps question" || return 1
            local answer=""
            [ ! -f "$caps" ] || answer=$(cat "$caps")
            assert_eq on "$answer" "a retained chaining bridge receives the caps answer" || return 1
            local pass
            for pass in repeat marked; do
                if [ "$pass" = marked ]; then
                    touch "$home/config/cs/statusline-declined"
                fi
                rc=0
                env -u CLAUDE_CONFIG_DIR HOME="$home" XDG_CONFIG_HOME="$home/config" \
                    bash "$INSTALL_SH" < /dev/null > "$TEST_TMPDIR/$pass.out" 2>&1 || rc=$?
                assert_eq 0 "$rc" "$pass chaining bridge install completes" || return 1
                output=$(sed $'s/\033\\[[0-9;]*m//g' "$TEST_TMPDIR/$pass.out" | tr -d '\r')
                assert_eq '   · Keeping current status line: ~/bridge.sh --example runs cs-statusline.' \
                    "$(printf '%s\n' "$output" | grep -F 'Keeping current status line' || true)" \
                    "$pass install explains why it keeps the bridge" || return 1
                assert_eq "" "$(printf '%s\n' "$output" | grep -F 'Status line not registered (declined earlier)' || true)" \
                    "$pass install must not call a chaining bridge declined" || return 1
                assert_eq "" "$(printf '%s\n' "$output" | grep -F "     You won't be asked again." || true)" \
                    "$pass install needs no permanence hint" || return 1
                if [ "$pass" = repeat ]; then
                    assert_not_exists "$home/config/cs/statusline-declined" \
                        "a non-interactive chaining install must not record a decline" || return 1
                fi
            done
        else
            assert_eq '   Replace current status line (~/bridge.sh --example) with cs-statusline? [y/N] n' \
                "$(printf '%s\n' "$output" | grep 'Replace current status line')" \
                "an unrelated bridge still gets the replacement question" || return 1
            [ ! -e "$caps" ] || { echo "  FAIL: an unrelated bridge must not get a caps answer"; return 1; }
        fi
    done
}

# `cs -statusline caps on|off` records this machine's answer to the rounded-
# caps question, the file bin/cs-statusline reads before drawing a cap.
test_statusline_caps_on_off_writes_the_answer_file() {
    local fake_home="$TEST_TMPDIR/home-caps"
    mkdir -p "$fake_home/.claude"
    HOME="$fake_home" bash "$SCRIPT_DIR/../bin/cs" -statusline caps on >/dev/null 2>&1 || return 1
    assert_file_contains "$fake_home/.config/cs/statusline-caps" "^on$" "caps on writes on" || return 1
    HOME="$fake_home" bash "$SCRIPT_DIR/../bin/cs" -statusline caps off >/dev/null 2>&1 || return 1
    assert_file_contains "$fake_home/.config/cs/statusline-caps" "^off$" "caps off writes off" || return 1
}

# Same guard on the disable path, which shares the construct.
test_statusline_disable_survives_an_unwritable_marker_dir() {
    local fake_home="$TEST_TMPDIR/home-disable-nowrite"
    mkdir -p "$fake_home/.claude" "$fake_home/.config/cs"
    printf '{"statusLine":{"command":"%s/.local/bin/cs-statusline"}}\n' "$fake_home" \
        > "$fake_home/.claude/settings.json"
    chmod 500 "$fake_home/.config/cs"
    local rc=0
    HOME="$fake_home" bash "$SCRIPT_DIR/../bin/cs" -statusline disable >/dev/null 2>&1 || rc=$?
    chmod 700 "$fake_home/.config/cs"
    assert_eq "0" "$rc" "disable must not exit non-zero when the memo cannot be written" || return 1
}

# The suite must not read or write the developer's own XDG config dir. Three of
# the marker tests resolved ~/.config/cs from a live XDG_CONFIG_HOME, so with it
# set they failed AND the uninstall test deleted a real marker file.
test_marker_tests_do_not_touch_a_live_xdg_config_home() {
    local guard="$TEST_TMPDIR/xdg-guard"
    mkdir -p "$guard/cs"
    : > "$guard/cs/statusline-declined"
    local fake_home="$TEST_TMPDIR/home-xdg"
    mkdir -p "$fake_home/.claude"
    XDG_CONFIG_HOME="$guard" HOME="$fake_home" bash "$INSTALL_SH" >/dev/null 2>&1 || true
    [ -f "$guard/cs/statusline-declined" ] \
        || { echo "  FAIL: a run deleted a marker outside its own fixture"; return 1; }
}

# ============================================================================
# Cycle: cs-statusline deployment + statusLine registration
# ============================================================================

test_install_deploys_statusline_binary() {
    local fake_home="$TEST_TMPDIR/home-sl"
    mkdir -p "$fake_home"
    HOME="$fake_home" bash "$INSTALL_SH" > /dev/null 2>&1 || {
        echo "  FAIL: install.sh exited non-zero"
        return 1
    }
    if [ ! -x "$fake_home/.local/bin/cs-statusline" ]; then
        echo "  FAIL: cs-statusline not deployed executable to ~/.local/bin"
        return 1
    fi
}

test_install_deploys_subagent_statusline_binary() {
    local fake_home="$TEST_TMPDIR/home-ssl"
    mkdir -p "$fake_home"
    HOME="$fake_home" bash "$INSTALL_SH" > /dev/null 2>&1 || {
        echo "  FAIL: install.sh exited non-zero"
        return 1
    }
    if [ ! -x "$fake_home/.local/bin/cs-subagent-statusline" ]; then
        echo "  FAIL: cs-subagent-statusline not deployed executable to ~/.local/bin"
        return 1
    fi
}

test_install_skips_statusline_noninteractive() {
    local fake_home="$TEST_TMPDIR/home-sl-reg"
    mkdir -p "$fake_home"
    local out
    out=$(HOME="$fake_home" bash "$INSTALL_SH" 2>&1 < /dev/null) || {
        echo "  FAIL: install.sh exited non-zero"
        return 1
    }
    local cmd
    cmd=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json")
    if [ -n "$cmd" ]; then
        echo "  FAIL: statusLine was registered without consent (got '$cmd')"
        return 1
    fi
    assert_output_contains "$out" "cs -statusline enable" \
        "non-interactive install should say how to enable the status line" || return 1
}

test_statusline_enable_registers() {
    local fake_home="$TEST_TMPDIR/home-sl-enable"
    mkdir -p "$fake_home/.claude" "$fake_home/.local/bin"
    echo '#!/bin/sh' > "$fake_home/.local/bin/cs-statusline"
    chmod +x "$fake_home/.local/bin/cs-statusline"
    echo '{"statusLine":{"type":"command","command":"/old/path/cs-statusline","refreshInterval":1}}' \
        > "$fake_home/.claude/settings.json"
    HOME="$fake_home" "$CS_BIN" -statusline enable > /dev/null 2>&1 || {
        echo "  FAIL: cs -statusline enable exited non-zero"
        return 1
    }
    local cmd
    cmd=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json")
    case "$cmd" in
        */cs-statusline) ;;
        *)
            echo "  FAIL: enable did not register cs-statusline (got '$cmd')"
            return 1
            ;;
    esac
    # A 60 s refresh timer keeps an idle conversation's heartbeat fresh. Each
    # tick on Claude Code 2.1.286 lists every process with `ps -A`, and at one a
    # second across a dozen sessions that hit the process limit.
    local interval
    interval=$(jq -r '.statusLine.refreshInterval // ""' "$fake_home/.claude/settings.json")
    if [ "$interval" != "60" ]; then
        echo "  FAIL: enable should register refreshInterval 60 (got '$interval')"
        return 1
    fi
}

test_statusline_disable_strips_only_ours() {
    local fake_home="$TEST_TMPDIR/home-sl-disable"
    mkdir -p "$fake_home/.claude"
    printf '{"statusLine":{"type":"command","command":"%s"}}\n' "$fake_home/.local/bin/cs-statusline" > "$fake_home/.claude/settings.json"
    HOME="$fake_home" "$CS_BIN" -statusline disable > /dev/null 2>&1 || {
        echo "  FAIL: cs -statusline disable exited non-zero"
        return 1
    }
    if jq -e '.statusLine' "$fake_home/.claude/settings.json" > /dev/null 2>&1; then
        echo "  FAIL: disable left the cs-statusline registration behind"
        return 1
    fi
    # A foreign status line must survive disable untouched.
    echo '{"statusLine":{"type":"command","command":"node /x/omc-hud.mjs"}}' > "$fake_home/.claude/settings.json"
    HOME="$fake_home" "$CS_BIN" -statusline disable > /dev/null 2>&1 || true
    local cmd
    cmd=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json")
    if [ "$cmd" != "node /x/omc-hud.mjs" ]; then
        echo "  FAIL: disable touched a foreign status line (now '$cmd')"
        return 1
    fi
}

# A settings.json jq cannot parse says nothing about whose status line it
# holds: disable stops, says the file is unparseable with jq's reason, and
# leaves the file byte for byte and the declined marker unwritten.
test_statusline_disable_refuses_invalid_settings_json() {
    local fake_home="$TEST_TMPDIR/home-sl-badjson" f rc=0 out
    f="$fake_home/.claude/settings.json"
    mkdir -p "$fake_home/.claude"
    printf '{"statusLine":\n' > "$f"
    cp "$f" "$TEST_TMPDIR/sl-badjson.orig"
    out=$(HOME="$fake_home" XDG_CONFIG_HOME="$fake_home/.config" "$CS_BIN" -statusline disable 2>&1) || rc=$?
    assert_eq "1" "$rc" "disable must stop on an unparseable settings.json" || { echo "$out"; return 1; }
    assert_output_contains "$out" "$(_bre_literal "$f") is not valid JSON; left it unchanged and wrote no $(_bre_literal "$f")\.cs-bak\.<stamp> backup: parse error" \
        "the error names the file and jq's reason" || return 1
    cmp -s "$TEST_TMPDIR/sl-badjson.orig" "$f" \
        || { echo "  FAIL: settings.json changed although it was refused"; return 1; }
    assert_eq "" "$(_settings_backups "$f")" "a refused file gets no backup" || return 1
    assert_file_not_exists "$fake_home/.config/cs/statusline-declined" "no decline is recorded" || return 1
}

test_install_preserves_foreign_statusline() {
    local fake_home="$TEST_TMPDIR/home-sl-foreign"
    mkdir -p "$fake_home/.claude"
    cat > "$fake_home/.claude/settings.json" << 'EOF'
{"statusLine":{"type":"command","command":"node /Users/x/.claude/hud/omc-hud.mjs"}}
EOF
    local out
    out=$(HOME="$fake_home" bash "$INSTALL_SH" 2>&1 < /dev/null) || {
        echo "  FAIL: install.sh exited non-zero"
        return 1
    }
    local cmd
    cmd=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json")
    if [ "$cmd" != "node /Users/x/.claude/hud/omc-hud.mjs" ]; then
        echo "  FAIL: foreign statusLine was replaced non-interactively (now '$cmd')"
        return 1
    fi
    assert_output_contains "$out" "cs-statusline" "install should mention how to enable cs-statusline" || return 1
}

# A declined status-line prompt is remembered, so `cs -update` (which re-runs
# the installer) stops asking. With the marker present the installer says why
# it skipped and how to enable, and never registers.
test_install_honors_declined_statusline_marker() {
    local fake_home="$TEST_TMPDIR/home-sl-declined"
    mkdir -p "$fake_home/.config/cs"
    touch "$fake_home/.config/cs/statusline-declined"
    local out
    out=$(HOME="$fake_home" bash "$INSTALL_SH" 2>&1 < /dev/null) || {
        echo "  FAIL: install.sh exited non-zero"
        return 1
    }
    local cmd
    cmd=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json")
    if [ -n "$cmd" ]; then
        echo "  FAIL: statusLine was registered despite the declined marker (got '$cmd')"
        return 1
    fi
    assert_output_contains "$out" "declined earlier"         "install should say the status line was declined earlier" || return 1
    assert_output_contains "$out" "cs -statusline enable"         "install should still say how to enable" || return 1
}

# The marker honors XDG_CONFIG_HOME, and it wins over a foreign status line's
# replace prompt too (the branch the marker exists to silence on every update).
test_install_declined_marker_honors_xdg_and_foreign_statusline() {
    local fake_home="$TEST_TMPDIR/home-sl-declined-xdg"
    local xdg="$TEST_TMPDIR/xdg-config"
    mkdir -p "$fake_home/.claude" "$xdg/cs"
    touch "$xdg/cs/statusline-declined"
    echo '{"statusLine":{"type":"command","command":"node /x/omc-hud.mjs"}}' > "$fake_home/.claude/settings.json"
    local out
    out=$(HOME="$fake_home" XDG_CONFIG_HOME="$xdg" bash "$INSTALL_SH" 2>&1 < /dev/null) || {
        echo "  FAIL: install.sh exited non-zero"
        return 1
    }
    local cmd
    cmd=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json")
    if [ "$cmd" != "node /x/omc-hud.mjs" ]; then
        echo "  FAIL: foreign statusLine was replaced (now '$cmd')"
        return 1
    fi
    assert_output_contains "$out" "declined earlier"         "install should say the status line was declined earlier" || return 1
    assert_output_not_contains "$out" "Keeping current status line"         "the declined marker should silence the replace hint" || return 1
}

# An already-registered cs-statusline is refreshed regardless of the marker:
# a stale marker must never make an update silently drop a working bar.
test_install_refreshes_registered_statusline_despite_marker() {
    local fake_home="$TEST_TMPDIR/home-sl-declined-registered"
    mkdir -p "$fake_home/.claude" "$fake_home/.config/cs"
    touch "$fake_home/.config/cs/statusline-declined"
    echo '{"statusLine":{"type":"command","command":"/old/path/cs-statusline","refreshInterval":1}}' > "$fake_home/.claude/settings.json"
    HOME="$fake_home" bash "$INSTALL_SH" > /dev/null 2>&1 < /dev/null || {
        echo "  FAIL: install.sh exited non-zero"
        return 1
    }
    local cmd
    cmd=$(jq -r '.statusLine.command // ""' "$fake_home/.claude/settings.json")
    if [ "$cmd" != "$fake_home/.local/bin/cs-statusline" ]; then
        echo "  FAIL: registered cs-statusline was not refreshed (got '$cmd')"
        return 1
    fi
    # The refresh writes today's registration: a 60 s timer, not the old 1 s one.
    local interval
    interval=$(jq -r '.statusLine.refreshInterval // ""' "$fake_home/.claude/settings.json")
    if [ "$interval" != "60" ]; then
        echo "  FAIL: the refresh should set refreshInterval 60 (got '$interval')"
        return 1
    fi
}

# disable records the opt-out; enable is the consent that clears it.
test_statusline_disable_sets_and_enable_clears_declined_marker() {
    local fake_home="$TEST_TMPDIR/home-sl-marker"
    local marker="$fake_home/.config/cs/statusline-declined"
    mkdir -p "$fake_home/.claude" "$fake_home/.local/bin"
    echo '#!/bin/sh' > "$fake_home/.local/bin/cs-statusline"
    chmod +x "$fake_home/.local/bin/cs-statusline"
    echo '{}' > "$fake_home/.claude/settings.json"
    HOME="$fake_home" "$CS_BIN" -statusline disable > /dev/null 2>&1 || {
        echo "  FAIL: cs -statusline disable exited non-zero"
        return 1
    }
    if [ ! -f "$marker" ]; then
        echo "  FAIL: disable did not write the declined marker"
        return 1
    fi
    HOME="$fake_home" "$CS_BIN" -statusline enable > /dev/null 2>&1 || {
        echo "  FAIL: cs -statusline enable exited non-zero"
        return 1
    }
    if [ -f "$marker" ]; then
        echo "  FAIL: enable left the declined marker behind"
        return 1
    fi
}

# A relative XDG_CONFIG_HOME counts as unset, as the XDG spec has it, so the
# declined marker lands in ~/.config/cs wherever cs runs: disable records it
# from one folder, the installer honors it from another, and enable clears it
# from a third.
test_declined_marker_ignores_a_relative_xdg_config_home() {
    local fake_home="$TEST_TMPDIR/home-sl-relxdg" out
    local marker="$fake_home/.config/cs/statusline-declined"
    mkdir -p "$fake_home/.claude" "$fake_home/.local/bin" "$TEST_TMPDIR/a" "$TEST_TMPDIR/b" "$TEST_TMPDIR/c"
    echo '#!/bin/sh' > "$fake_home/.local/bin/cs-statusline"
    chmod +x "$fake_home/.local/bin/cs-statusline"
    echo '{}' > "$fake_home/.claude/settings.json"
    (cd "$TEST_TMPDIR/a" && HOME="$fake_home" XDG_CONFIG_HOME=rel/cfg "$CS_BIN" -statusline disable) > /dev/null 2>&1 \
        || { echo "  FAIL: cs -statusline disable exited non-zero"; return 1; }
    assert_file_exists "$marker" "disable records the marker under ~/.config/cs" || return 1
    assert_not_exists "$TEST_TMPDIR/a/rel" "disable writes nothing under the folder it ran in" || return 1
    echo '{"statusLine":{"type":"command","command":"node /x/omc-hud.mjs"}}' > "$fake_home/.claude/settings.json"
    out=$(cd "$TEST_TMPDIR/b" && HOME="$fake_home" XDG_CONFIG_HOME=rel/cfg bash "$INSTALL_SH" 2>&1 < /dev/null) \
        || { echo "  FAIL: install.sh exited non-zero"; echo "$out"; return 1; }
    assert_output_contains "$out" "declined earlier" "the installer from another folder finds the marker" || return 1
    assert_not_exists "$TEST_TMPDIR/b/rel" "the installer writes nothing under the folder it ran in" || return 1
    echo '{}' > "$fake_home/.claude/settings.json"
    (cd "$TEST_TMPDIR/c" && HOME="$fake_home" XDG_CONFIG_HOME=rel/cfg "$CS_BIN" -statusline enable) > /dev/null 2>&1 \
        || { echo "  FAIL: cs -statusline enable exited non-zero"; return 1; }
    assert_not_exists "$marker" "enable from a third folder clears the marker" || return 1
}

# The caps answer follows the same rule: cs -statusline caps writes it under
# ~/.config/cs, and the installer run from another folder finds it rather than
# telling a machine that has answered to answer.
test_caps_answer_ignores_a_relative_xdg_config_home_in_the_installer() {
    local fake_home="$TEST_TMPDIR/home-caps-relxdg" out
    mkdir -p "$fake_home/.claude" "$TEST_TMPDIR/a" "$TEST_TMPDIR/b"
    echo '{"statusLine":{"type":"command","command":"/old/path/cs-statusline","refreshInterval":60}}' > "$fake_home/.claude/settings.json"
    out=$(cd "$TEST_TMPDIR/b" && HOME="$fake_home" XDG_CONFIG_HOME=rel/cfg bash "$INSTALL_SH" 2>&1 < /dev/null) \
        || { echo "  FAIL: install.sh exited non-zero"; echo "$out"; return 1; }
    assert_output_contains "$out" "Capsule caps: square ends until you answer once with: cs -statusline caps ask" \
        "with no answer recorded the installer says how to give one (sensitivity)" || return 1
    (cd "$TEST_TMPDIR/a" && HOME="$fake_home" XDG_CONFIG_HOME=rel/cfg "$CS_BIN" -statusline caps on) > /dev/null 2>&1 \
        || { echo "  FAIL: cs -statusline caps on exited non-zero"; return 1; }
    assert_eq "on" "$(cat "$fake_home/.config/cs/statusline-caps" 2>/dev/null)" "caps on writes ~/.config/cs/statusline-caps" || return 1
    assert_not_exists "$TEST_TMPDIR/a/rel" "caps on writes nothing under the folder it ran in" || return 1
    echo '{"statusLine":{"type":"command","command":"/old/path/cs-statusline","refreshInterval":60}}' > "$fake_home/.claude/settings.json"
    out=$(cd "$TEST_TMPDIR/b" && HOME="$fake_home" XDG_CONFIG_HOME=rel/cfg bash "$INSTALL_SH" 2>&1 < /dev/null) \
        || { echo "  FAIL: install.sh exited non-zero"; echo "$out"; return 1; }
    assert_output_not_contains "$out" "Capsule caps" "the installer finds the answer and asks for none" || return 1
}

# With HOME empty and no absolute XDG_CONFIG_HOME there is no folder for the
# caps answer or the declined marker: caps says so and records nothing, and
# disable still strips the registration and says the choice went unrecorded.
test_statusline_records_need_a_folder() {
    local claude="$TEST_TMPDIR/claude-nohome" out rc=0
    mkdir -p "$claude"
    out=$(cd "$TEST_TMPDIR" && HOME='' XDG_CONFIG_HOME=rel/cfg CS_CLAUDE_DIR="$claude" "$CS_BIN" -statusline caps on 2>&1) || rc=$?
    out=$(sed $'s/\033\\[[0-9;]*m//g' <<< "$out")
    assert_eq "1" "$rc" "caps with no folder fails" || { echo "$out"; return 1; }
    assert_output_contains "$out" "Could not record the answer: HOME is not set and XDG_CONFIG_HOME is not an absolute path" \
        "caps names why there is no folder" || return 1
    printf '{"statusLine":{"type":"command","command":"/x/.local/bin/cs-statusline"}}\n' > "$claude/settings.json"
    rc=0
    out=$(cd "$TEST_TMPDIR" && HOME='' XDG_CONFIG_HOME=rel/cfg CS_CLAUDE_DIR="$claude" "$CS_BIN" -statusline disable 2>&1) || rc=$?
    out=$(sed $'s/\033\\[[0-9;]*m//g' <<< "$out")
    assert_eq "0" "$rc" "disable with no folder still succeeds" || { echo "$out"; return 1; }
    assert_eq "" "$(jq -r '.statusLine.command // ""' "$claude/settings.json")" "disable strips the registration" || return 1
    assert_output_contains "$out" "Status line disabled, but the choice could not be recorded: HOME is not set and XDG_CONFIG_HOME is not an absolute path" \
        "disable says the choice went unrecorded and why" || return 1
    assert_eq "" "$(ls "$TEST_TMPDIR" | grep -x rel)" "nothing is written under the folder cs ran in" || return 1
}

test_uninstall_removes_declined_marker() {
    local fake_home="$TEST_TMPDIR/uninstall-sl-marker"
    local marker="$fake_home/.config/cs/statusline-declined"
    mkdir -p "$fake_home/.local/bin" "$fake_home/.claude" "$fake_home/.config/cs"
    touch "$marker"
    echo '{}' > "$fake_home/.claude/settings.json"
    printf 'y\n' | HOME="$fake_home" "$CS_BIN" -uninstall > /dev/null 2>&1 || {
        echo "  FAIL: cs -uninstall exited non-zero"
        return 1
    }
    if [ -f "$marker" ]; then
        echo "  FAIL: declined marker survived uninstall"
        return 1
    fi
}

test_uninstall_removes_statusline() {
    local fake_home="$TEST_TMPDIR/uninstall-sl"
    mkdir -p "$fake_home/.local/bin" "$fake_home/.claude"
    echo '#!/bin/sh' > "$fake_home/.local/bin/cs-statusline"
    cat > "$fake_home/.claude/settings.json" << EOF
{"statusLine":{"type":"command","command":"$fake_home/.local/bin/cs-statusline"}}
EOF
    printf 'y\n' | HOME="$fake_home" "$CS_BIN" -uninstall > /dev/null 2>&1 || {
        echo "  FAIL: cs -uninstall exited non-zero"
        return 1
    }
    if [ -f "$fake_home/.local/bin/cs-statusline" ]; then
        echo "  FAIL: cs-statusline binary not removed"
        return 1
    fi
    if jq -e '.statusLine' "$fake_home/.claude/settings.json" > /dev/null 2>&1; then
        echo "  FAIL: statusLine registration survived uninstall"
        return 1
    fi
}


run_test test_install_asks_caps_for_a_chaining_statusline
run_test test_install_deploys_statusline_binary
run_test test_install_deploys_subagent_statusline_binary
run_test test_install_skips_statusline_noninteractive
run_test test_statusline_enable_registers
run_test test_statusline_disable_strips_only_ours
run_test test_statusline_disable_refuses_invalid_settings_json
run_test test_install_preserves_foreign_statusline
run_test test_uninstall_removes_statusline
run_test test_install_survives_an_unwritable_declined_marker_dir
run_test test_install_previews_the_status_line_before_asking
run_test test_declining_says_permanence_on_its_own_line
run_test test_enter_declines_the_same_as_an_explicit_n
run_test test_statusline_caps_on_off_writes_the_answer_file
run_test test_statusline_disable_survives_an_unwritable_marker_dir
run_test test_marker_tests_do_not_touch_a_live_xdg_config_home
run_test test_install_honors_declined_statusline_marker
run_test test_install_declined_marker_honors_xdg_and_foreign_statusline
run_test test_install_refreshes_registered_statusline_despite_marker
run_test test_statusline_disable_sets_and_enable_clears_declined_marker
run_test test_uninstall_removes_declined_marker
run_test test_declined_marker_ignores_a_relative_xdg_config_home
run_test test_caps_answer_ignores_a_relative_xdg_config_home_in_the_installer
run_test test_statusline_records_need_a_folder
report_results
