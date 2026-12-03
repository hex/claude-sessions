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

test_shell_init_refuses_arguments() {
    local out rc=0
    out=$("$CS_BIN" -shell-init zsh 2>&1) || rc=$?
    assert_eq "1" "$rc" "cs -shell-init zsh exits 1" || return 1
    assert_output_contains "$out" 'Usage: cs -shell-init (takes no arguments' "names the usage" || return 1
}

# A cs on PATH that hands -shell-init and -launch-dir to the real cs and
# stands in for a launch: it prints the folder it was started in, creates
# the session named in MAKE_SESSION and exits with STUB_EXIT.
_cs_stub_dir() {
    local dir="$TEST_TMPDIR/stub-bin"
    mkdir -p "$dir"
    cat > "$dir/cs" <<EOF
#!/bin/sh
case "\$1" in
    -shell-init|-launch-dir) exec $(printf '%q' "$CS_BIN") "\$@" ;;
esac
echo "LAUNCHED_IN=\$(pwd -P)"
[ -z "\$MAKE_SESSION" ] || mkdir -p "\$CS_SESSIONS_ROOT/\$MAKE_SESSION/.cs"
exit "\${STUB_EXIT:-0}"
EOF
    chmod +x "$dir/cs"
    printf '%s\n' "$dir"
}

# Loads the printed function in <shell>, runs cs <args> from <start>, and
# prints the launch folder, the folder after and the function's status.
_run_function() {  # shell start args...
    local shell="$1" start="$2" stub
    shift 2
    stub=$(_cs_stub_dir)
    local script='eval "$(command cs -shell-init)"; cd -- "$1" || exit 99; shift; cs "$@"; rc=$?; echo "AFTER=$(pwd -P)"; echo "RC=$rc"'
    case "$shell" in
        zsh) PATH="$stub:$PATH" zsh -f -c "$script" zsh "$start" "$@" ;;
        *) PATH="$stub:$PATH" "$shell" --norc --noprofile -c "$script" bash "$start" "$@" ;;
    esac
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
RC=0" "$out" "$shell: an existing session moves the shell before the launch" || return 1

    out=$(MAKE_SESSION=beta _run_function "$shell" "$start" beta)
    assert_eq "LAUNCHED_IN=$start
AFTER=$root/beta
RC=0" "$out" "$shell: a session the run created is reached after it exits" || return 1

    out=$(STUB_EXIT=3 _run_function "$shell" "$start" alpha -secrets list)
    assert_eq "LAUNCHED_IN=$start
AFTER=$start
RC=3" "$out" "$shell: a verb does not move the shell, and cs's status comes back" || return 1
}

test_shell_init_function_moves_the_shell_in_zsh() {
    require_tool zsh || return $?
    _function_moves_the_shell_in zsh
}

test_shell_init_function_moves_the_shell_in_bash_3_2() {
    [ -x /bin/bash ] || { echo "    SKIP: no /bin/bash"; return 77; }
    _function_moves_the_shell_in /bin/bash
}

run_test test_launch_dir_prints_an_existing_sessions_folder_and_opens_nothing
run_test test_launch_dir_follows_an_adopted_sessions_link
run_test test_launch_dir_prints_an_existing_feature_and_the_base_it_finishes_into
run_test test_launch_dir_prints_the_on_disk_name_of_a_case_variant
run_test test_launch_dir_prints_the_session_you_stand_in_for_dot
run_test test_launch_dir_prints_nothing_for_what_opens_no_session_here
run_test test_launch_dir_fails_on_a_name_the_launch_refuses
run_test test_shell_init_refuses_arguments
run_test test_shell_init_function_moves_the_shell_in_zsh
run_test test_shell_init_function_moves_the_shell_in_bash_3_2

report_results
