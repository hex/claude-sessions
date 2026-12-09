#!/usr/bin/env bash
# ABOUTME: Tests that every bash file cs keeps, shipped or test, gives mktemp a template under
# ABOUTME: ${TMPDIR:-/tmp}, so its temp files land where TMPDIR says, inside a sandbox too.
# ABOUTME: hooks/prompt-rewriter-model.sh is the one exception: its run dir names the per-user folder.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

setup() {
    TEST_TMPDIR="$(make_temp_dir test_shell_mktemp)"
}
teardown() {
    [ -n "${TEST_TMPDIR:-}" ] && [ -d "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
}

# Prints "file:line: text" for each mktemp in the files $@ that names no
# template or passes -t: one followed only by options and redirections before
# the command ends ("mktemp", "mktemp -d", "mktemp -u 2>/dev/null"), and any
# "mktemp -t prefix", "-dt" or "-td". macOS's mktemp puts such a file under
# the per-user directory confstr names, whatever TMPDIR says, and a sandbox
# that grants TMPDIR alone refuses it there; -t is BSD-only as well. A
# "mktemp -u" is reported too: it makes nothing, but names a path in that same
# directory. GNU's --tmpdir, which honours TMPDIR, is not reported.
# mktemp counts as a command where a command can start: the start of the
# line, after ( or ) (so after $( and a case pattern as well), ; | & ` { or !,
# and after then, do, else, if, elif, while, until and time, named bare or by
# a path (/usr/bin/mktemp). Its arguments are read as words, quoted ones
# included, so a redirection to a quoted path is skipped as one. A comment
# line is skipped before lines ending in a backslash are joined, since such a
# backslash continues nothing; the line number is the one the command starts
# on. A .md file is read only inside its bash, sh and shell code fences.
# It reads lines, not shell grammar, so some calls go unseen: one behind an
# assignment prefix or a command word (TMPDIR=x mktemp, command mktemp, exec
# mktemp, env mktemp, sudo mktemp, xargs mktemp, coproc mktemp), one named
# behind a backslash (\mktemp -d), one whose name is a variable or is built at
# run time, one quoted as a command name ("$bin/mktemp" -d), one whose option
# is quoted (mktemp "-d", and mktemp '-t' prefix: the quoted option is read as
# the template), one inside a quoted string run by sh -c, an eval or a trap
# body, one whose options come from a variable ($opts, read as the template),
# one in a markdown fence that is unlabelled, opened with ~~~, set in a
# blockquote (> ```bash), nested in a four-backtick fence, or labelled with
# anything but bash, sh or shell alone (zsh, BASH, a space before bash, bash
# title="x"), and GNU's -p DIR with no template. A template is not checked to
# sit under TMPDIR: "mktemp -d /tmp/x.XXXXXX" passes. A templateless mktemp in
# a trailing comment, a heredoc body or a quoted string that looks like a
# command is reported, and so is "mktemp -- -t", where -t is the template and
# the scan reads it as the option.
templateless_mktemps() {  # file...
    awk '
        BEGIN {
            before = "(^|[;&|()`{!]|(^|[ \t;&|(])(then|do|else|if|elif|while|until|time))[ \t]*$"
            path = "[^ \t;&|()<>`\"\047=]*/$"
            word = "^([^ \t;&|()<>`\"\047]|\"[^\"]*\"|\047[^\047]*\047)+"
            redirect = "^[0-9]*(<>|>>|>\\||&>>|&>|[<>]&?)"
        }
        # 1 when the arguments that open s name no template or pass -t.
        function templateless(s,    w) {
            while (1) {
                sub(/^[ \t]+/, "", s)
                if (match(s, redirect)) {
                    s = substr(s, RLENGTH + 1)
                    sub(/^[ \t]+/, "", s)
                    if (!match(s, word)) return 1
                    s = substr(s, RLENGTH + 1)
                    continue
                }
                if (!match(s, word)) return 1
                w = substr(s, 1, RLENGTH)
                s = substr(s, RLENGTH + 1)
                if (w ~ /^#/) return 1
                if (w ~ /^--tmpdir(=|$)/) return 0
                if (w ~ /^-[A-Za-z]*t/) return 1
                if (w !~ /^-/) return 0
            }
        }
        FNR == 1 { held = ""; fenced = 0; shell = 0 }
        FILENAME ~ /\.md$/ {
            if ($0 ~ /^[ \t]*```/) {
                if (fenced) { fenced = 0; shell = 0 }
                else { fenced = 1; shell = ($0 ~ /^[ \t]*```(bash|sh|shell)[ \t]*$/) }
                held = ""
                next
            }
            if (!shell) next
        }
        {
            if (held == "") {
                at = FNR
                if ($0 ~ /^[ \t]*#/) next
            }
            if (sub(/\\$/, "")) { held = held $0; next }
            line = held $0; held = ""
            seen = ""; rest = line
            while (match(rest, /mktemp([ \t);|&`<>]|$)/)) {
                pre = seen substr(rest, 1, RSTART - 1)
                after = substr(rest, RSTART + 6)
                command = pre
                sub(path, "", command)
                if (command ~ before && templateless(after)) { print FILENAME ":" at ": " line; break }
                seen = pre "mktemp"; rest = after
            }
        }
    ' "$@"
}

# Every file the scan reads, as paths from the top of the checkout: each
# tracked .sh (lib fragments, hooks, skill scripts, tests, the installer,
# build.sh), the commands under bin/ that carry no .sh, the installer's
# template, the bash completion, and the command and skill files whose shell
# blocks the model is told to run.
scanned_files() {
    (
        cd "$SCRIPT_DIR/.." || exit 1
        git ls-files '*.sh' 'commands/*.md' '.claude/commands/*.md' 'skills/*SKILL.md' || exit 1
        ls bin/cs bin/cs-secrets bin/cs-statusline bin/cs-subagent-statusline install.sh.in completions/cs.bash
    )
}

# Fails when a file in $@, a path from the top of the checkout, calls mktemp
# without a template, naming each call, or when the scan cannot read one of
# them: a file it could not open has no findings to show.
files_hold_no_templateless_mktemp() {  # file...
    local out err="$TEST_TMPDIR/scan-errors"
    out="$(cd "$SCRIPT_DIR/.." && templateless_mktemps "$@" 2>"$err")" || {
        echo "  FAIL: the scan could not read every file it was given: $(cat "$err")"
        return 1
    }
    assert_eq "" "$out" \
        'every mktemp names a template (mktemp -d "${TMPDIR:-/tmp}/name.XXXXXX"; hooks/prompt-rewriter-model.sh names the per-user folder instead of TMPDIR)' || return 1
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
$m -t cs
d=\$($m -d -t cs)
d=\$($m -dt cs)
d=\$($m -td "\${TMPDIR:-/tmp}/cs.XXXXXX")
p=\$(/usr/bin/$m -d)
case \$1 in x) $m -d ;; esac
# a comment line that ends in a backslash \\
$m -d
$m>/dev/null
x=\$($m -d 2>"/a b/err")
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
$m --tmpdir
/usr/bin/$m -d "\${TMPDIR:-/tmp}/name.XXXXXX"
x=/usr/bin/$m
FIXTURE
    out="$(templateless_mktemps "$f")" || return 1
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
$f:11: a=\$($m -d     2>&1)
$f:13: $m -t cs
$f:14: d=\$($m -d -t cs)
$f:15: d=\$($m -dt cs)
$f:16: d=\$($m -td \"\${TMPDIR:-/tmp}/cs.XXXXXX\")
$f:17: p=\$(/usr/bin/$m -d)
$f:18: case \$1 in x) $m -d ;; esac
$f:20: $m -d
$f:21: $m>/dev/null
$f:22: x=\$($m -d 2>\"/a b/err\")" "$out" "the scan's findings on the fixture" || return 1
}

# In a markdown file the scan reads the bash, sh and shell code fences only,
# indented ones too, and nothing in prose or in a fence of another language.
test_mktemp_scan_reads_only_the_shell_fences_of_a_markdown_file() {
    local f="$TEST_TMPDIR/fixture.md" m=mktemp out
    cat > "$f" <<FIXTURE
Run \`$m\` in prose.
\`\`\`bash
d=\$($m -d)
\`\`\`
\`\`\`text
$m
\`\`\`
   \`\`\`sh
   f=\$($m)
   \`\`\`
FIXTURE
    out="$(templateless_mktemps "$f")" || return 1
    assert_eq "$f:3: d=\$($m -d)
$f:9:    f=\$($m)" "$out" "the scan's findings on the markdown fixture" || return 1
}

# A file the scan cannot open fails the check: it has no findings to show, and
# an empty list must not read as a clean one.
test_the_check_fails_on_a_file_the_scan_cannot_read() {
    local out status=0
    out="$(files_hold_no_templateless_mktemp "$TEST_TMPDIR/missing.sh")" || status=$?
    assert_eq 1 "$status" "the check's exit status on a missing file" || return 1
    assert_output_contains "$out" "^  FAIL: the scan could not read every file it was given: .*missing\.sh" \
        "the failure names the file the scan could not open" || return 1
}

# No file the scan reads calls mktemp without a template.
test_no_scanned_file_calls_mktemp_without_a_template() {
    local files f
    files="$(scanned_files)" || return 1
    for f in hooks/prompt-rewriter-vendor.sh hooks/prompt-rewriter-model.sh bin/cs bin/cs-secrets \
        skills/write-as-me/scripts/build-corpus.sh build.sh install.sh.in tests/test_lib.sh \
        tests/run_all.sh tests/test_shell_mktemp.sh completions/cs.bash .claude/commands/release.md \
        skills/store-secret/SKILL.md; do
        assert_eq "$f" "$(printf '%s\n' "$files" | grep -x -F -- "$f")" "the scan covers $f" || return 1
    done
    # shellcheck disable=SC2086  # one file a word: no scanned path holds a space
    files_hold_no_templateless_mktemp $files || return 1
}

echo ""
echo "Shell mktemp tests"
echo "=================="
echo ""

run_test test_mktemp_scan_flags_a_call_without_a_template_only
run_test test_mktemp_scan_reads_only_the_shell_fences_of_a_markdown_file
run_test test_the_check_fails_on_a_file_the_scan_cannot_read
run_test test_no_scanned_file_calls_mktemp_without_a_template

report_results
