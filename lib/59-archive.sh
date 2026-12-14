# ABOUTME: cs -archive / cs -unarchive: the tracked .cs/archived marker that
# ABOUTME: hides finished sessions from default listings until reopened.

# Resolve a session name for the archive verbs. Sets ARCHIVE_DIR (real path,
# adopted-session symlinks followed) and ARCHIVE_MARKER; errors on an unknown
# session. Called directly, never in command substitution — error must exit
# the caller, not a subshell.
_archive_resolve() {  # name
    validate_session_ref "${1:-}"
    ARCHIVE_DIR="$SESSIONS_ROOT/$1"
    if [ ! -d "$ARCHIVE_DIR" ] && [ ! -L "$ARCHIVE_DIR" ]; then
        error "No such session: $1"
    fi
    [ -L "$ARCHIVE_DIR" ] && ARCHIVE_DIR="$(_resolve_symlink_dir "$ARCHIVE_DIR")"
    ARCHIVE_MARKER="$ARCHIVE_DIR/.cs/archived"
}

# True when a session directory carries the archived marker. Presence is the
# whole state; the file's content is advisory.
_session_is_archived() {  # session_dir
    [ -f "$1/.cs/archived" ]
}

run_archive() {
    local force="" arg name live_pid
    local names
    names=()
    for arg in "$@"; do
        case "$arg" in
            --force|-f) force="true" ;;
            -*) error "Unknown archive option: $arg. Usage: cs -archive <name>... [--force]" ;;
            *)
                [ -n "$arg" ] || error "Usage: cs -archive <name>... [--force] (empty session name)"
                validate_session_ref "$arg"
                names+=("$(_on_disk_session_name "$arg")") ;;
        esac
    done
    [ "${#names[@]}" -ge 1 ] || error "Usage: cs -archive <name>... [--force]"
    # Before any marker is written: a live session of another conversation's
    # user, or a base with a live feature when the caller is not that base,
    # stops the whole run.
    # One already archived is left alone below.
    for name in "${names[@]}"; do
        [ -f "$SESSIONS_ROOT/$name/.cs/archived" ] && continue
        _refuse_live_other_session "$name" "$SESSIONS_ROOT/$name/.cs" archive
        _refuse_base_with_live_feature "$name" archive
    done
    for name in "${names[@]}"; do
        _archive_resolve "$name"
        if [ -f "$ARCHIVE_MARKER" ]; then
            info "Already archived: $name"
            continue
        fi
        if [ -z "$force" ]; then
            live_pid=$(live_lock_pid "$ARCHIVE_DIR/.cs")
            [ -z "$live_pid" ] || error "Session '$name' is live (pid $live_pid); use --force to archive anyway"
        fi
        printf 'archived: %s by %s\n' "$(date +%Y-%m-%d)" "$(cs_actor_slug)" > "$ARCHIVE_MARKER"
        info "Archived: $name (opening it restores it; or run 'cs -unarchive $name')"
    done
}

run_unarchive() {
    local arg name
    local names
    names=()
    for arg in "$@"; do
        case "$arg" in
            -*) error "Unknown unarchive option: $arg. Usage: cs -unarchive <name>..." ;;
            *)
                [ -n "$arg" ] || error "Usage: cs -unarchive <name>... (empty session name)"
                validate_session_ref "$arg"
                names+=("$(_on_disk_session_name "$arg")") ;;
        esac
    done
    [ "${#names[@]}" -ge 1 ] || error "Usage: cs -unarchive <name>..."
    for name in "${names[@]}"; do
        _archive_resolve "$name"
        if [ ! -f "$ARCHIVE_MARKER" ]; then
            info "Not archived: $name"
            continue
        fi
        rm -f "$ARCHIVE_MARKER"
        info "Unarchived: $name"
    done
}

# One dimmed line noting how many archived sessions the default listing hid.
_list_archived_trailer() {  # count
    [ "$1" -gt 0 ] || return 0
    echo -e "${COMMENT}$1 archived (cs -list --archived)${NC}"
}
