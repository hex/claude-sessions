# ABOUTME: A member's control of its group: cs -group control <member> yes|no, which only a line
# ABOUTME: the member's user types gives or takes back, and the reader the group's verbs ask.

# cs -group control <member> yes|no: <member>'s user gives the group control
# (yes) or takes it back (no). The grant is one member a line in
# .groups/control/<group> at the sessions root, written under the roster lock
# as /group add writes the consent file. Only a line the user types gives it:
# from the group's sandbox, where the model's own Bash would run it, cs
# refuses with the line to type, as _group_reconcile does, and no request is
# queued. Off macOS, or with no sandbox around the group's claude, the grant
# is a convention the group keeps, as spawn consent is.
_group_control() {  # member, yes|no
    local m="${1:-}" answer="${2:-}" file lock lock_rc=0 lock_why
    local usage="Usage: cs -group control <member> yes|no"
    [ $# -eq 2 ] && [ -n "$m" ] || error "$usage"
    case "$answer" in
        yes | no) ;;
        *) error "$usage" ;;
    esac
    _group_has_member "$m" || error "cs -group control: $m is not a member of $_GROUP_NAME"
    if [ -n "${_GROUP_SUBMIT:-}" ] || _group_probe_denied "$_GROUP_NAME"; then
        _request_error "$_GROUP_NAME" "control needs your approval; type: !cs -group control $m $answer"
        exit 1
    fi
    file="$SESSIONS_ROOT/.groups/control/$_GROUP_NAME"
    lock="$_GROUP_DIR/.cs/local/group/roster.lock"
    _cs_lock "$lock" 10 || lock_rc=$?
    case "$lock_rc" in
        0) ;;
        1) error "cs -group control: another cs -group holds $lock; try again" ;;
        *)
            lock_why=$(_cs_lock_open_error "$lock")
            error "cs -group control: cs cannot take $lock${lock_why:+ ($lock_why)}; $m's control is as it was"
            ;;
    esac
    if ! _group_has_member "$m"; then
        _cs_unlock "$lock"
        error "cs -group control: $m is not a member of $_GROUP_NAME"
    fi
    if [ "$answer" = yes ]; then
        mkdir -p -- "${file%/*}" || { _cs_unlock "$lock"; error "cs -group control: cannot make ${file%/*}"; }
        _group_rewrite add "$file" "$m" || { _cs_unlock "$lock"; error "cs -group control: cannot write $file"; }
    else
        _group_rewrite rm "$file" "$m" || { _cs_unlock "$lock"; error "cs -group control: cannot write $file"; }
    fi
    _cs_unlock "$lock"
    if [ "$answer" = yes ]; then
        printf "%s gives %s control: %s may queue tasks in %s's queue and edit beside %s's open session. Take it back with: !cs -group control %s no\n" \
            "$m" "$_GROUP_NAME" "$_GROUP_NAME" "$m" "$m" "$m"
    else
        printf '%s has no control of %s\n' "$_GROUP_NAME" "$m"
    fi
}

# True when <member> gave group <group> control: the control file names it,
# and so does the group's roster, so a line left for a session that is no
# longer a member gives nothing. The one reader of the grant.
_group_controls() {  # group, member
    local file="$SESSIONS_ROOT/.groups/control/$1" line found="" members m
    [ -f "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ "$line" != "$2" ] || found=1
    done < "$file"
    [ -n "$found" ] || return 1
    members=$(_group_members "$SESSIONS_ROOT/$1") || return 1
    while IFS= read -r m; do
        [ "$m" != "$2" ] || return 0
    done <<< "$members"
    return 1
}
