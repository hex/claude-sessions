#!/usr/bin/env bash
# ABOUTME: Tests that cs helpers hand the C locale to the command that needs it, never to the shell,
# ABOUTME: and that each one prints the same exact bytes under every bash present.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
LIB="$SCRIPT_DIR/../lib"

setup() {
    TEST_TMPDIR="$(mktemp -d)"
}
teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
}

# Each helper below runs in a forked copy of the shell (a pipeline or a
# command substitution), and a bash linked against libintl can die when it
# changes its own locale there. Runs the shell code in $2 with bash $1, under
# a UTF-8 locale when this machine has one so a helper that drops its C
# locale prints something else, with the lib fragments sourced and set -x on.
# Prints what the code printed; the trace lands in $TEST_TMPDIR/trace.
_traced() {  # bash, shell code, args...
    local b="$1" code="$2" utf8
    shift 2
    utf8="$(utf8_locale)"
    env -i PATH="$PATH" HOME="$TEST_TMPDIR" ${utf8:+"LC_ALL=$utf8"} "$b" -c '
        lib="$1"; shift
        source "$lib/02-shared.sh"; source "$lib/30-worktree.sh"; source "$lib/40-state.sh"
        source "$lib/54-commit-paths.sh"; source "$lib/65-sessions.sh"
        set -x
        '"$code" x "$LIB" "$@" 2>"$TEST_TMPDIR/trace"
}

# Asserts the trace of the last _traced run holds no locale assignment the
# shell made to itself.
_assert_no_shell_locale() {  # bash, helper name
    assert_eq "" "$(shell_locale_assignments "$TEST_TMPDIR/trace")" \
        "$1 must not assign its own locale inside $2" || return 1
}

# The complaint keeps printable ASCII only: each byte of the two-byte é and
# the control byte become "?". The "fatal:" line wins over the trace line.
test_git_complaint_keeps_printable_bytes_only() {
    local b out
    for b in $(every_bash); do
        out="$(_traced "$b" '_cs_git_complaint "$1"' "$(printf 'trace: one\nfatal: caf\303\251 \001x')")"
        assert_eq "fatal: caf?? ?x" "$out" "$b: the complaint, byte for byte" || return 1
        _assert_no_shell_locale "$b" _cs_git_complaint || return 1
    done
}

# The file name and the commit message keep only plain path characters: the
# space and each byte of é become "_".
test_untrack_notice_keeps_plain_path_bytes_only() {
    local b out
    for b in $(every_bash); do
        out="$(_traced "$b" 'cs_untrack_notice "$1" /top "$2"' "$(printf 'caf\303\251/a b')" 's*x')"
        assert_eq "caf__/a_b is tracked in git (per-actor state must stay local). Fix with: git -C /top --literal-pathspecs rm -r --cached -- s\\*x && git -C /top commit -m 'stop tracking s_x'" \
            "$out" "$b: the notice, byte for byte" || return 1
        _assert_no_shell_locale "$b" cs_untrack_notice || return 1
    done
}

# A .cs/private that leads to the session itself is named with no command,
# and the tracked file it reports keeps only plain path characters.
test_tracked_files_notice_names_a_link_to_the_session_in_plain_bytes() {
    local s="$TEST_TMPDIR/s" b out
    mkdir -p "$s/.cs"
    git -C "$s" init -q
    ln -s .. "$s/.cs/private"
    printf 'x\n' > "$s/$(printf 'caf\303\251')"
    git -C "$s" add "$(printf 'caf\303\251')"
    for b in $(every_bash); do
        out="$(_traced "$b" 'cs_tracked_files_notice "$1" "$2"' "$s/.cs/private" "$s")"
        assert_eq ".cs/private leads to a directory that holds this session's own files, where git tracks caf__ (per-actor state must stay local). Make .cs/private a directory of its own." \
            "$out" "$b: the notice, byte for byte" || return 1
        _assert_no_shell_locale "$b" cs_tracked_files_notice || return 1
    done
}

# Every untracked name but cs's own, one a line in git's byte order: a
# newline inside a name is written "\n", and a multibyte name passes through
# whole. The names git ignores are listed apart, the same way.
test_worktree_untracked_at_risk_lists_names_as_bytes() {
    local w="$TEST_TMPDIR/w" b out
    mkdir -p "$w/.cs/local"
    git -C "$w" init -q
    # An ignored-mode worktree: every untracked file under .cs/ is cs's own.
    printf 'cs_mode: ignored\n' > "$w/.cs/local/state"
    printf '*.log\n' > "$w/.gitignore"
    : > "$w/.cs/x"
    : > "$w/a.log"
    : > "$w/keep"
    : > "$w/$(printf 'caf\303\251')"
    : > "$w/$(printf 'na\nme')"
    for b in $(every_bash); do
        out="$(_traced "$b" '_worktree_untracked_at_risk "$1"' "$w")"
        assert_eq "$(printf '.gitignore\ncaf\303\251\nkeep\nna\\nme')" "$out" \
            "$b: the names at risk, byte for byte" || return 1
        _assert_no_shell_locale "$b" _worktree_untracked_at_risk || return 1
        out="$(_traced "$b" '_worktree_others "$1" --ignored' "$w")"
        assert_eq "a.log" "$out" "$b: the ignored names, byte for byte" || return 1
        _assert_no_shell_locale "$b" _worktree_others || return 1
    done
}

# The listing of what git does not track but cs's own, its entries in
# C-locale byte order: uppercase before "_" before lowercase.
test_worktree_untracked_entries_sorts_in_byte_order() {
    local d="$TEST_TMPDIR/d" b out
    mkdir -p "$d/.cs/local"
    git -C "$d" init -q
    # An ignored-mode worktree: every file under .cs/ is cs's own.
    printf 'cs_mode: ignored\n' > "$d/.cs/local/state"
    : > "$d/.cs/y"
    : > "$d/B"
    : > "$d/_x"
    : > "$d/a"
    for b in $(every_bash); do
        out="$(_traced "$b" '_untracked_listing "$1" "$(_worktree_untracked_paths "$1")"' "$d")"
        assert_eq "3 files
    B
    _x
    a" "$out" "$b: the entries, byte for byte" || return 1
        _assert_no_shell_locale "$b" _untracked_listing || return 1
    done
}

# A path lies under a regenerable directory when a directory above its own
# name has a regenerable name, a multibyte name above it included; a file
# named like one is not under it.
test_regenerable_filter_reads_paths_as_bytes() {
    local b out
    for b in $(every_bash); do
        out="$(_traced "$b" 'printf "%s\n" "$@" | _regenerable_filter regenerable' \
            node_modules/a.js "$(printf 'caf\303\251')/node_modules/x" src/.env a/__pycache__/b.pyc node_modules)"
        assert_eq "$(printf 'node_modules/a.js\ncaf\303\251/node_modules/x\na/__pycache__/b.pyc')" "$out" \
            "$b: the regenerable paths, byte for byte" || return 1
        _assert_no_shell_locale "$b" _regenerable_filter || return 1
        out="$(_traced "$b" 'printf "%s\n" "$@" | _regenerable_filter other' \
            node_modules/a.js "$(printf 'caf\303\251')/node_modules/x" src/.env a/__pycache__/b.pyc node_modules)"
        assert_eq "$(printf 'src/.env\nnode_modules')" "$out" "$b: the other paths, byte for byte" || return 1
        _assert_no_shell_locale "$b" _regenerable_filter || return 1
    done
}

# A trash call's budget counts bytes: under a 14-byte budget, the entry
# café (5 bytes, 9 with the directory and its end) goes alone, and the next
# two (6 and 5 bytes) share a call. An awk that counted characters (gawk in
# a UTF-8 locale) would give café 8 and put it in a call with ab.
test_retire_trash_call_sizes_count_bytes() {
    local b out
    for b in $(every_bash); do
        out="$(_traced "$b" 'CS_TRASH_CALL_BYTES=14; printf "1\t%s\n" "$@" | _retire_trash_call_sizes /d/' \
            "$(printf 'caf\303\251')" ab x)"
        assert_eq "1
2" "$out" "$b: the calls' sizes" || return 1
        _assert_no_shell_locale "$b" _retire_trash_call_sizes || return 1
    done
}

# A nested repository is counted one file per NUL, whatever its names hold:
# the listing input names the tracked paths, the nested repository's count,
# then the paths at risk.
test_untracked_listing_input_counts_a_nested_repository_by_bytes() {
    local w="$TEST_TMPDIR/w" b out
    mkdir -p "$w/dep"
    git -C "$w" init -q
    : > "$w/t"
    git -C "$w" add t
    : > "$w/dep/a"
    : > "$w/dep/$(printf 'caf\303\251')"
    : > "$w/dep/$(printf 'na\nme')"
    for b in $(every_bash); do
        out="$(_traced "$b" '_untracked_listing_input "$1" "dep/"' "$w")"
        assert_eq "$(printf 't\n\n3\tdep/\n\ndep/')" "$out" "$b: the listing input, byte for byte" || return 1
        _assert_no_shell_locale "$b" _untracked_listing_input || return 1
    done
}

# The branches cs -commit-paths reads before and after a commit are listed in
# C-locale byte order (uppercase before "_" before lowercase), and joined in
# that order: a branch on one side only gets "-" on the other.
test_commit_paths_lists_and_joins_branches_in_byte_order() {
    local r="$TEST_TMPDIR/r" b out sha
    git -C "$TEST_TMPDIR" init -q r
    git -C "$r" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m one
    sha=$(git -C "$r" rev-parse HEAD)
    git -C "$r" branch -q a
    git -C "$r" branch -q B
    git -C "$r" branch -q _x
    git -C "$r" checkout -q --detach
    git -C "$r" for-each-ref --format='%(refname:short)' refs/heads | grep -v -x -e a -e B -e _x \
        | while IFS= read -r ref; do git -C "$r" branch -q -D "$ref"; done
    printf 'refs/heads/B 1\nrefs/heads/a 2\n' > "$TEST_TMPDIR/before"
    printf 'refs/heads/_x 3\nrefs/heads/a 4\n' > "$TEST_TMPDIR/after"
    for b in $(every_bash); do
        out="$(cd "$r" && _traced "$b" '_commit_paths_branches "$1" && cat "$1"' "$TEST_TMPDIR/branches")"
        assert_eq "refs/heads/B $sha
refs/heads/_x $sha
refs/heads/a $sha" "$out" "$b: the branches, in byte order" || return 1
        _assert_no_shell_locale "$b" _commit_paths_branches || return 1
        out="$(_traced "$b" '_commit_paths_branch_changes "$1" "$2"' "$TEST_TMPDIR/before" "$TEST_TMPDIR/after")"
        assert_eq "refs/heads/B 1 -
refs/heads/_x - 3
refs/heads/a 2 4" "$out" "$b: the branch changes, byte for byte" || return 1
        _assert_no_shell_locale "$b" _commit_paths_branch_changes || return 1
    done
}

# The set operations of cs -commit-paths sort NUL-ended names as bytes: what
# is in one list and not the other, and the paths whose records differ, come
# out in byte order, a multibyte name after the ASCII ones.
test_commit_paths_set_operations_sort_names_as_bytes() {
    local b out
    printf '%s\0' B "$(printf 'caf\303\251')" _x a > "$TEST_TMPDIR/one"
    printf '%s\0' _x > "$TEST_TMPDIR/two"
    printf '%s\0' "w 1	B" "w 1	a" > "$TEST_TMPDIR/rec1"
    printf '%s\0' "w 1	B" "w 2	a" "w 3	C" > "$TEST_TMPDIR/rec2"
    for b in $(every_bash); do
        out="$(_traced "$b" '_commit_paths_scratch="$3"; _commit_paths_minus "$1" "$2" | tr "\0" "\n"' \
            "$TEST_TMPDIR/one" "$TEST_TMPDIR/two" "$TEST_TMPDIR")"
        assert_eq "$(printf 'B\na\ncaf\303\251')" "$out" "$b: the names only in the first list, byte for byte" || return 1
        _assert_no_shell_locale "$b" _commit_paths_minus || return 1
        out="$(_traced "$b" '_commit_paths_scratch="$3"; _commit_paths_records_differ "$1" "$2" | tr "\0" "\n"' \
            "$TEST_TMPDIR/rec1" "$TEST_TMPDIR/rec2" "$TEST_TMPDIR")"
        assert_eq "$(printf 'C\na')" "$out" "$b: the paths whose records differ, byte for byte" || return 1
        _assert_no_shell_locale "$b" _commit_paths_records_differ || return 1
    done
}

echo ""
echo "Shell locale tests"
echo "=================="
echo ""

run_test test_git_complaint_keeps_printable_bytes_only
run_test test_untrack_notice_keeps_plain_path_bytes_only
run_test test_tracked_files_notice_names_a_link_to_the_session_in_plain_bytes
run_test test_worktree_untracked_at_risk_lists_names_as_bytes
run_test test_worktree_untracked_entries_sorts_in_byte_order
run_test test_regenerable_filter_reads_paths_as_bytes
run_test test_retire_trash_call_sizes_count_bytes
run_test test_untracked_listing_input_counts_a_nested_repository_by_bytes
run_test test_commit_paths_lists_and_joins_branches_in_byte_order
run_test test_commit_paths_set_operations_sort_names_as_bytes

report_results
