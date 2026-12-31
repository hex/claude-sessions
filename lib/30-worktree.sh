# ABOUTME: Parallel feature worktrees: name parsing, bootstrap, create, merge, and record fusion.
# ABOUTME: Backs 'cs <base>@<feature>' and the finish skill's integrate and retire entries.

cs_split_worktree_name() {
    local name="$1"
    case "$name" in
        *@*) ;;
        *) return 1 ;;
    esac
    CS_WT_BASE="${name%%@*}"
    CS_WT_TASK="${name#*@}"
    if [ -z "$CS_WT_BASE" ]; then
        error "Session name cannot be empty before '@' (expected <base>@<feature>)"
    fi
    validate_session_name "$CS_WT_BASE"
    case "$CS_WT_TASK" in
        .*) error "Worktree feature name cannot start with a dot" ;;
    esac
    _feature_name_ok "$CS_WT_TASK" \
        || error "Worktree feature name must contain only alphanumeric characters, hyphens, underscores, and dots"
    return 0
}

# Whether <task> is a feature name cs accepts: alphanumerics, hyphens,
# underscores and dots, never a leading dot. The feature half names the branch
# cs/<feature>, and git refuses a ref component that starts with a dot; the
# record fuse names a directory in the base's .cs after it.
_feature_name_ok() {  # task
    case "$1" in
        .*|'') return 1 ;;
    esac
    [[ "$1" =~ ^[a-zA-Z0-9._-]+$ ]]
}

# Create the .cs/ skeleton inside a worktree whose repo does not track .cs/
# (ignored mode). Leaves the checkout's CLAUDE.md alone — in these repos it
# is the project's own tracked file.
bootstrap_worktree_meta() {
    local wt_dir="$1" base_name="$2" task="$3" base_dir="$4"
    mkdir -p "$wt_dir/.cs"/{local,memory}
    _copy_base_context "$base_dir/.cs" "$wt_dir/.cs"
    _write_session_readme_head "$wt_dir/.cs/README.md" "$base_name@$task" "[worktree]" "[\"$base_name@$task\"]"
    cat >> "$wt_dir/.cs/README.md" << EOF
Feature worktree of session '$base_name' on branch cs/$task.

## Objective

[Describe this feature]
EOF
    _record_inherited "$wt_dir/.cs" README.md
    cat > "$wt_dir/.cs/local/session.log" << EOF
Claude Code Session Log
Session: $base_name@$task
Started: $(date '+%Y-%m-%d %H:%M:%S')

================================================================================

EOF
    ensure_narrative_file "$wt_dir"
}

# Give an ignored-mode feature the base's context, which git cannot carry:
# the memory topics, the MEMORY.md index, plans/ and summary.md. Never a
# narrative (the feature keeps its own and fusion appends it back), .cs/local,
# a lock or the timeline. A symlink is skipped, not followed: it would copy
# whatever it points at into the feature. plans/ is copied file by file for
# the same reason, so a link inside it (to another session's plans, say) stays
# behind; only regular files come over. A failed copy warns and the create
# goes on; the feature only starts with less context.
# Each file copied is recorded (_record_inherited), so the fuse can tell a
# file the feature edited from the copy it was handed.
_copy_base_context() {  # base_meta wt_meta
    local src="$1" dst="$2" f name
    for f in "$src"/memory/*.md; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        name="${f##*/}"
        case "$name" in narrative.*.md|narrative.md) continue ;; esac
        if ! cp "$f" "$dst/memory/$name"; then
            warn "could not copy memory/$name from the base"
            continue
        fi
        _record_inherited "$dst" "memory/$name"
    done
    if [ -d "$src/plans" ] && [ ! -L "$src/plans" ]; then
        local rel parent
        mkdir -p "$dst/plans" || warn "could not create plans/ in the feature"
        # find -P (the default) never descends a linked dir, and -type f
        # leaves out links and specials.
        (cd -- "$src/plans" && find . -type f -print0) | while IFS= read -r -d '' rel; do
            rel="${rel#./}"
            # Parameter expansion, not dirname: a "-sub" component reads as an
            # option to it, and $( ) drops a trailing newline from a name.
            parent=.
            case "$rel" in */*) parent="${rel%/*}" ;; esac
            if { mkdir -p "$dst/plans/$parent" && cp "$src/plans/$rel" "$dst/plans/$rel"; }; then
                _record_inherited "$dst" "plans/$rel"
            else
                warn "could not copy plans/$rel from the base"
            fi
        done || warn "could not list plans/ in the base"
    fi
    if [ -f "$src/summary.md" ] && [ ! -L "$src/summary.md" ]; then
        if cp "$src/summary.md" "$dst/summary.md"; then
            _record_inherited "$dst" summary.md
        else
            warn "could not copy summary.md from the base"
        fi
    fi
    return 0
}

# Where a feature's .cs keeps the record of one file the create put there,
# for a path relative to .cs: a top-level memory topic at
# local/inherited-topics/<name>, any other file at local/inherited/<path>. Sets
# _CS_INHERITED_RECORD rather than printing it, since $( ) would drop a
# trailing newline from a name.
_inherited_record_path() {  # meta rel
    local LC_ALL=C
    case "$2" in
        memory/*/*) _CS_INHERITED_RECORD="$1/local/inherited/$2" ;;
        memory/*) _CS_INHERITED_RECORD="$1/local/inherited-topics/${2#memory/}" ;;
        *) _CS_INHERITED_RECORD="$1/local/inherited/$2" ;;
    esac
}

# Record a file the create just put in a feature's .cs, a copy of the base's
# or one cs wrote, as its "<cksum> <bytes>". One record file per file: the
# file system keeps any name whole, and nothing has to parse one. A record
# that cannot be written warns and the create goes on; the fuse then takes the
# file for one the feature wrote, which refuses rather than overwrites.
_record_inherited() {  # meta rel
    local sum
    _inherited_record_path "$1" "$2"
    sum=$(cksum < "$1/$2") \
        && mkdir -p "${_CS_INHERITED_RECORD%/*}" \
        && printf '%s\n' "$sum" > "$_CS_INHERITED_RECORD" \
        || warn "could not record $2 as inherited from the base"
    return 0
}

# True when a checkout has uncommitted changes to tracked files outside .cs
# (staged or unstaged). The conversation and its hooks write the session
# records under .cs and leave them uncommitted, so a change there is no
# sign of project work left unfinished. Untracked files are a separate
# question with per-site messages.
_project_tree_is_dirty() {
    ! git -C "$1" diff --quiet -- . ':(exclude).cs' 2>/dev/null \
        || ! git -C "$1" diff --cached --quiet -- . ':(exclude).cs' 2>/dev/null
}

# The files of a base checkout a landing would overwrite, given a file that
# lists every path the landing changes, one per line, and the commit it
# lands: "untracked <path>" for one git does not track there, "changed <path>"
# for a tracked one with uncommitted changes, staged or not, and "carried
# <path>" for such a one whose uncommitted lines the landing sets aside and
# puts back (_landing_carries). git merge --ff-only refuses over any, and the
# landing would report that as the base having moved. Fails when git cannot
# list the base's files.
_landing_overwrites() {  # base_dir touched_file landed
    [ -s "$2" ] || return 0
    local untracked changed path
    untracked=$(git -C "$1" ls-files --others --exclude-standard) || return 1
    changed=$(git -C "$1" diff --name-only HEAD) || return 1
    [ -z "$untracked" ] || printf '%s\n' "$untracked" | { grep -Fxf "$2" || [ $? -eq 1 ]; } | sed 's/^/untracked /'
    [ -z "$changed" ] || printf '%s\n' "$changed" | { grep -Fxf "$2" || [ $? -eq 1 ]; } | while IFS= read -r path; do
        if _landing_carries "$1" "$path" "$3"; then
            printf 'carried %s\n' "$path"
        else
            printf 'changed %s\n' "$path"
        fi
    done
}

# Whether a landing of <landed> can carry what a base left uncommitted in
# <path> where it would otherwise overwrite it: the path is the base's
# timeline or one of its narratives, a plain file there and in <landed>, and
# it still opens with every byte the base's last commit holds, so what
# follows is lines to put back after the landing's.
_landing_carries() {  # base_dir path landed
    local rel="${2#.cs/}"
    [ "$2" != "$rel" ] && [ "$(_tracked_record_kind "$rel")" = log ] || return 1
    [ -f "$1/$2" ] && [ ! -L "$1/$2" ] || return 1
    case "$(git -C "$1" ls-tree "$3" -- "$2" 2>/dev/null)" in
        "100644 blob "*|"100755 blob "*) ;;
        *) return 1 ;;
    esac
    _head_blob_is_prefix "$1" "$rel"
}

# The paths a landing of <branch> into a base can change, one per line: those
# the branch changed since it forked from the base that still differ from the
# base's HEAD. None once the branch's content is in the base, however it
# landed, and none for a branch that shares no commit with the base.
_predicted_landing_paths() {  # base_dir branch
    local fork
    fork=$(git -C "$1" merge-base HEAD "$2" 2>/dev/null) || return 0
    { git -C "$1" diff --name-only "$fork" "$2" && git -C "$1" diff --name-only HEAD "$2"; } \
        | env LC_ALL=C sort | uniq -d
}

# The paths a landing of <branch> leaves in a base as the branch's last
# commit holds them, one per line: those it changes (_predicted_landing_paths)
# that the base has not committed to since the branch forked, so the landing
# merges nothing into them.
_landing_delivers() {  # base_dir branch
    local fork changes held
    fork=$(git -C "$1" merge-base HEAD "$2" 2>/dev/null) || return 0
    changes=$(_predicted_landing_paths "$1" "$2") || return 1
    [ -n "$changes" ] || return 0
    held=$(git -C "$1" diff --name-only "$fork" HEAD) || return 1
    if [ -z "$held" ]; then
        printf '%s\n' "$changes"
    else
        printf '%s\n' "$changes" | { grep -Fxv -f <(printf '%s\n' "$held") || [ $? -eq 1 ]; }
    fi
}

# The names `git ls-files -z` prints, read on stdin, one per line. A name may
# hold any byte, so a backslash in one is written "\\" and a newline "\n":
# each line stands for exactly one name, and printf's %b gives the name back.
# Names are bytes, whatever the locale. Fails without perl, as the session
# lock does.
_names_as_lines() {
    perl -0 -ne 'BEGIN { binmode STDIN; binmode STDOUT }
                 chomp; s/\\/\\\\/g; s/\n/\\n/g; print "$_\n"'
}

# The awk function printable(name): the name as a message prints it, each
# control character in it (a newline, an escape, a carriage return, or a C1
# control, U+0080 to U+009F, which a terminal may obey as an escape) as one
# "?", so no name can break a line or drive the terminal, and each character
# that flips the direction of the text after it (U+202A to U+202E, U+2066 to
# U+2069, U+200E, U+200F, U+061C) or takes no room (U+200B to U+200D,
# U+2060, U+FEFF) as one "?", so no name can read as another file's. Every
# other character, an accent or a space, prints as itself, as does a byte
# that starts none of those. Run under LC_ALL=C: names are bytes whatever
# the locale, and each character past ASCII is matched by its whole UTF-8
# sequence. _printable_name and _untracked_listing_format both print names
# with it. With _CS_PLAIN_NAMES set, as a staged retire sets it, since the
# base's Stop relays its output to Claude as it is written, every byte
# _cs_plain_name does not keep prints as "_" too, spaces included, so no name
# reads as a sentence.
_CS_PRINTABLE_AWK='
function printable(name) {
    gsub(/[[:cntrl:]]/, "?", name)
    gsub(/\302[\200-\237]|\342\200[\213-\217\252-\256]|\342\201[\240\246-\251]|\330\234|\357\273\277/, "?", name)
    if (ENVIRON["_CS_PLAIN_NAMES"] != "") gsub(/[^A-Za-z0-9._\/@-]/, "_", name)
    return name
}'

# A name as a message prints it (printable in _CS_PRINTABLE_AWK). The name
# goes to awk on stdin, so its length has no limit; awk reads it as lines,
# and each newline between them prints as "?", as printable prints it.
_printable_name() {  # name
    printf '%s\n' "$1" | env LC_ALL=C awk "$_CS_PRINTABLE_AWK"'
        { out = out (NR > 1 ? printable("?") : "") printable($0) }
        END { printf "%s", out }'
}

# Tracked files marked skip-worktree or assume-unchanged whose working copy
# differs from the index, one per line, each path as a message prints it
# (_printable_name): git diff hides these edits and git
# keeps no copy of them, so removing a worktree destroys them. Checked on a
# worktree about to be removed only; in a base the flags usually mark local
# config the user means to keep uncommitted. A link counts by its target, as
# git stores it, and a link where the index has a file (or the reverse) is an
# edit. A file the flag leaves absent (sparse checkout) holds no edit. An
# initialised submodule keeps an index of its own: its hidden edits are listed
# too, at any depth, each path prefixed with <prefix>, the submodule's path.
# Fails when git cannot list an index, never answering "none" on a listing it
# did not get.
_hidden_tracked_edits() {  # checkout_dir [prefix]
    local entry tag mode oid path now target flagged
    # Each entry reads "<tag> <mode> <oid> <stage>\t<path>". Only a flagged
    # entry (tag S or lowercase) or a submodule (mode 160000) is read here:
    # the index of a large checkout holds tens of thousands of entries, and a
    # bash read of each is what makes `cs <base> -features` slow. perl keeps
    # the NUL that ends each record. Fails without perl, as the session lock
    # does; a listing that fails here is never read as "none".
    flagged=$(mktemp "${TMPDIR:-/tmp}/cs-hidden.XXXXXX") || return 1
    if ! git -C "$1" ls-files -v -s -z 2>/dev/null \
            | perl -0 -ne 'BEGIN { binmode STDIN; binmode STDOUT } print if /^(?:S|[a-z]) |^. 160000 /' > "$flagged"; then
        rm -f "$flagged"
        return 1
    fi
    while IFS= read -r -d '' entry; do
        _cs_split_first "$entry" " " tag entry
        _cs_split_first "$entry" " " mode entry
        _cs_split_first "$entry" " " oid entry
        _cs_split_first "$entry" $'\t' entry path
        if [ "$mode" = 160000 ]; then
            [ -e "$1/$path/.git" ] || continue
            _hidden_tracked_edits "$1/$path" "${2:-}$(_printable_name "$path")/" || { rm -f "$flagged"; return 1; }
            continue
        fi
        case "$tag" in S|[[:lower:]]) ;; *) continue ;; esac
        if [ -L "$1/$path" ]; then
            if [ "$mode" = 120000 ]; then
                target=$(readlink -n "$1/$path" && printf x) || target=""
                now=$(printf '%s' "${target%x}" | git -C "$1" hash-object --stdin 2>/dev/null) || now=""
            else
                now=""
            fi
        elif [ -f "$1/$path" ]; then
            if [ "$mode" != 120000 ]; then
                now=$(git -C "$1" hash-object -- "$path" 2>/dev/null) || now=""
            else
                now=""
            fi
        else
            continue
        fi
        [ "$now" = "$oid" ] || printf '%s%s\n' "${2:-}" "$(_printable_name "$path")"
    done < "$flagged"
    rm -f "$flagged"
    return 0
}

# The paths of a worktree given one per line on stdin, without cs's own
# bookkeeping. cs writes it into every worktree — .cs/local, the session
# locks, the settings and protocol files — and none of it is the user's to
# commit; the removal passes --force precisely because these are expected. In
# ignored mode the whole .cs tree is left to _fuse_conflicts, which knows what
# the record fuse carries. In tracked mode git carries .cs, so any other
# untracked file there is at risk like one anywhere else. Finder's .DS_Store
# is no one's work either, as cs -rm also treats it.
_without_cs_bookkeeping() {  # wt_dir
    local -a cs_own=(-e '^\.cs/')
    if [ "$(_read_local_state "$1/.cs/local/state" cs_mode)" != "ignored" ]; then
        cs_own=(-e '^\.cs/local/' -e '^\.cs/session\.lock$' -e '^\.cs/session\.mutex\.lock$'
                -e '^\.cs/\.narrative-reminder-cooldown$')
    fi
    # The protocol file is cs's only while it carries cs's sentinel; one
    # without it is the user's own (ensure_session_claude_md draws the same line).
    if grep -qF '<!-- cs:session-protocol -->' "$1/CLAUDE.local.md" 2>/dev/null; then
        cs_own+=(-e '^CLAUDE\.local\.md$')
    fi
    env LC_ALL=C grep -v "${cs_own[@]}" -e '^\.claude/settings\.local\.json$' \
        -e '^\.DS_Store$' -e '/\.DS_Store$' \
        || [ $? -eq 1 ]
}

# Paths in a worktree's own checkout that git does not track, one per line
# (_names_as_lines), without cs's own bookkeeping: with --ignored the paths
# git ignores, else the untracked ones it does not. git lists nothing inside
# a submodule; _submodule_others does.
_worktree_others() {  # wt_dir [--ignored]
    # -z, then one name per line (_names_as_lines): without -z git quotes any
    # name holding a newline or a non-ASCII byte, and the quote in front
    # hides cs's own files from the patterns of _without_cs_bookkeeping. A
    # listing that fails is a failure, never an empty list: the caller would
    # remove the worktree on it.
    local listing
    listing=$(git -C "$1" ls-files -z --others ${2:+"$2"} --exclude-standard 2>/dev/null \
              | _names_as_lines) || return 1
    [ -n "$listing" ] || return 0
    printf '%s\n' "$listing" | _without_cs_bookkeeping "$1"
}

# The path from <dir> of each entry under it that is not a folder, as
# ./<path>, each ended by a NUL. Fails when cd or find does.
_files_in_folder() {  # dir
    (cd -- "$1" && find . ! -type d -print0)
}

# The untracked and ignored files inside every initialised submodule of a
# checkout, at any depth, one per line (_names_as_lines), each path prefixed
# with <prefix> and its submodule's path. git ls-files never lists the files
# inside a submodule: it is a checkout of its own, and removing the worktree
# removes it with them. A submodule the checkout never populated is an empty
# directory to git, which lists nothing inside it either, so every file
# there is listed. Fails when any listing fails.
_submodule_others() {  # checkout_dir prefix
    local entry sub at listing line gitlinks
    # A gitlink's index entry reads "160000 <oid> <stage>\t<path>"; one with a
    # .git inside is initialised. Only gitlinks are read here (perl keeps the
    # NUL that ends each record): a bash read of every entry of a large index
    # is what makes `cs <base> -features` slow. A listing that fails is never
    # read as "none".
    gitlinks=$(mktemp "${TMPDIR:-/tmp}/cs-gitlinks.XXXXXX") || return 1
    if ! git -C "$1" ls-files -s -z 2>/dev/null \
            | perl -0 -ne 'BEGIN { binmode STDIN; binmode STDOUT } print if /^160000 /' > "$gitlinks"; then
        rm -f "$gitlinks"
        return 1
    fi
    while IFS= read -r -d '' entry; do
        _cs_split_first "$entry" $'\t' entry sub
        if [ ! -e "$1/$sub/.git" ]; then
            [ -d "$1/$sub" ] && [ ! -L "$1/$sub" ] || continue
            at=$(printf '%s\0' "$sub" | _names_as_lines) || { rm -f "$gitlinks"; return 1; }
            listing=$(_retire_plain_stderr "find said" _files_in_folder "$1/$sub" | _names_as_lines) || { rm -f "$gitlinks"; return 1; }
            if [ -n "$listing" ]; then
                while IFS= read -r line; do
                    printf '%s%s/%s\n' "$2" "$at" "${line#./}"
                done <<< "$listing"
            fi
            continue
        fi
        at=$(printf '%s\0' "$sub" | _names_as_lines) || { rm -f "$gitlinks"; return 1; }
        listing=$({ git -C "$1/$sub" ls-files -z --others --exclude-standard \
                    && git -C "$1/$sub" ls-files -z --others --ignored --exclude-standard; } 2>/dev/null \
                  | _names_as_lines) || { rm -f "$gitlinks"; return 1; }
        if [ -n "$listing" ]; then
            while IFS= read -r line; do
                printf '%s%s/%s\n' "$2" "$at" "$line"
            done <<< "$listing"
        fi
        _submodule_others "$1/$sub" "$2$at/" || { rm -f "$gitlinks"; return 1; }
    done < "$gitlinks"
    rm -f "$gitlinks"
    return 0
}

# The path of every submodule of a checkout, at any depth, populated or not,
# one per line (_names_as_lines) with "/" after it and <prefix> before it:
# git ls-files --recurse-submodules leaves out one that holds no file, and a
# listing must never collapse it or a directory above it. Fails when git
# cannot list an index.
_submodule_dirs() {  # checkout_dir prefix
    local entry sub at
    git -C "$1" ls-files -s -z > /dev/null 2>&1 || return 1
    while IFS= read -r -d '' entry; do
        case "$entry" in 160000\ *) ;; *) continue ;; esac
        _cs_split_first "$entry" $'\t' entry sub
        at=$(printf '%s\0' "$sub" | _names_as_lines) || return 1
        printf '%s%s/\n' "$2" "$at"
        [ -e "$1/$sub/.git" ] || continue
        _submodule_dirs "$1/$sub" "$2$at/" || return 1
    done < <(git -C "$1" ls-files -s -z 2>/dev/null)
    return 0
}

# Files in a worktree that removal would destroy and the retire refuses over,
# one per line (_names_as_lines), without cs's own bookkeeping: the untracked
# files git does not ignore, work the user has not committed, and every
# untracked or ignored file inside an initialised submodule, and every file
# inside a submodule directory the worktree never populated. The ignored
# files of the worktree's own checkout are not among them: the retire trashes
# those or deletes them with the worktree (_retire_trash_ignored_work). The
# one exception is a root CLAUDE.local.md of the user's own: cs's exclude is
# what ignores that name, not a choice of theirs, so it is at risk whether
# git ignores it or not. Nothing under .cs is among them either: the record
# fuse carries a feature's session records into the base whether or not git
# tracks .cs, and names the ones it cannot (_fuse_conflicts,
# _tracked_record_refusals).
# The merge gate and the readiness screen MUST read from this one definition;
# when they disagreed, a worktree predating the cs exclude reported blocked on a
# merge that would have gone straight through.
_worktree_untracked_at_risk() {  # wt_dir
    local listing more
    listing=$(git -C "$1" ls-files -z --others --exclude-standard 2>/dev/null \
              | _names_as_lines) || return 1
    more=$(git -C "$1" ls-files -z --others --ignored --exclude-standard -- CLAUDE.local.md 2>/dev/null \
           | _names_as_lines) || return 1
    [ -z "$more" ] || listing="${listing:+$listing$'\n'}$more"
    more=$(_submodule_others "$1" "") || return 1
    [ -z "$more" ] || listing="${listing:+$listing$'\n'}$more"
    [ -n "$listing" ] || return 0
    printf '%s\n' "$listing" | _without_cs_bookkeeping "$1" \
        | { env LC_ALL=C grep -v '^\.cs/' || [ $? -eq 1 ]; }
}

# Directory names whose contents a build, an install or a test run writes
# again: an ignored file under one of these, at any depth, goes with a retired
# worktree. Every other ignored file goes to the system trash instead.
CS_REGENERABLE_DIRS=(
    node_modules .svelte-kit .next .nuxt .output .turbo .parcel-cache .vite .astro .angular
    coverage .nyc_output htmlcov
    __pycache__ .pytest_cache .mypy_cache .ruff_cache .tox .venv venv .hypothesis
    target .gradle .dart_tool .direnv
    test-results playwright-report
)

# Bytes of paths one call of the trash command gets. The system refuses to
# run a command line longer than its limit (1 MiB on macOS, 2 MiB on Linux,
# the environment and a pointer per argument included), so a long list goes
# over several calls. 128 KiB is the size GNU xargs builds by default: an
# eighth of the smaller limit, which leaves the rest to the environment.
CS_TRASH_CALL_BYTES=131072

# The paths given one per line on stdin that lie under a regenerable
# directory (keep=regenerable) or that do not (keep=other). A path's last
# component is its own name, so only the directories above it count.
_regenerable_filter() {  # regenerable|other
    env LC_ALL=C awk -F/ -v keep="$1" -v names="${CS_REGENERABLE_DIRS[*]}" '
        BEGIN { n = split(names, list, " "); for (i = 1; i <= n; i++) regenerable[list[i]] = 1 }
        {
            under = 0
            for (i = 1; i < NF; i++) if ($i in regenerable) { under = 1; break }
            if (under == (keep == "regenerable")) print
        }'
}

# Each path given one per line on stdin (_names_as_lines), after "held " when
# it names a file of the worktree the base holds byte for byte at the same
# path, else after "other ". Removing a held one with the worktree loses
# nothing, whoever put it there; the .worktreeinclude copy at the feature's
# creation leaves such files, and the base's own is compared at the retire
# because a record of that copy would still name a file the base has since
# changed or deleted. A link on either side, or on the way to the base's
# file, is never held: the bytes behind it are not the base's to keep.
_mark_base_held() {  # wt_dir base_dir
    local line name
    while IFS= read -r line; do
        printf -v name '%b' "$line"
        if [ -f "$1/$name" ] && [ ! -L "$1/$name" ] && [ -f "$2/$name" ] \
            && ! _path_goes_through_a_link "$2" "$name" && cmp -s "$1/$name" "$2/$name"; then
            printf 'held %s\n' "$line"
        else
            printf 'other %s\n' "$line"
        fi
    done
}

_retire_trash_name() {  # count<TAB>path, sets the caller's name
    local LC_ALL=C
    local path="${1#*$'\t'}"
    printf -v name '%b' "${path%/}"
}

# The system trash command, one word per line: macOS's trash, else GLib's
# gio trash. Prints nothing when neither is installed.
_system_trash_command() {
    if command -v trash >/dev/null 2>&1; then
        echo trash
    elif command -v gio >/dev/null 2>&1; then
        printf '%s\n' gio trash
    fi
}

# The entries of a listing of files a removal would destroy, from three
# lists on stdin separated by empty lines: the checkout's paths that stay
# (tracked, or deleted anyway); "<count><TAB><path>" for each directory git
# does not list into (a nested repository, shown by git as one path ending in
# "/"); and the paths at risk. Each path is a line of _names_as_lines, so two
# names are one entry only when they are the same name. A directory holding
# no path that stays is one entry with the number of files at risk under it,
# any other path is an entry alone. Prints "<files><TAB><entry>", the entries
# holding the most files first, then by path as its line is written.
_untracked_entries() {
    local tab=$'\t'
    env LC_ALL=C awk '
        BEGIN { section = 0 }
        $0 == "" { section++; next }
        section == 0 {
            dir = $0
            if (!sub(/\/[^\/]*$/, "/", dir) || (dir in tracked)) next
            n = split(dir, seg, "/")
            dir = ""
            for (i = 1; i < n; i++) { dir = dir seg[i] "/"; tracked[dir] = 1 }
            next
        }
        section == 1 {
            cut = index($0, "\t")
            inside[substr($0, cut + 1)] = substr($0, 1, cut - 1)
            next
        }
        {
            files = 1
            if ($0 ~ /\/$/) {
                if (!($0 in inside)) { unknown = $0; exit }
                files = inside[$0]
            }
            entry = $0
            n = split($0, seg, "/")
            dir = ""
            for (i = 1; i < n; i++) {
                dir = dir seg[i] "/"
                if (!(dir in tracked)) { entry = dir; break }
            }
            count[entry] += files
        }
        END {
            if (unknown != "") {
                printf "no file count for the directory %s\n", unknown > "/dev/stderr"
                exit 1
            }
            for (entry in count) printf "%d\t%s\n", count[entry], entry
        }' \
    | env LC_ALL=C sort -t "$tab" -k1,1nr -k2
}

# The listing of the entries on stdin (_untracked_entries): the count phrase
# ("1 file", "60,882 files"), then one line per entry indented four spaces, a
# directory with its file count in a column past the longest directory
# shown. With a number, at most that many entries, then how many are not
# shown; with "all", every entry. An entry prints as its name as a message
# prints it (printable in _CS_PRINTABLE_AWK), after the directory given as
# $2, if any.
_untracked_listing_format() {  # shown|all [directory]
    env LC_ALL=C CS_LISTING_DIRECTORY="${2:-}" awk -v shown="$1" "$_CS_PRINTABLE_AWK"'
        function grouped(n,    s) {
            s = sprintf("%d", n)
            while (s ~ /[0-9][0-9][0-9][0-9]/) sub(/[0-9][0-9][0-9]($|,)/, ",&", s)
            return s
        }
        function files(n) { return grouped(n) (n == 1 ? " file" : " files") }
        # The name a line stands for (_names_as_lines) as a message prints
        # it: its newline, written "\n" on the line, as "?" like each other
        # control character (printable).
        function printed(line,    name, at) {
            name = ""
            while ((at = index(line, "\\")) > 0) {
                name = name substr(line, 1, at - 1) (substr(line, at + 1, 1) == "n" ? "?" : "\\")
                line = substr(line, at + 2)
            }
            return printable(name line)
        }
        # The characters in a name, each taken as one column: names are bytes
        # here, and a UTF-8 character is every byte but those that continue
        # one (\200 to \277).
        function columns(name) {
            gsub(/[\200-\277]/, "", name)
            return length(name)
        }
        BEGIN { if (shown == "all") shown = -1 }
        {
            cut = index($0, "\t")
            total += substr($0, 1, cut - 1)
            if (shown >= 0 && NR > shown) next
            held[NR] = substr($0, 1, cut - 1)
            path[NR] = ENVIRON["CS_LISTING_DIRECTORY"] printed(substr($0, cut + 1))
            if (path[NR] ~ /\/$/ && columns(path[NR]) > width) width = columns(path[NR])
        }
        END {
            print files(total)
            for (i = 1; i <= NR && (shown < 0 || i <= shown); i++) {
                # printf pads by bytes, so the column is widened by the bytes
                # that are no character of their own.
                if (path[i] ~ /\/$/) printf "    %-" (width + length(path[i]) - columns(path[i])) "s  (%s)\n", path[i], files(held[i])
                else printf "    %s\n", path[i]
            }
            if (shown >= 0 && NR > shown) printf "    ... and %s more\n", grouped(NR - shown)
        }'
}

# The listing, at most 20 entries, from the three lists _untracked_entries
# reads on stdin.
_untracked_listing_render() {
    _untracked_entries | _untracked_listing_format 20
}

# The three lists _untracked_entries reads, for the paths at risk in a
# checkout given one per line, and paths that stay beside the tracked ones
# (deleted anyway, so never inside a collapsed entry). git lists a nested
# repository as one path ending in "/", so the files under each are counted
# here. The tracked paths include those of every initialised submodule, and
# every submodule's own path (_submodule_dirs), so a path at risk inside one
# (_submodule_others) is never collapsed into the submodule or a directory
# above it. Fails when git cannot list the tracked paths or a nested
# repository cannot be read.
_untracked_listing_input() {  # checkout_dir paths [staying_paths]
    local dir="$1" paths="$2" staying="${3:-}" tracked submodules nested="" repo name files
    tracked=$(_retire_plain_stderr "git said" git -C "$dir" ls-files -z --recurse-submodules | _names_as_lines) || return 1
    submodules=$(_submodule_dirs "$dir" "") || return 1
    [ -z "$submodules" ] || tracked="${tracked:+$tracked$'\n'}$submodules"
    while IFS= read -r repo; do
        [ -n "$repo" ] || continue
        printf -v name '%b' "$repo"
        # One NUL per file: a path may hold a newline.
        files=$(_retire_plain_stderr "find said" find "$dir/$name" ! -type d -print0 | env LC_ALL=C tr -dc '\0' | wc -c) || return 1
        nested="$nested${files//[[:space:]]/}"$'\t'"$repo"$'\n'
    done <<< "$(printf '%s\n' "$paths" | env LC_ALL=C grep '/$' || [ $? -eq 1 ])"
    [ -z "$tracked" ] || printf '%s\n' "$tracked"
    [ -z "$staying" ] || printf '%s\n' "$staying"
    printf '\n%s\n' "$nested"
    printf '%s\n' "$paths"
}

# The listing of files a removal of the checkout would destroy, at most 20
# entries, for the paths at risk given one per line.
_untracked_listing() {  # checkout_dir paths
    local input
    input=$(_untracked_listing_input "$1" "$2") || return 1
    printf '%s\n' "$input" | _untracked_listing_render
}

# Say who has a session open (cs_live_seats) when the invoker does not own one
# of its live locks: empty when each lock is absent, names no running process by
# cs_seat_pid's rule, or is the invoking conversation's own
# (session_lock_owned_by_invoker). A retire asks this of the feature whose
# folder it removes, so the agent beside the invoker counts too. -features
# reports it as the lock that would refuse the retire.
_foreign_live_seats() {  # session_name meta_dir
    local seat pid
    for seat in claude codex; do
        pid=$(cs_seat_pid "$2" "$seat")
        [ -n "$pid" ] || continue
        ! session_lock_owned_by_invoker "$1" "$pid" || continue
        cs_live_seats "$2" PID
        return 0
    done
}

# The same for a base, which /finish works in and removes nothing of: whoever
# holds one of its seats may land a feature there, and the agent in its other
# seat is no stranger. The integrate and retire entries both refuse on a
# non-empty answer.
_foreign_live_base_seats() {  # base_name meta_dir
    local seat pid
    for seat in claude codex; do
        pid=$(cs_seat_pid "$2" "$seat")
        [ -n "$pid" ] || continue
        ! session_lock_owned_by_invoker "$1" "$pid" || return 0
    done
    cs_live_seats "$2" PID
}

# Absolute form of a `git rev-parse` path answer (--git-dir, --git-common-dir).
# git answers relative to the checkout from a main worktree and absolute from
# a linked one; every path built on the answer (the integrate mutex, the temp
# worktree) must resolve the same from both.
_git_path_abs() {  # checkout_dir rev-parse-flag
    local p
    p=$(git -C "$1" rev-parse "$2" 2>/dev/null) || return 1
    case "$p" in
        /*) printf '%s\n' "$p" ;;
        *) printf '%s\n' "$1/$p" ;;
    esac
}

# The same merge policy setup_merge_attributes (lib/45-migrate.sh:4) gives a
# checkout, written clone-local: merge.ours.driver into the shared config and
# the four attribute lines (_append_merge_attribute_lines) into
# <common>/info/attributes, which every worktree of the repo reads and which
# dirties no tree. The temp worktree checks out whatever .gitattributes the
# base has committed, which may lack these lines; without them tracked-mode
# timeline, narrative and memory archive appends on both sides conflict
# instead of union-merging.
_setup_merge_attributes_clone_local() {  # base_dir common_dir
    git -C "$1" config merge.ours.driver true 2>/dev/null || true
    mkdir -p "$2/info"
    _append_merge_attribute_lines "$2/info/attributes"
}

# Tracked-.cs mode: MEMORY.md merges with merge=ours, so an edit to it on the
# feature is dropped by the merge that follows (only pointers to new targets
# are appended after it); say so first.
_warn_memory_index_changed() {  # base_dir ref
    local mb
    mb=$(git -C "$1" merge-base HEAD "$2" 2>/dev/null || echo "")
    if [ -n "$mb" ] \
        && ! git -C "$1" diff --quiet "$mb" "$2" -- .cs/memory/MEMORY.md 2>/dev/null; then
        warn "MEMORY.md changed on $2; merge=ours keeps the base copy and appends only pointers to targets it lacks. Review: git -C \"$1\" diff $mb $2 -- .cs/memory/MEMORY.md"
    fi
}

# Print the task name of every verified feature worktree of a base, one per
# line. Glob the sessions root then ask git to confirm each candidate — the
# reverse direction would enumerate the main checkout, and for an adopted base
# it would also enumerate the underlying project's own worktrees, which are not
# cs sessions at all. Older features may spell the base differently.
_worktree_features() {  # base_name
    local base_name="$1" base_dir d name task registered line
    base_dir=$(_resolve_session_dir "$base_name")
    [ -d "$base_dir" ] || return 0
    git -C "$base_dir" rev-parse --git-dir >/dev/null 2>&1 || return 0

    registered=$(git -C "$base_dir" worktree list --porcelain 2>/dev/null || true)
    for d in "$SESSIONS_ROOT/"*@*; do
        [ -d "$d" ] || continue
        name="${d##*/}"
        _feature_of_base "$name" "$base_name" || continue
        task="${name#*@}"
        [ -n "$task" ] || continue
        while IFS= read -r line; do
            case "$line" in
                "worktree "*)
                    [ "$d" -ef "${line#worktree }" ] || continue
                    printf '%s\n' "$task"
                    break ;;
            esac
        done <<< "$registered"
    done
}

# Print one tab-separated readiness record for a base's feature worktree:
#   task branch ahead merged ff wt_dirty untracked base_dirty lock state
# Every fact is computed by the function the real gate calls, so the answer can
# never disagree with the refusal the merge would produce.
_feature_readiness() {  # base_name task
    local base_name="$1" task="$2"
    local base_dir wt_dir wt_name branch
    base_dir=$(_resolve_session_dir "$base_name")
    wt_name=$(_on_disk_entry_name "$base_name@$task")
    wt_dir="$SESSIONS_ROOT/$wt_name"
    branch=$(_read_local_state "$wt_dir/.cs/local/state" task_branch)
    [ -n "$branch" ] || branch="cs/$task"

    local ahead=0 merged=0 ff=0 wt_dirty=0 untracked=0 base_dirty=0 lock="none"

    ahead=$(git -C "$base_dir" rev-list --count "HEAD..$branch" 2>/dev/null || echo 0)

    # "Already merged" needs the tip STRICTLY behind base HEAD. A fresh
    # worktree's branch sits AT base HEAD, where is-ancestor is also true, so
    # a bare is-ancestor would report untouched work as landed. Same guard as
    # _doctor_check_worktrees.
    if git -C "$base_dir" merge-base --is-ancestor "$branch" HEAD 2>/dev/null \
        && [ "$(git -C "$base_dir" rev-parse "$branch" 2>/dev/null)" \
             != "$(git -C "$base_dir" rev-parse HEAD 2>/dev/null)" ]; then
        merged=1
    fi

    # A merge fast-forwards when base HEAD is already an ancestor of the
    # branch: `git merge --no-edit` carries no --no-ff, so no merge commit is
    # written and the screen must not promise one.
    if git -C "$base_dir" merge-base --is-ancestor HEAD "$branch" 2>/dev/null; then
        ff=1
    fi

    _project_tree_is_dirty "$wt_dir" && wt_dirty=1
    local hidden
    hidden=$(_hidden_tracked_edits "$wt_dir") \
        || error "Could not list the index of $wt_dir"
    [ -z "$hidden" ] || wt_dirty=1
    # The integrate refuses over project work the base left uncommitted, and
    # over a session record or an untracked file the landing would overwrite,
    # but for the narrative and timeline lines it carries.
    if _project_tree_is_dirty "$base_dir"; then
        base_dirty=1
    else
        local landing overwrites
        landing=$(mktemp "${TMPDIR:-/tmp}/cs-landing.XXXXXX") \
            || error "Could not create a temporary file under ${TMPDIR:-/tmp}"
        if ! _predicted_landing_paths "$base_dir" "$branch" > "$landing" \
            || ! overwrites=$(_landing_overwrites "$base_dir" "$landing" "$branch"); then
            rm -f "$landing"
            error "Could not list what landing $branch would change in $base_dir"
        fi
        rm -f "$landing"
        [ -z "$(printf '%s\n' "$overwrites" | grep -v '^carried ' || [ $? -eq 1 ])" ] || base_dirty=1
    fi

    # The screen does not read either checkout's .claude/settings.local.json,
    # so it predicts none of the refusals the retire makes over them, each
    # before it removes anything: a file it would add the feature's rules to
    # and cannot read, a link at the feature's file, a feature .claude link
    # cs cannot follow to a directory inside the worktree, a base .claude
    # that links out of the session when a rule would be written through it,
    # and a git that cannot say whether a checkout tracks the file.
    # A locked base vault is the retire's refusal before the records are
    # classified, and every record bound for it would read as at risk, so an
    # ignored feature's records are not classified then; a tracked feature's
    # are, and the vault is asked only when one would be carried
    # (_tracked_record_refusals).
    local others conflicts="" vault_locked=""
    others=$(_worktree_untracked_at_risk "$wt_dir") \
        || error "Could not list the untracked files in $wt_dir"
    if [ "$(_read_local_state "$wt_dir/.cs/local/state" cs_mode)" = "ignored" ]; then
        vault_locked=$(_locked_vault_link "$base_dir/.cs")
        if [ -z "$vault_locked" ]; then
            conflicts=$(_fuse_conflicts "$wt_dir/.cs" "$base_dir/.cs" "$task") \
                || error "Could not classify the session records in $wt_dir/.cs"
        fi
    else
        # The retire runs once the feature has landed, so a record the
        # landing brings is judged against what the base will hold then
        # (_landing_delivers).
        local delivered
        delivered=$(mktemp "${TMPDIR:-/tmp}/cs-landing.XXXXXX") \
            || error "Could not create a temporary file under ${TMPDIR:-/tmp}"
        if ! _landing_delivers "$base_dir" "$branch" > "$delivered"; then
            rm -f "$delivered"
            error "Could not list what landing $branch would change in $base_dir"
        fi
        if ! conflicts=$(_tracked_record_refusals "$wt_dir" "$base_dir/.cs" "$task" "$delivered"); then
            rm -f "$delivered"
            error "Could not classify the session records in $wt_dir/.cs"
        fi
        rm -f "$delivered"
        case "$conflicts" in
            "vault-locked "*) vault_locked="${conflicts#vault-locked }"; conflicts="" ;;
        esac
    fi
    others="$others${others:+${conflicts:+$'\n'}}$conflicts"
    if [ -n "$others" ]; then
        untracked=$(printf '%s\n' "$others" | wc -l | tr -d '[:space:]')
    fi

    # Gate order: base lock, then worktree lock. A lock owned by this invoker
    # is exempt, exactly as the merge gate treats it.
    if [ -n "$(_foreign_live_base_seats "$base_name" "$base_dir/.cs")" ]; then
        lock="base"
    elif [ -n "$(_foreign_live_seats "$wt_name" "$wt_dir/.cs")" ]; then
        lock="worktree"
    fi

    # State is the first blocker retire_feature_worktree would hit, in its order.
    local state="ready"
    if [ "$lock" = "worktree" ] && [ -f "$base_dir/.cs/local/retire-staged/$task" ]; then
        state="staged"
    elif [ "$lock" != "none" ]; then
        state="locked"
    elif [ "$wt_dirty" = 1 ]; then
        state="dirty"
    elif [ "$untracked" != 0 ]; then
        state="untracked"
    elif [ -n "$vault_locked" ]; then
        state="vault-locked"
    elif [ "$base_dirty" = 1 ]; then
        state="base-dirty"
    elif [ "$merged" = 1 ]; then
        state="merged"
    fi

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$task" "$branch" "$ahead" "$merged" "$ff" \
        "$wt_dirty" "$untracked" "$base_dirty" "$lock" "$state"
}

# What a person reads for a readiness record, on every surface: the band's
# FEATURE_SENTENCES (mods/cs/hooks/register.tsx) and the TUI's
# feature_state_cell (tui/src/ui.rs) copy this table, and each one's test runs
# this function against its copy.
_feature_state_sentence() {  # state lock untracked ahead
    case "$1" in
        ready) if [ "$4" = 0 ]; then echo "no commits"; else echo "ready"; fi ;;
        merged) echo "merged" ;;
        staged) echo "retire staged" ;;
        untracked) if [ "$3" = 1 ]; then echo "1 file untracked"; else echo "$3 files untracked"; fi ;;
        locked) echo "$2 session is live" ;;
        dirty) echo "uncommitted changes" ;;
        base-dirty) echo "base has uncommitted changes" ;;
        vault-locked) echo "base vault is locked" ;;
        *) error "Unknown feature state '$1'" ;;
    esac
}

# Resolve a symlinked directory to its real path, portably. BSD readlink gained
# -f only in macOS 12.3; cd+pwd -P follows the link on every platform, and the
# fallback keeps the original path rather than aborting under set -e.
_resolve_symlink_dir() {
    (cd -- "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"
}

# Resolve a session name to its real directory (adopted sessions are
# symlinks into the project checkout). Prints the resolved path.
_resolve_session_dir() {
    local dir="$SESSIONS_ROOT/$1"
    [ -L "$dir" ] && dir="$(_resolve_symlink_dir "$dir")"
    printf '%s\n' "$dir"
}

# Refuse a base whose HEAD names no commit: a folder cs -adopt ran git init
# in has none until the user makes one, and git would make a feature of it an
# orphan branch, then fail on HEAD when landing it.
_require_base_commit() {  # base_dir base_name
    git -C "$1" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1 \
        || error "Session '$2' has no commit yet, so a feature has nothing to branch from or land on. Make a first commit in $1 (cs commits nothing for you), then try again."
}

# The clean-tree prompt runs before the full base check. Refuse a
# subfolder before asking about changes in the enclosing repository.
_require_feature_root() {
    local base_dir="$1" base_name="$2"
    if ! _worktree_is_checkout "$base_dir"; then
        local top
        top=$(git -C "$base_dir" rev-parse --show-toplevel 2>/dev/null) ||
            error "Session '$base_name' has no working tree"
        error "Session '$base_name' is a subfolder of $top. Create features from the repository root."
    fi
}

# Gate worktree creation on the base checkout's tracked project files
# (_project_tree_is_dirty: its session records under .cs are never a reason
# to stop). Runs in the main shell so a declined consent can exit cs cleanly
# (the creator is command-substituted, where an exit only leaves the
# subshell). Clean base
# returns; dirty base asks for informed consent on interactive terminals
# (the feature branches from the last commit and will not include uncommitted
# changes) and refuses everywhere else.
confirm_clean_worktree_base() {
    local base_dir="$1" base_name="$2"
    git -C "$base_dir" rev-parse --git-dir >/dev/null 2>&1 || return 0
    _require_feature_root "$base_dir" "$base_name"
    _require_base_commit "$base_dir" "$base_name"
    _project_tree_is_dirty "$base_dir" || return 0
    if cs_interactive; then
        printf '\n    %b⚠%b  %s has uncommitted changes; the feature branches from the\n       last commit and will not include them.\n' \
            "$YELLOW" "$NC" "$base_name"
        printf '    Continue?  %b[y/N]%b %b›%b ' "$DIM" "$NC" "$GOLD" "$NC"
        local consent=""
        read -r consent || consent=""
        if [[ ! "$consent" =~ ^[Yy]$ ]]; then
            info "Cancelled"
            exit 0
        fi
    else
        error "Session '$base_name' has uncommitted changes; commit them first (a worktree materializes committed state only)"
    fi
}

# Create a linked git worktree of a base session as a sibling session dir.
# The caller gates dirty base state via confirm_clean_worktree_base. Prints
# the new worktree path.
# Whether a component of the relative path, under the root, is a link.
_path_goes_through_a_link() {  # root, relative path
    local LC_ALL=C
    local at="$1" rest="$2" part
    while :; do
        part=${rest%%/*}
        at="$at/$part"
        [ ! -L "$at" ] || return 0
        [ "$part" != "$rest" ] || return 1
        rest=${rest#*/}
    done
}

# Writes to <out> the base's files that its .worktreeinclude names and git
# ignores, each ended by a NUL, leaving out every file under the import roots
# listed in <roots> (_worktree_import_roots), which are copied whole; one
# check-ignore answers for the whole list.
# Leaves what git said in _CS_WORKTREEINCLUDE_GIT_SAID. Fails when git cannot
# list them: an unreadable .worktreeinclude would otherwise read as one that
# names nothing. Fails too when a perl that marks the names for git does,
# leaving there each failed perl's status and what perl said. Git can list the files, exit 0 and still have said
# something, as it does for each directory of the base it cannot read; the
# caller shows those words as git's.
_worktree_included_list() {  # base_dir out [roots]
    local base="$1" named said status=0 nl=$'\n' root
    local -a excluded=() codes=()
    if [ -n "${3:-}" ]; then
        while IFS= read -r -d '' root; do
            excluded+=(":(exclude,literal)$root/")
        done < "$3"
    fi
    _CS_WORKTREEINCLUDE_GIT_SAID=""
    named=$(mktemp "${TMPDIR:-/tmp}/cs-worktreeinclude.XXXXXX") || return 1
    if said=$(git -C "$base" ls-files -z --others --ignored \
            --exclude-from="$base/.worktreeinclude" -- ${excluded[@]+"${excluded[@]}"} 2>&1 > "$named"); then
        _CS_WORKTREEINCLUDE_GIT_SAID=$said
        # check-ignore exits 1 when it names no path. Each name goes in after
        # "./", which check-ignore prints back, so git reads none that
        # starts with ":" as pathspec magic. Each perl gets its own stderr file
        # so neither can overwrite the other's error. A perl that works
        # may warn about a locale it cannot set. Report perl's words
        # only if either fails, in pipeline order, whatever git's status.
        if perl -0 -pe 's|^|./|' < "$named" 2> "$named.perl-before" | git -C "$base" check-ignore -z --stdin 2> "$named.git" \
                | perl -0 -pe 's|^\./||' 2> "$named.perl-after" > "$2"; then
            codes=(0 0 0)
        else
            codes=("${PIPESTATUS[@]}")
        fi
        said=""
        [ "${codes[0]}" = 0 ] || said="perl exited with status ${codes[0]} before git read the names$nl"
        [ "${codes[2]}" = 0 ] || said="${said}perl exited with status ${codes[2]} after git read the names$nl"
        if [ -n "$said" ]; then
            _CS_WORKTREEINCLUDE_GIT_SAID="$said$(cat -- "$named.perl-before" "$named.perl-after")"
            status=1
        else
            said=$(cat -- "$named.git")
            [ -z "$said" ] || _CS_WORKTREEINCLUDE_GIT_SAID="${_CS_WORKTREEINCLUDE_GIT_SAID:+$_CS_WORKTREEINCLUDE_GIT_SAID$nl}$said"
            [ "${codes[1]}" = 0 ] || [ "${codes[1]}" = 1 ] || status=1
        fi
    else
        _CS_WORKTREEINCLUDE_GIT_SAID=$said
        status=1
    fi
    rm -f "$named" "$named.perl-before" "$named.perl-after" "$named.git"
    return "$status"
}

# Copies into a feature's checkout the base's files that its .worktreeinclude
# names and git ignores (an env file, a local config), which a checkout never
# carries, from the list _worktree_included_list wrote. The file reads as a
# .gitignore does, as Claude Code reads it for the worktrees it makes itself.
# Left where they are: a file the feature already has, cs's own records,
# .claude/settings.local.json (cs writes the feature's, and the retire adds
# every permission rule it holds to the base's, so a copy would hand the base
# back a rule it dropped meanwhile), a link (cs writes some of these files
# later, and a write through a copied link lands on the base's file), and a
# path that passes through a link in the feature. Runs command-substituted
# with its caller, so every line it says goes to stderr. Fails, having copied
# nothing, when it cannot read the list.
_worktree_carry_included() {  # base_dir wt_dir list
    local base="$1" wt="$2" f dest copied=0
    while IFS= read -r -d '' f; do
        case "$f" in */|.cs/*|CLAUDE.local.md) continue ;; esac
        if [ "$f" = .claude/settings.local.json ]; then
            warn "Not copied: $f (cs manages it)" >&2
            continue
        fi
        dest="$wt/$f"
        if [ -L "$base/$f" ]; then
            warn "Not copied: $(_printable_name "$f") (a link)" >&2
            continue
        fi
        if _path_goes_through_a_link "$wt" "$f"; then
            warn "Not copied: $(_printable_name "$f") (the feature has a link on that path)" >&2
            continue
        fi
        [ ! -e "$dest" ] || continue
        if mkdir -p "${dest%/*}" && cp -p "$base/$f" "$dest"; then
            copied=$((copied + 1))
        else
            warn "Not copied: $(_printable_name "$f")" >&2
        fi
    done < "$3" || return 1
    [ "$copied" = 0 ] \
        || info "Copied $copied ignored file$([ "$copied" = 1 ] || printf s) that .worktreeinclude names" >&2
}

# Refuses a base no feature can be created from, whatever a person would
# answer: one with no git repository, one that is itself a worktree, one
# with no commit, one with no branch checked out, one that tracks a file in
# its .cs/local, and one whose recorded cs_mode git's own state contradicts
# or cs does not know. Sets
# _CS_WORKTREE_BASE_MODE to who carries .cs from a feature back to the base,
# tracked or ignored. Runs as a bare statement, in the main shell before
# anything is asked or written (_offer_import_roots) and in
# create_worktree_session before the worktree exists: command-substituted,
# its exit would leave only the subshell.
_require_worktree_base() {  # base_dir base_name
    local base_dir="$1" base_name="$2"
    _CS_WORKTREE_BASE_MODE=""
    if ! git -C "$base_dir" rev-parse --git-dir >/dev/null 2>&1; then
        error "Session '$base_name' has no git repo; worktrees need one"
    fi
    if [ -f "$base_dir/.git" ]; then
        error "Session '$base_name' is itself a worktree; create features from the main checkout"
    fi
    _require_feature_root "$base_dir" "$base_name"
    _require_base_commit "$base_dir" "$base_name"
    # The feature lands on the base's branch at /finish; a detached base has
    # none, so refuse now rather than after the work is done.
    git -C "$base_dir" symbolic-ref -q HEAD >/dev/null 2>&1 \
        || error "Session '$base_name' is detached (no branch checked out), so a feature would have no branch to land on. Check out the branch the feature should land on, then try again."
    # Who carries .cs from the feature back to the base: git (tracked) or the
    # record fuse (ignored). Git's answer wins once it tracks .cs. Otherwise a
    # mode the base records decides (adopt and the flat-layout migration
    # record one, since they commit nothing), and only a base with no record
    # is inferred ignored.
    local state_file="$base_dir/.cs/local/state" recorded
    # .cs/local is the machine's own. A feature's checkout would carry a
    # file git tracks there, which the create refuses once the worktree
    # exists (cs_assert_local_untracked), and cs writes its own records
    # there before that.
    # A .cs or .cs/local that is a link is asked nothing here: what git
    # tracks behind it is not the base's .cs/local, and the create refuses
    # the link by name.
    if [ ! -L "$base_dir/.cs" ] && [ ! -L "$base_dir/.cs/local" ]; then
        ! recorded=$(cs_tracked_files_notice "$base_dir/.cs/local" "$base_dir") || error "$recorded"
    fi
    if [ -n "$(git -C "$base_dir" ls-files -- .cs 2>/dev/null)" ]; then
        _CS_WORKTREE_BASE_MODE="tracked"
    else
        recorded=$(_read_local_state "$state_file" cs_mode)
        case "$recorded" in
            ""|ignored) _CS_WORKTREE_BASE_MODE="ignored" ;;
            tracked) error "Session '$base_name' expects git to carry .cs (cs_mode: tracked in $state_file), but git tracks nothing under .cs there. Commit it first (git add .cs .gitignore .gitattributes, then git commit, in $base_dir), or set that line to 'cs_mode: ignored' to keep .cs out of git, which features then hide through .git/info/exclude." ;;
            *) error "Session '$base_name' names cs_mode '$recorded' in $state_file; cs knows tracked and ignored. Fix that line, then create the feature again." ;;
        esac
    fi
}

create_worktree_session() {  # base_dir, base_name, task, [codex]
    local base_dir="$1" base_name="$2" task="$3" codex="${4:-}"
    local wt_dir="$SESSIONS_ROOT/$base_name@$task"
    local branch="cs/$task"

    _require_worktree_base "$base_dir" "$base_name"
    local mode="$_CS_WORKTREE_BASE_MODE"
    # Dirty-state gating happens in the caller (confirm_clean_worktree_base):
    # this function runs command-substituted, where an exit cannot stop cs.
    local untracked
    # The base's .worktreeinclude is read where it lies, never needed in the
    # feature, so it is no file the feature lacks.
    untracked=$(git -C "$base_dir" ls-files --others --exclude-standard -- . ':(exclude,top,literal).worktreeinclude' 2>/dev/null | head -5 || true)
    if [ -n "$untracked" ]; then
        warn "Untracked files will not appear in the worktree:" >&2
        printf '%s\n' "$untracked" >&2
    fi

    # The files .worktreeinclude names are listed once, before the worktree
    # exists, so a listing git cannot make leaves nothing behind; the copy
    # after the add reads that list. So are the directories it names whole
    # (_worktree_import_roots), with what their copy costs: a refusal of
    # one comes before anything exists. This function runs
    # command-substituted, so the trap is its subshell's own: it removes the
    # lists however the create ends, and abandons a create that fails at or
    # after git worktree add (_create_worktree_exit). Globals, as the trap runs
    # after the locals are gone. A shell that HUP, INT or TERM ends need not
    # run its EXIT trap (measured: bash 5.3 skips it on INT and TERM, 3.2 on
    # TERM), and bash resets the caller's traps in this subshell, so each of
    # those exits with its own status here, which runs it.
    _CS_WORKTREEINCLUDE_LIST="" _CS_IMPORT_ROOTS="" _CS_IMPORT_STDERR="" _CS_WORKTREE_MADE="" _CS_WORKTREE_BRANCH_MADE="" _CS_IMPORT_RECORD_MADE=""
    trap '_create_worktree_exit' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # A record of a feature of this name that is gone would be read as this
    # one's.
    local stale_record
    stale_record=$(_worktree_import_record "$base_dir" "$task")
    if [ -e "$stale_record" ] || [ -L "$stale_record" ]; then
        ! _path_goes_through_a_link "$base_dir" "$CS_IMPORT_RECORDS_DIR/$task" \
            || error "cs keeps the record of the directories it copies into a feature at $stale_record, and a link is on that path, so no feature was created. Replace the link with a directory, then create the feature again."
        rm -rf -- "$stale_record" \
            || error "Could not delete $stale_record, the record of an earlier feature named $task, so no feature was created"
    fi
    local capability="" import_notice="" refusal line made
    if [ -f "$base_dir/.worktreeinclude" ]; then
        made=$(mktemp "${TMPDIR:-/tmp}/cs-stderr.XXXXXX" 2>&1) \
            || error "Could not make a file to hold what git, find and perl say while cs reads the directories $base_dir/.worktreeinclude names, so no feature was created:
$made"
        _CS_IMPORT_STDERR=$made
        made=$(mktemp "${TMPDIR:-/tmp}/cs-import-roots.XXXXXX" 2>&1) \
            || error "Could not make a file to list the directories that $base_dir/.worktreeinclude names, so no feature was created:
$made"
        _CS_IMPORT_ROOTS=$made
        refusal=$(_worktree_import_roots "$base_dir" "$_CS_IMPORT_ROOTS" "$_CS_IMPORT_STDERR") || error "$refusal"
        # What it prints on success says why a directory line is no root.
        while IFS= read -r line; do
            [ -z "$line" ] || info "$line" >&2
        done <<< "$refusal"
        if [ -s "$_CS_IMPORT_ROOTS" ]; then
            # Where the sessions root leads, as a link can lead to another
            # volume.
            local import_dest
            import_dest=$(cd -P -- "$SESSIONS_ROOT" && pwd -P) \
                || error "cs could not read where $SESSIONS_ROOT leads, so no feature was created"
            capability=$(_worktree_import_capability "$base_dir" "$_CS_IMPORT_ROOTS" "$import_dest") \
                || error "$capability, so no feature was created"
            case "$capability" in
                clone) ;;
                "copy "*) import_notice=$(_worktree_import_space "$base_dir" "$_CS_IMPORT_ROOTS" "$import_dest" "${capability#copy }") \
                    || error "$import_notice" ;;
                *) error "cs read '$capability' as how to copy the directories $base_dir/.worktreeinclude names, and knows clone and copy, so no feature was created" ;;
            esac
        fi
        _CS_WORKTREEINCLUDE_LIST=$(mktemp "${TMPDIR:-/tmp}/cs-worktreeinclude.XXXXXX") \
            || error "Could not make a file to list the files that $base_dir/.worktreeinclude names, so no feature was created"
        _worktree_included_list "$base_dir" "$_CS_WORKTREEINCLUDE_LIST" "$_CS_IMPORT_ROOTS" \
            || error "Could not list the files that $base_dir/.worktreeinclude names, so no feature was created:
$_CS_WORKTREEINCLUDE_GIT_SAID"
        [ -z "$_CS_WORKTREEINCLUDE_GIT_SAID" ] \
            || warn "git said this while it listed the files that $base_dir/.worktreeinclude names, so a file it names may not be copied:
$_CS_WORKTREEINCLUDE_GIT_SAID" >&2
    fi

    # What the add makes is the create's to remove when the add or a later
    # step fails: the directory unless something was at its path already,
    # the branch unless it existed. git can fail after making both, as it
    # does when a post-checkout hook exits non-zero.
    _CS_WORKTREE_BASE="$base_dir" _CS_WORKTREE_BRANCH="$branch"
    [ -e "$wt_dir" ] || [ -L "$wt_dir" ] || _CS_WORKTREE_MADE="$wt_dir"
    if git -C "$base_dir" rev-parse -q --verify "refs/heads/$branch" >/dev/null 2>&1; then
        # The branch's own tip, not the base's HEAD, is where the feature
        # starts; say so, with how far behind the base that tip sits.
        local behind
        behind=$(git -C "$base_dir" rev-list --count "$branch..HEAD" 2>/dev/null) || behind="?"
        warn "Branch $branch already exists; the feature starts from its tip, $behind commit$([ "$behind" = 1 ] || printf s) behind $base_name" >&2
        _CS_WORKTREE_BRANCH_MADE=0
        git -C "$base_dir" worktree add "$wt_dir" "$branch" >/dev/null \
            || error "git worktree add failed (is branch '$branch' checked out in another worktree?)"
    else
        _CS_WORKTREE_BRANCH_MADE=1
        git -C "$base_dir" worktree add -b "$branch" "$wt_dir" >/dev/null \
            || error "git worktree add failed"
    fi
    # The checkout can carry a committed link or per-actor state from the
    # base's history; refuse before the state writes below go through it.
    # cs removes the checkout as it refuses, so the advice for a link at .cs
    # or .cs/local, a file git tracks under .cs/local or a HEAD there names
    # where the feature starts, not a checkout that is gone.
    local tracked sub held_by="The base's last commit, where the feature starts," held_at="in the base"
    if [ "$_CS_WORKTREE_BRANCH_MADE" = 0 ]; then
        held_by="The branch $branch, where the feature starts," held_at="on that branch"
    fi
    for sub in .cs .cs/local; do
        [ -L "$wt_dir/$sub" ] || continue
        error "$sub is a symlink to $(_cs_plain_name "$(readlink "$wt_dir/$sub")" 160) (cs state must be a real directory inside the session). $held_by holds the link, so no feature was created. Replace the link with the directory $held_at and commit, then create the feature again."
    done
    if tracked=$(cs_tracked_files_notice "$wt_dir/.cs/local" "$wt_dir"); then
        case "$tracked" in
            *" Fix with: git -C "*)
                error "${tracked%% Fix with: git -C *} $held_by holds it, so no feature was created. Stop tracking it $held_at with git rm -r --cached and a commit, then create the feature again."
                ;;
            *" holds HEAD, so git takes it for a repository "*" Delete "*"/HEAD, or cs -rm the session.")
                sub=${tracked##* Delete }
                sub=${sub%, or cs -rm the session.}
                error "${tracked%% Delete *} $held_by holds it, so no feature was created. Delete $sub $held_at and commit, then create the feature again."
                ;;
            *) ;;
        esac
    fi
    cs_assert_local_untracked "$wt_dir"
    if [ -s "$_CS_IMPORT_ROOTS" ]; then
        [ -z "$import_notice" ] || info "$import_notice" >&2
        refusal=$(_worktree_clone_roots "$base_dir" "$wt_dir" "$_CS_IMPORT_ROOTS" "$capability" "$_CS_IMPORT_STDERR") || error "$refusal"
        _CS_IMPORT_RECORD_MADE=$(_worktree_import_record "$base_dir" "$task")
        refusal=$(_worktree_import_record_write "$base_dir" "$task" "$wt_dir" "$_CS_IMPORT_ROOTS") || error "$refusal"
    fi
    [ -z "$_CS_WORKTREEINCLUDE_LIST" ] || _worktree_carry_included "$base_dir" "$wt_dir" "$_CS_WORKTREEINCLUDE_LIST" \
        || warn "Could not read the list cs made of the files $base_dir/.worktreeinclude names, so none of them was copied" >&2

    if [ "$mode" = "ignored" ]; then
        bootstrap_worktree_meta "$wt_dir" "$base_name" "$task" "$base_dir"
    fi

    # The protocol file is normally gitignored, so no worktree inherits it
    # through git in either mode; write this worktree's own copy. The FILE
    # only — never touch a .gitignore here (ignored-mode worktrees check out
    # project repos whose .gitignore is theirs). Guarded: a repo that
    # (against CC convention) TRACKS CLAUDE.local.md checks its own copy
    # into the worktree; only overwrite when absent or already cs's own.
    if [ ! -f "$wt_dir/CLAUDE.local.md" ] \
        || grep -q 'cs:session-protocol' "$wt_dir/CLAUDE.local.md"; then
        write_session_claude_md "$wt_dir"
    fi

    # Cover the protocol file via the clone-local info/exclude in BOTH
    # modes. In ignored mode the checkout's .gitignore belongs to the
    # project and is never touched. In tracked mode the file is normally
    # covered by the base's own .gitignore entry — but a base committed
    # before the CLAUDE.local.md backfill (and never relaunched since)
    # checks out a .gitignore missing it, which would otherwise leave the
    # file untracked and block retirement's preflight. The exclude
    # entry is clone-local and harmless alongside a .gitignore entry (never
    # tracked, never dirties the task branch; shared with the base checkout
    # through the common git dir).
    local exclude
    exclude=$( (cd -- "$wt_dir" && git rev-parse --git-path info/exclude) 2>/dev/null || echo "" )
    # A worktree's git-path resolves to the common git dir, which git reports
    # as an absolute path. Reading that as relative would prepend $wt_dir,
    # writing the exclude entry to a nonsense path and leaving the protocol file
    # untracked, which then blocks retirement.
    case "$exclude" in
        "") : ;;
        /*) : ;;
        *) exclude="$wt_dir/$exclude" ;;
    esac
    if [ -n "$exclude" ]; then
        mkdir -p "${exclude%/*}" 2>/dev/null || true
        if ! grep -qF 'CLAUDE.local.md' "$exclude" 2>/dev/null; then
            echo 'CLAUDE.local.md' >> "$exclude"
        fi
        if ! grep -qF '.claude/settings.local.json' "$exclude" 2>/dev/null; then
            echo '.claude/settings.local.json' >> "$exclude"
        fi
        # Ignored mode means .cs is not TRACKED — it does not mean the project
        # ignores it. Where the project's .gitignore never named .cs/, the
        # skeleton bootstrap_worktree_meta just wrote shows up as untracked in
        # every git status the user runs here. Tracked mode must not get this
        # entry: there .cs belongs to the checkout.
        if [ "$mode" = "ignored" ] && ! grep -qF '.cs/' "$exclude" 2>/dev/null; then
            echo '.cs/' >> "$exclude"
        fi
    fi

    # Creating the feature is creating a session, so this makes its .cs: a
    # tracked-mode checkout can lack one, when the branch is older than the
    # base's .cs or HEAD does not hold a .cs the user has only staged. The
    # state writes below make only the last level.
    mkdir -p "$wt_dir/.cs/local" || error "could not create $wt_dir/.cs/local"
    local state="$wt_dir/.cs/local/state"
    # As in create_session_structure: none for a feature that opens in Codex.
    [ -n "$codex" ] || _set_local_state "$state" claude_session_id "$(_alloc_uuid)"
    _set_local_state "$state" claude_session_color "$(_alloc_random_color)"
    _set_local_state "$state" task_branch "$branch"
    _set_local_state "$state" cs_mode "$mode"
    _set_local_state "$state" cs_base "$base_name"

    setup_auto_memory "$wt_dir"

    # A feature worktree is a full cs session holding the same narrative, plans
    # and machine-local state as its base, so it gets the same privacy. cs
    # created this directory, so unlike an adopted session the ROOT is cs's to
    # set too. Kept here rather than left to migrate_session, which the worktree
    # open path deliberately never calls.
    _harden_session_meta "$wt_dir"
    chmod 700 "$wt_dir" 2>/dev/null || true

    # The feature is made: a signal from here on leaves it, and the caller,
    # which noted the signal, ends with it once this returns.
    trap '' HUP INT TERM
    _CS_WORKTREE_MADE="" _CS_WORKTREE_BRANCH_MADE="" _CS_IMPORT_RECORD_MADE=""
    echo "$wt_dir"
}

# The EXIT handler of create_worktree_session's subshell: removes the lists it
# made, and abandons what the add made (_worktree_abandon) when the create
# exits non-zero at or after git worktree add. A subshell a step of the create runs in
# does not run it: bash resets the trap there. Its own BASH_SUBSHELL is no
# test of that, as bash 3.2 reads 0 in the trap of a command substitution
# whose last command was the function. It ignores HUP, INT and TERM while it
# runs, so a second interrupt cannot cut the rollback short. A create that
# failed ends with status 1, or with _CS_WORKTREE_HALF_MADE when the
# rollback left part of what the add made (_worktree_abandon says what), so
# the caller does not say that no feature was created.
_CS_WORKTREE_HALF_MADE=2
_create_worktree_exit() {
    local status=$? half_made=""
    trap '' HUP INT TERM
    if [ "$status" != 0 ] && { [ -n "${_CS_WORKTREE_MADE:-}" ] || [ "${_CS_WORKTREE_BRANCH_MADE:-}" = 1 ]; }; then
        _worktree_abandon "$_CS_WORKTREE_BASE" "$_CS_WORKTREE_MADE" "$_CS_WORKTREE_BRANCH" "$_CS_WORKTREE_BRANCH_MADE" "${_CS_IMPORT_ROOTS:-}" || half_made=1
    fi
    if [ "$status" != 0 ] && [ -n "${_CS_IMPORT_RECORD_MADE:-}" ]; then
        rm -rf -- "$_CS_IMPORT_RECORD_MADE" \
            || warn "cs could not delete $_CS_IMPORT_RECORD_MADE, the record of the half-made feature; delete it by hand" >&2
    fi
    rm -f "${_CS_WORKTREEINCLUDE_LIST:-}" "${_CS_IMPORT_ROOTS:-}" "${_CS_IMPORT_STDERR:-}"
    [ "$status" != 0 ] || return 0
    [ -z "$half_made" ] || exit "$_CS_WORKTREE_HALF_MADE"
    exit 1
}

# The /finish progress record: one JSON object, replaced whole at each step of
# an integrate or a retire, that the cs mod reads to toast a start and an
# outcome and to draw a band while a gate runs (docs/session-layout.md). It
# sits with the base's other cs files: behind .cs/private in an encrypted
# session, in .cs/local otherwise, and nowhere while the vault is locked.
# Advisory only: a record that cannot be written costs one warning on stderr
# and the run goes on unrecorded, since landing correctly matters more than
# saying so. Each run has its own id; pid is this cs process, so a reader can
# tell a step a killed run left behind from one still running. Globals,
# because the EXIT handler that records a refusal runs after the locals are
# gone.
_finish_progress_begin() {  # base_dir task
    _FINISH_PROGRESS="" _FINISH_ID="$$-$(date +%s)" _FINISH_TASK="$2"
    _FINISH_SHA="" _FINISH_GATE_STARTED="" _FINISH_OUTCOME=""
    local dir
    if ! dir=$(cs_private_dir "$1/.cs"); then
        warn "cs: /finish progress not recorded: .cs/private $(cs_private_state "$1/.cs")" >&2
        return 0
    fi
    if ! CS_WRITE_QUIET=1 cs_mkdir_inside "$dir"; then
        warn "cs: /finish progress not recorded: could not create $dir" >&2
        return 0
    fi
    _FINISH_PROGRESS="$dir/finish-progress.json"
    trap '_finish_progress_exit "$?"' EXIT
}

# Replace the record with this run at <step>; an outcome (landed, refused,
# retired) may carry one more field, the landed commit or the refusal's reason.
_finish_progress_write() {  # step [key value]
    [ -n "${_FINISH_PROGRESS:-}" ] || return 0
    local step="$1" key="${2:-}" value="${3:-}"
    case "$step" in landed|refused|retired) _FINISH_OUTCOME="$step" ;; esac
    if ! cs_write_atomic "$_FINISH_PROGRESS" jq -nc \
            --arg id "$_FINISH_ID" --argjson pid "$$" --arg task "$_FINISH_TASK" \
            --arg sha "$_FINISH_SHA" --arg step "$step" --argjson ts "$(date +%s)" \
            --arg gate_started "$_FINISH_GATE_STARTED" --arg key "$key" --arg value "$value" \
            '{id: $id, pid: $pid, task: $task, sha: $sha, step: $step, ts: $ts}
             + (if $gate_started == "" then {} else {gate_started: ($gate_started | tonumber)} end)
             + (if $key == "" then {} else {($key): $value} end)' 2>/dev/null; then
        warn "cs: /finish progress not recorded: could not write $_FINISH_PROGRESS" >&2
        _FINISH_PROGRESS=""
    fi
    return 0
}

# The EXIT handler: a run that ends in failure before it wrote an outcome was
# refused, and the reason is the first line of the error that ended it. Never
# fails, so a handler chained after it still runs and the exit status stands.
_finish_progress_exit() {  # exit status
    if [ "$1" = 0 ] || [ -z "${_FINISH_PROGRESS:-}" ] || [ -n "${_FINISH_OUTCOME:-}" ]; then
        return 0
    fi
    local reason="${_CS_ERROR_MESSAGE:-}"
    reason="${reason%%$'\n'*}"
    if [ -z "$reason" ]; then
        case "$1" in 130|143) reason="interrupted" ;; *) reason="cs exited $1" ;; esac
    fi
    _finish_progress_write refused reason "$reason" || true
    return 0
}

# Move the worktree's ignored files that are not regenerable to the system
# trash, so retiring it deletes nothing git keeps no copy of; files under a
# regenerable directory (CS_REGENERABLE_DIRS) go with the worktree, and so
# does a file the base holds byte for byte (_mark_base_held), and a file
# under an import root the feature has not changed since the clone
# (_worktree_import_unchanged), which is never compared. Leaves
# what it moved in _RETIRE_TRASHED_COUNT and _RETIRE_TRASHED_LINES (one line
# per entry, by absolute path) for _retire_trashed_note. Refuses, having
# removed nothing, when no trash command is installed or its first call
# fails; when a later call fails, refuses naming what the earlier calls
# moved.
_retire_trash_ignored_work() {  # wt_dir task base_dir
    local wt_dir="$1" task="$2" base_dir="$3" ignored trash_paths regenerable marked held input entries listing count them=them nl=$'\n'
    ignored=$(_worktree_others "$wt_dir" --ignored) \
        || error "Could not list the ignored files in $wt_dir; nothing was removed"
    [ -n "$ignored" ] || return 0
    trash_paths=$(printf '%s\n' "$ignored" | _regenerable_filter other)
    [ -n "$trash_paths" ] || return 0
    regenerable=$(printf '%s\n' "$ignored" | _regenerable_filter regenerable)
    local unchanged="" split record
    record=$(_worktree_import_record "$base_dir" "$task")
    if [ -d "$record" ]; then
        split=$(printf '%s\n' "$trash_paths" | _worktree_import_unchanged "$wt_dir" "$record") \
            || error "Could not list the files changed since the feature's creation in the directories $record names; nothing was removed"
        unchanged=$(printf '%s\n' "$split" | env LC_ALL=C sed -n 's/^unchanged //p')
        trash_paths=$(printf '%s\n' "$split" | env LC_ALL=C sed -n 's/^other //p')
    fi
    held=""
    if [ -n "$trash_paths" ]; then
        marked=$(printf '%s\n' "$trash_paths" | _mark_base_held "$wt_dir" "$base_dir")
        held=$(printf '%s\n' "$marked" | env LC_ALL=C sed -n 's/^held //p')
        trash_paths=$(printf '%s\n' "$marked" | env LC_ALL=C sed -n 's/^other //p')
    fi
    [ -n "$trash_paths" ] || return 0
    [ -z "$unchanged" ] || held="${held:+$held$nl}$unchanged"
    [ -z "$held" ] || regenerable="${regenerable:+$regenerable$nl}$held"
    input=$(_untracked_listing_input "$wt_dir" "$trash_paths" "$regenerable") \
        && entries=$(printf '%s\n' "$input" | _untracked_entries) \
        || error "Could not count the ignored files in $wt_dir; nothing was removed"
    listing=$(printf '%s\n' "$entries" | _untracked_listing_format 20)
    count="${listing%%"$nl"*}"
    [ "$count" != "1 file" ] || them=it
    local -a trash_cmd=() targets=()
    local word entry name
    while IFS= read -r word; do trash_cmd+=("$word"); done <<< "$(_system_trash_command)"
    [ -n "${trash_cmd[0]:-}" ] \
        || error "Worktree has ${count% *} ignored ${count#* } that retiring moves to the system trash, but neither trash nor gio is installed, so nothing was removed. Move or delete $them, then run /finish $task here again:
${listing#*"$nl"}"
    # An entry is a line of _names_as_lines: the trash command gets the name
    # it stands for, as it is on disk.
    while IFS= read -r entry; do
        _retire_trash_name "$entry"
        targets+=("$wt_dir/$name")
    done <<< "$entries"
    # The trash command gets the entries over as many calls as keep each
    # within CS_TRASH_CALL_BYTES. A call that fails ends the retire. When it
    # is the first, nothing is known to have moved; when it is a later one,
    # the entries of the calls before it are in the trash, and the refusal
    # lists them after the ones still in the worktree.
    local trash_err sizes size first=0
    sizes=$(printf '%s\n' "$entries" | _retire_trash_call_sizes "$wt_dir/") \
        || error "Could not size the calls of ${trash_cmd[0]} for $wt_dir; nothing was removed"
    while IFS= read -r size; do
        if ! trash_err=$("${trash_cmd[@]}" "${targets[@]:first:size}" 2>&1 >/dev/null); then
            # What the trash command said, as a line of its own.
            trash_err="${trash_cmd[0]}: ${trash_err:-exited with an error}"
            [ -z "${_CS_PLAIN_NAMES:-}" ] || trash_err=$(_retire_shown "trash said" "${trash_err#*: }")
            [ "$first" -gt 0 ] \
                || error "Could not move ${count% *} ignored ${count#* } to the system trash, so nothing was removed; anything the trash command did move is in the trash. Move or delete $them, then run /finish $task here again:
${listing#*"$nl"}
$trash_err"
            _retire_trashed_set "$wt_dir" "$(printf '%s\n' "$entries" | awk -v moved="$first" 'NR <= moved')"
            listing=$(printf '%s\n' "$entries" | tail -n "+$((first + 1))" | _untracked_listing_format 20)
            count="${listing%%"$nl"*}"
            them=them
            [ "$count" != "1 file" ] || them=it
            error "Could not move ${count% *} ignored ${count#* } to the system trash, so the worktree was not removed; anything the trash command did move is in the trash. Move or delete $them, then run /finish $task here again:
${listing#*"$nl"}
$trash_err
$(_retire_trashed_note " before this failed")"
        fi
        first=$((first + size))
    done <<< "$sizes"
    _retire_trashed_set "$wt_dir" "$entries"
}

# How many of the entries on stdin (_untracked_entries) each call of the
# trash command gets, one number per line: as many as keep the call's paths,
# each under the directory given and counted with one byte to end it, within
# CS_TRASH_CALL_BYTES, and never fewer than one.
_retire_trash_call_sizes() {  # directory
    env LC_ALL=C CS_TRASH_DIRECTORY="$1" awk -v budget="$CS_TRASH_CALL_BYTES" '
        {
            bytes = length(ENVIRON["CS_TRASH_DIRECTORY"]) + length($0) - index($0, "\t") + 1
            if (held > 0 && sum + bytes > budget) { print held; held = 0; sum = 0 }
            held++
            sum += bytes
        }
        END { if (held > 0) print held }'
}

# Record the entries given (_untracked_entries) as moved to the system trash
# from the worktree, for _retire_trashed_note.
_retire_trashed_set() {  # wt_dir entries
    local listing nl=$'\n'
    listing=$(printf '%s\n' "$2" | _untracked_listing_format all "$1/")
    _RETIRE_TRASHED_COUNT="${listing%%"$nl"*}"
    _RETIRE_TRASHED_LINES="${listing#*"$nl"}"
}

# What _retire_trash_ignored_work moved to the system trash, as a heading
# ending in $1 and one line per entry; nothing when it moved nothing.
_retire_trashed_note() {  # heading_end
    [ -n "${_RETIRE_TRASHED_COUNT:-}" ] || return 0
    printf 'Moved %s ignored %s to the system trash%s:\n%s\n' \
        "${_RETIRE_TRASHED_COUNT% *}" "${_RETIRE_TRASHED_COUNT#* }" "$1" "$_RETIRE_TRASHED_LINES"
}

# <text>, what a tool the retire ran said or a file the run could write
# holds, as the retire prints it: as it is, and when the retire is staged
# (_CS_PLAIN_NAMES), each line, its leading blanks dropped, as a plain name
# (_cs_plain_name) after "<label> (plain): ", as the base's Stop relays the
# output to Claude as it is written and the text can hold names the run
# chose; the label says whose words the line holds.
_retire_shown() {  # label text
    local line out="" nl=$'\n'
    if [ -z "${_CS_PLAIN_NAMES:-}" ]; then
        printf '%s' "$2"
        return 0
    fi
    while IFS= read -r line; do
        line="${line#"${line%%[![:blank:]]*}"}"
        [ -z "$line" ] || out="${out:+$out$nl}$1 (plain): $(_cs_plain_name "$line")"
    done <<< "$2"
    printf '%s' "$out"
}

# Run <command> as it is, and when the retire is staged (_CS_PLAIN_NAMES),
# with what it writes to stderr printed after it as _retire_shown prints it
# under <label>: a tool's words name the run's files as they are. Keeps the
# command's exit status.
_retire_plain_stderr() {  # label command...
    local label="$1" err rc=0
    shift
    if [ -z "${_CS_PLAIN_NAMES:-}" ]; then
        "$@"
        return
    fi
    err=$(mktemp "${TMPDIR:-/tmp}/cs-stderr.XXXXXX") || return 1
    "$@" 2> "$err" || rc=$?
    [ ! -s "$err" ] || printf '%s\n' "$(_retire_shown "$label" "$(cat "$err")")" >&2
    rm -f "$err"
    return "$rc"
}

# Delete the copy a tracked feature's retire made of its records, and the
# copy of an unattended run's files it kept in the base (_unattended_keep_run),
# on any exit before the worktree's removal begins: until then the worktree
# and the run folder hold every file the copies do. Globals because an EXIT
# trap runs after the function's locals are gone.
_retire_drop_copy() {
    [ -z "${_RETIRE_COPY:-}" ] || rm -rf "$_RETIRE_COPY"
    [ -z "${_RETIRE_KEPT_SPARE:-}" ] || _unattended_keep_unmake "$_RETIRE_KEPT_SPARE"
}

# Drop the copy of an unattended run's files the retire kept in the base
# (_unattended_keep_run) when the worktree <wt_dir> and the run folder of
# <name> still hold every file of it: a removal that failed without deleting
# them leaves the next /finish to keep its own, at <task>/ again.
_retire_settle_kept() {  # wt_dir name
    [ -n "${_RETIRE_KEPT:-}" ] || return 0
    _unattended_kept_is_spare "$_RETIRE_KEPT" "$1" "$2" || return 0
    _unattended_keep_unmake "$_RETIRE_KEPT"
    _RETIRE_KEPT=""
}

# Where the retire kept an unattended run's files, as a line that starts with
# a newline, for a refusal once the removal began; nothing when it kept none.
_retire_kept_note() {
    [ -z "${_RETIRE_KEPT:-}" ] || printf '\n%s' "The unattended run's $_KEEP_WHAT kept at $_RETIRE_KEPT."
}

# Print what the retire kept of an unattended run: a line for each file it
# would not copy, then the folder.
_retire_print_kept() {
    local refused
    while IFS= read -r refused; do
        [ -z "$refused" ] || info "The unattended run's $refused, so it is not kept."
    done <<< "$_KEEP_REFUSED"
    [ -z "$_RETIRE_KEPT" ] || info "The unattended run's $_KEEP_WHAT kept at $_RETIRE_KEPT"
}

# Whether git reads <dir> as the top of a checkout. A directory whose removal
# failed part-way is not one once git has forgotten the worktree or deleted
# its .git.
_worktree_is_checkout() {  # dir
    local top
    top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) && [ "$top" -ef "$1" ]
}

# Whether a worktree still holds every record a tracked feature's retire
# copied to <aside> (_capture_tracked_records). Returns 0 when its .cs is
# there and a copy made now holds each file of that one byte for byte, 1 when
# it has no .cs or such a copy lacks a file or holds other bytes of one, and
# 2 when no second copy can be made, which says nothing of what the worktree
# holds: where git reads no checkout, or a record there now refuses the fuse.
_retire_copy_is_spare() {  # wt_dir base_meta task aside
    local again file relative status=0
    [ -d "$1/.cs" ] || return 1
    again=$(mktemp -d "${TMPDIR:-/tmp}/cs-retire-copy.XXXXXX") || return 2
    if ! _capture_tracked_records "$1" "$2" "$3" "$again" > /dev/null 2>&1; then
        rm -rf "$again"
        return 2
    fi
    while IFS= read -r -d '' file; do
        _cs_drop_prefix "$file" "$4/cs/" relative
        cmp -s "$file" "$again/cs/$relative" || status=1
    done < <(find "$4/cs" -type f -print0 2>/dev/null)
    rm -rf "$again"
    return "$status"
}

# Keep the seed globs relative: Bash 3.2 can miss every match when the
# absolute sessions root contains bytes outside the caller locale.
_retire_discard_seeds() (
    cd -P -- "$SESSIONS_ROOT" || return 1
    SESSIONS_ROOT=.
    _spawn_discard_seeds "$1"
)

# Retire an integrated feature worktree: fuse its session records into the
# base (ignored mode), remove the worktree and delete its branch. Backs the
# unadvertised `cs <base> -retire-feature <task> <sha> [--force]` that
# skills/finish/scripts/finish.sh drives after an integrate. It never merges:
# <sha> is the commit /finish landed and must already be reachable from the
# base, and the branch tip must be too, so nothing the base lacks is ever
# discarded. --force is the squash-merged-PR path — the skill passes it only
# on GitHub's evidence that the PR merged, since the branch is then never an
# ancestor — and every other refusal still applies. Every refusal names what
# the user has to do next, in their own words; the skill prints them verbatim.
retire_feature_worktree() (  # base_name task sha [--force] [--staged]
    # Even a quoted path joined to a slash can acquire escape bytes in
    # SJIS. Keep the whole retire (including its EXIT cleanup) in C.
    # Only LC_ALL changes. Restore its exact value or absence for Git,
    # including calls via _cs_git_at. The subshell scopes the git wrapper.
    local -a _retire_git_locale=(-u LC_ALL)
    if [ "${LC_ALL+x}" ]; then _retire_git_locale=("LC_ALL=$LC_ALL"); fi
    local -x LC_ALL=C
    _cs_use_retire_git
    local usage="Usage: cs <base> -retire-feature <task> <sha> [--force] [--staged]"
    [ $# -ge 3 ] || error "$usage"
    local base_name="$1" task="$2" sha="$3" force="" staged=""
    shift 3
    while [ $# -gt 0 ]; do
        case "$1" in
            --force) force=1; shift ;;
            --staged) staged=1; shift ;;
            *) error "$usage" ;;
        esac
    done
    # The base's Stop relays a staged retire's output to Claude as it is
    # written, so every name the run chose prints as a plain name: each name
    # printable prints (_CS_PRINTABLE_AWK), and the text _retire_shown labels.
    [ -z "$staged" ] || export _CS_PLAIN_NAMES=1
    local base_dir
    base_dir=$(_resolve_session_dir "$base_name")
    local wt_name
    wt_name=$(_on_disk_entry_name "$base_name@$task")
    task="${wt_name#*@}"
    local wt_dir="$SESSIONS_ROOT/$wt_name"
    local branch="cs/$task"

    [ -d "$base_dir" ] || error "Base session not found: $base_name"
    [ -d "$wt_dir" ] || error "No worktree for feature '$task' (expected $wt_dir)"
    _finish_progress_begin "$base_dir" "$task"
    _require_base_commit "$base_dir" "$base_name"

    if [ "${CLAUDE_SESSION_NAME:-}" = "$wt_name" ]; then
        error "This is the '$wt_name' conversation itself, and a worktree can't remove the directory it is running in. Close this session, then run /finish $task in '$base_name'."
    fi

    local commit
    commit=$(git -C "$base_dir" rev-parse -q --verify "$sha^{commit}" 2>/dev/null) \
        || error "Commit not found in $base_name: $sha"
    sha="$commit"
    _FINISH_SHA="$sha"
    local tip
    tip=$(git -C "$wt_dir" rev-parse HEAD 2>/dev/null) || error "Not a git checkout: $wt_dir"
    # Without --force the captured commit must be in the base. With it (a
    # squash-merged PR, on GitHub's evidence) that check is skipped, but the
    # branch tip must still be at or behind the captured commit either way:
    # a commit made after the capture is work no landing carried, and
    # deleting the branch would lose it.
    if [ -z "$force" ]; then
        git -C "$base_dir" merge-base --is-ancestor "$sha" HEAD 2>/dev/null \
            || error "$sha is not integrated into $base_name; run /finish $task before retiring"
    fi
    if ! git -C "$base_dir" merge-base --is-ancestor "$tip" "$sha" 2>/dev/null \
        && { [ -n "$force" ] || ! git -C "$base_dir" merge-base --is-ancestor "$tip" HEAD 2>/dev/null; }; then
        local n_after
        n_after=$(git -C "$wt_dir" rev-list --count "$sha..HEAD" 2>/dev/null || echo "?")
        error "$n_after commit(s) on $branch after $sha are not integrated; run /finish $task again before retiring"
    fi

    # --staged runs a stage this base wrote earlier, from its Stop hook, which
    # is no descendant of the base's claude once detached: the stage, written
    # only after the base-lock check below passed, stands in for that
    # ancestry. It must exist and record this very decision.
    local who stage="$base_dir/.cs/local/retire-staged/$task"
    if [ -n "$staged" ]; then
        local force_word=0
        [ -z "$force" ] || force_word=1
        [ "$(cat "$stage" 2>/dev/null)" = "sha: $sha
force: $force_word" ] || error "No stage at $stage records retiring $task at $sha with force=$force_word; run /finish $task to stage it"
    else
        who=$(_foreign_live_base_seats "$base_name" "$base_dir/.cs")
        if [ -n "$who" ]; then
            error "Base session '$base_name' is live elsewhere ($who); run /finish $task from that conversation"
        fi
    fi
    who=$(_foreign_live_seats "$wt_name" "$wt_dir/.cs")
    if [ -n "$who" ]; then
        # A directory can't be removed from under a running Claude, so the
        # decision this retire already made (the commit, --force or not) is
        # staged in the base, and the base's Stop hook runs this entry again
        # once that conversation's lock is gone. Every refusal below runs
        # then as it would now.
        _write_retire_stage "$stage" "$sha" "$force" \
            || error "The feature is landed, but its worktree is still here: the '$wt_name' conversation is live in it ($who), and cs could not stage its removal at $stage. Close that session yourself (/exit there), then run /finish $task here again and it will be removed."
        printf "staged %s %s: the '%s' conversation is live in its worktree (%s); the worktree and branch are removed from this session once that conversation closes\n" \
            "$task" "$sha" "$wt_name" "$who"
        return 0
    fi

    # git worktree remove --force recurses into a mount, so a volume mounted
    # inside the worktree would lose what it holds.
    local mounted
    mounted=$(_volume_mounted_under "$wt_dir") \
        || error "cs could not read the mount table, so it cannot tell whether a volume is mounted inside $wt_dir; refusing to remove the worktree."
    [ -z "$mounted" ] \
        || error "The feature is landed, but its worktree has a volume mounted inside it at $mounted, and removing the worktree would delete what the volume holds. Unmount it, then run /finish $task here again."
    local inside
    inside=$(_live_session_inside "$wt_name")
    case "$inside" in
        'unread '*) error "The feature is landed, but cs cannot read $(_unreadable_session_lock "$SESSIONS_ROOT/${inside#* }/.cs"), so it cannot tell whether session ${inside#* } is live, and its folder lies inside the worktree, which would go with it. Make that file readable, or delete it if ${inside#* } is closed, then run /finish $task here again." ;;
    esac
    [ -z "$inside" ] || who=$(cs_live_seats "$SESSIONS_ROOT/${inside#* }/.cs" PID)
    [ -z "$inside" ] \
        || error "The feature is landed, but session ${inside#* } is live (${who:-PID ${inside%% *}}) and its folder lies inside the worktree, which would go with it. Close ${inside#* }, then run /finish $task here again."

    if _project_tree_is_dirty "$wt_dir"; then
        error "Worktree has uncommitted changes; commit them in $wt_dir first (cs never commits for you)"
    fi
    local hidden
    hidden=$(_hidden_tracked_edits "$wt_dir") \
        || error "Could not list the index of $wt_dir; nothing was removed"
    if [ -n "$hidden" ]; then
        error "Worktree has edits git diff does not show (skip-worktree or assume-unchanged), which removal would destroy; commit them, or undo them and clear the flag (git update-index --no-skip-worktree / --no-assume-unchanged), first:
$hidden"
    fi
    # The mode says what of .cs the record fuse below carries into the base:
    # all of it (ignored), or what the feature left uncommitted, git having
    # carried the rest (tracked). Without one, nothing under .cs is known to
    # survive.
    local mode
    mode=$(_read_local_state "$wt_dir/.cs/local/state" cs_mode)
    case "$mode" in
        tracked|ignored) ;;
        *) error "$wt_dir/.cs/local/state names no cs_mode, so cs cannot tell whether git or the record fuse carries $wt_dir/.cs; nothing was removed. Add the line 'cs_mode: tracked' if git tracks .cs in $base_name, else 'cs_mode: ignored', then run /finish $task again." ;;
    esac
    local wt_untracked
    wt_untracked=$(_worktree_untracked_at_risk "$wt_dir") \
        || error "Could not list the untracked files in $wt_dir; nothing was removed"
    if [ -n "$wt_untracked" ]; then
        local wt_listing wt_count wt_them=them nl=$'\n'
        wt_listing=$(_untracked_listing "$wt_dir" "$wt_untracked") \
            || error "Could not count the untracked files in $wt_dir; nothing was removed"
        wt_count="${wt_listing%%"$nl"*}"
        [ "$wt_count" != "1 file" ] || wt_them=it
        error "Worktree has ${wt_count% *} untracked ${wt_count#* } that removal would destroy; commit or remove $wt_them first:
${wt_listing#*"$nl"}"
    fi
    if [ "$mode" = "ignored" ]; then
        # A locked vault leaves its links dangling, and every record bound
        # for one would read as a conflict to merge or delete by hand; the
        # vault is named first, and mounting it is the remedy.
        local locked
        locked=$(_locked_vault_link "$base_dir/.cs")
        [ -z "$locked" ] \
            || error "cannot fuse the worktree's records: $base_dir/.cs/$locked is locked. Mount it, then retry."
    fi
    local conflicts refusal
    if [ "$mode" = "ignored" ]; then
        conflicts=$(_fuse_conflicts "$wt_dir/.cs" "$base_dir/.cs" "$task") \
            || error "Could not classify the session records in $wt_dir/.cs; nothing was removed"
    else
        conflicts=$(_tracked_record_refusals "$wt_dir" "$base_dir/.cs" "$task") \
            || error "Could not classify the session records in $wt_dir/.cs; nothing was removed"
        case "$conflicts" in
            "vault-locked "*) error "cannot fuse the worktree's records: $base_dir/.cs/${conflicts#vault-locked } is locked. Mount it, then retry." ;;
        esac
    fi
    refusal=$(printf '%s\n' "$conflicts" | _record_refusal_message "$wt_dir" "$base_dir" "$task" "$mode")
    [ -z "$refusal" ] || error "$refusal"
    # Session records the base left uncommitted are no reason to refuse
    # (_project_tree_is_dirty): in tracked mode the integrate that just landed
    # this feature wrote a timeline event there, the removal touches no base
    # file, and the fuse only adds to them.
    if _project_tree_is_dirty "$base_dir"; then
        error "Base session has uncommitted changes; commit them in $base_dir first"
    fi

    # Records are fused only once the worktree is gone: set them aside,
    # remove, then fuse from the copy, so a removal that fails (a locked
    # worktree, say) leaves the base's records untouched, and the retry of
    # one that deleted nothing fuses exactly once. An ignored .cs is
    # moved aside whole and moved back on a failure; of a tracked one, the
    # records the feature left uncommitted are copied (_capture_tracked_records)
    # and the copy is deleted on any exit before the removal begins
    # (_retire_drop_copy), and after a removal that failed only while the
    # worktree is a checkout that still holds each of them
    # (_retire_copy_is_spare).
    # For an ignored .cs the staging directory sits beside the worktree, on
    # its filesystem, so both moves are renames: nothing is half-copied on a
    # failure.
    # A fuse that refuses after the removal would strand the records in the
    # staging directory, so its one refusal is asked before anything moves.
    # Asked whether or not the worktree has a log: a locked vault takes the
    # base's .cs/memory with it, which the fuse writes for any narrative.
    # Claude Code writes the permission rules set in the feature (allow, deny,
    # ask) to its own .claude/settings.local.json, which git does not carry.
    # They go into the base's before the removal; a removal that then fails
    # leaves them there, and the retry's union changes nothing.
    # The files are read only when the rules are carried: one the retire
    # leaves alone is no reason to refuse, whatever it holds.
    local settings carried=0
    _permission_rules_carried "$wt_dir" "$base_dir" || carried=$?
    if [ "$carried" = 3 ]; then
        [ ! -L "$wt_dir/.claude/settings.local.json" ] \
            || error "$wt_dir/.claude/settings.local.json is a link, and cs reads the feature's permission rules only from a file of its own. Nothing was removed. Put the rules in a file there, or delete the link, then run /finish $task again."
        error "$wt_dir/.claude is a link cs cannot follow to a directory inside $wt_dir, and cs reads the feature's permission rules only from a file inside it. Nothing was removed. Replace the link with a directory of the feature's own, or remove it, and commit that, then run /finish $task again."
    fi
    if [ "$carried" = 2 ]; then
        local link missing
        link=$(_settings_link "$base_dir")
        _settings_rules_readable "$wt_dir/.claude/settings.local.json" \
            || error "$wt_dir/.claude/settings.local.json is not one JSON object, or its permissions is not an object, or its permissions.allow, deny or ask is not a list, so cs cannot list the feature's permission rules that $link, a link, does not take. Nothing was removed. Fix it, then run /finish $task again."
        missing=$(_settings_rules_missing "$base_dir/.claude/settings.local.json" "$wt_dir/.claude/settings.local.json") \
            || error "Could not list the feature's permission rules that $link, a link, does not take; nothing was removed"
        [ -z "$missing" ] \
            || info "$link is a link, and cs writes nothing through it. Add by hand the feature's permission rules it lacks that the base needs:
$(_retire_shown rule "$missing")"
    elif [ "$carried" = 0 ]; then
        for settings in "$wt_dir/.claude/settings.local.json" "$base_dir/.claude/settings.local.json"; do
            _settings_rules_readable "$settings" \
                || error "$settings is not one JSON object, or its permissions is not an object, or its permissions.allow, deny or ask is not a list, so cs cannot add the feature's permission rules to $base_dir/.claude/settings.local.json. Nothing was removed. Fix it, then run /finish $task again."
        done
        _carry_permission_rules "$wt_dir" "$base_dir" \
            || error "Could not add the feature's permission rules to $base_dir/.claude/settings.local.json; nothing was removed"
    fi

    local aside=""
    if [ "$mode" = "ignored" ] && ! cs_private_dir "$base_dir/.cs" >/dev/null; then
        # A link here is a vault locked since the vault-link check above;
        # anything else is a .cs/private that is no directory at all, which
        # no mount fixes.
        [ -L "$base_dir/.cs/private" ] \
            || error "cannot fuse the worktree's records: $base_dir/.cs/private is not a directory. Nothing was removed. Move it out of $base_dir/.cs, then run /finish $task again."
        error "cannot fuse the worktree's records: $base_dir/.cs/private is locked. Mount it, then retry."
    fi
    # The removal below runs under the feature's openers' mutex, from the
    # first file it moves to the worktree's end: an open that began after the
    # lock check above would otherwise take session.lock in the middle of it
    # and lose the directory from under its claude. Taken here, the opener
    # waits at the mutex and then finds no worktree. The lock is read once
    # more under it, since a conversation can have reopened meanwhile.
    _cs_lock "$wt_dir/.cs/session.mutex.lock" \
        || error "Could not take the openers' mutex of $wt_dir (another cs is opening or closing it); nothing was removed. Run /finish $task again."
    who=$(cs_live_seats "$wt_dir/.cs" PID)
    if [ -n "$who" ]; then
        _cs_unlock "$wt_dir/.cs/session.mutex.lock"
        _write_retire_stage "$stage" "$sha" "$force" \
            || error "The '$wt_name' conversation reopened its worktree ($who) before the removal, and cs could not stage it again at $stage; nothing was removed. Run /finish $task here again once it closes."
        printf "staged %s %s: the '%s' conversation reopened its worktree (%s) before the removal; the worktree and branch are removed from this session once that conversation closes\n" \
            "$task" "$sha" "$wt_name" "$who"
        return 0
    fi
    # What an unattended run left for a person outlives the worktree and the
    # run folder: copied into the base before anything is removed, and
    # dropped again on any exit before the removal begins (_retire_drop_copy),
    # as the worktree still holds all of it until then.
    if ! _unattended_keep_run "$wt_name" "$base_dir" "$wt_dir"; then
        _cs_unlock "$wt_dir/.cs/session.mutex.lock"
        error "cs could not keep the unattended run's files, so nothing was removed: $_KEEP_ERROR. Fix that, then run /finish $task here again."
    fi
    _retire_plain_stderr "find said" _unattended_notes_unlock "$wt_dir" \
        || warn "cs could not unlock what the unattended run left in $wt_dir, so git worktree remove may fail"
    _RETIRE_KEPT_SPARE="$_RETIRE_KEPT"
    trap '_finish_progress_exit "$?"; _retire_drop_copy' EXIT
    aside="$SESSIONS_ROOT/.retire-$wt_name.$$"
    if [ "$mode" = "tracked" ]; then
        # Before the trash step, so this refusal too leaves every ignored
        # file where it was.
        local captured=0
        if ! mkdir "$aside" 2>/dev/null; then
            _cs_unlock "$wt_dir/.cs/session.mutex.lock"
            error "Could not create $aside to copy the session records of $wt_dir; nothing was removed"
        fi
        _RETIRE_COPY="$aside"
        trap '_finish_progress_exit "$?"; _retire_drop_copy' EXIT
        _capture_tracked_records "$wt_dir" "$base_dir/.cs" "$task" "$aside" || captured=$?
        if [ "$captured" != 0 ]; then
            _cs_unlock "$wt_dir/.cs/session.mutex.lock"
            [ "$captured" != 2 ] \
                || error "The feature's session records changed after cs checked them, so nothing was removed. Run /finish $task again."
            error "Could not copy the session records of $wt_dir; nothing was removed"
        fi
    fi
    # The copy kept the base's directory modes: a directory under a root the
    # owner cannot write would stop both the trash step and git worktree
    # remove partway. The record's roots are checked before any mode
    # changes.
    local import_record bad_record
    import_record=$(_worktree_import_record "$base_dir" "$task")
    if [ -d "$import_record" ]; then
        if ! bad_record=$(_worktree_import_record_check "$import_record" "$wt_dir"); then
            _cs_unlock "$wt_dir/.cs/session.mutex.lock"
            error "$bad_record, so nothing was removed. Delete $import_record to have the retire compare every ignored file of the feature with the base, then run /finish $task again."
        fi
        if ! _worktree_import_writable "$wt_dir" "$import_record/roots"; then
            _cs_unlock "$wt_dir/.cs/session.mutex.lock"
            error "Could not give the owner write access to the directories under the roots $import_record names, which removing the worktree needs; nothing was removed"
        fi
    fi
    _retire_trash_ignored_work "$wt_dir" "$task" "$base_dir"
    local trashed nl=$'\n'
    trashed=$(_retire_trashed_note " before this failed")
    if [ "$mode" = "ignored" ]; then
        mkdir "$aside" 2>/dev/null || error "Could not create $aside to set aside $wt_dir/.cs for the record fuse${trashed:+$nl$trashed}"
        mv "$wt_dir/.cs" "$aside/cs" || { rmdir "$aside" 2>/dev/null; error "Could not set aside $wt_dir/.cs for the record fuse${trashed:+$nl$trashed}"; }
    fi
    # From here the worktree may have lost records, so no exit deletes the
    # copy unasked.
    _RETIRE_COPY="" _RETIRE_KEPT_SPARE=""
    local remove_err
    _unattended_warn_parked_pins "$wt_dir" "${_RETIRE_KEPT:-}" "$base_dir"
    if ! remove_err=$(git -C "$base_dir" worktree remove --force "$wt_dir" 2>&1); then
        remove_err=$(_retire_shown "git said" "$remove_err")
        local delete_flag=-d
        [ -z "$force" ] || delete_flag=-D
        local by_hand="Then run git -C \"$base_dir\" worktree prune and delete the branch with: git -C \"$base_dir\" branch $delete_flag $branch"
        local lacks
        lacks="$base_dir/.cs lacks (a file it has no copy of, or the lines of one that its copy lacks), $(_hand_fuse_rules "$base_dir" "$task")"
        local kept="The worktree still holds every session record the feature left uncommitted, so cs deleted the copy it made of them"
        # The copy of an unattended run's files is dropped as spare only on
        # an arm that leaves a checkout, whose next /finish keeps its own: an
        # arm that leaves none deletes the run folder below, so the copy is
        # then the only one of facts.md and brief.md.
        if [ "$mode" = "ignored" ] && ! _worktree_is_checkout "$wt_dir"; then
            # The records moved out before the removal began, so $aside/cs
            # holds every one; what is left of the worktree takes none back,
            # since no /finish fuses from there again; nor does one remove
            # the run folder, whose files the retire kept.
            _retire_discard_seeds "$wt_name"
            error "git worktree remove failed for $wt_dir after deleting part of it, and what is left is no git checkout, so /finish $task cannot run again. The feature's session records are all at $aside/cs, where cs set them aside before the removal, and the base's records are as they were. Fuse into $base_dir/.cs by hand what $aside/cs holds and $lacks, then delete $aside and what is left of $wt_dir. $by_hand
$remove_err${trashed:+$nl$trashed}$(_retire_kept_note)"
        elif [ "$mode" = "ignored" ]; then
            mv "$aside/cs" "$wt_dir/.cs" \
                || error "git worktree remove failed for $wt_dir, and its session records could not be put back: they are at $aside/cs (move that directory to $wt_dir/.cs by hand)
$remove_err${trashed:+$nl$trashed}$(_retire_kept_note)"
            rmdir "$aside" 2>/dev/null
            kept="Its session records are back in $wt_dir/.cs"
            _retire_settle_kept "$wt_dir" "$wt_name"
        elif ! _worktree_is_checkout "$wt_dir"; then
            # git forgets a worktree whose removal it began, whatever the
            # removal left: no /finish runs there again, so what its .cs
            # still holds reaches the base by hand or not at all.
            local held="$aside/cs holds"
            [ ! -d "$wt_dir/.cs" ] || held="$aside/cs or $wt_dir/.cs holds"
            _retire_discard_seeds "$wt_name"
            error "git worktree remove failed for $wt_dir after deleting part of it, and what is left is no git checkout, so /finish $task cannot run again and cs cannot tell which of the session records the feature left uncommitted are still there. The copy cs made of them is at $aside/cs, and the base's records are as they were. Fuse into $base_dir/.cs by hand what $held and $lacks, then delete $aside and what is left of $wt_dir. $by_hand
$remove_err${trashed:+$nl$trashed}$(_retire_kept_note)"
        else
            _retire_settle_kept "$wt_dir" "$wt_name"
            local spare=0 known="the worktree no longer holds every session record the feature left uncommitted"
            _retire_copy_is_spare "$wt_dir" "$base_dir/.cs" "$task" "$aside" || spare=$?
            [ "$spare" != 2 ] || known="cs could not copy the worktree's session records again, so it cannot tell whether the worktree still holds every one the feature left uncommitted"
            # git deletes what it can before it fails, so the copy can be
            # the only one of a record by now.
            [ "$spare" = 0 ] \
                || error "git worktree remove failed for $wt_dir after deleting part of it, and $known. The copy cs made of them is at $aside/cs, and the base's records are as they were. Fuse into $base_dir/.cs by hand what $aside/cs holds and neither $base_dir/.cs nor $wt_dir/.cs does, $(_hand_fuse_rules "$base_dir" "$task"), then delete $aside. Then put back any tracked file the removal deleted, which leaves every other file as it is, and run /finish $task again: git -C \"$wt_dir\" ls-files -z --deleted | xargs -0 git -C \"$wt_dir\" checkout --
$remove_err${trashed:+$nl$trashed}$(_retire_kept_note)"
            rm -rf "$aside"
        fi
        # A removal that deleted tracked files leaves the next /finish
        # refusing over them.
        local deleted
        if ! deleted=$(git -C "$wt_dir" ls-files --deleted 2>/dev/null) || [ -n "$deleted" ]; then
            error "git worktree remove failed for $wt_dir after deleting part of it. $kept, and the base's records are as they were. Put back any tracked file the removal deleted, which leaves every other file as it is, and run /finish $task again: git -C \"$wt_dir\" ls-files -z --deleted | xargs -0 git -C \"$wt_dir\" checkout --
$remove_err${trashed:+$nl$trashed}$(_retire_kept_note)"
        fi
        error "git worktree remove failed for $wt_dir; nothing was fused or deleted
$remove_err${trashed:+$nl$trashed}$(_retire_kept_note)"
    fi
    [ ! -d "$import_record" ] || rm -rf -- "$import_record" \
        || warn "Could not delete $import_record, the record of the directories cs copied into the retired feature; delete it by hand"
    _cs_unlock "$wt_dir/.cs/session.mutex.lock"
    # The worktree is gone, so what the retire kept of an unattended run is
    # named now, before a step below can fail, and the run folder, whose
    # files it holds, goes with the worktree.
    _retire_print_kept
    _retire_discard_seeds "$wt_name"
    ( fuse_session_records "$aside/cs" "$base_dir/.cs" "$task" ) \
        || error "The worktree $wt_dir is removed, but its session records could not be fused into $base_dir/.cs: they are at $aside/cs. Fuse what is missing by hand, $(_hand_fuse_rules "$base_dir" "$task"), then delete that directory.${trashed:+$nl$trashed}"
    rm -rf "$aside"
    if [ -n "$force" ]; then
        git -C "$base_dir" branch -D "$branch" >/dev/null 2>&1 \
            || warn "Branch $branch was not deleted"
    else
        git -C "$base_dir" branch -d "$branch" >/dev/null 2>&1 \
            || warn "Branch $branch was not deleted (not fully merged?)"
    fi

    _append_record "$base_dir/.cs/timeline.jsonl" \
           --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
           --arg event "worktree-retired" \
           --arg task "$task" \
        '{ts: $ts, event: $event, task: $task}'
    _finish_progress_write retired
    _retire_trashed_note ""
    # A staged run leaves the stage for the base's Stop hook, which reports
    # the outcome and drops it; a direct retire has no hook behind it.
    [ -n "$staged" ] || rm -f "$stage"
    printf 'retired %s %s\n' "$task" "$sha"
)

# Record a retire the base's Stop hook finishes once the feature conversation
# closes: the captured commit and whether --force applied. Backs the stage
# retire_feature_worktree writes while that conversation holds the worktree.
_write_retire_stage() {  # stage_path sha force
    local force=0
    [ -z "$3" ] || force=1
    local parent
    _cs_parent_path "$1" parent
    cs_mkdir_inside "$parent" || return 1
    cs_write_atomic "$1" printf 'sha: %s\nforce: %s\n' "$2" "$force"
}

# The first of a base's vault links (CS_VAULT_LINKS) that dangles, the vault
# it leads into locked, or nothing. private is asked first, so a vault locked
# whole is named by it.
_locked_vault_link() {  # base_meta
    local sub
    for sub in private $CS_VAULT_LINKS; do
        if [ -L "$1/$sub" ] && [ ! -d "$1/$sub" ]; then
            printf '%s\n' "$sub"
            return 0
        fi
    done
}

# Whether _settings_rules_union can read a Claude Code settings file: a
# missing or zero-byte one reads as {}; any other must hold exactly one JSON
# value, an object whose permissions, when present, is an object and whose
# permissions.allow, deny and ask, each when present, are lists. A null is
# present, not absent: the union reads only the first document and takes a
# null for none.
_settings_rules_readable() {  # file
    [ -s "$1" ] || return 0
    jq -s -e 'length == 1 and (.[0] | type == "object"
        and ((has("permissions") | not) or (.permissions | type == "object" and (. as $p
            | all("allow", "deny", "ask"; . as $k | ($p | has($k) | not) or ($p[$k] | type == "array"))))))' "$1" >/dev/null 2>&1
}

# A Claude Code settings file's JSON, or {} for a missing or zero-byte one.
_settings_json_or_empty() {  # file
    if [ -s "$1" ]; then cat "$1"; else printf '{}\n'; fi
}

# The base's settings with each entry of the feature's permissions.allow,
# deny and ask that the base's same list lacks appended after the base's own,
# in the feature's order, once. A list the feature does not add to is left as
# it is, absent or not; every other key of both files is too.
_settings_rules_union() {  # base_settings feature_settings
    _settings_json_or_empty "$1" | jq --slurpfile f "$2" '
        reduce ("allow", "deny", "ask") as $k (.;
            ($f[0].permissions[$k] // []) as $add
            | if $add == [] then . else
                .permissions[$k] = reduce $add[] as $x ((.permissions[$k] // []);
                    if any(.[]; . == $x) then . else . + [$x] end)
              end)'
}

# The rules _settings_rules_union would add to <base_settings> from
# <feature_settings>, one per line as "  <list>: <rule as JSON>", in the
# union's order. A base file _settings_rules_readable refuses holds no rule cs
# can read, so then every rule of the feature's is listed.
_settings_rules_missing() {  # base_settings feature_settings
    local base="$1"
    _settings_rules_readable "$base" || base=/dev/null
    _settings_json_or_empty "$base" | jq -r --slurpfile f "$2" '
        . as $b | ("allow", "deny", "ask") as $k
        | ($b.permissions[$k] // []) as $have
        | (reduce ($f[0].permissions[$k] // [])[] as $x ($have;
              if any(.[]; . == $x) then . else . + [$x] end)) as $all
        | $all[($have | length):][] | "  \($k): \(tojson)"'
}

# How many permission rules a settings file holds, allow, deny and ask
# together, read from stdin.
_settings_rules_count() {
    jq '[(.permissions // {}) | .allow, .deny, .ask | length] | add'
}

# Whether the index of the checkout at <dir> holds .claude/settings.local.json
# in any letter case: a checkout on a volume that folds case puts a tracked
# .claude/Settings.local.json at the path cs reads, as cs_tracked_files_notice
# finds for .cs. A git that cannot answer has not said the file is untracked:
# the retire refuses then, with git's own error, before anything is removed.
# <claude_dir> is the directory a linked .claude leads to, relative to the
# checkout and empty for the checkout itself: git lists the file there, and
# none behind the link.
_settings_tracked() {  # dir [claude_dir]
    local listed why at="${2-.claude}" spec
    spec=":(icase,literal)${at:+$at/}settings.local.json"
    if listed=$(_cs_git_at "$1" ls-files -- "$spec" 2>/dev/null); then
        [ -n "$listed" ]
        return
    fi
    why=$(_cs_git_error_at "$1" ls-files -- "$spec")
    error "cs could not ask git whether it tracks $1/.claude/settings.local.json: $(_cs_git_complaint "$why"). Nothing was removed."
}

# Whether the retire adds the feature's permission rules to the base's
# settings.local.json: the feature has a file, and neither checkout tracks
# one (git carried it with the integrate, or owns the base's copy since, and
# a union would bring back a rule the base dropped or never took). Returns 2
# for a link at the base's path, wherever it points: the link is the user's
# way of sharing the file, and cs writes nothing through it; the retire lists
# the rules the base lacks instead. The same for a link at the base's .claude
# that stays inside the session: git sees no file behind a linked directory,
# tracked or not, so it is a way of sharing the file git cannot answer for.
# One that leads out of the session is left to the union: its write
# (cs_mkdir_inside) refuses it, and a retire with no rule to add writes
# nothing and goes through. A dangling one whose target has no directory to
# resolve reads as staying inside. Returns 3 for a link at the feature's
# path, leading anywhere or nowhere: cs reads the feature's rules only from a
# file of its own, and the retire refuses it. Returns 3 as well for a link at
# the feature's .claude that cs cannot follow to a directory inside the
# worktree: it leads out, or through more links than _cs_write_target
# follows. One cs can follow is read where it leads: a file git tracks there
# is git's to carry, like one tracked at the feature's path, and any other is
# the feature's own.
_permission_rules_carried() {  # wt_dir base_dir
    local dir root
    [ -s "$1/.claude/settings.local.json" ] || [ -L "$1/.claude/settings.local.json" ] || return 1
    ! _settings_tracked "$1" || return 1
    ! _settings_tracked "$2" || return 1
    [ ! -L "$1/.claude/settings.local.json" ] || return 3
    if [ -L "$1/.claude" ]; then
        dir=$(_cs_write_target "$1/.claude") && root=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 3
        case "$dir/" in "$root"/*) ;; *) return 3 ;; esac
        dir="${dir#"$root"}"
        ! _settings_tracked "$1" "${dir#/}" || return 1
    fi
    [ ! -L "$2/.claude/settings.local.json" ] || return 2
    if [ -L "$2/.claude" ] \
        && ! _cs_refuses_write cs_mkdir_inside "$2/.claude" "$2/.claude" 2>/dev/null; then
        return 2
    fi
}

# The link _permission_rules_carried returned 2 for: the base's
# settings.local.json, or else its .claude.
_settings_link() {  # base_dir
    if [ -L "$1/.claude/settings.local.json" ]; then
        printf '%s\n' "$1/.claude/settings.local.json"
    else
        printf '%s\n' "$1/.claude"
    fi
}

# Add the feature's permission rules to the base's settings.local.json
# (_settings_rules_union), creating it when the base has none, for a retire
# _permission_rules_carried says carries them. Writes nothing when the base
# already holds every rule.
_carry_permission_rules() {  # wt_dir base_dir
    local feat="$1/.claude/settings.local.json" base="$2/.claude/settings.local.json" was now
    was=$(_settings_json_or_empty "$base" | _settings_rules_count) || return 1
    now=$(_settings_rules_union "$base" "$feat" | _settings_rules_count) || return 1
    [ "$now" != "$was" ] || return 0
    _make_base_claude_dir "$2" && cs_write_atomic "$base" _settings_rules_union "$base" "$feat"
}

# Make the base's .claude for its settings file. cs_mkdir_inside makes
# directories only inside a .cs, and .claude sits beside it, one level under
# a base checkout that exists. So a .claude that is missing gets the same link
# check and then that one level, never the checkout above it; one that is
# there goes to cs_mkdir_inside for the link check alone, and one the base's
# own claude made in between counts as made.
_make_base_claude_dir() {  # base_dir
    local dir="$1/.claude" err
    if [ -e "$dir" ] || [ -L "$dir" ]; then
        cs_mkdir_inside "$dir"
        return
    fi
    _cs_refuses_write cs_mkdir_inside "$dir" "$1" && return 1
    err=$(mkdir "$dir" 2>&1) || [ -d "$dir" ] || { printf '%s\n' "$err" >&2; return 1; }
}

# Remove the temp worktree and release the mutex on every exit path of
# integrate_feature_worktree, including error's exit 1. Globals because an
# EXIT trap runs after the function's locals are gone.
_integrate_cleanup() {
    # First, while the mutex is still held, settle a landing that ended
    # between setting the base's log lines aside and putting them back.
    _integrate_put_logs_back || true
    if [ -n "${_INTEGRATE_TMP:-}" ]; then
        # Remove if present, then prune regardless: a directory gone with its
        # registration surviving is exactly what prune exists for. A temp
        # that cannot be removed must not abort the handler under set -e:
        # the lock below still has to be released.
        if [ -d "$_INTEGRATE_TMP" ]; then
            git -C "$_INTEGRATE_BASE_DIR" worktree remove --force "$_INTEGRATE_TMP" >/dev/null 2>&1 \
                || { rm -rf "$_INTEGRATE_TMP" 2>/dev/null || :; }
        fi
        git -C "$_INTEGRATE_BASE_DIR" worktree prune >/dev/null 2>&1 || true
    fi
    # A run terminated mid-gate still holds the gate's output log. A log that
    # cannot be removed must not abort the handler under set -e: the lock
    # below still has to be released.
    [ -n "${_INTEGRATE_GATE_LOG:-}" ] && { rm -f "$_INTEGRATE_GATE_LOG" 2>/dev/null || :; }
    # The list of paths the landing changes is read before the gate and again
    # after it, so every exit in between leaves it for this handler.
    [ -n "${_INTEGRATE_TOUCHED:-}" ] && { rm -f "$_INTEGRATE_TOUCHED" 2>/dev/null || :; }
    # A lock already gone must not abort the handler under set -e: the path
    # still has to be forgotten below.
    [ -n "${_INTEGRATE_LOCK:-}" ] && { rm -r "$_INTEGRATE_LOCK" 2>/dev/null || :; }
    # A TERM'd run cleans up twice, from the signal handler and then from EXIT.
    # Forgetting the paths after the first pass keeps the second from removing
    # a lock or temp another integrate has since taken.
    _INTEGRATE_LOCK=""
    _INTEGRATE_TMP=""
    _INTEGRATE_GATE_LOG=""
    _INTEGRATE_TOUCHED=""
    return 0
}

# Set aside what a base left uncommitted in the logs a landing is about to
# change (_landing_carries), given as paths one per line, in
# $SESSIONS_ROOT/.landing-<worktree>.<pid>: each file whole under whole/, and
# under cs/ what follows the base's last commit in it. cs/ appears by one
# rename once every file is copied, so a directory that holds it holds every
# line. _INTEGRATE_CARRY names the directory from its first moment, for
# _integrate_put_logs_back.
_integrate_set_logs_aside() {  # base_dir wt_name paths
    local aside="$SESSIONS_ROOT/.landing-$2.$$" path rel dir
    mkdir "$aside" || return 1
    _INTEGRATE_CARRY="$aside"
    while IFS= read -r path; do
        rel="${path#.cs/}"
        dir=""
        case "$rel" in */*) dir="/${rel%/*}" ;; esac
        mkdir -p "$aside/whole$dir" "$aside/lines$dir" \
            && cp "$1/$path" "$aside/whole/$rel" \
            && _log_after_head "$1" "$rel" "$aside/whole/$rel" "$aside/lines/$rel" \
            || return 1
    done <<< "$3"
    mv "$aside/lines" "$aside/cs"
}

# Settle what _integrate_set_logs_aside set aside, wherever the landing
# stopped. Once the commit in _INTEGRATE_CARRY_ONTO is in the base, each log
# gains its lines back. Before that, each
# log that is no longer what it was gets its whole copy back. Deletes the
# directory when every log is settled; keeps it and says where it is when
# one is not. Forgets the directory first, so once a call has run, settled
# or not, the cleanup handler's call does nothing.
_integrate_put_logs_back() {
    local aside="${_INTEGRATE_CARRY:-}" base="${_INTEGRATE_BASE_DIR:-}" lines rel file landed="" status=0
    [ -n "$aside" ] || return 0
    _INTEGRATE_CARRY=""
    ! git -C "$base" merge-base --is-ancestor "$_INTEGRATE_CARRY_ONTO" HEAD 2>/dev/null || landed=1
    for lines in "$aside/cs/timeline.jsonl" "$aside"/cs/memory/narrative.*.md; do
        [ -f "$lines" ] || continue
        rel="${lines#"$aside/cs/"}"
        file="$base/.cs/$rel"
        if [ -z "$landed" ]; then
            cmp -s "$aside/whole/$rel" "$file" || cs_write_atomic "$file" cat "$aside/whole/$rel" || status=1
        elif [ -s "$lines" ]; then
            _terminate_jsonl "$file"
            cs_append_inside "$file" cat "$lines" || status=1
        fi
    done
    if [ "$status" != 0 ]; then
        warn "Could not put back what the narrative and timeline of $base held uncommitted. $aside holds it: each file as it was under whole/, and under cs/ the lines past its last commit. Put back what $base/.cs lacks, then delete $aside" >&2
        return 1
    fi
    rm -rf "$aside"
}

# Integrate a feature worktree's captured commit into the base session while
# the feature stays open: merge base HEAD + <sha> in a temporary detached
# worktree, run the gates there, fast-forward the base onto the result. Removes
# nothing — the worktree, the branch and the feature session all remain until
# retire_feature_worktree, the same skill's closing step. Backs the unadvertised
# `cs <base> -integrate-feature <task> <sha> [--from-remote] -- <gate...>`
# that skills/finish/scripts/finish.sh drives. Every refusal is an error that
# names the next command.
integrate_feature_worktree() {  # base_name task sha [--from-remote [--ci-green]] -- gate...
    local usage="Usage: cs <base> -integrate-feature <task> <sha> [--from-remote [--ci-green]] -- <gate command...>"
    [ $# -ge 3 ] || error "$usage"
    local base_name="$1" task="$2" sha="$3"
    shift 3
    local from_remote="" ci_green=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --from-remote) from_remote=1; shift ;;
            # The caller vouches that the PR's checks passed on the landing
            # commit; the entry has no GitHub access and never infers it.
            --ci-green) ci_green=1; shift ;;
            --) shift; break ;;
            *) error "$usage" ;;
        esac
    done
    [ -z "$ci_green" ] || [ -n "$from_remote" ] || error "$usage (--ci-green needs --from-remote: it describes the landing commit's checks on origin)"
    [ $# -gt 0 ] || error "$usage (a gate command is required; pass -- true to run none)"

    local base_dir wt_dir wt_name branch
    base_dir=$(_resolve_session_dir "$base_name")
    wt_name=$(_on_disk_entry_name "$base_name@$task")
    task="${wt_name#*@}"
    wt_dir="$SESSIONS_ROOT/$wt_name"
    branch="cs/$task"
    [ -d "$base_dir" ] || error "Base session not found: $base_name"
    [ -d "$wt_dir" ] || error "No worktree for feature '$task' (expected $wt_dir)"
    _finish_progress_begin "$base_dir" "$task"
    _require_base_commit "$base_dir" "$base_name"
    # Herestring, not a pipe: grep -q's early exit would SIGPIPE the writer
    # and pipefail would read that as "not registered".
    local features
    features=$(_worktree_features "$base_name")
    grep -qxF -- "$task" <<< "$features" \
        || error "$wt_dir is not a registered worktree of $base_name (see: git -C \"$base_dir\" worktree list)"

    # Only the base lock matters: the feature worktree is never touched, so
    # its conversation may stay open. A live base that is not this
    # conversation is a refusal, never a wait.
    local who
    who=$(_foreign_live_base_seats "$base_name" "$base_dir/.cs")
    [ -z "$who" ] || error "Base session '$base_name' is live elsewhere ($who); run /finish $task from that conversation"

    local commit
    commit=$(git -C "$base_dir" rev-parse -q --verify "$sha^{commit}" 2>/dev/null) \
        || error "Commit not found in $base_name: $sha"
    sha="$commit"
    _FINISH_SHA="$sha"
    # Before the split: a detached base has no branch to land on either way,
    # and the ff-only would move a detached HEAD while the branch stays put.
    local base_branch
    base_branch=$(git -C "$base_dir" symbolic-ref -q --short HEAD 2>/dev/null) \
        || error "Base checkout is detached; check out the branch to land on (for a PR, the branch it targets), then re-run"
    if [ -n "$from_remote" ]; then
        git -C "$base_dir" merge-base --is-ancestor "$sha" "refs/remotes/origin/$base_branch" 2>/dev/null \
            || error "$sha is not reachable from origin/$base_branch; run: git -C \"$base_dir\" fetch origin, then check the PR's base branch"
    else
        git -C "$base_dir" merge-base --is-ancestor "$sha" "$branch" 2>/dev/null \
            || error "$sha is not reachable from $branch; capture the feature HEAD again"
    fi
    # Nothing to land: the record gains no step, and the retire that follows
    # writes the outcome.
    if git -C "$base_dir" merge-base --is-ancestor "$sha" HEAD 2>/dev/null; then
        printf 'already-integrated %s %s\n' "$task" "$sha"
        return 0
    fi
    _finish_progress_write started

    if _project_tree_is_dirty "$base_dir"; then
        error "Base session has uncommitted changes; commit them in $base_dir first"
    fi
    local git_dir common
    git_dir=$(_git_path_abs "$base_dir" --git-dir) || error "Not a git checkout: $base_dir"
    common=$(_git_path_abs "$base_dir" --git-common-dir) || error "Not a git checkout: $base_dir"
    if git -C "$base_dir" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 \
        || [ -d "$git_dir/rebase-merge" ] || [ -d "$git_dir/rebase-apply" ]; then
        error "Base checkout has a merge or rebase in progress; finish or abort it, then re-run"
    fi

    # The mutex the autosave hook honours (hooks/autosave-commits.sh spells
    # the same path). Per-CHECKOUT, not per-clone: the base is always a main
    # checkout, so its --git-dir is the common dir, while a feature
    # worktree's autosave takes its own private gitdir's lock and never
    # contends with this integrate — the feature conversation stays open and
    # keeps snapshotting throughout a gate run. An existing directory is a
    # refusal, never stolen: a stale one is the user's to inspect and remove
    # (cs -doctor names it).
    local lock="$git_dir/cs/integrate.lock"
    mkdir -p "$git_dir/cs"
    # The base's own autosave takes this same lock for the length of one tree
    # write, so a refusal on the first try is far more often a snapshot in
    # flight than another integrate. Five tries a second apart outlast that
    # and still refuse promptly on a genuinely held lock.
    local tries=0
    while ! cs_take_dir_lock "$lock"; do
        tries=$((tries + 1))
        if [ "$tries" -ge 5 ]; then
            error "Another integrate or an in-flight autosave holds $lock; wait a few seconds and re-run. Remove that directory only if it persists with no cs running"
        fi
        sleep 1
    done
    _INTEGRATE_LOCK="$lock"
    _INTEGRATE_BASE_DIR="$base_dir"
    _INTEGRATE_TMP=""
    _INTEGRATE_GATE_LOG=""
    _INTEGRATE_TOUCHED=""
    _INTEGRATE_CARRY=""
    _INTEGRATE_CARRY_ONTO=""
    # EXIT alone is not enough: a TERM/INT'd bash skips the EXIT trap
    # (measured: exit 143, no cleanup), stranding the mutex and the temp.
    # Same shape as lib/75-launch.sh:112-113. Armed before the pid write: a
    # write that fails under set -e must still release the directory. The
    # progress handler goes first, while $? is still the exit status.
    trap '_finish_progress_exit "$?"; _integrate_cleanup' EXIT
    trap '_integrate_cleanup; exit 130' INT TERM
    # The holder's pid, for cs -doctor's liveness check. Inside the lock, so
    # the directory and its evidence are created and removed together; the
    # autosave hook's own brief hold records nothing and releases with rmdir.
    echo "$$" > "$lock/pid"

    _integrate_in_temp "$base_dir" "$wt_dir" "$task" "$sha" "$common" "$from_remote" "$ci_green" "$@"
}

# The mutation half of integrate_feature_worktree, entered with the mutex
# held and the cleanup trap armed: merge base HEAD + <sha> in a temporary
# detached worktree under $TMPDIR, run the gate argv there, then
# fast-forward the base onto the result. The fast-forward is the atomic
# "base has not moved" check; a red gate or a conflict leaves base exactly
# as it was. No hook of the project fires inside the temp (core.hooksPath
# points at an empty directory for the add and the merge): the gate argv is
# the project's gate, run explicitly.
_integrate_in_temp() {  # base_dir wt_dir task sha common from_remote ci_green gate...
    local base_dir="$1" wt_dir="$2" task="$3" sha="$4" common="$5" from_remote="$6" ci_green="$7"
    shift 7

    local B
    B=$(git -C "$base_dir" rev-parse HEAD)
    # Before 2a92ac67 the temp lived under <common>/cs/finish/, so a run killed
    # then can have left a <task>.<pid> directory there. Nothing reads that
    # path any more, and removing it would mean cs deleting inside an adopted
    # repo's .git for no change in behaviour (#838). Leave it; do not add a sweep.
    # Outside any .git directory: tools refuse to serve or read files under
    # one (Vite's server.fs.deny holds **/.git/**, so a vitest browser run in
    # the temp never connects and the gate goes red for where it ran). An
    # empty directory, which git worktree add fills.
    local tmp
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cs-finish-$task.XXXXXX") \
        || error "Could not create a temporary directory for the integrate under ${TMPDIR:-/tmp}"
    # Armed as soon as the directory exists, before the add: an add that fails
    # half-way leaves a directory and a registration behind, and only a
    # _INTEGRATE_TMP the cleanup can see gets them removed. The cleanup
    # removes a directory that never became a worktree and prunes either way.
    _INTEGRATE_TMP="$tmp"
    # /dev/null is not a directory on BSD, so hooks are silenced with a real
    # empty one.
    local no_hooks
    no_hooks=$(mktemp -d "${TMPDIR:-/tmp}/cs-nohooks.XXXXXX")
    if ! git -C "$base_dir" -c core.hooksPath="$no_hooks" worktree add --detach "$tmp" "$B" >/dev/null 2>&1; then
        rmdir "$no_hooks"
        error "git worktree add failed for $tmp"
    fi

    local mode
    mode=$(_read_local_state "$wt_dir/.cs/local/state" cs_mode)
    if [ "$mode" = "tracked" ]; then
        _setup_merge_attributes_clone_local "$base_dir" "$common"
        _warn_memory_index_changed "$base_dir" "$sha"
    fi

    # --no-ff locally: the merge commit names the feature and is the audit
    # trail /finish leaves, and it gives the retire verb's ancestor check
    # something to find. --from-remote: the landing commit already exists on
    # origin and names the PR, so a fast-forward is the right shape there.
    local sha7 merge_status=0
    sha7=$(printf '%s' "$sha" | cut -c1-7)
    _finish_progress_write merging
    if [ -n "$from_remote" ]; then
        git -C "$tmp" -c core.hooksPath="$no_hooks" merge --no-edit "$sha" >/dev/null 2>&1 || merge_status=$?
    else
        git -C "$tmp" -c core.hooksPath="$no_hooks" merge --no-ff --no-edit \
            -m "Merge feature $task ($sha7)" "$sha" >/dev/null 2>&1 || merge_status=$?
    fi
    # The merge commit this integrate will land, read before the gate runs.
    # Everything after the gate is measured against it: what lands is this
    # commit, never whatever the temp holds when the gate is done.
    # The merged MEMORY.md gains the pointers of either side it lacks.
    # merge=ours keeps the base's when both sides changed it, so a pointer to
    # a topic only the feature indexed is appended. A feature that merged the
    # base in makes the base an ancestor, and the merge then takes the
    # feature's copy whole, so a base pointer it lacks is appended too, unless
    # the merged tree has no such topic file or its memory archive holds the
    # pointer: the feature deleted the topic or archived the pointer, and
    # that stands. The result is folded into the merge commit, so it lands
    # with it. A --from-remote landing is origin's commit, left as is.
    if [ "$merge_status" = 0 ] && [ "$mode" = "tracked" ] && [ -z "$from_remote" ] \
        && git -C "$tmp" cat-file -e "HEAD:.cs/memory/MEMORY.md" 2>/dev/null; then
        local index="$tmp/.cs/memory/MEMORY.md" feature_index base_index added kept=0
        feature_index=$(mktemp "${TMPDIR:-/tmp}/cs-memory-index.XXXXXX")
        base_index=$(mktemp "${TMPDIR:-/tmp}/cs-memory-index.XXXXXX")
        if ! {
            { ! git -C "$tmp" cat-file -e "$B:.cs/memory/MEMORY.md" 2>/dev/null \
                  || git -C "$tmp" show "$B:.cs/memory/MEMORY.md" > "$base_index"; } \
                && kept=$(_append_missing_memory_pointers "$base_index" "$index") \
                && { ! git -C "$tmp" cat-file -e "$sha:.cs/memory/MEMORY.md" 2>/dev/null \
                     || git -C "$tmp" show "$sha:.cs/memory/MEMORY.md" > "$feature_index"; } \
                && added=$(_append_missing_memory_pointers "$feature_index" "$index")
        }; then
            rm -f "$feature_index" "$base_index"; rmdir "$no_hooks"
            error "Could not carry the MEMORY.md pointers of the base and the feature into the merge in $tmp; base untouched"
        fi
        rm -f "$feature_index" "$base_index"
        if ! git -C "$tmp" diff --quiet HEAD -- .cs/memory/MEMORY.md; then
            git -C "$tmp" add -- .cs/memory/MEMORY.md \
                && git -C "$tmp" -c core.hooksPath="$no_hooks" commit -q --amend --no-edit >/dev/null \
                || { rmdir "$no_hooks"; error "Could not commit the MEMORY.md pointers in $tmp; base untouched"; }
        fi
        [ "$kept" = 0 ] || info "MEMORY.md: kept $kept base pointer(s) the feature's copy lacked"
        [ "$added" = 0 ] || info "MEMORY.md: appended $added pointer(s) from the feature (base lines kept)"
    fi
    local M=""
    [ "$merge_status" = 0 ] && M=$(git -C "$tmp" rev-parse HEAD)
    if [ "$merge_status" != 0 ]; then
        rmdir "$no_hooks"
        local conflicts base_branch advice
        conflicts=$(git -C "$tmp" diff --name-only --diff-filter=U 2>/dev/null || true)
        base_branch=$(git -C "$base_dir" symbolic-ref -q --short HEAD 2>/dev/null || echo HEAD)
        if [ -n "$from_remote" ]; then
            # Nothing of the feature's is in this conflict: it is the base's
            # own commits against what origin carries, so the feature worktree
            # is the wrong place to fix it.
            advice="Resolve it in the base (git -C \"$base_dir\" merge origin/$base_branch): the conflict is between $base_dir's local commits and origin's $base_branch, not with the feature. Then re-run /finish $task"
        else
            advice="Resolve on the feature branch (git merge $base_branch in $wt_dir), then re-run /finish $task"
        fi
        error "Merge of $sha conflicts with $base_dir at $B; base untouched. Conflicting paths:
${conflicts:-(none reported; see git -C \"$tmp\" status)}
$advice"
    fi
    # An untracked file in the base at a path the merge touches, or an
    # uncommitted change to a session record the merge touches, passes
    # _project_tree_is_dirty and the temp merge itself, then aborts the
    # ff-only landing, which reads as the base having moved. Caught
    # here, before the gate spends any cost on a doomed landing. Lines a
    # narrative or the timeline gained are no reason to refuse: the landing
    # carries them, once the gate is through.
    local overwrites entry collisions="" changed=""
    _INTEGRATE_TOUCHED=$(mktemp "${TMPDIR:-/tmp}/cs-touched.XXXXXX")
    git -C "$tmp" diff --name-only "$B" HEAD > "$_INTEGRATE_TOUCHED"
    overwrites=$(_landing_overwrites "$base_dir" "$_INTEGRATE_TOUCHED" "$M") \
        || { rmdir "$no_hooks"; error "Could not list the uncommitted files in $base_dir; base untouched"; }
    while IFS= read -r entry; do
        case "$entry" in
            "untracked "*) collisions="$collisions${collisions:+$'\n'}${entry#untracked }" ;;
            "changed "*) changed="$changed${changed:+$'\n'}${entry#changed }" ;;
        esac
    done <<< "$overwrites"
    if [ -n "$collisions" ]; then
        rmdir "$no_hooks"
        error "Untracked files in $base_dir collide with paths the feature adds; base untouched. Colliding paths:
$collisions
Move or delete these untracked files in $base_dir, then re-run /finish $task"
    fi
    if [ -n "$changed" ]; then
        rmdir "$no_hooks"
        error "Uncommitted changes in $base_dir are on paths the feature also changes, and landing would overwrite them; base untouched. Paths:
$changed
Commit them in $base_dir (cs leaves session records for you to commit), then re-run /finish $task"
    fi
    # Submodules after the merge, so the gates see the MERGED gitlinks: a
    # feature that adds or bumps a submodule is otherwise gated against
    # absent or stale contents.
    if [ -f "$tmp/.gitmodules" ]; then
        git -C "$tmp" -c core.hooksPath="$no_hooks" submodule update --init --recursive -q >/dev/null 2>&1 \
            || { rmdir "$no_hooks"; error "submodule update failed in $tmp"; }
    fi
    rmdir "$no_hooks"

    # A remote landing whose base has nothing origin lacks fast-forwards onto
    # the PR's landing commit; the temp holds exactly that tree. When the
    # caller vouches (--ci-green) that origin's checks passed on that very
    # commit, a local gate would only repeat them in a checkout without the
    # project's gitignored dependencies, so skip it and say so. A base carrying
    # its own commits makes a merge those checks never saw, and then the gate
    # runs.
    local gate_skipped="" B7
    B7=$(printf '%s' "$B" | cut -c1-7)
    if [ -n "$from_remote" ] && [ -n "$ci_green" ] \
        && git -C "$base_dir" merge-base --is-ancestor "$B" "$sha" 2>/dev/null; then
        gate_skipped=1
        echo "gate skipped: $base_dir at $B7 fast-forwards onto $sha7, whose checks passed on origin; nothing local to test"
    fi
    if [ -z "$gate_skipped" ]; then
        # `-- true` is how the caller says there is no gate: nothing worth a
        # band runs, so only a real gate is a step of the record.
        if [ $# -ne 1 ] || [ "$1" != true ]; then
            _FINISH_GATE_STARTED=$(date +%s)
            _finish_progress_write gate
        fi
        # A global, so _integrate_cleanup removes it when the run is
        # terminated mid-gate.
        _INTEGRATE_GATE_LOG=$(mktemp "${TMPDIR:-/tmp}/cs-gate.XXXXXX")
        # </dev/null: a gate that reads stdin would otherwise consume whatever
        # cs was given and block a non-interactive run forever.
        if ! (cd -- "$tmp" && "$@") > "$_INTEGRATE_GATE_LOG" 2>&1 < /dev/null; then
            cat "$_INTEGRATE_GATE_LOG" >&2
            rm -f "$_INTEGRATE_GATE_LOG"
            _INTEGRATE_GATE_LOG=""
            error "Gate failed in $tmp (output above); base $base_dir untouched at $B
The gate ran in a clean checkout of the merged commit: gitignored files (installed dependencies, .env, build output) are not there. A gate that needs them must create them first, e.g. -- sh -c 'npm ci && npm test'"
        fi
        rm -f "$_INTEGRATE_GATE_LOG"
        _INTEGRATE_GATE_LOG=""
    fi

    # A green gate that changed the temp is still a refusal. What lands is M,
    # so a file the gate wrote is either dropped on the floor or — once the
    # gate commits it — rides into the base unreviewed. Generated output
    # belongs on the feature branch, committed by the person who ran the build.
    local gate_head gate_dirt tampered
    gate_head=$(git -C "$tmp" rev-parse HEAD 2>/dev/null || echo "")
    gate_dirt=$(git -C "$tmp" status --porcelain --untracked-files=no 2>/dev/null || true)
    tampered=""
    if [ -n "$gate_dirt" ]; then
        tampered="tracked files or submodules changed:
$gate_dirt"
    fi
    if [ "$gate_head" != "$M" ]; then
        tampered="${tampered:+$tampered
}HEAD moved to ${gate_head:-(unreadable)}"
    fi
    if git -C "$tmp" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
        tampered="${tampered:+$tampered
}a merge is in progress"
    fi
    if [ -n "$tampered" ]; then
        error "The gate changed the temp checkout; base $base_dir untouched at $B. What the gate changed:
$tampered
Commit the generated output on the feature branch, then re-run /finish $task"
    fi

    # Re-verify the base immediately before landing. --ff-only alone is not
    # the "base unchanged" check: a base reset to an ancestor of B still
    # fast-forwards, and unrelated tracked dirt survives one. The residual
    # window between this check and the merge is the one race left; the
    # mutex keeps cs's own writer (the autosave hook) out of it.
    if [ "$(git -C "$base_dir" rev-parse HEAD)" != "$B" ]; then
        error "Base $base_dir moved during the gates (was $B, now $(git -C "$base_dir" rev-parse --short HEAD)); re-run /finish $task"
    fi
    if _project_tree_is_dirty "$base_dir" || git -C "$base_dir" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
        error "Base $base_dir changed during the gates (uncommitted changes or a merge in progress); commit or abort, then re-run /finish $task"
    fi
    # A session record or an untracked file written while the gate ran is in
    # the way only when the landing changes that path.
    overwrites=$(_landing_overwrites "$base_dir" "$_INTEGRATE_TOUCHED" "$M") \
        || error "Could not list the uncommitted files in $base_dir; base untouched at $B"
    local carried="" refused=""
    while IFS= read -r entry; do
        case "$entry" in
            "") ;;
            "carried "*) carried="$carried${carried:+$'\n'}${entry#carried }" ;;
            *) refused="$refused${refused:+$'\n'}${entry#* }" ;;
        esac
    done <<< "$overwrites"
    if [ -n "$refused" ]; then
        error "Base $base_dir changed during the gates on paths the feature also changes; base untouched at $B. Paths:
$refused
Commit them in $base_dir (cs leaves session records for you to commit), then re-run /finish $task"
    fi
    # Fast-forward BEFORE removing the temp: until then the merge commit is
    # reachable only from the temp's detached HEAD.
    local R ff_err ff_status=0
    R="$M"
    # The fast-forward refuses over the lines the base's narrative and
    # timeline hold uncommitted where the feature changed those files too.
    # They are set aside, the files go back to the base's last commit, and
    # the lines are put back once the feature's are in. An exit before the
    # fast-forward puts the files back as they were, and one after it
    # appends the lines (_integrate_cleanup).
    if [ -n "$carried" ]; then
        local -a carried_paths=()
        while IFS= read -r entry; do carried_paths+=("$entry"); done <<< "$carried"
        _INTEGRATE_CARRY_ONTO="$R"
        _integrate_set_logs_aside "$base_dir" "${wt_dir##*/}" "$carried" \
            && git -C "$base_dir" checkout -q HEAD -- "${carried_paths[@]}" \
            || error "Could not set aside the lines the narrative and timeline of $base_dir hold uncommitted; base untouched at $B"
    fi
    _finish_progress_write fast-forward
    ff_err=$(git -C "$base_dir" merge --ff-only "$R" 2>&1 >/dev/null) || ff_status=$?
    if [ "$ff_status" != 0 ]; then
        error "Base $base_dir moved or changed during the gates (was $B); re-run /finish $task
${ff_err:-(no output from git merge --ff-only)}"
    fi
    # The base's landing is the one merge that runs with the project's hooks
    # live — it is the user's checkout, and a post-merge hook is entitled to
    # fire there. One that commits leaves base past the commit cs landed, so
    # read HEAD back and report where the base actually is.
    local landed
    landed=$(git -C "$base_dir" rev-parse HEAD)
    if [ "$landed" != "$R" ]; then
        warn "A post-merge hook moved $base_dir to $landed after landing $R"
    fi
    _integrate_put_logs_back \
        || error "$sha is landed in $base_dir at $landed, but its narrative and timeline lack the lines set aside for the landing (above)"
    # Keep _INTEGRATE_TMP until the removal is verified, so the EXIT cleanup
    # still has the path if this removal fails; a leftover temp is reported,
    # never silently forgotten.
    if git -C "$base_dir" worktree remove --force "$tmp" >/dev/null 2>&1; then
        _INTEGRATE_TMP=""
    else
        warn "Temporary worktree $tmp could not be removed; run: git -C \"$base_dir\" worktree remove --force \"$tmp\""
    fi

    # The feature's tree has landed in the base, and nothing has scanned it
    # since the base opened: a link the feature committed here is refused
    # by the append, never written through.
    _append_record "$base_dir/.cs/timeline.jsonl" \
           --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
           --arg event "feature-integrated" \
           --arg task "$task" \
           --arg sha "$sha" \
           --arg result "$landed" \
        '{ts: $ts, event: $event, task: $task, sha: $sha, result: $result}'
    _finish_progress_write landed result "$landed"
    printf 'integrated %s %s -> %s\n' "$task" "$sha" "$landed"
}

# Append one JSONL file onto another, keeping every record on its own line. A
# process killed mid-write leaves a last line with no newline; a bare `cat >>`
# then splices two records into one, and the tolerant per-line reader
# (`fromjson? // empty` in run_conversations) drops BOTH the splice and the
# record that followed it. Terminating on either side costs one byte and keeps
# the loss at zero. Fails, appending nothing, when a link takes <dst> out of
# its session.
_append_jsonl() {  # src dst
    local src="$1" dst="$2"
    [ -f "$src" ] || return 0
    _terminate_jsonl "$dst"
    cs_append_inside "$dst" cat "$src" || return 1
    _terminate_jsonl "$dst"
}

# A log fused onto another starts on a line of its own.
_blank_line_then_cat() {  # file
    echo ""
    cat "$1"
}

# Append to the base's memory index each "- [title](target)" pointer of the
# feature's index whose target the base index does not name, once per target,
# and print how many were appended. The base's own lines stay as they are (a
# pointer both sides reworded keeps the base wording); only a pointer to a
# topic the base has never indexed is added, so it is not lost at /finish.
# A pointer the base's memory archive (reference_memory_archive.md beside the
# index) names is indexed there: /wrap's memory pass moved it out of
# MEMORY.md, and it stays out. Given the two archives, it folds the archive
# the same way: the base archive is then both files it reads.
# A pointer whose topic file is not beside the base index is left out: the
# base deleted that topic after the feature branched, and the deletion stands.
# Fails, appending nothing, when a link takes the base index out of its
# session: a feature can commit MEMORY.md as a link, and a merge installs it.
_append_missing_memory_pointers() {  # feature_index base_index
    local src="$1" dst="$2" have="$2" archive missing dir target pointer
    _cs_parent_path "$dst" dir
    archive="$dir/reference_memory_archive.md"
    [ -f "$src" ] || { printf '0'; return 0; }
    [ -f "$dst" ] || have=/dev/null
    [ -f "$archive" ] || archive=/dev/null
    # Bytes, not characters: the index is UTF-8 in any locale, and awk stops
    # on a line a multibyte locale cannot decode. Every file but the last
    # (the feature's index) names targets the base already indexes.
    missing=$(env LC_ALL=C awk '
        function target(s) {
            if (s !~ /^- \[/ || !match(s, /]\([^)]*\)/)) return ""
            return substr(s, RSTART + 2, RLENGTH - 3)
        }
        FILENAME != ARGV[ARGC - 1] { t = target($0); if (t != "") seen[t] = 1; next }
        { t = target($0); if (t == "" || (t in seen)) next; seen[t] = 1; print t "\t" $0 }
    ' "$have" "$archive" "$src") || return 1
    local entry kept="" tab="	"
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        _cs_split_first "$entry" "$tab" target pointer
        [ -f "$dir/$target" ] || continue
        kept="$kept$pointer"$'\n'
    done <<< "$missing"
    missing=$(printf '%s' "$kept")
    [ -n "$missing" ] || { printf '0'; return 0; }
    _terminate_jsonl "$dst"
    cs_append_inside "$dst" printf '%s\n' "$missing" || return 1
    printf '%s' "$(printf '%s\n' "$missing" | wc -l | tr -d ' ')"
}

# Print the record of the copy the create put at <rel> in a feature's .cs,
# nothing when the create put no file there (or one it could not record).
# Fails when a record may be there and cannot be read: a directory on its way
# cannot be searched, or the record cannot be read. Answering "the feature
# wrote it" then would bring a file the base deleted back, or call a copy
# the feature never touched an edit.
_inherited_sum() {  # feature_meta rel
    local record dir rest
    _inherited_record_path "$1" "$2"
    record="$_CS_INHERITED_RECORD"
    dir="$1/local"
    _cs_drop_prefix "$record" "$dir/" rest
    local part
    while _cs_next_component "$rest" part rest; do
        dir="$dir/$part"
        [ -e "$dir" ] || [ -L "$dir" ] || return 0
        [ -d "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ] || return 1
    done
    [ -e "$record" ] || [ -L "$record" ] || return 0
    cat "$record"
}

# What the record fuse does with one file of a feature's .cs, given relative
# to it, against the base's .cs:
#   carry    the base has no file there: it gets the feature's
#   restore  the same, for a copy the create handed over, the base deleted
#            and the feature edited: the edit comes back, named
#   replace  the create handed over a copy, the feature edited it and the base
#            did not: the feature's version replaces the base's, named
#   skip     nothing to carry: the base holds the same bytes, or the feature
#            left the copy it was handed as it was
#   conflict carrying it would overwrite a different file in the base, the
#            base holds a file where it needs a directory or a link that
#            takes it out of the session, or it is a link or not a regular
#            file
# Fails when the record of the copy, or the file, cannot be read.
_fuse_verdict() {  # feature_meta base_meta rel
    local was
    if [ -L "$1/$3" ] || [ ! -f "$1/$3" ]; then echo conflict; return 0; fi
    was=$(_inherited_sum "$1" "$3") || return 1
    _record_verdict "$1" "$2" "$3" "$was"
}

# _fuse_verdict's answer for a file whose earlier copy has the record <was>
# ("<cksum> <bytes>"), or none when the feature wrote the file itself. With
# <delivered>, the answer for a base that holds that earlier copy at <rel>,
# or no file there when there is none, whatever it holds now: a landing is
# about to leave it so.
_record_verdict() {  # feature_meta base_meta rel was [delivered]
    local src="$1/$3" dst="$2/$3" was="$4" now
    if [ -L "$src" ] || [ ! -f "$src" ]; then echo conflict; return 0; fi
    if [ -n "$was" ]; then
        now=$(cksum < "$src") || return 1
        if [ "$now" = "$was" ]; then echo skip; return 0; fi
    fi
    if _fuse_path_blocked "$2" "$3"; then echo conflict; return 0; fi
    if [ -n "${5:-}" ]; then
        if [ -n "$was" ]; then echo replace; else echo carry; fi
        return 0
    fi
    if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
        if [ -n "$was" ]; then echo restore; else echo carry; fi
        return 0
    fi
    if [ -L "$dst" ] || [ ! -f "$dst" ]; then echo conflict; return 0; fi
    if cmp -s "$src" "$dst"; then echo skip; return 0; fi
    if [ -n "$was" ] && [ "$(cksum < "$dst")" = "$was" ]; then echo replace; else echo conflict; fi
}

# Whether the fuse cannot make the directories on the way to <rel> in the
# base's .cs. It makes them with cs_mkdir_inside, which cannot make one where
# the base holds a file or a dangling link, refuses to make a new directory
# named .cs (_cs_mkdir_spelling_refused), and refuses one a link takes out of
# the session. A link that stays inside (an encrypted session's .cs/memory,
# say) is a directory like any other.
_fuse_path_blocked() {  # base_meta rel
    local dir="$1" rest="$2" near="$1" linked="" missing=""
    local part
    while _cs_next_component "$rest" part rest; do
        dir="$dir/$part"
        [ ! -L "$dir" ] || linked=1
        if [ -e "$dir" ]; then
            [ -d "$dir" ] || return 0
            near="$dir"
        elif [ -L "$dir" ]; then
            return 0
        else
            missing=1
            break
        fi
    done
    _cs_parent_path "$2" part
    if [ -n "$missing" ] && _cs_mkdir_spelling_refused "$1/$part" "$near"; then
        return 0
    fi
    [ -n "$linked" ] && _cs_refuses_write cs_mkdir_inside "$1/$2" "$near" 2>/dev/null
}

# Whether fuse_session_records cannot merge the feature's <rel> into the
# base's <dst_rel>: it merges only a regular file, into a regular file or
# none, at the end of a path _fuse_path_blocked lets it make.
_fuse_merge_blocked() {  # feature_meta base_meta rel dst_rel
    local dst="$2/$4"
    if [ -L "$1/$3" ] || [ ! -f "$1/$3" ]; then return 0; fi
    if _fuse_path_blocked "$2" "$4"; then return 0; fi
    if [ -L "$dst" ]; then return 0; fi
    [ -e "$dst" ] && [ ! -f "$dst" ]
}

# Where a feature's .cs can hold a log, relative to it, in the order
# fuse_session_records appends them to the base's: cs wrote at logs/ until
# the log moved to local/, so the lines at logs/ are the earlier ones.
CS_FUSED_LOGS="logs/session.log local/session.log"

# The files of a feature's .cs that _fuse_plan's walk passes over: cs's
# machine-local bookkeeping, which goes with the worktree, and the log, which
# _fuse_plan checks apart: the fuse appends it to the base's machine-local
# log, not to the same path.
_fuse_walk_skips() {  # rel
    local LC_ALL=C
    case "$1" in
        local/*|session.lock|session.mutex.lock|.narrative-reminder-cooldown) return 0 ;;
        logs/session.log|.DS_Store|*/.DS_Store) return 0 ;;
    esac
    return 1
}

# What the messages that say to fuse a feature's records by hand tell the
# reader, as a clause, for the base at <base_dir> and the feature <task>:
# what to leave out (every file _fuse_walk_skips passes over but the logs,
# and the frontmatter of a narrative the base holds too, which the fuse
# never appends), where the logs go (CS_FUSED_LOGS), and where the feature's
# README and summary go (_fuse_feature_dest). The copy of a tracked
# feature's records holds the sums under local/inherited, and an empty
# frontmatter atop a narrative that has none (_stage_log_delta).
_hand_fuse_rules() {  # base_dir task
    printf '%s' "leaving out what cs keeps for itself (session.lock, session.mutex.lock, .narrative-reminder-cooldown, every .DS_Store, everything under local but session.log, and the frontmatter that opens a narrative the base holds too, down to its second --- line), putting the lines of logs/session.log and then of local/session.log after those of the base's own session.log, and the feature's README.md and summary.md in $1/.cs/features/$2/ (README.2.md and on when an earlier feature of that name left one there), never into the base's own"
}

# The files of a feature's .cs that fuse_session_records merges into the
# same path of the base's by a rule of its own: the timeline, the narratives,
# the memory index and the memory archive.
_fuse_merged_record() {  # rel
    local LC_ALL=C
    case "$1" in
        timeline.jsonl|memory/MEMORY.md|memory/reference_memory_archive.md) return 0 ;;
        memory/narrative.*.md)
            case "${1#memory/}" in */*) return 1 ;; esac
            return 0 ;;
    esac
    return 1
}

# The files of a feature's .cs that are the feature's own prose rather than
# records it shares with the base: the README cs wrote for it, whose objective
# the feature fills in, and summary.md, which its /wrap rewrites. One the
# feature changed goes to the base under the feature's path,
# .cs/features/<task>/ (_fuse_feature_verdict), never over the base's own.
_fuse_feature_prose() {  # rel
    case "$1" in
        README.md|summary.md) return 0 ;;
    esac
    return 1
}

# Where the feature's <rel>, a _fuse_feature_prose file, goes in the base,
# relative to its .cs: the first of features/<task>/<rel>, then <stem>.2.md,
# <stem>.3.md and on, that holds nothing, so an earlier feature of the same
# name keeps what it left there. Sets _CS_FEATURE_DEST to that name, or to
# nothing when one of the names before it is a file of the base's own (not a
# link) with the same bytes: the feature's copy is there already.
_fuse_feature_dest() {  # feature_meta base_meta rel task
    local dir="features/$4" stem="${3%.md}" name="$3" n=1
    while [ -e "$2/$dir/$name" ] || [ -L "$2/$dir/$name" ]; do
        if [ ! -L "$2/$dir/$name" ] && [ -f "$2/$dir/$name" ] && cmp -s "$1/$3" "$2/$dir/$name"; then
            _CS_FEATURE_DEST=""
            return 0
        fi
        n=$((n + 1))
        name="$stem.$n.md"
    done
    _CS_FEATURE_DEST="$dir/$name"
}

# What the record fuse does with a _fuse_feature_prose file of a feature's
# .cs, given relative to it, against the base's .cs:
#   skip     the feature left the copy the create handed it (or wrote for it)
#            as it was, or the base holds the same bytes under the feature's
#            path already
#   feature  it goes to the base under the feature's path (_fuse_feature_dest)
#   conflict it is a link or not a regular file
#   blocked  <task> is no feature name cs accepts, or the base cannot take the
#            directories on the way to features/<task>/ (_fuse_path_blocked)
# Fails when the record of the copy, or the file, cannot be read.
_fuse_feature_verdict() {  # feature_meta base_meta rel task
    local was
    if [ -L "$1/$3" ] || [ ! -f "$1/$3" ]; then echo conflict; return 0; fi
    was=$(_inherited_sum "$1" "$3") || return 1
    _prose_verdict "$1" "$2" "$3" "$4" "$was"
}

# _fuse_feature_verdict's answer for a file whose earlier copy has the record
# <was>, or none when the feature wrote the file itself.
_prose_verdict() {  # feature_meta base_meta rel task was
    local src="$1/$3" was="$5" now
    if [ -L "$src" ] || [ ! -f "$src" ]; then echo conflict; return 0; fi
    if [ -n "$was" ]; then
        now=$(cksum < "$src") || return 1
        if [ "$now" = "$was" ]; then echo skip; return 0; fi
    fi
    if ! _feature_name_ok "$4" || _fuse_path_blocked "$2" "features/$4/$3"; then
        echo blocked
        return 0
    fi
    _fuse_feature_dest "$1" "$2" "$3" "$4"
    if [ -n "$_CS_FEATURE_DEST" ]; then echo feature; else echo skip; fi
}

# Write to <out> one NUL-terminated "<verdict> <rel>" for every file of a
# feature's .cs the fuse copies (_fuse_verdict, and _fuse_feature_verdict for
# the feature's own prose, which goes under the feature's path for <task>), and
# "conflict <rel>" for one it merges that it cannot (_fuse_merge_blocked). A directory holding a .git
# is a repository nested under .cs: written once as "conflict <rel>/" and
# never walked, and .cs itself holding one is written as "conflict " with an
# empty path. Links are listed, never followed. Fails, naming the file, when
# one cannot be classified, and when the walk fails.
_fuse_plan() {  # feature_meta base_meta out task
    local list rel verdict logdir logrel
    : > "$3" || return 1
    [ -d "$1" ] && [ ! -L "$1" ] || return 0
    if [ -e "$1/.git" ] || [ -L "$1/.git" ]; then
        printf 'conflict \0' >> "$3"
        return 0
    fi
    # A link at local/ would have the fuse read the log from wherever it
    # leads. The walk below prunes local/ and so never sees it; it is named
    # here. A link at logs/ the walk names like any other link.
    [ ! -L "$1/local" ] || printf 'conflict local\0' >> "$3"
    # The fuse appends each log the feature has (CS_FUSED_LOGS) to the base's
    # machine-local one. A locked vault has no machine-local log to check
    # against; the retire refuses it by name.
    if logdir=$(cs_private_dir "$2"); then
        _cs_drop_prefix "$logdir" "$2/" logrel
        for rel in $CS_FUSED_LOGS; do
            [ -e "$1/$rel" ] || [ -L "$1/$rel" ] || continue
            if _fuse_merge_blocked "$1" "$2" "$rel" "$logrel/session.log"; then
                printf 'conflict %s\0' "$rel" >> "$3"
            fi
        done
    fi
    list=$(mktemp "${TMPDIR:-/tmp}/cs-fuse-list.XXXXXX") || return 1
    # local/ is machine-local (_fuse_walk_skips) and never walked. The walk
    # is sorted so the first record it refuses, named in the error, is the
    # same on every filesystem (pipefail keeps a failed find failing).
    if ! (cd -- "$1" && find . -mindepth 1 \( -path ./local -prune \) \
            -o \( -type d -exec test -e '{}/.git' \; -prune -print0 \) \
            -o \( ! -type d -print0 \) | env LC_ALL=C sort -z) > "$list"; then
        rm -f "$list"
        return 1
    fi
    while IFS= read -r -d '' rel; do
        _cs_drop_prefix "$rel" ./ rel
        if [ -d "$1/$rel" ] && [ ! -L "$1/$rel" ]; then
            printf 'conflict %s/\0' "$rel" >> "$3"
            continue
        fi
        _fuse_walk_skips "$rel" && continue
        if _fuse_merged_record "$rel"; then
            if _fuse_merge_blocked "$1" "$2" "$rel" "$rel"; then
                printf 'conflict %s\0' "$rel" >> "$3"
            fi
            # The fuse reads the archive's record after the removal, to tell
            # whether the feature changed it; one it cannot read fails here.
            if [ "$rel" = memory/reference_memory_archive.md ] && ! _inherited_sum "$1" "$rel" > /dev/null; then
                warn "could not read what the feature inherited for $rel, so cs cannot tell whether the base deleted or changed it" >&2
                rm -f "$list"
                return 1
            fi
            continue
        fi
        if _fuse_feature_prose "$rel"; then
            verdict=$(_fuse_feature_verdict "$1" "$2" "$rel" "$4")
        else
            verdict=$(_fuse_verdict "$1" "$2" "$rel")
        fi || {
            warn "could not read what the feature inherited for $(_printable_name "$rel"), so cs cannot tell whether the base deleted or changed it" >&2
            rm -f "$list"
            return 1
        }
        printf '%s %s\0' "$verdict" "$rel" >> "$3"
    done < "$list"
    rm -f "$list"
}

# The files of a feature's .cs the record fuse cannot carry into the base,
# one per line as "<verdict> .cs/<rel>", sorted, each name as a message prints
# it (_printable_name): "conflict" for one to merge by hand, "blocked" for the
# feature's own prose whose path under .cs/features/<task>/ the base blocks
# (_fuse_feature_verdict).
# Retire refuses on any; the features screen counts them. Fails when the
# classification fails.
_fuse_conflicts() {  # feature_meta base_meta task
    local plan
    plan=$(mktemp "${TMPDIR:-/tmp}/cs-fuse-plan.XXXXXX") || return 1
    if ! _fuse_plan "$1" "$2" "$plan" "$3"; then
        rm -f "$plan"
        return 1
    fi
    _plan_refusal_lines "$plan"
    rm -f "$plan"
}

# The entries of a record plan (NUL-terminated "<verdict> <rel>") that refuse
# a retire, one per line as "<verdict> .cs/<rel>", sorted, each name as a
# message prints it (_printable_name).
_plan_refusal_lines() {  # plan_file
    local entry out="" verdict rel
    while IFS= read -r -d '' entry; do
        case "$entry" in
            "conflict "*|"blocked "*|"deleted "*|"rewritten "*)
                _cs_split_first "$entry" " " verdict rel
                out="$out$verdict .cs/$(_printable_name "$rel")"$'\n' ;;
        esac
    done < "$1"
    [ -z "$out" ] || printf '%s' "$out" | env LC_ALL=C sort
}

# The error a retire refuses with over the refusal lines on stdin
# (_plan_refusal_lines), nothing when there are none. One paragraph per
# verdict, each over its own list, and the first says nothing was removed.
# <mode> is the feature's cs_mode: a tracked feature can commit a record to
# carry it, an ignored one can only merge it by hand or delete it.
_record_refusal_message() {  # wt_dir base_dir task mode
    local wt_dir="$1" base_dir="$2" task="$3" mode="$4"
    local entry deleted="" rewritten="" merge="" blocked="" refusal="" removed="Nothing was removed. " nl=$'\n'
    while IFS= read -r entry; do
        case "$entry" in
            "deleted "*) deleted="$deleted${deleted:+$nl}${entry#deleted }" ;;
            "rewritten "*) rewritten="$rewritten${rewritten:+$nl}${entry#rewritten }" ;;
            "conflict "*) merge="$merge${merge:+$nl}${entry#conflict }" ;;
            "blocked "*) blocked="$blocked${blocked:+$nl}${entry#blocked }" ;;
        esac
    done
    if [ -n "$deleted" ]; then
        refusal="The feature deletes session records git tracks, and the record fuse carries additions and edits only. ${removed}Restore each with git -C \"$wt_dir\" checkout HEAD -- <path>, or commit the deletion on cs/$task, then run /finish $task again:
$deleted"
        removed=""
    fi
    if [ -n "$rewritten" ]; then
        refusal="$refusal${refusal:+$nl}The feature changes lines its last commit holds in a session record cs only appends to, so the record fuse cannot carry the change into $base_dir/.cs. ${removed}Commit the change on cs/$task, or put those lines back, then run /finish $task again:
$rewritten"
        removed=""
    fi
    if [ -n "$merge" ] && [ "$mode" = "ignored" ]; then
        refusal="$refusal${refusal:+$nl}The feature's session records hold files the record fuse cannot carry into $base_dir/.cs: the base holds a different file at the same path, or a file or a link out of the session where the path needs a directory, or the path needs a new directory named .cs, or the file is a link or a repository. ${removed}Merge each into $base_dir/.cs by hand, or delete it from $wt_dir/.cs, then run /finish $task again:
$merge"
        removed=""
    elif [ -n "$merge" ]; then
        refusal="$refusal${refusal:+$nl}The feature's session records hold files the record fuse cannot carry into $base_dir/.cs: the base holds a different file at the same path, or a file or a link out of the session where the path needs a directory, or the path needs a new directory named .cs, or the file is a link, a repository or a file that changed type. ${removed}Commit each on cs/$task, or merge it into $base_dir/.cs by hand and undo it in $wt_dir, then run /finish $task again:
$merge"
        removed=""
    fi
    # The feature's own README and summary go under .cs/features/<task>/,
    # never into the base's .cs itself, so they are named under that path.
    # The dispatch refuses a task name cs does not accept before the
    # retire, so here the path is what blocks them.
    if [ -n "$blocked" ]; then
        local remedy="Move that aside, or delete each from $wt_dir/.cs, then run /finish $task again:"
        [ "$mode" = "ignored" ] || remedy="Move that aside, then run /finish $task again:"
        refusal="$refusal${refusal:+$nl}The feature's own README and summary go to $base_dir/.cs/features/$task/, and cs cannot make that directory: the base holds a file, a dangling link or a link out of the session on the way to it. ${removed}$remedy
$blocked"
    fi
    [ -z "$refusal" ] || printf '%s\n' "$refusal"
}

# How a retire treats one path under the .cs of a feature whose repo tracks
# .cs, given relative to it:
#   bookkeeping  cs's machine-local files, which go with the worktree
#   logs-dir-log logs/session.log, which only an ignored feature's fuse
#                carries
#   log          the timeline and the narratives, which the fuse appends
#   index        the memory index and the memory archive, pointer unions
#   prose        the feature's own README and summary
#   record       every other file, carried by _record_verdict
# Reads the predicates of an ignored .cs's fuse (_fuse_walk_skips,
# _fuse_merged_record, _fuse_feature_prose).
_tracked_record_kind() {  # rel
    if [ "$1" = logs/session.log ]; then echo logs-dir-log
    elif _fuse_walk_skips "$1"; then echo bookkeeping
    elif [ "$1" = memory/MEMORY.md ] || [ "$1" = memory/reference_memory_archive.md ]; then echo index
    elif _fuse_merged_record "$1"; then echo log
    elif _fuse_feature_prose "$1"; then echo prose
    else echo record
    fi
}

# Write to <out> one NUL-terminated "<status><TAB><rel>" for every path under
# a worktree's .cs, given relative to it, that differs from the worktree's
# last commit: git's status letter for a tracked path (M, A, D, T or U, staged
# and unstaged changes together), "?" for one git neither tracks nor ignores.
# A repository nested there is one entry, "<rel>/". Fails when git cannot
# list them, never answering that there are none.
_tracked_record_dirt() {  # wt_dir out
    local raw status path
    : > "$2" || return 1
    raw=$(mktemp "${TMPDIR:-/tmp}/cs-record-dirt.XXXXXX") || return 1
    if ! git -C "$1" diff --name-status -z --no-renames HEAD -- .cs > "$raw" 2>/dev/null; then
        rm -f "$raw"
        return 1
    fi
    while IFS= read -r -d '' status && IFS= read -r -d '' path; do
        _cs_drop_prefix "$path" .cs/ path
        printf '%s\t%s\0' "$status" "$path" >> "$2"
    done < "$raw"
    if ! git -C "$1" ls-files -z --others --exclude-standard -- .cs > "$raw" 2>/dev/null; then
        rm -f "$raw"
        return 1
    fi
    while IFS= read -r -d '' path; do
        _cs_drop_prefix "$path" .cs/ path
        printf '?\t%s\0' "$path" >> "$2"
    done < "$raw"
    rm -f "$raw"
}

# The record ("<cksum> <bytes>", as _record_inherited writes one) of the file
# a worktree's last commit holds at <rel> under .cs, nothing when it holds
# none there.
_head_blob_sum() {  # wt_dir rel
    git -C "$1" cat-file -e "HEAD:.cs/$2" 2>/dev/null || return 0
    git -C "$1" cat-file blob "HEAD:.cs/$2" | cksum
}

# Whether the file at <rel> under a worktree's .cs still opens with every
# byte its last commit holds there: the feature only appended to it.
_head_blob_is_prefix() {  # wt_dir rel
    local size
    size=$(git -C "$1" cat-file -s "HEAD:.cs/$2" 2>/dev/null) || return 1
    # BSD head refuses a count of 0, and every file opens with no bytes.
    [ "$size" != 0 ] || return 0
    git -C "$1" cat-file blob "HEAD:.cs/$2" | cmp -s - <(head -c "$size" "$1/.cs/$2")
}

# What a retire does with one changed path of a tracked feature's .cs
# (_tracked_record_dirt), against the base's .cs. The verdicts of
# _record_verdict and _prose_verdict, measured against the worktree's last
# commit where the fuse of an ignored .cs measures against what the create
# handed over, and:
#   append     a log: the lines after the last commit's go onto the base's
#   union      an index: the base's gains the pointers it lacks
#   deleted    git tracks the file and the feature deleted it
#   rewritten  the timeline no longer opens with what the last commit holds
# A narrative whose committed lines changed is not refused: cs -narrative
# rotate rewrites one, and its new lines are still carried.
# With <delivered>, a file of paths a landing is about to leave in the base
# as that commit holds them (_landing_delivers), a record _record_verdict
# answers for at one of them is measured against the base as it will be then.
# Fails when the last commit's copy, or the file, cannot be read.
_tracked_record_verdict() {  # wt_dir base_meta task status rel kind [delivered]
    local meta="$1/.cs" status="$4" rel="$5" kind="$6" was delivered=""
    if [ "$kind" = logs-dir-log ]; then echo conflict; return 0; fi
    case "$rel" in */) echo conflict; return 0 ;; esac
    case "$status" in
        D) echo deleted; return 0 ;;
        T|U) echo conflict; return 0 ;;
    esac
    case "$kind" in
        log)
            if _fuse_merge_blocked "$meta" "$2" "$rel" "$rel"; then echo conflict
            elif [ "$rel" = timeline.jsonl ] && [ "$status" = M ] && ! _head_blob_is_prefix "$1" "$rel"; then echo rewritten
            else echo append
            fi ;;
        index)
            if _fuse_merge_blocked "$meta" "$2" "$rel" "$rel"; then echo conflict; else echo union; fi ;;
        prose)
            was=$(_head_blob_sum "$1" "$rel") || return 1
            _prose_verdict "$meta" "$2" "$rel" "$3" "$was" ;;
        *)
            was=$(_head_blob_sum "$1" "$rel") || return 1
            if [ -n "${7:-}" ] && grep -Fxq -- ".cs/$rel" "$7"; then delivered=1; fi
            _record_verdict "$meta" "$2" "$rel" "$was" "$delivered" ;;
    esac
}

# Write to <out> one NUL-terminated "<verdict> <rel>" (_tracked_record_verdict)
# for every changed path of a tracked feature's .cs but cs's bookkeeping.
# Reads the worktree, its last commit and the base, and writes nothing in
# either. Fails, naming the file, when one cannot be classified, and when git
# cannot list the changed paths. <delivered> is _tracked_record_verdict's.
_tracked_record_plan() {  # wt_dir base_meta task out [delivered]
    local dirt entry status rel kind verdict tab=$'\t'
    : > "$4" || return 1
    dirt=$(mktemp "${TMPDIR:-/tmp}/cs-record-dirt.XXXXXX") || return 1
    if ! _tracked_record_dirt "$1" "$dirt"; then
        rm -f "$dirt"
        return 1
    fi
    while IFS= read -r -d '' entry; do
        _cs_split_first "$entry" "$tab" status rel
        kind=$(_tracked_record_kind "$rel")
        [ "$kind" != bookkeeping ] || continue
        verdict=$(_tracked_record_verdict "$1" "$2" "$3" "$status" "$rel" "$kind" "${5:-}") || {
            warn "could not read what the feature's last commit holds for $(_printable_name "$rel"), so cs cannot tell what the feature changed in it" >&2
            rm -f "$dirt"
            return 1
        }
        printf '%s %s\0' "$verdict" "$rel" >> "$4"
    done < "$dirt"
    rm -f "$dirt"
}

# What stops the retire of a tracked feature from fusing its changed session
# records into the base: nothing when it has none to carry, "vault-locked
# <link>" when the base's vault is locked (_locked_vault_link; every record
# bound for it would read as a conflict), else the plan's refusal lines
# (_plan_refusal_lines). The retire refuses on any; the features screen counts
# them. Fails when the classification fails. <delivered> is
# _tracked_record_verdict's: the features screen gives it before the landing,
# the retire never.
_tracked_record_refusals() {  # wt_dir base_meta task [delivered]
    local plan entry locked carries=""
    plan=$(mktemp "${TMPDIR:-/tmp}/cs-record-plan.XXXXXX") || return 1
    if ! _tracked_record_plan "$1" "$2" "$3" "$plan" "${4:-}"; then
        rm -f "$plan"
        return 1
    fi
    while IFS= read -r -d '' entry; do
        case "$entry" in "skip "*) ;; *) carries=1; break ;; esac
    done < "$plan"
    locked=""
    [ -z "$carries" ] || locked=$(_locked_vault_link "$2")
    if [ -n "$locked" ]; then
        printf 'vault-locked %s\n' "$locked"
    else
        _plan_refusal_lines "$plan"
    fi
    rm -f "$plan"
}

# Write to <out> the bytes of <file> past those a checkout's last commit
# holds at <rel> under .cs: what a log gained since. A commit whose last
# line has no newline was ended by the next append, so the empty line that
# leaves in front is dropped.
_log_after_head() {  # dir rel file out
    local blob="HEAD:.cs/$2" size
    size=$(git -C "$1" cat-file -s "$blob") || return 1
    if [ -n "$(git -C "$1" cat-file blob "$blob" | tail -c 1)" ]; then
        tail -c "+$((size + 1))" "$3" | sed '1{/^$/d;}' > "$4"
    else
        tail -c "+$((size + 1))" "$3" > "$4"
    fi
}

# Write to <out> what a tracked feature appended to the log at <rel> under
# its .cs since its last commit, in the shape fuse_session_records reads a
# feature's log in. A log the last commit lacks is copied whole.
# The timeline: the bytes after the last commit's (_log_after_head).
# A narrative: its frontmatter (an empty one when it has none), then the
# bytes after the last commit's; the fuse appends what follows a narrative's
# frontmatter, so those bytes must not be read as one. A narrative that no
# longer opens with the last commit's bytes was rewritten (cs -narrative
# rotate moves its oldest sections to an archive file): then the lines past
# its frontmatter that diff reads as added to the last commit's, so a line
# the commit holds elsewhere is carried where the feature wrote it again.
_stage_log_delta() {  # wt_dir rel out
    local file="$1/.cs/$2" blob="HEAD:.cs/$2" size held body status=0
    if ! git -C "$1" cat-file -e "$blob" 2>/dev/null; then
        cp "$file" "$3"
        return
    fi
    if [ "$2" = timeline.jsonl ]; then
        _log_after_head "$1" "$2" "$file" "$3"
        return
    fi
    size=$(git -C "$1" cat-file -s "$blob") || return 1
    env LC_ALL=C awk 'NR == 1 && $0 != "---" { print "---"; print "---"; exit }
                      { print } NR > 1 && /^---$/ { exit }' "$file" > "$3" || return 1
    if _head_blob_is_prefix "$1" "$2"; then
        tail -c "+$((size + 1))" "$file" >> "$3"
        return
    fi
    local past_frontmatter='NR == 1 && $0 != "---" { c = 2 }
                            /^---$/ && c < 2 { c++; next }
                            c >= 2 { print }'
    held=$(mktemp "${TMPDIR:-/tmp}/cs-record-held.XXXXXX") || return 1
    body=$(mktemp "${TMPDIR:-/tmp}/cs-record-body.XXXXXX") || { rm -f "$held"; return 1; }
    # diff exits 1 for files that differ, and -a reads either as text
    # whatever bytes it holds.
    git -C "$1" cat-file blob "$blob" | env LC_ALL=C awk "$past_frontmatter" > "$held" \
        && env LC_ALL=C awk "$past_frontmatter" "$file" > "$body" \
        && { diff -a "$held" "$body" || [ $? -eq 1 ]; } | sed -n 's/^> //p' >> "$3" \
        || status=1
    rm -f "$held" "$body"
    return "$status"
}

# Copy into <aside>/cs what the retire of a tracked feature will fuse, in the
# shape fuse_session_records reads an ignored feature's .cs in: each log as
# the lines the feature appended since its last commit (_stage_log_delta),
# every other changed record whole, beside the record of the last commit's
# copy where _inherited_sum looks for it, so the fuse measures the feature's
# edit against that commit. <aside>/copy marks the directory as a copy before
# anything else is written: the worktree keeps its own .cs.
# Returns 2, having copied nothing, when a record now refuses the retire (it
# changed after the retire checked), 1 when a copy fails.
_capture_tracked_records() {  # wt_dir base_meta task aside
    local staged="$4/cs" plan entry verdict rel was parent status=0
    : > "$4/copy" || return 1
    mkdir "$staged" || return 1
    plan=$(mktemp "${TMPDIR:-/tmp}/cs-record-plan.XXXXXX") || return 1
    if ! _tracked_record_plan "$1" "$2" "$3" "$plan"; then
        rm -f "$plan"
        return 1
    fi
    if [ -n "$(_plan_refusal_lines "$plan")" ]; then
        rm -f "$plan"
        return 2
    fi
    while IFS= read -r -d '' entry; do
        _cs_split_first "$entry" " " verdict rel
        [ "$verdict" != skip ] || continue
        _cs_parent_path "$staged/$rel" parent
        mkdir -p "$parent" || { status=1; break; }
        if [ "$verdict" = append ]; then
            _stage_log_delta "$1" "$rel" "$staged/$rel" || { status=1; break; }
            continue
        fi
        cp "$1/.cs/$rel" "$staged/$rel" || { status=1; break; }
        was=$(_head_blob_sum "$1" "$rel") || { status=1; break; }
        [ -n "$was" ] || continue
        _inherited_record_path "$staged" "$rel"
        _cs_parent_path "$_CS_INHERITED_RECORD" parent
        mkdir -p "$parent" \
            && printf '%s\n' "$was" > "$_CS_INHERITED_RECORD" \
            || { status=1; break; }
    done < "$plan"
    rm -f "$plan"
    return "$status"
}

_fuse_narratives() {
    local LC_ALL=C
    narratives=("$1"/memory/narrative.*.md)
}

# Fuse session records from a worktree .cs into the base .cs: all of an
# ignored feature's, which git merge cannot carry, or the copy a tracked
# feature's retire made of what it left uncommitted
# (_capture_tracked_records). Applies the
# same semantics the merge drivers give tracked repos: union append for
# timeline/log/narratives, base-wins for MEMORY.md and the memory archive plus
# the feature's pointers to targets each lacks. Every other file goes back by _fuse_verdict: one the
# base lacks is copied in, a copy only the feature edited replaces the base's,
# and none ever overwrites a base file that changed. The feature's own README
# and summary, once it changed them, go to .cs/features/<task>/ instead
# (_fuse_feature_verdict), beside any an earlier feature of that name left.
# Every write returns 1 on failure: the caller runs
# this in a subshell on the left of ||, where errexit is off, and deletes the
# staged records only on success. Every write also goes through the link
# check: the landing put the feature's tree in the base, and nothing has
# scanned the base since. A write that fails leaves the earlier ones in the
# base, so the staged records can repeat some the base already holds; the
# caller's error says to fuse what is missing. No pass checks every
# destination before the first write: a full disk leaves the same state, and
# that pass would have to list the destinations a second time.
fuse_session_records() {  # feature_meta base_meta task
    local src="$1" dst="$2" task="$3"
    local f base

    # Worktrees never run migrate_session, so a task branch created before the
    # log moved to .cs/local/ still keeps its audit trail at .cs/logs/, and
    # one used since has a log at .cs/local/ as well; fuse each the worktree
    # has into the base's machine-local log, the one at .cs/logs/ first: its
    # lines are the earlier ones.
    # An encrypted base keeps its log behind .cs/private; a locked one cannot
    # take the log, and .cs/local must not take it in plaintext instead.
    # Resolved before any write, so that refusal leaves the base untouched.
    local srclog dstlog=""
    for srclog in $CS_FUSED_LOGS; do
        if [ -f "$src/$srclog" ]; then
            dstlog=$(cs_private_dir "$dst") \
                || error "cannot fuse the worktree's log: $dst/private is locked. Mount it, then retry."
            break
        fi
    done

    _append_jsonl "$src/timeline.jsonl" "$dst/timeline.jsonl" || return 1
    for srclog in $CS_FUSED_LOGS; do
        [ -f "$src/$srclog" ] || continue
        cs_mkdir_inside "$dstlog" || return 1
        cs_append_inside "$dstlog/session.log" _blank_line_then_cat "$src/$srclog" || return 1
    done

    # .cs/memory is made for a narrative to merge and for nothing else:
    # _fuse_plan checks the path of each it will merge, and a feature with
    # none must not fail on a base whose .cs/memory is a file.
    local -a narratives
    _fuse_narratives "$src"
    for f in "${narratives[@]}"; do
        [ -f "$f" ] || continue
        cs_mkdir_inside "$dst/memory" || return 1
        base=$(_cs_path_base "$f") || return 1
        if [ -f "$dst/memory/$base" ]; then
            # Append the body past the closing --- of the YAML frontmatter.
            # A file not opening with --- has no frontmatter (whole file is
            # body); counting stops at 2 so a --- horizontal rule in the
            # body stays body instead of truncating the append.
            # Bytes, not characters (LC_ALL=C): the records are UTF-8 in any
            # locale, and awk stops on one a multibyte locale cannot decode.
            cs_append_inside "$dst/memory/$base" \
                env LC_ALL=C awk 'NR==1 && $0 != "---" {c=2} /^---$/ && c < 2 {c++; next} c >= 2 {print}' "$f" || return 1
        else
            cs_write_atomic "$dst/memory/$base" cat "$f" || return 1
        fi
    done

    # Every other file goes by its verdict. The retire refused any conflict
    # before the removal; one here means the base changed since, and the
    # staged records stay for the caller's error to name.
    local plan entry verdict rel parent
    plan=$(mktemp "${TMPDIR:-/tmp}/cs-fuse-plan.XXXXXX") || return 1
    if ! _fuse_plan "$src" "$dst" "$plan" "$task"; then
        rm -f "$plan"
        return 1
    fi
    while IFS= read -r -d '' entry; do
        _cs_split_first "$entry" " " verdict rel
        case "$verdict" in
            skip) continue ;;
            carry|restore|replace) ;;
            feature)
                # Named afresh: the base may hold more under the feature's
                # path than when the plan was made.
                _fuse_feature_dest "$src" "$dst" "$rel" "$task"
                [ -n "$_CS_FEATURE_DEST" ] || continue
                if ! { cs_mkdir_inside "$dst/features/$task" \
                        && cs_write_atomic "$dst/$_CS_FEATURE_DEST" cat "$src/$rel"; }; then
                    rm -f "$plan"
                    return 1
                fi
                info "The feature's $rel is kept at $dst/$_CS_FEATURE_DEST"
                continue ;;
            *)
                warn "$(_printable_name "$rel") cannot be carried into the base without overwriting what is there"
                rm -f "$plan"
                return 1 ;;
        esac
        _cs_parent_path "$dst/$rel" parent
        if ! { cs_mkdir_inside "$parent" && cs_write_atomic "$dst/$rel" cat "$src/$rel"; }; then
            rm -f "$plan"
            return 1
        fi
        case "$verdict" in
            restore) warn "$(_printable_name "$rel") was deleted in the base and edited in the feature; the feature's version is back in the base" ;;
            replace) warn "$(_printable_name "$rel") was edited in the feature and not in the base; the feature's version is now in the base" ;;
        esac
    done < "$plan"
    rm -f "$plan"

    # The memory archive merges before the index, so the index append reads
    # the merged archive: a base with no archive takes the feature's whole,
    # frontmatter and all; one with an archive keeps it and gains each
    # feature pointer whose target it does not name, as a tracked session's
    # union merge gives it. An archive the feature left as it was handed
    # over brings nothing: the base's stays as it is, deletions and all, as
    # _fuse_verdict leaves every other file the feature left.
    local added archive="memory/reference_memory_archive.md" was="" now=""
    if [ -f "$src/$archive" ]; then
        was=$(_inherited_sum "$src" "$archive") || return 1
        if [ -n "$was" ]; then
            now=$(cksum < "$src/$archive") || return 1
        fi
    fi
    if [ -f "$src/$archive" ] && { [ -z "$was" ] || [ "$now" != "$was" ]; }; then
        if [ -f "$dst/$archive" ]; then
            added=$(_append_missing_memory_pointers "$src/$archive" "$dst/$archive") || return 1
            [ "$added" = 0 ] || info "reference_memory_archive.md: appended $added pointer(s) from the feature (base lines kept)"
        else
            { cs_mkdir_inside "$dst/memory" && cs_write_atomic "$dst/$archive" cat "$src/$archive"; } || return 1
        fi
    fi

    added=$(_append_missing_memory_pointers "$src/memory/MEMORY.md" "$dst/memory/MEMORY.md") || return 1
    [ "$added" = 0 ] || info "MEMORY.md: appended $added pointer(s) from the feature (base lines kept)"
}

# List a base session's feature worktrees with their merge readiness. Read
# only: this is a query, not a gate, so it exits 0 even when nothing can merge.
run_features() {  # base_name [--porcelain]
    local base_name="$1"
    shift
    local porcelain=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --porcelain) porcelain=1; shift ;;
            *) error "Usage: cs $base_name -features [--porcelain]" ;;
        esac
    done

    local features task record branch ahead untracked lock state sentence
    features=$(_worktree_features "$base_name")
    [ -n "$features" ] || return 0

    if [ -n "$porcelain" ]; then
        while IFS= read -r task; do
            [ -n "$task" ] || continue
            _feature_readiness "$base_name" "$task"
        done <<< "$features"
        return 0
    fi

    printf '%-24s %-24s %6s  %s\n' "FEATURE" "BRANCH" "AHEAD" "STATE"
    while IFS= read -r task; do
        [ -n "$task" ] || continue
        record=$(_feature_readiness "$base_name" "$task")
        # Read on a separator that is not IFS whitespace: a run of tabs
        # collapses under IFS=$'\t', and an empty field would shift the rest.
        IFS=$'\037' read -r task branch ahead _ _ _ untracked _ lock state <<< "${record//$'\t'/$'\037'}"
        sentence=$(_feature_state_sentence "$state" "$lock" "$untracked" "$ahead")
        printf '%-24s %-24s %6s  %s\n' "$task" "$branch" "$ahead" "$sentence"
    done <<< "$features"
}

# Ensure auto memory directory exists and migrate from default location
