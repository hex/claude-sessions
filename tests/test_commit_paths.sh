#!/usr/bin/env bash
# ABOUTME: Tests for cs -commit-paths, the hidden helper that commits exactly the paths a caller
# ABOUTME: names inside its write set, with real git and real hooks: each refusal, each proof, each exit code.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"

setup() {
    TEST_TMPDIR="$(make_temp_dir test_commit_paths)"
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

# A pre-commit hook of <shell body>, run by git with sh.
_hook() {  # hook name, shell body
    printf '#!/bin/sh\n%s\n' "$2" > "$REPO/.git/hooks/$1"
    chmod +x "$REPO/.git/hooks/$1"
}

# The commit the last undo moved HEAD away from: the reflog's previous HEAD.
_undone_commit() {
    git -C "$REPO" rev-parse 'HEAD@{1}'
}

# After an undo: HEAD, the status, the index entries and the index file as
# _before found them.
_assert_refused_state() {
    _state "$TEST_TMPDIR/state.after"
    cmp -s "$TEST_TMPDIR/state.before" "$TEST_TMPDIR/state.after" \
        || { echo "  FAIL: HEAD, the status or the index entries changed"; return 1; }
    cmp -s "$TEST_TMPDIR/index.before" "$REPO/.git/index" \
        || { echo "  FAIL: the index file changed"; return 1; }
}

# The helper's lock and its copy of the index live in the checkout's git
# folder: nothing is made at the sessions root, and the copy is gone.
_assert_no_copy_left() {
    assert_not_exists "$CS_SESSIONS_ROOT/.checkouts" "nothing is made at the sessions root" || return 1
    assert_eq "" "$(cd "$REPO/.git" && ls -d cs-commit-paths-index.* 2>/dev/null)" "the copy of the index is gone" || return 1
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
    _assert_no_copy_left || return 1
    # A tracked folder replaced by a link and another by a file are committed
    # as those replacements.
    mkdir -p "$REPO/art/linked" "$REPO/art/filed"
    echo x > "$REPO/art/linked/x.txt"
    echo y > "$REPO/art/filed/y.txt"
    git -C "$REPO" add art/linked art/filed
    git -C "$REPO" commit -qm folders -- art/linked art/filed
    head=$(git -C "$REPO" rev-parse HEAD)
    _snap
    rm -r "$REPO/art/linked" "$REPO/art/filed"
    ln -s ../code/c.txt "$REPO/art/linked"
    echo f > "$REPO/art/filed"
    _name art/linked art/linked/x.txt art/filed art/filed/y.txt
    _commit_paths -m "job two" --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the replacements are committed: $ERR" || return 1
    assert_eq "A	art/filed
A	art/linked
D	art/filed/y.txt
D	art/linked/x.txt" "$(_head_changes | LC_ALL=C sort)" "the commit holds each replacement" || return 1
    assert_eq "120000" "$(git -C "$REPO" ls-tree HEAD art/linked | cut -c1-6)" "the link is committed as a link" || return 1
    assert_eq "M  code/c.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "nothing else is dirty after the replacements" || return 1
}

# Run from a folder below the toplevel, with a snapshot path relative to that
# folder: the names are the toplevel's, as git lists them, and the snapshot is
# the one the caller named.
test_runs_from_a_folder_below_the_toplevel() {
    _mk_repo
    echo user > "$REPO/code/c.txt"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    RC=0
    (cd "$REPO/art" && "$CS_BIN" -commit-paths -m one --since "$(git rev-parse HEAD)" --within art/ --snapshot ../../snap) \
        < "$TEST_TMPDIR/named" > "$TEST_TMPDIR/out" 2> "$TEST_TMPDIR/err" || RC=$?
    assert_eq "0" "$RC" "the commit is made: $(cat "$TEST_TMPDIR/err")" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path" || return 1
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

# An ignored path is one git does not list: refused before any index write,
# so a new file named beside it is not left added (git add -N stops at the
# ignored path after adding the others).
test_refuses_an_ignored_path_before_the_index_is_touched() {
    _mk_repo
    _snap
    mkdir "$REPO/ignored"
    echo x > "$REPO/ignored/x"
    echo n > "$REPO/art/new.txt"
    _name art/new.txt ignored/x
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --within ignored/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git does not list ignored/x as changed under that exact name, and lists nothing under .cs/; nothing committed" || return 1
}

# git lists an untracked repository inside the checkout as a folder. Naming
# the folder would commit a gitlink with no .gitmodules, and a file inside it
# is not one git lists: both refused.
test_refuses_an_untracked_nested_repository() {
    _mk_repo
    _snap
    mkdir "$REPO/art/nested"
    git -C "$REPO/art/nested" init -q .
    echo f > "$REPO/art/nested/f"
    git -C "$REPO/art/nested" add f
    git -C "$REPO/art/nested" -c user.email=test@example.com -c user.name=test commit -qm nested
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    _name art/nested/
    _before
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: art/nested/ is a folder, not a file (an untracked repository?); nothing committed" || return 1
    _name art/nested/f
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git does not list art/nested/f as changed under that exact name, and lists nothing under .cs/; nothing committed" || return 1
}

# A volume that ignores case finds art/a.txt as Art/a.txt, and git add would
# take it; the helper takes only git's own spelling.
test_refuses_another_letter_case_of_a_tracked_path() {
    _mk_repo
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name Art/a.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --within Art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git does not list Art/a.txt as changed under that exact name, and lists nothing under .cs/; nothing committed" || return 1
}

# Drift: a path in the write set that changed after the snapshot and is not
# named stops the commit, naming it; a path the caller leaves with
# --leave-file is its own and stays uncommitted. A change outside the write
# set is not drift.
test_refuses_an_unnamed_change_in_the_write_set_unless_left() {
    _mk_repo
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    _snap
    echo a2 > "$REPO/art/a.txt"
    echo n > "$REPO/art/new.txt"
    echo c2 > "$REPO/code/c.txt"
    _name art/new.txt
    _before
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: art/a.txt changed in the write set after the work started and is not named; name it, or leave it with --leave-file; nothing committed" || return 1
    printf 'art/a.txt\0' > "$TEST_TMPDIR/leave"
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap" --leave-file "$TEST_TMPDIR/leave"
    assert_eq "0" "$RC" "the left path does not stop the commit: $ERR" || return 1
    assert_eq "A	art/new.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
    assert_eq " M art/a.txt
 M code/c.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the left path and the path outside stay changed" || return 1
}

# The work started at --since: a HEAD that moved since (a commit made
# outside the helper), and a merge in progress, are refused.
test_refuses_a_moved_head_and_a_merge_in_progress() {
    _mk_repo
    local head moved
    head=$(git -C "$REPO" rev-parse HEAD)
    _snap
    echo c2 > "$REPO/code/c.txt"
    git -C "$REPO" commit -qam "a peer's commit"
    moved=$(git -C "$REPO" rev-parse HEAD)
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: HEAD is $moved, not $head, where the work started; nothing committed" || return 1
    git -C "$REPO" checkout -q -b other "$head"
    echo c3 > "$REPO/code/c.txt"
    git -C "$REPO" commit -qam other
    git -C "$REPO" checkout -q -
    git -C "$REPO" merge -q other > /dev/null 2>&1 && { echo "  FAIL: the fixture's merge did not stop"; return 1; }
    _before
    _commit_paths -m one --since "$moved" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: a merge, rebase, cherry-pick, revert or bisect is in progress in $REPO; nothing committed" || return 1
}

# Another git command holds the index: refused before anything is written.
test_refuses_a_held_index_lock() {
    _mk_repo
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    : > "$REPO/.git/index.lock"
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: $REPO/.git/index.lock exists: another git command holds the index, or one crashed; nothing committed" || return 1
    assert_file_exists "$REPO/.git/index.lock" "the lock is left to its holder" || return 1
}

# Design test 5: a pre-commit hook runs git add -u, and a peer's unstaged
# edit enters the commit. The helper undoes its own commit: HEAD, the status,
# the index's entries and the index file itself read as before the call, and
# it exits 3 naming the commit and the path. A hook that adds an untracked
# file outside the write set is undone the same way.
test_undoes_a_commit_a_hook_put_unnamed_paths_in() {
    _mk_repo
    _hook pre-commit 'git add -u'
    echo c2 > "$REPO/code/c.txt"
    _snap
    echo a2 > "$REPO/art/a.txt"
    echo n > "$REPO/art/new.txt"
    _name art/a.txt art/new.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "3" "$RC" "the polluted commit is undone: $ERR" || return 1
    assert_eq "undid the commit $(_undone_commit): a hook put paths in it that were not named:
  code/c.txt" "$ERR" "the undo names the commit and the path" || return 1
    assert_eq "" "$OUT" "no sha on stdout" || return 1
    _assert_refused_state || return 1
    _hook pre-commit 'git add -- notes.txt'
    echo note > "$REPO/notes.txt"
    _snap
    echo b > "$REPO/art/b.txt"
    _name art/b.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "3" "$RC" "a hook adding another file is undone: $ERR" || return 1
    assert_eq "undid the commit $(_undone_commit): a hook put paths in it that were not named:
  notes.txt" "$ERR" "the undo names the added file" || return 1
    _assert_refused_state || return 1
}

# The commit is judged by everything it holds, .cs/ included: a hook that
# stages a tracked .cs/README.md the session changed is undone like any other.
test_undoes_a_commit_a_hook_put_a_cs_path_in() {
    _mk_repo
    mkdir "$REPO/.cs"
    echo r > "$REPO/.cs/README.md"
    git -C "$REPO" add .cs/README.md
    git -C "$REPO" commit -qm records
    _hook pre-commit 'git add -u'
    _snap
    echo r2 > "$REPO/.cs/README.md"
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within . --snapshot "$TEST_TMPDIR/snap"
    assert_eq "3" "$RC" "the commit holding .cs/README.md is undone: $ERR" || return 1
    assert_eq "undid the commit $(_undone_commit): a hook put paths in it that were not named:
  .cs/README.md" "$ERR" "the undo names the .cs path" || return 1
    _assert_refused_state || return 1
    _assert_no_copy_left || return 1
}

# 1.4 J: the hook also appends to a peer's file that was already modified.
# git status reads the same for it before and after; the file's hash does
# not, so the undo says the hook changed it on disk and leaves it so.
test_an_undo_names_the_files_a_hook_changed_on_disk() {
    _mk_repo
    _hook pre-commit 'git add -u
echo hooked >> code/c.txt'
    echo c2 > "$REPO/code/c.txt"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    git -C "$REPO" status > /dev/null
    cp "$REPO/.git/index" "$TEST_TMPDIR/index.before"
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "3" "$RC" "the polluted commit is undone: $ERR" || return 1
    assert_eq "undid the commit $(_undone_commit): a hook put paths in it that were not named:
  code/c.txt
a hook also changed these files that were not named; they stay as it left them:
  code/c.txt" "$ERR" "the undo names the file the hook changed on disk" || return 1
    assert_eq "$head" "$(git -C "$REPO" rev-parse HEAD)" "HEAD is back" || return 1
    cmp -s "$TEST_TMPDIR/index.before" "$REPO/.git/index" || { echo "  FAIL: the index file changed"; return 1; }
    assert_eq "c2
hooked" "$(cat "$REPO/code/c.txt")" "the file is as the hook left it" || return 1
}

# Design test 6: a new file is named (git add -N stages it), a peer's file is
# staged, and the pre-commit hook fails. Nothing is committed, and the index
# file is byte for byte the one from before the call: the new file is
# untracked again.
test_a_failing_hook_leaves_the_index_byte_for_byte() {
    _mk_repo
    _hook pre-commit 'exit 1'
    echo c2 > "$REPO/code/c.txt"
    git -C "$REPO" add code/c.txt
    _snap
    echo n > "$REPO/art/new.txt"
    _name art/new.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git commit failed; the index is as it was; nothing committed" || return 1
    assert_eq "M  code/c.txt
?? art/new.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the peer's file is staged and the new file untracked" || return 1
    _assert_no_copy_left || return 1
}

# Exit 2: the hook fails and leaves index.lock held (a folder, which git's own
# rollback cannot remove), so the index cannot be put back. The helper says
# so and names the copy of the index from before the call, which it keeps.
test_an_index_lock_held_at_the_restore_keeps_the_copy() {
    _mk_repo
    _hook pre-commit 'rm -f .git/index.lock
mkdir .git/index.lock
exit 1'
    _snap
    echo n > "$REPO/art/new.txt"
    _name art/new.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    rmdir "$REPO/.git/index.lock"
    assert_eq "2" "$RC" "the index could not be restored: $ERR" || return 1
    local last copy
    last=$(printf '%s\n' "$ERR" | tail -n 1)
    copy=${last##* kept at }
    assert_eq "Error: git commit failed, and the index could not be restored: $REPO/.git/index.lock is held; the index from before the call is kept at $copy" \
        "$last" "the error names the kept copy" || return 1
    assert_file_exists "$copy" "the copy is kept" || return 1
    cmp -s "$TEST_TMPDIR/index.before" "$copy" || { echo "  FAIL: the copy is not the index from before the call"; return 1; }
    assert_eq "$(git -C "$REPO" rev-parse 'HEAD')" "$(git -C "$REPO" rev-parse 'HEAD@{0}')" "nothing committed" || return 1
}

# 1.4 B: a formatter hook rewrites the committed file and stages it. The
# commit holds the formatted text, and the file and the index agree with it.
test_a_formatter_hook_that_stages_its_rewrite_ends_clean() {
    _mk_repo
    _hook pre-commit 'for f in $(git diff --cached --name-only); do tr a-z A-Z < "$f" > "$f.t" && mv "$f.t" "$f" && git add "$f"; done'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the formatted commit stands: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "stdout is the sha" || return 1
    assert_eq "A2" "$(git -C "$REPO" show HEAD:art/a.txt)" "the commit holds the formatted text" || return 1
    assert_eq "" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the file and the index agree with the commit" || return 1
}

# 1.4 B2: the hook rewrites only the staged copy, so the file on disk differs
# from the commit. The commit stands (it holds the named path only), and the
# helper exits 4 naming the path; the file stays as the caller wrote it.
test_a_hook_that_rewrites_only_the_staged_copy_leaves_the_commit_standing() {
    _mk_repo
    _hook pre-commit 'echo FORMATTED > .git/f.tmp
h=$(git hash-object -w .git/f.tmp)
git update-index --cacheinfo 100644,$h,art/a.txt'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "4" "$RC" "the commit stands, with a difference: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "stdout is the sha" || return 1
    assert_eq "committed $OUT, but a hook changed what was staged, so these files differ from the commit:
  art/a.txt" "$ERR" "the path that differs is named" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
    assert_eq "FORMATTED" "$(git -C "$REPO" show HEAD:art/a.txt)" "the commit holds the hook's text" || return 1
    assert_eq "a2" "$(cat "$REPO/art/a.txt")" "the file is the caller's" || return 1
}

# Proof 2: the hook appends to a peer's already-modified file and stages
# nothing. The commit holds only the named path, so it stands, and the helper
# exits 4 naming the file the hook changed, which its status alone would not
# show.
test_a_hook_that_changes_an_unnamed_file_leaves_the_commit_standing() {
    _mk_repo
    _hook pre-commit 'echo hooked >> code/c.txt'
    echo c2 > "$REPO/code/c.txt"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "4" "$RC" "the commit stands, with a difference: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "stdout is the sha" || return 1
    assert_eq "committed $OUT, but a hook changed these files or index entries that were not named:
  code/c.txt" "$ERR" "the changed file is named" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
}

# Exit 5: a hook puts a peer's edit in the commit, and the undo cannot move
# HEAD back (a reference-transaction hook refuses any move to an ancestor).
# The commit stands, and the helper says so, naming the paths it holds.
test_a_failed_undo_says_the_commit_stands() {
    _mk_repo
    _hook pre-commit 'git add -u'
    _hook reference-transaction '[ "$1" = prepared ] || exit 0
while read -r old new ref; do
    case "$old$new" in *0000000000000000000000000000000000000000*) continue ;; esac
    [ "$old" != "$new" ] || continue
    if git merge-base --is-ancestor "$new" "$old"; then exit 1; fi
done
exit 0'
    echo c2 > "$REPO/code/c.txt"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "5" "$RC" "the undo failed: $ERR" || return 1
    local sha last
    sha=$(git -C "$REPO" rev-parse HEAD)
    last=$(printf '%s\n' "$ERR" | tail -n 4)
    assert_eq "the commit $sha stands and holds paths that were not named, and cs could not undo it:
  code/c.txt
a hook also changed these files that were not named; they stay as it left them:
  code/c.txt" "$last" "the helper says the commit stands and names the file the hook staged" || return 1
    assert_eq "M	art/a.txt
M	code/c.txt" "$(_head_changes)" "the commit is the polluted one" || return 1
}

# A post-commit hook commits again: the start's branch is two commits atop
# the start, so the helper cannot tell its own commit, checks nothing and
# undoes nothing, and exits 5 naming what it left; the hook's commit stays.
test_a_head_moved_during_the_commit_is_not_undone() {
    _mk_repo
    _hook post-commit 'git update-ref HEAD $(git commit-tree HEAD^{tree} -p HEAD -m extra)'
    _snap
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$head" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "5" "$RC" "the moved HEAD is reported: $ERR" || return 1
    local tip
    tip=$(git -C "$REPO" rev-parse HEAD)
    assert_eq "git committed, but a hook moved HEAD or a branch during the call, and cs cannot name its commit:
cs put nothing back, as it cannot tell which commit is its own; left:
  HEAD is $(git -C "$REPO" symbolic-ref HEAD) at $tip
  $(git -C "$REPO" symbolic-ref HEAD) is at $tip
  the index is as git left it
HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named" \
        "$ERR" "the helper says what it left" || return 1
    assert_eq "extra" "$(git -C "$REPO" log -1 --format=%s)" "the hook's commit stays" || return 1
}

# 1.4 F: names with a space and with a newline are committed as named, and a
# peer's staged rename outside the write set stays staged as a deletion and
# an addition.
test_commits_odd_names_and_leaves_a_staged_rename_outside() {
    _mk_repo
    git -C "$REPO" mv code/c.txt code/d.txt
    _snap
    echo a2 > "$REPO/art/a.txt"
    echo n > "$REPO/art/new.txt"
    echo x > "$REPO/art/sp ace.txt"
    echo y > "$REPO/art/new"$'\n'"line.txt"
    _name art/a.txt art/new.txt "art/sp ace.txt" "art/new"$'\n'"line.txt"
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the commit is made: $ERR" || return 1
    assert_eq "art/a.txt|art/new"$'\n'"line.txt|art/new.txt|art/sp ace.txt|" \
        "$(git -C "$REPO" diff-tree -r --no-commit-id --name-only -z HEAD | tr '\0' '|')" \
        "the commit holds the four named paths" || return 1
    assert_eq "D  code/c.txt
A  code/d.txt" "$(git -C "$REPO" status --porcelain=v1 -uall --no-renames)" "the rename is still staged" || return 1
}

# A file named art/*.txt is that file, not a pattern: art/a.txt, changed
# before the work started, stays out of the commit.
test_takes_a_name_that_is_a_glob_literally() {
    _mk_repo
    echo user > "$REPO/art/a.txt"
    _snap
    echo star > "$REPO/art/*.txt"
    _name 'art/*.txt'
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the commit is made: $ERR" || return 1
    assert_eq "A	art/*.txt" "$(_head_changes)" "the commit holds the file of that name only" || return 1
    assert_eq " M art/a.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "art/a.txt stays changed" || return 1
}

# 1.4 I: the write set is the whole checkout and .cs/ is tracked. The launch
# wrote .cs/brief.md before the snapshot; the worker then edits
# .cs/README.md and adds .cs/narrative.md. None of them is drift, the commit
# holds the named path only, and they stay as they were; naming one of them
# is refused.
test_a_whole_checkout_write_set_never_sees_cs() {
    _mk_repo
    mkdir "$REPO/.cs"
    echo r > "$REPO/.cs/README.md"
    git -C "$REPO" add .cs/README.md
    git -C "$REPO" commit -qm records
    echo b > "$REPO/.cs/brief.md"
    _snap
    echo r2 > "$REPO/.cs/README.md"
    echo n > "$REPO/.cs/narrative.md"
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    local head
    head=$(git -C "$REPO" rev-parse HEAD)
    _commit_paths -m one --since "$head" --within . --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the commit is made: $ERR" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
    assert_eq " M .cs/README.md
?? .cs/brief.md
?? .cs/narrative.md" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the .cs paths stay as they were" || return 1
    _name .cs/README.md
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within . --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git does not list .cs/README.md as changed under that exact name, and lists nothing under .cs/; nothing committed" || return 1
}

# A .cs folder at any depth, in any letter case, is a session's records (a
# session folder inside the repository): never drift, never committed.
test_a_cs_folder_at_any_depth_is_never_seen() {
    _mk_repo
    mkdir -p "$REPO/art/.cs"
    echo r > "$REPO/art/.cs/README.md"
    git -C "$REPO" add art/.cs/README.md
    git -C "$REPO" commit -qm "a session's records"
    _snap
    echo r2 > "$REPO/art/.cs/README.md"
    mkdir "$REPO/art/sub"
    mkdir "$REPO/art/sub/.Cs"
    echo n > "$REPO/art/sub/.Cs/narrative.md"
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the records are not drift: $ERR" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
    assert_eq " M art/.cs/README.md
?? art/sub/.Cs/narrative.md" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the records stay as they were" || return 1
    _name art/.cs/README.md
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: git does not list art/.cs/README.md as changed under that exact name, and lists nothing under .cs/; nothing committed" || return 1
}

# The sessions root lies inside the repository: the helper's lock and its copy
# of the index are made in the git folder, so they never show in the status
# it reads, and a whole-checkout write set commits the named path.
test_its_own_files_never_show_in_the_checkout() {
    _mk_repo
    export CS_SESSIONS_ROOT="$REPO/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    echo "sessions/" >> "$REPO/.git/info/exclude"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within . --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the commit is made: $ERR" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
    _assert_no_copy_left || return 1
    : > "$REPO/.git/info/exclude"
    _snap
    echo a3 > "$REPO/art/a.txt"
    _commit_paths -m two --since "$(git -C "$REPO" rev-parse HEAD)" --within . --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "a sessions root git lists is not drift either: $ERR" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the second commit holds the named path only" || return 1
}

# A post-commit hook leaves a child running in the background. The child
# must not inherit the helper's lock: the next call takes the lock at once.
test_a_hooks_background_child_does_not_hold_the_lock() {
    _mk_repo
    mkfifo "$TEST_TMPDIR/fifo"
    _hook post-commit "(cat '$TEST_TMPDIR/fifo' > /dev/null 2>&1 &)"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    local first="$RC" t0 t1
    _snap
    echo a3 > "$REPO/art/a.txt"
    t0=$(date +%s)
    _commit_paths -m two --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    t1=$(date +%s)
    : <> "$TEST_TMPDIR/fifo"
    assert_eq "0" "$first" "the first call commits" || return 1
    assert_eq "0" "$RC" "the second call is not held off by the hook's child: $ERR" || return 1
    [ $((t1 - t0)) -lt 10 ] || { echo "  FAIL: the second call took $((t1 - t0)) s"; return 1; }
}

# The snapshot is git status --porcelain=v1 -z output: a file in another
# shape (newline-ended, or records that are not "XY path") is refused with
# its name, before anything is read from it.
test_refuses_a_snapshot_that_is_not_nul_ended_status_records() {
    _mk_repo
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    printf ' M art/a.txt\n' > "$TEST_TMPDIR/snap"
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: the snapshot $TEST_TMPDIR/snap is not NUL-ended git status --porcelain=v1 records; nothing committed" || return 1
    printf 'art/a.txt\0' > "$TEST_TMPDIR/snap"
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: the snapshot $TEST_TMPDIR/snap is not NUL-ended git status --porcelain=v1 records; nothing committed" || return 1
    printf ' M code/c.txt\0?? art/new.txt' > "$TEST_TMPDIR/snap"
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    _assert_refused "Error: the snapshot $TEST_TMPDIR/snap is not NUL-ended git status --porcelain=v1 records; nothing committed" || return 1
    printf ' M code/c.txt\0?? art/new.txt\0' > "$TEST_TMPDIR/snap"
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "well-formed records pass: $ERR" || return 1
}

# A hook moves HEAD or its branch and git commit then fails: a commit may
# stand, HEAD may be another commit, or HEAD may name another branch. The
# helper reads HEAD and its branch again, puts them and the index back where
# the work started, and exits 3: HEAD, its branch, the status and the index
# read as before the call.
test_a_failed_commit_that_moved_head_is_put_back() {
    _mk_repo
    local start branch body
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    for body in 'rm -f .git/index.lock' \
        'git update-ref HEAD "$(git commit-tree -p HEAD -m sneaky "HEAD^{tree}")"' \
        'git symbolic-ref HEAD refs/heads/other'; do
        _hook pre-commit "$body"
        git -C "$REPO" checkout -q -- art/a.txt
        _snap
        echo "$body" > "$REPO/art/a.txt"
        _name art/a.txt
        _before
        _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
        assert_eq "3" "$RC" "the moved HEAD is put back ($body): $ERR" || return 1
        assert_eq "" "$OUT" "no sha on stdout ($body)" || return 1
        _assert_refused_state || return 1
        case "$body" in
            *symbolic-ref*)
                assert_eq "git commit failed, and a hook moved HEAD or a branch during the call:
  pointed HEAD at $branch again
cs put HEAD back to $branch at $start and the index as it was: the call commits nothing" \
                    "$(printf '%s\n' "$ERR" | tail -n 3)" "the helper says HEAD named another branch" || return 1
                ;;
            *)
                assert_eq "git commit failed, and a hook moved HEAD or a branch during the call:
  moved $branch back from $(git -C "$REPO" rev-parse "$branch@{1}") to $start
cs put HEAD back to $branch at $start and the index as it was: the call commits nothing" \
                    "$(printf '%s\n' "$ERR" | tail -n 3)" "the helper says HEAD moved ($body)" || return 1
                ;;
        esac
    done
    # A reference-transaction hook refuses every move to an ancestor: HEAD
    # cannot be put back, and the helper exits 5 naming where HEAD is.
    _hook pre-commit 'git update-ref HEAD "$(git commit-tree -p HEAD -m sneaky "HEAD^{tree}")"'
    _hook reference-transaction '[ "$1" = prepared ] || exit 0
while read -r old new ref; do
    case "$old$new" in *0000000000000000000000000000000000000000*) continue ;; esac
    [ "$old" != "$new" ] || continue
    if git merge-base --is-ancestor "$new" "$old"; then exit 1; fi
done
exit 0'
    git -C "$REPO" checkout -q -- art/a.txt
    _snap
    echo a5 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "5" "$RC" "HEAD cannot be put back: $ERR" || return 1
    assert_eq "cs could not put back where the work started, $branch at $start; left:
  $branch is at $(git -C "$REPO" rev-parse HEAD); cs could not move it back
  HEAD is $branch at $(git -C "$REPO" rev-parse HEAD)
  the index is as git left it
HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named" \
        "$(printf '%s\n' "$ERR" | tail -n 5)" "the helper names where HEAD is" || return 1
    assert_eq "sneaky" "$(git -C "$REPO" log -1 --format=%s)" "the hook's commit stands" || return 1
}

# A pre-commit hook switches to a new branch at the same commit, and the
# commit lands there. The start's branch did not move, so the helper cannot
# tell which commit is its own: it moves nothing and exits 5 naming HEAD and
# the start's branch.
test_a_branch_switched_during_the_call_is_left_as_found() {
    _mk_repo
    local start branch
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    _hook pre-commit 'git checkout -q -b other'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    local landed
    landed=$(git -C "$REPO" rev-parse refs/heads/other)
    assert_eq "5" "$RC" "nothing is undone: $ERR" || return 1
    assert_eq "" "$OUT" "no sha on stdout" || return 1
    assert_eq "$start" "$(git -C "$REPO" rev-parse "$landed^")" "the commit landed on the other branch" || return 1
    assert_eq "refs/heads/other" "$(git -C "$REPO" symbolic-ref HEAD)" "HEAD still names the other branch" || return 1
    assert_eq "git committed, but a hook moved HEAD or a branch during the call, and cs cannot name its commit:
cs put nothing back, as it cannot tell which commit is its own; left:
  HEAD is refs/heads/other at $landed
  $branch is at $start
  the index is as git left it
HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named" "$ERR" "the helper names what it left" || return 1
}

# 2000 changed files outside the write set (a build's output, say): the
# helper reads them in a bounded number of git calls, so the call ends well
# inside the 30 s another caller waits for the lock. The time is printed.
test_two_thousand_unnamed_changed_files_take_under_fifteen_seconds() {
    _mk_repo
    mkdir "$REPO/junk"
    local i=1 t0 t1
    while [ "$i" -le 2000 ]; do
        echo "$i" > "$REPO/junk/f$i"
        i=$((i + 1))
    done
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    t0=$(date +%s)
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    t1=$(date +%s)
    echo "  measured: $((t1 - t0)) s with 2000 unnamed changed files (bash $BASH_VERSION)"
    assert_eq "0" "$RC" "the commit is made: $ERR" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
    [ $((t1 - t0)) -lt 15 ] || { echo "  FAIL: the call took $((t1 - t0)) s, not under 15 s"; return 1; }
}

# A peer's code/c.txt is staged and changed again on disk (MM). A post-commit
# hook stages other content for it: the status still reads MM and the file
# on disk is the same, but its index entry changed. The commit stands, and
# the helper exits 4 naming the path.
test_a_hook_that_restages_an_unnamed_path_leaves_the_commit_standing() {
    _mk_repo
    echo c2 > "$REPO/code/c.txt"
    git -C "$REPO" add code/c.txt
    echo c3 > "$REPO/code/c.txt"
    _hook post-commit 'b=$(printf "hook-B\n" | git hash-object -w --stdin); git update-index --cacheinfo 100644,$b,code/c.txt'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "4" "$RC" "the restaged entry is reported: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "the sha on stdout" || return 1
    assert_eq "committed $OUT, but a hook changed these files or index entries that were not named:
  code/c.txt" "$ERR" "the helper names the path" || return 1
    assert_eq "MM code/c.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the status reads as before" || return 1
}

# A named deletion, and a post-commit hook writes the file again. The commit
# deletes it and stands; the helper does not stage the hook's file, and exits
# 4 naming it.
test_a_deleted_path_a_hook_writes_again_is_not_staged() {
    _mk_repo
    _hook post-commit 'echo regenerated > art/del.txt'
    _snap
    rm "$REPO/art/del.txt"
    _name art/del.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "4" "$RC" "the file written again is reported: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "the sha on stdout" || return 1
    assert_eq "committed $OUT, which deletes these files, but a hook wrote them again; cs left them unstaged:
  art/del.txt" "$ERR" "the helper names the path" || return 1
    assert_eq "D	art/del.txt" "$(_head_changes)" "the commit deletes the file" || return 1
    assert_eq "?? art/del.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the hook's file is not staged" || return 1
}

# A pre-commit hook puts a named file back as HEAD has it, so the commit does
# not hold it and the edit to it is gone. The commit stands, and the helper
# exits 4 naming the path.
test_a_named_path_the_commit_does_not_hold_is_named() {
    _mk_repo
    echo b > "$REPO/art/b.txt"
    git -C "$REPO" add art/b.txt
    git -C "$REPO" commit -qm b
    _hook pre-commit 'git checkout HEAD -- art/a.txt'
    _snap
    echo a2 > "$REPO/art/a.txt"
    echo b2 > "$REPO/art/b.txt"
    _name art/a.txt art/b.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "4" "$RC" "the missing path is reported: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "the sha on stdout" || return 1
    assert_eq "committed $OUT, but it leaves these named paths as its parent had them, though they had changed at the call:
  art/a.txt" "$ERR" "the helper names the path" || return 1
    assert_eq "M	art/b.txt" "$(_head_changes)" "the commit holds art/b.txt only" || return 1
}

# A branch that was there before the call, one commit atop the start, and a
# pre-commit hook makes HEAD name it: git commit fails. The branch did not
# move, so the helper never moves it: HEAD names the start's branch again,
# the index is put back, and it exits 3.
test_a_branch_from_before_the_call_is_never_moved() {
    _mk_repo
    local start branch other body
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    other=$(git -C "$REPO" commit-tree -p HEAD -m theirs "HEAD^{tree}")
    git -C "$REPO" update-ref refs/heads/other "$other"
    for body in 'git symbolic-ref HEAD refs/heads/other' 'git checkout -q other'; do
        _hook pre-commit "$body"
        git -C "$REPO" checkout -q -- art/a.txt
        _snap
        echo "$body" > "$REPO/art/a.txt"
        _name art/a.txt
        _before
        _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
        assert_eq "$other" "$(git -C "$REPO" rev-parse refs/heads/other)" "the other branch is where it was ($body)" || return 1
        assert_eq "3" "$RC" "HEAD is put back and nothing moved ($body): $ERR" || return 1
        _assert_refused_state || return 1
        assert_eq "git commit failed, and a hook moved HEAD or a branch during the call:
  pointed HEAD at $branch again
cs put HEAD back to $branch at $start and the index as it was: the call commits nothing" \
            "$(printf '%s\n' "$ERR" | tail -n 3)" "the helper says what it put back ($body)" || return 1
    done
}

# An fsmonitor hook leaves a child running in the background each time git
# runs it, and git status and git diff run it. The child must not inherit
# the helper's lock: the next call takes the lock at once.
test_an_fsmonitor_hooks_background_child_does_not_hold_the_lock() {
    _mk_repo
    mkfifo "$TEST_TMPDIR/fifo"
    printf '#!/bin/sh\n(cat %s > /dev/null 2>&1 &)\nexit 1\n' "'$TEST_TMPDIR/fifo'" > "$TEST_TMPDIR/fsmonitor"
    chmod +x "$TEST_TMPDIR/fsmonitor"
    git -C "$REPO" config core.fsmonitor "$TEST_TMPDIR/fsmonitor"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    local first="$RC" t0 t1
    _snap
    echo a3 > "$REPO/art/a.txt"
    t0=$(date +%s)
    _commit_paths -m two --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    t1=$(date +%s)
    git -C "$REPO" config --unset core.fsmonitor
    : <> "$TEST_TMPDIR/fifo"
    assert_eq "0" "$first" "the first call commits" || return 1
    assert_eq "0" "$RC" "the second call is not held off by the hook's child: $ERR" || return 1
    [ $((t1 - t0)) -lt 10 ] || { echo "  FAIL: the second call took $((t1 - t0)) s"; return 1; }
}

# The helper resolves git once, from PATH, and runs that git for every call:
# a _CS_GIT handed down by the caller's environment is never run.
test_runs_one_git_and_ignores_an_inherited_cs_git() {
    _mk_repo
    printf '#!/bin/sh\n: > %s\nexit 1\n' "'$TEST_TMPDIR/stray-git-ran'" > "$TEST_TMPDIR/stray-git"
    chmod +x "$TEST_TMPDIR/stray-git"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    RC=0
    (cd "$REPO" && _CS_GIT="$TEST_TMPDIR/stray-git" "$CS_BIN" -commit-paths -m one --since "$(git rev-parse HEAD)" \
        --within art/ --snapshot "$TEST_TMPDIR/snap") < "$TEST_TMPDIR/named" > "$TEST_TMPDIR/out" 2> "$TEST_TMPDIR/err" || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
    assert_eq "0" "$RC" "the commit is made with PATH's git: $ERR" || return 1
    assert_not_exists "$TEST_TMPDIR/stray-git-ran" "the inherited _CS_GIT never ran" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path" || return 1
}

# 2000 files in the write set were already changed when the work started
# (the snapshot lists them), and one path is named: the drift check and the
# lookups compare sorted lists, so the call ends well inside the 30 s
# another caller waits for the lock. The time is printed.
test_two_thousand_changed_files_in_the_write_set_take_under_fifteen_seconds() {
    _mk_repo
    mkdir "$REPO/art/gen"
    local i=1 t0 t1
    while [ "$i" -le 2000 ]; do
        echo "$i" > "$REPO/art/gen/f$i"
        i=$((i + 1))
    done
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    t0=$(date +%s)
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    t1=$(date +%s)
    echo "  measured: $((t1 - t0)) s with 2000 changed files in the write set (bash $BASH_VERSION)"
    assert_eq "0" "$RC" "the commit is made: $ERR" || return 1
    assert_eq "M	art/a.txt" "$(_head_changes)" "the commit holds the named path only" || return 1
    [ $((t1 - t0)) -lt 15 ] || { echo "  FAIL: the call took $((t1 - t0)) s, not under 15 s"; return 1; }
}

# A peer's code/c.txt is modified, and a post-commit hook makes it
# executable: its content and index entry read the same, its mode on disk
# does not. The commit stands, and the helper exits 4 naming the path.
test_a_hook_that_makes_an_unnamed_file_executable_leaves_the_commit_standing() {
    _mk_repo
    echo c2 > "$REPO/code/c.txt"
    _hook post-commit 'chmod +x code/c.txt'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "4" "$RC" "the mode change is reported: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "the sha on stdout" || return 1
    assert_eq "committed $OUT, but a hook changed these files or index entries that were not named:
  code/c.txt" "$ERR" "the helper names the path" || return 1
}

# A pre-commit hook edits a peer's file and fails. Nothing is committed: the
# helper exits 1 with HEAD, its branch and the index as before, and names the
# unnamed file the hook changed, which stays as the hook left it.
test_a_failed_commit_names_the_files_a_hook_changed() {
    _mk_repo
    _hook pre-commit 'echo hook >> code/c.txt; exit 1'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "1" "$RC" "nothing is committed: $ERR" || return 1
    assert_eq "a hook changed these files that were not named; they stay as it left them:
  code/c.txt
Error: git commit failed; the index is as it was; nothing committed" "$ERR" "the helper names the file the hook changed" || return 1
    cmp -s "$TEST_TMPDIR/index.before" "$REPO/.git/index" || { echo "  FAIL: the index file changed"; return 1; }
    assert_eq " M art/a.txt
 M code/c.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the hook's edit stays" || return 1
}

# A named path git lists as AD (staged, then removed from disk) is absent from
# disk at the call, so the commit holds nothing for it and the call exits 0.
# A named path whose deletion is staged and that is gone from disk commits as
# a deletion.
test_a_named_path_added_then_removed_commits_nothing_for_it() {
    _mk_repo
    _snap
    echo a2 > "$REPO/art/a.txt"
    echo n > "$REPO/art/new.txt"
    git -C "$REPO" add art/new.txt
    rm "$REPO/art/new.txt"
    git -C "$REPO" rm -q art/del.txt
    _name art/a.txt art/new.txt art/del.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the commit stands with nothing for the AD path: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "the sha on stdout" || return 1
    assert_eq "M	art/a.txt
D	art/del.txt" "$(_head_changes)" "the commit holds the edit and the deletion" || return 1
    assert_eq "" "$(git -C "$REPO" status --porcelain=v1 -uall)" "nothing is left changed" || return 1
    # Every named path AD: git commit has nothing to commit, so nothing is
    # committed and the call exits 1.
    _snap
    echo m > "$REPO/art/more.txt"
    git -C "$REPO" add art/more.txt
    rm "$REPO/art/more.txt"
    _name art/more.txt
    _commit_paths -m two --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "1" "$RC" "an AD path alone commits nothing: $ERR" || return 1
    assert_eq "Error: git commit failed; the index is as it was; nothing committed" \
        "$(printf '%s\n' "$ERR" | tail -n 1)" "the helper says nothing was committed" || return 1
    assert_eq "AD art/more.txt" "$(git -C "$REPO" status --porcelain=v1 -uall)" "the AD path stays as it was" || return 1
}

# A post-commit hook checks out keep, an orphan branch that was there before
# the call. The helper decides what to move from the branches as they were
# before git commit ran: keep stays at its commit, the start's branch moves
# back from the helper's commit, HEAD names it again, the index is put back,
# and it exits 3 naming its commit.
test_a_post_commit_checkout_of_a_branch_from_before_leaves_it_where_it_was() {
    _mk_repo
    local start branch blob tree keep own
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    blob=$(printf 'k\n' | git -C "$REPO" hash-object -w --stdin)
    tree=$(printf '100644 blob %s\tk.txt\n' "$blob" | git -C "$REPO" mktree)
    keep=$(git -C "$REPO" commit-tree -m keep "$tree")
    git -C "$REPO" update-ref refs/heads/keep "$keep"
    _hook post-commit 'git checkout -q keep'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "$keep" "$(git -C "$REPO" rev-parse refs/heads/keep)" "keep stays at its commit" || return 1
    assert_eq "$start" "$(git -C "$REPO" rev-parse "$branch")" "the start's branch is back at the start" || return 1
    assert_eq "$branch" "$(git -C "$REPO" symbolic-ref -q HEAD)" "HEAD names the start's branch" || return 1
    cmp -s "$TEST_TMPDIR/index.before" "$REPO/.git/index" || { echo "  FAIL: the index file changed"; return 1; }
    assert_eq "3" "$RC" "the call is undone: $ERR" || return 1
    own=$(git -C "$REPO" rev-parse "$branch@{1}")
    assert_eq "git committed $own, but a hook moved HEAD or a branch during the call:
  moved $branch back from $own to $start
  pointed HEAD at $branch again
cs put HEAD back to $branch at $start and the index as it was: the call commits nothing" \
        "$(printf '%s\n' "$ERR" | head -n 4)" "the helper names its commit and each move" || return 1
}

# The work starts on a detached HEAD at S, and main is at T, a child of S. A
# post-commit hook checks out main, so HEAD no longer holds the helper's
# commit and it cannot tell which commit is its own: main stays at T, HEAD
# names main, and the helper exits 5, naming the named file the checkout
# rewrote.
test_a_detached_start_leaves_a_branch_a_hook_checks_out_where_it_was() {
    _mk_repo
    local start tip own
    echo c2 > "$REPO/code/c.txt"
    git -C "$REPO" commit -qam two
    tip=$(git -C "$REPO" rev-parse HEAD)
    git -C "$REPO" checkout -q --detach HEAD^
    start=$(git -C "$REPO" rev-parse HEAD)
    _hook post-commit 'git checkout -q main 2>/dev/null || git checkout -q master'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    local ref
    ref=$(git -C "$REPO" for-each-ref --format='%(refname)' refs/heads)
    assert_eq "$tip" "$(git -C "$REPO" rev-parse "$ref")" "the branch stays at T" || return 1
    assert_eq "$ref" "$(git -C "$REPO" symbolic-ref -q HEAD)" "HEAD names the branch the hook checked out" || return 1
    assert_eq "5" "$RC" "nothing is undone: $ERR" || return 1
    assert_eq "git committed, but a hook moved HEAD or a branch during the call, and cs cannot name its commit:
cs put nothing back, as it cannot tell which commit is its own; left:
  HEAD is $ref at $tip
  the index is as git left it
HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named
these named files no longer hold on disk what they held at the call:
  art/a.txt" "$ERR" "the helper names what it left" || return 1
}

# A post-commit hook makes HEAD name an orphan branch with no commit, so HEAD
# cannot be read. The start's branch holds the helper's commit: it moves
# back, HEAD names it again, and the helper exits 3, never exit 4.
test_a_head_a_hook_leaves_unborn_is_put_back() {
    _mk_repo
    local start branch own
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    _hook post-commit 'git checkout -q --orphan x'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "3" "$RC" "the call is undone: $ERR" || return 1
    _assert_refused_state || return 1
    own=$(git -C "$REPO" rev-parse "$branch@{1}")
    assert_eq "git committed $own, but a hook moved HEAD or a branch during the call:
  moved $branch back from $own to $start
  pointed HEAD at $branch again
cs put HEAD back to $branch at $start and the index as it was: the call commits nothing" \
        "$ERR" "the helper names its commit and each move" || return 1
}

# A hook deletes the start's branch: after the commit (post-commit, HEAD
# names the missing branch) or before it (pre-commit, the commit lands on a
# detached HEAD). cs never points HEAD at a branch that does not exist: it
# leaves HEAD as it found it and exits 5, naming its commit and the branch
# that is gone; with the start's branch gone it cannot tell which commit is
# its own, so it moves nothing.
test_a_start_branch_a_hook_deletes_leaves_head_as_found() {
    local start branch own hook head
    for hook in post-commit pre-commit; do
        rm -rf "$REPO"
        _mk_repo
        start=$(git -C "$REPO" rev-parse HEAD)
        branch=$(git -C "$REPO" symbolic-ref HEAD)
        case "$hook" in
            post-commit) _hook post-commit "git rev-parse HEAD > .git/made && git update-ref -d $branch" ;;
            pre-commit) _hook pre-commit "git checkout -q --detach && git branch -q -D ${branch#refs/heads/}" ;;
        esac
        _snap
        echo a2 > "$REPO/art/a.txt"
        _name art/a.txt
        _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
        case "$hook" in
            post-commit) own=$(cat "$REPO/.git/made") ;;
            pre-commit) own=$(git -C "$REPO" log -g -1 --format=%H --grep='^one$' HEAD) ;;
        esac
        case "$hook" in
            post-commit)
                assert_eq "$branch" "$(git -C "$REPO" symbolic-ref -q HEAD)" "HEAD still names the missing branch ($hook)" || return 1
                head="$branch, which has no commit"
                ;;
            pre-commit)
                assert_eq "" "$(git -C "$REPO" symbolic-ref -q HEAD)" "HEAD is still detached ($hook)" || return 1
                assert_eq "$own" "$(git -C "$REPO" rev-parse HEAD)" "HEAD is still at the helper's commit ($hook)" || return 1
                head="a detached HEAD at $own"
                ;;
        esac
        assert_eq "5" "$RC" "the call cannot be put back ($hook): $ERR" || return 1
        assert_eq "git committed, but a hook moved HEAD or a branch during the call, and cs cannot name its commit:
cs put nothing back, as it cannot tell which commit is its own; left:
  HEAD is $head
  $branch is gone
  the index is as git left it
HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named" "$ERR" "the helper names HEAD and the missing branch ($hook)" || return 1
    done
}

# A branch other than HEAD's, at the start before the call, gains a commit
# while the helper runs (a peer in a sibling worktree; here a post-commit
# hook stands in). The helper's commit landed on HEAD's branch, so it stands
# and the other branch keeps the peer's commit.
test_a_branch_a_peer_moves_during_the_call_is_left_alone() {
    _mk_repo
    git -C "$REPO" branch other
    _hook post-commit 'git update-ref refs/heads/other "$(git commit-tree -p refs/heads/other -m peer "HEAD^{tree}")"'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "0" "$RC" "the commit stands: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$OUT" "the sha on stdout" || return 1
    assert_eq "peer" "$(git -C "$REPO" log -1 --format=%s refs/heads/other)" "the peer's commit stays on its branch" || return 1
}

# A post-commit hook moves a branch that was at the start before the call and
# detaches HEAD, so the call is undone. A branch from before the
# call, here one checked out in a sibling worktree (a peer's commit) and one
# checked out nowhere, is never moved back: the helper names it, leaves it,
# and exits 5.
test_a_branch_that_was_there_before_an_undone_call_stays() {
    _mk_repo
    local start branch kind peer own where
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    git -C "$REPO" worktree add -q -b sib "$TEST_TMPDIR/sib"
    git -C "$REPO" branch plain
    for kind in sib plain; do
        _hook post-commit "git rev-parse HEAD > .git/made
git update-ref refs/heads/$kind \"\$(git commit-tree -p refs/heads/$kind -m peer 'refs/heads/$kind^{tree}')\"
git checkout -q --detach"
        git -C "$REPO" checkout -q -- art/a.txt
        _snap
        echo "$kind" > "$REPO/art/a.txt"
        _name art/a.txt
        _before
        _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
        peer=$(git -C "$REPO" rev-parse "refs/heads/$kind")
        own=$(cat "$REPO/.git/made")
        assert_eq "5" "$RC" "the branch is named and left ($kind): $ERR" || return 1
        assert_eq "peer" "$(git -C "$REPO" log -1 --format=%s "refs/heads/$kind")" "the peer's commit stays ($kind)" || return 1
        assert_eq "$start" "$(git -C "$REPO" rev-parse "$branch")" "HEAD's branch is at the start ($kind)" || return 1
        case "$kind" in
            sib) where="refs/heads/sib is at $peer and checked out in $TEST_TMPDIR/sib, so cs left it" ;;
            plain) where="refs/heads/plain is at $peer; it was at the start before the call, so cs left it" ;;
        esac
        assert_eq "git committed $own, but a hook moved HEAD or a branch during the call:
  moved $branch back from $own to $start
  pointed HEAD at $branch again
cs could not put back where the work started, $branch at $start; left:
  $where
  the commit cs made is $own" "$ERR" "the helper names the branch it left ($kind)" || return 1
        git -C "$REPO" update-ref "refs/heads/$kind" "$start"
    done
}

# A post-commit hook makes a branch in a new worktree, gives it a commit atop
# the start and detaches HEAD. The branch did not exist at the
# start, but it is checked out in another worktree, so the helper leaves it.
test_a_branch_a_hook_checks_out_in_a_new_worktree_stays() {
    _mk_repo
    local start branch own peer
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    _hook post-commit "git rev-parse HEAD > .git/made
unset GIT_INDEX_FILE
git worktree add -q -b fresh '$TEST_TMPDIR/fresh' HEAD^
git update-ref refs/heads/fresh \"\$(git commit-tree -p refs/heads/fresh -m peer 'refs/heads/fresh^{tree}')\"
git checkout -q --detach"
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    peer=$(git -C "$REPO" rev-parse refs/heads/fresh)
    own=$(cat "$REPO/.git/made")
    assert_eq "5" "$RC" "the branch is named and left: $ERR" || return 1
    assert_eq "peer" "$(git -C "$REPO" log -1 --format=%s refs/heads/fresh)" "the branch keeps its commit" || return 1
    assert_eq "git committed $own, but a hook moved HEAD or a branch during the call:
  moved $branch back from $own to $start
  pointed HEAD at $branch again
cs could not put back where the work started, $branch at $start; left:
  refs/heads/fresh is at $peer and checked out in $TEST_TMPDIR/fresh, so cs left it
  the commit cs made is $own" "$ERR" "the helper names the branch and its worktree" || return 1
}

# A post-commit hook runs git reset --hard HEAD^: the start's branch is back
# at the start, so the helper cannot tell which commit is its own and moves
# nothing, and the caller's edit to the named file is gone from disk. The
# helper exits 5 and names that file.
test_a_hook_that_resets_the_commit_away_names_the_named_files_it_reset() {
    _mk_repo
    local start branch
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    _hook post-commit 'git rev-parse HEAD > .git/made
git reset -q --hard HEAD^'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "5" "$RC" "nothing is undone: $ERR" || return 1
    assert_eq "git committed, but a hook moved HEAD or a branch during the call, and cs cannot name its commit:
cs put nothing back, as it cannot tell which commit is its own; left:
  HEAD is $branch at $start
  $branch is at $start
  the index is as git left it
these named files no longer hold on disk what they held at the call:
  art/a.txt" "$ERR" "the helper names the file the hook reset" || return 1
}

# A branch that was one commit atop the start before the call, and a
# post-commit hook forces it onto the start and detaches HEAD. The branch
# existed before the call, so the undo names it and leaves it, and exits 5.
test_a_branch_a_hook_forces_onto_the_start_is_named() {
    _mk_repo
    local start branch ahead own
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    ahead=$(git -C "$REPO" commit-tree -p HEAD -m ahead "HEAD^{tree}")
    git -C "$REPO" update-ref refs/heads/ahead "$ahead"
    _hook post-commit 'git rev-parse HEAD > .git/made
git branch -q -f ahead HEAD^
git checkout -q --detach'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    own=$(cat "$REPO/.git/made")
    assert_eq "5" "$RC" "the forced branch is named: $ERR" || return 1
    assert_eq "$start" "$(git -C "$REPO" rev-parse refs/heads/ahead)" "the branch stays where the hook put it" || return 1
    assert_eq "git committed $own, but a hook moved HEAD or a branch during the call:
  moved $branch back from $own to $start
  pointed HEAD at $branch again
cs could not put back where the work started, $branch at $start; left:
  refs/heads/ahead is at $start; it was at $ahead, not at the start, so cs left it
  the commit cs made is $own" "$ERR" "the helper names the branch it left" || return 1
}

# A post-commit hook edits a peer's file, forces a branch from before the
# call onto the start and detaches HEAD. The undo ends in exit 5, and it
# names the peer's file the hook changed, which stays as the hook left it.
test_an_undo_that_ends_in_exit_5_names_the_files_a_hook_changed() {
    _mk_repo
    local start branch ahead own
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    ahead=$(git -C "$REPO" commit-tree -p HEAD -m ahead "HEAD^{tree}")
    git -C "$REPO" update-ref refs/heads/ahead "$ahead"
    _hook post-commit 'git rev-parse HEAD > .git/made
echo hooked >> code/c.txt
git branch -q -f ahead HEAD^
git checkout -q --detach'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
    own=$(cat "$REPO/.git/made")
    assert_eq "5" "$RC" "the undo ends in exit 5: $ERR" || return 1
    assert_eq "git committed $own, but a hook moved HEAD or a branch during the call:
  moved $branch back from $own to $start
  pointed HEAD at $branch again
cs could not put back where the work started, $branch at $start; left:
  refs/heads/ahead is at $start; it was at $ahead, not at the start, so cs left it
  the commit cs made is $own
a hook also changed these files that were not named; they stay as it left them:
  code/c.txt" "$ERR" "the helper names the file the hook changed" || return 1
    assert_eq "c
hooked" "$(cat "$REPO/code/c.txt")" "the file stays as the hook left it" || return 1
}

# A post-commit hook checks out a new branch, and git then fails to list the
# branches, or the worktrees. The helper cannot tell what it may move, so it
# moves nothing: HEAD, the branches and the index stay as git left them, and
# it exits 5 naming them and its commit.
test_an_undo_that_cannot_read_the_branches_moves_nothing() {
    _mk_repo
    local start branch own what real oldpath
    start=$(git -C "$REPO" rev-parse HEAD)
    branch=$(git -C "$REPO" symbolic-ref HEAD)
    real=$(type -P git)
    mkdir -p "$TEST_TMPDIR/bin"
    printf '#!/bin/bash\nfor a in "$@"; do\n    if [ -e "%s/fail-$a" ]; then exit 1; fi\ndone\nexec "%s" "$@"\n' \
        "$TEST_TMPDIR" "$real" > "$TEST_TMPDIR/bin/git"
    chmod +x "$TEST_TMPDIR/bin/git"
    for what in for-each-ref worktree; do
        rm -f "$TEST_TMPDIR"/fail-*
        git -C "$REPO" checkout -q "${branch#refs/heads/}"
        git -C "$REPO" branch -q -D other 2>/dev/null || true
        git -C "$REPO" update-ref "$branch" "$start"
        git -C "$REPO" reset -q --hard
        _hook post-commit "git rev-parse HEAD > .git/made
touch '$TEST_TMPDIR/fail-$what'
git checkout -q -b other"
        _snap
        echo "$what" > "$REPO/art/a.txt"
        _name art/a.txt
        oldpath=$PATH
        PATH="$TEST_TMPDIR/bin:$PATH"
        _commit_paths -m one --since "$start" --within art/ --snapshot "$TEST_TMPDIR/snap"
        PATH=$oldpath
        own=$(cat "$REPO/.git/made")
        assert_eq "5" "$RC" "nothing is undone ($what): $ERR" || return 1
        assert_eq "refs/heads/other" "$(git -C "$REPO" symbolic-ref HEAD)" "HEAD stays as the hook left it ($what)" || return 1
        assert_eq "$own" "$(git -C "$REPO" rev-parse "$branch")" "the start's branch keeps the commit ($what)" || return 1
        case "$what" in
            for-each-ref) what="list the branches" ;;
            worktree) what="list the worktrees" ;;
        esac
        assert_eq "git committed $own, but a hook moved HEAD or a branch during the call:
cs put nothing back, as it cannot $what; left:
  HEAD is refs/heads/other at $own
  $branch is at $own
  the index is as git left it
  the commit cs made is $own
HEAD is not where the work started, so cs cannot say whether a hook changed files that were not named" "$ERR" "the helper names the state ($what)" || return 1
    done
}

# A pre-commit hook appends to the named file and fails. Nothing is
# committed: the helper exits 1 and names the named file, whose content on
# disk is no longer what the call was asked to commit.
test_a_failed_commit_names_the_named_files_a_hook_edited() {
    _mk_repo
    _hook pre-commit 'echo hook >> art/a.txt; exit 1'
    _snap
    echo a2 > "$REPO/art/a.txt"
    _name art/a.txt
    _before
    _commit_paths -m one --since "$(git -C "$REPO" rev-parse HEAD)" --within art/ --snapshot "$TEST_TMPDIR/snap"
    assert_eq "1" "$RC" "nothing is committed: $ERR" || return 1
    assert_eq "these named files no longer hold on disk what they held at the call:
  art/a.txt
Error: git commit failed; the index is as it was; nothing committed" "$ERR" "the helper names the named file the hook edited" || return 1
    cmp -s "$TEST_TMPDIR/index.before" "$REPO/.git/index" || { echo "  FAIL: the index file changed"; return 1; }
}

run_test test_commits_the_named_paths_and_nothing_else
run_test test_runs_from_a_folder_below_the_toplevel
run_test test_refuses_a_path_outside_the_write_set
run_test test_refuses_any_spelling_of_cs
run_test test_refuses_a_path_the_snapshot_lists
run_test test_refuses_an_ignored_path_before_the_index_is_touched
run_test test_refuses_an_untracked_nested_repository
run_test test_refuses_another_letter_case_of_a_tracked_path
run_test test_refuses_an_unnamed_change_in_the_write_set_unless_left
run_test test_refuses_a_moved_head_and_a_merge_in_progress
run_test test_refuses_a_held_index_lock
run_test test_undoes_a_commit_a_hook_put_unnamed_paths_in
run_test test_undoes_a_commit_a_hook_put_a_cs_path_in
run_test test_an_undo_names_the_files_a_hook_changed_on_disk
run_test test_a_failing_hook_leaves_the_index_byte_for_byte
run_test test_an_index_lock_held_at_the_restore_keeps_the_copy
run_test test_a_formatter_hook_that_stages_its_rewrite_ends_clean
run_test test_a_hook_that_rewrites_only_the_staged_copy_leaves_the_commit_standing
run_test test_a_hook_that_changes_an_unnamed_file_leaves_the_commit_standing
run_test test_a_failed_undo_says_the_commit_stands
run_test test_a_head_moved_during_the_commit_is_not_undone
run_test test_commits_odd_names_and_leaves_a_staged_rename_outside
run_test test_takes_a_name_that_is_a_glob_literally
run_test test_a_whole_checkout_write_set_never_sees_cs

run_test test_a_cs_folder_at_any_depth_is_never_seen

run_test test_its_own_files_never_show_in_the_checkout

run_test test_a_hooks_background_child_does_not_hold_the_lock

run_test test_refuses_a_snapshot_that_is_not_nul_ended_status_records

run_test test_a_failed_commit_that_moved_head_is_put_back

run_test test_a_branch_switched_during_the_call_is_left_as_found

run_test test_two_thousand_unnamed_changed_files_take_under_fifteen_seconds

run_test test_a_hook_that_restages_an_unnamed_path_leaves_the_commit_standing

run_test test_a_deleted_path_a_hook_writes_again_is_not_staged

run_test test_a_named_path_the_commit_does_not_hold_is_named

run_test test_a_branch_from_before_the_call_is_never_moved

run_test test_an_fsmonitor_hooks_background_child_does_not_hold_the_lock

run_test test_runs_one_git_and_ignores_an_inherited_cs_git

run_test test_two_thousand_changed_files_in_the_write_set_take_under_fifteen_seconds

run_test test_a_hook_that_makes_an_unnamed_file_executable_leaves_the_commit_standing

run_test test_a_failed_commit_names_the_files_a_hook_changed

run_test test_a_named_path_added_then_removed_commits_nothing_for_it

run_test test_a_post_commit_checkout_of_a_branch_from_before_leaves_it_where_it_was

run_test test_a_detached_start_leaves_a_branch_a_hook_checks_out_where_it_was

run_test test_a_head_a_hook_leaves_unborn_is_put_back

run_test test_a_start_branch_a_hook_deletes_leaves_head_as_found

run_test test_a_branch_a_peer_moves_during_the_call_is_left_alone

run_test test_a_branch_that_was_there_before_an_undone_call_stays
run_test test_a_branch_a_hook_checks_out_in_a_new_worktree_stays
run_test test_a_hook_that_resets_the_commit_away_names_the_named_files_it_reset
run_test test_a_branch_a_hook_forces_onto_the_start_is_named
run_test test_an_undo_that_ends_in_exit_5_names_the_files_a_hook_changed
run_test test_an_undo_that_cannot_read_the_branches_moves_nothing
run_test test_a_failed_commit_names_the_named_files_a_hook_edited
_parallel_jobs() {
    local key member grant dir
    SESSIONS_ROOT="$CS_SESSIONS_ROOT"
    REPO="$SESSIONS_ROOT/game"
    _mk_repo || return 1
    source "$SCRIPT_DIR/../lib/02-shared.sh" || return 1
    source "$SCRIPT_DIR/../lib/25-deps.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-groups.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-checkouts.sh" || return 1
    error() { echo "Error: $1" >&2; exit 1; }
    cs_session_running() { return 1; }
    studio="$SESSIONS_ROOT/studio"
    mkdir -p "$REPO/.cs" "$REPO/images/.cs" "$studio/.cs/local/group" || return 1
    ln -s "$REPO/images" "$SESSIONS_ROOT/art" || return 1
    printf 'game\nart\n' > "$studio/.cs/local/group/members" || return 1
    key=$(_claim_identity "$REPO") || return 1
    history="$SESSIONS_ROOT/.checkouts/$key/fenced"
    for member in game art; do
        grant=code/
        [ "$member" != art ] || grant=art/
        dir="$studio/.cs/local/jobs/$member"
        mkdir -p "$dir" || return 1
        printf 'member: %s\nmode: write\nself: no\nfenced: yes\nwrite: %s\ncreated: 1\n' "$member" "$grant" > "$dir/job" || return 1
        printf '%s\0' "$grant" > "$TEST_TMPDIR/grant" || return 1
        ( _claim_publish "$key" "$REPO" studio "$member" "$member" --fenced "$TEST_TMPDIR/grant" ) || return 1
        _claim_take "$key/fenced/studio@$member" studio "$member" spawn "$member" \
            "$(_claim_generation "$history/studio@$member")" || return 1
    done
}

_parallel_commit() {
    local member="$1"
    shift
    if [ "$member" = game ]; then _name code/c.txt; else _name art/a.txt; fi
    _commit_paths -m "$member" --job "studio/$member" "$@"
}

test_fenced_chain() (
    _parallel_jobs || return 1
    local h g a
    h=$(git -C "$REPO" rev-parse HEAD) || return 1
    echo game > "$REPO/code/c.txt"
    _parallel_commit game
    assert_eq 0 "$RC" "game commits from H: $ERR" || return 1
    g="$OUT"
    assert_eq "$h" "$(git -C "$REPO" rev-parse "$g^")" "G parent" || return 1
    assert_eq "$g" "$(cat "$history/head")" "G published" || return 1
    echo art > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 0 "$RC" "art commits from G: $ERR" || return 1
    a="$OUT"
    assert_eq "$g" "$(git -C "$REPO" rev-parse "$a^")" "A parent" || return 1
    assert_eq "$a" "$(cat "$history/head")" "A published" || return 1
    assert_eq "$a" "$(sed -n 2p "$history/state")" "next take sees A" || return 1
    assert_eq "$g" "$(cat "$history/studio@game/commits")" "game owns only G" || return 1
    assert_eq "$a" "$(cat "$history/studio@art/commits")" "art owns only A" || return 1
)

run_test test_fenced_chain


test_fenced_peer_proof() (
    _parallel_jobs || return 1
    local g staged
    echo game > "$REPO/code/c.txt"
    _parallel_commit game
    assert_eq 0 "$RC" "first job" || return 1
    g="$OUT"
    echo user > "$REPO/README"
    git -C "$REPO" add README || return 1
    staged=$(git -C "$REPO" rev-parse :README) || return 1
    echo dirty > "$REPO/code/c.txt"
    echo art > "$REPO/art/a.txt"
    _hook pre-commit 'echo peer > code/new; echo game > code/c.txt'
    _parallel_commit art
    assert_eq 0 "$RC" "ignore clean-to-dirty and dirty-to-clean: $ERR" || return 1
    assert_eq art/a.txt "$(git -C "$REPO" diff --name-only "$g" HEAD)" "exact tree delta" || return 1
    assert_eq README "$(git -C "$REPO" diff --cached --name-only)" "only user staging" || return 1
    assert_eq "$staged" "$(git -C "$REPO" rev-parse :README)" "exact user blob" || return 1
    assert_eq peer "$(cat "$REPO/code/new")" "untracked peer edit stays" || return 1
    _hook post-commit 'unset GIT_INDEX_FILE; git add code/new'
    echo again > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 4 "$RC" "peer staging still counts" || return 1
    assert_eq "$OUT" "$(cat "$history/head")" "proved exit 4 advances" || return 1
    assert_eq code/new "$(tr -d '\000' < "$history/studio@art/differs")" "index difference" || return 1
)

run_test test_fenced_peer_proof


test_fenced_user_commit() (
    _parallel_jobs || return 1
    local g u
    echo game > "$REPO/code/c.txt"
    _parallel_commit game
    assert_eq 0 "$RC" "game published" || return 1
    g="$OUT"
    git -C "$REPO" commit --allow-empty -qm user || return 1
    u=$(git -C "$REPO" rev-parse HEAD) || return 1
    echo art > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 1 "$RC" "review intervening commit" || return 1
    assert_eq "Error: HEAD is $u, not the shared parent $g; review $u before using --accept-head; nothing committed" "$ERR" "name user commit" || return 1
    assert_eq "$g" "$(cat "$history/head")" "no implicit acceptance" || return 1
    _parallel_commit art --accept-head
    assert_eq 0 "$RC" "explicit review" || return 1
    assert_eq "$u" "$(git -C "$REPO" rev-parse HEAD^)" "accepted parent" || return 1
)

run_test test_fenced_user_commit


test_fenced_rollback() (
    _parallel_jobs || return 1
    local h
    h=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    echo art > "$REPO/art/a.txt"
    _hook pre-commit 'git add -u'
    _parallel_commit game
    assert_eq 3 "$RC" "undo unexpected paths" || return 1
    assert_eq "$h" "$(git -C "$REPO" rev-parse HEAD)" "git restored" || return 1
    assert_eq "$h" "$(cat "$history/head")" "shared parent unchanged" || return 1
    rm "$REPO/.git/hooks/pre-commit" || return 1
    _parallel_commit art
    assert_eq 0 "$RC" "sibling may proceed" || return 1
    assert_eq "$h" "$(git -C "$REPO" rev-parse HEAD^)" "starts from original parent" || return 1
)

run_test test_fenced_rollback


test_fenced_failed_undo() (
    _parallel_jobs || return 1
    local h sha member
    h=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    echo art > "$REPO/art/a.txt"
    _hook pre-commit 'git add -u'
    _hook reference-transaction '[ "$1" = prepared ] || exit 0
while read -r old new ref; do
    [ "$old" != "$new" ] || continue
    if git merge-base --is-ancestor "$new" "$old" 2>/dev/null; then exit 1; fi
done
exit 0'
    _parallel_commit game
    assert_eq 5 "$RC" "commit could not be undone" || return 1
    sha=$(git -C "$REPO" rev-parse HEAD) || return 1
    assert_eq "$h" "$(cat "$history/head")" "shared parent stays" || return 1
    rm "$REPO/.git/hooks/"{pre-commit,reference-transaction} || return 1
    echo next > "$REPO/art/a.txt"
    for member in game art; do
        _parallel_commit "$member"
        assert_eq 1 "$RC" "blocked $member" || return 1
        assert_eq "Error: fenced publication stopped at studio/game; review HEAD $sha before using --accept-head; nothing committed" "$ERR" "identify publisher" || return 1
    done
    # The failed undo left the peer's old index entry staged against HEAD.
    # Reconcile it explicitly before accepting the standing commit.
    git -C "$REPO" restore --staged -- art/a.txt || return 1
    _parallel_commit art --accept-head
    assert_eq 0 "$RC" "reviewed parent" || return 1
    assert_eq "$sha" "$(git -C "$REPO" rev-parse HEAD^)" "reviewed commit stands" || return 1
    assert_eq "$OUT" "$(cat "$history/head")" "advance after review" || return 1
)

run_test test_fenced_failed_undo


test_fenced_index_lost() (
    _parallel_jobs || return 1
    local h
    h=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    _hook pre-commit 'rm -f .git/index.lock
mkdir .git/index.lock
exit 1'
    _parallel_commit game
    assert_eq 2 "$RC" "restore blocked" || return 1
    rmdir "$REPO/.git/index.lock" || return 1
    rm "$REPO/.git/hooks/pre-commit" || return 1
    echo art > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 1 "$RC" "unchanged HEAD still needs review" || return 1
    assert_eq "Error: fenced publication stopped at studio/game; review HEAD $h before using --accept-head; nothing committed" "$ERR" "lost index" || return 1
)

run_test test_fenced_index_lost


test_fenced_missing_evidence() (
    _parallel_jobs || return 1
    local h
    h=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    echo left > "$REPO/code/left"
    printf 'code/left\0' > "$TEST_TMPDIR/left"
    mkdir "$history/studio@game/differs" || return 1
    _hook post-commit 'echo changed > README'
    _parallel_commit game --leave-file "$TEST_TMPDIR/left"
    assert_eq 4 "$RC" "standing commit with differences" || return 1
    assert_eq "$h" "$(cat "$history/head")" "no publication without differs" || return 1
    assert_eq "$OUT" "$(cat "$history/studio@game/commits")" "keep known SHA" || return 1
    echo art > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 1 "$RC" "incomplete evidence freezes all peers" || return 1
    assert_eq "Error: fenced publication stopped at studio/game; review HEAD $(git -C "$REPO" rev-parse HEAD) before using --accept-head; nothing committed" "$ERR" "exact refusal" || return 1
)

run_test test_fenced_missing_evidence

_parallel_close() {
    CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$studio" CLAUDE_SESSION_META_DIR="$studio/.cs" \
        "$CS_BIN" -group job-close "$1" --as "$2"
}

test_fenced_close() (
    _parallel_jobs || return 1
    local gen branch job="$studio/.cs/local/jobs/game" sha
    gen=$(_claim_generation "$history/studio@game") || return 1
    branch=$(cat "$history/branch") || return 1
    echo game > "$REPO/code/c.txt"
    echo left > "$REPO/code/left"
    printf 'code/left\0' > "$TEST_TMPDIR/left"
    _hook post-commit 'echo changed > README'
    _parallel_commit game --leave-file "$TEST_TMPDIR/left"
    assert_eq 4 "$RC" "standing commit" || return 1
    sha="$OUT"
    printf '1 ? 2\n' > "$history/studio@game/unrestored"
    echo art > "$REPO/art/a.txt"
    _parallel_close game "done" > "$TEST_TMPDIR/closed" || return 1
    assert_eq "generation: $gen" "$(grep '^generation:' "$job/outcome")" "closing generation" || return 1
    assert_eq "commit: $sha" "$(grep '^commit:' "$job/outcome")" "own commit" || return 1
    assert_eq "outcome: done-unverified" "$(head -1 "$job/outcome")" "keep uncertainty" || return 1
    assert_eq "1 ? 2" "$(cat "$job/outcome.unrestored")" "mark" || return 1
    assert_eq code/left "$(tr -d '\000' < "$job/outcome.left")" "explicit leave" || return 1
    assert_eq README "$(tr -d '\000' < "$job/outcome.differs")" "difference" || return 1
    assert_eq README "$(tr -d '\000' < "$job/outcome.dirty")" "omit peer" || return 1
    assert_not_exists "$history/studio@game/claim" "released" || return 1
    assert_file_exists "$history/studio@art/claim" "peer held" || return 1
    assert_eq "$branch" "$(cat "$history/branch")" "branch kept" || return 1
    assert_eq "$sha" "$(cat "$history/head")" "head kept" || return 1
)

run_test test_fenced_close


test_fenced_freeze_after_close() (
    _parallel_jobs || return 1
    local h
    h=$(cat "$history/head") || return 1
    printf 'blocked studio/game\n' >> "$history/state" || return 1
    _parallel_close game abandoned || return 1
    _parallel_close art abandoned || return 1
    assert_eq "blocked studio/game" "$(sed -n 4p "$history/state")" "survives final release" || return 1
    assert_eq "$h" "$(cat "$history/head")" "retain last proved parent" || return 1
)

run_test test_fenced_freeze_after_close


test_fenced_staging() (
    _parallel_jobs || return 1
    local h staged
    h=$(cat "$history/head") || return 1
    echo user > "$REPO/code/c.txt"
    git -C "$REPO" add code/c.txt || return 1
    staged=$(git -C "$REPO" rev-parse :code/c.txt) || return 1
    echo game > "$REPO/code/c.txt"
    _parallel_commit game
    assert_eq 1 "$RC" "unexpected staging" || return 1
    assert_eq "Error: code/c.txt has staged changes; review the index before committing; nothing committed" "$ERR" "exact refusal" || return 1
    assert_eq "$h" "$(git -C "$REPO" rev-parse HEAD)" "no commit" || return 1
    assert_eq "$staged" "$(git -C "$REPO" rev-parse :code/c.txt)" "keep user staging" || return 1
)

run_test test_fenced_staging


test_fenced_index_race() (
    _parallel_jobs || return 1
    local h
    h=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    echo art > "$REPO/art/a.txt"
    _hook pre-commit 'git add -u'
    _hook post-commit 'unset GIT_INDEX_FILE; echo user > README; git add README'
    _parallel_commit game
    assert_eq 5 "$RC" "ambiguous undo stays for review" || return 1
    assert_eq user "$(git -C "$REPO" show :README)" "preserve intervening staging" || return 1
    assert_eq "$h" "$(cat "$history/head")" "no shared advance" || return 1
)

run_test test_fenced_index_race


test_exclusive_history() (
    _parallel_jobs || return 1
    local key dir
    _parallel_close game abandoned > /dev/null || return 1
    _parallel_close art abandoned > /dev/null || return 1
    dir="$studio/.cs/local/jobs/solo"
    mkdir "$dir" || return 1
    printf 'member: game\nmode: write\nself: no\nwrite: code/\ncreated: 1\n' > "$dir/job" || return 1
    key=$(_claim_identity "$REPO") || return 1
    ( _claim_publish "$key" "$REPO" studio solo game ) || return 1
    _claim_take "$key" studio solo spawn game || return 1
    _claim_snapshot "$key" "$REPO" || return 1
    echo solo > "$REPO/code/c.txt"
    _name code/c.txt
    _commit_paths -m solo --job studio/solo
    assert_eq 0 "$RC" "exclusive success: $ERR" || return 1
    assert_eq "$OUT" "$(cat "${history%/*}/head")" "exclusive head" || return 1
    assert_not_exists "$history" "no shared state" || return 1
    _parallel_close solo "done" > /dev/null || return 1
    assert_eq "outcome: done
commit: $OUT" "$(cat "$dir/outcome")" "original outcome format" || return 1
)

run_test test_exclusive_history


test_fenced_incomplete_state() (
    _parallel_jobs || return 1
    local h
    h=$(cat "$history/head") || return 1
    printf '%s\n%s\n' "$(cat "$history/branch")" "$h" > "$history/state" || return 1
    echo game > "$REPO/code/c.txt"
    _parallel_commit game
    assert_eq 1 "$RC" "missing publication generation" || return 1
    assert_eq "Error: incomplete fenced history in $history; review HEAD before using --accept-head; nothing committed" "$ERR" "exact refusal" || return 1
    assert_eq "$h" "$(git -C "$REPO" rev-parse HEAD)" "no effect on incomplete history" || return 1
    _parallel_commit game --accept-head
    assert_eq 0 "$RC" "reviewed parent starts complete history" || return 1
    assert_eq "$(_claim_generation "$history/studio@game")" "$(sed -n 3p "$history/state")" "new witness" || return 1
)

run_test test_fenced_incomplete_state


test_fenced_differences() (
    _parallel_jobs || return 1
    local path
    for path in README notes; do
        echo "$path" > "$REPO/code/c.txt"
        _hook post-commit "echo changed > $path"
        _parallel_commit game
        assert_eq 4 "$RC" "report $path" || return 1
        assert_eq "$OUT" "$(cat "$history/head")" "advance with evidence" || return 1
    done
    printf 'README\0notes\0' > "$TEST_TMPDIR/expected"
    local rc=0
    cmp -s "$TEST_TMPDIR/expected" "$history/studio@game/differs" || rc=$?
    assert_eq 0 "$rc" "retain differences from both standing commits" || return 1
)

run_test test_fenced_differences

test_fenced_formatter_retry() (
    _parallel_jobs || return 1
    echo user > "$REPO/README"
    git -C "$REPO" add README || return 1
    echo game > "$REPO/code/c.txt"
    _hook pre-commit 'h=$(echo formatted | git hash-object -w --stdin)
git update-index --cacheinfo 100644,$h,code/c.txt'
    _parallel_commit game
    assert_eq 4 "$RC" "formatter changed the staged blob" || return 1
    assert_eq formatted "$(git -C "$REPO" show HEAD:code/c.txt)" "formatter committed" || return 1
    assert_eq formatted "$(git -C "$REPO" show :code/c.txt)" "no stale index entry" || return 1
    assert_eq game "$(cat "$REPO/code/c.txt")" "disk unchanged" || return 1
    rm "$REPO/.git/hooks/pre-commit" || return 1
    _parallel_commit game
    assert_eq 0 "$RC" "retry without index access: $ERR" || return 1
    assert_eq game "$(git -C "$REPO" show HEAD:code/c.txt)" "retry committed" || return 1
    assert_eq user "$(git -C "$REPO" show :README)" "unrelated staging preserved" || return 1
)

run_test test_fenced_formatter_retry

test_fenced_unwritable_stdout() (
    _parallel_jobs || return 1
    local h rc=0
    h=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    _name code/c.txt
    "$CS_BIN" -commit-paths -m game --job studio/game < "$TEST_TMPDIR/named" 1</dev/null 2>"$TEST_TMPDIR/err" || rc=$?
    assert_eq 1 "$rc" "failed to print the standing commit" || return 1
    assert_eq "$h" "$(git -C "$REPO" rev-parse HEAD^)" "commit stands" || return 1
    assert_eq "blocked studio/game" "$(sed -n 4p "$history/state")" "unproved exit stays blocked" || return 1
    assert_eq '?' "$(awk '{print $2}' "$history/studio@game/unrestored")" "retain begin mark" || return 1
    assert_not_exists "$history/studio@game/commits" "no published commit" || return 1
)

run_test test_fenced_unwritable_stdout

_receipt_store() {
    local base="${history%/*}"
    printf '%s/.checkouts/.operations/%s\n' "$SESSIONS_ROOT" "${base##*/}"
}

test_fenced_block_write_failure() (
    _parallel_jobs || return 1
    local dir="$history/studio@game"
    echo game > "$REPO/code/c.txt"
    printf '1 ? 2\n' > "$dir/unrestored" || return 1
    chmod 555 "$history" || return 1
    if [ -w "$history" ]; then
        chmod 755 "$history" || return 1
        echo "  SKIP: can write a read-only folder"
        return 77
    fi
    _parallel_commit game
    chmod 755 "$history" || return 1
    assert_eq 1 "$RC" "cannot publish block" || return 1
    assert_eq "Error: cannot mark fenced publication for studio/game; nothing committed" "$(printf '%s\n' "$ERR" | tail -1)" "state write failed" || return 1
    assert_eq '1 ? 2' "$(cat "$dir/unrestored")" "only the prior mark survives" || return 1
    assert_not_exists "$(_receipt_store)/active" "failed block has no effect" || return 1
    assert_eq "$(cat "$history/head")" "$(git -C "$REPO" rev-parse HEAD)" "no effect" || return 1
)

run_test test_fenced_block_write_failure

test_fenced_killed_review() (
    _parallel_jobs || return 1
    local reviewed
    git -C "$REPO" checkout -qb reviewed || return 1
    git -C "$REPO" commit --allow-empty -qm reviewed || return 1
    reviewed=$(git -C "$REPO" rev-parse HEAD) || return 1
    echo game > "$REPO/code/c.txt"
    export REAL_GIT
    REAL_GIT=$(type -P git) || return 1
    mkdir "$TEST_TMPDIR/tools" || return 1
    cat > "$TEST_TMPDIR/tools/git" <<'SH'
#!/bin/sh
if [ "$1" = --literal-pathspecs ] && [ "$2" = commit ]; then
    export HELPER_PID="$PPID"
fi
exec "$REAL_GIT" "$@"
SH
    chmod +x "$TEST_TMPDIR/tools/git" || return 1
    export PATH="$TEST_TMPDIR/tools:$PATH"
    _hook post-commit 'kill -KILL "${HELPER_PID:?}"'
    _parallel_commit game --accept-head
    assert_eq 137 "$RC" "helper killed" || return 1
    assert_eq "$reviewed" "$(git -C "$REPO" rev-parse HEAD^)" "ref moved" || return 1
    assert_eq "blocked studio/game" "$(sed -n 4p "$history/state")" "survives kill" || return 1
    assert_eq refs/heads/reviewed "$(head -1 "$history/state")" "reviewed branch" || return 1
    assert_eq "$reviewed" "$(sed -n 2p "$history/state")" "matching parent" || return 1
    assert_file_exists "$history/studio@game/unrestored" "keep interrupted mark" || return 1
    local store id moved
    store=$(_receipt_store) || return 1
    id=$(cat "$store/active") || return 1
    moved=$(git -C "$REPO" rev-parse HEAD) || return 1
    assert_not_exists "$store/$id/completion" "post-commit kill precedes completion" || return 1
    rm "$REPO/.git/hooks/post-commit" "$TEST_TMPDIR/tools/git" || return 1
    echo art > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 1 "$RC" "peer refused after ref move" || return 1
    assert_eq "Error: fenced operation $id is uncertain in checkout $REPO; review HEAD there before using cs -commit-paths --job studio/game --accept-head" "$ERR" "ref moved without completion" || return 1
    assert_eq "$moved" "$(git -C "$REPO" rev-parse HEAD)" "no second effect" || return 1
    assert_eq "$id" "$(cat "$store/active")" "same unresolved operation" || return 1
)

run_test test_fenced_killed_review

test_fenced_stale_peer() (
    _parallel_jobs || return 1
    local out rc=0 stale="$history/studio@art" token="$SESSIONS_ROOT/.checkouts/.takers/art" warning
    mv "$studio/.cs/local/jobs/art" "$TEST_TMPDIR/retired" || return 1
    echo game > "$REPO/code/c.txt"
    warning="Stale reservation for studio/art (its job folder is gone). After confirming all writers stopped, remove it with: rm -r $(printf '%q' "$stale") && rm -- $(printf '%q' "$token")"
    _parallel_commit game
    assert_eq 1 "$RC" "stale peer stops commit" || return 1
    assert_eq "$warning"$'\n'"Error: cannot verify peer reservations; nothing committed" "$ERR" "commit recovery" || return 1
    out=$(_parallel_close game abandoned 2>&1) || rc=$?
    assert_eq 1 "$rc" "stale peer stops close" || return 1
    assert_eq "$warning"$'\n'"Error: cannot verify peer reservations for studio/game" "$out" "close recovery" || return 1
    assert_file_exists "$stale/claim" "peer untouched" || return 1
    assert_file_exists "$token" "token untouched" || return 1
)

run_test test_fenced_stale_peer

test_fenced_descriptor_mismatch() (
    _parallel_jobs || return 1
    local dir="$history/studio@game" grants="$TEST_TMPDIR/grants" gen out rc=0
    gen=$(_claim_generation "$dir") || return 1
    printf 'code/\0' > "$grants"
    perl -e 'print "code/extra\0" x 4096' >> "$grants" || return 1
    # Make the writer report EPIPE when a reader stops at the mismatch.
    trap '' PIPE
    out=$(_claim_matches_take "$dir" "$gen" studio game game "$REPO" "$grants" 2>&1) || rc=$?
    assert_eq 1 "$rc" "reservation mismatch" || return 1
    assert_eq "" "$out" "no broken pipe diagnostic" || return 1
)

run_test test_fenced_descriptor_mismatch

test_fenced_review_keeps_block() (
    _parallel_jobs || return 1
    local previous
    echo 'blocked studio/art' >> "$history/state" || return 1
    previous=$(cat "$history/state") || return 1
    echo game > "$REPO/code/c.txt"
    _hook pre-commit 'exit 1'
    _parallel_commit game --accept-head
    assert_eq 1 "$RC" "hook refused" || return 1
    assert_eq "$previous" "$(cat "$history/state")" "no-op keeps previous block" || return 1
    echo art > "$REPO/art/a.txt"
    _hook pre-commit 'git add -u'
    _parallel_commit game --accept-head
    assert_eq 3 "$RC" "proved rollback" || return 1
    assert_eq "$previous" "$(cat "$history/state")" "rollback keeps previous block" || return 1
    assert_not_exists "$history/studio@game/unrestored" "proved calls dropped their marks" || return 1
)

run_test test_fenced_review_keeps_block

test_fenced_first_take_keeps_block() (
    _parallel_jobs || return 1
    local previous base key gen
    echo 'blocked studio/game' >> "$history/state" || return 1
    previous=$(cat "$history/state") || return 1
    _parallel_close game abandoned >/dev/null || return 1
    _parallel_close art abandoned >/dev/null || return 1
    base="${history%/*}"
    key="${base##*/}"
    mkdir "$studio/.cs/local/jobs/paint" || return 1
    printf 'docs/\0' > "$TEST_TMPDIR/grant"
    _claim_publish "$key" "$REPO" studio paint game --fenced "$TEST_TMPDIR/grant" || return 1
    gen=$(_claim_generation "$history/studio@paint") || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    assert_file_exists "$history/studio@paint/taken" "fresh first take" || return 1
    assert_eq "$previous" "$(cat "$history/state")" "no reset after last close" || return 1
)

run_test test_fenced_first_take_keeps_block

test_fenced_receipt() (
    _parallel_jobs || return 1
    local op_id store op sha parent
    store=$(_receipt_store)
    parent=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    _parallel_commit game
    assert_eq 0 "$RC" "commit: $ERR" || return 1
    sha="$OUT"
    assert_eq 1 "$(find "$store" -name completion 2>/dev/null | wc -l | tr -d ' ')" "one receipt" || return 1
    op=$(dirname "$(find "$store" -name completion)") || return 1
    op_id="${op##*/}"
    assert_eq 32 "${#op_id}" "operation ID length" || return 1
    assert_eq "$parent" "$(sed -n 2p "$op/intent")" "expected parent" || return 1
    assert_eq "$(cat "$history/branch")" "$(head -1 "$op/intent")" "expected branch" || return 1
    assert_file_exists "$op/index" "index proof" || return 1
    assert_file_exists "$op/expected" "tree proof" || return 1
    assert_eq "0 $sha $sha" "$(head -1 "$op/completion")" "exit, commit and resulting HEAD" || return 1
    assert_not_exists "$store/active" "publication finished" || return 1
)

run_test test_fenced_receipt

# Interrupt the helper itself after the real exclusive link, before replay.
_interrupt_completion() {
    export REAL_LN
    REAL_LN=$(type -P ln) || return 1
    mkdir "$TEST_TMPDIR/tools" || return 1
    cat > "$TEST_TMPDIR/tools/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in
    "$CS_SESSIONS_ROOT"/.checkouts/.operations/*/*/completion) kill -KILL "$PPID" ;;
esac
SH
    chmod +x "$TEST_TMPDIR/tools/ln" || return 1
    export PATH="$TEST_TMPDIR/tools:$PATH"
}

test_fenced_replay() (
    _parallel_jobs || return 1
    local store id sha dir="$history/studio@game" f pass branch gen before="" facts
    branch=$(git -C "$REPO" symbolic-ref HEAD) || return 1
    gen=$(_claim_generation "$dir") || return 1
    store=$(_receipt_store)
    echo game > "$REPO/code/c.txt"
    echo left > "$REPO/code/left"
    printf 'code/left\0' > "$TEST_TMPDIR/left"
    _hook post-commit 'echo changed > README'
    _interrupt_completion || return 1
    _parallel_commit game --leave-file "$TEST_TMPDIR/left"
    assert_eq 137 "$RC" "helper killed" || return 1
    id=$(cat "$store/active") || return 1
    sha=$(git -C "$REPO" rev-parse HEAD) || return 1
    assert_eq "4 $sha $sha" "$(head -1 "$store/$id/completion")" "sealed before replay" || return 1
    assert_not_exists "$dir/commits" "no facts yet" || return 1
    : > "$TEST_TMPDIR/named"
    for pass in first repeated; do
        _commit_paths -m game --job studio/game
        assert_eq 1 "$RC" "$pass empty submission" || return 1
        assert_eq "Error: no paths on stdin; nothing committed" "$ERR" "$pass replay diagnostic" || return 1
        assert_not_exists "$store/active" "$pass recovery" || return 1
        assert_eq "$sha" "$(cat "$dir/commits")" "single commit" || return 1
        assert_eq "$sha" "$(cat "$history/head")" "head repaired" || return 1
        assert_not_exists "$dir/unrestored" "mark removed" || return 1
        assert_eq README "$(tr -d '\000' < "$dir/differs")" "difference" || return 1
        for f in left differs commits; do
            cmp -s "$store/$id/$f" "$dir/$f" || { echo "  FAIL: $pass replay changed $f"; return 1; }
        done
        assert_eq "$branch"$'\n'"$sha"$'\n'"$gen" "$(cat "$history/state")" "$pass branch, HEAD and generation" || return 1
        cmp -s "$store/$id/state" "$history/state" || { echo "  FAIL: $pass state differs from receipt"; return 1; }
        cmp -s "$TEST_TMPDIR/left" "$dir/left" || { echo "  FAIL: $pass left paths differ from input"; return 1; }
        facts=$(perl -e 'for (@ARGV) { my @s = stat or die "$_: $!"; print "@s[1,7,9]\n" }' \
            "$dir/left" "$dir/differs" "$dir/commits" "$history/branch" "$history/head" "$history/state") || return 1
        if [ "$pass" = first ]; then
            before="$facts"
        else
            assert_eq "$before" "$facts" "repeated replay preserved inodes, sizes and mtimes" || return 1
        fi
    done
)

run_test test_fenced_replay

# Interrupt the actual commit invocation before Git can move the ref.
_interrupt_before_commit() {
    export REAL_GIT
    REAL_GIT=$(type -P git) || return 1
    mkdir "$TEST_TMPDIR/tools" || return 1
    cat > "$TEST_TMPDIR/tools/git" <<'SH'
#!/bin/sh
if [ "$1" = --literal-pathspecs ] && [ "$2" = commit ]; then
    kill -KILL "$PPID"
    exit 1
fi
exec "$REAL_GIT" "$@"
SH
    chmod +x "$TEST_TMPDIR/tools/git" || return 1
    export PATH="$TEST_TMPDIR/tools:$PATH"
}

test_fenced_uncertain() (
    _parallel_jobs || return 1
    local store id parent
    store=$(_receipt_store)
    parent=$(cat "$history/head") || return 1
    echo game > "$REPO/code/c.txt"
    _interrupt_before_commit || return 1
    _parallel_commit game
    assert_eq 137 "$RC" "killed before ref move" || return 1
    rm "$TEST_TMPDIR/tools/git" || return 1
    id=$(cat "$store/active") || return 1
    assert_eq "$parent" "$(git -C "$REPO" rev-parse HEAD)" "no move" || return 1
    assert_not_exists "$store/$id/completion" "uncertain" || return 1
    echo art > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 1 "$RC" "peer refused" || return 1
    assert_eq "Error: fenced operation $id is uncertain in checkout $REPO; review HEAD there before using cs -commit-paths --job studio/game --accept-head" "$ERR" "identify operation" || return 1
    _parallel_commit art --accept-head
    assert_eq 0 "$RC" "reviewed parent: $ERR" || return 1
    assert_not_exists "$store/active" "review reconciled" || return 1
    assert_file_exists "$store/$id/intent" "uncertain intent retained" || return 1
    assert_eq "$parent" "$(git -C "$REPO" rev-parse HEAD^)" "one effect" || return 1

    local base="${history%/*}" ref gen
    _parallel_close game abandoned >/dev/null || return 1
    assert_eq "outcome: abandoned" "$(head -1 "$studio/.cs/local/jobs/game/outcome")" "close after review" || return 1
    mkdir "$studio/.cs/local/jobs/paint" || return 1
    printf 'docs/\0' > "$TEST_TMPDIR/grant"
    ref="${base##*/}/fenced/studio@paint"
    _claim_publish "${base##*/}" "$REPO" studio paint game --fenced "$TEST_TMPDIR/grant" || return 1
    gen=$(_claim_generation "$history/studio@paint") || return 1
    _claim_take "$ref" studio paint spawn game "$gen" || return 1
    assert_eq "$gen" "$(_claim_taken_field "$history/studio@paint" generation)" "take after review" || return 1
)

run_test test_fenced_uncertain

test_fenced_uncertain_take() (
    _parallel_jobs || return 1
    local id out rc=0 base ref gen
    _parallel_close art abandoned >/dev/null || return 1
    mkdir "$studio/.cs/local/jobs/paint" || return 1
    printf 'art/\0' > "$TEST_TMPDIR/grant"
    base="${history%/*}"
    ref="${base##*/}/fenced/studio@paint"
    _claim_publish "${base##*/}" "$REPO" studio paint art --fenced "$TEST_TMPDIR/grant" || return 1
    gen=$(_claim_generation "$history/studio@paint") || return 1
    echo game > "$REPO/code/c.txt"
    _interrupt_before_commit || return 1
    _parallel_commit game
    assert_eq 137 "$RC" "helper interrupted" || return 1
    id=$(cat "$(_receipt_store)/active") || return 1
    out=$(_claim_take "$ref" studio paint spawn art "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "no new take" || return 1
    assert_eq "Error: fenced operation $id is uncertain in checkout $REPO; review HEAD there before using cs -commit-paths --job studio/game --accept-head" "$out" "take names operation" || return 1
    assert_not_exists "$history/studio@paint/taken" "untaken" || return 1
    assert_not_exists "$SESSIONS_ROOT/.checkouts/.takers/art" "no token" || return 1
)

run_test test_fenced_uncertain_take

test_fenced_uncertain_close() (
    _parallel_jobs || return 1
    local id out rc=0
    echo game > "$REPO/code/c.txt"
    _interrupt_before_commit || return 1
    _parallel_commit game
    assert_eq 137 "$RC" "helper interrupted" || return 1
    id=$(cat "$(_receipt_store)/active") || return 1
    out=$(_parallel_close art abandoned 2>&1) || rc=$?
    assert_eq 1 "$rc" "peer close refused" || return 1
    assert_eq "Error: fenced operation $id is uncertain in checkout $REPO; review HEAD there before using cs -commit-paths --job studio/game --accept-head" "$out" "close names operation" || return 1
    local base="${history%/*}"
    rc=0
    out=$(_claim_resume_operation "${base##*/}" "" yes 2>&1) || rc=$?
    assert_eq 1 "$rc" "missing lock refuses recovery" || return 1
    assert_eq "Error: cannot lock checkout $REPO for fenced operation $id; review HEAD there before using cs -commit-paths --job studio/game --accept-head" "$out" "lock names checkout and owning job" || return 1
    assert_not_exists "$studio/.cs/local/jobs/art/outcome" "no outcome" || return 1
    assert_file_exists "$history/studio@art/claim" "peer reserved" || return 1
)

run_test test_fenced_uncertain_close

# Interrupt after state publication, just before active is unlinked.
_interrupt_active_clear() {
    export REAL_RM
    REAL_RM=$(type -P rm) || return 1
    mkdir "$TEST_TMPDIR/tools" || return 1
    cat > "$TEST_TMPDIR/tools/rm" <<'SH'
#!/bin/sh
case "$3" in
    "$CS_SESSIONS_ROOT"/.checkouts/.operations/*/active)
        kill -KILL "$PPID"
        exit 1 ;;
esac
exec "$REAL_RM" "$@"
SH
    chmod +x "$TEST_TMPDIR/tools/rm" || return 1
    export PATH="$TEST_TMPDIR/tools:$PATH"
}

test_fenced_retained_completion() (
    _parallel_jobs || return 1
    local store id sha gen
    store=$(_receipt_store)
    gen=$(_claim_generation "$history/studio@game") || return 1
    echo game > "$REPO/code/c.txt"
    _interrupt_active_clear || return 1
    _parallel_commit game
    assert_eq 137 "$RC" "killed after facts" || return 1
    "$REAL_RM" "$TEST_TMPDIR/tools/rm" || return 1
    id=$(cat "$store/active") || return 1
    sha=$(git -C "$REPO" rev-parse HEAD) || return 1
    assert_eq "$sha" "$(cat "$history/studio@game/commits")" "facts landed" || return 1
    cp "$store/$id/completion" "$TEST_TMPDIR/saved" || return 1
    _parallel_close game abandoned >/dev/null || return 1
    assert_not_exists "$store/active" "close finished replay" || return 1
    assert_eq "commit: $sha" "$(grep '^commit:' "$studio/.cs/local/jobs/game/outcome")" "no duplicate" || return 1
    _parallel_close art abandoned >/dev/null || return 1
    assert_not_exists "$history" "last release swept history" || return 1
    cmp -s "$store/$id/completion" "$TEST_TMPDIR/saved" || { echo "  FAIL: release changed the sealed completion"; return 1; }
    assert_eq "studio/game $gen" "$(sed -n 3p "$store/$id/completion")" "receipt identifies released generation" || return 1
    assert_eq "0 $sha $sha" "$(head -1 "$store/$id/completion")" "retained result" || return 1
)

run_test test_fenced_retained_completion

test_fenced_setup_refusal() (
    _parallel_jobs || return 1
    local store dir="$history/studio@game" previous
    store=$(_receipt_store) || return 1
    previous=$(cat "$history/state") || return 1
    echo game > "$REPO/code/c.txt"
    mkdir "$dir/unrestored" || return 1
    _parallel_commit game
    rmdir "$dir/unrestored" || return 1
    assert_eq 1 "$RC" "begin refused" || return 1
    assert_eq "Error: cs cannot write $dir/unrestored, where a --job call marks that it has begun; nothing committed" "$ERR" "begin refusal" || return 1
    assert_not_exists "$store/active" "failed begin has no effect" || return 1
    assert_eq "$previous" "$(cat "$history/state")" "history unchanged" || return 1
    _parallel_commit game
    assert_eq 0 "$RC" "retry without review: $ERR" || return 1
)

run_test test_fenced_setup_refusal

test_fenced_broken_pipe() (
    _parallel_jobs || return 1
    local rc=0 parent
    parent=$(git -C "$REPO" rev-parse HEAD) || return 1
    echo game > "$REPO/code/c.txt"
    _name code/c.txt
    # perl puts PIPE back to its default before it runs cs, so a test started
    # with PIPE ignored still sees cs die of the closed reader.
    perl -e '$SIG{PIPE} = "DEFAULT"; exec @ARGV or exit 127' -- "$CS_BIN" -commit-paths -m game --job studio/game \
        < "$TEST_TMPDIR/named" 2>"$TEST_TMPDIR/err" | : || rc=$?
    assert_eq 141 "$rc" "closed SHA reader" || return 1
    assert_eq "$parent" "$(git -C "$REPO" rev-parse HEAD^)" "commit stands" || return 1
    assert_eq "fenced publication stopped at studio/game; review the checkout before using --accept-head" "$(tail -1 "$TEST_TMPDIR/err")" "signal warning" || return 1
    assert_file_exists "$(_receipt_store)/active" "interrupted publication stays active" || return 1
)

run_test test_fenced_broken_pipe

test_commit_operation_reset() (
    source "$SCRIPT_DIR/../lib/54-commit-paths.sh" || return 1
    local out rc=0
    _commit_paths_operation=previous
    _commit_paths_usage() { printf 'operation=[%s]\n' "$_commit_paths_operation"; exit 1; }
    out=$(_commit_paths_main --invalid) || rc=$?
    assert_eq 1 "$rc" "usage refused" || return 1
    assert_eq 'operation=[]' "$out" "no inherited operation at entry" || return 1
)

run_test test_commit_operation_reset

_close_missing_operation() (
    local absent_part="$1" outcome="$2" store id out rc=0 base ref gen
    _parallel_jobs || return 1
    store=$(_receipt_store) || return 1
    echo game > "$REPO/code/c.txt"
    if [ "$outcome" = abandoned ]; then
        _interrupt_completion || return 1
    else
        _interrupt_before_commit || return 1
    fi
    _parallel_commit game
    assert_eq 137 "$RC" "helper interrupted" || return 1
    rm -f "$TEST_TMPDIR/tools/git" "$TEST_TMPDIR/tools/ln" || return 1
    id=$(cat "$store/active") || return 1
    if [ "$absent_part" = checkout ]; then
        mv "$REPO" "$TEST_TMPDIR/moved" || return 1
    elif [ "$absent_part" = metadata ]; then
        mv "$REPO/.git" "$TEST_TMPDIR/gitdir" || return 1
    else
        mv "$history/studio@game" "$TEST_TMPDIR/removed" || return 1
    fi
    out=$(_parallel_close game "$outcome" 2>&1 >/dev/null) || rc=$?
    assert_eq 0 "$rc" "close with missing $absent_part" || return 1
    assert_eq "Fenced operation $id remains unresolved. Before the next take on game, review HEAD in $REPO and run cs -commit-paths --job studio/game --accept-head." "$out" "recovery before next take" || return 1
    assert_eq "outcome: $outcome" "$(head -1 "$studio/.cs/local/jobs/game/outcome")" "closed" || return 1
    assert_eq "$id" "$(cat "$store/active")" "receipt retained" || return 1
    assert_not_exists "$SESSIONS_ROOT/.checkouts/.takers/game" "token released" || return 1
    if [ "$absent_part" = checkout ]; then mv "$TEST_TMPDIR/moved" "$REPO" || return 1; fi
    if [ "$absent_part" = metadata ]; then mv "$TEST_TMPDIR/gitdir" "$REPO/.git" || return 1; fi
    base="${history%/*}"
    ref="${base##*/}/fenced/studio@paint"
    mkdir "$studio/.cs/local/jobs/paint" || return 1
    printf 'docs/\0' > "$TEST_TMPDIR/grant"
    _claim_publish "${base##*/}" "$REPO" studio paint game --fenced "$TEST_TMPDIR/grant" || return 1
    gen=$(_claim_generation "$history/studio@paint") || return 1
    out=$(_claim_take "$ref" studio paint spawn game "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "next take refused" || return 1
    assert_eq "Error: fenced operation $id is uncertain in checkout $REPO; review HEAD there before using cs -commit-paths --job studio/game --accept-head" "$out" "review required" || return 1
    : > "$TEST_TMPDIR/named"
    _commit_paths --job studio/game --accept-head
    assert_eq 0 "$RC" "review after close: $ERR" || return 1
    assert_eq "$(git -C "$REPO" rev-parse HEAD)" "$(head -1 "$store/$id/review")" "closed receipt" || return 1
    assert_not_exists "$store/active" "unblocked after review" || return 1
    _claim_take "$ref" studio paint spawn game "$gen" || return 1
)

test_missing_git_metadata() { _close_missing_operation metadata abandoned; }
test_missing_checkout_sealed() { _close_missing_operation checkout abandoned; }
test_missing_checkout_uncertain() { _close_missing_operation checkout failed; }
test_missing_claim_sealed() { _close_missing_operation claim abandoned; }

run_test test_missing_git_metadata
run_test test_missing_checkout_sealed
run_test test_missing_checkout_uncertain
run_test test_missing_claim_sealed

# art is a session only a link leads to. Its claude can review the operation
# its closed job left, and another session's cannot.
test_linked_member_reviews_its_closed_job() (
    _parallel_jobs || return 1
    local store
    store=$(_receipt_store) || return 1
    echo art > "$REPO/art/a.txt"
    _interrupt_before_commit || return 1
    _parallel_commit art
    assert_eq 137 "$RC" "helper interrupted" || return 1
    rm -f "$TEST_TMPDIR/tools/git" "$TEST_TMPDIR/tools/ln" || return 1
    mv "$history/studio@art" "$TEST_TMPDIR/removed" || return 1
    _parallel_close art failed > /dev/null 2>&1 || return 1
    : > "$TEST_TMPDIR/named"
    CLAUDE_SESSION_NAME=game _commit_paths --job studio/art --accept-head
    assert_eq "1 Error: job studio/art was taken by session art, not game; nothing committed" "$RC $ERR" "another session" || return 1
    CLAUDE_SESSION_NAME=art _commit_paths --job studio/art --accept-head
    assert_eq 0 "$RC" "its own session: $ERR" || return 1
    assert_not_exists "$store/active" "reviewed" || return 1
)

run_test test_linked_member_reviews_its_closed_job

_review_without_commit() (
    _parallel_jobs || return 1
    local store id sha base ref gen
    store=$(_receipt_store) || return 1
    echo game > "$REPO/code/c.txt"
    export REAL_GIT
    REAL_GIT=$(type -P git) || return 1
    mkdir "$TEST_TMPDIR/tools" || return 1
    cat > "$TEST_TMPDIR/tools/git" <<'SH'
#!/bin/sh
if [ "$1" = --literal-pathspecs ] && [ "$2" = commit ]; then
    export HELPER_PID="$PPID"
fi
exec "$REAL_GIT" "$@"
SH
    chmod +x "$TEST_TMPDIR/tools/git" || return 1
    export PATH="$TEST_TMPDIR/tools:$PATH"
    _hook post-commit 'kill -KILL "${HELPER_PID:?}"'
    _parallel_commit game
    assert_eq 137 "$RC" "killed after ref move" || return 1
    rm "$REPO/.git/hooks/post-commit" "$TEST_TMPDIR/tools/git" || return 1
    id=$(cat "$store/active") || return 1
    sha=$(git -C "$REPO" rev-parse HEAD) || return 1
    assert_eq "" "$(git -C "$REPO" status --porcelain --untracked-files=no)" "clean after commit" || return 1
    if [ "$1" = empty ]; then : > "$TEST_TMPDIR/named"; fi
    _commit_paths --job studio/game --accept-head
    assert_eq 0 "$RC" "review $1 without another commit: $ERR" || return 1
    assert_eq "Reviewed HEAD $sha for fenced operation $id. Nothing new was committed." "$OUT" "review receipt" || return 1
    assert_eq "$sha" "$(head -1 "$store/$id/review")" "landed HEAD" || return 1
    assert_eq "$sha" "$(git -C "$REPO" rev-parse HEAD)" "no new commit" || return 1
    assert_not_exists "$store/active" "review lifted" || return 1
    : > "$TEST_TMPDIR/named"
    _commit_paths --job studio/game --accept-head
    assert_eq 1 "$RC" "no second review" || return 1
    assert_eq "Error: no paths on stdin; nothing committed" "$ERR" "ordinary refusal" || return 1
    base="${history%/*}"
    ref="${base##*/}/fenced/studio@paint"
    mkdir "$studio/.cs/local/jobs/paint" "$REPO/docs" || return 1
    mkdir "$REPO/docs/.cs" || return 1
    ln -s "$REPO/docs" "$SESSIONS_ROOT/docs" || return 1
    printf 'docs/\0' > "$TEST_TMPDIR/grant"
    _claim_publish "${base##*/}" "$REPO" studio paint docs --fenced "$TEST_TMPDIR/grant" || return 1
    gen=$(_claim_generation "$history/studio@paint") || return 1
    _claim_take "$ref" studio paint spawn docs "$gen" || return 1
    assert_eq "$gen" "$(_claim_taken_field "$history/studio@paint" generation)" "take after review" || return 1
    _parallel_close game "done" >/dev/null || return 1
    assert_eq "outcome: done" "$(head -1 "$studio/.cs/local/jobs/game/outcome")" "reviewed job done" || return 1
    echo art > "$REPO/art/a.txt"
    _parallel_commit art
    assert_eq 0 "$RC" "peer commit: $ERR" || return 1
    assert_eq "$sha" "$(git -C "$REPO" rev-parse HEAD^)" "peer parent" || return 1
)

test_review_empty() { _review_without_commit empty; }
test_review_clean() { _review_without_commit clean; }

run_test test_review_empty
run_test test_review_clean


_expect_runner_refusal() {
    local expected="$1" out rc=0
    shift
    out=$("$@" 2>&1) || rc=$?
    assert_eq 1 "$rc" "$1 refusal exit" || return 1
    assert_eq "$expected" "${out##*$'\n'}" "$1 refusal reason" || return 1
}

_request_fixture() {
    _parallel_jobs || return 1
    source "$SCRIPT_DIR/../lib/54-requests.sh"
    for member in game art; do
        mkdir -p "$SESSIONS_ROOT/$member/.cs/local/job/requests" || return 1
    done
    journal="$(_receipt_store)/requests"
}

_queue_change() {
    local member="$1" path="$2" seq="$3" gen slot
    gen=$(_claim_generation "$history/studio@$member") || return 1
    slot=$(cd -P -- "$SESSIONS_ROOT/$member/.cs/local/job/requests" && pwd -P) || return 1
    printf '%s\0' "$path" | _request_submit "$slot" "$REPO" "$gen" "$gen" "$seq" commit --job "studio/$member" -m "$member" >/dev/null
}

_run_change() {
    local dir="$history/studio@$1" gen
    gen=$(_claim_generation "$dir") || return 1
    CS_FENCE_CLAIM="$dir/claim" CS_FENCE_GENERATION="$gen" CS_REQUEST_LAUNCH="$gen" \
        "$BASH" "$CS_BIN" -commit-requests "$@"
}

# A test that runs macOS's sandbox-exec skips (77) on a host without it. The
# guard runs in the test's { } wrapper, outside its ( ) body: run_test reads
# SKIP_REASON in its own shell, and an assignment made in the body's subshell
# ends with that subshell.
_require_sandbox_exec() {
    [ "$(/usr/bin/uname -s)" = Darwin ] && [ -x /usr/bin/sandbox-exec ] && return 0
    SKIP_REASON="no macOS sandbox-exec at /usr/bin/sandbox-exec"
    echo "    SKIP: $SKIP_REASON"
    return 77
}

_sandboxed_request_commits() (
    _request_fixture || return 1
    local h g a out rc=0
    h=$(git -C "$REPO" rev-parse HEAD)
    echo game > "$REPO/code/c.txt"
    _queue_change game code/c.txt 1 || return 1
    out=$(_run_change game) || rc=$?
    assert_eq 0 "$rc" "runner commit" || return 1
    g=$(jq -er .commit <<< "$out") || return 1
    assert_eq "$h" "$(git -C "$REPO" rev-parse "$g^")" "game parent" || return 1
    assert_eq "$out" "$(_run_change game)" "same receipt" || return 1
    echo art > "$REPO/art/a.txt"
    _queue_change art art/a.txt 1 || return 1
    a=$(_run_change art | jq -er .commit) || return 1
    assert_eq "$g" "$(git -C "$REPO" rev-parse "$a^")" "art parent" || return 1
    _run_change art ack 1 || return 1
    _parallel_close game 'done' >/dev/null || return 1
    echo second > "$REPO/art/a.txt"
    _queue_change art art/a.txt 2 || return 1
    out=$(_run_change art | jq -er .commit) || return 1
    assert_eq "$a" "$(git -C "$REPO" rev-parse "$out^")" "after close" || return 1
    _run_change art ack 2 || return 1
    git -C "$REPO" commit --allow-empty -qm outside || return 1
    echo third > "$REPO/art/a.txt"
    _queue_change art art/a.txt 3 || return 1
    _run_change art | jq -e '.exit==1 and (.diagnostic|contains("HEAD is"))' >/dev/null || return 1
)
test_request_commits() { _require_sandbox_exec || return $?; _sandboxed_request_commits; }

run_test test_request_commits

_recovery_setup() {
    _request_fixture || return 1
    export CLAUDE_SESSION_DIR="$REPO" CLAUDE_SESSION_NAME=game CS_FENCE_TOP="$REPO"
    export CS_FENCE_CLAIM="$history/studio@game/claim" CS_FENCE_WRITES=code/
    CS_FENCE_GENERATION=$(_claim_generation "$history/studio@game") || return 1
    export CS_FENCE_GENERATION
    shadow=refs/worktree/cs/session/12345678-1234-1234-1234-123456789abc
    export CS_REQUEST_SESSION="${shadow##*/}"
    base=$(git -C "$REPO" rev-parse HEAD)
    scope=$(printf '%s\0' ':(top,literal)code' ':(top,literal).cs/memory' ':(top,literal).cs/plans' | shasum -a 256)
    mkdir -p "$TEST_TMPDIR/pm"
    printf '#!/bin/sh\nshift 2\nexec "$@"\n' > "$TEST_TMPDIR/pm/sandbox-exec"
    chmod +x "$TEST_TMPDIR/pm/sandbox-exec"
    export PATH="$TEST_TMPDIR/pm:$PATH"
}

_snapshot_request() {
    local tree
    tree=$(GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" write-tree) || return 1
    oid=$(printf 'autosave: fixture\n\ncs-base: %s\ncs-fence: %s\ncs-scope: %s\ncs-session: %s\n' "$base" "$CS_FENCE_GENERATION" "${scope%% *}" "${shadow##*/}" |
        git -C "$REPO" commit-tree "$tree") || return 1
    git -C "$REPO" update-ref "$shadow" "$oid"
}

_recover_cli() {
    "$BASH" "$CS_BIN" -recover "$1" "$shadow" "$oid"
}

test_request_recovery() (
    _recovery_setup || return 1
    local out rc=0
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code/c.txt || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    cp "$REPO/.git/index" "$TEST_TMPDIR/index"
    out=$(_recover_cli restore) || rc=$?
    assert_eq queued "$out" "queue inspected restore" || return 1
    assert_eq 0 "$rc" "restore submission" || return 1
    _run_change game | jq -e '.exit==0' >/dev/null || return 1
    assert_eq saved "$(cat "$REPO/code/c.txt")" "restore named file" || return 1
    cmp "$TEST_TMPDIR/index" "$REPO/.git/index" || return 1
    _run_change game ack 1 || return 1
    _snapshot_request || return 1
    _recover_cli restore || return 1
    echo later > "$REPO/code/c.txt"
    _run_change game | jq -e '.exit==1' >/dev/null || return 1
    assert_eq later "$(cat "$REPO/code/c.txt")" "later edit survives" || return 1
    _run_change game ack 2 || return 1
    _recover_cli discard || return 1
    git -C "$REPO" update-ref "$shadow" "$base" || return 1
    _run_change game | jq -e '.exit==1' >/dev/null || return 1
    assert_eq "$base" "$(git -C "$REPO" rev-parse "$shadow")" "moved ref retained" || return 1
    _run_change game ack 3 || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" update-index --force-remove code/c.txt || return 1
    _snapshot_request || return 1
    _recover_cli discard || return 1
    _run_change game | jq -e '.exit==0' >/dev/null || return 1
    assert_eq later "$(cat "$REPO/code/c.txt")" "deletion-only snapshot" || return 1
    _expect_runner_refusal "" git -C "$REPO" rev-parse --verify -q "$shadow" || return 1
)

run_test test_request_recovery

_callback() {
    local dir="$history/studio@$1" gen folder input='{}'
    gen=$(_claim_generation "$dir") || return 1
    folder=$(cd -P -- "$SESSIONS_ROOT/$1" && pwd -P) || return 1
    "$BASH" "$SCRIPT_DIR/../hooks/fence-guard.sh" "$2" "$1" "$folder/.cs/local/job/requests" \
        "$dir/claim" "$gen" "$folder" "$SESSIONS_ROOT" "$gen" "$REPO/peer" nonce <<< "${3:-$input}"
}

# The text a hook hands claude for the receipt of request <operation>.
_receipt_text() {  # operation, receipt
    printf 'cs request %s: %s\nAcknowledge it with cs -request-ack %s; until then cs refuses the next request.' "$1" "$2" "$1"
}

# The receipt in the text a hook handed claude.
_receipt_of() {  # hook text
    sed -n '1s/^cs request [^ ]*: //p' <<< "$1"
}

_callback_setup() {
    local member
    _request_fixture || return 1
    mkdir "$TEST_TMPDIR/pm" || return 1
    printf '#!/bin/sh\nshift 2\nexec "$@"\n' > "$TEST_TMPDIR/pm/sandbox-exec"
    printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$BASH" "$CS_BIN" > "$TEST_TMPDIR/pm/cs"
    chmod +x "$TEST_TMPDIR/pm/"* || return 1
    export PATH="$TEST_TMPDIR/pm:$PATH"
    for member in game art; do
        echo nonce > "$history/studio@$member/fence.launch"
        echo nonce > "$history/studio@$member/fence.ready"
    done
}

test_request_hooks() (
    _callback_setup || return 1
    local out rc=0 pid stop
    echo first > "$REPO/code/c.txt"
    _queue_change game code/c.txt 1 || return 1
    _callback game stop > "$TEST_TMPDIR/stop" 2>"$TEST_TMPDIR/stop.err" &
    pid=$!
    out=$(_callback game post) || rc=$?
    wait "$pid" || rc=$?
    assert_eq 0 "$rc" "concurrent callbacks" || return 1
    out=$(_receipt_of "$(jq -r .hookSpecificOutput.additionalContext <<< "$out")") || return 1
    assert_eq 0 "$(jq -r .exit <<< "$out")" "receipt of the commit" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/stop")" "quiet success" || return 1
    assert_eq 2 "$(git -C "$REPO" rev-list --count HEAD)" "exactly one commit" || return 1
    _run_change game ack 1 || return 1
    _queue_change game art/a.txt 2 || return 1
    stop=$(_callback game stop) || return 1
    jq -e '.decision=="block" and (.reason|length>0)' <<< "$stop" >/dev/null || return 1
    assert_eq 2 "$(git -C "$REPO" rev-list --count HEAD)" "peer path refused" || return 1
)

run_test test_request_hooks

test_request_failure_callback() (
    _callback_setup || return 1
    local payload out gen receipt stop expected
    gen=$(_claim_generation "$history/studio@game") || return 1
    _queue_change game art/a.txt 1 || return 1
    payload='{"tool_name":"Bash","tool_input":{"command":"cs -commit-paths --job studio/game -m game"},"tool_use_id":"tool-1","error":"Exit code 1","is_interrupt":false}'
    out=$(_callback game failure "$payload") || return 1
    assert_eq PostToolUseFailure "$(jq -r .hookSpecificOutput.hookEventName <<< "$out")" "deliver refusal on Bash failure" || return 1
    receipt=$(cat "$journal/$gen.1/receipt") || return 1
    jq -e '.state=="completed" and .exit!=0' <<< "$receipt" >/dev/null || return 1
    expected=$(_receipt_text "$gen.1" "$receipt") || return 1
    assert_eq "$expected" "$(jq -r .hookSpecificOutput.additionalContext <<< "$out")" "protected failure receipt" || return 1
    stop=$(_callback game stop) || return 1
    assert_eq "$expected" "$(jq -r .reason <<< "$stop")" "Stop repeats the same refusal" || return 1
    assert_eq 1 "$(git -C "$REPO" rev-list --count HEAD)" "no peer commit" || return 1
)

run_test test_request_failure_callback

_ack_change() {
    local dir="$history/studio@$1" gen member
    gen=$(_claim_generation "$dir") || return 1
    member=$(cd -P -- "$SESSIONS_ROOT/$1" && pwd -P) || return 1
    CLAUDE_SESSION_NAME="$1" CLAUDE_SESSION_DIR="$member" CS_FENCE_TOP="$REPO" \
        CS_FENCE_CLAIM="$dir/claim" CS_FENCE_GENERATION="$gen" \
        "$BASH" "$CS_BIN" -request-ack "$gen.$2"
}

_request_writer() (
    local i result seq path="$2" TIMEFORMAT="runner $1 %3R seconds"
    for i in 1 2 3 4 5 6 7 8; do
        echo "$i" > "$REPO/$path" || return 1
        seq=$((i+$3))
        _queue_change "$1" "$path" "$seq" || return 1
        time result=$(_callback "$1" post) || return 1
        _receipt_of "$(jq -r .hookSpecificOutput.additionalContext <<< "$result")" | jq -e '.exit==0' >/dev/null ||
            { echo "$result" >&2; return 1; }
        _ack_change "$1" "$seq" >/dev/null && _callback "$1" stop || return 1
    done
)

test_request_writers() (
    _callback_setup || return 1
    local key dir gen first second third base out rc=0
    out=$(_ack_change game 1 2>/dev/null) || rc=$?
    assert_eq "" "$out" "no acknowledgement before receipt" || return 1
    assert_eq 1 "$rc" "refuse premature acknowledgement" || return 1
    _queue_change game art/a.txt 1 || return 1
    _callback game post >/dev/null || return 1
    rc=0
    out=$(_ack_change game 1) || rc=$?
    assert_eq queued "$out" "queue acknowledgement for refused operation" || return 1
    assert_eq 0 "$rc" "ack submission" || return 1
    _callback game stop || return 1
    dir="$studio/.cs/local/jobs/docs"
    mkdir -p "$dir" "$REPO/docs/.cs/local/job/requests" || return 1
    ln -s "$REPO/docs" "$SESSIONS_ROOT/docs" || return 1
    printf 'docs\n' >> "$studio/.cs/local/group/members"
    printf 'member: docs\nmode: write\nself: no\nfenced: yes\nwrite: docs/files/\ncreated: 1\n' > "$dir/job"
    mkdir "$REPO/docs/files" || return 1
    printf 'docs/files/\0' > "$TEST_TMPDIR/grant"
    key=$(_claim_identity "$REPO") || return 1
    ( _claim_publish "$key" "$REPO" studio docs docs --fenced "$TEST_TMPDIR/grant" ) || return 1
    dir="$history/studio@docs"
    gen=$(_claim_generation "$dir") || return 1
    _claim_take "$key/fenced/studio@docs" studio docs spawn docs "$gen" || return 1
    echo nonce > "$dir/fence.launch"
    echo nonce > "$dir/fence.ready"
    base=$(git -C "$REPO" rev-parse HEAD)
    _request_writer game code/c.txt 1 & first=$!
    _request_writer art art/a.txt 0 & second=$!
    _request_writer docs docs/files/a 0 & third=$!
    rc=0
    for pid in "$first" "$second" "$third"; do wait "$pid" || rc=1; done
    assert_eq 0 "$rc" "three writers completed" || return 1
    assert_eq 24 "$(git -C "$REPO" rev-list --count "$base..HEAD")" "24 commits" || return 1
    assert_eq 24 "$(git -C "$REPO" log --format= --name-only "$base..HEAD" | grep -c .)" "one file per commit" || return 1
    assert_not_exists "$REPO/.git/index.lock" "no index lock" || return 1
)

run_test test_request_writers

_game_request() {
    local dir="$history/studio@game" gen
    gen=$(_claim_generation "$dir") || return 1
    CLAUDE_SESSION_NAME=game CLAUDE_SESSION_DIR="$REPO" CS_FENCE_TOP="$REPO" \
        CS_FENCE_CLAIM="$dir/claim" CS_FENCE_GENERATION="$gen" "$BASH" "$CS_BIN" "$@"
}

test_request_interruptions() (
    _callback_setup || return 1
    local gen op first out rc=0 slot="$REPO/.cs/local/job/requests"
    gen=$(_claim_generation "$history/studio@game") || return 1
    op="$journal/$gen.1"
    echo first > "$REPO/code/c.txt"
    _queue_change game code/c.txt 1 || return 1
    assert_eq submitted "$(_game_request -request-status)" "submitted before callback" || return 1
    mkdir -p "$journal" || return 1
    _request_accept "$slot" "$REPO" "$gen" "$gen" 1 "$journal" studio/game >/dev/null || return 1
    unlink "$slot/$gen.1" || return 1
    assert_eq pending "$(_game_request -request-status)" "accepted before intent" || return 1
    _game_request -request-resume >/dev/null || return 1
    out=$(_callback game post) || rc=$?
    assert_eq 0 "$rc" "resume callback" || return 1
    assert_eq 2 "$(git -C "$REPO" rev-list --count HEAD)" "resume from protected bytes" || return 1
    first=$(_run_change game) || return 1
    for out in "$out" "$(_callback game post)"; do
        assert_eq "$(_receipt_text "$gen.1" "$first")" "$(jq -r .hookSpecificOutput.additionalContext <<< "$out")" "repeat delivery" || return 1
    done
    unlink "$op/receipt" || return 1
    assert_eq "$first" "$(_run_change game)" "rebuild missing receipt from completion" || return 1
    _ack_change game 1 >/dev/null || return 1
    _callback game stop || return 1
    _callback game stop || return 1
    assert_eq 2 "$(_request_sequence "$journal" "$gen")" "ack advances once" || return 1
    echo second > "$REPO/code/c.txt"
    _queue_change game code/c.txt 2 || return 1
    _interrupt_completion || return 1
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/tools/ln" || return 1
    assert_file_exists "$(_receipt_store)/active" "interrupted after sealing" || return 1
    _run_change game | jq -e '.exit==0' >/dev/null || return 1
    assert_eq 3 "$(git -C "$REPO" rev-list --count HEAD)" "replay never recommits" || return 1
    _parallel_close game "done" >/dev/null || return 1
    assert_eq "$first" "$("$BASH" "$CS_BIN" -request-status "$gen.1")" "receipt after close" || return 1
)

run_test test_request_interruptions

test_request_pending() (
    _callback_setup || return 1
    local lock="$REPO/.git/cs-commit-paths.lock" gen art slot out rc=0 op
    gen=$(_claim_generation "$history/studio@game") || return 1
    art=$(_claim_generation "$history/studio@art") || return 1
    op="$journal/$gen.1"
    echo first > "$REPO/code/c.txt"
    _queue_change game code/c.txt 1 || return 1
    _cs_lock "$lock" 0 || return 1
    out=$(_run_change game 9>&- 2>&1) || rc=$?
    _cs_unlock "$lock"
    assert_eq pending "$out" "checkout timeout is pending" || return 1
    assert_eq 1 "$rc" "no completion on timeout" || return 1
    assert_eq pending "$(_game_request -request-status)" "pending survives lock timeout" || return 1
    assert_not_exists "$op/intent" "no intent on timeout" || return 1
    assert_not_exists "$op/receipt" "no receipt on timeout" || return 1
    _interrupt_before_commit || return 1
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/tools/git" || return 1
    assert_file_exists "$op/intent" "interrupted helper intent" || return 1
    _expect_runner_refusal "uncertain operation ${op##*/} requires review" _run_change game || return 1
    assert_eq 1 "$(git -C "$REPO" rev-list --count HEAD)" "no blind retry" || return 1
    echo peer > "$REPO/art/a.txt"
    slot="$REPO/images/.cs/local/job/requests"
    printf 'art/a.txt\0' | _request_submit "$slot" "$REPO" "$art" "$art" 1 commit --job studio/art -m peer --accept-head || return 1
    _run_change art | jq -e '.exit==0' >/dev/null || return 1
    _run_change game | jq -e --arg reviewer "$art" '.state=="reviewed-uncertain" and .reviewer==$reviewer
        and .reviewOperation==($reviewer+".1") and (has("exit") or has("commit") | not)' >/dev/null || return 1
    assert_eq 1 "$(_request_sequence "$journal" "$gen")" "review requires ack" || return 1
    _run_change game ack 1 || return 1
    assert_eq 2 "$(_request_sequence "$journal" "$gen")" "review acknowledged" || return 1
)

run_test test_request_pending

test_request_partial_restore() (
    _recovery_setup || return 1
    local out rc=0 op="$journal/$CS_FENCE_GENERATION.1"
    echo saved > "$REPO/code/c.txt"
    echo new > "$REPO/code/second"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code/c.txt code/second || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    unlink "$REPO/code/second" || return 1
    _recover_cli restore >/dev/null || return 1
    # Remove the second staged blob only after the plan is published.
    export REAL_LN STAGED="$op/blob.1"
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in */recovering) unlink "$STAGED" ;; esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    _run_change game >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "interrupted restore" || return 1
    assert_eq saved "$(cat "$REPO/code/c.txt")" "first path restored" || return 1
    assert_not_exists "$REPO/code/second" "second path untouched" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "retain inspected ref" || return 1
    out=$(_game_request -request-status) || return 1
    assert_eq '"code/c.txt"' "$(jq -c '.applied[0]' <<< "$out")" "partial restore reports changed path" || return 1
    jq -e '.state=="uncertain" and .remaining==["code/second"]' <<< "$out" >/dev/null || return 1
    echo later > "$REPO/code/c.txt"
    _expect_runner_refusal "uncertain operation ${op##*/} requires review" _run_change game || return 1
    assert_eq later "$(cat "$REPO/code/c.txt")" "never reapply partial restore" || return 1
    _expect_runner_refusal "Error: interrupted recovery in checkout $(_claim_identity "$REPO") requires review" _parallel_close game abandoned || return 1
    assert_not_exists "$op/receipt" "no invented completion" || return 1
)

run_test test_request_partial_restore

test_request_recovery_replay() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" out rc=0
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code/c.txt || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    export REAL_LN
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in "$CS_SESSIONS_ROOT"/.checkouts/.operations/*/requests/*/recovered) kill -KILL "$PPID" ;; esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_file_exists "$op/recovered" "sealed before delivery" || return 1
    assert_not_exists "$op/receipt" "no delivery copy" || return 1
    echo later > "$REPO/code/c.txt"
    git -C "$REPO" update-ref "$shadow" "$base" || return 1
    out=$(_run_change game) || rc=$?
    assert_eq 0 "$rc" "deliver completed restore after interruption" || return 1
    jq -e '.state=="completed" and .exit==0' <<< "$out" >/dev/null || return 1
    assert_eq later "$(cat "$REPO/code/c.txt")" "never repeat restore" || return 1
    assert_eq "$base" "$(git -C "$REPO" rev-parse "$shadow")" "new ref survives replay" || return 1
    assert_not_exists "$(_receipt_store)/recovering" "repaired recovery marker" || return 1
    assert_eq "$out" "$(_run_change game)" "immutable replay" || return 1
)

run_test test_request_recovery_replay

test_request_ack_interruption() (
    _callback_setup || return 1
    local gen op out rc=0
    gen=$(_claim_generation "$history/studio@game") || return 1
    op="$journal/$gen.1"
    export REAL_LN
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in
    "$CS_SESSIONS_ROOT"/.checkouts/.operations/*/requests/*/receipt|\
    "$CS_SESSIONS_ROOT"/.checkouts/.operations/*/requests/*/ack) kill -KILL "$PPID" ;;
esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    _queue_change game art/a.txt 1 || return 1
    _run_change game >/dev/null 2>&1 || :
    assert_file_exists "$op/receipt" "receipt published before process exit" || return 1
    _run_change game | jq -e '.exit==1' >/dev/null || return 1
    out=$(_ack_change game 1) || rc=$?
    assert_eq queued "$out" "receipt survives interrupted staging cleanup" || return 1
    assert_eq 0 "$rc" "ack queued" || return 1
    _run_change game >/dev/null 2>&1 || :
    assert_file_exists "$op/ack" "acknowledgement retained" || return 1
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_eq idle "$(_game_request -request-status)" "new slot after lost ack response" || return 1
    assert_eq 2 "$(_request_sequence "$journal" "$gen")" "one advance only" || return 1
    assert_eq 1 "$(git -C "$REPO" rev-list --count HEAD)" "no effect on refusal" || return 1
)

run_test test_request_ack_interruption

test_request_intent_boundary() (
    _callback_setup || return 1
    local gen op store parent
    gen=$(_claim_generation "$history/studio@game") || return 1
    store=$(_receipt_store) || return 1
    op="$journal/$gen.1"
    parent=$(git -C "$REPO" rev-parse HEAD)
    echo first > "$REPO/code/c.txt"
    _queue_change game code/c.txt 1 || return 1
    export REAL_LN
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in "$CS_SESSIONS_ROOT"/.checkouts/.operations/*/requests/*/intent) kill -KILL "$PPID" ;; esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_file_exists "$op/intent" "interrupted at journal intent" || return 1
    assert_eq "$(cat "$op/intent")" "$(cat "$store/active")" "intent blocks checkout immediately" || return 1
    _expect_runner_refusal "Error: fenced operation $(cat "$op/intent") is uncertain in checkout $REPO; review HEAD there before using cs -commit-paths --job studio/game --accept-head" _parallel_close game abandoned || return 1
    _expect_runner_refusal "uncertain operation ${op##*/} requires review" _run_change game || return 1
    assert_eq "$parent" "$(git -C "$REPO" rev-parse HEAD)" "no effect after interruption" || return 1
    assert_not_exists "$op/receipt" "no invented result" || return 1
)

run_test test_request_intent_boundary

_restore_intent() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1"
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code/c.txt || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    export REAL_LN
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in "$CS_SESSIONS_ROOT"/.checkouts/.operations/*/requests/*/intent) kill -KILL "$PPID" ;; esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_file_exists "$op/intent" "interrupted at restore intent" || return 1
    assert_eq "$CS_FENCE_GENERATION.1" "$(cat "$(_receipt_store)/recovering")" "restore intent blocks checkout" || return 1
    if [ "$1" != retry ]; then
        local close_rc=0 receipt
        _expect_runner_refusal "Error: interrupted recovery in checkout $(_claim_identity "$REPO") requires review" _parallel_close art abandoned || return 1
        _expect_runner_refusal "Error: interrupted recovery in checkout $(_claim_identity "$REPO") requires review" _parallel_close game "done" || return 1
        _parallel_close game "$1" >/dev/null 2>"$TEST_TMPDIR/close.err" || close_rc=$?
        assert_eq 0 "$close_rc" "$1 owner close" || return 1
        receipt=$("$BASH" "$CS_BIN" -request-status "${op##*/}") || return 1
        assert_eq "1:restore cancelled before application: job $1" "$(jq -r '(.exit|tostring)+":"+.diagnostic' <<< "$receipt")" "owner close receipt" || return 1
        assert_eq c "$(cat "$REPO/code/c.txt")" "unchanged on close" || return 1
        assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "keep snapshot on close" || return 1
        assert_not_exists "$(_receipt_store)/recovering" "release untouched restore" || return 1
        unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CS_FENCE_CLAIM CS_FENCE_GENERATION CS_FENCE_TOP CS_FENCE_WRITES
        echo peer > "$REPO/art/a.txt"
        _queue_change art art/a.txt 1 || return 1
        assert_eq 0 "$(_run_change art | jq -r .exit)" "publish after owner close" || return 1
        return 0
    fi
    assert_eq c "$(cat "$REPO/code/c.txt")" "no restore started" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "original ref retained" || return 1
    local replay rc=0
    replay=$(_run_change game 2>&1) || rc=$?
    assert_eq 0 "$rc" "retry before application" || return 1
    assert_eq 0 "$(jq -r .exit <<< "$replay")" "restore completed" || return 1
    assert_eq saved "$(cat "$REPO/code/c.txt")" "restored on retry" || return 1
)

test_request_restore_intent() { _restore_intent retry; }
test_restore_abandoned() { _restore_intent abandoned; }
test_restore_failed() { _restore_intent failed; }

run_test test_request_restore_intent
run_test test_restore_abandoned
run_test test_restore_failed

test_request_unicode_restore() (
    _recovery_setup || return 1
    local name="$REPO/code/café.txt"
    echo saved > "$name"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    unlink "$name" || return 1
    _recover_cli restore >/dev/null || return 1
    _run_change game | jq -e '.exit==0' >/dev/null || return 1
    assert_eq saved "$(cat "$name")" "restore exact Unicode name" || return 1
)

run_test test_request_unicode_restore

test_request_filtered_restore() (
    _recovery_setup || return 1
    git -C "$REPO" config filter.case.clean 'tr a-z A-Z' || return 1
    git -C "$REPO" config filter.case.smudge 'tr A-Z a-z' || return 1
    echo 'code/* filter=case' > "$REPO/.gitattributes"
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    local out
    out=$(_run_change game) || return 1
    assert_eq 1 "$(jq -r .exit <<< "$out")" "refuse external restore filter" || return 1
    assert_eq c "$(cat "$REPO/code/c.txt")" "leave filtered file intact" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "retain filtered snapshot" || return 1
)

run_test test_request_filtered_restore

test_request_symlink_commit() (
    _callback_setup || return 1
    local rc=0 out
    ln -s missing "$REPO/code/link" || return 1
    _queue_change game code/link 1 || rc=$?
    assert_eq 0 "$rc" "queue dangling symlink" || return 1
    out=$(_run_change game) || return 1
    assert_eq 0 "$(jq -r .exit <<< "$out")" "commit symlink: $out" || return 1
    assert_eq 120000 "$(git -C "$REPO" ls-tree HEAD code/link | cut -d' ' -f1)" "link mode" || return 1
    assert_eq missing "$(git -C "$REPO" show HEAD:code/link)" "link bytes" || return 1
)

run_test test_request_symlink_commit

_discard_retry() (
    _recovery_setup || return 1
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    _recover_cli discard >/dev/null || return 1
    export REAL_LN
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
case "$3" in */recovered) kill -KILL "$PPID"; exit 1 ;; esac
exec "$REAL_LN" "$@"
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_eq "" "$(git -C "$REPO" for-each-ref "$shadow")" "discard removed ref" || return 1
    assert_eq '[]' "$(_game_request -request-status | jq -c .remaining)" "discard has no remaining files" || return 1
    if [ "$1" = replaced ]; then
        git -C "$REPO" update-ref "$shadow" "$base" || return 1
    fi
    assert_eq 0 "$(_run_change game | jq -r .exit)" "complete interrupted discard" || return 1
    if [ "$1" = replaced ]; then
        assert_eq "$base" "$(git -C "$REPO" rev-parse "$shadow")" "replacement survives" || return 1
    fi
    assert_not_exists "$(_receipt_store)/recovering" "release recovery" || return 1
)

test_request_discard_retry() { _discard_retry absent; }
test_request_discard_replaced() { _discard_retry replaced; }

run_test test_request_discard_retry
run_test test_request_discard_replaced

test_request_profile_restore() (
    _recovery_setup || return 1
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    cat > "$TEST_TMPDIR/pm/sandbox-exec" <<'SH'
#!/bin/sh
[ "$1" = -f ] && grep -Fq '(deny file-write*)' "$2" || exit 1
shift 2
if [ "$1" = perl ]; then echo applied > "$HOME/profile"; fi
exec "$@"
SH
    _run_change game | jq -e '.exit==0' >/dev/null || return 1
    assert_file_exists "$HOME/profile" "restore applies under profile" || return 1
    assert_eq saved "$(cat "$REPO/code/c.txt")" "profiled restore" || return 1
)

run_test test_request_profile_restore

test_request_empty_session() (
    _recovery_setup || return 1
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    _recover_cli discard >/dev/null || return 1
    local out
    out=$(CS_REQUEST_SESSION="" _run_change game) || return 1
    assert_eq 1 "$(jq -r .exit <<< "$out")" "empty recovery session refused" || return 1
    assert_eq "snapshot belongs to another conversation" "$(jq -r .diagnostic <<< "$out")" "empty session reason" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "foreign snapshot retained" || return 1
)

run_test test_request_empty_session

test_request_idle_ack() (
    _callback_setup || return 1
    local slot="$REPO/.cs/local/job/requests"
    _queue_change game art/a.txt 1 || return 1
    _callback game post >/dev/null || return 1
    _game_request -request-resume >/dev/null || return 1
    _ack_change game 1 >/dev/null || return 1
    assert_eq "" "$(_callback game post)" "an acknowledged request prints nothing" || return 1
    _callback game stop || return 1
    assert_eq "" "$(ls -A "$slot")" "empty slot after worker acknowledgement" || return 1
    printf '#!/bin/sh\necho called > "$HOME/called"\n' > "$TEST_TMPDIR/pm/cs"
    _callback game post || return 1
    _callback game stop || return 1
    assert_not_exists "$HOME/called" "idle callbacks skip cs" || return 1
)

run_test test_request_idle_ack

test_request_diagnostics() (
    _callback_setup || return 1
    local id out rc=0
    id="$(_claim_generation "$history/studio@game").1"
    out=$(_game_request -request-ack wrong 2>&1) || rc=$?
    assert_eq 1 "$rc" "wrong ack status" || return 1
    assert_eq "$id: acknowledgement does not match wrong" "$out" "wrong ack reason" || return 1
    rc=0
    out=$(_game_request -recover restore 2>&1) || rc=$?
    assert_eq 1 "$rc" "short recovery status" || return 1
    assert_eq "$id: recovery needs action, ref and object ID" "$out" "short recovery reason" || return 1
    mkdir -p "$journal/$id" || return 1
    rc=0
    out=$(_run_change game 2>&1) || rc=$?
    assert_eq 1 "$rc" "incomplete acceptance status" || return 1
    assert_eq "$id: incomplete acceptance, missing request" "$out" "incomplete acceptance reason" || return 1
    _queue_change game code/c.txt 1 || return 1
    echo other.1 > "$(_receipt_store)/recovering"
    rc=0
    out=$(_run_change game 2>&1) || rc=$?
    assert_eq 1 "$rc" "peer recovery status" || return 1
    assert_eq "$id: blocked by recovery other.1" "$out" "peer recovery reason" || return 1
)

run_test test_request_diagnostics

test_request_cancel_setup() (
    _callback_setup || return 1
    local id out rc=0
    id="$(_claim_generation "$history/studio@game").1"
    echo change > "$REPO/code/c.txt"
    _queue_change game code/c.txt 1 || return 1
    export REAL_LN STORE
    REAL_LN=$(type -P ln) || return 1
    STORE=$(_receipt_store) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in "$STORE"/requests/*/intent) mkdir "$STORE/$(cat "$3")/begin" ;; esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    out=$(_run_change game 2>&1) || rc=$?
    assert_not_exists "$STORE/active" "cancelled active operation" || return 1
    assert_not_exists "$journal/$id/intent" "unbind cancelled request" || return 1
    assert_eq 0 "$rc" "deliver cancellation receipt" || return 1
    jq -e '.exit==1 and (.diagnostic|contains("cannot record fenced begin"))' <<< "$out" >/dev/null || return 1
    assert_eq "$out" "$(_run_change game)" "stable cancellation receipt" || return 1
)

run_test test_request_cancel_setup

test_request_changed_grants() (
    _callback_setup || return 1
    local id
    id="$(_claim_generation "$history/studio@game").1"
    _queue_change game code/c.txt 1 || return 1
    echo 'write: extra/' >> "$studio/.cs/local/jobs/game/job"
    _expect_runner_refusal "$id: claim or grants changed" _run_change game || return 1
    assert_not_exists "$journal/$id/intent" "changed grant prevents intent" || return 1
)

run_test test_request_changed_grants
test_request_active_stop() (
    _callback_setup || return 1
    local input='{"stop_hook_active":true}' out
    echo first > "$REPO/code/c.txt"
    _queue_change game code/c.txt 1 || return 1
    out=$(_callback game stop "$input") || return 1
    assert_eq "" "$out" "quiet repeated Stop" || return 1
    assert_eq 2 "$(git -C "$REPO" rev-list --count HEAD)" "repeated Stop commits" || return 1
    assert_eq completed "$(_game_request -request-status | jq -r .state)" "commit receipt" || return 1
    _run_change game ack 1 || return 1
    _queue_change game art/a.txt 2 || return 1
    out=$(_callback game stop "$input") || return 1
    assert_eq "" "$out" "quiet repeated refusal" || return 1
    assert_eq 1 "$(_game_request -request-status | jq -r .exit)" "refusal receipt" || return 1
)

run_test test_request_active_stop

_restore_race() (
    _recovery_setup || return 1
    local path=code/c.txt reason="file changed before restore" out rc=0 op="$journal/$CS_FENCE_GENERATION.1"
    if [ "$1" = second ]; then
        path=code/d.txt
        echo earlier > "$REPO/code/c.txt"
    fi
    if [ "$1" = removed ]; then
        [ "$(/usr/bin/uname -s)" = Darwin ] || { echo "Directory refusal requires macOS Seatbelt"; return 77; }
        unlink "$TEST_TMPDIR/pm/sandbox-exec" || return 1
        mkdir "$REPO/code/sub" || return 1
        path=code/sub/new
        reason="cannot open restore directory"
    fi
    echo saved > "$REPO/$path"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    if [ "$1" = removed ]; then unlink "$REPO/$path" || return 1; else echo c > "$REPO/$path"; fi
    if [ "$1" = second ]; then echo c > "$REPO/code/c.txt"; fi
    _recover_cli restore >/dev/null || return 1
    export REAL_LN REPO
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in
    */recovering)
        if [ -d "$REPO/code/sub" ]; then rmdir "$REPO/code/sub"
        elif [ -f "$REPO/code/d.txt" ]; then echo raced > "$REPO/code/d.txt"
        else echo raced > "$REPO/code/c.txt"; fi ;;
esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    out=$(_run_change game 2>&1) || rc=$?
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_eq 0 "$rc" "deliver $1 refusal ($out)" || return 1
    if [ "$1" = second ]; then
        assert_eq c "$(cat "$REPO/code/c.txt")" "earlier file untouched" || return 1
    fi
    assert_eq 1 "$(jq -r .exit <<< "$out")" "restore refused" || return 1
    assert_eq "$reason: $path" "$(jq -r .diagnostic <<< "$out")" "identify changed path" || return 1
    assert_eq "$out" "$(_game_request -request-status)" "query refusal" || return 1
    assert_not_exists "$op/applying.0" "no application started" || return 1
    assert_not_exists "$REPO/code/.restore.${op##*/}.0" "no staging file" || return 1
    assert_not_exists "$(_receipt_store)/recovering" "release checkout" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "keep snapshot" || return 1
    if [ "$1" = removed ]; then
        assert_not_exists "$REPO/code/sub" "removed directory stays absent" || return 1
    else
        assert_eq raced "$(cat "$REPO/$path")" "keep concurrent edit" || return 1
    fi
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CS_FENCE_CLAIM CS_FENCE_GENERATION CS_FENCE_TOP CS_FENCE_WRITES
    echo peer > "$REPO/art/a.txt"
    _queue_change art art/a.txt 1 || return 1
    assert_eq 0 "$(_run_change art | jq -r .exit)" "peer can publish" || return 1
    _parallel_close game abandoned >/dev/null || return 1
)

test_request_raced() { _restore_race changed; }
test_restore_second_race() { _restore_race second; }
run_test test_restore_second_race
test_request_dir_removed() { _restore_race removed; }

run_test test_request_raced
run_test test_request_dir_removed

test_request_hard_link_cli() (
    _callback_setup || return 1
    local id out rc=0
    id="$(_claim_generation "$history/studio@game").1"
    ln "$REPO/code/c.txt" "$REPO/code/alias" || return 1
    out=$(printf 'code/alias\0' | _game_request -commit-paths --job studio/game -m game 2>&1) || rc=$?
    assert_eq 1 "$rc" "hard link CLI status" || return 1
    assert_eq "$id: hard links are not supported" "$out" "hard link CLI reason" || return 1
)

run_test test_request_hard_link_cli

test_request_seatbelt_restore() (
    [ "$(/usr/bin/uname -s)" = Darwin ] || { echo "Restore profile requires macOS Seatbelt"; return 77; }
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" rc=0
    unlink "$TEST_TMPDIR/pm/sandbox-exec" && ln -s /usr/bin/sandbox-exec "$TEST_TMPDIR/pm/sandbox-exec" || return 1
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    assert_eq 0 "$(_run_change game | jq -r .exit)" "restore under Seatbelt" || return 1
    assert_eq saved "$(cat "$REPO/code/c.txt")" "planned file restored" || return 1
    /usr/bin/sandbox-exec -f "$op/restore.sb" /usr/bin/perl -e '
        open my $fh,">",shift and exit 0;
        exit($!{EPERM} ? 1 : 2);
    ' "$REPO/code/sibling" || rc=$?
    assert_eq 1 "$rc" "Seatbelt denies sibling write" || return 1
    assert_not_exists "$REPO/code/sibling" "sibling absent" || return 1
)

run_test test_request_seatbelt_restore

test_request_reserved_restore() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" store
    store=$(_receipt_store) || return 1
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    export REAL_LN
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in */recovering) kill -KILL "$PPID" ;; esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln" || return 1
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_eq "${op##*/}" "$(cat "$store/recovering")" "reserved checkout" || return 1
    assert_not_exists "$op/intent" "interrupted before intent" || return 1
    assert_eq c "$(cat "$REPO/code/c.txt")" "no effect before intent" || return 1
    assert_eq 0 "$(_run_change game | jq -r .exit)" "resume reserved restore" || return 1
    assert_eq saved "$(cat "$REPO/code/c.txt")" "reserved file restored" || return 1
    assert_not_exists "$store/recovering" "release reservation" || return 1
)

run_test test_request_reserved_restore

_restore_conversion() (
    _recovery_setup || return 1
    local path=code/c.txt out
    printf 'first\n$Id$\n' > "$REPO/$path"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/$path"
    case "$1" in
        auto) echo '* text=auto' > "$REPO/.gitattributes"
            git -C "$REPO" config core.eol crlf || return 1 ;;
        minus) echo '* -filter' > "$REPO/.gitattributes" ;;
        unspecified) printf '* filter=lfs\n*.txt !filter\n' > "$REPO/.gitattributes" ;;
        binary) echo '*.txt -text' > "$REPO/.gitattributes"
            git -C "$REPO" config core.autocrlf true || return 1 ;;
        crlf) echo '*.txt eol=crlf' > "$REPO/.gitattributes" ;;
        ident) echo '*.txt ident' > "$REPO/.gitattributes" ;;
        encoding) echo '*.txt working-tree-encoding=UTF-16LE' > "$REPO/.gitattributes" ;;
        autocrlf) git -C "$REPO" config core.autocrlf true || return 1 ;;
        lfs) echo '*.txt filter=lfs' > "$REPO/.git/info/attributes" ;;
    esac
    if [ "$1" != lfs ]; then
        git -C "$REPO" cat-file --filters "$oid:$path" > "$TEST_TMPDIR/expected" || return 1
        if [ "$1" = auto ]; then
            printf 'first\r\n$Id$\r\n' | cmp - "$TEST_TMPDIR/expected" || return 1
        fi
    fi
    _recover_cli restore >/dev/null || return 1
    out=$(_run_change game) || return 1
    if [ "$1" = lfs ]; then
        assert_eq 1 "$(jq -r .exit <<< "$out")" "refuse LFS driver" || return 1
        assert_eq "cannot restore code/c.txt: filter=lfs" "$(jq -r .diagnostic <<< "$out")" "name LFS driver" || return 1
        assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "keep filtered snapshot" || return 1
        assert_eq c "$(cat "$REPO/$path")" "keep working file" || return 1
    else
        assert_eq 0 "$(jq -r .exit <<< "$out")" "$1 restore" || return 1
        cmp "$TEST_TMPDIR/expected" "$REPO/$path" || return 1
    fi
)

test_restore_auto() { _restore_conversion auto; }
test_restore_minus_filter() { _restore_conversion minus; }
test_restore_unspecified_filter() { _restore_conversion unspecified; }
run_test test_restore_minus_filter
run_test test_restore_unspecified_filter
test_restore_binary() { _restore_conversion binary; }
test_restore_crlf() { _restore_conversion crlf; }
test_restore_ident() { _restore_conversion ident; }
test_restore_encoding() { _restore_conversion encoding; }
test_restore_autocrlf() { _restore_conversion autocrlf; }
test_restore_lfs() { _restore_conversion lfs; }

run_test test_restore_auto
run_test test_restore_binary
run_test test_restore_crlf
run_test test_restore_ident
run_test test_restore_encoding
run_test test_restore_autocrlf
run_test test_restore_lfs

test_restore_pointer() (
    _recovery_setup || return 1
    local out
    echo saved > "$REPO/code/c.txt"
    printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%064d\nsize 12\n' 0 > "$REPO/code/z"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    unlink "$REPO/code/z" || return 1
    _recover_cli restore >/dev/null || return 1
    out=$(_run_change game) || return 1
    assert_eq 1 "$(jq -r .exit <<< "$out")" "refuse unresolved pointer" || return 1
    assert_eq "cannot restore an unresolved LFS pointer" "$(jq -r .diagnostic <<< "$out")" "pointer diagnostic" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "keep pointer snapshot" || return 1
    assert_eq c "$(cat "$REPO/code/c.txt")" "no partial restore" || return 1
    assert_not_exists "$journal/$CS_FENCE_GENERATION.1/blob.0" "check whole batch before staging" || return 1
)

run_test test_restore_pointer

test_restore_review() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" out rc=0 diagnostic
    echo saved > "$REPO/code/c.txt"
    echo second > "$REPO/code/d.txt"
    echo third > "$REPO/code/e.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    unlink "$REPO/code/d.txt" && unlink "$REPO/code/e.txt" || return 1
    _recover_cli restore >/dev/null || return 1
    # Interrupt the real rename after the second file lands, before its marker moves.
    cat > "$HOME/InterruptRestore.pm" <<'PERL'
*CORE::GLOBAL::rename = sub {
    CORE::rename($_[0],$_[1]) or return 0;
    kill "KILL",$$ if $_[1] eq "d.txt";
    return 1;
};
1;
PERL
    cat > "$TEST_TMPDIR/pm/sandbox-exec" <<'SH'
#!/bin/sh
shift 2
if [ "$1" = perl ]; then shift; exec perl -I"$HOME" -MInterruptRestore "$@"; fi
exec "$@"
SH
    out=$(_run_change game 2>&1) || rc=$?
    assert_eq 1 "$rc" "interrupted during apply ($out)" || return 1
    assert_file_exists "$op/applying.1" "second rename unverified" || return 1
    assert_eq second "$(cat "$REPO/code/d.txt")" "second file landed" || return 1
    diagnostic=$(_run_change game 2>&1) && return 1
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CS_FENCE_CLAIM CS_FENCE_GENERATION CS_FENCE_TOP CS_FENCE_WRITES
    _expect_runner_refusal "Error: interrupted recovery in checkout $(_claim_identity "$REPO") requires review" _parallel_close game abandoned || return 1
    assert_not_exists "$op/receipt" "close must not cancel a partially applied restore" || return 1
    : > "$TEST_TMPDIR/named"
    _commit_paths --job studio/art --accept-head
    assert_eq 1 "$RC" "peer cannot review restore" || return 1
    _commit_paths --job studio/game --accept-head
    assert_eq 0 "$RC" "review interrupted restore: $ERR" || return 1
    assert_eq "cs -commit-paths --job studio/game --accept-head" "$(grep -Fx 'cs -commit-paths --job studio/game --accept-head' <<< "$diagnostic")" "restore review command" || return 1
    out=$(_game_request -request-status) || return 1
    assert_eq "reviewed-uncertain:$base" "$(jq -r '.state+":"+.head' <<< "$out")" "reviewed HEAD" || return 1
    assert_eq '[["code/c.txt"],["code/d.txt"],["code/e.txt"]]' "$(jq -c '[.applied,.unverified,.remaining]' <<< "$out")" "reviewed file lists" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "keep reviewed snapshot" || return 1
    assert_not_exists "$REPO/code/e.txt" "review does not finish restore" || return 1
    assert_not_exists "$(_receipt_store)/recovering" "release reviewed restore" || return 1
    echo peer > "$REPO/art/a.txt"
    _queue_change art art/a.txt 1 || return 1
    assert_eq 0 "$(_run_change art | jq -r .exit)" "publish after restore review" || return 1
)

run_test test_restore_review

_large_restore() (
    [ -x /usr/bin/sandbox-exec ] || return 77
    _recovery_setup || return 1
    unlink "$TEST_TMPDIR/pm/sandbox-exec" || return 1
    local out
    perl -e 'for (1..$ARGV[1]) {open my $f,">","$ARGV[0]/item-$_" or die; print $f "$_\n"}' "$REPO/code" "$1" || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    perl -e 'unlink glob "$ARGV[0]/item-*"' "$REPO/code"
    _recover_cli restore >/dev/null || return 1
    out=$(_run_change game) || return 1
    assert_eq 0 "$(jq -r .exit <<< "$out")" "$1 literal restores: $(jq -r .diagnostic <<< "$out")" || return 1
    perl -e 'for (1..$ARGV[1]) {open my $f,"<","$ARGV[0]/item-$_" or die; die unless <$f> eq "$_\n"}' "$REPO/code" "$1" || return 1
)
test_restore_1500() { _large_restore 1500; }
test_restore_5000() { _large_restore 5000; }
run_test test_restore_1500
run_test test_restore_5000

# Stop at a durable boundary without a second callback from game.
_interrupted_recovery() (
    local action=$1 boundary=$2 via=$3 rc=0 out
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1"
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli "$action" >/dev/null || return 1
    export REAL_LN STOP_AT="$boundary"
    REAL_LN=$(type -P ln)
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
case "$STOP_AT:$3" in
    gone:*/recovered) exit 1 ;;
esac
"$REAL_LN" "$@" || exit 1
case "$STOP_AT:$3" in intent:*/intent) exit 1 ;; esac
SH
    cat > "$TEST_TMPDIR/pm/git" <<SH
#!/bin/sh
case "$boundary:\$*" in present:*" update-ref -d "*) exit 1 ;; esac
exec "$(type -P git)" "\$@"
SH
    chmod +x "$TEST_TMPDIR/pm/ln" "$TEST_TMPDIR/pm/git"
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/ln" && unlink "$TEST_TMPDIR/pm/git" || return 1
    assert_file_exists "$op/intent" "interrupted with intent" || return 1
    assert_not_exists "$op/receipt" "no answer yet" || return 1
    if [ "$boundary" = gone ]; then
        assert_eq "" "$(git -C "$REPO" for-each-ref "$shadow")" "already deleted" || return 1
    else
        assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "ref still present" || return 1
    fi
    if [ "$via" = missing ]; then mv "$REPO/.cs/local/job/requests" "$TEST_TMPDIR/removed" || return 1; fi
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CS_FENCE_CLAIM CS_FENCE_GENERATION CS_FENCE_TOP CS_FENCE_WRITES
    case "$via" in
        abandoned|failed)
            out=$(_parallel_close game "$via" 2>&1) || rc=$?
            assert_eq 0 "$rc" "$action $boundary close $via: $out" || return 1 ;;
        review)
            : > "$TEST_TMPDIR/named"
            _commit_paths --job studio/game --accept-head
            assert_eq 0 "$RC" "settle discard on review: $ERR" || return 1 ;;
        changed)
            echo later > "$REPO/code/c.txt"
            _run_change game >/dev/null 2>&1 && return 1
            assert_not_exists "$op/receipt" "changed destination needs review" || return 1
            assert_file_exists "$(_receipt_store)/recovering" "retain changed recovery" || return 1
            return 0 ;;
    esac
    echo peer > "$REPO/art/a.txt"
    _queue_change art art/a.txt 1 || return 1
    out=$(_run_change art 2>&1) || rc=$?
    assert_eq 0 "$rc" "peer after $action $boundary: $out" || return 1
    assert_eq 0 "$(jq -r .exit <<< "$out")" "peer published" || return 1
    assert_not_exists "$(_receipt_store)/recovering" "settlement releases checkout" || return 1
    if [ "$boundary" = intent ]; then
        assert_eq 1 "$(jq -r .exit "$op/receipt")" "discard had no effect" || return 1
        assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "do not retry deletion" || return 1
    else
        assert_eq 0 "$(jq -r .exit "$op/receipt")" "seal completed effect" || return 1
        assert_eq "" "$(git -C "$REPO" for-each-ref "$shadow")" "completed ref removed" || return 1
    fi
)
test_close_discard_intent() { _interrupted_recovery discard intent abandoned; }
test_close_discard_deleted() { _interrupted_recovery discard gone failed; }
test_review_discard_intent() { _interrupted_recovery discard intent review; }
test_review_discard_deleted() { _interrupted_recovery discard gone review; }
test_peer_discard_intent() { _interrupted_recovery discard intent peer; }
test_peer_discard_deleted() { _interrupted_recovery discard gone peer; }
test_peer_restore_present() { _interrupted_recovery restore present peer; }
test_peer_restore_deleted() { _interrupted_recovery restore gone peer; }
test_peer_restore_changed() { _interrupted_recovery restore present changed; }

run_test test_close_discard_intent
run_test test_close_discard_deleted
run_test test_review_discard_intent
run_test test_review_discard_deleted
run_test test_peer_discard_intent
run_test test_peer_discard_deleted
run_test test_peer_restore_present
run_test test_peer_restore_deleted
run_test test_peer_restore_changed

test_restore_stopped_stage() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" out
    mkdir -p "$REPO/code/newdir/child"
    echo saved > "$REPO/code/newdir/child/file"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    unlink "$REPO/code/newdir/child/file"
    rmdir "$REPO/code/newdir/child" "$REPO/code/newdir"
    _recover_cli restore >/dev/null || return 1
    cat > "$HOME/StopStage.pm" <<'PERL'
*CORE::GLOBAL::chmod = sub { exit 143 };
1;
PERL
    cat > "$TEST_TMPDIR/pm/sandbox-exec" <<'SH'
#!/bin/sh
shift 2
if [ "$1" = perl ] && [ ! -e "$HOME/stopped" ]; then
    : > "$HOME/stopped"
    shift
    exec perl -I"$HOME" -MStopStage "$@"
fi
exec "$@"
SH
    _run_change game >/dev/null 2>&1 || :
    assert_file_exists "$HOME/stopped" "stopped while staging" || return 1
    assert_not_exists "$REPO/code/newdir" "remove staged file and empty parents" || return 1
    assert_not_exists "$op/receipt" "retryable before any marker" || return 1
    out=$(_run_change game) || return 1
    assert_eq 0 "$(jq -r .exit <<< "$out")" "same operation retries" || return 1
    assert_eq saved "$(cat "$REPO/code/newdir/child/file")" "retry installed the file" || return 1
)
run_test test_restore_stopped_stage

test_restore_encoding_warning() (
    _recovery_setup || return 1
    local path=code/c.txt out warning
    printf 'bad utf8: \377\n' > "$REPO/$path"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add "$path" || return 1
    _snapshot_request || return 1
    echo c > "$REPO/$path"
    echo '*.txt working-tree-encoding=UTF-16' > "$REPO/.gitattributes"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" checkout-index --prefix="$TEST_TMPDIR/oracle/" -- "$path" 2>"$TEST_TMPDIR/oracle.err" || return 1
    warning=$(grep 'error: failed to encode' "$TEST_TMPDIR/oracle.err") || return 1
    _recover_cli restore >/dev/null || return 1
    out=$(_run_change game 2>"$TEST_TMPDIR/actual.err") || return 1
    assert_eq 0 "$(jq -r .exit <<< "$out")" "Git fallback completes" || return 1
    cmp "$TEST_TMPDIR/oracle/$path" "$REPO/$path" || return 1
    assert_eq "$warning" "$(jq -r .diagnostic <<< "$out")" "receipt carries Git encoding error" || return 1
    assert_eq "$warning" "$(cat "$TEST_TMPDIR/actual.err")" "stderr carries Git encoding error" || return 1
    assert_eq "$out" "$(_game_request -request-status)" "warning survives receipt lookup" || return 1
    assert_eq "" "$(git -C "$REPO" for-each-ref "$shadow")" "fallback completes restore" || return 1
)
run_test test_restore_encoding_warning

test_restore_conversion_edit() (
    _recovery_setup || return 1
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    cat > "$TEST_TMPDIR/pm/git" <<SH
#!/bin/sh
case " \$* " in *" checkout-index "*) echo edited > "$REPO/code/c.txt" ;; esac
exec "$(type -P git)" "\$@"
SH
    chmod +x "$TEST_TMPDIR/pm/git"
    local out
    out=$(_run_change game) || return 1
    assert_eq edited "$(cat "$REPO/code/c.txt")" "preserve edit during conversion" || return 1
    assert_eq 1 "$(jq .exit <<< "$out")" "refuse changed baseline" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "retain snapshot after edit" || return 1
)

test_peer_restore_no_transport() { _interrupted_recovery restore present missing; }

_review_second_batch() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" warning
    printf 'bad utf8: \377\n' > "$REPO/code/c.txt"
    perl -e 'for(1..512){open my $f,">","$ARGV[0]/z$_" or die;print $f "saved\n"}' "$REPO/code" || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    perl -e 'unlink glob "$ARGV[0]/z*"' "$REPO/code"
    echo '*.txt working-tree-encoding=UTF-16' > "$REPO/.gitattributes"
    _recover_cli restore >/dev/null || return 1
    cat > "$TEST_TMPDIR/pm/sandbox-exec" <<'SH'
#!/bin/sh
case "$2:$3" in */restore.512.sb:perl) exit 143 ;; esac
shift 2
exec "$@"
SH
    _run_change game >/dev/null 2>&1 || :
    assert_file_exists "$op/applied.511" "first batch applied" || return 1
    assert_not_exists "$op/applied.512" "second batch interrupted" || return 1
    warning=$(grep 'error: failed to encode' "$op/encoding") || return 1
    if [ "$1" = missing ]; then
        mv "$REPO/.cs/local/job/requests" "$TEST_TMPDIR/removed" || return 1
    fi
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CS_FENCE_CLAIM CS_FENCE_GENERATION CS_FENCE_TOP CS_FENCE_WRITES
    : > "$TEST_TMPDIR/named"
    _commit_paths --job studio/game --accept-head
    assert_eq 0 "$RC" "owner review $1: $ERR" || return 1
    assert_eq reviewed-uncertain "$(jq -r .state "$op/receipt")" "reviewed partial restore" || return 1
    assert_eq "$warning" "$(jq -r .diagnostic "$op/receipt")" "review carries fallback diagnostic" || return 1
    assert_not_exists "$(_receipt_store)/recovering" "release reviewed checkout" || return 1
)
test_review_no_transport() { _review_second_batch missing; }
test_review_batch_encoding() { _review_second_batch present; }

run_test test_restore_conversion_edit
run_test test_peer_restore_no_transport
run_test test_review_no_transport
run_test test_review_batch_encoding

# Stop at the first journal write after creation, before the identity lands.
_interrupted_create() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" path=code/c.txt entry close=failed out pass
    entry="code/.restore.${op##*/}.0"
    if [ "$1" = directory ]; then
        entry=code/new
        path="$entry/file"
        mkdir "$REPO/$entry" || return 1
        close=abandoned
    fi
    echo saved > "$REPO/$path"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    if [ "$1" = directory ]; then
        unlink "$REPO/$path" && rmdir "$REPO/$entry" || return 1
    else
        echo c > "$REPO/$path"
    fi
    _recover_cli restore >/dev/null || return 1
    export GAP_ENTRY="$REPO/$entry"
    cat > "$HOME/StopCreate.pm" <<'PERL'
*CORE::GLOBAL::syswrite = sub {
    exit 143 if -e $ENV{GAP_ENTRY};
    return CORE::syswrite($_[0],$_[1]);
};
1;
PERL
    cat > "$TEST_TMPDIR/pm/sandbox-exec" <<'SH'
#!/bin/sh
shift 2
if [ "$1" = perl ] && [ ! -e "$HOME/stopped" ]; then
    : > "$HOME/stopped"
    shift
    exec perl -I"$HOME" -MStopCreate "$@"
fi
exec "$@"
SH
    _run_change game >/dev/null 2>&1 || :
    [ -e "$GAP_ENTRY" ] || { echo "FAIL: create interruption missed $entry"; return 1; }
    assert_file_exists "$op/staging.0" "retain $1 intent without identity" || return 1
    if [ "$1" = absent ]; then
        unlink "$GAP_ENTRY" || return 1
        out=$(_run_change game) || return 1
        assert_eq 0 "$(jq -r .exit <<< "$out")" "absent stage permits retry" || return 1
        assert_eq saved "$(cat "$REPO/$path")" "retry installed destination" || return 1
        assert_eq "$out" "$(_run_change game)" "same completion after retry" || return 1
        return 0
    fi
    for pass in 1 2; do
        _run_change game >/dev/null 2>&1 && return 1
        out=$(_game_request -request-status) || return 1
        assert_eq "uncertain:$entry" "$(jq -r '.state+":"+(.unidentified|join(","))' <<< "$out")" "listing after settlement $pass" || return 1
        [ -e "$GAP_ENTRY" ] || return 1
    done
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CS_FENCE_CLAIM CS_FENCE_GENERATION CS_FENCE_TOP CS_FENCE_WRITES
    _expect_runner_refusal "Error: interrupted recovery in checkout $(_claim_identity "$REPO") requires review" _parallel_close game "$close" || return 1
    assert_file_exists "$(_receipt_store)/recovering" "owner close keeps reservation" || return 1
    assert_not_exists "$op/receipt" "no cancellation" || return 1
    : > "$TEST_TMPDIR/named"
    _commit_paths --job studio/game --accept-head
    assert_eq 0 "$RC" "review $1: $ERR" || return 1
    out=$(_game_request -request-status) || return 1
    assert_eq "reviewed-uncertain:$entry" "$(jq -r '.state+":"+(.unidentified|join(","))' <<< "$out")" "review names unidentified entry" || return 1
    assert_eq "$out" "$(_game_request -request-status)" "stable reviewed receipt" || return 1
    assert_not_exists "$(_receipt_store)/recovering" "review releases checkout" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "keep snapshot" || return 1
    [ -e "$GAP_ENTRY" ] || return 1
)
test_create_stage_gap() { _interrupted_create file; }
test_create_directory_gap() { _interrupted_create directory; }
test_create_gap_absent() { _interrupted_create absent; }

_bad_restore_ranges() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.1" rc=0
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli restore >/dev/null || return 1
    export REAL_LN RANGE_CASE="$1"
    REAL_LN=$(type -P ln) || return 1
    cat > "$TEST_TMPDIR/pm/ln" <<'SH'
#!/bin/sh
"$REAL_LN" "$@" || exit 1
case "$3" in
    */intent)
        if [ "$RANGE_CASE" = missing ]; then
            unlink "${3%/*}/batches"
            exit 1
        fi
        printf '0 0\n0 0\n' > "${3%/*}/batches" ;;
esac
SH
    chmod +x "$TEST_TMPDIR/pm/ln"
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/ln" || return 1
    assert_file_exists "$op/intent" "retained intent" || return 1
    assert_eq c "$(cat "$REPO/code/c.txt")" "validate all $1 ranges before apply" || return 1
    _run_change game >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "refuse settlement with $1 batches" || return 1
    assert_eq c "$(cat "$REPO/code/c.txt")" "no replay writes" || return 1
    assert_file_exists "$(_receipt_store)/recovering" "retain reservation" || return 1
    assert_not_exists "$op/receipt" "no completion" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "retain ref" || return 1
)
test_missing_restore_ranges() { _bad_restore_ranges missing; }
test_malformed_restore_ranges() { _bad_restore_ranges malformed; }

run_test test_create_stage_gap
run_test test_create_directory_gap
run_test test_create_gap_absent
run_test test_missing_restore_ranges
run_test test_malformed_restore_ranges

# Retiring sequence 1 must not block settlement of an accepted restore 2
# when the member loses its transport folder.
test_owner_restore_no_transport() (
    _recovery_setup || return 1
    local op="$journal/$CS_FENCE_GENERATION.2" slot="$REPO/.cs/local/job/requests"
    local target out rc
    echo saved > "$REPO/code/c.txt"
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" read-tree HEAD || return 1
    GIT_INDEX_FILE="$TEST_TMPDIR/other" git -C "$REPO" add code || return 1
    _snapshot_request || return 1
    echo c > "$REPO/code/c.txt"
    _recover_cli discard >/dev/null || return 1
    _run_change game | jq -e '.exit==0' >/dev/null || return 1
    _run_change game ack 1 || return 1
    _snapshot_request || return 1
    _recover_cli restore >/dev/null || return 1
    cat > "$TEST_TMPDIR/pm/git" <<SH
#!/bin/sh
case "\$*" in *" update-ref -d "*) exit 1 ;; esac
exec "$(type -P git)" "\$@"
SH
    chmod +x "$TEST_TMPDIR/pm/git"
    _run_change game >/dev/null 2>&1 || :
    unlink "$TEST_TMPDIR/pm/git" || return 1
    assert_file_exists "$op/applied.0" "restore 2 applied" || return 1
    assert_not_exists "$op/receipt" "restore 2 interrupted" || return 1
    assert_eq "$oid" "$(git -C "$REPO" rev-parse "$shadow")" "snapshot still present" || return 1
    mv "$slot" "$TEST_TMPDIR/removed" || return 1
    for target in removed dangling; do
        ln -s "$TEST_TMPDIR/$target" "$slot" || return 1
        rc=0
        out=$(_run_change game 2>&1) || rc=$?
        assert_eq 1 "$rc" "refuse $target link" || return 1
        assert_output_contains "$out" "cannot retire acknowledged slot" "reject linked transport" || return 1
        assert_not_exists "$op/receipt" "link cannot authorize settlement" || return 1
        unlink "$slot" || return 1
    done
    local job="${slot%/*}"
    mv "$job" "$TEST_TMPDIR/job" || return 1
    for target in job dangling missing; do
        if [ "$target" != missing ]; then
            ln -s "$TEST_TMPDIR/$target" "$job" || return 1
        fi
        rc=0
        out=$(_run_change game 2>&1) || rc=$?
        assert_eq 1 "$rc" "refuse invalid requests parent ($target)" || return 1
        assert_output_contains "$out" "cannot retire acknowledged slot" "reject invalid parent" || return 1
        assert_not_exists "$op/receipt" "invalid parent cannot authorize settlement" || return 1
        assert_file_exists "$(_receipt_store)/recovering" "invalid parent keeps checkout held" || return 1
        if [ "$target" != missing ]; then
            unlink "$job" || return 1
        fi
    done
    mv "$TEST_TMPDIR/job" "$job" || return 1
    rc=0
    out=$(_run_change game 2>&1) || rc=$?
    assert_eq 0 "$rc" "owner settles restore 2 without transport: $out" || return 1
    assert_eq "completed:0:$CS_FENCE_GENERATION.2" "$(jq -r '[.state,.exit,.operation]|join(":")' <<< "$out")" "completion for restore 2" || return 1
    assert_eq saved "$(cat "$REPO/code/c.txt")" "restored bytes kept" || return 1
    assert_eq "" "$(git -C "$REPO" for-each-ref "$shadow")" "completed ref removed" || return 1
    assert_not_exists "$(_receipt_store)/recovering" "checkout released" || return 1
    assert_eq "$out" "$(_run_change game)" "owner repeats the same receipt" || return 1
    assert_not_exists "$slot" "transport stays absent" || return 1
)
run_test test_owner_restore_no_transport

report_results
