# ABOUTME: cs -shell-init, the shell function that moves an interactive shell into the
# ABOUTME: folder cs opens a session in, and the launch folder its hidden cs -launch-dir prints.

# The folder claude starts in when cs opens the session at <session_dir>, an
# adopted session's link followed; nothing when no session is there yet.
_print_launch_dir() {  # session_dir
    is_session_dir "$1" || return 0
    if [ -L "$1" ]; then
        _resolve_symlink_dir "$1"
    else
        printf '%s\n' "$1"
    fi
}

# cs -pick (hidden: asked by the function cs -shell-init prints): run the
# picker and print its answer, the one run_tui reads, instead of opening it:
# the session on the first line, then one word of its arguments per line, and
# nothing when the user quits. The function moves the shell into that
# session's folder before it opens it. With no picker installed, the help bare
# cs shows instead goes to stderr and nothing is printed.
cmd_pick() {
    local tui_bin
    if ! tui_bin="$(_tui_bin)"; then
        show_help >&2
        return 0
    fi
    # As run_tui: the picker gets the terminal's light or dark palette.
    _export_term_theme
    CS_TERM_THEME="${CS_TERM_THEME:-}" CS_VERSION="$VERSION" CS_BIN="$0" "$tui_bin"
}

# A program cannot move the shell that started it, so cs hands that shell a
# function to load: eval "$(command cs -shell-init)" in the startup file the
# shell reads, which the installer offers to add.
# The function asks cs -launch-dir where a launch would open, before claude
# starts (a terminal opens a new pane or tab in its shell's folder, not in
# claude's) and again after it exits (a session the run created). Bare cs on
# a terminal asks cs -pick for the picker's answer and opens it the same way,
# telling cs the picker already asked before naming a new session. The body
# runs the same in zsh and bash. Defined with `function cs`, which no alias
# named cs rewrites as the eval reads it; a relative CS_SESSIONS_ROOT is read
# against the shell's folder, so the move would change which root cs opens,
# and the function then only runs cs. Every status is caught, so zsh's
# ERR_RETURN never ends the function before cs runs or the shell moves.
cmd_shell_init() {
    [ $# -eq 0 ] || error "Usage: cs -shell-init (takes no arguments; cs -update in a terminal offers to add eval \"\$(command cs -shell-init)\" to the startup file your shell reads)"
    cat <<'EOF'
# cs shell integration, from cs -shell-init: cs <name> moves this shell into
# the session's folder before claude starts and after it exits.
function cs {
    local dir rc choice line confirmed=""
    case "${CS_SESSIONS_ROOT:-/}" in
        /*) ;;
        *) command cs "$@"; return ;;
    esac
    if [ $# -eq 0 ] && [ -t 1 ]; then
        choice=$(command cs -pick) || return
        [ -n "$choice" ] || return 0
        while IFS= read -r line; do
            [ -z "$line" ] || set -- "$@" "$line"
        done <<CS_PICK
$choice
CS_PICK
        confirmed=1
    fi
    dir=$(command cs -launch-dir "$@" 2>/dev/null) || dir=""
    if [ -n "$dir" ] && ! [ "$PWD" -ef "$dir" ]; then
        builtin cd -- "$dir" || :
    fi
    _CS_CREATE_CONFIRMED=$confirmed command cs "$@" && rc=0 || rc=$?
    dir=$(command cs -launch-dir "$@" 2>/dev/null) || dir=""
    if [ -n "$dir" ] && ! [ "$PWD" -ef "$dir" ]; then
        builtin cd -- "$dir" || :
    fi
    return "$rc"
}
EOF
}
