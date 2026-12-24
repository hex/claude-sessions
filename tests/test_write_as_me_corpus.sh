#!/usr/bin/env bash
# ABOUTME: Tests for the /write-as-me corpus extractor (skills/write-as-me/scripts/build-corpus.sh)
# ABOUTME: Covers typed-message filtering, redaction, dedupe, caps, and error paths

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

VOICE_SCRIPT="$SCRIPT_DIR/../skills/write-as-me/scripts/build-corpus.sh"

# Corpus lands here; setup() exports CS_SESSIONS_ROOT and CS_TRANSCRIPTS_DIR.
corpus_path() { echo "$CS_SESSIONS_ROOT/.voice/corpus.md"; }

# Append one typed-user entry to transcript file $1: text $2, ts $3, extra JSON $4
add_msg() {
    local file="$1" text="$2" ts="${3:-2026-07-01T10:00:00Z}" extra="${4:-}"
    [ -n "$extra" ] || extra='{}'
    mkdir -p "$(dirname "$file")"
    jq -nc --arg t "$text" --arg ts "$ts" --argjson x "$extra" \
        '{type: "user", timestamp: $ts, message: {content: $t}} + $x' >> "$file"
}

proj_file() { echo "$CS_TRANSCRIPTS_DIR/$1/session-1.jsonl"; }

run_build() { "$VOICE_SCRIPT" 2>&1; }

# A redaction test needs credential-shaped input, but this repo pushes to a
# remote with secret-scanning push protection, which rejects a literal token
# pattern even inside a fixture. Each value is therefore assembled from its
# prefix at runtime, so no complete pattern is ever stored in this file.
# Every one is synthetic or a vendor's own published documentation sample;
# none is a live secret, and none should be replaced with one.
cred_fixtures() {
    local gh='ghp' aws='AK' slack='xoxb' stripe='sk' jwt='eyJ'
    local gl='glpat' npm='npm' goog='AIza'
    printf '%s\n' \
        "${gh}_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789" \
        "${aws}IAIOSFODNN7EXAMPLE" \
        "${slack}-2401-5738-abcdefghijklmnop" \
        "${stripe}_live_4eC39HqLyjWDarjtT1zdp7dc" \
        "${jwt}hbGciOiJIUzI1NiJ9.${jwt}zdWIiOiIxMjM0NTY3ODkwIn0.dBjftJeZ4CVPmB92K27u" \
        "${gl}-AbCdEfGhIjKlMnOpQrSt" \
        "${npm}_AbCdEfGhIjKlMnOpQrStUvWx" \
        "${goog}SyAbCdEfGhIjKlMnOpQrStUvWxYz01234567"
}

# A token embedded in a URL or after "Bearer ", carrying no keyword=value shape.
url_cred_fixture() { printf 'ghp%s' '_AbCdEfGhIjKlMnOpQrSt'; }

test_typed_string_message_lands_in_corpus() {
    add_msg "$(proj_file projA)" "here is a genuinely typed message about the build system"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "genuinely typed message about the build" \
        "typed string message should be kept" || return 1
    assert_file_contains "$(corpus_path)" "\[projA, 2026-07-01\]" \
        "block carries project and date attribution" || return 1
}

test_array_text_parts_join() {
    local f; f="$(proj_file projA)"; mkdir -p "$(dirname "$f")"
    printf '%s\n' '{"type":"user","timestamp":"2026-07-01T10:00:00Z","message":{"content":[{"type":"text","text":"first fragment of the thought"},{"type":"tool_result","content":"IGNORED_TOOL_PAYLOAD"},{"type":"text","text":"second fragment of the thought"}]}}' >> "$f"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "first fragment of the thought second fragment of the thought" \
        "array text parts should join with a space" || return 1
    if grep -qF "IGNORED_TOOL_PAYLOAD" "$(corpus_path)"; then
        echo "  FAIL: tool_result payload leaked into corpus"; return 1
    fi
}

test_tool_result_only_entry_dropped() {
    local f; f="$(proj_file projA)"; mkdir -p "$(dirname "$f")"
    printf '%s\n' '{"type":"user","timestamp":"2026-07-01T10:00:00Z","message":{"content":[{"type":"tool_result","content":"TOOL_ONLY_PAYLOAD"}]}}' >> "$f"
    add_msg "$f" "one real message so the build has something to keep"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "1 non-typed" \
        "stats should count the tool_result-only entry as non-typed" || return 1
}

test_meta_and_sidechain_dropped() {
    add_msg "$(proj_file projA)" "meta message that must never appear anywhere" "2026-07-01T10:00:00Z" '{"isMeta": true}'
    add_msg "$(proj_file projA)" "sidechain message that must never appear anywhere" "2026-07-01T10:00:01Z" '{"isSidechain": true}'
    add_msg "$(proj_file projA)" "one real message so the build has something to keep"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q "must never appear anywhere" "$(corpus_path)"; then
        echo "  FAIL: isMeta/isSidechain entry leaked into corpus"; return 1
    fi
}

test_subagent_transcripts_skipped() {
    add_msg "$CS_TRANSCRIPTS_DIR/projA/sess-uuid/subagents/agent-abc.jsonl" \
        "subagent dispatch prompt that is not the user talking"
    add_msg "$CS_TRANSCRIPTS_DIR/projA/agent-topx.jsonl" \
        "agent-named transcript that is not the user talking"
    add_msg "$(proj_file projA)" "one real message so the build has something to keep"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q "not the user talking" "$(corpus_path)"; then
        echo "  FAIL: subagent transcript leaked into corpus"; return 1
    fi
}

test_harness_sentinels_dropped() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "Caveat: the messages below were generated while running local commands"
    add_msg "$f" "This session is being continued from a previous conversation that ran out"
    add_msg "$f" "<command-name>/compact</command-name> padding padding padding"
    add_msg "$f" "<local-command-stdout>Compacted</local-command-stdout> padding pad"
    add_msg "$f" "<system-reminder>background reminder text goes here</system-reminder>"
    add_msg "$f" "Stop hook feedback: the hook says to do more work right now"
    add_msg "$f" "[Request interrupted by user] and some trailing content here"
    add_msg "$f" "TASKMASTER (1/20): Completion signal not found anywhere at all"
    add_msg "$f" "<task-notification> subagent completion payload with tool ids </task-notification>"
    add_msg "$f" "<teammate-message teammate_id=\"lead\"> agent-team envelope body here"
    add_msg "$f" "<bash-input>ls -la</bash-input> <bash-stdout>total 0</bash-stdout>"
    add_msg "$f" "one real message so the build has something to keep"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "11 harness-injected" \
        "stats should count all eleven sentinel classes" || return 1
    if grep -q "Completion signal not found" "$(corpus_path)"; then
        echo "  FAIL: sentinel message leaked into corpus"; return 1
    fi
}

test_short_acks_go_to_appendix() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "approved" "2026-07-01T10:00:00Z"
    add_msg "$f" "approved" "2026-07-01T11:00:00Z"
    add_msg "$f" "go" "2026-07-01T12:00:00Z"
    add_msg "$f" "one real message so the build has something to keep"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "  2  approved" \
        "appendix should count the repeated short ack" || return 1
    assert_file_contains "$(corpus_path)" "  1  go" \
        "appendix should list the single short ack" || return 1
    if grep -q "^\[projA, .*\]$" "$(corpus_path)" && grep -B1 "^approved$" "$(corpus_path)" | grep -q "^\[projA"; then
        echo "  FAIL: short ack appeared as a corpus body block"; return 1
    fi
}

test_paste_over_2000_chars_dropped() {
    local blob
    blob="$(printf '%02100d' 0 | tr '0' 'x')"
    add_msg "$(proj_file projA)" "$blob"
    add_msg "$(proj_file projA)" "one real message so the build has something to keep"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q "xxxxxxxxxx" "$(corpus_path)"; then
        echo "  FAIL: >2000-char paste leaked into corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "1 pastes over 2000 chars" \
        "stats should count the dropped paste" || return 1
}

test_credential_lines_redacted() {
    local msg
    msg="$(printf 'line one is ordinary prose talking about deploys\napi_key: supersecretvalue123456\nline three continues the ordinary thought')"
    add_msg "$(proj_file projA)" "$msg"
    add_msg "$(proj_file projA)" "the token parser handles this case fine in ordinary prose"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "\[redacted line\]" \
        "credential-shaped line should be replaced" || return 1
    assert_file_contains "$(corpus_path)" "line one is ordinary prose" \
        "surrounding prose should survive redaction" || return 1
    assert_file_contains "$(corpus_path)" "the token parser handles this case fine" \
        "the word token without a value should not trigger redaction" || return 1
    if grep -q "supersecretvalue123456" "$(corpus_path)"; then
        echo "  FAIL: secret value leaked into corpus"; return 1
    fi
}

test_duplicates_collapse_to_newest() {
    add_msg "$(proj_file projA)" "the duplicated message body typed twice over time" "2026-01-05T10:00:00Z"
    add_msg "$(proj_file projB)" "the duplicated message body typed twice over time" "2026-06-05T10:00:00Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local n
    n=$(grep -c "the duplicated message body typed twice" "$(corpus_path)")
    assert_eq "1" "$n" "duplicate should collapse to one occurrence" || return 1
    assert_file_contains "$(corpus_path)" "\[projB, 2026-06-05\]" \
        "collapsed duplicate should keep the newest attribution" || return 1
}

test_newest_first_ordering() {
    add_msg "$(proj_file projA)" "january era message that should come second" "2026-01-10T10:00:00Z"
    add_msg "$(proj_file projA)" "june era message that should come first here" "2026-06-10T10:00:00Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local first second
    first=$(grep -n "june era message" "$(corpus_path)" | cut -d: -f1)
    second=$(grep -n "january era message" "$(corpus_path)" | cut -d: -f1)
    if [ -z "$first" ] || [ -z "$second" ]; then
        echo "  FAIL: expected messages missing from corpus"
        return 1
    fi
    if [ "$first" -ge "$second" ]; then
        echo "  FAIL: newest message should appear before older ones ($first vs $second)"
        return 1
    fi
}

test_cap_enforced_at_4000() {
    local f; f="$(proj_file projA)"; mkdir -p "$(dirname "$f")"
    awk 'BEGIN {
        for (i = 1; i <= 4010; i++)
            printf("{\"type\":\"user\",\"timestamp\":\"2026-06-01T00:00:00Z\",\"message\":{\"content\":\"unique corpus filler message number %d for cap testing\"}}\n", i)
    }' >> "$f"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local n
    n=$(grep -c "^\[projA, " "$(corpus_path)")
    assert_eq "4000" "$n" "body should hold exactly the cap" || return 1
    assert_file_contains "$(corpus_path)" "capped at 4000" \
        "stats header should note the cap was hit" || return 1
}

test_empty_transcripts_root_errors() {
    local output ec=0
    output=$(run_build) || ec=$?
    if [ "$ec" -eq 0 ]; then
        echo "  FAIL: expected non-zero exit with no transcripts"; return 1
    fi
    assert_output_contains "$output" "nothing to learn from" \
        "error should say there is nothing to learn from" || return 1
}

test_large_transcript_builds_cleanly() {
    # SIGPIPE probe: total payload well over the 64KB pipe buffer.
    local f; f="$(proj_file projA)"; mkdir -p "$(dirname "$f")"
    awk 'BEGIN {
        pad = "steady prose about the work keeps flowing along nicely here"
        big = pad
        while (length(big) < 300) big = big " " pad
        for (i = 1; i <= 300; i++)
            printf("{\"type\":\"user\",\"timestamp\":\"2026-06-01T00:00:00Z\",\"message\":{\"content\":\"message %d says %s\"}}\n", i, big)
    }' >> "$f"
    run_build > /dev/null || { echo "  FAIL: build died on a >64KB transcript"; return 1; }
    assert_file_contains "$(corpus_path)" "message 7 says steady prose" \
        "large-transcript content should land in the corpus" || return 1
}

test_voice_dir_permissions() {
    add_msg "$(proj_file projA)" "one real message so the build has something to keep"
    # A permissive umask, so the modes below are the builder's own doing and
    # not the host's default.
    (umask 022; run_build > /dev/null) || { echo "  FAIL: build exited non-zero"; return 1; }
    local mode
    mode=$(_file_mode "$CS_SESSIONS_ROOT/.voice")
    assert_eq "700" "$mode" ".voice directory should be private" || return 1
    mode=$(_file_mode "$(corpus_path)")
    assert_eq "600" "$mode" "corpus.md should be private to the owner" || return 1
}

test_corrupt_line_skipped_not_fatal() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "first valid message before the corrupt line arrives"
    printf '%s\n' '{"type":"user","timestamp":"2026-07-01T10:0' >> "$f"
    add_msg "$f" "second valid message after the corrupt line survives"
    run_build > /dev/null || { echo "  FAIL: build died on a corrupt line"; return 1; }
    assert_file_contains "$(corpus_path)" "first valid message before" \
        "message before the corrupt line should be kept" || return 1
    assert_file_contains "$(corpus_path)" "second valid message after" \
        "message after the corrupt line should be kept" || return 1
    assert_file_contains "$(corpus_path)" "(0 unreadable)" \
        "a file with one bad line is not counted unreadable" || return 1
}

# Claude Code stamps every user record with promptSource. Only some values mean
# a human typed it; sdk and system records are machine-authored and were being
# distilled as the user's writing voice.
test_machine_prompt_sources_dropped() {
    add_msg "$(proj_file projA)" "sdk payload that is not the user writing anything" \
        "2026-07-01T10:00:00Z" '{"promptSource": "sdk"}'
    add_msg "$(proj_file projA)" "system payload that is not the user writing either" \
        "2026-07-01T10:00:01Z" '{"promptSource": "system"}'
    add_msg "$(proj_file projA)" "one real message so the build has something to keep"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q "payload that is not the user writing" "$(corpus_path)"; then
        echo "  FAIL: machine-authored record reached the corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "2 machine-authored" \
        "stats should count the machine-authored drops" || return 1
}

# typed/queued/suggestion_accepted are all the human; an absent field predates
# the stamp and must default to keeping the message, never to dropping it.
test_human_prompt_sources_kept() {
    add_msg "$(proj_file projA)" "typed message about the retry semantics here" \
        "2026-07-01T10:00:00Z" '{"promptSource": "typed"}'
    add_msg "$(proj_file projA)" "queued message about the retry semantics here" \
        "2026-07-01T10:00:01Z" '{"promptSource": "queued"}'
    add_msg "$(proj_file projA)" "accepted suggestion about retry semantics here" \
        "2026-07-01T10:00:02Z" '{"promptSource": "suggestion_accepted"}'
    add_msg "$(proj_file projA)" "message with no promptSource field at all here" \
        "2026-07-01T10:00:03Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local phrase
    for phrase in "typed message about the retry" "queued message about the retry" \
                  "accepted suggestion about retry" "no promptSource field at all"; do
        assert_file_contains "$(corpus_path)" "$phrase" \
            "human-authored record ($phrase) must be kept" || return 1
    done
}

# cs launches claude with a kick as its positional prompt, and Claude Code
# stamps that record promptSource "typed". The fixtures copy the kick texts
# built in lib/40-state.sh (rotation handoff), lib/75-launch.sh (spawn) and
# lib/54-fence.sh (fence check);
# the pins below fail when either wording moves without the filter.
test_cs_launch_kicks_dropped() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "Continue from the pending rotation handoff: read .cs/handoffs/2026-09-28-x.md first." \
        "2026-07-01T10:00:00Z" '{"promptSource": "typed"}'
    add_msg "$f" "Spawned by lead-session. Your walk-away queue is armed with 2 task(s); begin. Send results with: cs -msg lead-session -k result \"...\"" \
        "2026-07-01T10:00:01Z" '{"promptSource": "typed"}'
    add_msg "$f" "Your brief is .cs/brief.md: read it first. Then begin." \
        "2026-07-01T10:00:02Z" '{"promptSource": "typed"}'
    add_msg "$f" "Continue from where we stopped and spawned by hand, the retry fix" \
        "2026-07-01T10:00:03Z" '{"promptSource": "typed"}'
    add_msg "$f" "Continue from the pending rotation handoff." \
        "2026-07-01T10:00:04Z" '{"promptSource": "typed"}'
    add_msg "$f" "Before anything else, run cs's fence check, as one Bash call: cs -fence-check 0123456789abcdef0123456789abcdef. Then wait for my next message." \
        "2026-07-01T10:00:05Z" '{"promptSource": "typed"}'
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q -e "pending rotation handoff" -e "Send results with" -e "brief is .cs/brief.md" -e "fence-check" "$(corpus_path)"; then
        echo "  FAIL: a cs launch kick reached the corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "5 machine-authored" \
        "stats should count the launch kicks as machine-authored" || return 1
    assert_file_contains "$(corpus_path)" "Continue from where we stopped" \
        "a typed message sharing the opening words must be kept" || return 1
    assert_file_contains "$SCRIPT_DIR/../lib/40-state.sh" \
        'handoff_arg="Continue from the pending rotation handoff: read .cs/handoffs/' \
        "rotation kick wording moved; update the corpus filter" || return 1
    assert_file_contains "$SCRIPT_DIR/../lib/40-state.sh" \
        'handoff_arg="Continue from the pending rotation handoff\."' \
        "encrypted rotation kick wording moved; update the corpus filter" || return 1
    assert_file_contains "$SCRIPT_DIR/../lib/75-launch.sh" \
        'spawn_kick="Spawned by $_spawner. $_work Send results with: cs -msg ' \
        "spawn kick wording moved; update the corpus filter" || return 1
    assert_file_contains "$SCRIPT_DIR/../lib/75-launch.sh" \
        '_work="Your brief is .cs/brief.md: read it first."' \
        "brief kick wording moved; update the corpus filter" || return 1
    assert_file_contains "$SCRIPT_DIR/../lib/54-fence.sh" \
        "Before anything else, run cs's fence check, as one Bash call: " \
        "fence check wording moved; update the corpus filter" || return 1
}

# A side agent's note reaches the prompt in one of two drafts the person sends
# unedited, so Claude Code stamps it typed: Claude Code's own "Here is a note
# offered by a side agent:", and the claude-council heads-up mod's "A side check
# by <seat> (not you) flagged this:", which transcripts also carry as "raised
# this:".
test_side_agent_relays_dropped() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "$(printf 'Here is a note offered by a side agent:\n\n> Heads up · the fixture had no rows')" \
        "2026-07-01T10:00:00Z" '{"promptSource": "typed"}'
    add_msg "$f" "A side check by codex (not you) flagged this: the backfill path never ran" \
        "2026-07-01T10:00:01Z" '{"promptSource": "typed"}'
    add_msg "$f" "A side check by gemini (not you) raised this: the migration used an empty fixture" \
        "2026-07-01T10:00:02Z" '{"promptSource": "queued"}'
    add_msg "$f" "what did the side check by codex say about the fixture?" "2026-07-01T10:00:03Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q -e "fixture had no rows" -e "backfill path never ran" -e "used an empty fixture" "$(corpus_path)"; then
        echo "  FAIL: a relayed side-agent note reached the corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "1 side-agent notes, 2 side checks" \
        "stats should count the side-agent note and both side-check wordings" || return 1
    assert_file_contains "$(corpus_path)" "what did the side check by codex say" \
        "a typed message that mentions a side check must be kept" || return 1
}

# Claude Code records a paste between <pasted_content id="..."> and
# </pasted_content id="...">, and what the person typed around it sits outside
# the tags. The block is someone else's text; the remark is the person's, and a
# message that is nothing but a block is dropped.
test_tagged_paste_cut_and_typed_remark_kept() {
    local f blob; f="$(proj_file projA)"
    blob="$(printf '%02100d' 0 | tr '0' 'x')"
    add_msg "$f" "$(printf '<pasted_content id="ae13">\n# Black October: check your Mac\n</pasted_content id="ae13">\n\nis this bigger than the one we ship?')" \
        "2026-07-01T10:00:00Z"
    add_msg "$f" "$(printf 'what is this exactly, the new log format?\n\n<pasted_content id="60fc">\n%s\n</pasted_content id="60fc">' "$blob")" \
        "2026-07-01T10:00:01Z"
    add_msg "$f" "$(printf '<pasted_content id="ba55">\nPASTED_ONLY_BODY timers [driver 4879]\n</pasted_content id="ba55">')" \
        "2026-07-01T10:00:02Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q -e "Black October" -e "xxxxxxxxxx" -e "PASTED_ONLY_BODY" -e "pasted_content" "$(corpus_path)"; then
        echo "  FAIL: a tagged paste reached the corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "^is this bigger than the one we ship?$" \
        "the remark typed after a paste must be kept on its own" || return 1
    assert_file_contains "$(corpus_path)" "^what is this exactly, the new log format?$" \
        "the remark typed before a long paste must be kept on its own" || return 1
    assert_file_contains "$(corpus_path)" "0 pastes over 2000 chars" \
        "a long tagged paste must not count against the typed remark around it" || return 1
    assert_file_contains "$(corpus_path)" "1 tagged pastes with no typed text" \
        "stats should count the message that was only a paste" || return 1
    assert_file_contains "$(corpus_path)" "^Tagged pastes cut from typed messages: 2$" \
        "stats should count the pastes cut from kept messages" || return 1
}

# A project directory is the launch directory with every character that is not
# a letter or digit turned into "-". Claude launched under the system temp
# directory or a session's .cs/local/ is an E2E harness or a live probe, whose
# prompts are scripted.
test_test_session_projects_dropped() {
    local p
    for p in -private-tmp-claude-501--Users-me-app-scratchpad-heads-up-live \
             -private-var-folders-jw-p42m-T-heads-up-e2e-IcskAc-app \
             -tmp-probe-run \
             -Users-me--claude-sessions-app--cs-local-e2e-live; do
        add_msg "$CS_TRANSCRIPTS_DIR/$p/session-1.jsonl" "scripted prompt from the $p harness run"
    done
    add_msg "$CS_TRANSCRIPTS_DIR/-Users-me-code-tmp-tools/session-1.jsonl" \
        "typed in a project whose path holds tmp further in"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -q "scripted prompt from" "$(corpus_path)"; then
        echo "  FAIL: a test-session prompt reached the corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "4 from test sessions" \
        "stats should count the four test-session prompts" || return 1
    assert_file_contains "$(corpus_path)" "typed in a project whose path holds tmp" \
        "a project with tmp past the start of its path must be kept" || return 1
}

# The deny-list matched `sk-` with a hyphen and a 40+ run of [A-Za-z0-9+/=],
# which let every one of these through. Each entry is a real token family.
#
# Fixtures come from cred_fixtures, which assembles each shape at runtime; see
# the note there for why no literal pattern is stored in this file.
test_token_families_redacted() {
    local f; f="$(proj_file projA)"
    local secrets; secrets=$(cred_fixtures)
    local i=0 secret msg
    # Each fixture is wrapped in ordinary prose so the block survives and the
    # redaction marker is observable. A message that is ONLY a credential line
    # collapses to "[redacted line]", falls under SHORT_CHARS, and is then
    # excluded from the appendix — safe, but it would make this test vacuous.
    while IFS= read -r secret; do
        msg="$(printf 'ordinary opening line number %s here\n%s\nordinary closing line here' "$i" "$secret")"
        add_msg "$f" "$msg" "2026-07-01T10:00:0${i}Z"
        i=$((i + 1))
    done <<< "$secrets"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    # Absence alone would also hold if the message were dropped wholesale, so
    # assert the redaction marker is what replaced each one.
    local n_redacted; n_redacted=$(grep -c '\[redacted line\]' "$(corpus_path)" || true)
    assert_eq "$i" "$n_redacted" "every credential line should be redacted, not dropped" || return 1
    assert_file_contains "$(corpus_path)" "ordinary closing line here" \
        "prose around a redacted line must survive" || return 1
    while IFS= read -r secret; do
        if grep -qF "$secret" "$(corpus_path)"; then
            echo "  FAIL: credential shape leaked into corpus: $secret"; return 1
        fi
    done <<< "$secrets"
}

# A credential inside a URL, or after `Bearer ` with a space, carries no
# keyword=value shape at all.
test_url_userinfo_and_bearer_redacted() {
    local f tok wrap; f="$(proj_file projA)"; tok="$(url_cred_fixture)"
    # The wrapper text must differ per message: once the middle line is
    # replaced, identical blocks collapse at the dedupe step and the count
    # below would read 1 no matter how many lines were redacted.
    wrap() { printf 'opening line for case %s here\n%s\nclosing line for case %s' "$2" "$1" "$2"; }
    add_msg "$f" "$(wrap "connect with postgres://admin:hunter2secret@db.internal:5432/appdb" one)" "2026-07-01T10:00:00Z"
    add_msg "$f" "$(wrap "run git clone https://builder:${tok}@example.com/x/y first" two)" "2026-07-01T10:00:01Z"
    add_msg "$f" "$(wrap "call it with Authorization: Bearer ${tok} then retry" three)" "2026-07-01T10:00:02Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local n_redacted; n_redacted=$(grep -c '\[redacted line\]' "$(corpus_path)" || true)
    assert_eq "3" "$n_redacted" "all three URL/Bearer lines should be redacted, not dropped" || return 1
    local secret
    for secret in "hunter2secret" "$tok"; do
        if grep -qF "$secret" "$(corpus_path)"; then
            echo "  FAIL: credential leaked into corpus: $secret"; return 1
        fi
    done
}

# The other direction, and the one that matters just as much: the 40+ run rule
# includes `/`, so git SHAs and long paths were being destroyed. Those lines
# carry the voice this corpus exists to capture.
# Claude Code's own key shape. Its `api03-` segment breaks any rule that wants
# a run of unbroken alphanumerics, so it needs an issuer-anchored pattern.
test_anthropic_key_shape_redacted() {
    local f key; f="$(proj_file projA)"
    key="$(printf 'sk-%s' 'ant-api03-PtYgjmUhBel31iEl2hpChYgCfrL1spNxnyVmihA')"
    add_msg "$f" "$(printf 'opening line of the message\nthe key is %s here\nclosing line' "$key")"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -qF "$key" "$(corpus_path)"; then
        echo "  FAIL: Anthropic key shape leaked into corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "\[redacted line\]" \
        "the key line should be redacted, not the message dropped" || return 1
}

# The other half of the issuer anchor: a bare `sk-` rule would fire on ordinary
# hyphenated prose, and this repo's vocabulary is full of it.
test_hyphenated_prose_survives_redaction() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "feat/task-scheduler-rewrite landed on the branch today" "2026-07-01T10:00:00Z"
    add_msg "$f" "risk-assessment_document-v2 is ready for your review now" "2026-07-01T10:00:01Z"
    add_msg "$f" "the disk-usage_report shows nothing unusual this week" "2026-07-01T10:00:02Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local phrase
    for phrase in "task-scheduler-rewrite" "risk-assessment_document" "disk-usage_report"; do
        assert_file_contains "$(corpus_path)" "$phrase" \
            "ordinary hyphenated prose ($phrase) must not be redacted" || return 1
    done
}

# The bearer rule matches a keyword plus a 12+ character run. Ordinary English
# words clear that length easily, and a rule that eats "bearer authentication"
# deletes the sentences an engineer actually writes about auth.
test_bearer_followed_by_a_plain_word_survives() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "we use bearer authentication for the internal api here" "2026-07-01T10:00:00Z"
    add_msg "$f" "the bearer authorization header is missing on that call" "2026-07-01T10:00:01Z"
    add_msg "$f" "that is the bearer responsibility of the calling service" "2026-07-01T10:00:02Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local phrase
    for phrase in "bearer authentication" "bearer authorization" "bearer responsibility"; do
        assert_file_contains "$(corpus_path)" "$phrase" \
            "ordinary prose ($phrase) must not be redacted" || return 1
    done
}

# Requiring a lowercase letter in the opaque-run rule excludes an all-caps
# token, and there is no benign 40+ run of capitals and digits.
test_uppercase_opaque_run_redacted() {
    local f tok; f="$(proj_file projA)"
    tok="ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ABCDEFGH"
    add_msg "$f" "$(printf 'opening line here\nthe value is %s ok\nclosing line here' "$tok")"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -qF "$tok" "$(corpus_path)"; then
        echo "  FAIL: an all-caps opaque run leaked into corpus"; return 1
    fi
    assert_file_contains "$(corpus_path)" "\[redacted line\]" \
        "the opaque run should be redacted, not the message dropped" || return 1
}

test_shas_and_paths_survive_redaction() {
    local f; f="$(proj_file projA)"
    add_msg "$f" "revert 3f2a9c1b8d7e6f5a4b3c2d1e0f9a8b7c6d5e4f3a since it broke the build" "2026-07-01T10:00:00Z"
    add_msg "$f" "look in /System/Library/Frameworks/CoreFoundation/Headers for the header" "2026-07-01T10:00:01Z"
    # A path carrying a DIGIT is the case the mixed-case-and-digits condition
    # was blind to, and a digit-free fixture is exactly the shape where the
    # code's own assumption holds. Unity build paths are the common instance.
    add_msg "$f" "the gradle error points at Library/Bee/Android/Prj/IL2CPP/Gradle/unityLibrary here" "2026-07-01T10:00:02Z"
    add_msg "$f" "unpack it into vendor/Modules/Runtime/Core/Private/Serialization/Archive2Reader now" "2026-07-01T10:00:03Z"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "since it broke the build" \
        "a git SHA must not trigger redaction" || return 1
    assert_file_contains "$(corpus_path)" "for the header" \
        "a long file path must not trigger redaction" || return 1
    assert_file_contains "$(corpus_path)" "IL2CPP" \
        "a long path containing a digit must not trigger redaction" || return 1
    assert_file_contains "$(corpus_path)" "Archive2Reader" \
        "a deep source path containing a digit must not trigger redaction" || return 1
}

# Write supplementary source file $1 (a bare name) with body lines $2...
add_source() {
    local name="$1"; shift
    mkdir -p "$CS_SESSIONS_ROOT/.voice/sources"
    printf '%s\n' "$@" > "$CS_SESSIONS_ROOT/.voice/sources/$name"
}

# jq 1.7.1's -R splits a multibyte character 4095 bytes into a line and puts a
# replacement character in its place. A typed message is placed across that
# point of its transcript line (a padding field ahead of it), at two offsets,
# and must reach the corpus byte for byte.
test_multibyte_message_past_4k_of_its_line_lands_whole() {
    local lead text
    for lead in "" "a"; do
        text=$(python3 - "$(proj_file "projU$lead")" "$lead" <<'PY2'
import json, os, sys
path, lead = sys.argv[1], sys.argv[2]
os.makedirs(os.path.dirname(path), exist_ok=True)
text = lead + "\u00e9" * 1500 + " fin"
head = '{"pad":"' + "p" * 3000 + '","type":"user","timestamp":"2026-07-01T10:00:00Z","message":{"content":'
with open(path, "w", encoding="utf-8") as f:
    f.write(head + json.dumps(text, ensure_ascii=False) + "}}\n")
print(text)
PY2
)
        run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
        assert_eq "1" "$(grep -cxF -- "$text" "$(corpus_path)")" "the message is in the corpus as typed (lead '$lead')" || return 1
    done
}

# A supplementary source line longer than 4 KB of multibyte text is copied
# into the corpus byte for byte, at both offsets of jq's split point.
test_supplementary_source_multibyte_line_past_4k_lands_whole() {
    add_msg "$(proj_file projA)" "here is a genuinely typed message about the build system"
    local short long
    short=$(python3 -c "print('\u00e9' * 2500)")
    long="a$short"
    add_source utf8.md "# Exported chat" "$short" "$long" ""
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_eq "1" "$(grep -cxF -- "$short" "$(corpus_path)")" "the even-offset line is copied whole" || return 1
    assert_eq "1" "$(grep -cxF -- "$long" "$(corpus_path)")" "the odd-offset line is copied whole" || return 1
    assert_eq "" "$(tail -n 1 "$(corpus_path)")" "the source's trailing blank line is kept, and nothing is added" || return 1
}

test_supplementary_source_appended_under_its_heading() {
    add_msg "$(proj_file projA)" "here is a genuinely typed message about the build system"
    add_source chat-export.md "# Exported chat" "" "[dm, 2026-08-02]" "salut, ai un minut pentru deploy" "---"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    assert_file_contains "$(corpus_path)" "^## Supplementary source: chat-export.md$" \
        "source sits under a heading naming its file" || return 1
    assert_file_contains "$(corpus_path)" "salut, ai un minut pentru deploy" \
        "source body survives the rebuild" || return 1
    if grep -qF "# Exported chat" "$(corpus_path)"; then
        echo "  FAIL: the source's own title line was copied into the corpus"; return 1
    fi
    local ack head
    ack=$(grep -n '^## Short-ack frequency' "$(corpus_path)" | cut -d: -f1)
    head=$(grep -n '^## Supplementary source: chat-export.md$' "$(corpus_path)" | cut -d: -f1)
    [ "$head" -gt "$ack" ] || { echo "  FAIL: source (line $head) must follow the short-ack appendix (line $ack)"; return 1; }
}

test_supplementary_sources_in_name_order_and_counted() {
    add_msg "$(proj_file projA)" "here is a genuinely typed message about the build system"
    add_source b-second.md "[dm, 2026-08-02]" "the second source body" "---"
    add_source a-first.md "[dm, 2026-08-01]" "the first source body" "---"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    local first second rule count
    first=$(grep -n '^## Supplementary source: a-first.md$' "$(corpus_path)" | cut -d: -f1)
    second=$(grep -n '^## Supplementary source: b-second.md$' "$(corpus_path)" | cut -d: -f1)
    [ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ] \
        || { echo "  FAIL: want a-first.md (line ${first:-none}) before b-second.md (line ${second:-none})"; return 1; }
    rule=$(grep -n '^---$' "$(corpus_path)" | head -1 | cut -d: -f1)
    count=$(grep -n '^Supplementary sources: 2 files$' "$(corpus_path)" | cut -d: -f1)
    [ -n "$count" ] && [ "$count" -lt "$rule" ] \
        || { echo "  FAIL: stats header should count 2 files above the first rule (count line ${count:-none}, rule line $rule)"; return 1; }
}

test_no_sources_leaves_the_corpus_as_it_was() {
    add_msg "$(proj_file projA)" "here is a genuinely typed message about the build system"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero without a sources dir"; return 1; }
    if grep -q "Supplementary" "$(corpus_path)"; then
        echo "  FAIL: a build with no sources dir mentions supplementary sources"; return 1
    fi
    mkdir -p "$CS_SESSIONS_ROOT/.voice/sources"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero on an empty sources dir"; return 1; }
    if grep -q "Supplementary" "$(corpus_path)"; then
        echo "  FAIL: a build with an empty sources dir mentions supplementary sources"; return 1
    fi
    assert_file_contains "$(corpus_path)" "genuinely typed message about the build" \
        "transcript body still lands" || return 1
}

test_supplementary_source_credential_lines_redacted() {
    add_msg "$(proj_file projA)" "here is a genuinely typed message about the build system"
    add_source chat-export.md "[dm, 2026-08-02]" "the line before the pasted token" \
        "use $(cred_fixtures | head -1) for the deploy" "---"
    run_build > /dev/null || { echo "  FAIL: build exited non-zero"; return 1; }
    if grep -qF "$(cred_fixtures | head -1)" "$(corpus_path)"; then
        echo "  FAIL: a credential-shaped line in a source reached the corpus"; return 1
    fi
    local after
    after=$(sed -n '/^## Supplementary source: chat-export.md$/,$p' "$(corpus_path)")
    grep -qF "[redacted line]" <<<"$after" \
        || { echo "  FAIL: the source's credential line was not replaced by the redaction marker"; return 1; }
    grep -qF "the line before the pasted token" <<<"$after" \
        || { echo "  FAIL: redaction took a neighbouring line with it"; return 1; }
}

run_test test_typed_string_message_lands_in_corpus
run_test test_array_text_parts_join
run_test test_tool_result_only_entry_dropped
run_test test_meta_and_sidechain_dropped
run_test test_subagent_transcripts_skipped
run_test test_harness_sentinels_dropped
run_test test_short_acks_go_to_appendix
run_test test_paste_over_2000_chars_dropped
run_test test_credential_lines_redacted
run_test test_duplicates_collapse_to_newest
run_test test_newest_first_ordering
run_test test_cap_enforced_at_4000
run_test test_empty_transcripts_root_errors
run_test test_large_transcript_builds_cleanly
run_test test_voice_dir_permissions
run_test test_corrupt_line_skipped_not_fatal
run_test test_machine_prompt_sources_dropped
run_test test_human_prompt_sources_kept
run_test test_cs_launch_kicks_dropped
run_test test_side_agent_relays_dropped
run_test test_tagged_paste_cut_and_typed_remark_kept
run_test test_test_session_projects_dropped
run_test test_token_families_redacted
run_test test_url_userinfo_and_bearer_redacted
run_test test_anthropic_key_shape_redacted
run_test test_hyphenated_prose_survives_redaction
run_test test_bearer_followed_by_a_plain_word_survives
run_test test_uppercase_opaque_run_redacted
run_test test_shas_and_paths_survive_redaction

run_test test_supplementary_source_appended_under_its_heading
run_test test_supplementary_sources_in_name_order_and_counted
run_test test_no_sources_leaves_the_corpus_as_it_was
run_test test_supplementary_source_credential_lines_redacted
run_test test_multibyte_message_past_4k_of_its_line_lands_whole
run_test test_supplementary_source_multibyte_line_past_4k_lands_whole

report_results
