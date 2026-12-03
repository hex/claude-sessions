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

# A program cannot move the shell that started it, so cs hands that shell a
# function to load: eval "$(command cs -shell-init)" in ~/.zshrc or ~/.bashrc.
# The function asks cs -launch-dir where a launch would open, before claude
# starts (a terminal opens a new pane or tab in its shell's folder, not in
# claude's) and again after it exits (a session the run created). The body
# runs the same in zsh and bash.
cmd_shell_init() {
    [ $# -eq 0 ] || error "Usage: cs -shell-init (takes no arguments; add eval \"\$(command cs -shell-init)\" to ~/.zshrc or ~/.bashrc)"
    cat <<'EOF'
# cs shell integration, from cs -shell-init: cs <name> moves this shell into
# the session's folder before claude starts and after it exits.
cs() {
    local dir rc
    dir=$(command cs -launch-dir "$@" 2>/dev/null)
    if [ -n "$dir" ] && ! [ "$PWD" -ef "$dir" ]; then
        builtin cd -- "$dir"
    fi
    command cs "$@"
    rc=$?
    dir=$(command cs -launch-dir "$@" 2>/dev/null)
    if [ -n "$dir" ] && ! [ "$PWD" -ef "$dir" ]; then
        builtin cd -- "$dir"
    fi
    return "$rc"
}
EOF
}
