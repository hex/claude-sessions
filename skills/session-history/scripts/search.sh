#!/usr/bin/env bash
# ABOUTME: Searches this session's earlier conversations through a text index of their
# ABOUTME: prompts and replies, refreshed on each run; newest conversation first.
set -euo pipefail

usage() {
    cat >&2 << 'EOF'
usage: search.sh search [--max-hits N] [--width N] <regex>
       search.sh show <conversation-id> <timestamp> [lines]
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
# The search's matching lines, a temporary file the EXIT trap removes.
lines=""
case "$mode" in
    search)
        while [ $# -gt 1 ]; do
            case "$1" in
                --max-hits|--width)
                    case "${2:-}" in ''|*[!0-9]*) usage ;; esac
                    if [ "$1" = --max-hits ]; then max_hits=$2; else width=$2; fi
                    shift 2
                    ;;
                --) shift; break ;;
                *) break ;;
            esac
        done
        [ $# -eq 1 ] || usage
        ;;
    show)
        [ $# -ge 2 ] && [ $# -le 3 ] || usage
        ;;
    *) usage ;;
esac

for tool in jq rg; do
    command -v "$tool" > /dev/null 2>&1 || die "$tool is required and is not on PATH"
done

# cs knows where the session's transcripts are and where its index belongs
# (an encrypted session keeps it in the vault): the one that launched this
# conversation (CS_BIN), else the one on PATH, else where install.sh puts it.
cs="${CS_BIN:-}"
[ -n "$cs" ] || cs=$(command -v cs 2> /dev/null || true)
[ -n "$cs" ] || [ ! -x "$HOME/.local/bin/cs" ] || cs="$HOME/.local/bin/cs"
[ -n "$cs" ] || die "no cs found (CS_BIN, PATH, ~/.local/bin/cs), so the session's conversations cannot be found"
dirs=$("$cs" -session-history-dirs) || exit 1
transcripts=$(printf '%s\n' "$dirs" | sed -n 's/^transcripts: //p')
index=$(printf '%s\n' "$dirs" | sed -n 's/^index: //p')
[ -n "$transcripts" ] && [ -d "$index" ] || die "cs -session-history-dirs printed no usable folders: $dirs"

# A transcript's size and modification time, as "<bytes> <epoch>". GNU stat
# takes -c; BSD stat reads -c as an error and takes -f.
file_stamp() {  # file
    stat -c '%s %Y' "$1" 2> /dev/null || stat -f '%z %m' "$1"
}

# Rewrite the index of every conversation whose transcript changed since it
# was indexed. Each <id>.txt holds the person's prompts (a user line whose
# content is a string, minus Claude Code's own isMeta lines) and Claude's text
# blocks, one "<timestamp> user|assistant: <text>" line each ("-" for a
# message with no timestamp, so every line has the same three leading
# fields), newlines
# flattened and every other control character a space; tool calls, tool output and attachments never enter it. The
# sidecar <id>.src records "<bytes> <epoch> <last timestamp>" of the transcript
# as it was read: the first two say whether it changed, the third orders the
# search. A torn line (the live conversation's transcript mid-write) is
# skipped; the transcript's next write changes its size and reindexes it. An
# index whose transcript is gone stays: Claude Code deletes old transcripts,
# and the index is what keeps their words.
refresh_index() {
    local t id stamp recorded tmp last
    [ -d "$transcripts" ] || return 0
    for t in "$transcripts"/*.jsonl; do
        [ -f "$t" ] || continue
        id=${t##*/}
        id=${id%.jsonl}
        stamp=$(file_stamp "$t")
        recorded=""
        [ ! -f "$index/$id.src" ] || read -r recorded < "$index/$id.src" || true
        [ "${recorded% *}" != "$stamp" ] || continue
        tmp=$(mktemp "$index/.$id.txt.XXXXXX")
        jq -rR 'fromjson? | select(type == "object" and .isMeta != true)
            | (.timestamp // "" | tostring | if . == "" then "-" else . end) as $ts
            | if .type == "user" and (.message.content | type) == "string" then "\($ts) user: \(.message.content)"
              elif .type == "assistant" and (.message.content | type) == "array" then
                  (.message.content[] | select(type == "object" and .type == "text") | "\($ts) assistant: \(.text)")
              else empty end
            | gsub("[\r\n]+"; " ") | gsub("[\u0000-\u001f\u007f]"; " ")' "$t" > "$tmp" || { rm -f "$tmp"; die "could not index $t"; }
        last=$(awk '$1 != "-" { last = $1 } END { print last }' "$tmp")
        mv -f "$tmp" "$index/$id.txt"
        tmp=$(mktemp "$index/.$id.src.XXXXXX")
        printf '%s %s\n' "$stamp" "${last:--}" > "$tmp"
        mv -f "$tmp" "$index/$id.src"
    done
}

# The index files, newest conversation first by the time of its last message.
# A conversation with no message holds nothing to search.
ordered_index_files() {
    local s last
    for s in "$index"/*.src; do
        [ -f "$s" ] || continue
        last=""
        read -r _ _ last < "$s" || true
        [ -n "${last:-}" ] && [ "$last" != "-" ] || continue
        [ -f "${s%.src}.txt" ] || continue
        printf '%s\t%s\n' "$last" "${s%.src}.txt"
    done | LC_ALL=C sort -r | cut -f 2-
}

# Lines of the index matching <regex>, case-insensitive, at most max_hits,
# each "<conversation id> <timestamp> user|assistant: <text>". rg runs on one
# thread so it reads the files in the order given. A message can run to
# thousands of characters and the answer sits anywhere in it, so <text> is
# the window around the first match, up to half of width characters either
# side, with "..." where the message goes on; a message whose only match is in
# its id, time or role shows its first width characters instead.
search() {  # regex
    local files=() f status half
    while IFS= read -r f; do
        files+=("$f")
    done < <(ordered_index_files)
    [ ${#files[@]} -gt 0 ] || return 0
    lines=$(mktemp "${TMPDIR:-/tmp}/session-history.XXXXXX")
    trap 'rm -f "$lines"' EXIT
    set +o pipefail
    rg -j1 -H -N -i --no-heading --color never -e "$1" -- "${files[@]}" \
        | awk -v prefix="$index/" -v max="$max_hits" '
            NR <= max {
                line = substr($0, length(prefix) + 1)
                sub(/\.txt:/, " ", line)
                print line
            }
            END { if (NR > max) printf "session-history: %d more hits not shown; narrow the pattern\n", NR - max > "/dev/stderr" }' > "$lines"
    status=${PIPESTATUS[0]}
    set -o pipefail
    [ "$status" -le 1 ] || die "rg failed on the pattern (exit $status)"
    [ -s "$lines" ] || return 0
    half=$((width / 2))
    {
        rg -N -n -o -i --color never -r $'w\x1f$head\x1f$skip\x1f$win\x1f$tail' \
            -e "^(?P<head>\\S+ \\S+ \\S+: )(?P<skip>.*?)(?P<win>.{0,$half}(?:$1).{0,$half})(?P<tail>.?)" -- "$lines" || true
        rg -N -n -o --color never -r $'p\x1f$head\x1f\x1f$win\x1f$tail' \
            -e "^(?P<head>\\S+ \\S+ \\S+: )(?P<win>.{0,$width})(?P<tail>.?)" -- "$lines" || true
    } | awk -F $'\x1f' '
        { n = $1; sub(/:.*/, "", n); kind = substr($1, length(n) + 2) }
        kind == "w" || !(n in shown) {
            shown[n] = ($2 ($3 == "" ? "" : "...") $4 ($5 == "" ? "" : "..."))
        }
        n + 0 > last { last = n + 0 }
        END { for (i = 1; i <= last; i++) if (i in shown) print shown[i] }'
}

# Lines lines either side of the message at <timestamp> in conversation <id>,
# the message itself marked with "> ".
context() {  # id timestamp [lines]
    local id="$1" ts="$2" n="${3:-5}" f
    case "$id" in ''|*[!A-Za-z0-9_-]*) die "not a conversation id: $id" ;; esac
    case "$n" in ''|*[!0-9]*) usage ;; esac
    f="$index/$id.txt"
    [ -f "$f" ] || die "no conversation $id in the index"
    awk -v ts="$ts " -v n="$n" '
        FNR == NR { if (!hit && index($0, ts) == 1) hit = FNR; next }
        !hit { exit 1 }
        FNR >= hit - n && FNR <= hit + n { print (FNR == hit ? "> " : "  ") $0 }
        END { if (!hit) exit 1 }' "$f" "$f" || die "no message at $ts in conversation $id"
}

refresh_index
case "$mode" in
    search) search "$1" ;;
    show) context "$@" ;;
esac
