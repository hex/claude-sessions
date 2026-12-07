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
# worktree, under gtimeout, timeout, or perl when neither is there,
# outside the sandbox. Its output goes to <results dir>/<n>.log and its
# result to <results dir>/<n>: the sha, the exit code and, when the timeout ended it, "timed
# out after <secs>s", one per line, renamed into place. The wake file is
# written from the EXIT trap, so a run cut short by a signal it can catch
# still wakes the session; one killed outright writes nothing, and the
# hook's deadline timer wakes it instead. While an item runs, <results
# dir>/running holds the process that supervises it, timeout, gtimeout or
# perl, and below it when that process started, as ps prints lstart: a run
# killed outright leaves the item going, and the hook stops it through that
# process, told from a later one given its number by the start.
set -u

VERIFY="$1"
RESULTS="$2"
WAKE="$3"
# GNU timeout puts itself in a process group of its own, so a signal to this
# script's group misses it: the traps pass the signal on to the item running,
# which timeout hands to its command. The item runs in the background and is
# waited for, as bash runs a trap only once a foreground child has ended.
CHILD=""
# The wake file is under the session, which the run's shell can write, and
# this script writes it long after the hook checked its folder: the folder is
# resolved here, at the start, and the wake is written only while the folder
# still resolves there and the wake's own name is no link, so neither, made
# a link while the items ran, takes the write out of the session.
WAKE_DIR=$(cd -P -- "${WAKE%/*}" 2> /dev/null && pwd -P) || WAKE_DIR=""
wake() {
    [ -n "$WAKE_DIR" ] && [ ! -L "$WAKE" ] \
        && [ "$(cd -P -- "${WAKE%/*}" 2> /dev/null && pwd -P)" = "$WAKE_DIR" ] || return 0
    : > "$WAKE"
}
# The refs as the check run leaves them, written to <results dir>/refs-after
# once the last item has ended, before the wake, in the lines stop-blocks.sh
# reads before the run (_run_refs_snapshot): each ref as
# "<ref><tab><object>", then the base checkout's HEAD as "HEAD<tab><what it
# holds>". The hook holds the checks to the refs as they stood when the last
# item ended, so a ref that moves later, while the verifier runs, is no move
# of the checks. When git cannot list them the file is written empty, which
# the hook reads as refs it could not read. A run cut short, by a signal or
# killed outright, writes none, as its item may still be moving a ref: the
# hook reads the refs itself at the compare. Read in the git folder the run's
# run/common records, the folder above <verify dir>, not in the one the
# worktree's .git file names, which the run can rewrite; written empty when
# that folder holds a commondir, as git would read another folder's refs, or
# when its path leads through a link at any level, as a folder the run moved
# and linked back would have git read the folder the run chose.
refs_after() {
    local common="" refs head=""
    { IFS= read -r common < "$VERIFY/../common" && [ -d "$common" ] \
        && [ "$(cd -P -- "$common" 2> /dev/null && pwd -P)" = "$common" ] \
        && [ ! -e "$common/commondir" ] && [ ! -L "$common/commondir" ] \
        && refs=$(GIT_COMMON_DIR="$common" git --git-dir="$common" for-each-ref --format='%(refname)%09%(objectname)' 2> /dev/null) \
        && { IFS= read -r head < "$common/HEAD" || [ -n "$head" ]; } && [ -n "$head" ] \
        && printf '%s\nHEAD\t%s\n' "$refs" "$head"; } > "$RESULTS/refs-after.tmp" 2> /dev/null
    mv "$RESULTS/refs-after.tmp" "$RESULTS/refs-after"
}
trap 'wake 2>/dev/null' EXIT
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
# the exit code is the command's, or, when the timeout ended it, 124, or
# under timeout and gtimeout 137 when it took their SIGKILL to end it, which
# the caller tells from a command's own by the time it ran. Without
# timeout or gtimeout, perl does their work: the command runs in a process
# group of its own, which the timeout signals whole, TERM and then KILL 10
# seconds on, as timeout -k 10 does, so a compound command's children go
# with it; a TERM or INT perl gets ends the group the same way, TERM and
# then KILL 10 seconds on, and perl waits for the command before it exits
# with 143 or 130, so a command that ignores TERM does not outlive a round
# that was closed. A second TERM, as this script's trap and the hook can
# both send one, changes nothing. Perl leads a process group of its own, as
# timeout does, so a kill of this script's group leaves it to end the item.
run_for() {  # secs, cmd
    local rc=0
    if [ -n "$TIMEOUT" ]; then
        "$TIMEOUT" -k 10 "$1" bash -c "$2" < /dev/null &
    else
        perl -e '
            my $secs = shift;
            setpgrp(0, 0);
            my $pid = fork;
            defined $pid or exit 127;
            if ($pid == 0) { setpgrp(0, 0); exec @ARGV or exit 127; }
            setpgrp($pid, $pid);
            my ($timed_out, $stopped, $signalled) = (0, 0, 0);
            my $end = sub { kill($signalled++ ? "KILL" : "TERM", -$pid); alarm 10 };
            $SIG{ALRM} = sub { $timed_out = 1 unless $stopped; $end->() };
            $SIG{TERM} = sub { $stopped ||= 143; $end->() unless $signalled };
            $SIG{INT} = sub { $stopped ||= 130; $end->() unless $signalled };
            alarm $secs;
            while (waitpid($pid, 0) == -1 && $!{EINTR}) {}
            my $status = $?;
            alarm 0;
            kill "KILL", -$pid if $signalled;
            exit $stopped if $stopped;
            exit 124 if $timed_out;
            exit($status & 127 ? 128 + ($status & 127) : $status >> 8);
        ' "$1" bash -c "$2" < /dev/null &
    fi
    CHILD=$!
    { printf '%s\n%s\n' "$CHILD" "$(env LC_ALL=C ps -o lstart= -p "$CHILD")" > "$RESULTS/running.tmp" \
        && mv "$RESULTS/running.tmp" "$RESULTS/running"; } 2> /dev/null
    wait "$CHILD" || rc=$?
    CHILD=""
    : 2> /dev/null > "$RESULTS/running"
    return "$rc"
}

while IFS=$'\037' read -r n secs cmd; do
    case "$n" in ''|*[!0-9]*) continue ;; esac
    case "$secs" in ''|*[!0-9]*) secs=1800 ;; esac
    rc=0
    started=$SECONDS
    run_for "$secs" "$cmd" > "$RESULTS/$n.log" 2>&1 < /dev/null || rc=$?
    # 124 is the timeout's code, and 137 its code for an item it had to
    # kill, and each is also any command's own: it is the timeout only once
    # the item has run for its whole time.
    why=""
    case "$rc" in
        124|137) [ $((SECONDS - started)) -lt "$secs" ] || why="timed out after ${secs}s" ;;
    esac
    printf '%s\n%s\n%s\n' "$SHA" "$rc" "$why" > "$RESULTS/$n.tmp" \
        && mv "$RESULTS/$n.tmp" "$RESULTS/$n"
done < "$VERIFY/commands"
refs_after 2>/dev/null
