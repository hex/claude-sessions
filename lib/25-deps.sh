# ABOUTME: Dependency checks (the claude or codex binary) and session-name validation.
# ABOUTME: Rejects unsafe names before any filesystem work.

# The command word of CLAUDE_CODE_BIN. Every launch site expands the value
# unquoted, so it splits on IFS (spaces, tabs, newlines); this splits the same
# way, without expanding globs.
_claude_bin_word() {
    local glob_was_off=""
    case $- in *f*) glob_was_off=1 ;; esac
    set -f
    # shellcheck disable=SC2086
    set -- $CLAUDE_CODE_BIN
    [ -n "$glob_was_off" ] || set +f
    printf '%s' "${1:-}"
}

check_dependencies() {  # [codex]
    local missing=()

    if [ -n "${1:-}" ]; then
        command -v codex >/dev/null 2>&1 || missing+=("codex")
    else
        local word
        word=$(_claude_bin_word)
        case "$word" in
            ''|-*) error "CLAUDE_CODE_BIN must start with a command: '$CLAUDE_CODE_BIN'" ;;
        esac
        command -v "$word" >/dev/null 2>&1 || missing+=("claude-code")
    fi

    if [ ${#missing[@]} -gt 0 ]; then
        error "Missing required dependencies: ${missing[*]}"
    fi
}

# Refuses the name Claude Code shows for a feature session (cs_claude_name)
# typed into cs, naming the one cs takes. Every entry that takes a session
# name from the command line runs this, so a user who read `base+feature` in
# Claude Code learns the `@` form here and nothing is created or removed.
cs_refuse_claude_name() {  # name
    case "$1" in
        *+*) error "$1 is the name Claude Code shows for feature session ${1//+/@}; cs takes ${1//+/@}" ;;
    esac
}

# Validate session name
validate_session_name() {
    local name="$1"

    if [ -z "$name" ]; then
        error "Session name cannot be empty"
    fi

    case "$name" in
        .|..) error "Session name cannot be '.' or '..'" ;;
        # cs keeps its own staging dirs at the sessions root under dot names
        # (.spawn/, .usage/); `cs .spawn` would migrate one into a session.
        .*) error "Session name cannot start with a dot" ;;
        # `cs <name>` reads a leading hyphen as a verb: a session named
        # -uninstall would run that verb rather than open, and -rm would reach
        # remove_session.
        -*) error "Session name cannot start with a hyphen" ;;
    esac
    cs_refuse_claude_name "$name"

    if ! [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]]; then
        error "Session name must contain only alphanumeric characters, hyphens, underscores, and dots"
    fi
}

# Validate a name used to REFER to an existing session, where the only concern
# is that "$SESSIONS_ROOT/$name" stays inside SESSIONS_ROOT. Deliberately looser
# than validate_session_name, which is the whitelist for names cs CREATES:
# worktree sessions are named <base>@<task> and that function admits no @, so
# borrowing it here would refuse every worktree session. Backslash counts as a
# separator too; nothing cs creates contains either.
validate_session_ref() {  # name
    case "${1:-}" in
        '') error "Session name cannot be empty" ;;
        .|..) error "Session name cannot be '.' or '..'" ;;
        *$'\n'*) error "Session name cannot contain a newline" ;;
        */*|*\\*) error "Session name cannot contain a path separator: $1" ;;
    esac
    cs_refuse_claude_name "$1"
}

# Split a worktree session name <base>@<task> into CS_WT_BASE / CS_WT_TASK.
# Returns 1 for plain names (no @). Errors out when either half is invalid.
# @ is safe as a separator: validate_session_name has never admitted it, so
# no existing session name can contain one.
