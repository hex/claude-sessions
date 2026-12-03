#!/usr/bin/env bash
# ABOUTME: Tests cs -launch-dir, the folder a launch would open read through cs's own argument
# ABOUTME: parsing, and the function cs -shell-init prints, loaded in zsh and in bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

# A claude that leaves a marker, so a test can tell -launch-dir opened nothing.
_claude_marker_stub() {
    local stub="$TEST_TMPDIR/claude"
    printf '#!/bin/sh\ntouch %q\n' "$TEST_TMPDIR/claude-ran" > "$stub"
    chmod +x "$stub"
    printf '%s\n' "$stub"
}

_make_session() {  # name
    mkdir -p "$CS_SESSIONS_ROOT/$1/.cs"
}

# stdout and exit status of cs -launch-dir <args>, stderr dropped as the
# function drops it: "<status>|<stdout>".
_launch_dir() {  # args...
    local out rc=0
    out=$(CLAUDE_CODE_BIN="$(_claude_marker_stub)" "$CS_BIN" -launch-dir "$@" 2>/dev/null) || rc=$?
    printf '%s|%s' "$rc" "$out"
}

test_launch_dir_prints_an_existing_sessions_folder_and_opens_nothing() {
    _make_session alpha
    local want="0|$CS_SESSIONS_ROOT/alpha"
    assert_eq "$want" "$(_launch_dir alpha)" "cs -launch-dir alpha" || return 1
    assert_eq "$want" "$(_launch_dir alpha --resume)" "with --resume" || return 1
    assert_eq "$want" "$(_launch_dir alpha --force)" "with --force" || return 1
    assert_eq "$want" "$(_launch_dir -- alpha)" "after a leading --" || return 1
    assert_eq "$want" "$(_launch_dir alpha -- --resume)" "with -- between the name and its flags" || return 1
    assert_not_exists "$TEST_TMPDIR/claude-ran" "claude never starts" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/alpha/.cs/local" "the session is not opened or locked" || return 1
}

# An adopted session is a link into its project; claude starts in the project.
test_launch_dir_follows_an_adopted_sessions_link() {
    local project="$TEST_TMPDIR/projects/app"
    mkdir -p "$project/.cs"
    ln -s "$project" "$CS_SESSIONS_ROOT/app"
    assert_eq "0|$(cd -- "$project" && pwd -P)" "$(_launch_dir app)" "the link's target" || return 1
}

test_launch_dir_prints_an_existing_feature_and_the_base_it_finishes_into() {
    _make_session base
    _make_session "base@fix"
    assert_eq "0|$CS_SESSIONS_ROOT/base@fix" "$(_launch_dir base@fix)" "an existing feature's own folder" || return 1
    assert_eq "0|" "$(_launch_dir base@other)" "a feature not created yet" || return 1
    assert_eq "0|$CS_SESSIONS_ROOT/base" "$(_launch_dir base -finish fix)" "-finish opens the base" || return 1
}

# On a volume that ignores letter case the launch opens the on-disk name.
test_launch_dir_prints_the_on_disk_name_of_a_case_variant() {
    _make_session alpha
    if [ ! -d "$CS_SESSIONS_ROOT/ALPHA" ]; then
        echo "    SKIP: this volume tells letter case apart"
        return 77
    fi
    assert_eq "0|$CS_SESSIONS_ROOT/alpha" "$(_launch_dir ALPHA)" "the on-disk name" || return 1
}

test_launch_dir_prints_the_session_you_stand_in_for_dot() {
    _make_session alpha
    local got
    got=$(cd -- "$CS_SESSIONS_ROOT/alpha" && _launch_dir .)
    assert_eq "0|$CS_SESSIONS_ROOT/alpha" "$got" "cs -launch-dir ." || return 1
}

# Everything that is not a launch of an existing session in this terminal.
test_launch_dir_prints_nothing_for_what_opens_no_session_here() {
    _make_session alpha
    mkdir -p "$CS_SESSIONS_ROOT/notes"
    assert_eq "0|" "$(_launch_dir)" "no arguments: the picker" || return 1
    assert_eq "0|" "$(_launch_dir -list)" "a global verb" || return 1
    assert_eq "0|" "$(_launch_dir newname)" "a name with no session yet" || return 1
    assert_eq "0|" "$(_launch_dir notes)" "a folder under the root that is not a session" || return 1
    assert_eq "0|" "$(_launch_dir alpha -secrets list)" "a session verb" || return 1
    assert_eq "0|" "$(_launch_dir alpha -queue --help)" "a session verb's help" || return 1
    assert_eq "0|" "$(_launch_dir alpha --remote)" "--remote serves the session" || return 1
    assert_eq "0|" "$(_launch_dir alpha --resume --remote)" "--remote after a launch flag" || return 1
    assert_eq "0|" "$(_launch_dir alpha --bogus)" "a flag cs does not know" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/newname" "no session is created" || return 1
}

# A name the launch refuses fails here too, and prints no folder.
test_launch_dir_fails_on_a_name_the_launch_refuses() {
    local got
    got=$(_launch_dir ..)
    assert_eq "|" "${got#[1-9]}" "cs -launch-dir .. exits non-zero with no folder (got $got)" || return 1
    got=$(_launch_dir .spawn)
    assert_eq "|" "${got#[1-9]}" "cs -launch-dir .spawn exits non-zero with no folder (got $got)" || return 1
}

# The help prints the eval line as text: an unquoted heredoc would run it.
test_shell_init_help_prints_the_eval_line() {
    local out rc=0
    out=$("$CS_BIN" -shell-init --help 2>&1) || rc=$?
    assert_eq "0" "$rc" "cs -shell-init --help exits 0" || return 1
    assert_eq 'Usage:
  -shell-init         Print the shell function that moves your shell into the folder of the session cs <name> opens (cs -update in a terminal offers to add eval "$(command cs -shell-init)" to the startup file your shell reads)' "$out" "the help line, eval text and all" || return 1
}

test_shell_init_refuses_arguments() {
    local out rc=0
    out=$("$CS_BIN" -shell-init zsh 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -shell-init zsh exits 1" || return 1
    assert_output_contains "$out" 'Usage: cs -shell-init (takes no arguments' "names the usage" || return 1
}

# A cs on PATH that hands -shell-init, -launch-dir and -pick to the real cs
# and stands in for a launch: it prints the folder it was started in (and,
# with STUB_SHOW_ARGS, its arguments and whether the picker asked), creates
# the session named in MAKE_SESSION and exits with STUB_EXIT. Beside it, a
# picker that answers TUI_ANSWER, one word per line, or nothing when empty,
# and exits with TUI_EXIT.
_cs_stub_dir() {
    local dir="$TEST_TMPDIR/stub-bin"
    mkdir -p "$dir"
    cat > "$dir/cs" <<EOF
#!/bin/sh
case "\$1" in
    -shell-init|-launch-dir|-pick) exec $(printf '%q' "$CS_BIN") "\$@" ;;
esac
echo "LAUNCHED_IN=\$(pwd -P)"
[ -z "\$STUB_SHOW_ARGS" ] || { echo "ARGS=\$*"; echo "CONFIRMED=\${_CS_CREATE_CONFIRMED:-}"; }
[ -z "\$MAKE_SESSION" ] || mkdir -p "\$CS_SESSIONS_ROOT/\$MAKE_SESSION/.cs"
exit "\${STUB_EXIT:-0}"
EOF
    cat > "$dir/cs-tui" <<'EOF'
#!/bin/sh
[ -z "$TUI_ANSWER" ] || printf '%b\n' "$TUI_ANSWER"
exit "${TUI_EXIT:-0}"
EOF
    chmod +x "$dir/cs" "$dir/cs-tui"
    printf '%s\n' "$dir"
}

# The shell code each run loads the function with; see _run_function.
FUNCTION_SCRIPT='eval "${SETUP_CODE:-}"
eval "$(command cs -shell-init)" || exit 98
cd -- "${PREV:-$1}" && cd -- "$1" || exit 99
shift
eval '"'"'cs "$@"'"'"' && rc=0 || rc=$?
echo "AFTER=$(pwd -P)"
echo "OLD=$OLDPWD"
echo "RC=$rc"'

# Loads the printed function in <shell> after SETUP_CODE, runs cs <args>
# from <start> (entered from PREV when set), and prints the launch folder, the
# folder after, the shell's previous folder and the function's status. The
# call to cs is parsed when it runs, as a typed one is: zsh -c parses its
# whole string first, before SETUP_CODE's alias exists.
_run_function() {  # shell start args...
    local shell="$1" start="$2" stub
    shift 2
    stub=$(_cs_stub_dir)
    case "$shell" in
        zsh) PATH="$stub:$PATH" zsh -f -c "$FUNCTION_SCRIPT" zsh "$start" "$@" ;;
        *) PATH="$stub:$PATH" "$shell" --norc --noprofile -c "$FUNCTION_SCRIPT" bash "$start" "$@" ;;
    esac
}

# The same on a terminal, where bare cs opens the picker: only the lines the
# stub and the script print, without the terminal's carriage returns or what
# script(1) writes before the first of them on the same line. The script runs
# from a file: util-linux script(1) takes the command as one string, which
# _pty_run joins from its arguments, so a multi-line -c argument would be
# split apart again by the shell that runs it.
_run_function_on_a_terminal() {  # shell start
    local shell="$1" start="$2" stub script="$TEST_TMPDIR/function-on-a-terminal.sh"
    stub=$(_cs_stub_dir)
    printf '%s\n' "$FUNCTION_SCRIPT" > "$script"
    case "$shell" in
        zsh) PATH="$stub:$PATH" CS_TERM_THEME=light _pty_run zsh -f "$script" "$start" ;;
        *) PATH="$stub:$PATH" CS_TERM_THEME=light _pty_run "$shell" --norc --noprofile "$script" "$start" ;;
    esac | tr -d '\r' | grep -oE '(LAUNCHED_IN|ARGS|CONFIRMED|AFTER|OLD|RC)=.*'
}

_function_moves_the_shell_in() {  # shell
    local shell="$1" start="$TEST_TMPDIR/elsewhere" root out
    mkdir -p "$start"
    start=$(cd -- "$start" && pwd -P)
    _make_session alpha
    root=$(cd -- "$CS_SESSIONS_ROOT" && pwd -P)

    out=$(_run_function "$shell" "$start" alpha)
    assert_eq "LAUNCHED_IN=$root/alpha
AFTER=$root/alpha
OLD=$start
RC=0" "$out" "$shell: an existing session moves the shell before the launch" || return 1

    out=$(MAKE_SESSION=beta _run_function "$shell" "$start" beta)
    assert_eq "LAUNCHED_IN=$start
AFTER=$root/beta
OLD=$start
RC=0" "$out" "$shell: a session the run created is reached after it exits" || return 1

    out=$(STUB_EXIT=3 _run_function "$shell" "$start" alpha -secrets list)
    assert_eq "LAUNCHED_IN=$start
AFTER=$start
OLD=$start
RC=3" "$out" "$shell: a verb does not move the shell, and cs's status comes back" || return 1

    # Already in the session's folder: no cd, so cd - still goes back.
    out=$(PREV="$start" _run_function "$shell" "$root/alpha" alpha)
    assert_eq "LAUNCHED_IN=$root/alpha
AFTER=$root/alpha
OLD=$start
RC=0" "$out" "$shell: a shell already in the folder keeps its previous folder" || return 1

    # A relative root is read against the shell's folder, so the shell stays.
    ln -s "$root" "$start/rel"
    out=$(CS_SESSIONS_ROOT=rel _run_function "$shell" "$start" alpha)
    assert_eq "LAUNCHED_IN=$start
AFTER=$start
OLD=$start
RC=0" "$out" "$shell: a relative CS_SESSIONS_ROOT does not move the shell" || return 1
}

# An alias named cs does not stop the eval from defining the function, and
# the alias still wins when cs is typed: the user's own choice.
_function_loads_under_an_alias_in() {  # shell
    local shell="$1" start="$TEST_TMPDIR/elsewhere" out
    mkdir -p "$start"
    start=$(cd -- "$start" && pwd -P)
    local setup="alias cs='echo ALIASED'"
    # bash expands aliases off a terminal only when asked to.
    [ "$shell" = zsh ] || setup="shopt -s expand_aliases; $setup"
    out=$(SETUP_CODE="$setup" _run_function "$shell" "$start" alpha 2>&1)
    assert_eq "ALIASED alpha
AFTER=$start
OLD=$start
RC=0" "$out" "$shell: the eval succeeds and the alias answers" || return 1
}

# Bare cs on a terminal opens the picker's choice the same way: the shell
# moves before the launch, which is told the picker already asked. Off a
# terminal bare cs is cs's own, and no picker opens.
_function_opens_the_pickers_choice_in() {  # shell
    local shell="$1" start="$TEST_TMPDIR/elsewhere" root out
    mkdir -p "$start"
    start=$(cd -- "$start" && pwd -P)
    _make_session alpha
    root=$(cd -- "$CS_SESSIONS_ROOT" && pwd -P)

    out=$(TUI_ANSWER='alpha\n--force' STUB_SHOW_ARGS=1 _run_function_on_a_terminal "$shell" "$start")
    assert_eq "LAUNCHED_IN=$root/alpha
ARGS=alpha --force
CONFIRMED=1
AFTER=$root/alpha
OLD=$start
RC=0" "$out" "$shell: the picked session opens with its words, the shell moved first" || return 1

    out=$(TUI_ANSWER='' STUB_SHOW_ARGS=1 _run_function_on_a_terminal "$shell" "$start")
    assert_eq "AFTER=$start
OLD=$start
RC=0" "$out" "$shell: quitting the picker opens nothing and leaves the shell" || return 1

    out=$(TUI_ANSWER='alpha' TUI_EXIT=3 STUB_SHOW_ARGS=1 _run_function_on_a_terminal "$shell" "$start")
    assert_eq "AFTER=$start
OLD=$start
RC=3" "$out" "$shell: a picker that fails opens nothing, and its status comes back" || return 1

    out=$(TUI_ANSWER='alpha' STUB_SHOW_ARGS=1 _run_function "$shell" "$start")
    assert_eq "LAUNCHED_IN=$start
ARGS=
CONFIRMED=
AFTER=$start
OLD=$start
RC=0" "$out" "$shell: off a terminal bare cs runs as it is" || return 1
}

test_shell_init_function_opens_the_pickers_choice_in_zsh() {
    require_tool zsh || return $?
    _function_opens_the_pickers_choice_in zsh
}

test_shell_init_function_opens_the_pickers_choice_in_bash_3_2() {
    [ -x /bin/bash ] || { echo "    SKIP: no /bin/bash"; return 77; }
    _function_opens_the_pickers_choice_in /bin/bash
}

test_shell_init_function_moves_the_shell_in_zsh() {
    require_tool zsh || return $?
    _function_moves_the_shell_in zsh
}

test_shell_init_function_moves_the_shell_in_bash_3_2() {
    [ -x /bin/bash ] || { echo "    SKIP: no /bin/bash"; return 77; }
    _function_moves_the_shell_in /bin/bash
}

test_shell_init_function_loads_under_an_alias_in_zsh() {
    require_tool zsh || return $?
    _function_loads_under_an_alias_in zsh
}

test_shell_init_function_loads_under_an_alias_in_bash_3_2() {
    [ -x /bin/bash ] || { echo "    SKIP: no /bin/bash"; return 77; }
    _function_loads_under_an_alias_in /bin/bash
}

# zsh's ERR_RETURN ends a function at the first failing command; a name
# -launch-dir refuses must still reach cs, which says why.
test_shell_init_function_runs_cs_under_zsh_err_return() {
    require_tool zsh || return $?
    local start="$TEST_TMPDIR/elsewhere" out
    mkdir -p "$start"
    start=$(cd -- "$start" && pwd -P)
    out=$(SETUP_CODE="setopt ERR_RETURN" _run_function zsh "$start" ..)
    assert_eq "LAUNCHED_IN=$start
AFTER=$start
OLD=$start
RC=0" "$out" "cs runs and the shell stays" || return 1
}

run_test test_launch_dir_prints_an_existing_sessions_folder_and_opens_nothing
run_test test_launch_dir_follows_an_adopted_sessions_link
run_test test_launch_dir_prints_an_existing_feature_and_the_base_it_finishes_into
run_test test_launch_dir_prints_the_on_disk_name_of_a_case_variant
run_test test_launch_dir_prints_the_session_you_stand_in_for_dot
run_test test_launch_dir_prints_nothing_for_what_opens_no_session_here
run_test test_launch_dir_fails_on_a_name_the_launch_refuses
run_test test_shell_init_help_prints_the_eval_line
run_test test_shell_init_refuses_arguments
run_test test_shell_init_function_moves_the_shell_in_zsh
run_test test_shell_init_function_moves_the_shell_in_bash_3_2
run_test test_shell_init_function_loads_under_an_alias_in_zsh
run_test test_shell_init_function_loads_under_an_alias_in_bash_3_2
run_test test_shell_init_function_runs_cs_under_zsh_err_return
run_test test_shell_init_function_opens_the_pickers_choice_in_zsh
run_test test_shell_init_function_opens_the_pickers_choice_in_bash_3_2

report_results
