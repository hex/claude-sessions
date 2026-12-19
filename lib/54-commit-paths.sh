# ABOUTME: cs -commit-paths (hidden): commit exactly the paths a caller names, inside its write
# ABOUTME: set, then prove what the commit holds and what it left, undoing a commit a hook polluted.

# cs -commit-paths -m <message> (--job <group>/<id> | --since <sha> --within <path>... --snapshot <file>)
#                  [--leave-file <file>] [--include-dirty <path>]... [--accept-shared] [--accept-head]
# A leave file holds NUL-ended paths the caller changed and leaves
# uncommitted (build output, say).
# With --job, the claim on the checkout it runs in must name that job, hold
# its take and its snapshot, and, when CLAUDE_SESSION_NAME is set (a session
# name, refused when it is none), have been taken by that session. The
# start is the claim's head; HEAD must name the branch the claim recorded;
# the snapshot is the claim's; the write set is the job's (a read job
# commits nothing); the paths the claim's left file holds count as left. A
# claim holding shared (a second session was let into the checkout) refuses
# unless --accept-shared. The claim's head, branch, shared, snapshot and
# left are read holding the helper's lock, so a call that waited there
# behind another call of the job starts from what that call recorded.
# --accept-head, with --job only, given once the user has looked at a HEAD
# that moved off where the job's work stands: the call starts from HEAD and
# the branch HEAD names as they are now, in place of the claim's head and
# branch. Recorded commits must still be reachable for a done close.
# For an uncertain fenced operation, --job <group>/<id> --accept-head
# with no named change needs no -m. It records the reviewed HEAD under
# the commit lock and clears active without making a commit. A closed
# job with a parked operation accepts only this review with empty stdin.
# Fenced calls retain differences across the generation.
# For exclusive calls, a commit that stands (exit 0 or 4) is appended to the claim's commits,
# the claim's head moves to it and its branch to the one HEAD names
# (design section 6, rule 12: one step, so a commit the append fails to
# record leaves head and branch where they were, and the next call is
# refused unless it passes --accept-head), and the leave file's paths go to its left;
# exits 4 and 5 write the paths they name to its differs, which an exit 0
# empties. A call that commits nothing that stands changes none of head,
# branch and commits. Before it changes anything, a --job call writes a mark
# in the claim's unrestored (refused, nothing committed, when it cannot);
# exit 5 turns it into the call's line there, and so does an exit 4 whose
# proof git could not run; every other exit code below takes it back, and a
# call that is killed, or that cannot rewrite or take it back, leaves it:
# the job's close then cannot say done.
# The paths to commit come on stdin, NUL-separated, relative to the toplevel
# of the checkout it runs in. The rules are design section 6's; the exit
# codes are architecture 4.5's:
#   0  committed, the three proofs hold. stdout: the sha, one line.
#   1  nothing committed; HEAD, its branch and the index read as before, and
#      stderr names a file that was not named and that a hook changed, and a
#      named file whose content on disk a hook changed.
#   2  nothing committed, and the index could not be restored; stderr names
#      the copy of the index, which is kept.
#   3  committed, then undone: a hook put unnamed paths in it, or a hook
#      moved HEAD or a branch during the call (a failed git commit included),
#      and HEAD, its branch and the index read as at the start again.
#      stderr names each named file whose content on disk a hook changed and
#      each unnamed file a hook changed, which stay as the hook left them.
#   4  committed, and it stands (stdout: the sha): a hook changed an unnamed
#      path's index entry or file; a named file now differs from the commit
#      (a hook rewrote what was staged, as a formatter does: proof 3); or the
#      commit leaves a named path as its parent had it, though the scratch
#      index the helper stages the named paths into before any hook runs
#      holds a change for it. A named path git lists as AD (in the index,
#      gone from disk) commits nothing: the call exits 0 when another named
#      path commits, and 1 when every named path is AD, as git commit then
#      has nothing to commit.
#   5  cs could not put back where the work started (with --job, the
#      claim's unrestored records the call, and the job cannot close as
#      done); git committed, or, after a failed git commit, nothing is
#      committed:
#      - a hook put unnamed paths in the commit, and HEAD could not be moved
#        back;
#      - a hook moved HEAD or a branch during the call (a failed git commit
#        included), and the undo left something: a branch it may not move
#        (one from before the call that moved, onto the start included; one
#        checked out in another worktree; one not one commit atop the
#        start), a branch a hook deleted (the start's: HEAD stays as found),
#        a HEAD it could not put back, or a write that failed;
#      - the undo cannot list the branches or the worktrees, or cannot tell
#        its own commit (the start's branch, or a HEAD still detached, is not
#        one commit atop the start): it moves nothing.
#      stderr names what is left (HEAD, the start's branch, each branch left
#      or gone, the index, and the commit cs made when there is one it can
#      tell) and the named files whose content on disk a hook changed. It
#      names the unnamed files a hook changed when HEAD is back at the start,
#      and when HEAD could not be moved off a commit a hook filled with
#      unnamed paths (git status then reads against that commit); when a
#      HEAD or branch undo leaves HEAD elsewhere, it says it cannot tell.
# Runs in a subshell of its own, so its EXIT trap and its git variables stay
# its own; cs exits with the subshell's status.
run_commit_paths() {
    ( _commit_paths_main "$@" )
}

_commit_paths_usage() {
    error "Usage: cs -commit-paths -m <message> (--job <group>/<id> | --since <sha> --within <path>... --snapshot <file>) [--leave-file <file>] [--include-dirty <path>]... [--accept-shared] [--accept-head, with --job only], the paths on stdin, NUL-separated"
}

_commit_paths_main() {
    local msg="" since="" snap="" leave="" job="" accept_shared="" accept_head="" top head start startref index lock state tmp p cur began
    local -a within=()
    _commit_paths_include_dirty=()
    _commit_paths_peers=()
    _commit_paths_fenced=""
    local _commit_paths_closed="" _commit_paths_restore="" _commit_paths_settled=""
    _commit_paths_reviewed=""
    _commit_paths_operation=""
    _commit_paths_claim=""
    _commit_paths_claim_ref=""
    _commit_paths_sha=""
    _commit_paths_own=""
    _commit_paths_startref=""
    _commit_paths_mark=""
    _commit_paths_unproven_call=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -m | --since | --within | --snapshot | --leave-file | --include-dirty | --job)
                [ $# -ge 2 ] || _commit_paths_usage
                case "$1" in
                    -m) msg="$2" ;;
                    --since) since="$2" ;;
                    --within) within+=("$2") ;;
                    --snapshot) snap="$2" ;;
                    --leave-file) leave="$2" ;;
                    --include-dirty) _commit_paths_include_dirty+=("$2") ;;
                    --job) job="$2" ;;
                esac
                shift 2
                ;;
            --accept-shared) accept_shared=1; shift ;;
            --accept-head) accept_head=1; shift ;;
            *) _commit_paths_usage ;;
        esac
    done
    if [ -n "$job" ]; then
        [ -z "$since" ] && [ -z "$snap" ] && [ ${#within[@]} -eq 0 ] || _commit_paths_usage
        _commit_paths_from_job "$job" "$accept_head"
        within=("${_JOB_WRITES[@]}")
    elif [ -n "$accept_head" ]; then
        _commit_paths_usage
    fi
    { [ -n "$msg" ] || { [ -n "$accept_head" ] && [ -n "$_commit_paths_fenced" ]; }; } \
        && [ ${#within[@]} -gt 0 ] || _commit_paths_usage
    [ -n "$job" ] || { [ -n "$since" ] && [ -n "$snap" ]; } || _commit_paths_usage

    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cs-commit-paths.XXXXXX") || error "cannot make a scratch folder"
    # The trap runs after this function's locals are gone: it reads globals.
    _commit_paths_scratch="$tmp"
    _commit_paths_copy=""
    _commit_paths_keep_copy=""
    trap _commit_paths_cleanup EXIT
    # A signal that ends a --job call exits with its own code, never one of
    # the contract's: the EXIT trap of a shell a signal ends reads the status
    # of its last command, so the job's mark (_commit_paths_record_job) would
    # be taken back for a call that never said how it ended. A call without
    # --job keeps no mark, and a signal ends it as it ends any shell.
    if [ -n "$_commit_paths_claim" ]; then
        trap 'exit 129' HUP
        trap 'exit 130' INT
        trap 'exit 141' PIPE
        trap 'exit 143' TERM
    fi
    # Read where the caller named them, before the move to the toplevel. A
    # job's snapshot and left are the claim's, read under the lock below.
    if [ -z "$_commit_paths_claim" ] && [ -z "$_commit_paths_closed" ]; then
        { [ -f "$snap" ] && cp -- "$snap" "$tmp/snapshot"; } || error "cannot read the snapshot $snap"
        _commit_paths_status_records < "$tmp/snapshot" \
            || error "the snapshot $snap is not NUL-ended git status --porcelain=v1 records; nothing committed"
    fi
    if [ -n "$leave" ]; then
        { [ -f "$leave" ] && cp -- "$leave" "$tmp/left"; } || error "cannot read the leave file $leave"
    else
        : > "$tmp/left"
    fi
    cp -- "$tmp/left" "$tmp/left_new" || error "cannot copy the leave file into $tmp"

    # One git for every call: PATH's, found once, whatever _CS_GIT the caller
    # handed down. Every call, and every hook it starts (fsmonitor on a status
    # or a diff, the commit's hooks, reference-transaction), runs with the
    # lock's descriptor 9 closed, so a child a hook leaves running never
    # holds the lock past the call. The git function lives in this call's
    # subshell only. It runs git by its path: bash 3.2 hands a command run
    # through the command builtin a copy of a descriptor its redirection
    # closes.
    _commit_paths_git=$(type -P git) && [ -n "$_commit_paths_git" ] || error "git is not on PATH"
    _commit_paths_real_git=("$_commit_paths_git") _commit_paths_scratch_git=("$_commit_paths_git")
    mkdir "$tmp/indexes" || error "cannot create index scratch"
    if [ -n "${_request_current:-}" ] || [ -n "${_commit_paths_self_claim:-}" ]; then
        if [ -n "${_request_current:-}" ]; then
            [ -n "$_commit_paths_fenced" ] && [ "$_commit_paths_claim" = "${_request_claim:?}" ] &&
                [ "$_commit_paths_top" = "${_request_top:?}" ] || error "request claim changed"
        else
            # A self commit by request: the group runner checked this claim
            # (_group_request_execute), and the profile grants its checkout.
            [ -z "$_commit_paths_fenced" ] && [ -n "$_commit_paths_claim" ] &&
                [ "$_commit_paths_claim" -ef "$_commit_paths_self_claim" ] &&
                _commit_paths_top=$(_claim_checkout "$_commit_paths_claim") || error "self claim changed"
        fi
        tmp=$(cd -P -- "$tmp" && pwd -P) || error "cannot resolve scratch"
        _commit_paths_scratch="$tmp"
        mkdir "$tmp/private" || error "cannot create Git temporary directory"
        export TMPDIR="$tmp/private"
        local kind
        for kind in real scratch; do
            _fence_commit_profile "$_commit_paths_top" "$tmp" "$kind" "${within[@]}" > "$tmp/$kind.sb" &&
                sandbox-exec -f "$tmp/$kind.sb" /usr/bin/true 9>&- || error "committer profile unavailable"
        done
        _commit_paths_real_git=(sandbox-exec -f "$tmp/real.sb" "$_commit_paths_git")
        _commit_paths_scratch_git=(sandbox-exec -f "$tmp/scratch.sb" "$_commit_paths_git")
    fi
    git() {
        case "${GIT_INDEX_FILE:-}" in
            "$_commit_paths_scratch"/indexes/*) "${_commit_paths_scratch_git[@]}" "$@" 9>&- ;;
            *) "${_commit_paths_real_git[@]}" "$@" 9>&- ;;
        esac
    }
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    if [ -n "$_commit_paths_fenced" ]; then
        export GIT_WORK_TREE="$_commit_paths_top" GIT_DIR="$_commit_paths_top/.git"
    fi
    top=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ] \
        || error "$PWD is not in a git checkout"
    cd -- "$top" || error "cannot enter $top"

    {
        while IFS= read -r -d '' p || [ -n "$p" ]; do
            printf '%s\0' "$p"
        done
    } > "$tmp/named"

    # One helper at a time in a checkout. Its lock and its copy of the index
    # live in the checkout's git folder, so they never show in its status.
    index=$(_commit_paths_git_path "$top" index) || error "git cannot name the index of $top"
    lock=$(_commit_paths_lock_of "$top") || error "git cannot name a lock in $top"
    if [ -n "${_request_current:-}" ]; then
        [ "${_CS_LOCK_HELD:-}" = "$lock" ] && [ "${_request_lock:?}" = "$lock" ] ||
            error "request lost checkout lock"
    else
        _cs_lock "$lock" 30 \
            || error "another cs -commit-paths holds $lock; nothing committed, try again"
    fi
    # job-close holds the same lock while it judges a job, so a call that
    # waited behind a close finds its job closed and commits nothing.
    if [ -n "$_commit_paths_claim" ] && ! _commit_paths_job_open; then
        error "job $job was closed, or its claim released, while this call waited for $lock; nothing committed"
    fi
    # Every claim fact the checks below use is read under the lock, so a
    # call that waited behind another call of the job starts from what that
    # call recorded.
    if [ -n "$_commit_paths_closed" ]; then
        [ "$(_claim_active_operation "${_commit_paths_claim_ref%%/*}")" = "$_commit_paths_closed" ] \
            && _claim_has "$_commit_paths_closed" unresolved && [ ! -s "$tmp/named" ] \
            || error "job $job is closed; nothing committed"
        _commit_paths_reviewed="${_commit_paths_closed##*/}"
        : > "$tmp/snapshot"
    elif [ -n "$_commit_paths_claim" ]; then
        if [ -n "$_commit_paths_fenced" ]; then
            _claim_resume_operation "${_commit_paths_claim_ref%%/*}" "$accept_head" "" "$_commit_paths_history" "" "$_commit_paths_claim"
        fi
        _commit_paths_job_facts "$accept_shared" "$accept_head"
        since="$_commit_paths_job_since"
        snap="$_commit_paths_claim/snapshot"
        _claim_paths_fact "$_commit_paths_claim" snapshot > "$tmp/snapshot" || error "cannot read the snapshot $snap"
        _commit_paths_status_records < "$tmp/snapshot" \
            || error "the snapshot $snap is not NUL-ended git status --porcelain=v1 records; nothing committed"
        _claim_paths_fact "$_commit_paths_claim" left >> "$tmp/left" || error "cannot read $_commit_paths_claim/left"
    fi
    if [ -n "$accept_head" ]; then
        since=$(git rev-parse --verify -q HEAD) || error "$top has no commit yet"
        _commit_paths_job_branch=$(git symbolic-ref -q HEAD) || _commit_paths_job_branch=HEAD
    fi
    if [ -e "$index.lock" ] || [ -L "$index.lock" ]; then
        error "$index.lock exists: another git command holds the index, or one crashed; nothing committed"
    fi
    head=$(git rev-parse --verify -q HEAD) || error "$top has no commit yet"
    start=$(git rev-parse --verify -q "$since^{commit}") || error "--since $since names no commit"
    if [ -n "$_commit_paths_fenced" ] && [ "$head" != "$start" ]; then
        error "HEAD is $head, not the shared parent $start; review $head before using --accept-head; nothing committed"
    fi
    [ "$head" = "$start" ] || error "HEAD is $head, not $start, where the work started; nothing committed"
    startref=$(git symbolic-ref -q HEAD) || startref=""
    _commit_paths_startref="$startref"
    _commit_paths_parent="$head"
    if [ -n "$_commit_paths_claim" ]; then
        cur="${startref:-HEAD}"
        [ "$cur" = "$_commit_paths_job_branch" ] \
            || error "HEAD names $cur, not $_commit_paths_job_branch, where job $job started; nothing committed"
    fi
    for state in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG rebase-merge rebase-apply; do
        state=$(git rev-parse --git-path "$state") || error "git cannot name $state in $top"
        if [ -e "$state" ]; then
            error "a merge, rebase, cherry-pick, revert or bisect is in progress in $top; nothing committed"
        fi
    done

    if [ -n "$_commit_paths_settled" ] && [ -z "$_commit_paths_reviewed" ] && [ ! -s "$tmp/named" ]; then
        printf 'Settled recovery %s. Nothing new was committed.\n' "$_commit_paths_settled"
        return 0
    fi
    if [ -n "$_commit_paths_restore" ]; then
        [ ! -s "$tmp/named" ] || error "review the restore without naming commit paths"
        _commit_paths_review_restore "$_commit_paths_restore" "$head" "$startref" ||
            error "cannot record review of restore ${_commit_paths_restore##*/}"
        return 0
    fi
    cs_checkout_status "$top" "$tmp/before" || error "git status failed in $top"

    _commit_paths_paths < "$tmp/before" > "$tmp/changed"
    _commit_paths_paths < "$tmp/snapshot" > "$tmp/dirty"
    if [ -n "$_commit_paths_reviewed" ]; then
        _commit_paths_both "$tmp/named" "$tmp/changed" > "$tmp/to-commit" || error "cannot compare named paths"
        if [ ! -s "$tmp/to-commit" ]; then
            _commit_paths_review_head "$head" "$startref" || error "cannot record review of fenced operation $_commit_paths_reviewed"
            return 0
        fi
    fi
    [ -s "$tmp/named" ] || error "no paths on stdin; nothing committed"
    [ -n "$msg" ] || _commit_paths_usage
    # The checks of the named paths, each over all of them in turn. Lists are
    # compared sorted (_commit_paths_minus), never path by path through a file.
    while IFS= read -r -d '' p; do
        case "$p" in
            */) error "$p is a folder, not a file (an untracked repository?); nothing committed" ;;
        esac
    done < "$tmp/named"
    _commit_paths_minus "$tmp/named" "$tmp/changed" > "$tmp/unlisted" \
        || error "cs cannot compare the named paths with the ones git lists; nothing committed"
    if IFS= read -r -d '' p < "$tmp/unlisted"; then
        error "git does not list $p as changed under that exact name, and lists nothing under .cs/; nothing committed"
    fi
    while IFS= read -r -d '' p; do
        _commit_paths_in_set "$p" "${within[@]}" \
            || error "$p lies outside the write set; nothing committed"
    done < "$tmp/named"
    _commit_paths_both "$tmp/named" "$tmp/dirty" > "$tmp/named_dirty" \
        || error "cs cannot compare the named paths with the snapshot; nothing committed"
    while IFS= read -r -d '' p; do
        _commit_paths_included "$p" \
            || error "$p was already changed when the work started (the snapshot lists it); nothing committed"
    done < "$tmp/named_dirty"

    if [ -n "$_commit_paths_fenced" ]; then
        git diff --cached --name-only --no-renames -z "$head" > "$tmp/staged" \
            && _commit_paths_both "$tmp/named" "$tmp/staged" > "$tmp/staged_named" \
            || error "cannot verify the fenced index; nothing committed"
        if IFS= read -r -d '' p < "$tmp/staged_named"; then
            error "$p has staged changes; review the index before committing; nothing committed"
        fi
    fi

    # Drift: every path in the write set that changed after the snapshot is
    # named, or left by the caller.
    : > "$tmp/in_set"
    while IFS= read -r -d '' p; do
        if _commit_paths_in_set "$p" "${within[@]}"; then
            printf '%s\0' "$p" >> "$tmp/in_set"
        fi
    done < "$tmp/changed"
    cat -- "$tmp/dirty" "$tmp/named" "$tmp/left" > "$tmp/accounted" \
        && _commit_paths_minus "$tmp/in_set" "$tmp/accounted" > "$tmp/drift" \
        || error "cs cannot compare the paths that changed with the ones it was told of; nothing committed"
    if IFS= read -r -d '' p < "$tmp/drift"; then
        error "$p changed in the write set after the work started and is not named; name it, or leave it with --leave-file; nothing committed"
    fi

    # The mark that this call has begun is on disk before anything changes,
    # so a call that is killed, or whose end cs cannot write, still keeps
    # the job's close from saying done (_commit_paths_record_job).
    if [ -n "$_commit_paths_claim" ]; then
        if [ -n "$_commit_paths_fenced" ]; then
            _commit_paths_intent "$index" "${startref:-HEAD}" "$head" "$msg" \
                || error "cannot record fenced intent for $job; nothing committed"
        fi
        began=$(date +%s)
        if [ -n "$_commit_paths_fenced" ] && ! printf '%s %s\n' "$began" "$$" > "$_commit_paths_operation/begin"; then
            _commit_paths_cancel_setup
            error "cannot record fenced begin for $job; nothing committed"
        fi
        if ! _claim_set_unrestored "$_commit_paths_claim_ref" begin "$began" "$$"; then
            if [ -n "$_commit_paths_fenced" ]; then _commit_paths_cancel_setup; fi
            error "cs cannot write $_commit_paths_claim/unrestored, where a --job call marks that it has begun; nothing committed"
        fi
        if [ -n "$_commit_paths_fenced" ]; then
            # A crash from here on must stop even a peer that sees the old HEAD.
            cs_write_atomic "$_commit_paths_history/state" printf '%s\n%s\n%s\nblocked %s\n' \
                "$_commit_paths_job_branch" "$_commit_paths_parent" "$_commit_paths_fenced" "$job" \
                || {
                    _commit_paths_cancel_setup
                    _claim_set_unrestored "$_commit_paths_claim_ref" drop "$began" "$$" \
                        || error "cannot remove the begin mark for $job after failed publication setup; nothing committed"
                    error "cannot mark fenced publication for $job; nothing committed"
                }
        fi
        _commit_paths_mark="$began $$"
    fi
    _commit_paths_commit_and_prove "$msg" "$tmp" "$head" "$startref" "$index"
}

# The commit and its proofs: the only git commit in this file. The named
# paths are in <tmp>/named and the status from before in <tmp>/before; the
# caller holds the helper's lock. Exits with the contract's code, printing
# the sha when the commit stands.
_commit_paths_commit_and_prove() {  # message, tmp folder, HEAD before, its branch or "", index file
    local msg="$1" tmp="$2" prev="$3" startref="$4" index="$5" copy sha own p rc=0
    copy=$(_commit_paths_git_path "$PWD" cs-commit-paths-index) \
        && copy=$(cs_mktemp_in "$(_cs_path_dir "$copy")" "$(_cs_path_base "$copy").XXXXXX") \
        || error "cannot make a copy of the index in the git folder of $PWD; nothing committed"
    _commit_paths_copy="$copy"
    cp -- "$index" "$copy" || error "cannot copy $index; nothing committed"
    _commit_paths_untracked "$tmp/before" > "$tmp/untracked_all"
    _commit_paths_both "$tmp/named" "$tmp/untracked_all" > "$tmp/untracked" \
        || error "cs cannot compare the named paths with the untracked ones; nothing committed"
    _commit_paths_others "$tmp/before" "$tmp/o.before" > "$tmp/others.before" \
        || error "cannot read the files git lists as changed; nothing committed"
    # What git stages for each named path from disk now (its filters, file
    # mode and links as git reads them; nothing for a path absent from disk),
    # read from a scratch index the named paths are staged into before any
    # hook runs. The commit is checked against it below.
    if [ -n "$_commit_paths_fenced" ]; then
        cmp -s "$copy" "$_commit_paths_operation/index" || error "index changed since fenced intent"
    else
        cp -- "$index" "$tmp/indexes/expected.index" \
            && _commit_paths_stage_named "$tmp/indexes/expected.index" "$tmp" \
            && _commit_paths_entries "$tmp/indexes/expected.index" "$tmp/named" > "$tmp/expected" \
            || error "git cannot read the named paths into a scratch index; nothing committed"
    fi
    # The branches and HEAD before any hook can run: the undo moves only
    # what this reading allows (_commit_paths_rewind).
    _commit_paths_branches "$tmp/branches.before" \
        || error "git cannot list the branches of $PWD; nothing committed"
    if [ -n "$_commit_paths_fenced" ] && [ -s "$tmp/untracked" ]; then
        cp "$copy" "$tmp/indexes/intent.index" && GIT_INDEX_FILE="$tmp/indexes/intent.index" \
            git --literal-pathspecs add -N --pathspec-from-file="$tmp/untracked" --pathspec-file-nul \
            || error "cannot verify intent-to-add entries; nothing committed"
    fi
    if [ -s "$tmp/untracked" ] \
        && ! git --literal-pathspecs add -N --pathspec-from-file="$tmp/untracked" --pathspec-file-nul >&2; then
        _commit_paths_fail "$tmp" "$index" "$copy" "git add -N failed"
    fi
    if ! git --literal-pathspecs commit -q --only -m "$msg" \
        --pathspec-from-file="$tmp/named" --pathspec-file-nul >&2; then
        if _commit_paths_as_started "$tmp" "$prev" "$startref"; then
            _commit_paths_fail "$tmp" "$index" "$copy" "git commit failed"
        fi
        printf '%s\n' "git commit failed, and a hook moved HEAD or a branch during the call:" >&2
        _commit_paths_rewind "$tmp" "$prev" "$startref" "$index" "$copy" ""
    fi
    # The commit is the tip of what HEAD named at the start, one commit atop
    # the start.
    if ! sha=$(_commit_paths_landed "$prev" "$startref"); then
        if ! own=$(_commit_paths_own "$prev" "$startref"); then
            printf '%s\n' "git committed, but a hook moved HEAD or a branch during the call, and cs cannot name its commit:" >&2
            _commit_paths_leave_as_found "$tmp" "$prev" "$startref" "" "tell which commit is its own"
        fi
        printf '%s\n' "git committed $own, but a hook moved HEAD or a branch during the call:" >&2
        _commit_paths_rewind "$tmp" "$prev" "$startref" "$index" "$copy" "$own"
    fi
    _commit_paths_sha="$sha"

    # Proof 1: the commit's own diff names no path that was not named.
    git diff-tree -r --no-renames --name-only -z --no-commit-id "$prev" "$sha" > "$tmp/in_commit" \
        || _commit_paths_unproven "committed $sha, but git cannot list what it holds" "$sha"
    _commit_paths_minus "$tmp/in_commit" "$tmp/named" > "$tmp/extra" \
        || _commit_paths_unproven "committed $sha, but cs cannot compare what it holds with the named paths" "$sha"
    if [ -s "$tmp/extra" ]; then
        _commit_paths_undo "$tmp" "$prev" "$sha" "$index" "$copy"
    fi
    # A named path the commit leaves as its parent had it, though the
    # scratch index holds a change for it, was not committed. A named path
    # the commit changes to other content than the scratch index holds is a
    # hook's rewrite (a formatter's), which proof 3 compares with the file.
    # An AD path has no entry in the scratch index, so it commits nothing.
    GIT_INDEX_FILE="$tmp/indexes/committed.index" git read-tree "$sha" \
        && _commit_paths_entries "$tmp/indexes/committed.index" "$tmp/named" > "$tmp/committed" \
        && _commit_paths_records_differ "$tmp/expected" "$tmp/committed" > "$tmp/not_as_staged" \
        && _commit_paths_minus "$tmp/named" "$tmp/in_commit" > "$tmp/unchanged" \
        && _commit_paths_both "$tmp/not_as_staged" "$tmp/unchanged" > "$tmp/missing" \
        || _commit_paths_unproven "committed $sha, but cs cannot compare the named paths with what it holds" "$sha"
    if [ -s "$tmp/missing" ]; then
        printf '%s\n' "committed $sha, but it leaves these named paths as its parent had them, though they had changed at the call:" >&2
        _commit_paths_print "$tmp/missing"
        rc=4
    fi

    # Proof 2: no path that was not named changed in the index or on disk.
    cs_checkout_status "$PWD" "$tmp/after" || _commit_paths_unproven "committed $sha, but git status failed after it" "$sha"
    _commit_paths_others "$tmp/after" "$tmp/o.after" > "$tmp/others.after" \
        || _commit_paths_unproven "committed $sha, but cs cannot read the files git lists as changed after it" "$sha"
    _commit_paths_others_changed "$tmp" > "$tmp/changed_others" \
        || _commit_paths_unproven "committed $sha, but cs cannot compare the files git lists as changed before and after it" "$sha"
    if [ -s "$tmp/changed_others" ]; then
        printf '%s\n' "committed $sha, but a hook changed these files or index entries that were not named:" >&2
        _commit_paths_print "$tmp/changed_others"
        rc=4
    fi

    # Proof 3: each named path git still lists reads the same in the commit
    # and on disk; a stale index entry alone (a formatter's) is staged. A
    # path the commit deletes is never staged: a file there is a hook's.
    git diff-tree -r --no-renames --name-only -z --no-commit-id --diff-filter=D "$prev" "$sha" > "$tmp/deleted" \
        || _commit_paths_unproven "committed $sha, but git cannot list what it deletes" "$sha"
    _commit_paths_paths < "$tmp/after" > "$tmp/changed_after"
    : > "$tmp/stale"
    _commit_paths_both "$tmp/named" "$tmp/changed_after" > "$tmp/named_after" \
        && _commit_paths_both "$tmp/named_after" "$tmp/deleted" > "$tmp/written_again" \
        && _commit_paths_minus "$tmp/named_after" "$tmp/deleted" > "$tmp/to_check" \
        || _commit_paths_unproven "committed $sha, but cs cannot compare the named paths git lists after it" "$sha"
    while IFS= read -r -d '' p; do
        if git --no-optional-locks --literal-pathspecs diff --quiet "$sha" -- "$p" \
            && { [ -n "$_commit_paths_fenced" ] || git --literal-pathspecs add -- "$p" >&2; }; then
            continue
        fi
        printf '%s\0' "$p" >> "$tmp/stale"
    done < "$tmp/to_check"
    if [ -s "$tmp/written_again" ]; then
        printf '%s\n' "committed $sha, which deletes these files, but a hook wrote them again; cs left them unstaged:" >&2
        _commit_paths_print "$tmp/written_again"
        rc=4
    fi
    if [ -s "$tmp/stale" ]; then
        printf '%s\n' "committed $sha, but a hook changed what was staged, so these files differ from the commit:" >&2
        _commit_paths_print "$tmp/stale"
        rc=4
    fi
    if [ -n "$_commit_paths_fenced" ] && [ -s "$tmp/to_check" ] && [ -s "$tmp/in_commit" ]; then
        _commit_paths_align_named "$index" "$tmp" "$sha" "$startref" \
            || _commit_paths_unproven "committed $sha, but cs could not safely reconcile the named index entries; review the index" "$sha"
    fi
    printf '%s\n' "$sha"
    exit "$rc"
}

# Git commit --only can install the pre-hook entries even though the hook
# committed different blobs. Repair only those exact entries under Git's
# lock, keeping the live index (including unrelated staging) as the base.
_commit_paths_align_named() (  # index, scratch, proved commit, branch
    local index="$1" tmp="$2" sha="$3"
    ( set -C; : > "$index.lock" ) 2>/dev/null || return 1
    _commit_paths_align_lock="$index.lock"
    trap 'rm -f -- "$_commit_paths_align_lock"' EXIT
    git diff --cached --name-only --no-renames -z "$sha" > "$tmp/post-staged" \
        && _commit_paths_both "$tmp/to_check" "$tmp/post-staged" > "$tmp/repair" || return 1
    [ -s "$tmp/repair" ] || return 0
    _commit_paths_entries "$index" "$tmp/repair" > "$tmp/actual-repair" \
        && _commit_paths_entries "$tmp/indexes/expected.index" "$tmp/repair" > "$tmp/expected-repair" \
        && cmp -s "$tmp/actual-repair" "$tmp/expected-repair" || return 1
    cp "$index" "$tmp/indexes/repair.index" \
        && GIT_INDEX_FILE="$tmp/indexes/repair.index" git --literal-pathspecs restore --staged --source="$sha" \
            --pathspec-from-file="$tmp/repair" --pathspec-file-nul \
        && cat "$tmp/indexes/repair.index" > "$index.lock" \
        && _commit_paths_head_is "$sha" "$4" \
        && mv -f -- "$index.lock" "$index" || return 1
    trap - EXIT
)

# A hook put unnamed paths (<tmp>/extra) in commit <sha>: move HEAD back to
# <prev> only if it is still <sha>, put the index back from <copy>, and exit
# 3; exit 5 when HEAD cannot be moved back, 2 when the index cannot be put
# back. The undo leaves the files on disk as the hook left them and says so.
_commit_paths_undo() {  # tmp folder, prev, sha, index file, copy
    local tmp="$1" prev="$2" sha="$3" index="$4" copy="$5"
    if [ -n "$_commit_paths_fenced" ] && ! { _commit_paths_head_is "$sha" "$startref" && _commit_paths_index_known "$copy"; }; then
        _commit_paths_keep_copy=1
        printf '%s\n' "HEAD or the index changed before undo of $sha; review the checkout and saved index $copy" >&2
        _commit_paths_print "$tmp/extra"
        exit 5
    fi
    if ! git update-ref -m "cs -commit-paths: undo $sha" HEAD "$prev" "$sha" >&2; then
        printf '%s\n' "the commit $sha stands and holds paths that were not named, and cs could not undo it:" >&2
        _commit_paths_print "$tmp/extra"
        _commit_paths_print_others "$tmp"
        _commit_paths_print_named_lost "$tmp"
        exit 5
    fi
    _commit_paths_restore_index "$index" "$copy" \
        || _commit_paths_index_lost "undid the commit $sha, which a hook filled with paths that were not named, but the index could not be restored: $index.lock is held" "$copy"
    printf '%s\n' "undid the commit $sha: a hook put paths in it that were not named:" >&2
    _commit_paths_print "$tmp/extra"
    _commit_paths_print_others "$tmp"
    _commit_paths_print_named_lost "$tmp"
    exit 3
}

# After an undo or a failed git step: the files that were not named and that
# a hook changed, which stay as it left them, on stderr.
_commit_paths_print_others() {  # tmp folder, [the line that leads the list]
    local tmp="$1" lead="${2:-a hook also changed these files that were not named; they stay as it left them:}"
    if cs_checkout_status "$PWD" "$tmp/after" \
        && _commit_paths_others "$tmp/after" "$tmp/o.after" > "$tmp/others.after" \
        && _commit_paths_others_changed "$tmp" > "$tmp/changed_others"; then
        if [ -s "$tmp/changed_others" ]; then
            printf '%s\n' "$lead" >&2
            _commit_paths_print "$tmp/changed_others"
        fi
    else
        printf '%s\n' "cs cannot read the checkout now, so it cannot say whether a hook changed other files" >&2
    fi
}

# A hook moved HEAD or a branch during the call: put back where the work
# started, deciding what to move from <tmp>/branches.before, the reading taken
# before git commit ran, never from HEAD as hooks left it. A branch moves back
# to <prev> only when it is the start's branch or that reading had no such
# branch, when no other worktree has it checked out (git worktree list, read
# now), and when its tip is now one commit whose only parent is <prev>; any
# other branch that moved, or is gone, stays and is named: a branch from
# before the call may hold a peer's commit made in a sibling worktree. HEAD
# then names the start's branch again (or <prev>, detached), unless that
# branch is gone, when HEAD stays as found: cs never points HEAD at a branch
# that does not exist. The
# index is put back only when HEAD reads as at the start. Exits 3 when HEAD,
# its branch and the index read as at the start and nothing is left; else 5,
# naming what is left and <own>, the commit cs made, when it is known.
_commit_paths_rewind() {  # tmp folder, prev, start's branch or "", index file, copy, own commit or ""
    local tmp="$1" prev="$2" startref="$3" index="$4" copy="$5" own="$6"
    local ref old new nowref v top wt startgone="" head_ok="" index_ok="" left="$tmp/rewind_left"
    _commit_paths_own="$own"
    : > "$left"
    if ! _commit_paths_branches "$tmp/branches.after" \
        || ! _commit_paths_branch_changes "$tmp/branches.before" "$tmp/branches.after" > "$tmp/branch_changes"; then
        _commit_paths_leave_as_found "$tmp" "$prev" "$startref" "$own" "list the branches"
    fi
    if [ -s "$tmp/branch_changes" ] \
        && ! { top=$(git rev-parse --show-toplevel) && git worktree list --porcelain -z > "$tmp/worktrees"; }; then
        _commit_paths_leave_as_found "$tmp" "$prev" "$startref" "$own" "list the worktrees"
    fi
    while read -r ref old new; do
        if [ "$new" = - ]; then
            printf '  %s\n' "$ref is gone; it was at $old" >> "$left"
            if [ "$ref" = "$startref" ]; then
                startgone=1
            fi
        elif [ "$new" = "$prev" ] && [ "$old" = - ]; then
            :
        elif wt=$(_commit_paths_checked_out_elsewhere "$tmp/worktrees" "$ref" "$top"); then
            printf '  %s\n' "$ref is at $new and checked out in $wt, so cs left it" >> "$left"
        elif [ "$old" != - ] && [ "$old" != "$prev" ]; then
            printf '  %s\n' "$ref is at $new; it was at $old, not at the start, so cs left it" >> "$left"
        elif [ "$old" != - ] && [ "$ref" != "$startref" ]; then
            printf '  %s\n' "$ref is at $new; it was at the start before the call, so cs left it" >> "$left"
        elif _commit_paths_one_atop "$new" "$prev"; then
            if git update-ref -m "cs -commit-paths: undo $new" "$ref" "$prev" "$new" >&2; then
                printf '  %s\n' "moved $ref back from $new to $prev" >&2
            else
                printf '  %s\n' "$ref is at $new; cs could not move it back" >> "$left"
            fi
        else
            printf '  %s\n' "$ref is at $new, not one commit atop the start, so cs left it" >> "$left"
        fi
    done < "$tmp/branch_changes"
    nowref=$(git symbolic-ref -q HEAD) || nowref=""
    v=$(git rev-parse --verify -q HEAD) || v=""
    if [ -n "$startref" ]; then
        if [ -z "$startgone" ] && [ "$nowref" != "$startref" ]; then
            if [ -z "$nowref" ] && [ -n "$v" ] && [ "$v" != "$prev" ] && ! _commit_paths_one_atop "$v" "$prev"; then
                printf '  %s\n' "HEAD was detached at $v, which no branch may hold now" >> "$left"
            fi
            if git symbolic-ref -m "cs -commit-paths: back to $startref" HEAD "$startref" >&2; then
                printf '  %s\n' "pointed HEAD at $startref again" >&2
            fi
        fi
    elif [ -n "$nowref" ] || { [ "$v" != "$prev" ] && _commit_paths_one_atop "$v" "$prev"; }; then
        if git update-ref --no-deref -m "cs -commit-paths: back to $prev" HEAD "$prev" >&2; then
            printf '  %s\n' "moved HEAD back to $prev" >&2
        fi
    elif [ "$v" != "$prev" ]; then
        printf '  %s\n' "HEAD is detached at $v, not one commit atop the start, so cs left it" >> "$left"
    fi
    if _commit_paths_head_is "$prev" "$startref"; then
        head_ok=1
        if _commit_paths_restore_index "$index" "$copy" && cmp -s -- "$index" "$copy"; then
            index_ok=1
        fi
    fi
    if [ -n "$head_ok" ] && [ -n "$index_ok" ] && [ ! -s "$left" ]; then
        printf '%s\n' "cs put HEAD back to $(_commit_paths_head_text "$startref" "$prev") and the index as it was: the call commits nothing" >&2
        _commit_paths_print_others "$tmp"
        _commit_paths_print_named_lost "$tmp"
        exit 3
    fi
    printf '%s\n' "cs could not put back where the work started, $(_commit_paths_head_text "$startref" "$prev"); left:" >&2
    cat -- "$left" >&2
    if [ -z "$head_ok" ]; then
        printf '  %s\n' "HEAD is $(_commit_paths_head_now)" "the index is as git left it" >&2
    elif [ -z "$index_ok" ]; then
        _commit_paths_keep_copy=1
        printf '  %s\n' "the index is not as it was; the index from before the call is kept at $copy" >&2
    fi
    if [ -n "$own" ]; then
        printf '  %s\n' "the commit cs made is $own" >&2
    fi
    # git status reads against HEAD: with HEAD elsewhere every file it lists
    # would read as a hook's change.
    if [ -n "$head_ok" ]; then
        _commit_paths_print_others "$tmp"
    else
        printf '%s\n' "HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named" >&2
    fi
    _commit_paths_print_named_lost "$tmp"
    exit 5
}

# The undo cannot read what it needs to decide what it may move: it moves
# nothing, leaving HEAD, the branches and the index as git left them, and
# exits 5 naming them and <own>, the commit cs made, when it is known.
_commit_paths_leave_as_found() {  # tmp folder, prev, start's branch or "", own commit or "", what cs cannot read
    local tmp="$1" prev="$2" startref="$3" own="$4" v
    _commit_paths_own="$own"
    printf '%s\n' "cs put nothing back, as it cannot $5; left:" >&2
    printf '  %s\n' "HEAD is $(_commit_paths_head_now)" >&2
    if [ -n "$startref" ]; then
        if v=$(git rev-parse --verify -q "$startref"); then
            printf '  %s\n' "$startref is at $v" >&2
        else
            printf '  %s\n' "$startref is gone" >&2
        fi
    fi
    printf '  %s\n' "the index is as git left it" >&2
    if [ -n "$own" ]; then
        printf '  %s\n' "the commit cs made is $own" >&2
    fi
    if _commit_paths_head_is "$prev" "$startref"; then
        _commit_paths_print_others "$tmp"
    else
        printf '%s\n' "HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named" >&2
    fi
    _commit_paths_print_named_lost "$tmp"
    exit 5
}

# The path of a worktree other than <top> that has <ref> checked out, from
# the NUL-ended records of git worktree list --porcelain -z; fails when none
# has.
_commit_paths_checked_out_elsewhere() {  # worktrees file, ref, top
    local rec path=""
    while IFS= read -r -d '' rec; do
        case "$rec" in
            "worktree "*)
                path="${rec#worktree }"
                ;;
            "branch $2")
                if ! [ "$path" -ef "$3" ]; then
                    printf '%s\n' "$path"
                    return 0
                fi
                ;;
        esac
    done < "$1"
    return 1
}

# After an undo or a failed git step: the named paths whose file on disk no
# longer holds what git staged from it into the scratch index at the call
# (<tmp>/expected), as a hook's edit or git reset --hard leaves them, on
# stderr.
_commit_paths_print_named_lost() {  # tmp folder
    local tmp="$1"
    if cp -- "$tmp/indexes/expected.index" "$tmp/indexes/now.index" \
        && _commit_paths_stage_named "$tmp/indexes/now.index" "$tmp" \
        && _commit_paths_entries "$tmp/indexes/now.index" "$tmp/named" > "$tmp/now" \
        && _commit_paths_records_differ "$tmp/expected" "$tmp/now" > "$tmp/named_lost"; then
        if [ -s "$tmp/named_lost" ]; then
            printf '%s\n' "these named files no longer hold on disk what they held at the call:" >&2
            _commit_paths_print "$tmp/named_lost"
        fi
    else
        printf '%s\n' "cs cannot read the named files now, so it cannot say whether they still hold what they held at the call" >&2
    fi
}

# Stages the named paths (<tmp>/named) into <index file> as git commit --only
# does: a path lstat cannot find, one beyond a link included, leaves the
# index; any other is added with its filters, file mode and link, a file or a
# link taking the place of a tracked folder (--replace).
_commit_paths_stage_named() {  # index file, tmp folder
    local p
    : > "$2/named.absent"
    : > "$2/named.present"
    while IFS= read -r -d '' p; do
        if [ -e "$p" ] || [ -L "$p" ]; then
            printf '%s\0' "$p" >> "$2/named.present"
        else
            printf '%s\0' "$p" >> "$2/named.absent"
        fi
    done < "$2/named"
    GIT_INDEX_FILE="$1" git --literal-pathspecs update-index --force-remove -z --stdin < "$2/named.absent" >&2 \
        && GIT_INDEX_FILE="$1" git --literal-pathspecs update-index --add --remove --replace -z --stdin < "$2/named.present" >&2
}

# The branches, one "<refname> <sha>" line each, sorted by name, into <file>.
_commit_paths_branches() {  # out file
    git for-each-ref --format='%(refname) %(objectname)' refs/heads > "$1.raw" \
        && env LC_ALL=C sort "$1.raw" > "$1"
}

# The branches that differ between two _commit_paths_branches files, one
# "<refname> <before> <after>" line each, "-" for a side that has no such
# branch.
_commit_paths_branch_changes() {  # before file, after file
    env LC_ALL=C join -a 1 -a 2 -e - -o 0,1.2,2.2 "$1" "$2" > "$1.joined" || return 1
    awk '$2 != $3' "$1.joined"
}

# True when <commit> has one parent, and it is <prev>.
_commit_paths_one_atop() {  # commit, prev
    [ -n "$1" ] && [ "$(git rev-parse --verify -q "$1^")" = "$2" ] \
        && ! git rev-parse --verify -q "$1^2" > /dev/null
}

# True when HEAD names what it named at the start and reads <prev>, and every
# branch that was there then is where it was; a branch a hook made is no move.
_commit_paths_as_started() {  # tmp folder, prev, start's branch or ""
    local nowref ref old new
    nowref=$(git symbolic-ref -q HEAD) || nowref=""
    [ "$nowref" = "$3" ] && [ "$(git rev-parse --verify -q HEAD)" = "$2" ] || return 1
    _commit_paths_branches "$1/branches.after" \
        && _commit_paths_branch_changes "$1/branches.before" "$1/branches.after" > "$1/branch_changes" || return 1
    while read -r ref old new; do
        [ "$old" = - ] || return 1
    done < "$1/branch_changes"
}

# The commit git made, when it landed as a plain commit does: HEAD names what
# it named at the start and its tip is one commit atop <prev>. Prints that
# tip. Another branch that moved during the call is not this call's: a peer
# in a sibling worktree may have committed to it.
_commit_paths_landed() {  # prev, start's branch or ""
    local nowref v
    nowref=$(git symbolic-ref -q HEAD) || nowref=""
    [ "$nowref" = "$2" ] || return 1
    v=$(git rev-parse --verify -q HEAD) && _commit_paths_one_atop "$v" "$1" || return 1
    printf '%s\n' "$v"
}

# The commit cs made: the tip of what HEAD named at the start (the start's
# branch, or a HEAD still detached) when it is one commit atop <prev>. Fails
# when it is not: cs then cannot tell its own commit and undoes nothing.
_commit_paths_own() {  # prev, start's branch or ""
    local v=""
    if [ -n "$2" ]; then
        v=$(git rev-parse --verify -q "$2") || v=""
    elif ! git symbolic-ref -q HEAD > /dev/null; then
        v=$(git rev-parse --verify -q HEAD) || v=""
    fi
    _commit_paths_one_atop "$v" "$1" || return 1
    printf '%s\n' "$v"
}

# True when HEAD is <sha> and names <branch> ("": detached).
_commit_paths_head_is() {  # sha, branch or ""
    local ref
    ref=$(git symbolic-ref -q HEAD) || ref=""
    [ "$ref" = "$2" ] && [ "$(git rev-parse --verify -q HEAD)" = "$1" ]
}

# HEAD as it reads now, in the words of _commit_paths_head_text.
_commit_paths_head_now() {
    local ref sha
    ref=$(git symbolic-ref -q HEAD) || ref=""
    sha=$(git rev-parse --verify -q HEAD) || sha=""
    _commit_paths_head_text "$ref" "$sha"
}

# "<branch> at <sha>", "<branch>, which has no commit", or "a detached HEAD
# at <sha>".
_commit_paths_head_text() {  # branch or "", sha or ""
    if [ -z "$1" ]; then
        printf 'a detached HEAD at %s' "${2:-no commit}"
    elif [ -z "$2" ]; then
        printf '%s, which has no commit' "$1"
    else
        printf '%s at %s' "$1" "$2"
    fi
}

# A git step failed after the copy, and HEAD and its branch read as at the
# start: put the index back and exit 1, naming the files that were not named
# and that a hook changed; or exit 2 naming the copy when the index cannot be
# put back.
_commit_paths_fail() {  # tmp folder, index file, copy, what failed
    _commit_paths_restore_index "$2" "$3" \
        || _commit_paths_index_lost "$4, and the index could not be restored: $2.lock is held" "$3"
    _commit_paths_print_others "$1" "a hook changed these files that were not named; they stay as it left them:"
    _commit_paths_print_named_lost "$1"
    error "$4; the index is as it was; nothing committed"
}

# Exit 2: the index could not be put back. The copy is kept and named.
_commit_paths_index_lost() {  # message, copy
    _commit_paths_keep_copy=1
    printf "${RED}Error: %s${NC}\n" "$1; the index from before the call is kept at $2" >&2
    exit 2
}

# The commit stands and cs cannot prove what it holds or left (git failed
# reading it): exit 4, saying why, with the sha on stdout when it is known.
# With --job, the call's mark becomes a line naming the commit
# (_commit_paths_record_job), which keeps the job's close from saying done.
_commit_paths_unproven() {  # message, sha or ""
    _commit_paths_unproven_call=1
    printf '%s\n' "$1" >&2
    [ -z "$2" ] || printf '%s\n' "$2"
    exit 4
}

# Git commit --only may have installed the named entries or left the old
# index. Refuse to overwrite any other staging, even after moving HEAD back.
_commit_paths_index_known() {
    local tmp="$_commit_paths_scratch" candidate
    git ls-files -v -s -z > "$tmp/current.entries" || return 1
    for candidate in "$1" "$tmp/indexes/expected.index" "$tmp/indexes/intent.index"; do
        [ -f "$candidate" ] || continue
        GIT_INDEX_FILE="$candidate" git ls-files -v -s -z > "$tmp/known.entries" || return 1
        if cmp -s "$tmp/known.entries" "$tmp/current.entries"; then return 0; fi
    done
    return 1
}

# git's own protocol for replacing the index: write index.lock with an
# exclusive create, then rename it over the index. Fails, holding nothing,
# when index.lock exists.
_commit_paths_restore_index() {  # index file, copy
    ( set -C; cat -- "$2" > "$1.lock" ) 2>/dev/null || return 1
    if [ -n "$_commit_paths_fenced" ] && ! _commit_paths_index_known "$2"; then
        rm -f -- "$1.lock"
        echo "the index changed during the call; its current entries were preserved" >&2
        return 1
    fi
    if ! mv -f -- "$1.lock" "$1"; then
        rm -f -- "$1.lock"
        return 1
    fi
}

# Removes the scratch folder, and the copy of the index unless exit 2 keeps it.
_commit_paths_cleanup() {
    local rc=$?
    [ -z "$_commit_paths_claim" ] || _commit_paths_record_job "$rc"
    rm -rf -- "$_commit_paths_scratch"
    [ -z "$_commit_paths_copy" ] || [ -n "$_commit_paths_keep_copy" ] || rm -f -- "$_commit_paths_copy"
}

# One line per NUL-ended path of <file>, indented, on stderr.
_commit_paths_print() {  # file
    local p
    while IFS= read -r -d '' p; do
        printf '  %s\n' "$p" >&2
    done < "$1"
    [ -z "$_commit_paths_claim" ] || cat -- "$1" >> "$_commit_paths_scratch/printed"
}

# The entries of NUL-ended list <a> that are not in list <b>, NUL-ended, each
# once, in byte order. In the sorted union of a, b and b again, each made
# unique first, an entry only in a reads once and every other entry two or
# three times. Fails when sort fails.
_commit_paths_minus() {  # list a, list b
    local o
    o=$(mktemp "$_commit_paths_scratch/set.XXXXXX") || return 1
    env LC_ALL=C sort -z -u -- "$1" > "$o.a" && env LC_ALL=C sort -z -u -- "$2" > "$o.b" \
        && env LC_ALL=C sort -z -- "$o.a" "$o.b" "$o.b" > "$o.s" || return 1
    _commit_paths_once < "$o.s"
}

# The entries of NUL-ended list <a> that are also in list <b>, NUL-ended,
# each once, in byte order. Fails when sort fails.
_commit_paths_both() {  # list a, list b
    local o
    o=$(mktemp "$_commit_paths_scratch/set.XXXXXX") || return 1
    _commit_paths_minus "$1" "$2" > "$o" && _commit_paths_minus "$1" "$o"
}

# The NUL-ended entries of sorted stdin that occur there once, in order.
_commit_paths_once() {
    local e prev="" n=0
    while IFS= read -r -d '' e; do
        if [ "$n" -gt 0 ] && [ "$e" = "$prev" ]; then
            n=$((n + 1))
            continue
        fi
        if [ "$n" -eq 1 ]; then
            printf '%s\0' "$prev"
        fi
        prev="$e"
        n=1
    done
    if [ "$n" -eq 1 ]; then
        printf '%s\0' "$prev"
    fi
}

# NUL-ended records of the paths git lists, each
# "<fact>\t<path>": one "w <hash> <XY> <x>" per path, the hash of what is on
# disk there (of a link's target text; "-" for nothing or a folder), its
# status letters and "x" for a regular file with its executable bit set
# ("-" otherwise), and its index entries as git ls-files -s prints them ("<mode>
# <blob> <stage>"). git status reads the same for a file modified before and
# after a hook's edit, or restaged; the hash and the entries do not.
# The regular files are hashed in one git hash-object --stdin-paths call,
# which reads a name per line and unquotes one that starts with a double
# quote; a link, or a name that starts with a double quote or holds a
# newline or a carriage return, is hashed alone. Fails when a file cannot be
# read. Its lists are made at <scratch prefix>.*.
_commit_paths_others() {  # status file, scratch prefix
    local rec p h xy pre="$2"
    : > "$pre.batch"
    : > "$pre.codes"
    : > "$pre.paths"
    # List peer index entries even when the working file is clean.
    if [ "${#_commit_paths_peers[@]}" -gt 0 ]; then
        printf '%s\0' "${_commit_paths_peers[@]}" >> "$pre.paths" || return 1
    fi
    while IFS= read -r -d '' rec; do
        p="${rec:3}"
        if [ "${#_commit_paths_peers[@]}" -gt 0 ] && _commit_paths_in_set "$p" "${_commit_paths_peers[@]}"; then
            continue
        fi
        xy="${rec:0:2}"
        printf '%s\0' "$p" >> "$pre.paths"
        if [ -L "$p" ]; then
            h=$(readlink -- "$p" | git hash-object --stdin) || return 1
            xy="$xy -"
        elif [ ! -f "$p" ]; then
            h="-"
            xy="$xy -"
        else
            if [ -x "$p" ]; then
                xy="$xy x"
            else
                xy="$xy -"
            fi
            case "$p" in
                '"'* | *$'\n'* | *$'\r'*)
                    h=$(git hash-object --no-filters -- "$p") || return 1
                    ;;
                *)
                    printf '%s\n' "$p" >> "$pre.batch"
                    printf '%s\0' "$xy" >> "$pre.codes"
                    continue
                    ;;
            esac
        fi
        printf 'w %s %s\t%s\0' "$h" "$xy" "$p"
    done < "$1"
    if [ -s "$pre.paths" ]; then
        # xargs runs a program, not the git function: the same git, by its
        # path, with the lock's descriptor closed here too.
        xargs -0 "${_commit_paths_real_git[@]}" --literal-pathspecs ls-files -s -z -- < "$pre.paths" 9>&- || return 1
    fi
    [ -s "$pre.batch" ] || return 0
    git hash-object --no-filters --stdin-paths < "$pre.batch" > "$pre.hashes" || return 1
    [ "$(wc -l < "$pre.batch")" -eq "$(wc -l < "$pre.hashes")" ] || return 1
    while IFS= read -r p <&3; do
        IFS= read -r h <&4 && IFS= read -r -d '' xy <&5 || return 1
        printf 'w %s %s\t%s\0' "$h" "$xy" "$p"
    done 3< "$pre.batch" 4< "$pre.hashes" 5< "$pre.codes"
}

# The paths that were not named whose record is in one of <tmp>/others.before
# and <tmp>/others.after (_commit_paths_others) and not the other, NUL-ended,
# each once, in byte order: in the sorted union of the two, a record that did
# not change reads twice and one that changed once. Fails when sort fails.
_commit_paths_others_changed() {  # tmp folder
    _commit_paths_records_differ "$1/others.before" "$1/others.after" > "$1/others.paths" \
        && _commit_paths_minus "$1/others.paths" "$1/named"
}

# The paths whose NUL-ended "<fact>\t<path>" records are in one of two lists
# and not the other, NUL-ended, each once, in byte order: in the sorted union
# of the two, a record found in both reads twice and one that changed once.
# Fails when sort fails.
_commit_paths_records_differ() {  # records, records
    local o rec tab=$'\t'
    o=$(mktemp "$_commit_paths_scratch/set.XXXXXX") || return 1
    env LC_ALL=C sort -z -- "$1" "$2" > "$o.s" || return 1
    _commit_paths_once < "$o.s" > "$o.once"
    : > "$o.paths"
    while IFS= read -r -d '' rec; do
        printf '%s\0' "${rec#*$tab}" >> "$o.paths"
    done < "$o.once"
    env LC_ALL=C sort -z -u -- "$o.paths"
}

# The entries of <index file> for the NUL-ended paths of <named file>, as git
# ls-files -s -z prints them ("<mode> <blob> <stage>\t<path>").
_commit_paths_entries() {  # index file, named file
    local -a reader=("${_commit_paths_real_git[@]}")
    case "$1" in */indexes/*) reader=("${_commit_paths_scratch_git[@]}") ;; esac
    GIT_INDEX_FILE="$1" xargs -0 "${reader[@]}" --literal-pathspecs ls-files -s -z -- < "$2" 9>&-
}

# The paths git lists as untracked in <status file>, NUL-ended.
_commit_paths_untracked() {  # status file
    local rec
    while IFS= read -r -d '' rec; do
        case "$rec" in
            '?? '*) printf '%s\0' "${rec:3}" ;;
        esac
    done < "$1"
}

# True when <path> lies in a write-set entry: the entry itself, or under it
# as a folder. "." is the whole checkout.
_commit_paths_in_set() {  # path, write-set entry...
    local p="$1" w
    shift
    for w in "$@"; do
        case "$w" in
            . | ./) return 0 ;;
        esac
        case "$p" in
            "$w" | "${w%/}"/*) return 0 ;;
        esac
    done
    return 1
}

# True when stdin is empty or NUL-ended git status --porcelain=v1 records,
# each "XY path": two status letters, a space and a path.
_commit_paths_status_records() {
    local rec=""
    while IFS= read -r -d '' rec; do
        case "$rec" in
            [\ MADRCUT?!][\ MADRCUT?!]\ ?*) ;;
            *) return 1 ;;
        esac
    done
    [ -z "$rec" ]
}

# The paths of the NUL-ended "XY path" status records on stdin, NUL-ended.
_commit_paths_paths() {
    local rec
    while IFS= read -r -d '' rec; do
        printf '%s\0' "${rec:3}"
    done
}

# True when the caller let <path> through with --include-dirty.
_commit_paths_included() {  # path
    local i
    [ ${#_commit_paths_include_dirty[@]} -gt 0 ] || return 1
    for i in "${_commit_paths_include_dirty[@]}"; do
        [ "$i" != "$1" ] || return 0
    done
    return 1
}

# The helper's lock of the checkout <folder> lies in: cs-commit-paths.lock
# in its git folder (git rev-parse --git-path, read in <folder>), absolute.
# One helper call at a time holds it, from before it reads the checkout
# until its EXIT trap has recorded a job's commit; job-close holds it while
# it judges a job, so no commit lands in a claim being closed.
_commit_paths_lock_of() {  # folder in the checkout
    local p
    p=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; cd -- "$1" && git rev-parse --git-path cs-commit-paths.lock) 2>/dev/null ) \
        && [ -n "$p" ] || return 1
    case "$p" in
        /*) printf '%s\n' "$p" ;;
        *) printf '%s\n' "$1/$p" ;;
    esac
}

# True when the claim the --job call read still names its job and the job
# has no outcome.
_commit_paths_job_open() {
    [ "$(_claim_names "$_commit_paths_claim/claim")" = "$_commit_paths_job_names" ] \
        && ! _job_closed "$_commit_paths_job_dir"
}

# The absolute path of <name> in the git folder of the checkout at
# <toplevel> (git rev-parse --git-path).
_commit_paths_git_path() {  # toplevel, name
    local p
    p=$(git rev-parse --git-path "$2") && [ -n "$p" ] || return 1
    case "$p" in
        /*) printf '%s\n' "$p" ;;
        *) printf '%s\n' "$1/$p" ;;
    esac
}

# --job <group>/<id>: the job and the claim on the checkout it runs in.
# Sets _commit_paths_claim (the claim folder) and, through _job_record,
# _JOB_WRITES. Errors, committing nothing, when the claim does not name the
# job or does not hold its take and snapshot, when another session than
# the taker runs it, and when the job is closed or a read job. The claim's
# facts are read later, under the helper's lock (_commit_paths_job_facts).
_commit_paths_from_job() {  # group/id, [accept head]
    local group="${1%%/*}" id="${1#*/}" rec top dir rc=0 line taker="" one
    case "$1" in
        */*) ;;
        *) error "cs -commit-paths: --job takes <group>/<id>, not $1" ;;
    esac
    { ( validate_session_name "$group" ) > /dev/null 2>&1 && _job_id_ok "$id"; } \
        || error "cs -commit-paths: --job takes <group>/<id>, not $1"
    # The taker is a session name, as the group is, before either is
    # resolved: a path that leads to the taker's folder is no taker.
    # A feature (<base>@<task>) is checked as a name that refers to a
    # session, as validate_session_name admits no @.
    if [ -n "${CLAUDE_SESSION_NAME:-}" ]; then
        case "$CLAUDE_SESSION_NAME" in
            *@*) ( validate_session_ref "$CLAUDE_SESSION_NAME" ) > /dev/null 2>&1 ;;
            *) ( validate_session_name "$CLAUDE_SESSION_NAME" ) > /dev/null 2>&1 ;;
        esac || error "cs -commit-paths: CLAUDE_SESSION_NAME is not a session name: $CLAUDE_SESSION_NAME; nothing committed"
    fi
    # The group and the taker are compared by their folder's one name, as
    # the claim records them, whatever spelling or link names them here. A
    # group whose folder only links reach has no one name, and is refused,
    # saying how to finish an open job of it.
    one=$(_session_entry_name "$group") \
        || error "cs -commit-paths: the group $(_group_link_only_why_open "$group"); nothing committed"
    group="$one"
    if _job_record "$SESSIONS_ROOT/$group" "$id" && [ "$_JOB_FENCED" = yes ]; then
        # A closed job may only acknowledge its parked operation, never
        # stage paths. Require the original checkout back under its key.
        if [ -n "${2:-}" ] && _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$id"; then
            _commit_paths_closed=$(_claim_member_pending "$_JOB_MEMBER") || exit 1
            local op="$_commit_paths_closed"
            [ -n "$op" ] && _claim_has "$op" intent && _claim_has "$op" claim \
                && _commit_paths_claim_ref=$(sed -n 3p "$op/intent") \
                && [ "${_commit_paths_claim_ref#*/}" = "fenced/$group@$id" ] \
                && _commit_paths_history=$(_claim_head_dir "$_commit_paths_claim_ref") \
                && _commit_paths_fenced=$(sed -n 4p "$op/intent") \
                && _commit_paths_top=$(sed -n 's/^path: //p' "$op/claim") \
                && _claim_fenced_repo "${_commit_paths_claim_ref%%/*}" "$_commit_paths_top" "$_JOB_MEMBER" \
                || error "cannot identify the unresolved checkout for $1; nothing committed"
            if [ -n "${CLAUDE_SESSION_NAME:-}" ] && [ "$(_session_entry_name "$CLAUDE_SESSION_NAME" || :)" != "$_JOB_MEMBER" ]; then
                error "job $1 was taken by session $_JOB_MEMBER, not $CLAUDE_SESSION_NAME; nothing committed"
            fi
            return 0
        fi
        dir=$(_claim_naming_job "$group" "$id") && top=$(_claim_checkout "$dir") \
            && _claim_fenced_repo "$(_claim_identity "$top")" "$top" "$_JOB_MEMBER" \
            || error "cannot identify the fenced checkout for $1; nothing committed"
        _commit_paths_top="$top"
        _commit_paths_fenced=$(_claim_generation "$dir") || error "cannot identify the generation of $1"
    else
        rec=$(cs_checkout_key "$PWD") || error "cs cannot read the checkout of $PWD; nothing committed"
        top="${rec#*$'\037'}"
        dir=$(_claim_of_job "$PWD" "$group" "$id") || rc=$?
        case "$rc" in
            0) ;;
            1) error "the claim on $top is not job $1's; nothing committed" ;;
            *) error "cs cannot read the claim on $top; nothing committed" ;;
        esac
    fi
    _commit_paths_claim_ref=$(_claim_ref_of "$dir") || error "invalid claim folder: $dir"
    _commit_paths_history=$(_claim_head_dir "$_commit_paths_claim_ref") || error "invalid history for $dir"
    if [ "$dir" != "$_commit_paths_history" ] && [ -z "$_commit_paths_fenced" ]; then
        error "job $1 no longer matches its fenced reservation"
    fi
    for line in taken snapshot; do
        _claim_has "$dir" "$line" || error "job $1 has no $line in $dir yet; nothing committed"
    done
    for line in head branch; do
        # Fenced facts can be restored only after acquiring the lock.
        [ -z "$_commit_paths_fenced" ] || break
        _claim_has "$_commit_paths_history" "$line" || error "job $1 has no $line in $_commit_paths_history yet; nothing committed"
    done
    taker=$(_claim_taken_field "$dir" session)
    if [ -n "${CLAUDE_SESSION_NAME:-}" ] && [ "$(_session_entry_name "$CLAUDE_SESSION_NAME" || :)" != "$taker" ]; then
        error "job $1 was taken by session ${taker:-?}, not $CLAUDE_SESSION_NAME; nothing committed"
    fi
    _job_record "$SESSIONS_ROOT/$group" "$id" || error "group $group has no job $id; nothing committed"
    ! _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$id" || error "job $1 is closed; nothing committed"
    [ "$_JOB_MODE" = write ] || error "job $1 is a read job; it commits nothing"
    _commit_paths_job_names="$group"$'\037'"$id"
    _commit_paths_job_dir="$SESSIONS_ROOT/$group/.cs/local/jobs/$id"
    _commit_paths_job_label="$1"
    _commit_paths_claim="$dir"
}

# The claim's facts a --job call starts from, read holding the helper's
# lock: sets _commit_paths_job_since (head) and _commit_paths_job_branch.
# Errors, committing nothing, when one cannot be read, and when the claim
# holds shared without <accept shared>.
_commit_paths_job_facts() {  # accept shared, accept head
    local dir="$_commit_paths_claim" shared
    shared=$(_claim_shared "$dir") || error "cs cannot read $dir/shared; nothing committed"
    if [ -z "$1" ] && [ -n "$shared" ]; then
        error "another session was let into the checkout while job $_commit_paths_job_label holds it ($dir/shared); nothing committed. Pass --accept-shared only on the user's word: the job then closes as done-unverified"
    fi
    if [ -n "$_commit_paths_fenced" ]; then
        printf '%s\0' "${_JOB_WRITES[@]}" > "$_commit_paths_scratch/grants"
        _commit_paths_same_take || error "fenced reservation changed for $_commit_paths_job_label; nothing committed"
        local peers w
        peers=$(_claim_peer_writes "$_commit_paths_claim_ref") || error "cannot verify peer reservations; nothing committed"
        while IFS= read -r w; do
            [ -z "$w" ] || _commit_paths_peers+=("$w")
        done <<< "$peers"
    fi
    dir="$_commit_paths_history"
    _commit_paths_job_since=$(_claim_line_fact "$dir" head) || error "cs cannot read $dir/head; nothing committed"
    _commit_paths_job_branch=$(_claim_line_fact "$dir" branch) || error "cs cannot read $dir/branch; nothing committed"
    if [ -n "$_commit_paths_fenced" ]; then
        local state="$_commit_paths_scratch/history" blocked
        if [ -n "$2" ] && [ ! -e "$dir/state" ] && [ ! -L "$dir/state" ]; then
            printf '%s\n%s\n%s\nblocked %s\n' "$_commit_paths_job_branch" "$_commit_paths_job_since" \
                "$_commit_paths_fenced" "$_commit_paths_job_label" > "$state" || error "cannot stage history"
        else
            _claim_has "$dir" state && cp "$dir/state" "$state" || error "cannot read fenced history in $dir"
        fi
        blocked=$(sed -n 4p "$state") || error "cannot read fenced history in $dir"
        if [ -z "$2" ] && [ -n "$blocked" ]; then
            _commit_paths_refuse_blocked "$blocked"
        fi
        if [ -z "$2" ]; then
            local witness
            witness=$(sed -n 3p "$state") || error "cannot read fenced generation"
            if ! { [[ "$witness" =~ ^[0-9a-f]{32}$ ]] && printf '%s\n%s\n%s\n' \
                "$_commit_paths_job_branch" "$_commit_paths_job_since" "$witness" | cmp -s - "$state"; }; then
                error "incomplete fenced history in $dir; review HEAD before using --accept-head; nothing committed"
            fi
        fi
    fi
}

_commit_paths_refuse_blocked() {
    local blocked="$1"
    error "fenced publication stopped at ${blocked#blocked }; review HEAD $(git rev-parse --verify HEAD) before using --accept-head; nothing committed"
}

_commit_paths_same_take() {
    local group id
    IFS=$'\037' read -r group id <<< "$_commit_paths_job_names"
    _claim_matches_take "$_commit_paths_claim" "$_commit_paths_fenced" "$group" "$id" \
        "$_JOB_MEMBER" "$_commit_paths_top" "$_commit_paths_scratch/grants"
}

_commit_paths_review_restore() {
    local op="$1" head="$2" branch="${3:-HEAD}" id="${1##*/}" receipt store="${1%/requests/*}"
    local gen="$_commit_paths_fenced"
    _commit_paths_same_take && [ "$(<"$store/recovering")" = "$id" ] || return 1
    local session folder
    session=$(_claim_taken_field "$_commit_paths_claim" session) && [ -n "$session" ] &&
        folder=$(cd -P -- "$SESSIONS_ROOT/$session" && pwd -P) || return 1
    local diagnostic=""
    if [ -f "$op/encoding" ] && [ ! -L "$op/encoding" ]; then
        diagnostic=$(head -c 2048 "$op/encoding") || return 1
    fi
    receipt=$(_request_codec progress "$folder/.cs/local/job/requests" "$_commit_paths_top" "${id%.*}" "$gen" "${id##*.}" recover "$op" |
        jq -ce --arg head "$head" --arg diagnostic "$diagnostic" '.state="reviewed-uncertain" | .head=$head | .diagnostic=$diagnostic') || return 1
    _commit_paths_head_is "$head" "$3" &&
        _claim_record_head "$_commit_paths_claim_ref" "$head" "$branch" &&
        cs_write_atomic "$_commit_paths_history/state" printf '%s\n%s\n%s\n' "$branch" "$head" "$gen" &&
        _commit_paths_head_is "$head" "$3" && _request_once "$op/receipt" "$receipt" &&
        _request_replay_recovery "$store" || return 1
    printf 'Reviewed HEAD %s for restore %s. Nothing new was committed.\n' "$head" "$id"
}

# Record the operator's decision before clearing active. Repeating a
# review after an interrupted write must not duplicate a landed commit.
_commit_paths_review_head() {  # HEAD, symbolic ref or empty
    local store op ref gen dir parent when pid tmp="$_commit_paths_scratch"
    store=$(_claim_operation_store "${_commit_paths_claim_ref%%/*}") || return 1
    op="$store/$_commit_paths_reviewed"
    printf '%s\n' "$_commit_paths_reviewed" | cmp -s - "$store/active" || return 1
    _claim_has "$op" intent && _claim_has "$op" claim || return 1
    ref=$(sed -n 3p "$op/intent") && gen=$(sed -n 4p "$op/intent") \
        && parent=$(sed -n 2p "$op/intent") && dir=$(_claim_dir "$ref") || return 1
    case "$ref" in "${store##*/}"/fenced/*) ;; *) return 1 ;; esac
    [[ "$gen" =~ ^[0-9a-f]{32}$ ]] && grep -Fxq "generation: $gen" "$op/claim" || return 1
    _commit_paths_head_is "$1" "$2" || return 1
    if ! _claim_has "$op" unresolved; then
        _claim_has "$dir" claim && cmp -s "$dir/claim" "$op/claim" \
            && [ "$(_claim_generation "$dir")" = "$gen" ] \
            && [ "$(_claim_taken_field "$dir" generation)" = "$gen" ] || return 1
        # A reviewed external HEAD can unblock publication, but only
        # attribute a direct child with the intended paths and entries.
        if _commit_paths_one_atop "$1" "$parent" \
            && git diff-tree -r --no-renames --name-only -z --no-commit-id "$parent" "$1" > "$tmp/reviewed" \
            && [ -s "$tmp/reviewed" ] \
            && _commit_paths_minus "$tmp/reviewed" "$op/named" > "$tmp/extra" && [ ! -s "$tmp/extra" ] \
            && GIT_INDEX_FILE="$tmp/indexes/review.index" git read-tree "$1" \
            && _commit_paths_entries "$tmp/indexes/review.index" "$op/named" | cmp -s - "$op/expected"; then
            if ! grep -Fxq "$1" "$dir/commits" 2>/dev/null; then
                _claim_add_commit "$ref" "$1" || return 1
            fi
            if _claim_has "$op" begin; then
                read -r when pid < "$op/begin" && _claim_set_unrestored "$ref" drop "$when" "$pid" || return 1
            fi
        fi
    fi
    _commit_paths_head_is "$1" "$2" || return 1
    cs_write_atomic "$op/review" printf '%s\n%s\n%s\n%s\n' "$1" "${2:-HEAD}" "$ref" "$gen" || return 1
    if _claim_listable "$_commit_paths_history"; then
        _claim_record_head "$ref" "$1" "${2:-HEAD}" \
            && cs_write_atomic "$_commit_paths_history/state" printf '%s\n%s\n%s\n' "${2:-HEAD}" "$1" "$gen" || return 1
    else
        [ -n "$_commit_paths_closed" ] && [ ! -e "$_commit_paths_history" ] && [ ! -L "$_commit_paths_history" ] || return 1
    fi
    if [ -f "$op/request-id" ]; then
        local review_id
        review_id=$(_claim_new_generation) &&
            _request_review_previous "$store" "$_commit_paths_reviewed" "$1" "$review_id" || return 1
    fi
    _commit_paths_head_is "$1" "$2" && printf '%s\n' "$_commit_paths_reviewed" | cmp -s - "$store/active" \
        && rm -f -- "$store/active" || return 1
    printf 'Reviewed HEAD %s for fenced operation %s. Nothing new was committed.\n' "$1" "$_commit_paths_reviewed"
}

_commit_paths_intent() {  # index, branch, parent, message
    local tmp="$_commit_paths_scratch" store id op f d
    # Keep proof inputs outside the work tree, including aliased roots.
    d=$(cd -- "$SESSIONS_ROOT/.checkouts" && pwd -P) || return 1
    while [ -n "$d" ]; do
        [ ! "$d" -ef "$_commit_paths_top" ] || return 1
        d="${d%/*}"
    done
    store=$(_claim_operation_store "${_commit_paths_claim_ref%%/*}") || return 1
    if [ -n "$_commit_paths_reviewed" ]; then
        printf '%s\n' "$_commit_paths_reviewed" | cmp -s - "$store/active" || return 1
    else
        [ ! -e "$store/active" ] && [ ! -L "$store/active" ] || return 1
    fi
    id=$(_claim_new_generation) && op="$store/$id" && mkdir -m 700 -- "$op" || return 1
    cp "$1" "$op/index" && cp "$op/index" "$tmp/indexes/expected.index" \
        && _commit_paths_stage_named "$tmp/indexes/expected.index" "$tmp" \
        && _commit_paths_entries "$tmp/indexes/expected.index" "$tmp/named" > "$tmp/expected" || return 1
    for f in named expected before snapshot left_new grants; do
        cp "$tmp/$f" "$op/$f" || return 1
    done
    if [ -n "${_request_current:-}" ]; then
        printf '%s\n' "${_request_current##*/}" > "$op/request-id" || return 1
    fi
    if [ -n "$_commit_paths_reviewed" ] && [ -f "$store/$_commit_paths_reviewed/request-id" ]; then
        printf '%s\n' "$(_claim_taken_field "$_commit_paths_claim" launch)" > "$op/reviewer" || return 1
    fi
    cp "$_commit_paths_claim/claim" "$op/claim" \
        && printf '%s' "$4" > "$op/message" \
        && printf '%s\n%s\n%s\n%s\n' "$2" "$3" "$_commit_paths_claim_ref" "$_commit_paths_fenced" > "$op/intent" \
        && printf 'reviewed: %s\n' "${_commit_paths_reviewed:--}" >> "$op/intent" \
        && cs_write_atomic "$store/active" printf '%s\n' "$id" || return 1
    _commit_paths_operation="$op"
    if [ -f "$op/request-id" ]; then
        _request_bind_active "$op" || return 1
    fi
}

# Called only on a known setup refusal, under the commit lock and before
# the first Git effect. A failed review must not lift the earlier block.
_commit_paths_cancel_setup() {
    local active="${_commit_paths_operation%/*}/active" id="${_commit_paths_operation##*/}"
    printf '%s\n' "$id" | cmp -s - "$active" || error "cannot verify active operation $id; nothing committed"
    # Remove only this setup's binding while the active record can
    # still reconstruct it in case the process exits during cancellation.
    if [ -n "${_request_current:-}" ]; then
        printf '%s\n' "$id" | cmp -s - "$_request_current/intent" &&
            unlink "$_request_current/intent" || error "cannot unbind cancelled operation $id; nothing committed"
    fi
    if [ -n "$_commit_paths_reviewed" ]; then
        cs_write_atomic "$active" printf '%s\n' "$_commit_paths_reviewed" \
            || error "cannot restore reviewed operation $_commit_paths_reviewed; nothing committed"
    else
        rm -f -- "$active" || error "cannot clear active operation $id; nothing committed"
    fi
}

# Build complete replacement images before publishing any result. Exit 2,
# exit 5 and incomplete proofs retain part one's blocked shared state.
_commit_paths_finish_fenced() {
    local op="$_commit_paths_operation" dir="$_commit_paths_claim" tmp="$_commit_paths_scratch"
    local when="${_commit_paths_mark% *}" pid="${_commit_paths_mark#* }" sha="$_commit_paths_sha"
    local f head mark="" commit=- blocked=yes rest
    case "$1" in 0|1|2|3|4|5) ;; *) return 1 ;; esac
    _commit_paths_same_take && _claim_listable "$op" || return 1
    head=$(git rev-parse --verify HEAD) || head=-
    for f in commits left differs unrestored; do
        if _claim_has "$dir" "$f"; then cp "$dir/$f" "$op/$f" || return 1; fi
    done
    for f in branch head state; do
        cp "$_commit_paths_history/$f" "$op/$f" || return 1
    done
    case "$1" in
        0 | 4)
            [ -n "$sha" ] && printf '%s\n' "$sha" >> "$op/commits" || return 1
            commit="$sha"
            if [ -s "$tmp/left_new" ]; then cat "$tmp/left_new" >> "$op/left" || return 1; fi
            if [ -n "$_commit_paths_unproven_call" ]; then
                mark="$when ! $sha"
            elif _commit_paths_head_is "$sha" "$_commit_paths_startref" && [ -s "$tmp/in_commit" ]; then
                printf '%s\n' "$sha" > "$op/head" \
                    && printf '%s\n' "${_commit_paths_startref:-HEAD}" > "$op/branch" \
                    && cat "$op/branch" "$op/head" > "$op/state" \
                    && printf '%s\n' "$_commit_paths_fenced" >> "$op/state" || return 1
                blocked=""
            else
                mark="$when ? $pid"
            fi
            ;;
        1 | 3)
            # Errexit can also arrive here after a standing commit.
            _commit_paths_head_is "$_commit_paths_parent" "$_commit_paths_startref" || return 1
            cp "$tmp/history" "$op/state" || return 1
            blocked=""
            ;;
        2) mark="$when ? $pid" ;;
        5) commit="${sha:-${_commit_paths_own:--}}"; mark="$when $commit" ;;
    esac
    if [ "$1" = 4 ] || [ "$1" = 5 ]; then
        [ -e "$tmp/printed" ] || : > "$tmp/printed" || return 1
        _claim_paths_fact "$dir" differs > "$tmp/all-differences" \
            && cat "$tmp/printed" >> "$tmp/all-differences" \
            && env LC_ALL=C sort -z -u -- "$tmp/all-differences" > "$op/differs" || return 1
    fi
    rest=$(_claim_unrestored_rewrite "$dir" "$when ? $pid" "$mark") || return 1
    if [ -n "$rest" ]; then
        printf '%s\n' "$rest" > "$op/unrestored" || return 1
    else
        rm -f -- "$op/unrestored" || return 1
    fi
    printf '%s %s %s\n' "$1" "$commit" "$head" > "$op/result" || return 1
    _claim_completion_record "$op" > "$op/.result" \
        && ln -- "$op/.result" "$op/completion" || return 1
    rm -f -- "$op/.result" || return 1
    _claim_apply_completion "${op%/*}" "${op##*/}" && [ -z "$blocked" ]
}

# At the exit of a --job call, in the EXIT trap, holding the helper's lock,
# when the claim still names the call's job (else nothing is recorded, and
# stderr says so): a commit that stands (exit 0 or 4) goes to the claim's commits and the
# leave file's paths to its left; exits 4 and 5 write the paths they named
# to differs; exit 0 empties a differs there is. The mark the call wrote in
# unrestored before it changed anything becomes, at exit 5, the call's time
# and the commit cs made (- when it named none), and at an exit 4 whose proof
# git could not run, the call's time and its commit; either keeps the job's
# close from saying done. Any other exit 0 to 4 takes it back; a call a
# signal ended keeps it. A write that fails is named on stderr, and a mark it could
# not rewrite or take back stays; the exit code stays the contract's.
_commit_paths_record_job() {  # exit code
    local dir="$_commit_paths_claim" tmp="$_commit_paths_scratch"
    local lost=""
    # Bash 3.2 can flush the failed SHA into the next command substitution
    # after SIGPIPE. Drain it before reading claim names in the EXIT trap.
    if [ "$1" = 141 ] && [ -n "$_commit_paths_fenced" ]; then
        printf '\n' > /dev/null
    fi
    if [ "$(_claim_names "$dir/claim")" != "$_commit_paths_job_names" ]; then
        [ -z "$_commit_paths_sha" ] || lost=", so the commit $_commit_paths_sha is not among the job's commits"
        case "$1" in
            0 | 4 | 5)
                printf '%s\n' "cs recorded nothing in $dir: its claim no longer names job $_commit_paths_job_label$lost" >&2
                ;;
        esac
        return 0
    fi
    if [ -n "$_commit_paths_fenced" ]; then
        [ -n "$_commit_paths_mark" ] || return 0
        _commit_paths_finish_fenced "$1" \
            || printf '%s\n' "fenced publication stopped at $_commit_paths_job_label; review the checkout before using --accept-head" >&2
        return 0
    fi
    case "$1" in
        0 | 4)
            # The append and the move of head are one step (rule 12): a
            # commit the append fails to record leaves head where it was.
            if [ -z "$_commit_paths_sha" ]; then
                :
            elif ! _claim_add_commit "$_commit_paths_claim_ref" "$_commit_paths_sha"; then
                printf '%s\n' "cs could not record the commit $_commit_paths_sha in $dir/commits, so the job's close will not see it, and $dir/head stays at $(_claim_line_fact "$dir" head || printf '%s' '?'): the job's next call is refused unless it passes --accept-head" >&2
            elif ! _claim_record_head "$_commit_paths_claim_ref" "$_commit_paths_sha" "${_commit_paths_startref:-HEAD}"; then
                printf '%s\n' "cs could not move $dir/head to the commit $_commit_paths_sha; the job's next call is refused unless it passes --accept-head" >&2
            fi
            if [ -s "$tmp/left_new" ] && ! _claim_add_left "$_commit_paths_claim_ref" "$tmp/left_new"; then
                printf '%s\n' "cs could not record the leave file's paths in $dir/left" >&2
            fi
            ;;
    esac
    # The mark written before the call changed anything: exit 5 rewrites it
    # as the call's line; every other exit of the contract takes it back; a
    # call a signal ended keeps it, as cs cannot tell what it left.
    if [ -n "$_commit_paths_mark" ]; then
        case "$1:$_commit_paths_unproven_call" in
            5:*)
                if ! _claim_set_unrestored "$_commit_paths_claim_ref" exit5 "${_commit_paths_mark% *}" "${_commit_paths_mark#* }" "${_commit_paths_sha:-${_commit_paths_own:--}}"; then
                    printf '%s\n' "cs could not record in $dir/unrestored how this call ended; the mark it wrote there before it began stays, so the job's close still cannot say done" >&2
                fi
                ;;
            4:1)
                if ! _claim_set_unrestored "$_commit_paths_claim_ref" unproven "${_commit_paths_mark% *}" "${_commit_paths_mark#* }" "$_commit_paths_sha"; then
                    printf '%s\n' "cs could not record in $dir/unrestored that this call could not prove its commit; the mark it wrote there before it began stays, so the job's close still cannot say done" >&2
                fi
                ;;
            0:* | 1:* | 2:* | 3:* | 4:*)
                if ! _claim_set_unrestored "$_commit_paths_claim_ref" drop "${_commit_paths_mark% *}" "${_commit_paths_mark#* }"; then
                    printf '%s\n' "cs could not take back the mark this call wrote in $dir/unrestored before it began, so the job's close cannot say done" >&2
                fi
                ;;
        esac
    fi
    case "$1" in
        0)
            if ! _claim_set_differs "$_commit_paths_claim_ref"; then
                printf '%s\n' "cs could not empty $dir/differs" >&2
            fi
            ;;
        4 | 5)
            [ -e "$tmp/printed" ] || : > "$tmp/printed"
            if ! _claim_set_differs "$_commit_paths_claim_ref" "$tmp/printed"; then
                printf '%s\n' "cs could not record the paths it named in $dir/differs" >&2
            fi
            ;;
    esac
}
