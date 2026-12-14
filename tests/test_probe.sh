#!/usr/bin/env bash
# ABOUTME: Exercises tests/probe.sh in temporary fixtures.
# ABOUTME: Checks command lookup, isolated paths, literal arguments and cleanup.
set -euo pipefail

case "${1:-}" in
    --help) echo "Usage: tests/test_probe.sh"; exit 0 ;;
    "") ;;
    *) echo "test_probe: unknown argument $1" >&2; exit 2 ;;
esac
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

make_clone() {
    clone="$TEST_TMPDIR/fake clone"
    mkdir -p "$clone/bin" || return 1
    cat > "$clone/bin/cs" <<'CS'
#!/bin/sh
echo "$0"
printf '%s\n' "$HOME" "$CS_SESSIONS_ROOT" "$CS_BIN" > "$0.facts"
CS
    chmod +x "$clone/bin/cs"
}

test_probe_runs_clone() {
    make_clone || return 1
    local facts="$clone/bin/cs.facts" out home
    out=$(bash "$SCRIPT_DIR/probe.sh" --clone "$clone" -- cs) || return 1
    assert_eq "$clone/bin/cs" "$out" "clone wins" || return 1
    home=$(head -1 "$facts") || return 1
    [ -n "$home" ] && [ "$home" != "$HOME" ] || return 1
    assert_eq "$home
$home/sessions
$clone/bin/cs" "$(cat "$facts")" "scratch paths" || return 1
    assert_not_exists "$home" "scratch HOME removed" || return 1
}

test_probe_rejects_shadow() {
    make_clone || return 1
    local rc=0 out
    cp "$clone/bin/cs" "$TEST_TMPDIR/cs" || return 1
    out=$(bash "$SCRIPT_DIR/probe.sh" --clone "$clone" --stub-dir "$TEST_TMPDIR" -- cs 2>&1) || rc=$?
    assert_eq 2 "$rc" "refuse shadow" || return 1
    assert_eq "probe: cs resolves to $TEST_TMPDIR/cs, expected $clone/bin/cs" "$out" "offending path" || return 1
}

test_probe_preserves_arguments_and_status() {
    make_clone || return 1
    local rc=0 out home
    cat > "$TEST_TMPDIR/check" <<'CHECK'
#!/bin/sh
[ -d "$CS_SESSIONS_ROOT" ] || exit 1
echo "$HOME"
echo "$1"
exit 37
CHECK
    chmod +x "$TEST_TMPDIR/check" || return 1
    out=$(bash "$SCRIPT_DIR/probe.sh" --clone "$clone" --stub-dir "$TEST_TMPDIR" -- check 'a * $HOME') || rc=$?
    assert_eq 37 "$rc" "command status" || return 1
    home=${out%%$'\n'*}
    assert_eq "$home
a * \$HOME" "$out" "one literal argument" || return 1
    assert_not_exists "$home" "cleanup on failure" || return 1
}

test_probe_preserves_optional_settings() {
    make_clone || return 1
    local out tmp="$TEST_TMPDIR/temp space"
    mkdir "$tmp" || return 1
    cat > "$TEST_TMPDIR/settings" <<'CHECK'
#!/bin/sh
if [ "${LANG+x}" ]; then printf 'LANG=%s\n' "$LANG"; fi
if [ "${TMPDIR+x}" ]; then printf 'TMPDIR=%s\n' "$TMPDIR"; fi
if [ "${PROBE_EXTRA+x}" ]; then echo unexpected; fi
CHECK
    chmod +x "$TEST_TMPDIR/settings" || return 1
    out=$(LANG=C TMPDIR="$tmp" PROBE_EXTRA=yes bash "$SCRIPT_DIR/probe.sh" --clone "$clone" -- "$TEST_TMPDIR/settings") || return 1
    assert_eq "LANG=C
TMPDIR=$tmp" "$out" "preserve only the requested settings" || return 1
    out=$(unset LANG TMPDIR; bash "$SCRIPT_DIR/probe.sh" --clone "$clone" -- "$TEST_TMPDIR/settings") || return 1
    assert_eq "" "$out" "unset settings stay absent" || return 1
}

test_probe_guards_python_lookup() {
    make_clone || return 1
    local rc=0 out
    out=$(bash "$SCRIPT_DIR/probe.sh" --clone "$clone" -- /bin/echo ok 2>&1) || rc=$?
    assert_eq 0 "$rc" "ordinary commands run without a Python stub" || return 1
    assert_eq ok "$out" "echo output" || return 1

    # A clone-local Python must also lose to the guard.
    printf '#!/bin/sh\nexit 99\n' > "$clone/bin/python3"
    chmod +x "$clone/bin/python3" || return 1
    out=$(bash "$SCRIPT_DIR/probe.sh" --clone "$clone" -- python3 -c 1 2>"$TEST_TMPDIR/error") || rc=$?
    assert_eq 127 "$rc" "blocked Python status" || return 1
    assert_eq "" "$out" "no stdout" || return 1
    assert_eq 'probe: /usr/bin/python3 is not allowed; put a python3 in --stub-dir' \
        "$(cat "$TEST_TMPDIR/error")" "Python guard diagnostic" || return 1

    printf '#!/bin/sh\necho "stub $*"\n' > "$TEST_TMPDIR/python3"
    chmod +x "$TEST_TMPDIR/python3" || return 1
    out=$(bash "$SCRIPT_DIR/probe.sh" --clone "$clone" --stub-dir "$TEST_TMPDIR" -- python3 -c 1 2>&1) || return 1
    assert_eq 'stub -c 1' "$out" "explicit stub wins" || return 1
}

run_test test_probe_runs_clone
run_test test_probe_rejects_shadow
run_test test_probe_preserves_arguments_and_status
run_test test_probe_preserves_optional_settings
run_test test_probe_guards_python_lookup
report_results
