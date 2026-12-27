#!/usr/bin/env bash
# ABOUTME: Measure token growth between starting and arming a handoff.
# ABOUTME: Share a rolling cost estimate across sessions with the same window.
set -euo pipefail

skip() { echo "Handoff cost not recorded: $1."; exit 0; }

case ${1:-} in
    start|arm) ;;
    *) echo "Usage: handoff-cost.sh start|arm" >&2; exit 2 ;;
esac
[ -z "${CS_GROUP_LAUNCH:-}" ] || skip "group sandbox"

[ -n "${CLAUDE_SESSION_META_DIR:-${CLAUDE_SESSION_DIR:-}}" ] || skip "no context reading"
dir=${CLAUDE_SESSION_META_DIR:-$CLAUDE_SESSION_DIR/.cs}/local
start=$dir/rotate-start
if [ "$1" = start ]; then
    rm -f "$start"
else
    trap 'rm -f "$start"' EXIT
fi

[ -f "$dir/context-marks" ] && read -r _ current _ _ _ window sid < "$dir/context-marks" || skip "no context reading"
case $sid in ''|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-]*) skip "no context reading" ;; esac
case $current in ''|*[!0123456789]*) skip "no context reading" ;; esac
if [ "$1" = start ]; then
    printf '%s %s\n' "$sid" "$current" > "$start.tmp"
    mv "$start.tmp" "$start"
    exit 0
fi

[ -f "$start" ] && read -r previous_sid previous < "$start" || skip "no starting reading"
case $previous in ''|*[!0123456789]*) skip "no starting reading" ;; esac
[ "$sid" = "$previous_sid" ] || skip "conversation changed"
case $window in ''|0|*[!0123456789]*) skip "unknown window" ;; esac
growth=$((10#$current - 10#$previous))
(( growth > 0 )) || skip "context did not grow"

cache=$HOME/.cache/cs/rotation
mkdir -p "$cache"
file=$cache/$window
lock=$file.lock
for attempt in 1 2 3 4 5; do
    if ( set -C; echo $$ > "$lock" ) 2>/dev/null; then
        trap 'rm -f "$start" "$file.tmp" "$lock"' EXIT
        break
    fi
    pid=""
    if [ -f "$lock" ]; then read -r pid < "$lock" || :; fi
    if [[ $pid =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$pid" 2>/dev/null &&
        read -r owner < "$lock" && [ "$owner" = "$pid" ]; then
        rm -f "$lock"
    fi
    if [ "$attempt" = 5 ]; then
        echo "Handoff cost not recorded: $lock is held by pid $pid."
        exit 1
    fi
    sleep 0.2
done

# Keep chronological order on disk. Sort a copy of the last twenty
# samples for the lower 90th percentile, including this handoff.
source_file=/dev/null
if [ -f "$file" ]; then source_file=$file; fi
awk -v growth="$growth" '
    /^h [0-9]+$/ { samples[++n] = $2 }
    END {
        samples[++n] = growth
        first = n > 20 ? n - 19 : 1
        for (i = first; i <= n; i++) {
            value = samples[i] + 0
            j = count++
            while (j > 0 && sorted[j-1] > value) {
                sorted[j] = sorted[j-1]
                j--
            }
            sorted[j] = value
        }
        estimate = count < 5 ? 40000 : sorted[int((count-1)*9/10)]
        print (estimate < 20000 ? 20000 : estimate)
        for (i = first; i <= n; i++) print "h", samples[i]
    }
' "$source_file" > "$file.tmp"
read -r estimate < "$file.tmp"
mv "$file.tmp" "$file"
echo "Handoff cost recorded: $growth tokens; H is now $estimate."
