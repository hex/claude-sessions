# ABOUTME: cs -conversations: the session's conversation chain from timeline.jsonl.
# ABOUTME: Renders started/rotated events with lineage arrows in local time.

run_conversations() {
    [ $# -eq 0 ] || error "Usage: cs -conversations"
    if [ -z "${CLAUDE_SESSION_META_DIR:-}" ]; then
        error "cs -conversations must be run inside a cs session, or as: cs <session> -conversations"
    fi
    local timeline="$CLAUDE_SESSION_META_DIR/timeline.jsonl"
    if [ ! -s "$timeline" ]; then
        echo "No conversation history recorded."
        return 0
    fi
    local current
    current=$(_read_local_state "$CLAUDE_SESSION_META_DIR/local/state" claude_session_id)
    # One line per conversation's first started event (later starteds fold
    # into a resumed-count suffix); one line per rotated event. Torn or
    # foreign lines are skipped by the tolerant per-line parse. A started or
    # rotated record with a field of the wrong type is skipped too, but named
    # on stderr by its line number ("W:<n>"), so one bad record never empties
    # the listing. Every rendered line ("O:<text>") has its control characters
    # stripped (tab kept): the fields are recorded data, and an escape sequence
    # in one must not reach the terminal. The strip compares code points, C0,
    # DEL and C1 (U+0080-U+009F), rather than a regex class: Oniguruma reads
    # \x80-\x9f in a class as bytes, which no UTF-8 character matches.
    local line
    jq -rRs --arg current "$current" '
        def str_or_null: type == "string" or . == null;
        def well_typed: (.ts | str_or_null) and
            (if .event == "started"
             then (.session_id | type == "string") and (.source | str_or_null)
             else (.to | type == "string") and (.from | str_or_null)
                 and (.reason | str_or_null) and (.handoff | str_or_null) end);
        [split("\n") | to_entries[] | select(.value | length > 0)
         | {line: (.key + 1), e: (.value | fromjson? // empty)}
         | select((.e | type == "object")
             and (.e.event == "started" or .e.event == "rotated"))] as $all |
        ($all[] | select(.e | well_typed | not) | "W:\(.line)"),
        ([$all[] | select(.e | well_typed) | .e] as $ev |
        (reduce $ev[] as $e ({};
            if $e.event == "started"
            then .[$e.session_id] = (.[$e.session_id] // 0) + 1
            else . end)) as $n |
        (reduce $ev[] as $e ({seen: {}, out: []};
            if $e.event == "started" then
                if .seen[$e.session_id] then . else
                    .seen[$e.session_id] = true |
                    .out += [{ts: $e.ts,
                        txt: ($e.session_id[0:8] + "  started (" + ($e.source // "?")
                            + (if ($n[$e.session_id] // 1) > 1
                               then ", resumed " + (($n[$e.session_id] - 1) | tostring) + "x"
                               else "" end)
                            + ")"
                            + (if $current != "" and $e.session_id == $current
                               then "  [current]" else "" end))}]
                end
            else
                .out += [{ts: $e.ts,
                    txt: ((if ($e.from // "") == "" then "?" else $e.from[0:8] end)
                        + " > " + ($e.to[0:8]) + "  rotated (" + ($e.reason // "?")
                        + (if ($e.handoff // "") != "" then ": " + $e.handoff else "" end)
                        + ")")}]
            end)).out[] |
        "O:" + (((.ts as $ts | try ($ts | fromdateiso8601 | strflocaltime("%Y-%m-%d %H:%M")) catch ($ts // "?"))
            + "  " + .txt) | explode
                | map(select(. == 9 or (. >= 32 and . != 127 and (. < 128 or . > 159))))
                | implode))
    ' "$timeline" | while IFS= read -r line; do
        case "$line" in
            W:*) warn "Skipped $timeline line ${line#W:}: a started or rotated record with a field of the wrong type" >&2 ;;
            O:*) printf '%s\n' "${line#O:}" ;;
        esac
    done
}

# cs -session-history-dirs (hidden: asked by skills/session-history/scripts/search.sh):
# where this session's conversations are and where their text index is kept,
# as "transcripts: <dir>" and "index: <dir>". The transcripts are Claude Code's
# folder for the session (_claude_project_dir, which follows an encrypted
# session's .cs/claude-config). The index holds the conversations' own words,
# so it sits with cs's content files (cs_private_dir): in the vault behind
# .cs/private in an encrypted session, in .cs/local otherwise. Created here,
# through cs_mkdir_inside, so the script writes only into a folder cs made.
#
# A Mac group's claude and a fenced job's run in a sandbox that denies writes
# to .cs/local. Their Stop hook runs outside it and keeps the index, so there
# a third line, "access: read", tells the script to leave the index as it is
# and to work in TMPDIR. A vault's index gets no such line: its words stay out
# of TMPDIR.
run_session_history_dirs() {
    [ $# -eq 0 ] || error "Usage: cs -session-history-dirs"
    local dir="${CLAUDE_SESSION_DIR:-}" private index access=""
    [ -n "$dir" ] || dir="${CLAUDE_SESSION_META_DIR:-}"
    dir=${dir%/.cs}
    if [ -z "$dir" ] || [ ! -d "$dir/.cs" ]; then
        error "cs -session-history-dirs must be run inside a cs session"
    fi
    _vet_current_session
    private=$(cs_private_dir "$dir/.cs") \
        || error "the session's vault is locked (.cs/private $(cs_private_state "$dir/.cs")); mount it, then search again"
    index="$private/conversation-index"
    if [ -n "${CS_GROUP_LAUNCH:-}${CS_FENCE_CLAIM:-}" ] && [ -d "$private" ] && _probe_denied "$private"; then
        [ "$private" = "$dir/.cs/local" ] \
            || error "this sandbox cannot write to the session's vault, where its conversation index is; search from outside the sandbox"
        [ -d "$index" ] || error "no conversation of this session is indexed yet; cs indexes them when a turn ends"
        access="read"
    fi
    cs_mkdir_inside "$index" || error "could not create $index"
    printf 'transcripts: %s\nindex: %s\n' "$(_claude_project_dir "$dir")" "$index"
    [ -z "$access" ] || printf 'access: %s\n' "$access"
}
