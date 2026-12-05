# ABOUTME: Import roots: the directories a base's .worktreeinclude names whole, cloned into a new feature
# ABOUTME: with one tree copy each, and the files in them a feature changed since, which its retire compares

# The directory under a base's .cs/local that holds, for each feature, the
# record of what cs copied into it (_worktree_import_record): <task>/roots,
# the feature's import roots, each ended by a NUL, and <task>/files, each
# file under them as the copy left it. The base's, never the feature's, so
# nothing the feature writes decides what its retire reads as unchanged.
CS_IMPORT_RECORDS_DIR=".cs/local/worktree-imports"

# The perl program that lists each file under the roots named in <roots>,
# below <top>, as "<inode> <status time to the microsecond>", a tab and its
# path from <top>, ended by a NUL ("write"); or, given such a list as
# <files>, the path of each file there that the list does not hold as it is
# ("changed"): new, moved in, or with another inode or status time. Writing
# a file's content or mode changes its status time and nothing sets it back.
# A root that is a link or no directory holds nothing. Any warning, such as
# a directory it cannot read, is fatal.
_CS_IMPORT_FILES_PERL='
use strict; use warnings; use File::Find (); use Time::HiRes (); use Fcntl qw(S_ISDIR);
local $SIG{__WARN__} = sub { die "cs: $_[0]" };
my ($mode, $top, $roots, $files) = @ARGV;
local $/ = "\0";
open(my $in, "<", $roots) or die "cs: cannot read $roots: $!\n";
my @roots = <$in>;
close $in;
chomp @roots;
my %was;
if ($mode eq "changed") {
    open(my $list, "<", $files) or die "cs: cannot read $files: $!\n";
    while (my $record = <$list>) {
        chomp $record;
        my ($key, $path) = split /\t/, $record, 2;
        $was{$path} = $key;
    }
    close $list;
}
binmode STDOUT;
for my $root (@roots) {
    my $dir = "$top/$root";
    next if -l $dir || ! -d $dir;
    File::Find::find({ no_chdir => 1, wanted => sub {
        my @st = Time::HiRes::lstat($File::Find::name) or die "cs: cannot read $File::Find::name: $!\n";
        return if S_ISDIR($st[2]);
        my $path = substr($File::Find::name, length($top) + 1);
        my $key = sprintf("%d %.6f", $st[1], $st[10]);
        if ($mode eq "write") {
            print "$key\t$path\0";
        } elsif (!defined $was{$path} || $was{$path} ne $key) {
            print "$path\0";
        }
    } }, $dir);
}
'

# The record of the import roots cs copied into the feature <task> of
# <base_dir> (CS_IMPORT_RECORDS_DIR).
_worktree_import_record() {  # base_dir task
    printf '%s/%s/%s\n' "$1" "$CS_IMPORT_RECORDS_DIR" "$2"
}

# Writes the record of the roots listed in <roots>, as the copy left them in
# <wt_dir>, for the feature <task> of <base_dir>, replacing any record there
# under that name. Prints why, and fails, when a link is on its path or it
# cannot be written. Runs command-substituted: never warns or exits.
_worktree_import_record_write() {  # base_dir task wt_dir roots
    local record said
    record=$(_worktree_import_record "$1" "$2")
    if _path_goes_through_a_link "$1" "$CS_IMPORT_RECORDS_DIR/$2"; then
        printf 'cs keeps the record of the directories it copies into a feature at %s, and a link is on that path, so no feature was created. Replace the link with a directory, then create the feature again.\n' "$record"
        return 1
    fi
    if ! said=$( { rm -rf -- "$record" && mkdir -p -- "$record" && cat -- "$4" > "$record/roots" \
            && perl -e "$_CS_IMPORT_FILES_PERL" write "$3" "$record/roots" > "$record/files"; } 2>&1); then
        printf 'cs could not write the record of the directories it copied into the feature at %s, so no feature was created:\n%s\n' "$record" "$said"
        return 1
    fi
}

# Prints why, and fails, when <record> names a root that is no directory
# inside <wt_dir>: an empty name, an absolute one, one holding a "." or ".."
# name, or one on a path through a link. Every use of a record's roots, a
# change of mode above all, asks this first. Runs command-substituted.
_worktree_import_record_check() {  # record wt_dir
    local root
    if [ ! -f "$1/roots" ] || [ ! -f "$1/files" ]; then
        printf 'The record cs keeps of the directories it copied into the feature, %s, lacks its roots or files list' "$1"
        return 1
    fi
    while IFS= read -r -d '' root; do
        _worktree_import_root_inside "$2" "$root" && continue
        printf 'The record cs keeps of the directories it copied into the feature, %s, names %s, which is no directory inside the feature' "$1" "$(_printable_name "$root")"
        return 1
    done < "$1/roots"
}

# Whether <root> names a directory path inside <wt_dir>: not empty or
# absolute, holding no "." or ".." name, and on no link.
_worktree_import_root_inside() {  # wt_dir root
    case "/$2/" in
        //|/[/]*|*/./*|*/../*) return 1 ;;
    esac
    ! _path_goes_through_a_link "$1" "$2"
}

# Whether the cp on PATH is GNU's (or one that answers as it does), which
# clones with --reflink=always; else it is BSD's, which clones with -c. Read
# from what cp does: GNU's cp prints its version, BSD's refuses the option.
_cp_is_gnu() {
    cp --version >/dev/null 2>&1
}

# The device number of <path>, by behaviour: GNU stat's -c, then BSD stat's
# -f, so a GNU stat first on a Mac's PATH answers too.
_device_of() {  # path
    stat -c %d "$1" 2>/dev/null || stat -f %d "$1" 2>/dev/null
}

# Prints "<total KiB> <free KiB> <mount point>" for the volume that holds
# <dir>, from one df line. The numbers are found by their shape, so a
# filesystem name or a mount point holding a space reads right. Fails when df
# fails or prints no such line.
_volume_space() {  # dir
    local out
    out=$(df -kP "$1") || return 1
    printf '%s\n' "$out" | env LC_ALL=C awk '
        NR > 1 && match($0, / [0-9]+ +[0-9]+ +[0-9]+ +[0-9]+% /) {
            split(substr($0, RSTART, RLENGTH), f, " ")
            point = substr($0, RSTART + RLENGTH)
            sub(/^ +/, "", point)
            line = f[1] " " f[3] " " point
        }
        END { if (line == "") exit 1; print line }'
}

# The filesystem type of the volume that holds <dir>: its mount point from
# df, then that mount point's last line in the mount table, in BSD's form
# ("<dev> on <point> (apfs, ...)") or Linux's ("<dev> on <point> type ext4
# (...)"). Fails when either cannot be read or names no type.
_volume_fs_type() {  # dir
    local space table
    space=$(_volume_space "$1") || return 1
    table=$(mount) || return 1
    printf '%s\n' "$table" | env LC_ALL=C CS_MOUNT_POINT="${space#* * }" awk '
        {
            bsd = " on " ENVIRON["CS_MOUNT_POINT"] " ("
            gnu = " on " ENVIRON["CS_MOUNT_POINT"] " type "
            if ((i = index($0, bsd)) > 0) {
                rest = substr($0, i + length(bsd))
                sub(/[,)].*/, "", rest)
                fs = rest
            } else if ((i = index($0, gnu)) > 0) {
                rest = substr($0, i + length(gnu))
                sub(/ .*/, "", rest)
                fs = rest
            }
        }
        END { if (fs == "") exit 1; print fs }'
}

# Prints "clone" or "copy <why>" for copying from <src_dir> into <dest_dir>'s
# volume, <why> a clause that follows "since"; both are read where they lead
# (pwd -P), as a link can lead to another volume. A clone needs one device
# and one mount point for both (two volumes can share a device number, as /
# and /System/Volumes/Data do on macOS) and a filesystem that clones: with GNU's cp, --reflink=always
# succeeding on a probe file in <dest_dir> (GNU refuses rather than copy);
# with BSD's, apfs. cp -c's exit status is never read for this: BSD's cp
# falls back to a full copy without a word where it cannot clone. Fails,
# printing why, when it cannot tell. Runs command-substituted: never warns or
# exits.
_clone_capability() {  # src_dir dest_dir
    local src dest src_dev dest_dev src_space dest_space probe fs
    if ! src=$(cd -P -- "$1" && pwd -P) || ! dest=$(cd -P -- "$2" && pwd -P); then
        printf 'cs could not read where %s and %s lead\n' "$1" "$2"
        return 1
    fi
    set -- "$src" "$dest"
    if ! src_dev=$(_device_of "$1") || ! dest_dev=$(_device_of "$2") \
        || ! src_space=$(_volume_space "$1") || ! dest_space=$(_volume_space "$2"); then
        printf 'cs could not read which volume holds %s and which holds %s\n' "$1" "$2"
        return 1
    fi
    if [ "$src_dev" != "$dest_dev" ] || [ "${src_space#* * }" != "${dest_space#* * }" ]; then
        printf 'copy %s is on another volume than %s\n' "$2" "$1"
        return 0
    fi
    if _cp_is_gnu; then
        if ! probe=$(mktemp "$2/.cs-clone-probe.XXXXXX") || ! printf 'x\n' > "$probe"; then
            [ -z "$probe" ] || rm -f "$probe"
            printf 'cs could not write a file in %s to learn whether its volume clones files\n' "$2"
            return 1
        fi
        if cp --reflink=always "$probe" "$probe.clone" 2>/dev/null; then
            echo clone
        else
            printf 'copy the volume of %s cannot clone files\n' "$2"
        fi
        rm -f "$probe" "$probe.clone"
        return 0
    fi
    if ! fs=$(_volume_fs_type "$2"); then
        printf 'cs could not tell the filesystem of %s from df and mount\n' "$2"
        return 1
    fi
    if [ "$fs" = apfs ]; then
        echo clone
    else
        printf 'copy %s is on %s, which cannot clone files\n' "$2" "$fs"
    fi
}

# Prints "clone" or "copy <why>" for copying every root listed in <roots>
# from <base_dir> into <dest_dir>'s volume: a copy when a volume is mounted
# at or under a root (_volume_mounted_under), since a clone cannot cross
# volumes and cp copies such a mount's files in full, else what
# _clone_capability says of the base. Fails, printing why, when it cannot
# tell. Runs command-substituted: never warns or exits.
_worktree_import_capability() {  # base_dir roots dest_dir
    local root mounted
    while IFS= read -r -d '' root; do
        if ! mounted=$(_volume_mounted_under "$1/$root"); then
            printf 'cs could not read the mount table to learn whether a volume is mounted inside %s/%s/\n' "$1" "$root"
            return 1
        fi
        if [ -n "$mounted" ]; then
            printf 'copy a volume is mounted at %s, inside %s/\n' "$mounted" "$root"
            return 0
        fi
    done < "$2"
    _clone_capability "$1" "$3"
}

# <kib> as a size a message prints: GB from 1 GB up, else MB, one decimal.
_kib_human() {  # kib
    env LC_ALL=C awk -v k="$1" 'BEGIN {
        if (k >= 1048576) printf "%.1f GB", k / 1048576
        else printf "%.1f MB", k / 1024
    }'
}

# Whether the link <link>, under the checkout <top> (a physical path), leads
# to a place inside <top>: copied into a feature at the same path, it then
# leads inside the feature's checkout, to the feature's own file, as a
# workspace's link from node_modules to one of its packages does. A target
# is followed one name at a time from the link's own directory, each
# directory that exists resolved physically, so a ".." that passes through
# another link counts where it really leads; a name past what exists is
# taken as written. An absolute target never stays: from the feature it
# still names the base's file.
_import_link_stays_in_checkout() {  # top link
    local target at part rest
    target=$(readlink "$2") || return 1
    case "$target" in /*) return 1 ;; esac
    at=$(cd -P -- "${2%/*}" && pwd -P) || return 1
    rest="$target"
    while [ -n "$rest" ]; do
        part=${rest%%/*}
        if [ "$part" = "$rest" ]; then
            rest=""
        else
            rest=${rest#*/}
        fi
        case "$part" in
            ""|.) ;;
            ..) at=${at%/*} ;;
            *)
                if [ -d "$at/$part" ]; then
                    at=$(cd -P -- "$at/$part" && pwd -P) || return 1
                else
                    at="$at/$part"
                fi ;;
        esac
    done
    case "$at/" in "$1"/*) return 0 ;; esac
    return 1
}

# Writes to <out> the import roots of <base_dir>, each ended by a NUL: the
# lines of its .worktreeinclude that end in "/" (trailing spaces dropped, as
# git drops them), hold no glob and no "." or ".." name, and name an
# existing directory under <base_dir> outside .cs that git ignores whole.
# Such a line means the whole directory, its links and empty directories
# included, as the base holds it. A root inside another is left to it.
# Prints, one a line, why each other directory line is no root, which keeps
# the file-by-file copy every line gets: it is a link or under one, git
# tracks a file in it, or git does not ignore it or a file in it. Prints why,
# and fails, when a root cannot be cloned as it is: it holds a nested
# repository's .git (the copy would fork that repository, or share its git
# directory), or a link inside it leads out of the base's checkout
# (_import_link_stays_in_checkout: a write through the feature's copy would
# land outside the feature). Runs before git worktree add, so a refusal
# leaves nothing behind. Runs command-substituted: never warns or exits.
_worktree_import_roots() {  # base_dir out
    local base="$1" list="$1/.worktreeinclude" line path said status tracked base_phys link links kept="" root other nl=$'\n'
    local notes="" open repo
    local -a roots=()
    # A list cs cannot read names no root here; _worktree_included_list
    # refuses it with git's own words.
    if [ ! -r "$list" ]; then
        : > "$2"
        return 0
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        line=${line%$'\r'}
        while [ "${line% }" != "$line" ]; do line=${line% }; done
        case "$line" in
            ""|"#"*|"!"*) continue ;;
            */) ;;
            *) continue ;;
        esac
        case "$line" in *[*?[\\]*) continue ;; esac
        path=${line#/}
        path=${path%/}
        case "/$path/" in */./*|*/../*|//) continue ;; esac
        case "$path" in .cs|.cs/*) continue ;; esac
        if _path_goes_through_a_link "$base" "$path"; then
            notes="$notes$(printf '%s names the directory %s, and %s is or goes through a link, so it is no import root: cs copies the files in it that git ignores one by one.' \
                "$list" "$(_printable_name "$line")" "$(_printable_name "$base/$path")")$nl"
            continue
        fi
        [ -d "$base/$path" ] || continue
        if ! tracked=$( { git -C "$base" ls-files -z -- ":(literal)$path/" | _names_as_lines; } 2>&1); then
            printf 'git could not list the files it tracks in %s, which %s names, so no feature was created:\n%s\n' \
                "$(_printable_name "$path/")" "$list" "$tracked"
            return 1
        fi
        if [ -n "$tracked" ]; then
            notes="$notes$(printf '%s names the directory %s, which holds files git tracks, such as %s, so it is no import root: cs copies the files in it that git ignores one by one.' \
                "$list" "$(_printable_name "$line")" "$(_printable_name "$(printf '%b' "${tracked%%"$nl"*}")")")$nl"
            continue
        fi
        status=0
        said=$(git -C "$base" check-ignore -q -- "$path/" 2>&1) || status=$?
        if [ "$status" = 1 ]; then
            notes="$notes$(printf '%s names the directory %s, which git does not ignore whole, so it is no import root: cs copies the files in it that git ignores one by one.' \
                "$list" "$(_printable_name "$line")")$nl"
            continue
        elif [ "$status" != 0 ]; then
            printf 'git could not say whether it ignores %s, which %s names, so no feature was created:\n%s\n' \
                "$(_printable_name "$path/")" "$list" "$said"
            return 1
        fi
        # Ignoring the directory's entries can still leave one of them out
        # (a "!" line), which check-ignore of the directory does not see.
        if ! open=$( { git -C "$base" ls-files -z --others --exclude-standard -- ":(literal)$path/" | _names_as_lines; } 2>&1); then
            printf 'git could not list the files it does not ignore in %s, which %s names, so no feature was created:\n%s\n' \
                "$(_printable_name "$path/")" "$list" "$open"
            return 1
        fi
        if [ -n "$open" ]; then
            notes="$notes$(printf '%s names the directory %s, which git does not ignore whole: it does not ignore %s, so it is no import root: cs copies the files in it that git ignores one by one.' \
                "$list" "$(_printable_name "$line")" "$(_printable_name "$(printf '%b' "${open%%"$nl"*}")")")$nl"
            continue
        fi
        if ! repo=$(find "$base/$path" -name .git -print -quit 2>&1); then
            printf 'cs could not look for a nested repository in %s, which %s names, so no feature was created:\n%s\n' \
                "$(_printable_name "$base/$path")" "$list" "$repo"
            return 1
        fi
        if [ -n "$repo" ]; then
            printf "%s names the directory %s, and %s in it belongs to a git repository nested there, which cs does not copy into a feature: the copy would fork that repository, or share its git directory with the base's copy. Move the repository out of the directory, or remove the line, then create the feature again; no feature was created.\n" \
                "$list" "$(_printable_name "$line")" "$(_printable_name "${repo#"$base/"}")"
            return 1
        fi
        base_phys=$(cd -P -- "$base" && pwd -P) || {
            printf 'cs could not enter %s, so no feature was created\n' "$(_printable_name "$base")"
            return 1
        }
        if ! links=$(find "$base/$path" -type l -print0 2>&1 | _names_as_lines); then
            printf 'cs could not list the links in %s, which %s names, so no feature was created:\n%s\n' \
                "$(_printable_name "$base/$path")" "$list" "$links"
            return 1
        fi
        if [ -n "$links" ]; then
            while IFS= read -r link; do
                printf -v link '%b' "$link"
                _import_link_stays_in_checkout "$base_phys" "$link" && continue
                printf '%s names the directory %s, and %s in it is a link to %s, which from the feature'"'"'s copy leads outside the feature'"'"'s checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created.\n' \
                    "$list" "$(_printable_name "$line")" "$(_printable_name "${link#"$base/"}")" "$(_printable_name "$(readlink "$link")")"
                return 1
            done <<< "$links"
        fi
        roots+=("$path")
    done < "$list"
    for root in ${roots[@]+"${roots[@]}"}; do
        for other in "${roots[@]}"; do
            case "$root/" in "$other"/?*) continue 2 ;; esac
        done
        case "$nl$kept" in *"$nl$root$nl"*) continue ;; esac
        kept="$kept$root$nl"
        printf '%s\0' "$root"
    done > "$2"
    printf '%s' "$notes"
}

# Prints the notice a copy of the roots listed in <roots> from <base_dir>
# into <dest_dir>'s volume gives, <why> saying why it is no clone. Prints
# why, and fails, when the copy would leave under 10% of that volume free
# (du of the roots against df), or when either cannot be read. The size
# counts each name of a hard link where the copy will: BSD's cp -R makes
# each a file of its own, GNU's cp -a keeps them one. Runs
# command-substituted: never warns or exits.
_worktree_import_space() {  # base_dir roots dest_dir why
    local root need=0 kib space total free left
    local -a measure=(du -sk)
    _cp_is_gnu || measure=(du -skl)
    while IFS= read -r -d '' root; do
        if ! kib=$("${measure[@]}" "$1/$root" | env LC_ALL=C awk '{ print $1 }') || [ -z "$kib" ]; then
            printf 'cs could not measure %s, which .worktreeinclude names, so no feature was created\n' "$(_printable_name "$1/$root")"
            return 1
        fi
        need=$((need + kib))
    done < "$2"
    if ! space=$(_volume_space "$3"); then
        printf 'cs could not read how much room the volume of %s has, so no feature was created\n' "$3"
        return 1
    fi
    total=${space%% *}
    free=${space#* }
    free=${free%% *}
    left=$((free - need))
    if [ $((left * 10)) -lt "$total" ]; then
        printf 'cs cannot clone the directories .worktreeinclude names into the feature, since %s, so it would copy them: %s, and the volume at %s has %s free of %s now, so the copy would leave under 10%% of it free; no feature was created. Free space there, or remove the lines from %s/.worktreeinclude, then create the feature again.\n' \
            "$4" "$(_kib_human "$need")" "${space#* * }" "$(_kib_human "$free")" "$(_kib_human "$total")" "$1"
        return 1
    fi
    printf 'Copying %s of the directories .worktreeinclude names into the feature, since %s\n' "$(_kib_human "$need")" "$4"
}

# Clones each root listed in <roots> from <base_dir> into <wt_dir> with one
# tree copy per root: cp -c -R -p with BSD's cp, cp -a --reflink=always with
# GNU's; with capability "copy <why>", cp -R -p or cp -a. Each copy keeps
# links as links, empty directories, modes and times; BSD's cp makes the two
# names of a hard link two files. Prints why, and fails, on the first root
# that cannot be placed: one the feature's checkout does not ignore (a
# reused branch with another .gitignore), one whose path there is or goes
# through a link, one the checkout already has, or a copy that fails, with
# cp's own words. Never warns and goes on. Runs command-substituted: never
# warns or exits.
_worktree_clone_roots() {  # base_dir wt_dir roots capability
    local base="$1" wt="$2" root dest said status
    local -a copy
    if _cp_is_gnu; then
        copy=(cp -a)
        [ "$4" != clone ] || copy+=(--reflink=always)
    else
        copy=(cp -R -p)
        [ "$4" != clone ] || copy+=(-c)
    fi
    while IFS= read -r -d '' root; do
        dest="$wt/$root"
        if _path_goes_through_a_link "$wt" "$root"; then
            printf "The feature's checkout has a link on the path of %s, which .worktreeinclude names, and a copy through it would land outside the feature, so no feature was created.\n" \
                "$(_printable_name "$root/")"
            return 1
        fi
        if [ -e "$dest" ]; then
            printf "The feature's checkout already has %s, which .worktreeinclude names, so no feature was created. The branch tracks something there: remove it from the branch, or remove the line, then create the feature again.\n" \
                "$(_printable_name "$root/")"
            return 1
        fi
        status=0
        said=$(git -C "$wt" check-ignore -q -- "$root/" 2>&1) || status=$?
        if [ "$status" != 0 ]; then
            printf "git ignores %s in the base but not in the feature's checkout, whose .gitignore differs, so git add -A in the feature would commit its copy; no feature was created. Ignore it on the feature's branch, or remove the line, then create the feature again.%s\n" \
                "$(_printable_name "$root/")" "${said:+$'\n'$said}"
            return 1
        fi
        if ! said=$(mkdir -p -- "${dest%/*}" 2>&1 && "${copy[@]}" "$base/$root" "${dest%/*}/" 2>&1) || [ ! -d "$dest" ]; then
            printf 'Could not copy %s from %s into the feature, so no feature was created:\n%s\n' \
                "$(_printable_name "$root/")" "$base" "${said:-cp left no copy}"
            return 1
        fi
        # The feature's .gitignore can ignore the directory's entries and
        # still leave one of them out (a "!" line), which check-ignore of
        # the directory does not see.
        if ! said=$( { git -C "$wt" ls-files -z --others --exclude-standard -- ":(literal)$root/" | _names_as_lines; } 2>&1); then
            printf 'git could not list the files it does not ignore in the copy of %s, so no feature was created:\n%s\n' \
                "$(_printable_name "$root/")" "$said"
            return 1
        fi
        if [ -n "$said" ]; then
            printf "git does not ignore %s in the feature's checkout, whose .gitignore differs, so git add -A in the feature would commit it; no feature was created. Ignore it on the feature's branch, or remove the line %s from .worktreeinclude, then create the feature again.\n" \
                "$(_printable_name "$(printf '%b' "${said%%$'\n'*}")")" "$(_printable_name "$root/")"
            return 1
        fi
    done < "$3"
}

# Gives the owner write access to every directory under the roots listed in
# <roots> in <wt_dir> that lacks it, which the copy kept from the base: git
# worktree remove cannot delete what such a directory holds, and fails
# having deleted part of the worktree. Only directories change, so the
# status of no file under a root does (_worktree_import_changed). Fails when
# a root is no directory path inside <wt_dir> (_worktree_import_root_inside),
# leaving the roots after it as they were, or when find or chmod does.
_worktree_import_writable() {  # wt_dir roots
    local root
    while IFS= read -r -d '' root; do
        _worktree_import_root_inside "$1" "$root" || return 1
        [ -d "$1/$root" ] && [ ! -L "$1/$root" ] || continue
        find "$1/$root" -type d ! -perm -200 -exec chmod u+w {} + || return 1
    done < "$2"
}

# Removes what a create that failed at or after git worktree add made: the
# worktree, when <wt_dir> is given and something is there, and the branch
# when <made_branch> is 1, this create having made it, when it exists. The one
# rollback the create's later steps use (_create_worktree_exit). The roots
# listed in <roots>, when given, are made removable first
# (_worktree_import_writable). Says on stderr what it could not remove, with
# the command that does.
_worktree_abandon() {  # base_dir wt_dir|"" branch made_branch [roots]
    local said status=0
    if [ -n "$2" ]; then
        if [ -s "${5:-}" ] && ! _worktree_import_writable "$2" "$5"; then
            warn "cs could not give itself write access to the directories it copied into the half-made feature at $2, so removing it may fail" >&2
        fi
        # A failed add may have made no directory at all.
        if [ -e "$2" ] || [ -L "$2" ]; then
            if ! said=$(git -C "$1" worktree remove --force --force "$2" 2>&1); then
                warn "cs could not remove the half-made feature at $2; remove it with: git -C \"$1\" worktree remove --force \"$2\"
$said" >&2
                status=1
            fi
        fi
        git -C "$1" worktree prune >/dev/null 2>&1 || true
    fi
    if [ "$4" = 1 ] && git -C "$1" rev-parse -q --verify "refs/heads/$3" >/dev/null 2>&1; then
        if ! said=$(git -C "$1" branch -D "$3" 2>&1); then
            warn "cs could not delete the branch $3 it made for the half-made feature; delete it with: git -C \"$1\" branch -D $3
$said" >&2
            status=1
        fi
    fi
    return "$status"
}

# The files under the roots <record> names that the copy did not leave as
# they are (_CS_IMPORT_FILES_PERL), each relative to <wt_dir>, one per line
# (_names_as_lines): edited, rewritten with an old modification time, new,
# or moved in. Fails when a listing fails.
_worktree_import_changed() {  # wt_dir record
    local listed
    listed=$(perl -e "$_CS_IMPORT_FILES_PERL" changed "$1" "$2/roots" "$2/files" | _names_as_lines) || return 1
    [ -z "$listed" ] || printf '%s\n' "$listed"
}

# Each path given one per line on stdin (_names_as_lines), after "unchanged "
# when it lies under one of the import roots <record> names for <wt_dir>
# (checked, _worktree_import_record_check) and is no file the feature
# changed since the copy (_worktree_import_changed), else after "other ". A
# path ending in "/" is a nested repository git lists whole, and it is
# unchanged only when no changed file lies inside it. The retire compares
# only the others with the base: an unchanged one is the copy's, the base's
# at the feature's creation, and goes with the worktree unread, even where
# the base has since changed or deleted its own copy. Fails when the roots or
# the changed files cannot be listed.
_worktree_import_unchanged() {  # wt_dir record
    local record="$2" roots changed
    roots=$(_names_as_lines < "$record/roots") || return 1
    changed=$(_worktree_import_changed "$1" "$record") || return 1
    {
        [ -z "$roots" ] || printf '%s\n' "$roots" | sed 's/^/R /'
        [ -z "$changed" ] || printf '%s\n' "$changed" | sed 's/^/C /'
        sed 's/^/P /'
    } | env LC_ALL=C awk '
        { kind = substr($0, 1, 1); name = substr($0, 3) }
        kind == "R" { roots[++n] = name "/"; next }
        kind == "C" { changed[name] = 1; next }
        {
            under = 0
            for (i = 1; i <= n; i++) if (index(name, roots[i]) == 1) { under = 1; break }
            touched = (name in changed)
            if (under && !touched && name ~ /\/$/)
                for (c in changed) if (index(c, name) == 1) { touched = 1; break }
            print ((under && !touched) ? "unchanged " : "other ") name
        }'
}
