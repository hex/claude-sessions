#!/usr/bin/env bash
# ABOUTME: Tests for who writes in a checkout: the checkout key, a job's claim on it,
# ABOUTME: and the running sessions in it, as cs -spawn's precheck asks before it stages a seed.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

CS_BIN="$SCRIPT_DIR/../bin/cs"

setup() {
    TEST_TMPDIR="$(make_temp_dir test_checkouts)"
    TEST_TMPDIR="$(cd "$TEST_TMPDIR" && pwd -P)"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    export CLAUDE_CODE_BIN="echo"
    unset TMUX CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR 2>/dev/null || true
    # A tmux that records its argv: no session exists, and a new one or a
    # new window prints an id. A spawn refused before its window leaves no log.
    export CS_TMUX_BIN="$TEST_TMPDIR/fake-tmux"
    export FAKE_TMUX_DIR="$TEST_TMPDIR/tmux-state"
    mkdir -p "$FAKE_TMUX_DIR"
    cat > "$CS_TMUX_BIN" << 'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_TMUX_DIR/log"
case "$1" in
    has-session) exit 1 ;;
    new-session|new-window) case "$*" in *" -P "*) echo '@0' ;; esac ;;
esac
exit 0
FAKE
    chmod +x "$CS_TMUX_BIN"
    # A ps whose machine-wide scan prints the lines of $TEST_TMPDIR/ps-lines;
    # every other question goes to the real ps, as test_lib.sh's stub does.
    export CS_PS_BIN="$TEST_TMPDIR/fake-ps"
    : > "$TEST_TMPDIR/ps-lines"
    cat > "$CS_PS_BIN" << PSSTUB
#!/bin/sh
for _arg in "\$@"; do
    case "\$_arg" in
        -*A*o|-Ao|args=) exec cat "$TEST_TMPDIR/ps-lines" ;;
    esac
done
exec /bin/ps "\$@"
PSSTUB
    chmod +x "$CS_PS_BIN"
}

teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TMUX_BIN FAKE_TMUX_DIR 2>/dev/null || true
    export CS_PS_BIN="$CS_PS_STUB"
}

# cs -spawn from a terminal, so the spawn consent check (a session handing
# work to another) never decides the outcome.
_spawn_from_terminal() {  # args...
    env -u CLAUDE_SESSION_NAME "$CS_BIN" -spawn "$@"
}

# A claude started for worker runs with no lock in worker's folder: cs -spawn
# refuses it as the launch's duplicate guard would, before anything is staged.
test_spawn_refuses_a_session_a_lockless_claude_runs_in() {
    create_test_session worker > /dev/null
    printf '%s\n' "claude --name worker" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(_spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn exits 1" || return 1
    assert_eq "Error: Session worker is already live" "$out" "the refusal names the session" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "no seed staged" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no window opened" || return 1
}

# The key cs gives a checkout: its toplevel's device and inode, "<dev>-<ino>".
_checkout_key() {  # physical toplevel
    local k
    k=$(stat -c '%d-%i' "$1" 2>/dev/null) || k=""
    case "$k" in
        '' | *[!0-9-]*) k=$(stat -f '%d-%i' "$1") ;;
    esac
    printf '%s' "$k"
}

# A job's claim on the checkout whose toplevel is <folder>, as the group's
# job-send publishes it. Prints the claim folder.
_stage_claim() {  # group, job, member, folder
    local dir
    dir="$CS_SESSIONS_ROOT/.checkouts/$(_checkout_key "$4")"
    mkdir -p "$dir"
    printf 'group: %s\njob: %s\nmember: %s\npath: %s\n' "$1" "$2" "$3" "$4" > "$dir/claim"
    printf '%s' "$dir"
}

JOB=1765000000-4242-17

# A job's claim on worker's checkout holds off every spawn but the job's own,
# before anything is staged.
test_spawn_refuses_a_checkout_a_job_holds() {
    local dir out rc=0
    dir=$(create_test_session_with_git worker)
    create_test_session studio > /dev/null
    mkdir -p "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$JOB"
    _stage_claim studio "$JOB" worker "$dir" > /dev/null
    out=$(_spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn exits 1" || return 1
    assert_eq "Error: Session worker's checkout is held by job studio/$JOB; it takes no other spawn until that job is closed (/job list in studio)" \
        "$out" "the refusal names the job and where to see it" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "no seed staged" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no window opened" || return 1
}

# A claim whose group is no session, or whose job folder is gone, holds
# nothing (ruling 13): the spawn goes on and names the claim and how to
# remove it, once, its path quoted for a shell (the root here holds a space).
test_spawn_passes_a_stale_claim_and_names_it() {
    local dir claim out rc=0
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/my sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    dir=$(create_test_session_with_git worker)
    claim=$(_stage_claim studio "$JOB" worker "$dir")
    out=$(_spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "0" "$rc" "the spawn over a claim of no session exits 0: $out" || return 1
    assert_eq "The claim of job studio/$JOB on worker's checkout is stale (studio is not a session); remove it with: rm -r '$claim'" \
        "$(printf '%s\n' "$out" | grep -F 'is stale')" "one line names the stale claim" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "the seed is staged" || return 1
    rm -f "$CS_SESSIONS_ROOT/.spawn/worker.seed" "$FAKE_TMUX_DIR/log"
    create_test_session studio > /dev/null
    rc=0
    out=$(_spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "0" "$rc" "the spawn over a claim whose job folder is gone exits 0: $out" || return 1
    assert_eq "The claim of job studio/$JOB on worker's checkout is stale (its job folder is gone); remove it with: rm -r '$claim'" \
        "$(printf '%s\n' "$out" | grep -F 'is stale')" "one line names the stale claim" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "the seed is staged" || return 1
}

# A session linked into the sessions root (cs -adopt) whose folder is no
# repository has the key of the folder the link leads to, so a claim made
# on that folder holds the linked name too (finding 10).
test_spawn_reads_a_linked_session_by_the_folder_it_leads_to() {
    local target out rc=0
    target="$TEST_TMPDIR/outside/member"
    mkdir -p "$target/.cs/local"
    printf '# Session\n' > "$target/CLAUDE.md"
    ln -s "$target" "$CS_SESSIONS_ROOT/member"
    export GIT_CEILING_DIRECTORIES="$TEST_TMPDIR"
    ! git -C "$target" rev-parse --show-toplevel > /dev/null 2>&1 \
        || { echo "  the target is inside a repository"; return 1; }
    create_test_session studio > /dev/null
    mkdir -p "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$JOB"
    _stage_claim studio "$JOB" member "$target" > /dev/null
    out=$(_spawn_from_terminal member --task t 2>&1) || rc=$?
    unset GIT_CEILING_DIRECTORIES
    assert_eq "1" "$rc" "the spawn into the linked name exits 1" || return 1
    assert_eq "Error: Session member's checkout is held by job studio/$JOB; it takes no other spawn until that job is closed (/job list in studio)" \
        "$out" "the claim on the link's folder holds the linked name" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/member.seed" "no seed staged" || return 1
}

# Another session whose folder lies in worker's checkout and whose claude
# runs refuses a spawn into worker; a running feature worktree inside its
# base's folder is a checkout of its own and does not stop a spawn into the
# base.
test_spawn_reads_the_sessions_running_in_the_targets_checkout() {
    local dir out rc=0
    dir=$(create_test_session_with_git worker)
    mkdir -p "$dir/sub/.cs/local"
    printf '# Session\n' > "$dir/sub/CLAUDE.md"
    ln -s "$dir/sub" "$CS_SESSIONS_ROOT/other"
    printf '%s\n' "claude --name other" > "$TEST_TMPDIR/ps-lines"
    out=$(_spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn into a checkout another session runs in exits 1" || return 1
    assert_eq "Error: Session other is live in worker's checkout" "$out" "the refusal names the running session" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "no seed staged" || return 1

    local base
    base=$(create_test_session_with_git base)
    git -C "$base" worktree add -q "$base/.claude/worktrees/x" -b x > /dev/null 2>&1 \
        || { echo "  could not add the feature worktree"; return 1; }
    mkdir -p "$base/.claude/worktrees/x/.cs/local"
    ln -s "$base/.claude/worktrees/x" "$CS_SESSIONS_ROOT/base@x"
    printf '%s\n' "claude --name base+x" > "$TEST_TMPDIR/ps-lines"
    rc=0
    out=$(_spawn_from_terminal base --task t 2>&1) || rc=$?
    assert_eq "0" "$rc" "a running feature does not stop a spawn into its base: $out" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.spawn/base.seed" "the seed is staged" || return 1
}

# A session name, or the sessions root, typed in another letter case on a
# volume that ignores case names the same folders, and the session running
# there is found all the same: a session that is its own repository through
# the root in capitals, one that is no repository through its name in
# capitals.
test_spawn_finds_a_running_session_through_another_letter_case() {
    create_test_session_with_git worker > /dev/null
    create_test_session plain > /dev/null
    if [ ! -d "$TEST_TMPDIR/SESSIONS/WORKER" ]; then
        SKIP_REASON="the volume tells letter case apart"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    printf '%s\n' "claude --name worker" "claude --name plain" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(CS_SESSIONS_ROOT="$TEST_TMPDIR/SESSIONS" _spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn through a root typed in capitals exits 1" || return 1
    assert_eq "Error: Session worker is already live" "$out" "the running session is found through the root in capitals" || return 1
    rc=0
    out=$(_spawn_from_terminal PLAIN --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn of the name in capitals exits 1" || return 1
    assert_eq "Error: Session plain is already live" "$out" "the running session is found through the name in capitals" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "no seed staged for worker" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/plain.seed" "no seed staged for plain" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no window opened" || return 1
}

# A claim folder cs cannot read is a claim it cannot judge: the spawn is
# refused, naming the folder, rather than read as no claim at all.
test_spawn_refuses_a_checkout_whose_claim_folder_cannot_be_read() {
    local dir claim out rc=0
    dir=$(create_test_session_with_git worker)
    create_test_session studio > /dev/null
    mkdir -p "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/$JOB"
    claim=$(_stage_claim studio "$JOB" worker "$dir")
    chmod 000 "$claim"
    if [ -r "$claim/claim" ]; then
        chmod 700 "$claim"
        SKIP_REASON="a mode-000 folder is readable here (running as root)"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    out=$(_spawn_from_terminal worker --task t 2>&1) || rc=$?
    chmod 700 "$claim"
    assert_eq "1" "$rc" "the spawn over an unreadable claim folder exits 1" || return 1
    assert_eq "Error: cs could not tell who writes in $CS_SESSIONS_ROOT/worker: the claim in $claim is unreadable or lacks a line" \
        "$out" "the refusal names the claim folder" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "no seed staged" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no window opened" || return 1
}

# Sessions with no repository of their own, under a sessions root that lies
# inside some repository, are each their own checkout: a claude running in
# one does not hold off a spawn into another.
test_spawn_keys_a_plain_session_by_its_folder_under_a_root_in_a_repository() {
    unset GIT_CEILING_DIRECTORIES
    git -C "$TEST_TMPDIR" init -q || { echo "  could not make the repository around the root"; return 1; }
    create_test_session alpha > /dev/null
    create_test_session beta > /dev/null
    [ "$(git -C "$CS_SESSIONS_ROOT/alpha" rev-parse --show-toplevel)" -ef "$TEST_TMPDIR" ] \
        || { echo "  alpha does not lie in the repository around the root"; return 1; }
    printf '%s\n' "claude --name beta" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(_spawn_from_terminal alpha --task t 2>&1) || rc=$?
    assert_eq "0" "$rc" "a claude running in beta does not hold off a spawn into alpha: $out" || return 1
    assert_file_exists "$CS_SESSIONS_ROOT/.spawn/alpha.seed" "the seed is staged" || return 1
    rm -f "$CS_SESSIONS_ROOT/.spawn/alpha.seed"
    rc=0
    out=$(_spawn_from_terminal beta --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn into beta itself is refused" || return 1
    assert_eq "Error: Session beta is already live" "$out" "beta is still seen running" || return 1
}

# When ps cannot list processes, cs cannot tell who writes in the checkout:
# the spawn is refused, and the refusal names ps.
test_spawn_refuses_when_ps_cannot_list_processes() {
    create_test_session worker > /dev/null
    local bad="$TEST_TMPDIR/failing-ps" out rc=0
    printf '#!/bin/sh\necho "ps: no process table" >&2\nexit 1\n' > "$bad"
    chmod +x "$bad"
    out=$(CS_PS_BIN="$bad" _spawn_from_terminal worker --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn exits 1" || return 1
    assert_eq "Error: cs could not list processes with ps, so it cannot tell who writes in $CS_SESSIONS_ROOT/worker" \
        "$out" "the refusal names ps" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/worker.seed" "no seed staged" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no window opened" || return 1
}

# A folder outside the sessions root holding a session's records, as a
# session linked into the root has.
_linked_session() {  # folder, session name
    mkdir -p "$1/.cs/memory" "$1/.cs/local"
    printf '# Session: %s\n' "$2" > "$1/.cs/README.md"
    echo "# Session" > "$1/CLAUDE.md"
    ln -s "$1" "$CS_SESSIONS_ROOT/$2"
}

# The root lies inside a repository, and two sessions are links to that
# repository's toplevel and to a folder in it: their folders lie outside the
# root, so they key by the toplevel and share one checkout.
test_spawn_keys_sessions_linked_from_the_repository_around_the_root_by_its_toplevel() {
    unset GIT_CEILING_DIRECTORIES
    local proj="$TEST_TMPDIR/proj"
    mkdir -p "$proj/docs"
    git -C "$proj" init -q || { echo "  could not make the repository"; return 1; }
    export CS_SESSIONS_ROOT="$proj/.sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    _linked_session "$proj" proj
    _linked_session "$proj/docs" docs
    printf '%s\n' "claude --name proj" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(_spawn_from_terminal docs --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn into the checkout proj runs in exits 1" || return 1
    assert_eq "Error: Session proj is live in docs's checkout" "$out" "the refusal names the running session" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/docs.seed" "no seed staged" || return 1
}

# The root's parent is a repository, and two sessions are links to two
# sibling folders of it: one checkout, so a claude running in one holds off
# a spawn into the other.
test_spawn_keys_sessions_linked_from_beside_the_root_by_their_toplevel() {
    unset GIT_CEILING_DIRECTORIES
    git -C "$TEST_TMPDIR" init -q || { echo "  could not make the repository"; return 1; }
    mkdir -p "$TEST_TMPDIR/docs" "$TEST_TMPDIR/api"
    _linked_session "$TEST_TMPDIR/docs" docs
    _linked_session "$TEST_TMPDIR/api" api
    printf '%s\n' "claude --name docs" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(_spawn_from_terminal api --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn into the checkout docs runs in exits 1" || return 1
    assert_eq "Error: Session docs is live in api's checkout" "$out" "the refusal names the running session" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/api.seed" "no seed staged" || return 1
}

# A sessions-root entry that is a link to a running session's folder is
# that session's checkout: the refusal names the session that runs.
test_spawn_into_a_link_to_a_running_session_names_the_session_that_runs() {
    create_test_session alpha > /dev/null
    ln -s "$CS_SESSIONS_ROOT/alpha" "$CS_SESSIONS_ROOT/alias"
    printf '%s\n' "claude --name alpha" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(_spawn_from_terminal alias --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn into the link exits 1" || return 1
    assert_eq "Error: Session alpha is live in alias's checkout" "$out" "the refusal names the session that runs" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/alias.seed" "no seed staged" || return 1
}

# A session that is a link, typed in another letter case on a volume that
# ignores case, is the same sessions-root entry: the spawn into it is the
# running session itself.
test_spawn_into_a_linked_session_typed_in_another_case_is_the_session_itself() {
    mkdir -p "$TEST_TMPDIR/apidir"
    _linked_session "$TEST_TMPDIR/apidir" api
    if [ ! -e "$CS_SESSIONS_ROOT/API" ]; then
        SKIP_REASON="the volume tells letter case apart"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    printf '%s\n' "claude --name api" > "$TEST_TMPDIR/ps-lines"
    local out rc=0
    out=$(_spawn_from_terminal API --task t 2>&1) || rc=$?
    assert_eq "1" "$rc" "the spawn exits 1" || return 1
    assert_eq "Error: Session api is already live" "$out" "the session itself is live" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/.spawn/API.seed" "no seed staged" || return 1
}

# Whether line <n> of <file>, a line led by #, is a comment line: bash -n of
# the lines before it with a ; in its place stops at that ;, as it does only
# where bash reads code, not inside a string or a here-document (nor, on
# bash 3.2, inside a $( ), whose text it does not parse until it runs).
_is_a_comment_line() {  # file, line number
    case "$({ awk -v n="$2" 'NR < n' "$1"; printf ';\n'; } | env LC_ALL=C "$BASH" -n 2>&1)" in
        *"syntax error near unexpected token \`;'"*) return 0 ;;
    esac
    return 1
}

# Every entry cs keeps right under the sessions root is in the one list of
# them that cs_checkout_status drops (_CS_ROOT_RECORDS and _CS_ROOT_ASIDES,
# lib/54-checkouts.sh): each name cs's code writes after the root, in lib/,
# hooks/, skills/ and the scripts of bin/ that are not built from lib/
# (comment lines aside), is one of its names (. and .., which only start a
# glob of the root's dot entries, aside). A name built from variables is
# read with $$ as a pid and every other variable as a worktree's name, so
# the folder /finish sets aside, .landing-$wt.$$, is one, and .landing-$wt
# or .retire-$wt.log is none. A glob of those folders is one of the
# _CS_ROOT_ASIDES prefixes followed by *.* (.landing-*.*). A line led by
# # is a comment line only where bash reads code (_is_a_comment_line), so a
# # line inside a string or a here-document is read.
test_every_record_cs_keeps_under_the_sessions_root_is_one_status_drops() {
    local repo names name made hit file n missing=""
    repo=$(cd "$SCRIPT_DIR/.." && pwd)
    names=$(grep -rnE '(SESSIONS_ROOT|\.claude-sessions)[}"]*/[.A-Za-z]' \
        "$repo/lib" "$repo/hooks" "$repo/skills" "$repo/bin/cs-secrets" "$repo/bin/cs-statusline" "$repo/bin/cs-subagent-statusline" \
        | while IFS= read -r hit; do
            file="${hit%%:*}"
            hit="${hit#*:}"
            n="${hit%%:*}"
            hit="${hit#*:}"
            if [[ "$hit" =~ ^[[:space:]]*# ]] && _is_a_comment_line "$file" "$n"; then
                continue
            fi
            printf '%s\n' "$hit"
        done \
        | grep -oE '(SESSIONS_ROOT|\.claude-sessions)[}"]*/[.A-Za-z]([A-Za-z0-9_.*-]|[$][{][A-Za-z0-9_]*[}]|[$][A-Za-z0-9_$]+)*' \
        | sed 's|.*/||' | grep -vxE '\.\.?' | env LC_ALL=C sort -u)
    case "$names" in
        *.checkouts*) ;;
        *) echo "  FAIL: the scan found no .checkouts, so it reads no code: $names"; return 1 ;;
    esac
    while IFS= read -r name; do
        made=$(printf '%s' "$name" | sed -e 's/[$][$]/4242/g' -e 's/[$][{][A-Za-z0-9_]*[}]/wt/g' -e 's/[$][A-Za-z0-9_]*/wt/g')
        bash -c 'source "$1/lib/54-checkouts.sh" && case "$2" in
                *"*.*") case " $_CS_ROOT_ASIDES " in *" ${2%"*.*"} "*) true ;; *) false ;; esac ;;
                *) _cs_root_record "$3" ;;
            esac' _ "$repo" "$name" "$made" \
            || missing="$missing $name"
    done <<< "$names"
    assert_eq "" "$missing" "entries cs writes under the sessions root that the list lacks" || return 1
}

run_test test_spawn_refuses_a_session_a_lockless_claude_runs_in
run_test test_spawn_refuses_a_checkout_a_job_holds
run_test test_spawn_passes_a_stale_claim_and_names_it
run_test test_spawn_reads_a_linked_session_by_the_folder_it_leads_to
run_test test_spawn_reads_the_sessions_running_in_the_targets_checkout
run_test test_spawn_finds_a_running_session_through_another_letter_case
run_test test_spawn_refuses_a_checkout_whose_claim_folder_cannot_be_read
run_test test_spawn_keys_a_plain_session_by_its_folder_under_a_root_in_a_repository
run_test test_spawn_refuses_when_ps_cannot_list_processes
run_test test_spawn_keys_sessions_linked_from_the_repository_around_the_root_by_its_toplevel
run_test test_spawn_keys_sessions_linked_from_beside_the_root_by_their_toplevel
run_test test_spawn_into_a_link_to_a_running_session_names_the_session_that_runs
run_test test_spawn_into_a_linked_session_typed_in_another_case_is_the_session_itself
run_test test_every_record_cs_keeps_under_the_sessions_root_is_one_status_drops

_load_claim_reader() {
    SESSIONS_ROOT="$CS_SESSIONS_ROOT"
    error() { exit 1; }
    source "$SCRIPT_DIR/../lib/02-shared.sh" || return 1
    source "$SCRIPT_DIR/../lib/25-deps.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-groups.sh" || return 1
    source "$SCRIPT_DIR/../lib/54-checkouts.sh" || return 1
}

test_claim_references() (
    _load_claim_reader || return 1
    local ref rc
    for ref in 1-2 1-2/fenced/studio@art; do
        rc=0
        _claim_ref_ok "$ref" || rc=$?
        assert_eq 0 "$rc" "valid reference $ref" || return 1
        assert_eq "$ref" "$(_claim_ref_of "$(_claim_dir "$ref")")" "round trip" || return 1
        assert_eq 1-2 "$(_claim_key_of "$ref")" "checkout key" || return 1
    done
    for ref in .. /1-2 1-2//fenced/studio@art game/fenced/studio@art 1-2/fenced \
        1-2/fenced/.studio@art 1-2/fenced/studio@.. 1-2/fenced/studio@a@b 1-2/fenced/studio@art/; do
        rc=0
        _claim_ref_ok "$ref" || rc=$?
        assert_eq 1 "$rc" "invalid reference $ref" || return 1
    done
    assert_eq "$SESSIONS_ROOT/.checkouts/1-2" "$(_claim_head_dir 1-2)" "exclusive head" || return 1
    assert_eq "$SESSIONS_ROOT/.checkouts/1-2/fenced" "$(_claim_head_dir 1-2/fenced/studio@art)" "shared head" || return 1
)

_stage_fenced_claim() {
    local dir="$base/fenced/studio@$1"
    mkdir -p "$dir" || return 1
    printf 'group: studio\njob: %s\nmember: game\npath: %s\n' "$1" "$folder" > "$dir/claim"
}

test_one_fenced_claim() (
    _load_claim_reader || return 1
    local folder="$SESSIONS_ROOT/game" base out rc=0 us=$'\037'
    mkdir -p "$folder" "$SESSIONS_ROOT/studio/.cs/local/jobs/art" || return 1
    base="$SESSIONS_ROOT/.checkouts/$(_checkout_key "$folder")"
    _stage_fenced_claim art || return 1
    out=$(cs_checkout_claims "$folder") || rc=$?
    assert_eq 0 "$rc" "one live claim" || return 1
    assert_eq "fenced${us}studio${us}art${us}game${us}-${us}$base/fenced/studio@art" "$out" "only the fenced record" || return 1
    out=$(_claim_folders) || rc=$?
    assert_eq 0 "$rc" "readable folders" || return 1
    assert_eq "$base"$'\n'"$base/fenced/studio@art" "$out" "walk both levels" || return 1
)

test_mixed_checkout_claims() (
    _load_claim_reader || return 1
    local folder="$SESSIONS_ROOT/game" base out rc=0 expected us=$'\037'
    mkdir -p "$folder" "$SESSIONS_ROOT/studio/.cs/local/jobs/"{game,art} || return 1
    base="$SESSIONS_ROOT/.checkouts/$(_checkout_key "$folder")"
    _stage_fenced_claim game || return 1
    _stage_fenced_claim audio || return 1
    _stage_fenced_claim art || return 1
    expected="fenced${us}studio${us}art${us}game${us}-${us}$base/fenced/studio@art"
    expected="$expected"$'\n'"fenced${us}studio${us}game${us}game${us}-${us}$base/fenced/studio@game"
    expected="$expected"$'\n'"stale${us}studio${us}audio${us}$base/fenced/studio@audio${us}its job folder is gone"
    out=$(cs_checkout_claims "$folder") || rc=$?
    assert_eq 0 "$rc" "live beside stale" || return 1
    assert_eq "$expected" "$out" "live by name before stale" || return 1
    assert_eq "$base/fenced/studio@game" "$(_claim_of_job "$folder" studio game)" "second live job" || return 1
    mkdir -p "$base/fenced/studio@alpha" || return 1
    : > "$base/fenced/studio@alpha/claim" || return 1
    out=$(cs_checkout_claims "$folder") || rc=$?
    assert_eq 2 "$rc" "broken beside live" || return 1
    assert_eq "$expected"$'\n'"broken${us}$base/fenced/studio@alpha" "$out" "broken last" || return 1
)

run_test test_claim_references
run_test test_one_fenced_claim
run_test test_mixed_checkout_claims

test_fenced_launch_refused() (
    local folder base out rc=0
    folder=$(create_test_session_with_git game) || return 1
    create_test_session studio >/dev/null || return 1
    mkdir -p "$CS_SESSIONS_ROOT/studio/.cs/local/jobs/art" || return 1
    base="$CS_SESSIONS_ROOT/.checkouts/$(_checkout_key "$folder")"
    _stage_fenced_claim art || return 1
    out=$(_spawn_from_terminal game --task paint 2>&1) || rc=$?
    assert_eq 1 "$rc" "spawn refuses" || return 1
    assert_eq "Error: game's checkout is reserved by fenced job studio/art" "$out" "spawn names the holder" || return 1
    assert_not_exists "$FAKE_TMUX_DIR/log" "no spawn" || return 1
    _load_claim_reader || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    error() { printf 'Error: %s\n' "$1" >&2; exit 1; }
    rc=0
    out=$(_launch_checkout_gate game "$folder" "" first 2>&1) || rc=$?
    assert_eq 1 "$rc" "gate refuses" || return 1
    assert_eq "Error: game's checkout is reserved by fenced job studio/art" "$out" "gate names the holder" || return 1
)

run_test test_fenced_launch_refused

test_fenced_write_intersections() (
    _load_claim_reader || return 1
    local left="$TEST_TMPDIR/left" right="$TEST_TMPDIR/right" a b pair out rc
    : > "$TEST_TMPDIR/paint" || return 1
    ln "$TEST_TMPDIR/paint" "$TEST_TMPDIR/alias" || return 1
    for pair in 'art/|art/' 'art/|art/brush' 'art/brush|art/' 'Art/|art/' $'caf\303\251/|cafe\314\201/' 'paint|alias'; do
        a="${pair%|*}" b="${pair#*|}" rc=0
        printf '%s\0' "$a" > "$left" || return 1
        printf '%s\0' "$b" > "$right" || return 1
        out=$(_writesets_overlap "$TEST_TMPDIR" "$left" "$right") || rc=$?
        assert_eq 0 "$rc" "overlap $pair" || return 1
        assert_eq "$a"$'\037'"$b" "$out" "first intersecting pair" || return 1
    done
    printf 'art/\0' > "$left" || return 1
    printf 'artist/\0' > "$right" || return 1
    rc=0
    out=$(_writesets_overlap "$TEST_TMPDIR" "$left" "$right") || rc=$?
    assert_eq 1 "$rc" "a text prefix alone is disjoint" || return 1
    assert_eq "" "$out" "no intersecting pair" || return 1
)

run_test test_fenced_write_intersections

_reservation_fixture() {
    _load_claim_reader || return 1
    warn() { printf '%s\n' "$1" >&2; }
    error() { printf 'Error: %s\n' "$1" >&2; exit 1; }
    cs_session_running() { [ "$1" = "${running:-}" ]; }
    folder=$(create_test_session_with_git game) || return 1
    key=$(_checkout_key "$folder") || return 1
    base="$SESSIONS_ROOT/.checkouts/$key"
    mkdir -p "$SESSIONS_ROOT/studio/.cs/local/jobs/"{paint,sound,other} "$folder/audio/.cs" || return 1
    ln -s "$folder/audio" "$SESSIONS_ROOT/audio" || return 1
}

test_publication_generation() (
    local folder key base first second rc=0
    _reservation_fixture || return 1
    ( _claim_publish "$key" "$folder" studio paint game ) || return 1
    first=$(_claim_generation "$base") || rc=$?
    assert_eq 0 "$rc" "exclusive generation readable" || return 1
    ( _claim_release "$key" studio paint ) || return 1
    ( _claim_publish "$key" "$folder" studio paint game ) || return 1
    second=$(_claim_generation "$base") || return 1
    rc=0
    [ -n "$first" ] && [ -n "$second" ] && [ "$first" != "$second" ] || rc=1
    assert_eq 0 "$rc" "republish changes generation" || return 1
)

run_test test_publication_generation

_reserve() (  # job, member, write
    printf '%s\0' "$3" > "$TEST_TMPDIR/$1.entries" || return 1
    _claim_publish "$key" "$folder" studio "$1" "$2" --fenced "$TEST_TMPDIR/$1.entries"
)

test_fenced_admission() (
    local folder key base out rc=0 running="" us=$'\037'
    _reservation_fixture || return 1
    _reserve paint game art/ || rc=$?
    assert_eq 0 "$rc" "first reservation" || return 1
    assert_file_exists "$base/fenced/studio@paint/claim" "fenced descriptor" || return 1
    _reserve sound audio music/ || rc=$?
    assert_eq 0 "$rc" "disjoint sibling" || return 1
    out=$(cs_checkout_writer "$folder") || rc=$?
    assert_eq 0 "$rc" "writer holds both reservations" || return 1
    assert_eq "fenced${us}studio${us}paint${us}game${us}-${us}$base/fenced/studio@paint"$'\n'"fenced${us}studio${us}sound${us}audio${us}-${us}$base/fenced/studio@sound" "$out" "both holders" || return 1
    out=$(_reserve other game Art/brush 2>&1) || rc=$?
    assert_eq 1 "$rc" "intersection refused" || return 1
    assert_eq "Error: Art/brush overlaps art/ reserved by fenced job studio/paint" "$out" "names both entries" || return 1
    rc=0
    out=$(_claim_publish "$key" "$folder" studio other game 2>&1) || rc=$?
    assert_eq 1 "$rc" "exclusive refused" || return 1
    assert_eq "Error: $folder is held by job studio/paint; it takes no other job until that one is closed" "$out" "exclusive names holder" || return 1
    mkdir "$base/fenced/studio@alpha" || return 1
    : > "$base/fenced/studio@alpha/claim" || return 1
    rc=0
    out=$(cs_checkout_claims "$folder") || rc=$?
    assert_eq 2 "$rc" "broken beside valid" || return 1
    rc=0
    out=$(_reserve other game docs/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "broken blocks admission" || return 1
    assert_eq "Error: cs cannot read the claim on $folder: the claim in $base/fenced/studio@alpha is unreadable or lacks a line" "$out" "broken path" || return 1
)

run_test test_fenced_admission

test_reserved_checkout_refusals() (
    local folder key base out rc=0 running=audio
    _reservation_fixture || return 1
    out=$(_reserve paint game art/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "running peer blocks admission" || return 1
    assert_eq "Error: session audio runs in $folder; close it before reserving a fenced job" "$out" "session named" || return 1
    running=""
    rc=0
    out=$(_reserve paint game . 2>&1) || rc=$?
    assert_eq 1 "$rc" "root blocked under mutex" || return 1
    assert_eq "Error: a fenced job cannot reserve the whole checkout (.)" "$out" "root refusal" || return 1
    mkdir "$folder/art" || return 1
    : > "$folder/art/brush" || return 1
    rc=0
    out=$(_reserve paint game art/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "initial dirty path refused" || return 1
    assert_eq "Error: art/brush is already dirty in art/; no fenced claim published" "$out" "dirty entry" || return 1
    ( _claim_publish "$key" "$folder" studio paint game ) || return 1
    rc=0
    out=$(_reserve sound audio music/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "fenced refused beside exclusive" || return 1
    assert_eq "Error: $folder is held by job studio/paint; it takes no other job until that one is closed" "$out" "exclusive named" || return 1
)

run_test test_reserved_checkout_refusals

test_fenced_retirement() (
    local folder key base a b gen rc=0 out
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    _reserve sound audio music/ || return 1
    a="$key/fenced/studio@paint"
    b="$key/fenced/studio@sound"
    gen=$(_claim_generation "$base/fenced/studio@paint") || return 1
    printf 'session: game\n' > "$base/fenced/studio@paint/taken" || return 1
    printf 'done\n' > "$SESSIONS_ROOT/studio/.cs/local/jobs/paint/outcome" || return 1
    out=$(_claim_release "$a" studio paint 2>&1) || rc=$?
    assert_eq 1 "$rc" "closed with uncertain writers stays reserved" || return 1
    assert_eq "Error: cannot confirm that all writers of studio/paint stopped; its reservation stays" "$out" "reason" || return 1
    assert_eq "$gen" "$(_claim_generation "$base/fenced/studio@paint")" "same generation" || return 1
    rm "$base/fenced/studio@paint/taken" || return 1
    printf '{}\n' > "$base/fenced/studio@paint/fence.json" || return 1
    ( _claim_release "$a" studio paint ) || return 1
    assert_not_exists "$base/fenced/studio@paint" "own folder retired" || return 1
    assert_file_exists "$base/fenced/studio@sound/claim" "peer remains" || return 1
    printf 'old\n' > "$base/fenced/head" || return 1
    printf 'HEAD\n' > "$base/fenced/branch" || return 1
    ( _claim_release "$b" studio sound ) || return 1
    assert_not_exists "$base/fenced" "last cancellation retires shared files" || return 1
)

run_test test_fenced_retirement

test_unknown_reservation_blocks_publication() (
    local folder key base out rc=0
    _reservation_fixture || return 1
    mkdir -p "$base/fenced/unknown" || return 1
    : > "$base/fenced/unknown/claim" || return 1
    out=$(_reserve paint game art/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "unknown holder blocks fenced publication" || return 1
    assert_eq "Error: cannot classify reservation in $base/fenced/unknown" "$out" "unknown path" || return 1
    rc=0
    out=$(_claim_publish "$key" "$folder" studio paint game 2>&1) || rc=$?
    assert_eq 1 "$rc" "unknown holder blocks exclusive publication" || return 1
    assert_eq "Error: cannot classify reservation in $base/fenced/unknown" "$out" "same diagnostic" || return 1
)

run_test test_unknown_reservation_blocks_publication

test_fenced_take() (
    local folder key base ref dir gen out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    ref="$key/fenced/studio@paint"
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    printf 'draft\n' > "$folder/draft" || return 1
    git -C "$folder" add draft || return 1
    ( _claim_take "$ref" studio paint spawn game "$gen" ) || return 1
    local token_id generation expected
    expected=$(_claim_identity "$folder") || return 1
    assert_eq "$ref"$'\037'"$gen"$'\037'"$expected" "$(cat "$SESSIONS_ROOT/.checkouts/.takers/game")" "token identifies generation and folder" || return 1
    _claim_token_read "$SESSIONS_ROOT/.checkouts/.takers/game" || return 1
    assert_eq "$expected" "$token_id" "read taker identity" || return 1
    assert_eq "$gen" "$generation" "read generation" || return 1
    assert_eq "$gen" "$(_claim_taken_field "$dir" generation)" "taken binds generation" || return 1
    assert_eq "$ref" "$(_claims_of_taker game)" "live claim found by session" || return 1
    assert_eq "$(git -C "$folder" symbolic-ref HEAD)" "$(cat "$base/fenced/branch")" "shared branch" || return 1
    assert_eq "$(git -C "$folder" rev-parse HEAD)" "$(cat "$base/fenced/head")" "head witness" || return 1
    assert_eq 'A  draft' "$(tr -d '\000' < "$dir/snapshot")" "initial staged change" || return 1
    out=$(_claim_take "$ref" studio paint spawn game "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "second take refused" || return 1
    assert_eq "Error: job studio/paint is already taken (route spawn, by session game)" "$out" "original taker" || return 1
)

run_test test_fenced_take

test_fenced_take_preconditions() (
    local folder key base ref gen rc=0 out token
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    ref="$key/fenced/studio@paint"
    gen=$(_claim_generation "$base/fenced/studio@paint") || return 1
    out=$(_claim_take "$ref" studio paint spawn game stale 2>&1) || rc=$?
    assert_eq 1 "$rc" "generation changed" || return 1
    assert_eq "Error: fenced reservation for studio/paint changed; job not taken" "$out" "generation diagnostic" || return 1
    rc=0
    out=$(force=true _claim_take "$ref" studio paint spawn game "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "forced open" || return 1
    assert_eq "Error: a forced open cannot take fenced job studio/paint" "$out" "collision" || return 1
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    mkdir -p "${token%/*}" || return 1
    printf 'unknown\n' > "$token" || return 1
    rc=0
    out=$(_claim_take "$ref" studio paint spawn game "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "uncertain token" || return 1
    assert_eq "Cannot read a valid taker token at $token."$'\n'"Error: cannot verify the existing taker token for game; it stays" "$out" "occupied" || return 1
    assert_eq unknown "$(cat "$token")" "no replacement" || return 1
    printf 'done\n' > "$SESSIONS_ROOT/studio/.cs/local/jobs/paint/outcome" || return 1
    rc=0
    out=$(_claim_take "$ref" studio paint spawn game "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "closed job" || return 1
    assert_eq "Error: job studio/paint is closed" "$out" "outcome checked under lock" || return 1
    assert_not_exists "$base/fenced/studio@paint/taken" "no take" || return 1
)

run_test test_fenced_take_preconditions

test_fenced_peer_history() (
    local folder key base a b gen head branch out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    _reserve sound audio music/ || return 1
    a="$key/fenced/studio@paint"
    b="$key/fenced/studio@sound"
    gen=$(_claim_generation "$base/fenced/studio@sound") || return 1
    ( _claim_take "$a" studio paint spawn game "$(_claim_generation "$base/fenced/studio@paint")" ) || return 1
    head=$(cat "$base/fenced/head") || return 1
    branch=$(cat "$base/fenced/branch") || return 1
    git -C "$folder" branch art "$head" || return 1
    git -C "$folder" symbolic-ref HEAD refs/heads/art || return 1
    out=$(_claim_take "$b" studio sound spawn audio "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "branch changed at same commit" || return 1
    assert_eq "Error: HEAD moved since cs last left the checkout at $head ($branch)" "$out" "branch mismatch" || return 1
    git -C "$folder" symbolic-ref HEAD "$branch" || return 1
    git -C "$folder" commit -qm paint --allow-empty || return 1
    rc=0
    out=$(_claim_take "$b" studio sound spawn audio "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "head changed on same branch" || return 1
    assert_eq "Error: HEAD moved since cs last left the checkout at $head ($branch)" "$out" "commit mismatch" || return 1
    git -C "$folder" update-ref "$branch" "$head" || return 1
    ( _claim_take "$b" studio sound spawn audio "$gen" ) || return 1
    assert_eq "$b" "$(_claims_of_taker audio)" "matching history admitted" || return 1
)

run_test test_fenced_peer_history

test_fenced_take_cleanup() (
    local folder key base a b gen token rc=0 out
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    _reserve sound audio music/ || return 1
    a="$key/fenced/studio@paint"
    b="$key/fenced/studio@sound"
    gen=$(_claim_generation "$base/fenced/studio@paint") || return 1
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    out=$(cs_checkout_status() { return 1; }; _claim_take "$a" studio paint spawn game "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "failed snapshot" || return 1
    assert_eq "Error: git status failed in $folder; no snapshot taken" "$out" "initialization failed" || return 1
    assert_not_exists "$base/fenced/studio@paint/taken" "taken published last" || return 1
    ( _claim_release "$a" studio paint stale ) || return 1
    assert_file_exists "$token" "wrong generation cannot cancel" || return 1
    ( _claim_release "$a" studio paint "$gen" ) || return 1
    assert_not_exists "$token" "cancelled exact token" || return 1
    _reserve paint game art/ || return 1
    ( _claim_take "$a" studio paint spawn game "$(_claim_generation "$base/fenced/studio@paint")" ) || return 1
    ( _claim_take "$b" studio sound spawn audio "$(_claim_generation "$base/fenced/studio@sound")" ) || return 1
    printf 'done\n' > "$SESSIONS_ROOT/studio/.cs/local/jobs/paint/outcome" || return 1
    ( _claim_release "$a" studio paint ) || return 1
    assert_not_exists "$token" "closed take retired" || return 1
    assert_file_exists "$base/fenced/head" "peer keeps head" || return 1
    assert_file_exists "$base/fenced/branch" "peer keeps branch" || return 1
    printf 'done\n' > "$SESSIONS_ROOT/studio/.cs/local/jobs/sound/outcome" || return 1
    ( _claim_release "$b" studio sound ) || return 1
    assert_not_exists "$base/fenced" "last release removes history" || return 1
)

run_test test_fenced_take_cleanup

# What the fence policy reads for a job of studio: a mac whose sandbox works,
# no settings tier of this machine, and studio's roster.
_fence_policy_fixture() {
    local f
    for f in 01-manifests 52-spawn 52-unattended 54-fence; do
        # shellcheck disable=SC1090
        source "$SCRIPT_DIR/../lib/$f.sh" || return 1
    done
    mkdir -p "$TEST_TMPDIR/pm" "$SESSIONS_ROOT/studio/.cs/local/group" || return 1
    _stub_uname "$TEST_TMPDIR" Darwin || return 1
    printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/pm/sandbox-exec" && chmod +x "$TEST_TMPDIR/pm/sandbox-exec" || return 1
    export PATH="$TEST_TMPDIR/pm:$PATH" HOME="$TEST_TMPDIR/home"
    export CS_CLAUDE_MANAGED_DIR="$HOME/managed" CS_CLAUDE_MANAGED_PREFS_DIR="$HOME/prefs"
    unset CLAUDE_CONFIG_DIR
    printf 'game\n' > "$SESSIONS_ROOT/studio/.cs/local/group/members"
}

test_fenced_gate_after_take() (
    local folder key base ref gen rc=0 out
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    _fence_policy_fixture || return 1
    _reserve paint game art/ || return 1
    ref="$key/fenced/studio@paint"
    gen=$(_claim_generation "$base/fenced/studio@paint") || return 1
    ( _claim_take "$ref" studio paint spawn game "$gen" ) || return 1
    rm "$base/fenced/studio@paint/snapshot" || return 1
    # A group's launch and an unattended run's each add settings of their own.
    mkdir -p "$folder/.cs/local/group" "$SESSIONS_ROOT/.unattended/game" || return 1
    printf 'audio\n' > "$folder/.cs/local/group/members"
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "a taker with a roster is refused" || return 1
    assert_eq "Error: fenced job studio/paint is taken by game, which is a group with a roster of its own, so its claude would get settings beside the fence; game cannot start" "$out" "name the roster" || return 1
    rm "$folder/.cs/local/group/members" || return 1
    printf 'running\n' > "$SESSIONS_ROOT/.unattended/game/state"
    rc=0
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "a taker with a going run is refused" || return 1
    assert_eq "Error: fenced job studio/paint is taken by game, which has an unattended run going, so its claude would get settings beside the fence; game cannot start" "$out" "name the run" || return 1
    rm "$SESSIONS_ROOT/.unattended/game/state" || return 1
    rc=0
    _launch_checkout_gate game "$folder" "" || rc=$?
    assert_eq 0 "$rc" "second gate passes the taker" || return 1
    assert_eq "$ref" "$_CS_FENCED_REF" "the take its claude is bound to" || return 1
    assert_file_exists "$base/fenced/studio@paint/snapshot" "missing snapshot written" || return 1
    assert_eq "$ref" "$(_claims_of_taker game)" "job stays taken" || return 1
    # A Unity project that appears once the job is taken stops the next open.
    mkdir "$folder/ProjectSettings" && : > "$folder/ProjectSettings/ProjectVersion.txt" || return 1
    _CS_FENCED_REF=""
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "a taker with a Unity project is refused" || return 1
    assert_eq "Error: game: Unity projects take exclusive jobs; recreate the job without --fenced" "$out" "name the Unity rule" || return 1
)

run_test test_fenced_gate_after_take

test_claim_path_guards() (
    _load_claim_reader || return 1
    error() { printf 'Error: %s\n' "$1" >&2; exit 1; }
    local ref out rc
    for ref in .. 1-2/fenced/studio@art/nested 1-2/fenced 1-2/fenced/studio@a@b; do
        rc=0
        out=$(_claim_dir "$ref" 2>&1) || rc=$?
        assert_eq 1 "$rc" "refuse to build a path for $ref" || return 1
        assert_eq "Error: invalid claim reference: $ref" "$out" "name the invalid ref" || return 1
        rc=0
        out=$(_claim_ref_of "$SESSIONS_ROOT/.checkouts/$ref" 2>&1) || rc=$?
        assert_eq 1 "$rc" "refuse to extract $ref" || return 1
        assert_eq "" "$out" "invalid folder gives no reference" || return 1
    done
)

run_test test_claim_path_guards

test_fenced_claim_name_mismatch() (
    _load_claim_reader || return 1
    local folder="$SESSIONS_ROOT/game" base dir out rc=0
    mkdir -p "$folder" "$SESSIONS_ROOT/studio/.cs/local/jobs/art" || return 1
    base="$SESSIONS_ROOT/.checkouts/$(_checkout_key "$folder")"
    _stage_fenced_claim art || return 1
    dir="$base/fenced/game@paint"
    mv "$base/fenced/studio@art" "$dir" || return 1
    out=$(_claim_read "$dir") || rc=$?
    assert_eq 2 "$rc" "claim names a different group and job" || return 1
    assert_eq $'broken\037'"$dir" "$out" "name the mismatched folder" || return 1
)

run_test test_fenced_claim_name_mismatch

test_fenced_walk_reports_invalid_entries() (
    _load_claim_reader || return 1
    local folder="$SESSIONS_ROOT/game" base parent name expected="" out rc=0
    mkdir -p "$folder" "$SESSIONS_ROOT/studio/.cs/local/jobs/art" || return 1
    base="$SESSIONS_ROOT/.checkouts/$(_checkout_key "$folder")"
    parent="$base/fenced"
    _stage_fenced_claim art || return 1
    for name in .studio@art studio studio@a@b; do
        mkdir "$parent/$name" || return 1
        cp "$parent/studio@art/claim" "$parent/$name/claim" || return 1
        expected="$expected"$'broken\037'"$parent/$name"$'\n'
    done
    : > "$parent/unknown" || return 1
    expected="$expected"$'broken\037'"$parent/unknown"
    mv "$parent/studio@art" "$base/aside" || return 1
    for name in head branch state .cs-tmp.head.abc123 .cs-tmp.branch.abc123 .cs-tmp.state.abc123; do
        : > "$parent/$name" || return 1
    done
    out=$(cs_checkout_claims "$folder") || rc=$?
    assert_eq 2 "$rc" "invalid entries cannot look like an empty checkout" || return 1
    assert_eq "$expected" "$out" "all broken entries in byte order, without shared facts or stages" || return 1
    rc=0
    out=$(_claim_folders) || rc=$?
    assert_eq 2 "$rc" "root walk refuses an unclassifiable folder" || return 1
    assert_eq "$parent/.studio@art" "$out" "first malformed entry" || return 1
)

run_test test_fenced_walk_reports_invalid_entries

test_fenced_parent_diagnostic() (
    local folder key base out rc=0 other bad
    _reservation_fixture || return 1
    other="$SESSIONS_ROOT/.checkouts/1-2"
    mkdir -p "$other" "$base" || return 1
    for bad in "$other/fenced" "$base/fenced"; do
        : > "$bad" || return 1
        rc=0
        out=$(_claim_folders) || rc=$?
        assert_eq 2 "$rc" "cannot enumerate fenced claims" || return 1
        assert_eq "$bad" "$out" "walk names the offending entry" || return 1
        rc=0
        out=$(_claim_publish "$key" "$folder" studio paint game 2>&1) || rc=$?
        assert_eq 1 "$rc" "publication fails closed" || return 1
        assert_eq "Error: $bad is not a folder cs can list; no claim published" "$out" "describe the entry, not a bad claim" || return 1
        rm "$bad" || return 1
    done
)

run_test test_fenced_parent_diagnostic

test_spawn_describes_fenced_file() (
    local folder key base out rc=0
    _reservation_fixture || return 1
    mkdir -p "$base" || return 1
    : > "$base/fenced" || return 1
    out=$(_spawn_from_terminal game --task paint 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse the malformed container" || return 1
    assert_eq "Error: cs could not tell who writes in $folder: $base/fenced is not a folder cs can list" \
        "$out" "name the unlistable fenced folder" || return 1
)

run_test test_spawn_describes_fenced_file

test_launch_describes_fenced_file() (
    local folder key base out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    mkdir -p "$base" || return 1
    : > "$base/fenced" || return 1
    out=$(_launch_checkout_gate game "$folder" "" first 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse the malformed container" || return 1
    assert_eq "Error: cs could not tell whether a job holds game's checkout: $base/fenced is not a folder cs can list" \
        "$out" "name the unlistable fenced folder" || return 1
)

run_test test_launch_describes_fenced_file

test_reservation_exit_cleanup() (
    local folder key base rc=0 out
    _reservation_fixture || return 1
    export TMPDIR="$TEST_TMPDIR/scratch"
    mkdir "$TMPDIR" || return 1
    _reserve paint game art/ || return 1
    { out=$(_job_publish_fenced "$key" "$folder" studio paint game art/ 2>&1) || rc=$?; } 2>"$TEST_TMPDIR/trap"
    assert_eq 1 "$rc" "duplicate refused" || return 1
    assert_eq "Error: fenced job studio/paint is already reserved" "$out" "only refusal" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/trap")" "no EXIT diagnostic" || return 1
    assert_eq "" "$(find "$TMPDIR" -name 'cs-reserve.*' -o -name 'cs-grants.*')" "no scratch left" || return 1
)

run_test test_reservation_exit_cleanup

test_metadata_identity() (
    local folder key base out rc=0
    _reservation_fixture || return 1
    if [ ! "$SESSIONS_ROOT/GAME" -ef "$folder" ]; then
        SKIP_REASON="the volume tells letter case apart"
        echo "  SKIP: $SKIP_REASON"
        return 77
    fi
    ln -sfn "$SESSIONS_ROOT/GAME/audio" "$SESSIONS_ROOT/audio" || return 1
    out=$(_reserve paint game audio/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "protect peer metadata by folder identity" || return 1
    assert_eq "Error: audio/ includes session metadata at audio/.cs" "$out" "name metadata" || return 1
    assert_not_exists "$base/fenced/studio@paint/claim" "no reservation" || return 1
)

run_test test_metadata_identity

test_own_metadata_grant() (
    local folder key base out rc=0
    _reservation_fixture || return 1
    out=$(_reserve sound audio audio/ 2>&1) || rc=$?
    assert_eq 0 "$rc" "allow the member folder: $out" || return 1
    assert_eq "" "$out" "silent publication" || return 1
    assert_eq "write: audio/" "$(grep '^write:' "$base/fenced/studio@sound/claim")" "default grant" || return 1
)

run_test test_own_metadata_grant

# Observe the lock by identity, including copies on descriptors other than 9.
_watch_claim_git() {
    export CLAIM_TEST_LOCK="$1" CLAIM_TEST_LOG="$TEST_TMPDIR/git-locks"
    CLAIM_TEST_GIT=$(type -P git) || return 1
    export CLAIM_TEST_GIT
    mkdir "$TEST_TMPDIR/wrapper" || return 1
    cat > "$TEST_TMPDIR/wrapper/git" <<'PERL'
#!/usr/bin/perl
use strict;
my @lock = stat $ENV{CLAIM_TEST_LOCK};
if (@lock) {
    open my $log, ">>", $ENV{CLAIM_TEST_LOG} or die;
    print $log "called\n";
    for my $n (3..40) {
        open my $fd, "<&", $n or next;
        my @s = stat $fd;
        print $log "inherited $n\n" if @s && $s[0] == $lock[0] && $s[1] == $lock[1];
    }
    close $log or die;
}
exec $ENV{CLAIM_TEST_GIT}, @ARGV or die;
PERL
    chmod +x "$TEST_TMPDIR/wrapper/git" || return 1
    export PATH="$TEST_TMPDIR/wrapper:$PATH"
}

test_publish_git_descriptors() (
    local folder key base rc=0 out
    _reservation_fixture || return 1
    _watch_claim_git "$SESSIONS_ROOT/.checkouts/.mutex.lock" || return 1
    mkdir "$folder/art" || return 1
    echo x > "$folder/art/brush" || return 1
    out=$(_reserve paint game art/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "dirty reservation refused" || return 1
    assert_eq "Error: art/brush is already dirty in art/; no fenced claim published" "$out" "reason" || return 1
    assert_eq called "$(head -1 "$CLAIM_TEST_LOG")" "Git observed" || return 1
    assert_eq "" "$(grep '^inherited' "$CLAIM_TEST_LOG" || :)" "no claims mutex in Git" || return 1
    _reserve sound audio music/ || return 1
)

run_test test_publish_git_descriptors

test_take_git_descriptors() (
    local folder key base gen
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    gen=$(_claim_generation "$base/fenced/studio@paint") || return 1
    _watch_claim_git "$folder/.git/cs-commit-paths.lock" || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    assert_eq called "$(head -1 "$CLAIM_TEST_LOG")" "Git observed" || return 1
    assert_eq "" "$(grep '^inherited' "$CLAIM_TEST_LOG" || :)" "no copy of commit lock in Git" || return 1
)

run_test test_take_git_descriptors

test_launch_git_descriptors() (
    local folder key base
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    mkdir -p "$base" || return 1
    _watch_claim_git "$SESSIONS_ROOT/.checkouts/.mutex.lock" || return 1
    _launch_checkout_gate game "$folder" "" || return 1
    assert_eq called "$(head -1 "$CLAIM_TEST_LOG")" "Git observed" || return 1
    assert_eq "" "$(grep '^inherited' "$CLAIM_TEST_LOG" || :)" "no launch mutex in Git" || return 1
)

run_test test_launch_git_descriptors

test_fenced_gate_by_identity() (
    local folder key base gen out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    _reserve sound audio music/ || return 1
    gen=$(_claim_generation "$base/fenced/studio@sound") || return 1
    _claim_take "$key/fenced/studio@sound" studio sound spawn audio "$gen" || return 1
    ln -s "$folder/audio" "$SESSIONS_ROOT/mixer" || return 1
    out=$(_launch_checkout_gate mixer "$SESSIONS_ROOT/mixer" "" first 2>&1) || rc=$?
    assert_eq 1 "$rc" "first gate refuses the second name" || return 1
    assert_eq "Error: fenced job studio/sound is taken by audio; open it with: cs audio" "$out" "first gate names the taker" || return 1
    rc=0
    # The take is tied to the folder even if Git now discovers another root.
    git -C "$folder/audio" init -q || return 1
    out=$(_claim_fenced_job_of mixer) || rc=$?
    assert_eq 0 "$rc" "resolve the live take" || return 1
    assert_eq studio/sound "$out" "same job through the second name" || return 1
    out=$(_launch_checkout_gate mixer "$SESSIONS_ROOT/mixer" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "final gate refuses" || return 1
    assert_eq "Error: fenced job studio/sound is taken by audio; open it with: cs audio" "$out" "name the live take" || return 1
)

run_test test_fenced_gate_by_identity

test_release_beside_unknown() (
    local folder key base rc=0 out
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    mkdir "$base/fenced/unknown" || return 1
    echo unknown > "$base/fenced/unknown/claim" || return 1
    echo keep > "$base/fenced/state" || return 1
    out=$(_claim_release "$key/fenced/studio@paint" studio paint 2>&1) || rc=$?
    assert_eq 0 "$rc" "own reservation released" || return 1
    assert_eq "Warning: cannot classify reservation in $base/fenced/unknown" "$out" "no false failure" || return 1
    assert_not_exists "$base/fenced/studio@paint" "own facts gone" || return 1
    assert_eq unknown "$(cat "$base/fenced/unknown/claim")" "unknown untouched" || return 1
    assert_eq keep "$(cat "$base/fenced/state")" "shared history retained" || return 1
)

run_test test_release_beside_unknown

test_stale_token_recovery() (
    local folder key base dir gen token out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    dir="$base/fenced/studio@paint"
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    _reserve paint game art/ || return 1
    gen=$(_claim_generation "$dir") || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    rmdir "$SESSIONS_ROOT/studio/.cs/local/jobs/paint" || return 1
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "stale take blocks launch" || return 1
    assert_eq "Taker token $token points to $dir (generation $gen, member-id $(_claim_identity "$folder"))." "$(printf '%s\n' "$out" | head -1)" "identify both records" || return 1
    assert_eq " && rm -- $(printf '%q' "$token")" "$(_claim_stale_token_cleanup "$dir")" "matching token cleanup" || return 1
    printf '%s\037%s\037%s\n' "$key/fenced/studio@paint" "$gen" "$(_claim_identity "$folder/audio")" > "$token" || return 1
    assert_eq "" "$(_claim_stale_token_cleanup "$dir")" "leave other identities alone" || return 1
    _claim_drop_taker "$dir" "$gen" || return 1
    assert_file_exists "$token" "release preserves a different identity" || return 1
    printf '%s\037%s\037%s\n' "$key/fenced/studio@paint" 00000000000000000000000000000000 "$(_claim_identity "$folder")" > "$token" || return 1
    assert_eq "" "$(_claim_stale_token_cleanup "$dir")" "leave other generations alone" || return 1
    assert_file_exists "$token" "no automatic removal" || return 1
)

run_test test_stale_token_recovery

test_snapshot_after_cancel() (
    local folder key base dir gen ref
    _reservation_fixture || return 1
    ref="$key/fenced/studio@paint"
    dir="$base/fenced/studio@paint"
    _reserve paint game art/ || return 1
    gen=$(_claim_generation "$dir") || return 1
    printf '?? old.txt\0' > "$dir/snapshot" || return 1
    _claim_cancel "$dir" studio paint "$gen" || return 1
    # Simulate the mutex step failing after cancellation.
    echo notes > "$folder/notes.txt" || return 1
    _reserve paint game art/ || return 1
    gen=$(_claim_generation "$dir") || return 1
    _claim_take "$ref" studio paint spawn game "$gen" || return 1
    assert_eq '?? notes.txt' "$(tr '\000' '\n' < "$dir/snapshot")" "fresh snapshot" || return 1
)

run_test test_snapshot_after_cancel

test_unreadable_token_paths() (
    local folder key base tokens out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    tokens="$SESSIONS_ROOT/.checkouts/.takers"
    mkdir -p "$tokens" || return 1
    printf 'unknown\n' > "$tokens/game" || return 1
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse malformed token" || return 1
    assert_eq "Cannot read a valid taker token at $tokens/game. Only after confirming all writers stopped and the token is invalid, remove it with: rm -- $tokens/game"$'\n'"Error: cannot verify the fenced take of game; it cannot start" "$out" "token path" || return 1
    mv "$tokens" "$tokens.saved" || return 1
    : > "$tokens"
    rc=0
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "refuse unlistable folder" || return 1
    assert_eq "Cannot list taker tokens in $tokens."$'\n'"Check the owner and permissions of $tokens and make it a directory cs can list again."$'\n'"Error: cannot verify the fenced take of game; it cannot start" "$out" "folder path" || return 1
)

run_test test_unreadable_token_paths

test_printed_stale_recovery() (
    local folder key base dir gen token out rc=0 recovery expected
    local CS_SESSIONS_ROOT="$TEST_TMPDIR/space 'root" quoted="$TEST_TMPDIR/space\ \'root/.checkouts"
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/52-spawn.sh" || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    warn() { printf '%s\n' "$1" >&2; }
    dir="$base/fenced/studio@paint"
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    _reserve paint game art/ || return 1
    gen=$(_claim_generation "$dir") || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    rmdir "$SESSIONS_ROOT/studio/.cs/local/jobs/paint" || return 1
    recovery="after confirming all writers stopped, remove the stale claim and token with: rm -r $quoted/$key/fenced/studio@paint && rm -- $quoted/.takers/game"
    out=$(_reserve other game docs/ 2>&1) || rc=$?
    assert_eq 1 "$rc" "stale reservation refused" || return 1
    assert_eq "$recovery" "${out##*gone; }" "publication recovery" || return 1
    expected="The claim of job studio/paint on audio's checkout is stale (its job folder is gone); $recovery"
    out=$(_launch_checkout_gate audio "$SESSIONS_ROOT/audio" "" 2>&1) || return 1
    assert_eq "$expected" "$out" "launch recovery" || return 1
    out=$(CS_TMUX_BIN=/usr/bin/false _spawn_precheck audio 2>&1) || return 1
    assert_eq "$expected" "$out" "spawn recovery" || return 1
    out=$(_claim_token_detail "$token" 2>&1) || return 1
    assert_eq "After${recovery#after}" "$(printf '%s\n' "$out" | sed -n 2p)" "matching claim" || return 1
    mv "$token" "$TEST_TMPDIR/token" || return 1
    out=$(_launch_checkout_gate audio "$SESSIONS_ROOT/audio" "" 2>&1) || return 1
    assert_eq "The claim of job studio/paint on audio's checkout is stale (its job folder is gone); after confirming all writers stopped, remove the stale claim with: rm -r $quoted/$key/fenced/studio@paint" "$out" "claim only" || return 1
    mv "$TEST_TMPDIR/token" "$token" || return 1
    mv "$dir" "$TEST_TMPDIR/retired" || return 1
    out=$(_claim_token_detail "$token" 2>&1) || return 1
    assert_eq "Only after verifying the claim is gone and all writers stopped, remove the unchanged token with: rm -- $quoted/.takers/game" "$(printf '%s\n' "$out" | sed -n 2p)" "missing claim" || return 1
)

run_test test_printed_stale_recovery

test_retire_before_token() (
    local folder key base dir gen out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    mkdir "$dir/snapshot" || return 1
    out=$(_claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" 2>&1) || rc=$?
    assert_eq 1 "$rc" "cannot retire snapshot" || return 1
    assert_eq "Error: cannot retire the previous snapshot in $dir" "$(printf '%s\n' "$out" | tail -1)" "retirement failed" || return 1
    assert_not_exists "$SESSIONS_ROOT/.checkouts/.takers/game" "no leaked token" || return 1
    rmdir "$dir/snapshot" || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    assert_file_exists "$dir/taken" "retry succeeds" || return 1
)

run_test test_retire_before_token

test_taken_folder_without_original_link() (
    local folder key base gen out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    _reserve sound audio music/ || return 1
    gen=$(_claim_generation "$base/fenced/studio@sound") || return 1
    _claim_take "$key/fenced/studio@sound" studio sound spawn audio "$gen" || return 1
    ln -s "$folder/audio" "$SESSIONS_ROOT/mixer" || return 1
    git -C "$folder/audio" init -q || return 1
    rm "$SESSIONS_ROOT/audio" || return 1
    out=$(_claim_fenced_job_of mixer) || rc=$?
    assert_eq 0 "$rc" "recorded identity found" || return 1
    assert_eq studio/sound "$out" "original link gone" || return 1
    ln -s "$folder" "$SESSIONS_ROOT/audio" || return 1
    out=$(_launch_checkout_gate mixer "$SESSIONS_ROOT/mixer" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "original link changed" || return 1
    assert_eq "Error: fenced job studio/sound is taken by audio, which no longer names this folder; mixer cannot start" "$out" "nested checkout still occupied" || return 1
    rm "$SESSIONS_ROOT/audio" || return 1
    out=$(_claim_fenced_job_of game 2>&1) || return 1
    assert_eq "" "$out" "nonmember stays free" || return 1
    local claim="$base/fenced/studio@sound"
    chmod 000 "$claim" || return 1
    rc=0
    out=$(_claim_fenced_job_of mixer 2>&1) || rc=$?
    chmod 700 "$claim" || return 1
    assert_eq 2 "$rc" "unlistable claim blocks renamed taker" || return 1
    assert_eq "Cannot check claim folder $claim for taker token $SESSIONS_ROOT/.checkouts/.takers/audio." "$out" "no removal advice" || return 1
    mv "$base/fenced/studio@sound" "$TEST_TMPDIR/retired" || return 1
    rc=0
    out=$(_claim_fenced_job_of mixer 2>&1) || rc=$?
    assert_eq 2 "$rc" "unresolved token is occupied" || return 1
    local token="$SESSIONS_ROOT/.checkouts/.takers/audio"
    assert_eq "Taker token $token points to $base/fenced/studio@sound (generation $gen, member-id $(_claim_identity "$folder/audio"))."$'\n'"Only after verifying the claim is gone and all writers stopped, remove the unchanged token with: rm -- $token" "$out" "missing claim recovery" || return 1
    rc=0
    out=$(_claim_fenced_job_of game 2>&1) || rc=$?
    assert_eq 0 "$rc" "token identity excludes another folder" || return 1
    assert_eq "" "$out" "other folder stays quiet" || return 1
)

run_test test_taken_folder_without_original_link

test_stray_and_replaced_tokens() (
    local folder key base tokens dir out rc=0 old=11111111111111111111111111111111
    _reservation_fixture || return 1
    tokens="$SESSIONS_ROOT/.checkouts/.takers"
    mkdir -p "$tokens" "$SESSIONS_ROOT/solo" || return 1
    touch "$tokens/.DS_Store" "$tokens/notes.txt" || return 1
    out=$(_claim_fenced_job_of solo 2>&1) || rc=$?
    assert_eq 0 "$rc" "stray files ignored" || return 1
    assert_eq "" "$out" "quiet open" || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    printf '%s\037%s\037%s\n' "$key/fenced/studio@paint" "$old" "$(_claim_identity "$folder")" > "$tokens/ghost" || return 1
    out=$(_claim_fenced_job_of solo 2>&1) || return 1
    assert_eq "" "$out" "different identity" || return 1
    out=$(_claim_fenced_job_of game 2>&1) || rc=$?
    assert_eq 2 "$rc" "possible owner stays blocked" || return 1
    assert_eq "Taker token $tokens/ghost points to $dir (generation $old, member-id $(_claim_identity "$folder"))."$'\n'"Only after confirming all writers stopped and the token no longer owns this claim, remove the unchanged token with: rm -- $tokens/ghost" "$out" "never remove replacement claim" || return 1
)

run_test test_stray_and_replaced_tokens

test_incomplete_missing_job() (
    local folder key base dir gen token out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    mkdir -p "${token%/*}" || return 1
    printf '%s\037%s\037%s\n' "$key/fenced/studio@paint" "$gen" "$(_claim_identity "$folder")" > "$token" || return 1
    rmdir "$SESSIONS_ROOT/studio/.cs/local/jobs/paint" || return 1
    out=$(_claim_check_incomplete game 2>&1) || rc=$?
    assert_eq 1 "$rc" "missing job refused" || return 1
    assert_eq "Error: fenced take of studio/paint is stale (its job folder is gone); after confirming all writers stopped, remove the stale claim and token with: rm -r $dir && rm -- $token" "$out" "recover without job-close" || return 1
)

run_test test_incomplete_missing_job

test_incomplete_launch_advice() (
    local folder key base dir gen token out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    mkdir -p "${token%/*}" || return 1
    printf '%s\037%s\037%s\n' "$key/fenced/studio@paint" "$gen" "$(_claim_identity "$folder")" > "$token" || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "incomplete launch refused" || return 1
    assert_eq "Error: fenced take of studio/paint is incomplete. Do not retry or re-send. If the attempt has stopped and the job is not taken, run cs -group job-close paint --as abandoned in studio. This closes the job. Create it again with cs -group job-new." "$out" "same advice as send" || return 1
    local hint="$out"
    ln -s "$folder" "$SESSIONS_ROOT/alias" || return 1
    rc=0
    out=$(_launch_checkout_gate alias "$SESSIONS_ROOT/alias" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "alias refused" || return 1
    assert_eq "$hint" "$out" "same recovery through alias" || return 1
    rc=0
    out=$( ( _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" retry ) 2>&1 ) || rc=$?
    assert_eq 1 "$rc" "retry refused" || return 1
    assert_eq "$hint" "$out" "single retry recovery" || return 1
)

run_test test_incomplete_launch_advice

test_missing_session_identity() (
    local folder key base dir gen token out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    mkdir -p "${token%/*}" || return 1
    printf '%s\037%s\037%s\n' "$key/fenced/studio@paint" "$gen" "$(_claim_identity "$folder")" > "$token" || return 1
    out=$(_claim_fenced_job_of absent 2>&1) || rc=$?
    assert_eq 2 "$rc" "missing session identity" || return 1
    assert_eq "Cannot check session folder $SESSIONS_ROOT/absent." "$out" "name the folder" || return 1
)

run_test test_missing_session_identity

test_sweep_reports_all_unknowns() (
    local folder key base out rc=0
    _reservation_fixture || return 1
    warn() { printf 'notice %s\n' "$1" >&2; }
    mkdir -p "$base/fenced/yy" || return 1
    touch "$base/fenced/yy/claim" "$base/fenced/state" || return 1
    ln -s missing "$base/fenced/zz" || return 1
    out=$(_claim_sweep_fenced "$base/fenced" 2>&1) || rc=$?
    assert_eq 0 "$rc" "release still succeeds" || return 1
    assert_eq "notice Warning: cannot classify reservation in $base/fenced/yy"$'\n'"notice Warning: cannot classify reservation in $base/fenced/zz" "$out" "both warnings through warn" || return 1
    assert_file_exists "$base/fenced/state" "history retained" || return 1
)

run_test test_sweep_reports_all_unknowns

test_release_unlistable_takers() (
    local folder key base dir gen token out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    echo 'outcome: abandoned' > "$SESSIONS_ROOT/studio/.cs/local/jobs/paint/outcome" || return 1
    chmod 000 "${token%/*}" || return 1
    if [ -r "${token%/*}" ]; then
        chmod 700 "${token%/*}" || return 1
        return 77
    fi
    out=$(_claim_release "$key/fenced/studio@paint" studio paint 2>&1) || rc=$?
    chmod 700 "${token%/*}" || return 1
    assert_eq 0 "$rc" "release succeeds" || return 1
    assert_eq "Warning: cannot check $token. Only after confirming all writers stopped and the token still names $key/fenced/studio@paint generation $gen member-id $(_claim_identity "$folder"), remove the unchanged token with: rm -- $token" "$out" "token recovery" || return 1
    assert_not_exists "$dir/claim" "claim retired" || return 1
    assert_file_exists "$token" "unchecked token stays" || return 1
)

run_test test_release_unlistable_takers

test_broken_neighbor_of_take() (
    local folder key base dir gen out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    mkdir "$base/fenced/studio@other" || return 1
    touch "$base/fenced/studio@other/claim" || return 1
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "broken neighbor refused" || return 1
    assert_eq "the claim in $base/fenced/studio@other is unreadable or lacks a line"$'\n'"Error: cannot verify the fenced take of game; it cannot start" "$out" "name only the broken folder" || return 1
)

run_test test_broken_neighbor_of_take

test_closed_take_recovery() (
    local folder key base dir gen out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    echo abandoned > "$SESSIONS_ROOT/studio/.cs/local/jobs/paint/outcome" || return 1
    out=$(_launch_checkout_gate game "$folder" "" 2>&1) || rc=$?
    assert_eq 1 "$rc" "closed take refused" || return 1
    assert_eq "Job studio/paint is closed. Run cs -group job-close paint again in studio to release its claim."$'\n'"Error: cannot verify the fenced take of game; it cannot start" "$out" "retry close" || return 1
)

run_test test_closed_take_recovery

test_all_unresolved_tokens() (
    local folder key base tokens dir gen=11111111111111111111111111111111 out rc=0 first last
    _reservation_fixture || return 1
    tokens="$SESSIONS_ROOT/.checkouts/.takers"
    dir="$base/fenced/studio@paint"
    mkdir -p "$tokens" || return 1
    printf '%s\037%s\037%s\n' "$key/fenced/studio@paint" "$gen" "$(_claim_identity "$folder")" > "$tokens/alpha" || return 1
    cp "$tokens/alpha" "$tokens/beta" || return 1
    out=$(_claim_fenced_job_of game 2>&1) || rc=$?
    assert_eq 2 "$rc" "unresolved tokens block open" || return 1
    first="Taker token $tokens/alpha points to $dir (generation $gen, member-id $(_claim_identity "$folder"))."$'\n'"Only after verifying the claim is gone and all writers stopped, remove the unchanged token with: rm -- $tokens/alpha"
    last="Taker token $tokens/beta points to $dir (generation $gen, member-id $(_claim_identity "$folder"))."$'\n'"Only after verifying the claim is gone and all writers stopped, remove the unchanged token with: rm -- $tokens/beta"
    assert_eq "$first"$'\n'"$last" "$out" "both tokens reported" || return 1
)

run_test test_all_unresolved_tokens

test_missing_claim_token_identity() (
    local folder key base dir gen token out rc=0
    _reservation_fixture || return 1
    source "$SCRIPT_DIR/../lib/75-launch.sh" || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    token="$SESSIONS_ROOT/.checkouts/.takers/game"
    gen=$(_claim_generation "$dir") || return 1
    _claim_take "$key/fenced/studio@paint" studio paint spawn game "$gen" || return 1
    mkdir "$SESSIONS_ROOT/solo" || return 1
    git -C "$SESSIONS_ROOT/solo" init -q || return 1
    chmod 000 "$dir" || return 1
    out=$(_claim_fenced_job_of solo 2>&1) || rc=$?
    chmod 700 "$dir" || return 1
    assert_eq 0 "$rc" "unlistable claim excludes unrelated folder" || return 1
    assert_eq "" "$out" "no warning for unrelated folder" || return 1
    mv "$dir/claim" "$TEST_TMPDIR/descriptor" || return 1
    sed '/^member-id:/d' "$TEST_TMPDIR/descriptor" > "$dir/claim" || return 1
    out=$(_claim_fenced_job_of solo 2>&1) || return 1
    assert_eq "" "$out" "missing member-id uses token" || return 1
    mv "$dir" "$TEST_TMPDIR/retired" || return 1
    out=$(_launch_checkout_gate solo "$SESSIONS_ROOT/solo" "" 2>&1) || rc=$?
    assert_eq 0 "$rc" "unrelated session opens" || return 1
    assert_eq "" "$out" "quiet launch" || return 1
    out=$(_claim_fenced_job_of absent 2>&1) || rc=$?
    assert_eq 2 "$rc" "unreadable identity remains occupied" || return 1
    assert_eq "Cannot check session folder $SESSIONS_ROOT/absent." "$out" "missing folder" || return 1
    printf '%s\037%s\n' "$key/fenced/studio@paint" "$gen" > "$token" || return 1
    rc=0
    out=$(_claim_fenced_job_of solo 2>&1) || rc=$?
    assert_eq 2 "$rc" "missing token identity cannot exclude solo" || return 1
    printf '%s\037%s\037bad\n' "$key/fenced/studio@paint" "$gen" > "$token" || return 1
    rc=0
    out=$(_claim_fenced_job_of solo 2>&1) || rc=$?
    assert_eq 2 "$rc" "malformed token identity cannot exclude solo" || return 1
)

run_test test_missing_claim_token_identity

test_cancel_untaken_unlistable_takers() (
    local folder key base dir gen tokens out rc=0
    _reservation_fixture || return 1
    _reserve paint game art/ || return 1
    dir="$base/fenced/studio@paint"
    gen=$(_claim_generation "$dir") || return 1
    tokens="$SESSIONS_ROOT/.checkouts/.takers"
    mkdir -p "$tokens" || return 1
    chmod 000 "$tokens" || return 1
    if [ -r "$tokens" ]; then
        chmod 700 "$tokens" || return 1
        return 77
    fi
    out=$(_claim_cancel "$dir" studio paint "$gen" 2>&1) || rc=$?
    chmod 700 "$tokens" || return 1
    assert_eq 0 "$rc" "untaken cancellation succeeds" || return 1
    assert_eq "" "$out" "no token warning before take" || return 1
    assert_not_exists "$dir/claim" "untaken claim cancelled" || return 1
)

run_test test_cancel_untaken_unlistable_takers

report_results
