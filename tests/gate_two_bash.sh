#!/usr/bin/env bash
# ABOUTME: Runs each selected suite under the PATH Bash and the system Bash.
# ABOUTME: Keeps both logs and records every exit code before returning a verdict.
set -euo pipefail

usage='Usage: tests/gate_two_bash.sh --out <dir> [suite ...]'
fail() { echo "gate_two_bash: $1" >&2; exit 2; }
case "${1:-}" in
    --help) echo "$usage"; exit 0 ;;
    --out) [ -n "${2:-}" ] || fail "$usage" ;;
    "") fail "$usage" ;;
    *) fail "unknown argument $1" ;;
esac
out=$2
shift 2
dir="${CS_TEST_SUITE_DIR:-$(cd "$(dirname "$0")" && pwd)}"
for arg in "$out" "$@"; do
    case "$arg" in -*) fail "unknown argument $arg" ;; esac
done
mkdir -p "$out"
if [ -e "$out/summary" ] || [ -L "$out/summary" ] || ! (set -C; : > "$out/summary") 2>/dev/null; then
    fail "$out/summary already exists"
fi

automatic=0
if [ "$#" -eq 0 ]; then
    automatic=1
    set -- "$dir"/test_*.sh
fi
failed=0
count=0
for suite in "$@"; do
    case "$suite" in */*) ;; *) [ -e "$suite" ] || suite="$dir/$suite" ;; esac
    name=${suite##*/}
    [ "$name" != test_lib.sh ] || continue
    [ "$automatic" = 0 ] || [ -e "$suite" ] || continue
    [ -r "$suite" ] || fail "cannot read $suite"
    count=$((count + 1))
    for version in 5.3 3.2; do
        log="$out/$name-${version/./}.log"
        rc=0
        if [ "$version" = 5.3 ]; then
            CS_TEST_REQUIRE_TOOLS=1 bash "$suite" > "$log" 2>&1 || rc=$?
        else
            CS_TEST_REQUIRE_TOOLS=1 PATH="/bin:/opt/homebrew/bin:$PATH" /bin/bash "$suite" > "$log" 2>&1 || rc=$?
        fi
        printf '%s bash=%s exit=%s\n' "$name" "$version" "$rc" >> "$out/summary"
        [ "$rc" = 0 ] || failed=1
    done
done
[ "$count" -gt 0 ] || fail "no suites matched $dir/test_*.sh"
echo DONE >> "$out/summary"
exit "$failed"
