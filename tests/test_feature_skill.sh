#!/usr/bin/env bash
# ABOUTME: Tests that the feature skill ships, is registered, and teaches spawning a feature worktree with a brief
# ABOUTME: Contract pins for skills/feature/SKILL.md and the CS_SKILLS manifests

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

SKILL="$SCRIPT_DIR/../skills/feature/SKILL.md"
REPO="$SCRIPT_DIR/.."

# Same extractor test_install.sh uses: the array body, comments stripped.
skill_array() {  # file name
    awk -v name="$2" '
        $0 ~ "^" name "=\\(" { f = 1; next }
        f && /^\)/ { exit }
        f { sub(/#.*/, ""); gsub(/^[ \t]+|[ \t]+$/, ""); if (length) print }
    ' "$1"
}

test_feature_skill_exists_with_frontmatter() {
    [ -f "$SKILL" ] || { echo "  FAIL: skills/feature/SKILL.md missing"; return 1; }
    assert_eq "---" "$(head -1 "$SKILL")" "SKILL.md opens with YAML frontmatter" || return 1
    assert_file_contains "$SKILL" "^name: feature$" "frontmatter names the skill" || return 1
    assert_file_contains "$SKILL" "^description:" "frontmatter has a description" || return 1
}

# Starting a feature is what a session does on its own initiative when the
# user asks for parallel work, so the model may invoke it; the permission
# prompt on cs -spawn is the human gate, and the skill must not teach around it.
test_feature_skill_is_model_invocable_and_keeps_the_prompt() {
    assert_file_not_contains "$SKILL" "disable-model-invocation" \
        "a session may start a feature itself" || return 1
    assert_file_not_contains "$SKILL" "dangerouslyDisableSandbox\|auto-approve\|--dangerously" \
        "the skill never teaches around the spawn prompt" || return 1
}

test_feature_registered_in_all_manifests() {
    local f
    for f in "$REPO/lib/01-manifests.sh" "$REPO/install.sh" "$CS_BIN"; do
        skill_array "$f" CS_SKILLS | grep -qx feature \
            || { echo "  FAIL: feature missing from CS_SKILLS in $f"; return 1; }
    done
}

test_feature_skill_teaches_the_spawn_with_a_brief() {
    assert_file_contains "$SKILL" "cs -spawn" "the skill runs the spawner" || return 1
    assert_file_contains "$SKILL" "\-\-brief" "the brief travels as --brief" || return 1
    assert_file_contains "$SKILL" "CLAUDE_SESSION_NAME" "the base defaults to the current session" || return 1
    assert_file_contains "$SKILL" "<base>@<feature>" "a full worktree name is accepted" || return 1
    assert_file_contains "$SKILL" "\.cs/brief\.md" "the skill says where the brief lands" || return 1
    assert_file_contains "$SKILL" "cs -msg <spawner>" "the report-back goes to the spawning session" || return 1
    assert_file_contains "$SKILL" "the two differ when" \
        "the spawner and the base are kept separate" || return 1
    assert_file_contains "$SKILL" "/finish" "the skill points at the landing ritual" || return 1
}

# The brief shape names every section cs -spawn requires of a feature brief
# (lib/52-spawn.sh FEATURE_BRIEF_SECTIONS), and the skill says the spawner
# refuses a brief without one, so the writer and the reader hold one rule.
test_feature_skill_brief_shape_carries_context_and_review() {
    local section
    for section in "Goal" "Done when" "Constraints" "Context" "Review" "Report back"; do
        assert_file_contains "$SKILL" "^## $section\$" "the shape has a '## $section' line" || return 1
    done
    assert_file_contains "$SKILL" "refuses a feature brief that lacks one" "the skill says the spawner refuses an incomplete brief" || return 1
}

# The brief is drafted as /unattended drafts its own: a file of its own in the
# session's .cs/local/, which git ignores and which lies inside the
# conversation's folder, its path written out in each later command, read
# before it is written, and removed once the spawner has copied it. mktemp
# makes it from inside that folder, in a subshell, and the full path is
# printed.
test_feature_skill_brief_is_a_temporary_file() {
    assert_file_contains "$SKILL" '(cd -- "\$CLAUDE_SESSION_DIR/\.cs/local" && f=\$(mktemp feature-brief\.XXXXXX) && printf '"'%s\\\\n'"' "\$CLAUDE_SESSION_DIR/\.cs/local/\$f")' "the brief is a file of its own in .cs/local, made from inside it" || return 1
    assert_file_not_contains "$SKILL" "TMPDIR" "the brief is not drafted outside the session" || return 1
    assert_file_contains "$SKILL" "does not outlast its Bash call" "the path is written out in each command" || return 1
    assert_file_contains "$SKILL" "call Read on it" "the new file is read before it is written" || return 1
    assert_file_contains "$SKILL" "rm -f" "the temp file is removed afterwards" || return 1
}

# A sandboxed group's Bash cannot write .cs/local, so /feature and /unattended
# each give a second command for a group, which makes the file in the drafts
# folder its sandbox lets it write. The command runs here as the skill prints
# it: the file it names exists, and no other account can read the folders.
test_brief_command_of_a_group_makes_a_private_draft() {
    local skill cmd out dir mode="" session="$TEST_TMPDIR/a group"
    for skill in feature unattended; do
        cmd=$(grep "group-requests/drafts &&.*mktemp $skill-brief\.XXXXXX" "$REPO/skills/$skill/SKILL.md" | sed 's/^[^`]*`//; s/`[^`]*$//')
        [ -n "$cmd" ] || { echo "  FAIL: skills/$skill/SKILL.md has no brief command for a group"; return 1; }
        rm -rf "$session"
        mkdir -p "$session/.cs/local" || return 1
        out=$(umask 022; CLAUDE_SESSION_DIR="$session" bash -c "$cmd") || { echo "  FAIL: the command of $skill failed: $out"; return 1; }
        assert_eq "$session/.cs/group-requests/drafts/$skill-brief" "${out%.*}" "$skill prints the draft's full path" || return 1
        assert_file_exists "$out" "$skill made the draft" || return 1
        for dir in "$session/.cs/group-requests" "$session/.cs/group-requests/drafts"; do
            mode=$(ls -ld "$dir" | cut -c1-10)
            assert_eq "drwx------" "$mode" "$dir is private" || return 1
        done
        assert_eq "" "$(ls -A "$session/.cs/local")" "$skill leaves .cs/local alone in a group" || return 1
    done
}

run_test test_feature_skill_exists_with_frontmatter
run_test test_feature_skill_is_model_invocable_and_keeps_the_prompt
run_test test_feature_registered_in_all_manifests
run_test test_feature_skill_teaches_the_spawn_with_a_brief
run_test test_feature_skill_brief_shape_carries_context_and_review
run_test test_feature_skill_brief_is_a_temporary_file
run_test test_brief_command_of_a_group_makes_a_private_draft

report_results
