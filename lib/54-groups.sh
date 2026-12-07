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
# cs -group job-new --member <m> --mode write|read (--write <path>)... [--self] --brief <file>
#                              stdout: the job's id
# cs -group jobs --porcelain   "<id>\037<member>\037<state>\037<last route or ->\037<outcome or ->"
# cs -group job-close <id> --as done|failed|abandoned
# Hidden: the user-only /group skill and the /job skill run it inside the
# group's session.
run_group() {
    local verb="${1:-}"
    [ $# -gt 0 ] && shift
    case "$verb" in
        add) _group_require_current; _group_add "$@" ;;
        rm) _group_require_current; _group_rm "$@" ;;
        list) _group_require_current; _group_list "$@" ;;
        job-new) _group_require_current; _job_new "$@" ;;
        jobs) _group_require_current; _job_list "$@" ;;
        *) error "Usage: cs -group add <member> --consent yes|no | rm <member> | list --porcelain | job-new ... | jobs --porcelain | job-close <id> --as done|failed|abandoned" ;;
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

# True when <id> has a job id's shape: [A-Za-z0-9._-], 1 to 40 characters,
# not . or .. (a folder name under jobs/).
_job_id_ok() {  # id
    case "$1" in
        '' | . | .. | *[!A-Za-z0-9._-]*) return 1 ;;
    esac
    [ "${#1}" -le 40 ]
}

# The one reader of a job record, <group dir>/.cs/local/jobs/<id>/job. Sets
# _JOB_MEMBER, _JOB_MODE, _JOB_SELF, _JOB_CREATED and _JOB_WRITES (an array,
# empty for a read job). rc 1 when the record is missing or a line it must
# hold is missing or malformed. Called directly; prints nothing.
_job_record() {  # group dir, id
    local file="$1/.cs/local/jobs/$2/job" line
    _JOB_MEMBER="" _JOB_MODE="" _JOB_SELF="" _JOB_CREATED=""
    _JOB_WRITES=()
    _job_id_ok "$2" && [ -f "$file" ] && [ ! -L "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "member: "?*) _JOB_MEMBER="${line#member: }" ;;
            "mode: "?*) _JOB_MODE="${line#mode: }" ;;
            "self: "?*) _JOB_SELF="${line#self: }" ;;
            "write: "?*) _JOB_WRITES+=("${line#write: }") ;;
            "created: "?*) _JOB_CREATED="${line#created: }" ;;
        esac
    done < "$file"
    [ -n "$_JOB_MEMBER" ] && [ -n "$_JOB_CREATED" ] || return 1
    case "$_JOB_MODE/$_JOB_SELF" in
        write/yes | write/no) [ ${#_JOB_WRITES[@]} -gt 0 ] ;;
        read/yes | read/no) [ ${#_JOB_WRITES[@]} -eq 0 ] ;;
        *) return 1 ;;
    esac
}

# Why <path> cannot be a write-set path, on stdout; nothing, rc 0, when it
# can: relative, no .. component, no line break, and its first component is
# not .cs in any letter case. "." is the whole checkout.
_job_write_path_why() {  # path
    case "$1" in
        .) return 0 ;;
        '') printf 'an empty path is no write-set path\n'; return 1 ;;
        *$'\n'*) printf 'a write-set path holds no line break\n'; return 1 ;;
        /* | .. | ../* | */.. | */../*) printf '%s leaves the member'"'"'s checkout; a write-set path is relative, with no .. component\n' "$1"; return 1 ;;
        .[cC][sS] | .[cC][sS]/*) printf '%s lies under .cs, the session'"'"'s own records, which a job never commits\n' "$1"; return 1 ;;
    esac
}

# The state of job <id> of the group in <group dir>, derived, never stored:
# closed when outcome exists; taken when the claim on the member's checkout
# names this job and holds taken; sent when sent has a line; else new.
_job_state() {  # group dir, id
    local dir="$1/.cs/local/jobs/$2" claim
    [ ! -f "$dir/outcome" ] || { printf 'closed\n'; return 0; }
    _job_record "$1" "$2" || return 1
    if claim=$(_claim_of_job "$SESSIONS_ROOT/$_JOB_MEMBER" "${1##*/}" "$2") \
        && _claim_has "$claim" taken; then
        printf 'taken\n'
    elif [ -s "$dir/sent" ]; then
        printf 'sent\n'
    else
        printf 'new\n'
    fi
}

# The route of a job's last send: the second field of the last line of sent,
# "self" for a coordinator edit job, "-" for none.
_job_last_route() {  # group dir, id
    local line="" last=""
    if [ "$_JOB_SELF" = yes ]; then
        printf 'self\n'
        return 0
    fi
    if [ -f "$1/.cs/local/jobs/$2/sent" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            [ -z "$line" ] || last="$line"
        done < "$1/.cs/local/jobs/$2/sent"
    fi
    last="${last#*$'\t'}"
    last="${last%%$'\t'*}"
    printf '%s\n' "${last:--}"
}

_job_list() {  # --porcelain
    local d id state route outcome line
    [ $# -eq 1 ] && [ "$1" = --porcelain ] || error "Usage: cs -group jobs --porcelain"
    for d in "$_GROUP_DIR/.cs/local/jobs"/*; do
        [ -d "$d" ] || continue
        id="${d##*/}"
        if ! _job_record "$_GROUP_DIR" "$id"; then
            printf '%s\037-\037broken\037-\037-\n' "$id"
            continue
        fi
        state=$(_job_state "$_GROUP_DIR" "$id") || state=broken
        route=$(_job_last_route "$_GROUP_DIR" "$id")
        outcome=-
        if [ -f "$d/outcome" ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    "outcome: "?*) outcome="${line#outcome: }"; break ;;
                esac
            done < "$d/outcome"
        fi
        printf '%s\037%s\037%s\037%s\037%s\n' "$id" "$_JOB_MEMBER" "$state" "$route" "$outcome"
    done
}

# The job file's text for a new job.
_job_text() {  # member, mode, self, created, write-set path...
    local w
    printf 'member: %s\nmode: %s\nself: %s\n' "$1" "$2" "$3"
    local created="$4"
    shift 4
    for w in "$@"; do
        printf 'write: %s\n' "$w"
    done
    printf 'created: %s\n' "$created"
}

_job_new() {
    local member="" mode="" self=no brief="" folder why top rel id jobdir now w rec key
    local -a writes=()
    local usage="Usage: cs -group job-new --member <m> --mode write|read (--write <path>)... [--self] --brief <file>"
    while [ $# -gt 0 ]; do
        case "$1" in
            --member | --mode | --write | --brief)
                [ $# -ge 2 ] || error "$usage"
                case "$1" in
                    --member) member="$2" ;;
                    --mode) mode="$2" ;;
                    --write) writes+=("$2") ;;
                    --brief) brief="$2" ;;
                esac
                shift 2
                ;;
            --self) self=yes; shift ;;
            *) error "$usage" ;;
        esac
    done
    [ -n "$member" ] && [ -n "$brief" ] || error "$usage"
    case "$mode" in
        write | read) ;;
        *) error "$usage" ;;
    esac
    _group_has_member "$member" || error "cs -group job-new: $member is not a member of $_GROUP_NAME"
    folder=$(_group_member_folder "$member") || error "cs -group job-new: $member cannot take a job: $folder"
    [ -f "$brief" ] && [ -r "$brief" ] || error "cs -group job-new: cannot read the brief $brief"
    if [ "$mode" = read ]; then
        [ ${#writes[@]} -eq 0 ] || error "cs -group job-new: a read job has no write set; drop --write"
    else
        for w in ${writes[@]+"${writes[@]}"}; do
            why=$(_job_write_path_why "$w") || error "cs -group job-new: $why"
        done
        top=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$folder" && git rev-parse --show-toplevel) 2>/dev/null ) \
            && [ -n "$top" ] && top=$(cd -P -- "$top" 2>/dev/null && pwd -P) \
            || error "cs -group job-new: $member is not in a git checkout; a write job needs one"
        ( unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$top" && git rev-parse --verify -q HEAD ) > /dev/null 2>&1 \
            || error "cs -group job-new: $member's checkout $top has no commit yet; a write job needs one"
        if [ ${#writes[@]} -eq 0 ]; then
            if [ "$folder" -ef "$top" ]; then
                writes=(.)
            else
                rel="${folder#"$top"/}"
                [ "$rel" != "$folder" ] \
                    || error "cs -group job-new: cs cannot tell where $member's folder lies in its checkout $top; name the write set with --write"
                writes=("$rel/")
            fi
        fi
    fi
    if [ "$self" = yes ]; then
        _job_refuse_writer "$member" "$folder"
    fi

    now=$(date +%s)
    id="$now-$$-$RANDOM"
    _job_id_ok "$id" || error "cs -group job-new: cs made a job id of the wrong shape: $id"
    jobdir="$_GROUP_DIR/.cs/local/jobs/$id"
    cs_mkdir_inside "$jobdir" || error "cs -group job-new: cannot make $jobdir"
    if ! ( set -C; _job_text "$member" "$mode" "$self" "$now" ${writes[@]+"${writes[@]}"} > "$jobdir/job" ) 2>/dev/null; then
        error "cs -group job-new: $jobdir/job exists or cannot be written; no job made"
    fi
    if ! cs_write_atomic "$jobdir/brief.md" cat -- "$brief"; then
        _job_unmake "$jobdir"
        error "cs -group job-new: cannot write $jobdir/brief.md; no job made"
    fi
    if [ "$self" = yes ]; then
        rec=$(cs_checkout_key "$folder") || { _job_unmake "$jobdir"; error "cs -group job-new: cs cannot read the checkout of $folder; no job made"; }
        key="${rec%%$'\037'*}"
        if ! ( _claim_publish "$key" "${rec#*$'\037'}" "$_GROUP_NAME" "$id" "$member" ); then
            _job_unmake "$jobdir"
            error "cs -group job-new: no job made"
        fi
        if ! ( _job_check_takeable "$_GROUP_NAME" "$id" "$member" \
               && _claim_take "$key" "$_GROUP_NAME" "$id" self "$_GROUP_NAME" \
               && _claim_snapshot "$key" "$top" ); then
            ( _claim_release "$key" "$_GROUP_NAME" "$id" ) || true
            _job_unmake "$jobdir"
            error "cs -group job-new: no job made"
        fi
    fi
    printf '%s\n' "$id"
}

# Removes what job-new made in <job dir>, by name, when it cannot finish.
_job_unmake() {  # job dir
    rm -f -- "$1/job" "$1/brief.md"
    rmdir -- "$1" 2>/dev/null || true
}

# A coordinator edit job (--self) needs nobody else writing in the member's
# checkout: a job's claim, or any running session there but the group's own,
# the member's own included. Errors naming the writer.
_job_refuse_writer() {  # member, folder
    local rec rc=0
    rec=$(cs_checkout_writer "$2" "$_GROUP_NAME") || rc=$?
    case "$rc" in
        1) ;;
        0)
            case "$rec" in
                claim$'\037'*)
                    rec="${rec#claim$'\037'}"
                    error "cs -group job-new: $1's checkout is held by job ${rec%%$'\037'*}/$(printf '%s' "$rec" | cut -d $'\037' -f 2); a coordinator edit job waits until that job is closed"
                    ;;
                session$'\037'*)
                    error "cs -group job-new: session ${rec#session$'\037'} runs in $1's checkout; a coordinator edit job needs it closed first"
                    ;;
                *) error "cs -group job-new: cs could not tell who writes in $2" ;;
            esac
            ;;
        3)
            rec="${rec#stale$'\037'}"
            error "cs -group job-new: a stale claim holds $1's checkout ($(printf '%s' "$rec" | cut -d $'\037' -f 4)); remove it with: rm -r $(_sq "$(printf '%s' "$rec" | cut -d $'\037' -f 3)")"
            ;;
        *) error "cs -group job-new: cs could not tell who writes in $2${rec:+ ($rec)}" ;;
    esac
}

# Errors unless <group> is a base session whose roster names <member>, its
# job <id> exists and names <member>, and the job has no outcome: the job a
# seed, a mail or a coordinator take names is real and open.
_job_check_takeable() {  # group, id, member
    local gdir="$SESSIONS_ROOT/$1" members m found=""
    case "$1" in
        '' | *@* | */* | . | ..) error "job $1/$2: $1 is not a group" ;;
    esac
    is_session_dir "$gdir" || error "job $1/$2: $1 is not a session"
    members=$(_group_members "$gdir") || error "job $1/$2: $1 has no members"
    while IFS= read -r m; do
        [ "$m" != "$3" ] || found=1
    done <<< "$members"
    [ -n "$found" ] || error "job $1/$2: $3 is not a member of $1"
    _job_record "$gdir" "$2" || error "job $1/$2: $1 has no such job"
    [ "$_JOB_MEMBER" = "$3" ] || error "job $1/$2 is for $_JOB_MEMBER, not $3"
    [ ! -e "$gdir/.cs/local/jobs/$2/outcome" ] || error "job $1/$2 is closed"
}
