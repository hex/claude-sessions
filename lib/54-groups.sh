# ABOUTME: Linked groups: a base session's roster of member sessions, whose folders its claude
# ABOUTME: is given with --add-dir, and the consent each member gave to be spawned by it.

# Captured functions here print and return codes and never warn or exit; the
# caller does.

# The group's own name and folder, from the environment of the session the
# hidden verb runs in: a base session. Sets _GROUP_NAME and _GROUP_DIR.
_group_require_current() {
    local name="${CLAUDE_SESSION_NAME:-}"
    [ -n "$name" ] || error "cs -group runs inside the group's own session; CLAUDE_SESSION_NAME is not set"
    case "$name" in
        *@*) error "cs -group: $name is a feature; a group is a base session" ;;
    esac
    ( validate_session_name "$name" ) > /dev/null 2>&1 \
        || error "cs -group: CLAUDE_SESSION_NAME is not a session name: $name"
    is_session_dir "$SESSIONS_ROOT/$name" || error "cs -group: $name is not a session"
    _GROUP_NAME="$name"
    _GROUP_DIR="$SESSIONS_ROOT/$name"
}

# cs -group add <member> --consent yes|no
# cs -group rm <member>
# cs -group list --porcelain   "<member>\037<yes|no>\037<attached, or not attached: why>"
# Hidden: the user-only /group skill runs it inside the group's session.
run_group() {
    local verb="${1:-}"
    [ $# -gt 0 ] && shift
    case "$verb" in
        add) _group_require_current; _group_add "$@" ;;
        rm) _group_require_current; _group_rm "$@" ;;
        list) _group_require_current; _group_list "$@" ;;
        *) error "Usage: cs -group add <member> --consent yes|no | rm <member> | list --porcelain" ;;
    esac
}

# The member names of the group whose folder is <group dir>, one per line, as
# its roster holds them. rc 1 when it has no roster or the roster is empty.
_group_members() {  # group dir
    local roster="$1/.cs/local/group/members" line any=""
    [ -f "$roster" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        printf '%s\n' "$line"
        any=1
    done < "$roster"
    [ -n "$any" ]
}

# True when the consent file of <group> names <member>: the member's user
# said yes, at /group add, to the group spawning it with a job.
_group_consents() {  # group, member
    local file="$SESSIONS_ROOT/.groups/consent/$1" line
    [ -f "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ "$line" != "$2" ] || return 0
    done < "$file"
    return 1
}

# The folder a member's claude is given: the physical folder its
# sessions-root entry leads to (cd -P). rc 1 prints why it cannot be given:
# its name, a folder that is gone, no session there, a locked vault, or a
# path Claude Code would read as a pattern ([, ], *, ?) or that holds a line
# break.
_group_member_folder() {  # member
    local m="$1" dir phys sub
    case "$m" in
        *@* | */* | . | ..) printf 'its name is not a base session name\n'; return 1 ;;
    esac
    ( validate_session_name "$m" ) > /dev/null 2>&1 \
        || { printf 'its name is not a base session name\n'; return 1; }
    dir="$SESSIONS_ROOT/$m"
    [ -e "$dir" ] || { printf 'its folder is gone\n'; return 1; }
    is_session_dir "$dir" || { printf 'it is not a session\n'; return 1; }
    if _unattended_session_encrypted "$dir"; then
        for sub in $CS_VAULT_LINKS; do
            if [ -L "$dir/.cs/$sub" ] && [ ! -e "$dir/.cs/$sub" ]; then
                printf 'its vault is locked\n'
                return 1
            fi
        done
    fi
    phys=$(cd -P -- "$dir" 2>/dev/null && pwd -P && printf x) || { printf 'cs cannot read its folder\n'; return 1; }
    phys="${phys%?x}"
    case "$phys" in
        *[][*?]* | *$'\n'*) printf 'its path holds [, ], *, ? or a line break\n'; return 1 ;;
    esac
    printf '%s\n' "$phys"
}

# Called by _claude_launch_args for every start: a base session with a roster
# gets one --add-dir=<folder> token per member it can attach, appended to
# _CS_CLAUDE_ARGS after the rails and before the site's arguments, each
# folder in the = form so the prompt after the options is never read as one
# more folder. A member left out is named on one line, once per process (the
# resume that fails starts claude a second time). Anything else attaches
# nothing.
_GROUP_ATTACH_NAMED=""
_group_attach_args() {  # session name
    local name="$1" members m out
    case "$name" in
        *@*) return 0 ;;
    esac
    members=$(_group_members "$SESSIONS_ROOT/$name") || return 0
    while IFS= read -r m; do
        if out=$(_group_member_folder "$m"); then
            _CS_CLAUDE_ARGS+=("--add-dir=$out")
        elif [ -z "$_GROUP_ATTACH_NAMED" ]; then
            warn "$name: member $m is not attached: $out. Remove it with /group remove $m, or fix it and reopen."
        fi
    done <<< "$members"
    _GROUP_ATTACH_NAMED=1
}

# <file>'s lines, then <line> when it is not among them.
_group_lines_with() {  # file, line
    local l
    if [ -f "$1" ]; then
        while IFS= read -r l || [ -n "$l" ]; do
            [ -z "$l" ] || [ "$l" = "$2" ] || printf '%s\n' "$l"
        done < "$1"
    fi
    printf '%s\n' "$2"
}

# <file>'s lines but <line>.
_group_lines_without() {  # file, line
    local l
    [ -f "$1" ] || return 0
    while IFS= read -r l || [ -n "$l" ]; do
        [ -z "$l" ] || [ "$l" = "$2" ] || printf '%s\n' "$l"
    done < "$1"
}

# Writes <file> whole as <file>'s lines with <line> added (add) or taken out
# (rm); a file left with no line is removed.
_group_rewrite() {  # add|rm, file, line
    local tmp
    if [ "$1" = add ]; then
        cs_write_atomic "$2" _group_lines_with "$2" "$3"
        return
    fi
    [ -f "$2" ] || return 0
    tmp=$(_group_lines_without "$2" "$3") || return 1
    if [ -z "$tmp" ]; then
        rm -f -- "$2"
    else
        cs_write_atomic "$2" _group_lines_without "$2" "$3"
    fi
}

# True when <member> is on the roster of the current group.
_group_has_member() {  # member
    local members m
    members=$(_group_members "$_GROUP_DIR") || return 1
    while IFS= read -r m; do
        [ "$m" != "$1" ] || return 0
    done <<< "$members"
    return 1
}

_group_add() {  # member --consent yes|no
    local m="${1:-}" consent="" roster consent_file lock
    [ $# -gt 0 ] && shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --consent)
                [ $# -ge 2 ] || error "Usage: cs -group add <member> --consent yes|no"
                consent="$2"
                shift 2
                ;;
            *) error "Usage: cs -group add <member> --consent yes|no" ;;
        esac
    done
    [ -n "$m" ] || error "Usage: cs -group add <member> --consent yes|no"
    case "$consent" in
        yes | no) ;;
        *) error "Usage: cs -group add <member> --consent yes|no" ;;
    esac
    case "$m" in
        *@*) error "cs -group add: $m is a feature; a member is a base session" ;;
    esac
    ( validate_session_name "$m" ) > /dev/null 2>&1 \
        || error "cs -group add: $m is not a session name"
    [ "$m" != "$_GROUP_NAME" ] || error "cs -group add: $m is this group itself"
    is_session_dir "$SESSIONS_ROOT/$m" || error "cs -group add: $m is not a session"
    ! _group_members "$SESSIONS_ROOT/$m" > /dev/null \
        || error "cs -group add: $m is a group (it has members of its own); a member is not a group"
    ! _unattended_session_encrypted "$SESSIONS_ROOT/$m" \
        || error "cs -group add: $m is encrypted; a group takes no encrypted session as a member"
    roster="$_GROUP_DIR/.cs/local/group/members"
    consent_file="$SESSIONS_ROOT/.groups/consent/$_GROUP_NAME"
    cs_mkdir_inside "$_GROUP_DIR/.cs/local/group" || error "cs -group add: cannot make $_GROUP_DIR/.cs/local/group"
    mkdir -p -- "$SESSIONS_ROOT/.groups/consent" || error "cs -group add: cannot make $SESSIONS_ROOT/.groups/consent"
    lock="$_GROUP_DIR/.cs/local/group/roster.lock"
    _cs_lock "$lock" 10 || error "cs -group add: another cs -group holds $lock; try again"
    if _group_has_member "$m"; then
        _cs_unlock "$lock"
        error "cs -group add: $m is already a member of $_GROUP_NAME; to change its consent, remove it with /group remove $m and add it again"
    fi
    if [ "$consent" = yes ]; then
        _group_rewrite add "$consent_file" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $consent_file"; }
    else
        _group_rewrite rm "$consent_file" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $consent_file"; }
    fi
    _group_rewrite add "$roster" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $roster"; }
    _cs_unlock "$lock"
    info "$_GROUP_NAME: added $m (consent to be spawned with a job: $consent). It is attached at $_GROUP_NAME's next start."
}

_group_rm() {  # member
    local m="${1:-}" roster consent_file lock
    [ $# -eq 1 ] && [ -n "$m" ] || error "Usage: cs -group rm <member>"
    roster="$_GROUP_DIR/.cs/local/group/members"
    consent_file="$SESSIONS_ROOT/.groups/consent/$_GROUP_NAME"
    lock="$_GROUP_DIR/.cs/local/group/roster.lock"
    [ -d "$_GROUP_DIR/.cs/local/group" ] || error "cs -group rm: $m is not a member of $_GROUP_NAME"
    _cs_lock "$lock" 10 || error "cs -group rm: another cs -group holds $lock; try again"
    if ! _group_has_member "$m"; then
        _cs_unlock "$lock"
        error "cs -group rm: $m is not a member of $_GROUP_NAME"
    fi
    _group_rewrite rm "$roster" "$m" || { _cs_unlock "$lock"; error "cs -group rm: cannot write $roster"; }
    _group_rewrite rm "$consent_file" "$m" || { _cs_unlock "$lock"; error "cs -group rm: cannot write $consent_file"; }
    _cs_unlock "$lock"
    info "$_GROUP_NAME: removed $m. A claude of $_GROUP_NAME that runs keeps its folder until its next start."
}

_group_list() {  # --porcelain
    local members m consent out
    [ $# -eq 1 ] && [ "$1" = --porcelain ] || error "Usage: cs -group list --porcelain"
    members=$(_group_members "$_GROUP_DIR") || return 0
    while IFS= read -r m; do
        consent=no
        ! _group_consents "$_GROUP_NAME" "$m" || consent=yes
        if out=$(_group_member_folder "$m"); then
            out=attached
        else
            out="not attached: $out"
        fi
        printf '%s\037%s\037%s\n' "$m" "$consent" "$out"
    done <<< "$members"
}
