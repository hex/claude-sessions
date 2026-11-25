#!/usr/bin/env bash
# ABOUTME: The unattended run's guard, on PreToolUse, PermissionRequest and PostToolUse from run/settings.json
# ABOUTME: Keeps writes in the session and out of run/ and .git, refuses the never list, lets a wh call run and answers prompts only from the brief's allowlist

set -euo pipefail

# run/settings.json starts the guard as
#   unattended-guard.sh pre|perm|post <run folder> <session dir>
# (_unattended_write_settings in lib/52-unattended.sh). It reads the hook
# input once, with one jq call, into plain fields, and never evaluates any of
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
# number starts again.
if [ "$ROLE" = post ]; then
    cat > /dev/null
    [ -d "$RUN" ] || exit 0
    n=0
    [ ! -f "$RUN/tools" ] || IFS= read -r n < "$RUN/tools" || true
    case "$n" in ''|*[!0-9]*|??????????*) n=0 ;; esac
    tmp=$(mktemp "$RUN/.tools.XXXXXX" 2>/dev/null) || exit 0
    printf '%s\n' "$((10#$n + 1))" > "$tmp" && mv -f "$tmp" "$RUN/tools" || rm -f "$tmp"
    exit 0
fi

case "$ROLE" in
    pre) EVENT=PreToolUse ;;
    perm) EVENT=PermissionRequest ;;
    *) echo "unattended-guard: unknown role '$ROLE'; expected pre, perm or post" >&2; exit 2 ;;
esac

GUARD="Denied by the unattended run's guard"
UNREADABLE="$GUARD: it could not read the request."
REROUTE="write the steps to a script in the worktree and run \`wh <host> -- bash <script>\`"
WH_DENIAL="$GUARD: a wh call leaves the sandbox, so it runs only as one \`wh <host> -- <command>\` that a pattern under the brief's ## Allowed commands matches, where a * stands for text with no quote, \$, backslash, ; & | < > ( ) or line break. Write the steps to a script in the worktree and run \`wh <host> -- bash <script>\` if a pattern allows that; if none does, leave the job for the report in .cs/local/unattended/notes/parked.md."
UNLISTED_DENIAL="$GUARD: nobody is here to approve this, and no pattern under the brief's ## Allowed commands matches it. Do it another way, or if it must run on a workhorse, $REROUTE."
VERDICT_DENIAL="$GUARD: only the verifier subagent writes notes/verdict."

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
# log reads: the tool, the command (Bash) or the path (any other tool), the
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
            + (if $tool == "Bash" then {command: $command} else {path: $path} end)
            + {agent_id: $agent, rule: $rule}' || true
    } 2>/dev/null
}

# Claude Code's deny for this role, then the log, then exit. The message
# goes through jq; should that fail, the fixed deny below still goes out,
# since a PreToolUse hook that exits with no answer lets the call through.
_deny() {  # message, rule
    jq -nc --arg event "$EVENT" --arg m "$1" '
        if $event == "PreToolUse"
        then {hookSpecificOutput: {hookEventName: $event, permissionDecision: "deny", permissionDecisionReason: $m}}
        else {hookSpecificOutput: {hookEventName: $event, decision: {behavior: "deny", message: $m}}} end' 2>/dev/null \
        || _deny_fixed
    _log unattended_denied "$2" < /dev/null > /dev/null 2>&1 &
    exit 0
}
_deny_fixed() {
    if [ "$EVENT" = PreToolUse ]; then
        printf '%s\n' "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"$UNREADABLE\"}}"
    else
        printf '%s\n' "{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"deny\",\"message\":\"$UNREADABLE\"}}}"
    fi
}

_allow() {  # rule
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    _log unattended_approved "$1" < /dev/null > /dev/null 2>&1 &
    exit 0
}

# What chains, redirects or substitutes in a command: ; & | < > a line break,
# a backquote and $(. The part of a command an ## Allowed commands pattern's
# * or ? matches holds none of them (_check_allowlist).
CHAIN_RE="[;&|<>\`${_nl}]|\\\$\\("

# The longest Bash command the guard reads. Its time grows with the command,
# and Claude Code lets the call through when it stops the hook at its
# timeout, so a longer one is denied unread.
CMD_LIMIT=16384
# The longest Write, Edit or NotebookEdit path the guard reads, the most a
# path to a file can hold on the Mac; the path rules' time grows with it.
PATH_LIMIT=4096

# The input, as plain fields. The fields are joined on the unit separator and
# the record ends in a NUL, so a field may hold a newline; a field that holds
# either separator, or a value that is not a string, makes jq fail, and the
# request is denied. "end" is last, so a jq that failed leaves it empty.
# A command past CMD_LIMIT comes cut to it, with CMD_LONG set, and is read no
# further. NEVER is the never-list item the command names, by the rules
# below, or empty. WH_CALL is set when a piece of the command runs wh.
# CMD_CHAIN is what CHAIN_RE finds in the command, trimmed, in order. A path
# past PATH_LIMIT comes cut to it, with PATH_LONG set.
#
# The never list: what the run must not do with nobody to approve it. The
# sandbox refuses each item in the run's shell; this list refuses it first,
# as a courtesy, with a message that tells the model to park the item. It
# reads no quotes, substitutions, wrappers or options. It splits the command
# into pieces at ; & | and line breaks, and reads of each piece its first
# three words, past leading NAME=value assignments: the program, without its
# directory, then the word after it (the verb after the command group, for
# gh), in any case. The splits are at single characters (& | and a line
# break, codepoints 38, 124 and 10, turned into ;, and a tab, 9, into a
# space), which keeps jq's time linear in the command: a split at a regular
# expression grows with its square.
TOOL="" AGENT="" CMD="" FILE_PATH="" CMD_LONG="" NEVER="" WH_CALL="" CMD_CHAIN="" PATH_LONG="" _end=""
IFS=$'\037' read -r -d '' TOOL AGENT CMD FILE_PATH CMD_LONG NEVER WH_CALL CMD_CHAIN PATH_LONG _end < <(jq -j \
    --argjson limit "$CMD_LIMIT" --argjson path_limit "$PATH_LIMIT" --arg chain "$CHAIN_RE" '
    def pieces:
        explode | map(if . == 38 or . == 124 or . == 10 then 59 elif . == 9 then 32 else . end) | implode
        | [split(";")[] | [split(" ")[] | select(length > 0)]
           | (first(range(length) as $k | select(.[$k] | test("\\A[A-Za-z_][A-Za-z0-9_]*=") | not) | $k) // length) as $i
           | .[$i:$i + 3] | map(split("/") | last | .[0:64] | ascii_downcase)
           | select(length > 0)];
    def gh_writes: "create", "merge", "close", "reopen", "edit", "delete", "delete-asset", "comment",
        "review", "ready", "lock", "unlock", "pin", "unpin", "transfer", "archive", "unarchive", "rename",
        "fork", "sync", "upload", "set", "add", "remove", "enable", "disable", "run", "rerun", "cancel",
        "revert", "develop", "update-branch", "clone", "copy", "link", "unlink", "mark-template",
        "item-add", "item-create", "item-edit", "item-delete", "item-archive", "field-create", "field-delete";
    def never:
        if .[0] == "git" and .[1] == "push" then "git push"
        elif .[0] == "gh" and (.[2] | IN(gh_writes)) then "gh write"
        elif (.[0] | IN("npm", "pnpm", "yarn", "bun")) and .[1] == "publish" then "npm publish"
        elif .[0] == "sudo" then "sudo"
        elif .[0] == "install.sh" then "install.sh"
        elif (.[0] | IN("bash", "sh", "zsh", "dash", "ksh", "source", ".")) and .[1] == "install.sh" then "install.sh"
        elif .[0] == "cs" and (.[1] | IN("-rm", "-remove")) then "cs -rm"
        elif .[0] == "cs" and .[1] == "-update" then "cs -update"
        elif .[0] == "cs" and .[1] == "-msg" then "cs -msg"
        else empty end;
    [.tool_name, .agent_id, .tool_input.command,
     (if .tool_name == "NotebookEdit" then .tool_input.notebook_path else .tool_input.file_path end)]
    | map(if . == null then "" elif type == "string" then . else error("not a string") end)
    | if any(.[]; index("\u0000") != null or index("\u001f") != null) then error("a separator in a field") else . end
    | if (.[2] | length) > $limit then .[2] |= .[0:$limit] | . + ["long", "", "", ""]
      else (.[2] | pieces) as $pieces
        | . + ["", ([$pieces[] | never][0] // ""), (if any($pieces[]; .[0] == "wh") then "wh" else "" end),
               (.[2] | sub("^[[:space:]]+"; "") | sub("[[:space:]]+$"; "") | [match($chain; "g").string] | join(""))] end
    | if (.[3] | length) > $path_limit then .[3] |= .[0:$path_limit] | . + ["long"] else . + [""] end
    | join("\u001f") + "\u001fend\u0000"' 2>/dev/null) || true
[ "$_end" = end ] || _deny "$UNREADABLE" "unreadable input"
[ -d "$RUN" ] && [ -d "$SESSION" ] \
    || _deny "$GUARD: the run's folder $RUN or its session $SESSION is gone." "run gone"

# --- Bash: the never list and the wh rule ---

# The shape of a wh call the guard lets run: the whole command, trimmed, is
# wh, an optional host, --, and a command.
WH_SHAPE='^wh([[:space:]]+[A-Za-z0-9][A-Za-z0-9._-]*)?[[:space:]]+--[[:space:]]+[^[:space:]]'

_never_message() {  # rule
    printf '%s: "%s" is on the run'"'"'s never list. Nobody is here to approve it, so leave it for the report in .cs/local/unattended/notes/parked.md. If the words are text in a message or a pattern, pass that text from a file instead.' "$GUARD" "$1"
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

# A command past CMD_LIMIT is denied unread, and one that names a never-list
# item is denied. A wh call leaves the sandbox, so it passes only as one
# wh <host> -- <command> that an ## Allowed commands pattern matches.
_check_bash() {
    local trimmed
    [ -z "$CMD_LONG" ] \
        || _deny "$GUARD: the command is longer than $CMD_LIMIT characters, more than it checks in time. Put long content in a file with Write, and run that file." "too long"
    [ -z "$NEVER" ] || _deny "$(_never_message "$NEVER")" "never: $NEVER"
    [ -n "$WH_CALL" ] || return 0
    trimmed="${CMD#"${CMD%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    if ! [[ $trimmed =~ $WH_SHAPE ]] || ! _allowed; then
        _deny "$WH_DENIAL" "wh: not allowed"
    fi
}

# What CHAIN_RE finds in <pattern>, in order, in _CHAIN. A pattern is one
# line of the brief, so this walks a few dozen characters at most.
_CHAIN=""
_chain_of() {  # pattern
    local rest="$1"
    _CHAIN=""
    while [[ $rest =~ $CHAIN_RE ]]; do
        _CHAIN="$_CHAIN${BASH_REMATCH[0]}"
        rest="${rest#*"${BASH_REMATCH[0]}"}"
    done
}

# A prompt for a Bash command that passed the never list and the wh rule is
# approved when one ## Allowed commands pattern of the frozen brief matches
# the whole command, trimmed, and holds what CHAIN_RE finds in the command,
# in the same order. Each of those the command holds is then matched by the
# same character written in the pattern, so a * or ? matches none of them
# and cannot stretch over a chain or a redirect the brief did not write.
# Denied with the reroute otherwise.
_check_allowlist() {
    local cmd pattern patterns=""
    cmd="${CMD#"${CMD%%[![:space:]]*}"}"
    cmd="${cmd%"${cmd##*[![:space:]]}"}"
    if _load_shared; then
        patterns=$(cs_brief_items "$RUN/brief.md" "Allowed commands" 2>/dev/null) || patterns=""
    fi
    while IFS= read -r pattern; do
        [ -n "$pattern" ] || continue
        _chain_of "$pattern"
        [ "$_CHAIN" = "$CMD_CHAIN" ] || continue
        # shellcheck disable=SC2053  # the pattern is a glob on purpose
        if [[ $cmd == $pattern ]]; then
            _allow "allowed: $pattern"
        fi
    done <<EOF
$patterns
EOF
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
# it elsewhere. No writer changes Claude Code's settings for the session, a
# .git/hooks folder, whose scripts git runs for whoever commits next, or a
# .git/config, which can name another hooks folder. The main agent, which
# carries no agent_id, does not write notes/verdict.
_check_write() {
    local parent real level inside=""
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
    if [[ "${real%/}/$_TARGET_BELOW/" == */.git/hooks/* ]]; then
        shopt -u nocasematch
        _deny "$GUARD: $FILE_PATH is in a .git/hooks folder, whose scripts git runs for whoever commits next." "git hooks"
    fi
    if [[ "${real%/}/$_TARGET_BELOW" == */.git/config ]]; then
        shopt -u nocasematch
        _deny "$GUARD: $FILE_PATH is a .git/config, which can name the hooks git runs for whoever commits next." "git config"
    fi
    shopt -u nocasematch
    if _is_session_file .claude/settings.json || _is_session_file .claude/settings.local.json; then
        _deny "$GUARD: $FILE_PATH is Claude Code's settings for the session, which the run does not change." "claude settings"
    fi
    [ -z "$AGENT" ] || return 0
    ! _is_session_file .cs/local/unattended/notes/verdict || _deny "$VERDICT_DENIAL" "verdict without agent_id"
}

case "$EVENT:$TOOL" in
    PreToolUse:Bash) _check_bash ;;
    PreToolUse:Write|PreToolUse:Edit|PreToolUse:NotebookEdit) _check_write ;;
    PermissionRequest:Bash) _check_bash; _check_allowlist ;;
    PermissionRequest:*) _deny "$GUARD: nobody is here to approve $TOOL. Do it another way, or note it in .cs/local/unattended/notes/parked.md." "no approval for $TOOL" ;;
esac
exit 0
