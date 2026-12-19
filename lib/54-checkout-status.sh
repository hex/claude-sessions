# ABOUTME: cs -checkouts: the claims, taker tokens, fenced operations and requests under the
# ABOUTME: sessions root, one row per state, read without a write or a lock; cs -rm's unresolved refusal.

# Rows, one per line, seven fields separated by \037:
#   kind group job member id path next
# An empty field prints as -. path is the record the row reads; next is the
# sentence the verb that refuses for that state prints, or - when nothing is
# owed. Each field has its control characters replaced with ?, so no record
# adds a line or a field. The kinds, a closed set:
#   claim, fenced    a live claim, exclusive or fenced
#   unreleased       a fenced claim whose job is closed
#   stale            a claim whose group or job folder is gone
#   broken           a record cs cannot read
#   incomplete       a fenced take that reserved its token and never took
#   unresolved       an active operation a close parked
#   uncertain        an active operation with no completion
#   completing       an active operation the next take or commit replays
#   recovering       an interrupted recovery in an operation store
#   pending          a member's request accepted and not begun
#   unsettled        a member's request begun with no receipt, other than
#                    the one its store's active operation binds
#   group-uncertain  a group operation begun with no receipt
# The reader takes no lock and calls no writer, so a running operation reads
# as uncertain; the verbs the advice names refuse a running one or wait for
# it. Each helper that can error runs in a subshell, its status captured, and
# a failure is a broken row; the walk goes on.

_checkout_status_unreadable="cs cannot read this record; inspect it by hand"

_checkout_status_row() {  # kind, group, job, member, id, path, next
    local f out="" sep=""
    for f in "$@"; do
        f="${f//[[:cntrl:]]/?}"
        out="$out$sep${f:--}"
        sep=$'\037'
    done
    printf '%s\n' "$out"
}

_checkout_status_broken() {  # path
    _checkout_status_row broken - - - - "$1" "$_checkout_status_unreadable"
}

# True when <path> exists, a link that leads nowhere included.
_checkout_status_present() {  # path
    [ -e "$1" ] || [ -L "$1" ]
}

# The entries of folder <dir>, one path per line, in byte order. A name
# holding a line break or \037 prints quoted (%q), so it names no file and
# splits no line.
_checkout_status_entries() {  # dir
    local e
    for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        _checkout_status_present "$e" || continue
        case "${e##*/}" in
            *$'\n'* | *$'\037'*) printf '%s/%q\n' "$1" "${e##*/}" ;;
            *) printf '%s\n' "$e" ;;
        esac
    done | env LC_ALL=C sort
}

# A copy of the sentence _job_close_pending (lib/54-groups.sh) prints when a
# close parks an operation. tests/test_checkout_status.sh holds the two equal.
_checkout_status_unresolved_text() {  # operation id, member, checkout, group, job
    printf 'Fenced operation %s remains unresolved. Before the next take on %s, review HEAD in %s and run cs -commit-paths --job %s/%s --accept-head.\n' \
        "$1" "$2" "$3" "$4" "$5"
}

# A copy of the sentence _group_uncertain (lib/54-requests.sh) prints when a
# group operation has no receipt. tests/test_checkout_status.sh holds the two
# equal.
_checkout_status_reconcile_text() {  # group operation id
    printf 'uncertain operation %s requires review; type: !cs -group reconcile %s\n' "$1" "$1"
}

# Every row, in a fixed order: claims, taker tokens, operation stores, worker
# journals, group journals. A missing .checkouts holds no claims; one cs
# cannot list is a broken row, as it may hide a writer. Returns 0 whatever it
# finds.
_checkout_status_rows() {
    local root="$SESSIONS_ROOT/.checkouts" requests="$SESSIONS_ROOT/.groups/requests"
    _checkout_status_takes=""
    if _checkout_status_present "$root"; then
        if _claim_listable "$root"; then
            _checkout_status_claims "$root"
            _checkout_status_tokens "$root/.takers"
            _checkout_status_stores "$root/.operations"
            _checkout_status_journals "$root/.operations"
        else
            _checkout_status_broken "$root"
        fi
    fi
    if _checkout_status_present "$requests"; then
        _checkout_status_groups "$requests"
    fi
    return 0
}

# The claims under every checkout key, as _claim_read reads them. Records the
# take of each live fenced claim in _checkout_status_takes, one
# "<key>\037<launch>\037<group>\037<job>\037<member>" line each, which names
# the job of a journal entry.
_checkout_status_claims() {  # .checkouts
    local keys key candidates f rec rc kind group job member dir launch
    keys=$(_checkout_status_entries "$1")
    while IFS= read -r key; do
        [ -n "$key" ] && _cs_checkout_key_ok "${key##*/}" || continue
        rc=0
        candidates=$(_claim_candidates "$key" 2>/dev/null) || rc=$?
        if [ "$rc" != 0 ]; then
            _checkout_status_broken "$key"
            continue
        fi
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            rc=0
            rec=$(_claim_read "$f" 2>/dev/null) || rc=$?
            case "$rc" in
                0)
                    IFS=$'\037' read -r kind group job member _ dir <<< "$rec"
                    if [ "$kind" = fenced ] && _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$job"; then
                        _checkout_status_row unreleased "$group" "$job" "$member" - "$dir" "$(_claim_closed_advice "$group" "$job")"
                        continue
                    fi
                    _checkout_status_row "$kind" "$group" "$job" "$member" - "$dir" -
                    [ "$kind" = fenced ] || continue
                    launch=$(_claim_taken_field "$dir" launch 2>/dev/null) || launch=""
                    [ -n "$launch" ] || continue
                    _checkout_status_takes="$_checkout_status_takes${key##*/}"$'\037'"$launch"$'\037'"$group"$'\037'"$job"$'\037'"$member"$'\n'
                    ;;
                1) ;;
                3)
                    IFS=$'\037' read -r kind group job dir _ <<< "$rec"
                    _checkout_status_row stale "$group" "$job" - - "$dir" "$(_claim_stale_recovery "$dir" 2>/dev/null)"
                    ;;
                *) _checkout_status_broken "$f" ;;
            esac
        done <<< "$candidates"
    done <<< "$keys"
}

# The abandoned takes: a token _claim_check_incomplete refuses a send over.
# A token _claim_token_read does not recognize is no token; one it cannot
# read an identity from is broken.
_checkout_status_tokens() {  # .takers
    local entries t rec rc ref generation token_id dir owner jobdir
    _checkout_status_present "$1" || return 0
    if ! _claim_listable "$1"; then
        _checkout_status_broken "$1"
        return 0
    fi
    entries=$(_checkout_status_entries "$1")
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        rc=0
        rec=$(_claim_token_read "$t" && printf '%s\037%s\037%s\n' "$ref" "$generation" "$token_id") || rc=$?
        case "$rc" in
            0) ;;
            1) continue ;;
            *)
                _checkout_status_row broken - - - - "$t" "$(_claim_token_detail "$t" open 2>&1 > /dev/null)"
                continue
                ;;
        esac
        IFS=$'\037' read -r ref generation token_id <<< "$rec"
        dir="$SESSIONS_ROOT/.checkouts/$ref"
        if [ -e "$dir/taken" ] || [ -L "$dir/taken" ] || [ -z "$generation" ] \
            || [ "$(_claim_generation "$dir" 2>/dev/null)" != "$generation" ] \
            || [ "$(_claim_matching_token "$dir" "$generation" 2>/dev/null)" != "$t" ]; then
            continue
        fi
        owner="${ref#*/fenced/}"
        jobdir="$SESSIONS_ROOT/${owner%@*}/.cs/local/jobs/${owner#*@}"
        # A take whose job folder is gone is already a stale claim row, whose
        # rm names this token, and one whose job is closed an unreleased row.
        if [ ! -d "$jobdir" ] || _job_closed "$jobdir"; then
            continue
        fi
        _checkout_status_row incomplete "${owner%@*}" "${owner#*@}" "${t##*/}" - "$t" \
            "$(_claim_incomplete_advice "${owner%@*}" "${owner#*@}")"
    done <<< "$entries"
}

# The interrupted recovery and the active operation of each store. Calls
# _claim_active_operation only for a store folder that exists, so the store
# it would make is already there.
_checkout_status_stores() {  # .operations
    local entries s key id op rc
    _checkout_status_present "$1" || return 0
    if ! _claim_listable "$1"; then
        _checkout_status_broken "$1"
        return 0
    fi
    entries=$(_checkout_status_entries "$1")
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        key="${s##*/}"
        _cs_checkout_key_ok "$key" || continue
        if ! _claim_listable "$s"; then
            _checkout_status_broken "$s"
            continue
        fi
        if _checkout_status_present "$s/recovering"; then
            id=""
            if _claim_has "$s" recovering; then
                id=$(cat -- "$s/recovering" 2>/dev/null) || id=""
            fi
            if [[ "$id" =~ ^[a-zA-Z0-9_-]+\.[1-9][0-9]*$ ]]; then
                _checkout_status_row recovering - - - "$id" "$s/recovering" "interrupted recovery in checkout $key requires review"
            else
                _checkout_status_broken "$s/recovering"
            fi
        fi
        _checkout_status_present "$s/active" || continue
        rc=0
        op=$(_claim_active_operation "$key" 2>/dev/null) || rc=$?
        if [ "$rc" != 0 ] || [ -z "$op" ]; then
            _checkout_status_broken "$s"
            continue
        fi
        _checkout_status_operation "$op"
    done <<< "$entries"
}

# The row of the active operation in <operation folder>, its job and member
# read from its frozen intent and claim.
_checkout_status_operation() {  # operation folder
    local op="$1" id="${1##*/}" ref="" owner member checkout next rc=0
    if _claim_has "$op" intent && _claim_has "$op" claim; then
        ref=$(sed -n 3p "$op/intent" 2>/dev/null) || ref=""
    fi
    if [ -z "$ref" ] || [ "$ref" = "${ref#*/fenced/}" ] || ! _claim_ref_ok "$ref"; then
        _checkout_status_broken "$op"
        return 0
    fi
    owner="${ref#*/fenced/}"
    member=$(sed -n 's/^member: //p' "$op/claim" 2>/dev/null) || member=""
    checkout=$(sed -n 's/^path: //p' "$op/claim" 2>/dev/null) || checkout=""
    if _claim_has "$op" unresolved; then
        _checkout_status_row unresolved "${owner%@*}" "${owner#*@}" "$member" "$id" "$op" \
            "$(_checkout_status_unresolved_text "$id" "$member" "$checkout" "${owner%@*}" "${owner#*@}")"
    elif [ ! -e "$op/completion" ] && [ ! -L "$op/completion" ]; then
        next=$(_claim_uncertain_advice "$op" 2>/dev/null) || rc=$?
        if [ "$rc" != 0 ]; then
            _checkout_status_broken "$op"
            return 0
        fi
        _checkout_status_row uncertain "${owner%@*}" "${owner#*@}" "$member" "$id" "$op" "$next"
    else
        _checkout_status_row completing "${owner%@*}" "${owner#*@}" "$member" "$id" "$op" -
    fi
}

# The requests of each store's journal with no receipt: pending ones, and
# begun ones other than the entry the store's active operation binds, whose
# row is that operation's. An active pointer cs cannot read is the store's
# broken row, which covers the entries it may bind.
_checkout_status_journals() {  # .operations
    local stores s key journal entries e id launch active active_ok rc intent
    local group job member tkey tlaunch tgroup tjob tmember
    _checkout_status_present "$1" && _claim_listable "$1" || return 0
    stores=$(_checkout_status_entries "$1")
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        key="${s##*/}"
        _cs_checkout_key_ok "$key" && _claim_listable "$s" || continue
        journal="$s/requests"
        _checkout_status_present "$journal" || continue
        if ! _claim_listable "$journal"; then
            _checkout_status_broken "$journal"
            continue
        fi
        active="" active_ok=yes
        if _checkout_status_present "$s/active"; then
            rc=0
            active=$(_claim_active_operation "$key" 2>/dev/null) || rc=$?
            [ "$rc" = 0 ] || active_ok=""
            active="${active##*/}"
        fi
        entries=$(_checkout_status_entries "$journal")
        while IFS= read -r e; do
            [ -n "$e" ] || continue
            id="${e##*/}"
            [[ "$id" =~ ^[a-zA-Z0-9_-]+\.[1-9][0-9]*$ ]] || continue
            if ! _claim_listable "$e"; then
                _checkout_status_broken "$e"
                continue
            fi
            if _checkout_status_present "$e/receipt"; then
                continue
            fi
            launch="${id%.*}"
            group=- job=- member=-
            while IFS=$'\037' read -r tkey tlaunch tgroup tjob tmember; do
                if [ "$tkey" = "$key" ] && [ "$tlaunch" = "$launch" ]; then
                    group="$tgroup" job="$tjob" member="$tmember"
                fi
            done <<< "$_checkout_status_takes"
            if _checkout_status_present "$e/intent"; then
                [ -n "$active_ok" ] || continue
                intent=$(cat -- "$e/intent" 2>/dev/null) || intent=""
                if [ -n "$active" ] && [ "$intent" = "$active" ]; then
                    continue
                fi
                _checkout_status_row unsettled "$group" "$job" "$member" "$id" "$e" "uncertain operation $id requires review"
            elif _claim_has "$e" request; then
                _checkout_status_row pending "$group" "$job" "$member" "$id" "$e" \
                    "the member's cs -request-resume runs it again; cs -request-status $id prints its receipt once one exists"
            fi
        done <<< "$entries"
    done <<< "$stores"
}

# The group operations begun with no receipt, as the runner reads them before
# it refuses the next intent.
_checkout_status_groups() {  # .groups/requests
    local groups g entries e id
    if ! _claim_listable "$1"; then
        _checkout_status_broken "$1"
        return 0
    fi
    groups=$(_checkout_status_entries "$1")
    while IFS= read -r g; do
        [ -n "$g" ] || continue
        if ! _claim_listable "$g"; then
            _checkout_status_broken "$g"
            continue
        fi
        entries=$(_checkout_status_entries "$g")
        while IFS= read -r e; do
            [ -n "$e" ] || continue
            id="${e##*/}"
            [[ "$id" =~ ^[0-9a-f]{32}\.[1-9][0-9]*$ ]] || continue
            if ! _claim_listable "$e"; then
                _checkout_status_broken "$e"
                continue
            fi
            if [ -f "$e/intent" ] && ! _checkout_status_present "$e/receipt"; then
                _checkout_status_row group-uncertain "${g##*/}" - - "$id" "$e" "$(_checkout_status_reconcile_text "$id")"
            fi
        done <<< "$entries"
    done <<< "$groups"
}

# One line for people per row: the kind, the group/job and (member) it
# names, its id, then ": " and the next action when one is owed. A broken
# row has no id, so its path names it. cs -doctor and a bare cs -checkouts
# print these.
_checkout_status_line() {  # row
    local kind group job member id path next line
    IFS=$'\037' read -r kind group job member id path next <<< "$1"
    line="$kind"
    if [ "$group" != - ]; then
        line="$line $group"
        [ "$job" = - ] || line="$line/$job"
    fi
    [ "$member" = - ] || line="$line ($member)"
    if [ "$id" != - ]; then
        line="$line $id"
    elif [ "$kind" = broken ]; then
        line="$line $path"
    fi
    [ "$next" = - ] || line="$line: $next"
    printf '%s\n' "$line"
}

# cs -checkouts [--porcelain] (hidden: plumbing behind cs -doctor and the
# picker). Dispatched at the top of main, before the fence and sandbox gates
# and before any startup write, so the coordinator's Bash can run it.
_checkout_status_cli() {  # [--porcelain]
    local rows row
    case "$#:${1:-}" in
        1:--porcelain) _checkout_status_rows ;;
        0:)
            rows=$(_checkout_status_rows)
            while IFS= read -r row; do
                [ -z "$row" ] || _checkout_status_line "$row"
            done <<< "$rows"
            ;;
        *)
            printf 'Usage: cs -checkouts [--porcelain]\n' >&2
            return 1
            ;;
    esac
}

_refuse_unresolved_unreadable() {  # path, name
    error "cs -rm: cs cannot read the fenced operations ($1), so it cannot tell whether one is unresolved for $2; nothing was removed"
}

# Refuses cs -rm of session <name>, --force or not, while an active fenced
# operation a close parked as unresolved names it: as the member its frozen
# claim names (an exact line), or as the group whose job it is (D2). The
# member's removal can delete the checkout the review needs, the group's the
# job record --accept-head reads. Reads the stores as _claim_member_pending
# does, each active operation in a subshell. Called directly.
_refuse_unresolved_operation() {  # name
    local root="$SESSIONS_ROOT/.checkouts/.operations" store op rc ref owner checkout
    _checkout_status_present "$root" || return 0
    _claim_listable "$root" || _refuse_unresolved_unreadable "$root" "$1"
    for store in "$root"/*; do
        _cs_checkout_key_ok "${store##*/}" || continue
        rc=0
        op=$(_claim_active_operation "${store##*/}" 2>/dev/null) || rc=$?
        [ "$rc" = 0 ] || _refuse_unresolved_unreadable "$store" "$1"
        [ -n "$op" ] && _claim_has "$op" unresolved || continue
        ref="" checkout=""
        if _claim_has "$op" intent && _claim_has "$op" claim; then
            ref=$(sed -n 3p "$op/intent" 2>/dev/null) || ref=""
            checkout=$(sed -n 's/^path: //p' "$op/claim" 2>/dev/null) || checkout=""
        fi
        if [ -z "$checkout" ] || [ "$ref" = "${ref#*/fenced/}" ] || ! _claim_ref_ok "$ref"; then
            _refuse_unresolved_unreadable "$op" "$1"
        fi
        owner="${ref#*/fenced/}"
        rc=0
        grep -Fxq -- "member: $1" "$op/claim" 2>/dev/null || rc=$?
        [ "$rc" -le 1 ] || _refuse_unresolved_unreadable "$op" "$1"
        if [ "$rc" = 0 ] || [ "${owner%@*}" = "$1" ]; then
            error "cs -rm: fenced operation ${op##*/} of job ${owner%@*}/${owner#*@} remains unresolved in $checkout; review HEAD there and run cs -commit-paths --job ${owner%@*}/${owner#*@} --accept-head, then remove $1"
        fi
    done
}
