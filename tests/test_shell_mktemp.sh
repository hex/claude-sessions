#!/usr/bin/env bash
# ABOUTME: Tests that every bash file cs keeps, shipped or test, gives mktemp a template under
# ABOUTME: ${TMPDIR:-/tmp}, so its temp files land where TMPDIR says, inside a sandbox too.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

setup() {
    TEST_TMPDIR="$(make_temp_dir test_shell_mktemp)"
}
teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
}

# Prints "file:line: text" for each mktemp in the bash files $@ that names no
# template: one followed only by options and redirections before the command
# ends ("mktemp", "mktemp -d", "mktemp -u 2>/dev/null"). macOS's mktemp puts
# such a file under the per-user directory confstr names, whatever TMPDIR
# says, and a sandbox that grants TMPDIR alone refuses it there. A "mktemp -u"
# is reported too: it makes nothing, but names a path in that same directory.
# mktemp counts as a command where a command can start: the start of the
# line, after ( (so after $( as well), ; | & ` { or !, and after then, do,
# else, if, elif, while, until and time. Lines ending in a backslash are
# joined first; the line number is the one the command starts on. Comment
# lines are skipped. It reads lines, not shell grammar, so some calls go
# unseen: one behind an assignment prefix or a command word (TMPDIR=x mktemp,
# exec mktemp), one whose name is built at run time, and one inside an eval or
# trap body. A templateless mktemp in a trailing comment or a quoted string
# that looks like a command is reported.
templateless_mktemps() {  # bash file...
    awk '
        BEGIN {
            before = "(^|[;&|(`{!]|(^|[ \t;&|(])(then|do|else|if|elif|while|until|time))[ \t]*$"
            arg = "[ \t]+(-[-A-Za-z]*|[0-9]*(<|>|>>)&?[ \t]*[^ \t;|&)<>]+)"
            bare = "^(" arg ")*[ \t]*([);|&`#]|$)"
        }
        FNR == 1 { held = "" }
        {
            if (held == "") at = FNR
            if (sub(/\\$/, "")) { held = held $0; next }
            line = held $0; held = ""
            if (line ~ /^[ \t]*#/) next
            seen = ""; rest = line
            while (match(rest, /mktemp([ \t);|&`]|$)/)) {
                pre = seen substr(rest, 1, RSTART - 1)
                after = substr(rest, RSTART + 6)
                if (pre ~ before && after ~ bare) { print FILENAME ":" at ": " line; break }
                seen = pre "mktemp"; rest = after
            }
        }
    ' "$@"
}

# Every bash file cs keeps, as paths from the top of the checkout: each
# tracked .sh (lib fragments, hooks, skill scripts, tests, the installer,
# build.sh), the commands under bin/ that carry no .sh, the installer's
# template and the bash completion.
kept_bash_files() {
    (
        cd "$SCRIPT_DIR/.." || exit 1
        git ls-files '*.sh' || exit 1
        ls bin/cs bin/cs-secrets bin/cs-statusline bin/cs-subagent-statusline install.sh.in completions/cs.bash
    )
}

# The scan names a templateless mktemp wherever a command can start, and
# nothing else. The fixture spells mktemp through $m, so this file holds no
# call of the kind it looks for.
test_mktemp_scan_flags_a_call_without_a_template_only() {
    local f="$TEST_TMPDIR/fixture.sh" m=mktemp out
    cat > "$f" <<FIXTURE
$m
d=\$($m -d)
f=\$($m) || exit 1
x=\$($m -d 2>/dev/null) || x=""
y="\$($m -q -d)/home"
p=\$(dirname "\$($m -u)")
s="\$($m).ps1"
t=\`$m -d\`
q="TEST_TMPDIR=\\"\\\$($m -d)\\""
if $m -d >/dev/null; then :; fi
a=\$($m -d \\
    2>&1)
d=\$($m -d "\${TMPDIR:-/tmp}/name.XXXXXX")
f=\$($m "\$dir/.name.XXXXXX") || exit 1
g=\$($m -d \\
    "\${TMPDIR:-/tmp}/name.XXXXXX")
# a=\$($m -d) in a comment
real=\$(command -v $m)
cat > "\$bin/$m" <<STUB
for tool in sed $m mv; do :; done
echo "$m: stub refused"
exec "\$${m}_bin" "\\\$@"
FIXTURE
    out="$(templateless_mktemps "$f")"
    assert_eq "$f:1: $m
$f:2: d=\$($m -d)
$f:3: f=\$($m) || exit 1
$f:4: x=\$($m -d 2>/dev/null) || x=\"\"
$f:5: y=\"\$($m -q -d)/home\"
$f:6: p=\$(dirname \"\$($m -u)\")
$f:7: s=\"\$($m).ps1\"
$f:8: t=\`$m -d\`
$f:9: q=\"TEST_TMPDIR=\\\"\\\$($m -d)\\\"\"
$f:10: if $m -d >/dev/null; then :; fi
$f:11: a=\$($m -d     2>&1)" "$out" "the scan's findings on the fixture" || return 1
}

# No bash file cs keeps calls mktemp without a template.
test_no_kept_bash_file_calls_mktemp_without_a_template() {
    local files f
    files="$(kept_bash_files)" || return 1
    for f in hooks/prompt-rewriter-vendor.sh hooks/prompt-rewriter-model.sh bin/cs bin/cs-secrets \
        skills/write-as-me/scripts/build-corpus.sh build.sh install.sh.in tests/test_lib.sh \
        tests/run_all.sh tests/test_shell_mktemp.sh completions/cs.bash; do
        assert_eq "$f" "$(printf '%s\n' "$files" | grep -x -F -- "$f")" "the scan covers $f" || return 1
    done
    # shellcheck disable=SC2086  # one file a word: no kept path holds a space
    assert_eq "" "$(cd "$SCRIPT_DIR/.." && templateless_mktemps $files)" \
        'every mktemp names a template under the temp directory (mktemp -d "${TMPDIR:-/tmp}/name.XXXXXX")' || return 1
}

echo ""
echo "Shell mktemp tests"
echo "=================="
echo ""

run_test test_mktemp_scan_flags_a_call_without_a_template_only
run_test test_no_kept_bash_file_calls_mktemp_without_a_template

report_results
