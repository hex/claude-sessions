#!/usr/bin/env bash
# ABOUTME: Tests for the installer's offer to add the cs -shell-init line to the shell's startup file.
# ABOUTME: Isolates HOME to a tmpdir per install; kept apart from test_install.sh so neither outgrows run_all's suite time limit.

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
_RIPGREP_ASK_RE='Install ripgrep\? \[y/N\]'

# Override teardown: also reset HOME if a test set it.
teardown() {
    if [[ -n "$TEST_TMPDIR" ]] && [[ -d "$TEST_TMPDIR" ]]; then
        rm -rf "$TEST_TMPDIR"
    fi
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR XDG_CONFIG_HOME
}

# Run an install on a terminal through expect, with $2 as the login shell and
# the cs it installs on PATH (the offer needs it there),
# answering no to every other question and $3 to the offer of the
# cs -shell-init line; "none" fails the run with exit 3 if the offer shows.
# Further arguments are env assignments for the install. The transcript,
# colour codes and carriage returns removed, lands in $TEST_TMPDIR/<tag>.out.
_install_answering_shell_init() {  # home, shell, answer, tag, env...
    local home="$1" shell="$2" answer="$3" tag="$4" action rc=0
    shift 4
    case "$answer" in
        none) action='exit 3' ;;
        *) action="send \"$answer\"; exp_continue" ;;
    esac
    cat > "$TEST_TMPDIR/$tag.exp" <<EXPECT
set timeout 120
log_file -noappend $TEST_TMPDIR/$tag.raw
spawn env -u CLAUDE_CONFIG_DIR -u ZDOTDIR HOME=$home XDG_CONFIG_HOME=$home/config SHELL=$shell $* bash $INSTALL_SH
expect {
    -re {status line.*\[Y/n\]} { send "n"; exp_continue }
    -re {$_ROTATE_WRAP_ASK_RE} { send "n"; exp_continue }
    -re {$_SHELL_INIT_ASK_RE} { $action }
    -re {$_RIPGREP_ASK_RE} { send "n"; exp_continue }
    timeout { exit 124 }
    eof
}
catch wait result
exit [lindex \$result 3]
EXPECT
    # PATH reaches the install through expect's environment: spelled into the
    # spawn line, a PATH entry with a space splits into separate words.
    PATH="$home/.local/bin:$PATH" expect -f "$TEST_TMPDIR/$tag.exp" > /dev/null 2>&1 || rc=$?
    sed $'s/\033\\[[0-9;?]*[A-Za-z]//g' "$TEST_TMPDIR/$tag.raw" | tr -d '\r' > "$TEST_TMPDIR/$tag.out"
    assert_eq 0 "$rc" "$tag: the install completes (3: the shell-init offer showed; 124: timed out)" || { cat "$TEST_TMPDIR/$tag.out"; return 1; }
}

# The two lines a yes adds, as the end of the file shows them.
_shell_init_lines() {
    printf '# cs: move this shell into the folder of the session cs opens\n%s\n' 'eval "$(command cs -shell-init)"'
}

# A yes adds the two lines to the end of the shell's startup file, and only
# that: a last line with no newline is ended first, and a missing file is
# created. zsh's file is .zshrc in ZDOTDIR as zsh sets it, a value .zshenv
# sets without exporting included. bash's is ~/.bashrc, except on macOS,
# where it is the login file bash reads unless that file sources ~/.bashrc,
# and a line in a file that login shell never reads does not count.
# A commented-out line does not count as the line; an install after a yes
# finds the line and neither asks nor adds it again.
test_install_adds_the_shell_init_line_when_asked() {
    require_tool expect || return $?
    require_tool zsh || return $?
    local home="$TEST_TMPDIR/home-si-zsh" out
    mkdir -p "$home/zdot"
    printf 'ZDOTDIR=%s/zdot\n' "$home" > "$home/.zshenv"
    printf '%s\n%s' 'export FOO=1' '# eval "$(command cs -shell-init)"' > "$home/zdot/.zshrc"
    _install_answering_shell_init "$home" /bin/zsh y si-zsh || return 1
    { printf '%s\n%s\n' 'export FOO=1' '# eval "$(command cs -shell-init)"'; _shell_init_lines; } > "$TEST_TMPDIR/si-zsh.want"
    cmp -s "$TEST_TMPDIR/si-zsh.want" "$home/zdot/.zshrc" \
        || { echo "  FAIL: ZDOTDIR's .zshrc after a yes:"; cat "$home/zdot/.zshrc"; return 1; }
    assert_not_exists "$home/.zshrc" "with ZDOTDIR set in .zshenv, ~/.zshrc is not the file" || return 1
    grep -qxF '   · Added to ~/zdot/.zshrc. New shells load it; to load it in this one, run: source ~/zdot/.zshrc' "$TEST_TMPDIR/si-zsh.out" \
        || { echo "  FAIL: the install does not say where it added the line"; cat "$TEST_TMPDIR/si-zsh.out"; return 1; }
    _install_answering_shell_init "$home" /bin/zsh none si-zsh-again || return 1
    cmp -s "$TEST_TMPDIR/si-zsh.want" "$home/zdot/.zshrc" \
        || { echo "  FAIL: a second install changed the file:"; cat "$home/zdot/.zshrc"; return 1; }
    out=$(grep -F 'shell-init' "$TEST_TMPDIR/si-zsh-again.out" || true)
    assert_eq "" "$out" "a second install says nothing of the line" || return 1

    local case_name profile written
    if [ "$(uname -s)" = Darwin ]; then
        for case_name in none own sources elsewhere; do
            home="$TEST_TMPDIR/home-si-bash-$case_name"
            mkdir -p "$home"
            case "$case_name" in
                none) written="$home/.bash_profile" ;;
                own) printf 'export FOO=1\n' > "$home/.bash_profile"; written="$home/.bash_profile" ;;
                sources) printf '. ~/.bashrc\n' > "$home/.bash_profile"; written="$home/.bashrc" ;;
                # The line is in ~/.bashrc, which this login shell never reads.
                elsewhere)
                    printf 'export FOO=1\n' > "$home/.bash_profile"; written="$home/.bash_profile"
                    printf '%s\n' 'eval "$(command cs -shell-init)"' > "$home/.bashrc"
                    ;;
            esac
            profile=$(cat "$written" 2> /dev/null || true)
            _install_answering_shell_init "$home" /bin/bash y "si-bash-$case_name" || return 1
            { [ -z "$profile" ] || printf '%s\n' "$profile"; printf '\n'; _shell_init_lines; } > "$TEST_TMPDIR/si-bash.want"
            cmp -s "$TEST_TMPDIR/si-bash.want" "$written" \
                || { echo "  FAIL: macOS bash, $case_name: $written after a yes:"; cat "$written"; return 1; }
        done
        assert_not_exists "$TEST_TMPDIR/home-si-bash-own/.bashrc" "a login file that does not source ~/.bashrc takes the line" || return 1
    else
        home="$TEST_TMPDIR/home-si-bash"
        mkdir -p "$home"
        _install_answering_shell_init "$home" /bin/bash y si-bash || return 1
        { printf '\n'; _shell_init_lines; } > "$TEST_TMPDIR/si-bash.want"
        cmp -s "$TEST_TMPDIR/si-bash.want" "$home/.bashrc" \
            || { echo "  FAIL: ~/.bashrc after a yes:"; cat "$home/.bashrc"; return 1; }
    fi
}

# A no leaves the file as it was, is recorded, and says so; the next install
# on a terminal does not ask again and names the line to add by hand.
test_declining_the_shell_init_line_is_remembered() {
    require_tool expect || return $?
    local home="$TEST_TMPDIR/home-si-no"
    mkdir -p "$home"
    printf 'export FOO=1\n' > "$home/.zshrc"
    cp "$home/.zshrc" "$TEST_TMPDIR/si-no.want"
    # With no rg on PATH the ripgrep offer comes after this one, so the arm
    # that answers it is seen to fire.
    local staged="$TEST_TMPDIR/path-si-no"
    _stage_ripgrep_offer_path "$staged" || return 1
    PATH="$staged/pm:$staged/bin" _install_answering_shell_init "$home" /bin/zsh n si-no || return 1
    assert_file_exists "$home/config/cs/ripgrep-declined" "the ripgrep offer showed and took the no" || return 1
    cmp -s "$TEST_TMPDIR/si-no.want" "$home/.zshrc" \
        || { echo "  FAIL: a no changed ~/.zshrc:"; cat "$home/.zshrc"; return 1; }
    assert_file_exists "$home/config/cs/shell-init-declined" "the no is recorded" || return 1
    grep -qxF "   · Not added. You won't be asked again; to be asked, remove $home/config/cs/shell-init-declined and run cs -update." "$TEST_TMPDIR/si-no.out" \
        || { echo "  FAIL: the decline does not say it is remembered"; cat "$TEST_TMPDIR/si-no.out"; return 1; }
    _install_answering_shell_init "$home" /bin/zsh none si-no-again || return 1
    cmp -s "$TEST_TMPDIR/si-no.want" "$home/.zshrc" \
        || { echo "  FAIL: the next install changed ~/.zshrc:"; cat "$home/.zshrc"; return 1; }
    grep -qxF '   · Shell folder move: not added to ~/.zshrc (declined earlier). To add it, put this line there:' "$TEST_TMPDIR/si-no-again.out" \
        || { echo "  FAIL: the next install does not name the earlier no"; cat "$TEST_TMPDIR/si-no-again.out"; return 1; }
}

# With no terminal nobody can answer, so the install writes nothing and names
# the line and the file to add it to.
test_install_without_a_terminal_names_the_shell_init_line() {
    local home="$TEST_TMPDIR/home-si-notty" out rc=0
    mkdir -p "$home"
    out=$(env -u CLAUDE_CONFIG_DIR -u ZDOTDIR HOME="$home" XDG_CONFIG_HOME="$home/config" SHELL=/bin/bash \
        bash "$INSTALL_SH" < /dev/null 2>&1) || rc=$?
    assert_eq 0 "$rc" "the install completes" || { echo "$out"; return 1; }
    # shellcheck disable=SC2088  # the literal path is the value under test
    local file="~/.bashrc"
    # shellcheck disable=SC2088  # the literal path is the value under test
    [ "$(uname -s)" != Darwin ] || file="~/.bash_profile"
    assert_not_exists "$home/.bashrc" "nothing is written to ~/.bashrc" || return 1
    assert_not_exists "$home/.bash_profile" "nothing is written to ~/.bash_profile" || return 1
    assert_not_exists "$home/config/cs/shell-init-declined" "no answer is recorded" || return 1
    assert_eq "$(printf '%s\n' "   ▲ To have cs <name> move this shell into the session's folder, add to $file:" '       eval "$(command cs -shell-init)"')" \
        "$(printf '%s\n' "$out" | grep -A1 -F 'To have cs <name> move this shell')" "the hint names the file and the line" || return 1
}

run_test test_install_adds_the_shell_init_line_when_asked
run_test test_declining_the_shell_init_line_is_remembered
run_test test_install_without_a_terminal_names_the_shell_init_line
report_results
