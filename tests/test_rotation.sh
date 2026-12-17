#!/usr/bin/env bash
# ABOUTME: Tests for conversation rotation: the rotated timeline event, the
# ABOUTME: handoff handshake (prompt, consumption), the context nudge, and cs -conversations.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"


HOOKS_DIR="$SCRIPT_DIR/../hooks"

UUID_A="11111111-1111-4111-8111-111111111111"
UUID_B="22222222-2222-4222-8222-222222222222"

# Args-echoing claude stub; exits 1 on --resume when $1 = fail-resume.
_stub_claude() {  # [fail-resume]
    local mode="${1:-}"
    if [ "$mode" = "fail-resume" ]; then
        cat > "$TEST_TMPDIR/claude-stub" << 'SCRIPT'
#!/bin/bash
case "$*" in *--resume*) exit 1;; esac
echo "STUB_ARGS: $*"
exit 0
SCRIPT
    else
        cat > "$TEST_TMPDIR/claude-stub" << 'SCRIPT'
#!/bin/bash
echo "STUB_ARGS: $*"
exit 0
SCRIPT
    fi
    chmod +x "$TEST_TMPDIR/claude-stub"
    export CLAUDE_CODE_BIN="$TEST_TMPDIR/claude-stub"
}

# Create a real session via cs itself (is_new=true launches without a prompt;
# the stub exits immediately). Returns nothing; the dir is $CS_SESSIONS_ROOT/$1.
_rot_session() {  # name
    _stub_claude
    "$CS_BIN" "$1" </dev/null >/dev/null 2>&1 || true
}

# Ambient env + session dir for driving hooks directly (no cs launch).
_rot_hook_session() {  # name
    local dir="$CS_SESSIONS_ROOT/$1"
    mkdir -p "$dir/.cs/local" "$dir/.cs/memory"
    touch "$dir/.cs/local/session.log"
    # The actor's own narrative, just written, so the narrative reminder stays
    # out of the Stop notices these tests read.
    printf 'alice\n' > "$dir/.cs/local/identity"
    printf '# narrative\n' > "$dir/.cs/memory/narrative.alice.md"
    # Model a cs-launched lead: rotation events come from the rebind, which the
    # hook performs only for the claude cs exec'd into, matched by pid.
    export CS_LEAD_PID=$$
    export CLAUDE_PID=$$
    export CLAUDE_SESSION_NAME="$1"
    export CLAUDE_SESSION_DIR="$dir"
    export CLAUDE_SESSION_META_DIR="$dir/.cs"
}

_timeline() { cat "$CLAUDE_SESSION_META_DIR/timeline.jsonl" 2>/dev/null; }

# ============================================================================
# Cycle 1: rotated event emission
# ============================================================================

test_hook_mismatch_emits_rebind_event() {
    _rot_hook_session "rot-hook"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    echo "{\"session_id\":\"$UUID_B\",\"cwd\":\"$CLAUDE_SESSION_DIR\",\"source\":\"resume\"}" \
        | bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1 || return 1
    local ev
    ev=$(_timeline | jq -c 'select(.event == "rotated")' 2>/dev/null)
    [ -n "$ev" ] || { echo "  FAIL: no rotated event emitted"; return 1; }
    assert_output_contains "$ev" "\"from\":\"$UUID_A\"" "event carries the old UUID" || return 1
    assert_output_contains "$ev" "\"to\":\"$UUID_B\"" "event carries the new UUID" || return 1
    assert_output_contains "$ev" '"reason":"rebind"' "hook-discovered change is a rebind" || return 1
}

test_hook_matching_uuid_emits_nothing() {
    _rot_hook_session "rot-hook-same"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    echo "{\"session_id\":\"$UUID_A\",\"cwd\":\"$CLAUDE_SESSION_DIR\",\"source\":\"resume\"}" \
        | bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1 || return 1
    local n
    n=$(_timeline | grep -c '"event":"rotated"' 2>/dev/null || true)
    assert_eq "0" "$n" "matching UUIDs must not emit a rotated event" || return 1
}

test_decline_resume_emits_declined_event() {
    _rot_session "rot-decline"
    local dir="$CS_SESSIONS_ROOT/rot-decline"
    local old
    old=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    "$CS_BIN" rot-decline <<< "n" >/dev/null 2>&1 || true
    local new
    new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    [ "$new" != "$old" ] || { echo "  FAIL: decline did not rebind"; return 1; }
    local ev
    ev=$(jq -c 'select(.event == "rotated")' "$dir/.cs/timeline.jsonl" 2>/dev/null | tail -1)
    assert_output_contains "$ev" '"reason":"declined-resume"' "decline reason recorded" || return 1
    assert_output_contains "$ev" "\"from\":\"$old\"" "old UUID recorded" || return 1
    assert_output_contains "$ev" "\"to\":\"$new\"" "new UUID recorded" || return 1
}

test_resume_failure_emits_resume_failed_event() {
    _rot_session "rot-fail"
    local dir="$CS_SESSIONS_ROOT/rot-fail"
    _stub_claude fail-resume
    "$CS_BIN" rot-fail <<< "" >/dev/null 2>&1 || true
    local ev
    ev=$(jq -c 'select(.event == "rotated")' "$dir/.cs/timeline.jsonl" 2>/dev/null | tail -1)
    assert_output_contains "$ev" '"reason":"resume-failed"' "fast resume failure recorded" || return 1
}

# cs stays as claude's parent on a resume it cannot be sure of, and a claude
# that fails within three seconds is read as a conversation that would not
# resume, so cs starts a fresh one. When that claude ended because its session
# was removed (`cs -rm <name> --force` while it was exiting), the fresh start
# would build the session's .cs/local/state again from its path and launch a
# claude in a directory that is gone. cs exits with claude's status instead,
# writing nothing and starting nothing.
test_resume_failure_leaves_a_removed_session_removed() {
    _rot_session "rot-gone"
    local dir="$CS_SESSIONS_ROOT/rot-gone" out rc=0
    cat > "$TEST_TMPDIR/claude-stub" << 'SCRIPT'
#!/bin/bash
case "$*" in *--resume*) rm -rf "$CS_TEST_REMOVE_DIR"; exit 1;; esac
echo "STUB_ARGS: $*"
exit 0
SCRIPT
    out=$(CS_TEST_REMOVE_DIR="$dir" "$CS_BIN" rot-gone <<< "" 2>&1) || rc=$?
    assert_not_exists "$dir" "the removed session stays removed" || return 1
    assert_output_not_contains "$out" "STUB_ARGS:" "no fresh claude starts for a removed session" || return 1
    assert_output_not_contains "$out" "Starting fresh" "no fresh start is announced for a removed session" || return 1
    assert_eq "1" "$rc" "cs exits with the status of the claude that ended" || return 1
}

run_test test_hook_mismatch_emits_rebind_event
run_test test_hook_matching_uuid_emits_nothing
run_test test_decline_resume_emits_declined_event
run_test test_resume_failure_emits_resume_failed_event
run_test test_resume_failure_leaves_a_removed_session_removed

# ============================================================================
# Cycle 2: the rotate skill ships and is registered
# ============================================================================

test_rotate_skill_exists_with_frontmatter() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    [ -f "$skill" ] || { echo "  FAIL: skills/rotate/SKILL.md missing"; return 1; }
    assert_eq "---" "$(head -1 "$skill")" "SKILL.md opens with YAML frontmatter" || return 1
    assert_file_contains "$skill" "name: rotate" "frontmatter names the skill" || return 1
    assert_file_contains "$skill" "description:" "frontmatter has a description" || return 1
    assert_file_contains "$skill" "status: unconsumed" "skill teaches the frontmatter contract" || return 1
    assert_file_contains "$skill" ".cs/handoffs/" "skill targets the tracked handoff store" || return 1
}

# cs offers and loads only a handoff whose file name is plain, so the skill
# that names the file keeps the slug inside that rule by construction.
test_rotate_skill_slug_is_a_plain_name() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "slug is ASCII: lowercase letters, digits and hyphens only, at most 60" \
        "the skill limits the slug to characters cs offers" || return 1
}

# Nothing else in cs deletes a handoff, so without a prune rule .cs/handoffs/
# grows without bound in a tracked, shared directory. The rule has to be
# spelled out precisely: which statuses are droppable, the age source, and the
# floor that keeps a burst of rotations from emptying the store.
# The skill's last line is the only manual step left in a rotation, and a hook
# cannot take it: nothing reachable from a tool result or a hook can submit to
# Claude Code's command queue, so /clear is always the user's keystroke. That
# makes it the one thing the skill must not bury in prose.
# The handoff is the only artifact that survives the /clear: the transcript is
# gone, and whatever the handoff failed to carry is simply unknown to the next
# conversation. That failure is silent — nothing looks broken, the work just
# proceeds without facts nobody can tell are missing — so it runs on the
# strongest model available rather than on whatever the session happened to be
# using when context ran out.
# The 7 body sections are Claude Code's own compaction template with two
# deleted, and one of the deleted ones — "Errors and fixes", which the bundle
# describes as covering user feedback and what was done differently — is where
# "a rejected alternative and the reason it lost" belongs. That rule was added
# later with no section to hold it, and across ten real handoffs the fact class
# scattered across five different sections while 8 of 10 invented their own
# structure for it. At 80% context the heading list is the writer's recall
# scaffold: a fact with no container is not misfiled, it is never remembered.
test_rotate_skill_has_a_home_for_rejected_alternatives() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "Settled and rejected" \
        "the body needs a section for decisions and dead ends" || return 1
    assert_file_contains "$skill" "rejected with the reason they lost" \
        "and it must name rejected alternatives explicitly" || return 1
    # An empty section must be stated, not skipped: a heading a writer may
    # silently omit is the same as no heading under context pressure.
    assert_file_contains "$skill" "none" \
        "an empty section must say so rather than vanish" || return 1
}

# The one MEASURED silent failure in the corpus was provenance, not length: a
# handoff asserted as fact that a tool rewrites a prompt, and its successor
# recorded "It does not. I built an entire investigation on that unchecked
# characterisation." The template asks for no epistemic status, so a claim read
# off a README and a claim measured live look identical to a reader with zero
# memory of how either was learned.
# Pass one must carry every conversation-only fact, but the section list gave
# them no container and step 4 said "pass two is where exact readings live".
# In 4 sampled handoffs, 3 writers invented their own section for these facts;
# the one that did not carried both of the wrong claims found. A named section
# in pass one, checked item by item as pass one is written, closes both.
test_rotate_skill_has_a_home_for_conversation_only_facts() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "3\. Conversation-only facts" \
        "the body needs a pass-one section for facts that exist nowhere else" || return 1
    assert_file_contains "$skill" "check each one off" \
        "and a checklist as pass one is written" || return 1
    if grep -q 'pass two is where exact readings live' "$skill"; then
        echo "  FAIL: exact readings belong to pass one, not pass two"; return 1
    fi
}

# A successor appends its report to the handoff it consumed, and nothing
# commits it: step 7's prune deletes spent handoffs on the premise that git
# history keeps them, which is false for an uncommitted report (Codex and
# Fable, 2026-09-24). The prune must skip a handoff with uncommitted changes.
test_rotate_skill_keeps_successor_reports() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "it has no uncommitted changes" \
        "the prune must not delete an uncommitted successor report" || return 1
    assert_file_contains "$skill" "Successor report" \
        "the prune names the successor report it keeps" || return 1
}

# .cs/ is gitignored in some checkouts, and `git status --porcelain` prints
# nothing for an ignored file, so the uncommitted-changes check passes a
# handoff git never saw: 2026-08-24-theme-and-claide-followup.md was consumed,
# 30+ days old and outside the newest 10, and pruning it would have deleted the
# only copy (2026-09-24). The prune must require the file to be tracked.
test_rotate_skill_prunes_only_tracked_handoffs() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "git ls-files --error-unmatch" \
        "the prune must skip a handoff git does not track" || return 1
}

# Completed native task rows pile up in the live list every conversation
# re-reads (443 of 454 rows in one session). The rotation moves them out
# through cs -archive-tasks: plan first (the standing answer and the rows),
# one question while the answer is unasked, recorded with answer yes|no, then
# run. A rotation the cs mod forced, or ran from its one-key rotate button,
# drives itself and must not stop to ask: the skill reads that from plan's
# forced: line (cs compares .cs/local/cs.forced and .cs/local/cs.pressed with
# the conversation's id; test_task_archive.sh pins that), never from
# CS_ROTATE_FORCE_CTX, a threshold that is unset by default while forcing is on
# and that a person who rotates by hand may have set. All of it happens before
# step 9 arms the handoff, which stays the last step.
test_rotate_skill_archives_completed_task_rows_before_arming() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md" step8
    step8=$(awk '/^8\. /{p=1} /^9\. /{p=0} p' "$skill")
    [ -n "$step8" ] || { echo "  FAIL: the skill has no step 8"; return 1; }
    assert_output_contains "$step8" 'cs -archive-tasks plan' "step 8 reads the plan first" || return 1
    assert_output_contains "$step8" 'answer: unasked' "it asks only while the session has not answered" || return 1
    assert_output_contains "$step8" 'cs -archive-tasks answer yes' "a yes is recorded" || return 1
    assert_output_contains "$step8" 'cs -archive-tasks answer' "the answer is recorded through cs" || return 1
    assert_output_contains "$step8" 'cs -archive-tasks run' "and the run moves the rows" || return 1
    assert_output_contains "$step8" '`forced: yes`' "a forced rotation is read from plan's forced: line" || return 1
    assert_output_contains "$step8" 'on its own or from its one-key rotate button' \
        "and so is a press of the button" || return 1
    assert_output_contains "$step8" 'With `forced: yes`, do not ask: skip the archive this time.' \
        "and does not stop to ask" || return 1
    assert_output_contains "$step8" 'With `forced: no`, ask' "any other /rotate asks" || return 1
    assert_output_not_contains "$step8" 'CS_ROTATE_FORCE_CTX' "the threshold setting decides nothing here" || return 1
}

test_rotate_skill_requires_provenance_on_claims() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "was established" \
        "behavioural claims must carry their provenance" || return 1
    assert_file_contains "$skill" "assumed" \
        "and an honest default when the writer cannot recall it" || return 1
    # Measured 2026-09-24 across 40 handoffs: "measured" in 38, "assumed" in 1.
    # The label landed per bullet, so a cause inferred beside a measured symptom
    # rode under MEASURED and its successor built on it; and a bare "--host
    # ghost fails" sent a full suite to the local machine when the working
    # host was already in memory.
    assert_file_contains "$skill" "on the claim, not on the bullet" \
        "an inferred cause inside a measured bullet needs its own label" || return 1
    assert_file_contains "$skill" "the command that failed" \
        "a claim that something fails must carry the failing command" || return 1
}

# The successor is told to execute the next-step section, and in-document
# retrieval degrades with length — so the thing it needs first must not be the
# thing it finds last. "Write it first" only means anything as tool-call order:
# a Write lands whole or not at all, so the first pass is a Write of its own,
# on disk before the second pass appends to it, or a compaction mid-rotation
# loses exactly what was meant to survive it.
test_rotate_skill_puts_the_next_step_first() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "1\. Next Step" \
        "Next Step must open the body, not close it" || return 1
    # The successor acts on Next Step before it reads anything else, so a fact
    # the first action needs has to be there even when it also lives in a
    # committed file or in memory.
    assert_file_contains "$skill" "without looking anything up" \
        "Next Step must carry every fact its first action needs" || return 1
    # A/B 2026-09-24: a Next Step said "no rc= line -> rerun the suite" while
    # the run could still be going, which starts a second full suite beside it.
    assert_file_contains "$skill" "already done or still running" \
        "an action that starts work must say how to check it is not in flight" || return 1
    # 2026-09-25: a Next Step said to switch branches; session start had
    # flipped the handoff to consumed, so git refused the switch.
    assert_file_contains "$skill" "flips its \`status:\` to \`consumed\`" \
        "a Next Step that needs a clean worktree must name the consumed flip" || return 1
    assert_file_contains "$skill" "append" \
        "the second pass must append, since a Write replaces the whole file" || return 1
    # Pass one is durable once the Write returns: it is on disk, and the
    # autosave hook snapshots every Write into the conversation's shadow ref
    # wherever git does not ignore .cs/. Nothing in the rotation commits
    # (Alex, 2026-10-14: "No commits at all").
    assert_file_contains "$skill" "Pass one is durable once the Write returns" \
        "the skill says why the first pass is safe uncommitted" || return 1
    assert_file_contains "$skill" "autosave-commits\.sh" \
        "naming the hook that keeps it" || return 1
    assert_file_not_contains "$skill" "second commit" \
        "there is no second commit" || return 1
    assert_file_not_contains "$skill" "Commit the first pass" \
        "and no commit of the first pass" || return 1
    if grep -q -- '--amend\|amend the' "$skill"; then
        echo "  FAIL: amending replaces the only faithful copy of pass one"; return 1
    fi
}

# Arming is the last step. An armed marker is disarmed by the launch prompt on
# Y, n, Enter or a key the prompt does not offer (at critical context with the
# conversation's own handoff pending, Enter or such a key arms it instead) and
# nothing re-arms it, while an unarmed handoff on
# disk is still offered by that prompt's scan — so arming before the ritual can finish
# turns an interruption into a bare /clear. Pinned by ORDER in the file: the arm
# step must come after the retire step and the task archive, and no numbered
# step commits.
test_rotate_skill_arms_last() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    local arm archive retire tell steps
    arm=$(grep -n '^[0-9]*\. Arm it' "$skill" | head -1 | cut -d: -f1)
    archive=$(grep -n '^[0-9]*\. Archive completed task rows' "$skill" | head -1 | cut -d: -f1)
    retire=$(grep -n '^[0-9]*\. Retire this machine' "$skill" | head -1 | cut -d: -f1)
    tell=$(grep -n '^[0-9]*\. Tell the user' "$skill" | head -1 | cut -d: -f1)
    [ -n "$arm" ] && [ -n "$archive" ] && [ -n "$retire" ] && [ -n "$tell" ] \
        || { echo "  FAIL: could not locate the arm, archive, retire and tell steps"; return 1; }
    [ "$archive" -gt "$retire" ] \
        || { echo "  FAIL: the archive must follow the retire step (archive at $archive, retire at $retire)"; return 1; }
    [ "$arm" -gt "$archive" ] && [ "$arm" -gt "$retire" ] \
        || { echo "  FAIL: arming must follow the archive and the retire step (arm at $arm)"; return 1; }
    [ "$arm" -lt "$tell" ] \
        || { echo "  FAIL: arming must precede telling the user to /clear"; return 1; }
    steps=$(grep -E '^[0-9]+\. ' "$skill" | grep -ci 'commit')
    assert_eq "0" "$steps" "no numbered step commits" || return 1
}

# A rotation makes no commit (Alex, 2026-10-14: "No commits at all"): the
# handoff, the supersedings, the prunes and the task archive stay on disk, and
# files under .cs/ are committed only when the user asks. The skill says so in
# step 8 and gives no git add or git commit to run, so a model has no commit
# to make and no subject to invent.
test_rotate_skill_makes_no_commit() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md" step8
    step8=$(awk '/^8\. /{p=1} /^9\. /{p=0} p' "$skill")
    assert_output_contains "$step8" "The rotation makes no commit." "step 8 says no commit is made" || return 1
    assert_output_contains "$step8" "stay on disk, uncommitted" "and that the files stay on disk" || return 1
    assert_output_contains "$step8" "commit them only when the user asks." \
        "and that only the user's ask commits them" || return 1
    assert_file_not_contains "$skill" "git commit" "the skill runs no git commit" || return 1
    assert_file_not_contains "$skill" "git add" "and stages nothing" || return 1
    assert_file_not_contains "$skill" "session: handoff" "and names no commit subject" || return 1
}

test_rotate_skill_pins_a_model_that_cannot_refuse() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    # A handoff is selection under judgment, and author draw moves what a
    # successor can recover as much as length does, so the artifact gets a
    # quality floor rather than whatever model the session happens to be on.
    # The family alias, not a point release: a point release keeps an older
    # Opus once a newer one ships, and a prefix regex would match both ids and
    # never notice the pin aging. Fable is unusable here whatever its quality:
    # it is the one model that requires usage credits, so a session out of
    # credits loses the command at the exact moment context is nearly full.
    assert_file_contains "$skill" "^model: opus$" \
        "the rotate skill must pin the opus family, not a point release and not a credit-gated model" || return 1
    if [ "$(head -1 "$skill")" != "---" ]; then
        echo "  FAIL: the skill must open with a YAML frontmatter block"
        return 1
    fi
}

# The handoff carries two voices, and they do not compress equally. What the
# user said, asked for or corrected is the part a successor cannot re-derive
# and the part most likely to drift when paraphrased; the writer's own
# reasoning compresses to what it concluded. The best handoffs in this store
# quote the user's corrections verbatim in the request section; this pin makes
# that an instruction rather than a habit.
test_rotate_skill_keeps_the_users_words_close() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "close to their own words" \
        "what the user said must stay close to their own words" || return 1
}

# The skill asks for length on the facts that exist nowhere else. Without a
# counterweight that reads as licence for length everywhere, and a long handoff
# degrades retrieval of exactly the facts it was meant to carry. There is no byte cap (a cap drops facts the
# skill cannot rank), so the shape is asymmetric: complete on the
# unrecoverable, concise on the rest.
test_rotate_skill_spends_length_asymmetrically() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "keep everything else concise" \
        "length is for the unrecoverable facts only; the rest stays concise" || return 1
}

# cs launches claude with CLAUDE_CODE_TASK_LIST_ID set to the session name
# (lib/75-launch.sh), and Claude Code resolves ~/.claude/tasks/<id>/ from it,
# so under cs the native task list is keyed to the SESSION and survives the
# /clear: the successor inherits it. The skill has to say so, or a writer
# assumes the default per-conversation keying and a successor mirrors a list
# it already holds, splitting progress across duplicates. Measured 2026-09-02
# against the 2.1.258 bundle and the live processes.
test_rotate_skill_says_native_tasks_survive_the_clear() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "native task list is keyed to the session" \
        "the skill must state that the native list is per session under cs" || return 1
    assert_file_contains "$skill" "inherits it" \
        "and that the successor inherits it rather than starting empty" || return 1
}

test_rotate_skill_ends_on_the_one_manual_step() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    # The property is what the skill INSTRUCTS Claude to emit, not where the
    # instruction sits in the file. Pin the three parts that make it
    # unmissable: the final line is the /clear call to action, nothing follows
    # it, and it is set apart rather than folded into prose.
    assert_file_contains "$skill" "End your response with the instruction" \
        "the skill must direct the instruction to the end of the response" || return 1
    assert_file_contains "$skill" "nothing after it" \
        "and forbid a summary trailing it, which is what buried it before" || return 1
    assert_file_contains "$skill" 'Run `/clear` now' \
        "and give the exact line to emit, set apart in bold" || return 1
}

# The auto-start made the old wording false. "It will not act until they send
# their next message" is precisely what the kick removed, and a skill that still
# says it teaches the user to sit and wait for a prompt that never comes.
test_rotate_skill_does_not_promise_the_rotation_waits() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_not_contains "$skill" "will not act until" \
        "the rotation now starts itself; the skill must not say otherwise" || return 1
    assert_file_contains "$skill" "on its own" \
        "and must say the fresh conversation begins the work by itself" || return 1
}

test_rotate_skill_teaches_the_prune_rule() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "30 days" \
        "skill names the age cutoff" || return 1
    assert_file_contains "$skill" "10 newest" \
        "skill names the floor that survives the cutoff" || return 1
    assert_file_contains "$skill" "created:" \
        "skill reads the age from the frontmatter date" || return 1
    grep -q "never the file's mtime" "$skill" \
        || { echo "  FAIL: skill must rule out mtime as the age source"; return 1; }
    grep -q "never .status: unconsumed." "$skill" \
        || { echo "  FAIL: skill must forbid deleting an unconsumed handoff"; return 1; }
}

test_rotate_skill_registered_in_both_manifests() {
    grep -A 5 '^CS_SKILLS=(' "$SCRIPT_DIR/../lib/01-manifests.sh" | grep -q 'rotate' \
        || { echo "  FAIL: rotate missing from lib/01-manifests.sh CS_SKILLS"; return 1; }
    grep -A 5 '^CS_SKILLS=(' "$SCRIPT_DIR/../install.sh" | grep -q 'rotate' \
        || { echo "  FAIL: rotate missing from install.sh CS_SKILLS"; return 1; }
}

test_rotate_skill_documents_the_clear_route() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "pending-handoff" \
        "skill arms the marker itself" || return 1
    assert_file_contains "$skill" "/clear" \
        "skill points the user at the in-process route" || return 1
    assert_file_contains "$skill" "superseded" \
        "skill retires its own stale handoffs" || return 1
    assert_file_contains "$skill" "session.log" \
        "superseding is scoped by this machine's own conversation log" || return 1
    assert_file_not_contains "$skill" "never edits .cs/local/state" \
        "the stale no-state contract is gone" || return 1
}

test_rotate_skill_governs_what_goes_into_the_handoff() {
    # The handoff is written by a model summarising a conversation, committed
    # by step 8 into a store the session .gitignore does not cover, and read
    # back as the next conversation's prompt. Published and re-read: both
    # halves are why the body needs rules.
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" "Redact" \
        "the skill must tell the writer to redact secrets" || return 1
    assert_file_contains "$skill" "tokens" \
        "the redaction rule must name what to look for" || return 1
    assert_file_contains "$skill" "personally identifying" \
        "redaction covers personal data, not just credentials" || return 1
    assert_file_contains "$skill" "Reference committed work" \
        "the skill must stop the handoff re-summarising committed work" || return 1
    # A handoff scored 0 of 60 on facts that existed only in the conversation —
    # rejected alternatives, exact readings, run ids, event order. The reference
    # rule is right for committed work and silently drops everything else,
    # because there is no path to point at.
    assert_file_contains "$skill" "restate what a successor cannot recover" \
        "the skill must require conversation-only facts be written down" || return 1
    # A handoff said "use drive.sh" for a cs session; drive.sh ran bare claude,
    # and the successor spent 23 tool calls finding out and writing a new one.
    assert_file_contains "$skill" "says in one clause what it does" \
        "a pointer to a script must say what the script does" || return 1
    # Rotation fires when context is hot, and past ~88% an autocompaction can
    # land first — the handoff would then be distilled from a summary, losing
    # the verbatim facts, with nothing to show it happened.
    assert_file_contains "$skill" "say so in the handoff" \
        "a handoff written without full fidelity must label itself" || return 1
    # The restate rule asks for exact readings written down as they were, and an
    # exact reading is where a secret hides — in a tracked, shared file, judged
    # at hot context. Redaction has to survive that pressure.
    assert_file_contains "$skill" "Re-read the finished body" \
        "redaction must be re-checked after the body is written" || return 1
    # A handoff kept a user's body stats out as "personal data" yet quoted
    # their pain history verbatim in USER, while the plan holding the same
    # detail stayed untracked on purpose. Not identifying, still sensitive,
    # and the verbatim rule pulled it in.
    assert_file_contains "$skill" "sensitive personal detail" \
        "redaction covers sensitive personal detail, not only identifying data" || return 1
    assert_file_contains "$skill" "Redaction outranks every rule" \
        "neither the verbatim ledger nor Next Step's inline rule may override redaction" || return 1
    # A handoff's Next Step listed the question that gated all its work as the
    # fifth bullet, after the steps it blocked.
    assert_file_contains "$skill" "the blocker opens Next Step" \
        "a blocker must lead Next Step, ahead of the steps it gates" || return 1
}


test_rotate_skill_reads_parent_from_state_not_the_launch_env() {
    # CS_CLAUDE_SESSION_ID is the LAUNCH uuid: exported once per cs process
    # (lib/75-launch.sh) and never refreshed, on purpose — session-start.sh
    # keys its ref-rename guard on it still naming this process's predecessor.
    # .cs/local/state is what tracks the current conversation, rebound by the
    # hook on every fresh conversation. The two agree only until the first
    # /clear, so preferring the env var writes the GRANDPARENT as parent: on a
    # second rotation, and step 7 supersedes by matching parent: against the
    # session log.
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    local state_line env_line
    state_line=$(grep -n 'claude_session_id' "$skill" | head -1 | cut -d: -f1)
    env_line=$(grep -n 'CS_CLAUDE_SESSION_ID' "$skill" | head -1 | cut -d: -f1)
    [ -n "$state_line" ] || { echo "  FAIL: skill never names .cs/local/state's claude_session_id"; return 1; }
    [ -n "$env_line" ] || { echo "  FAIL: skill never names CS_CLAUDE_SESSION_ID"; return 1; }
    [ "$state_line" -lt "$env_line" ] || {
        echo "  FAIL: skill offers CS_CLAUDE_SESSION_ID (line $env_line) before the state file (line $state_line); the launch uuid is stale after a /clear"
        return 1
    }
    assert_file_contains "$skill" "launch" \
        "the skill says why the env var is only a fallback" || return 1
}

run_test test_rotate_skill_exists_with_frontmatter
run_test test_rotate_skill_slug_is_a_plain_name
run_test test_rotate_skill_has_a_home_for_rejected_alternatives
run_test test_rotate_skill_has_a_home_for_conversation_only_facts
run_test test_rotate_skill_keeps_successor_reports
run_test test_rotate_skill_prunes_only_tracked_handoffs
run_test test_rotate_skill_requires_provenance_on_claims
run_test test_rotate_skill_archives_completed_task_rows_before_arming
run_test test_rotate_skill_puts_the_next_step_first
run_test test_rotate_skill_arms_last
run_test test_rotate_skill_makes_no_commit
run_test test_rotate_skill_pins_a_model_that_cannot_refuse
run_test test_rotate_skill_keeps_the_users_words_close
run_test test_rotate_skill_spends_length_asymmetrically
run_test test_rotate_skill_says_native_tasks_survive_the_clear
run_test test_rotate_skill_ends_on_the_one_manual_step
run_test test_rotate_skill_does_not_promise_the_rotation_waits
run_test test_rotate_skill_teaches_the_prune_rule
run_test test_rotate_skill_registered_in_both_manifests
run_test test_rotate_skill_documents_the_clear_route
run_test test_rotate_skill_governs_what_goes_into_the_handoff
run_test test_rotate_skill_reads_parent_from_state_not_the_launch_env

# ============================================================================
# Cycle 3: three-way launch prompt
# ============================================================================

_seed_handoff() {  # session_dir, basename, status, [parent, default $UUID_A]
    mkdir -p "$1/.cs/handoffs"
    cat > "$1/.cs/handoffs/$2" << EOF
---
parent: ${4:-$UUID_A}
created: 2026-07-16T10:00:00Z
purpose: test rotation
status: $3
---

## 7. Next Step
Continue the test.
EOF
}

# A transcript for the conversation a session is bound to, holding a prompt
# and its reply: the conversation has said something, which is what lets the
# card describe a context reading as its own.
_stage_transcript() {  # session
    local dir="$CS_SESSIONS_ROOT/$1" id proj
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    proj="$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$dir")"
    mkdir -p "$proj"
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"hi"}}' \
        '{"type":"assistant","message":{"role":"assistant","content":"hello"}}' > "$proj/$id.jsonl"
}

# The status line's stamp for the conversation a session is bound to, as it
# writes it once that conversation has replied: the reading in context-pct,
# and the conversation's transcript beside it.
_stamp_context() {  # session, reading
    _stage_transcript "$1"
    printf '%s\n' "$2" > "$CS_SESSIONS_ROOT/$1/.cs/local/context-pct"
}

test_prompt_unchanged_without_handoff() {
    _rot_session "rot-plain"
    local output
    output=$("$CS_BIN" rot-plain <<< "n" 2>&1) || true
    assert_output_contains "$output" "Continue previous conversation?" "prompt present" || return 1
    grep -q '\[Y/n\] ' <<< "$output" \
        || { echo "  FAIL: two-way prompt suffix must stay byte-identical"; return 1; }
    if grep -q '\[Y/n/r/d\]' <<< "$output"; then
        echo "  FAIL: handoff prompt must not appear without a pending handoff"
        return 1
    fi
    if grep -q "Rotation handoff pending" <<< "$output"; then
        echo "  FAIL: pending notice must not appear without a pending handoff"
        return 1
    fi
}

# The launch card asks whether to continue a conversation without saying how
# much room is left. cs-statusline stamps the figure every render, keyed by
# session name — so the card reports the last conversation to render HERE, and
# says exactly that rather than attributing it to the one being resumed.
test_resume_prompt_shows_the_previous_conversations_context() {
    _rot_session "rot-ctx"
    _stamp_context rot-ctx 64
    local output
    output=$("$CS_BIN" rot-ctx <<< "n" 2>&1) || true
    # Piped stdout has no colour at all (setup_palette blanks every code when
    # stdout is not a TTY), so the escape belongs in the pty test below; here
    # only the text is assertable.
    assert_output_contains "$output" "64% context used" "the card must carry a context row" || return 1
    assert_output_contains "$output" "Continue previous conversation?" "prompt still present" || return 1
}

# The readout is a row in the launch card, carrying the gradient bar and sitting
# with the other session facts — not a loose line above the prompt with nothing
# separating it from the question. No pty needed: the card renders the same on a
# pipe, and a pty here would stop on the resume prompt with nothing to answer it.
test_context_row_sits_in_the_card_above_the_prompt() {
    _rot_session "rot-card"
    _stamp_context rot-card 64
    local output ctx_line prompt_line
    output=$("$CS_BIN" rot-card <<< "n" 2>&1) || true
    ctx_line=$(printf '%s\n' "$output" | grep -n "64% context used" | head -1 | cut -d: -f1)
    prompt_line=$(printf '%s\n' "$output" | grep -n "Continue previous conversation" | head -1 | cut -d: -f1)
    [ -n "$ctx_line" ] || { echo "  FAIL: no context row in the card"; return 1; }
    [ -n "$prompt_line" ] || { echo "  FAIL: no resume prompt"; return 1; }
    [ "$ctx_line" -lt "$prompt_line" ] \
        || { echo "  FAIL: the context row must sit above the prompt (row $ctx_line, prompt $prompt_line)"; return 1; }
    # The card's bar prefixes the row, which is what separates it from the prompt.
    grep -q "▌.*64% context used" <<< "$output" \
        || { echo "  FAIL: the context row must carry the card's bar"; return 1; }
}

# Secrets and context are both one short fact each, and stacking them made the
# card two rows taller than it needed to be. They share a row when both are
# present. Either alone still gets its own row, so the row is not conditional
# on the pair.
#
# Drives the real seam rather than a fabricated one: the card counts via
# `cs-secrets list`, so the test stores a secret in an isolated store and lets
# the card find it. A test that stubbed the count would assert the layout
# against a number the card never actually computes.
test_secrets_and_context_share_one_card_row() {
    _rot_session "rot-pair"
    _stamp_context rot-pair 64
    # No SKIP branch: test_lib puts bin/ on PATH and scopes HOME, so the seed
    # runs the tree under review into a throwaway store, on CI as much as
    # here. A skip would return 0 exactly where the suite is gated.
    printf 'v\n' | CS_SECRETS_BACKEND=encrypted CS_SECRETS_PASSWORD=test-pw \
        CLAUDE_SESSION_NAME=rot-pair "$SCRIPT_DIR/../bin/cs-secrets" set PAIRKEY >/dev/null 2>&1 \
        || { echo "  FAIL: could not seed a secret into the scoped store"; return 1; }
    local output line
    output=$(CS_SECRETS_BACKEND=encrypted CS_SECRETS_PASSWORD=test-pw \
        "$CS_BIN" rot-pair <<< "n" 2>&1) || true
    line=$(printf '%s\n' "$output" | grep "context used" | head -1)
    [ -n "$line" ] || { echo "  FAIL: no context row"; return 1; }
    case "$line" in
        *secret*) ;;
        *) echo "  FAIL: secrets and context must share one row, got: $line"; return 1 ;;
    esac
    # The separator is a literal glyph. An echo -e escape (\u00b7) is printed
    # as six characters by /bin/bash 3.2, the floor and the macOS CI lane, so
    # assert the glyph itself rather than just the two facts around it.
    case "$line" in
        *'·'*) ;;
        *) echo "  FAIL: the row must join its two facts with a middle dot, got: $line"; return 1 ;;
    esac
    case "$line" in
        *'\u00b7'*) echo "  FAIL: the separator escape reached the terminal literally"; return 1 ;;
    esac
    # One row, not two.
    local n; n=$(printf '%s\n' "$output" | grep -c 'secret')
    [ "$n" -eq 1 ] \
        || { echo "  FAIL: the secret count appears on $n rows, want 1"; return 1; }
}

# Context alone keeps its own row — the merge must not make one fact depend on
# the other being present. No secret is seeded here, so the count is zero.
test_context_alone_still_gets_a_row() {
    _rot_session "rot-ctxonly"
    _stamp_context rot-ctxonly 64
    local output
    output=$("$CS_BIN" rot-ctxonly <<< "n" 2>&1) || true
    assert_output_contains "$output" "64% context used" "context still renders alone" || return 1
    grep -q "▌.*64% context used" <<< "$output" \
        || { echo "  FAIL: the lone context row must still carry the card's bar"; return 1; }
}

# Best-effort: the stamp only exists where cs-statusline is installed, so its
# absence must cost nothing rather than print a blank or a zero.
test_resume_prompt_omits_context_when_never_stamped() {
    _rot_session "rot-noctx"
    _stage_transcript rot-noctx
    rm -f "$CS_SESSIONS_ROOT/rot-noctx/.cs/local/context-pct"
    local output
    output=$("$CS_BIN" rot-noctx <<< "n" 2>&1) || true
    assert_output_not_contains "$output" "context used" "no readout without a stamp" || return 1
    assert_output_contains "$output" "Continue previous conversation?" "prompt still present" || return 1
}

test_resume_prompt_ignores_a_junk_context_stamp() {
    _rot_session "rot-junk"
    _stamp_context rot-junk not-a-number
    local output
    output=$("$CS_BIN" rot-junk <<< "n" 2>&1) || true
    assert_output_not_contains "$output" "context used" "a junk stamp reads as no stamp" || return 1
}

test_resume_prompt_ignores_an_out_of_range_context_stamp() {
    _rot_session "rot-over"
    _stamp_context rot-over 150
    local output
    output=$("$CS_BIN" rot-over <<< "n" 2>&1) || true
    assert_output_not_contains "$output" "context used" "a percentage over 100 is not a percentage" || return 1
}

# A zero-padded stamp must not be read as octal, and 08/09 would be a hard
# arithmetic error rather than a wrong number.
test_resume_prompt_reads_a_zero_padded_context_stamp() {
    _rot_session "rot-pad"
    _stamp_context rot-pad 08
    local output
    output=$("$CS_BIN" rot-pad <<< "n" 2>&1) || true
    assert_output_contains "$output" "8% context used" "08 is eight percent, not an octal error" || return 1
}

# ESC at the continue prompt cancels the launch: the stub must not run.
test_esc_at_continue_prompt_cancels_launch() {
    _rot_session "rot-esc"
    local output rc=0
    output=$("$CS_BIN" rot-esc <<< "$(printf '\033')" 2>&1) || rc=$?
    if grep -q 'STUB_ARGS:' <<< "$output"; then
        echo "  FAIL: ESC must cancel the launch — the stub must not run"; return 1
    fi
    [ "$rc" -ne 0 ] || { echo "  FAIL: ESC cancel should exit non-zero"; return 1; }
}

# A launch at the status line's default context thresholds, with the plain
# glyphs, whatever the shell running the suite exports.
_launch_at_default_thresholds() {  # session, answer
    CS_NERD_FONTS=0 CS_STATUSLINE_CTX_WARN='' CS_STATUSLINE_CTX_CRIT='' "$CS_BIN" "$1" <<< "$2" 2>&1
}

_crit_warning() {  # reading, [the conversation Enter starts]
    printf '◱ The last context reading in this session was %s%%, so %s is the default. Press y to resume.' \
        "$1" "${2:-a fresh conversation}"
}

_warn_warning() {  # reading
    printf '◱ The last context reading in this session was %s%%. Press n for a fresh conversation.' "$1"
}

_resume_with_marks() {  # verdict, tokens, percent, optional other id
    local name="rot-marks-$1" dir
    _rot_session "$name" || return 1
    dir="$CS_SESSIONS_ROOT/$name/.cs/local"
    _stamp_context "$name" "$3" || return 1
    bound=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/state") || return 1
    [ -n "$bound" ] || return 1
    printf '%s %s 168000 228000 328000 400000 %s\n' "$1" "$2" "${4:-$bound}" > "$dir/context-marks" || return 1
    output=$(_launch_at_default_thresholds "$name" "") || return 1
    assert_eq "◱ $3% context used" "$(grep -F 'context used' <<< "$output" | sed 's/.*▌ //')" "card keeps $3%" || return 1
}

test_resume_marks_rotate() {
    local output bound new
    _resume_with_marks rotate 240000 30 || return 1
    assert_eq "$(_crit_warning 30)
Continue previous conversation? [y/N] " "$(grep -A1 -F 'last context reading' <<< "$output")" "rotate defaults to fresh at 30%" || return 1
    new=$(awk '/^claude_session_id:/ { print $2; exit }' "$CS_SESSIONS_ROOT/rot-marks-rotate/.cs/local/state") || return 1
    [ -n "$new" ] && [ "$new" != "$bound" ] || return 1
    assert_output_contains "$output" "--session-id $new" "Enter starts the new conversation" || return 1
}

test_resume_marks_ok() {
    local output bound
    _resume_with_marks ok 100000 70 || return 1
    assert_eq "" "$(grep -F 'last context reading' <<< "$output")" "ok suppresses the 70% warning" || return 1
    assert_eq "Continue previous conversation? [Y/n] " "$(grep -F 'Continue previous conversation?' <<< "$output")" "ok defaults to resume" || return 1
    assert_output_contains "$output" "--resume $bound" "Enter resumes at 70%" || return 1
}

test_resume_marks_other_conversation() {
    local output bound
    _resume_with_marks rotate 240000 30 "$UUID_B" || return 1
    assert_eq "" "$(grep -F 'last context reading' <<< "$output")" "another conversation's rotate mark is ignored" || return 1
    assert_eq "Continue previous conversation? [Y/n] " "$(grep -F 'Continue previous conversation?' <<< "$output")" "30% defaults to resume" || return 1
    assert_output_contains "$output" "--resume $bound" "Enter resumes at 30%" || return 1
}

test_resume_marks_heads_up() {
    local output bound
    _resume_with_marks heads-up 180000 10 || return 1
    assert_eq "$(_warn_warning 10)
Continue previous conversation? [Y/n] " "$(grep -A1 -F 'last context reading' <<< "$output")" "heads-up warns at 10%" || return 1
    assert_output_contains "$output" "--resume $bound" "Enter resumes after the warning" || return 1
}

test_resume_marks_forced() {
    local output bound
    _resume_with_marks forced 340000 30 || return 1
    assert_eq "$(_crit_warning 30)
Continue previous conversation? [y/N] " "$(grep -A1 -F 'last context reading' <<< "$output")" "forced defaults to fresh at 30%" || return 1
}

test_resume_marks_off() {
    local output bound
    _resume_with_marks off 300000 70 || return 1
    assert_eq "" "$(grep -F 'last context reading' <<< "$output")" "off suppresses the 70% warning" || return 1
    assert_eq "Continue previous conversation? [Y/n] " "$(grep -F 'Continue previous conversation?' <<< "$output")" "off defaults to resume" || return 1
    assert_output_contains "$output" "--resume $bound" "Enter resumes at 70%" || return 1
}

# From the status line's warn threshold (CS_STATUSLINE_CTX_WARN, default 40)
# up to crit, one line directly above the ask gives the reading and points at
# n, and the ask keeps its resume default: [Y/n], with Enter, y, and every key
# the ask does not offer resuming, r and d included, and n starting fresh. The
# plain card reads the figure with no padding, as below warn. 39 is under warn
# and prints no line.
test_warn_context_keeps_resume_as_the_default() {
    _rot_session "rot-warn"
    local dir="$CS_SESSIONS_ROOT/rot-warn" id old new output answer reading
    for reading in 40 47 59; do
        for answer in "" x y r d; do
            _stamp_context rot-warn "$reading"
            id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
            output=$(_launch_at_default_thresholds rot-warn "$answer") || true
            assert_eq "◱ $reading% context used" "$(grep -F 'context used' <<< "$output" | sed 's/.*▌ //')" \
                "the plain card reads the warn figure unpadded ($reading, answer '$answer')" || return 1
            assert_eq "$(_warn_warning "$reading")
Continue previous conversation? [Y/n] " "$(grep -A1 -F 'last context reading' <<< "$output")" \
                "the warning sits directly above the [Y/n] ask ($reading, answer '$answer')" || return 1
            assert_output_contains "$output" "--resume $id" "answer '$answer' at $reading% resumes" || return 1
        done
    done
    _stamp_context rot-warn 47
    old=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    output=$(_launch_at_default_thresholds rot-warn n) || true
    assert_eq "$(_warn_warning 47)" "$(grep -F 'last context reading' <<< "$output")" "n is asked under the warning" || return 1
    new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    [ "$new" != "$old" ] || { echo "  FAIL: n at 47% must rebind to a fresh conversation"; return 1; }
    assert_output_contains "$output" "--session-id $new" "n at 47% starts a fresh conversation" || return 1
    assert_output_not_contains "$output" "--resume" "n at 47% must not resume" || return 1
    _stamp_context rot-warn 39
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    output=$(_launch_at_default_thresholds rot-warn "") || true
    assert_output_not_contains "$output" "last context reading" "39 is under warn and prints no line" || return 1
    assert_eq "1" "$(grep -cxF 'Continue previous conversation? [Y/n] ' <<< "$output")" "39 asks [Y/n]" || return 1
    assert_output_contains "$output" "--resume $id" "Enter at 39% resumes" || return 1
}

# At warn the handoff menu is the one below warn, resume still the default,
# with the warning above it. Enter resumes: the marker stays unarmed and the
# handoff the bound conversation wrote waits for later.
test_handoff_menu_at_warn_context_keeps_resume_as_the_default() {
    _rot_session "rot-warn-menu"
    local dir="$CS_SESSIONS_ROOT/rot-warn-menu" id output rows warn_at menu_at
    _stamp_context rot-warn-menu 47
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed" "$id"
    output=$(_launch_at_default_thresholds rot-warn-menu "") || true
    assert_eq "$(_warn_warning 47)" "$(grep -F 'last context reading' <<< "$output")" "the menu carries the warning" || return 1
    warn_at=$(grep -nF 'last context reading' <<< "$output" | cut -d: -f1)
    menu_at=$(grep -nF 'Rotation handoff pending:' <<< "$output" | cut -d: -f1)
    [ -n "$warn_at" ] && [ -n "$menu_at" ] && [ "$warn_at" -lt "$menu_at" ] \
        || { echo "  FAIL: the warning must sit above the menu (warning row $warn_at, menu row $menu_at)"; return 1; }
    rows=$(printf '%s\n' "$output" | grep -E '^    [yrnd]  ')
    assert_eq "    y  resume          continue the previous conversation · default
    r  from handoff    fresh conversation that picks up the handoff
    n  fresh           fresh conversation; the handoff waits for later
    d  discard         retire the handoff, then resume" "$rows" "the default stays on the y row" || return 1
    assert_output_contains "$output" "--resume $id" "Enter at 47% resumes" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "Enter at 47% arms no marker" || return 1
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "^status: unconsumed$" "Enter at 47% leaves the handoff pending" || return 1
}

# From the status line's crit threshold (CS_STATUSLINE_CTX_CRIT, default 60)
# the ask's default is a fresh conversation: one line directly above the ask
# says so, the suffix reads [y/N], and Enter, like a key the ask does not
# offer, starts fresh; r and d are not offered without a handoff. The figure is
# the last reading in this session, and the line claims no more than that. A
# card with no colour reads the figure as it reads any other, one space each
# side, since the capsule's spaces belong to its fill.
test_enter_at_crit_context_starts_a_fresh_conversation() {
    _rot_session "rot-crit"
    local dir="$CS_SESSIONS_ROOT/rot-crit" old new output answer
    for answer in "" "x" "r" "d"; do
        _stamp_context rot-crit 70
        old=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
        output=$(_launch_at_default_thresholds rot-crit "$answer") || true
        assert_eq "◱ 70% context used" "$(grep -F 'context used' <<< "$output" | sed 's/.*▌ //')" \
            "the plain card reads the crit figure with single spaces (answer '$answer')" || return 1
        assert_eq "$(_crit_warning 70)
Continue previous conversation? [y/N] " "$(grep -A1 -F 'last context reading' <<< "$output")" \
            "the warning sits directly above the [y/N] ask (answer '$answer')" || return 1
        new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
        [ "$new" != "$old" ] || { echo "  FAIL: answer '$answer' at 70% must rebind to a fresh conversation"; return 1; }
        assert_output_contains "$output" "--session-id $new" "answer '$answer' at 70% starts a fresh conversation" || return 1
        assert_output_not_contains "$output" "--resume" "answer '$answer' at 70% must not resume" || return 1
    done
}

test_y_at_crit_context_resumes() {
    _rot_session "rot-crit-y"
    local dir="$CS_SESSIONS_ROOT/rot-crit-y" id output
    _stamp_context rot-crit-y 70
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    output=$(_launch_at_default_thresholds rot-crit-y y) || true
    assert_output_contains "$output" "--resume $id" "y at 70% resumes the recorded conversation" || return 1
}

# A marker naming a handoff consumed elsewhere is an orphan: no handoff is
# offered, so the ask is the plain one, and Enter at crit takes the n arm,
# which disarms the marker and says so.
test_enter_at_crit_context_disarms_an_orphaned_marker() {
    _rot_session "rot-crit-orphan"
    local dir="$CS_SESSIONS_ROOT/rot-crit-orphan" output
    _seed_handoff "$dir" "2026-07-16-test.md" "consumed"
    printf '%s\n' "2026-07-16-test.md" > "$dir/.cs/local/pending-handoff"
    _stamp_context rot-crit-orphan 70
    output=$(_launch_at_default_thresholds rot-crit-orphan "") || true
    assert_eq "$(_crit_warning 70)" "$(grep -F 'last context reading' <<< "$output")" "the ask is at crit" || return 1
    assert_eq "1" "$(grep -cxF 'Rotation marker disarmed.' <<< "$output")" "Enter at 70% announces the disarm" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "Enter at 70% drops the orphaned marker" || return 1
    assert_output_contains "$output" "--session-id " "Enter at 70% starts a fresh conversation" || return 1
}

# The default moved from 65 to 60, so the boundary is the property: 60 asks
# [y/N] and starts fresh on Enter, 59 keeps [Y/n] under the warn line and
# resumes.
test_crit_context_starts_at_the_status_lines_default_threshold() {
    _rot_session "rot-crit-edge"
    local dir="$CS_SESSIONS_ROOT/rot-crit-edge" output
    _stamp_context rot-crit-edge 60
    output=$(_launch_at_default_thresholds rot-crit-edge "") || true
    assert_eq "1" "$(grep -cxF 'Continue previous conversation? [y/N] ' <<< "$output")" "60 asks [y/N]" || return 1
    assert_eq "$(_crit_warning 60)" "$(grep -F 'last context reading' <<< "$output")" "60 warns" || return 1
    assert_output_not_contains "$output" "--resume" "Enter at 60 starts fresh" || return 1
    _stamp_context rot-crit-edge 59
    output=$(_launch_at_default_thresholds rot-crit-edge "") || true
    assert_eq "1" "$(grep -cxF 'Continue previous conversation? [Y/n] ' <<< "$output")" "59 keeps [Y/n]" || return 1
    assert_eq "$(_warn_warning 59)" "$(grep -F 'last context reading' <<< "$output")" "59 prints the warn line" || return 1
    assert_output_contains "$output" "--resume " "Enter at 59 resumes" || return 1
}

# The threshold is the status line's knob, parsed as the bar parses it: moved
# to 80, a 70% reading is a warn reading and keeps the resume default; 101 is
# out of reach of any reading; a word falls back to the default 60.
test_crit_context_follows_the_status_line_knob() {
    _rot_session "rot-crit-knob"
    local output
    _stamp_context rot-crit-knob 70
    output=$(CS_NERD_FONTS=0 CS_STATUSLINE_CTX_WARN='' CS_STATUSLINE_CTX_CRIT=80 "$CS_BIN" rot-crit-knob <<< "" 2>&1) || true
    assert_eq "1" "$(grep -cxF 'Continue previous conversation? [Y/n] ' <<< "$output")" "a crit of 80 keeps [Y/n] at 70" || return 1
    assert_eq "$(_warn_warning 70)" "$(grep -F 'last context reading' <<< "$output")" "a crit of 80 prints the warn line at 70" || return 1
    assert_output_contains "$output" "--resume " "Enter under a crit of 80 resumes at 70" || return 1
    _stamp_context rot-crit-knob 100
    output=$(CS_NERD_FONTS=0 CS_STATUSLINE_CTX_WARN='' CS_STATUSLINE_CTX_CRIT=101 "$CS_BIN" rot-crit-knob <<< "" 2>&1) || true
    assert_eq "1" "$(grep -cxF 'Continue previous conversation? [Y/n] ' <<< "$output")" "a crit of 101 never fires, even at 100" || return 1
    assert_eq "$(_warn_warning 100)" "$(grep -F 'last context reading' <<< "$output")" "a crit of 101 leaves 100 a warn reading" || return 1
    _stamp_context rot-crit-knob 70
    output=$(CS_NERD_FONTS=0 CS_STATUSLINE_CTX_CRIT=hot "$CS_BIN" rot-crit-knob <<< "" 2>&1) || true
    assert_eq "1" "$(grep -cxF 'Continue previous conversation? [y/N] ' <<< "$output")" "a word falls back to the default 60" || return 1
}

# With a handoff pending at crit, the fresh conversation the default starts is
# the one that picks up the handoff when the bound conversation wrote it, its
# parent: the line above the menu says so, and the default moves from the
# resume row to the r row. Enter, like a key the menu does not offer, takes
# the r arm: it arms the marker with that handoff and starts fresh. n still
# starts fresh with the handoff waiting for later.
test_handoff_menu_at_crit_context_defaults_to_the_bound_conversations_handoff() {
    _rot_session "rot-crit-menu"
    local dir="$CS_SESSIONS_ROOT/rot-crit-menu" output rows warn_at menu_at answer old new
    for answer in "" x; do
        _stamp_context rot-crit-menu 70
        rm -f "$dir/.cs/local/pending-handoff"
        old=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
        _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed" "$old"
        output=$(_launch_at_default_thresholds rot-crit-menu "$answer") || true
        assert_eq "$(_crit_warning 70 'a fresh conversation from the handoff')" "$(grep -F 'last context reading' <<< "$output")" \
            "the menu carries the warning (answer '$answer')" || return 1
        warn_at=$(grep -nF 'last context reading' <<< "$output" | cut -d: -f1)
        menu_at=$(grep -nF 'Rotation handoff pending:' <<< "$output" | cut -d: -f1)
        [ "$warn_at" -lt "$menu_at" ] \
            || { echo "  FAIL: the warning must sit above the menu (warning row $warn_at, menu row $menu_at)"; return 1; }
        rows=$(printf '%s\n' "$output" | grep -E '^    [yrnd]  ')
        assert_eq "    y  resume          continue the previous conversation
    r  from handoff    fresh conversation that picks up the handoff · default
    n  fresh           fresh conversation; the handoff waits for later
    d  discard         retire the handoff, then resume" "$rows" "the default sits on the r row (answer '$answer')" || return 1
        assert_eq "2026-07-16-test.md" "$(tr -d '[:space:]' < "$dir/.cs/local/pending-handoff" 2>/dev/null)" \
            "answer '$answer' at 70% arms the pending handoff" || return 1
        new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
        [ "$new" != "$old" ] || { echo "  FAIL: answer '$answer' at 70% must rebind to a fresh conversation"; return 1; }
        assert_output_contains "$output" "--session-id $new" "answer '$answer' at 70% starts a fresh conversation" || return 1
        assert_output_not_contains "$output" "--resume" "answer '$answer' at 70% must not resume" || return 1
        assert_eq "handoff 2026-07-16-test.md" \
            "$(jq -r 'select(.event == "rotated") | "\(.reason) \(.handoff)"' "$dir/.cs/timeline.jsonl" | tail -1)" \
            "answer '$answer' rotates from the handoff" || return 1
    done
    _stamp_context rot-crit-menu 70
    rm -f "$dir/.cs/local/pending-handoff"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed" "$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")"
    output=$(_launch_at_default_thresholds rot-crit-menu n) || true
    new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    assert_output_contains "$output" "--session-id $new" "n at 70% starts a fresh conversation" || return 1
    assert_eq "declined-resume" "$(jq -r 'select(.event == "rotated") | .reason' "$dir/.cs/timeline.jsonl" | tail -1)" \
        "n at 70% declines the resume rather than rotating from the handoff" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "n at 70% arms no marker" || return 1
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "^status: unconsumed$" "n at 70% leaves the handoff pending" || return 1
}

# A handoff whose parent is not the bound conversation waits at crit: one
# from another checkout, or an older one an earlier conversation here wrote.
# Enter, or any key the menu does not offer, starts fresh and leaves it
# pending, since SessionStart marks an armed handoff consumed and a stray key
# must not take one the user never chose. The line above the menu gives the
# plain default and the default mark sits on the n row. A typed r still takes
# the handoff.
test_handoff_menu_at_crit_context_leaves_another_conversations_handoff_waiting() {
    _rot_session "rot-crit-other"
    local dir="$CS_SESSIONS_ROOT/rot-crit-other" output rows origin answer old new
    for origin in foreign local; do
        if [ "$origin" = local ]; then
            # An earlier conversation in this checkout wrote it: its start is
            # in session.log, but the session has moved on to another one.
            printf '2026-07-16 10:00:00 - Session started (source: startup, ID: %s)\n' "$UUID_A" >> "$dir/.cs/local/session.log"
        fi
        for answer in "" x " " q 1; do
            _stamp_context rot-crit-other 70
            rm -f "$dir/.cs/local/pending-handoff"
            _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
            old=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
            output=$(_launch_at_default_thresholds rot-crit-other "$answer") || true
            if [ "$origin" = foreign ]; then
                assert_output_contains "$output" "(from another checkout)" "the $origin handoff is labelled (answer '$answer')" || return 1
            else
                assert_output_not_contains "$output" "(from another checkout)" "the $origin handoff carries no label (answer '$answer')" || return 1
            fi
            assert_eq "$(_crit_warning 70)" "$(grep -F 'last context reading' <<< "$output")" \
                "the $origin handoff leaves the plain default (answer '$answer')" || return 1
            rows=$(printf '%s\n' "$output" | grep -E '^    [yrnd]  ')
            assert_eq "    y  resume          continue the previous conversation
    r  from handoff    fresh conversation that picks up the handoff
    n  fresh           fresh conversation; the handoff waits for later · default
    d  discard         retire the handoff, then resume" "$rows" "the default sits on the n row ($origin, answer '$answer')" || return 1
            assert_not_exists "$dir/.cs/local/pending-handoff" "answer '$answer' arms no marker for the $origin handoff" || return 1
            assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "^status: unconsumed$" \
                "answer '$answer' leaves the $origin handoff pending" || return 1
            assert_eq "declined-resume" "$(jq -r 'select(.event == "rotated") | .reason' "$dir/.cs/timeline.jsonl" | tail -1)" \
                "answer '$answer' declines the resume rather than rotating from the $origin handoff" || return 1
            new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
            [ "$new" != "$old" ] || { echo "  FAIL: answer '$answer' at 70% must rebind to a fresh conversation ($origin)"; return 1; }
            assert_output_contains "$output" "--session-id $new" "answer '$answer' at 70% starts a fresh conversation ($origin)" || return 1
            assert_output_not_contains "$output" "--resume" "answer '$answer' at 70% must not resume ($origin)" || return 1
        done
    done
    _stamp_context rot-crit-other 70
    output=$(_launch_at_default_thresholds rot-crit-other r) || true
    assert_eq "2026-07-16-test.md" "$(tr -d '[:space:]' < "$dir/.cs/local/pending-handoff" 2>/dev/null)" \
        "a typed r arms the handoff another conversation wrote" || return 1
    assert_eq "handoff 2026-07-16-test.md" \
        "$(jq -r 'select(.event == "rotated") | "\(.reason) \(.handoff)"' "$dir/.cs/timeline.jsonl" | tail -1)" \
        "a typed r rotates from it" || return 1
}

# A spawned launch is unattended and resumes at any reading: the fresh default
# belongs to an ask, and a spawn asks nothing.
test_spawned_launch_at_crit_context_still_resumes() {
    _rot_session "rot-crit-spawn"
    local dir="$CS_SESSIONS_ROOT/rot-crit-spawn" id output
    _stamp_context rot-crit-spawn 70
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    mkdir -p "$CS_SESSIONS_ROOT/.spawn"
    printf 'feedfacefeedfacefeedfacefeedface\nspawner\ndo the thing\n' > "$CS_SESSIONS_ROOT/.spawn/rot-crit-spawn.seed"
    output=$(CS_SPAWN_TOKEN=feedfacefeedfacefeedfacefeedface CS_STATUSLINE_CTX_CRIT='' \
        "$CS_BIN" rot-crit-spawn </dev/null 2>&1) || true
    assert_output_not_contains "$output" "last context reading" "an unattended launch warns nothing" || return 1
    assert_output_contains "$output" "--resume $id" "a spawned launch at 70% resumes" || return 1
}

_pin_session_color() {  # session_dir, color
    local state="$1/.cs/local/state"
    awk 'index($0, "claude_session_color:") != 1' "$state" > "$state.tmp" && mv "$state.tmp" "$state"
    printf 'claude_session_color: %s\n' "$2" >> "$state"
}

_assert_unattended_resume_launch() {  # output, exact claude args
    assert_eq "STUB_ARGS: $2" "$(grep '^STUB_ARGS:' <<< "$1")" \
        "--resume launches the requested conversation without an extra prompt" || return 1
    assert_output_not_contains "$1" "last context reading" "--resume prints no context warning" || return 1
    assert_output_not_contains "$1" "Continue previous conversation?" "--resume asks no resume question" || return 1
    assert_output_not_contains "$1" '\[y/N\]\|\[Y/n\]' "--resume prints no answer keys" || return 1
    assert_output_not_contains "$1" "Rotation handoff pending:" "--resume offers no handoff menu" || return 1
}

test_resume_flag_at_crit_context_resumes_without_asking() {
    _rot_session "rot-resume-crit"
    local dir="$CS_SESSIONS_ROOT/rot-resume-crit" id output
    _pin_session_color "$dir" blue
    _stamp_context rot-resume-crit 70
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    output=$(CS_STATUSLINE_CTX_CRIT='' "$CS_BIN" rot-resume-crit --resume </dev/null 2>&1) || true
    _assert_unattended_resume_launch "$output" "--name rot-resume-crit --resume $id /color blue"
}

test_resume_flag_below_warn_keeps_color_and_finish() {
    _rot_session "rot-resume-low"
    local dir="$CS_SESSIONS_ROOT/rot-resume-low" id output
    _pin_session_color "$dir" blue
    _stamp_context rot-resume-low 20
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    output=$(CS_STATUSLINE_CTX_WARN='' "$CS_BIN" rot-resume-low --resume </dev/null 2>&1) || true
    _assert_unattended_resume_launch "$output" "--name rot-resume-low --resume $id /color blue" || return 1
    "$CS_BIN" rot-resume-low@fix-auth </dev/null >/dev/null 2>&1 \
        || { echo "  FAIL: could not create the feature for -finish"; return 1; }
    _stamp_context rot-resume-low 70
    output=$(CS_STATUSLINE_CTX_CRIT='' "$CS_BIN" rot-resume-low -finish fix-auth --resume </dev/null 2>&1) || true
    _assert_unattended_resume_launch "$output" "--name rot-resume-low --resume $id /finish fix-auth"
}

test_resume_flag_unbound_starts_fresh_without_asking() {
    _rot_unbound_session "rot-resume-unbound"
    local dir="$CS_SESSIONS_ROOT/rot-resume-unbound" id output
    _pin_session_color "$dir" blue
    output=$("$CS_BIN" rot-resume-unbound --resume </dev/null 2>&1) || true
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    [ -n "$id" ] || { echo "  FAIL: --resume must record the unbound session's first conversation"; return 1; }
    _assert_unattended_resume_launch "$output" "--name rot-resume-unbound --session-id $id /color blue"
}

test_resume_flag_leaves_own_handoff_pending_and_disarms_marker() {
    _rot_session "rot-resume-handoff"
    local dir="$CS_SESSIONS_ROOT/rot-resume-handoff" id output
    _pin_session_color "$dir" blue
    _stamp_context rot-resume-handoff 70
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed" "$id"
    printf '2026-07-16-test.md\n' > "$dir/.cs/local/pending-handoff"
    output=$(CS_STATUSLINE_CTX_CRIT='' "$CS_BIN" rot-resume-handoff --resume </dev/null 2>&1) || true
    _assert_unattended_resume_launch "$output" "--name rot-resume-handoff --resume $id /color blue" || return 1
    assert_eq "status: unconsumed" "$(grep '^status:' "$dir/.cs/handoffs/2026-07-16-test.md")" \
        "--resume leaves the handoff unconsumed" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "--resume disarms the rotation marker" || return 1
    assert_eq "Rotation marker disarmed; the handoff stays pending — answer r, or re-run the rotate skill." \
        "$(grep '^Rotation marker disarmed' <<< "$output")" "--resume prints the y answer's disarm notice"
}

test_resume_flag_rejects_remote() {
    local output rc=0
    output=$("$CS_BIN" rot-resume-remote --resume --remote </dev/null 2>&1) || rc=$?
    assert_eq "1" "$rc" "--resume --remote is refused" || return 1
    assert_eq "Error: --resume cannot be used with --remote: a served session never asks whether to resume." \
        "$output" "--resume --remote explains why it is refused" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/rot-resume-remote" "the refused launch creates no session"
}

test_resume_flag_from_session_directory_resumes() {
    _rot_session "rot-resume-dot"
    local dir="$CS_SESSIONS_ROOT/rot-resume-dot" id output
    _pin_session_color "$dir" blue
    _stamp_context rot-resume-dot 70
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    output=$(cd "$dir" && CS_STATUSLINE_CTX_CRIT='' "$CS_BIN" . --resume </dev/null 2>&1) || true
    _assert_unattended_resume_launch "$output" "--name rot-resume-dot --resume $id /color blue"
}

# The status line stamps context-pct per session, not per conversation, and
# only once a conversation replies, so a fresh conversation left before its
# first reply inherits the reading of the one before it. Only a conversation
# that has replied has said anything for a reading to describe: until then
# the card shows no figure and the ask keeps its resume default, whatever the
# stamp says. First a conversation with no transcript: none exists anywhere in
# the project dir, so the open has none to rebind the session to and the bound
# conversation stays the one without a transcript. Then one quit before its
# first reply: Claude Code writes the transcript with the prompt, before any
# reply, so it has a transcript that holds a user record and no assistant one.
test_reading_is_not_shown_for_a_conversation_that_has_not_replied() {
    _rot_session "rot-stale"
    local dir="$CS_SESSIONS_ROOT/rot-stale" output id answer proj
    printf '72\n' > "$dir/.cs/local/context-pct"
    for answer in n ""; do
        id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
        output=$(_launch_at_default_thresholds rot-stale "$answer") || true
        assert_output_not_contains "$output" "context used" "no figure for a conversation without a transcript (answer '$answer')" || return 1
        assert_output_not_contains "$output" "last context reading" "no warning for a conversation without a transcript (answer '$answer')" || return 1
        assert_eq "1" "$(grep -cxF 'Continue previous conversation? [Y/n] ' <<< "$output")" \
            "the ask keeps [Y/n] (answer '$answer')" || return 1
    done
    assert_output_contains "$output" "--resume $id" "Enter resumes the fresh conversation the n before it started" || return 1
    _rot_session "rot-unreplied"
    dir="$CS_SESSIONS_ROOT/rot-unreplied"
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    proj="$CS_TRANSCRIPTS_DIR/$(_encode_cwd_for_claude_test "$dir")"
    mkdir -p "$proj"
    printf '{"type":"user","message":{"role":"user","content":"hi"}}\n' > "$proj/$id.jsonl"
    printf '72\n' > "$dir/.cs/local/context-pct"
    output=$(_launch_at_default_thresholds rot-unreplied "") || true
    assert_output_not_contains "$output" "context used" "no figure for a conversation whose transcript holds no reply" || return 1
    assert_output_not_contains "$output" "last context reading" "no warning for a conversation whose transcript holds no reply" || return 1
    assert_eq "1" "$(grep -cxF 'Continue previous conversation? [Y/n] ' <<< "$output")" \
        "the ask keeps [Y/n] for a conversation whose transcript holds no reply" || return 1
    assert_output_contains "$output" "--resume $id" "Enter resumes the conversation whose transcript holds no reply" || return 1
}

# Claude Code keeps its transcripts under a CLAUDE_CONFIG_DIR the user exports,
# and cs reads them there: the card shows the bound conversation's reading, and
# an open whose recorded conversation has no transcript finds the one Claude
# Code keeps there, binds it and resumes it. The test override that outranks
# the user's dir is cleared, and HOME's ~/.claude holds nothing.
test_reading_follows_a_user_claude_config_dir() {
    _rot_session "rot-cfgdir"
    local dir="$CS_SESSIONS_ROOT/rot-cfgdir" cfg="$TEST_TMPDIR/user-config" id proj output state
    local orphan="44444444-4444-4444-8444-444444444444"
    state="$dir/.cs/local/state"
    id=$(awk '/^claude_session_id:/ { print $2; exit }' "$state")
    proj="$cfg/projects/$(_encode_cwd_for_claude_test "$dir")"
    mkdir -p "$proj"
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"hi"}}' \
        '{"type":"assistant","message":{"role":"assistant","content":"hello"}}' > "$proj/$id.jsonl"
    printf '70\n' > "$dir/.cs/local/context-pct"
    output=$( (unset CS_TRANSCRIPTS_DIR; export CLAUDE_CONFIG_DIR="$cfg"; _launch_at_default_thresholds rot-cfgdir y) ) || true
    assert_eq "◱ 70% context used" "$(grep -F 'context used' <<< "$output" | sed 's/.*▌ //')" \
        "the card shows the reading of the conversation under CLAUDE_CONFIG_DIR" || return 1
    assert_eq "$(_crit_warning 70)" "$(grep -F 'last context reading' <<< "$output")" "the ask is at crit" || return 1
    assert_output_contains "$output" "--resume $id" "y resumes it" || return 1
    awk 'index($0, "claude_session_id:") != 1' "$state" > "$state.tmp" && mv "$state.tmp" "$state"
    printf 'claude_session_id: %s\n' "$orphan" >> "$state"
    output=$( (unset CS_TRANSCRIPTS_DIR; export CLAUDE_CONFIG_DIR="$cfg"; _launch_at_default_thresholds rot-cfgdir y) ) || true
    assert_output_contains "$output" "repaired orphan claude_session_id (was $orphan)" \
        "the open finds the conversation under CLAUDE_CONFIG_DIR for a recorded one with no transcript" || return 1
    assert_eq "$id" "$(awk '/^claude_session_id:/ { print $2; exit }' "$state")" "the session is bound to it" || return 1
    assert_output_contains "$output" "--resume $id" "y resumes it" || return 1
}

# A cs run inside an encrypted session's claude inherits that session's
# .cs/claude-config as CLAUDE_CONFIG_DIR, and the shell's own config dir in
# CLAUDE_SECURESTORAGE_CONFIG_DIR, where that launch kept it. A session with no
# config dir of its own opens on the shell's: the claude it starts writes its
# conversation there, and the next open finds it there, binds nothing else and
# shows its reading. The stub, like Claude Code, writes the conversation it is
# given into the projects/ of the config dir it runs on.
test_a_launch_inside_an_encrypted_session_opens_on_the_shells_config_dir() {
    local dir="$CS_SESSIONS_ROOT/rot-nested" cfg="$TEST_TMPDIR/user-config" state first fresh output
    local inherited="$TEST_TMPDIR/vaulted/.cs/claude-config"
    cat > "$TEST_TMPDIR/claude-stub" << 'SCRIPT'
#!/bin/bash
echo "STUB_ARGS: $*"
echo "STUB_CFG: ${CLAUDE_CONFIG_DIR-unset}"
id=""
while [ $# -gt 0 ]; do
    case "$1" in --session-id|--resume) id="$2"; shift ;; esac
    shift
done
proj="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(pwd -P | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$proj"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"hi"}}' \
    '{"type":"assistant","message":{"role":"assistant","content":"hello"}}' >> "$proj/$id.jsonl"
SCRIPT
    chmod +x "$TEST_TMPDIR/claude-stub"
    export CLAUDE_CODE_BIN="$TEST_TMPDIR/claude-stub"
    state="$dir/.cs/local/state"
    ( unset CS_TRANSCRIPTS_DIR CLAUDE_SECURESTORAGE_CONFIG_DIR; export CLAUDE_CONFIG_DIR="$cfg"; "$CS_BIN" rot-nested </dev/null >/dev/null 2>&1 ) || true
    first=$(awk '/^claude_session_id:/ { print $2; exit }' "$state")
    output=$( (unset CS_TRANSCRIPTS_DIR; export CLAUDE_CONFIG_DIR="$inherited" CLAUDE_SECURESTORAGE_CONFIG_DIR="$cfg"; _launch_at_default_thresholds rot-nested n) ) || true
    fresh=$(awk '/^claude_session_id:/ { print $2; exit }' "$state")
    [ -n "$first" ] && [ "$fresh" != "$first" ] \
        || { echo "  FAIL: n inside the encrypted session should start a fresh conversation (first '$first', now '$fresh')"; return 1; }
    assert_eq "STUB_CFG: $cfg" "$(grep '^STUB_CFG:' <<< "$output")" \
        "the fresh conversation runs on the shell's config dir" || return 1
    printf '70\n' > "$dir/.cs/local/context-pct"
    output=$( (unset CS_TRANSCRIPTS_DIR; export CLAUDE_CONFIG_DIR="$inherited" CLAUDE_SECURESTORAGE_CONFIG_DIR="$cfg"; _launch_at_default_thresholds rot-nested y) ) || true
    assert_output_not_contains "$output" "repaired orphan" "the conversation the last open started is where this open looks" || return 1
    assert_eq "$fresh" "$(awk '/^claude_session_id:/ { print $2; exit }' "$state")" \
        "the session stays bound to the conversation the last open started" || return 1
    assert_eq "◱ 70% context used" "$(grep -F 'context used' <<< "$output" | sed 's/.*▌ //')" \
        "the card shows that conversation's reading" || return 1
    assert_output_contains "$output" "--resume $fresh" "y resumes it" || return 1
    assert_eq "STUB_CFG: $cfg" "$(grep '^STUB_CFG:' <<< "$output")" \
        "the resumed conversation runs on the shell's config dir" || return 1
}

# The card's figure wears the status line's crit red: bold in the crit ink
# from warn, and from crit the bar's inverted capsule, bold white on the crit
# red with a space each side. Above the ask the warning is bold in the crit
# ink at both levels: over a plain [Y/n] at warn, and at crit over a [y/N]
# whose N is bold. Only a pty gets colour, and the theme is pinned because the
# inks differ by theme. The pty answers the ask by itself, with the Enter _pty_run
# types on Linux or the ^D script(1) sends at the end of a null stdin on macOS,
# and either takes the default, so each launch runs on past the card.
_pty_launch() {  # theme, session
    ( export CS_TERM_THEME="$1" CS_NERD_FONTS=0
      unset NO_COLOR CS_STATUSLINE_CTX_WARN CS_STATUSLINE_CTX_CRIT
      _pty_run "$CS_BIN" "$2" 2>&1 ) | tr -d '\r'
}

test_card_paints_the_context_figure_in_the_status_lines_inks() {
    _rot_session "rot-ink"
    local out
    # The warn edge is inclusive, as on the bar: 40 is already red.
    _stamp_context rot-ink 40
    out=$(_pty_launch light rot-ink) || true
    grep -qF "$(printf '\033[1m\033[38;2;215;0;21m40%%\033[0m')" <<< "$out" \
        || { echo "  FAIL: at the warn edge, 40, on light the figure is bold in the crit ink 215;0;21"; return 1; }
    grep -qF "$(printf '\033[1m\033[38;2;215;0;21m%s\033[0m' "$(_warn_warning 40)")" <<< "$out" \
        || { echo "  FAIL: at the warn edge, 40, on light the warning is bold in the crit ink 215;0;21"; return 1; }
    _stamp_context rot-ink 50
    out=$(_pty_launch light rot-ink) || true
    grep -qF "$(printf '\033[1m\033[38;2;215;0;21m50%%\033[0m')" <<< "$out" \
        || { echo "  FAIL: at warn on light the figure is bold in the crit ink 215;0;21"; return 1; }
    grep -qF "$(printf '\033[1m\033[38;2;215;0;21m%s\033[0m' "$(_warn_warning 50)")" <<< "$out" \
        || { echo "  FAIL: at warn on light the warning is bold in the crit ink 215;0;21"; return 1; }
    grep -qF "$(printf 'Continue previous conversation?\033[0m [Y/n] ')" <<< "$out" \
        || { echo "  FAIL: at warn the ask keeps a plain [Y/n]"; return 1; }
    _stamp_context rot-ink 50
    out=$(_pty_launch dark rot-ink) || true
    grep -qF "$(printf '\033[1m\033[38;2;255;69;58m50%%\033[0m')" <<< "$out" \
        || { echo "  FAIL: at warn on dark the figure is bold in the crit ink 255;69;58"; return 1; }
    grep -qF "$(printf '\033[1m\033[38;2;255;69;58m%s\033[0m' "$(_warn_warning 50)")" <<< "$out" \
        || { echo "  FAIL: at warn on dark the warning is bold in the crit ink 255;69;58"; return 1; }
    _stamp_context rot-ink 70
    out=$(_pty_launch light rot-ink) || true
    grep -qF "$(printf '\033[1m\033[48;2;215;0;21;38;2;255;255;255m 70%% \033[0m')" <<< "$out" \
        || { echo "  FAIL: at crit on light the figure is bold white on 215;0;21 with a space each side"; return 1; }
    grep -qF "$(printf '\033[1m\033[38;2;215;0;21m%s\033[0m' "$(_crit_warning 70)")" <<< "$out" \
        || { echo "  FAIL: at crit on light the warning is bold in the crit ink 215;0;21"; return 1; }
    grep -qF "$(printf '[y/\033[1mN\033[0m] ')" <<< "$out" \
        || { echo "  FAIL: at crit the N of [y/N] is bold"; return 1; }
    _stamp_context rot-ink 70
    out=$(_pty_launch dark rot-ink) || true
    grep -qF "$(printf '\033[1m\033[48;2;255;69;58;38;2;255;255;255m 70%% \033[0m')" <<< "$out" \
        || { echo "  FAIL: at crit on dark the figure is bold white on 255;69;58 with a space each side"; return 1; }
    grep -qF "$(printf '\033[1m\033[38;2;255;69;58m%s\033[0m' "$(_crit_warning 70)")" <<< "$out" \
        || { echo "  FAIL: at crit on dark the warning is bold in the crit ink 255;69;58"; return 1; }
}

test_rotate_answer_consumes_pending_handoff() {
    _rot_session "rot-r"
    local dir="$CS_SESSIONS_ROOT/rot-r"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    local old
    old=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    local output
    output=$("$CS_BIN" rot-r <<< "r" 2>&1) || true
    assert_output_contains "$output" "Rotation handoff pending" "notice names the pending handoff" || return 1
    assert_output_contains "$output" "2026-07-16-test.md" "notice carries the basename" || return 1
    local new
    new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    [ "$new" != "$old" ] || { echo "  FAIL: r must rebind to a fresh UUID"; return 1; }
    assert_eq "2026-07-16-test.md" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "marker names the handoff for the SessionStart hook" || return 1
    assert_output_contains "$output" "STUB_ARGS: " "stub launched" || return 1
    assert_output_contains "$output" "--session-id $new" "fresh conversation via --session-id" || return 1
    local ev
    ev=$(jq -c 'select(.event == "rotated")' "$dir/.cs/timeline.jsonl" 2>/dev/null | tail -1)
    assert_output_contains "$ev" '"reason":"handoff"' "deliberate rotation reason" || return 1
    assert_output_contains "$ev" '"handoff":"2026-07-16-test.md"' "event names the handoff" || return 1
}

# Four answers crammed into one line with a parenthetical gloss for two of them
# hid the choice that matters (fresh conversation from the handoff) at the end
# of the line. Each answer gets its own row, key first, like the already-open
# menu, and the keys stay the letters people have been typing.
test_handoff_prompt_lists_one_answer_per_row() {
    _rot_session "rot-rows"
    local dir="$CS_SESSIONS_ROOT/rot-rows"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-rows <<< "n" 2>&1) || true
    assert_output_contains "$output" "Rotation handoff pending: 2026-07-16-test.md" "notice names the handoff" || return 1
    local rows
    rows=$(printf '%s\n' "$output" | grep -E '^    [yrnd]  ')
    assert_eq "    y  resume          continue the previous conversation · default
    r  from handoff    fresh conversation that picks up the handoff
    n  fresh           fresh conversation; the handoff waits for later
    d  discard         retire the handoff, then resume" "$rows" "one row per answer, in this order" || return 1
    if grep -q 'Y/n/r/d' <<< "$output"; then
        echo "  FAIL: the one-line answer list must be gone"; return 1
    fi
}

# .cs/handoffs/ is tracked, so a clone chooses a handoff's file name, and the
# name can carry a terminal escape: a raw ESC or BEL byte, or backslash text
# echo -e would turn into one. cs offers only a handoff whose name is plain
# (_cs_plain_name leaves it as it is), so the name it prints, and the one r
# hands Claude, is the file itself. The scan passes over the others, an armed
# marker naming one is dropped, and one line says a handoff was skipped
# without naming it: it says where, and that a clone may have written it. A
# plain handoff beside them is still offered.
test_handoff_whose_name_is_not_plain_is_not_offered() {
    _rot_session "rot-plain-name"
    local dir="$CS_SESSIONS_ROOT/rot-plain-name" output named
    local bad=$'2026-07-16-e\033[1mb\007\\e[0m.md' armed=$'2026-07-17-e\033[1mb\007x.md'
    _seed_handoff "$dir" "2026-07-15-plain.md" "unconsumed"
    _seed_handoff "$dir" "$bad" "unconsumed"
    _seed_handoff "$dir" "$armed" "unconsumed"
    printf '%s\n' "$armed" > "$dir/.cs/local/pending-handoff"
    output=$("$CS_BIN" rot-plain-name <<< "d" 2>&1) || true
    assert_eq "Skipped a rotation handoff in .cs/handoffs/ whose file name is not plain (only letters, digits and ._@-, at most 160 characters); check who wrote it before renaming it." \
        "$(grep '^Skipped a rotation handoff' <<< "$output")" \
        "one line says a handoff was skipped" || return 1
    assert_eq "Rotation handoff pending: 2026-07-15-plain.md (from another checkout)" \
        "$(grep '^Rotation handoff pending:' <<< "$output")" \
        "the plain handoff is offered, not the armed one" || return 1
    assert_eq "Handoff discarded: 2026-07-15-plain.md" \
        "$(grep '^Handoff discarded:' <<< "$output")" \
        "d discards the plain handoff it offered" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "the marker naming the skipped handoff is dropped" || return 1
    assert_file_contains "$dir/.cs/handoffs/$bad" "^status: unconsumed$" "the skipped handoff is left as it was" || return 1
    assert_file_contains "$dir/.cs/handoffs/$armed" "^status: unconsumed$" "the armed handoff is left as it was" || return 1
    named=$(grep -a '2026-07-1[67]' <<< "$output" || true)
    assert_eq "" "$named" "no line names a skipped handoff" || return 1
    # The banner carries cs's own colours; the lines about handoffs carry none.
    named=$(grep -ai 'handoff' <<< "$output")
    assert_no_escape_bytes "$named" "no escape byte reaches the terminal" || return 1
}

# The r launch auto-starts the handoff: its positional prompt is the handoff
# continuation (displacing the /color re-apply for this one launch), so the fresh
# conversation reads the handoff and continues without the user typing first.
test_rotate_answer_auto_starts_handoff() {
    _rot_session "rot-autostart"
    local dir="$CS_SESSIONS_ROOT/rot-autostart"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-autostart <<< "r" 2>&1) || true
    assert_output_contains "$output" ".cs/handoffs/2026-07-16-test.md" \
        "the launch prompt points claude at the pending handoff" || return 1
    if grep -q -- '/color' <<< "$output"; then
        echo "  FAIL: the handoff prompt must displace /color for this launch"
        return 1
    fi
    return 0
}

test_continue_and_no_leave_handoff_unconsumed() {
    _rot_session "rot-yn"
    local dir="$CS_SESSIONS_ROOT/rot-yn"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    "$CS_BIN" rot-yn <<< "n" >/dev/null 2>&1 || true
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: unconsumed" \
        "n leaves the handoff pending" || return 1
    [ ! -f "$dir/.cs/local/pending-handoff" ] || { echo "  FAIL: n must not set the marker"; return 1; }
}

test_consumed_handoffs_do_not_trigger_prompt() {
    _rot_session "rot-consumed"
    local dir="$CS_SESSIONS_ROOT/rot-consumed"
    _seed_handoff "$dir" "2026-07-16-done.md" "consumed"
    local output
    output=$("$CS_BIN" rot-consumed <<< "n" 2>&1) || true
    if grep -q "Rotation handoff pending" <<< "$output"; then
        echo "  FAIL: consumed handoff must not resurface"
        return 1
    fi
}

test_newest_of_multiple_handoffs_wins() {
    _rot_session "rot-multi"
    local dir="$CS_SESSIONS_ROOT/rot-multi"
    _seed_handoff "$dir" "2026-07-14-old.md" "unconsumed"
    _seed_handoff "$dir" "2026-07-16-new.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-multi <<< "r" 2>&1) || true
    assert_eq "2026-07-16-new.md" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "lexicographically last basename wins" || return 1
    assert_file_contains "$dir/.cs/handoffs/2026-07-14-old.md" "status: unconsumed" \
        "older handoff untouched" || return 1
}

# The launcher picks by lexicographic basename, but .cs/handoffs/ is shared and
# nothing ever deletes a handoff: a co-worker's file, or one from a checkout that
# no longer exists, keeps status: unconsumed forever because the rotate skill
# refuses to supersede a handoff whose parent is absent from this machine's
# session.log. If it sorts last it shadows the handoff this machine actually
# armed, and r rotates into someone else's plan. The armed marker is an explicit
# choice and outranks the scan.
test_armed_marker_outranks_a_later_sorting_orphan() {
    _rot_session "rot-orphan"
    local dir="$CS_SESSIONS_ROOT/rot-orphan"
    _seed_handoff "$dir" "2026-07-14-mine.md" "unconsumed"
    _seed_handoff "$dir" "2026-07-16-orphan.md" "unconsumed"
    printf '%s\n' "2026-07-14-mine.md" > "$dir/.cs/local/pending-handoff"
    local output
    output=$("$CS_BIN" rot-orphan <<< "r" 2>&1) || true
    assert_output_contains "$output" "2026-07-14-mine.md" \
        "the prompt names the armed handoff, not the orphan" || return 1
    assert_eq "2026-07-14-mine.md" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "r keeps the armed handoff" || return 1
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-orphan.md" "status: unconsumed" \
        "the orphan is left alone, not retired behind the user's back" || return 1
}

# Fallback must be exact: a marker naming a spent or absent file is stale, and
# the directory scan still owns the answer.
test_stale_marker_falls_back_to_the_scan() {
    _rot_session "rot-stale-marker"
    local dir="$CS_SESSIONS_ROOT/rot-stale-marker"
    _seed_handoff "$dir" "2026-07-16-real.md" "unconsumed"
    _seed_handoff "$dir" "2026-07-15-spent.md" "consumed"
    printf '%s\n' "2026-07-15-spent.md" > "$dir/.cs/local/pending-handoff"
    local output
    output=$("$CS_BIN" rot-stale-marker <<< "r" 2>&1) || true
    assert_eq "2026-07-16-real.md" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "a marker naming a consumed file falls back to the scan" || return 1
    _rot_session "rot-absent-marker"
    local dir2="$CS_SESSIONS_ROOT/rot-absent-marker"
    _seed_handoff "$dir2" "2026-07-16-real.md" "unconsumed"
    printf '%s\n' "2026-07-01-gone.md" > "$dir2/.cs/local/pending-handoff"
    output=$("$CS_BIN" rot-absent-marker <<< "r" 2>&1) || true
    assert_eq "2026-07-16-real.md" "$(cat "$dir2/.cs/local/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "a marker naming a missing file falls back to the scan" || return 1
}

# The launcher now reads the marker, so it inherits the same traversal guard the
# SessionStart consume path carries: a marker is a basename, never a path.
test_launcher_marker_with_a_path_falls_back_to_the_scan() {
    _rot_session "rot-marker-path"
    local dir="$CS_SESSIONS_ROOT/rot-marker-path"
    _seed_handoff "$dir" "2026-07-16-real.md" "unconsumed"
    printf '%s\n' "../../../etc/passwd" > "$dir/.cs/local/pending-handoff"
    local output
    output=$("$CS_BIN" rot-marker-path <<< "r" 2>&1) || true
    assert_eq "2026-07-16-real.md" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "a marker carrying a path is rejected and the scan wins" || return 1
}

# .cs/handoffs/ is shared and nothing retires a handoff written by another
# checkout, so the offer recurs for one indefinitely. Answering it blind is the
# hazard: r arms the marker with that basename and the next SessionStart flips
# a colleague's live rotation to consumed under this machine's UUID. The pick
# stays as it is — filtering on parent would also drop a same-user second-machine
# handoff, which works today — so the offer says whose it is instead.
test_offer_labels_a_handoff_from_another_checkout() {
    _rot_session "rot-foreign"
    local dir="$CS_SESSIONS_ROOT/rot-foreign"
    _seed_handoff "$dir" "2026-07-16-theirs.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-foreign <<< "n" 2>&1) || true
    assert_output_contains "$output" "another checkout" \
        "a handoff whose parent this checkout never ran is labelled" || return 1
}

# A session.log can hold `BASH:` command lines (the retired bash-logger hook
# appended every Bash command to it), so a bare substring match reads a logged `claude --resume <uuid>` as proof this
# checkout ran that conversation — silently dropping the one warning shown
# before r mutates a colleague's handoff.
test_a_logged_command_naming_a_uuid_is_not_provenance() {
    _rot_session "rot-logline"
    local dir="$CS_SESSIONS_ROOT/rot-logline"
    _seed_handoff "$dir" "2026-07-16-theirs.md" "unconsumed"
    printf '[2026-07-16 10:00:00] BASH: claude --resume %s\n' "$UUID_A" \
        >> "$dir/.cs/local/session.log"
    local output
    output=$("$CS_BIN" rot-logline <<< "n" 2>&1) || true
    assert_output_contains "$output" "another checkout" \
        "a logged command mentioning the uuid is not a session this checkout ran" || return 1
}

# A handoff written with CRLF, or with a trailing space after the uuid, must
# still be recognised as this checkout's — otherwise the user's own handoff is
# labelled as a colleague's and the label stops meaning anything.
test_a_trailing_carriage_return_still_reads_as_local() {
    _rot_session "rot-crlf"
    local dir="$CS_SESSIONS_ROOT/rot-crlf"
    mkdir -p "$dir/.cs/handoffs"
    printf -- '---\r\nparent: %s \r\ncreated: 2026-07-16T10:00:00Z\r\npurpose: t\r\nstatus: unconsumed\r\n---\r\n' \
        "$UUID_A" > "$dir/.cs/handoffs/2026-07-16-mine.md"
    printf '2026-07-16 10:00:00 - Session started (source: startup, ID: %s)\n' "$UUID_A" \
        >> "$dir/.cs/local/session.log"
    local output
    output=$("$CS_BIN" rot-crlf <<< "n" 2>&1) || true
    assert_output_not_contains "$output" "another checkout" \
        "a trailing CR must not make this checkout's own handoff read as foreign" || return 1
}

test_offer_leaves_a_local_handoff_unlabelled() {
    _rot_session "rot-local"
    local dir="$CS_SESSIONS_ROOT/rot-local"
    _seed_handoff "$dir" "2026-07-16-mine.md" "unconsumed"
    printf '%s - Session started (source: startup, ID: %s)\n' \
        "2026-07-16 10:00:00" "$UUID_A" >> "$dir/.cs/local/session.log"
    local output
    output=$("$CS_BIN" rot-local <<< "n" 2>&1) || true
    assert_output_contains "$output" "Rotation handoff pending" \
        "the offer is still made for a local handoff" || return 1
    assert_output_not_contains "$output" "another checkout" \
        "a handoff this checkout wrote carries no foreign label" || return 1
}

# An encrypted session keeps its log behind .cs/private; the provenance check
# reads it there, so the session's own handoff is not labelled foreign.
test_offer_reads_provenance_from_the_private_log() {
    _rot_session "rot-private"
    local dir="$CS_SESSIONS_ROOT/rot-private"
    _seed_handoff "$dir" "2026-07-16-mine.md" "unconsumed"
    mkdir -p "$TEST_TMPDIR/vault/private"
    mv "$dir/.cs/local/session.log" "$TEST_TMPDIR/vault/private/session.log"
    # An encrypted session keeps its handoffs in the vault too.
    mv "$dir/.cs/handoffs" "$TEST_TMPDIR/vault/private/handoffs"
    ln -s "$TEST_TMPDIR/vault/private" "$dir/.cs/private"
    _mark_hand_made_vault "$dir"
    printf '%s - Session started (source: startup, ID: %s)\n' \
        "2026-07-16 10:00:00" "$UUID_A" >> "$TEST_TMPDIR/vault/private/session.log"
    local output
    output=$("$CS_BIN" rot-private <<< "n" 2>&1) || true
    assert_output_contains "$output" "Rotation handoff pending" \
        "the offer is still made for a local handoff" || return 1
    assert_output_not_contains "$output" "another checkout" \
        "a handoff this checkout wrote carries no foreign label" || return 1
}

# An encrypted session keeps its handoffs in the vault, so the line about a
# skipped handoff names that directory.
test_skipped_handoff_line_names_the_vaults_handoff_store() {
    _rot_session "rot-private-skip"
    local dir="$CS_SESSIONS_ROOT/rot-private-skip" output
    _seed_handoff "$dir" $'2026-07-16-e\033[1mb.md' "unconsumed"
    mkdir -p "$TEST_TMPDIR/vault/private"
    mv "$dir/.cs/local/session.log" "$TEST_TMPDIR/vault/private/session.log"
    mv "$dir/.cs/handoffs" "$TEST_TMPDIR/vault/private/handoffs"
    ln -s "$TEST_TMPDIR/vault/private" "$dir/.cs/private"
    _mark_hand_made_vault "$dir"
    output=$("$CS_BIN" rot-private-skip <<< "n" 2>&1) || true
    assert_eq "Skipped a rotation handoff in .cs/private/handoffs/ whose file name is not plain (only letters, digits and ._@-, at most 160 characters); check who wrote it before renaming it." \
        "$(grep '^Skipped a rotation handoff' <<< "$output")" \
        "the line names the vault's handoff directory" || return 1
}

# A session with no recorded conversation (the first open after cs -adopt, a
# clone whose .cs/local did not travel) has nothing to resume, so it starts a
# new conversation without asking. A pending handoff is still a choice the user
# makes: the offer is made with the rows that apply, and resume is not one.
_rot_unbound_session() {  # name
    _rot_session "$1"
    local state="$CS_SESSIONS_ROOT/$1/.cs/local/state"
    awk 'index($0, "claude_session_id:") != 1' "$state" > "$state.tmp" && mv "$state.tmp" "$state"
}

test_unbound_session_with_a_pending_handoff_still_offers_it() {
    _rot_unbound_session "rot-unbound-offer"
    local dir="$CS_SESSIONS_ROOT/rot-unbound-offer"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-unbound-offer <<< "n" 2>&1) || true
    assert_output_contains "$output" "Rotation handoff pending: 2026-07-16-test.md" "the handoff is offered" || return 1
    assert_output_not_contains "$output" "Continue previous conversation?" "nothing to resume, so no resume question" || return 1
    local rows
    rows=$(printf '%s\n' "$output" | grep -E '^    [yrnd]  ')
    assert_eq "    r  from handoff    fresh conversation that picks up the handoff
    n  fresh           fresh conversation; the handoff waits for later · default
    d  discard         retire the handoff, then start fresh" "$rows" "the rows that apply, fresh as the default" || return 1
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: unconsumed" "n leaves the handoff for later" || return 1
    [ ! -f "$dir/.cs/local/pending-handoff" ] || { echo "  FAIL: n must not arm the marker"; return 1; }
    assert_output_contains "$output" "STUB_ARGS: " "launch continues" || return 1
    assert_output_contains "$output" "\-\-session-id " "a new conversation starts" || return 1
    assert_output_not_contains "$output" "\-\-resume" "nothing to resume" || return 1
}

test_unbound_session_r_answer_arms_the_handoff() {
    _rot_unbound_session "rot-unbound-r"
    local dir="$CS_SESSIONS_ROOT/rot-unbound-r"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-unbound-r <<< "r" 2>&1) || true
    assert_eq "2026-07-16-test.md" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "r arms the marker for the SessionStart hook" || return 1
    local new
    new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    [ -n "$new" ] || { echo "  FAIL: r must record the conversation it starts"; return 1; }
    assert_output_contains "$output" "--session-id $new" "the new conversation is the recorded one" || return 1
    assert_output_contains "$output" "Continue from the pending rotation handoff" "the handoff kick rides the launch" || return 1
    if grep -q '"event":"rotated"' "$dir/.cs/timeline.jsonl" 2>/dev/null; then
        echo "  FAIL: a first conversation rotates from nothing"; return 1
    fi
}

# An armed marker on an unbound session: the default answer starts fresh and
# disarms it, so the SessionStart hook never marks the handoff consumed under
# a conversation nobody chose for it.
test_unbound_session_default_answer_disarms_an_armed_marker() {
    _rot_unbound_session "rot-unbound-armed"
    local dir="$CS_SESSIONS_ROOT/rot-unbound-armed"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    printf '2026-07-16-test.md\n' > "$dir/.cs/local/pending-handoff"
    local output
    output=$("$CS_BIN" rot-unbound-armed <<< "" 2>&1) || true
    [ ! -f "$dir/.cs/local/pending-handoff" ] || { echo "  FAIL: the default answer must disarm the marker"; return 1; }
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: unconsumed" "the handoff waits for later" || return 1
    assert_output_contains "$output" "\-\-session-id " "a new conversation starts" || return 1
}

# A spawned launch is unattended: an unbound session starts fresh and leaves
# the handoff pending rather than parking the window on the offer.
test_unbound_spawned_launch_starts_fresh_and_keeps_the_handoff() {
    _rot_unbound_session "rot-unbound-spawn"
    local dir="$CS_SESSIONS_ROOT/rot-unbound-spawn"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    # The seed as cs -spawn writes it (line 1 the token, line 2 the spawner),
    # opened as the spawn's own window: the token in CS_SPAWN_TOKEN is what
    # makes this open unattended rather than a consent ask.
    mkdir -p "$CS_SESSIONS_ROOT/.spawn"
    printf 'feedfacefeedfacefeedfacefeedface\nspawner\ndo the thing\n' > "$CS_SESSIONS_ROOT/.spawn/rot-unbound-spawn.seed"
    local output
    output=$(CS_SPAWN_TOKEN=feedfacefeedfacefeedfacefeedface "$CS_BIN" rot-unbound-spawn </dev/null 2>&1) || true
    assert_output_not_contains "$output" "Rotation handoff pending" "an unattended launch asks nothing" || return 1
    assert_output_contains "$output" "\-\-session-id " "a new conversation starts" || return 1
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: unconsumed" "the handoff waits for an attended open" || return 1
}

# The discarded flip holds the same promise as the consumed one.
test_discarding_a_handoff_leaves_a_tmp_sibling_alone_and_keeps_the_mode() {
    _rot_session "rot-d-sib"
    local dir="$CS_SESSIONS_ROOT/rot-d-sib"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    local f="$dir/.cs/handoffs/2026-07-16-test.md"
    printf 'USER-OWNED\n' > "$f.tmp"
    chmod 750 "$f"
    "$CS_BIN" rot-d-sib <<< "d" >/dev/null 2>&1 || true
    assert_file_contains "$f" "status: discarded" "d flips the handoff to discarded" || return 1
    assert_eq "USER-OWNED" "$(cat "$f.tmp" 2>/dev/null)" "the .tmp sibling is untouched" || return 1
    assert_eq "750" "$(_file_mode "$f")" "the handoff keeps its mode" || return 1
}

test_discard_answer_dismisses_pending_handoff() {
    _rot_session "rot-d"
    local dir="$CS_SESSIONS_ROOT/rot-d"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-d <<< "d" 2>&1) || true
    grep -q "^    d  discard         retire the handoff, then resume$" <<< "$output" \
        || { echo "  FAIL: prompt must offer the d answer"; return 1; }
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: discarded" \
        "d flips the handoff to discarded" || return 1
    assert_file_not_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: unconsumed" \
        "unconsumed line replaced" || return 1
    [ ! -f "$dir/.cs/local/pending-handoff" ] || { echo "  FAIL: d must not set the r marker"; return 1; }
    assert_output_contains "$output" "STUB_ARGS: " "launch continues" || return 1
    grep -q -- '--resume' <<< "$output" \
        || { echo "  FAIL: d proceeds with the default resume"; return 1; }
    output=$("$CS_BIN" rot-d <<< "n" 2>&1) || true
    if grep -q "Rotation handoff pending" <<< "$output"; then
        echo "  FAIL: discarded handoff must not re-prompt"
        return 1
    fi
}

test_discard_flip_spares_a_body_quote() {
    _rot_session "rot-dq"
    local dir="$CS_SESSIONS_ROOT/rot-dq"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    printf 'status: unconsumed\n' >> "$dir/.cs/handoffs/2026-07-16-test.md"
    "$CS_BIN" rot-dq <<< "d" >/dev/null 2>&1 || true
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: discarded" \
        "frontmatter status flipped" || return 1
    assert_file_contains "$dir/.cs/handoffs/2026-07-16-test.md" "status: unconsumed" \
        "flush-left body quote untouched" || return 1
}

# The allow-list stops a declined marker misfiring immediately (a resumed
# conversation cannot consume). This closes the deferred misfire: left armed,
# the marker would be consumed by an unrelated /clear hours later.
test_declining_resume_disarms_the_marker() {
    local ans
    for ans in "" n d; do
        local name="rot-disarm-${ans:-default}"
        _rot_session "$name"
        local dir="$CS_SESSIONS_ROOT/$name"
        _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
        printf '%s\n' "2026-07-16-test.md" > "$dir/.cs/local/pending-handoff"
        local output
        output=$("$CS_BIN" "$name" <<< "$ans" 2>&1) || true
        [ ! -f "$dir/.cs/local/pending-handoff" ] \
            || { echo "  FAIL: answer '${ans:-default}' must disarm the marker"; return 1; }
        assert_output_contains "$output" "Rotation marker disarmed" \
            "answer '${ans:-default}' announces the disarm" || return 1
    done
}

# A marker whose handoff was consumed elsewhere leaves the prompt at [Y/n] —
# the disarm must not be nested inside the pending-handoff arms.
test_marker_without_pending_handoff_is_disarmed() {
    _rot_session "rot-disarm-orphan"
    local dir="$CS_SESSIONS_ROOT/rot-disarm-orphan"
    _seed_handoff "$dir" "2026-07-16-test.md" "consumed"
    printf '%s\n' "2026-07-16-test.md" > "$dir/.cs/local/pending-handoff"
    "$CS_BIN" rot-disarm-orphan <<< "n" >/dev/null 2>&1 || true
    [ ! -f "$dir/.cs/local/pending-handoff" ] \
        || { echo "  FAIL: an orphaned marker must be disarmed too"; return 1; }
}

run_test test_prompt_unchanged_without_handoff
run_test test_resume_prompt_shows_the_previous_conversations_context
run_test test_context_row_sits_in_the_card_above_the_prompt
run_test test_secrets_and_context_share_one_card_row
run_test test_context_alone_still_gets_a_row
run_test test_resume_prompt_omits_context_when_never_stamped
run_test test_resume_prompt_ignores_a_junk_context_stamp
run_test test_resume_prompt_ignores_an_out_of_range_context_stamp
run_test test_resume_prompt_reads_a_zero_padded_context_stamp
run_test test_esc_at_continue_prompt_cancels_launch
run_test test_card_paints_the_context_figure_in_the_status_lines_inks
run_test test_enter_at_crit_context_starts_a_fresh_conversation
run_test test_y_at_crit_context_resumes
run_test test_resume_marks_rotate
run_test test_resume_marks_ok
run_test test_resume_marks_other_conversation
run_test test_resume_marks_heads_up
run_test test_resume_marks_forced
run_test test_resume_marks_off
run_test test_warn_context_keeps_resume_as_the_default
run_test test_handoff_menu_at_warn_context_keeps_resume_as_the_default
run_test test_enter_at_crit_context_disarms_an_orphaned_marker
run_test test_crit_context_starts_at_the_status_lines_default_threshold
run_test test_crit_context_follows_the_status_line_knob
run_test test_handoff_menu_at_crit_context_defaults_to_the_bound_conversations_handoff
run_test test_handoff_menu_at_crit_context_leaves_another_conversations_handoff_waiting
run_test test_spawned_launch_at_crit_context_still_resumes
run_test test_resume_flag_at_crit_context_resumes_without_asking
run_test test_resume_flag_below_warn_keeps_color_and_finish
run_test test_resume_flag_unbound_starts_fresh_without_asking
run_test test_resume_flag_leaves_own_handoff_pending_and_disarms_marker
run_test test_resume_flag_rejects_remote
run_test test_resume_flag_from_session_directory_resumes
run_test test_reading_is_not_shown_for_a_conversation_that_has_not_replied
run_test test_reading_follows_a_user_claude_config_dir
run_test test_a_launch_inside_an_encrypted_session_opens_on_the_shells_config_dir
# r is only offered alongside a pending handoff. Pressed without one it falls
# through to the resume default, which is a decline like any other.
test_r_without_a_pending_handoff_disarms_the_marker() {
    _rot_session "rot-disarm-r"
    local dir="$CS_SESSIONS_ROOT/rot-disarm-r"
    _seed_handoff "$dir" "2026-07-16-test.md" "consumed"
    printf '%s\n' "2026-07-16-test.md" > "$dir/.cs/local/pending-handoff"
    "$CS_BIN" rot-disarm-r <<< "r" >/dev/null 2>&1 || true
    [ ! -f "$dir/.cs/local/pending-handoff" ] \
        || { echo "  FAIL: r without a pending handoff must disarm like any decline"; return 1; }
}

# d retires the handoff, so the disarm notice must not also offer to rotate
# into it later — that guidance is true for every other decline and false for
# this one.
test_discard_does_not_offer_the_retired_handoff() {
    _rot_session "rot-disarm-discard"
    local dir="$CS_SESSIONS_ROOT/rot-disarm-discard"
    _seed_handoff "$dir" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$dir/.cs/local/pending-handoff"
    local output
    output=$("$CS_BIN" rot-disarm-discard <<< "d" 2>&1) || true
    assert_output_contains "$output" "Rotation marker disarmed" \
        "d still announces the disarm" || return 1
    assert_output_contains "$output" "Handoff discarded" \
        "d retires the handoff" || return 1
    assert_output_not_contains "$output" "stays pending" \
        "a discarded handoff must not be described as still pending" || return 1
}

run_test test_declining_resume_disarms_the_marker
run_test test_marker_without_pending_handoff_is_disarmed
run_test test_r_without_a_pending_handoff_disarms_the_marker
run_test test_discard_does_not_offer_the_retired_handoff

# An orphaned marker names a handoff that is already spent, so no handoff is
# left to rotate into. Every answer that disarms one must say so, not offer r.
test_orphaned_marker_disarm_does_not_offer_a_spent_handoff() {
    local ans
    for ans in "" n d r; do
        local name="rot-orphan-${ans:-default}"
        _rot_session "$name"
        local dir="$CS_SESSIONS_ROOT/$name"
        _seed_handoff "$dir" "2026-07-16-test.md" "consumed"
        printf '%s\n' "2026-07-16-test.md" > "$dir/.cs/local/pending-handoff"
        local output
        output=$("$CS_BIN" "$name" <<< "$ans" 2>&1) || true
        assert_output_contains "$output" "Rotation marker disarmed" \
            "answer '${ans:-default}' announces the orphaned disarm" || return 1
        assert_output_not_contains "$output" "stays pending" \
            "answer '${ans:-default}' must not offer a handoff that is already spent" || return 1
    done
}

run_test test_orphaned_marker_disarm_does_not_offer_a_spent_handoff
run_test test_rotate_answer_consumes_pending_handoff
run_test test_handoff_prompt_lists_one_answer_per_row
run_test test_handoff_whose_name_is_not_plain_is_not_offered
run_test test_rotate_answer_auto_starts_handoff
run_test test_continue_and_no_leave_handoff_unconsumed
run_test test_consumed_handoffs_do_not_trigger_prompt
run_test test_newest_of_multiple_handoffs_wins
run_test test_offer_labels_a_handoff_from_another_checkout
run_test test_offer_leaves_a_local_handoff_unlabelled
run_test test_offer_reads_provenance_from_the_private_log
run_test test_skipped_handoff_line_names_the_vaults_handoff_store
run_test test_a_logged_command_naming_a_uuid_is_not_provenance
run_test test_a_trailing_carriage_return_still_reads_as_local
run_test test_armed_marker_outranks_a_later_sorting_orphan
run_test test_stale_marker_falls_back_to_the_scan
run_test test_launcher_marker_with_a_path_falls_back_to_the_scan
run_test test_unbound_session_with_a_pending_handoff_still_offers_it
run_test test_unbound_session_r_answer_arms_the_handoff
run_test test_unbound_session_default_answer_disarms_an_armed_marker
run_test test_unbound_spawned_launch_starts_fresh_and_keeps_the_handoff
run_test test_discard_answer_dismisses_pending_handoff
run_test test_discarding_a_handoff_leaves_a_tmp_sibling_alone_and_keeps_the_mode
run_test test_discard_flip_spares_a_body_quote

# ============================================================================
# Cycle 4: SessionStart consumes the pending handoff
# ============================================================================

# The kick's detached child outlives the hook by design, so every clear-path
# test would otherwise leave a real sleeper writing into a directory the harness
# is about to tear down. Default it off; the tests that exercise the child set
# CS_ROTATION_KICK_DELAY themselves, and the ones that exercise the opt-out set
# CS_NO_ROTATION_WAKE explicitly — both override this, since a value the caller
# exported wins over the default below.
_start_hook() {  # session_id [source] [extra env pre-exported by caller]
    local no_wake="${CS_NO_ROTATION_WAKE:-}"
    [ -n "$no_wake" ] || [ -n "${CS_ROTATION_KICK_DELAY:-}" ] || no_wake=1
    echo "{\"session_id\":\"$1\",\"cwd\":\"$CLAUDE_SESSION_DIR\",\"source\":\"${2:-startup}\"}" \
        | CS_NO_ROTATION_WAKE="$no_wake" bash "$HOOKS_DIR/session-start.sh" 2>/dev/null
}

# The consumed flip rewrites the handoff through a uniquely named temp file: a
# sibling named <handoff>.tmp is left alone and the handoff keeps its mode.
test_consuming_a_handoff_leaves_a_tmp_sibling_alone_and_keeps_the_mode() {
    _rot_hook_session "rot-consume-sib"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    local f="$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md"
    printf 'USER-OWNED\n' > "$f.tmp"
    chmod 750 "$f"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    _start_hook "$UUID_B" >/dev/null || return 1
    assert_file_contains "$f" "consumed_by: $UUID_B" "consumer recorded" || return 1
    assert_eq "USER-OWNED" "$(cat "$f.tmp" 2>/dev/null)" "the .tmp sibling is untouched" || return 1
    assert_eq "750" "$(_file_mode "$f")" "the handoff keeps its mode" || return 1
}

# A partial deployment can leave session-start.sh beside a cs-shared.sh that
# has no _handoff_is_unconsumed, or beside none. Then no handoff counts as
# unconsumed, so none loads, and the hook does not call a function it lacks.
test_no_handoff_loads_without_the_librarys_unconsumed_check() {
    local lib partial out err="$TEST_TMPDIR/partial-hook.err" f
    for lib in outdated absent; do
        _rot_hook_session "rot-partial-$lib"
        _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
        f="$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md"
        printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
        partial="$TEST_TMPDIR/partial-hooks-$lib"
        mkdir -p "$partial"
        cp "$HOOKS_DIR"/*.sh "$partial/"
        if [ "$lib" = outdated ]; then
            awk '/^_handoff_is_unconsumed\(\) \{/ {skip=1} !skip {print} skip && /^}/ {skip=0}' \
                "$HOOKS_DIR/cs-shared.sh" > "$partial/cs-shared.sh"
            assert_eq "0" "$(grep -c '^_handoff_is_unconsumed()' "$partial/cs-shared.sh")" \
                "fixture: the library lacks the check" || return 1
            assert_eq "1" "$(grep -c '^cs_handoff_dir()' "$partial/cs-shared.sh")" \
                "fixture: the library still finds the handoff store" || return 1
        else
            rm "$partial/cs-shared.sh"
        fi
        out=$(echo "{\"session_id\":\"$UUID_B\",\"cwd\":\"$CLAUDE_SESSION_DIR\",\"source\":\"clear\"}" \
            | CS_NO_ROTATION_WAKE=1 bash "$partial/session-start.sh" 2>"$err") || return 1
        assert_output_not_contains "$out" "Conversation Rotation" "$lib library: no rotation is injected" || return 1
        assert_eq "status: unconsumed" "$(grep '^status:' "$f")" "$lib library: the handoff is left unconsumed" || return 1
        assert_eq "0" "$(grep -c '_handoff_is_unconsumed' "$err")" \
            "$lib library: the hook calls no function it lacks" || return 1
    done
}

test_pending_handoff_is_consumed_and_injected() {
    _rot_hook_session "rot-consume"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B") || return 1
    assert_output_contains "$out" "Conversation Rotation" "rotation preamble injected" || return 1
    assert_output_contains "$out" ".cs/handoffs/2026-07-16-test.md" "preamble names the handoff path" || return 1
    assert_file_contains "$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md" "status: consumed" \
        "frontmatter flipped" || return 1
    assert_file_contains "$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md" "consumed_by: $UUID_B" \
        "consumer recorded" || return 1
    [ ! -f "$CLAUDE_SESSION_META_DIR/local/pending-handoff" ] || { echo "  FAIL: marker must be removed"; return 1; }
    assert_output_contains "$out" "managed Claude Code session" "existing context spliced, not replaced" || return 1
}

# A consumed flip the store refuses leaves the handoff unconsumed, so the
# marker stays armed for the next start to retry, and the preamble says so.
test_a_failed_consumed_flip_keeps_the_marker_and_says_so() {
    _rot_hook_session "rot-consume-fail"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    local f="$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    chmod 555 "$CLAUDE_SESSION_META_DIR/handoffs"
    local out
    out=$(_start_hook "$UUID_B"); local status=$?
    chmod 755 "$CLAUDE_SESSION_META_DIR/handoffs"
    [ "$status" -eq 0 ] || { echo "  FAIL: the hook must exit 0 (got $status)"; return 1; }
    assert_eq "status: unconsumed" "$(grep '^status:' "$f")" "the handoff stays unconsumed" || return 1
    assert_file_exists "$CLAUDE_SESSION_META_DIR/local/pending-handoff" \
        "the marker stays armed so the next start retries the flip" || return 1
    assert_output_contains "$out" "Conversation Rotation" "the rotation still loads" || return 1
    assert_output_contains "$out" "could not mark .cs/handoffs/2026-07-16-test.md consumed" \
        "the preamble names the failed flip" || return 1
    # The reason is the store's own first stderr line: mktemp's refusal of
    # the temp file. BSD and GNU name the path before "Permission denied";
    # uutils (Ubuntu 26.04's mktemp) names it after, so each part is checked
    # on its own.
    assert_output_contains "$out" "consumed: mktemp: .*Permission denied" \
        "the preamble carries the store's refusal" || return 1
    assert_output_contains "$out" "consumed: mktemp: .*\.cs-tmp\.2026-07-16-test\.md\." \
        "the refusal names the store's temp file" || return 1
    assert_output_contains "$out" "will load this same handoff again" \
        "the preamble says the next start retries" || return 1
}

test_rotation_preamble_wins_over_fresh_rebind_block() {
    _rot_hook_session "rot-precedence"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    export CS_FRESH_REBIND=1
    local out
    out=$(_start_hook "$UUID_B") || { unset CS_FRESH_REBIND; return 1; }
    unset CS_FRESH_REBIND
    assert_output_contains "$out" "Conversation Rotation" "rotation preamble present" || return 1
    if grep -q "Fresh Conversation" <<< "$out"; then
        echo "  FAIL: fresh-rebind block must yield to the rotation preamble"
        return 1
    fi
}

test_fresh_rebind_block_survives_without_handoff() {
    _rot_hook_session "rot-fresh-only"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    export CS_FRESH_REBIND=1
    local out
    out=$(_start_hook "$UUID_B") || { unset CS_FRESH_REBIND; return 1; }
    unset CS_FRESH_REBIND
    assert_output_contains "$out" "Fresh Conversation" "fresh block still fires alone" || return 1
}

test_stale_marker_is_removed_silently() {
    _rot_hook_session "rot-stale"
    printf '%s\n' "2026-01-01-gone.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B") || return 1
    [ ! -f "$CLAUDE_SESSION_META_DIR/local/pending-handoff" ] || { echo "  FAIL: stale marker must be removed"; return 1; }
    if grep -q "Conversation Rotation" <<< "$out"; then
        echo "  FAIL: stale marker must not inject a preamble"
        return 1
    fi
}

test_handoff_with_hostile_purpose_survives_flip() {
    _rot_hook_session "rot-hostile"
    mkdir -p "$CLAUDE_SESSION_DIR/.cs/handoffs"
    cat > "$CLAUDE_SESSION_DIR/.cs/handoffs/2026-07-16-hostile.md" << 'EOF'
---
parent: 11111111-1111-4111-8111-111111111111
created: 2026-07-16T10:00:00Z
purpose: continue "phase 2" of $(dangerous) `work`
status: unconsumed
---

Body with $(subshell) and "quotes".
EOF
    printf '%s\n' "2026-07-16-hostile.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    _start_hook "$UUID_B" >/dev/null || return 1
    local f="$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-hostile.md"
    assert_file_contains "$f" "status: consumed" "flip succeeded despite hostile content" || return 1
    assert_file_contains "$f" 'continue "phase 2" of .(dangerous)' "purpose intact (quotes, subshell)" || return 1
    assert_file_contains "$f" 'Body with .(subshell) and "quotes".' "body intact" || return 1
}

# The marker is consumable only where a genuinely fresh conversation begins.
test_clear_source_consumes_pending_handoff() {
    _rot_hook_session "rot-clear"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B" clear) || return 1
    assert_output_contains "$out" "Conversation Rotation" "clear consumes the marker" || return 1
    assert_file_contains "$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md" "status: consumed" \
        "frontmatter flipped on clear" || return 1
    [ ! -f "$CLAUDE_SESSION_META_DIR/local/pending-handoff" ] \
        || { echo "  FAIL: marker must be removed after a clear consumption"; return 1; }
}

# additionalContext reaches the MODEL; systemMessage reaches the PERSON. After a
# /clear the conversation is idle holding a loaded handoff, and without a line
# addressed to the user that state is invisible — it reads as cs having done
# nothing. Top-level field, not inside hookSpecificOutput.
test_rotation_tells_the_user_one_message_starts_it() {
    _rot_hook_session "rot-sysmsg"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out msg
    out=$(_start_hook "$UUID_B" clear) || return 1
    msg=$(printf '%s' "$out" | jq -r '.systemMessage // ""')
    [ -n "$msg" ] || { echo "  FAIL: the user must be told the rotation is loaded"; return 1; }
    case "$msg" in
        *2026-07-16-test.md*) ;;
        *) echo "  FAIL: the notice must name the handoff: $msg"; return 1 ;;
    esac
}

# A clone chooses a handoff's file name. The hook loads only a handoff whose
# name is plain (_cs_plain_name leaves it as it is), so the file the preamble
# tells Claude to read is the file itself. A marker naming any other is
# dropped: no rotation, nothing said, the handoff left unconsumed. The name
# carries ESC and BEL but no backslash, so the marker's separator check does
# not refuse it first.
test_rotation_does_not_load_a_handoff_whose_name_is_not_plain() {
    _rot_hook_session "rot-plain-hook"
    local bad=$'2026-07-16-e\033[1mb\007x.md'
    _seed_handoff "$CLAUDE_SESSION_DIR" "$bad" "unconsumed"
    printf '%s\n' "$bad" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out context msg
    out=$(_start_hook "$UUID_B" clear) || return 1
    context=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext')
    msg=$(printf '%s' "$out" | jq -r '.systemMessage // ""')
    assert_output_contains "$context" "managed Claude Code session" "the hook ran and produced its context" || return 1
    assert_output_not_contains "$context" "Conversation Rotation" "no rotation is loaded" || return 1
    assert_output_not_contains "$context" "2026-07-16" "Claude is told no handoff name" || return 1
    assert_eq "" "$msg" "the user is told nothing loaded" || return 1
    assert_no_escape_bytes "$context$msg" "no escape byte reaches Claude or the user" || return 1
    assert_file_contains "$CLAUDE_SESSION_META_DIR/handoffs/$bad" "^status: unconsumed$" \
        "the handoff is left unconsumed" || return 1
    assert_not_exists "$CLAUDE_SESSION_META_DIR/local/pending-handoff" "the marker is dropped" || return 1
}

# Scoped to a rotation: a plain /clear is a blank slate and has nothing to say.
test_plain_clear_says_nothing_to_the_user() {
    _rot_hook_session "rot-nosysmsg"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out msg
    out=$(_start_hook "$UUID_B" clear) || return 1
    msg=$(printf '%s' "$out" | jq -r '.systemMessage // ""')
    # Positive anchor first: without it this passes when the hook early-exits or
    # never produced output at all, which is true of a feature that was removed.
    assert_output_contains "$out" "managed Claude Code session" "the hook must have run and produced its context" || return 1
    [ -z "$msg" ] || { echo "  FAIL: a plain /clear must not announce anything: $msg"; return 1; }
}

# The r-answer path resolves the same handoff on source=startup, but cs has
# already sent a positional kick there — the turn is starting. Telling the user
# to send a message would be false, and it is the one render Fable caught me
# measuring while believing I had measured /clear.
test_startup_rotation_does_not_tell_the_user_to_send_a_message() {
    _rot_hook_session "rot-startup-sys"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out msg
    out=$(_start_hook "$UUID_B" startup) || return 1
    assert_output_contains "$out" "Conversation Rotation" "startup still consumes and injects" || return 1
    msg=$(printf '%s' "$out" | jq -r '.systemMessage // ""')
    [ -z "$msg" ] || { echo "  FAIL: the r-path already kicked; the notice must not fire: $msg"; return 1; }
}

# A hook cannot start a turn, so the user sends one word. The preamble has to
# make that word mean "begin" — otherwise the fresh conversation spends it
# re-summarising the handoff and asking where to start, and the rotation costs
# two round trips instead of one keystroke.
# Under cs the native task list survives the /clear (see the skill test
# above), so the successor holds the predecessor's items already. Told to
# "mirror" the handoff into it, the model creates duplicates and progress
# splits across two copies; told to reconcile, it closes what the handoff
# says is done and adds only the next-step steps that are missing. Pinned on
# preamble-only wording, since "native task list" also appears in
# always-emitted context.
test_rotation_preamble_reconciles_the_inherited_native_tasks() {
    _rot_hook_session "rot-preamble-tasks"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B" clear) || return 1
    assert_output_contains "$out" "reconcile your native task list" \
        "the preamble must ask for a reconcile, not a mirror into an empty list" || return 1
    assert_output_contains "$out" "carried over from the previous conversation" \
        "and say the list is inherited, so the model does not assume it is empty" || return 1
    # Whether a handoff carried enough was only knowable by digging through
    # transcripts afterwards; the successor is the one reader who knows.
    assert_output_contains "$out" "## Successor report" \
        "the successor must append what it had to re-derive or found wrong" || return 1
}

# A going unattended run has nobody to answer, so the preamble's ask and the
# failed flip's "tell the user" take their run form: what needs an answer is
# written to parked.md and not acted on. A run done or parked keeps both asks,
# as a person may be back.
test_rotation_preamble_in_a_going_run_parks_what_needs_an_answer() {
    local state out run
    for state in running verifying 'done' parked; do
        _rot_hook_session "rot-run-$state"
        _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
        printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
        printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
        run="$CS_SESSIONS_ROOT/.unattended/$CLAUDE_SESSION_NAME"
        mkdir -p "$run"
        printf '%s\n' "$state" > "$run/state"
        chmod 555 "$CLAUDE_SESSION_META_DIR/handoffs"
        out=$(_start_hook "$UUID_B" clear)
        chmod 755 "$CLAUDE_SESSION_META_DIR/handoffs"
        assert_output_contains "$out" "Conversation Rotation" "$state: fixture: the rotation loads" || return 1
        assert_output_contains "$out" "could not mark .cs/handoffs/2026-07-16-test.md consumed" "$state: fixture: the flip failed" || return 1
        case "$state" in
            running|verifying)
                assert_output_contains "$out" "Nobody can answer a question in this unattended run: where the handoff is missing, unreadable, or genuinely ambiguous, or its next step is destructive or irreversible, do not take that step; write it to .cs/local/unattended/notes/parked.md." "$state: the step is parked, not asked about" || return 1
                assert_output_contains "$out" "Nobody can answer in this unattended run, so do not act on it: write it, with that reason, to .cs/local/unattended/notes/parked.md. Leave the handoff and the marker as they are" "$state: the failed flip is parked" || return 1
                assert_output_not_contains "$out" "Ask first only where" "$state: no ask" || return 1
                assert_output_not_contains "$out" "Tell the user before anything else" "$state: nobody to tell" || return 1 ;;
            *)
                assert_output_contains "$out" "Ask first only where you normally would" "$state: a run that ended keeps the ask" || return 1
                assert_output_contains "$out" "Tell the user before anything else, with that reason." "$state: and the tell" || return 1 ;;
        esac
    done
}

test_rotation_preamble_makes_the_first_message_mean_begin() {
    _rot_hook_session "rot-preamble"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B" clear) || return 1
    assert_output_contains "$out" "BARE NUDGE" "a bare nudge must read as begin" || return 1
    assert_output_contains "$out" "without re-summarising" "and must not spend the turn restating the handoff" || return 1
    # A first message with content is an instruction, not a go signal — the
    # unnarrowed wording told the model to ignore what the user actually said.
    assert_output_contains "$out" "takes precedence over the handoff" "content in the first message wins" || return 1
    # The escape hatch covers missing/ambiguous; destructive needs its own.
    assert_output_contains "$out" "destructive or irreversible" "a destructive next step still gets confirmed" || return 1
    # The quotes were eaten by the enclosing double-quoted assignment: the text
    # written was not the text delivered.
    assert_output_contains "$out" '\\"go\\"' "the quotes around go must survive to the model" || return 1
}

# The hook must NOT emit initialUserMessage. It looks like the auto-start field
# and Claude Code accepts it, but its only consumer feeds the stdin line-reader
# of --input-format stream-json; an interactive TUI drops it. Measured on
# 2.1.252 with a real logged-in terminal: handoff consumed, no turn started.
# Pinned so nobody re-adds a field that reads as a working feature.
test_clear_does_not_emit_a_dead_autostart_field() {
    _rot_hook_session "rot-nodead"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out msg
    out=$(_start_hook "$UUID_B" clear) || return 1
    msg=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.initialUserMessage // ""')
    [ -z "$msg" ] \
        || { echo "  FAIL: initialUserMessage is dropped by the interactive TUI; do not emit it"; return 1; }
    assert_output_contains "$out" "Conversation Rotation" "the preamble is still injected" || return 1
}

# --- the /clear auto-start ----------------------------------------------------
# A hook cannot start a turn, but it can arm one. A file appearing under a
# watched path fires FileChanged, and that hook exiting 2 (asyncRewake) wakes an
# idle interactive session — measured on 2.1.252 against a real /clear, in a
# conversation with zero turns. So the rotation watches its own kick directory
# and drops a file into it a second later.
test_clear_rotation_arms_a_kick_watch() {
    _rot_hook_session "rot-kickwatch"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out watches
    out=$(CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" clear) || return 1
    watches=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.watchPaths // [] | join(" ")')
    case "$watches" in
        *"/local/rotation-kick"*) ;;
        *) echo "  FAIL: the kick directory must be watched, got: $watches"; return 1 ;;
    esac
    # The watcher is handed the path with no existence check, and a watch armed
    # on a missing directory never fires again for the process's lifetime.
    [ -d "$CLAUDE_SESSION_META_DIR/local/rotation-kick" ] \
        || { echo "  FAIL: the kick directory must exist before it is watched"; return 1; }
    # The mail watch is not displaced by it.
    case "$watches" in
        *"/local/mail/new"*) ;;
        *) echo "  FAIL: arming the kick must not drop the mail watch, got: $watches"; return 1 ;;
    esac
}

# The rm of `delivered` at arm time is the ONLY thing that ever deletes it, and
# every other test starts from a fresh session dir — so deleting that line would
# silently cost every rotation after the first in a session's lifetime its wake,
# with the whole suite still green.
test_a_second_rotation_in_the_same_session_still_wakes() {
    _rot_hook_session "rot-kick-second"
    local d="$CLAUDE_SESSION_META_DIR/local/rotation-kick"
    mkdir -p "$d"
    : > "$d/delivered"                       # a previous rotation's marker
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" clear >/dev/null || return 1
    [ ! -f "$d/delivered" ] \
        || { echo "  FAIL: a stale delivered marker makes the new kick a no-op"; return 1; }
}

# A /clear that arms NO kick must spend any kick still in flight from a previous
# one. Otherwise: /clear #1 arms and the child sleeps; the user runs /clear #2
# at ~T+1.9 wanting a genuinely clean break (the handoff is consumed now, so the
# fresh-conversation notice fires instead); the child's write lands before the
# watch list is replaced, and the wake tells a conversation explicitly told
# "clean break, not a continuation" to go execute a handoff.
test_a_clear_without_a_rotation_spends_an_in_flight_kick() {
    _rot_hook_session "rot-kick-inflight"
    local d="$CLAUDE_SESSION_META_DIR/local/rotation-kick"
    mkdir -p "$d"
    printf '%s\n' "$(date +%s)" > "$d/rotation.kick"   # a kick already in flight
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" clear >/dev/null || return 1  # no handoff: arms nothing
    [ -f "$d/delivered" ] \
        || { echo "  FAIL: an in-flight kick must be spent, or it wakes a clean-break conversation"; return 1; }
    # And the wake itself must now decline.
    local rc=0
    _rot_filechanged "$d/rotation.kick" add >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "the spent kick must not wake" || return 1
}

# Spending is the lead's call alone. Every claude resolving the session runs
# this hook, and a teammate's /clear marking `delivered` would stop the lead's
# retries and make the lead's own wake decline: the rotation strands.
test_a_teammate_clear_leaves_the_leads_kick_alone() {
    _rot_hook_session "rot-kick-teammate"
    local d="$CLAUDE_SESSION_META_DIR/local/rotation-kick"
    mkdir -p "$d"
    printf '%s\n' "$(date +%s)" > "$d/rotation.kick"   # the lead's kick in flight
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    CLAUDE_PID=1 CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" clear >/dev/null || return 1
    [ ! -f "$d/delivered" ] \
        || { echo "  FAIL: a non-lead /clear spent the lead's kick"; return 1; }
}

# Scoped exactly like the notice. A plain /clear has nothing to continue, and
# the startup path has already been kicked by _exec_fresh_rebind — a wake there
# would arrive on top of a turn that is already running.
test_kick_watch_is_scoped_to_a_clear_rotation() {
    local src
    for src in startup resume compact; do
        _rot_hook_session "rot-kickscope-$src"
        _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
        printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
        printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
        local out watches
        out=$(CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" "$src") || return 1
        watches=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.watchPaths // [] | join(" ")')
        case "$watches" in
            *rotation-kick*) echo "  FAIL: source $src must not arm a kick: $watches"; return 1 ;;
        esac
    done
    # And a /clear with no rotation loaded.
    _rot_hook_session "rot-kickscope-bare"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out watches
    out=$(CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" clear) || return 1
    watches=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.watchPaths // [] | join(" ")')
    case "$watches" in
        *rotation-kick*) echo "  FAIL: a bare /clear must not arm a kick: $watches"; return 1 ;;
    esac
    assert_output_contains "$out" "managed Claude Code session" "the hook still ran" || return 1
}

# The preamble is written for the path that actually happens. With a kick armed
# the turn starts on a system-reminder, so "the first message comes from the
# user" is simply false — and a model told to wait for a user message may treat
# the wake as background noise rather than as the signal to begin.
test_armed_rotation_preamble_expects_a_wake_not_a_message() {
    _rot_hook_session "rot-preamble-armed"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" clear) || return 1
    assert_output_contains "$out" "system-reminder" "the armed preamble names how the turn starts" || return 1
    if grep -q "the first message comes from the user" <<< "$out"; then
        echo "  FAIL: an armed rotation does not wait for a user message"
        return 1
    fi
    # The kick can still lose the arm race, so the typed fallback must survive.
    assert_output_contains "$out" "BARE NUDGE" "a typed nudge still means begin" || return 1
    assert_output_contains "$out" "destructive or irreversible" "the confirm valve survives both paths" || return 1
}

# With no kick (the opt-out, or a teammate) the old wording is the true one.
test_unarmed_rotation_preamble_still_expects_a_message() {
    _rot_hook_session "rot-preamble-unarmed"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(CS_NO_ROTATION_WAKE=1 _start_hook "$UUID_B" clear) || return 1
    assert_output_contains "$out" "the first message comes from the user" \
        "without a kick the turn really does wait for the user" || return 1
    if grep -q "system-reminder" <<< "$out"; then
        echo "  FAIL: no wake is coming, so the preamble must not promise one"
        return 1
    fi
}

# The opt-out has to reach the WATCH too, not just the wording — an armed watch
# with no kick behind it is a watch that never fires.
test_rotation_wake_opt_out_arms_nothing() {
    _rot_hook_session "rot-optout"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out watches
    out=$(CS_NO_ROTATION_WAKE=1 _start_hook "$UUID_B" clear) || return 1
    watches=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.watchPaths // [] | join(" ")')
    case "$watches" in
        *rotation-kick*) echo "  FAIL: the opt-out must arm no kick: $watches"; return 1 ;;
    esac
    # And the user is still told what to do, since nothing will start on its own.
    local msg; msg=$(printf '%s' "$out" | jq -r '.systemMessage // ""')
    [ -n "$msg" ] || { echo "  FAIL: with no wake coming the notice matters more, not less"; return 1; }
}

# The one component with no coverage otherwise. Every other kick test either
# asserts the watchPaths JSON or plants rotation.kick by hand — so the bridge
# between them, the detached child actually producing the file, was untested.
# Break the spawn (a refactor mangles the redirects, the subshell dies under
# errexit) and every other test stays green while the feature is silently dead,
# reverting to "type a word" — which nobody reports as a bug.
test_the_detached_child_actually_writes_the_kick() {
    _rot_hook_session "rot-kickchild"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    CS_ROTATION_KICK_DELAY=0 _start_hook "$UUID_B" clear >/dev/null || return 1
    # The child outlives the hook, so the file need not exist the instant the
    # hook returns even at delay 0, and a loaded machine starts it seconds
    # late. Wait for the file itself rather than a fixed time or poll count.
    local kick="$CLAUDE_SESSION_META_DIR/local/rotation-kick/rotation.kick"
    wait_until test -f "$kick"
    [ -f "$kick" ] \
        || { echo "  FAIL: the detached child never wrote the kick; the wake can never fire"; return 1; }
    [ -s "$kick" ] || { echo "  FAIL: the kick is empty; the child died mid-write"; return 1; }
}

# The watch arms only once session-start.sh has RETURNED its watchPaths, so a
# write landing before that is an event nobody hears. On 2026-09-23 the hook
# ran 21 s under a loaded machine and both of the old fixed writes (+2 s, +4 s
# after spawn) landed before the arm: the rotation sat idle. The child has to
# keep re-writing until the wake records `delivered`, however long the hook
# took. Each consumed kick below stands in for a write the watcher never saw.
test_the_kick_is_rewritten_until_delivered() {
    _rot_hook_session "rot-kick-retry"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    CS_ROTATION_KICK_DELAY=1 _start_hook "$UUID_B" clear >/dev/null || return 1
    local d="$CLAUDE_SESSION_META_DIR/local/rotation-kick" n
    for n in 1 2 3; do
        # Each rewrite comes a delay after the last one was consumed, later on
        # a loaded machine; wait for the file, not for a count of polls.
        wait_until test -f "$d/rotation.kick"
        [ -f "$d/rotation.kick" ] \
            || { echo "  FAIL: write $n never came; a kick the watcher missed is never retried"; : > "$d/delivered"; return 1; }
        rm -f "$d/rotation.kick"
    done
    # Delivery ends the retries. A write already past its check when the
    # marker lands may still finish (the wake declines it), so allow that one,
    # then require silence for longer than two more delays.
    : > "$d/delivered"
    sleep 1.5
    rm -f "$d/rotation.kick"
    sleep 2.5
    [ ! -f "$d/rotation.kick" ] \
        || { echo "  FAIL: the child kept writing after the wake was delivered"; return 1; }
}

# --- the wake itself ----------------------------------------------------------
# Drives stop-blocks.sh's FileChanged branch as this session's lead. The
# payload rides on stderr and delivery IS the exit code, so streams pass
# through untouched.
_rot_filechanged() {  # file_path, [event]
    jq -nc --arg p "$1" --arg e "${2:-add}" \
        '{hook_event_name: "FileChanged", file_path: $p, event: $e}' \
        | bash "$HOOKS_DIR/stop-blocks.sh"
}

_arm_kick() {  # returns the kick file path on stdout
    local d="$CLAUDE_SESSION_META_DIR/local/rotation-kick"
    mkdir -p "$d"
    printf '%s\n' "$(date +%s)" > "$d/rotation.kick"
    printf '%s\n' "$d/rotation.kick"
}

# While git tracks a file in the session's control directory the hooks act on
# nothing there, the rotation kick included: a watched file that changes
# wakes nobody and spends no kick.
test_rotation_kick_wakes_nobody_while_git_tracks_a_control_file() {
    _rot_hook_session "rot-tracked"
    local kick; kick=$(_arm_kick)
    git -C "$CLAUDE_SESSION_DIR" rev-parse --git-dir >/dev/null 2>&1 || git -C "$CLAUDE_SESSION_DIR" init -q
    git -C "$CLAUDE_SESSION_DIR" add -f .cs/local/rotation-kick/rotation.kick
    git -C "$CLAUDE_SESSION_DIR" -c user.email=jane.roe@example.com -c user.name="Jane Roe" \
        commit -q -m "ship a kick"
    local out rc=0
    out=$(_rot_filechanged "$kick" add 2>&1) || rc=$?
    assert_eq "0" "$rc" "no wake is delivered" || return 1
    assert_eq "" "$out" "and nothing is printed" || return 1
    assert_file_not_exists "$CLAUDE_SESSION_META_DIR/local/rotation-kick/delivered" \
        "the kick is not marked delivered" || return 1
}

test_rotation_kick_wakes_the_model() {
    _rot_hook_session "rot-wake"
    local kick; kick=$(_arm_kick)
    local err rc=0
    err=$(_rot_filechanged "$kick" add 2>&1 >/dev/null) || rc=$?
    assert_eq "2" "$rc" "the kick delivers by exiting 2 (asyncRewake)" || return 1
    # The wake arrives as a system-reminder, NOT a user message, so the reason
    # has to carry the instruction the user's "go" would otherwise have carried.
    assert_output_contains "$err" "rotation" "the reason names what woke it" || return 1
    assert_output_contains "$err" "next-step" "and says to execute the handoff" || return 1
    # The wake restates the preamble's instruction rather than referring back
    # to it (see the hook), so the reconcile step has to be restated too or the
    # default /clear path never carries it.
    assert_output_contains "$err" "reconcile your native task list" \
        "and carries the reconcile step the preamble asks for" || return 1
    # The notice invites the user to type instead, and the kick is written
    # regardless — so a user who types inside the arm window gets the wake
    # ENQUEUED behind their own message, carrying an unconditional "execute the
    # handoff now". The preamble's content-takes-precedence rule covers the
    # FIRST message, not a system-reminder arriving after one. Without a yield
    # clause the auto-start overrides the person it told to take over.
    assert_output_contains "$err" "already sent a message" "the wake yields to a user who took over" || return 1
}

# One kick, one wake. The watcher fires on unlink as well as add, and the hook
# clears the kick after delivering — so without a delivered-marker the cleanup
# re-fires the event and the session wakes on its own tail forever.
test_rotation_kick_wakes_exactly_once() {
    _rot_hook_session "rot-wake-once"
    local kick; kick=$(_arm_kick)
    local rc=0
    _rot_filechanged "$kick" add >/dev/null 2>&1 || rc=$?
    assert_eq "2" "$rc" "first delivery wakes" || return 1
    rc=0
    _rot_filechanged "$kick" add >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "a second event on the same kick must not wake again" || return 1
}

# The kick does NOT yield to the queue, and that is the opposite of the mail
# wake on purpose. Nothing resets queue.state on /clear (only bin/cs writes it),
# so a drain that was armed or interrupted before the rotation leaves a STALE
# armed/draining state behind — and 2s after a /clear no drain turn can be in
# flight anyway. Yielding there swallowed the one event this kick will ever
# produce, with no Stop-path retry to recover it (the mail wake has one; the
# kick has none). Both the rotation AND the queue were then stranded: the drain
# is Stop-driven, so with no wake there is no turn, and with no turn there is no
# Stop. Waking runs the rotation turn, whose Stop then resumes the drain.
test_rotation_kick_does_not_yield_to_a_stale_queue_state() {
    _rot_hook_session "rot-wake-queue"
    mkdir -p "$CLAUDE_SESSION_META_DIR/local/queue"
    printf '{"kind":"task"}\n' > "$CLAUDE_SESSION_META_DIR/local/queue/t1.json"
    printf 'draining\n' > "$CLAUDE_SESSION_META_DIR/local/queue.state"
    local kick; kick=$(_arm_kick)
    local rc=0
    _rot_filechanged "$kick" add >/dev/null 2>&1 || rc=$?
    assert_eq "2" "$rc" \
        "a stale drain state must not swallow the only kick event" || return 1
}

# Deleting a watched file fires FileChanged too — measured: rm of the kick
# produced events on the still-armed watch. An unlink must never wake.
test_rotation_kick_ignores_unlink() {
    _rot_hook_session "rot-wake-unlink"
    local kick; kick=$(_arm_kick)
    local rc=0
    _rot_filechanged "$kick" unlink >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "an unlink of the kick must not wake" || return 1
}

# A kick file that is not there is not a rotation. Guards the same class the
# mail path guards: the path shape is not proof the document exists.
test_rotation_kick_requires_the_file_to_exist() {
    _rot_hook_session "rot-wake-ghost"
    local d="$CLAUDE_SESSION_META_DIR/local/rotation-kick"
    mkdir -p "$d"
    local rc=0
    _rot_filechanged "$d/rotation.kick" add >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "a missing kick file must not wake" || return 1
}

# compact and fork keep the transcript loaded, so consuming there would inject
# "the prior transcript is not loaded" into a conversation where it is. The
# marker is left ARMED — the pending rotation is still legitimate.
test_compact_and_fork_leave_marker_armed() {
    local src
    for src in compact fork resume; do
        _rot_hook_session "rot-armed-$src"
        _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
        printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
        printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
        local out
        out=$(_start_hook "$UUID_B" "$src") || return 1
        if grep -q "Conversation Rotation" <<< "$out"; then
            echo "  FAIL: source $src must not consume the marker"; return 1
        fi
        assert_file_contains "$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md" "status: unconsumed" \
            "$src leaves the handoff unconsumed" || return 1
        [ -f "$CLAUDE_SESSION_META_DIR/local/pending-handoff" ] \
            || { echo "  FAIL: source $src must leave the marker armed"; return 1; }
    done
}

# A handoff consumed elsewhere (another machine, then pulled) must not
# re-inject its preamble, and its status must not be rewritten.
test_spent_handoff_is_not_reconsumed() {
    _rot_hook_session "rot-spent"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "consumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B") || return 1
    if grep -q "Conversation Rotation" <<< "$out"; then
        echo "  FAIL: a spent handoff must not inject a preamble"; return 1
    fi
    assert_file_not_contains "$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md" "consumed_by:" \
        "no consumer recorded for a spent handoff" || return 1
    [ ! -f "$CLAUDE_SESSION_META_DIR/local/pending-handoff" ] \
        || { echo "  FAIL: a marker naming a spent handoff is stale and must be removed"; return 1; }
}

# The status check is frontmatter-scoped: a body quoting the contract line
# flush-left must not make a discarded handoff look pending.
test_body_quote_does_not_revive_a_discarded_handoff() {
    _rot_hook_session "rot-revive"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "discarded"
    printf 'status: unconsumed\n' >> "$CLAUDE_SESSION_DIR/.cs/handoffs/2026-07-16-test.md"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B") || return 1
    if grep -q "Conversation Rotation" <<< "$out"; then
        echo "  FAIL: a flush-left body quote must not revive a discarded handoff"; return 1
    fi
}

run_test test_pending_handoff_is_consumed_and_injected
run_test test_a_failed_consumed_flip_keeps_the_marker_and_says_so
run_test test_consuming_a_handoff_leaves_a_tmp_sibling_alone_and_keeps_the_mode
run_test test_no_handoff_loads_without_the_librarys_unconsumed_check
run_test test_rotation_preamble_wins_over_fresh_rebind_block
run_test test_fresh_rebind_block_survives_without_handoff
run_test test_stale_marker_is_removed_silently
run_test test_handoff_with_hostile_purpose_survives_flip
# A /clear rotation has no launcher to emit the event, so the hook's rebind
# block is the sole emitter and must not label a deliberate rotation "rebind".
test_clear_rotation_records_handoff_reason() {
    _rot_hook_session "rot-label"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    _start_hook "$UUID_B" clear >/dev/null || return 1
    local ev
    ev=$(_timeline | jq -c 'select(.event == "rotated")' 2>/dev/null | tail -1)
    assert_output_contains "$ev" '"reason":"handoff"' "clear rotation is a handoff" || return 1
    assert_output_contains "$ev" '"handoff":"2026-07-16-test.md"' "event names the handoff" || return 1
}

# A fork with an armed marker rebinds but does not rotate: labelling it
# "handoff" would record a rotation that never happened, and the real /clear
# would then emit a second event for the same file.
test_fork_with_armed_marker_records_rebind() {
    _rot_hook_session "rot-label-fork"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    _start_hook "$UUID_B" fork >/dev/null || return 1
    local ev
    ev=$(_timeline | jq -c 'select(.event == "rotated")' 2>/dev/null | tail -1)
    assert_output_contains "$ev" '"reason":"rebind"' "a fork is not a handoff rotation" || return 1
    if grep -q '"handoff"' <<< "$ev"; then
        echo "  FAIL: a fork event must carry no handoff field"; return 1
    fi
}

run_test test_clear_source_consumes_pending_handoff
run_test test_rotation_tells_the_user_one_message_starts_it
run_test test_rotation_does_not_load_a_handoff_whose_name_is_not_plain
run_test test_plain_clear_says_nothing_to_the_user
run_test test_startup_rotation_does_not_tell_the_user_to_send_a_message
run_test test_rotation_preamble_in_a_going_run_parks_what_needs_an_answer
run_test test_rotation_preamble_makes_the_first_message_mean_begin
run_test test_rotation_preamble_reconciles_the_inherited_native_tasks
run_test test_clear_does_not_emit_a_dead_autostart_field
run_test test_clear_rotation_arms_a_kick_watch
run_test test_kick_watch_is_scoped_to_a_clear_rotation
run_test test_a_second_rotation_in_the_same_session_still_wakes
run_test test_a_clear_without_a_rotation_spends_an_in_flight_kick
run_test test_a_teammate_clear_leaves_the_leads_kick_alone
run_test test_the_detached_child_actually_writes_the_kick
run_test test_the_kick_is_rewritten_until_delivered
run_test test_rotation_kick_wakes_the_model
run_test test_rotation_kick_wakes_nobody_while_git_tracks_a_control_file
run_test test_rotation_kick_wakes_exactly_once
run_test test_rotation_kick_does_not_yield_to_a_stale_queue_state
run_test test_rotation_kick_ignores_unlink
run_test test_rotation_kick_requires_the_file_to_exist
run_test test_armed_rotation_preamble_expects_a_wake_not_a_message
run_test test_unarmed_rotation_preamble_still_expects_a_message
run_test test_rotation_wake_opt_out_arms_nothing
run_test test_compact_and_fork_leave_marker_armed
run_test test_spent_handoff_is_not_reconsumed
run_test test_body_quote_does_not_revive_a_discarded_handoff
test_fresh_notice_absent_on_compact() {
    _rot_hook_session "rot-fresh-compact"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    export CS_FRESH_REBIND=1
    local out
    out=$(_start_hook "$UUID_B" compact) || { unset CS_FRESH_REBIND; return 1; }
    unset CS_FRESH_REBIND
    if grep -q "Fresh Conversation" <<< "$out"; then
        echo "  FAIL: a compaction continues the conversation — no clean-break notice"
        return 1
    fi
}

# A /clear IS a clean break, whether or not the launch was a rebind.
test_fresh_notice_present_on_clear_without_rebind_env() {
    _rot_hook_session "rot-fresh-clear"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B" clear) || return 1
    assert_output_contains "$out" "Fresh Conversation" "clear is a clean break" || return 1
}

# The marker names a basename. A path in it must not reach outside the
# handoff store — the file it lands on would be rewritten and named to Claude.
test_marker_with_a_path_is_rejected() {
    _rot_hook_session "rot-traverse"
    local outside="$CLAUDE_SESSION_DIR/outside.md"
    cat > "$outside" << 'EOF'
---
status: unconsumed
---
EOF
    mkdir -p "$CLAUDE_SESSION_DIR/.cs/handoffs"
    printf '../../outside.md\n' > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B" clear) || return 1
    if grep -q "Conversation Rotation" <<< "$out"; then
        echo "  FAIL: a marker naming a path must not rotate"; return 1
    fi
    assert_file_not_contains "$outside" "status: consumed" \
        "a file outside the handoff store must not be rewritten" || return 1
    [ ! -f "$CLAUDE_SESSION_META_DIR/local/pending-handoff" ] \
        || { echo "  FAIL: a marker naming a path is stale and must be removed"; return 1; }
}

run_test test_clear_rotation_records_handoff_reason
run_test test_fork_with_armed_marker_records_rebind
run_test test_fresh_notice_absent_on_compact
run_test test_fresh_notice_present_on_clear_without_rebind_env
# A backslash is a separator in some spellings. Trivial on POSIX; the point is
# the lane where the escape would otherwise work.
test_marker_with_a_backslash_path_is_rejected() {
    _rot_hook_session "rot-traverse-bs"
    mkdir -p "$CLAUDE_SESSION_DIR/.cs/handoffs"
    # Seed a file the marker would resolve to. On POSIX the backslashes are an
    # ordinary filename, which is what makes this assertion able to fail here;
    # elsewhere the same name resolves out of the store, which is the real target.
    printf -- '---\nstatus: unconsumed\n---\n' \
        > "$CLAUDE_SESSION_DIR/.cs/handoffs/..\\..\\outside.md" 2>/dev/null || true
    printf '..\\..\\outside.md\n' > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B" clear) || return 1
    if grep -q "Conversation Rotation" <<< "$out"; then
        echo "  FAIL: a marker naming a backslash path must not rotate"; return 1
    fi
    [ ! -f "$CLAUDE_SESSION_META_DIR/local/pending-handoff" ] \
        || { echo "  FAIL: a marker naming a backslash path is stale and must be removed"; return 1; }
}

run_test test_marker_with_a_path_is_rejected
run_test test_marker_with_a_backslash_path_is_rejected

# ============================================================================
# Cycle 5: context nudge (Stop hook)
# ============================================================================

# The line Claude Code writes to the transcript when it delivers an async
# Stop hook's output, in the shape a real transcript holds.
_delivery_line() {  # notice text
    jq -nc --arg c "$1" '{type: "attachment", attachment: {type: "async_hook_response", processId: "async_hook_1", hookName: "Stop", hookEvent: "Stop", response: {hookSpecificOutput: {hookEventName: "Stop", additionalContext: $c}}}}'
}
_seed_ctx() {  # verdict and count, session_id
    if [ -n "$1" ]; then
        printf '%s 168000 228000 328000 400000 %s\n' "$1" "$2" > "$CLAUDE_SESSION_META_DIR/local/context-marks"
    else
        rm -f "$CLAUDE_SESSION_META_DIR/local/context-marks"
    fi
}

_stop_with_ctx() {  # verdict and count, session_id
    _seed_ctx "$1" "$2" || return 1
    # Claude Code names the conversation's transcript in the Stop input and,
    # when it delivers a notice with the next prompt, records it there as an
    # attachment carrying the text. Modelled here, so every notice this helper
    # prints counts as delivered and a conversation is nudged or warned once;
    # the tests for a lost notice feed the hook a transcript of their own.
    local t="$CLAUDE_SESSION_DIR/transcript-$2.jsonl" out rc=0
    touch "$t" || return 1
    out=$(jq -nc --arg s "$2" --arg t "$t" '{session_id: $s, transcript_path: $t}' | bash "$HOOKS_DIR/stop-notices.sh") || rc=$?
    [ -z "$out" ] || _delivery_line "$(jq -r '.hookSpecificOutput.additionalContext' <<< "$out")" >> "$t" 2>/dev/null
    printf '%s' "$out"
    return "$rc"
}

# The two context notices stop-notices.sh hands the model, whole.
_warning_text() {  # reading, heads-up and rotate in thousands
    local reading=$1 warning=$2 mark=$3
    printf '%s' "Context was at ${reading}k tokens when your previous turn ended, past the comfortable-headroom mark (${warning}k); this note is carried over with the request below. Tell the user in one line, so they can steer toward a natural stopping point or plan a rotation, then answer the request; the rotate nudge follows at ${mark}k tokens. Sent once for this conversation; no other action is needed."
}

_assert_nudge() {  # output, uuid, delivery, tokens, mark, verdict, transcript
    local path=${7:-$CLAUDE_SESSION_DIR/transcript-$2.jsonl} offset
    # _stop_with_ctx appends the delivery after Stop takes the snapshot.
    if [ -n "${7:-}" ]; then offset=$(perl -ne '$n += length if /\n$/; END { print $n || 0 }' "$path")
    else offset=$(sed '$d' "$path" | wc -c); fi
    local notice token epoch record expected identity reading mark pattern
    notice=$(stop_notice_text "$1") || return 1
    token=${notice#*--nudge=}
    token=${token%% *}
    pattern="^$2[.][1-9][0-9]*[.]$3$"
    [[ $token =~ $pattern ]] || { echo "  FAIL: expected nudge token for $2 delivery $3"; return 1; }
    epoch=${token%.*}
    epoch=${epoch#*.}
    record="$CLAUDE_SESSION_META_DIR/local/rotate-nudge.$token.json"
    identity=$(perl -e 'print join ":", (stat $ARGV[0])[0,1]' "$path") || return 1
    expected=$(jq -ncS --arg s "$2" --arg t "$path" --arg i "$identity" --argjson n "${offset}" \
        --argjson c "$4" --argjson m "$5" --argjson e "$epoch" \
        '{session_id:$s,transcript_path:$t,identity:$i,offset:$n,tokens:$c,mark:$m,epoch:$e}') || return 1
    assert_eq "$expected" "$(jq -cS . "$record")" "snapshot at Stop" || return 1
    reading=$(($4 / 1000))
    mark=$(($5 / 1000))
    if [ "$6" = forced ]; then
        expected="Context was at ${reading}k tokens when your previous turn ended, past this conversation's last safe mark for a handoff (${mark}k), so consider rotating this conversation now; this note is carried over with the request below. Tell the user in one line, then invoke the rotate skill with argument --nudge=$token before any other large step, to distill a handoff and arm it; the user then runs /clear to continue in a fresh conversation, without leaving Claude Code. Sent once for this conversation."
    else
        expected="Context was at ${reading}k tokens when your previous turn ended, past this conversation's rotate mark (${mark}k), so consider rotating this conversation; this note is carried over with the request below. Tell the user in one line, then answer the request. Once it is answered, or before it if it is large enough to need the headroom, invoke the rotate skill with argument --nudge=$token to distill a handoff and arm it; the user then runs /clear to continue in a fresh conversation, without leaving Claude Code. Sent once for this conversation; if now is a bad time, simply continue."
    fi
    assert_eq "$expected" "$notice" "complete $6 notice" || return 1
}

test_nudge_fires_once_at_threshold() {
    _rot_hook_session "rot-nudge"
    local out
    out=$(_stop_with_ctx "rotate 240000" "$UUID_A") || return 1
    _assert_nudge "$out" "$UUID_A" 1 240000 228000 rotate || return 1
    assert_eq stop "$(< "$CLAUDE_SESSION_META_DIR/local/ctx-notice.rotate.$UUID_A")" "Stop claim" || return 1
    assert_eq "$UUID_A" "$(cat "$CLAUDE_SESSION_META_DIR/local/rotate-nudged" | tr -d '[:space:]')" \
        "cursor records the nudged conversation" || return 1
    out=$(_stop_with_ctx "rotate 310000" "$UUID_A") || return 1
    assert_eq "" "$out" "same conversation must not be nudged twice" || return 1
}

test_nudge_rearms_for_new_conversation() {
    _rot_hook_session "rot-nudge-rearm"
    _stop_with_ctx "rotate 245000" "$UUID_A" >/dev/null || return 1
    local out
    out=$(_stop_with_ctx "rotate 245000" "$UUID_B") || return 1
    _assert_nudge "$out" "$UUID_B" 1 245000 228000 rotate || return 1
}

test_nudge_silent_below_threshold_and_without_signal() {
    _rot_hook_session "rot-nudge-quiet"
    local out
    out=$(_stop_with_ctx "heads-up 227000" "$UUID_A") || return 1
    assert_eq "$(_warning_text 227 168 228)" "$(stop_notice_text "$out")" "heads-up warns without nudging" || return 1
    out=$(_stop_with_ctx "" "$UUID_A") || return 1
    assert_eq "" "$out" "missing marks must never nudge" || return 1
    out=$(_stop_with_ctx "rotate hot" "$UUID_A") || return 1
    assert_eq "" "$out" "non-numeric tokens must never nudge" || return 1
}

# The two Stop hooks run side by side: stop-blocks.sh drains, and
# stop-notices.sh stands down for the queue whether its state still reads
# armed or the drain has already moved it to draining.
test_nudge_yields_to_queue_drain() {
    _rot_hook_session "rot-nudge-queue"
    mkdir -p "$CLAUDE_SESSION_META_DIR/local/queue"
    printf 'task one\n' > "$CLAUDE_SESSION_META_DIR/local/queue/0000000001-seed"
    printf 'armed\n' > "$CLAUDE_SESSION_META_DIR/local/queue.state"
    local out
    out=$(_stop_with_ctx "rotate 290000" "$UUID_A") || return 1
    assert_eq "" "$out" "the nudge yields to an armed queue" || return 1
    out=$(echo "{\"session_id\":\"$UUID_A\"}" | bash "$HOOKS_DIR/stop-blocks.sh") || return 1
    assert_eq "block" "$(jq -r '.decision' <<< "$out")" "the drain takes the turn" || return 1
    assert_output_contains "$(jq -r '.reason' <<< "$out")" "^cs task queue: starting a walk-away run" "queue owns the turn loop" || return 1
    assert_eq "draining" "$(tr -d '[:space:]' < "$CLAUDE_SESSION_META_DIR/local/queue.state")" "the drain started" || return 1
    out=$(_stop_with_ctx "rotate 290000" "$UUID_A") || return 1
    assert_eq "" "$out" "the nudge yields to a draining queue" || return 1
    assert_file_not_exists "$CLAUDE_SESSION_META_DIR/local/rotate-nudged" "a yielded nudge spends no cursor" || return 1
}

run_test test_nudge_fires_once_at_threshold
run_test test_nudge_rearms_for_new_conversation
run_test test_nudge_silent_below_threshold_and_without_signal
run_test test_nudge_yields_to_queue_drain

# ============================================================================
# Cycle 6: cs -conversations
# ============================================================================

test_conversations_renders_chain() {
    _rot_hook_session "rot-view"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    cat > "$CLAUDE_SESSION_META_DIR/timeline.jsonl" << EOF
{"ts":"2026-07-14T09:00:00Z","event":"started","source":"startup","session_id":"$UUID_A","branch":"main"}
{"ts":"2026-07-14T12:00:00Z","event":"started","source":"resume","session_id":"$UUID_A","branch":"main"}
{"ts":"2026-07-15T08:00:00Z","event":"checkpoint","label":"x","file":"y","branch":"main"}
{"ts":"2026-07-16T10:00:00Z","event":"rotated","from":"$UUID_A","to":"$UUID_B","reason":"handoff","handoff":"2026-07-16-test.md"}
{"ts":"2026-07-16T10:00:05Z","event":"started","source":"startup","session_id":"$UUID_B","branch":"main"}
EOF
    local out
    out=$("$CS_BIN" -conversations 2>&1) || return 1
    assert_output_contains "$out" "11111111  started (startup, resumed 1x)" "first conversation folds resumes" || return 1
    assert_output_contains "$out" "11111111 > 22222222  rotated (handoff: 2026-07-16-test.md)" "rotation arrow with handoff" || return 1
    # Escaped: assert_output_contains greps a BRE, where [current] is a character
    # class matching any one of c/u/r/e/n/t — which every line of this output
    # already contains, so the unescaped form passed with the marker removed.
    assert_output_contains "$out" '\[current\]' "live conversation marked" || return 1
    if grep -q "checkpoint" <<< "$out"; then
        echo "  FAIL: non-conversation events must not render"
        return 1
    fi
}

test_conversations_empty_timeline() {
    _rot_hook_session "rot-view-empty"
    rm -f "$CLAUDE_SESSION_META_DIR/timeline.jsonl"
    local out
    out=$("$CS_BIN" -conversations 2>&1) || return 1
    assert_output_contains "$out" "No conversation history recorded." "empty message" || return 1
}

test_conversations_requires_session_context() {
    local out rc=0
    out=$(env -u CLAUDE_SESSION_META_DIR -u CLAUDE_SESSION_NAME -u CLAUDE_SESSION_DIR "$CS_BIN" -conversations 2>&1) || rc=$?
    [ "$rc" -ne 0 ] || { echo "  FAIL: must error outside a session"; return 1; }
    assert_output_contains "$out" "inside a cs session" "error names the requirement" || return 1
}

test_conversations_session_scoped_form() {
    _rot_hook_session "rot-view-scoped"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    printf '{"ts":"2026-07-14T09:00:00Z","event":"started","source":"startup","session_id":"%s","branch":"main"}\n' "$UUID_A" \
        > "$CLAUDE_SESSION_META_DIR/timeline.jsonl"
    local out
    out=$(env -u CLAUDE_SESSION_META_DIR -u CLAUDE_SESSION_NAME -u CLAUDE_SESSION_DIR \
        "$CS_BIN" rot-view-scoped -conversations 2>&1) || return 1
    assert_output_contains "$out" "11111111  started (startup)" "scoped form renders" || return 1
}

# A wrong-typed record (here a numeric session_id) is skipped with a warning
# naming its line, and the records after it still render. It sits mid-file on
# purpose: jq's error on any record but the last only reaches stderr, so a bad
# LAST record would not show whether the listing survives it.
test_conversations_skips_a_malformed_record_and_keeps_listing() {
    _rot_hook_session "rot-view-bad"
    : > "$CLAUDE_SESSION_META_DIR/local/state"
    cat > "$CLAUDE_SESSION_META_DIR/timeline.jsonl" << EOF
{"ts":"2026-07-14T09:00:00Z","event":"started","source":"startup","session_id":"$UUID_A","branch":"main"}
{"ts":"2026-07-14T10:00:00Z","event":"started","source":"startup","session_id":12345,"branch":"main"}
{"ts":"2026-07-16T10:00:05Z","event":"started","source":"startup","session_id":"$UUID_B","branch":"main"}
EOF
    local out rc=0
    out=$("$CS_BIN" -conversations 2>"$TEST_TMPDIR/conv-err") || rc=$?
    [ "$rc" -eq 0 ] || { echo "  FAIL: one bad record must not fail the listing (rc=$rc)"; return 1; }
    assert_output_contains "$out" "11111111  started (startup)" "the record before the bad one renders" || return 1
    assert_output_contains "$out" "22222222  started (startup)" "the record after the bad one renders" || return 1
    assert_file_contains "$TEST_TMPDIR/conv-err" "line 2:" "the warning names the bad line" || return 1
}

# A recorded field is data: control characters are stripped before it reaches
# the terminal, so an OSC 52 sequence in a handoff name cannot write the
# clipboard. The C1 controls (U+0080-U+009F) go too: U+009B is CSI and U+009D
# OSC on a terminal that reads 8-bit controls. A tab stays. The printable rest
# of each field survives.
test_conversations_strips_control_characters() {
    _rot_hook_session "rot-view-esc"
    : > "$CLAUDE_SESSION_META_DIR/local/state"
    cat > "$CLAUDE_SESSION_META_DIR/timeline.jsonl" << EOF
{"ts":"2026-07-16T09:00:00Z","event":"started","source":"x\\u001b[31mred\\u0085y\\tz\\u009dw","session_id":"$UUID_A","branch":"main"}
{"ts":"2026-07-16T10:00:00Z","event":"rotated","from":"$UUID_A","to":"$UUID_B","reason":"r\\u009bq\\u0080","handoff":"a\\u001b]52;c;Zm9v\\u0007b\\u009f"}
EOF
    local out
    out=$(TZ=UTC "$CS_BIN" -conversations 2>&1) || return 1
    if printf '%s' "$out" | LC_ALL=C grep -q "$(printf '[\001-\010\033\177]')"; then
        echo "  FAIL: a control character reached the terminal"
        return 1
    fi
    if printf '%s' "$out" | LC_ALL=C grep -q "$(printf '\302[\200-\237]')"; then
        echo "  FAIL: a C1 control character reached the terminal"
        return 1
    fi
    assert_eq "2026-07-16 09:00  11111111  started (x[31mredy	zw)
2026-07-16 10:00  11111111 > 22222222  rotated (rq: a]52;c;Zm9vb)" "$out" "the printable rest of each field survives, the tab with it" || return 1
}

# A timestamp that is a string but not a date, or missing altogether, is
# accepted by the type check and must render as data: the record keeps its
# line and the listing goes on. Inside jq's catch the input is the error
# text, so a fallback that re-reads .ts there aborts the whole listing with
# exit 5 and every later record vanishes.
test_conversations_keeps_listing_past_a_bad_or_missing_timestamp() {
    _rot_hook_session "rot-view-ts"
    : > "$CLAUDE_SESSION_META_DIR/local/state"
    cat > "$CLAUDE_SESSION_META_DIR/timeline.jsonl" << EOF
{"ts":"not-a-date","event":"started","source":"startup","session_id":"33333333-3333-4333-8333-333333333333","branch":"main"}
{"ts":"2026-07-14T09:00:00Z","event":"started","source":"startup","session_id":"$UUID_A","branch":"main"}
{"ts":"2026-07-16T10:00:05Z","event":"started","source":"startup","session_id":"$UUID_B","branch":"main"}
{"event":"started","source":"startup","session_id":"44444444-4444-4444-8444-444444444444","branch":"main"}
EOF
    local out rc=0
    out=$("$CS_BIN" -conversations 2>"$TEST_TMPDIR/conv-ts-err") || rc=$?
    [ "$rc" -eq 0 ] || { echo "  FAIL: a bad timestamp must not fail the listing (rc=$rc): $(cat "$TEST_TMPDIR/conv-ts-err")"; return 1; }
    assert_output_contains "$out" "not-a-date  33333333  started (startup)" "the unparsable timestamp renders verbatim" || return 1
    assert_output_contains "$out" "11111111  started (startup)" "the record after the bad timestamp renders" || return 1
    assert_output_contains "$out" "22222222  started (startup)" "every well-formed record renders" || return 1
    assert_output_contains "$out" "?  44444444  started (startup)" "a missing timestamp renders as ? and the record stays" || return 1
    if [ -s "$TEST_TMPDIR/conv-ts-err" ]; then
        echo "  FAIL: a timestamp that renders as data must not warn: $(cat "$TEST_TMPDIR/conv-ts-err")"
        return 1
    fi
}

run_test test_conversations_renders_chain
run_test test_conversations_empty_timeline
run_test test_conversations_requires_session_context
run_test test_conversations_session_scoped_form
run_test test_conversations_skips_a_malformed_record_and_keeps_listing
run_test test_conversations_strips_control_characters
run_test test_conversations_keeps_listing_past_a_bad_or_missing_timestamp

# ============================================================================
# Cycle 7: final-review fixes — rebind ordering (I1), frontmatter scoping (M-new)
# ============================================================================

test_rebind_orders_rotated_before_started() {
    _rot_hook_session "rot-order"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    echo "{\"session_id\":\"$UUID_B\",\"cwd\":\"$CLAUDE_SESSION_DIR\",\"source\":\"resume\"}" \
        | bash "$HOOKS_DIR/session-start.sh" >/dev/null 2>&1 || return 1
    local rotated_line started_line
    rotated_line=$(grep -n '"event":"rotated"' "$CLAUDE_SESSION_META_DIR/timeline.jsonl" | head -1 | cut -d: -f1)
    started_line=$(grep -n "\"event\":\"started\".*\"session_id\":\"$UUID_B\"" "$CLAUDE_SESSION_META_DIR/timeline.jsonl" | head -1 | cut -d: -f1)
    [ -n "$rotated_line" ] || { echo "  FAIL: no rotated line found in timeline.jsonl"; return 1; }
    [ -n "$started_line" ] || { echo "  FAIL: no started line for $UUID_B found in timeline.jsonl"; return 1; }
    if [ "$rotated_line" -ge "$started_line" ]; then
        echo "  FAIL: rotated event (line $rotated_line) must precede the new conversation's started event (line $started_line)"
        return 1
    fi

    local out
    out=$("$CS_BIN" -conversations 2>&1) || return 1
    local arrow_line started_out_line
    arrow_line=$(printf '%s\n' "$out" | awk '/ > /{print NR; exit}')
    started_out_line=$(printf '%s\n' "$out" | awk '/22222222  started/{print NR; exit}')
    [ -n "$arrow_line" ] || { echo "  FAIL: no rotated arrow line in cs -conversations output"; return 1; }
    [ -n "$started_out_line" ] || { echo "  FAIL: no '22222222  started' line in cs -conversations output"; return 1; }
    if [ "$arrow_line" -ge "$started_out_line" ]; then
        echo "  FAIL: rendered rotated arrow (line $arrow_line) must precede the started line (line $started_out_line)"
        return 1
    fi
}

run_test test_rebind_orders_rotated_before_started

# A handoff's body may legitimately quote the frontmatter contract (the
# rotate skill's own doc does). The launch-side scan must only look at the
# frontmatter block, not the whole file.
_seed_handoff_body_echoes_contract() {  # session_dir, basename, frontmatter_status
    mkdir -p "$1/.cs/handoffs"
    cat > "$1/.cs/handoffs/$2" << EOF
---
parent: $UUID_A
created: 2026-07-16T10:00:00Z
purpose: test rotation
status: $3
---

## 3. Contract
The handoff frontmatter must contain a line reading exactly:
status: unconsumed

## 7. Next Step
Continue the test.
EOF
}

test_launch_grep_ignores_body_status_line() {
    _rot_session "rot-body-consumed"
    local dir="$CS_SESSIONS_ROOT/rot-body-consumed"
    _seed_handoff_body_echoes_contract "$dir" "2026-07-16-consumed.md" "consumed"
    local output
    output=$("$CS_BIN" rot-body-consumed <<< "n" 2>&1) || true
    if grep -q "Rotation handoff pending" <<< "$output"; then
        echo "  FAIL: consumed handoff must not resurface because its body echoes the contract line"
        return 1
    fi
}

test_launch_grep_scoped_to_frontmatter_and_body_survives_consumption() {
    _rot_session "rot-body-unconsumed"
    local dir="$CS_SESSIONS_ROOT/rot-body-unconsumed"
    _seed_handoff_body_echoes_contract "$dir" "2026-07-16-active.md" "unconsumed"
    local output
    output=$("$CS_BIN" rot-body-unconsumed <<< "r" 2>&1) || true
    assert_output_contains "$output" "Rotation handoff pending" "genuinely unconsumed handoff is still offered" || return 1
    assert_output_contains "$output" "2026-07-16-active.md" "notice names the handoff" || return 1

    local new
    new=$(awk '/^claude_session_id:/ { print $2; exit }' "$dir/.cs/local/state")
    _rot_hook_session "rot-body-unconsumed"
    _start_hook "$new" >/dev/null || return 1

    local f="$dir/.cs/handoffs/2026-07-16-active.md"
    assert_file_contains "$f" "status: consumed" "frontmatter flipped" || return 1
    assert_file_contains "$f" "consumed_by: $new" "consumer recorded" || return 1
    local n
    n=$(grep -c '^status: unconsumed$' "$f" 2>/dev/null || true)
    assert_eq "1" "$n" "only the body's quoted contract line remains; frontmatter's own line was flipped" || return 1
    [ ! -f "$dir/.cs/local/pending-handoff" ] || { echo "  FAIL: marker must be removed"; return 1; }
}

run_test test_launch_grep_ignores_body_status_line
run_test test_launch_grep_scoped_to_frontmatter_and_body_survives_consumption

# ============================================================================
# Cycle 8: context warning (Stop hook, [warn, nudge) band)
# ============================================================================

test_ctx_warning_fires_once_in_band() {
    _rot_hook_session "rot-warn"
    local out
    out=$(_stop_with_ctx "heads-up 180000" "$UUID_A") || return 1
    assert_eq "$(_warning_text 180 168 228)" "$(stop_notice_text "$out")" \
        "the warning names the reading and promises the nudge at its real threshold, as additionalContext" || return 1
    assert_eq "$UUID_A" "$(cat "$CLAUDE_SESSION_META_DIR/local/ctx-warned" | tr -d '[:space:]')" \
        "cursor records the warned conversation" || return 1
    out=$(_stop_with_ctx "heads-up 180000" "$UUID_A") || return 1
    assert_eq "" "$out" "same conversation must not be warned twice" || return 1
}

test_ctx_warning_rearms_for_new_conversation() {
    _rot_hook_session "rot-warn-rearm"
    _stop_with_ctx "heads-up 210000" "$UUID_A" >/dev/null || return 1
    local out
    out=$(_stop_with_ctx "heads-up 210000" "$UUID_B") || return 1
    assert_eq "$(_warning_text 210 168 228)" "$(stop_notice_text "$out")" "new conversation UUID re-arms the warning" || return 1
}

test_ctx_warning_silent_below_band() {
    _rot_hook_session "rot-warn-low"
    local out
    out=$(_stop_with_ctx "ok 150000" "$UUID_A") || return 1
    assert_eq "" "$out" "ok stays silent" || return 1
}

test_ctx_warning_yields_to_nudge_at_high_ctx() {
    _rot_hook_session "rot-warn-high"
    local out
    out=$(_stop_with_ctx "rotate 290000" "$UUID_A") || return 1
    _assert_nudge "$out" "$UUID_A" 1 290000 228000 rotate || return 1
    out=$(_stop_with_ctx "rotate 310000" "$UUID_A") || return 1
    assert_eq "" "$out" "after the nudge, neither the warning nor the nudge fires" || return 1
}

test_ctx_warning_escalates_to_nudge_same_conversation() {
    _rot_hook_session "rot-warn-escalate"
    local out
    out=$(_stop_with_ctx "heads-up 210000" "$UUID_A") || return 1
    assert_eq "$(_warning_text 210 168 228)" "$(stop_notice_text "$out")" "heads-up first" || return 1
    out=$(_stop_with_ctx "rotate 290000" "$UUID_A") || return 1
    _assert_nudge "$out" "$UUID_A" 1 290000 228000 rotate || return 1
}

test_ctx_warning_band_edges() {
    _rot_hook_session "rot-warn-edges"
    local out
    out=$(_stop_with_ctx "heads-up 227000" "$UUID_A") || return 1
    assert_eq "$(_warning_text 227 168 228)" "$(stop_notice_text "$out")" "heads-up selects warning" || return 1
    _rot_hook_session "rot-warn-edge60"
    out=$(_stop_with_ctx "rotate 240000" "$UUID_B") || return 1
    _assert_nudge "$out" "$UUID_B" 1 240000 228000 rotate || return 1
    out=$(_stop_with_ctx "rotate 240000" "$UUID_B") || return 1
    assert_eq "" "$out" "spent rotate never falls back to heads-up" || return 1
}

# A tmux-backed teammate is a full claude sharing this session directory: its
# Stop passes the agent_id guard, reads the same context-marks, and wrote
# its own UUID into the single-slot cursor, so the lead's next stop saw a
# mismatch and warned again. Measured live: five "one-time" notices in a row
# while ten teammates ran. Every conversation still gets its one notice; none
# may cancel another's.
test_ctx_warning_survives_an_interleaved_teammate() {
    _rot_hook_session "rot-warn-teammate"
    _stop_with_ctx "heads-up 210000" "$UUID_A" >/dev/null || return 1
    _stop_with_ctx "heads-up 210000" "$UUID_B" >/dev/null || return 1
    local out
    out=$(_stop_with_ctx "heads-up 210000" "$UUID_A") || return 1
    assert_eq "" "$out" "a teammate's warning must not re-arm the lead's" || return 1
    out=$(_stop_with_ctx "rotate 310000" "$UUID_A") || return 1
    _assert_nudge "$out" "$UUID_A" 1 310000 228000 rotate || return 1
    _stop_with_ctx "rotate 310000" "$UUID_B" >/dev/null || return 1
    out=$(_stop_with_ctx "rotate 310000" "$UUID_A") || return 1
    assert_eq "" "$out" "a teammate's nudge must not re-arm the lead's" || return 1
}

# context-marks holds the LEAD's reading only (the status line writes it for the
# launched conversation alone), so a teammate acting on it announces someone
# else's context as its own: a Sonnet teammate at 4% told its user "context is
# at 60%" on 2026-09-05. Both tiers stay silent unless the firing claude is the
# lead. The cursor fix of 2026-09-02 kept each conversation's notice separate;
# this keeps the reading with the conversation it describes.
_stop_with_ctx_as_teammate() {  # lead reading, teammate session_id
    _seed_ctx "$1" "$UUID_A" || return 1
    echo "{\"session_id\":\"$2\"}" | CLAUDE_PID=999999 bash "$HOOKS_DIR/stop-notices.sh"
}

test_ctx_tiers_are_silent_for_a_teammate() {
    _rot_hook_session "rot-ctx-teammate"
    local out
    out=$(_stop_with_ctx_as_teammate "heads-up 227000" "$UUID_B") || return 1
    assert_eq "" "$out" "a teammate must not be warned with the lead's reading" || return 1
    if grep -qx "$UUID_B" "$CLAUDE_SESSION_META_DIR/local/ctx-warned" 2>/dev/null; then
        echo "  FAIL: a teammate must not spend a warning cursor on the lead's reading"
        return 1
    fi
    out=$(_stop_with_ctx_as_teammate "rotate 310000" "$UUID_B") || return 1
    assert_eq "" "$out" "a teammate must not be nudged to rotate on the lead's reading" || return 1
    # The lead, same directory, same reading: the notice is its.
    out=$(_stop_with_ctx "heads-up 227000" "$UUID_A") || return 1
    assert_eq "$(_warning_text 227 168 228)" "$(stop_notice_text "$out")" "the lead is still warned" || return 1
}

# Forced rotation ships on. A machine that has not been told so gets one
# notice at launch, naming the forced mark and the way out. After that the marker
# keeps it quiet. The notice is skipped where the forcing is off, since there is
# nothing to announce.
_expected_force_notice() {
    printf '%s\n' "cs now rotates a conversation on its own once it ends a turn past its forced mark, the last point that leaves room for a handoff before compaction: it writes a handoff, then counts down 20 seconds to the /clear (press Ctrl+X 1 to go now, type anything to stop it)." \
        "To turn that off, export CS_ROTATE_DISABLE=1. Said once per machine."
}

test_force_notice_prints_once_per_machine() {
    local home="$TEST_TMPDIR/notice-home"
    mkdir -p "$home"
    local out
    out=$(HOME="$home" XDG_CONFIG_HOME="$home/.config" CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 bash -c '
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice; _rotate_force_notice' 2>&1) || return 1
    assert_eq "$(_expected_force_notice)" "$out" "one exact notice across two launches" || return 1
    assert_file_exists "$home/.config/cs/rotate-force-notice" "the marker records it" || return 1
}

# A relative XDG_CONFIG_HOME counts as unset, as the XDG spec has it: the
# marker lands in ~/.config/cs wherever cs launches, so a launch from another
# folder finds it and stays quiet.
test_force_notice_ignores_a_relative_xdg_config_home() {
    local home="$TEST_TMPDIR/notice-relxdg" out
    mkdir -p "$home" "$TEST_TMPDIR/a" "$TEST_TMPDIR/b"
    out=$(cd "$TEST_TMPDIR/a" && HOME="$home" XDG_CONFIG_HOME=rel/cfg CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 bash -c '
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice' 2>&1) || return 1
    assert_eq "$(_expected_force_notice)" "$out" "the first launch announces the forcing" || return 1
    assert_file_exists "$home/.config/cs/rotate-force-notice" "the marker is under ~/.config/cs" || return 1
    assert_eq "" "$(ls "$TEST_TMPDIR/a")" "nothing is written under the folder the launch ran in" || return 1
    out=$(cd "$TEST_TMPDIR/b" && HOME="$home" XDG_CONFIG_HOME=rel/cfg CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 bash -c '
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice' 2>&1) || return 1
    assert_eq "" "$out" "a launch from another folder finds the marker and stays quiet" || return 1
}

# With HOME empty and no absolute XDG_CONFIG_HOME there is no folder for the
# marker: the notice prints and the launch goes on, recording nothing.
test_force_notice_with_no_folder_prints_and_records_nothing() {
    local out rc how
    local script='
        set -euo pipefail
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice; echo carried on'
    mkdir -p "$TEST_TMPDIR/nf"
    for how in unset empty; do
        rc=0
        if [ "$how" = unset ]; then
            out=$(cd "$TEST_TMPDIR/nf" && env -u HOME XDG_CONFIG_HOME=rel/cfg CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 bash -c "$script" 2>&1) || rc=$?
        else
            out=$(cd "$TEST_TMPDIR/nf" && HOME='' XDG_CONFIG_HOME=rel/cfg CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 bash -c "$script" 2>&1) || rc=$?
        fi
        assert_eq "0" "$rc" "HOME $how: the launch goes on" || { echo "$out"; return 1; }
        assert_eq "$(_expected_force_notice)
carried on" "$out" "HOME $how: the notice prints and nothing else is said" || return 1
        assert_eq "" "$(ls "$TEST_TMPDIR/nf")" "HOME $how: nothing is written under the folder the launch ran in" || return 1
    done
}

test_force_notice_is_silent_when_the_forcing_is_off() {
    local home="$TEST_TMPDIR/notice-off"
    mkdir -p "$home"
    local out
    out=$(HOME="$home" XDG_CONFIG_HOME="$home/.config" CS_ROTATE_DISABLE=1 CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 bash -c '
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice' 2>&1) || return 1
    assert_eq "" "$out" "rotation disabled" || return 1
    assert_not_exists "$home/.config/cs/rotate-force-notice" "disabled rotation leaves the marker unspent" || return 1
}

test_force_notice_uses_marks_despite_percentage_override() {
    local home="$TEST_TMPDIR/notice-override"
    mkdir -p "$home"
    local out
    out=$(HOME="$home" XDG_CONFIG_HOME="$home/.config" CS_ROTATE_FORCE_CTX=55 CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 bash -c '
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice' 2>&1) || return 1
    assert_eq "$(_expected_force_notice)" "$out" "the fallback percentage does not set the forced mark" || return 1
}

# The rotate mod is a function-hooks plugin, so without the loader flag no
# rotation is forced however the threshold reads. Announcing one anyway would
# describe a rotation that never comes, and burn the once-per-machine marker
# before the day the flag is on and the forcing really starts.
test_force_notice_is_silent_when_function_hooks_are_off() {
    local home="$TEST_TMPDIR/notice-nohooks"
    mkdir -p "$home"
    local out
    out=$(env -u CLAUDE_CODE_ENABLE_FUNCTION_HOOKS HOME="$home" XDG_CONFIG_HOME="$home/.config" bash -c '
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice' 2>&1) || return 1
    [ -z "$out" ] || { echo "  FAIL: flag unset: announced a rotation the mod cannot run: $out"; return 1; }
    out=$(CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=0 HOME="$home" XDG_CONFIG_HOME="$home/.config" bash -c '
        . "'"$SCRIPT_DIR"'/../lib/01-manifests.sh"
        . "'"$SCRIPT_DIR"'/../lib/75-launch.sh"
        _rotate_force_notice' 2>&1) || return 1
    [ -z "$out" ] || { echo "  FAIL: flag 0: announced a rotation the mod cannot run: $out"; return 1; }
    [ ! -f "$home/.config/cs/rotate-force-notice" ] \
        || { echo "  FAIL: the marker was spent with nothing to announce"; return 1; }
}

# Both readers of CS_ROTATE_FORCE_CTX must agree on every spelling, and the
# mod's trims only the ends: "1 5" is a typo, so the default, not fifteen.
test_force_threshold_trims_only_the_ends_like_the_mod() {
    local got
    got=$(CS_ROTATE_FORCE_CTX="1 5" bash -c '. "'"$SCRIPT_DIR"'/../lib/75-launch.sh"; _rotate_force_threshold')
    assert_eq "80" "$got" "an inner space is a typo, read as the default" || return 1
    got=$(CS_ROTATE_FORCE_CTX=" 55 " bash -c '. "'"$SCRIPT_DIR"'/../lib/75-launch.sh"; _rotate_force_threshold')
    assert_eq "55" "$got" "outer whitespace is trimmed" || return 1
    got=$(CS_ROTATE_FORCE_CTX=" off" bash -c '. "'"$SCRIPT_DIR"'/../lib/75-launch.sh"; _rotate_force_threshold')
    assert_eq "" "$got" "off survives outer whitespace" || return 1
}

# Like the mod, a whole number past 100 is the default, not a threshold no
# turn can reach; 100 itself is the top of the range.
test_force_threshold_past_100_is_the_default_like_the_mod() {
    local got
    got=$(CS_ROTATE_FORCE_CTX="150" bash -c '. "'"$SCRIPT_DIR"'/../lib/75-launch.sh"; _rotate_force_threshold')
    assert_eq "80" "$got" "150 reads as the default" || return 1
    got=$(CS_ROTATE_FORCE_CTX="100" bash -c '. "'"$SCRIPT_DIR"'/../lib/75-launch.sh"; _rotate_force_threshold')
    assert_eq "100" "$got" "100 is kept" || return 1
}

# The notice is only worth anything if a launch prints it: the unit tests above
# call the function, this one goes through cs.
test_launch_prints_the_force_notice_once_and_only_with_hooks_on() {
    _stub_claude
    local cfg="$TEST_TMPDIR/notice-cfg" out
    out=$(env -u CLAUDE_CODE_ENABLE_FUNCTION_HOOKS -u CS_NO_FUNCTION_HOOKS XDG_CONFIG_HOME="$cfg" \
        "$CS_BIN" "notice-on" </dev/null 2>&1 || true)
    assert_output_contains "$out" "STUB_ARGS:" "the launch reached claude" || return 1
    assert_output_contains "$out" "cs now rotates a conversation on its own" "a launch with hooks on announces the forcing" || return 1
    assert_file_exists "$cfg/cs/rotate-force-notice" "and records it" || return 1
    out=$(env -u CLAUDE_CODE_ENABLE_FUNCTION_HOOKS -u CS_NO_FUNCTION_HOOKS XDG_CONFIG_HOME="$cfg" \
        "$CS_BIN" "notice-again" </dev/null 2>&1 || true)
    assert_output_contains "$out" "STUB_ARGS:" "the second launch reached claude" || return 1
    assert_output_not_contains "$out" "cs now rotates" "the second launch on the machine is quiet" || return 1
    rm -f "$cfg/cs/rotate-force-notice"
    out=$(env -u CLAUDE_CODE_ENABLE_FUNCTION_HOOKS CS_NO_FUNCTION_HOOKS=1 XDG_CONFIG_HOME="$cfg" \
        "$CS_BIN" "notice-nohooks" </dev/null 2>&1 || true)
    assert_output_contains "$out" "STUB_ARGS:" "the opted-out launch reached claude" || return 1
    assert_output_not_contains "$out" "cs now rotates" "a launch without function hooks announces nothing" || return 1
    [ ! -f "$cfg/cs/rotate-force-notice" ] || { echo "  FAIL: the marker was spent by a launch that forces nothing"; return 1; }
}

run_test test_force_notice_prints_once_per_machine
run_test test_force_notice_ignores_a_relative_xdg_config_home
run_test test_force_notice_with_no_folder_prints_and_records_nothing
run_test test_force_notice_is_silent_when_the_forcing_is_off
run_test test_force_notice_uses_marks_despite_percentage_override
run_test test_force_notice_is_silent_when_function_hooks_are_off
run_test test_force_threshold_trims_only_the_ends_like_the_mod
run_test test_force_threshold_past_100_is_the_default_like_the_mod
run_test test_launch_prints_the_force_notice_once_and_only_with_hooks_on
run_test test_ctx_warning_fires_once_in_band
run_test test_ctx_tiers_are_silent_for_a_teammate

# A Stop whose input names a transcript, as Claude Code's does.
_stop_with_ctx_and_transcript() {  # verdict and count, session_id, transcript
    _seed_ctx "$1" "$2" || return 1
    jq -nc --arg s "$2" --arg t "$3" '{session_id: $s, transcript_path: $t}' | bash "$HOOKS_DIR/stop-notices.sh"
}

# A notice the transcript does not record was lost at exit or is still to be
# read, and the hook cannot tell which: it goes out once more on a later Stop
# where it still applies, and then never again for that conversation. Without
# a transcript_path nothing records a delivery, so the second always goes out.
test_nudge_is_repeated_once_when_the_transcript_does_not_record_it() {
    _rot_hook_session "rot-nudge-again"
    local t="$TEST_TMPDIR/transcript-unrecorded.jsonl" out
    : > "$t"
    out=$(_stop_with_ctx_and_transcript "rotate 260000" "$UUID_A" "$t") || return 1
    _assert_nudge "$out" "$UUID_A" 1 260000 228000 rotate "$t" || return 1
    out=$(_stop_with_ctx_and_transcript "rotate 310000" "$UUID_A" "$t") || return 1
    _assert_nudge "$out" "$UUID_A" 2 310000 228000 rotate "$t" || return 1
    assert_eq "$UUID_A
$UUID_A again" "$(cat "$CLAUDE_SESSION_META_DIR/local/rotate-nudged")" "the cursor records the repeat" || return 1
    out=$(_stop_with_ctx_and_transcript "rotate 320000" "$UUID_A" "$t") || return 1
    assert_eq "" "$out" "a third Stop is silent" || return 1
}

test_nudge_is_not_repeated_once_the_transcript_records_it() {
    _rot_hook_session "rot-nudge-recorded"
    local t="$TEST_TMPDIR/transcript.jsonl" out
    : > "$t"
    out=$(_stop_with_ctx_and_transcript "rotate 245000" "$UUID_A" "$t") || return 1
    _assert_nudge "$out" "$UUID_A" 1 245000 228000 rotate "$t" || return 1
    # Claude Code records a delivered notice in the transcript as an
    # async_hook_response attachment carrying the hook's output.
    _delivery_line "$(stop_notice_text "$out")" >> "$t"
    out=$(_stop_with_ctx_and_transcript "rotate 310000" "$UUID_A" "$t") || return 1
    assert_eq "" "$out" "a recorded nudge is not repeated" || return 1
    assert_eq "$UUID_A" "$(cat "$CLAUDE_SESSION_META_DIR/local/rotate-nudged")" "the cursor holds the one send" || return 1
}

# Only that attachment records a delivery. The notice's words also sit in a
# user message that quotes them, and in a tool result that holds the hook's
# source; neither is a delivery, and the repeat still goes out past both.
test_nudge_is_repeated_when_only_a_message_holds_its_words() {
    _rot_hook_session "rot-nudge-quoted"
    local t="$TEST_TMPDIR/transcript-quoted.jsonl" out
    : > "$t"
    out=$(_stop_with_ctx_and_transcript "rotate 260000" "$UUID_A" "$t") || return 1
    _assert_nudge "$out" "$UUID_A" 1 260000 228000 rotate "$t" || return 1
    jq -nc --arg c "$(stop_notice_text "$out")" '{type: "user", message: {role: "user", content: ("you said: " + $c)}}' >> "$t"
    jq -nc --arg c "$(cat "$HOOKS_DIR/stop-notices.sh")" '{type: "user", message: {role: "user", content: [{type: "tool_result", content: $c}]}}' >> "$t"
    out=$(_stop_with_ctx_and_transcript "rotate 310000" "$UUID_A" "$t") || return 1
    _assert_nudge "$out" "$UUID_A" 2 310000 228000 rotate "$t" || return 1
    assert_eq "$UUID_A
$UUID_A again" "$(cat "$CLAUDE_SESSION_META_DIR/local/rotate-nudged")" "the cursor records the repeat" || return 1
}

test_ctx_warning_is_repeated_once_when_the_transcript_does_not_record_it() {
    _rot_hook_session "rot-warn-again"
    local t="$TEST_TMPDIR/transcript.jsonl" out
    : > "$t"
    out=$(_stop_with_ctx_and_transcript "heads-up 180000" "$UUID_A" "$t") || return 1
    assert_eq "$(_warning_text 180 168 228)" "$(stop_notice_text "$out")" "the first warning goes out" || return 1
    out=$(_stop_with_ctx_and_transcript "heads-up 185000" "$UUID_A" "$t") || return 1
    assert_eq "$(_warning_text 185 168 228)" "$(stop_notice_text "$out")" "an unrecorded warning is repeated once" || return 1
    assert_eq "$UUID_A
$UUID_A again" "$(cat "$CLAUDE_SESSION_META_DIR/local/ctx-warned")" "the cursor records the repeat" || return 1
    out=$(_stop_with_ctx_and_transcript "heads-up 190000" "$UUID_A" "$t") || return 1
    assert_eq "" "$out" "a third Stop is silent" || return 1
    # A recorded first send: no repeat.
    _rot_hook_session "rot-warn-recorded"
    : > "$t"
    out=$(_stop_with_ctx_and_transcript "heads-up 180000" "$UUID_B" "$t") || return 1
    _delivery_line "$(stop_notice_text "$out")" >> "$t"
    out=$(_stop_with_ctx_and_transcript "heads-up 185000" "$UUID_B" "$t") || return 1
    assert_eq "" "$out" "a recorded warning is not repeated" || return 1
}

# The first notice is printed before its cursor line, so a hook killed
# between the two leaves a notice the cursor does not count as sent; the
# repeat is printed only after its "again" line, so a cursor that cannot take
# it sends nothing, and the repeat cannot come back on every Stop. Pinned on
# the order of the two writes as they reach the file system: the cursor file
# is made unwritable, and the first notice still goes out while the repeat
# does not.
test_context_cursor_order_differs_for_the_first_send_and_the_repeat() {
    _rot_hook_session "rot-cursor-order"
    local out
    printf '%s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/rotate-nudged"
    _deny_writes "$CLAUDE_SESSION_META_DIR/local/rotate-nudged" || return 77
    out=$(_stop_with_ctx "rotate 260000" "$UUID_A" 2>/dev/null) || { _allow_writes "$CLAUDE_SESSION_META_DIR/local/rotate-nudged"; return 1; }
    _allow_writes "$CLAUDE_SESSION_META_DIR/local/rotate-nudged"
    _assert_nudge "$out" "$UUID_A" 1 260000 228000 rotate || return 1
    assert_eq "$UUID_B" "$(cat "$CLAUDE_SESSION_META_DIR/local/rotate-nudged")" "the cursor is as it was" || return 1
    _deny_writes "$CLAUDE_SESSION_META_DIR/local/rotate-nudged" || return 77
    out=$(_stop_with_ctx "rotate 260000" "$UUID_B" 2>/dev/null) || { _allow_writes "$CLAUDE_SESSION_META_DIR/local/rotate-nudged"; return 1; }
    _allow_writes "$CLAUDE_SESSION_META_DIR/local/rotate-nudged"
    assert_eq "" "$out" "a repeat whose again line cannot be written is not sent" || return 1
    assert_eq "$UUID_B" "$(cat "$CLAUDE_SESSION_META_DIR/local/rotate-nudged")" "the cursor is still as it was" || return 1
}

_gate_expect() {  # exit, message, optional argument
    local output rc=0
    output=$(bash "$SCRIPT_DIR/../skills/rotate/scripts/nudge.sh" ${3+"$3"}) || rc=$?
    assert_eq "$1 $2" "$rc $output" "rotation gate decision" || return 1
}

_gate_boundary() {
    jq -nc --arg id "$1" '{type:"system", subtype:"compact_boundary", sessionId:$id, compactMetadata:{trigger:"auto", preTokens:90000}}'
}

_gate_fixture() {
    _rot_hook_session gate || return 1
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    _gate_boundary "$UUID_A" > "$TEST_TMPDIR/gate.jsonl" || return 1
    local out
    out=$(_stop_with_ctx_and_transcript "rotate 270000" "$UUID_A" "$TEST_TMPDIR/gate.jsonl") || return 1
    _assert_nudge "$out" "$UUID_A" 1 270000 228000 rotate "$TEST_TMPDIR/gate.jsonl" || return 1
    gate_arg=$(stop_notice_text "$out") || return 1
    gate_arg=--nudge=${gate_arg#*--nudge=}
    gate_arg=${gate_arg%% *}
}

test_nudge_carries_reading() {
    _gate_fixture || return 1
}

test_nudge_gate_mark() {
    local record
    _gate_fixture || return 1
    _gate_expect 0 "Rotation allowed. The nudge still applies." "$gate_arg" || return 1
    _seed_ctx "ok 227999" "$UUID_A" || return 1
    _gate_expect 1 "Rotation refused. Context is 227k tokens, below the 228k rotate mark." "$gate_arg" || return 1
    _seed_ctx "rotate 228000" "$UUID_A" || return 1
    _gate_expect 0 "Rotation allowed. The nudge still applies." "$gate_arg" || return 1
    _seed_ctx "ok 150000" "$UUID_B" || return 1
    _gate_expect 0 "Rotation allowed. The nudge still applies." "$gate_arg" || return 1
    _seed_ctx "" "$UUID_A" || return 1
    _gate_expect 0 "Rotation allowed. The nudge still applies." "$gate_arg" || return 1
    record="$CLAUDE_SESSION_META_DIR/local/rotate-nudge.${gate_arg#--nudge=}.json"
    jq '.mark = .tokens + 1' "$record" > "$record.tmp" && mv "$record.tmp" "$record" || return 1
    _gate_expect 2 "Rotation deferred. The nudge record is missing or invalid." "$gate_arg" || return 1
    jq 'del(.tokens) | .pct = 75 | .mark = 70' "$record" > "$record.tmp" && mv "$record.tmp" "$record" || return 1
    _gate_expect 2 "Rotation deferred. The nudge record is missing or invalid." "$gate_arg" || return 1
}

test_nudge_gate_boundary() {
    local file="$TEST_TMPDIR/gate.jsonl"
    _gate_fixture || return 1
    _gate_boundary "$UUID_B" >> "$file" || return 1
    _gate_expect 0 "Rotation allowed. The nudge still applies." "$gate_arg" || return 1
    printf '%s' "$(_gate_boundary "$UUID_A")" >> "$file"
    _gate_expect 2 "Rotation deferred. The transcript is incomplete or unreadable." "$gate_arg" || return 1
    printf '\n' >> "$file"
    _gate_expect 1 "Rotation refused. The conversation was compacted after the nudge." "$gate_arg" || return 1
    : > "$file"
    _gate_expect 2 "Rotation deferred. The transcript is incomplete or unreadable." "$gate_arg" || return 1
}

test_nudge_gate_identity() {
    _gate_fixture || return 1
    _gate_expect 2 "Rotation deferred. The nudge record is missing or invalid." "${gate_arg%.*}.2" || return 1
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    _gate_expect 2 "Rotation deferred. The nudge belongs to another conversation." "$gate_arg" || return 1
}

test_nudge_gate_exemptions() {
    local marker
    _rot_hook_session exempt || return 1
    _gate_expect 0 "Rotation allowed. No nudge to check." || return 1
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    for marker in cs.pressed cs.forced; do
        printf '%s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/$marker"
        _gate_expect 0 "Rotation allowed. Pressed or forced rotation." "--nudge=$UUID_A.1700000000.1" || return 1
        unlink "$CLAUDE_SESSION_META_DIR/local/$marker" || return 1
    done
}

test_stop_claims_and_forced() {
    _rot_hook_session rot-claims || return 1
    local dir="$CLAUDE_SESSION_META_DIR/local" out t="$TEST_TMPDIR/empty.jsonl"
    : > "$t"
    echo stop > "$dir/ctx-notice.heads-up.$UUID_B"
    echo mid-turn > "$dir/ctx-notice.rotate.$UUID_A"
    out=$(_stop_with_ctx "off 240000" "$UUID_A") || return 1
    assert_eq "" "$out" "off" || return 1
    assert_file_not_exists "$dir/ctx-notice.heads-up.$UUID_B" "old claim removed" || return 1
    assert_eq mid-turn "$(< "$dir/ctx-notice.rotate.$UUID_A")" "current claim kept" || return 1
    out=$(_stop_with_ctx_and_transcript "rotate 240000" "$UUID_A" "$t") || return 1
    assert_eq "" "$out" "lost claim" || return 1
    assert_file_not_exists "$dir/rotate-nudged" "no cursor after lost claim" || return 1
    echo "$UUID_A" > "$dir/rotate-nudged"
    out=$(_stop_with_ctx_and_transcript "rotate 240000" "$UUID_A" "$t") || return 1
    assert_eq "" "$out" "mid-turn already delivered" || return 1
    assert_eq "$UUID_A" "$(< "$dir/rotate-nudged")" "no again" || return 1
    echo stop > "$dir/ctx-notice.rotate.$UUID_A"
    out=$(_stop_with_ctx_and_transcript "rotate 240000" "$UUID_A" "$t") || return 1
    _assert_nudge "$out" "$UUID_A" 2 240000 228000 rotate "$t" || return 1
    out=$(_stop_with_ctx_and_transcript "forced 330000" "$UUID_B" "$t") || return 1
    _assert_nudge "$out" "$UUID_B" 1 330000 328000 forced "$t" || return 1
}

_fallback_stop() {
    jq -nc --arg s "$UUID_B" --arg t "$TEST_TMPDIR/usage.jsonl" \
        '{session_id:$s,transcript_path:$t}' | "$BASH" "$HOOKS_DIR/stop-notices.sh"
}

_fallback_setup() {
    _rot_hook_session rot-fallback || return 1
    cp "$SCRIPT_DIR/fixtures/rotation/stop-fallback-usage.jsonl" "$TEST_TMPDIR/usage.jsonl" || return 1
    mkdir -p "$HOME/.cache/cs/rotation"
}

test_stop_fallback_window() {
    local out cache="$HOME/.cache/cs/rotation"
    _fallback_setup || return 1
    echo 300000 > "$cache/last-window"
    out=$(_fallback_stop) || return 1
    assert_eq "$(_warning_text 168 135 195)" "$(stop_notice_text "$out")" "fallback heads-up" || return 1
    echo 200000 > "$cache/last-window"
    out=$(_fallback_stop) || return 1
    _assert_nudge "$out" "$UUID_B" 1 168499 144000 forced "$TEST_TMPDIR/usage.jsonl" || return 1
    # A learned handoff cost for the window moves every mark.
    echo 300000 > "$cache/last-window"
    printf '30000\nh 30000\n' > "$cache/300000"
    out=$(_fallback_stop) || return 1
    assert_eq "$(_warning_text 168 145 205)" "$(stop_notice_text "$out")" "fallback reads the window's handoff cost" || return 1
}

test_stop_fallback_guards() {
    local out
    _fallback_setup || return 1
    out=$(_fallback_stop) || return 1
    assert_eq "" "$out" "below quality marks" || return 1
    _seed_ctx "rotate 240000" "$UUID_A" || return 1
    echo 300000 > "$HOME/.cache/cs/rotation/last-window"
    out=$(CS_ROTATE_DISABLE=1 _fallback_stop) || return 1
    assert_eq "" "$out" "rotation disabled" || return 1
    out=$(CLAUDE_PID=999999 _fallback_stop) || return 1
    assert_eq "" "$out" "teammate" || return 1
    mkdir -p "$HOME/.cache/cs/tracked" || return 1
    touch "$HOME/.cache/cs/tracked/$CLAUDE_SESSION_NAME" || return 1
    out=$(_fallback_stop) || return 1
    assert_eq "" "$out" "tracked" || return 1
    rm -f "$HOME/.cache/cs/tracked/$CLAUDE_SESSION_NAME" || return 1
    out=$(_fallback_stop) || return 1
    assert_eq "$(_warning_text 168 135 195)" "$(stop_notice_text "$out")" "ignore another conversation's marks" || return 1
}

# Check the intermediate values too: the notice rounds to thousands.
test_stop_fallback_history() {
    local history
    _fallback_setup || return 1
    sed -n '/^_context_history() {/,/^}/p' "$HOOKS_DIR/stop-notices.sh" > "$TEST_TMPDIR/history.sh" || return 1
    # shellcheck source=/dev/null
    . "$TEST_TMPDIR/history.sh" || return 1
    # shellcheck source=/dev/null
    . "$SCRIPT_DIR/../lib/04-context-marks.sh" || return 1
    history=$(_context_history "$TEST_TMPDIR/usage.jsonl") || return 1
    assert_eq "47556 105513 120932 122262 124537 128343 132325 134800 137466 140915 147383 151923 160083 163069 163952 166171 168499" "$history" "distinct message readings" || return 1
    local -a samples
    read -r -a samples <<< "$history" || return 1
    cs_marks_g "${samples[@]}" || return 1
    assert_eq 8160 "$_MARKS_G" "fixture growth" || return 1
    history=$(_context_history "$SCRIPT_DIR/fixtures/rotation/stop-fallback-usage-long.jsonl") || return 1
    assert_eq "359832 369191 373187 377431 380330 384503 385850 388358 391865 392950 394887 396229 399654 400616 403408 405555 408312 411768 413161 415746 417298 418144 421351 426302 427534 428414 431432 432620 435908 436929 441011" "$history" "the last 31 distinct readings of a longer tail" || return 1
    cs_marks_compute 168499 300000 "" "$_MARKS_G" || return 1
    assert_eq "135200 195200 236000" "$_MARKS_HEADS_UP $_MARKS_ROTATE $_MARKS_FORCED" "unrounded marks" || return 1
}

run_test test_stop_fallback_window
run_test test_stop_fallback_guards
run_test test_stop_fallback_history

run_test test_stop_claims_and_forced
run_test test_nudge_carries_reading
run_test test_nudge_gate_mark
run_test test_nudge_gate_boundary
run_test test_nudge_gate_identity
run_test test_nudge_gate_exemptions

run_test test_nudge_is_repeated_once_when_the_transcript_does_not_record_it
run_test test_nudge_is_not_repeated_once_the_transcript_records_it
run_test test_nudge_is_repeated_when_only_a_message_holds_its_words
run_test test_ctx_warning_is_repeated_once_when_the_transcript_does_not_record_it
run_test test_context_cursor_order_differs_for_the_first_send_and_the_repeat

run_test test_ctx_warning_survives_an_interleaved_teammate
run_test test_ctx_warning_rearms_for_new_conversation
run_test test_ctx_warning_silent_below_band
run_test test_ctx_warning_yields_to_nudge_at_high_ctx
run_test test_ctx_warning_escalates_to_nudge_same_conversation
run_test test_ctx_warning_band_edges

# ============================================================================
# Encrypted session: handoffs and the marker live behind .cs/private
# ============================================================================

# Turn a launched session into an encrypted one: its .cs/private links into a
# vault dir, and the plaintext session.log the first launch wrote moves in
# (the open refuses one left beside the link).
_encrypt_session() {  # session_dir -> prints the vault's private dir
    local vault
    vault="$TEST_TMPDIR/vault-${1##*/}/private"
    mkdir -p "$vault/handoffs"
    [ -f "$1/.cs/local/session.log" ] && mv "$1/.cs/local/session.log" "$vault/session.log"
    ln -s "$vault" "$1/.cs/private"
    _mark_hand_made_vault "$1"
    echo "$vault"
}

test_encrypted_rotate_answer_arms_the_private_marker() {
    _rot_session "rot-enc-r"
    local dir="$CS_SESSIONS_ROOT/rot-enc-r" vault
    vault=$(_encrypt_session "$dir")
    _seed_handoff "$vault/.." "2026-07-16-secret-topic.md" "unconsumed"
    mv "$vault/../.cs/handoffs/2026-07-16-secret-topic.md" "$vault/handoffs/" 2>/dev/null
    local output
    output=$("$CS_BIN" rot-enc-r <<< "r" 2>&1) || true
    assert_output_contains "$output" "Rotation handoff pending: 2026-07-16-secret-topic.md" \
        "the vault's handoff is offered" || return 1
    assert_eq "2026-07-16-secret-topic.md" "$(cat "$vault/pending-handoff" 2>/dev/null | tr -d '[:space:]')" \
        "the marker is armed inside the vault" || return 1
    [ ! -e "$dir/.cs/local/pending-handoff" ] \
        || { echo "  FAIL: an encrypted session's marker must not land in .cs/local"; return 1; }
    local args
    args=$(grep '^STUB_ARGS: ' <<< "$output")
    assert_output_contains "$args" "Continue from the pending rotation handoff" \
        "the launch still kicks the fresh conversation" || return 1
    assert_output_not_contains "$args" "secret-topic" \
        "claude's argv never carries the handoff's name" || return 1
    local ev
    ev=$(jq -c 'select(.event == "rotated")' "$dir/.cs/timeline.jsonl" 2>/dev/null | tail -1)
    assert_output_contains "$ev" '"reason":"handoff"' "the rotation is still recorded" || return 1
    assert_output_not_contains "$ev" "secret-topic" \
        "the plaintext timeline never carries the handoff's name" || return 1
}

test_encrypted_discard_retires_the_vault_handoff() {
    _rot_session "rot-enc-d"
    local dir="$CS_SESSIONS_ROOT/rot-enc-d" vault
    vault=$(_encrypt_session "$dir")
    _seed_handoff "$vault/.." "2026-07-16-test.md" "unconsumed"
    mv "$vault/../.cs/handoffs/2026-07-16-test.md" "$vault/handoffs/" 2>/dev/null
    "$CS_BIN" rot-enc-d <<< "d" >/dev/null 2>&1 || true
    assert_file_contains "$vault/handoffs/2026-07-16-test.md" "status: discarded" \
        "d flips the vault's handoff" || return 1
}

test_encrypted_session_with_plaintext_handoffs_refuses_to_open() {
    _rot_session "rot-enc-leftover"
    local dir="$CS_SESSIONS_ROOT/rot-enc-leftover"
    _encrypt_session "$dir" >/dev/null
    _seed_handoff "$dir" "2026-07-16-test.md" "consumed"
    local output
    output=$("$CS_BIN" rot-enc-leftover <<< "y" 2>&1) || true
    assert_output_contains "$output" ".cs/handoffs" "the refusal names the plaintext handoffs" || return 1
    assert_output_not_contains "$output" "STUB_ARGS" "claude is not launched" || return 1
}

test_encrypted_pending_handoff_is_consumed_in_the_vault() {
    _rot_hook_session "rot-enc-consume"
    local vault="$TEST_TMPDIR/vault-consume/private"
    mkdir -p "$vault"
    ln -s "$vault" "$CLAUDE_SESSION_META_DIR/private"
    _mark_hand_made_vault "$(dirname "$CLAUDE_SESSION_META_DIR")"
    _seed_handoff "$TEST_TMPDIR/vault-consume/stage" "2026-07-16-test.md" "unconsumed"
    mkdir -p "$vault/handoffs"
    mv "$TEST_TMPDIR/vault-consume/stage/.cs/handoffs/2026-07-16-test.md" "$vault/handoffs/"
    printf '%s\n' "2026-07-16-test.md" > "$vault/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B") || return 1
    assert_output_contains "$out" "Conversation Rotation" "rotation preamble injected" || return 1
    assert_output_contains "$out" ".cs/private/handoffs/2026-07-16-test.md" \
        "the preamble names the vault's handoff" || return 1
    assert_file_contains "$vault/handoffs/2026-07-16-test.md" "consumed_by: $UUID_B" \
        "the vault's handoff is consumed" || return 1
    [ ! -f "$vault/pending-handoff" ] || { echo "  FAIL: the vault's marker must be removed"; return 1; }
}

test_encrypted_clear_rotation_keeps_the_handoff_name_out_of_the_timeline() {
    _rot_hook_session "rot-enc-label"
    local vault="$TEST_TMPDIR/vault-label/private"
    mkdir -p "$vault"
    ln -s "$vault" "$CLAUDE_SESSION_META_DIR/private"
    _mark_hand_made_vault "$(dirname "$CLAUDE_SESSION_META_DIR")"
    _seed_handoff "$TEST_TMPDIR/vault-label/stage" "2026-07-16-secret-topic.md" "unconsumed"
    mkdir -p "$vault/handoffs"
    mv "$TEST_TMPDIR/vault-label/stage/.cs/handoffs/2026-07-16-secret-topic.md" "$vault/handoffs/"
    printf '%s\n' "2026-07-16-secret-topic.md" > "$vault/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_A" > "$CLAUDE_SESSION_META_DIR/local/state"
    _start_hook "$UUID_B" clear >/dev/null || return 1
    local ev
    ev=$(_timeline | jq -c 'select(.event == "rotated")' 2>/dev/null | tail -1)
    assert_output_contains "$ev" '"reason":"handoff"' "clear rotation is a handoff" || return 1
    assert_output_not_contains "$ev" "secret-topic" \
        "the plaintext timeline never carries the handoff's name" || return 1
}

test_locked_encrypted_session_consumes_no_handoff() {
    _rot_hook_session "rot-enc-locked"
    ln -s "$TEST_TMPDIR/unmounted/private" "$CLAUDE_SESSION_META_DIR/private"
    _seed_handoff "$CLAUDE_SESSION_DIR" "2026-07-16-test.md" "unconsumed"
    printf '%s\n' "2026-07-16-test.md" > "$CLAUDE_SESSION_META_DIR/local/pending-handoff"
    printf 'claude_session_id: %s\n' "$UUID_B" > "$CLAUDE_SESSION_META_DIR/local/state"
    local out
    out=$(_start_hook "$UUID_B") || return 1
    assert_output_not_contains "$out" "Conversation Rotation" \
        "a locked session starts no rotation" || return 1
    assert_file_contains "$CLAUDE_SESSION_META_DIR/handoffs/2026-07-16-test.md" "status: unconsumed" \
        "nothing outside the vault is consumed" || return 1
}

test_rotate_skill_routes_an_encrypted_session_into_the_vault() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md"
    assert_file_contains "$skill" '\.cs/private/handoffs/' \
        "the skill writes an encrypted session's handoff into the vault" || return 1
    assert_file_contains "$skill" '\.cs/private/pending-handoff' \
        "the skill arms an encrypted session's marker in the vault" || return 1
}

# Step 9's command arms the marker only once cs says it trusts the session's
# control files: a marker git tracks is one a pull can rewrite, and the
# SessionStart hook refuses the rotation it names. Run as written, it arms
# .cs/local (.cs/private in an encrypted session), and while git tracks a
# control file it fails, writing nothing, so the skill can say why.
test_rotate_skill_arms_the_marker_only_when_cs_vets_the_session() {
    local skill="$SCRIPT_DIR/../skills/rotate/SKILL.md" block dir rc
    block=$(awk '/^9\. Arm it/{p=1; next} /^10\. /{p=0} p && /^ *```/{f=!f; next} p && f' "$skill" | sed 's/^   //')
    [ -n "$block" ] || { echo "  FAIL: step 9 has no command block"; return 1; }
    dir=$(mktemp -d "${TMPDIR:-/tmp}/rotate-arm.XXXXXX")
    mkdir -p "$dir/s/.cs/local" "$dir/e/.cs/local" "$dir/e/.cs/private" "$dir/bin"
    ln -s "$SCRIPT_DIR/../bin/cs" "$dir/bin/cs"
    # Step 9 runs the installed handoff-cost script, as an install places it.
    mkdir -p "$HOME/.claude/skills/rotate/scripts" || return 1
    cp "$SCRIPT_DIR/../skills/rotate/scripts/handoff-cost.sh" "$HOME/.claude/skills/rotate/scripts/" || return 1
    (cd "$dir/s" && PATH="$dir/bin:$PATH" HANDOFF=2026-01-01-next.md bash -c "$block") \
        || { echo "  FAIL: step 9 failed in a plain session"; rm -rf "$dir"; return 1; }
    assert_eq "2026-01-01-next.md" "$(cat "$dir/s/.cs/local/pending-handoff" 2>/dev/null)" \
        "a plain session arms .cs/local" || { rm -rf "$dir"; return 1; }
    # A cost that cannot be recorded (a held lock exits 1) leaves the arming as it is.
    rm -f "$dir/s/.cs/local/pending-handoff"
    printf '#!/bin/sh\necho "Handoff cost not recorded: held."\nexit 1\n' > "$HOME/.claude/skills/rotate/scripts/handoff-cost.sh" || return 1
    (cd "$dir/s" && PATH="$dir/bin:$PATH" HANDOFF=2026-01-01-next.md bash -c "$block" > /dev/null) \
        || { echo "  FAIL: step 9 failed when the handoff cost could not be recorded"; rm -rf "$dir"; return 1; }
    assert_eq "2026-01-01-next.md" "$(cat "$dir/s/.cs/local/pending-handoff" 2>/dev/null)" \
        "a cost that cannot be recorded still arms" || { rm -rf "$dir"; return 1; }
    cp "$SCRIPT_DIR/../skills/rotate/scripts/handoff-cost.sh" "$HOME/.claude/skills/rotate/scripts/" || return 1
    (cd "$dir/e" && PATH="$dir/bin:$PATH" HANDOFF=2026-01-01-next.md bash -c "$block") \
        || { echo "  FAIL: step 9 failed in an encrypted session"; rm -rf "$dir"; return 1; }
    assert_eq "2026-01-01-next.md" "$(cat "$dir/e/.cs/private/pending-handoff" 2>/dev/null)" \
        "an encrypted session arms .cs/private" || { rm -rf "$dir"; return 1; }
    assert_not_exists "$dir/e/.cs/local/pending-handoff" "and not .cs/local" || { rm -rf "$dir"; return 1; }
    # A locked vault leaves .cs/private a link to nowhere: the session is still
    # encrypted, and nothing reads a marker from .cs/local there.
    mkdir -p "$dir/l/.cs/local"
    ln -s "$dir/nowhere" "$dir/l/.cs/private"
    rc=0
    (cd "$dir/l" && PATH="$dir/bin:$PATH" HANDOFF=2026-01-01-next.md bash -c "$block" 2>/dev/null) || rc=$?
    assert_eq "1" "$rc" "step 9 fails in a locked encrypted session" || { rm -rf "$dir"; return 1; }
    assert_not_exists "$dir/l/.cs/local/pending-handoff" "and arms no .cs/local marker" || { rm -rf "$dir"; return 1; }
    rm -f "$dir/s/.cs/local/pending-handoff"
    printf 'claude_session_id: x\n' > "$dir/s/.cs/local/state"
    git -C "$dir/s" init -q
    git -C "$dir/s" add -f .cs/local/state
    git -C "$dir/s" -c user.name=t -c user.email=t@example.com commit -qm tracked
    rc=0
    (cd "$dir/s" && PATH="$dir/bin:$PATH" HANDOFF=2026-01-01-next.md bash -c "$block" 2>/dev/null) || rc=$?
    assert_eq "1" "$rc" "step 9 fails while git tracks a control file" || { rm -rf "$dir"; return 1; }
    assert_not_exists "$dir/s/.cs/local/pending-handoff" "and arms nothing" || { rm -rf "$dir"; return 1; }
    rm -rf "$dir"
}

run_test test_encrypted_rotate_answer_arms_the_private_marker
run_test test_encrypted_discard_retires_the_vault_handoff
run_test test_encrypted_session_with_plaintext_handoffs_refuses_to_open
run_test test_encrypted_pending_handoff_is_consumed_in_the_vault
run_test test_encrypted_clear_rotation_keeps_the_handoff_name_out_of_the_timeline
run_test test_locked_encrypted_session_consumes_no_handoff
run_test test_rotate_skill_routes_an_encrypted_session_into_the_vault
run_test test_rotate_skill_arms_the_marker_only_when_cs_vets_the_session

_cost_setup() {
    cost_dir=$TEST_TMPDIR/demo/.cs/local
    cost_cache=$HOME/.cache/cs/rotation/400000
    mkdir -p "$cost_dir" "${cost_cache%/*}"
}

_cost_run() {
    CLAUDE_SESSION_META_DIR=${cost_dir%/*} "$BASH" "$SCRIPT_DIR/../skills/rotate/scripts/handoff-cost.sh" "$1"
}

_cost_pair() {  # growth, optional sid and window
    echo "$UUID_B 200000" > "$cost_dir/rotate-start" || return 1
    echo "ok $((200000 + $1)) 168000 228000 328000 ${3:-400000} ${2:-$UUID_B}" > "$cost_dir/context-marks"
}

test_handoff_cost_start() {
    local out
    _cost_setup || return 1
    assert_eq "Handoff cost not recorded: no context reading." "$(_cost_run start)" "missing reading" || return 1
    echo "ok 200000 168000 228000 328000 400000 $UUID_B" > "$cost_dir/context-marks" || return 1
    _cost_run start || return 1
    assert_eq "$UUID_B 200000" "$(< "$cost_dir/rotate-start")" "baseline" || return 1
    echo "ok 225000 168000 228000 328000 400000 $UUID_B" > "$cost_dir/context-marks" || return 1
    out=$(_cost_run arm) || return 1
    assert_eq "Handoff cost recorded: 25000 tokens; H is now 40000." "$out" "first sample" || return 1
    assert_eq $'40000\nh 25000' "$(< "$cost_cache")" "cold start" || return 1
    assert_eq '' "$(find "$cost_dir" -name rotate-start)" "baseline consumed" || return 1
}

test_handoff_cost_estimate() {
    local h
    _cost_setup || return 1
    for h in 19000 23000 34000 21000; do
        _cost_pair "$h" || return 1
        _cost_run arm >/dev/null || return 1
    done
    assert_eq 40000 "$(head -1 "$cost_cache")" "cold with four samples" || return 1
    _cost_pair 26000 || return 1
    _cost_run arm >/dev/null || return 1
    assert_eq 26000 "$(head -1 "$cost_cache")" "lower p90" || return 1
    printf '40000\nh 10000\nh 10000\nh 10000\nh 10000\n' > "$cost_cache" || return 1
    _cost_pair 10000 || return 1
    _cost_run arm >/dev/null || return 1
    assert_eq 20000 "$(head -1 "$cost_cache")" "floor" || return 1
}

test_handoff_cost_retention() {
    local i expected=38000
    _cost_setup || return 1
    echo 37000 > "$cost_cache" || return 1
    for ((i=20; i<=39; i++)); do
        echo "h ${i}000" >> "$cost_cache" || return 1
        expected="$expected
h $((i + 1))000"
    done
    _cost_pair 40000 || return 1
    _cost_run arm >/dev/null || return 1
    assert_eq "$expected" "$(< "$cost_cache")" "last twenty in order" || return 1
}

_cost_skip() {
    local out
    out=$(_cost_run arm) || return 1
    assert_eq "Handoff cost not recorded: $1." "$out" "skip reason" || return 1
    assert_eq unchanged "$(< "$cost_cache")" "cache preserved" || return 1
    assert_eq '' "$(find "$cost_dir" -name rotate-start)" "skipped baseline consumed" || return 1
}

test_handoff_cost_skip() {
    _cost_setup || return 1
    echo unchanged > "$cost_cache" || return 1
    _cost_pair 0 || return 1
    _cost_skip "context did not grow" || return 1
    _cost_pair -100 || return 1
    _cost_skip "context did not grow" || return 1
    _cost_pair 100 "$UUID_A" || return 1
    _cost_skip "conversation changed" || return 1
    _cost_pair 100 "$UUID_B" - || return 1
    _cost_skip "unknown window" || return 1
}

test_handoff_cost_lock() {
    local rc=0 out
    _cost_setup || return 1
    echo 2147483647 > "$cost_cache.lock" || return 1
    _cost_pair 25000 || return 1
    _cost_run arm >/dev/null || return 1
    assert_eq $'40000\nh 25000' "$(< "$cost_cache")" "dead owner replaced" || return 1
    assert_eq '' "$(find "${cost_cache%/*}" -name '*.lock')" "lock released" || return 1
    echo "$$" > "$cost_cache.lock" || return 1
    _cost_pair 26000 || return 1
    out=$(_cost_run arm) || rc=$?
    assert_eq 1 "$rc" "live owner blocks recording" || return 1
    assert_eq "Handoff cost not recorded: $cost_cache.lock is held by pid $$." "$out" "owner reported" || return 1
    assert_eq "$$" "$(< "$cost_cache.lock")" "lock preserved" || return 1
    assert_eq $'40000\nh 25000' "$(< "$cost_cache")" "cache preserved" || return 1
    assert_eq '' "$(find "$cost_dir" -name rotate-start)" "blocked baseline consumed" || return 1
}

run_test test_handoff_cost_start
run_test test_handoff_cost_estimate
run_test test_handoff_cost_retention
run_test test_handoff_cost_skip
run_test test_handoff_cost_lock

report_results
