#!/usr/bin/env bash
# ABOUTME: Tests for cs -commit-paths, the hidden helper that commits exactly the paths a caller
# ABOUTME: names inside its write set, with real git and real hooks: each refusal, each proof, each exit code.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    TEST_TMPDIR="$(cd "$TEST_TMPDIR" && pwd -P)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    export CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
    # git reads no config but the fixture repository's own.
    export GIT_CONFIG_NOSYSTEM=1
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE CLAUDE_SESSION_NAME 2>/dev/null || true
    REPO="$TEST_TMPDIR/repo"
}

teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CS_NO_UPDATE_CHECK CS_NO_ITERM2 GIT_CONFIG_NOSYSTEM 2>/dev/null || true
}

# A repository with art/a.txt, art/del.txt and code/c.txt committed, and a
# .gitignore that ignores ignored/ and *.log.
_mk_repo() {
    mkdir -p "$REPO/art" "$REPO/code"
    git -C "$REPO" init -q .
    git -C "$REPO" config user.email test@example.com
    git -C "$REPO" config user.name test
    echo a > "$REPO/art/a.txt"
    echo d > "$REPO/art/del.txt"
    echo c > "$REPO/code/c.txt"
    printf 'ignored/\n*.log\n' > "$REPO/.gitignore"
    git -C "$REPO" add .
    git -C "$REPO" commit -qm init
}

# The caller's snapshot, taken as section 6 says: git status, NUL-ended records.
_snap() {
    git -C "$REPO" status --porcelain=v1 -z -uall --no-renames > "$TEST_TMPDIR/snap"
}

# The paths to name, one argument each, NUL-separated into $TEST_TMPDIR/named.
_name() {  # path...
    printf '%s\0' "$@" > "$TEST_TMPDIR/named"
}

# cs -commit-paths run in the fixture repository with the named paths on
# stdin. Sets RC, OUT (stdout) and ERR (stderr).
_commit_paths() {  # cs -commit-paths arguments...
    RC=0
    (cd "$REPO" && "$CS_BIN" -commit-paths "$@") < "$TEST_TMPDIR/named" \
        > "$TEST_TMPDIR/out" 2> "$TEST_TMPDIR/err" || RC=$?
    OUT=$(cat "$TEST_TMPDIR/out")
    ERR=$(cat "$TEST_TMPDIR/err")
}

# What the repository reads as: status, the index's entries, HEAD and the
# branch it names, into <file>, for a before-and-after cmp.
_state() {  # file
    {
        git -C "$REPO" status --porcelain=v1 -z -uall --no-renames
        git -C "$REPO" ls-files -s -z
        git -C "$REPO" rev-parse HEAD
        git -C "$REPO" symbolic-ref -q HEAD || true
    } > "$1"
}

# The paths and kinds of change the commit at HEAD holds, one "X<TAB>path" a line.
_head_changes() {
    git -C "$REPO" diff-tree -r --no-renames --no-commit-id --name-status HEAD
}

# Takes the repository's state and a copy of its index file, for
# _assert_untouched after a refused call. A status runs first, so the index
# holds fresh stat data and the copy is what any later read sees.
_before() {
    git -C "$REPO" status > /dev/null
    _state "$TEST_TMPDIR/state.before"
    cp "$REPO/.git/index" "$TEST_TMPDIR/index.before"
}

# A refusal: exit 1, the error given, and HEAD, the status, the index's
# entries and the index file itself as _before found them.
_assert_refused() {  # expected stderr
    assert_eq "1" "$RC" "the call is refused" || return 1
    assert_eq "$1" "$ERR" "the refusal names why" || return 1
    assert_eq "" "$OUT" "nothing on stdout" || return 1
    _state "$TEST_TMPDIR/state.after"
    cmp -s "$TEST_TMPDIR/state.before" "$TEST_TMPDIR/state.after" \
        || { echo "  FAIL: HEAD, the status or the index entries changed"; return 1; }
    cmp -s "$TEST_TMPDIR/index.before" "$REPO/.git/index" \
        || { echo "  FAIL: the index file changed"; return 1; }
}

# A modified, a new and a deleted path in the write set are committed, and
# nothing else: a peer's staged file stays staged and out of the commit.
test_commits_the_named_paths_and_nothing_else() {
    _mk_repo
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    echo c2 > "$REPO/code/c.txt"
    git -C "$REPO" add code/c.txt
    _snap
    echo a2 > "$REPO/art/a.txt"
    echo n > "$REPO/art/new.txt"
    rm "$REPO/art/del.txt"
    _name art/a.txt art/new.txt art/del.txt
    _commit_paths -m "job one" --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the commit is made: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "stdout is the new HEAD" || return 1
    assert_eq "$head" "$(git -C "$REPO" rev-parse HEAD^)" "the commit sits on the start commit" || return 1
    assert_eq "job one" "$(git -C "$REPO" log -1 --format=%s)" "the message is the caller's" || return 1
    assert_eq "M	art/a.txt
D	art/del.txt
A	art/new.txt" "$(_head_changes)" "the commit holds the three named paths only" || return 1
    assert_eq "M  code/c.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the peer's file is still staged, and nothing else is dirty" || return 1
}

# A changed path outside every write-set entry is refused before anything is
# written, even when another named path lies inside.
test_refuses_a_path_outside_the_write_set() {
    _mk_repo
    _snap
    echo a2 > "$REPO/art/a.txt"
    echo c2 > "$REPO/code/c.txt"
    _name art/a.txt code/c.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --within docs/x.md --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: code/c.txt lies outside the write set; nothing committed" || return 1
}

# Nothing under .cs/ is ever committed, in any letter case: git's status reaches
# the helper with those records dropped, so a name there is one git does not
# list. A folder spelled .CS or .cS on disk is refused like the tracked .cs/.
test_refuses_any_spelling_of_cs() {
    _mk_repo
    _snap
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    mkdir "$REPO/.CS"
    echo x > "$REPO/.CS/x"
    _name .CS/x
    _before
    _commit_paths -m one --since "$head" --within . --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git does not list .CS/x as changed under that exact name, and lists nothing under .cs/; nothing committed" || return 1
    rm -r "$REPO/.CS"
    mkdir "$REPO/.cS"
    echo y > "$REPO/.cS/y"
    _name .cS/y
    _before
    _commit_paths -m one --since "$head" --within . --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git does not list .cS/y as changed under that exact name, and lists nothing under .cs/; nothing committed" || return 1
}

# A path already changed when the work started is the user's, not the job's:
# refused, whether a tracked file or a file inside an untracked folder (the
# snapshot lists each file of it), until the caller names it with
# --include-dirty.
test_refuses_a_path_the_snapshot_lists() {
    _mk_repo
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    echo user > "$REPO/art/a.txt"
    mkdir "$REPO/art/userwip"
    echo f > "$REPO/art/userwip/f.txt"
    _snap
    echo job >> "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: art/a.txt was already changed when the work started (the snapshot lists it); nothing committed" || return 1
    _name art/userwip/f.txt
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: art/userwip/f.txt was already changed when the work started (the snapshot lists it); nothing committed" || return 1
    _name art/a.txt
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap" --include-dirty art/a.txt
    assert_eq "0" "$RC" "--include-dirty lets the named path through: $ERR" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds it" || return 1
}

run_test test_commits_the_named_paths_and_nothing_else
run_test test_refuses_a_path_outside_the_write_set
run_test test_refuses_any_spelling_of_cs
run_test test_refuses_a_path_the_snapshot_lists

report_results
