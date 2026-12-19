#!/usr/bin/env bash
# ABOUTME: The unattended run's guard, on PreToolUse, PermissionRequest, PostToolUse, SubagentStop and PreSkillShellCommand from run/settings.json
# ABOUTME: Keeps writes in the session and out of run/, .git and .claude, refuses the never list and remote subagents, lets only a bare, listed wh call run and answers prompts only from the brief's allowlist

set -euo pipefail

# run/settings.json starts the guard as
#   unattended-guard.sh pre|perm|post|skill|verdict <run folder> <session dir>
# (_unattended_write_settings in lib/52-unattended.sh). It reads the hook
# input for tool decisions with one jq call into plain fields and never evaluates any of
# them: the jq call reads the never list's words, and every rule below is a
# test over those fields. The never list is checked before the allowlist, so
# no pattern approves what it names.

ROLE="${1:-}"
RUN="${2:-}"
SESSION="${3:-}"

# PostToolUse: a count of the run's tool calls in run/tools, which tells the
# run's Stop hook whether a turn called one. It runs on every tool call, so it
# reads no JSON and loads no library: the count is written beside itself and
# renamed over, as cs_write_atomic writes. Calls at the same moment can lose an
# increment to each other; the count still rises. A count that is not a
# number starts again. mktemp runs from inside run/ and sees only the name, as
# cs_mktemp_in runs it, so a folder name that is not UTF-8 never reaches it.
if [ "$ROLE" = post ]; then
    cat > /dev/null
    [ -d "$RUN" ] || exit 0
    n=0
    [ ! -f "$RUN/tools" ] || IFS= read -r n < "$RUN/tools" || true
    case "$n" in ''|*[!0-9]*|??????????*) n=0 ;; esac
    tmp=$(CDPATH='' cd -- "$RUN" 2>/dev/null && mktemp .tools.XXXXXX 2>/dev/null) || exit 0
    tmp=$RUN/$tmp
    printf '%s\n' "$((10#$n + 1))" > "$tmp" && mv -f "$tmp" "$RUN/tools" || rm -f "$tmp"
    exit 0
fi

case "$ROLE" in
    pre) EVENT=PreToolUse ;;
    perm) EVENT=PermissionRequest ;;
    verdict) EVENT=SubagentStop ;;
    skill) EVENT=PreSkillShellCommand ;;
    *) echo "unattended-guard: unknown role '$ROLE'; expected pre, perm, post, skill or verdict" >&2; exit 2 ;;
esac

GUARD="Denied by the unattended run's guard"
UNREADABLE="$GUARD: it could not read the request."
REROUTE="write the steps to a script in the worktree and run \`wh <host> -- bash <script>\`"
# Match cs_private_dir for a usable folder without loading the shared
# library on every tool call. A plain private directory needs no vault.
NOTES=.cs/local/unattended/notes
[ ! -d "$SESSION/.cs/private" ] || NOTES=.cs/private/unattended/notes
WH_DENIAL="$GUARD: a wh call leaves the sandbox, so it runs only as one \`wh <host> -- <command>\` that a pattern under the brief's ## Allowed commands matches, where a * stands for text with no quote, \$, backslash, ; & | < > ( ) or line break. Write the steps to a script in the worktree and run \`wh <host> -- bash <script>\` if a pattern allows that; if none does, leave the job for the report in $NOTES/parked.md."
UNLISTED_DENIAL="$GUARD: nobody is here to approve this, and no pattern under the brief's ## Allowed commands matches it. Do it another way, or if it must run on a workhorse, $REROUTE."
VERDICT_DENIAL="$GUARD: cs records the verdict from the verifier's final message. Nothing writes notes/verdict."
UNSANDBOXED_DENIAL="$GUARD: the run's commands stay in the sandbox, so it does not run one that asks for dangerouslyDisableSandbox. Run it without that, or leave the job for the report in $NOTES/parked.md."
DOMAINS_DENIAL="$GUARD: the run's shell reaches only the hosts the brief's ## Sandbox lists, so it does not run a command that asks for allowed_domains. Run it without that, or leave the job for the report in $NOTES/parked.md."
AGENT_REMOTE_DENIAL="$GUARD: a subagent with isolation \"remote\" runs in a cloud environment, off this machine and out of the run's sandbox and guard, and the run stays on this machine. Start it with no isolation, or with isolation \"worktree\"."
EXCLUDED_UNREADABLE="$GUARD: it cannot read $RUN/excluded, the commands Claude Code's settings take out of the sandbox, so it lets no Bash command run."

_nl='
'

# cs-shared.sh, beside the guard, for the inbox writer and the brief reader.
# Loaded only for a decision, which is rare next to a pass. Test before
# sourcing: under bash 3.2 a `.` of a missing file kills the shell, and a
# corrupt one stops at its error with errexit on, so it is parse-checked and
# sourced with errexit off.
_GUARD_DIR=${0%/*}
[ "$_GUARD_DIR" != "$0" ] || _GUARD_DIR=.
_load_shared() {
    command -v cs_append_inside > /dev/null 2>&1 && return 0
    local lib="$_GUARD_DIR/cs-shared.sh" had_e=0
    case $- in *e*) had_e=1 ;; esac
    set +e
    # shellcheck source=cs-shared.sh
    [ -r "$lib" ] && "${BASH:-/bin/bash}" -n "$lib" 2>/dev/null && . "$lib"
    if [ "$had_e" = 1 ]; then set -e; fi
    command -v cs_append_inside > /dev/null 2>&1 && command -v cs_brief_items > /dev/null 2>&1
}

# Log one decision to the session's inbox, the notifications.jsonl cs -queue
# log reads: the tool, the command (Bash, Monitor, a skill's shell command) or the path (any other tool), the
# agent_id (empty in the main agent) and the rule that decided. A torn last
# line is ended first, so it cannot swallow this record. Best effort, and only
# after the answer is out: a decision stands whether or not it is logged. The
# run's shell can write the inbox, so anything there but a regular file is
# left unwritten; and _deny and _allow run the log in the background, with
# stdin, stdout and stderr on /dev/null, so nothing it waits on (a fifo
# swapped in after that check) can hold the hook after it answers: a killed
# PreToolUse hook lets the call through.
_log() {  # event, rule
    {
        _load_shared || return 0
        local files inbox
        files=$(cs_private_dir "$SESSION/.cs") || return 0
        inbox="$files/notifications.jsonl"
        [ ! -L "$inbox" ] || return 0
        [ ! -e "$inbox" ] || [ -f "$inbox" ] || return 0
        if [ -s "$inbox" ] && [ -n "$(tail -c 1 "$inbox")" ]; then
            cs_append_inside "$inbox" printf '\n' || true
        fi
        cs_append_inside "$inbox" jq -nc --arg event "$1" --arg hook "$EVENT" --arg tool "$TOOL" \
            --arg command "$CMD" --arg path "$FILE_PATH" --arg agent "$AGENT" --arg rule "$2" '
            {ts: (now | floor), event: $event, hook: $hook, tool: $tool}
            + (if $tool == "Bash" or $tool == "Monitor" or $hook == "PreSkillShellCommand" then {command: $command} else {path: $path} end)
            + {agent_id: $agent, rule: $rule}' || true
    } 2>/dev/null
}

# Read one JSONL row at a time. Only the opening user message identifies
# the verifier. Later user messages can be tool results. Keep only the
# last assistant message, including any final newline in its text.
_verifier_text() {
    # jq 1.7.1 can split a UTF-8 character at a raw input buffer boundary.
    # Stream JSON values so a malformed row also aborts the atomic write.
    jq -nej --rawfile prompt "$RUN/verify/prompt" '
        def text:
            if type == "string" then .
            elif type == "array" then
                [ .[] | select(.type == "text") | .text | strings ] | join("")
            else "" end;
        input
        | if .type != "user" or .message.role != "user" or .isSidechain != true
             or (.message.content | text) != $prompt
          then "" | halt_error(20) else . end
        | reduce (inputs | select(.type == "assistant")) as $row
            (""; $row.message.content | text)
        | if length == 0 then "" | halt_error(21) else . end' < "$1"
}

_record_verdict() {
    local input transcript reason
    input=$(jq -ce 'select(type == "object")') || {
        _log unattended_verdict_skipped "unreadable input"
        return 0
    }
    AGENT=$(jq -r '.agent_id | strings' <<< "$input")
    transcript=$(jq -r '.agent_transcript_path | strings | select(index("\u0000") == null)' <<< "$input")
    if [ ! -s "$RUN/verify/prompt" ]; then
        reason="missing verifier prompt"
    elif [ ! -f "$transcript" ] || [ ! -r "$transcript" ]; then
        reason="missing or unreadable transcript"
    elif cs_write_atomic "$FILE_PATH" _verifier_text "$transcript"; then
        _log unattended_verdict "prompt matched"
        return 0
    else
        case $? in
            20) reason="prompt mismatch" ;;
            21) reason="missing assistant text" ;;
            *) reason="could not read transcript or write verdict" ;;
        esac
    fi
    _log unattended_verdict_skipped "$reason"
}

# SubagentStop never sends a decision back to the subagent.
if [ "$ROLE" = verdict ]; then
    TOOL=Agent CMD="" AGENT="" FILE_PATH="$RUN/verify/verdict"
    if _load_shared; then
        _record_verdict >/dev/null 2>&1 || true
    fi
    exit 0
fi

# Claude Code's deny for this role, then the log, then exit: a decision for
# a PermissionRequest, and a permissionDecision for PreToolUse and
# PreSkillShellCommand, which take the same answer. The message
# goes through jq; should that fail, the fixed deny below still goes out,
# since a PreToolUse hook that exits with no answer lets the call through.
_deny() {  # message, rule
    jq -nc --arg event "$EVENT" --arg m "$1" '
        if $event == "PermissionRequest"
        then {hookSpecificOutput: {hookEventName: $event, decision: {behavior: "deny", message: $m}}}
        else {hookSpecificOutput: {hookEventName: $event, permissionDecision: "deny", permissionDecisionReason: $m}} end' 2>/dev/null \
        || _deny_fixed
    _log unattended_denied "$2" < /dev/null > /dev/null 2>&1 &
    exit 0
}
_deny_fixed() {
    if [ "$EVENT" = PermissionRequest ]; then
        printf '%s\n' "{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"deny\",\"message\":\"$UNREADABLE\"}}}"
    else
        printf '%s\n' "{\"hookSpecificOutput\":{\"hookEventName\":\"$EVENT\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"$UNREADABLE\"}}"
    fi
}

_allow() {  # rule
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    _log unattended_approved "$1" < /dev/null > /dev/null 2>&1 &
    exit 0
}

# The longest Bash command the guard reads. Its time grows with the command,
# and Claude Code lets the call through when it stops the hook at its
# timeout, so a longer one is denied unread.
CMD_LIMIT=16384
# The longest Write, Edit or NotebookEdit path the guard reads, the most a
# path to a file can hold on the Mac; the path rules' time grows with it.
PATH_LIMIT=4096

# The input, read whole, as plain fields from one jq call. The fields are
# joined on the unit separator, so a field may hold a newline; a field that
# holds that separator or a NUL, which a command substitution drops, or a
# value that is not a string, makes jq fail, and the request is denied.
# "end" is last, and the here-string read adds a newline after it, so a jq
# that failed leaves it short.
# ISOLATION is an Agent call's tool_input.isolation.
# A command past CMD_LIMIT comes cut to it, with CMD_LONG set, and is read no
# further. NEVER is the never-list item the command names, by the rules
# below, or empty. WH_CALL is set when the command holds the word wh, in any
# case and behind any path, as written or once every ' " and backslash is
# removed and each backslash-newline joined (unquoted): a backslash the shell
# reads as a character, not a continuation, would hide a wh on the next line
# from the joined text alone. Read from Claude Code 2.1.332's
# bundle, not measured: before it matches excludedCommands, it strips
# safe-listed assignments (CI=, NODE_ENV=, TZ= and the like) and listed
# wrappers (env, timeout, time, nice, stdbuf, nohup, command, command -p,
# builtin, noglob, and gtimeout, gnice, gnohup, gstdbuf, gtime), and removes
# quotes and backslashes from the program word, so CI=1 w''h leaves the
# sandbox as wh does, and a wh call the guard did not see as one would run
# there unchecked. EXCLUDED is the program of the first line of run/excluded
# that lets the command out of the sandbox, and EXCLUDED_FILE the settings
# file the line names, by the same two texts and in any
# case: a line for an entry the user's or the managed Claude Code settings
# hold (_unattended_write_excluded in lib/52-unattended.sh). A prefix line
# lets out a command holding its program as a whole word: its characters
# matched as written, each ASCII punctuation mark escaped, and a whole word
# one with no letter, digit or _ on either side. An exact line lets out a
# command only when, read from the 2.1.332 bundle and not measured, each
# simple command in it comes to the program once Claude Code strips its
# safe-listed assignments and wrappers, a lone safe-listed assignment (CI=1)
# counting as one that does; each such simple command ends in the program,
# so the guard takes it as letting out a command in which a word that ends
# a piece, or comes before a word starting with #, is the program, without
# its directory. Claude Code matches the command without a redirect that
# only duplicates or closes a file descriptor (2>&1, 0<&1, >&2, 2>& 1,
# 2>&-), so the guard first takes out each digit run, then >& or <&, blanks,
# and a digit run, a digit run and - or a -, from both texts: make 2>&1 is
# make. Pieces are split at line breaks and ; & | ( ) < > ` { }, and words
# at blanks, each at a single character, which keeps the time linear; the
# blanks are a space, a tab, a carriage return and the Unicode spaces (a
# no-break space, a byte-order mark and the like). Claude Code 2.1.332
# keeps a command with one of those Unicode spaces in the sandbox (bundle
# read): reading them as blanks makes the guard deny docker followed by a
# no-break space, a conservative deny.
# EXCLUDED_BAD is set when run/excluded holds a line that is not
# "<exact|prefix> <program> <file>", and the Bash rules then deny every
# command. A path past PATH_LIMIT comes cut to it, with PATH_LONG set.
# UNSANDBOXED is set when tool_input.dangerouslyDisableSandbox is anything
# but false or absent, a string included, and DOMAINS when
# tool_input.allowed_domains is anything but absent, null or [].
#
# The never list: what the run must not do with nobody to approve it. The
# sandbox refuses each item in the run's shell; this list refuses it first,
# as a courtesy, with a message that tells the model to park the item. It
# reads no quotes, substitutions, wrappers or options. It splits the command
# into pieces at ; & | and line breaks, and reads of each piece its first
# three words, past leading NAME=value assignments: the program, without its
# directory, then the word after it (the verb after the command group, for
# gh), in any case. For wh, read the same words after the first -- too.
# This checks only the command text, never a script it names.
# The splits are at single characters (& | and a line
# break, codepoints 38, 124 and 10, turned into ;, and a tab, 9, into a
# space), which keeps jq's time linear in the command: a split at a regular
# expression grows with its square.
# run/excluded is read whole beside the input; EXCLUDED_READ is set when it
# is a file that could be read, and the Bash rules deny every command when
# it is not.
TOOL="" AGENT="" CMD="" FILE_PATH="" CMD_LONG="" NEVER="" WH_CALL="" EXCLUDED="" EXCLUDED_FILE="" PATH_LONG="" EXCLUDED_BAD="" UNSANDBOXED="" DOMAINS="" _end=""
EXCLUDED_WORDS="" EXCLUDED_READ=""
if [ -f "$RUN/excluded" ] && EXCLUDED_WORDS=$(cat -- "$RUN/excluded" 2>/dev/null); then
    EXCLUDED_READ=1
fi
input=$(cat)
record=$(printf '%s' "$input" | jq -j \
    --argjson limit "$CMD_LIMIT" --argjson path_limit "$PATH_LIMIT" --arg excluded "$EXCLUDED_WORDS" '
    def first_words:
        (first(range(length) as $k | select(.[$k] | test("\\A[A-Za-z_][A-Za-z0-9_]*=") | not) | $k) // length) as $i
        | .[$i:$i + 3] | map(split("/") | last | .[0:64] | ascii_downcase)
        | select(length > 0);
    def pieces:
        explode | map(if . == 38 or . == 124 or . == 10 then 59 elif . == 9 then 32 else . end) | implode
        | [split(";")[] | [split(" ")[] | select(length > 0)]
           | first_words as $words
           | $words, (select($words[0] == "wh")
                      | index("--") as $sep | select($sep != null)
                      | .[$sep + 1:] | first_words)];
    def unquoted:
        explode | . as $c
        | [range(length) as $k | $c[$k]
           | select(. != 39 and . != 34 and . != 92 and (. != 10 or $k == 0 or $c[$k - 1] != 92))]
        | implode;
    def whole_word:
        "(?<![A-Za-z0-9_])" + gsub("(?<c>[!-/:-@\\[-`{-~])"; "\\\(.c)") + "(?![A-Za-z0-9_])";
    def exclusions:
        [split("\n")[] | select(length > 0)
         | capture("\\A(?<kind>exact|prefix) (?<word>[^ ]+) (?<file>.+)\\z") // {bad: true}];
    def undup:
        if test("[<>]&") then gsub("(?<![0-9])[0-9]*[<>]&[ \\t]*(?:[0-9]+-?|-)"; " ") else . end;
    # Count quoted arguments and heredoc lines too. The simple-command rules
    # inferred from the 2.1.332 bundle were never measured, and the 2.1.346
    # strings do not establish which words Claude Code matches.
    def ends:
        undup | explode
        | map(if IN(59, 38, 124, 40, 41, 60, 62, 96, 123, 125) then 10
              elif IN(9, 13, 160, 5760, 8232, 8233, 8239, 8287, 12288, 65279) or (. >= 8192 and . <= 8203) then 32
              else . end)
        | implode | split("\n")[] | [split(" ")[] | select(length > 0)] | . as $w
        | ($w[-1] // empty), $w[range(length - 1) as $i | select($w[$i + 1] | startswith("#")) | $i]
        | (split("/") | last // "") | ascii_downcase;
    def gh_writes: "create", "merge", "close", "reopen", "edit", "delete", "delete-asset", "comment",
        "review", "ready", "lock", "unlock", "pin", "unpin", "transfer", "archive", "unarchive", "rename",
        "fork", "sync", "upload", "set", "add", "remove", "enable", "disable", "run", "rerun", "cancel",
        "revert", "develop", "update-branch", "clone", "copy", "link", "unlink", "mark-template",
        "item-add", "item-create", "item-edit", "item-delete", "item-archive", "field-create", "field-delete";
    def never:
        if .[0] == "git" and .[1] == "push" then "git push"
        elif .[0] == "gh" and (.[2] | IN(gh_writes)) then "gh write"
        elif (.[0] | IN("npm", "pnpm", "yarn", "bun")) and .[1] == "publish" then "npm publish"
        elif (.[0] | IN("sudo", "doas")) then "sudo"
        elif .[0] == "install.sh" then "install.sh"
        elif (.[0] | IN("bash", "sh", "zsh", "dash", "ksh", "source", ".")) and .[1] == "install.sh" then "install.sh"
        elif .[0] == "cs" and (.[1] | IN("-rm", "-remove")) then "cs -rm"
        elif .[0] == "cs" and .[1] == "-update" then "cs -update"
        elif .[0] == "cs" and .[1] == "-msg" then "cs -msg"
        else empty end;
    ($excluded | exclusions) as $ex
    | (.tool_input.dangerouslyDisableSandbox // false) as $unsandboxed
    | .tool_input.allowed_domains as $domains
    | [.tool_name, .agent_id, .tool_input.command,
     (if .tool_name == "NotebookEdit" then .tool_input.notebook_path else .tool_input.file_path end),
     .tool_input.isolation]
    | map(if . == null then "" elif type == "string" then . else error("not a string") end)
    | if any(.[]; index("\u0000") != null or index("\u001f") != null) then error("a separator in a field") else . end
    | if (.[2] | length) > $limit then .[2] |= .[0:$limit] | . + ["long", "", "", "", ""]
      else (.[2] | pieces) as $pieces | .[2] as $c | (.[2] | unquoted) as $u
        | (if any($ex[]; .kind == "exact") then reduce ($c, $u | ends) as $e ({}; .[$e] = true) else {} end) as $ends
        | . + ["", ([$pieces[] | never][0] // ""),
               (if ($c | test("\\bwh\\b"; "i")) or ($u | test("\\bwh\\b"; "i")) then "wh" else "" end),
               (first($ex[] | select(.bad | not) | (.word | ascii_downcase) as $w
                      | select(if .kind == "exact" then $ends | has($w)
                               else (.word | whole_word) as $re | ($c | test($re; "i")) or ($u | test($re; "i")) end)
                      | [.word, .file]) // ["", ""])[]] end
    | if (.[3] | length) > $path_limit then .[3] |= .[0:$path_limit] | . + ["long"] else . + [""] end
    | . + [if any($ex[]; .bad) then "bad" else "" end, if $unsandboxed == false then "" else "unsandboxed" end,
           if $domains == null or $domains == [] then "" else "domains" end]
    | join("\u001f") + "\u001fend"' 2>/dev/null) || record=""
if [ -n "$record" ]; then
    IFS=$'\037' read -r -d '' TOOL AGENT CMD FILE_PATH ISOLATION CMD_LONG NEVER WH_CALL EXCLUDED EXCLUDED_FILE PATH_LONG EXCLUDED_BAD UNSANDBOXED DOMAINS _end <<< "$record" || true
fi
[ -z "$EXCLUDED_BAD" ] || EXCLUDED_READ=""
[ "$_end" = "end$_nl" ] || _deny "$UNREADABLE" "unreadable input"
[ -d "$RUN" ] && [ -d "$SESSION" ] \
    || _deny "$GUARD: the run's folder $RUN or its session $SESSION is gone." "run gone"

# --- Bash: the never list and the wh rule ---

# Even a filename such as notes/wh.md can trigger WH_CALL.
# The program-word rules inferred from the 2.1.332 bundle were never
# measured, and the 2.1.346 strings leave them uncertain.

# The shape of a wh call the guard lets run: the whole command, trimmed, is
# wh, an optional host, --, and a command.
WH_SHAPE='^wh([[:space:]]+[A-Za-z0-9][A-Za-z0-9._-]*)?[[:space:]]+--[[:space:]]+[^[:space:]]'

_never_message() {  # rule
    printf '%s: "%s" is on the run'"'"'s never list. Nobody is here to approve it, so leave it for the report in %s/parked.md. If the words are text in a message or a pattern, pass that text from a file instead.' "$GUARD" "$1" "$NOTES"
}

_excluded_message() {  # word, settings file
    printf '%s: "%s", in sandbox.excludedCommands of the Claude Code settings file %s, lets this command run outside the run'"'"'s sandbox. The run must not use it; leave the job for the report in %s/parked.md.' "$GUARD" "$1" "$2" "$NOTES"
}

# Whether a * of an ## Allowed commands pattern may stand for <text>: it
# holds none of ' " ` $ \ ; & | < > ( ) or a line break, so the text a *
# matches cannot quote, substitute, chain, pipe, redirect or group, and
# carries no command or redirect the brief did not write.
_span_ok() {  # text
    case "$1" in
        *[\'\"\`\$\\\;\&\|\<\>\(\)"$_nl"]*) return 1 ;;
    esac
    return 0
}

# Whether <text> matches <pattern>: each * stands for text _span_ok takes,
# and every other character of the pattern stands for itself. The literal
# parts between the *s are found left to right, each at its first place
# after the one before; a match, if there is one, has each part there, since
# the text a later place would leave to the * before it holds what the first
# place leaves after it. Each step is one search for a literal, so the time
# grows with the text, not with a power of it.
_pattern_matches() {  # pattern, text
    local pattern="$1" text="$2" part span
    case "$pattern" in
        *'*'*) ;;
        *) [ "$text" = "$pattern" ]; return ;;
    esac
    part="${pattern%%'*'*}"
    case "$text" in
        "$part"*) ;;
        *) return 1 ;;
    esac
    text="${text:${#part}}"
    pattern="${pattern#*'*'}"
    while :; do
        case "$pattern" in
            *'*'*) ;;
            *) break ;;
        esac
        part="${pattern%%'*'*}"
        pattern="${pattern#*'*'}"
        [ -n "$part" ] || continue
        span="${text%%"$part"*}"
        [ "${#span}" -lt "${#text}" ] || return 1
        _span_ok "$span" || return 1
        text="${text:${#span} + ${#part}}"
    done
    # What is left of the pattern is its last literal part, which ends the text.
    [ "${#text}" -ge "${#pattern}" ] || return 1
    span="${text:0:${#text} - ${#pattern}}"
    [ "${text:${#span}}" = "$pattern" ] || return 1
    _span_ok "$span"
}

# The first ## Allowed commands pattern of the frozen brief that matches the
# whole command, trimmed, in _ALLOWED; fails when none does.
_ALLOWED=""
_allowed() {
    local cmd pattern patterns=""
    cmd="${CMD#"${CMD%%[![:space:]]*}"}"
    cmd="${cmd%"${cmd##*[![:space:]]}"}"
    if _load_shared; then
        patterns=$(cs_brief_items "$RUN/brief.md" "Allowed commands" 2>/dev/null) || patterns=""
    fi
    while IFS= read -r pattern; do
        [ -n "$pattern" ] || continue
        if _pattern_matches "$pattern" "$cmd"; then
            _ALLOWED="$pattern"
            return 0
        fi
    done <<EOF
$patterns
EOF
    return 1
}

# The checks of a Bash command, which a Monitor command and a skill's inline
# shell command meet too: Monitor runs its command through the same sandbox
# decision, and a skill's command runs as a Bash call that only the
# PreSkillShellCommand hooks see.
# A command that asks to leave the sandbox, or for hosts the brief's
# ## Sandbox does not list, is denied, and so is one past
# CMD_LIMIT, unread, and one that names a never-list item; and every
# command is when run/excluded cannot be read. A
# wh call leaves the sandbox, so a command holding the word wh passes only
# as one wh <host> -- <command> that an ## Allowed commands pattern matches,
# or as one of the three whole commands that ask where wh is without
# running it. The wh rule comes before the excluded rule: the command of a
# bare listed wh call runs on the workhorse, not in the run's shell, so it
# may name a program run/excluded lists. Any other command that run/excluded
# says would run outside the sandbox is denied.
_check_bash() {
    local trimmed
    [ -z "$UNSANDBOXED" ] || _deny "$UNSANDBOXED_DENIAL" "unsandboxed"
    [ -z "$DOMAINS" ] || _deny "$DOMAINS_DENIAL" "allowed_domains"
    [ -z "$CMD_LONG" ] \
        || _deny "$GUARD: the command is longer than $CMD_LIMIT characters, more than it checks in time. Put long content in a file with Write, and run that file." "too long"
    [ -z "$NEVER" ] || _deny "$(_never_message "$NEVER")" "never: $NEVER"
    [ -n "$EXCLUDED_READ" ] || _deny "$EXCLUDED_UNREADABLE" "excluded: unreadable"
    if [ -n "$WH_CALL" ]; then
        trimmed="${CMD#"${CMD%%[![:space:]]*}"}"
        trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
        case "$trimmed" in
            'command -v wh'|'type wh'|'which wh') ;;
            *)
                if [[ $trimmed =~ $WH_SHAPE ]] && _allowed; then
                    return 0
                fi
                _deny "$WH_DENIAL" "wh: not allowed"
                ;;
        esac
    fi
    [ -z "$EXCLUDED" ] || _deny "$(_excluded_message "$EXCLUDED" "$EXCLUDED_FILE")" "excluded: $EXCLUDED"
}

# A prompt for a Bash command that passed the never list and the wh rule is
# approved when an ## Allowed commands pattern of the frozen brief matches
# the whole command (_allowed), and denied with the reroute otherwise.
_check_allowlist() {
    if _allowed; then
        _allow "allowed: $_ALLOWED"
    fi
    _deny "$UNLISTED_DENIAL" "not allowed"
}

# --- Write, Edit and NotebookEdit: the session, run/ and the verdict ---

# The path a Write, Edit or NotebookEdit names, with empty and . components
# dropped, in _PATH; fails with the reason in _WHY when the guard cannot
# check it. Only a path absolute as given is checked: Claude Code reads any
# other against its own working directory, or expands a leading ~, and the
# guard cannot know the result for certain.
_PATH="" _WHY=""
_normal_path() {  # path
    local p="$1" seg out=""
    local -a segs
    case "$p" in
        '') _WHY="empty"; return 1 ;;
        /*) ;;
        *) _WHY="not absolute"; return 1 ;;
    esac
    case "$p" in *"$_nl"*) _WHY="a newline"; return 1 ;; esac
    IFS=/ read -r -a segs <<< "$p"
    for seg in ${segs[@]+"${segs[@]}"}; do
        case "$seg" in
            ''|.) ;;
            ..) _WHY="a .. component"; return 1 ;;
            *) out="$out/$seg" ;;
        esac
    done
    _PATH="${out:-/}"
}

# The nearest level of an absolute path that exists, in _EXISTING, and the
# rest of the path below it, in _BELOW.
_EXISTING="" _BELOW=""
_split_existing() {  # path
    _EXISTING="$1" _BELOW=""
    while [ "$_EXISTING" != / ] && [ ! -e "$_EXISTING" ] && [ ! -L "$_EXISTING" ]; do
        _BELOW="${_EXISTING##*/}${_BELOW:+/$_BELOW}"
        _EXISTING="${_EXISTING%/*}"
        [ -n "$_EXISTING" ] || _EXISTING=/
    done
}

_unchecked() {  # why
    _deny "$GUARD: it cannot check the path $FILE_PATH ($1); write to a plain path inside the session." "unchecked path: $1"
}

# Whether the written file, _TARGET_EXISTING and _TARGET_BELOW as
# _check_write splits it, is <session>/<file>: the level of each that exists
# is one directory (-ef), and the rest matches without regard to case, as the
# Mac's file system ignores it.
_TARGET_EXISTING="" _TARGET_BELOW=""
_is_session_file() {  # file, relative to the session
    local name="${1##*/}" found=1
    _split_existing "$SESSION/${1%/*}"
    shopt -s nocasematch
    if [[ $_TARGET_BELOW == "${_BELOW:+$_BELOW/}$name" ]] && [ "$_TARGET_EXISTING" -ef "$_EXISTING" ]; then
        found=0
    fi
    shopt -u nocasematch
    return "$found"
}

# A Write, Edit or NotebookEdit lands inside the session and outside run/,
# judged by the real directories above the target, compared by identity
# (-ef), so a link, a spelling or a case-insensitive file system cannot carry
# it elsewhere. No writer changes Claude Code's settings for the session, or
# any path with a component named .git, in any case, as written or as
# resolved: a .git folder holds the hooks git runs for whoever commits next
# and the config that can name others, and a .git file points git at such a
# folder. Nor does any writer put a file in a folder named .claude, in any
# case, below the session, as resolved: Claude Code loads the skills,
# commands, agents and settings it runs from there, and a skill's inline
# shell command runs past PreToolUse. Only the part of the path below the
# session counts, so a session that lies under a .claude folder still
# writes its own files. The main agent, which carries no agent_id, does
# not write notes/verdict. This legacy check is a courtesy. Stop reads
# only the verdict recorded by SubagentStop outside the session.
_check_write() {
    local parent real level inside="" below
    [ -z "$PATH_LONG" ] \
        || _deny "$GUARD: it cannot check a path longer than $PATH_LIMIT characters; write to a plain path inside the session." "unchecked path: too long"
    _normal_path "$FILE_PATH" || _unchecked "$_WHY"
    [ ! -L "$_PATH" ] || _unchecked "a link"
    parent="${_PATH%/*}"
    [ -n "$parent" ] || parent=/
    _split_existing "$parent"
    [ -d "$_EXISTING" ] || _unchecked "not under a directory"
    real=$(cd -P -- "$_EXISTING" 2>/dev/null && pwd -P && printf x) || _unchecked "not under a directory"
    real="${real%x}"
    real="${real%"$_nl"}"
    case "$real" in *"$_nl"*) _unchecked "a newline" ;; esac
    _TARGET_EXISTING="$_EXISTING"
    _TARGET_BELOW="${_BELOW:+$_BELOW/}${_PATH##*/}"
    level="$real"
    while :; do
        if [ "$level" -ef "$RUN" ]; then
            _deny "$GUARD: $FILE_PATH is in the run's own folder, which only cs writes." "run folder"
        fi
        if [ "$level" -ef "$SESSION" ]; then
            inside=1
            break
        fi
        [ "$level" != / ] || break
        level="${level%/*}"
        [ -n "$level" ] || level=/
    done
    [ -n "$inside" ] \
        || _deny "$GUARD: $FILE_PATH is outside the session, $SESSION; the run writes only inside it." "outside the session"
    shopt -s nocasematch
    if [[ "$_PATH/" == */.git/* || "${real%/}/$_TARGET_BELOW/" == */.git/* ]]; then
        shopt -u nocasematch
        _deny "$GUARD: $FILE_PATH is a .git file or inside a .git folder, where git finds the hooks it runs for whoever commits next." ".git"
    fi
    shopt -u nocasematch
    if _is_session_file .claude/settings.json || _is_session_file .claude/settings.local.json; then
        _deny "$GUARD: $FILE_PATH is Claude Code's settings for the session, which the run does not change." "claude settings"
    fi
    # level is the session's directory here, and real begins with it.
    below="${real:${#level}}/$_TARGET_BELOW/"
    shopt -s nocasematch
    if [[ "$below" == */.claude/* ]]; then
        shopt -u nocasematch
        _deny "$GUARD: $FILE_PATH is in a .claude folder, where Claude Code loads the skills, commands, agents and settings it runs, which the run does not change. If the job needs it changed, leave it for the report in $NOTES/parked.md." ".claude"
    fi
    shopt -u nocasematch
    [ -z "$AGENT" ] || return 0
    # Keep the old path protected too if private appeared mid-run.
    if _is_session_file "$NOTES/verdict" ||
        { [ "$NOTES" != .cs/local/unattended/notes ] && _is_session_file .cs/local/unattended/notes/verdict; }; then
        _deny "$VERDICT_DENIAL" "verdict without agent_id"
    fi
}

case "$EVENT:$TOOL" in
    PreToolUse:Bash|PreToolUse:Monitor) _check_bash ;;
    PreToolUse:Write|PreToolUse:Edit|PreToolUse:NotebookEdit) _check_write ;;
    PreToolUse:Agent) [ "$ISOLATION" != remote ] || _deny "$AGENT_REMOTE_DENIAL" "remote agent" ;;
    PermissionRequest:Bash) _check_bash; _check_allowlist ;;
    PermissionRequest:*) _deny "$GUARD: nobody is here to approve $TOOL. Do it another way, or note it in $NOTES/parked.md." "no approval for $TOOL" ;;
    PreSkillShellCommand:Bash) _check_bash ;;
    PreSkillShellCommand:*) _deny "$GUARD: a skill's $TOOL command does not run in an unattended run. Leave the job for the report in $NOTES/parked.md." "skill: $TOOL" ;;
esac
exit 0
