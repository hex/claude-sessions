#!/usr/bin/env bash
# ABOUTME: Tests for the directories a base's .worktreeinclude names whole (import roots)
# ABOUTME: Covers their clone into a new feature, the refusals, the copy fallback, the rollback and the retire

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"

cs_launch() {
    "$CS_BIN" "$1" < /dev/null > /dev/null 2>&1 || true
}

# Land the feature tip into the base through the integrate entry with a
# trivial gate, the way /finish does before it retires; prints the sha.
land_feature() {  # base task
    local wt="$CS_SESSIONS_ROOT/$1@$2" sha
    sha=$(git -C "$wt" rev-parse HEAD) || return 1
    "$CS_BIN" "$1" -integrate-feature "$2" "$sha" -- true >/dev/null 2>&1 || return 1
    printf '%s\n' "$sha"
}

# A base whose .gitignore hides .cs/, an env file and import/, with the given
# .worktreeinclude committed beside a README. import/ holds a tool of mode
# 755, a relative link to a file beside it, an empty directory, a hard-link
# pair and a second data file.
_import_base() {  # name, .worktreeinclude lines...
    local base_dir="$CS_SESSIONS_ROOT/$1"
    shift
    mkdir -p "$base_dir/.cs"/{memory,local}
    echo "# Project readme" > "$base_dir/README.md"
    printf '.cs/\n.env\nimport/\n' > "$base_dir/.gitignore"
    printf '%s\n' "$@" > "$base_dir/.worktreeinclude"
    (cd "$base_dir" && git init -q && git config core.autocrlf false && git add -A && git commit -q -m init)
    printf 'A=1\n' > "$base_dir/.env"
    mkdir -p "$base_dir/import/bin" "$base_dir/import/empty" "$base_dir/import/data"
    printf '#!/bin/sh\necho tool ran\n' > "$base_dir/import/bin/tool"
    chmod 755 "$base_dir/import/bin/tool"
    printf 'payload\n' > "$base_dir/import/data/a.bin"
    ln "$base_dir/import/data/a.bin" "$base_dir/import/data/a-hard.bin"
    printf 'notes\n' > "$base_dir/import/data/b.txt"
    chmod 640 "$base_dir/import/data/b.txt"
    ln -s ../data/a.bin "$base_dir/import/bin/a-link"
}

# Every entry under <dir>, one a line, sorted: its type, its path, and its
# mode and checksum for a file, its mode for a directory, its target for a
# link.
_tree_listing() {  # dir
    (cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r p; do
        if [ -L "$p" ]; then
            printf 'link %s -> %s\n' "$p" "$(readlink "$p")"
        elif [ -d "$p" ]; then
            printf 'dir %s %s\n' "$p" "$(_file_mode "$p")"
        else
            printf 'file %s %s %s\n' "$p" "$(_file_mode "$p")" "$(cksum < "$p" | awk '{print $1}')"
        fi
    done)
}

# A directory to put first on PATH that makes the volume of the sessions root
# one that cannot clone, with <free> KiB free of 1000000: a cp that answers
# no --version (so cs reads it as BSD's), a mount table that names apfs as
# hfs, and a df that reports those numbers. Every other use of the three
# goes to the real ones.
_copy_volume_bin() {  # free
    local bin="$TEST_TMPDIR/copy-volume-bin" cp_bin mount_bin df_bin
    cp_bin=$(command -v cp) && mount_bin=$(command -v mount) && df_bin=$(command -v df) || return 1
    mkdir -p "$bin"
    cat > "$bin/cp" << STUB
#!/bin/sh
[ "\$1" != --version ] || exit 1
exec "$cp_bin" "\$@"
STUB
    cat > "$bin/mount" << STUB
#!/bin/sh
"$mount_bin" "\$@" | sed 's/(apfs/(hfs/'
STUB
    cat > "$bin/df" << STUB
#!/bin/sh
"$df_bin" "\$@" | awk 'NR == 1 { print; next } { \$2 = 1000000; \$4 = $1; print }'
STUB
    chmod +x "$bin/cp" "$bin/mount" "$bin/df"
    printf '%s\n' "$bin"
}

# A root arrives whole: the link, the empty directory, both files of the
# hard-link pair, every mode; the tool runs from the feature, and a write
# there leaves the base's file as it was. Files outside the roots are still
# copied one by one, and no file inside a root is. Run on the volume as it
# is (a clone on APFS) and on one staged to copy.
test_import_root_arrives_whole_and_private() {
    local mode bin output status expected
    expected="dir . 755
dir ./bin 755
link ./bin/a-link -> ../data/a.bin
file ./bin/tool 755 $(printf '#!/bin/sh\necho tool ran\n' | cksum | awk '{print $1}')
dir ./data 755
file ./data/a-hard.bin 644 $(printf 'payload\n' | cksum | awk '{print $1}')
file ./data/a.bin 644 $(printf 'payload\n' | cksum | awk '{print $1}')
file ./data/b.txt 640 $(printf 'notes\n' | cksum | awk '{print $1}')
dir ./empty 755"
    for mode in volume copy; do
        local base_dir="$CS_SESSIONS_ROOT/imp-$mode" wt="$CS_SESSIONS_ROOT/imp-$mode@task1"
        (umask 022 && _import_base "imp-$mode" ".env" "import/")
        bin=""
        [ "$mode" = volume ] || bin=$(_copy_volume_bin 900000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
        status=0
        output=$(PATH="${bin:+$bin:}$PATH" "$CS_BIN" "imp-$mode@task1" < /dev/null 2>&1) || status=$?
        assert_eq "0" "$status" "$mode: the feature is created: $output" || return 1
        assert_eq "$expected" "$(_tree_listing "$base_dir/import")" "$mode: fixture: the base's import" || return 1
        assert_eq "$expected" "$(_tree_listing "$wt/import")" "$mode: the feature's import matches it entry for entry" || return 1
        assert_eq "tool ran" "$("$wt/import/bin/tool")" "$mode: the tool runs from the feature" || return 1
        printf 'changed\n' > "$wt/import/data/b.txt"
        assert_eq "notes" "$(cat "$base_dir/import/data/b.txt")" "$mode: a write in the feature leaves the base's file" || return 1
        assert_eq "A=1" "$(cat "$wt/.env" 2>/dev/null)" "$mode: a file outside the roots is still copied" || return 1
        assert_output_contains "$output" "Copied 1 ignored file that .worktreeinclude names" "$mode: the per-file count leaves the root out" || return 1
        assert_output_not_contains "$output" "Not copied" "$mode: no file inside the root goes through the per-file copy" || return 1
        assert_eq "" "$(git -C "$wt" status --porcelain)" "$mode: the feature starts with nothing changed or untracked" || return 1
    done
}

run_test test_import_root_arrives_whole_and_private

report_results
