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
# In <dir>, the link l0 to chain/c1, and the links chain/c1 to chain/c<n>,
# each to the next and the last to ../data/a.bin: from l0 the file is <n>
# links on.
_link_chain() {  # dir n
    local i
    mkdir -p "$1/chain" && ln -s chain/c1 "$1/l0" || return 1
    for ((i = 1; i < $2; i++)); do
        ln -s "c$((i + 1))" "$1/chain/c$i" || return 1
    done
    ln -s ../data/a.bin "$1/chain/c$2"
}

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

# The mount point of the volume that holds the sessions root, from df.
_sessions_mount_point() {
    df -kP "$CS_SESSIONS_ROOT" | awk 'NR == 2 { for (i = 6; i <= NF; i++) printf "%s%s", $i, (i < NF ? " " : "") }'
}

# A directory to put first on PATH that makes the volume of the sessions root
# one that cannot clone, with <free> KiB free of 1000000: a cp that answers
# no --version (so cs reads it as BSD's), a mount table whose one line names
# that volume hfs, and a df that reports those numbers. Every other use of
# cp and df goes to the real ones.
_copy_volume_bin() {  # free
    local bin="$TEST_TMPDIR/copy-volume-bin" cp_bin df_bin
    cp_bin=$(command -v cp) && df_bin=$(command -v df) || return 1
    mkdir -p "$bin"
    cat > "$bin/cp" << STUB
#!/bin/sh
[ "\$1" != --version ] || exit 1
exec "$cp_bin" "\$@"
STUB
    printf 'stub on %s (hfs, local)\n' "$(_sessions_mount_point)" > "$bin/table"
    printf '#!/bin/sh\ncat "%s"\n' "$bin/table" > "$bin/mount"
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
# copied one by one, and no file inside a root is. Checked for a base named
# imp-<label>, created with <bin> first on PATH when one is given.
_assert_root_arrives_whole() {  # label [bin]
    local label="$1" bin="${2:-}" output status=0 expected
    local base_dir="$CS_SESSIONS_ROOT/imp-$1" wt="$CS_SESSIONS_ROOT/imp-$1@task1"
    expected="dir . 755
dir ./bin 755
link ./bin/a-link -> ../data/a.bin
file ./bin/tool 755 $(printf '#!/bin/sh\necho tool ran\n' | cksum | awk '{print $1}')
dir ./data 755
file ./data/a-hard.bin 644 $(printf 'payload\n' | cksum | awk '{print $1}')
file ./data/a.bin 644 $(printf 'payload\n' | cksum | awk '{print $1}')
file ./data/b.txt 640 $(printf 'notes\n' | cksum | awk '{print $1}')
dir ./empty 755"
    (umask 022 && _import_base "imp-$label" ".env" "import/")
    output=$(PATH="${bin:+$bin:}$PATH" "$CS_BIN" "imp-$label@task1" < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "$label: the feature is created: $output" || return 1
    assert_eq "$expected" "$(_tree_listing "$base_dir/import")" "$label: fixture: the base's import" || return 1
    assert_eq "$expected" "$(_tree_listing "$wt/import")" "$label: the feature's import matches it entry for entry" || return 1
    assert_eq "tool ran" "$("$wt/import/bin/tool")" "$label: the tool runs from the feature" || return 1
    printf 'changed\n' > "$wt/import/data/b.txt"
    assert_eq "notes" "$(cat "$base_dir/import/data/b.txt")" "$label: a write in the feature leaves the base's file" || return 1
    assert_eq "A=1" "$(cat "$wt/.env" 2>/dev/null)" "$label: a file outside the roots is still copied" || return 1
    assert_output_contains "$output" "Copied 1 ignored file that .worktreeinclude names" "$label: the per-file count leaves the root out" || return 1
    assert_output_not_contains "$output" "Not copied" "$label: no file inside the root goes through the per-file copy" || return 1
    assert_eq "" "$(git -C "$wt" status --porcelain)" "$label: the feature starts with nothing changed or untracked" || return 1
}

# On the volume as it is (a clone on APFS) and on one staged to copy.
test_import_root_arrives_whole_and_private() {
    local bin
    _assert_root_arrives_whole volume || return 1
    bin=$(_copy_volume_bin 900000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
    _assert_root_arrives_whole copy "$bin" || return 1
}

# With GNU's cp first on PATH, as Homebrew's gnubin puts it on a Mac and as a
# Linux host has it: cs copies with cp -a, cloning with --reflink=always
# where the volume clones.
test_import_root_arrives_whole_with_gnu_cp() {
    local c gnu="" bin="$TEST_TMPDIR/gnu-cp"
    for c in gcp /opt/homebrew/opt/coreutils/libexec/gnubin/cp /usr/local/opt/coreutils/libexec/gnubin/cp cp; do
        c=$(command -v "$c" 2>/dev/null) || continue
        if "$c" --version 2>/dev/null | grep -q 'GNU coreutils'; then
            gnu="$c"
            break
        fi
    done
    if [ -z "$gnu" ]; then
        echo "    SKIP (no GNU cp on this machine)"
        return 77
    fi
    mkdir -p "$bin"
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$gnu" > "$bin/cp"
    chmod +x "$bin/cp"
    _assert_root_arrives_whole gnu "$bin" || return 1
}

# Each root cs cannot clone as it is refuses the feature before git worktree
# add, naming the line and why: a link inside one that would lead out of the
# feature's checkout once copied (by ".." past the base's top, through a
# link inside the root, or by an absolute path into the base's own copy),
# judged by its text: one that climbs out of the base and back in through
# the base's own name leads into the base from the feature, however many
# ".." it takes, or a chain of more than 40 links that never comes back to
# one it passed, which leads past where cs follows it. No worktree and no
# branch is left.
test_import_root_refusals_come_before_the_worktree_exists() {
    local case base_dir wt output status expected up
    for case in dotdot-link loop-link absolute-link back-in-link deep-back-in-link long-chain; do
        base_dir="$CS_SESSIONS_ROOT/ref-$case" wt="$CS_SESSIONS_ROOT/ref-$case@task1"
        _import_base "ref-$case" ".env" "import/"
        case "$case" in
            dotdot-link)
                ln -s ../../../README.md "$base_dir/import/bin/readme"
                expected="Error: $base_dir/.worktreeinclude names the directory import/, and import/bin/readme in it is a link to ../../../README.md, which from the feature's copy leads outside the feature's checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created." ;;
            loop-link)
                # Read as written, self/self/../.. stays inside the base; self
                # is import/ itself, so it really leads to the sessions root.
                ln -s . "$base_dir/import/self"
                ln -s self/self/../../README.md "$base_dir/import/up"
                expected="Error: $base_dir/.worktreeinclude names the directory import/, and import/up in it is a link to self/self/../../README.md, which from the feature's copy leads outside the feature's checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created." ;;
            absolute-link)
                ln -s "$base_dir/import/data/a.bin" "$base_dir/import/abs"
                expected="Error: $base_dir/.worktreeinclude names the directory import/, and import/abs in it is a link to $base_dir/import/data/a.bin, which from the feature's copy leads outside the feature's checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created." ;;
            back-in-link)
                ln -s ../../../ref-back-in-link/README.md "$base_dir/import/bin/back"
                expected="Error: $base_dir/.worktreeinclude names the directory import/, and import/bin/back in it is a link to ../../../ref-back-in-link/README.md, which from the feature's copy leads outside the feature's checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created." ;;
            deep-back-in-link)
                up="../../../../../../../../../../../../.."
                ln -s "$up$base_dir/README.md" "$base_dir/import/deep"
                expected="Error: $base_dir/.worktreeinclude names the directory import/, and import/deep in it is a link to $up$base_dir/README.md, which from the feature's copy leads outside the feature's checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created." ;;
            long-chain)
                _link_chain "$base_dir/import" 41
                expected="Error: $base_dir/.worktreeinclude names the directory import/, and import/l0 in it is a link to chain/c1, which leads on through more than 40 links, so cs cannot tell where a write through it would land. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created." ;;
        esac
        status=0
        output=$("$CS_BIN" "ref-$case@task1" < /dev/null 2>&1) || status=$?
        assert_eq "1" "$status" "$case: the feature is refused: $output" || return 1
        assert_eq "$expected" "$output" "$case: the refusal" || return 1
        assert_not_exists "$wt" "$case: no worktree is left" || return 1
        assert_eq "" "$(git -C "$base_dir" branch --list cs/task1)" "$case: and no branch" || return 1
    done
}

# A directory line that is no import root keeps the file-by-file copy every
# other line gets, with a line saying why it is no root: one that holds a
# file git tracks, one git does not ignore, one with a file inside that git
# does not ignore though it ignores the directory's entries, one that is a
# link, and one holding a nested repository's .git, a directory or a file,
# as a vendor directory of clones does. A clean root beside each still
# arrives whole, its link with it.
test_import_root_lines_that_do_not_qualify_keep_the_file_by_file_copy() {
    local case base_dir wt output status expected line vendor
    for case in tracked not-ignored unignored-inside link nested-repo git-file claude-dir magic-name; do
        base_dir="$CS_SESSIONS_ROOT/nq-$case" wt="$CS_SESSIONS_ROOT/nq-$case@task1"
        _import_base "nq-$case" ".env" "import/"
        case "$case" in
            tracked)
                mkdir -p "$base_dir/build" && : > "$base_dir/build/.gitkeep" && printf 'o\n' > "$base_dir/build/out.o"
                printf 'build/*\n!build/.gitkeep\n' >> "$base_dir/.gitignore"
                line="build/"
                expected="$base_dir/.worktreeinclude names the directory build/, which holds files git tracks, such as build/.gitkeep, so it is no import root: cs copies the files in it that git ignores one by one." ;;
            not-ignored)
                mkdir -p "$base_dir/logs" && printf 'a\n' > "$base_dir/logs/a.log" && printf 'n\n' > "$base_dir/logs/notes.txt"
                printf 'logs/*.log\n' >> "$base_dir/.gitignore"
                line="logs/"
                expected="$base_dir/.worktreeinclude names the directory logs/, which git does not ignore whole, so it is no import root: cs copies the files in it that git ignores one by one." ;;
            unignored-inside)
                mkdir -p "$base_dir/cache" && printf 'b\n' > "$base_dir/cache/big.bin" && printf 'k\n' > "$base_dir/cache/keep.txt"
                printf 'cache/*\n!cache/keep.txt\n' >> "$base_dir/.gitignore"
                line="cache/"
                expected="$base_dir/.worktreeinclude names the directory cache/, which git does not ignore whole: it does not ignore cache/keep.txt, so it is no import root: cs copies the files in it that git ignores one by one." ;;
            link)
                ln -s import "$base_dir/linked"
                printf 'linked\n' >> "$base_dir/.gitignore"
                line="linked/"
                expected="$base_dir/.worktreeinclude names the directory linked/, and $base_dir/linked is or goes through a link, so it is no import root: cs copies the files in it that git ignores one by one." ;;
            nested-repo)
                (mkdir -p "$base_dir/vendor/lib" && printf 't\n' > "$base_dir/vendor/top.txt" && cd "$base_dir/vendor/lib" && git init -q && printf 'c\n' > a.c) || return 1
                printf 'vendor/\n' >> "$base_dir/.gitignore"
                line="vendor/" vendor=". ./top.txt "
                expected="$base_dir/.worktreeinclude names the directory vendor/, and vendor/lib/.git in it belongs to a git repository nested there, so it is no import root: cs copies the files in it that git ignores one by one." ;;
            git-file)
                mkdir -p "$base_dir/vendor/wt" && printf 't\n' > "$base_dir/vendor/top.txt" && printf 'x\n' > "$base_dir/vendor/wt/x.txt" \
                    && printf 'gitdir: %s\n' "$TEST_TMPDIR/elsewhere" > "$base_dir/vendor/wt/.git" || return 1
                printf 'vendor/\n' >> "$base_dir/.gitignore"
                line="vendor/" vendor=". ./top.txt ./wt ./wt/x.txt "
                expected="$base_dir/.worktreeinclude names the directory vendor/, and vendor/wt/.git in it belongs to a git repository nested there, so it is no import root: cs copies the files in it that git ignores one by one." ;;
            magic-name)
                # Names git would read as pathspec magic: a file the list
                # names, and a directory that is no root.
                (mkdir -p "$base_dir/:vendor/lib" && printf 't\n' > "$base_dir/:vendor/top.txt" && cd "$base_dir/:vendor/lib" && git init -q) || return 1
                printf 's\n' > "$base_dir/:secret" && printf ':vendor/\n:secret\n' >> "$base_dir/.gitignore" && printf ':secret\n' >> "$base_dir/.worktreeinclude" || return 1
                line=":vendor/"
                expected="$base_dir/.worktreeinclude names the directory :vendor/, and :vendor/lib/.git in it belongs to a git repository nested there, so it is no import root: cs copies the files in it that git ignores one by one." ;;
            claude-dir)
                mkdir -p "$base_dir/pkg/.claude/empty" && printf 'n\n' > "$base_dir/pkg/.claude/notes.txt" || return 1
                printf '.claude/\n' >> "$base_dir/.gitignore"
                line="pkg/.claude/"
                expected="$base_dir/.worktreeinclude names the directory pkg/.claude/, which is or lies in a directory cs and Claude Code keep their own records in, so it is no import root: cs copies the files in it that git ignores one by one." ;;
        esac
        printf '%s\n' "$line" >> "$base_dir/.worktreeinclude"
        (cd "$base_dir" && git add .gitignore .worktreeinclude && { [ "$case" != tracked ] || git add -f build/.gitkeep; } && git commit -q -m "$case") || return 1
        status=0
        output=$("$CS_BIN" "nq-$case@task1" < /dev/null 2>&1) || status=$?
        assert_eq "0" "$status" "$case: the feature is created: $output" || return 1
        assert_eq "$expected" "$(printf '%s\n' "$output" | grep -F 'is no import root')" "$case: the line says why it is no root" || return 1
        case "$case" in
            tracked) assert_eq "o" "$(cat "$wt/build/out.o" 2>/dev/null)" "$case: the ignored file in it is copied" || return 1 ;;
            not-ignored)
                assert_eq "a" "$(cat "$wt/logs/a.log" 2>/dev/null)" "$case: the ignored file in it is copied" || return 1
                assert_not_exists "$wt/logs/notes.txt" "$case: and the file git does not ignore is not" || return 1 ;;
            unignored-inside)
                assert_eq "b" "$(cat "$wt/cache/big.bin" 2>/dev/null)" "$case: the ignored file in it is copied" || return 1
                assert_not_exists "$wt/cache/keep.txt" "$case: and the file git does not ignore is not" || return 1 ;;
            link) assert_not_exists "$wt/linked" "$case: nothing is copied through the link" || return 1 ;;
            magic-name)
                assert_eq "t" "$(cat "$wt/:vendor/top.txt" 2>/dev/null)" "$case: the ignored file in the directory is copied" || return 1
                assert_eq "s" "$(cat "$wt/:secret" 2>/dev/null)" "$case: and so is the file the list names" || return 1 ;;
            claude-dir)
                assert_eq "n" "$(cat "$wt/pkg/.claude/notes.txt" 2>/dev/null)" "$case: the ignored file in it is copied" || return 1
                assert_not_exists "$wt/pkg/.claude/empty" "$case: and no empty directory, which only a tree copy brings" || return 1 ;;
            nested-repo|git-file)
                assert_eq "t" "$(cat "$wt/vendor/top.txt" 2>/dev/null)" "$case: the ignored file in it is copied" || return 1
                assert_eq "$vendor" "$(cd "$wt/vendor" 2>/dev/null && find . | LC_ALL=C sort | tr '\n' ' ')" "$case: and the rest as the file-by-file copy has it" || return 1 ;;
        esac
        assert_eq "notes" "$(cat "$wt/import/data/b.txt" 2>/dev/null)" "$case: the root beside it is still copied whole" || return 1
        assert_eq "../data/a.bin" "$(readlink "$wt/import/bin/a-link" 2>/dev/null)" "$case: as one tree copy, its link with it" || return 1
    done
}

# A file cs cannot make to hold what git, find and perl say while it reads
# the roots refuses the feature, saying so in mktemp's own words, which reach
# the terminal nowhere else. A stub mktemp fails for that file alone.
test_import_root_needs_a_file_for_what_its_tools_say() {
    local base_dir="$CS_SESSIONS_ROOT/tmpf" wt="$CS_SESSIONS_ROOT/tmpf@task1" bin="$TEST_TMPDIR/mktemp-bin" mktemp_bin output status=0
    mktemp_bin=$(command -v mktemp) || return 1
    mkdir -p "$bin"
    cat > "$bin/mktemp" << STUB
#!/bin/sh
case "\$*" in *cs-stderr.*) echo "mktemp: stub refused \$*" >&2; exit 1 ;; esac
exec "$mktemp_bin" "\$@"
STUB
    chmod +x "$bin/mktemp"
    _import_base "tmpf" ".env" "import/"
    output=$(PATH="$bin:$PATH" "$CS_BIN" "tmpf@task1" < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "the feature is refused" || return 1
    assert_eq "Error: Could not make a file to hold what git, find and perl say while cs reads the directories $base_dir/.worktreeinclude names, so no feature was created:
mktemp: stub refused ${TMPDIR:-/tmp}/cs-stderr.XXXXXX" "$output" "the refusal says why in mktemp's words, once" || return 1
    assert_not_exists "$wt" "no worktree is made" || return 1
}

# A perl that fails where cs lists the files .worktreeinclude names, before
# git reads the names or after, refuses the feature in perl's words and with
# its status, whatever that status is: no feature is created with the list
# uncopied.
test_worktreeinclude_list_refuses_when_perl_fails() {
    local bin="$TEST_TMPDIR/perl-bin" real row first second name base_dir output status expected n=0
    real=$(command -v perl) || { echo "  FAIL: no perl on PATH"; return 1; }
    mkdir -p "$bin"
    # In the 2:2 row the second perl writes first. With shared stderr
    # the first perl would overwrite that line at offset zero.
    mkfifo "$bin/written" || return 1
    cat > "$bin/perl" << STUB
#!/bin/sh
case "\$*" in
    *'s|^|./|'*)
        if [ "\$STUB_PERL_FIRST" != real ]; then
            if [ "\$STUB_PERL_FIRST:\$STUB_PERL_SECOND" = 2:2 ]; then
                read -r done < "$bin/written" || exit 3
            fi
            echo "stub perl: the first one failed" >&2
            exit "\$STUB_PERL_FIRST"
        fi ;;
    *'s|^\\./||'*)
        if [ "\$STUB_PERL_SECOND" != real ]; then
            echo "stub perl: the second one failed" >&2
            if [ "\$STUB_PERL_FIRST:\$STUB_PERL_SECOND" = 2:2 ]; then
                echo written > "$bin/written"
            fi
            exit "\$STUB_PERL_SECOND"
        fi ;;
esac
exec "$real" "\$@"
STUB
    chmod +x "$bin/perl"
    for row in 2:real 1:real real:1 1:1 real:2 2:2; do
        first=${row%:*} second=${row#*:} n=$((n + 1))
        name="perl-$n" base_dir="$CS_SESSIONS_ROOT/perl-$n"
        _import_base "$name" ".env"
        expected="Error: Could not list the files that $base_dir/.worktreeinclude names, so no feature was created:"
        [ "$first" = real ] || expected="$expected
perl exited with status $first before git read the names"
        [ "$second" = real ] || expected="$expected
perl exited with status $second after git read the names"
        [ "$first" = real ] || expected="$expected
stub perl: the first one failed"
        [ "$second" = real ] || expected="$expected
stub perl: the second one failed"
        status=0
        output=$(PATH="$bin:$PATH" STUB_PERL_FIRST="$first" STUB_PERL_SECOND="$second" "$CS_BIN" "$name@task1" < /dev/null 2>&1) || status=$?
        assert_eq "1" "$status" "$row: the feature is refused: $output" || return 1
        assert_eq "$expected" "$(sed -n '/^Error: /,$p' <<< "$output")" "$row: in perl's words, with its status" || return 1
        assert_not_exists "$CS_SESSIONS_ROOT/$name@task1" "$row: no feature is made" || return 1
    done
}

# A locale cs cannot set makes perl warn on stderr (PERL_BADLANG, unset
# here, would silence it), which is no file git
# tracks or link: the root is still one, and arrives whole, and a link that
# leads out is named as itself.
test_import_root_survives_a_locale_perl_warns_about() {
    local wt="$CS_SESSIONS_ROOT/loc@task1" base_dir="$CS_SESSIONS_ROOT/loc-out" output status=0
    _import_base "loc" ".env" "import/"
    output=$(unset PERL_BADLANG; LC_ALL=xx_XX.UTF-8 "$CS_BIN" "loc@task1" < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    assert_eq "" "$(printf '%s\n' "$output" | grep -F 'is no import root')" "no line says the root is none" || return 1
    assert_eq "../data/a.bin" "$(readlink "$wt/import/bin/a-link" 2>/dev/null)" "the root arrives whole, its link with it" || return 1
    assert_eq "0" "$(grep -cF 'git said this' <<< "$output")" "perl's warning is not shown as git's words about the files the list names: $output" || return 1
    assert_eq "A=1" "$(cat "$wt/.env" 2>/dev/null)" "and the file the list names is copied" || return 1
    _import_base "loc-out" ".env" "import/"
    ln -s ../../../loc-out/README.md "$base_dir/import/bin/back"
    status=0
    output=$(unset PERL_BADLANG; LC_ALL=xx_XX.UTF-8 "$CS_BIN" "loc-out@task1" < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "the feature is refused" || return 1
    assert_eq "Error: $base_dir/.worktreeinclude names the directory import/, and import/bin/back in it is a link to ../../../loc-out/README.md, which from the feature's copy leads outside the feature's checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created." \
        "$(printf '%s\n' "$output" | grep -F 'Error: ')" "the refusal names the link, not perl's warning" || return 1
}

# A line read as git reads it: trailing spaces are no part of the name, so
# "import/  " is the root import/.
test_import_root_line_with_trailing_spaces_is_read_as_git_reads_it() {
    local wt="$CS_SESSIONS_ROOT/sp@task1" output status=0
    _import_base "sp" ".env" "import/  "
    output=$("$CS_BIN" "sp@task1" < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    assert_eq "../data/a.bin" "$(readlink "$wt/import/bin/a-link" 2>/dev/null)" "the root arrives whole, its link with it" || return 1
    assert_output_contains "$output" "Copied 1 ignored file that .worktreeinclude names" "and the per-file copy leaves it out" || return 1
}

# A relative link in a root that leads elsewhere in the repository, as a
# workspace's node_modules links lead to its packages, reaches the feature's
# own checkout once copied: the feature is created, the link copied as it
# is, and it leads to the feature's file, not the base's.
test_import_root_link_into_the_repository_is_copied() {
    local base_dir="$CS_SESSIONS_ROOT/ws" wt="$CS_SESSIONS_ROOT/ws@task1" output status=0
    _import_base "ws" ".env" "import/"
    mkdir -p "$base_dir/packages/foo" && printf 'base\n' > "$base_dir/packages/foo/index.js"
    (cd "$base_dir" && git add packages && git commit -q -m "a package") || return 1
    ln -s ../../packages/foo "$base_dir/import/bin/foo"
    ln -s loop "$base_dir/import/bin/loop" && ln -s pong "$base_dir/import/bin/ping" && ln -s ping "$base_dir/import/bin/pong"
    _link_chain "$base_dir/import" 40 || return 1
    output=$("$CS_BIN" "ws@task1" < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    assert_eq "../../packages/foo" "$(readlink "$wt/import/bin/foo")" "the link is copied as it is" || return 1
    assert_eq "loop pong ping" "$(readlink "$wt/import/bin/loop") $(readlink "$wt/import/bin/ping") $(readlink "$wt/import/bin/pong")" \
        "a link that loops leads nowhere, so it is copied as it is too" || return 1
    assert_eq "chain/c1" "$(readlink "$wt/import/l0")" "as is one 40 links from its file" || return 1
    assert_eq "$(cd -P "$wt/packages/foo" && pwd -P)" "$(cd -P "$wt/import/bin/foo" && pwd -P)" "and leads to the feature's own package" || return 1
    printf 'feature\n' > "$wt/import/bin/foo/index.js"
    assert_eq "base" "$(cat "$base_dir/packages/foo/index.js")" "a write through it leaves the base's file" || return 1
}

# Where the volumes cannot clone, the roots are copied after a check of the
# room it leaves: a copy that would leave under 10% of the volume free
# refuses the feature before git worktree add, naming the sizes, and one
# that leaves more goes ahead with a notice of its size and why it is no
# clone.
test_import_root_copy_checks_the_room_it_leaves() {
    local base_dir="$CS_SESSIONS_ROOT/room" wt="$CS_SESSIONS_ROOT/room@task1" bin output status=0 mp sr
    _import_base "room" ".env" "import/"
    dd if=/dev/zero of="$base_dir/import/data/big.bin" bs=1024 count=2048 2>/dev/null
    # BSD's cp -R makes each name of a hard link a file of its own.
    ln "$base_dir/import/data/big.bin" "$base_dir/import/data/big-hard.bin"
    mp=$(_sessions_mount_point)
    sr=$(cd -P "$CS_SESSIONS_ROOT" && pwd -P)
    bin=$(_copy_volume_bin 50000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
    output=$(PATH="$bin:$PATH" "$CS_BIN" "room@task1" < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "the feature is refused: $output" || return 1
    assert_eq "Error: cs cannot clone the directories .worktreeinclude names into the feature, since $sr is on hfs, which cannot clone files, so it would copy them: 4.0 MB, and the volume at $mp has 48.8 MB free of 976.6 MB now, so the copy would leave under 10% of it free; no feature was created. Free space there, or remove the lines from $base_dir/.worktreeinclude, then create the feature again." \
        "$output" "the refusal says why it is a copy, its size counting each name of a hard link, and the room there is now" || return 1
    assert_not_exists "$wt" "no worktree is left" || return 1
    assert_eq "" "$(git -C "$base_dir" branch --list cs/task1)" "and no branch" || return 1
    assert_eq "" "$(cd "$CS_SESSIONS_ROOT" && find . -maxdepth 1 -name '.cs-clone-probe*')" "and no probe file" || return 1
    rm -rf "$bin"
    bin=$(_copy_volume_bin 900000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
    status=0
    output=$(PATH="$bin:$PATH" "$CS_BIN" "room@task1" < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "with room enough the feature is created: $output" || return 1
    assert_eq "Copying 4.0 MB of the directories .worktreeinclude names into the feature, since $sr is on hfs, which cannot clone files" \
        "$(printf '%s\n' "$output" | grep -F 'Copying ')" "the launch says what it copies and why" || return 1
    assert_eq "$(cksum < "$base_dir/import/data/big.bin")" "$(cksum < "$wt/import/data/big.bin")" "the copy holds the base's bytes" || return 1
}

# A root that holds another volume's mount point cannot be cloned whole even
# where the sessions root's volume clones: the copy goes through the same
# check of the room it leaves, naming the mount.
test_import_root_holding_another_volume_is_copied_after_the_room_check() {
    local base_dir="$CS_SESSIONS_ROOT/vol" wt="$CS_SESSIONS_ROOT/vol@task1" bin output status=0 mp
    _import_base "vol" ".env" "import/"
    dd if=/dev/zero of="$base_dir/import/data/big.bin" bs=1024 count=2048 2>/dev/null
    mp=$(_sessions_mount_point)
    bin=$(_copy_volume_bin 50000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
    printf 'stub on %s (apfs, local)\nother on %s (apfs, local)\n' "$mp" "$base_dir/import/data" > "$bin/table"
    output=$(PATH="$bin:$PATH" "$CS_BIN" "vol@task1" < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "the feature is refused: $output" || return 1
    assert_eq "Error: cs cannot clone the directories .worktreeinclude names into the feature, since a volume is mounted at $base_dir/import/data, inside import/, so it would copy them: 2.0 MB, and the volume at $mp has 48.8 MB free of 976.6 MB now, so the copy would leave under 10% of it free; no feature was created. Free space there, or remove the lines from $base_dir/.worktreeinclude, then create the feature again." \
        "$output" "the refusal names the mount" || return 1
    assert_not_exists "$wt" "no worktree is left" || return 1
    rm -rf "$bin"
    bin=$(_copy_volume_bin 900000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
    printf 'stub on %s (apfs, local)\nother on %s (apfs, local)\n' "$mp" "$base_dir/import/data" > "$bin/table"
    status=0
    output=$(PATH="$bin:$PATH" "$CS_BIN" "vol@task1" < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "with room enough the feature is created: $output" || return 1
    assert_eq "Copying 2.0 MB of the directories .worktreeinclude names into the feature, since a volume is mounted at $base_dir/import/data, inside import/" \
        "$(printf '%s\n' "$output" | grep -F 'Copying ')" "the launch says why it copies" || return 1
}

# A sessions root reached through a link, and a base adopted through one,
# are on the volumes the links lead to: cs reads both where they lead, and
# takes two mount points as two volumes even where the device numbers
# match, as / and /System/Volumes/Data do on macOS. A stub df reports the
# sessions root's own path, and only that spelling, as a volume of its own.
test_import_root_volumes_are_read_where_links_lead() {
    local real="$CS_SESSIONS_ROOT" link="$TEST_TMPDIR/sessions-link" far="$TEST_TMPDIR/far"
    local sr bp bin df_bin output status=0
    _import_base "lnk" ".env" "import/"
    dd if=/dev/zero of="$real/lnk/import/data/big.bin" bs=1024 count=2048 2>/dev/null
    mkdir -p "$far" && mv "$real/lnk" "$far/lnk" && ln -s "$far/lnk" "$real/lnk" || return 1
    ln -s "$real" "$link" || return 1
    sr=$(cd -P "$real" && pwd -P)
    bp=$(cd -P "$far/lnk" && pwd -P)
    df_bin=$(command -v df) || return 1
    bin="$TEST_TMPDIR/far-volume-bin"
    mkdir -p "$bin"
    cat > "$bin/df" << STUB
#!/bin/sh
for a in "\$@"; do last="\$a"; done
case "\$last" in
    "$sr"|"$sr"/*) printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nother 1000000 100000 900000 10%% /Volumes/Sessions\n' ;;
    *) exec "$df_bin" "\$@" ;;
esac
STUB
    chmod +x "$bin/df"
    output=$(CS_SESSIONS_ROOT="$link" PATH="$bin:$PATH" "$CS_BIN" "lnk@task1" < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    assert_eq "Copying 2.0 MB of the directories .worktreeinclude names into the feature, since $sr is on another volume than $bp" \
        "$(printf '%s\n' "$output" | grep -F 'Copying ')" "the copy is no clone, and says why" || return 1
    assert_eq "notes" "$(cat "$real/lnk@task1/import/data/b.txt" 2>/dev/null)" "the root arrives" || return 1
}

# Commits on cs/task1 of <base>, made in a worktree of its own that is gone
# afterwards: <commands> run in it (as $tmp).
_branch_with() {  # base_dir commands
    local tmp="$TEST_TMPDIR/branch-${1##*/}"
    git -C "$1" worktree add -q -b cs/task1 "$tmp" || return 1
    (cd "$tmp" && eval "$2") || return 1
    git -C "$1" worktree remove --force "$tmp"
}

# A create that fails after git worktree add removes the worktree, and the
# branch only when it made it: a root whose copy fails (cp's words shown), a
# reused branch whose .gitignore does not ignore the root, one whose
# .gitignore does not ignore a file in it, and one that holds a link on the
# root's path.
test_import_root_failure_after_the_add_removes_the_feature() {
    local case base_dir wt output status expected tip=""
    for case in copy-fails copy-fails-on-a-reused-branch not-ignored-there unignored-inside-there link-there; do
        base_dir="$CS_SESSIONS_ROOT/fail-$case" wt="$CS_SESSIONS_ROOT/fail-$case@task1"
        _import_base "fail-$case" ".env" "import/"
        case "$case" in
            copy-fails|copy-fails-on-a-reused-branch)
                chmod 000 "$base_dir/import/data/b.txt"
                if cat "$base_dir/import/data/b.txt" > /dev/null 2>&1; then
                    chmod 640 "$base_dir/import/data/b.txt"
                    echo "    SKIP (this process can read a file of mode 000)"
                    return 77
                fi
                [ "$case" = copy-fails ] || git -C "$base_dir" branch -q cs/task1
                expected="Error: Could not copy import/ from $base_dir into the feature, so no feature was created:" ;;
            not-ignored-there)
                _branch_with "$base_dir" 'printf ".cs/\n.env\n" > .gitignore && git commit -q -am "stop ignoring import"' || return 1
                expected="Error: git ignores import/ in the base but not in the feature's checkout, whose .gitignore differs, so git add -A in the feature would commit its copy; no feature was created. Ignore it on the feature's branch, or remove the line, then create the feature again." ;;
            unignored-inside-there)
                _branch_with "$base_dir" 'printf ".cs/\n.env\nimport/*\n!import/data/\n" > .gitignore && git commit -q -am "keep data"' || return 1
                expected="Error: git does not ignore import/data/a-hard.bin in the feature's checkout, whose .gitignore differs, so git add -A in the feature would commit it; no feature was created. Ignore it on the feature's branch, or remove the line import/ from .worktreeinclude, then create the feature again." ;;
            link-there)
                mkdir -p "$TEST_TMPDIR/outside-$case"
                _branch_with "$base_dir" "ln -s \"$TEST_TMPDIR/outside-$case\" import && git add -f import && git commit -q -m link" || return 1
                expected="Error: The feature's checkout has a link on the path of import/, which .worktreeinclude names, and a copy through it would land outside the feature, so no feature was created." ;;
        esac
        tip=$(git -C "$base_dir" rev-parse -q --verify refs/heads/cs/task1) || tip=""
        status=0
        output=$("$CS_BIN" "fail-$case@task1" < /dev/null 2>&1) || status=$?
        chmod 640 "$base_dir/import/data/b.txt"
        assert_eq "1" "$status" "$case: the create fails: $output" || return 1
        assert_eq "$expected" "$(printf '%s\n' "$output" | grep -F 'Error:')" "$case: the error" || return 1
        case "$case" in copy-fails*) assert_output_contains "$output" "Permission denied" "$case: with cp's own words" || return 1 ;; esac
        assert_not_exists "$wt" "$case: the worktree is removed" || return 1
        assert_eq "" "$(git -C "$base_dir" worktree list --porcelain | grep -F "$wt" || true)" "$case: and git has forgotten it" || return 1
        if [ -z "$tip" ]; then
            assert_eq "" "$(git -C "$base_dir" branch --list cs/task1)" "$case: the branch this create made is deleted" || return 1
        else
            assert_eq "$tip" "$(git -C "$base_dir" rev-parse refs/heads/cs/task1)" "$case: a branch that was there stays at its tip" || return 1
        fi
        case "$case" in link-there) assert_eq "" "$(ls -A "$TEST_TMPDIR/outside-$case")" "$case: nothing is written through the link" || return 1 ;; esac
    done
}

# A cmp first on PATH that logs the first name each call compares, then
# compares as the real one does. Prints the directory.
_logging_cmp_bin() {
    local bin="$TEST_TMPDIR/logging-cmp" real
    real=$(command -v cmp) || return 1
    mkdir -p "$bin"
    cat > "$bin/cmp" << STUB
#!/bin/sh
for a in "\$@"; do
    case "\$a" in -*) ;; *) printf '%s\n' "\$a" >> "$TEST_TMPDIR/cmp.log"; break ;; esac
done
exec "$real" "\$@"
STUB
    chmod +x "$bin/cmp"
    printf '%s\n' "$bin"
}

# The retire compares with the base only the root files the feature changed
# since the clone, and those go to the trash and its listing like any other
# ignored work: one edited, one rewritten with its old modification time,
# one new, a directory moved in (whose files keep their status times) and a
# repository made in it. The root's other files go with the worktree unread.
# A file outside the roots is compared as ever.
test_import_root_retire_compares_only_what_changed_since_the_clone() {
    local base_dir="$CS_SESSIONS_ROOT/ret" wt="$CS_SESSIONS_ROOT/ret@task1" sha bin cmpbin output status=0 nested
    _import_base "ret" ".env" "import/"
    # Made before the feature, so its file's status time is older than
    # anything the create writes.
    mkdir -p "$TEST_TMPDIR/moved" && printf 'w\n' > "$TEST_TMPDIR/moved/work.txt" || return 1
    # A record left by an earlier feature of the same name, which the
    # create replaces.
    mkdir -p "$base_dir/.cs/local/worktree-imports/task1" && printf 'import\0' > "$base_dir/.cs/local/worktree-imports/task1/roots" \
        && : > "$base_dir/.cs/local/worktree-imports/task1/files" || return 1
    cs_launch "ret@task1"
    assert_eq "notes" "$(cat "$wt/import/data/b.txt" 2>/dev/null)" "fixture: the create cloned the root" || return 1
    assert_eq "import/data/b.txt" "$(tr '\0' '\n' < "$base_dir/.cs/local/worktree-imports/task1/files" | grep -o 'import/data/b.txt$')" "the create writes its own record over the earlier one" || return 1
    echo "done" > "$wt/result.txt"
    (cd "$wt" && git add result.txt && git commit -q -m "task")
    sha=$(land_feature ret task1) || { echo "  FAIL: integrate fixture"; return 1; }
    printf 'mine\n' > "$wt/import/data/b.txt"
    printf '#!/bin/sh\necho mine\n' > "$TEST_TMPDIR/tool"
    chmod 755 "$TEST_TMPDIR/tool"
    touch -r "$base_dir/import/bin/tool" "$TEST_TMPDIR/tool"
    cp -p "$TEST_TMPDIR/tool" "$wt/import/bin/tool"
    if [ "$wt/import/bin/tool" -nt "$base_dir/import/bin/tool" ]; then
        echo "  FAIL: fixture: the rewritten tool must keep the base's modification time"
        return 1
    fi
    printf 'new\n' > "$wt/import/new.txt"
    mv "$TEST_TMPDIR/moved" "$wt/import/moved" || return 1
    (mkdir -p "$wt/import/nested" && cd "$wt/import/nested" && git init -q && printf 'n\n' > n.txt) || return 1
    nested=$(find "$wt/import/nested" ! -type d | wc -l)
    nested=${nested//[[:space:]]/}
    bin=$(fake_trash_bin moves trash)
    cmpbin=$(_logging_cmp_bin) || { echo "  FAIL: could not stage cmp"; return 1; }
    output=$(PATH="$cmpbin:$bin:$PATH" "$CS_BIN" ret -retire-feature task1 "$sha" 2>&1) || status=$?
    assert_eq "0" "$status" "the retire succeeds: $output" || return 1
    assert_eq "$wt/import/bin/tool
$wt/import/data/b.txt
$wt/import/moved
$wt/import/nested
$wt/import/new.txt" "$(LC_ALL=C sort "$TEST_TMPDIR/trash.log")" "the trash gets the three root files, the directory moved in and the nested repository, and nothing else" || return 1
    assert_output_contains "$output" "Moved $((nested + 4)) ignored files to the system trash:" "and the listing counts them: $output" || return 1
    assert_eq ".env
import/bin/tool
import/data/b.txt" "$(sed -n "s|^$wt/||p" "$TEST_TMPDIR/cmp.log" | LC_ALL=C sort)" "only the changed root files and the file outside the roots are compared" || return 1
    assert_not_exists "$wt" "the worktree is retired" || return 1
    assert_not_exists "$base_dir/.cs/local/worktree-imports/task1" "and its record with it" || return 1
    assert_eq "notes" "$(cat "$base_dir/import/data/b.txt")" "the base keeps its own copy" || return 1
}

# A root file whose name the disk holds decomposed, an accent as a code
# point of its own, is read as changed like any other, though git lists it
# precomposed: one edited, one new. cs -rm counts and compares them, and the
# retire sends them to the trash.
test_import_root_changed_names_in_decomposed_form_are_compared() {
    local base_dir="$CS_SESSIONS_ROOT/nfd" wt="$CS_SESSIONS_ROOT/nfd@task1" cafe naive sha bin cmpbin output status=0
    cafe=$(printf 'cafe\314\201.txt') naive=$(printf 'nai\314\210ve.txt')
    _import_base "nfd" ".env" "import/"
    printf 'old\n' > "$base_dir/import/data/$cafe"
    cs_launch "nfd@task1"
    assert_eq "old" "$(cat "$wt/import/data/$cafe" 2>/dev/null)" "fixture: the create cloned the root" || return 1
    echo "done" > "$wt/result.txt"
    (cd "$wt" && git add result.txt && git commit -q -m "task")
    sha=$(land_feature nfd task1) || { echo "  FAIL: integrate fixture"; return 1; }
    printf 'mine\n' >> "$wt/import/data/$cafe"
    printf 'new\n' > "$wt/import/data/$naive"
    cmpbin=$(_logging_cmp_bin) || { echo "  FAIL: could not stage cmp"; return 1; }
    output=$(PATH="$cmpbin:$PATH" "$CS_BIN" -rm "nfd@task1" --force < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "--force refuses the feature's own work: $output" || return 1
    assert_output_contains "$output" "holds 2 files git does not track:" "cs -rm counts both: $output" || return 1
    assert_eq ".env
import/data/$(printf 'caf\303\251.txt')" "$(sed -n "s|^$wt/||p" "$TEST_TMPDIR/cmp.log" | _nfc | LC_ALL=C sort)" "and compares the edited one with the base" || return 1
    bin=$(fake_trash_bin moves trash)
    status=0
    output=$(PATH="$bin:$PATH" "$CS_BIN" nfd -retire-feature task1 "$sha" 2>&1) || status=$?
    assert_eq "0" "$status" "the retire succeeds: $output" || return 1
    assert_eq "$wt/import/data/$(printf 'caf\303\251.txt')
$wt/import/data/$(printf 'na\303\257ve.txt')" "$(_nfc < "$TEST_TMPDIR/trash.log" | LC_ALL=C sort)" "the retire sends both to the trash" || return 1
}

# Names in precomposed form, so a name the disk or git holds either way
# compares as one.
_nfc() {
    perl -CSD -MUnicode::Normalize -pe '$_ = NFC($_)'
}

# A file the base locked with a user flag (chflags uchg or uappnd), which
# the copy keeps, would stop git worktree remove partway: the retire and
# cs -rm clear those flags under the feature's roots first, and the base's
# own copy keeps them. So for a locked directory the owner cannot write,
# and for a locked link, which loses its own flag, never its target's: a
# link in the feature to the base's locked file leaves that file locked.
test_import_root_locked_file_is_unlocked_before_the_removal() {
    require_tool chflags || return $?
    local how base_dir wt sha bin output status rc=0
    for how in retire rm; do
        base_dir="$CS_SESSIONS_ROOT/lk-$how" wt="$CS_SESSIONS_ROOT/lk-$how@task1"
        _import_base "lk-$how" ".env" "import/"
        printf 'l\n' > "$base_dir/import/data/locked.txt" && printf 'a\n' > "$base_dir/import/data/append.txt" || return 1
        chflags uchg "$base_dir/import/data/locked.txt" && chflags uappnd "$base_dir/import/data/append.txt" || return 1
        mkdir "$base_dir/import/frozen" && printf 'f\n' > "$base_dir/import/frozen/f.txt" && chmod 555 "$base_dir/import/frozen" \
            && chflags uchg "$base_dir/import/frozen" || return 1
        ln -s ../data/b.txt "$base_dir/import/bin/held-link" && chflags -h uchg "$base_dir/import/bin/held-link" || return 1
        cs_launch "lk-$how@task1"
        assert_eq "uchg" "$(ls -lO "$wt/import/data/locked.txt" 2>/dev/null | awk '{ print $5 }')" "$how: fixture: the copy keeps the flag" || { rc=1; break; }
        assert_eq "uchg" "$(ls -lO "$wt/import/bin/held-link" 2>/dev/null | awk '{ print $5 }')" "$how: fixture: the copy keeps the link's own flag" || { rc=1; break; }
        ln -s "$base_dir/import/data/locked.txt" "$wt/import/to-base" && chflags -h uchg "$wt/import/to-base" || { rc=1; break; }
        status=0
        if [ "$how" = retire ]; then
            echo "done" > "$wt/result.txt"
            (cd "$wt" && git add result.txt && git commit -q -m "task")
            sha=$(land_feature "lk-$how" task1) || { rc=1; echo "  FAIL: integrate fixture"; break; }
            bin=$(fake_trash_bin moves trash)
            output=$(PATH="$bin:$PATH" "$CS_BIN" "lk-$how" -retire-feature task1 "$sha" 2>&1) || status=$?
        else
            output=$("$CS_BIN" -rm "lk-$how@task1" --force --delete-files < /dev/null 2>&1) || status=$?
        fi
        assert_eq "uchg" "$(ls -lO "$base_dir/import/data/locked.txt" | awk '{ print $5 }')" "$how: the base's file keeps its flag" || { rc=1; break; }
        assert_eq "uappnd" "$(ls -lO "$base_dir/import/data/append.txt" | awk '{ print $5 }')" "$how: as does the base's append-only one" || { rc=1; break; }
        assert_eq "uchg" "$(ls -lO "$base_dir/import/bin/held-link" | awk '{ print $5 }')" "$how: and the base's locked link" || { rc=1; break; }
        assert_eq "0" "$status" "$how: the removal succeeds: $output" || { rc=1; break; }
        assert_not_exists "$wt" "$how: the worktree is gone, its locked files and links with it" || { rc=1; break; }
    done
    find "$CS_SESSIONS_ROOT" \( -flags -uchg -o -flags -uappnd \) -exec chflags -h nouchg,nouappnd {} + 2>/dev/null
    chmod -R u+w "$CS_SESSIONS_ROOT" 2>/dev/null
    return "$rc"
}

# A successful cp can still lose the ACL if it locks the copy first.
test_import_root_locked_metadata() {
    require_tool chflags xattr || return $?
    (
        local src="$CS_SESSIONS_ROOT/acl/import" dst="$CS_SESSIONS_ROOT/acl@task1/import"
        local entry acl output rc=0
        _import_base acl import/ || return 1
        trap 'find "$CS_SESSIONS_ROOT" -flags +uchg,uappnd -exec chflags -h nouchg,nouappnd {} +; chmod -R u+w "$CS_SESSIONS_ROOT"' EXIT
        for entry in data/b.txt bin/tool data bin; do
            chmod +a "everyone allow read" "$src/$entry" || return 1
            xattr -w com.example.import kept "$src/$entry" || return 1
            touch -t 202501020304 "$src/$entry" || return 1
        done
        chflags uchg "$src/data/b.txt" "$src/data" || return 1
        chflags uappnd "$src/bin/tool" "$src/bin" || return 1
        output=$("$CS_BIN" acl@task1 < /dev/null 2>&1) || { echo "  FAIL: locked import: $output"; return 1; }
        for entry in data/b.txt bin/tool data bin; do
            acl=$(ls -led "$src/$entry" | tail -n +2)
            [ -n "$acl" ] || { echo "  FAIL: no fixture ACL for $entry"; return 1; }
            assert_eq "$acl" "$(ls -led "$dst/$entry" | tail -n +2)" "ACL kept on $entry" || rc=1
            assert_eq kept "$(xattr -p com.example.import "$dst/$entry")" "xattr kept on $entry" || rc=1
            assert_eq "$(stat -f '%Lp:%m:%Sf' "$src/$entry")" "$(stat -f '%Lp:%m:%Sf' "$dst/$entry")" \
                "mode, mtime and flags kept on $entry" || rc=1
        done
        assert_eq "notes" "$(cat "$dst/data/b.txt")" "locked contents" || rc=1
        assert_eq "../data/a.bin" "$(readlink "$dst/bin/a-link")" "link in append-only directory" || rc=1
        "$CS_BIN" -rm acl@task1 --force --delete-files < /dev/null >/dev/null || return 1
        assert_not_exists "${dst%/*}" "locked import removed" || return 1

        # A real copy error must still reach the caller and roll back.
        printf 'private\n' > "$src/unreadable" && chmod 000 "$src/unreadable" || return 1
        if [ ! -r "$src/unreadable" ]; then
            if output=$(LC_ALL=C "$CS_BIN" acl@task2 < /dev/null 2>&1); then
                echo "  FAIL: copied unreadable file"
                return 1
            fi
            assert_output_contains "$output" "Could not copy import/" "refuse failed import" || return 1
            assert_output_contains "$output" "unreadable: Permission denied" "retain cp diagnostic" || return 1
            assert_not_exists "$CS_SESSIONS_ROOT/acl@task2" "failed import removed" || return 1
        fi
        return "$rc"
    )
}

test_import_root_compressed_with_lock() {
    require_tool chflags ditto || return $?
    (
        local src="$CS_SESSIONS_ROOT/packed/import" dst="$CS_SESSIONS_ROOT/packed@task1/import"
        local output status=0
        _import_base packed import/ || return 1
        trap 'find "$CS_SESSIONS_ROOT" -flags -uchg -exec chflags -h nouchg {} +' EXIT
        mkdir "$TEST_TMPDIR/plain" || return 1
        perl -e 'print "abcdef" x 131072' > "$TEST_TMPDIR/plain/payload.txt" || return 1
        # A clone of the uncompressed input can bypass compression entirely.
        local -a options=(--hfsCompression)
        if { ditto -h 2>&1 || :; } | grep -q -- --noclone; then options+=(--noclone); fi
        ditto "${options[@]}" "$TEST_TMPDIR/plain" "$src/files" || return 1
        assert_output_contains "$(stat -f %Sf "$src/files/payload.txt")" compressed "fixture is compressed" || return 1
        chflags uchg "$src/data/b.txt" || return 1
        output=$("$CS_BIN" packed@task1 < /dev/null 2>&1) || status=$?
        assert_eq 0 "$status" "import compressed content alongside a lock: $output" || return 1
        assert_eq uchg "$(stat -f %Sf "$dst/data/b.txt")" "keep the lock" || return 1
        cmp "$TEST_TMPDIR/plain/payload.txt" "$dst/files/payload.txt" || return 1

        # Some systems silently ignore a request to set compressed. A marker
        # on the copy reveals whether replay nevertheless wrote its flags.
        source "$SCRIPT_DIR/../lib/31-worktree-import.sh"
        chflags nodump "$dst/files/payload.txt" || return 1
        _worktree_import_flags "$src/files" "$dst/files" || return 1
        assert_eq nodump "$(stat -f %Sf "$dst/files/payload.txt")" "skip a compression-only flag word" || return 1
    )
}

test_import_root_replay_normal_form() {
    require_tool chflags || return $?
    (
        source "$SCRIPT_DIR/../lib/31-worktree-import.sh"
        local src="$TEST_TMPDIR/source" dst="$TEST_TMPDIR/copy"
        local composed=$'caf\xc3\xa9' decomposed=$'cafe\xcc\x81'
        mkdir "$src" "$dst" || return 1
        touch "$src/$composed" "$dst/$decomposed" || return 1
        trap 'chflags nouchg "$src/$composed" "$dst/$decomposed"' EXIT
        chflags uchg "$src/$composed" || return 1
        _worktree_import_flags "$src" "$dst" || return 1
        assert_eq uchg "$(stat -f %Sf "$dst/$decomposed")" "restore the lock on the decomposed name" || return 1
    )
}

# A normalizing volume cannot hold both source names. Feed the index
# the records for a locked file and an unflagged file directly.
test_import_root_replay_ambiguous_names() {
    (
        source "$SCRIPT_DIR/../lib/31-worktree-import.sh"
        local composed=$'./caf\xc3\xa9' decomposed=$'./cafe\xcc\x81' output status=0
        output=$(printf '%s\0' "$composed" "$composed" "$decomposed" |
            perl -e "$_CS_IMPORT_FLAG_INDEX_PERL"'index_flags(\*STDIN, {});' 2>&1) || status=$?
        assert_eq 1 "$((status != 0))" "reject ambiguous import names" || return 1
        assert_output_contains "$output" "$composed and $decomposed" "name both ambiguous source entries" || return 1
    )
}

# Model a change between cp and replay without interposing on either command.
test_import_root_replay_walks_copy() {
    require_tool chflags || return $?
    (
        source "$SCRIPT_DIR/../lib/31-worktree-import.sh"
        local src="$TEST_TMPDIR/source" dst="$TEST_TMPDIR/copy" other="$TEST_TMPDIR/other" rc=0
        mkdir -p "$src/sub" "$dst" "$other" "$dst/changed" || return 1
        touch "$src/sub/file" "$src/changed" "$other/file" "$dst/gone" || return 1
        ln -s "$other" "$dst/sub" || return 1
        chflags nodump "$src/sub/file" "$src/changed" || return 1
        _worktree_import_flags "$src" "$dst" || return 1
        assert_eq 0 "$(stat -f %Uf "$other/file")" "leave the copy link target alone" || rc=1
        assert_eq 0 "$(stat -f %Uf "$dst/changed")" "skip a changed entry type" || rc=1
        assert_eq 0 "$(stat -f %Uf "$dst/gone")" "skip a missing source" || rc=1
        _worktree_import_flags "$src/sub" "$dst/sub" || return 1
        assert_eq 0 "$(stat -f %Uf "$other/file")" "skip a linked copy root" || rc=1
        return "$rc"
    )
}

# What the feature can write decides nothing at the retire: a record of
# roots in its own .cs/local, touched after its edits or naming a directory
# outside it, neither hides an edit nor changes the modes outside. The
# record cs keeps in the base's .cs/local is checked before use: one naming
# a root outside the feature refuses the retire, having changed nothing.
test_import_root_record_the_feature_can_write_decides_nothing() {
    local base_dir="$CS_SESSIONS_ROOT/rec" wt="$CS_SESSIONS_ROOT/rec@task1" victim="$CS_SESSIONS_ROOT/victim"
    local sha bin output status=0 manifest
    # A record left by an earlier feature of the name is never read as a
    # new one's, even one with no import root.
    _import_base "plain" ".env"
    mkdir -p "$CS_SESSIONS_ROOT/plain/.cs/local/worktree-imports/task1" && printf 'import\0' > "$CS_SESSIONS_ROOT/plain/.cs/local/worktree-imports/task1/roots" || return 1
    cs_launch "plain@task1"
    assert_dir "$CS_SESSIONS_ROOT/plain@task1" "fixture: the feature is created" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/plain/.cs/local/worktree-imports/task1" "the create deletes the record of an earlier feature of its name" || return 1
    _import_base "rec" ".env" "import/"
    mkdir -p "$victim" && chmod 555 "$victim"
    cs_launch "rec@task1"
    echo "done" > "$wt/result.txt"
    (cd "$wt" && git add result.txt && git commit -q -m "task")
    sha=$(land_feature rec task1) || { echo "  FAIL: integrate fixture"; return 1; }
    printf 'mine\n' > "$wt/import/data/b.txt"
    mkdir -p "$wt/.cs/local" && printf 'import\0../victim\0' > "$wt/.cs/local/import-roots"
    touch "$wt/.cs/local/import-roots"
    bin=$(fake_trash_bin moves trash)
    output=$(PATH="$bin:$PATH" "$CS_BIN" rec -retire-feature task1 "$sha" 2>&1) || status=$?
    assert_eq "0" "$status" "the retire succeeds: $output" || { chmod 755 "$victim"; return 1; }
    assert_eq "$wt/import/data/b.txt" "$(cat "$TEST_TMPDIR/trash.log")" "the edit goes to the trash" || { chmod 755 "$victim"; return 1; }
    assert_eq "555" "$(_file_mode "$victim")" "the directory outside the feature keeps its mode" || { chmod 755 "$victim"; return 1; }
    rm -f "$TEST_TMPDIR/trash.log"
    wt="$CS_SESSIONS_ROOT/rec@task2" manifest="$base_dir/.cs/local/worktree-imports/task2"
    cs_launch "rec@task2"
    echo "done 2" > "$wt/result.txt"
    (cd "$wt" && git add result.txt && git commit -q -m "task 2")
    sha=$(land_feature rec task2) || { chmod 755 "$victim"; echo "  FAIL: integrate fixture"; return 1; }
    printf 'import\0../victim\0' > "$manifest/roots"
    status=0
    output=$(PATH="$bin:$PATH" "$CS_BIN" rec -retire-feature task2 "$sha" 2>&1) || status=$?
    chmod 755 "$victim"
    assert_eq "1" "$status" "a record naming a root outside the feature refuses the retire: $output" || return 1
    assert_eq "Error: The record cs keeps of the directories it copied into the feature, $manifest, names ../victim, which is no directory inside the feature, so nothing was removed. Delete $manifest to have the retire compare every ignored file of the feature with the base, then run /finish task2 again." \
        "$output" "naming the record and the root" || return 1
    assert_dir "$wt" "the worktree stays" || return 1
    # A files list cut short, as a full disk leaves it, refuses the same way.
    printf 'import\0' > "$manifest/roots"
    head -c 20 "$manifest/files" > "$TEST_TMPDIR/torn" && mv "$TEST_TMPDIR/torn" "$manifest/files"
    status=0
    output=$(PATH="$bin:$PATH" "$CS_BIN" rec -retire-feature task2 "$sha" 2>&1) || status=$?
    assert_eq "1" "$status" "a torn record refuses the retire: $output" || return 1
    assert_eq "Error: The record cs keeps of the directories it copied into the feature, $manifest, has a files list cs cannot read, so nothing was removed. Delete $manifest to have the retire compare every ignored file of the feature with the base, then run /finish task2 again." \
        "$output" "naming the record and how to go on" || return 1
    assert_dir "$wt" "the worktree stays" || return 1
    # cs -rm checks the record even when the feature holds no ignored file
    # for it to compare.
    wt="$CS_SESSIONS_ROOT/rec@task3" manifest="$base_dir/.cs/local/worktree-imports/task3"
    cs_launch "rec@task3"
    rm -rf "$wt/import" "$wt/.env"
    printf 'import\0../victim\0' > "$manifest/roots"
    chmod 555 "$victim"
    status=0
    output=$("$CS_BIN" -rm "rec@task3" --force < /dev/null 2>&1) || status=$?
    assert_eq "555" "$(_file_mode "$victim")" "cs -rm changes no mode outside the feature" || { chmod 755 "$victim"; return 1; }
    chmod 755 "$victim"
    assert_eq "1" "$status" "and refuses the removal: $output" || return 1
    assert_eq "Error: The record cs keeps of the directories it copied into the feature, $manifest, names ../victim, which is no directory inside the feature, so nothing was removed. Delete $manifest to have cs -rm compare every ignored file of the feature with the base, then run it again." \
        "$output" "naming the record and the root" || return 1
    assert_dir "$wt" "the worktree stays" || return 1
    printf 'import\0' > "$manifest/roots"
    head -c 20 "$manifest/files" > "$TEST_TMPDIR/torn" && mv "$TEST_TMPDIR/torn" "$manifest/files"
    status=0
    output=$("$CS_BIN" -rm "rec@task3" --force < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "a torn record refuses the removal: $output" || return 1
    assert_eq "Error: The record cs keeps of the directories it copied into the feature, $manifest, has a files list cs cannot read, so nothing was removed. Delete $manifest to have cs -rm compare every ignored file of the feature with the base, then run it again." \
        "$output" "naming the record and how to go on" || return 1
    assert_dir "$wt" "the worktree stays" || return 1
}

# A directory of mode 555 under a root, which the copy keeps: a create that
# fails after the add still removes the feature, and a retire still trashes
# a file the feature changed in it and removes the worktree.
_read_only_directory_case() {  # base_dir
    local base_dir="$1" wt="$1@task1" sha bin output status=0
    _import_base "${base_dir##*/}" ".env" "import/"
    mkdir -p "$base_dir/import/locked" && printf 'l\n' > "$base_dir/import/locked/l.txt" && chmod 555 "$base_dir/import/locked"
    # A second root, after import/, whose copy fails once import/ is copied.
    mkdir -p "$base_dir/zz" && printf 'z\n' > "$base_dir/zz/z.txt" && chmod 000 "$base_dir/zz/z.txt"
    if cat "$base_dir/zz/z.txt" > /dev/null 2>&1; then
        echo "    SKIP (this process can read a file of mode 000)"
        return 77
    fi
    printf 'zz/\n' >> "$base_dir/.gitignore"
    printf 'zz/\n' >> "$base_dir/.worktreeinclude"
    (cd "$base_dir" && git commit -q -am "a second root") || return 1
    output=$("$CS_BIN" "${base_dir##*/}@task1" < /dev/null 2>&1) || status=$?
    chmod 644 "$base_dir/zz/z.txt"
    assert_eq "1" "$status" "the create whose second root cannot be copied fails: $output" || return 1
    assert_output_contains "$output" "Error: Could not copy zz/ from $base_dir into the feature, so no feature was created:" "naming that root" || return 1
    assert_not_exists "$wt" "and its worktree is removed, the copied locked directory with it" || return 1
    assert_eq "" "$(git -C "$base_dir" branch --list cs/task1)" "and its branch" || return 1
    cs_launch "${base_dir##*/}@task1"
    assert_eq "555" "$(_file_mode "$wt/import/locked")" "fixture: the copy keeps the directory's mode" || return 1
    echo "done" > "$wt/result.txt"
    (cd "$wt" && git add result.txt && git commit -q -m "task")
    sha=$(land_feature "${base_dir##*/}" task1) || { echo "  FAIL: integrate fixture"; return 1; }
    printf 'mine\n' > "$wt/import/locked/l.txt"
    bin=$(fake_trash_bin moves trash)
    status=0
    output=$(PATH="$bin:$PATH" "$CS_BIN" "${base_dir##*/}" -retire-feature task1 "$sha" 2>&1) || status=$?
    assert_eq "0" "$status" "the retire succeeds: $output" || return 1
    assert_eq "$wt/import/locked" "$(cat "$TEST_TMPDIR/trash.log")" "the locked directory, its one file changed, goes to the trash as one entry" || return 1
    assert_not_exists "$wt" "the worktree is removed" || return 1
}

test_import_root_with_a_directory_its_owner_cannot_write() {
    local base_dir="$CS_SESSIONS_ROOT/locked" status=0
    _read_only_directory_case "$base_dir" || status=$?
    chmod -R u+w "$base_dir" "$base_dir@task1" 2>/dev/null
    return "$status"
}

# cs -rm of a feature lists, and compares with the base, only the root files
# the feature changed since the clone, as the retire does: one the base
# changed since is no work of the feature's. It gives the owner write access
# to a root's directories before git worktree remove, which a directory of
# mode 555, kept by the copy, would stop partway.
_remove_case() {  # base_dir
    local base_dir="$1" wt="$1@task1" name="${1##*/}" cmpbin output status=0 record
    _import_base "$name" ".env" "import/"
    mkdir -p "$base_dir/import/locked" && printf 'l\n' > "$base_dir/import/locked/l.txt" && chmod 555 "$base_dir/import/locked"
    cs_launch "$name@task1"
    assert_eq "555" "$(_file_mode "$wt/import/locked" 2>/dev/null)" "fixture: the copy keeps the directory's mode" || return 1
    printf 'changed in the base\n' > "$base_dir/import/data/a.bin"
    printf 'mine\n' > "$wt/import/data/b.txt"
    cmpbin=$(_logging_cmp_bin) || { echo "  FAIL: could not stage cmp"; return 1; }
    output=$(PATH="$cmpbin:$PATH" "$CS_BIN" -rm "$name@task1" --force < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "--force refuses the feature's own work: $output" || return 1
    assert_eq "Error: Worktree session '$name@task1' holds 1 file git does not track:
    import/  (1 file)
Add --delete-files to remove it with --force" "$output" "the refusal counts only the root file the feature changed" || return 1
    assert_eq ".env
import/data/b.txt" "$(sed -n "s|^$wt/||p" "$TEST_TMPDIR/cmp.log" | LC_ALL=C sort)" "only that file and the file outside the roots are compared" || return 1
    # A directory under a root that cs cannot read stops the removal, which
    # says so, not that git could not list the files.
    mkdir "$wt/import/secret" && chmod 000 "$wt/import/secret" || return 1
    status=0
    output=$("$CS_BIN" -rm "$name@task1" --force < /dev/null 2>&1) || status=$?
    chmod 755 "$wt/import/secret" && rmdir "$wt/import/secret"
    assert_eq "1" "$status" "an unreadable directory under a root refuses the removal: $output" || return 1
    assert_eq "Error: cs could not tell which files under the import roots of $wt the feature changed since the copy, so nothing was removed." \
        "$(printf '%s\n' "$output" | tail -1)" "saying what it could not do: $output" || return 1
    record="$base_dir/.cs/local/worktree-imports/task1"
    cp "$record/roots" "$TEST_TMPDIR/roots.kept" && printf 'import\0../victim\0' > "$record/roots" || return 1
    status=0
    output=$("$CS_BIN" -rm "$name@task1" --force --delete-files < /dev/null 2>&1) || status=$?
    assert_eq "1" "$status" "a record naming a root outside the feature refuses the removal: $output" || return 1
    assert_eq "Error: The record cs keeps of the directories it copied into the feature, $record, names ../victim, which is no directory inside the feature, so nothing was removed. Delete $record to have cs -rm compare every ignored file of the feature with the base, then run it again." \
        "$output" "naming the record and the root" || return 1
    assert_dir "$wt" "the worktree stays" || return 1
    cp "$TEST_TMPDIR/roots.kept" "$record/roots" || return 1
    status=0
    output=$("$CS_BIN" -rm "$name@task1" --force --delete-files < /dev/null 2>&1) || status=$?
    assert_eq "0" "$status" "--delete-files removes it: $output" || return 1
    assert_not_exists "$wt" "the worktree is gone, the locked directory with it" || return 1
    assert_not_exists "$base_dir/.cs/local/worktree-imports/task1" "and its record with it" || return 1
}

test_import_root_remove_lists_only_what_changed_and_removes_locked_directories() {
    local base_dir="$CS_SESSIONS_ROOT/rmf" status=0
    _remove_case "$base_dir" || status=$?
    chmod -R u+w "$base_dir" "$base_dir@task1" 2>/dev/null
    return "$status"
}

# A directory to put first on PATH whose du answers "du -sk <dir>" with the
# KiB a line of $TEST_TMPDIR/du.sizes gives for a path ending as that
# line's path does ("<kib><tab>/<base>/<path>"), and runs the real du for
# anything else. It logs each call's arguments to $TEST_TMPDIR/du.log, one
# call a line, so a test counts what cs measured.
_offer_du_bin() {
    local bin="$TEST_TMPDIR/offer-du-bin" du_bin
    du_bin=$(command -v du) || return 1
    mkdir -p "$bin"
    : > "$TEST_TMPDIR/du.sizes"
    : > "$TEST_TMPDIR/du.log"
    cat > "$bin/du" << STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$TEST_TMPDIR/du.log"
if [ "\$#" = 2 ] && [ "\$1" = -sk ]; then
    kib=\$(awk -F '\t' -v p="\$2" 'length(p) >= length(\$2) && substr(p, length(p) - length(\$2) + 1) == \$2 { print \$1 }' "$TEST_TMPDIR/du.sizes")
    if [ -n "\$kib" ]; then
        printf '%s\t%s\n' "\$kib" "\$2"
        exit 0
    fi
fi
exec "$du_bin" "\$@"
STUB
    chmod +x "$bin/du"
    printf '%s\n' "$bin"
}

# A base with no .worktreeinclude whose .gitignore hides .cs/, .claude/,
# Library/, cache/, small/, node_modules/, build/, vendor/ and linkout/,
# holding one file in each of those directories (spikes/night-look/Library/
# lies beside the directory Assets/, which holds a file git tracks, as a
# Unity project's does), in pkg/.claude/worktrees/
# and pkg/.cs/local/ (beside a file git tracks), in other/Library/ (whose
# parent git does not ignore, and holds nothing else), in untr/deep/Library/
# (whose parent holds a file git does not ignore), and in pend/big/, which
# only the untracked pend/.gitignore hides. build/ holds a file git tracks,
# so git never lists it whole; vendor/ holds a nested repository, and
# linkout/ a link that leads out of the base.
_offer_base() {  # name
    local base_dir="$CS_SESSIONS_ROOT/$1" d
    mkdir -p "$base_dir/.cs"/{memory,local} "$base_dir/spikes/night-look" "$base_dir/build"
    echo "# Project readme" > "$base_dir/README.md"
    printf 'scene\n' > "$base_dir/spikes/night-look/scene.txt"
    mkdir -p "$base_dir/spikes/night-look/Assets" && printf 's\n' > "$base_dir/spikes/night-look/Assets/s.txt" || return 1
    printf '.cs/\n.claude/\nLibrary/\ncache/\nsmall/\nnode_modules/\nbuild/\nvendor/\nlinkout/\n' > "$base_dir/.gitignore"
    printf 'k\n' > "$base_dir/build/keep.txt"
    mkdir -p "$base_dir/pkg" && printf 'p\n' > "$base_dir/pkg/p.txt" || return 1
    (cd "$base_dir" && git init -q && git config core.autocrlf false && git add -A && git add -f build/keep.txt && git commit -q -m init) || return 1
    for d in spikes/night-look/Library cache small node_modules .claude/big other/Library untr/deep/Library build vendor/lib linkout pend/big pkg/.claude/worktrees pkg/.cs/local; do
        mkdir -p "$base_dir/$d" && printf '%s\n' "$d" > "$base_dir/$d/f.bin" || return 1
    done
    printf 'u\n' > "$base_dir/untr/u.txt"
    (cd "$base_dir/vendor/lib" && git init -q) || return 1
    ln -s ../../outside "$base_dir/linkout/out" || return 1
    printf 'big/\n' > "$base_dir/pend/.gitignore"
}

# The sizes du reports for the directories of _offer_base <name>: three of
# 100 MB or more that qualify (cache/ at exactly 100 MB), one a KiB short,
# and larger ones cs never offers: a regenerable directory, one under
# .claude/, a .claude/ and a .cs/ below the top, one holding a file git tracks, one holding a nested repository,
# one holding a link out of the base, and one an uncommitted .gitignore
# hides. other/Library/ keeps its real, small size.
_offer_sizes() {  # name
    printf '%s\t/%s/%s\n' \
        153600 "$1" spikes/night-look/Library \
        102400 "$1" cache \
        102399 "$1" small \
        204800 "$1" untr/deep/Library \
        5242880 "$1" node_modules \
        5242880 "$1" .claude \
        5242880 "$1" pkg/.claude \
        5242880 "$1" pkg/.cs \
        5242880 "$1" build \
        5242880 "$1" vendor \
        5242880 "$1" linkout \
        5242880 "$1" pend/big >> "$TEST_TMPDIR/du.sizes"
}

# At a new feature of a base with no .worktreeinclude, cs asks once about
# every directory git ignores whole that is 100 MB or more and could be an
# import root, naming its size and the line it would add. A yes writes those
# lines to the base's .worktreeinclude, anchored to the base's top, and this
# create clones each as an import root, leaving a same-named small directory
# elsewhere uncopied. The next create reads the file and asks nothing,
# measuring nothing it did not name.
test_import_offer_yes_writes_the_lines_and_clones_the_directories() {
    local name=off-yes bin output status=0 base_dir wt
    base_dir="$CS_SESSIONS_ROOT/$name" wt="$CS_SESSIONS_ROOT/$name@task1"
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    _offer_base "$name" || return 1
    _offer_sizes "$name"
    # A name git would read as pathspec magic, here one that would leave paths
    # out, is a directory like any other.
    mkdir -p "$base_dir/:!colon" && printf ':!colon\n' > "$base_dir/:!colon/f.bin" && printf ':!colon/\n' >> "$base_dir/.git/info/exclude" || return 1
    printf '122880\t/%s/:!colon\n' "$name" >> "$TEST_TMPDIR/du.sizes"
    # An earlier create without a terminal named two of the directories.
    printf 'hinted\t%s\n' cache untr/deep/Library > "$base_dir/.cs/local/worktree-imports-not-offered"
    output=$(printf 'y\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    # The verb after "would" is the volume's: test_import_offer_no_is_remembered_and_measures_nothing_again
    # stages one that copies.
    assert_eq "    :!colon/ is 120.0 MB and git ignores it: the line /:!colon/ in .worktreeinclude would
    cache/ is 100.0 MB and git ignores it: the line /cache/ in .worktreeinclude would
    spikes/night-look/Library/ is 150.0 MB and git ignores it: the line /spikes/night-look/Library/ in .worktreeinclude would
    untr/deep/Library/ is 200.0 MB and git ignores it: the line /untr/deep/Library/ in .worktreeinclude would" \
        "$(grep -F 'and git ignores it' <<< "$output" | sed 's/ would .*/ would/')" "names each directory once, cache/ at exactly 100 MB, and nothing else: $output" || return 1
    assert_eq "1" "$(grep -cF "    Add these 4 lines to $base_dir/.worktreeinclude?" <<< "$output")" "asks once" || return 1
    assert_eq "cs does not offer to clone pend/big/ into features yet: the feature would start from the base's last commit, which does not hold pend/.gitignore as the base has it, so its checkout may not ignore the directory. cs offers the directory at a new feature once the two match." \
        "$(grep -F 'pend/big' <<< "$output")" "says why a directory an uncommitted .gitignore hides is not offered" || return 1
    assert_eq "2" "$(grep -cE '/(vendor|linkout)$' "$TEST_TMPDIR/du.log")" "a nested repository and a link out are measured, then found no root" || return 1
    assert_eq "# cs added the lines below when you agreed to clone each directory into every new feature
/:!colon/
/cache/
/spikes/night-look/Library/
/untr/deep/Library/" "$(cat "$base_dir/.worktreeinclude" 2>/dev/null)" "the lines are written" || return 1
    assert_output_contains "$output" "Added 4 lines to $base_dir/.worktreeinclude, so this feature and each new one get those directories. cs does not commit the file; commit it if you want it kept." "says it wrote the file and leaves the commit" || return 1
    assert_eq "pend/.gitignore
untr/u.txt" "$(sed -n '/Untracked files will not appear in the worktree:/,$p' <<< "$output" | sed -n '2,3p')" "the files the feature starts without are named, the .worktreeinclude cs reads from the base not among them: $output" || return 1
    assert_eq "0" "$(grep -cxF '.worktreeinclude' <<< "$output")" "nor anywhere else on a line of its own" || return 1
    assert_eq ":!colon
cache
spikes/night-look/Library
untr/deep/Library" "$(tr '\0' '\n' < "$base_dir/.cs/local/worktree-imports/task1/roots" 2>/dev/null)" "this create copies each as an import root" || return 1
    assert_eq ":!colon|cache|spikes/night-look/Library|untr/deep/Library" \
        "$(cat "$wt/:!colon/f.bin" "$wt/cache/f.bin" "$wt/spikes/night-look/Library/f.bin" "$wt/untr/deep/Library/f.bin" 2>/dev/null | paste -sd '|' -)" "and each arrives" || return 1
    assert_not_exists "$wt/other/Library" "a same-named small directory elsewhere is not copied" || return 1
    assert_not_exists "$wt/small" "nor the one a KiB short" || return 1
    assert_not_exists "$base_dir/.cs/local/worktree-imports-declined" "a yes records no decline" || return 1
    assert_eq "$(printf '%s\t%s\t%s\n' link linkout linkout/out start pend/big pend/.gitignore repository vendor vendor/lib/.git)" \
        "$(cat "$base_dir/.cs/local/worktree-imports-not-offered" 2>/dev/null)" "and settles the directories cs had only named, leaving the ones it cannot offer" || return 1
    assert_eq "" "$(grep -E '/(node_modules|\.claude|\.cs)$' "$TEST_TMPDIR/du.log")" "the regenerable, .claude and .cs directories are never measured, at any depth" || return 1
    assert_not_exists "$wt/pkg/.claude" "a .claude below the top is not copied" || return 1
    assert_not_exists "$wt/pkg/.cs" "nor a .cs there" || return 1
    assert_output_contains "$(cat "$TEST_TMPDIR/du.log")" "-sk $base_dir/cache" "the offer measured with du" || return 1
    # A directory that appears later is not offered while the file exists,
    # nor measured.
    mkdir -p "$base_dir/late" && printf 'l\n' > "$base_dir/late/f.bin" && printf 'late/\n' >> "$base_dir/.git/info/exclude" || return 1
    printf '5242880\t/%s/late\n' "$name" >> "$TEST_TMPDIR/du.sizes"
    : > "$TEST_TMPDIR/du.log"
    status=0
    output=$(printf 'y\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task2" 2>&1) || status=$?
    assert_eq "0" "$status" "the next feature is created: $output" || return 1
    assert_output_not_contains "$output" "git ignores it" "and asks nothing" || return 1
    assert_eq "" "$(grep -F '/late' "$TEST_TMPDIR/du.log")" "nor measures a directory the file does not name" || return 1
    assert_eq "spikes/night-look/Library" "$(cat "$CS_SESSIONS_ROOT/$name@task2/spikes/night-look/Library/f.bin" 2>/dev/null)" "it still clones the roots" || return 1
}

# Any answer but y declines every directory the question lists: cs records
# them in the base's .cs/local, writes no .worktreeinclude and creates the
# feature without them, and a later create asks nothing and measures none of
# them. A directory that appears later is offered on its own. Input that
# ends records nothing, and the empty line after the update offer is no
# answer: the question shows again. The dirty-base question comes first and
# takes the first answer. On a volume that cannot clone, the question says
# each new feature would get a full copy, and why.
test_import_offer_no_is_remembered_and_measures_nothing_again() {
    local name=off-no bin copybin output status=0 base_dir record declined
    base_dir="$CS_SESSIONS_ROOT/$name" record="$CS_SESSIONS_ROOT/$name/.cs/local/worktree-imports-declined"
    declined="cache
spikes/night-look/Library
untr/deep/Library"
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    copybin=$(_copy_volume_bin 900000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
    _offer_base "$name" || return 1
    _offer_sizes "$name"
    printf 'changed\n' >> "$base_dir/README.md"
    output=$(printf 'y\nn\n' | PATH="$bin:$copybin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    assert_eq "1" "$(grep -cF "$name has uncommitted changes; the feature branches from the" <<< "$output")" "the dirty-base question is asked: $output" || return 1
    assert_eq "    cache/ is 100.0 MB and git ignores it: the line /cache/ in .worktreeinclude would copy it into each new feature." \
        "$(grep -F 'cache/ is' <<< "$output")" "on a volume that cannot clone the line says copy" || return 1
    assert_eq "    cs cannot clone them here, since $(cd -P "$CS_SESSIONS_ROOT" && pwd -P) is on hfs, which cannot clone files, so each new feature would get a full copy." \
        "$(grep -F 'cannot clone them here' <<< "$output")" "and says why" || return 1
    assert_eq "1" "$(grep -cF "Add these 3 lines to $base_dir/.worktreeinclude?" <<< "$output")" "the offer comes after it" || return 1
    assert_not_exists "$base_dir/.worktreeinclude" "a no writes no .worktreeinclude" || return 1
    assert_eq "$declined" "$(cat "$record" 2>/dev/null)" "it records each directory it listed" || return 1
    assert_eq "1" "$(grep -cF "cs will not offer these directories again; $record lists the ones you declined." <<< "$output")" "and says where" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/$name@task1/cache" "the feature starts without them" || return 1
    git -C "$base_dir" checkout -q README.md || return 1
    : > "$TEST_TMPDIR/du.log"
    status=0
    output=$(printf 'y\n' | PATH="$bin:$copybin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task2" 2>&1) || status=$?
    assert_eq "0" "$status" "the next feature is created: $output" || return 1
    assert_eq "0" "$(grep -cF 'git ignores it' <<< "$output")" "it asks nothing about a declined directory: $output" || return 1
    assert_eq "" "$(grep -E '/(cache|spikes/night-look/Library|untr/deep/Library)$' "$TEST_TMPDIR/du.log")" "nor measures one" || return 1
    mkdir -p "$base_dir/late" && printf 'l\n' > "$base_dir/late/f.bin" && printf 'late/\n' >> "$base_dir/.git/info/exclude" || return 1
    printf '307200\t/%s/late\n' "$name" >> "$TEST_TMPDIR/du.sizes"
    status=0
    output=$(printf '\n' | PATH="$bin:$copybin:$PATH" CS_ASSUME_TTY=1 CS_UPDATE_PROMPTED=1 "$CS_BIN" "$name@task3" 2>&1) || status=$?
    assert_eq "0" "$status" "a feature is created when the input ends: $output" || return 1
    assert_eq "    late/ is 300.0 MB and git ignores it: the line /late/ in .worktreeinclude would copy it into each new feature." \
        "$(grep -F 'git ignores it' <<< "$output")" "a directory that appears later is offered alone" || return 1
    assert_eq "2" "$(grep -cF "Add this line to $base_dir/.worktreeinclude?" <<< "$(printf '%s\n' "$output" | tr '›' '\n')")" "the empty line after the update offer asks again: $output" || return 1
    assert_eq "1" "$(grep -cF 'No answer, so cs records nothing and asks again at the next new feature.' <<< "$output")" "input that ends is no answer" || return 1
    assert_eq "$declined" "$(cat "$record")" "and records nothing" || return 1
    assert_not_exists "$base_dir/.worktreeinclude" "nor writes the file" || return 1
    status=0
    output=$(printf '\ny\n' | PATH="$bin:$copybin:$PATH" CS_ASSUME_TTY=1 CS_UPDATE_PROMPTED=1 "$CS_BIN" "$name@task4" 2>&1) || status=$?
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    assert_eq "# cs added the lines below when you agreed to clone each directory into every new feature
/late/" "$(cat "$base_dir/.worktreeinclude" 2>/dev/null)" "the answer after the empty line is the one read" || return 1
    assert_eq "l" "$(cat "$CS_SESSIONS_ROOT/$name@task4/late/f.bin" 2>/dev/null)" "and the directory is copied into the feature" || return 1
}

# Without a person at a terminal, cs asks nothing and writes no
# .worktreeinclude, and names each directory, its size and the line to add:
# so with no terminal, as a script or cs -spawn without tmux runs it, and in
# a window cs opened (CS_UNATTENDED), whose terminal nobody watches. It says
# so once: it records each directory it named in the base's .cs/local, and a
# later create without a person neither measures nor names one again. A hint
# is no decline: the next create at a terminal measures those directories
# and asks, and its answer is recorded as any other.
test_import_offer_without_a_person_names_each_directory_once() {
    local name bin output status case expected base_dir record
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    for case in no-terminal window; do
        name="off-quiet-$case" base_dir="$CS_SESSIONS_ROOT/off-quiet-$case" record="$CS_SESSIONS_ROOT/off-quiet-$case/.cs/local/worktree-imports-not-offered"
        _offer_base "$name" || return 1
        _offer_sizes "$name"
        expected="$(printf '%s is %s and git ignores it, so this feature starts without it. To clone it into each new feature, add the line %s to %s/.worktreeinclude.\n' \
            cache/ "100.0 MB" /cache/ "$base_dir" \
            spikes/night-look/Library/ "150.0 MB" /spikes/night-look/Library/ "$base_dir" \
            untr/deep/Library/ "200.0 MB" /untr/deep/Library/ "$base_dir")"
        status=0
        if [ "$case" = no-terminal ]; then
            output=$(printf 'y\n' | PATH="$bin:$PATH" "$CS_BIN" "$name@first" 2>&1) || status=$?
        else
            output=$(printf 'y\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 CS_UNATTENDED=1 "$CS_BIN" "$name@first" 2>&1) || status=$?
        fi
        assert_eq "0" "$status" "$case: the feature is created: $output" || return 1
        assert_eq "$expected" "$(grep -F 'git ignores it' <<< "$output")" "$case: one line names each directory, its size and the line to add" || return 1
        assert_eq "0" "$(grep -cF 'Add these' <<< "$output")" "$case: nothing is asked" || return 1
        assert_not_exists "$base_dir/.worktreeinclude" "$case: no .worktreeinclude is written" || return 1
        assert_not_exists "$base_dir/.cs/local/worktree-imports-declined" "$case: nor a decline" || return 1
        assert_not_exists "$CS_SESSIONS_ROOT/$name@first/cache" "$case: the feature starts without the directories" || return 1
        assert_eq "$(printf '%s\t%s\t%s\n' link linkout linkout/out start pend/big pend/.gitignore repository vendor vendor/lib/.git)
$(printf 'hinted\t%s\n' cache spikes/night-look/Library untr/deep/Library)" "$(cat "$record" 2>/dev/null)" "$case: each directory cs named is recorded after the ones it cannot offer" || return 1
        : > "$TEST_TMPDIR/du.log"
        status=0
        if [ "$case" = no-terminal ]; then
            output=$(printf 'y\n' | PATH="$bin:$PATH" "$CS_BIN" "$name@second" 2>&1) || status=$?
        else
            output=$(printf 'y\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 CS_UNATTENDED=1 "$CS_BIN" "$name@second" 2>&1) || status=$?
        fi
        assert_eq "0" "$status" "$case: the next feature is created: $output" || return 1
        assert_eq "0" "$(grep -cF 'git ignores it' <<< "$output")" "$case: and names no directory again: $output" || return 1
        assert_eq "" "$(grep -E '/(cache|Library|vendor|linkout|big)$' "$TEST_TMPDIR/du.log" | grep -vF /other/)" "$case: nor measures one" || return 1
        # A hint is no decline: the next create at a terminal measures the
        # directories cs named and asks about them, once.
        status=0
        output=$(printf 'n\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@third" 2>&1) || status=$?
        assert_eq "0|1" "$status|$(grep -cF "Add these 3 lines to $base_dir/.worktreeinclude?" <<< "$output")" "$case: a create at a terminal asks about the directories cs named: $output" || return 1
        assert_eq "-sk $base_dir/cache
-sk $base_dir/spikes/night-look/Library
-sk $base_dir/untr/deep/Library" "$(grep -E '/(cache|Library)$' "$TEST_TMPDIR/du.log" | grep -vF /other/)" "$case: having measured each" || return 1
        assert_eq "cache
spikes/night-look/Library
untr/deep/Library" "$(cat "$base_dir/.cs/local/worktree-imports-declined" 2>/dev/null)" "$case: and the no is recorded as a decline" || return 1
        assert_eq "$(printf '%s\t%s\t%s\n' link linkout linkout/out start pend/big pend/.gitignore repository vendor vendor/lib/.git)" \
            "$(cat "$record" 2>/dev/null)" "$case: which settles the directories cs had only named" || return 1
        : > "$TEST_TMPDIR/du.log"
        status=0
        output=$(printf 'y\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@fourth" 2>&1) || status=$?
        assert_eq "0|0" "$status|$(grep -cF 'git ignores it' <<< "$output")" "$case: the create after that asks nothing: $output" || return 1
        assert_eq "" "$(grep -E '/(cache|Library|vendor|linkout|big)$' "$TEST_TMPDIR/du.log" | grep -vF /other/)" "$case: and measures none of them" || return 1
        assert_eq "$(printf '%s\t%s\t%s\n' link linkout linkout/out start pend/big pend/.gitignore repository vendor vendor/lib/.git)" \
            "$(cat "$record" 2>/dev/null)" "$case: the record keeps only what cs cannot offer" || return 1
    done
}

# A base to offer from whose first create writes the file named: not-offered
# for _offer_base, which holds directories cs measures and cannot offer, and
# declined for one that holds a single directory worth offering, so a no
# writes the decline and nothing before it.
_offer_some_base() {  # name not-offered|declined
    case "$2" in
        not-offered) _offer_base "$1" && _offer_sizes "$1" ;;
        declined)
            _offer_plain_base "$1" Big/ && mkdir -p "$CS_SESSIONS_ROOT/$1/Big" && printf 'f\n' > "$CS_SESSIONS_ROOT/$1/Big/f" \
                && printf '300000\t/%s/Big\n' "$1" >> "$TEST_TMPDIR/du.sizes" ;;
        *) return 1 ;;
    esac
}

# A .worktreeinclude that is a link leading to no file refuses the feature
# before cs measures or asks anything, whatever the answer would be, and a
# no over a decline record with a link on its path refuses it before git
# worktree add, each naming the link and writing nothing through it; so
# does a link on the path of the record of what cs measured and does not
# offer, before the question. A .worktreeinclude that is a link to a file is
# read as the list it is.
# So does a no over a .cs/local that holds a file git tracks, which would
# carry the record to every other clone, naming that file.
test_import_offer_writes_through_no_link() {
    local name bin copybin output status base_dir answer file
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    # A base that tracks a file in .cs/local is refused before cs measures,
    # asks or writes anything, whatever the answer and with or without a
    # terminal, whether its first write would be the record of what cs does
    # not offer or the decline.
    for file in not-offered declined; do
        name="off-tracked-$file" base_dir="$CS_SESSIONS_ROOT/off-tracked-$file"
        _offer_some_base "$name" "$file" || return 1
        printf 'p\n' > "$base_dir/.cs/local/pinned" && git -C "$base_dir" add -f .cs/local/pinned && git -C "$base_dir" commit -q -m pin || return 1
        : > "$TEST_TMPDIR/du.log"
        for answer in y n none; do
            status=0
            if [ "$answer" = none ]; then
                output=$(PATH="$bin:$PATH" "$CS_BIN" "$name@task1" < /dev/null 2>&1) || status=$?
            else
                output=$(printf '%s\n' "$answer" | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
            fi
            assert_eq "1" "$status" "tracked, $file, $answer: the feature is refused: $output" || return 1
            assert_eq "1" "$(grep -o 'Error: .*' <<< "$output" | grep -cF '.cs/local/pinned')" "tracked, $file, $answer: naming the tracked file: $output" || return 1
            assert_eq "0" "$(grep -cF 'git ignores it' <<< "$output")" "tracked, $file, $answer: before anything is asked or named: $output" || return 1
            assert_eq "" "$(cat "$TEST_TMPDIR/du.log")" "tracked, $file, $answer: or measured" || return 1
            assert_not_exists "$base_dir/.worktreeinclude" "tracked, $file, $answer: no .worktreeinclude is written" || return 1
            assert_eq "pinned" "$(ls -A "$base_dir/.cs/local")" "tracked, $file, $answer: nothing is recorded" || return 1
            assert_not_exists "$CS_SESSIONS_ROOT/$name@task1" "tracked, $file, $answer: no worktree is made" || return 1
            assert_eq "" "$(git -C "$base_dir" branch --list cs/task1)" "tracked, $file, $answer: and no branch" || return 1
        done
    done
    name=off-link-not-offered base_dir="$CS_SESSIONS_ROOT/off-link-not-offered"
    _offer_some_base "$name" not-offered || return 1
    mkdir -p "$TEST_TMPDIR/elsewhere-r" && rm -rf "$base_dir/.cs/local" && ln -s "$TEST_TMPDIR/elsewhere-r" "$base_dir/.cs/local" || return 1
    status=0
    output=$(printf 'n\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
    assert_eq "1|Error: cs records the directories it measured and does not offer to clone into features in $base_dir/.cs/local/worktree-imports-not-offered, and a link is on that path, so no feature was created. Replace the link with a directory or a file, then create the feature again." \
        "$status|$(grep -o 'Error: .*' <<< "$output")" "not-offered: the feature is refused, naming the link: $output" || return 1
    assert_eq "0" "$(grep -cF "$base_dir/.worktreeinclude?" <<< "$output")" "not-offered: before the question" || return 1
    assert_eq "" "$(ls -A "$TEST_TMPDIR/elsewhere-r" 2>/dev/null)" "not-offered: nothing is written through it" || return 1
    assert_not_exists "$CS_SESSIONS_ROOT/$name@task1" "not-offered: no worktree is made" || return 1
    for answer in y n; do
        name="off-link-$answer" base_dir="$CS_SESSIONS_ROOT/off-link-$answer"
        if [ "$answer" = y ]; then
            _offer_some_base "$name" not-offered || return 1
            ln -s "$TEST_TMPDIR/elsewhere-$answer" "$base_dir/.worktreeinclude" || return 1
        else
            _offer_some_base "$name" declined || return 1
            mkdir -p "$TEST_TMPDIR/elsewhere-$answer" && rm -rf "$base_dir/.cs/local" && ln -s "$TEST_TMPDIR/elsewhere-$answer" "$base_dir/.cs/local" || return 1
        fi
        : > "$TEST_TMPDIR/du.log"
        status=0
        output=$(printf '%s\n' "$answer" | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
        assert_eq "1" "$status" "$answer: the feature is refused: $output" || return 1
        if [ "$answer" = y ]; then
            assert_eq "Error: $base_dir/.worktreeinclude is a link that leads to no file, and cs writes no file through a link, so no feature was created. Replace the link with a file, or remove it, then create the feature again." \
                "$(grep -o 'Error: .*' <<< "$output")" "y: naming the link" || return 1
            assert_eq "0" "$(grep -cF 'git ignores it' <<< "$output")" "y: before anything is asked: $output" || return 1
            assert_eq "" "$(cat "$TEST_TMPDIR/du.log")" "y: or measured" || return 1
            status=0
            output=$(printf 'n\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
            assert_eq "1|Error: $base_dir/.worktreeinclude is a link that leads to no file, and cs writes no file through a link, so no feature was created. Replace the link with a file, or remove it, then create the feature again." \
                "$status|$(grep -o 'Error: .*' <<< "$output")" "y: a no is refused the same way" || return 1
            assert_not_exists "$base_dir/.cs/local/worktree-imports-declined" "y: and records no decline" || return 1
        else
            assert_eq "Error: cs records the directories you decline to clone into features in $base_dir/.cs/local/worktree-imports-declined, and a link is on that path, so no feature was created. Replace the link with a directory or a file, then create the feature again." \
                "$(grep -o 'Error: .*' <<< "$output")" "n: naming the link" || return 1
        fi
        assert_eq "" "$(ls -A "$TEST_TMPDIR/elsewhere-$answer" 2>/dev/null)" "$answer: nothing is written through it" || return 1
        assert_not_exists "$CS_SESSIONS_ROOT/$name@task1" "$answer: no worktree is made" || return 1
        assert_eq "" "$(git -C "$base_dir" branch --list cs/task1)" "$answer: and no branch" || return 1
    done
    # A link that leads to a file is the list the user wrote: cs reads it,
    # and offers and measures nothing.
    name=off-link-file base_dir="$CS_SESSIONS_ROOT/off-link-file"
    _offer_base "$name" || return 1
    _offer_sizes "$name"
    printf '/small/\ncache/f.bin\n' > "$TEST_TMPDIR/shared-list" && ln -s "$TEST_TMPDIR/shared-list" "$base_dir/.worktreeinclude" || return 1
    : > "$TEST_TMPDIR/du.log"
    status=0
    # On a volume that copies, staged here so the answer is one on every
    # machine, the create measures the root the list names for its room
    # check, with du -skl: that one call is all du is asked.
    copybin=$(_copy_volume_bin 900000) || { echo "  FAIL: could not stage the copy volume"; return 1; }
    output=$(printf 'y\n' | PATH="$bin:$copybin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
    assert_eq "0" "$status" "file: the feature is created: $output" || return 1
    assert_eq "0" "$(grep -cF 'git ignores it' <<< "$output")" "file: nothing is offered: $output" || return 1
    assert_eq "-skl $base_dir/small" "$(cat "$TEST_TMPDIR/du.log")" "file: or measured for the offer, the room check's call being the only one" || return 1
    assert_eq "/small/
cache/f.bin" "$(cat "$TEST_TMPDIR/shared-list")" "file: the list is left as it was" || return 1
    assert_eq "small|cache" "$(cat "$CS_SESSIONS_ROOT/$name@task1/small/f.bin" "$CS_SESSIONS_ROOT/$name@task1/cache/f.bin" 2>/dev/null | paste -sd '|' -)" "file: and the directory and the file it names arrive" || return 1
}

# A create cs refuses whatever the answer, as of a base with no branch
# checked out, measures nothing, asks nothing and writes nothing.
test_import_offer_asks_nothing_of_a_base_cs_refuses() {
    local name=off-detached bin output status answer base_dir
    base_dir="$CS_SESSIONS_ROOT/$name"
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    _offer_base "$name" || return 1
    _offer_sizes "$name"
    git -C "$base_dir" checkout -q --detach || return 1
    for answer in y n; do
        status=0
        output=$(printf '%s\n' "$answer" | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task-$answer" 2>&1) || status=$?
        assert_eq "1" "$status" "$answer: the feature is refused: $output" || return 1
        assert_eq "Error: Session '$name' is detached (no branch checked out), so a feature would have no branch to land on. Check out the branch the feature should land on, then try again." \
            "$(grep -o 'Error: .*' <<< "$output")" "$answer: for the base's missing branch" || return 1
        assert_eq "0" "$(grep -cF 'git ignores it' <<< "$output")" "$answer: nothing is offered: $output" || return 1
        assert_eq "" "$(cat "$TEST_TMPDIR/du.log")" "$answer: nothing is measured" || return 1
        assert_not_exists "$base_dir/.worktreeinclude" "$answer: no .worktreeinclude is written" || return 1
        assert_eq "" "$(ls -A "$base_dir/.cs/local")" "$answer: nor any record" || return 1
    done
}

# A small base whose committed .gitignore hides .cs/ and .claude/ and the
# lines given, for the cases that stage their own directories.
_offer_plain_base() {  # name, .gitignore lines...
    local base_dir="$CS_SESSIONS_ROOT/$1"
    shift
    mkdir -p "$base_dir/.cs"/{memory,local}
    echo "# Project readme" > "$base_dir/README.md"
    printf '%s\n' .cs/ .claude/ "$@" > "$base_dir/.gitignore"
    (cd "$base_dir" && git init -q && git config core.autocrlf false && git add -A && git commit -q -m init)
}

# cs offers a directory only when the commit the feature starts from would
# ignore it as the base does, so a yes never writes a line the create then
# refuses: not one a .gitignore hides that ignores itself, nor one a
# .gitignore git is told to skip hides, nor one hidden by a line the reused
# branch cs/<feature> was made before, nor, the rule being that each
# .gitignore above it matches, one whose .gitignore has another line not
# committed. cs names the file that differs and where the feature starts,
# and each feature is created without the directory.
test_import_offer_leaves_out_what_the_feature_would_not_ignore() {
    local case name bin output status base_dir big differs start answers shared
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    for case in self-ignored skip-worktree assume-unchanged staged-line older-branch other-line magic-branch gitlink-branch; do
        name="off-$case" base_dir="$CS_SESSIONS_ROOT/off-$case" big=Big differs=.gitignore start="the base's last commit" answers='y\n'
        case "$case" in
            self-ignored)
                _offer_plain_base "$name" || return 1
                mkdir -p "$base_dir/sub/Big" && printf 't\n' > "$base_dir/sub/t.txt" && git -C "$base_dir" add sub/t.txt && git -C "$base_dir" commit -q -m sub || return 1
                printf '.gitignore\nBig/\n' > "$base_dir/sub/.gitignore" && printf 'f\n' > "$base_dir/sub/Big/f" || return 1
                big=sub/Big differs=sub/.gitignore ;;
            skip-worktree)
                _offer_plain_base "$name" || return 1
                git -C "$base_dir" update-index --skip-worktree .gitignore && printf 'Big/\n' >> "$base_dir/.gitignore" \
                    && mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" || return 1 ;;
            assume-unchanged)
                _offer_plain_base "$name" || return 1
                git -C "$base_dir" update-index --assume-unchanged .gitignore && printf 'Big/\n' >> "$base_dir/.gitignore" \
                    && mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" || return 1 ;;
            staged-line)
                # The line is staged and not committed, and the dirty-base
                # question comes first.
                _offer_plain_base "$name" || return 1
                printf 'Big/\n' >> "$base_dir/.gitignore" && git -C "$base_dir" add .gitignore \
                    && mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" || return 1
                answers='y\ny\n' ;;
            older-branch)
                _offer_plain_base "$name" || return 1
                git -C "$base_dir" branch cs/task1 && printf 'Big/\n' >> "$base_dir/.gitignore" && git -C "$base_dir" commit -q -am ignore \
                    && mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" || return 1
                start="the branch cs/task1" ;;
            magic-branch)
                # The reused branch holds a file in the directory, whose name
                # git would read as pathspec magic.
                _offer_plain_base "$name" ':Big/' || return 1
                mkdir -p "$base_dir/:Big" && printf 't\n' > "$base_dir/:Big/t" && git -C "$base_dir" checkout -q -b cs/task1 \
                    && git -C "$base_dir" --literal-pathspecs add -f ':Big/t' && git -C "$base_dir" commit -q -m held \
                    && git -C "$base_dir" checkout -q - && mkdir -p "$base_dir/:Big" && printf 'f\n' > "$base_dir/:Big/f" || return 1
                big=':Big' differs=':Big' start="the branch cs/task1" ;;
            gitlink-branch)
                # The reused branch holds a submodule on the way to the
                # directory, whose commit the base's repository does not hold.
                _offer_plain_base "$name" Big/ || return 1
                git -C "$base_dir" checkout -q -b cs/task1 \
                    && git -C "$base_dir" update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,vendor \
                    && git -C "$base_dir" commit -q -m held && git -C "$base_dir" checkout -q - \
                    && mkdir -p "$base_dir/vendor/Big" && printf 'f\n' > "$base_dir/vendor/Big/f" || return 1
                big=vendor/Big differs=vendor start="the branch cs/task1" ;;
            other-line)
                # The line that hides the directory is committed; another,
                # added since, is not, and the dirty-base question comes first.
                _offer_plain_base "$name" Big/ || return 1
                printf '*.log\n' >> "$base_dir/.gitignore" && mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" || return 1
                answers='y\ny\n' ;;
        esac
        printf '300000\t/%s/%s\n' "$name" "$big" >> "$TEST_TMPDIR/du.sizes"
        : > "$TEST_TMPDIR/du.log"
        status=0
        output=$(printf "$answers" | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
        assert_eq "0" "$status" "$case: the feature is created: $output" || return 1
        assert_eq "-sk $base_dir/$big" "$(cat "$TEST_TMPDIR/du.log")" "$case: the directory is measured, so it is big enough to offer" || return 1
        assert_eq "cs does not offer to clone $big/ into features yet: the feature would start from $start, which does not hold $differs as the base has it, so its checkout may not ignore the directory. cs offers the directory at a new feature once the two match." \
            "$(grep -o 'cs does not offer.*' <<< "$output")" "$case: cs says which file differs from where the feature starts" || return 1
        assert_eq "0" "$(grep -cF 'git ignores it' <<< "$output")" "$case: and is not offered: $output" || return 1
        assert_not_exists "$base_dir/.worktreeinclude" "$case: no .worktreeinclude is written" || return 1
        assert_not_exists "$CS_SESSIONS_ROOT/$name@task1/$big/f" "$case: the feature starts without the base's copy of the directory" || return 1
    done
    # A .gitignore git calls clean is the one the feature checks out,
    # whatever line ends git converts on the way in or out: its directory
    # stays in the offer when the file was committed with CRLF line ends
    # under a setting that would now store LF, when it lies with LF line
    # ends where git would now write CRLF, when it was checked out with CRLF
    # line ends, and when a line with an LF end was added to such a file. So
    # does an unchanged one git is told to skip, committed as executable.
    for case in crlf-blob lf-under-true true-set-later crlf-file-input eol-attribute crlf-file-lf-line skipped-executable no-refresh-rewritten no-refresh-skipped split-index intent-to-add; do
        name="off-$case" base_dir="$CS_SESSIONS_ROOT/off-$case" big=Big answers='y\n' clean=1
        case "$case" in
            crlf-blob)
                _offer_plain_base "$name" || return 1
                printf '.cs/\r\n.claude/\r\nBig/\r\n' > "$base_dir/.gitignore" && git -C "$base_dir" commit -q -am crlf \
                    && git -C "$base_dir" config core.autocrlf input || return 1 ;;
            lf-under-true)
                _offer_plain_base "$name" || return 1
                git -C "$base_dir" config core.autocrlf true && printf 'Big/\n' >> "$base_dir/.gitignore" \
                    && git -C "$base_dir" -c core.safecrlf=false commit -q -am lf || return 1 ;;
            true-set-later)
                _offer_plain_base "$name" Big/ || return 1
                git -C "$base_dir" config core.autocrlf true || return 1 ;;
            crlf-file-input)
                _offer_plain_base "$name" Big/ || return 1
                git -C "$base_dir" config core.autocrlf true && rm "$base_dir/.gitignore" && git -C "$base_dir" checkout -q -- .gitignore \
                    && git -C "$base_dir" config core.autocrlf input || return 1
                assert_eq "1" "$(grep -c $'Big/\r$' "$base_dir/.gitignore")" "$case: the file lies with CRLF line ends" || return 1 ;;
            eol-attribute)
                _offer_plain_base "$name" Big/ || return 1
                printf '* text eol=crlf\n' > "$base_dir/.gitattributes" && git -C "$base_dir" add .gitattributes \
                    && git -C "$base_dir" -c core.safecrlf=false commit -q -m attributes || return 1 ;;
            crlf-file-lf-line)
                _offer_plain_base "$name" || return 1
                git -C "$base_dir" config core.autocrlf true && rm "$base_dir/.gitignore" && git -C "$base_dir" checkout -q -- .gitignore \
                    && printf 'Big/\n' >> "$base_dir/.gitignore" && git -C "$base_dir" -c core.safecrlf=false commit -q -am mixed || return 1
                assert_eq "2|1" "$(grep -c $'\r$' "$base_dir/.gitignore")|$(grep -c '^Big/$' "$base_dir/.gitignore")" "$case: the file lies with both line ends" || return 1 ;;
            no-refresh-rewritten)
                # The same bytes in a file made anew, where git diff is told
                # not to refresh the index.
                _offer_plain_base "$name" Big/ || return 1
                git -C "$base_dir" config diff.autoRefreshIndex false && cp "$base_dir/.gitignore" "$base_dir/g.tmp" \
                    && rm "$base_dir/.gitignore" && mv "$base_dir/g.tmp" "$base_dir/.gitignore" || return 1 ;;
            no-refresh-skipped)
                _offer_plain_base "$name" Big/ || return 1
                git -C "$base_dir" config diff.autoRefreshIndex false && git -C "$base_dir" update-index --skip-worktree .gitignore || return 1 ;;
            intent-to-add)
                # The reused branch holds the file; the base has the same
                # bytes, added with intent only, and the dirty-base question
                # comes first.
                _offer_plain_base "$name" || return 1
                mkdir "$base_dir/sub" && printf 't\n' > "$base_dir/sub/t.txt" && git -C "$base_dir" add sub/t.txt && git -C "$base_dir" commit -q -m sub \
                    && git -C "$base_dir" checkout -q -b cs/task1 && printf 'Big/\n' > "$base_dir/sub/.gitignore" \
                    && git -C "$base_dir" add sub/.gitignore && git -C "$base_dir" commit -q -m ignore && git -C "$base_dir" checkout -q - \
                    && printf 'Big/\n' > "$base_dir/sub/.gitignore" && git -C "$base_dir" add -N sub/.gitignore || return 1
                big=sub/Big answers='y\ny\n' clean="" ;;
            split-index)
                _offer_plain_base "$name" Big/ || return 1
                git -C "$base_dir" config core.splitIndex true && git -C "$base_dir" update-index --split-index \
                    && git -C "$base_dir" update-index --skip-worktree .gitignore || return 1 ;;
            skipped-executable)
                _offer_plain_base "$name" Big/ || return 1
                chmod +x "$base_dir/.gitignore" && git -C "$base_dir" update-index --chmod=+x .gitignore && git -C "$base_dir" commit -q -m executable \
                    && git -C "$base_dir" update-index --skip-worktree .gitignore || return 1 ;;
        esac
        mkdir -p "$base_dir/$big" && printf 'f\n' > "$base_dir/$big/f" || return 1
        # Asked without a write of the index, which would bring its record of
        # a file made anew up to date.
        [ -z "$clean" ] || assert_eq "" "$(GIT_OPTIONAL_LOCKS=0 git -C "$base_dir" status --short)" "$case: git calls the base clean" || return 1
        printf '300000\t/%s/%s\n' "$name" "$big" >> "$TEST_TMPDIR/du.sizes"
        shared=$(find "$base_dir/.git" -maxdepth 1 -name 'sharedindex.*' | wc -l | tr -d ' ')
        status=0
        output=$(printf "$answers" | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
        assert_eq "0|1" "$status|$(grep -cF "Add this line to $base_dir/.worktreeinclude?" <<< "$output")" "$case: the directory is offered: $output" || return 1
        assert_eq "f" "$(cat "$CS_SESSIONS_ROOT/$name@task1/$big/f" 2>/dev/null)" "$case: and arrives" || return 1
        assert_eq "$shared" "$(find "$base_dir/.git" -maxdepth 1 -name 'sharedindex.*' | wc -l | tr -d ' ')" "$case: the compare leaves no shared index of its own in the base's .git" || return 1
    done
}

# A create that fails after a yes wrote .worktreeinclude leaves the base
# without the file, as it was before the yes, and says so in one line: the
# reused branch or the base's last commit tracks a file under .cs/local, the
# base commits .cs/local or .cs as a link, or, on a volume that folds case,
# the reused branch tracks the directory under another case. The next
# create at a terminal asks again.
test_import_offer_yes_is_taken_back_when_the_create_fails() {
    local case name bin output status base_dir answers refusal round
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    for case in branch-local head-local local-link branch-link cs-link branch-head case-branch; do
        name="back-$case" base_dir="$CS_SESSIONS_ROOT/back-$case" answers='y\n'
        _offer_plain_base "$name" Big/ || return 1
        case "$case" in
            branch-local)
                git -C "$base_dir" checkout -q -b cs/task1 && printf 'x\n' > "$base_dir/.cs/local/x" \
                    && git -C "$base_dir" add -f .cs/local/x && git -C "$base_dir" commit -q -m held \
                    && git -C "$base_dir" checkout -q - || return 1
                refusal="Error: .cs/local/x is tracked in git (per-actor state must stay local). The branch cs/task1, where the feature starts, holds it, so no feature was created. Stop tracking it on that branch with git rm -r --cached and a commit, then create the feature again." ;;
            head-local)
                printf 'x\n' > "$base_dir/.cs/local/x" && git -C "$base_dir" add -f .cs/local/x && git -C "$base_dir" commit -q -m held \
                    && git -C "$base_dir" rm -q --cached .cs/local/x || return 1
                answers='y\ny\n'
                refusal="Error: .cs/local/x is tracked in git (per-actor state must stay local). The base's last commit, where the feature starts, holds it, so no feature was created. Stop tracking it in the base with git rm -r --cached and a commit, then create the feature again." ;;
            local-link)
                rmdir "$base_dir/.cs/local" && mkdir "$base_dir/payload" && ln -s ../payload "$base_dir/.cs/local" \
                    && printf 'payload/\n' >> "$base_dir/.gitignore" && git -C "$base_dir" add -f .cs/local .gitignore \
                    && git -C "$base_dir" commit -q -m link || return 1
                refusal="Error: .cs/local is a symlink to ../payload (cs state must be a real directory inside the session). The base's last commit, where the feature starts, holds the link, so no feature was created. Replace the link with the directory in the base and commit, then create the feature again." ;;
            branch-link)
                git -C "$base_dir" checkout -q -b cs/task1 && rmdir "$base_dir/.cs/local" && ln -s ../payload "$base_dir/.cs/local" \
                    && git -C "$base_dir" add -f .cs/local && git -C "$base_dir" commit -q -m link \
                    && git -C "$base_dir" checkout -q - && mkdir -p "$base_dir/.cs/local" || return 1
                refusal="Error: .cs/local is a symlink to ../payload (cs state must be a real directory inside the session). The branch cs/task1, where the feature starts, holds the link, so no feature was created. Replace the link with the directory on that branch and commit, then create the feature again." ;;
            branch-head)
                git -C "$base_dir" checkout -q -b cs/task1 && printf 'ref: refs/heads/main\n' > "$base_dir/.cs/local/HEAD" \
                    && git -C "$base_dir" add -f .cs/local/HEAD && git -C "$base_dir" commit -q -m head \
                    && git -C "$base_dir" checkout -q - && mkdir -p "$base_dir/.cs/local" || return 1
                refusal="Error: .cs/local holds HEAD, so git takes it for a repository and would run commands its config names (cs state must be a plain directory inside the session). The branch cs/task1, where the feature starts, holds it, so no feature was created. Delete .cs/local/HEAD on that branch and commit, then create the feature again." ;;
            cs-link)
                mv "$base_dir/.cs" "$base_dir/meta" && ln -s meta "$base_dir/.cs" \
                    && printf 'meta/\n' >> "$base_dir/.gitignore" && git -C "$base_dir" add -f .cs .gitignore \
                    && git -C "$base_dir" commit -q -m link || return 1
                refusal="Error: .cs is a symlink to meta (cs state must be a real directory inside the session). The base's last commit, where the feature starts, holds the link, so no feature was created. Replace the link with the directory in the base and commit, then create the feature again." ;;
            case-branch)
                # Only a volume that folds case puts the branch's big/ where
                # the list's Big/ goes.
                [ -e "$base_dir/README.MD" ] || continue
                git -C "$base_dir" checkout -q -b cs/task1 && mkdir "$base_dir/big" && printf 't\n' > "$base_dir/big/t" \
                    && git -C "$base_dir" add -f big/t && git -C "$base_dir" commit -q -m held \
                    && git -C "$base_dir" checkout -q - || return 1
                refusal="Error: The feature's checkout already has Big/, which .worktreeinclude names, so no feature was created. The branch tracks something there: remove it from the branch, or remove the line, then create the feature again." ;;
        esac
        mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" || return 1
        printf '300000\t/%s/Big\n' "$name" >> "$TEST_TMPDIR/du.sizes"
        for round in first next; do
            status=0
            output=$(printf "$answers" | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
            assert_eq "1|1" "$status|$(grep -cF "Add this line to $base_dir/.worktreeinclude?" <<< "$output")" "$case, $round create: cs asks, and the create fails: $output" || return 1
            assert_eq "$refusal" "$(grep -o 'Error: .*' <<< "$output")" "$case, $round create: the refusal names no checkout cs removed" || return 1
            assert_eq "cs removed $base_dir/.worktreeinclude, which it wrote at your yes, as no feature was created. cs asks again at the next new feature; where the refusal above says to remove a line, answer n there." \
                "$(grep -o 'cs removed .*' <<< "$output")" "$case, $round create: cs says the file is gone again: $output" || return 1
            [ ! -e "$base_dir/.worktreeinclude" ] && [ ! -L "$base_dir/.worktreeinclude" ] \
                || { echo "  FAIL: $case, $round create: .worktreeinclude is still there"; return 1; }
            assert_not_exists "$CS_SESSIONS_ROOT/$name@task1" "$case, $round create: no feature is left" || return 1
        done
    done
}

# An interrupt during the create that follows a yes takes the file back as a
# failed create does, and cs ends with the signal's status: a post-checkout
# hook holds the create open while the interrupt reaches cs and all it runs,
# as Ctrl-C does. The create first takes back the feature folder, the branch
# and the worktree it made, so the line that says no feature was created is
# true.
test_import_offer_yes_is_taken_back_when_the_create_is_interrupted() {
    local name=back-signal bin output status base_dir ready block
    base_dir="$CS_SESSIONS_ROOT/$name" ready="$TEST_TMPDIR/hook-ready" block="$TEST_TMPDIR/hook-block"
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    _offer_plain_base "$name" Big/ || return 1
    mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" && mkfifo "$ready" "$block" || return 1
    printf '300000\t/%s/Big\n' "$name" >> "$TEST_TMPDIR/du.sizes"
    printf '#!/bin/sh\necho reached > "%s"\nexec cat "%s"\n' "$ready" "$block" > "$base_dir/.git/hooks/post-checkout" \
        && chmod +x "$base_dir/.git/hooks/post-checkout" && printf 'y\n' > "$TEST_TMPDIR/answers" || return 1
    # Job control gives cs a process group of its own to interrupt. perl
    # puts INT back to its default before it runs cs: run_all.sh starts each
    # suite in the background, where INT is ignored, and bash cannot trap a
    # signal it started out ignoring. The hook's word is read through a
    # descriptor open both ways, so neither end waits on the other, for a
    # minute at most.
    status=$(
        set -m
        exec 9<> "$ready"
        PATH="$bin:$PATH" CS_ASSUME_TTY=1 perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or exit 127' -- "$CS_BIN" "$name@task1" \
            < "$TEST_TMPDIR/answers" > "$TEST_TMPDIR/signal.out" 2>&1 &
        if ! IFS= read -r -t 60 -u 9 output; then
            kill -TERM -- "-$!" 2> /dev/null
            wait "$!" 2> /dev/null
            echo "hook not reached"
            exit 0
        fi
        kill -INT -- "-$!"
        wait "$!" 2> /dev/null
        echo "$?"
    )
    output=$(cat "$TEST_TMPDIR/signal.out")
    assert_eq "130" "$status" "cs ends with the interrupt's status: $output" || return 1
    assert_eq "1" "$(grep -cF "Add this line to $base_dir/.worktreeinclude?" <<< "$output")" "having asked: $output" || return 1
    assert_eq "cs removed $base_dir/.worktreeinclude, which it wrote at your yes, as no feature was created. cs asks again at the next new feature; where the refusal above says to remove a line, answer n there." \
        "$(grep -o 'cs removed .*' <<< "$output")" "cs says the file is gone again: $output" || return 1
    [ ! -e "$base_dir/.worktreeinclude" ] && [ ! -L "$base_dir/.worktreeinclude" ] \
        || { echo "  FAIL: .worktreeinclude is still there after the interrupt"; return 1; }
    assert_not_exists "$CS_SESSIONS_ROOT/$name@task1" "the interrupt leaves no feature folder: $output" || return 1
    assert_eq "" "$(git -C "$base_dir" branch --list cs/task1)" "nor the branch the create made" || return 1
    assert_eq "1" "$(git -C "$base_dir" worktree list --porcelain | grep -c '^worktree ')" "and git knows no worktree but the base" || return 1
}

# A create after a yes whose rollback cannot remove all that it made leaves
# the file the yes wrote, and says so rather than that no feature was
# created: git worktree add fails in the base's post-checkout hook after it
# made the folder and the branch, and git refuses to remove the half-made
# feature.
test_import_offer_yes_is_left_when_the_rollback_leaves_part_of_the_feature() {
    local name=left-half bin refuse="$TEST_TMPDIR/refuse-remove-bin" real_git output status=0 base_dir
    base_dir="$CS_SESSIONS_ROOT/$name"
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    real_git=$(command -v git) || { echo "  FAIL: no git on PATH"; return 1; }
    mkdir -p "$refuse" || return 1
    printf '#!/bin/sh\ncase " $* " in *" worktree remove "*) echo "fatal: the test refuses the removal" >&2; exit 1 ;; esac\nexec "%s" "$@"\n' "$real_git" > "$refuse/git" \
        && chmod +x "$refuse/git" || return 1
    _offer_plain_base "$name" Big/ || return 1
    mkdir -p "$base_dir/Big" && printf 'f\n' > "$base_dir/Big/f" || return 1
    printf '300000\t/%s/Big\n' "$name" >> "$TEST_TMPDIR/du.sizes"
    printf '#!/bin/sh\nexit 1\n' > "$base_dir/.git/hooks/post-checkout" && chmod +x "$base_dir/.git/hooks/post-checkout" || return 1
    output=$(printf 'y\n' | PATH="$refuse:$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
    assert_eq "1|1" "$status|$(grep -cF "Add this line to $base_dir/.worktreeinclude?" <<< "$output")" "cs asks, and the create fails: $output" || return 1
    assert_exists "$CS_SESSIONS_ROOT/$name@task1" "the half-made feature is still there: $output" || return 1
    assert_eq "" "$(grep -o 'cs removed .*' <<< "$output")" "cs does not say that no feature was created: $output" || return 1
    assert_eq "cs leaves $base_dir/.worktreeinclude, which it wrote at your yes, as part of the half-made feature is still there; remove the file too, or the next new feature gets the directories it names." \
        "$(grep -o 'cs leaves .*' <<< "$output")" "cs says it leaves the file: $output" || return 1
    assert_exists "$base_dir/.worktreeinclude" "the file the yes wrote is still there" || return 1
}

# A directory cs measures and cannot offer is recorded in the base's
# .cs/local with what keeps it from the offer, and is not measured again
# while that holds: a nested repository's .git, a link that leads out of the
# base, a directory du cannot read, and a .gitignore the commit the feature
# starts from does not hold. cs says why once. When what kept one out is
# gone, cs measures it again and offers it.
test_import_offer_measures_once_what_it_cannot_offer() {
    local name=off-once bin output status=0 base_dir record recorded
    base_dir="$CS_SESSIONS_ROOT/$name" record="$CS_SESSIONS_ROOT/$name/.cs/local/worktree-imports-not-offered"
    bin=$(_offer_du_bin) || { echo "  FAIL: could not stage du"; return 1; }
    _offer_base "$name" || return 1
    _offer_sizes "$name"
    mkdir -p "$base_dir/locked/in" && chmod 000 "$base_dir/locked/in" && printf 'locked/\n' >> "$base_dir/.git/info/exclude" || return 1
    # Names no line of .worktreeinclude can name as a root are never measured.
    mkdir -p "$base_dir/big-star*" "$base_dir/big-[br]" && printf 'f\n' > "$base_dir/big-star*/f" && printf 'f\n' > "$base_dir/big-[br]/f" \
        && printf 'big-*/\n' >> "$base_dir/.git/info/exclude" || return 1
    printf '5242880\t/%s/%s\n' "$name" 'big-star*' "$name" 'big-[br]' >> "$TEST_TMPDIR/du.sizes"
    recorded="$(printf '%s\t%s\t%s\n' link linkout linkout/out unreadable locked locked/in start pend/big pend/.gitignore repository vendor vendor/lib/.git)"
    output=$(printf 'n\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task1" 2>&1) || status=$?
    chmod 755 "$base_dir/locked/in"
    assert_eq "0" "$status" "the feature is created: $output" || return 1
    assert_eq "$recorded" "$(cat "$record" 2>/dev/null)" "each directory cs measured and cannot offer is recorded with what keeps it out" || return 1
    assert_eq "" "$(grep -F '/big-' "$TEST_TMPDIR/du.log")" "a directory whose name holds a glob character is not measured" || return 1
    assert_eq "cs could not measure $base_dir/locked, so it does not offer to clone it into features:" \
        "$(grep -F 'could not measure' <<< "$output")" "cs names the directory du cannot read" || return 1
    assert_eq "1" "$(grep -c 'cs does not offer to clone pend/big/' <<< "$output")" "and the one the feature would not ignore" || return 1
    chmod 000 "$base_dir/locked/in"
    : > "$TEST_TMPDIR/du.log"
    status=0
    output=$(printf 'n\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task2" 2>&1) || status=$?
    chmod 755 "$base_dir/locked/in"
    assert_eq "0" "$status" "the next feature is created: $output" || return 1
    assert_eq "-sk $base_dir/other/Library
-sk $base_dir/small" "$(cat "$TEST_TMPDIR/du.log")" "the next create measures only the directories under the limit, which may have grown" || return 1
    assert_eq "0" "$(grep -cE 'could not measure|does not offer|git ignores it' <<< "$output")" "and says nothing again: $output" || return 1
    assert_eq "$recorded" "$(cat "$record" 2>/dev/null)" "the record stays as it was" || return 1
    # What kept each out is gone.
    rm "$base_dir/linkout/out" && rm -rf "$base_dir/vendor/lib/.git" \
        && git -C "$base_dir" add pend/.gitignore && git -C "$base_dir" commit -q -m pend || return 1
    printf '5242880\t/%s/locked\n' "$name" >> "$TEST_TMPDIR/du.sizes"
    status=0
    output=$(printf 'n\n' | PATH="$bin:$PATH" CS_ASSUME_TTY=1 "$CS_BIN" "$name@task3" 2>&1) || status=$?
    assert_eq "0" "$status" "a later feature is created: $output" || return 1
    assert_eq "    linkout/ is 5.0 GB and git ignores it: the line /linkout/ in .worktreeinclude would
    locked/ is 5.0 GB and git ignores it: the line /locked/ in .worktreeinclude would
    pend/big/ is 5.0 GB and git ignores it: the line /pend/big/ in .worktreeinclude would
    vendor/ is 5.0 GB and git ignores it: the line /vendor/ in .worktreeinclude would" \
        "$(grep -F 'and git ignores it' <<< "$output" | sed 's/ would .*/ would/')" "each is measured again and offered: $output" || return 1
    assert_not_exists "$record" "and none is left in the record" || return 1
    assert_eq "cache
spikes/night-look/Library
untr/deep/Library
linkout
locked
pend/big
vendor" "$(cat "$base_dir/.cs/local/worktree-imports-declined" 2>/dev/null)" "the no records them as declined" || return 1
}

run_test test_import_root_arrives_whole_and_private
run_test test_import_root_arrives_whole_with_gnu_cp
run_test test_import_root_refusals_come_before_the_worktree_exists
run_test test_import_root_link_into_the_repository_is_copied
run_test test_import_root_lines_that_do_not_qualify_keep_the_file_by_file_copy
run_test test_import_root_line_with_trailing_spaces_is_read_as_git_reads_it
run_test test_import_root_needs_a_file_for_what_its_tools_say
run_test test_worktreeinclude_list_refuses_when_perl_fails
run_test test_import_root_survives_a_locale_perl_warns_about
run_test test_import_root_copy_checks_the_room_it_leaves
run_test test_import_root_holding_another_volume_is_copied_after_the_room_check
run_test test_import_root_volumes_are_read_where_links_lead
run_test test_import_root_failure_after_the_add_removes_the_feature
run_test test_import_root_retire_compares_only_what_changed_since_the_clone
run_test test_import_root_changed_names_in_decomposed_form_are_compared
run_test test_import_root_locked_file_is_unlocked_before_the_removal
run_test test_import_root_locked_metadata
run_test test_import_root_compressed_with_lock
run_test test_import_root_replay_normal_form
run_test test_import_root_replay_ambiguous_names
run_test test_import_root_replay_walks_copy
run_test test_import_root_record_the_feature_can_write_decides_nothing
run_test test_import_root_with_a_directory_its_owner_cannot_write
run_test test_import_root_remove_lists_only_what_changed_and_removes_locked_directories
run_test test_import_offer_yes_writes_the_lines_and_clones_the_directories
run_test test_import_offer_no_is_remembered_and_measures_nothing_again
run_test test_import_offer_without_a_person_names_each_directory_once
run_test test_import_offer_writes_through_no_link
run_test test_import_offer_asks_nothing_of_a_base_cs_refuses
run_test test_import_offer_yes_is_taken_back_when_the_create_fails
run_test test_import_offer_yes_is_taken_back_when_the_create_is_interrupted
run_test test_import_offer_yes_is_left_when_the_rollback_leaves_part_of_the_feature
run_test test_import_offer_leaves_out_what_the_feature_would_not_ignore
run_test test_import_offer_measures_once_what_it_cannot_offer

report_results
