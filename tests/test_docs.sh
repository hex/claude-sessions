#!/usr/bin/env bash
# ABOUTME: Contract pins for the reference docs: env-var coverage and backend lists.
# ABOUTME: Derives its expectations from source rather than a hand-written list.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

REPO="$SCRIPT_DIR/.."

# README.md points at docs/configuration.md as "Every environment variable cs
# reads", so README is the promise and configuration.md is the payload. Deriving
# the required set from README rather than from a list in this file is the whole
# point: a variable documented in one place and not the other fails here without
# anyone remembering to update a pin.
#
# Deliberately NOT derived from a `${CS_*}` scan of lib/ and hooks/: that set
# includes internal plumbing (test seams, values cs exports to its own children)
# which is not a user contract, and promoting it to one is a product decision.
test_configuration_documents_every_env_var_the_readme_names() {
    local missing
    missing=$(comm -23 \
        <(grep -oE 'CS_[A-Z0-9_]+' "$REPO/README.md" | sort -u) \
        <(grep -oE 'CS_[A-Z0-9_]+' "$REPO/docs/configuration.md" | sort -u))
    if [ -n "$missing" ]; then
        echo "  FAIL: README names these but docs/configuration.md does not carry them:"
        printf '    %s\n' $missing
        return 1
    fi
    # Reachability: the comparison is worthless if either side reads empty.
    local count
    count=$(grep -coE 'CS_[A-Z0-9_]+' "$REPO/docs/configuration.md" | tr -d '[:space:]')
    [ "${count:-0}" -gt 5 ] \
        || { echo "  FAIL: configuration.md yielded $count env vars; the extraction is broken"; return 1; }
}

# The secrets backend name is spelled in the code that validates it plus three
# prose copies. `wcm` was absent from all three while the code accepted it.
test_every_backend_the_code_accepts_is_documented() {
    local backends f b
    # The validated set, from the one place that rejects anything else.
    # Read the alternation the validator rejects everything else against, and
    # split it. No hardcoded fallback: with one, a fourth backend added to the
    # code and omitted from the docs shipped green, which is the entire drift
    # class this test exists for. An extraction that finds nothing is a broken
    # test, not a passing one.
    backends=$(grep -oE '^[[:space:]]*keychain\|[a-z|]+\)' "$REPO/bin/cs-secrets" \
        | head -1 | tr -d ' )' | tr '|' ' ')
    [ -n "$backends" ] \
        || { echo "  FAIL: could not read the backend set from bin/cs-secrets"; return 1; }
    case "$backends" in
        *keychain*) ;;
        *) echo "  FAIL: extraction produced '$backends', which is not the backend set"; return 1 ;;
    esac
    for f in "$REPO/docs/secrets.md" "$REPO/docs/configuration.md" "$REPO/bin/cs-secrets"; do
        for b in $backends; do
            grep -qF "$b" "$f" \
                || { echo "  FAIL: $(basename "$f") never names the '$b' backend"; return 1; }
        done
    done
}

# The closing summary claimed hooks detect a session via CLAUDE_SESSION_NAME and
# are inert without it. cs-resolve.sh has a second arm that walks up from the
# opened directory, so a front end that exports nothing still activates them —
# and the page's own resolution section says so. Pin both halves: the false
# mechanism must stay gone, and the real one must stay stated.
test_hooks_doc_states_both_resolution_arms() {
    local doc="$REPO/docs/hooks.md"
    assert_file_not_contains "$doc" "detected via .CLAUDE_SESSION_NAME. environment variable" \
        "the env-var-only activation claim must not return" || return 1
    assert_file_contains "$doc" "walking up from the directory" \
        "the doc must state the arm that makes the claim false" || return 1
    assert_file_contains "$doc" "cs_resolve_session" \
        "and name the function that owns the contract" || return 1
    assert_file_contains "$doc" "CLAUDE_CODE_ENTRYPOINT" \
        "and the front-end test that keeps a terminal claude out of the walk" || return 1
}


# Rotation made "read all narratives on resume" false, and size made "read the
# live narratives" false too (one teammate file measured 801 KB): a resume reads
# its own narrative in full and a teammate's only from the line the digest
# names. No user-facing surface may say otherwise: the lib templates, the
# hooks, the commands, README and docs.
# lib/45-migrate.sh is exempt: migrate_narrative_resume_wording's grep/sed/awk
# patterns must name the dead sentence verbatim to find and rewrite it in files
# cs already wrote. That is a matcher, not a surface telling anyone to read
# every narrative.
test_no_surface_tells_a_resume_to_read_every_narrative() {
    local hits
    hits=$(grep -rniE "read all narrative|read all of them|reads all of them|everyone reads all|read the live narrative|reads the live files|read the live files|read all the session documentation" \
        "$REPO/lib" "$REPO/hooks" "$REPO/commands" "$REPO/README.md" "$REPO/docs"/*.md 2>/dev/null \
        | grep -v '/lib/45-migrate\.sh:' || true)
    if [ -n "$hits" ]; then
        echo "  FAIL: these surfaces still tell a resume to read every narrative:"
        printf '    %s\n' "$hits"
        return 1
    fi
}

# A `grep -q` exits at its first match, so feeding it from a pipe leaves the
# writer with nowhere to put the rest: the writer dies of SIGPIPE, `pipefail`
# promotes 141 to the pipeline's status, and a pattern that MATCHED reads as a
# failure. Measured on a loaded runner as 3 red runs in 40 (see the
# assert_output_contains comment in test_lib.sh, which is the fix: a here-string
# is a file, and a file has no reader to close). The class is closed here rather
# than site by site, since every new suite would otherwise reintroduce it.
#
# The search is for a writer piping into `grep -q`; a `grep -q <<< "$var"` and a
# `grep -q -- pattern file` are both fine. Comment lines are skipped so the
# prose that explains the trap (here and in test_lib.sh) is not a hit, and so is
# anything inside `sh -c`: test_scope_prompt probes a PATH's own grep through a
# real pipeline there, and a here-string is not POSIX sh.
test_no_writer_pipes_into_grep_q() {
    local writers='(printf|echo)' sink='grep -q'
    local hits
    hits=$(grep -rnE "${writers}[^|]*\| *${sink}" \
        "$REPO/tests" "$REPO/hooks" "$REPO/lib" "$REPO/bin" "$REPO/mods" 2>/dev/null \
        | grep -vE ':[0-9]+: *#' | grep -v ' sh -c ' || true)
    if [ -n "$hits" ]; then
        echo "  FAIL: these sites pipe a writer into grep -q; read from a here-string instead:"
        printf '    %s\n' "$hits" | head -20
        echo "    ($(printf '%s\n' "$hits" | grep -c . ) site(s) total)"
        return 1
    fi
    # Reachability: a search that can no longer find the shape proves nothing,
    # so the same expression must still find a known-bad line. Assembled from
    # halves rather than written out, so a sweep that rewrites the real sites
    # cannot quietly rewrite the canary and leave the test passing on nothing.
    local canary
    canary=$(printf '%s | %s' '    if echo "$output"' 'grep -q "x"; then')
    grep -qE "${writers}[^|]*\| *${sink}" <<< "$canary" || {
        echo "  FAIL: the search no longer matches a known-bad line"
        return 1
    }
}

# A test that cannot run on this host returns 77, which run_test counts as
# skipped and names in the tally. Returning 0 instead reports a pass that
# proved nothing, and a whole lane can read green with its coverage gone (a
# runner without bun passed every mod unit test that way). This closes the
# class: a SKIP message followed by `return 0`, a helper's "cannot build it
# here" status (2) turned into `return 0`, and `_deny_writes ... || return 0`.
_skips_that_pass() {  # files...
    awk '
        /^[[:space:]]*#/ { prev = ""; next }
        /SKIP/ && /return 0/ { print FILENAME ":" FNR ": " $0 }
        prev != "" && /^[[:space:]]*return 0[[:space:]]*$/ { print FILENAME ":" FNR ": " prev }
        /_deny_writes .*\|\| return 0/ { print FILENAME ":" FNR ": " $0 }
        /"\$rc" = "2" \] && return 0/ { print FILENAME ":" FNR ": " $0 }
        /2\) return 0/ { print FILENAME ":" FNR ": " $0 }
        { prev = ($0 ~ /echo .*SKIP/) ? $0 : "" }
    ' "$@"
}

test_no_skip_counts_as_a_pass() {
    local hits suite
    local -a suites=()
    for suite in "$REPO"/tests/test_*.sh; do
        case "$suite" in */test_docs.sh|*/test_harness.sh) continue ;; esac
        suites+=("$suite")
    done
    hits=$(_skips_that_pass "${suites[@]}")
    if [ -n "$hits" ]; then
        echo "  FAIL: these skips return 0, which counts as a pass; return 77 instead:"
        printf '    %s\n' "$hits" | head -30
        return 1
    fi
    # Reachability, as in the grep -q guard: the search must still find each
    # known-bad shape, assembled at runtime so a sweep cannot rewrite the canary.
    local canary="$TEST_TMPDIR/canary.sh" zero
    zero="return $((1 - 1))"
    {
        printf '        echo "    SKIP: no tool"\n        %s\n' "$zero"
        printf '    _deny_writes "$d" || %s\n' "$zero"
        printf '    [ "$rc" = "2" ] && %s\n' "$zero"
    } > "$canary"
    [ "$(_skips_that_pass "$canary" | wc -l | tr -d ' ')" = "3" ] || {
        echo "  FAIL: the search no longer finds all three known-bad shapes"
        return 1
    }
}

# A test that needs a command guards it with require_tool, the one place that
# knows CI's declared tools: there a missing tool fails instead of skipping. A
# guard written by hand skips (or, returning 0, passes) on a CI runner that
# lost the tool, and the lane stays green having judged nothing. Lines joined
# by a trailing backslash are read as one. Flags `command -v` with a return on
# the same line, and a `command -v` whose status is tested (`if !` or `||`, as
# in `bin=$(command -v age) || bin=""`) followed within six lines by a return.
# A lookup nothing tests, such as `gnu=$(command -v stat)` once a GNU stat has
# been found, is not a guard: the skip after it is about a capability.
_tool_guards_outside_require_tool() {  # files...
    awk '
        FNR == 1 { guard = 0; joined = "" }
        /^[[:space:]]*#/ { next }
        /\\$/ { if (joined == "") start = FNR; sub(/\\$/, ""); joined = joined $0; next }
        { at = (joined == "") ? FNR : start; $0 = joined $0; joined = "" }
        /command -v/ && /return (0|77)([^0-9]|$)/ { print FILENAME ":" at ": " $0; guard = 0; next }
        /if ! command -v/ || /command -v[^|]*\|\|/ { guard = FNR; guard_at = at; text = $0; next }
        guard && FNR - guard > 6 { guard = 0 }
        guard && /return (0|77)([^0-9]|$)/ { print FILENAME ":" guard_at ": " text; guard = 0 }
    ' "$@"
}

test_every_tool_guard_goes_through_require_tool() {
    local hits suite
    local -a suites=()
    for suite in "$REPO"/tests/test_*.sh; do
        # test_lib.sh defines require_tool and the helpers that stage tools on
        # a test PATH, which look tools up without guarding a test.
        case "$suite" in */test_docs.sh|*/test_harness.sh|*/test_lib.sh) continue ;; esac
        suites+=("$suite")
    done
    hits=$(_tool_guards_outside_require_tool "${suites[@]}")
    if [ -n "$hits" ]; then
        echo "  FAIL: these guards bypass require_tool; write \`require_tool <tool> || return \$?\`:"
        printf '    %s\n' "$hits" | head -30
        return 1
    fi
    # Reachability: the search must still find each known-bad shape, and pass
    # the good one, assembled at runtime so a sweep cannot rewrite the canary.
    local canary="$TEST_TMPDIR/canary.sh" cv="command -v"
    {
        printf '    %s bun >/dev/null 2>&1 || return 77\n' "$cv"
        printf '    age_bin=$(%s age) || { echo "    SKIP"; return 77; }\n' "$cv"
        printf '    if ! %s zsh >/dev/null 2>&1; then\n        echo skipping\n        return 0\n    fi\n' "$cv"
        printf '    %s expect >/dev/null 2>&1 \\\n        || { echo "    SKIP"; return 77; }\n' "$cv"
        printf '    age_bin=$(%s age 2>/dev/null) || age_bin=""\n    keygen_bin=$(%s age-keygen 2>/dev/null) || keygen_bin=""\n' "$cv" "$cv"
        printf '    if [ -z "$age_bin" ] || [ -z "$keygen_bin" ]; then\n        echo "    SKIP"\n        return 77\n    fi\n'
        printf '    require_tool jq || return $?\n'
        printf '    gnu=$(%s stat)\n    :\n    :\n    :\n    return 77\n' "$cv"
    } > "$canary"
    [ "$(_tool_guards_outside_require_tool "$canary" | wc -l | tr -d ' ')" = "5" ] || {
        echo "  FAIL: the search no longer finds exactly the five known-bad shapes"
        _tool_guards_outside_require_tool "$canary"
        return 1
    }
}

# The /unattended skill writes the brief cs -spawn --unattended reads, so its
# brief shape names every section the spawn requires of a feature brief
# (FEATURE_BRIEF_SECTIONS) and every section the spawn's checks read past
# them, both read from the code. Its spawn line carries the flag, and the docs
# a user reads name the skill: the commands page links it and carries the
# cs -spawn synopsis that the spawn's own usage line prints, and README lists
# it. That the skill ships is test_install's: CS_SKILLS must match skills/.
test_the_unattended_skill_carries_the_flag_and_the_docs_name_it() {
    local skill="$REPO/skills/unattended/SKILL.md" sections section usage
    [ -f "$skill" ] || { echo "  FAIL: skills/unattended/SKILL.md missing"; return 1; }
    assert_eq "---" "$(head -1 "$skill")" "SKILL.md opens with YAML frontmatter" || return 1
    assert_file_contains "$skill" "^name: unattended$" "the frontmatter names the skill" || return 1
    sections=$( {
        awk '/^FEATURE_BRIEF_SECTIONS="/ { f = 1; sub(/^FEATURE_BRIEF_SECTIONS="/, "") }
             f { e = sub(/"$/, ""); print; if (e) exit }' "$REPO/lib/52-spawn.sh"
        grep -ohE 'cs_brief_(items|section) "[^"]*" ("[^"]+"|[A-Za-z]+)' "$REPO/lib/52-unattended.sh" \
            | sed -E 's/^cs_brief_[a-z]+ "[^"]*" //; s/"//g'
    } | sort -u)
    # Reachability: six feature sections and Tasks, Allowed commands, Sandbox and Delivery.
    [ "$(printf '%s\n' "$sections" | grep -c .)" = 10 ] \
        || { echo "  FAIL: read these sections from the code, not ten:"; printf '    %s\n' "$sections"; return 1; }
    while IFS= read -r section; do
        assert_file_contains "$skill" "^## $section\$" "the brief shape has a '## $section' line" || return 1
    done <<EOF
$sections
EOF
    # shellcheck disable=SC2016  # $brief is the skill's own text, never expanded here
    assert_file_contains "$skill" 'cs -spawn <base>@<task> [-][-]brief "$brief" [-][-]unattended' \
        "the skill spawns the run with the flag" || return 1
    usage=$(sed -n "s/^ *local usage='Usage: \(cs -spawn .*\) \.\.\.'$/\1/p" "$REPO/lib/52-spawn.sh")
    [ -n "$usage" ] || { echo "  FAIL: could not read cs -spawn's usage line from lib/52-spawn.sh"; return 1; }
    grep -qF -- "| \`$usage\` |" "$REPO/docs/commands.md" \
        || { echo "  FAIL: docs/commands.md has no row for $usage"; return 1; }
    grep -qF -- "](../skills/unattended/SKILL.md)" "$REPO/docs/commands.md" \
        || { echo "  FAIL: docs/commands.md does not link the /unattended skill"; return 1; }
    grep -qF -- "\`/unattended" "$REPO/README.md" \
        || { echo "  FAIL: README.md does not name /unattended"; return 1; }
}

# An unattended run's scripts ship as hook libraries (CS_HOOK_LIBS), not as
# hooks the installer registers, so nothing in docs/hooks.md's own list
# reaches them: each unattended-*.sh the manifest ships has a section there.
test_hooks_doc_has_a_section_for_each_unattended_script() {
    local scripts script
    scripts=$(awk '/^CS_HOOK_LIBS=\(/ { f = 1; next } f && /^\)/ { exit } f { sub(/#.*/, ""); gsub(/[ \t]/, ""); print }' \
        "$REPO/lib/01-manifests.sh" | grep -E '^unattended-.*\.sh$' || true)
    # Reachability: the guard and the check script.
    [ "$(printf '%s\n' "$scripts" | grep -c .)" = 2 ] \
        || { echo "  FAIL: read these unattended scripts from CS_HOOK_LIBS, not two:"; printf '    %s\n' "$scripts"; return 1; }
    for script in $scripts; do
        grep -qE "^## $script \(" "$REPO/docs/hooks.md" \
            || { echo "  FAIL: docs/hooks.md has no '## $script (...)' section"; return 1; }
    done
}

# The secrets section forbids piping a literal into cs -secrets set, since the
# value then sits in the logged command; the docs a person or Claude reads must
# not teach that form either, through cs or cs-secrets.
test_no_doc_pipes_a_value_into_secrets_set() {
    local hits
    hits=$(grep -nE '\| *cs ?-secrets set' "$REPO/README.md" "$REPO"/docs/*.md \
        "$REPO"/skills/*/SKILL.md "$REPO"/commands/*.md)
    assert_eq "" "$hits" "no doc pipes a value into cs -secrets set" || return 1
}

# A skill that names a stored secret sends Claude to the section for passing
# it to a command, so the pointer is never read as "run cs -secrets get".
test_skills_that_name_a_secret_point_at_the_section() {
    local skill
    for skill in store-secret rotate; do
        assert_file_contains "$REPO/skills/$skill/SKILL.md" "Secure Secrets Handling" \
            "skills/$skill points at CLAUDE.local.md's section" || return 1
    done
}

run_test test_configuration_documents_every_env_var_the_readme_names
run_test test_no_doc_pipes_a_value_into_secrets_set
run_test test_skills_that_name_a_secret_point_at_the_section
run_test test_every_backend_the_code_accepts_is_documented
run_test test_hooks_doc_states_both_resolution_arms
run_test test_no_surface_tells_a_resume_to_read_every_narrative
run_test test_no_writer_pipes_into_grep_q
run_test test_no_skip_counts_as_a_pass
run_test test_every_tool_guard_goes_through_require_tool
run_test test_the_unattended_skill_carries_the_flag_and_the_docs_name_it
run_test test_hooks_doc_has_a_section_for_each_unattended_script

report_results
