#!/usr/bin/env bash
# ABOUTME: The unattended run's guard, on PreToolUse, PermissionRequest and PostToolUse from run/settings.json
# ABOUTME: Keeps writes in the session and out of run/, holds the never list and the bare-wh rule, answers prompts from the brief's allowlist

set -euo pipefail

# run/settings.json starts the guard as
#   unattended-guard.sh pre|perm|post <run folder> <session dir>
# (_unattended_write_settings in lib/52-unattended.sh). It reads the hook
# input once, with one jq call, into plain fields, and never evaluates any of
# them: every rule below is a test over those fields. The never list is
# checked before the allowlist, so no pattern approves what it names.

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
LOCAL_REROUTE="Write the steps to a script in the worktree with Write, and run that script."
WH_DENIAL="$GUARD: a wh call leaves the sandbox only as one bare \`wh <host> -- <command>\`, with no redirect, chain or substitution. Write the steps to a script in the worktree and run \`wh <host> -- bash <script>\`."
UNLISTED_DENIAL="$GUARD: nobody is here to approve this, and no pattern under the brief's ## Allowed commands matches it. Do it another way, or if it must run on a workhorse, $REROUTE."
VERDICT_DENIAL="$GUARD: only the verifier subagent writes notes/verdict."

_nl='
'
_cr=$'\r'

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

# A substitution in a Bash command, SUBST: a $( ) with one level of
# parentheses inside it (a nested $( ), a subshell, an arithmetic $(( ))),
# or a backquoted one. The never list reads one as a single piece of a word;
# a command holding a $( or a backquote that SUBST does not close is denied,
# since the verb after it could not be found.
_quoted="(\"[^\"]*\"|'[^']*')"
_esc="\\\\(.|${_nl})"
_in_sub="(${_quoted}|${_esc}|[^()\"'\\\\])"
SUBST="\\\$\\((${_in_sub}|\\(${_in_sub}*\\))*\\)|\`[^\`]*\`"

# What chains, redirects or substitutes in a command: ; & | < > a line break,
# a backquote and $(. The part of a command an ## Allowed commands pattern's
# * or ? matches holds none of them (_check_allowlist).
CHAIN_RE="[;&|<>\`${_nl}]|\\\$\\("

# The longest Bash command the rules read. Their time grows with the
# command, and Claude Code lets the call through when it stops the hook at
# its timeout, so a longer one is denied unread; and a check still going at
# GUARD_DEADLINE seconds denies (_in_time).
CMD_LIMIT=16384
GUARD_DEADLINE=5
# The longest Write, Edit or NotebookEdit path the guard reads, the most a
# path to a file can hold on the Mac; the path rules' time grows with it.
PATH_LIMIT=4096

# The input, as plain fields. The fields are joined on the unit separator and
# the record ends in a NUL, so a field may hold a newline; a field that holds
# either separator, or a value that is not a string, makes jq fail, and the
# request is denied. "end" is last, so a jq that failed leaves it empty.
# A command past CMD_LIMIT comes cut to it, with CMD_LONG set. JOINED is the
# command as the shell reads it once each backslash-newline is removed, and
# empty when it holds none; joined here, in one pass, since bash's own
# replace takes seconds over a long command. SUBST_OPEN is set when the
# command holds a $( or a backquote that SUBST does not close. CMD_CHAIN is
# what CHAIN_RE finds in the command, trimmed, in order. A path past
# PATH_LIMIT comes cut to it, with PATH_LONG set.
TOOL="" AGENT="" CMD="" FILE_PATH="" JOINED="" CMD_LONG="" SUBST_OPEN="" CMD_CHAIN="" PATH_LONG="" _end=""
IFS=$'\037' read -r -d '' TOOL AGENT CMD FILE_PATH JOINED CMD_LONG SUBST_OPEN CMD_CHAIN PATH_LONG _end < <(jq -j \
    --argjson limit "$CMD_LIMIT" --argjson path_limit "$PATH_LIMIT" --arg sub "$SUBST" --arg chain "$CHAIN_RE" '
    [.tool_name, .agent_id, .tool_input.command,
     (if .tool_name == "NotebookEdit" then .tool_input.notebook_path else .tool_input.file_path end)]
    | map(if . == null then "" elif type == "string" then . else error("not a string") end)
    | if any(.[]; index("\u0000") != null or index("\u001f") != null) then error("a separator in a field") else . end
    | if (.[2] | length) > $limit then .[2] |= .[0:$limit] | . + ["", "long", "", ""]
      else . + [(.[2] | split("\\\n") | if length > 1 then join("") else "" end), "",
                (if .[2] | gsub($sub; "") | test("\\$\\(|`") then "open" else "" end),
                (.[2] | sub("^[[:space:]]+"; "") | sub("[[:space:]]+$"; "") | [match($chain; "g").string] | join(""))] end
    | if (.[3] | length) > $path_limit then .[3] |= .[0:$path_limit] | . + ["long"] else . + [""] end
    | join("\u001f") + "\u001fend\u0000"' 2>/dev/null) || true
[ "$_end" = end ] || _deny "$UNREADABLE" "unreadable input"
[ -d "$RUN" ] && [ -d "$SESSION" ] \
    || _deny "$GUARD: the run's folder $RUN or its session $SESSION is gone." "run gone"

# --- Bash: the never list and the bare-wh rule ---

# The never list fails closed: a command whose text could run a listed verb
# is denied, at the cost of one rerouted command when the words were only
# text. Its rules are regular expressions over the command, built from these
# parts. A word: pieces that hold their own blanks (a quoted string, an
# escaped character, a substitution), the & of a redirect (2>&1), and any
# other character up to a blank or a control operator. An argument: a word
# that does not start with -. An option: a word that does, with the one
# argument it may take, so a verb is found past the options before it.
_q="(${_quoted}|${_esc}|${SUBST})"
_c="[^[:space:];&|()\"'\`]"
_w="(${_q}|[<>]&|${_c})+"
_arg="(${_q}|[^-[:space:];&|()\"'\`])(${_q}|[<>]&|${_c})*"
_opt="-(${_q}|[<>]&|${_c})*([[:space:]]+${_arg})?"
# Where a command starts: the start, a line break, a control operator, an
# opening bracket (a subshell, a group), the ) of a case arm, a backquote, a
# quote (a command handed to bash -c), find's -exec and its kin, or the --
# before wh's command (wh, its host, --), never another --, which only ends a
# program's options. Another ) starts a command only with no blank after it,
# as in $(true)git: the word after <(bash build.sh) and a blank is an
# argument.
# Then what runs the command after it: an assignment, a redirect, a shell
# keyword, or a program that runs the words after its own (env, nice, a
# timeout, xargs, ssh, npx, eval, op, mise, uv, docker, git submodule
# foreach and their kin), with any words of its own, or command with no
# option holding v (command -v and -V only name a program).
# Then a path to the program.
_case_arm="(in|;;|;&)[[:space:]]+\\(?[^()${_nl};]*\\)"
_start="((^|[${_nl};&|({}!\`\"']|${_case_arm}|[[:space:]]-(exec|execdir|ok|okdir)[[:space:]]|wh([[:space:]]+[^[:space:]]+)?[[:space:]]+--[[:space:]])[[:space:]]*|\\))"
_runner="([^[:space:]]*/)?((env|builtin|exec|eval|nohup|time|nice|caffeinate|g?timeout|stdbuf|xargs|ssh|npx|bunx|op|mise|uv|direnv|watch|flock|setsid|parallel|script|docker|corepack|pnpm)([[:space:]]+${_w})*|git([[:space:]]+${_w})*[[:space:]]+foreach([[:space:]]+-[^[:space:]]*)*|command([[:space:]]+-[^[:space:]vV]*)*)"
_wrap="(([A-Za-z_][A-Za-z0-9_]*=(${_w})?|[0-9]*&?[<>]+&?[[:space:]]*${_w}|then|do|else|elif|if|while|until|${_runner})[[:space:]]+)*"
_at="${_start}${_wrap}([^[:space:]]*/)?"
_word_end='([^[:alnum:]_-]|$)'
# A verb as a word of its own, bare or quoted, in _V.
_verb() { _V="(\"$1\"|'$1'|$1)${_word_end}"; }
# git's global options: one of those that take an argument, with it, or any
# other, which takes none, so the word after it is git's command (git
# --no-pager stash push pushes nothing).
_gopt="((-C|-c|--git-dir|--work-tree|--namespace|--super-prefix|--config-env|--attr-source)[[:space:]]+${_arg}|-(${_q}|[<>]&|${_c})*)"
_gh_verbs='(create|merge|close|reopen|edit|delete|delete-asset|comment|review|ready|lock|unlock|pin|unpin|transfer|archive|unarchive|rename|fork|sync|upload|set|add|remove|enable|disable|run|rerun|cancel|revert|develop|update-branch|clone|copy|link|unlink|mark-template|item-add|item-create|item-edit|item-delete|item-archive|field-create|field-delete)'
_gh="${_at}gh([[:space:]]+${_opt})*[[:space:]]+"
_gh_api="${_gh}api([[:space:]]+${_w})*[[:space:]]+"
# cs, perhaps run by a shell as the script it is (bash bin/cs).
_cs="${_at}((ba|z)?sh([[:space:]]+-[^[:space:]]*)*[[:space:]]+([^[:space:]]*/)?)?cs([[:space:]]+${_w})*[[:space:]]+"
# A shell, for install.sh fed to one.
_shell="((ba|z|da|k)?sh|source|\\.)"

# The never list, by command text: what the run must not do with nobody to
# approve it, wherever the command runs, wh's host included. Each rule's name
# is what the denial and the inbox say.
NEVER_NAMES=(
    "git push"
    "gh write"
    "gh api write"
    "gh api write"
    "npm publish"
    "sudo"
    "install.sh"
    "install.sh"
    "install.sh"
    "install.sh"
    "cs -rm"
    "cs -update"
    "cs -msg"
)
_verb push
NEVER_RULES=("${_at}(jj([[:space:]]+${_opt})*[[:space:]]+)?git([[:space:]]+${_gopt})*[[:space:]]+((subtree|lfs)([[:space:]]+${_w})*[[:space:]]+)?${_V}")
_verb "$_gh_verbs"
NEVER_RULES+=("${_gh}${_arg}([[:space:]]+${_opt})*([[:space:]]+${_arg}([[:space:]]+${_opt})*)?[[:space:]]+${_V}")
NEVER_RULES+=("${_gh_api}(-X|--method)[[:space:]=]*[\"']?(POST|PUT|PATCH|DELETE)")
NEVER_RULES+=("${_gh_api}(-[fF]|--field|--raw-field|--input)")
_verb publish
NEVER_RULES+=("${_at}((npm|pnpm|bun|yarn|changeset)([[:space:]]+${_opt})*[[:space:]]+)+${_V}")
NEVER_RULES+=("${_at}(sudo|doas)([[:space:]]|$)")
# install.sh run as a program or by a shell, each option perhaps followed by
# its argument. bash or sh with -n as its one option reads the script without
# running it, so that alone passes: the first option is not -n, or -n has
# another after it. The rules match without regard to case, so -N passes
# too, which bash and sh refuse as an option.
_opt_sh="[-+][^[:space:]]*([[:space:]]+[^-+[:space:]][^[:space:]]*)?"
_not_n="(\+[^[:space:]]*|-|-[^n[:space:]][^[:space:]]*|-n[^[:space:]]+)([[:space:]]+[^-+[:space:]][^[:space:]]*)?"
NEVER_RULES+=("${_at}(((zsh|source|\.)([[:space:]]+${_opt_sh})*|(bash|sh)([[:space:]]+-n([[:space:]]+${_opt_sh})+|[[:space:]]+${_not_n}([[:space:]]+${_opt_sh})*)?)[[:space:]]+)?([^[:space:]]*/)?install\.sh([^[:alnum:]_.-]|$)")
# install.sh fed to a shell: on its stdin, through a process substitution, as
# a leading redirect, or through a pipe, however many stages long.
NEVER_RULES+=("${_at}${_shell}([[:space:]]+${_w})*[[:space:]]*<[[:space:]]*(\([^)]*)?([^[:space:]]*/)?install\.sh([^[:alnum:]_.-]|$)")
NEVER_RULES+=("${_start}<[[:space:]]*([^[:space:]]*/)?install\.sh[[:space:]]+${_wrap}([^[:space:]]*/)?${_shell}([[:space:]]|$)")
NEVER_RULES+=("install\.sh[^${_nl};&]*\|[[:space:]]*${_wrap}([^[:space:]]*/)?${_shell}([[:space:]]|$)")
# The whole command a read of install.sh by bash -n or sh -n behind time,
# whose words the rule above would take for those of a program that runs
# the next: that rule does not apply to it.
INSTALL_READ="^[[:space:]]*time[[:space:]]+(bash|sh)[[:space:]]+-n[[:space:]]+([A-Za-z0-9_.~/-]*/)?install\\.sh[[:space:]]*\$"
_verb '-(rm|remove)'
NEVER_RULES+=("${_cs}${_V}")
_verb -update
NEVER_RULES+=("${_cs}${_V}")
_verb -msg
NEVER_RULES+=("${_cs}${_V}")

# A wh call anywhere in the command, and the one shape that leaves the
# sandbox (excludedCommands "wh *"): the whole command, trimmed, is wh, an
# optional host, --, and a command, with no line break, chain, pipe,
# redirect, background or substitution.
WH_CALL="${_at}wh([[:space:]]|$)"
WH_BARE='^wh([[:space:]]+[A-Za-z0-9][A-Za-z0-9._-]*)?[[:space:]]+--[[:space:]]+[^[:space:]]'
WH_UNSAFE="[${_nl}${_cr};&|<>\`()]"

_never_message() {  # rule
    printf '%s: "%s" is on the run'"'"'s never list. Nobody is here to approve it, so leave it for the report in .cs/local/unattended/notes/parked.md. If the words are text in a message or a pattern, pass that text from a file instead.' "$GUARD" "$1"
}

# Deny once the guard has run GUARD_DEADLINE seconds, checked between rules:
# a hook Claude Code stops at its timeout lets the call through.
_in_time() {
    [ "$SECONDS" -ge "$GUARD_DEADLINE" ] || return 0
    shopt -u nocasematch
    _deny "$GUARD: the command took too long to check. $LOCAL_REROUTE" "too slow"
}

# The never list is matched on the command as written and, when it holds a
# line continuation, as the shell reads it once each is removed (JOINED), so
# a verb split by one is still found; and without regard to case, as the Mac
# finds GIT on its PATH.
_check_bash() {
    local i=0 trimmed
    [ -z "$CMD_LONG" ] \
        || _deny "$GUARD: the command is longer than $CMD_LIMIT characters, more than it checks in time. Put long content in a file with Write, and run that file." "too long"
    [ -z "$SUBST_OPEN" ] \
        || _deny "$GUARD: it cannot tell where a \$( ) or backquote substitution in the command ends. $LOCAL_REROUTE" "open substitution"
    shopt -s nocasematch
    while [ "$i" -lt "${#NEVER_RULES[@]}" ]; do
        _in_time
        if [ "${NEVER_NAMES[$i]}" = install.sh ] && [[ $CMD =~ $INSTALL_READ ]]; then
            i=$((i + 1))
            continue
        fi
        if [[ $CMD =~ ${NEVER_RULES[$i]} ]] || { [ -n "$JOINED" ] && [[ $JOINED =~ ${NEVER_RULES[$i]} ]]; }; then
            shopt -u nocasematch
            _deny "$(_never_message "${NEVER_NAMES[$i]}")" "never: ${NEVER_NAMES[$i]}"
        fi
        i=$((i + 1))
    done
    shopt -u nocasematch
    _in_time
    if [[ $CMD =~ $WH_CALL ]]; then
        trimmed="${CMD#"${CMD%%[![:space:]]*}"}"
        trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
        if ! [[ $trimmed =~ $WH_BARE ]] || [[ $trimmed =~ $WH_UNSAFE ]]; then
            _deny "$WH_DENIAL" "wh: not bare"
        fi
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
        _in_time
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
