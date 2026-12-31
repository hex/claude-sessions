#!/usr/bin/env bash
# ABOUTME: Checks test registration and helper definition order in shell suites.
# ABOUTME: Checks release tags against changelog headings and names each violation.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

REPO="$SCRIPT_DIR/.."

# The harness counts multiline declarations; one-line declarations in these
# files belong to strings that generate fixture suites.
_check_suite_registrations() {  # files...
    awk '
        # Resolve words after all definitions are known. Each run has its own
        # visited set so cycles and multiple paths produce just one diagnostic.
        function visit(run, name,    key, n, words, j) {
            key = run_file[run] SUBSEP name
            if (!(key in defined) || visited[key] == run) return
            visited[key] = run
            if (defined[key] > run_line[run]) {
                printf "  FAIL: %s:%d: run_test %s reaches %s, defined below at line %d\n", \
                    run_file[run], run_line[run], run_name[run], name, defined[key]
                failed = 1
            }
            n = split(body[key], words, /[^A-Za-z0-9_]+/)
            for (j = 1; j <= n; j++)
                if ((run_file[run] SUBSEP words[j]) in defined) visit(run, words[j])
        }
        FNR == 1 { current = "" }
        !current && /^[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*[{(]/ {
            name = $0
            sub(/\(\).*/, "", name)
            current = FILENAME SUBSEP name
            if (!(current in defined)) defined[current] = FNR
            start = FNR
            closing = ($0 ~ /\(\)[[:space:]]*\(/ ? ")" : "}")
        }
        current {
            # Comments and literal sentences in assertion messages are not
            # shell words. Keep substitutions such as "$(helper)" visible.
            line = $0
            sub(/^[[:space:]]*#.*/, "", line)
            nfields = split(line, fields, /"/)
            for (field = 2; field < nfields; field += 2)
                if (fields[field] ~ /[[:space:]]/ && fields[field] !~ /[$`]/) fields[field] = ""
            line = ""
            for (field = 1; field <= nfields; field++) line = line " " fields[field]
            body[current] = body[current] "\n" line
            if (substr($0, 1, 1) == closing || (start == FNR && $0 ~ /;[[:space:]]*}[[:space:]]*(#.*)?$/))
                current = ""
        }
        /^test_[A-Za-z0-9_]+\(\)[[:space:]]*\{[[:space:]]*$/ {
            name = $0
            sub(/\(\).*/, "", name)
            key = FILENAME SUBSEP name
            definitions[key] = FNR
            definition_order[++definition_count] = key
        }
        /^run_test[[:space:]]+/ {
            registered[FILENAME SUBSEP $2] = 1
            run_file[++run_count] = FILENAME
            run_name[run_count] = $2
            run_line[run_count] = FNR
        }
        /^report_results[[:space:]]*(#.*)?$/ {
            if (!(FILENAME in report_line)) report_line[FILENAME] = FNR
        }
        END {
            for (i = 1; i <= definition_count; i++) {
                key = definition_order[i]
                if (key in registered) continue
                split(key, parts, SUBSEP)
                printf "  FAIL: %s:%d: %s has no run_test registration\n", parts[1], definitions[key], parts[2]
                failed = 1
            }
            for (i = 1; i <= run_count; i++) {
                visit(i, run_name[i])
                file = run_file[i]
                if (!(file in report_line)) {
                    printf "  FAIL: %s:%d: run_test %s has no report_results call\n", file, run_line[i], run_name[i]
                    failed = 1
                } else if (run_line[i] > report_line[file]) {
                    printf "  FAIL: %s:%d: run_test %s comes after report_results at line %d\n", file, run_line[i], run_name[i], report_line[file]
                    failed = 1
                }
            }
            exit failed
        }
    ' "$@"
}

test_guard_detects_late_transitive_helper() {
    local file="$TEST_TMPDIR/test_order.sh" out rc=0
    printf '%s\n' 'test_example() {' '    middle' '}' 'middle() { late; late; }' \
        'run_test test_example' 'late() { :; }' 'report_results' > "$file"
    out=$(_check_suite_registrations "$file" 2>&1) || rc=$?
    assert_eq "  FAIL: $file:5: run_test test_example reaches late, defined below at line 6" \
        "$out" "report the transitive helper once" || return 1
    assert_eq 1 "$rc" "a late helper fails the guard" || return 1
    printf '%s\n' 'test_example() {' '    middle' '}' 'middle() { late; late; }' \
        'late() { :; }' 'run_test test_example' 'report_results' > "$file"
    out=$(_check_suite_registrations "$file" 2>&1) || return 1
    assert_eq "" "$out" "a helper defined before registration is available" || return 1
}

test_every_test_function_is_registered_before_results() {
    _check_suite_registrations "$REPO"/tests/test_*.sh
}

_check_release_headings() {  # repo changelog
    local repo="$1" changelog="$2" tags="$TEST_TMPDIR/release-tags"
    if ! git -C "$repo" tag -l 'v*' > "$tags"; then
        echo "  FAIL: $repo: could not read release tags"
        return 1
    fi
    if [[ ! -s "$tags" ]]; then
        SKIP_REASON="checkout has no release tags (shallow checkout or tags not fetched)"
        echo "    SKIP: $SKIP_REASON"
        return 77
    fi

    # Releases write the topmost heading before creating its tag. Only that
    # heading may lack a tag; every tagged release still needs its heading.
    awk '
        FILENAME == ARGV[1] {
            version = substr($0, 2)
            tagged[version] = 1
            tag_order[++tag_count] = version
            next
        }
        /^## [0-9][^[:space:]]*[[:space:]]*$/ {
            version = $2
            headings[version] = 1
            heading_count++
            if (!(version in tagged) && heading_count > 1) {
                printf "  FAIL: %s:%d: heading ## %s has no release tag v%s\n", FILENAME, FNR, version, version
                failed = 1
            }
        }
        END {
            for (i = 1; i <= tag_count; i++) {
                version = tag_order[i]
                if (!(version in headings)) {
                    printf "  FAIL: %s: release tag v%s has no heading ## %s\n", ARGV[2], version, version
                    failed = 1
                }
            }
            exit failed
        }
    ' "$tags" "$changelog"
}

test_release_tags_match_changelog_headings() {
    _check_release_headings "$REPO" "$REPO/CHANGELOG.md"
}

# Print each line of <files> that reads a seat's lock file itself. A reader
# that takes one file for the session misses the agent in the other seat, and
# one with a pid test of its own takes "0" for a running process, so all but
# the helpers of lib/02-shared.sh, their copy and cs-secrets' twin ask
# cs_seat_pid or live_lock_pid. A comment, a message, a path that is written
# or removed, and a name in an ignore list read nothing.
_lock_readers() {  # file...
    grep -nE '(cat|read|head|<|-[efrs]) *[^|;&]*(session|codex)\.lock' "$@" /dev/null \
        | grep -vE ':[0-9]+: *#|\\.lock|rm -f'
}

test_only_the_helpers_read_a_seats_lock() {
    local file="$TEST_TMPDIR/reader.sh" out
    printf '%s\n' '# reads session.lock' 'pid=$(cat "$meta/session.lock")' \
        '[ -f "$meta/local/codex.lock" ] && live=1' 'rm -f "$meta/session.lock"' > "$file"
    assert_eq "2 3" "$(_lock_readers "$file" | cut -d: -f2 | tr '\n' ' ' | sed 's/ $//')" "the rule sees a reader" || return 1
    out=$(cd "$REPO" && _lock_readers lib/*.sh hooks/*.sh install.sh.in bin/cs-secrets \
        | grep -vE '^(lib/02-shared|hooks/cs-shared)\.sh:')
    assert_eq "" "$out" "no reader of its own outside the helpers" || return 1
}

run_test test_guard_detects_late_transitive_helper
run_test test_only_the_helpers_read_a_seats_lock
run_test test_every_test_function_is_registered_before_results
run_test test_release_tags_match_changelog_headings

report_results
