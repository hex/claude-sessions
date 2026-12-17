#!/usr/bin/env bash
# ABOUTME: Exercises the status line's window estimate, growth percentile and rotation marks.
# ABOUTME: Checks the boundary verdicts, invalid inputs and operation without external commands.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"
# shellcheck source=lib/04-context-marks.sh
source "$SCRIPT_DIR/../lib/04-context-marks.sh" || exit 1

test_marks_window() {
    cs_marks_window 313213 78 || return 1
    assert_eq 400000 "$_MARKS_WINDOW" "round to the nearest 100k" || return 1
    cs_marks_window 456398 46 || return 1
    assert_eq 1000000 "$_MARKS_WINDOW" "million-token window" || return 1
    cs_marks_window 120000 30 || return 1
    assert_eq 400000 "$_MARKS_WINDOW" "30 percent is usable" || return 1
    cs_marks_window 100000 29 || return 1
    assert_eq "" "$_MARKS_WINDOW" "29 percent is too coarse" || return 1
    cs_marks_window 0 0 || return 1
    assert_eq "" "$_MARKS_WINDOW" "no usage yet" || return 1
    cs_marks_window 0135000 030 || return 1
    assert_eq 500000 "$_MARKS_WINDOW" "decimal inputs and halfway rounding" || return 1
}

test_marks_growth() {
    cs_marks_g 100000 101000 103000 106000 110000 115000 121000 || return 1
    assert_eq 5000 "$_MARKS_G" "six steps" || return 1
    cs_marks_g 100000 101000 103000 106000 110000 115000 || return 1
    assert_eq 4000 "$_MARKS_G" "five steps end cold start" || return 1
    cs_marks_g 100000 101000 103000 106000 110000 || return 1
    assert_eq 20000 "$_MARKS_G" "four steps are still a cold start" || return 1
    cs_marks_g 100000 101000 103000 106000 || return 1
    assert_eq 20000 "$_MARKS_G" "cold start" || return 1
    cs_marks_g 300000 50000 51000 52000 53000 54000 || return 1
    assert_eq 1000 "$_MARKS_G" "a decrease contributes zero" || return 1
    cs_marks_g 0 9000 17000 24000 30000 35000 || return 1
    assert_eq 8000 "$_MARKS_G" "sort descending growths before selecting" || return 1
    local i total=901000
    set -- 1000 901000
    for ((i=1; i<=30; i++)); do
        total=$((total + i * 1000))
        set -- "$@" "$total"
    done
    cs_marks_g "$@" || return 1
    assert_eq 27000 "$_MARKS_G" "drop the oldest 900000-token jump" || return 1
}

_check_marks() {  # expected, C, window, H, G
    local expected="$1"
    shift
    cs_marks_compute "$@" || return 1
    assert_eq "$expected" "$_MARKS_A $_MARKS_HEADS_UP $_MARKS_ROTATE $_MARKS_FORCED $_MARKS_VERDICT" \
        "marks and verdict for $*" || return 1
}

test_marks_limits() {
    _check_marks "368000 168000 228000 328000 ok" 0 400000 40000 20000 || return 1
    _check_marks "368000 168000 228000 328000 ok" 0 400000 '' 20000 || return 1
    _check_marks "368000 147200 184000 328000 ok" 0 400000 40000 50000 || return 1
    _check_marks "920000 400000 600000 800000 ok" 0 1000000 40000 20000 || return 1
    _check_marks "368000 188000 248000 348000 ok" 0 400000 10000 20000 || return 1
    _check_marks "- - - - ok" 390000 '' 40000 20000 || return 1
}

test_marks_verdicts() {
    local marks="368000 168000 228000 328000"
    _check_marks "$marks ok" 167999 400000 40000 20000 || return 1
    _check_marks "$marks heads-up" 168000 400000 40000 20000 || return 1
    _check_marks "$marks heads-up" 227999 400000 40000 20000 || return 1
    _check_marks "$marks rotate" 228000 400000 40000 20000 || return 1
    _check_marks "$marks rotate" 327999 400000 40000 20000 || return 1
    _check_marks "$marks forced" 328000 400000 40000 20000 || return 1
}

test_marks_invalid() {
    local rc=0
    _MARKS_WINDOW=w _MARKS_G=g _MARKS_A=a _MARKS_HEADS_UP=h _MARKS_ROTATE=r _MARKS_FORCED=f _MARKS_VERDICT=v
    cs_marks_g 100 abc 300 || rc=$?
    assert_eq 1 "$rc" "bad growth sample" || return 1
    rc=0
    cs_marks_compute abc 400000 40000 20000 || rc=$?
    assert_eq 1 "$rc" "bad usage" || return 1
    rc=0
    cs_marks_window 5 x || rc=$?
    assert_eq 1 "$rc" "bad percentage" || return 1
    rc=0
    cs_marks_compute 0 '' '' -1 || rc=$?
    assert_eq 1 "$rc" "validate growth even with an unknown window" || return 1
    rc=0
    cs_marks_compute 0 0 40000 20000 || rc=$?
    assert_eq 1 "$rc" "a zero window is no window" || return 1
    assert_eq "w g a h r f v" "$_MARKS_WINDOW $_MARKS_G $_MARKS_A $_MARKS_HEADS_UP $_MARKS_ROTATE $_MARKS_FORCED $_MARKS_VERDICT" \
        "invalid inputs leave all marks alone" || return 1
}

test_marks_without_commands() {
    local PATH=/nonexistent
    cs_marks_window 313213 78 || return 1
    assert_eq 400000 "$_MARKS_WINDOW" "window without commands" || return 1
    cs_marks_g 100000 101000 103000 106000 110000 115000 121000 || return 1
    assert_eq 5000 "$_MARKS_G" "growth without commands" || return 1
    _check_marks "368000 168000 228000 328000 forced" 328000 400000 40000 20000 || return 1
}

run_test test_marks_window
run_test test_marks_growth
run_test test_marks_limits
run_test test_marks_verdicts
run_test test_marks_invalid
run_test test_marks_without_commands

report_results
