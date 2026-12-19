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

# cs -group task <member> "<task>": queues <task> straight into the queue of
# a member that gave the group control (_group_control), whose grant is the
# member's user's standing word for each task the group sends while it
# stands. In the sandbox the checks run, then the request is queued; the
# runner runs them again before _group_task_run, as control may be taken
# back before it drains.
_group_task() {  # member, task
    [ $# -eq 2 ] && [ -n "$1" ] || error 'Usage: cs -group task <member> "<task>"'
    _group_task_check "$1" "$2"
    if [ -n "${_GROUP_SUBMIT:-}" ]; then
        _group_submit task "$1" "$2"
        return
    fi
    _group_task_run "$1" "$2"
}

# Errors unless <member> is on the roster and gave the group control, and
# <task> is a body the queue takes: not empty, one line, and at most 8192
# bytes, the most a group request carries.
_group_task_check() {  # member, task
    local bytes
    _group_has_member "$1" || error "cs -group task: $1 is not a member of $_GROUP_NAME"
    _group_controls "$_GROUP_NAME" "$1" \
        || error "cs -group task: $1 has not given $_GROUP_NAME control; send the task as mail for $1's user to accept (cs -msg $1 -k task \"<task>\"), or ask the user to type: !cs -group control $1 yes"
    [ -n "$(_trim "$2")" ] || error "cs -group task needs a non-empty task"
    _queue_require_single_line "$2"
    bytes=$(printf '%s' "$2" | wc -c | tr -d '[:space:]') || exit 1
    [ "$bytes" -le 8192 ] || error "cs -group task: the task is $bytes bytes; a group sends at most 8192"
}

# Sends <member> task mail from the group, literal (a body that starts with
# - is no flag), and accepts it into the member's queue as its user's
# cs -queue accept does (_queue_accept), each effect between recorded steps:
# begun mail, done mail <id>, begun queue, then done queue <id> or failed
# queue. A replay never sends or queues twice (_group_task_steps_complete),
# and _queue_accept refuses a second accept of one mail id. Prints whether
# the member's queue runs; the group never starts one.
_group_task_run() {  # member, task
    local m="$1" qdir
    _group_task_check "$m" "$2"
    qdir=$(cs_private_dir "$SESSIONS_ROOT/$m/.cs") || error "cs -group task: cs cannot reach $m's queue"
    _MAIL_SENT_ID=""
    _group_step begun mail
    # The send's own line says the member's user must accept the mail; the
    # accept below does that, so the line is not printed.
    CLAUDE_SESSION_NAME="$_GROUP_NAME" _MAIL_GROUP_LITERAL=yes _mail_send "$m" task "" "$2" > /dev/null
    _group_step "done" mail "$_MAIL_SENT_ID"
    [ -n "$_MAIL_SENT_ID" ] || error "cs -group task: the mail to $m named no id; the task is not queued"
    _group_step begun queue
    # _queue_accept errors out; its message stays on stderr for the receipt.
    if ! ( _queue_accept "$qdir" "$_MAIL_SENT_ID" ); then
        _group_step failed queue
        exit 1
    fi
    _group_step "done" queue "$_MAIL_SENT_ID"
    if cs_queue_runs "$qdir"; then
        printf "%s's queue runs now; %s takes this task after the ones before it\n" "$m" "$m"
    else
        printf "%s's queue is not running; %s's user starts it with cs -queue start\n" "$m" "$m"
    fi
}

# True for the two step records of a task that authorize a receipt: the
# mail sent and queued, or sent and its accept refused (failed queue), with
# one mail id throughout, of the shape job-send's mail ids have.
_group_task_steps_complete() {  # record
    local nl=$'\n' sent id
    sent="begun mail${nl}done mail "
    case "$1" in
        "$sent"*) ;;
        *) return 1 ;;
    esac
    id="${1#"$sent"}"
    id="${id%%"$nl"*}"
    [[ "$id" =~ ^[0-9]+-[0-9]+-[0-9]+$ ]] || return 1
    case "$1" in
        "$sent$id${nl}begun queue${nl}done queue $id" | "$sent$id${nl}begun queue${nl}failed queue") return 0 ;;
    esac
    return 1
}
