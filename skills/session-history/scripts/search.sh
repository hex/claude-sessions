#!/usr/bin/env bash
# ABOUTME: Searches this session's earlier conversations through a text index of what the person
# ABOUTME: typed and what Claude wrote back, newest conversation first; refresh keeps the index.
set -euo pipefail
umask 077

usage() {
    cat >&2 << 'EOF'
usage: search.sh search [--max-hits N] [--width N] [--case-sensitive] [--include-current] [--] <regex>
       search.sh show <conversation-id> <timestamp> [lines]
       search.sh refresh
The hooks add: --dirs <transcripts> <index>, --exclude <id>, --budget-ms N,
--no-refresh, and search --words <word>... (ranked, any of up to five words).
EOF
    exit 2
}

die() {
    echo "session-history: $*" >&2
    exit 1
}

[ $# -ge 1 ] || usage
mode="$1"
shift
max_hits=40
width=600
case_flag=-i
include_current=0
# A conversation left out of the hits; the asking one by default.
exclude=""
# Milliseconds a hook gives the run; past it the run stops and prints
# nothing more. Empty: no limit.
budget=""
refresh=1
words=0
transcripts=""
index=""
while [ $# -gt 0 ]; do
    case "$1" in
        --max-hits|--width|--budget-ms)
            case "${2:-}" in ''|*[!0-9]*|????????*) usage ;; esac
            case "$1" in
                --max-hits) max_hits=$((10#$2)) ;;
                --width) width=$((10#$2)) ;;
                *) budget=$((10#$2)) ;;
            esac
            shift 2
            ;;
        --exclude)
            case "${2:-}" in ''|*[!A-Za-z0-9_-]*) usage ;; esac
            exclude=$2
            shift 2
            ;;
        --dirs)
            [ -n "${2:-}" ] && [ -n "${3:-}" ] || usage
            transcripts=$2
            index=${3%/}
            shift 3
            ;;
        --case-sensitive) case_flag=-s; shift ;;
        --include-current) include_current=1; shift ;;
        --no-refresh) refresh=0; shift ;;
        --words) words=1; shift ;;
        --) shift; break ;;
        -*) usage ;;
        *) break ;;
    esac
done
case "$mode" in
    search)
        if [ "$words" = 1 ]; then
            [ $# -ge 1 ] && [ $# -le 5 ] || usage
        else
            [ $# -eq 1 ] || usage
        fi
        ;;
    show) [ $# -ge 2 ] && [ $# -le 3 ] || usage ;;
    refresh) [ $# -eq 0 ] || usage ;;
    *) usage ;;
esac

for tool in jq rg; do
    command -v "$tool" > /dev/null 2>&1 || die "$tool is required and is not on PATH"
done

# The conversation asking is left out unless --include-current: its own
# words would answer every search. Claude Code names it in the environment
# of the commands it runs.
if [ -z "$exclude" ] && [ "$include_current" = 0 ]; then
    case "${CLAUDE_CODE_SESSION_ID:-}" in
        ''|*[!A-Za-z0-9_-]*) ;;
        *) exclude=$CLAUDE_CODE_SESSION_ID ;;
    esac
fi


# cs knows where the session's transcripts are and where its index belongs
# (an encrypted session keeps it in the vault): the one that launched this
# conversation (CS_BIN), else the one on PATH, else where install.sh puts it.
# A hook that already knows both folders passes them with --dirs. cs adds the
# line "access: read" where the sandbox this runs in denies writes to the
# index, which the Stop hook, outside that sandbox, keeps up to date.
read_only=0
if [ -z "$index" ]; then
    cs="${CS_BIN:-}"
    [ -n "$cs" ] || cs=$(command -v cs 2> /dev/null || true)
    [ -n "$cs" ] || [ ! -x "$HOME/.local/bin/cs" ] || cs="$HOME/.local/bin/cs"
    [ -n "$cs" ] || die "no cs found (CS_BIN, PATH, ~/.local/bin/cs), so the session's conversations cannot be found"
    dirs=$("$cs" -session-history-dirs) || exit 1
    transcripts=$(printf '%s\n' "$dirs" | sed -n 's/^transcripts: //p')
    index=$(printf '%s\n' "$dirs" | sed -n 's/^index: //p')
    index=${index%/}
    [ -n "$transcripts" ] && [ -n "$index" ] || die "cs -session-history-dirs printed no usable folders: $dirs"
    [ "$(printf '%s\n' "$dirs" | sed -n 's/^access: //p')" != read ] || read_only=1
fi
[ "$read_only" = 0 ] || [ "$mode" != refresh ] \
    || die "this sandbox cannot update the index; cs does when a turn ends"
# A hook searches only an index that exists; it never makes one.
if [ ! -d "$index" ]; then
    [ "$refresh" = 0 ] && [ "$mode" = search ] && exit 0
    die "no index folder at $index"
fi

# Everything this run writes on its way lives in one folder inside the index,
# never in $TMPDIR (the index of an encrypted session is vault text), and
# goes on any exit or signal, as does the refresh lock this run holds and the
# child it is waiting on. Only where the index takes no write is that folder in
# $TMPDIR: cs never says "access: read" of an index in a vault. The token,
# written into each lock this run claims, tells its own lock from one another
# run took after breaking it.
work=""
locked=0
child=""
timer=""
token="$$-$RANDOM$RANDOM"
# The traps run cleanup only in this script's own shell. A process forked
# from it (the command or the timer of run_bounded) starts with these traps,
# and one signalled before it replaced them would otherwise take the work
# folder and the lock from under this script. $$ is this script's pid in a
# subshell too, and bash 3.2 has no BASHPID, so a child shell reports the
# pid of the shell running cleanup as its parent. The timer leaves the mark
# $work/spent as its last act, so a timer without one is still running and
# its pid is still its own.
cleanup() {
    [ "$(exec sh -c 'echo "$PPID"')" = "$$" ] || return 0
    [ -z "$timer" ] || [ -e "$work/spent" ] || kill -TERM "$timer" 2> /dev/null || true
    [ -z "$child" ] || kill -TERM "$child" 2> /dev/null || true
    [ -z "$work" ] || rm -rf "$work"
    [ "$locked" = 0 ] || release_dir "$index/.lock"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# mktemp makes the folder from inside the index and sees only its name, as
# cs_mktemp_in runs it: uutils mktemp refuses a template that is not UTF-8,
# and the session's folder need not be. work stays empty until it can name
# the whole path, since cleanup removes what it names.
# In $TMPDIR a run that was killed leaves its folder to a later one, which
# removes it once a day old: only its age tells it from the folder of a search
# still running, and no search takes that long. Others write there too, so
# each run marks its folder with a file, and only a folder with that file goes,
# not one with a link in its place.
if [ "$read_only" = 1 ]; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/cs-session-history.XXXXXX")
    : > "$work/.cs-session-history-work"
    find "${work%/*}/" -maxdepth 1 -type d -name 'cs-session-history.*' -user "$(id -u)" -mmin +1440 \
        -exec test -f '{}/.cs-session-history-work' \; -exec test ! -L '{}/.cs-session-history-work' \; \
        -exec rm -rf {} + 2> /dev/null || true
else
    made=$(CDPATH='' cd -- "$index" && mktemp -d .work.XXXXXX)
    work=$index/$made
fi

# The budget is one deadline for the whole run, the same on both shells
# (bash 3.2 has no clock finer than a second to measure what each step
# spent): a timer started with the run marks it spent at the deadline, with
# the file $work/spent, and stops the command run_bounded waits on, whose pid
# it finds in $work/child. Every step asks for the mark before it starts. A
# budget of 0 is spent before the run starts.
start_timer() {
    [ -n "$budget" ] || return 0
    [ "$budget" -gt 0 ] || { : > "$work/spent"; return 0; }
    local secs
    secs=$(printf '%d.%03d' "$((budget / 1000))" "$((budget % 1000))")
    (
        nap=""
        trap '[ -z "$nap" ] || kill "$nap" 2> /dev/null; exit 0' TERM
        sleep "$secs" &
        nap=$!
        wait "$nap" || exit 0
        : > "$work/spent"
        pid=$(cat "$work/child" 2> /dev/null || true)
        [ -z "$pid" ] || kill -TERM "$pid"
    ) > /dev/null 2>&1 &
    timer=$!
}
start_timer

out_of_time() {
    [ -n "$budget" ] && [ -e "$work/spent" ]
}

# Once the budget is spent the run stops, saying so only on stderr, which
# the hooks discard.
stop_when_out_of_time() {
    out_of_time || return 0
    echo "session-history: gave up after $budget ms" >&2
    exit 0
}

# Runs one command with its output in a file and its errors in <file>.err;
# a command the deadline stops gives status 124. The command runs in the
# background and is waited for, so a signal reaches this script's traps at
# once, and cleanup stops the command too.
run_bounded() {  # output-file command...
    local out="$1" status=0
    shift
    ! out_of_time || return 124
    "$@" > "$out" 2> "$out.err" &
    child=$!
    printf '%s\n' "$child" > "$work/child"
    # The deadline may have passed between the check above and the pid's write.
    ! out_of_time || kill -TERM "$child" 2> /dev/null || true
    wait "$child" || status=$?
    : > "$work/child"
    child=""
    [ "$status" -ne 143 ] || ! out_of_time || status=124
    return "$status"
}

# Whether an rg run went well: a match or none (0, 1), or an error that is
# only a file gone between listing and reading (a refresh renames the file of
# a conversation it updates). Anything else stops the search with rg's words;
# a run the budget stopped ends it quietly.
rg_finished() {  # status errors-file what
    [ "$1" -ne 124 ] || { echo "session-history: gave up after $budget ms" >&2; exit 0; }
    [ "$1" -le 1 ] && return 0
    if [ "$1" -eq 2 ] && [ -s "$2" ] && ! grep -v 'os error 2)' "$2" > /dev/null; then
        return 0
    fi
    die "rg failed on $3 (exit $1): $(head -c 600 "$2")"
}

# What the index holds of a transcript, one "<timestamp> user|assistant:
# <text>" line per message ("-" for a message without a timestamp), newlines
# flattened and every other control character a space: the text the person
# typed, as a prompt or beside a pasted image, and the text blocks of
# Claude's replies. Claude Code also records as user messages what it and
# other programs put in the conversation; none of it is indexed: lines it
# marks isMeta or isCompactSummary, a message whose origin is not a human
# (task notifications, plugins), and text that opens with one of the tags
# Claude Code wraps such text in (the list in its bundle: slash commands,
# bash mode, local command output, teammate, channel and cross-session
# messages, system reminders...), a message another session sent, an
# interruption notice, or a bare slash command. Tool calls and tool output
# never enter it. A line that is not a well-formed message is skipped alone.
# shellcheck disable=SC2016  # $ts and $e are jq's, not the shell's
JQ_FILTER='
def harness_tags: "bash-input|bash-stdout|bash-stderr|bash-exit-code|local-command-stdout|local-command-stderr|local-command-caveat|command-name|command-message|command-args|command-contents|skill-format|task-notification|agent-message|teammate-message|cross-session-message|slack-ping|slack-tag-message|tick|fetched-web-content|untrusted-widget-state|coordinator-relay|channel|system-reminder|system_reminder|function_results|tool_use_error|sandbox_violations|persisted-output|total_tokens|user-prompt-submit-hook|user-memory-input|fork-boilerplate|ide_selection|ide_opened_file|terminal|browser|browser_instruction|post-tool-use-hook|mcp-resource-update|mcp-polling-update";
def typed:
    (test("^\\s*<(" + harness_tags + ")[\\s>/]")
     or startswith("Another Claude session sent a message")
     or startswith("A peer session sent a message")
     or startswith("[Request interrupted by user")
     or test("^\\s*/\\S+\\s*$")
     or (test("\\S") | not)) | not;
fromjson? | try (
    select(type == "object")
    | (.timestamp // "" | tostring | if . == "" then "-" else . end) as $ts
    | if .type == "user" then
        select(.isMeta != true and .isCompactSummary != true and .isVisibleInTranscriptOnly != true
            and ((.origin | type) != "object" or .origin.kind == "human"))
        | .message.content
        | if type == "string" then .
          elif type == "array" then (.[] | select(type == "object" and .type == "text") | .text | strings)
          else empty end
        | select(typed)
        | "\($ts) user: \(.)"
      elif .type == "assistant" then
        .message.content | arrays | .[] | select(type == "object" and .type == "text")
        | .text | strings | select(test("\\S"))
        | "\($ts) assistant: \(.)"
      else empty end
    | gsub("[\r\n]+"; " ") | gsub("[\u0000-\u001f\u007f]"; " ")
) catch empty'

# Each transcript's size and modification time, one "<bytes> <epoch> <path>"
# line per file, from one stat. GNU stat takes -c; BSD stat reads -c as an
# error and takes -f. The dialect is asked of the index folder, which exists,
# so a transcript deleted meanwhile (stat then fails on it alone) cannot send
# GNU stat to -f, which there means --file-system.
file_stamps() {  # file...
    if stat -c '%s' -- "$index" > /dev/null 2>&1; then
        stat -c '%s %Y %n' -- "$@" 2> /dev/null || true
    else
        stat -f '%z %m %N' -- "$@" 2> /dev/null || true
    fi
}

# Seventeen digits that sort as the time they name: YYYYMMDDhhmmssmmm.
sort_key() {  # ISO timestamp
    local k
    k=$(printf '%s' "$1" | tr -cd '0-9' | cut -c 1-17)
    while [ "${#k}" -lt 17 ]; do k="${k}0"; done
    printf '%s\n' "$k"
}

# One refresh at a time. The lock is a folder holding a claim file made
# with set -C (an O_EXCL open), as cs's own locks are: a bare mkdir is no
# claim where a racing mkdir reports success to both takers (uutils). The
# claim holds the run's token. The holder touches it after each conversation,
# so a claim untouched for three minutes (or a lock folder with none) is what
# a killed run left behind. Breaking it takes a second lock, .lock.break, so
# two runs that both find it stale cannot both take it: the one holding
# .lock.break looks again, removes the stale lock and claims a new one, and
# the other leaves the index alone. A run whose lock was broken finds another
# token in the claim before its next conversation, stops there, and leaves
# that lock alone on its way out. .lock.break is held for those few steps
# alone; one a killed breaker left is removed once three minutes old, by the
# run that finds it while breaking (which then leaves the index to the run
# after) or by the run that takes the lock. A work folder older than ten
# minutes is what a killed run left behind too.
claim_dir() {  # dir
    mkdir "$1" 2> /dev/null || return 1
    ( set -C; printf '%s\n' "$token" > "$1/.claim" ) 2> /dev/null
}
holds() {  # dir
    [ "$(cat "$1/.claim" 2> /dev/null)" = "$token" ]
}
# The check and the removal are two steps, as are keep_lock's check and
# touch: a holder that stalls over three minutes between them can find its
# claim broken and retaken in that gap and remove the other run's lock. That
# is accepted by design: it needs a stall of three minutes inside a gap of a
# few instructions, and what two runs at once leave behind (two index files
# for a conversation, a manifest that does not match one) the next refresh
# repairs.
release_dir() {  # dir: a lock this run holds
    holds "$1" || return 0
    break_dir "$1"
}
break_dir() {  # dir: a lock, whoever holds it
    rm -f "$1/.claim"
    rmdir "$1" 2> /dev/null || true
}
lock_is_stale() {  # dir
    local f="$1/.claim"
    [ -e "$f" ] || f="$1"
    [ -n "$(find "$f" -maxdepth 0 -mmin +3 2> /dev/null)" ]
}
take_lock() {
    if ! claim_dir "$index/.lock"; then
        lock_is_stale "$index/.lock" || return 1
        if ! claim_dir "$index/.lock.break"; then
            ! lock_is_stale "$index/.lock.break" || break_dir "$index/.lock.break"
            return 1
        fi
        ! lock_is_stale "$index/.lock" || break_dir "$index/.lock"
        if ! claim_dir "$index/.lock"; then
            release_dir "$index/.lock.break"
            return 1
        fi
        release_dir "$index/.lock.break"
    fi
    locked=1
    ! lock_is_stale "$index/.lock.break" || break_dir "$index/.lock.break"
    find "$index" -maxdepth 1 -name '.work.*' ! -path "$work" -mmin +10 -exec rm -rf {} + 2> /dev/null || true
}
# Whether the lock is still this run's, touching its claim when it is.
keep_lock() {
    holds "$index/.lock" || { locked=0; return 1; }
    touch "$index/.lock/.claim"
}

# Bring one conversation's index, <key>~<id>.txt, up to the transcript's
# first <bytes> bytes, starting where it stopped (<from>, 0 for a new one or
# one whose transcript shrank: Claude Code only appends to a transcript). A
# torn last line (the live conversation mid-write) waits for the next
# refresh; a transcript with no whole line yet (empty, or one torn line)
# leaves an empty index file. jq runs under the budget's deadline. <key> is
# the time of the conversation's last dated message, or of
# the transcript's modification when no message has one, so the file names
# sort newest conversation first. The manifest records "<id> <bytes indexed>
# <epoch> <key> <index file's bytes>", after the file is in place and any
# older file of the conversation is gone; a run killed between those steps
# leaves two files, or a file whose size the manifest does not hold, and the
# next refresh indexes that conversation again from the start.
index_one() {  # transcript bytes epoch from
    local t="$1" size="$2" epoch="$3" from="$4" id current="" f out upto last key status=0
    id=${t##*/}
    id=${id%.jsonl}
    for f in "$index"/*~"$id".txt; do [ -f "$f" ] && current=$f; done
    # Claude Code only appends to a transcript, so one that shrank was
    # rewritten and is read again whole; one rewritten to the same or a larger
    # size would keep its old lines, and is not looked for.
    [ -n "$current" ] && [ "$from" -le "$size" ] || from=0
    upto=$size
    if [ "$size" -gt 0 ] && [ "$( { tail -c +"$size" "$t" 2> /dev/null || true; } | head -c 1 | wc -l)" -eq 0 ]; then
        upto=$(( size - $(head -c "$size" "$t" | tail -n 1 | wc -c) ))
    fi
    local end=$upto
    while :; do
        if [ "$upto" -gt "$from" ] || [ -z "$current" ]; then
            out="$work/$id.txt"
            : > "$work/added"
            # Seek before reading. Cap a budgeted jq at 256 complete records so a
            # deadline loses at most one slice. A manual refresh keeps one pass.
            if [ "$upto" -gt "$from" ]; then
                ( [ "$from" = 0 ] || dd bs=1 skip="$from" count=0 2> /dev/null || exit 1
                  if [ -n "$budget" ]; then head -n 256; else head -c "$((upto - from))"; fi
                ) < "$t" > "$work/added" \
                    || { echo "session-history: could not read $t" >&2; return 0; }
                end=$((from + $(wc -c < "$work/added")))
                # head -n may include a torn line or bytes appended after stat.
                if [ "$end" -gt "$upto" ]; then
                    head -c "$((upto - from))" "$work/added" > "$work/capped"
                    mv "$work/capped" "$work/added"
                    end=$upto
                fi
                [ "$end" -gt "$from" ] || return 0
            fi
            run_bounded "$work/lines" jq -rR "$JQ_FILTER" "$work/added" || status=$?
            [ "$status" -ne 124 ] || { echo "session-history: gave up after $budget ms" >&2; exit 0; }
            [ "$status" = 0 ] || { echo "session-history: could not index $t: $(head -c 600 "$work/lines.err")" >&2; return 0; }
            { [ "$from" = 0 ] || cat "$current"; cat "$work/lines"; } > "$out" \
                || { rm -f "$out"; echo "session-history: could not index $t" >&2; return 0; }
            last=$(awk '$1 != "-" { last = $1 } END { print last }' "$out")
            [ -n "$last" ] || last=$(jq -nr --argjson e "$epoch" '$e | todate')
            key=$(sort_key "$last")
            mv -f "$out" "$index/$key~$id.txt"
            for f in "$index"/*~"$id".txt; do
                [ "$f" = "$index/$key~$id.txt" ] || rm -f "$f"
            done
        else
            key=${current##*/}
            key=${key%%~*}
        fi
        printf '%s %s %s %s %s\n' "$id" "$end" "$epoch" "$key" "$(wc -c < "$index/$key~$id.txt" | tr -d ' ')" >> "$index/manifest"
        [ "$end" -lt "$upto" ] || break
        stop_when_out_of_time
        keep_lock || { say_another_run; return 0; }
        from=$end
        current="$index/$key~$id.txt"
    done
}

# The conversations whose transcript the index does not match, the most
# recently written first, one "<epoch> <bytes> <from> <path>" line each in
# $work/changed: one stat over the transcripts and one over the index files,
# and one pass against the manifest (the last line for an id counts). A
# conversation with two index files, or one the manifest does not describe, is
# to be indexed again from the start (<from> 0). Status 1 when no transcript is
# there.
find_changed() {
    set -- "$transcripts"/*.jsonl
    [ -f "$1" ] || return 1
    file_stamps "$@" > "$work/stamps"
    file_stamps "$index"/*~*.txt > "$work/indexed"
    awk -v manifest="$index/manifest" -v indexed="$work/indexed" '
        BEGIN {
            while ((getline line < manifest) > 0) { split(line, f, " "); known[f[1]] = f[2] " " f[3]; done[f[1]] = f[2]; bytes[f[1]] = f[5] }
            while ((getline line < indexed) > 0) {
                split(line, f, " "); id = line
                sub(/^[0-9]+ [0-9]+ /, "", id); sub(/.*~/, "", id); sub(/\.txt$/, "", id)
                files[id]++; size[id] = f[1]
            }
        }
        {
            path = $0
            sub(/^[0-9]+ [0-9]+ /, "", path)
            id = path
            sub(/.*\//, "", id)
            sub(/\.jsonl$/, "", id)
            if (id !~ /^[A-Za-z0-9_-]+$/) next
            if (files[id] > 1 || (files[id] == 1 && size[id] != bytes[id]) || (files[id] == 0 && (id in done))) print $2 " " $1 " 0 " path
            else if (known[id] != $1 " " $2) print $2 " " $1 " " (done[id] + 0) " " path
        }' "$work/stamps" | sort -k1,1nr > "$work/changed"
}

# Where the index takes no write, how many conversations have lines it does
# not hold, on stderr: of all but the one left out of the hits, or for a show
# of the one it shows. A transcript with no whole line past the bytes indexed
# has none of those, whatever its modification time: a torn last line counts
# once it is whole. One that shrank was rewritten, so any whole line in it
# counts, and so does one that cannot be read, whose lines nobody knows.
say_what_the_index_lacks() {  # [id]
    local behind=0 size from t
    find_changed || return 0
    awk -v out="$exclude" -v only="${1:-}" '
        { id = $0; sub(/.*\//, "", id); sub(/\.jsonl$/, "", id) }
        $2 != $3 && (only != "" ? id == only : id != out)' "$work/changed" > "$work/unlike"
    while read -r _ size from t; do
        [ "$from" -le "$size" ] || from=0
        [ "$( { tail -c +"$((from + 1))" "$t" || echo; } 2> /dev/null | head -n 1 | wc -l)" -eq 0 ] \
            || behind=$((behind + 1))
    done < "$work/unlike"
    [ "$behind" = 0 ] \
        || echo "session-history: this sandbox cannot update the index; conversations whose newest lines it lacks until a turn ends: $behind" >&2
}

# Bring the index up to date with the transcript folder: an update of each
# conversation find_changed names. An index whose transcript is gone stays:
# Claude Code deletes old transcripts, and the index is what keeps their
# words. Each conversation is recorded as it is done, so a run the budget or
# a signal stops keeps what it finished; the next run goes on from there.
# A manual search or show that leaves the index to another run, finding the
# lock held or losing it to a run that broke it, says so once on stderr; a
# refresh and a run with a budget (the hooks') say nothing.
say_another_run() {
    [ -n "$budget" ] || [ "$mode" = refresh ] \
        || echo "session-history: another run is refreshing the index, so what follows may miss its newest lines" >&2
}
refresh_index() {
    local changed="$work/changed" size epoch from t
    [ -d "$transcripts" ] || return 0
    take_lock || { say_another_run; return 0; }
    find_changed || return 0
    [ -s "$changed" ] || return 0
    while read -r epoch size from t; do
        stop_when_out_of_time
        keep_lock || { say_another_run; return 0; }
        index_one "$t" "$size" "$epoch" "$from"
    done < "$changed"
    keep_lock || { say_another_run; return 0; }
    [ -f "$index/manifest" ] || return 0
    awk '!($1 in last) { order[++n] = $1 } { last[$1] = $0 } END { for (i = 1; i <= n; i++) print last[order[i]] }' \
        "$index/manifest" > "$work/manifest"
    mv -f "$work/manifest" "$index/manifest"
}

# The rg arguments every search shares: the index files, newest conversation
# first (by name, which rg reads one at a time to keep that order), never the
# one left out, and neither an ignore file above the index nor the person's
# rg config (RIPGREP_CONFIG_PATH), whose --max-columns, say, would drop hits.
search_args() {
    printf '%s\n' --no-config --sortr path --no-ignore --no-heading --color never -g '*~*.txt'
    [ -z "$exclude" ] || printf '%s\n' -g "!*~$exclude.txt"
}

# Hits as "<conversation id> <timestamp> user|assistant: <text>", where
# <text> is a window of the message: up to half of width bytes either side of
# the match, with "..." where the message goes on and no character cut in
# two. A match only in the message's time shows the message's start.
WINDOW_AWK='
function clip_left(s) { sub(/^[\200-\277]+/, "", s); return s }
function clip_right(s,   n, i, c, need) {
    n = length(s); i = n
    while (i > 0 && substr(s, i, 1) >= "\200" && substr(s, i, 1) <= "\277") i--
    if (i == 0) return s
    c = substr(s, i, 1)
    if (c < "\300") return s
    need = (c >= "\360") ? 4 : (c >= "\340") ? 3 : 2
    return (n - i + 1 < need) ? substr(s, 1, i - 1) : s
}
function window(text, from, to,   h, head, body, half, start, stop, seg, pre, post) {
    h = match(text, /^[^ ]+ [^ ]+: /) ? RLENGTH : 0
    head = substr(text, 1, h); body = substr(text, h + 1)
    half = int(width / 2)
    if (from <= h) { from = 1; to = 0; half = width } else { from -= h; to -= h }
    start = from - half; if (start < 1 || to == 0) start = 1
    stop = (to == 0) ? width : to + half
    seg = substr(body, start, stop - start + 1)
    pre = (start > 1) ? "..." : ""
    post = (stop < length(body)) ? "..." : ""
    if (pre != "") seg = clip_left(seg)
    if (post != "") seg = clip_right(seg)
    return head pre seg post
}
function conversation(file) { sub(/^.*\//, "", file); sub(/^[^~]*~/, "", file); sub(/\.txt$/, "", file); return file }
'

# The search for one regex: the first max_hits matching lines, newest
# conversation first, and on stderr how many more there were. rg marks each
# match with \036 and \037 (the index holds no control characters; bash 3.2
# doubles a \001 in an array), which places the window whatever groups the
# pattern names. A hook's run reads at
# most max_hits lines of each conversation, so its budget bounds it.
search_regex() {  # regex
    local status=0 args=()
    while IFS= read -r a; do args+=("$a"); done < <(search_args)
    args+=(--with-filename --no-line-number "$case_flag" -r $'\036$0\037')
    [ -z "$budget" ] || args+=(--max-count "$max_hits")
    run_bounded "$work/hits" rg "${args[@]}" -e "$1" -- "$index" || status=$?
    rg_finished "$status" "$work/hits.err" "the pattern"
    env LC_ALL=C awk -v max="$max_hits" -v width="$width" "$WINDOW_AWK"'
        NR > max { more++; next }
        {
            p = index($0, ".txt:"); file = substr($0, 1, p + 3); text = substr($0, p + 5)
            from = index(text, "\036"); to = index(text, "\037") - 2
            gsub(/[\036\037]/, "", text)
            print conversation(file) " " window(text, from, to)
        }
        END { if (more) printf "session-history: %d more hits not shown; narrow the pattern\n", more > "/dev/stderr" }' "$work/hits"
}

# The search for any of a few words: lines holding the rarer words first.
# One rg counts how often each word appears; the rarest words' lines are
# then read, newest conversation first, until about 200 lines are in hand (at
# least the rarest word's, cut at 200). Each of those lines scores the sum,
# over the words it holds, of one over the number of times that word appears,
# so one rare identifier outweighs any number of common words; equal scores
# keep the newest first, across conversations and inside one. The two rg runs and the count between them each stop
# at the deadline; what follows reads only the 200 lines and the few words.
search_words() {  # word...
    local status=0 base=() any=() w n
    while IFS= read -r a; do base+=("$a"); done < <(search_args)
    base+=(--with-filename -i -F)
    for w in "$@"; do any+=(-e "$w"); done
    run_bounded "$work/found" rg "${base[@]}" -o --no-filename --no-line-number "${any[@]}" -- "$index" || status=$?
    rg_finished "$status" "$work/found.err" "the words"
    status=0
    # shellcheck disable=SC2016  # awk's own program
    run_bounded "$work/held" env LC_ALL=C awk '{ held[tolower($0)]++ } END { for (w in held) print held[w], w }' "$work/found" || status=$?
    [ "$status" -ne 124 ] || { echo "session-history: gave up after $budget ms" >&2; exit 0; }
    [ "$status" -eq 0 ] || die "awk failed counting the words (exit $status): $(head -c 600 "$work/held.err")"
    [ -s "$work/held" ] || return 0
    env LC_ALL=C sort -n -k1,1 "$work/held" > "$work/counts"
    local fetch=() total=0
    while read -r n w; do
        [ "${#fetch[@]}" -eq 0 ] || [ $((total + n)) -le 200 ] || break
        fetch+=(-e "$w")
        total=$((total + n))
    done < "$work/counts"
    status=0
    run_bounded "$work/lines" rg "${base[@]}" --sortr path --line-number "${fetch[@]}" -- "$index" || status=$?
    rg_finished "$status" "$work/lines.err" "the words"
    env LC_ALL=C awk -v max="$max_hits" -v width="$width" -v counts="$work/counts" "$WINDOW_AWK"'
        BEGIN { while ((getline row < counts) > 0) { p = index(row, " "); m++; word[m] = substr(row, p + 1); held[m] = substr(row, 1, p - 1) } }
        NR > 200 { exit }
        {
            p = index($0, ".txt:"); file = substr($0, 1, p + 3); rest = substr($0, p + 5)
            p = index(rest, ":"); text = substr(rest, p + 1); low = tolower(text)
            s = 0; at = 0
            for (j = 1; j <= m; j++) if ((q = index(low, word[j])) > 0) { s += 1 / held[j]; if (!at) { at = q; len = length(word[j]) } }
            n++; score[n] = s; line[n] = conversation(file) " " window(text, at, at + len - 1)
            source[n] = file; lineno[n] = substr(rest, 1, p - 1) + 0
        }
        # rg gives the conversations newest first and the lines of each oldest
        # first: of two lines that score the same, the earlier conversation
        # wins, and inside one conversation the later line.
        function before(i, b) {
            if (score[i] != score[b]) return score[i] > score[b]
            return source[i] == source[b] && lineno[i] > lineno[b]
        }
        END {
            for (r = 1; r <= max && r <= n; r++) {
                best = 0
                for (i = 1; i <= n; i++) if (!(i in taken) && (best == 0 || before(i, best))) best = i
                taken[best] = 1
                print line[best]
            }
        }' "$work/lines"
}

# Lines lines either side of the message at <timestamp> in conversation <id>,
# the message itself marked with "> ", every message whole.
context() {  # id timestamp [lines]
    local id="$1" ts="$2" n="${3:-5}" f="" one
    case "$id" in ''|*[!A-Za-z0-9_-]*) die "not a conversation id: $id" ;; esac
    case "$n" in ''|*[!0-9]*) usage ;; esac
    # Of two files, which a refresh killed halfway leaves, the later one is
    # the whole one, and sorts last.
    for one in "$index"/*~"$id".txt; do [ ! -f "$one" ] || f=$one; done
    [ -n "$f" ] || die "no conversation $id in the index"
    awk -v ts="$ts " -v n="$n" '
        FNR == NR { if (!hit && index($0, ts) == 1) hit = FNR; next }
        !hit { exit 1 }
        FNR >= hit - n && FNR <= hit + n { print (FNR == hit ? "> " : "  ") $0 }
        END { if (!hit) exit 1 }' "$f" "$f" || die "no message at $ts in conversation $id"
}

# Before a search or show reads the index: bring it up to date, or say what it
# lacks where it takes no write.
prepare_index() {  # [the id a show is for]
    [ "$refresh" = 1 ] || return 0
    if [ "$read_only" = 1 ]; then say_what_the_index_lacks "$@"; else refresh_index; fi
}

case "$mode" in
    refresh) refresh_index ;;
    search)
        prepare_index
        stop_when_out_of_time
        if [ "$words" = 1 ]; then search_words "$@"; else search_regex "$1"; fi
        ;;
    show)
        prepare_index "$1"
        context "$@"
        ;;
esac
