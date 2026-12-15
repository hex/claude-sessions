#!/usr/bin/env bash
# ABOUTME: Tests for shadow ref autosave in autosave-commits, session-end, and session-start hooks
# ABOUTME: Validates shadow ref creation, main branch isolation, crash recovery, and push protection

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

HOOKS_DIR="$SCRIPT_DIR/../hooks"

# Override setup for shadow ref testing (git repo with specific config)
setup() {
    TEST_TMPDIR="$(make_temp_dir test_shadow_ref)"
    export CLAUDE_SESSION_NAME="test-session"
    export CLAUDE_SESSION_DIR="$TEST_TMPDIR/session"
    export CLAUDE_SESSION_META_DIR="$CLAUDE_SESSION_DIR/.cs"
    export CS_TEST_SYNC=1  # Run hook git operations in foreground for testing
    # Model a cs-launched lead: the ref rename rides inside the rebind, which
    # the hook performs only for the claude cs exec'd into, matched by pid.
    export CS_LEAD_PID=$$
    export CLAUDE_PID=$$
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"  # for create_test_session_with_git

    mkdir -p "$CLAUDE_SESSION_DIR/.cs/local"
    mkdir -p "$CS_SESSIONS_ROOT"

    (
        cd "$CLAUDE_SESSION_DIR"
        git init -q
        git config user.email "test@test.com"
        git config user.name "Test"
        mkdir -p .cs/memory
        echo "# Session narrative" > .cs/memory/narrative.md
        echo "initial" > README.md
        git add -A
        git commit -q -m "Initial commit"
    )
}

teardown() {
    if [[ -n "$TEST_TMPDIR" ]] && [[ -d "$TEST_TMPDIR" ]]; then
        rm -rf "$TEST_TMPDIR"
    fi
    unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_TEST_SYNC CS_SESSIONS_ROOT 2>/dev/null || true
}

# ============================================================================
# autosave-commits.sh: shadow ref autosave
# ============================================================================

test_autosave_creates_shadow_ref() {
    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"

    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 >/dev/null 2>&1; then
        echo "  FAIL: refs/worktree/cs/session/<uuid> should exist after autosave"
        return 1
    fi
}

test_autosave_keeps_edits_when_git_ignores_cs() {
    local s="$CLAUDE_SESSION_DIR" uuid=22222222-2222-2222-2222-222222222222
    git -C "$s" rm -q --cached .cs/memory/narrative.md || return 1
    printf '.cs/\n' > "$s/.gitignore" || return 1
    git -C "$s" add .gitignore || return 1
    git -C "$s" -c user.email=a@example.com commit -qm "Ignore session files" || return 1
    printf 'edited before the crash\n' > "$s/README.md" || return 1

    echo '{"session_id":"'"$uuid"'","tool_name":"Write","tool_input":{"file_path":"'"$s/README.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh" || return 1

    git -C "$s" show "refs/worktree/cs/session/$uuid:README.md" | cmp - <(printf 'edited before the crash\n') \
        || { echo "  FAIL: the autosave must hold the exact README edit when git ignores .cs/"; return 1; }
}

test_autosave_does_not_touch_main() {
    local head_before head_after
    head_before=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"

    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    head_after=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    if [[ "$head_before" != "$head_after" ]]; then
        echo "  FAIL: HEAD should not change after autosave"
        echo "    before: $head_before"
        echo "    after:  $head_after"
        return 1
    fi
}

test_autosave_chains_multiple_saves() {
    echo "## First" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    local ref_after_first
    ref_after_first=$(git -C "$CLAUDE_SESSION_DIR" rev-parse refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 2>/dev/null || echo "none")

    echo "## Second" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    local ref_after_second
    ref_after_second=$(git -C "$CLAUDE_SESSION_DIR" rev-parse refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 2>/dev/null || echo "none")

    if [[ "$ref_after_first" = "$ref_after_second" ]]; then
        echo "  FAIL: shadow ref should advance after second autosave"
        return 1
    fi

    local parent
    parent=$(git -C "$CLAUDE_SESSION_DIR" log --format=%P -1 refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 2>/dev/null || echo "")
    if [[ "$parent" != "$ref_after_first" ]]; then
        echo "  FAIL: second autosave should chain onto first"
        echo "    expected parent: $ref_after_first"
        echo "    actual parent:   $parent"
        return 1
    fi
}

test_autosave_stamps_base_head() {
    local head
    head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    local msg
    msg=$(git -C "$CLAUDE_SESSION_DIR" log -1 --format=%B refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 2>/dev/null || true)
    case "$msg" in
        *"cs-base: $head"*) return 0 ;;
        *) echo "  FAIL: autosave commit should record the base HEAD as 'cs-base: $head'"
           echo "    message: $msg"
           return 1 ;;
    esac
}

test_autosave_writes_per_conversation_ref() {
    local uuid="11111111-1111-1111-1111-111111111111"
    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"'"$uuid"'","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$uuid" >/dev/null 2>&1; then
        echo "  FAIL: autosave should write refs/worktree/cs/session/<uuid>"; return 1
    fi
    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/auto >/dev/null 2>&1; then
        echo "  FAIL: autosave must no longer write the shared refs/worktree/cs/auto"; return 1
    fi
    local msg
    msg=$(git -C "$CLAUDE_SESSION_DIR" log -1 --format=%B "refs/worktree/cs/session/$uuid" 2>/dev/null || true)
    case "$msg" in *"cs-base: "*) : ;; *) echo "  FAIL: per-conversation autosave must keep the cs-base trailer"; return 1 ;; esac
}

# A HEAD that moves while the snapshot is in flight must not relabel the OLD
# tree as sitting on the NEW head: crash recovery reads cs-base to decide
# whether a whole-tree restore is safe. Stage the move with a git shim that
# advances HEAD the moment the hook asks for write-tree — the exact window an
# integrate's fast-forward can land in.
test_autosave_labels_the_head_it_started_from() {
    local real_git shim_dir head_before
    real_git=$(command -v git)
    shim_dir="$TEST_TMPDIR/shim"
    mkdir -p "$shim_dir"
    cat > "$shim_dir/git" << SHIM
#!/usr/bin/env bash
if [ "\${1:-}" = "write-tree" ]; then
    ( unset GIT_INDEX_FILE; "$real_git" commit -q --allow-empty -m moved ) >/dev/null 2>&1
fi
exec "$real_git" "\$@"
SHIM
    chmod +x "$shim_dir/git"
    head_before=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | PATH="$shim_dir:$PATH" bash "$HOOKS_DIR/autosave-commits.sh"

    # Positive control: the shim really moved HEAD, or the test proves nothing.
    [ "$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)" != "$head_before" ] \
        || { echo "  FAIL: the shim did not move HEAD; the test staged nothing"; return 1; }
    local msg
    msg=$(git -C "$CLAUDE_SESSION_DIR" log -1 --format=%B refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 2>/dev/null || true)
    case "$msg" in
        *"cs-base: $head_before"*) return 0 ;;
        *) echo "  FAIL: cs-base must be the HEAD at hook start ($head_before)"
           echo "    message: $msg"
           return 1 ;;
    esac
}

# An integrate in progress holds <common-dir>/cs/integrate.lock. A snapshot
# taken mid-merge is garbage, so the hook skips — never waits, never steals.
test_autosave_skips_while_the_integrate_lock_is_held() {
    mkdir -p "$CLAUDE_SESSION_DIR/.git/cs/integrate.lock"
    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"
    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 >/dev/null 2>&1; then
        echo "  FAIL: no snapshot may be written while the integrate lock is held"; return 1
    fi
    assert_dir "$CLAUDE_SESSION_DIR/.git/cs/integrate.lock" "the hook must not remove a lock it does not hold" || return 1
}

# The hook's lock take is the claim, not the mkdir: with a mkdir that says yes
# to a directory an integrate holds (Ubuntu 26.04's uutils mkdir, racing), the
# hook must still skip the snapshot and leave the lock to its holder.
test_autosave_skips_a_held_lock_although_mkdir_lies() {
    local shim="$TEST_TMPDIR/liar" real_mkdir
    real_mkdir=$(command -v mkdir)
    mkdir -p "$shim" "$CLAUDE_SESSION_DIR/.git/cs/integrate.lock"
    : > "$CLAUDE_SESSION_DIR/.git/cs/integrate.lock/.claim"
    printf '#!/usr/bin/env bash\n[ -d "${!#}" ] && exit 0\nexec "%s" "$@"\n' "$real_mkdir" > "$shim/mkdir"
    chmod +x "$shim/mkdir"
    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | PATH="$shim:$PATH" bash "$HOOKS_DIR/autosave-commits.sh"
    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 >/dev/null 2>&1; then
        echo "  FAIL: no snapshot may be written while the integrate lock is held"; return 1
    fi
    assert_file_exists "$CLAUDE_SESSION_DIR/.git/cs/integrate.lock/.claim" "the holder's claim stays" || return 1
}

test_autosave_holds_the_lock_during_the_snapshot_and_releases_it() {
    # Observe the lock at write-tree time through a git shim; a release
    # assertion alone passes when no lock is ever taken.
    local real_git shim_dir
    real_git=$(command -v git)
    shim_dir="$TEST_TMPDIR/shim"
    mkdir -p "$shim_dir"
    cat > "$shim_dir/git" << SHIM
#!/usr/bin/env bash
if [ "\${1:-}" = "write-tree" ]; then
    if [ -d .git/cs/integrate.lock ]; then echo held > "$TEST_TMPDIR/lock-seen"; else echo absent > "$TEST_TMPDIR/lock-seen"; fi
fi
exec "$real_git" "\$@"
SHIM
    chmod +x "$shim_dir/git"
    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | PATH="$shim_dir:$PATH" bash "$HOOKS_DIR/autosave-commits.sh"
    git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/session/22222222-2222-2222-2222-222222222222 >/dev/null 2>&1 \
        || { echo "  FAIL: snapshot should have been written"; return 1; }
    assert_eq "held" "$(cat "$TEST_TMPDIR/lock-seen" 2>/dev/null)" "the lock is held while the tree is written" || return 1
    assert_not_exists "$CLAUDE_SESSION_DIR/.git/cs/integrate.lock" "the hook releases the lock after the snapshot" || return 1
}

test_autosave_skips_malformed_session_id() {
    echo "## New Finding" >> "$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"
    echo '{"session_id":"not-a-uuid","tool_name":"Edit","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/.cs/memory/narrative.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"
    local n
    n=$(git -C "$CLAUDE_SESSION_DIR" for-each-ref --format='%(refname)' 'refs/worktree/cs/session/' 2>/dev/null | grep -c . || true)
    if [ "${n:-0}" -ne 0 ]; then
        echo "  FAIL: a non-UUID session_id must create no session ref (found $n)"; return 1
    fi
}

# ============================================================================
# session-end.sh: clean commit + shadow ref cleanup
# ============================================================================

# A clean session end removes the ending conversation's own autosave ref.
test_session_end_deletes_shadow_ref() {
    local me="ffffffff-ffff-ffff-ffff-ffffffffffff"
    (
        cd "$CLAUDE_SESSION_DIR"
        tree=$(git write-tree)
        commit=$(echo "autosave" | git commit-tree "$tree")
        git update-ref "refs/worktree/cs/session/$me" "$commit"
    )

    echo '{"session_id":"'"$me"'"}' | bash "$HOOKS_DIR/session-end.sh"

    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$me" >/dev/null 2>&1; then
        echo "  FAIL: the conversation's own ref should be deleted after session end"
        return 1
    fi
}

test_session_end_deletes_only_own_conversation_ref() {
    local me="dddddddd-dddd-dddd-dddd-dddddddddddd"
    local sib="eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"
    (
        cd "$CLAUDE_SESSION_DIR"
        tree=$(git write-tree)
        for u in "$me" "$sib"; do
            c=$(echo "autosave" | git commit-tree "$tree")
            git update-ref "refs/worktree/cs/session/$u" "$c"
        done
    )
    echo '{"session_id":"'"$me"'"}' | bash "$HOOKS_DIR/session-end.sh"

    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$me" >/dev/null 2>&1; then
        echo "  FAIL: session-end must delete the ending conversation's own ref"; return 1
    fi
    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$sib" >/dev/null 2>&1; then
        echo "  FAIL: session-end must NOT delete a sibling conversation's ref"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$sib" 2>/dev/null || true
}

# ============================================================================
# session-start.sh: crash recovery + push protection
# ============================================================================

# Recovery injects context for the conversation's own crashed ref without
# auto-restoring, and preserves the ref until the user decides.
test_recovery_detects_crash_and_injects_context() {
    (
        cd "$CLAUDE_SESSION_DIR"
        echo "recovered content" > recovered.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add recovered.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX"
        commit=$(echo "autosave" | git commit-tree "$tree")
        git update-ref refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 "$commit"
        rm recovered.txt
    )

    if [[ -f "$CLAUDE_SESSION_DIR/recovered.txt" ]]; then
        echo "  FAIL: recovered.txt should not exist before recovery"
        return 1
    fi

    local output
    output=$(echo '{"session_id":"10000000-0000-0000-0000-000000000001","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)

    if [[ -f "$CLAUDE_SESSION_DIR/recovered.txt" ]]; then
        echo "  FAIL: recovered.txt should NOT be auto-restored (ask user first)"
        return 1
    fi

    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 >/dev/null 2>&1; then
        echo "  FAIL: refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 should still exist until user decides"
        return 1
    fi

    if ! grep -q "CRASH RECOVERY" <<< "$output"; then
        echo "  FAIL: hook output should contain CRASH RECOVERY context"
        echo "  Output: $(echo "$output" | head -5)"
        return 1
    fi

    git -C "$CLAUDE_SESSION_DIR" update-ref -d refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 2>/dev/null || true
}

# A going unattended run has nobody to answer whether to restore or discard,
# so the crash context asks nothing and has the run park the choice, keeping
# the commands for the person who checks the run; it neither restores nor
# discards. A run done or parked asks, as a person may be back.
test_recovery_in_a_going_run_parks_the_choice() {
    local ref=refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 run state output
    run="$CS_SESSIONS_ROOT/.unattended/$CLAUDE_SESSION_NAME"
    mkdir -p "$run"
    for state in running verifying 'done' parked; do
        printf '%s\n' "$state" > "$run/state"
        (
            cd "$CLAUDE_SESSION_DIR"
            echo "recovered content" > recovered.txt
            TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
            cp .git/index "$TEMP_INDEX"
            GIT_INDEX_FILE="$TEMP_INDEX" git add recovered.txt
            tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
            rm -f "$TEMP_INDEX"
            commit=$(printf 'autosave\n\ncs-base: %s\n' "$(git rev-parse HEAD)" | git commit-tree "$tree")
            git update-ref "$ref" "$commit"
            rm recovered.txt
        )
        output=$(echo '{"session_id":"10000000-0000-0000-0000-000000000001","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
            | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)
        assert_output_contains "$output" "CRASH RECOVERY" "$state: fixture: the crash is found" || return 1
        assert_output_contains "$output" "To restore, run:" "$state: the restore command is still given" || return 1
        [ ! -e "$CLAUDE_SESSION_DIR/recovered.txt" ] || { echo "  FAIL: $state: the snapshot was restored"; return 1; }
        git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "$ref" > /dev/null || { echo "  FAIL: $state: the snapshot was discarded"; return 1; }
        case "$state" in
            running|verifying)
                assert_output_contains "$output" "IMPORTANT: nobody can answer in this unattended run whether to restore or discard these changes, so do neither: write them, with the commands below, to .cs/local/unattended/notes/parked.md, then go on with the work." "$state: the choice is parked" || return 1
                assert_output_not_contains "$output" "AskUserQuestion" "$state: no ask" || return 1 ;;
            *)
                assert_output_contains "$output" "ask the user (use AskUserQuestion) whether to restore or discard these changes" "$state: a run that ended asks" || return 1 ;;
        esac
        git -C "$CLAUDE_SESSION_DIR" update-ref -d "$ref"
    done
}

# A going run goes on writing after it parks the crash choice: each write
# moves the conversation's autosave ref and SessionEnd deletes it. The
# commands the run parks must still restore the crashed snapshot after both,
# the blanket restore while HEAD sits on the snapshot's base and the per-file
# one once the run has committed, and a restore removes what kept it.
test_recovery_parked_by_a_going_run_restores_after_the_run_writes_and_ends() {
    local uuid=10000000-0000-0000-0000-000000000001 run head context cmd case_
    run="$CS_SESSIONS_ROOT/.unattended/$CLAUDE_SESSION_NAME"
    mkdir -p "$run"
    printf 'running\n' > "$run/state"
    for case_ in base moved; do
        head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)
        (
            cd "$CLAUDE_SESSION_DIR"
            echo "recovered content" > recovered.txt
            TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
            cp .git/index "$TEMP_INDEX"
            GIT_INDEX_FILE="$TEMP_INDEX" git add recovered.txt
            tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
            rm -f "$TEMP_INDEX"
            commit=$(printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree")
            git update-ref "refs/worktree/cs/session/$uuid" "$commit"
            rm recovered.txt
        )
        [ "$case_" = base ] || (cd "$CLAUDE_SESSION_DIR" && echo "$case_" >> README.md && git commit -qam "the run's commit")
        context=$(echo '{"session_id":"'"$uuid"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
            | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null | jq -r '.hookSpecificOutput.additionalContext')
        assert_output_contains "$context" "nobody can answer in this unattended run" "$case_: fixture: the choice is parked" || return 1

        echo "the run's work" > "$CLAUDE_SESSION_DIR/work-$case_.txt"
        echo '{"session_id":"'"$uuid"'","tool_name":"Write","tool_input":{"file_path":"'"$CLAUDE_SESSION_DIR/work-$case_.txt"'"}}' \
            | bash "$HOOKS_DIR/autosave-commits.sh"
        echo '{"session_id":"'"$uuid"'","cwd":"'"$CLAUDE_SESSION_DIR"'","source":"user_exit","hook_event_name":"SessionEnd"}' \
            | bash "$HOOKS_DIR/session-end.sh" > /dev/null 2>&1
        ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$uuid" > /dev/null \
            || { echo "  FAIL: $case_: fixture: SessionEnd deletes the autosave ref"; return 1; }

        case "$case_" in
            base) cmd=$(sed -n 's/.*To restore, run: //p' <<< "$context") ;;
            moved) cmd=$(sed -n 's/.*Inspect and restore per file, e.g.: .* then //p' <<< "$context"); cmd=${cmd//<file>/recovered.txt} ;;
        esac
        [ -n "$cmd" ] || { echo "  FAIL: $case_: no restore command in the context"; return 1; }
        bash -c "$cmd" > /dev/null 2>&1 || true
        assert_eq "recovered content" "$(cat "$CLAUDE_SESSION_DIR/recovered.txt" 2>/dev/null)" "$case_: the parked command restores the crashed snapshot" || return 1
        if [ "$case_" = base ]; then
            assert_eq "" "$(git -C "$CLAUDE_SESSION_DIR" for-each-ref --format='%(refname)' refs/worktree/cs/)" "$case_: the restore leaves no ref behind" || return 1
        else
            cmd=$(sed -n 's/.*To discard the snapshot once reviewed, run: //p' <<< "$context")
            bash -c "$cmd" > /dev/null 2>&1 || true
            assert_eq "" "$(git -C "$CLAUDE_SESSION_DIR" for-each-ref --format='%(refname)' refs/worktree/cs/)" "$case_: the discard leaves no ref behind" || return 1
        fi
        rm -f "$CLAUDE_SESSION_DIR/recovered.txt"
    done
}

# The pin is a ref of the run's worktree alone, which a git gc run from the
# base checkout counts as no root. The pin's reflog is what that gc does
# count: with it the crashed snapshot outlives a gc from the base that prunes
# every unreachable object older than two weeks, and the parked restore still
# finds it.
test_recovery_pin_holds_the_snapshot_against_a_gc_from_the_base() {
    local uuid=10000000-0000-0000-0000-000000000001 base="$CLAUDE_SESSION_DIR" wt="$TEST_TMPDIR/wt" run head commit context cmd
    git -C "$base" config core.logAllRefUpdates true
    git -C "$base" worktree add -q -b cs/task "$wt" || { echo "  FAIL: fixture: no worktree"; return 1; }
    mkdir -p "$wt/.cs/local"
    run="$CS_SESSIONS_ROOT/.unattended/$CLAUDE_SESSION_NAME"
    mkdir -p "$run"
    printf 'running\n' > "$run/state"
    head=$(git -C "$wt" rev-parse HEAD)
    commit=$(
        cd "$wt" || exit 1
        echo "recovered content" > recovered.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp "$(git rev-parse --git-dir)/index" "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add recovered.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX" recovered.txt
        printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree"
    )
    git -C "$wt" update-ref "refs/worktree/cs/session/$uuid" "$commit" || { echo "  FAIL: fixture: no autosave ref"; return 1; }
    context=$(echo '{"session_id":"'"$uuid"'","source":"resume","cwd":"'"$wt"'","hook_event_name":"SessionStart"}' \
        | CLAUDE_SESSION_DIR="$wt" CLAUDE_SESSION_META_DIR="$wt/.cs" bash "$HOOKS_DIR/session-start.sh" 2>/dev/null \
        | jq -r '.hookSpecificOutput.additionalContext')
    assert_output_contains "$context" "nobody can answer in this unattended run" "fixture: the choice is parked" || return 1
    assert_eq "$commit" "$(git -C "$wt" rev-parse -q --verify "refs/worktree/cs/parked/$commit")" "fixture: the hook pins the snapshot" || return 1
    # The run wrote on and ended, so its autosave ref is gone, and every
    # object is older than gc's two weeks. Nothing writes an object after
    # the backdating: a fresh one would keep what it names.
    git -C "$wt" update-ref -d "refs/worktree/cs/session/$uuid"
    find "$base/.git/objects" -type f -exec touch -t 200001010000 {} +
    git -C "$base" -c gc.pruneExpire=2.weeks.ago -c gc.reflogExpire=90.days -c gc.reflogExpireUnreachable=30.days gc -q \
        || { echo "  FAIL: fixture: git gc in the base failed"; return 1; }
    assert_eq "commit" "$(git -C "$wt" cat-file -t "$commit" 2>/dev/null)" "the snapshot outlives a gc from the base" || return 1
    cmd=$(sed -n 's/.*To restore, run: //p' <<< "$context")
    [ -n "$cmd" ] || { echo "  FAIL: no restore command in the context"; return 1; }
    bash -c "$cmd" > /dev/null 2>&1 || true
    assert_eq "recovered content" "$(cat "$wt/recovered.txt" 2>/dev/null)" "the parked command restores the snapshot after the gc" || return 1
    assert_eq "" "$(git -C "$wt" for-each-ref --format='%(refname)' refs/worktree/cs/)" "the restore leaves no ref behind" || return 1
    [ ! -e "$(git -C "$wt" rev-parse --git-path "logs/refs/worktree/cs/parked/$commit")" ] \
        || { echo "  FAIL: the restore leaves the pin's reflog behind"; return 1; }
}

# The blanket restore names why it refuses. With the pin gone, as after a
# discard, it says the snapshot is gone, restores nothing and does not blame
# HEAD, which still sits on the snapshot's base.
test_recovery_restore_says_the_snapshot_is_gone_when_its_pin_is() {
    local uuid=10000000-0000-0000-0000-000000000001 run head commit pin context cmd said
    run="$CS_SESSIONS_ROOT/.unattended/$CLAUDE_SESSION_NAME"
    mkdir -p "$run"
    printf 'running\n' > "$run/state"
    head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)
    commit=$(
        cd "$CLAUDE_SESSION_DIR" || exit 1
        echo "recovered content" > recovered.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add recovered.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX" recovered.txt
        printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree"
    )
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$uuid" "$commit"
    context=$(echo '{"session_id":"'"$uuid"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null | jq -r '.hookSpecificOutput.additionalContext')
    pin="refs/worktree/cs/parked/$commit"
    assert_eq "$commit" "$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "$pin")" "fixture: the hook pins the snapshot" || return 1
    assert_eq "$head" "$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)" "fixture: HEAD sits on the snapshot's base" || return 1
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "$pin"
    cmd=$(sed -n 's/.*To restore, run: //p' <<< "$context")
    [ -n "$cmd" ] || { echo "  FAIL: no restore command in the context"; return 1; }
    said=$(bash -c "$cmd" 2>&1)
    assert_eq "REFUSED: the snapshot is gone: $pin no longer names a commit, so there is nothing to restore" "$said" "the restore names the missing pin" || return 1
    assert_not_exists "$CLAUDE_SESSION_DIR/recovered.txt" "nothing is restored" || return 1
}

# The data-safety guard: when HEAD has moved off the snapshot's recorded base
# (the commit/rebase-in-the-meantime case), the blanket `checkout <ref> -- .`
# would splice a stale snapshot over diverged history. Recovery must refuse it.
test_recovery_refuses_blanket_restore_when_head_moved() {
    local base_head
    base_head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    # Snapshot stamped against the current (soon-to-be-old) HEAD.
    (
        cd "$CLAUDE_SESSION_DIR"
        echo "in-flight work" > wip.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add wip.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX"
        commit=$(printf 'autosave\n\ncs-base: %s\n' "$base_head" | git commit-tree "$tree")
        git update-ref refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 "$commit"
        rm -f wip.txt
    )

    # HEAD moves forward in the meantime (the commit/rebase this guard protects against).
    (cd "$CLAUDE_SESSION_DIR" && echo "moved" >> README.md && git commit -aqm "meantime commit")

    local output
    output=$(echo '{"session_id":"10000000-0000-0000-0000-000000000001","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)

    if ! grep -q "CRASH RECOVERY" <<< "$output"; then
        echo "  FAIL: should still surface CRASH RECOVERY context"; return 1
    fi
    if grep -qF "To restore, run:" <<< "$output"; then
        echo "  FAIL: must NOT offer the blanket checkout restore once HEAD moved off the recorded base"; return 1
    fi
    if ! grep -q "HEAD has moved" <<< "$output"; then
        echo "  FAIL: should warn that HEAD has moved since the snapshot"; return 1
    fi
    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 >/dev/null 2>&1; then
        echo "  FAIL: ref should be preserved for manual inspection, not deleted"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 2>/dev/null || true
}

# The other half of the guard: when the snapshot still sits on the current HEAD
# (the ordinary crash case, no meantime commit), the blanket restore is safe and
# must still be offered — otherwise the guard is vacuous.
test_recovery_offers_restore_when_base_matches() {
    local head
    head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    (
        cd "$CLAUDE_SESSION_DIR"
        echo "in-flight work" > wip.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add wip.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX"
        commit=$(printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree")
        git update-ref refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 "$commit"
        rm -f wip.txt
    )

    local output
    output=$(echo '{"session_id":"10000000-0000-0000-0000-000000000001","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)

    if ! grep -q "CRASH RECOVERY" <<< "$output"; then
        echo "  FAIL: should surface CRASH RECOVERY context"; return 1
    fi
    local snapshot expected cmd
    snapshot=$(git -C "$CLAUDE_SESSION_DIR" rev-parse refs/worktree/cs/session/10000000-0000-0000-0000-000000000001) || return 1
    printf -v expected 'git -C %q checkout %s -- :/ %q' "$CLAUDE_SESSION_DIR" "$snapshot" ':(exclude,literal).cs/vault-mnt'
    cmd=$(_scope_restore "$(jq -r '.hookSpecificOutput.additionalContext' <<< "$output")")
    cmd=${cmd##*; else }
    if [ "${cmd%% && *}" != "$expected" ]; then
        echo "  FAIL: should offer the blanket restore when the snapshot sits on current HEAD"; return 1
    fi
    if grep -q "HEAD has moved" <<< "$output"; then
        echo "  FAIL: should not warn about a moved HEAD when base matches"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 2>/dev/null || true
}

# TOCTOU: the blanket restore is offered as a copy-paste command run later. If
# HEAD moves between the scan and the user answering "restore", the command must
# refuse itself rather than splice the now-stale snapshot over moved history.
test_recovery_offered_restore_refuses_when_head_moves_after_scan() {
    local head
    head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    # Snapshot sits on the current HEAD at scan time => match branch offers the blanket.
    (
        cd "$CLAUDE_SESSION_DIR"
        echo "snapshot-only" > toctou_wip.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add toctou_wip.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX"
        commit=$(printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree")
        git update-ref refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 "$commit"
        rm -f toctou_wip.txt
    )

    local output context cmd
    output=$(echo '{"session_id":"10000000-0000-0000-0000-000000000001","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)
    context=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    cmd=$(printf '%s\n' "$context" | sed -n 's/.*To restore, run: //p' | head -1)
    if [ -z "$cmd" ]; then echo "  FAIL: no restore command was offered in the match branch"; return 1; fi

    # HEAD moves after the scan — the TOCTOU window this guard must close.
    (cd "$CLAUDE_SESSION_DIR" && echo moved >> README.md && git commit -aqm "meantime commit")

    # Running the offered command now must REFUSE, not restore the stale snapshot.
    local run_out
    run_out=$(cd "$CLAUDE_SESSION_DIR" && eval "$cmd" 2>&1)
    if [ -f "$CLAUDE_SESSION_DIR/toctou_wip.txt" ]; then
        echo "  FAIL: offered restore clobbered the tree after HEAD moved (TOCTOU)"; return 1
    fi
    case "$run_out" in
        *REFUSED*) : ;;
        *) echo "  FAIL: offered restore should refuse (print REFUSED) once HEAD moved; got: $run_out"; return 1 ;;
    esac
    git -C "$CLAUDE_SESSION_DIR" update-ref -d refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 2>/dev/null || true
}

# The execute-direction guard against a vacuous self-check: when the base still
# matches HEAD, the offered command must actually RESTORE (not just contain the
# substring). A mangled self-guard that always refuses would fail this.
test_recovery_offered_restore_executes_when_base_matches() {
    local head
    head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)

    (
        cd "$CLAUDE_SESSION_DIR"
        echo "restore-me" > happy_wip.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add happy_wip.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX"
        commit=$(printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree")
        git update-ref refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 "$commit"
        rm -f happy_wip.txt
    )

    local output context cmd
    output=$(echo '{"session_id":"10000000-0000-0000-0000-000000000001","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)
    context=$(echo "$output" | jq -r '.hookSpecificOutput.additionalContext')
    cmd=$(printf '%s\n' "$context" | sed -n 's/.*To restore, run: //p' | head -1)
    if [ -z "$cmd" ]; then echo "  FAIL: no restore command was offered"; return 1; fi

    # HEAD unchanged since the scan => the offered command must actually restore.
    local run_out
    run_out=$(cd "$CLAUDE_SESSION_DIR" && eval "$cmd" 2>&1)
    if [ ! -f "$CLAUDE_SESSION_DIR/happy_wip.txt" ]; then
        echo "  FAIL: offered restore should have applied the snapshot when base matches; out: $run_out"; return 1
    fi
    case "$run_out" in
        *REFUSED*) echo "  FAIL: offered restore wrongly refused when base matches; out: $run_out"; return 1 ;;
    esac
    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/auto >/dev/null 2>&1; then
        echo "  FAIL: a successful restore should delete the shadow ref"; return 1
    fi
    rm -f "$CLAUDE_SESSION_DIR/happy_wip.txt"
}

# A pre-upgrade snapshot carries no cs-base trailer. Recovery must still refuse
# the blanket restore (base unverifiable), but must NOT claim "HEAD has moved" —
# that is a false factual assertion when HEAD is in fact unchanged.
test_recovery_legacy_ref_warns_unverifiable_not_moved() {
    (
        cd "$CLAUDE_SESSION_DIR"
        echo "legacy work" > legacy.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX")
        cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add legacy.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree)
        rm -f "$TEMP_INDEX"
        commit=$(echo "autosave" | git commit-tree "$tree")   # no cs-base trailer
        git update-ref refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 "$commit"
        rm -f legacy.txt
    )

    local output
    output=$(echo '{"session_id":"10000000-0000-0000-0000-000000000001","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)

    if ! grep -q "CRASH RECOVERY" <<< "$output"; then
        echo "  FAIL: should surface CRASH RECOVERY context"; return 1
    fi
    if grep -qF "To restore, run:" <<< "$output"; then
        echo "  FAIL: must NOT offer the blanket restore for an unverifiable (no-base) snapshot"; return 1
    fi
    if grep -q "HEAD has moved" <<< "$output"; then
        echo "  FAIL: must NOT assert HEAD has moved when the base is merely unrecorded"; return 1
    fi
    if ! grep -q "no recorded base" <<< "$output"; then
        echo "  FAIL: should explain the base is unrecorded (pre-upgrade autosave)"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d refs/worktree/cs/session/10000000-0000-0000-0000-000000000001 2>/dev/null || true
}

# The 2026-07-22 incident, reproduced: a conversation must NOT read a SIBLING
# conversation's autosave ref as its own crash.
test_recovery_ignores_sibling_conversation_ref() {
    local sib="aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    local me="bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
    local head
    head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)
    (
        cd "$CLAUDE_SESSION_DIR"
        echo "sibling wip" > sib.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add sib.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree); rm -f "$TEMP_INDEX"
        commit=$(printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree")
        git update-ref "refs/worktree/cs/session/$sib" "$commit"
        rm -f sib.txt
    )

    local output
    output=$(echo '{"session_id":"'"$me"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)

    if grep -q "CRASH RECOVERY" <<< "$output"; then
        echo "  FAIL: must NOT surface a crash for a sibling conversation's ref"; return 1
    fi
    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$sib" >/dev/null 2>&1; then
        echo "  FAIL: a sibling's ref must not be deleted"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$sib" 2>/dev/null || true
}

test_recovery_detects_own_conversation_crash() {
    local me="cccccccc-cccc-cccc-cccc-cccccccccccc"
    local head
    head=$(git -C "$CLAUDE_SESSION_DIR" rev-parse HEAD)
    (
        cd "$CLAUDE_SESSION_DIR"
        echo "my wip" > mine.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add mine.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree); rm -f "$TEMP_INDEX"
        commit=$(printf 'autosave\n\ncs-base: %s\n' "$head" | git commit-tree "$tree")
        git update-ref "refs/worktree/cs/session/$me" "$commit"
        rm -f mine.txt
    )
    local output
    output=$(echo '{"session_id":"'"$me"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" 2>/dev/null)
    if ! grep -q "CRASH RECOVERY" <<< "$output"; then
        echo "  FAIL: must surface a crash for the conversation's OWN ref"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$me" 2>/dev/null || true
}

# A context-fork UUID rebind is a clean continuation: the conversation's ref
# must follow the new UUID so a future crash is recoverable under the live id.
test_rebind_renames_conversation_ref() {
    local old="00000000-0000-0000-0000-0000000000aa"
    local new="00000000-0000-0000-0000-0000000000bb"
    mkdir -p "$CLAUDE_SESSION_META_DIR/local"
    printf 'claude_session_id: %s\n' "$old" > "$CLAUDE_SESSION_META_DIR/local/state"
    local sha
    sha=$( cd "$CLAUDE_SESSION_DIR" && tree=$(git write-tree) && echo autosave | git commit-tree "$tree" )
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$old" "$sha"

    echo '{"session_id":"'"$new"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | CS_CLAUDE_SESSION_ID="$old" bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$old" >/dev/null 2>&1; then
        echo "  FAIL: old-uuid ref must be removed after rebind"; return 1
    fi
    local moved
    moved=$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$new" 2>/dev/null || true)
    if [ "$moved" != "$sha" ]; then
        echo "  FAIL: snapshot must be preserved under the new uuid (got '$moved', want '$sha')"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$new" 2>/dev/null || true
}

# GC runs before the rebind rename in the same hook. A fork whose predecessor
# ref is >14 days old must not be pruned by GC before the rename can carry it to
# the new UUID — else the fork silently loses its own pre-fork snapshot.
test_gc_preserves_forks_stale_predecessor_ref() {
    local r="00000000-0000-0000-0000-0000000000b1"
    local n="00000000-0000-0000-0000-0000000000b2"
    mkdir -p "$CLAUDE_SESSION_META_DIR/local"
    printf 'claude_session_id: %s\n' "$r" > "$CLAUDE_SESSION_META_DIR/local/state"

    # Predecessor ref, tip dated ~20 days ago (older than the 14d GC window).
    local r_sha old_epoch
    old_epoch=$(( $(date +%s) - 20*86400 ))
    r_sha=$( cd "$CLAUDE_SESSION_DIR" && tree=$(git write-tree) && GIT_COMMITTER_DATE="@$old_epoch" git commit-tree "$tree" -m pre-fork )
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$r" "$r_sha"

    # Fork: launched as R (env=R), state records R, now running as new UUID N.
    echo '{"session_id":"'"$n"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | CS_CLAUDE_SESSION_ID="$r" bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    local moved
    moved=$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$n" 2>/dev/null || true)
    if [ "$moved" != "$r_sha" ]; then
        echo "  FAIL: GC must not prune a fork's stale predecessor before the rename carries it (got '$moved', want '$r_sha')"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$n" 2>/dev/null || true
}

# The rebind must never overwrite an EXISTING destination ref. In-app /resume to
# a pre-existing crashed conversation X presents as env==recorded==U, session=X
# (gate true), but X already owns a crashed ref — the rename must not clobber it.
test_rebind_does_not_clobber_existing_destination_ref() {
    local u="00000000-0000-0000-0000-0000000000a1"
    local x="00000000-0000-0000-0000-0000000000a2"
    mkdir -p "$CLAUDE_SESSION_META_DIR/local"
    printf 'claude_session_id: %s\n' "$u" > "$CLAUDE_SESSION_META_DIR/local/state"

    local u_sha x_sha
    u_sha=$( cd "$CLAUDE_SESSION_DIR" && tree=$(git write-tree) && echo autosave | git commit-tree "$tree" )
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$u" "$u_sha"
    # X's own crashed snapshot (real staged work so recovery keeps it).
    x_sha=$(
        cd "$CLAUDE_SESSION_DIR"
        echo "X work" > x_work.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add x_work.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree); rm -f "$TEMP_INDEX"
        echo autosave | git commit-tree "$tree"
    )
    rm -f "$CLAUDE_SESSION_DIR/x_work.txt"
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$x" "$x_sha"

    # Launched as U (env=U), state records U, now resumed into conversation X.
    echo '{"session_id":"'"$x"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | CS_CLAUDE_SESSION_ID="$u" bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    local now_x
    now_x=$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$x" 2>/dev/null || true)
    if [ "$now_x" != "$x_sha" ]; then
        echo "  FAIL: resumed conversation's crashed ref must not be clobbered (got '$now_x', want '$x_sha')"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$x" 2>/dev/null || true
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$u" 2>/dev/null || true
}

# The rebind must NOT fire for a live sibling. claude_session_id is a single
# shared slot per checkout, so "recorded != mine" is also true when a sibling
# conversation ran after me. Without the process-identity gate, my SessionStart
# (e.g. on auto-compact) would rename the sibling's ref onto mine — deleting the
# sibling's crash protection and orphaning my own snapshot: the 2026-07-22
# incident class, reintroduced.
test_rebind_does_not_touch_sibling_ref() {
    local me="00000000-0000-0000-0000-0000000000f2"
    local sib="00000000-0000-0000-0000-0000000000f1"
    mkdir -p "$CLAUDE_SESSION_META_DIR/local"
    printf 'claude_session_id: %s\n' "$sib" > "$CLAUDE_SESSION_META_DIR/local/state"

    # The sibling's ref, and my own ref (with real staged work so recovery keeps it).
    local sib_sha my_sha
    sib_sha=$( cd "$CLAUDE_SESSION_DIR" && tree=$(git write-tree) && echo autosave | git commit-tree "$tree" )
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$sib" "$sib_sha"
    my_sha=$(
        cd "$CLAUDE_SESSION_DIR"
        echo "mine" > mine_sib.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add mine_sib.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree); rm -f "$TEMP_INDEX"
        echo autosave | git commit-tree "$tree"
    )
    rm -f "$CLAUDE_SESSION_DIR/mine_sib.txt"
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$me" "$my_sha"

    # My SessionStart, with my own launch identity in the env (not the sibling's).
    echo '{"session_id":"'"$me"'","source":"resume","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | CS_CLAUDE_SESSION_ID="$me" bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$sib" >/dev/null 2>&1; then
        echo "  FAIL: a live sibling's ref must not be deleted by my rebind"; return 1
    fi
    local now_mine
    now_mine=$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$me" 2>/dev/null || true)
    if [ "$now_mine" != "$my_sha" ]; then
        echo "  FAIL: my own ref must not be clobbered (got '$now_mine', want '$my_sha')"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$sib" 2>/dev/null || true
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$me" 2>/dev/null || true
}

# Migration: a pre-upgrade shared ref is claimed once, race-safely, into the
# current conversation's ref, then drained.
test_legacy_shared_ref_claimed_into_conversation_ref() {
    local me="00000000-0000-0000-0000-0000000000cc"
    local sha
    sha=$(
        cd "$CLAUDE_SESSION_DIR"
        echo "legacy work" > legacy.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add legacy.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree); rm -f "$TEMP_INDEX"
        echo autosave | git commit-tree "$tree"
    )
    rm -f "$CLAUDE_SESSION_DIR/legacy.txt"
    git -C "$CLAUDE_SESSION_DIR" update-ref refs/worktree/cs/auto "$sha"

    echo '{"session_id":"'"$me"'","source":"startup","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/auto >/dev/null 2>&1; then
        echo "  FAIL: legacy refs/worktree/cs/auto must be claimed (deleted)"; return 1
    fi
    # The claim re-stamps under a fresh commit (fresh tip date), so compare the
    # preserved content (tree), not the commit sha.
    local claimed_tree want_tree
    claimed_tree=$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$me^{tree}" 2>/dev/null || true)
    want_tree=$(git -C "$CLAUDE_SESSION_DIR" rev-parse "$sha^{tree}")
    if [ "$claimed_tree" != "$want_tree" ]; then
        echo "  FAIL: legacy snapshot content must be claimed into the conversation's ref (got '$claimed_tree', want '$want_tree')"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$me" 2>/dev/null || true
}

# A claimed legacy snapshot must get a FRESH tip date (claim = liveness), not the
# stale date of the old legacy commit — otherwise a peer's GC prunes a live
# just-claimed ref as if it were >14d abandoned. Content (tree) is preserved.
test_claimed_legacy_ref_gets_fresh_tip_date() {
    local me="00000000-0000-0000-0000-0000000000c9"
    local old_epoch legacy_sha tree_legacy
    old_epoch=$(( $(date +%s) - 20*86400 ))
    legacy_sha=$(
        cd "$CLAUDE_SESSION_DIR"
        echo "legacy work" > oldwork.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add oldwork.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree); rm -f "$TEMP_INDEX"
        GIT_COMMITTER_DATE="@$old_epoch" git commit-tree "$tree" -m "legacy autosave"
    )
    rm -f "$CLAUDE_SESSION_DIR/oldwork.txt"
    tree_legacy=$(git -C "$CLAUDE_SESSION_DIR" rev-parse "$legacy_sha^{tree}")
    git -C "$CLAUDE_SESSION_DIR" update-ref refs/worktree/cs/auto "$legacy_sha"

    echo '{"session_id":"'"$me"'","source":"startup","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    local claimed_tree claimed_ct
    claimed_tree=$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$me^{tree}" 2>/dev/null || true)
    if [ "$claimed_tree" != "$tree_legacy" ]; then
        echo "  FAIL: claimed ref must preserve the legacy snapshot's tree (got '$claimed_tree', want '$tree_legacy')"; return 1
    fi
    claimed_ct=$(git -C "$CLAUDE_SESSION_DIR" log -1 --format=%ct "refs/worktree/cs/session/$me" 2>/dev/null || echo 0)
    if [ "$(( $(date +%s) - claimed_ct ))" -gt 3600 ]; then
        echo "  FAIL: claimed ref's tip must be freshly dated at claim time, not the stale legacy date (age $(( $(date +%s) - claimed_ct ))s)"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$me" 2>/dev/null || true
}

# When both legacy refs coexist, claiming must not let the second iteration
# overwrite the first-claimed (newer worktree-era) snapshot with the older one.
test_legacy_claim_keeps_newer_when_both_present() {
    local me="00000000-0000-0000-0000-0000000000c1"
    local sha_w sha_c
    # Newer worktree-era snapshot with real staged content (survives recovery).
    sha_w=$(
        cd "$CLAUDE_SESSION_DIR"
        echo "worktree work" > wt.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add wt.txt
        tree=$(GIT_INDEX_FILE="$TEMP_INDEX" git write-tree); rm -f "$TEMP_INDEX"
        echo autosave | git commit-tree "$tree"
    )
    rm -f "$CLAUDE_SESSION_DIR/wt.txt"
    sha_c=$( cd "$CLAUDE_SESSION_DIR" && tree=$(git write-tree) && echo old | git commit-tree "$tree" )
    git -C "$CLAUDE_SESSION_DIR" update-ref refs/worktree/cs/auto "$sha_w"
    git -C "$CLAUDE_SESSION_DIR" update-ref refs/cs/auto "$sha_c"

    echo '{"session_id":"'"$me"'","source":"startup","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    # Compare content (tree), not sha — the claim re-stamps under a fresh commit.
    local claimed_tree want_tree
    claimed_tree=$(git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$me^{tree}" 2>/dev/null || true)
    want_tree=$(git -C "$CLAUDE_SESSION_DIR" rev-parse "$sha_w^{tree}")
    if [ "$claimed_tree" != "$want_tree" ]; then
        echo "  FAIL: claim must keep the newer worktree-era snapshot's content (got '$claimed_tree', want '$want_tree')"; return 1
    fi
    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/worktree/cs/auto >/dev/null 2>&1 \
        || git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify refs/cs/auto >/dev/null 2>&1; then
        echo "  FAIL: both legacy refs must be drained"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$me" 2>/dev/null || true
}

# GC: a foreign conversation's ref older than 14 days is pruned; fresh foreign
# refs and the current conversation's own ref (even if old) are preserved.
test_gc_prunes_stale_foreign_refs_only() {
    local me="00000000-0000-0000-0000-0000000000dd"
    local stale="00000000-0000-0000-0000-00000000ee00"
    local fresh="00000000-0000-0000-0000-00000000ff00"
    local tree mine_tree stale_c fresh_c mine_c old_epoch
    tree=$(cd "$CLAUDE_SESSION_DIR" && git write-tree)
    old_epoch=$(( $(date +%s) - 20*86400 ))
    stale_c=$(cd "$CLAUDE_SESSION_DIR" && GIT_COMMITTER_DATE="@$old_epoch" git commit-tree "$tree" -m old)
    fresh_c=$(cd "$CLAUDE_SESSION_DIR" && echo new | git commit-tree "$tree")
    # The current conversation's own ref carries real uncommitted work (a
    # non-empty diff vs HEAD) so recovery preserves it — isolating GC's own-ref
    # skip from recovery's empty-diff cleanup.
    mine_tree=$(
        cd "$CLAUDE_SESSION_DIR"
        echo "my work" > mine_gc.txt
        TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/cs-autosave-index.XXXXXX"); cp .git/index "$TEMP_INDEX"
        GIT_INDEX_FILE="$TEMP_INDEX" git add mine_gc.txt
        GIT_INDEX_FILE="$TEMP_INDEX" git write-tree; rm -f "$TEMP_INDEX"
    )
    rm -f "$CLAUDE_SESSION_DIR/mine_gc.txt"
    mine_c=$(cd "$CLAUDE_SESSION_DIR" && GIT_COMMITTER_DATE="@$old_epoch" git commit-tree "$mine_tree" -m mine)
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$stale" "$stale_c"
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$fresh" "$fresh_c"
    git -C "$CLAUDE_SESSION_DIR" update-ref "refs/worktree/cs/session/$me" "$mine_c"

    echo '{"session_id":"'"$me"'","source":"startup","cwd":"'"$CLAUDE_SESSION_DIR"'","hook_event_name":"SessionStart"}' \
        | bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1

    if git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$stale" >/dev/null 2>&1; then
        echo "  FAIL: a stale (>14d) foreign ref must be GC'd"; return 1
    fi
    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$fresh" >/dev/null 2>&1; then
        echo "  FAIL: a fresh foreign ref must be preserved"; return 1
    fi
    if ! git -C "$CLAUDE_SESSION_DIR" rev-parse -q --verify "refs/worktree/cs/session/$me" >/dev/null 2>&1; then
        echo "  FAIL: the current conversation's own ref (even if old) must be preserved"; return 1
    fi
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$fresh" 2>/dev/null || true
    git -C "$CLAUDE_SESSION_DIR" update-ref -d "refs/worktree/cs/session/$me" 2>/dev/null || true
}

test_shadow_ref_not_pushed() {
    echo '{"session_id":"test-abc","cwd":"'"$CLAUDE_SESSION_DIR"'"}' \
        | bash "$HOOKS_DIR/session-start.sh" > /dev/null

    local hide_refs
    hide_refs=$(git -C "$CLAUDE_SESSION_DIR" config --get-all transfer.hideRefs 2>/dev/null || true)

    if [[ "$hide_refs" != *"refs/cs"* ]]; then
        echo "  FAIL: transfer.hideRefs should include refs/cs"
        echo "    actual: '$hide_refs'"
        return 1
    fi
}

test_autosave_logs_per_actor_narrative_edit() {
    local nf="$CLAUDE_SESSION_DIR/.cs/memory/narrative.alex.md"
    printf '%s\n' '# Session narrative (alex)' '' '## A New Finding' 'detail' > "$nf"

    echo '{"session_id":"22222222-2222-2222-2222-222222222222","tool_name":"Edit","tool_input":{"file_path":"'"$nf"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    assert_file_contains "$CLAUDE_SESSION_DIR/.cs/local/session.log" "Autosave: A New Finding" \
        "autosave should log the per-actor narrative heading" || return 1
}

_assert_autosave_without_vault() {  # vault folder, link text, expected tree, [message]
    local s="$CLAUDE_SESSION_DIR"
    mkdir -p "$s/$1" || return 1
    printf 'private notes\n' > "$s/$1/secret.txt" || return 1
    ln -s "$2" "$s/.cs/private" || return 1
    _assert_autosave_tree "$3" "${4:-the snapshot must leave out $1/secret.txt through the link to $2}" || return 1
}

_autosave_readme_edit() {  # conversation id
    local s="$CLAUDE_SESSION_DIR" uuid="$1"
    printf 'edited\n' > "$s/README.md" || return 1

    echo '{"session_id":"'"$uuid"'","tool_name":"Write","tool_input":{"file_path":"'"$s/README.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh" || return 1
}

_assert_autosave_tree() {  # expected tree, message
    local s="$CLAUDE_SESSION_DIR" uuid=22222222-2222-2222-2222-222222222222
    local ref="refs/worktree/cs/session/$uuid" files
    _autosave_readme_edit "$uuid" || return 1
    git -C "$s" show "$ref:README.md" | cmp - <(printf 'edited\n') \
        || { echo "  FAIL: the snapshot must hold the README edit"; return 1; }
    files=$(git -C "$s" ls-tree -r --name-only "$ref") || return 1
    assert_eq "$1" "$files" "$2" || return 1
}

_assert_autosave_skipped() {  # message
    local s="$CLAUDE_SESSION_DIR" uuid=22222222-2222-2222-2222-222222222222 refs
    _autosave_readme_edit "$uuid" || return 1
    refs=$(git -C "$s" for-each-ref --format='%(refname)' "refs/worktree/cs/session/$uuid") || return 1
    assert_eq "" "$refs" "$1" || return 1
}

_assert_autosave_with_nonfolder_link() {  # link text
    ln -s "$1" "$CLAUDE_SESSION_DIR/.cs/private" || return 1
    _assert_autosave_tree $'.cs/memory/narrative.md\n.cs/private\nREADME.md' \
        "autosave must keep the README edit with a link to $1" || return 1
}

test_autosave_with_a_device_link() {
    _assert_autosave_with_nonfolder_link /dev/null || return 1
}

test_autosave_with_a_fifo_link() {
    mkfifo "$TEST_TMPDIR/pipe" || return 1
    _assert_autosave_with_nonfolder_link "$TEST_TMPDIR/pipe" || return 1
}

test_autosave_skips_a_link_loop() {
    ln -s private "$CLAUDE_SESSION_DIR/.cs/private" || return 1
    _assert_autosave_skipped "autosave must skip a self-looping vault link" || return 1
}

test_autosave_skips_a_vault_chain_that_exceeds_the_link_limit() {
    local s="$CLAUDE_SESSION_DIR" i rc=0
    mkdir "$s/vault" "$s/chain" || return 1
    printf 'private notes\n' > "$s/vault/secret.txt" || return 1
    ln -s ../chain/l1 "$s/.cs/private" || return 1
    for ((i=1; i<32; i++)); do
        ln -s "l$((i+1))" "$s/chain/l$i" || return 1
    done
    ln -s ../vault "$s/chain/l32" || return 1
    perl -e 'exit 77 if stat($ARGV[0]); exit($!{ELOOP} ? 0 : 1)' "$s/.cs/private" || rc=$?
    if [ "$rc" = 77 ]; then
        SKIP_REASON="this host follows all 33 links to the vault"
        return 77
    fi
    [ "$rc" = 0 ] || return 1
    _assert_autosave_skipped "autosave must skip a 33-link vault chain when stat reports ELOOP" || return 1
}

_check_autosave_with_unsearchable_meta() {  # metadata directory
    local s="$CLAUDE_SESSION_DIR" meta="$1" mode rc=0
    mkdir "$s/vault" || return 1
    printf 'private notes\n' > "$s/vault/secret.txt" || return 1
    ln -s ../vault "$meta/private" || return 1
    mode=$(_file_mode "$meta") || return 1
    chmod 000 "$meta" || return 1
    if [ -x "$meta" ]; then
        SKIP_REASON="the process can search a directory with mode 000"
        rc=77
    else
        CLAUDE_SESSION_META_DIR="$meta" _assert_autosave_skipped \
            "autosave must skip when it cannot inspect the vault links" || rc=$?
    fi
    chmod "$mode" "$meta" || return 1
    return "$rc"
}

test_autosave_skips_unsearchable_cs() {
    _check_autosave_with_unsearchable_meta "$CLAUDE_SESSION_DIR/.cs" || return $?
}

test_autosave_skips_an_unsearchable_custom_meta_directory() {
    mkdir "$CLAUDE_SESSION_DIR/metadata" || return 1
    _check_autosave_with_unsearchable_meta "$CLAUDE_SESSION_DIR/metadata" || return $?
}

test_autosave_excludes_the_narrative_archive_vault() {
    local s="$CLAUDE_SESSION_DIR"
    mkdir "$s/vault" || return 1
    printf 'private notes\n' > "$s/vault/secret.txt" || return 1
    ln -s ../vault "$s/.cs/narrative-archive" || return 1
    _assert_autosave_tree $'.cs/memory/narrative.md\n.cs/narrative-archive\nREADME.md' \
        "the snapshot must leave out the narrative archive vault" || return 1
}

test_autosave_resolves_relative_meta_without_cdpath() (
    local other="$TEST_TMPDIR/other"
    mkdir -p "$other/.cs" "$other/vault" || return 1
    export CDPATH="$other" CLAUDE_SESSION_META_DIR=.cs
    _assert_autosave_without_vault vault ../vault \
        $'.cs/memory/narrative.md\n.cs/private\nREADME.md' \
        "CDPATH must not redirect the vault lookup" || return 1
)

test_autosave_with_a_file_in_the_link_target_path() {
    _assert_autosave_with_nonfolder_link ../README.md/x || return 1
}

test_autosave_with_a_dangling_link() {
    _assert_autosave_with_nonfolder_link ../missing || return 1
}

test_autosave_with_a_regular_file_link() {
    _assert_autosave_with_nonfolder_link ../README.md || return 1
}

test_autosave_skips_a_vault_at_the_session_root() {
    ln -s .. "$CLAUDE_SESSION_DIR/.cs/private" || return 1
    _assert_autosave_skipped "autosave must skip a vault at the session root" || return 1
}

test_autosave_skips_a_vault_target_too_long_to_stat() {
    local link="$CLAUDE_SESSION_DIR/.cs/private" name rc=0
    printf -v name '%0256d' 0 || return 1
    ln -s "../$name" "$link" || return 1
    perl -e 'stat($ARGV[0]); exit($!{ENAMETOOLONG} ? 0 : 77)' "$link" || rc=$?
    if [ "$rc" = 77 ]; then
        SKIP_REASON="stat did not report ENAMETOOLONG for a 256-byte name"
        return 77
    fi
    [ "$rc" = 0 ] || return 1
    _assert_autosave_skipped "autosave must skip a vault target that stat cannot inspect" || return 1
}

test_autosave_skips_a_vault_above_the_session() {
    printf 'private notes\n' > "$CLAUDE_SESSION_DIR/secret.txt" || return 1
    ln -s ../.. "$CLAUDE_SESSION_DIR/.cs/private" || return 1
    _assert_autosave_skipped "autosave must skip a vault above the session" || return 1
}

test_autosave_excludes_a_vault_ending_in_a_newline() {
    _assert_autosave_without_vault $'vault\n' $'../vault\n' \
        $'.cs/memory/narrative.md\n.cs/private\nREADME.md' \
        "the snapshot must exclude a vault ending in a newline" || return 1
}

test_autosave_excludes_a_vault_beside_a_nested_session() {
    local repo="$TEST_TMPDIR/repo" uuid=22222222-2222-2222-2222-222222222222
    local s="$repo/sess" ref="refs/worktree/cs/session/$uuid" files
    mkdir -p "$s/.cs/memory" "$s/.cs/vault-mnt" "$repo/vault" || return 1
    git -C "$repo" init -q || return 1
    git -C "$repo" config user.name Test || return 1
    git -C "$repo" config user.email a@example.com || return 1
    printf 'initial\n' > "$s/README.md" || return 1
    printf 'notes\n' > "$s/.cs/memory/narrative.md" || return 1
    git -C "$repo" add sess/README.md sess/.cs/memory/narrative.md || return 1
    git -C "$repo" commit -qm "Start a nested session" || return 1
    printf 'private notes\n' > "$repo/vault/secret.txt" || return 1
    printf 'mounted notes\n' > "$s/.cs/vault-mnt/extra" || return 1
    ln -s ../../vault "$s/.cs/private" || return 1
    CLAUDE_SESSION_DIR="$s" CLAUDE_SESSION_META_DIR="$s/.cs" _autosave_readme_edit "$uuid" || return 1
    git -C "$repo" show "$ref:sess/README.md" | cmp - <(printf 'edited\n') || return 1
    files=$(git -C "$repo" ls-tree -r --name-only "$ref") || return 1
    assert_eq $'sess/.cs/memory/narrative.md\nsess/.cs/private\nsess/README.md' "$files" \
        "the snapshot must exclude the sibling vault from the repository root" || return 1
}

test_autosave_skips_a_vault_link_through_an_unsearchable_parent() {
    local s="$CLAUDE_SESSION_DIR" rc=0
    mkdir -m 700 "$s/locked" "$s/vault" || return 1
    printf 'private notes\n' > "$s/vault/secret.txt" || return 1
    ln -s ../locked/../vault "$s/.cs/private" || return 1
    chmod 000 "$s/locked" || return 1
    if [ -x "$s/locked" ]; then
        SKIP_REASON="the process can search a directory with mode 000"
        rc=77
    else
        _assert_autosave_skipped "autosave must skip a vault link through an unsearchable parent" || rc=$?
    fi
    chmod 700 "$s/locked" || return 1
    return "$rc"
}

_check_autosave_with_vault_mode() {  # mode, message
    local s="$CLAUDE_SESSION_DIR" rc=0
    mkdir -m 700 "$s/vault" || return 1
    printf 'private notes\n' > "$s/vault/secret.txt" || return 1
    ln -s ../vault "$s/.cs/private" || return 1
    chmod "$1" "$s/vault" || return 1
    if (cd "$s/.cs/private" 2>/dev/null); then
        SKIP_REASON="the process can enter a directory with mode $1"
        rc=77
    else
        _assert_autosave_tree $'.cs/memory/narrative.md\n.cs/private\nREADME.md' \
            "$2" || rc=$?
    fi
    chmod 700 "$s/vault" || return 1
    return "$rc"
}

test_autosave_keeps_edits_when_the_vault_cannot_be_entered() {
    _check_autosave_with_vault_mode 000 "autosave must keep the README edit when the vault has mode 000" || return $?
}

test_autosave_keeps_edits_when_the_vault_can_be_listed_but_not_searched() {
    _check_autosave_with_vault_mode 600 "the snapshot must leave out the mode 600 vault" || return $?
}

test_autosave_uses_bin_pwd_when_path_has_no_pwd() {
    local bin="$TEST_TMPDIR/no-pwd"
    if [ ! -x /bin/pwd ]; then
        SKIP_REASON="this host has no executable /bin/pwd"
        return 77
    fi
    link_path_without "$bin" pwd || return 1
    if PATH="$bin" type -P pwd >/dev/null; then
        echo "  FAIL: the fixture PATH still contains pwd"
        return 1
    fi
    PATH="$bin" _assert_autosave_without_vault vault ../vault \
        $'.cs/memory/narrative.md\n.cs/private\nREADME.md' || return 1
}

test_autosave_when_git_ignores_the_vault_parent() {
    printf 'priv/\n' > "$CLAUDE_SESSION_DIR/.gitignore" || return 1
    _assert_autosave_without_vault priv/vault ../priv/vault \
        $'.cs/memory/narrative.md\n.cs/private\n.gitignore\nREADME.md' \
        "the snapshot must contain the expected files when git ignores priv/" || return 1
}

test_autosave_excludes_the_vault_when_git_ignores_cs() {
    git -C "$CLAUDE_SESSION_DIR" rm -q --cached .cs/memory/narrative.md || return 1
    printf '.cs/\n' > "$CLAUDE_SESSION_DIR/.gitignore" || return 1
    _assert_autosave_without_vault vault ../vault $'.gitignore\nREADME.md' || return 1
}

_require_case_insensitive_vault() {
    local s="$CLAUDE_SESSION_DIR"
    mkdir "$s/vault" || return 1
    if [ ! "$s/VAULT" -ef "$s/vault" ]; then
        SKIP_REASON="the vault link needs a case-insensitive filesystem"
        return 77
    fi
}

test_autosave_excludes_a_vault_linked_in_another_case() {
    _require_case_insensitive_vault || return $?
    _assert_autosave_without_vault vault ../VAULT \
        $'.cs/memory/narrative.md\n.cs/private\nREADME.md' || return 1
}

test_autosave_excludes_an_absolute_vault_link_in_another_case() {
    _require_case_insensitive_vault || return $?
    _assert_autosave_without_vault vault "$CLAUDE_SESSION_DIR/VAULT" \
        $'.cs/memory/narrative.md\n.cs/private\nREADME.md' || return 1
}

test_autosave_excludes_an_absolute_vault_link_when_the_session_root_changes_case() {
    local link="$CLAUDE_SESSION_DIR/vault"
    _require_case_insensitive_vault || return $?
    CLAUDE_SESSION_DIR="$TEST_TMPDIR/SESSION" CLAUDE_SESSION_META_DIR="$TEST_TMPDIR/SESSION/.cs" \
        _assert_autosave_without_vault vault "$link" \
        $'.cs/memory/narrative.md\n.cs/private\nREADME.md' || return 1
}

# An encrypted session keeps .cs/memory and friends as links into a mounted
# volume. The snapshot's `git add -A` must not stage what the volume holds:
# the blobs would sit in plaintext .git/objects, pinned by the autosave ref.
# Covers the conventional mount (.cs/vault-mnt, anything inside it) and a link
# target elsewhere in the tree. The fixture writes no cs .gitignore on purpose:
# older and adopted sessions lack the ignore entry, so the hook must hold alone.
test_autosave_never_stages_encrypted_storage() {
    local s="$CLAUDE_SESSION_DIR" uuid=44444444-4444-4444-4444-444444444444
    local stray="vault stray $RANDOM$RANDOM" inner="vault private $RANDOM$RANDOM"
    local stray_blob inner_blob narr_blob objects
    mkdir -p "$s/.cs/vault-mnt" "$s/enc/private"
    mv "$s/.cs/memory" "$s/.cs/vault-mnt/memory"
    ln -s "$s/.cs/vault-mnt/memory" "$s/.cs/memory"
    ln -s "$s/enc/private" "$s/.cs/private"
    printf '%s\n' "$stray" > "$s/.cs/vault-mnt/stray.txt"
    printf '%s\n' "$inner" > "$s/enc/private/session.log"
    echo "## Sealed finding $RANDOM$RANDOM" >> "$s/.cs/vault-mnt/memory/narrative.md"
    echo "visible change" >> "$s/README.md"
    stray_blob=$(git -C "$s" hash-object "$s/.cs/vault-mnt/stray.txt")
    inner_blob=$(git -C "$s" hash-object "$s/enc/private/session.log")
    narr_blob=$(git -C "$s" hash-object "$s/.cs/vault-mnt/memory/narrative.md")

    echo '{"session_id":"'"$uuid"'","tool_name":"Edit","tool_input":{"file_path":"'"$s/README.md"'"}}' \
        | bash "$HOOKS_DIR/autosave-commits.sh"

    # Positive control: the snapshot ran and holds the ordinary edit.
    git -C "$s" show "refs/worktree/cs/session/$uuid:README.md" 2>/dev/null | grep -qx "visible change" \
        || { echo "  FAIL: the autosave ref must hold the README edit"; return 1; }
    objects=$(git -C "$s" rev-list --objects "refs/worktree/cs/session/$uuid")
    case "$objects" in *"$stray_blob"*) echo "  FAIL: a file under .cs/vault-mnt was staged"; return 1 ;; esac
    case "$objects" in *"$inner_blob"*) echo "  FAIL: a file behind the .cs/private link was staged"; return 1 ;; esac
    case "$objects" in *"$narr_blob"*) echo "  FAIL: the vault narrative was staged"; return 1 ;; esac
    return 0
}

# ============================================================================
# per-worktree ref isolation
# ============================================================================

test_autosave_refs_isolated_per_worktree() {
    local base_dir
    base_dir=$(create_test_session_with_git "s1")
    git -C "$base_dir" worktree add -b cs/t1 "$CS_SESSIONS_ROOT/s1@t1" -q
    # Autosave in the base
    (cd "$base_dir" && echo x > f.txt && \
        CS_TEST_SYNC=1 CLAUDE_SESSION_NAME=s1 CLAUDE_SESSION_DIR="$base_dir" \
        bash "$SCRIPT_DIR/../hooks/autosave-commits.sh" \
        <<< '{"session_id":"33333333-3333-3333-3333-333333333333","tool_name":"Write","tool_input":{"file_path":"f.txt"}}')
    # Autosave in the worktree
    (cd "$CS_SESSIONS_ROOT/s1@t1" && echo y > g.txt && \
        CS_TEST_SYNC=1 CLAUDE_SESSION_NAME=s1@t1 CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/s1@t1" \
        bash "$SCRIPT_DIR/../hooks/autosave-commits.sh" \
        <<< '{"session_id":"33333333-3333-3333-3333-333333333333","tool_name":"Write","tool_input":{"file_path":"g.txt"}}')
    local base_sha wt_sha
    base_sha=$(git -C "$base_dir" rev-parse refs/worktree/cs/session/33333333-3333-3333-3333-333333333333)
    wt_sha=$(git -C "$CS_SESSIONS_ROOT/s1@t1" rev-parse refs/worktree/cs/session/33333333-3333-3333-3333-333333333333)
    [ "$base_sha" != "$wt_sha" ] || { echo "  FAIL: refs must be per-checkout"; return 1; }
}

test_autosave_works_in_linked_worktree() {
    local base_dir
    base_dir=$(create_test_session_with_git "s1")
    git -C "$base_dir" worktree add -b cs/t1 "$CS_SESSIONS_ROOT/s1@t1" -q
    (cd "$CS_SESSIONS_ROOT/s1@t1" && echo y > g.txt && \
        CS_TEST_SYNC=1 CLAUDE_SESSION_NAME=s1@t1 CLAUDE_SESSION_DIR="$CS_SESSIONS_ROOT/s1@t1" \
        bash "$SCRIPT_DIR/../hooks/autosave-commits.sh" \
        <<< '{"session_id":"33333333-3333-3333-3333-333333333333","tool_name":"Write","tool_input":{"file_path":"g.txt"}}')
    git -C "$CS_SESSIONS_ROOT/s1@t1" rev-parse -q --verify refs/worktree/cs/session/33333333-3333-3333-3333-333333333333 > /dev/null \
        || { echo "  FAIL: autosave must fire in a linked worktree (.git is a file)"; return 1; }
}

# ============================================================================
# Runner
# ============================================================================

echo ""
echo "cs shadow ref autosave tests"
echo "============================="
echo ""

_scope_id=22222222-2222-2222-2222-222222222222
_scope_ref="refs/worktree/cs/session/$_scope_id"

_scope_member() {
    mkdir -p "$CLAUDE_SESSION_DIR/$1/.cs" || return 1
    ln -s "$CLAUDE_SESSION_DIR/$1" "$CS_SESSIONS_ROOT/.$1" || return 1
}

_scope_save() {
    CLAUDE_SESSION_DIR="$1" CLAUDE_SESSION_META_DIR="$1/.cs" _autosave_readme_edit "$_scope_id"
}

test_member_snapshot_starts_at_base() {
    local s="$CLAUDE_SESSION_DIR"
    _scope_member game || return 1
    echo peer > "$s/README.md"
    echo new > "$s/other"
    git -C "$s" add README.md other || return 1
    _scope_save "$s/game" || return 1
    assert_eq $'.cs/memory/narrative.md\nREADME.md\ngame/README.md' "$(git -C "$s" ls-tree -r --name-only "$_scope_ref")" "only the member adds files" || return 1
    assert_eq initial "$(git -C "$s" show "$_scope_ref:README.md")" "peer stays at base" || return 1
}

test_parent_snapshot_resets_members_and_vaults() {
    local s="$CLAUDE_SESSION_DIR" m='art[1]'
    _scope_member "$m" || return 1
    echo old > "$s/$m/tracked"
    git -C "$s" add -A && git -C "$s" commit -qm member || return 1
    mkdir "$s/outer" "$s/inner" || return 1
    ln -s ../outer "$s/.cs/private" || return 1
    ln -s ../../inner "$s/$m/.cs/private" || return 1
    echo staged > "$s/$m/tracked"
    touch "$s/$m/new" "$s/$m/.cs/state" "$s/outer/a" "$s/inner/b"
    git -C "$s" add -A || return 1
    touch "$s/$m/later" "$s/art1"
    _assert_autosave_tree $'.cs/memory/narrative.md\n.cs/private\nREADME.md\nart1\nart[1]/tracked' "parent omits member changes and both vaults" || return 1
    assert_eq old "$(git -C "$s" show "$_scope_ref:$m/tracked")" "member reset to base" || return 1
    assert_eq staged "$(git -C "$s" show ":$m/tracked")" "real index unchanged" || return 1
    assert_eq 'cs-nested: \art\[1\]
cs-excluded: \outer
cs-excluded: \inner' "$(git -C "$s" log -1 --format=%B "$_scope_ref" | grep -E '^cs-(nested|excluded):')" "escaped scope trailers" || return 1
}

test_unborn_scoped_snapshots() {
    local s="$CLAUDE_SESSION_DIR"
    _scope_member game || return 1
    git -C "$s" symbolic-ref HEAD refs/heads/unborn || return 1
    touch "$s/game/new"
    git -C "$s" add game/new || return 1
    _scope_save "$s/game" || return 1
    assert_eq $'game/README.md\ngame/new' "$(git -C "$s" ls-tree -r --name-only "$_scope_ref")" "unborn member starts empty" || return 1
    _assert_autosave_tree $'.cs/memory/narrative.md\nREADME.md' "unborn parent starts empty" || return 1
}

test_snapshot_walk_lookup_errors() {
    ln -s loop "$CS_SESSIONS_ROOT/loop" || return 1
    _assert_autosave_skipped "a link loop prevents the snapshot" || return 1
    ln -s missing "$CS_SESSIONS_ROOT/gone" || return 1
    unlink "$CS_SESSIONS_ROOT/loop" || return 1
    _assert_autosave_tree $'.cs/memory/narrative.md\nREADME.md' "dangling link is harmless" || return 1
}

test_snapshot_walk_unreadable_entry() {
    local d="$CS_SESSIONS_ROOT/locked" rc=0
    mkdir -p "$d/.cs" && chmod 000 "$d" || return 1
    if [ -x "$d" ]; then rc=77; else _assert_autosave_skipped "unsearchable session stops snapshot" || rc=$?; fi
    chmod 700 "$d" || return 1
    return "$rc"
}

test_snapshot_walk_uses_disk_case() {
    local s="$CLAUDE_SESSION_DIR"
    mkdir -p "$s/game/.cs" || return 1
    [ "$s/GAME" -ef "$s/game" ] || return 77
    ln -s "$s/GAME" "$CS_SESSIONS_ROOT/alpha" || return 1
    touch "$s/game/new"
    _assert_autosave_tree $'.cs/memory/narrative.md\nREADME.md' "case alias still excludes game" || return 1
}

run_test test_member_snapshot_starts_at_base
run_test test_parent_snapshot_resets_members_and_vaults
run_test test_unborn_scoped_snapshots
run_test test_snapshot_walk_lookup_errors
run_test test_snapshot_walk_unreadable_entry
run_test test_snapshot_walk_uses_disk_case

_scope_resume() {
    printf '{"session_id":"%s","source":"resume","cwd":"%s","hook_event_name":"SessionStart"}\n' "$_scope_id" "$1" |
        CLAUDE_SESSION_DIR="$1" CLAUDE_SESSION_META_DIR="$1/.cs" bash "$HOOKS_DIR/session-start.sh" |
        jq -r '.hookSpecificOutput.additionalContext'
}

_scope_restore() {
    sed -n 's/.*To restore, run: //p' <<< "$1"
}

test_member_recovery_checks_only_member_history() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    _scope_member game || return 1
    _scope_save "$s/game" || return 1
    echo lost > "$s/game/README.md"
    echo peer >> "$s/README.md"
    git -C "$s" commit -qam peer || return 1
    context=$(_scope_resume "$s/game") || return 1
    cmd=$(_scope_restore "$context")
    assert_eq yes "${cmd:+yes}" "peer commit allows restore" || return 1
    echo later >> "$s/README.md"
    git -C "$s" commit -qam later || return 1
    bash -c "$cmd" || return 1
    assert_eq edited "$(cat "$s/game/README.md")" "later peer commit still allows restore" || return 1
    assert_eq later "$(tail -1 "$s/README.md")" "restore leaves peer alone" || return 1
}

test_member_recovery_refuses_changed_folder() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    _scope_member game || return 1
    _scope_save "$s/game" || return 1
    context=$(_scope_resume "$s/game") || return 1
    cmd=$(_scope_restore "$context")
    echo committed > "$s/game/README.md"
    git -C "$s" add game/README.md && git -C "$s" commit -qm member || return 1
    assert_eq "REFUSED: HEAD changed in this session. Restore per file." "$(bash -c "$cmd")" "late member commit blocks restore" || return 1
    context=$(_scope_resume "$s/game") || return 1
    assert_eq "" "$(_scope_restore "$context")" "member commit blocks offer" || return 1
    assert_eq committed "$(cat "$s/game/README.md")" "member commit survives" || return 1
}

test_unborn_recovery_rechecks_first_commit() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    git -C "$s" symbolic-ref HEAD refs/heads/unborn || return 1
    _scope_save "$s" || return 1
    context=$(_scope_resume "$s") || return 1
    assert_eq "The snapshot was taken before the first commit." "$(grep '^The snapshot was taken' <<< "$context")" "unborn snapshot explained" || return 1
    cmd=$(_scope_restore "$context")
    git -C "$s" commit -qm first || return 1
    assert_eq "REFUSED: HEAD changed in this session. Restore per file." "$(bash -c "$cmd")" "first commit blocks restore" || return 1
    git -C "$s" rev-parse --verify "$_scope_ref" >/dev/null || return 1
}

test_parent_recovery_checks_members_twice() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    _scope_save "$s" || return 1
    context=$(_scope_resume "$s") || return 1
    cmd=$(_scope_restore "$context")
    _scope_member game || return 1
    assert_eq "REFUSED: nested sessions changed or could not be checked. Restore per file." "$(bash -c "$cmd")" "late adoption blocks restore" || return 1
    context=$(_scope_resume "$s") || return 1
    assert_eq "Nested sessions changed or could not be checked. Restore per file." "$(grep '^Nested sessions' <<< "$context")" "adoption blocks offer" || return 1
    assert_eq "" "$(_scope_restore "$context")" "no whole-session command" || return 1
}

test_parent_recovery_preserves_member_and_vault() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    _scope_member 'art[1]' || return 1
    mkdir "$s/vault" && ln -s ../../vault "$s/art[1]/.cs/private" || return 1
    touch "$s/art[1]/file" "$s/vault/file"
    git -C "$s" add -A && git -C "$s" commit -qm files || return 1
    _scope_save "$s" || return 1
    echo committed > "$s/art[1]/file"
    echo committed > "$s/vault/file"
    git -C "$s" --literal-pathspecs commit -qm excluded -- 'art[1]/file' vault/file || return 1
    echo member > "$s/art[1]/file"
    echo private > "$s/vault/file"
    echo lost > "$s/README.md"
    context=$(_scope_resume "$s") || return 1
    assert_eq "README.md" "$(sed -n '/^--- CRASH RECOVERY:/,/^Diff summary:/{ /^--- CRASH RECOVERY:/d; /^Diff summary:/d; /^$/d; p; }' <<< "$context")" "discovery excludes member and vault commits" || return 1
    cmd=$(_scope_restore "$context")
    bash -c "$cmd" || return 1
    assert_eq member "$(cat "$s/art[1]/file")" "member survives restore" || return 1
    assert_eq private "$(cat "$s/vault/file")" "vault survives restore" || return 1
    assert_eq edited "$(cat "$s/README.md")" "parent restored" || return 1
}

test_recovery_reports_but_leaves_deletions() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    unlink "$s/.cs/memory/narrative.md" || return 1
    _scope_save "$s" || return 1
    echo current > "$s/.cs/memory/narrative.md"
    echo lost > "$s/README.md"
    context=$(_scope_resume "$s") || return 1
    assert_eq "Deleted in snapshot (restore leaves these files in place): .cs/memory/narrative.md" "$(grep '^Deleted in snapshot' <<< "$context")" "deletions listed separately" || return 1
    cmd=$(_scope_restore "$context")
    assert_eq yes "${cmd:+yes}" "mixed changes offer restore" || return 1
    bash -c "$cmd" || return 1
    assert_eq edited "$(cat "$s/README.md")" "restore applies saved edit" || return 1
    assert_eq current "$(cat "$s/.cs/memory/narrative.md")" "restore never deletes" || return 1
}

test_recovery_keeps_ref_on_git_error() {
    local s="$CLAUDE_SESSION_DIR" context blob
    blob=$(git -C "$s" hash-object -w README.md) || return 1
    git -C "$s" update-ref "$_scope_ref" "$blob" || return 1
    context=$(_scope_resume "$s") || return 1
    assert_eq "CRASH RECOVERY: Git could not inspect the snapshot. Kept $_scope_ref for manual review." "$(sed -n 's/^--- \(CRASH RECOVERY:.*\)/\1/p' <<< "$context")" "inspection failure explained" || return 1
    assert_eq "$blob" "$(git -C "$s" rev-parse "$_scope_ref")" "failed discovery keeps ref" || return 1
}

run_test test_member_recovery_checks_only_member_history
run_test test_member_recovery_refuses_changed_folder
run_test test_unborn_recovery_rechecks_first_commit
run_test test_parent_recovery_checks_members_twice
run_test test_parent_recovery_preserves_member_and_vault
run_test test_recovery_reports_but_leaves_deletions
run_test test_recovery_keeps_ref_on_git_error

run_test test_autosave_creates_shadow_ref
run_test test_autosave_keeps_edits_when_git_ignores_cs
run_test test_autosave_does_not_touch_main
run_test test_autosave_chains_multiple_saves
run_test test_autosave_stamps_base_head
run_test test_autosave_writes_per_conversation_ref
run_test test_autosave_labels_the_head_it_started_from
run_test test_autosave_skips_while_the_integrate_lock_is_held
run_test test_autosave_skips_a_held_lock_although_mkdir_lies
run_test test_autosave_holds_the_lock_during_the_snapshot_and_releases_it
run_test test_autosave_skips_malformed_session_id
run_test test_session_end_deletes_shadow_ref
run_test test_session_end_deletes_only_own_conversation_ref
run_test test_recovery_detects_crash_and_injects_context
run_test test_recovery_in_a_going_run_parks_the_choice
run_test test_recovery_parked_by_a_going_run_restores_after_the_run_writes_and_ends
run_test test_recovery_pin_holds_the_snapshot_against_a_gc_from_the_base
run_test test_recovery_restore_says_the_snapshot_is_gone_when_its_pin_is
run_test test_recovery_refuses_blanket_restore_when_head_moved
run_test test_recovery_offers_restore_when_base_matches
run_test test_recovery_offered_restore_refuses_when_head_moves_after_scan
run_test test_recovery_offered_restore_executes_when_base_matches
run_test test_recovery_legacy_ref_warns_unverifiable_not_moved
run_test test_recovery_ignores_sibling_conversation_ref
run_test test_recovery_detects_own_conversation_crash
run_test test_rebind_renames_conversation_ref
run_test test_rebind_does_not_touch_sibling_ref
run_test test_rebind_does_not_clobber_existing_destination_ref
run_test test_gc_preserves_forks_stale_predecessor_ref
run_test test_legacy_shared_ref_claimed_into_conversation_ref
run_test test_claimed_legacy_ref_gets_fresh_tip_date
run_test test_legacy_claim_keeps_newer_when_both_present
run_test test_gc_prunes_stale_foreign_refs_only
run_test test_shadow_ref_not_pushed
run_test test_autosave_logs_per_actor_narrative_edit
run_test test_autosave_never_stages_encrypted_storage
run_test test_autosave_keeps_edits_when_the_vault_cannot_be_entered
run_test test_autosave_skips_a_vault_link_through_an_unsearchable_parent
run_test test_autosave_skips_a_vault_above_the_session
run_test test_autosave_with_a_device_link
run_test test_autosave_with_a_fifo_link
run_test test_autosave_skips_a_link_loop
run_test test_autosave_skips_a_vault_chain_that_exceeds_the_link_limit
run_test test_autosave_skips_unsearchable_cs
run_test test_autosave_skips_an_unsearchable_custom_meta_directory
run_test test_autosave_excludes_the_narrative_archive_vault
run_test test_autosave_resolves_relative_meta_without_cdpath
run_test test_autosave_with_a_file_in_the_link_target_path
run_test test_autosave_with_a_dangling_link
run_test test_autosave_with_a_regular_file_link
run_test test_autosave_skips_a_vault_at_the_session_root
run_test test_autosave_skips_a_vault_target_too_long_to_stat
run_test test_autosave_excludes_a_vault_ending_in_a_newline
run_test test_autosave_excludes_a_vault_beside_a_nested_session
run_test test_autosave_keeps_edits_when_the_vault_can_be_listed_but_not_searched
run_test test_autosave_uses_bin_pwd_when_path_has_no_pwd
run_test test_autosave_when_git_ignores_the_vault_parent
run_test test_autosave_excludes_the_vault_when_git_ignores_cs
run_test test_autosave_excludes_a_vault_linked_in_another_case
run_test test_autosave_excludes_an_absolute_vault_link_in_another_case
run_test test_autosave_excludes_an_absolute_vault_link_when_the_session_root_changes_case
run_test test_autosave_refs_isolated_per_worktree
# The lock is per-CHECKOUT: a feature worktree keeps snapshotting while its
# base is being landed on, and stops only for a lock in its OWN gitdir. A
# common-dir lock would silence every worktree of the repo for the length of
# a gate run — the case this pins from both directions.
test_autosave_in_a_worktree_ignores_the_bases_lock_and_honours_its_own() {
    local base_dir wt wt_gitdir
    base_dir=$(create_test_session_with_git "test-session")
    wt="$CS_SESSIONS_ROOT/test-session@t1"
    git -C "$base_dir" worktree add -b cs/t1 "$wt" -q
    mkdir -p "$base_dir/.git/cs/integrate.lock"
    (cd "$wt" && echo y > g.txt && \
        CS_TEST_SYNC=1 CLAUDE_SESSION_NAME=test-session@t1 CLAUDE_SESSION_DIR="$wt" \
        bash "$HOOKS_DIR/autosave-commits.sh" \
        <<< '{"session_id":"44444444-4444-4444-4444-444444444444","tool_name":"Write","tool_input":{"file_path":"g.txt"}}')
    git -C "$wt" rev-parse -q --verify refs/worktree/cs/session/44444444-4444-4444-4444-444444444444 >/dev/null \
        || { echo "  FAIL: a lock in the BASE's gitdir must not stop a worktree's autosave"; return 1; }
    assert_dir "$base_dir/.git/cs/integrate.lock" "the base's lock is left alone" || return 1

    wt_gitdir=$(cd "$wt" && git rev-parse --git-dir)
    mkdir -p "$wt_gitdir/cs/integrate.lock"
    (cd "$wt" && echo z >> g.txt && \
        CS_TEST_SYNC=1 CLAUDE_SESSION_NAME=test-session@t1 CLAUDE_SESSION_DIR="$wt" \
        bash "$HOOKS_DIR/autosave-commits.sh" \
        <<< '{"session_id":"55555555-5555-5555-5555-555555555555","tool_name":"Write","tool_input":{"file_path":"g.txt"}}')
    if git -C "$wt" rev-parse -q --verify refs/worktree/cs/session/55555555-5555-5555-5555-555555555555 >/dev/null 2>&1; then
        echo "  FAIL: a lock in the worktree's OWN gitdir must stop its autosave"; return 1
    fi
    assert_dir "$wt_gitdir/cs/integrate.lock" "the hook must not remove a lock it does not hold" || return 1
}

run_test test_autosave_works_in_linked_worktree
run_test test_autosave_in_a_worktree_ignores_the_bases_lock_and_honours_its_own

test_parent_case_rename() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    _scope_member Game || return 1
    if ! [ "$s/Game" -ef "$s/game" ]; then
        echo "SKIP: case-only member rename requires a case-insensitive volume"
        return 77
    fi
    git -C "$s" config core.ignorecase true || return 1
    echo old > "$s/Game/file"
    git -C "$s" add -A && git -C "$s" commit -qm member || return 1
    echo staged > "$s/Game/file"
    echo new > "$s/Game/new"
    git -C "$s" add -A || return 1
    mv "$s/Game" "$s/game" || return 1
    _assert_autosave_tree $'.cs/memory/narrative.md\nGame/file\nREADME.md' "case rename excludes staged additions" || return 1
    assert_eq old "$(git -C "$s" show "$_scope_ref:Game/file")" "base member content" || return 1
    echo current > "$s/game/file"
    context=$(_scope_resume "$s") || return 1
    cmd=$(_scope_restore "$context")
    assert_eq yes "${cmd:+yes}" "unambiguous rename permits restore" || return 1
    bash -c "$cmd" || return 1
    assert_eq current "$(cat "$s/game/file")" "case rename preserves member" || return 1
    assert_eq staged "$(git -C "$s" show :Game/file)" "member index preserved" || return 1
}
run_test test_parent_case_rename

test_recovery_refuses_directory_conflicts() {
    local s="$CLAUDE_SESSION_DIR" context cmd
    mkdir "$s/item" || return 1
    echo saved > "$s/item/file"
    _scope_save "$s" || return 1
    context=$(_scope_resume "$s") || return 1
    cmd=$(_scope_restore "$context")
    unlink "$s/item/file" && rmdir "$s/item" || return 1
    echo live > "$s/item"
    context=$(_scope_resume "$s") || return 1
    assert_eq "File and directory paths conflict. Restore per file." "$(grep '^File and directory' <<< "$context")" "file blocks directory" || return 1
    assert_eq "" "$(_scope_restore "$context")" "no destructive restore" || return 1
    assert_eq "REFUSED: File and directory paths conflict. Restore per file." "$(bash -c "$cmd")" "late conflict blocks restore" || return 1
    assert_eq live "$(cat "$s/item")" "file survives" || return 1
    _scope_save "$s" || return 1
    unlink "$s/item" && mkdir "$s/item" || return 1
    context=$(_scope_resume "$s") || return 1
    assert_eq "File and directory paths conflict. Restore per file." "$(grep '^File and directory' <<< "$context")" "directory blocks file" || return 1
    assert_eq "" "$(_scope_restore "$context")" "no directory replacement" || return 1
}
run_test test_recovery_refuses_directory_conflicts

test_restore_pins_verified_snapshot() {
    local s="$CLAUDE_SESSION_DIR" context cmd first second
    _scope_save "$s" || return 1
    first=$(git -C "$s" rev-parse "$_scope_ref") || return 1
    context=$(_scope_resume "$s") || return 1
    cmd=$(_scope_restore "$context")
    echo newer > "$s/other"
    _scope_save "$s" || return 1
    second=$(git -C "$s" rev-parse "$_scope_ref") || return 1
    git -C "$s" update-ref "$_scope_ref" "$first" || return 1
    unlink "$s/other" || return 1
    echo lost > "$s/README.md"
    (
        git() {
            if [ "$3" = checkout ]; then
                command git -C "$s" update-ref "$_scope_ref" "$second" || return 1
            fi
            command git "$@"
        }
        eval "$cmd"
    ) 2>/dev/null && return 1
    assert_eq edited "$(cat "$s/README.md")" "restored the inspected edit" || return 1
    assert_eq "" "$(git -C "$s" ls-files other)" "later snapshot never checked out" || return 1
    assert_eq "$second" "$(git -C "$s" rev-parse "$_scope_ref")" "discard preserves newer snapshot" || return 1
}
run_test test_restore_pins_verified_snapshot

test_snapshot_walk_loses_root_access() {
    local rc=0
    _scope_member game || return 1
    touch "$CLAUDE_SESSION_DIR/game/file"
    mkdir "$TEST_TMPDIR/bin" || return 1
    cat > "$TEST_TMPDIR/bin/perl" <<'STUB'
#!/bin/bash
set -euo pipefail
"$REAL_PERL" "$@"
case "$*" in *"opendir my"*) chmod 000 "$CS_SESSIONS_ROOT" ;; esac
STUB
    chmod +x "$TEST_TMPDIR/bin/perl" || return 1
    REAL_PERL=$(command -v perl) PATH="$TEST_TMPDIR/bin:$PATH" _scope_save "$CLAUDE_SESSION_DIR" || rc=1
    if [ -r "$CS_SESSIONS_ROOT" ]; then
        echo "SKIP: directory permissions do not prevent listing"
        rc=77
    fi
    chmod 700 "$CS_SESSIONS_ROOT" || return 1
    [ "$rc" = 0 ] || return "$rc"
    assert_eq "" "$(git -C "$CLAUDE_SESSION_DIR" for-each-ref --format='%(refname)' "$_scope_ref")" "access lost after listing skips snapshot" || return 1
}
run_test test_snapshot_walk_loses_root_access

test_snapshot_failed_base_keeps_previous_ref() {
    local s="$CLAUDE_SESSION_DIR" previous real_git
    _scope_member game || return 1
    _scope_save "$s/game" || return 1
    previous=$(git -C "$s" rev-parse "$_scope_ref") || return 1
    real_git=$(command -v git) || return 1
    mkdir "$TEST_TMPDIR/bin" || return 1
    cat > "$TEST_TMPDIR/bin/git" <<'STUB'
#!/bin/bash
set -euo pipefail
if [ "$*" = "rev-parse -q --verify HEAD" ]; then
    touch "$CS_SESSIONS_ROOT/failed"
    exit 128
fi
exec "$REAL_GIT" "$@"
STUB
    chmod +x "$TEST_TMPDIR/bin/git" || return 1
    echo new > "$s/game/new"
    REAL_GIT="$real_git" PATH="$TEST_TMPDIR/bin:$PATH" _scope_save "$s/game" || return 1
    [ -f "$CS_SESSIONS_ROOT/failed" ] || return 1
    assert_eq "$previous" "$(git -C "$s" rev-parse "$_scope_ref")" "failed HEAD lookup preserves prior snapshot" || return 1
}
run_test test_snapshot_failed_base_keeps_previous_ref

test_recovery_only_deletions() {
    local s="$CLAUDE_SESSION_DIR" context discard snapshot
    unlink "$s/.cs/memory/narrative.md" || return 1
    printf '{"session_id":"%s","tool_name":"Write","tool_input":{"file_path":"%s/README.md"}}\n' "$_scope_id" "$s" |
        bash "$HOOKS_DIR/autosave-commits.sh" || return 1
    snapshot=$(git -C "$s" rev-parse "$_scope_ref") || return 1
    echo current > "$s/.cs/memory/narrative.md"
    context=$(_scope_resume "$s") || return 1
    assert_eq "Only deletions were recorded. There is nothing to restore." "$(grep '^Only deletions' <<< "$context")" "no restorable changes" || return 1
    assert_eq "" "$(_scope_restore "$context")" "no empty checkout" || return 1
    discard=$(sed -n 's/^To discard, run: //p' <<< "$context")
    assert_eq "$(printf 'git -C %q update-ref -d %s %s' "$s" "$_scope_ref" "$snapshot")" "$discard" "discard inspected snapshot" || return 1
    bash -c "$discard" || return 1
    assert_eq current "$(cat "$s/.cs/memory/narrative.md")" "deleted file survives discard" || return 1
}
run_test test_recovery_only_deletions

test_recent_files_follow_member_history() {
    local s="$CLAUDE_SESSION_DIR" context
    _scope_member game || return 1
    echo own > "$s/game/file"
    git -C "$s" add game/file && git -C "$s" commit -qm member || return 1
    echo peer > "$s/README.md"
    git -C "$s" commit -qm peer -- README.md || return 1
    context=$(_scope_resume "$s/game") || return 1
    assert_eq "Recent commits: 1 in last 7 days (file)" "$(grep '^Recent commits:' <<< "$context")" "peer commit cannot hide member files" || return 1
}
run_test test_recent_files_follow_member_history

test_recovery_allows_gitlink_directory() {
    local s="$CLAUDE_SESSION_DIR" context cmd oid
    mkdir -p "$s/vendor/lib" || return 1
    oid=$(git -C "$s" rev-parse HEAD) || return 1
    git -C "$s" update-index --add --cacheinfo 160000 "$oid" vendor/lib || return 1
    git -C "$s" commit -qm gitlink || return 1
    _scope_save "$s" || return 1
    assert_eq "160000 commit $oid"$'\tvendor/lib' "$(git -C "$s" ls-tree "$_scope_ref" vendor/lib)" "snapshot retains gitlink" || return 1
    echo lost > "$s/README.md"
    context=$(_scope_resume "$s") || return 1
    cmd=$(_scope_restore "$context")
    assert_eq yes "${cmd:+yes}" "gitlink directory allows restore" || return 1
    bash -c "$cmd" || return 1
    assert_eq edited "$(cat "$s/README.md")" "restore applies the parent edit" || return 1
    assert_eq "160000 $oid 0"$'\tvendor/lib' "$(git -C "$s" ls-files -s vendor/lib)" "index retains gitlink" || return 1
}
run_test test_recovery_allows_gitlink_directory

test_ignored_member_snapshot() {
    local s="$CLAUDE_SESSION_DIR" m=sub/member
    mkdir -p "$s/$m/.cs" && ln -s "$s/$m" "$CS_SESSIONS_ROOT/member" || return 1
    echo base > "$s/$m/m.txt"
    git -C "$s" add "$m/m.txt" && git -C "$s" commit -qm member || return 1
    mkdir -p "$s/.git/info" || return 1
    echo 'sub/member/' >> "$s/.git/info/exclude"
    echo modified > "$s/$m/m.txt"
    echo peer > "$s/README.md"
    _scope_save "$s/$m" || return 1
    assert_eq $'.cs/memory/narrative.md\nREADME.md\nsub/member/m.txt' "$(git -C "$s" ls-tree -r --name-only "$_scope_ref")" "ignored member snapshots tracked files only" || return 1
    assert_eq $'M\tsub/member/m.txt' "$(git -C "$s" diff --name-status HEAD "$_scope_ref")" "only the tracked member edit changed" || return 1
    assert_eq modified "$(git -C "$s" show "$_scope_ref:$m/m.txt")" "saved member content" || return 1
}
run_test test_ignored_member_snapshot

test_ignored_member_without_tracked_files() {
    local s="$CLAUDE_SESSION_DIR"
    _scope_member game || return 1
    echo 'game/' > "$s/.gitignore"
    _scope_save "$s/game" || return 1
    assert_eq $'.cs/memory/narrative.md\nREADME.md' "$(git -C "$s" ls-tree -r --name-only "$_scope_ref")" "ignored untracked member still saves the base" || return 1
}
run_test test_ignored_member_without_tracked_files

test_failed_add_preserves_snapshot() {
    local s="$CLAUDE_SESSION_DIR" previous real_git
    _scope_save "$s" || return 1
    previous=$(git -C "$s" rev-parse "$_scope_ref") || return 1
    real_git=$(command -v git) || return 1
    mkdir "$TEST_TMPDIR/bin" || return 1
    cat > "$TEST_TMPDIR/bin/git" <<'STUB'
#!/bin/bash
set -euo pipefail
if [ "$1" = add ]; then
    echo "fixture add failure" >&2
    exit 1
fi
exec "$REAL_GIT" "$@"
STUB
    chmod +x "$TEST_TMPDIR/bin/git" || return 1
    REAL_GIT="$real_git" PATH="$TEST_TMPDIR/bin:$PATH" _scope_save "$s" 2>"$TEST_TMPDIR/err" || return 1
    assert_eq $'fixture add failure\ncs: autosave skipped because git add failed. The snapshot ref was left unchanged.' "$(cat "$TEST_TMPDIR/err")" "add failure reported" || return 1
    assert_eq "$previous" "$(git -C "$s" rev-parse "$_scope_ref")" "failed add preserves previous ref" || return 1
}
run_test test_failed_add_preserves_snapshot

test_older_library_preserves_parent_autosave() {
    local s="$CLAUDE_SESSION_DIR" hooks="$TEST_TMPDIR/old-hooks" context
    mkdir "$hooks" || return 1
    cp "$HOOKS_DIR/autosave-commits.sh" "$HOOKS_DIR/session-start.sh" "$HOOKS_DIR/cs-resolve.sh" "$HOOKS_DIR/cs-shared.sh" "$hooks/" || return 1
    # Model a kept library without the unit 3 helpers, even in a source
    # archive whose checkout has no history.
    echo 'unset -f _autosave_pwd _autosave_nested_sessions _autosave_members_match _autosave_restore_paths_ok' >> "$hooks/cs-shared.sh"
    local HOOKS_DIR="$hooks"
    _scope_member game || return 1
    echo own > "$s/game/file"
    _assert_autosave_tree $'.cs/memory/narrative.md\nREADME.md\ngame/file' "old library still saves the parent tree" || return 1
    assert_eq "" "$(git -C "$s" log -1 --format=%B "$_scope_ref" | grep '^cs-nested:' || true)" "fallback records no members" || return 1
    context=$(_scope_resume "$s") || return 1
    assert_eq "Nested sessions could not be checked. Restore per file." "$(grep '^Nested sessions' <<< "$context")" "missing walk explained for parent" || return 1
    assert_eq "" "$(_scope_restore "$context")" "no unchecked parent restore" || return 1
    _scope_save "$s/game" || return 1
    context=$(_scope_resume "$s/game") || return 1
    assert_eq "Nested sessions could not be checked. Restore per file." "$(grep '^Nested sessions' <<< "$context")" "missing walk explained for member" || return 1
    assert_eq "" "$(_scope_restore "$context")" "no unchecked member restore" || return 1
}
run_test test_older_library_preserves_parent_autosave

report_results
