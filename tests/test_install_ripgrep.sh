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
_RIPGREP_ASK_RE='Install ripgrep\? \[y/N\]'

# Override teardown: also reset HOME if a test set it.
teardown() {
    if [[ -n "$TEST_TMPDIR" ]] && [[ -d "$TEST_TMPDIR" ]]; then
        rm -rf "$TEST_TMPDIR"
    fi
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR XDG_CONFIG_HOME
}

# Stages $1/bin, every program on this PATH linked into one directory, the
# first of a name winning as in a lookup, less rg, cs and every package
# manager the installer knows, so no real one can run; and $1/pm, ahead of
# it, for the stubs a test writes. The installer runs on "$1/pm:$1/bin".
_stage_path_without_rg() {  # dir
    local dir="$1" d tool
    mkdir -p "$dir/bin" "$dir/pm" || return 1
    local IFS=:
    for d in $PATH; do
        [ -d "$d" ] || continue
        # A name an earlier directory already linked stays as it is; ln says
        # so for each and exits 1, which is the lookup order, not a failure.
        ln -s "$d"/* "$dir/bin/" 2>/dev/null || true
    done
    unset IFS
    for tool in rg cs brew apt-get apt dnf yum pacman zypper apk sudo doas; do
        rm -f "$dir/bin/$tool"
    done
    for tool in rg brew apt-get dnf pacman zypper apk sudo; do
        if PATH="$dir/pm:$dir/bin" command -v "$tool" > /dev/null 2>&1; then
            echo "  FAIL: $tool is still on the staged PATH"; return 1
        fi
    done
    for tool in bash jq git perl; do
        PATH="$dir/pm:$dir/bin" command -v "$tool" > /dev/null 2>&1 \
            || { echo "  FAIL: $tool is missing from the staged PATH"; return 1; }
    done
}

# Writes stub $2 into $1/pm: it appends its arguments, one call a line, to
# $1/$2.log, prints a line as the real one would, and exits $3. With
# "makes-rg" as $4 it puts an rg beside itself first, as an install does.
_stub_manager() {  # dir, name, exit, [makes-rg]
    local dir="$1" name="$2" code="$3" make=""
    [ "${4:-}" != makes-rg ] || make="printf '#!/bin/sh\\necho ripgrep 15.1.0\\n' > '$dir/pm/rg' && chmod +x '$dir/pm/rg'"
    cat > "$dir/pm/$name" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> '$dir/$name.log'
echo "$name: installing ripgrep"
$make
exit $code
STUB
    chmod +x "$dir/pm/$name"
}

# Writes a uname into $1/pm that names system $2 for -s and asks the real
# uname for anything else, so the package manager the installer picks does
# not depend on the host.
_stub_uname() {  # dir, system
    local real
    real=$(command -v uname) || return 1
    cat > "$1/pm/uname" <<STUB
#!/bin/sh
if [ "\$1" = -s ]; then echo $2; exit 0; fi
exec '$real' "\$@"
STUB
    chmod +x "$1/pm/uname"
}

# Runs an install on a terminal through expect, on the staged PATH in $2,
# answering n to every other question and $3 to the offer of ripgrep;
# "none" fails the run with exit 3 if the offer shows. The transcript,
# colour codes and carriage returns removed, lands in $TEST_TMPDIR/<tag>.out.
_install_answering_ripgrep() {  # home, staged, answer, tag
    local home="$1" staged="$2" answer="$3" tag="$4" action rc=0
    case "$answer" in
        none) action='exit 3' ;;
        *) action="send \"$answer\"; exp_continue" ;;
    esac
    cat > "$TEST_TMPDIR/$tag.exp" <<EXPECT
set timeout 120
log_file -noappend $TEST_TMPDIR/$tag.raw
spawn env -u CLAUDE_CONFIG_DIR -u ZDOTDIR HOME=$home XDG_CONFIG_HOME=$home/config SHELL=/bin/zsh bash $INSTALL_SH
expect {
    -re {status line.*\[Y/n\]} { send "n"; exp_continue }
    -re {Ctrl\+X R.*\[y/n\]} { send "n"; exp_continue }
    -re {Add them to .*\[y/n\]} { send "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { $action }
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
    assert_eq 0 "$rc" "$tag: the install completes (3: the ripgrep offer showed; 124: timed out)" || { cat "$TEST_TMPDIR/$tag.out"; return 1; }
}

# The lines from the explanation's first line to the question, as the
# transcript $1 shows them.
_ripgrep_offer_block() {  # file
    sed -n '/Session history needs ripgrep/,/Install ripgrep?/p' "$1"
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
        "   Install ripgrep? [y/N] y")" \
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

run_test test_install_offers_ripgrep_through_brew_and_installs_it_on_a_yes
run_test test_declining_ripgrep_is_remembered
report_results
