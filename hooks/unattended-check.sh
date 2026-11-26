#!/bin/bash
# ABOUTME: Runs an unattended run's Done when command items for one verify round, each under a timeout,
# ABOUTME: writing one result per item and, last, the round's wake file; started detached by stop-blocks.sh.
#
# usage: unattended-check.sh <verify dir> <results dir> <wake file>
#
# <verify dir> is the run's run/verify/: commands holds the items, one per
# line, as the item's number, its timeout in seconds and the command, split
# by the unit separator; sha the HEAD the round checks. <results dir> is the
# round's own folder, run/verify/checks/<nonce>/. Each command runs with
# bash -c from the working directory the hook started this in, the session's
# worktree, under gtimeout, timeout, or perl's alarm when neither is there,
# outside the sandbox. Its output goes to <results dir>/<n>.log and its
# result to <results dir>/<n>: the sha, the exit code and, when the timeout ended it, "timed
# out after <secs>s", one per line, renamed into place. The wake file is
# written from the EXIT trap, so a run cut short by a signal it can catch
# still wakes the session; one killed outright writes nothing, and the
# hook's deadline timer wakes it instead.
set -u

VERIFY="$1"
RESULTS="$2"
WAKE="$3"
# GNU timeout puts itself in a process group of its own, so a signal to this
# script's group misses it: the traps pass the signal on to the item running,
# which timeout hands to its command. The item runs in the background and is
# waited for, as bash runs a trap only once a foreground child has ended.
CHILD=""
trap ': > "$WAKE" 2>/dev/null' EXIT
trap '[ -z "$CHILD" ] || kill -TERM "$CHILD" 2>/dev/null; exit 143' TERM
trap '[ -z "$CHILD" ] || kill -TERM "$CHILD" 2>/dev/null; exit 130' INT

IFS= read -r SHA < "$VERIFY/sha" 2>/dev/null || SHA=""

if command -v gtimeout > /dev/null 2>&1; then
    TIMEOUT=gtimeout
elif command -v timeout > /dev/null 2>&1; then
    TIMEOUT=timeout
else
    TIMEOUT=""
fi

# Run <cmd> for at most <secs> seconds, its process in CHILD while it runs;
# the exit code is the command's, or 124 when the timeout ended it.
run_for() {  # secs, cmd
    local rc=0
    if [ -n "$TIMEOUT" ]; then
        "$TIMEOUT" -k 10 "$1" bash -c "$2" < /dev/null &
    else
        perl -e 'alarm shift; exec @ARGV or exit 127' "$1" bash -c "$2" < /dev/null &
    fi
    CHILD=$!
    wait "$CHILD" || rc=$?
    CHILD=""
    [ -n "$TIMEOUT" ] || [ "$rc" -ne 142 ] || rc=124
    return "$rc"
}

while IFS=$'\037' read -r n secs cmd; do
    case "$n" in ''|*[!0-9]*) continue ;; esac
    case "$secs" in ''|*[!0-9]*) secs=1800 ;; esac
    rc=0
    run_for "$secs" "$cmd" > "$RESULTS/$n.log" 2>&1 < /dev/null || rc=$?
    why=""
    [ "$rc" -ne 124 ] || why="timed out after ${secs}s"
    printf '%s\n%s\n%s\n' "$SHA" "$rc" "$why" > "$RESULTS/$n.tmp" \
        && mv "$RESULTS/$n.tmp" "$RESULTS/$n"
done < "$VERIFY/commands"
