#!/usr/bin/env bash
# ABOUTME: Tests for the installer's offer to install ripgrep, which session history needs.
# ABOUTME: Each install runs on a PATH with no rg and stub package managers that record their arguments.

# Each test runs a whole install, so run_all.sh weighs this suite as
# test_install.sh does when it splits shards and orders its queue.
# run_all-weight: 2

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"

INSTALL_SH="$SCRIPT_DIR/../install.sh"
# The installer's offer to install ripgrep, as an expect -re pattern.
_RIPGREP_ASK_RE='Install ripgrep\? \[y/n\]'

# Override teardown: also reset HOME if a test set it.
teardown() {
    if [[ -n "$TEST_TMPDIR" ]] && [[ -d "$TEST_TMPDIR" ]]; then
        rm -rf "$TEST_TMPDIR"
    fi
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR XDG_CONFIG_HOME
}

# Runs an install with no terminal, on the staged PATH in $2; its output
# lands in $TEST_TMPDIR/<tag>.out.
_install_without_a_terminal() {  # home, staged, tag
    local rc=0
    env -u CLAUDE_CONFIG_DIR -u ZDOTDIR HOME="$1" XDG_CONFIG_HOME="$1/config" SHELL=/bin/zsh PATH="$2/pm:$2/bin" \
        bash "$INSTALL_SH" < /dev/null > "$TEST_TMPDIR/$3.out" 2>&1 || rc=$?
    assert_eq 0 "$rc" "$3: the install completes" || { cat "$TEST_TMPDIR/$3.out"; return 1; }
}

# Runs an install on a terminal through expect, on the staged PATH in $2,
# answering n to every other question and $3 to the offer of ripgrep;
# "none" fails the run with exit 3 if the offer shows. The transcript,
# colour codes and carriage returns removed, lands in $TEST_TMPDIR/<tag>.out.
# Each answer is sent once the installer's read has the terminal in one-key
# mode, so the terminal echoes it once. bash saves the terminal's modes, then
# sets one-key mode; the BSD terminal marks its input to be taken again when
# it goes back to line mode after a question, bash's saved modes carry that
# mark, and a key that arrives between the save and the set is echoed on
# arrival and again when the read takes it ("[y/n] yy").
_install_answering_ripgrep() {  # home, staged, answer, tag
    local home="$1" staged="$2" answer="$3" tag="$4" action rc=0
    local rotate='answer "n"' interrupt=''
    case "$answer" in
        # y, then Ctrl-C once the package manager prints its first line.
        interrupt) action='answer "y"; exp_continue'; interrupt='-re {: installing ripgrep} { send "\003"; exp_continue }' ;;
        none) action='exit 3' ;;
        # n and Enter to the rotate/wrap keys question, so an Enter is queued
        # when the offer asks, then n to the offer. One n: the offer asks
        # twice, and the read that takes the n is the last one.
        queued-enter) action='if {![info exists declined]} { answer "n"; set declined 1 }; exp_continue'; rotate='answer "n\r"' ;;
        *) action="answer \"$answer\"; exp_continue" ;;
    esac
    cat > "$TEST_TMPDIR/$tag.exp" <<EXPECT
set timeout 120
log_file -noappend $TEST_TMPDIR/$tag.raw
# Sends \$keys once the installer's terminal is in one-key mode (stty names
# it -icanon), or exits 125 after 120 seconds without it. The expect that
# matches nothing takes in the output waiting meanwhile and keeps it for the
# patterns below: the installer's change of mode waits for its output to be
# read.
proc answer {keys} {
    global spawn_id spawn_out
    set deadline [expr {[clock seconds] + 120}]
    while {[clock seconds] < \$deadline} {
        expect -timeout 0 -re {\$.}
        if {[string match "*-icanon*" [exec stty -a < \$spawn_out(slave,name)]]} {
            send -- \$keys
            return
        }
        after 20
    }
    exit 125
}
spawn env -u CLAUDE_CONFIG_DIR -u ZDOTDIR HOME=$home XDG_CONFIG_HOME=$home/config SHELL=/bin/zsh bash $INSTALL_SH
expect {
    -re {status line.*\[Y/n\]} { answer "n"; exp_continue }
    -re {Ctrl\+X R.*\[y/n\]} { $rotate; exp_continue }
    -re {Add them to .*\[y/n\]} { answer "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { $action }
    $interrupt
    timeout { exit 124 }
    eof
}
catch wait result
exit [lindex \$result 3]
EXPECT
    # PATH reaches the install through expect's environment: spelled into the
    # spawn line, a PATH entry with a space splits into separate words.
    PATH="$staged/pm:$staged/bin" expect -f "$TEST_TMPDIR/$tag.exp" > /dev/null 2>&1 || rc=$?
    sed $'s/\033\\[[0-9;?]*[A-Za-z]//g' "$TEST_TMPDIR/$tag.raw" | tr -d '\r' > "$TEST_TMPDIR/$tag.out"
    assert_eq 0 "$rc" "$tag: the install completes (3: the ripgrep offer showed; 124: timed out; 125: a question never read a key)" || { cat "$TEST_TMPDIR/$tag.out"; return 1; }
}

# The lines from the explanation's first line to the question, as the
# transcript $1 shows them.
_ripgrep_offer_block() {  # file
    sed -n '/Session history needs ripgrep/,/Install ripgrep?/p' "$1"
}

# The note an install that cannot ask prints: no terminal, no package
# manager cs knows, or a command only root can run. $1 says how to install
# ripgrep; $2 is the decline record.
_ripgrep_note() {  # how, record
    printf '%s\n' \
        "   ▲ Session history needs ripgrep (rg), which is not on PATH; without it the session-history search, the Past conversations block and the search mirror do nothing." \
        "     To install it, $1" \
        "     To hide this note, create the file $2"
}

# Prints the plan lib/01-manifests.sh makes on the staged PATH $1, as
# "<status>|<command>|<where rg goes>|<how>".
_ripgrep_plan_on() {  # staged
    PATH="$1/pm:$1/bin" bash -c '. "$1"; rc=0; _cs_ripgrep_install_plan || rc=$?; printf "%s|%s|%s|%s\n" "$rc" "${_CS_RG_INSTALL[*]}" "$_CS_RG_PATH" "$_CS_RG_HOW"' \
        _ "$SCRIPT_DIR/../lib/01-manifests.sh"
}

# The explanation every offer starts with.
_ripgrep_why() {
    printf '%s\n' \
        "   Session history needs ripgrep (rg), which is not on PATH." \
        "   Session history searches what you and Claude said in a session's earlier" \
        "   conversations. Three cs features run it, and all three need rg:" \
        "     - the session-history skill Claude uses to look up an earlier answer" \
        "     - the Past conversations block added to each prompt" \
        "     - the search mirror, which repeats Claude's searches of the session's" \
        "       notes over its earlier conversations" \
        "   Without rg these three do nothing; the rest of cs works the same."
}

# On macOS with Homebrew and no rg, a yes runs brew install ripgrep once,
# shows its output, finds rg on PATH and says where; the install completes.
test_install_offers_ripgrep_through_brew_and_installs_it_on_a_yes() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-yes" staged="$TEST_TMPDIR/path-yes"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 0 makes-rg
    _install_answering_ripgrep "$home" "$staged" y rg-yes || return 1
    assert_eq "install ripgrep" "$(cat "$staged/brew.log" 2>&1)" "brew ran once, as brew install ripgrep" || return 1
    assert_eq "$(_ripgrep_why; printf '%s\n' \
        "   A yes runs: brew install ripgrep" \
        "   Homebrew puts rg in $staged/pm/rg." \
        "   Install ripgrep? [y/n] y")" \
        "$(_ripgrep_offer_block "$TEST_TMPDIR/rg-yes.out")" "the offer says why, what runs and where rg goes" || return 1
    grep -qxF "brew: installing ripgrep" "$TEST_TMPDIR/rg-yes.out" \
        || { echo "  FAIL: the install does not show brew's output"; cat "$TEST_TMPDIR/rg-yes.out"; return 1; }
    grep -qxF "   · Installed ripgrep: rg is at $staged/pm/rg" "$TEST_TMPDIR/rg-yes.out" \
        || { echo "  FAIL: the install does not say where rg is"; cat "$TEST_TMPDIR/rg-yes.out"; return 1; }
    assert_not_exists "$home/config/cs/ripgrep-declined" "a yes records no decline" || return 1
}

# A no installs nothing, is recorded, and says how to be asked again and how
# to install ripgrep later; the next install asks nothing and names the
# earlier no with the command.
test_declining_ripgrep_is_remembered() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-no" staged="$TEST_TMPDIR/path-no"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 0 makes-rg
    _install_answering_ripgrep "$home" "$staged" n rg-no || return 1
    assert_not_exists "$staged/brew.log" "a no runs no brew" || return 1
    assert_file_exists "$home/config/cs/ripgrep-declined" "the no is recorded" || return 1
    assert_eq "$(printf '%s\n' \
        "   · Not installed. You won't be asked again; to be asked, remove $home/config/cs/ripgrep-declined and run cs -update." \
        "   · To install it, run: brew install ripgrep")" \
        "$(grep -A1 -F 'Not installed.' "$TEST_TMPDIR/rg-no.out")" "the no says how to be asked again and to install it" || return 1
    _install_answering_ripgrep "$home" "$staged" none rg-no-again || return 1
    assert_not_exists "$staged/brew.log" "the next install runs no brew" || return 1
    assert_eq "   · Session history: ripgrep not installed (declined earlier). To install it, run: brew install ripgrep" \
        "$(grep -F 'Session history' "$TEST_TMPDIR/rg-no-again.out")" "the next install names the earlier no in one line" || return 1
}

# The offer takes an explicit y or n only. An Enter typed after the one-key
# question before it is still queued when the offer asks: it answers nothing,
# records nothing, and the question asks again, where the n that follows
# declines and is recorded.
test_enter_alone_does_not_answer_the_ripgrep_offer() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-enter" staged="$TEST_TMPDIR/path-enter"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 0 makes-rg
    _install_answering_ripgrep "$home" "$staged" queued-enter rg-enter || return 1
    assert_not_exists "$staged/brew.log" "no brew runs" || return 1
    assert_eq 2 "$(grep -o 'Install ripgrep? \[y/n\]' "$TEST_TMPDIR/rg-enter.out" | wc -l | tr -d ' ')" "the Enter answers nothing, so the question asks again" || { cat "$TEST_TMPDIR/rg-enter.out"; return 1; }
    assert_file_exists "$home/config/cs/ripgrep-declined" "the n after it records the no" || return 1
    grep -qxF "   · Not installed. You won't be asked again; to be asked, remove $home/config/cs/ripgrep-declined and run cs -update." "$TEST_TMPDIR/rg-enter.out" \
        || { echo "  FAIL: the install does not say the no is remembered"; cat "$TEST_TMPDIR/rg-enter.out"; return 1; }
}

# With no terminal nobody can answer: the install says in a short note why
# ripgrep matters, the command to run and how to hide the note, runs nothing
# and records nothing. The same holds
# with stdin on a terminal and stdout going to a file nobody reads.
test_install_without_a_terminal_names_the_ripgrep_command() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-notty" staged="$TEST_TMPDIR/path-notty" rc=0
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 0 makes-rg
    _install_without_a_terminal "$home" "$staged" rg-notty || return 1
    local want
    want="$(_ripgrep_note "run: brew install ripgrep" "$home/config/cs/ripgrep-declined")"
    assert_eq "$want" "$(grep -A2 -F 'Session history needs ripgrep' "$TEST_TMPDIR/rg-notty.out")" "the note and the command" || return 1
    assert_not_exists "$staged/brew.log" "no brew runs" || return 1
    assert_not_exists "$home/config/cs/ripgrep-declined" "no answer is recorded" || return 1

    # The status line and rotate/wrap keys questions ask on a terminal stdin
    # whatever stdout is, into the file where nobody sees them, so answers
    # recorded beforehand keep them from asking.
    : > "$home/config/cs/statusline-declined"
    printf 'no\n' > "$home/config/cs/option-keys"
    cat > "$TEST_TMPDIR/rg-stdout.exp" <<EXPECT
set timeout 60
spawn env -u CLAUDE_CONFIG_DIR -u ZDOTDIR HOME=$home XDG_CONFIG_HOME=$home/config SHELL=/bin/zsh bash -c {bash "\$0" > "\$1" 2>&1} $INSTALL_SH $TEST_TMPDIR/rg-stdout.out
expect {
    timeout { exit 124 }
    eof
}
catch wait result
exit [lindex \$result 3]
EXPECT
    PATH="$staged/pm:$staged/bin" expect -f "$TEST_TMPDIR/rg-stdout.exp" > /dev/null 2>&1 || rc=$?
    assert_eq 0 "$rc" "with stdout in a file the install completes unasked (124: it waited for an answer)" || { cat "$TEST_TMPDIR/rg-stdout.out"; return 1; }
    assert_eq "$want" "$(grep -A2 -F 'Session history needs ripgrep' "$TEST_TMPDIR/rg-stdout.out")" "the file holds the note and the command" || return 1
    assert_not_exists "$staged/brew.log" "no brew runs with stdout in a file" || return 1
}

# With rg on PATH the install says nothing of ripgrep and asks nothing; an rg
# file that is not executable does not count.
test_install_with_rg_says_nothing_of_ripgrep() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-has" staged="$TEST_TMPDIR/path-has"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 0
    printf '#!/bin/sh\necho ripgrep 15.1.0\n' > "$staged/pm/rg"
    chmod +x "$staged/pm/rg"
    _install_answering_ripgrep "$home" "$staged" none rg-has || return 1
    # expect logs its spawn line, which names the checkout's path, and a path
    # may hold the word (a worktree named for this feature does).
    assert_eq "" "$(grep -v '^spawn ' "$TEST_TMPDIR/rg-has.out" | grep -iE 'ripgrep|session history')" "no line names ripgrep" || return 1
    assert_not_exists "$staged/brew.log" "no brew runs" || return 1

    # An rg that cannot run is no rg: the offer shows.
    chmod 644 "$staged/pm/rg"
    _install_answering_ripgrep "$home" "$staged" n rg-noexec || return 1
    assert_file_exists "$home/config/cs/ripgrep-declined" "with an rg that is not executable the offer shows and takes the no" || return 1
}

# With no package manager cs knows, the install prints the short note with
# ripgrep's own install page, on a terminal too, and asks nothing. With the
# decline record there, one line names the page.
test_install_without_a_package_manager_points_at_the_ripgrep_page() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-nopm" staged="$TEST_TMPDIR/path-nopm"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _install_answering_ripgrep "$home" "$staged" none rg-nopm || return 1
    assert_eq "$(_ripgrep_note "see https://github.com/BurntSushi/ripgrep#installation" "$home/config/cs/ripgrep-declined")" \
        "$(grep -A2 -F 'Session history needs ripgrep' "$TEST_TMPDIR/rg-nopm.out")" "the note and the page" || return 1
    assert_not_exists "$home/config/cs/ripgrep-declined" "no answer is recorded" || return 1

    # The record the note names hides it: one line names the page.
    : > "$home/config/cs/ripgrep-declined"
    _install_answering_ripgrep "$home" "$staged" none rg-nopm-declined || return 1
    assert_eq "   · Session history: ripgrep not installed (declined earlier). To install it, see https://github.com/BurntSushi/ripgrep#installation" \
        "$(grep -F 'Session history' "$TEST_TMPDIR/rg-nopm-declined.out")" "with the record, one line names the page" || return 1
}

# A yes whose install fails names the command and its exit and points at
# another way, and the cs install still completes. One that exits 0 and
# leaves no rg on PATH says so, and names the folder to add when it is not on
# PATH.
test_a_failed_ripgrep_install_is_reported_and_the_install_completes() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-fail" staged="$TEST_TMPDIR/path-fail"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 1
    _install_answering_ripgrep "$home" "$staged" y rg-fail || return 1
    assert_eq "install ripgrep" "$(cat "$staged/brew.log" 2>&1)" "brew ran once" || return 1
    assert_eq "$(printf '%s\n' \
        "   ▲ brew install ripgrep failed (exit 1). cs works without ripgrep; session history stays off." \
        "     Its output above says why. To install ripgrep another way, see https://github.com/BurntSushi/ripgrep#installation")" \
        "$(grep -A1 -F 'brew install ripgrep failed' "$TEST_TMPDIR/rg-fail.out")" "the failure, its exit and another way" || return 1
    grep -qE '^   ✓ cs .* installed' "$TEST_TMPDIR/rg-fail.out" \
        || { echo "  FAIL: the cs install does not complete"; cat "$TEST_TMPDIR/rg-fail.out"; return 1; }
    assert_file_exists "$home/.local/bin/cs" "cs is installed" || return 1
    assert_not_exists "$home/config/cs/ripgrep-declined" "a failure records no answer" || return 1

    rm -f "$staged/brew.log"
    _stub_manager "$staged" brew 0
    _install_answering_ripgrep "$home" "$staged" y rg-lost || return 1
    assert_eq "$(printf '%s\n' \
        "   ▲ brew install ripgrep finished, but rg is still not on PATH." \
        "     Homebrew puts rg in $staged/pm/rg, which is on PATH; its output above may say why rg is not there.")" \
        "$(grep -A1 -F 'brew install ripgrep finished' "$TEST_TMPDIR/rg-lost.out")" "an install that leaves no rg in a folder on PATH says so" || return 1

    # On Linux apt puts rg in /usr/bin, which this PATH does not hold.
    local home2="$TEST_TMPDIR/home-lost-linux"
    mkdir -p "$home2"
    rm -f "$staged/pm/brew"
    _stub_uname "$staged" Linux || return 1
    _stub_id "$staged" 1000 || return 1
    _stub_sudo "$staged"
    _stub_manager "$staged" apt-get 0
    _install_answering_ripgrep "$home2" "$staged" y rg-lost-linux || return 1
    assert_eq "$(printf '%s\n' \
        "   ▲ sudo apt-get install -y ripgrep finished, but rg is still not on PATH." \
        "     apt puts rg in /usr/bin/rg; add /usr/bin to PATH.")" \
        "$(grep -A1 -F 'ripgrep finished' "$TEST_TMPDIR/rg-lost-linux.out")" "a folder off PATH is named to add" || return 1
}

# Ctrl-C while the package manager runs stops it, not the cs install: the
# install says the command was interrupted and how to run it later, and
# finishes.
test_an_interrupted_ripgrep_install_is_reported_and_the_install_completes() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-int" staged="$TEST_TMPDIR/path-int"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 0 waits
    _install_answering_ripgrep "$home" "$staged" interrupt rg-int || return 1
    assert_eq "install ripgrep" "$(cat "$staged/brew.log" 2>&1)" "brew ran once" || return 1
    assert_eq "$(printf '%s\n' \
        "   ▲ brew install ripgrep was interrupted. cs works without ripgrep; session history stays off." \
        "     To install it later, run: brew install ripgrep")" \
        "$(grep -A1 -F 'was interrupted' "$TEST_TMPDIR/rg-int.out")" "the interruption and the command for later" || return 1
    grep -qE '^   ✓ cs .* installed' "$TEST_TMPDIR/rg-int.out" \
        || { echo "  FAIL: the cs install does not complete"; cat "$TEST_TMPDIR/rg-int.out"; return 1; }
    assert_not_exists "$home/config/cs/ripgrep-declined" "an interruption records no answer" || return 1
}

# A package manager that carries on past Ctrl-C and installs rg anyway has
# installed it: the install says where rg is, not that it was interrupted.
test_a_ripgrep_install_that_outlives_ctrl_c_says_rg_is_installed() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-int-made" staged="$TEST_TMPDIR/path-int-made"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Darwin || return 1
    _stub_manager "$staged" brew 0 outlives-int
    _install_answering_ripgrep "$home" "$staged" interrupt rg-int-made || return 1
    assert_file_exists "$staged/pm/rg" "the stub put rg there after the Ctrl-C (sensitivity)" || return 1
    grep -qxF "   · Installed ripgrep: rg is at $staged/pm/rg" "$TEST_TMPDIR/rg-int-made.out" \
        || { echo "  FAIL: the install does not report rg as installed"; cat "$TEST_TMPDIR/rg-int-made.out"; return 1; }
    assert_eq "" "$(grep -F 'interrupted' "$TEST_TMPDIR/rg-int-made.out")" "nothing calls it interrupted" || return 1
}

# The plan names one command for each package manager, through sudo for a
# user who is not root, and plain for root. With no sudo, a user who is not
# root is told what to run as root and offered nothing (status 2). No
# manager, or a system cs has none for, points at ripgrep's page (status 1).
test_the_ripgrep_plan_names_each_manager_and_who_runs_it() {
    local staged="$TEST_TMPDIR/path-plan" manager want page="https://github.com/BurntSushi/ripgrep#installation"
    _stage_path_without_rg "$staged" || return 1
    for manager in apt-get dnf pacman zypper apk; do
        rm -f "$staged"/pm/*
        _stub_uname "$staged" Linux || return 1
        _stub_id "$staged" 1000 || return 1
        _stub_sudo "$staged"
        _stub_manager "$staged" "$manager" 0
        case "$manager" in
            apt-get) want="apt-get install -y ripgrep" ;;
            dnf) want="dnf install -y ripgrep" ;;
            pacman) want="pacman -S --noconfirm ripgrep" ;;
            zypper) want="zypper --non-interactive install ripgrep" ;;
            apk) want="apk add ripgrep" ;;
        esac
        assert_eq "0|sudo $want|/usr/bin/rg|run: sudo $want" "$(_ripgrep_plan_on "$staged")" "$manager, not root, with sudo" || return 1
        _stub_id "$staged" 0 || return 1
        assert_eq "0|$want|/usr/bin/rg|run: $want" "$(_ripgrep_plan_on "$staged")" "$manager as root" || return 1
        _stub_id "$staged" 1000 || return 1
        rm -f "$staged/pm/sudo"
        assert_eq "2|$want|/usr/bin/rg|run as root: $want" "$(_ripgrep_plan_on "$staged")" "$manager, not root, no sudo" || return 1
    done
    _stub_manager "$staged" apt-get 0
    _stub_manager "$staged" dnf 0
    _stub_sudo "$staged"
    assert_eq "0|sudo apt-get install -y ripgrep|/usr/bin/rg|run: sudo apt-get install -y ripgrep" "$(_ripgrep_plan_on "$staged")" "apt-get comes before dnf" || return 1
    rm -f "$staged"/pm/*
    _stub_uname "$staged" Linux || return 1
    assert_eq "1|||see $page" "$(_ripgrep_plan_on "$staged")" "Linux with no manager" || return 1
    _stub_uname "$staged" Darwin || return 1
    assert_eq "1|||see $page" "$(_ripgrep_plan_on "$staged")" "macOS with no brew" || return 1
    _stub_manager "$staged" brew 0
    assert_eq "0|brew install ripgrep|$staged/pm/rg|run: brew install ripgrep" "$(_ripgrep_plan_on "$staged")" "macOS with brew" || return 1
    _stub_uname "$staged" FreeBSD || return 1
    assert_eq "1|||see $page" "$(_ripgrep_plan_on "$staged")" "a system cs has no manager for" || return 1
}

# The installer's records live in $XDG_CONFIG_HOME/cs, or ~/.config/cs when
# it is unset, empty or relative: the XDG spec calls a relative value invalid,
# and read as given it names a folder under wherever the install runs.
test_the_installers_records_ignore_a_relative_xdg_config_home() {
    local lib="$SCRIPT_DIR/../lib/01-manifests.sh" got
    got=$(cd "$TEST_TMPDIR" && HOME=/home/alice XDG_CONFIG_HOME=rel/cfg bash -c '. "$1"; _cs_ripgrep_declined_file; _cs_shell_init_declined_file; _cs_rotate_wrap_keys_answer_file; _cs_tips_record_file' _ "$lib")
    assert_eq "$(printf '%s\n' /home/alice/.config/cs/ripgrep-declined /home/alice/.config/cs/shell-init-declined /home/alice/.config/cs/option-keys /home/alice/.config/cs/tips-file)" \
        "$got" "a relative XDG_CONFIG_HOME counts as unset" || return 1
    got=$(HOME=/home/alice XDG_CONFIG_HOME=/xdg bash -c '. "$1"; _cs_ripgrep_declined_file; _cs_shell_init_declined_file' _ "$lib")
    assert_eq "$(printf '%s\n' /xdg/cs/ripgrep-declined /xdg/cs/shell-init-declined)" "$got" "an absolute one is used" || return 1
    got=$(HOME=/home/alice XDG_CONFIG_HOME='' bash -c '. "$1"; _cs_ripgrep_declined_file' _ "$lib")
    assert_eq /home/alice/.config/cs/ripgrep-declined "$got" "an empty one counts as unset" || return 1
}

# With HOME unset or empty and XDG_CONFIG_HOME not an absolute path there is
# no folder for cs's records: the folder and every record's path fail with
# no output, under set -euo pipefail, and the caller that captured them goes
# on, rather than a path under / or a shell that died in the capture.
test_no_home_names_no_folder_for_the_records() {
    local lib="$SCRIPT_DIR/../lib/01-manifests.sh" probe="$TEST_TMPDIR/records.sh" got want xdg
    cat > "$probe" <<'EOF'
set -euo pipefail
. "$1"
for f in _cs_config_dir _cs_ripgrep_declined_file _cs_shell_init_declined_file _cs_rotate_wrap_keys_answer_file _cs_tips_record_file; do
    rc=0
    out=$("$f" 2>&1) || rc=$?
    printf '%s %s [%s]\n' "$f" "$rc" "$out"
done
echo carried on
EOF
    want=$(printf '%s\n' "_cs_config_dir 1 []" "_cs_ripgrep_declined_file 1 []" "_cs_shell_init_declined_file 1 []" \
        "_cs_rotate_wrap_keys_answer_file 1 []" "_cs_tips_record_file 1 []" "carried on")
    for xdg in unset rel/cfg; do
        if [ "$xdg" = unset ]; then
            got=$(cd "$TEST_TMPDIR" && env -u HOME -u XDG_CONFIG_HOME bash "$probe" "$lib" 2>&1)
            assert_eq "$want" "$got" "HOME unset, XDG_CONFIG_HOME unset" || return 1
            got=$(cd "$TEST_TMPDIR" && env -u XDG_CONFIG_HOME HOME='' bash "$probe" "$lib" 2>&1)
            assert_eq "$want" "$got" "HOME empty, XDG_CONFIG_HOME unset" || return 1
        else
            got=$(cd "$TEST_TMPDIR" && env -u HOME XDG_CONFIG_HOME="$xdg" bash "$probe" "$lib" 2>&1)
            assert_eq "$want" "$got" "HOME unset, XDG_CONFIG_HOME relative" || return 1
            got=$(cd "$TEST_TMPDIR" && HOME='' XDG_CONFIG_HOME="$xdg" bash "$probe" "$lib" 2>&1)
            assert_eq "$want" "$got" "HOME empty, XDG_CONFIG_HOME relative" || return 1
        fi
    done
    got=$(env -u HOME XDG_CONFIG_HOME=/xdg bash -c '. "$1"; _cs_ripgrep_declined_file' _ "$lib")
    assert_eq /xdg/cs/ripgrep-declined "$got" "an absolute XDG_CONFIG_HOME needs no HOME" || return 1
}

# On Linux the offer names the manager it found and sudo, before asking; a
# yes runs the one command through sudo. With no sudo it offers nothing.
test_install_offers_ripgrep_through_apt_with_sudo_on_linux() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-apt" staged="$TEST_TMPDIR/path-apt"
    mkdir -p "$home"
    _stage_path_without_rg "$staged" || return 1
    _stub_uname "$staged" Linux || return 1
    _stub_id "$staged" 1000 || return 1
    _stub_manager "$staged" apt-get 0 makes-rg
    _stub_sudo "$staged"
    _install_answering_ripgrep "$home" "$staged" y rg-apt || return 1
    assert_eq "apt-get install -y ripgrep" "$(cat "$staged/sudo.log" 2>&1)" "sudo ran once, for apt-get" || return 1
    assert_eq "install -y ripgrep" "$(cat "$staged/apt-get.log" 2>&1)" "apt-get ran once" || return 1
    assert_eq "$(_ripgrep_why; printf '%s\n' \
        "   A yes runs: sudo apt-get install -y ripgrep" \
        "   sudo may ask for your password. apt puts rg in /usr/bin/rg." \
        "   Install ripgrep? [y/n] y")" \
        "$(_ripgrep_offer_block "$TEST_TMPDIR/rg-apt.out")" "the offer names sudo and apt before asking" || return 1

    # With no sudo, a user who is not root is offered nothing and told what
    # to run as root.
    local home2="$TEST_TMPDIR/home-apt-nosudo"
    mkdir -p "$home2"
    rm -f "$staged/pm/sudo" "$staged/pm/rg" "$staged/apt-get.log"
    _install_answering_ripgrep "$home2" "$staged" none rg-apt-nosudo || return 1
    assert_eq "$(_ripgrep_note "run as root: apt-get install -y ripgrep" "$home2/config/cs/ripgrep-declined")" \
        "$(grep -A2 -F 'Session history needs ripgrep' "$TEST_TMPDIR/rg-apt-nosudo.out")" "the note names the command for root" || return 1
    assert_not_exists "$staged/apt-get.log" "nothing runs" || return 1
}

run_test test_install_offers_ripgrep_through_brew_and_installs_it_on_a_yes
run_test test_declining_ripgrep_is_remembered
run_test test_enter_alone_does_not_answer_the_ripgrep_offer
run_test test_install_without_a_terminal_names_the_ripgrep_command
run_test test_install_with_rg_says_nothing_of_ripgrep
run_test test_install_without_a_package_manager_points_at_the_ripgrep_page
run_test test_a_failed_ripgrep_install_is_reported_and_the_install_completes
run_test test_install_offers_ripgrep_through_apt_with_sudo_on_linux
run_test test_an_interrupted_ripgrep_install_is_reported_and_the_install_completes
run_test test_a_ripgrep_install_that_outlives_ctrl_c_says_rg_is_installed
run_test test_the_ripgrep_plan_names_each_manager_and_who_runs_it
run_test test_the_installers_records_ignore_a_relative_xdg_config_home
run_test test_no_home_names_no_folder_for_the_records
report_results
