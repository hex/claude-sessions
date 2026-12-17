#!/usr/bin/env bash
# ABOUTME: PostToolUse hook that autosaves to a shadow git ref on every Write/Edit
# ABOUTME: Crash recovery for all session files via refs/worktree/cs/session/<uuid>, logs narrative edits

set -euo pipefail
unset CDPATH

# Test before sourcing rather than catching a failed source with ||: under
# bash 3.2, cs's floor, a `.` of a missing file kills a non-interactive shell
# outright and the || never runs. A partial install would then abort the hook
# before its own decline, silently. When the library is absent the fallback
# is the env-only check this guard replaced, so the hook behaves as it used to.
_cs_lib="$(dirname "$0")/cs-resolve.sh"
# cs-shared.sh is build.sh's copy of lib/02-shared.sh: it names the directory
# the log lives in. Same guard, same reasons.
_cs_shared="$(dirname "$0")/cs-shared.sh"
# shellcheck source=cs-resolve.sh
# Parse-check before sourcing: a truncated or corrupt library is readable,
# and sourcing it aborts the hook at the syntax error, before the fallback
# below is even defined. One fork against several the hook already makes.
# errexit is suspended across the source, not just around it: a library that
# parses clean and fails when RUN (an inserted `=======` conflict marker is a
# valid-looking command) fails INSIDE the sourced file, where set -e fires
# before any outer || can catch it. Exit 2 out of a PreToolUse hook is
# Claude Code's blocking code. Whatever the source defined before failing
# still stands; the check below decides whether it is usable.
case $- in *e*) _cs_had_e=1 ;; *) _cs_had_e=0 ;; esac
set +e
[ -r "$_cs_lib" ] && "${BASH:-/bin/bash}" -n "$_cs_lib" 2>/dev/null && . "$_cs_lib"
# shellcheck source=cs-shared.sh
[ -r "$_cs_shared" ] && "${BASH:-/bin/bash}" -n "$_cs_shared" 2>/dev/null && . "$_cs_shared"
if [ "$_cs_had_e" = 1 ]; then set -e; fi
# Without the library there is no telling whether the session keeps its log in
# a vault, so nothing is logged rather than risk writing it in plaintext.
if ! command -v cs_private_dir >/dev/null 2>&1; then
    cs_private_dir() { return 1; }
fi
# A write this hook cannot make is skipped without a word, and the link check
# on appends and new directories lives in cs-shared.sh; without the library
# they are made unchecked, as they were before the check existed.
CS_WRITE_QUIET=1
if ! command -v cs_append_inside >/dev/null 2>&1; then
    cs_append_inside() { local f="$1"; shift; { "$@" >> "$f"; } 2>/dev/null; }
    cs_mkdir_inside() { mkdir -p "$1" 2>/dev/null; }
fi
# The lock claim is cs-shared.sh's; without the library the same two steps
# run here, so a kept old library never leaves the hook with mkdir alone.
if ! command -v cs_take_dir_lock >/dev/null 2>&1; then
    cs_take_dir_lock() { mkdir "$1" 2>/dev/null || return 1; ( set -C; : > "$1/.claim" ) 2>/dev/null || return 1; }
    cs_release_dir_lock() { rm -f "$1/.claim" 2>/dev/null; rmdir "$1" 2>/dev/null; }
fi
if ! command -v cs_resolve_session >/dev/null 2>&1; then
    cs_resolve_session() {
        [ -n "${CLAUDE_SESSION_NAME:-}" ] && [ -n "${CLAUDE_SESSION_DIR:-}" ]
    }
fi
# The snapshot still skips vault link targets without the library.
CS_VAULT_LINKS="${CS_VAULT_LINKS:-memory plans claude-config private}"
# Only run in cs sessions
if [ -n "${CS_FENCE_TOP+x}${CS_FENCE_CLAIM+x}${CS_FENCE_WRITES+x}${CS_FENCE_GENERATION+x}" ]; then
    _guard="$(dirname "$0")/fence-guard.sh"
    # shellcheck source=fence-guard.sh
    [ -r "$_guard" ] && . "$_guard" && _fence_pin || exit 0
fi
cs_resolve_session "" || exit 0
if [ -n "${CS_FENCE_TOP:-}" ]; then
    [ "${CLAUDE_SESSION_DIR:-}" -ef "$CS_FENCE_MEMBER" ] || exit 0
    [ "${CLAUDE_SESSION_META_DIR:-$CS_FENCE_MEMBER/.cs}" -ef "$CS_FENCE_MEMBER/.cs" ] || exit 0
fi

SESSION_DIR="${CLAUDE_SESSION_DIR:-}"
META_DIR="${CLAUDE_SESSION_META_DIR:-$SESSION_DIR/.cs}"
if [ -z "$SESSION_DIR" ] || [ ! -d "$SESSION_DIR" ]; then
    exit 0
fi

# Several git calls follow: run the selected Xcode's git, not the stub that
# looks it up on every call.
command -v _cs_use_direct_git >/dev/null 2>&1 && _cs_use_direct_git

# In an unattended run's worktree git reads the git folders the run's first
# start recorded (cs_run_git_folders), never the ones the worktree's .git
# file and commondir name, which the run's shell can rewrite: a config there
# naming a filter or an fsmonitor program would have git add below run it
# outside the run's sandbox. A run whose records cs cannot trust gets no
# snapshot. Exported for the git calls below, the only programs this hook
# starts in the session.
RUN_RECORDS="${CS_SESSIONS_ROOT:-${HOME:-/nonexistent}/.claude-sessions}/.unattended/${CLAUDE_SESSION_NAME:-}"
if [ -n "${CLAUDE_SESSION_NAME:-}" ] && [ -d "$RUN_RECORDS" ]; then
    [ -z "${CS_FENCE_TOP:-}" ] || exit 0
    RUN_FOLDERS=$(cs_run_git_folders "$RUN_RECORDS") || exit 0
    GIT_DIR="${RUN_FOLDERS%%$'\n'*}"
    GIT_COMMON_DIR="${RUN_FOLDERS#*$'\n'}"
    GIT_WORK_TREE="$SESSION_DIR"
    export GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE
fi

# Check if session has git repo (worktree-tolerant: .git may be a file).
# The resolved git dir is reused for the temp-index copy below; it can be
# relative to SESSION_DIR, which is fine since the autosave cd's there.
GIT_DIR=$(git -C "$SESSION_DIR" rev-parse --git-dir 2>/dev/null) || exit 0
[ -n "$GIT_DIR" ] || exit 0

# Read hook input
INPUT=$(cat)

TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name')
FILE_PATH=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty')

# Only trigger on Edit/Write
if [[ "$TOOL_NAME" != "Edit" && "$TOOL_NAME" != "Write" ]]; then
    exit 0
fi

# Each conversation autosaves to its own per-worktree ref, keyed on the live
# conversation UUID, so concurrent sessions on one checkout never share or
# clobber each other's snapshot chain. A missing/malformed id can't key a ref.
SESSION_UUID=$(echo "$INPUT" | jq -r '.session_id // empty')
_UUID_RE='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
[[ "$SESSION_UUID" =~ $_UUID_RE ]] || exit 0
SESSION_REF="refs/worktree/cs/session/$SESSION_UUID"

# Extract a log entry if this is a narrative file edit
LATEST_ENTRY=""
case "$FILE_PATH" in
    "$META_DIR"/memory/narrative*.md)
        # Try to find last heading (## Something)
        LATEST_HEADING=$(grep "^##" "$FILE_PATH" 2>/dev/null | tail -1 | sed 's/^#\{1,\}[[:space:]]*//' || true)
        # Try to find last bullet point (- Something)
        LATEST_BULLET=$(grep "^[[:space:]]*-" "$FILE_PATH" 2>/dev/null | tail -1 | sed 's/^[[:space:]]*-[[:space:]]*//' || true)
        if [ -n "$LATEST_HEADING" ]; then
            LATEST_ENTRY="$LATEST_HEADING"
        elif [ -n "$LATEST_BULLET" ]; then
            LATEST_ENTRY="$LATEST_BULLET"
        else
            LATEST_ENTRY=$(grep -v "^#" "$FILE_PATH" 2>/dev/null | grep -v "^[[:space:]]*$" | tail -1 || true)
        fi
        LATEST_ENTRY=$(echo "$LATEST_ENTRY" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | cut -c1-100)
        if [ "$LATEST_ENTRY" = "Session narrative" ]; then
            LATEST_ENTRY=""
        fi
        ;;
esac

# Print the names of vault links that point to directories. A
# missing name or dangling link is harmless. Other lookup errors stop the
# snapshot: even ELOOP can mean a long chain to a vault git can reach.
_autosave_vault_links() {
    perl -e '
        my @names = split " ", shift;
        for my $i (0 .. $#ARGV) {
            for my $name (@names) {
                my $path = "$ARGV[$i]/$name";
                if (lstat($path)) {
                    next unless -l _;
                    if (stat($path)) {
                        print "$i:$name\n" if -d _;
                        next;
                    }
                }
                exit 1 unless $!{ENOENT} || $!{ENOTDIR};
            }
        }
    ' -- "$CS_VAULT_LINKS narrative-archive" "$@"
}

# Print the physical folder a vault link names.
_autosave_vault_folder() {
    local path="$1" link parent entry hops=0
    if [ -x "$path" ]; then
        cd -P -- "$path" && "$PHYSICAL_PWD" -P
        return $?
    fi
    while [ -L "$path" ]; do
        hops=$((hops + 1))
        [ "$hops" -le 40 ] || return 1
        link=$(readlink -n "$path" && printf x) || return 1
        link=${link%x}
        case "$link" in
            /*) path="$link" ;;
            *) path="${path%/*}/$link" ;;
        esac
        while [ "$path" != / ] && [[ "$path" == */ ]]; do path="${path%/}"; done
    done
    # Resolve the parent physically, even across a link followed by ..
    # A vault without search permission can still be named from there.
    cd -P -- "${path%/*}/" || return 1
    path="./${path##*/}"
    if [ -x "$path" ]; then
        cd -P -- "$path" && "$PHYSICAL_PWD" -P
        return $?
    fi
    parent=$("$PHYSICAL_PWD" -P && printf x) || return 1
    parent="${parent%?x}"
    shopt -s dotglob
    for entry in ./*; do
        [ ! -L "$entry" ] && [ "$entry" -ef "$path" ] || continue
        printf '%s/%s\n' "${parent%/}" "${entry#./}"
        return 0
    done
    return 1
}

# Build git add's arguments, literal reset paths and scope trailers together.
# The first character is escaped too: git would otherwise treat an ignored
# directory in a fixed prefix as an explicit request to add it.
_autosave_exclude() {  # repository-relative path, optional trailer
    local dir="$1" pattern escaped
    pattern=${dir//\\/\\\\}
    pattern=${pattern//\[/\\[}
    pattern=${pattern//\]/\\]}
    pattern=${pattern//\*/\\*}
    pattern=${pattern//\?/\\?}
    [[ "$pattern" == \\* ]] || pattern="\\$pattern"
    paths+=(":(top,exclude,glob)$pattern" ":(top,exclude,glob)$pattern/**")
    resets+=("$dir")
    if [ -n "${2:-}" ]; then
        escaped=${pattern//%/%25}
        trailers="$trailers
$2: ${escaped//$'\n'/%0A}"
    fi
}

_autosave_pathspec() {  # physical top and session, both with trailing slash
    local top="$1" session="$2" nested dir links pair target
    local metas=("$META_DIR")
    trailers=""
    resets=()
    if [ -n "${CS_FENCE_TOP:-}" ]; then
        paths=("${FENCE_PATHS[@]}")
        trailers="
cs-fence: $CS_FENCE_GENERATION
cs-scope: $FENCE_SCOPE
cs-session: $SESSION_UUID"
        return 0
    fi
    if [ "$SESSION_DIR" -ef "$top" ]; then
        paths=(':/')
        # A kept pre-scope library has no walk. Preserve its parent save,
        # but never fall back after an available walk reports an error.
        nested=""
        if command -v _autosave_nested_sessions >/dev/null 2>&1; then
            nested=$(_autosave_nested_sessions "$top" "${CS_SESSIONS_ROOT:-${HOME:-/nonexistent}/.claude-sessions}" "$base") || return 1
        fi
        while IFS= read -r dir; do
            [ -n "$dir" ] || continue
            _autosave_exclude "$dir" cs-nested
            metas+=("$top$dir/.cs")
        done <<< "$nested"
    else
        paths=(.)
    fi
    _autosave_exclude "${session#"$top"}.cs/vault-mnt"
    links=$(_autosave_vault_links "${metas[@]}") || return 1
    for pair in $links; do
        target=$(_autosave_vault_folder "${metas[${pair%%:*}]}/${pair#*:}" && printf x) || return 1
        target="${target%?x}"
        [[ "$session" != "${target%/}/"* ]] || return 1
        [[ "$target" != "$session"* ]] || _autosave_exclude "${target#"$top"}" cs-excluded
    done
    return 0
}

# Autosave to shadow ref using git plumbing (does not touch HEAD or main branch)
# Fires on ALL Write/Edit — protects all files, not just the narrative
autosave_to_shadow_ref() {
    cd -- "$SESSION_DIR" || return 0

    # The HEAD this snapshot sits on, read BEFORE the tree is written. An
    # integrate can fast-forward HEAD while the snapshot is in flight; a label
    # read afterwards would claim the old tree sits on the new HEAD, which is
    # exactly the stale-snapshot case the cs-base trailer exists to expose.
    # No cs-base trailer before the first commit.
    local branch
    if base=$(git rev-parse -q --verify HEAD 2>/dev/null); then
        [ -n "$base" ] || return 0
    else
        [ "$?" = 1 ] || return 0
        branch=$(git symbolic-ref -q HEAD 2>/dev/null) || return 0
        # Only a missing branch is unborn. A failed lookup of an existing
        # branch must not replace the previous snapshot with an empty base.
        if git show-ref --verify --quiet "$branch" 2>/dev/null; then
            return 0
        else
            [ "$?" = 1 ] || return 0
        fi
        base=""
    fi

    # Serialise against `cs <base> -integrate-feature`, which holds the same
    # directory while it merges and fast-forwards the base. Skip, never wait:
    # a snapshot taken mid-merge is garbage and the next Edit takes another.
    # Taken here, inside the backgrounded function, so there is no window
    # between the check and the fork. --git-dir, not the common dir: the lock
    # is per-CHECKOUT, so only the checkout an integrate is landing on stops
    # snapshotting — a feature worktree keeps autosaving through a gate run
    # on its base. GIT_DIR is git's own answer from this session directory,
    # resolved above. lib/30-worktree.sh spells the same path; a test pins both.
    LOCK_DIR="$GIT_DIR/cs/integrate.lock"
    mkdir -p "$GIT_DIR/cs" 2>/dev/null || return 0
    cs_take_dir_lock "$LOCK_DIR" || return 0
    (
        # EXIT does not fire on TERM/INT (measured: exit 143, no cleanup), so
        # both get a handler that releases and then exits.
        trap 'cs_release_dir_lock "$LOCK_DIR"' EXIT
        trap 'cs_release_dir_lock "$LOCK_DIR"; exit 143' TERM INT

        TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

        # A member needs only its own root if the shared walk is absent.
        if command -v _autosave_pwd >/dev/null 2>&1; then
            _autosave_pwd || exit 0
        else
            PHYSICAL_PWD=$(type -P pwd) || exit 0
        fi
        session=$("$PHYSICAL_PWD" -P 2>/dev/null && printf x) || exit 0
        session="${session%?x}"
        session="${session%/}/"
        top=$(git rev-parse --show-toplevel 2>/dev/null && printf x) || exit 0
        top=$(cd -P -- "${top%?x}" 2>/dev/null && "$PHYSICAL_PWD" -P 2>/dev/null && printf x) || exit 0
        top="${top%?x}"
        top="${top%/}/"
        [[ "$session" == "$top"* ]] || exit 0

        _autosave_pathspec "$top" "$session" 2>/dev/null || exit 0
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave.XXXXXX") || exit 0
        if ! (
            export GIT_INDEX_FILE="$TEMP_INDEX"
            if [ -z "$base" ]; then
                git read-tree --empty || exit 1
            elif [ -z "${CS_FENCE_TOP:-}" ] && [ "$SESSION_DIR" -ef "$top" ]; then
                cp "$GIT_DIR/index" "$TEMP_INDEX" || exit 1
                git --literal-pathspecs reset -q "$base" -- "${resets[@]}" || exit 1
            else
                git read-tree "$base" || exit 1
            fi 2>/dev/null
            add_mode=-A
            if [ -z "${CS_FENCE_TOP:-}" ] && [ ! "$SESSION_DIR" -ef "$top" ] && git check-ignore -q --no-index .; then
                # -A rejects an ignored root. Update tracked paths only,
                # leaving the base intact when there is nothing to update.
                count=$(git ls-files -- "${paths[@]}" | wc -l) || exit 1
                [ "$count" -gt 0 ] || exit 0
                add_mode=-u
            fi
            if [ -n "${CS_FENCE_TOP:-}" ]; then
                # Expand against the base index, including deletions. An
                # absent grant must never turn into an unscoped git add.
                cd -- "$CS_FENCE_TOP" || exit 1
                set -o pipefail
                git ls-files -z --cached --others --exclude-standard -- "${paths[@]}" |
                    xargs -0 sh -c '[ "$#" -eq 0 ] || git --literal-pathspecs add -A -- "$@"' _ || exit 1
                # Adoption ignores .cs. Force only ignored files in the two
                # approved bookkeeping roots, never ignored project files.
                git ls-files -z --others --ignored --exclude-standard -- "${paths[@]:${#paths[@]}-2}" |
                    xargs -0 sh -c '[ "$#" -eq 0 ] || git --literal-pathspecs add -f -- "$@"' _ || exit 1
            elif ! git add "$add_mode" -- "${paths[@]}"; then
                echo "cs: autosave skipped because git add failed. The snapshot ref was left unchanged." >&2
                exit 1
            fi
        ); then
            rm -f "$TEMP_INDEX"
            exit 0
        fi
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree 2>/dev/null) || { rm -f "$TEMP_INDEX"; exit 0; }
        rm -f "$TEMP_INDEX"

        msg="autosave: $TIMESTAMP"
        [ -z "$base" ] || trailers="
cs-base: $base$trailers"
        [ -z "$trailers" ] || msg="$msg
$trailers"

        # Chain onto this conversation's previous autosave if it exists
        parent=$(git rev-parse -q --verify "$SESSION_REF" 2>/dev/null || true)
        if [ -n "$parent" ]; then
            commit=$(printf '%s\n' "$msg" | git commit-tree "$tree" -p "$parent" 2>/dev/null) || exit 0
        else
            commit=$(printf '%s\n' "$msg" | git commit-tree "$tree" 2>/dev/null) || exit 0
        fi

        git update-ref "$SESSION_REF" "$commit" 2>/dev/null || exit 0

        if [ -n "$LATEST_ENTRY" ]; then
            if LOG_DIR=$(cs_private_dir "$META_DIR"); then
                cs_append_inside "$LOG_DIR/session.log" echo "[$TIMESTAMP] Autosave: $LATEST_ENTRY" || true
            fi
        fi
    )
}

if [ "${CS_TEST_SYNC:-}" = "1" ]; then
    autosave_to_shadow_ref
else
    autosave_to_shadow_ref &
fi

exit 0
