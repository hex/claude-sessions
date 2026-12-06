# ABOUTME: cs -commit-paths (hidden): commit exactly the paths a caller names, inside its write
# ABOUTME: set, then prove what the commit holds and what it left, undoing a commit a hook polluted.

# cs -commit-paths -m <message> --since <sha> --within <path>... --snapshot <file>
#                  [--leave-file <file>] [--include-dirty <path>]...
# A leave file holds NUL-ended paths the caller changed and leaves
# uncommitted (build output, say).
# The paths to commit come on stdin, NUL-separated, relative to the toplevel
# of the checkout it runs in. The rules are design section 6's; the exit
# codes are architecture 4.5's:
#   0  committed, the three proofs hold. stdout: the sha, one line.
#   1  nothing committed; HEAD, the index and every file read as before.
#   2  nothing committed, and the index could not be restored; stderr names
#      the copy of the index, which is kept.
#   3  committed, then undone: a hook put unnamed paths in it.
#   4  committed, and it stands (stdout: the sha): a hook changed an unnamed
#      path's index entry or file, or a named file now differs from the commit.
#   5  committed with unnamed paths in it, and the undo failed.
# Runs in a subshell of its own, so its EXIT trap and its git variables stay
# its own; cs exits with the subshell's status.
run_commit_paths() {
    ( _commit_paths_main "$@" )
}

_commit_paths_usage() {
    error "Usage: cs -commit-paths -m <message> --since <sha> --within <path>... --snapshot <file> [--leave-file <file>] [--include-dirty <path>]..., the paths on stdin, NUL-separated"
}

_commit_paths_main() {
    local msg="" since="" snap="" leave="" top head start index state rec key lockdir tmp p
    local -a within=()
    _commit_paths_include_dirty=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -m | --since | --within | --snapshot | --leave-file | --include-dirty)
                [ $# -ge 2 ] || _commit_paths_usage
                case "$1" in
                    -m) msg="$2" ;;
                    --since) since="$2" ;;
                    --within) within+=("$2") ;;
                    --snapshot) snap="$2" ;;
                    --leave-file) leave="$2" ;;
                    --include-dirty) _commit_paths_include_dirty+=("$2") ;;
                esac
                shift 2
                ;;
            *) _commit_paths_usage ;;
        esac
    done
    [ -n "$msg" ] && [ -n "$since" ] && [ -n "$snap" ] && [ ${#within[@]} -gt 0 ] || _commit_paths_usage
    [ -f "$snap" ] && [ -r "$snap" ] || error "cannot read the snapshot $snap"
    [ -z "$leave" ] || { [ -f "$leave" ] && [ -r "$leave" ]; } || error "cannot read the leave file $leave"

    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    top=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ] \
        || error "$PWD is not in a git checkout"
    cd -- "$top" || error "cannot enter $top"

    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cs-commit-paths.XXXXXX") || error "cannot make a scratch folder"
    # The trap runs after this function's locals are gone: it gets the path.
    _commit_paths_scratch="$tmp"
    trap 'rm -rf -- "$_commit_paths_scratch"' EXIT
    {
        while IFS= read -r -d '' p || [ -n "$p" ]; do
            printf '%s\0' "$p"
        done
    } > "$tmp/named"

    # One helper at a time in a checkout: the lock sits in the checkout's
    # folder at the sessions root, the claim's folder when a job holds it.
    rec=$(cs_checkout_key "$top") || error "cs cannot key the checkout $top"
    key="${rec%%$'\037'*}"
    lockdir="$SESSIONS_ROOT/.checkouts/$key"
    mkdir -p -- "$lockdir" || error "cannot make $lockdir"
    _cs_lock "$lockdir/commit.lock" 30 \
        || error "another cs -commit-paths holds $lockdir/commit.lock; nothing committed, try again"

    index=$(git rev-parse --git-path index) || error "git cannot name the index of $top"
    case "$index" in
        /*) ;;
        *) index="$top/$index" ;;
    esac
    if [ -e "$index.lock" ] || [ -L "$index.lock" ]; then
        error "$index.lock exists: another git command holds the index, or one crashed; nothing committed"
    fi
    head=$(git rev-parse --verify -q HEAD) || error "$top has no commit yet"
    start=$(git rev-parse --verify -q "$since^{commit}") || error "--since $since names no commit"
    [ "$head" = "$start" ] || error "HEAD is $head, not $start, where the work started; nothing committed"
    for state in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG rebase-merge rebase-apply; do
        state=$(git rev-parse --git-path "$state") || error "git cannot name $state in $top"
        if [ -e "$state" ]; then
            error "a merge, rebase, cherry-pick, revert or bisect is in progress in $top; nothing committed"
        fi
    done

    cs_checkout_status "$top" "$tmp/before" || error "git status failed in $top"

    _commit_paths_paths < "$tmp/before" > "$tmp/changed"
    _commit_paths_paths < "$snap" > "$tmp/dirty"
    while IFS= read -r -d '' p; do
        case "$p" in
            */) error "$p is a folder, not a file (an untracked repository?); nothing committed" ;;
        esac
        _commit_paths_listed "$p" "$tmp/changed" \
            || error "git does not list $p as changed under that exact name, and lists nothing under .cs/; nothing committed"
        _commit_paths_in_set "$p" "${within[@]}" \
            || error "$p lies outside the write set; nothing committed"
        if _commit_paths_listed "$p" "$tmp/dirty" && ! _commit_paths_included "$p"; then
            error "$p was already changed when the work started (the snapshot lists it); nothing committed"
        fi
    done < "$tmp/named"
    [ -s "$tmp/named" ] || error "no paths on stdin; nothing committed"

    # Drift: every path in the write set that changed after the snapshot is
    # named, or left by the caller.
    if [ -n "$leave" ]; then
        cp -- "$leave" "$tmp/left" || error "cannot read the leave file $leave"
    else
        : > "$tmp/left"
    fi
    while IFS= read -r -d '' p; do
        _commit_paths_in_set "$p" "${within[@]}" || continue
        if ! _commit_paths_listed "$p" "$tmp/dirty" && ! _commit_paths_listed "$p" "$tmp/named" \
            && ! _commit_paths_listed "$p" "$tmp/left"; then
            error "$p changed in the write set after the work started and is not named; name it, or leave it with --leave-file; nothing committed"
        fi
    done < "$tmp/changed"

    _commit_paths_commit_and_prove "$msg" "$tmp" "$head"
}

# The commit and its proofs: the only git commit in this file. Named paths
# are in <tmp>/named, the status before in <tmp>/before. Returns the exit
# code of the contract and prints the sha when the commit stands.
_commit_paths_commit_and_prove() {  # message, tmp folder, HEAD before
    local msg="$1" tmp="$2" prev="$3" sha
    _commit_paths_untracked_named "$tmp/before" "$tmp/named" > "$tmp/untracked"
    if [ -s "$tmp/untracked" ]; then
        git --literal-pathspecs add -N --pathspec-from-file="$tmp/untracked" --pathspec-file-nul >&2 \
            || error "git add -N failed"
    fi
    git --literal-pathspecs commit -q --only -m "$msg" \
        --pathspec-from-file="$tmp/named" --pathspec-file-nul >&2 \
        || error "git commit failed"
    sha=$(git rev-parse --verify -q HEAD) || error "cannot read HEAD after the commit"
    printf '%s\n' "$sha"
}

# The named paths that git lists as untracked, NUL-ended.
_commit_paths_untracked_named() {  # status file, named file
    local rec
    while IFS= read -r -d '' rec; do
        case "$rec" in
            '?? '*) ! _commit_paths_listed "${rec:3}" "$2" || printf '%s\0' "${rec:3}" ;;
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

# True when <path> is, byte for byte, one of the NUL-ended entries of <file>.
_commit_paths_listed() {  # path, file
    local entry
    while IFS= read -r -d '' entry; do
        [ "$entry" != "$1" ] || return 0
    done < "$2"
    return 1
}
