# ABOUTME: Import roots: the directories a base's .worktreeinclude names whole, cloned into a new feature
# ABOUTME: with one tree copy each, and the files in them a feature changed since, which its retire compares

# The directory under a base's .cs/local that holds, for each feature, the
# record of what cs copied into it (_worktree_import_record): <task>/roots,
# the feature's import roots, each ended by a NUL, and <task>/files, each
# file under them as the copy left it. The base's, never the feature's, so
# nothing the feature writes decides what its retire reads as unchanged.
CS_IMPORT_RECORDS_DIR=".cs/local/worktree-imports"

# Compare UTF-8 paths in NFC and keep undecodable names byte for byte.
# A path with one undecodable component compares byte for byte as a whole.
# The flag replay runs on macOS, whose APFS refuses such names (measured), and
# in change detection a missed match only makes a file read as changed.
_CS_IMPORT_KEY_PERL='
use strict;
use Encode (); use Unicode::Normalize ();
sub key {
    my ($name) = @_;
    return $name unless $name =~ /[\x80-\xff]/;
    my $text = eval { Encode::decode("UTF-8", $name, Encode::FB_CROAK | Encode::LEAVE_SRC) };
    return defined $text ? Encode::encode("UTF-8", Unicode::Normalize::NFC($text)) : $name;
}
'

# The perl program that lists each file under the roots named in <roots>,
# below <top>, as "<inode> <status time to the microsecond>", a tab and its
# path from <top>, ended by a NUL ("write"). Given such a list as <files>
# ("classify"), it reads paths from <top> one per line on stdin
# (_names_as_lines) and prints each after "unchanged " when it lies under a
# root and the list holds it as it is, else after "other ": a file new,
# moved in, or with another inode or status time is changed. Writing a
# file's content or mode changes its status time and nothing sets it back.
# A path ending in "/" is a nested repository git lists whole, unchanged
# only when no changed file lies inside it. Paths compare in precomposed
# form, since git lists names precomposed where the disk may hold them
# decomposed; two names that differ only so compare as one, which can only
# make a file read as changed. A root that is a link or no directory holds
# nothing. Any warning, such as a directory it cannot read, is fatal.
_CS_IMPORT_FILES_PERL="$_CS_IMPORT_KEY_PERL"'
use strict; use warnings; use File::Find (); use Time::HiRes (); use Fcntl qw(S_ISDIR);
local $SIG{__WARN__} = sub { die "cs: $_[0]" };
my ($mode, $top, $roots, $files) = @ARGV;
my (@roots, %was, %changed);
{
    local $/ = "\0";
    open(my $in, "<", $roots) or die "cs: cannot read $roots: $!\n";
    @roots = <$in>;
    close $in;
    chomp @roots;
    if ($mode eq "classify") {
        open(my $list, "<", $files) or die "cs: cannot read $files: $!\n";
        while (my $record = <$list>) {
            chomp $record;
            my ($was_key, $path) = $record =~ /\A(\d+ \d+\.\d{6})\t(.+)\z/s or die "cs: $files holds a record cs cannot read\n";
            $was{$path} = $was_key;
        }
        close $list;
    }
}
binmode STDOUT;
for my $root (@roots) {
    my $dir = "$top/$root";
    next if -l $dir || ! -d $dir;
    File::Find::find({ no_chdir => 1, wanted => sub {
        my @st = Time::HiRes::lstat($File::Find::name) or die "cs: cannot read $File::Find::name: $!\n";
        return if S_ISDIR($st[2]);
        my $path = substr($File::Find::name, length($top) + 1);
        my $now = sprintf("%d %.6f", $st[1], $st[10]);
        if ($mode eq "write") {
            print "$now\t$path\0";
        } elsif (!defined $was{$path} || $was{$path} ne $now) {
            $changed{key($path)} = 1;
        }
    } }, $dir);
}
exit 0 if $mode eq "write";
my @under = map { key($_) . "/" } @roots;
while (my $line = <STDIN>) {
    chomp $line;
    (my $name = $line) =~ s/\\([\\n])/$1 eq "n" ? "\n" : "\\"/ge;
    my $name_key = key($name);
    my $inside = grep { index($name_key, $_) == 0 } @under;
    my $touched = $changed{$name_key};
    if ($inside && !$touched && $name_key =~ m{/\z}) {
        $touched = grep { index($_, $name_key) == 0 } keys %changed;
    }
    print +($inside && !$touched ? "unchanged " : "other "), $line, "\n";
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

# Prints why, and fails, when <record> lacks its roots or files list, when
# its files list is cut short or holds a record cs cannot read, or when it
# names a root that is no directory inside <wt_dir>: an empty name, an
# absolute one, one holding a "." or ".." name, or one on a path through a
# link. Every use of a record's roots, a
# change of mode above all, asks this first. Runs command-substituted.
_worktree_import_record_check() {  # record wt_dir
    local root
    if [ ! -f "$1/roots" ] || [ ! -f "$1/files" ]; then
        printf 'The record cs keeps of the directories it copied into the feature, %s, lacks its roots or files list' "$1"
        return 1
    fi
    # Each record of the files list as _CS_IMPORT_FILES_PERL writes it, the
    # last one ended by its NUL too, so a list cut short is never read as a
    # shorter one.
    if ! perl -0 -ne 'chomp or exit 1; /\A\d+ \d+\.\d{6}\t./s or exit 1' -- "$1/files" 2> /dev/null; then
        printf 'The record cs keeps of the directories it copied into the feature, %s, has a files list cs cannot read' "$1"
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
        if ! probe=$(cs_mktemp_in "$2" .cs-clone-probe.XXXXXX) || ! printf 'x\n' > "$probe"; then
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

# A clone can carry a file lock even with cp -N. Select a full copy before
# the space check so its size is counted like any other non-clone.
_CS_IMPORT_LOCKED_COPY="copy locked or append-only entries need their ACLs copied before their flags"

# Prints "clone" or "copy <why>" for copying every root listed in <roots>
# from <base_dir> into <dest_dir>'s volume: a copy for locks on macOS or a volume
# mounted at or under a root (_volume_mounted_under). A clone cannot cross
# volumes and cp copies such a mount in full. Otherwise use the base
# capability from _clone_capability. Fails, printing why, when it cannot
# tell. Runs command-substituted: never warns or exits.
_worktree_import_capability() {  # base_dir roots dest_dir
    local root mounted locked
    if [[ "$OSTYPE" == darwin* ]] && ! _cp_is_gnu; then
        while IFS= read -r -d '' root; do
            if ! locked=$(/usr/bin/find "$1/$root" -flags +uchg,uappnd -print -quit); then
                printf 'cs could not check file flags under %s/%s/\n' "$1" "$root"
                return 1
            fi
            if [ -n "$locked" ]; then
                printf '%s\n' "$_CS_IMPORT_LOCKED_COPY"
                return 0
            fi
        done < "$2"
    fi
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

# The perl program that finds, under <dir>, the first link that would not
# stay inside the checkout <top> once copied into a feature at the same
# path: a link that stays leads to the feature's own file, as a workspace's
# link from node_modules to one of its packages does. A link is judged by
# its text, from its own directory under <top>, one name at a time: a ".."
# above <top> leaves the checkout, even where later names would come back
# in through the base's own name, since from the feature they lead into the
# base. A name that is a link under <top> is followed by its own text the
# same way, from its own directory; a name past what exists is taken as
# written. An absolute target never stays: from the feature it still names
# the base's file. A walk that comes back to a link it passed, with the same
# names still to read, loops, and no path through it opens: it stays. One
# that passes more than 40 links without looping is followed no further,
# past the 32 links macOS follows and the 40 Linux does. Prints the first
# link that does not stay and its target, one per line as _names_as_lines
# writes them, and exits 1 when it leads outside, 3 when its walk passes
# more than 40 links; exits 0 when every link stays, and 2, saying why on
# stderr, when it cannot read a link. One process for every link, however
# many a root holds.
_CS_IMPORT_LINKS_PERL='
use strict; use warnings; use File::Find ();
my ($top, $dir) = @ARGV;
sub line { my ($name) = @_; $name =~ s/\\/\\\\/g; $name =~ s/\n/\\n/g; return "$name\n" }
# 1 when the link stays, 0 when it leads outside, 2 when its walk passes
# more than 40 links.
sub stays {
    my ($link, $target) = @_;
    my @at = split m{/}, substr($link, length($top) + 1);
    pop @at;
    my @rest = split m{/}, $target;
    my ($hops, %passed) = (0);
    return 0 if $target =~ m{\A/};
    while (@rest) {
        my $part = shift @rest;
        next if $part eq "" || $part eq ".";
        if ($part eq "..") {
            return 0 unless @at;
            pop @at;
            next;
        }
        push @at, $part;
        my $here = join "/", $top, @at;
        next unless -l $here;
        return 1 if $passed{join "\0", $here, @rest}++;
        return 2 if ++$hops > 40;
        my $next = readlink($here);
        defined $next or die "cs: cannot read the link $here: $!\n";
        return 0 if $next =~ m{\A/};
        pop @at;
        unshift @rest, split m{/}, $next;
    }
    return 1;
}
my $found = eval {
    local $SIG{__WARN__} = sub { die "cs: $_[0]" };
    my $first;
    File::Find::find({ no_chdir => 1, wanted => sub {
        return if defined $first || ! -l $File::Find::name;
        my $target = readlink($File::Find::name);
        defined $target or die "cs: cannot read the link $File::Find::name: $!\n";
        my $verdict = stays($File::Find::name, $target);
        $first = [$File::Find::name, $target, $verdict] unless $verdict == 1;
    } }, $dir);
    $first;
};
if ($@) { print STDERR $@; exit 2 }
exit 0 unless $found;
binmode STDOUT;
print line($found->[0]), line($found->[1]);
exit($found->[2] == 2 ? 3 : 1);
'

# Runs <command...>, setting the variable named <out> to what it prints on
# stdout and the one named <err> to what it says on stderr, which it holds
# in <err_file> meanwhile, kept apart so a warning (perl's, about a locale
# it cannot set) never reads as output. Returns the command's status.
_run_apart() {  # err_file out err command...
    local apart_out apart_status=0
    apart_out=$("${@:4}" 2>"$1") || apart_status=$?
    printf -v "$2" '%s' "$apart_out"
    printf -v "$3" '%s' "$(cat -- "$1")"
    return "$apart_status"
}

# The names git, run in <dir> with <args...> and -z among them, prints, one
# per line (_names_as_lines).
_git_names() {  # dir args...
    git -C "$1" "${@:2}" | _names_as_lines
}

# What the line <line> of <base_dir>'s .worktreeinclude makes of the
# directory it names. A line that ends in "/" (trailing spaces dropped, as
# git drops them), holds no glob and no "." or ".." name, and names an
# existing directory under <base_dir> outside .cs that git ignores whole is
# an import root: prints its path from <base_dir> and returns 0. Such a line
# means the whole directory, its links and empty directories included, as
# the base holds it. Returns 2, printing nothing, for a line that names no
# such directory. Returns 3, printing why in one line, for a directory line
# that is no root, which keeps the file-by-file copy every line gets: it is
# a .claude or a .cs below the base's top or lies in one (cs and Claude Code
# keep their own records there, other worktrees among them), it is
# a link or under one, git tracks a file in it, git does not ignore it or a
# file in it, or it holds a nested repository's .git (a tree copy would fork
# that repository, or share its git directory). Returns 4, printing why,
# when the root cannot be cloned as it is: a link inside it leads out of the
# base's checkout, or on through more than 40 links (_CS_IMPORT_LINKS_PERL:
# a write through the feature's copy would land outside the feature).
# Returns 1, printing what they said, when git, find or perl cannot answer.
# The messages name the line's source as <list>, by default the base's
# .worktreeinclude. What git, find and perl say on stderr goes through
# <err_file> (_run_apart). Given <witness_file>, writes there the path from
# <base_dir> of the nested repository's .git, or of the link that does not
# stay, that it names in its message: while that entry is as it is, the
# directory stays no root. Runs command-substituted: never warns or exits.
_worktree_import_line() {  # base_dir line err_file [list] [witness_file]
    local base="$1" line="$2" list="${4:-$1/.worktreeinclude}" path said status tracked link links escaping target open repo nl=$'\n'
    line=${line%$'\r'}
    while [ "${line% }" != "$line" ]; do line=${line% }; done
    case "$line" in
        ""|"#"*|"!"*) return 2 ;;
        */) ;;
        *) return 2 ;;
    esac
    case "$line" in *[*?[\\]*) return 2 ;; esac
    path=${line#/}
    path=${path%/}
    case "/$path/" in */./*|*/../*|//) return 2 ;; esac
    case "$path" in .cs|.cs/*) return 2 ;; esac
    case "/$path/" in
        */.cs/*|*/.claude/*)
            printf '%s names the directory %s, which is or lies in a directory cs and Claude Code keep their own records in, so it is no import root: cs copies the files in it that git ignores one by one.' \
                "$list" "$(_printable_name "$line")"
            return 3
            ;;
    esac
    if _path_goes_through_a_link "$base" "$path"; then
        printf '%s names the directory %s, and %s is or goes through a link, so it is no import root: cs copies the files in it that git ignores one by one.' \
            "$list" "$(_printable_name "$line")" "$(_printable_name "$base/$path")"
        return 3
    fi
    [ -d "$base/$path" ] || return 2
    if ! _run_apart "$3" tracked said _git_names "$base" ls-files -z -- ":(literal)$path/"; then
        printf 'git could not list the files it tracks in %s, which %s names, so no feature was created:\n%s\n' \
            "$(_printable_name "$path/")" "$list" "$said"
        return 1
    fi
    if [ -n "$tracked" ]; then
        printf '%s names the directory %s, which holds files git tracks, such as %s, so it is no import root: cs copies the files in it that git ignores one by one.' \
            "$list" "$(_printable_name "$line")" "$(_printable_name "$(printf '%b' "${tracked%%"$nl"*}")")"
        return 3
    fi
    status=0
    # The "./" keeps git from reading a name that starts with ":" as
    # pathspec magic, which check-ignore has no option to turn off.
    said=$(git -C "$base" check-ignore -q -- "./$path/" 2>&1) || status=$?
    if [ "$status" = 1 ]; then
        printf '%s names the directory %s, which git does not ignore whole, so it is no import root: cs copies the files in it that git ignores one by one.' \
            "$list" "$(_printable_name "$line")"
        return 3
    elif [ "$status" != 0 ]; then
        printf 'git could not say whether it ignores %s, which %s names, so no feature was created:\n%s\n' \
            "$(_printable_name "$path/")" "$list" "$said"
        return 1
    fi
    # Ignoring the directory's entries can still leave one of them out
    # (a "!" line), which check-ignore of the directory does not see.
    if ! _run_apart "$3" open said _git_names "$base" ls-files -z --others --exclude-standard -- ":(literal)$path/"; then
        printf 'git could not list the files it does not ignore in %s, which %s names, so no feature was created:\n%s\n' \
            "$(_printable_name "$path/")" "$list" "$said"
        return 1
    fi
    if [ -n "$open" ]; then
        printf '%s names the directory %s, which git does not ignore whole: it does not ignore %s, so it is no import root: cs copies the files in it that git ignores one by one.' \
            "$list" "$(_printable_name "$line")" "$(_printable_name "$(printf '%b' "${open%%"$nl"*}")")"
        return 3
    fi
    if ! _run_apart "$3" repo said find "$base/$path" -name .git -print -quit; then
        printf 'cs could not look for a nested repository in %s, which %s names, so no feature was created:\n%s\n' \
            "$(_printable_name "$base/$path")" "$list" "$said"
        return 1
    fi
    if [ -n "$repo" ]; then
        [ -z "${5:-}" ] || printf '%s' "${repo#"$base/"}" > "$5"
        printf '%s names the directory %s, and %s in it belongs to a git repository nested there, so it is no import root: cs copies the files in it that git ignores one by one.' \
            "$list" "$(_printable_name "$line")" "$(_printable_name "${repo#"$base/"}")"
        return 3
    fi
    links=0
    _run_apart "$3" escaping said perl -e "$_CS_IMPORT_LINKS_PERL" "$base" "$base/$path" || links=$?
    if [ "$links" = 1 ] || [ "$links" = 3 ]; then
        printf -v link '%b' "${escaping%%"$nl"*}"
        printf -v target '%b' "${escaping#*"$nl"}"
        [ -z "${5:-}" ] || printf '%s' "${link#"$base/"}" > "$5"
    fi
    if [ "$links" = 3 ]; then
        printf '%s names the directory %s, and %s in it is a link to %s, which leads on through more than 40 links, so cs cannot tell where a write through it would land. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created.\n' \
            "$list" "$(_printable_name "$line")" "$(_printable_name "${link#"$base/"}")" "$(_printable_name "$target")"
        return 4
    elif [ "$links" = 1 ]; then
        printf '%s names the directory %s, and %s in it is a link to %s, which from the feature'"'"'s copy leads outside the feature'"'"'s checkout, so a write through it would land outside the feature. Replace the link with what it leads to, or remove the line, then create the feature again; no feature was created.\n' \
            "$list" "$(_printable_name "$line")" "$(_printable_name "${link#"$base/"}")" "$(_printable_name "$target")"
        return 4
    elif [ "$links" != 0 ]; then
        printf 'cs could not check the links in %s, which %s names, so no feature was created:\n%s\n' \
            "$(_printable_name "$base/$path")" "$list" "$said"
        return 1
    fi
    printf '%s' "$path"
}

# Writes to <out> the import roots of <base_dir>, each ended by a NUL: the
# directories the lines of its .worktreeinclude name whole
# (_worktree_import_line). A root inside another is left to it. Prints, one
# a line, why each other directory line is no root. Prints why, and fails,
# when a root cannot be cloned as it is, or when git, find or perl cannot
# tell. What they say on stderr goes through <err_file> (_run_apart). Runs
# before git worktree add, so a refusal leaves nothing behind. Runs
# command-substituted: never warns or exits.
_worktree_import_roots() {  # base_dir out err_file
    local base="$1" list="$1/.worktreeinclude" line said status kept="" root other nl=$'\n'
    local notes=""
    local -a qualified=()
    # A list cs cannot read names no root here; _worktree_included_list
    # refuses it with git's own words.
    if [ ! -r "$list" ]; then
        : > "$2"
        return 0
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        status=0
        said=$(_worktree_import_line "$base" "$line" "$3") || status=$?
        case "$status" in
            0) qualified+=("$said") ;;
            2) ;;
            3) notes="$notes$said$nl" ;;
            *)
                printf '%s\n' "$said"
                return 1
                ;;
        esac
    done < "$list"
    for root in ${qualified[@]+"${qualified[@]}"}; do
        for other in "${qualified[@]}"; do
            case "$root/" in "$other"/?*) continue 2 ;; esac
        done
        case "$nl$kept" in *"$nl$root$nl"*) continue ;; esac
        kept="$kept$root$nl"
        printf '%s\0' "$root"
    done > "$2"
    printf '%s' "$notes"
}

# The size from which a directory git ignores whole is offered as an import
# root at a new feature (_offer_import_roots), in KiB as du -sk counts them:
# 100 MB.
CS_IMPORT_OFFER_MIN_KIB=102400

# The file in a base's machine-local .cs/local that names, one path from the
# base a line, each directory a person declined to have cloned into features
# (_offer_import_roots); cs never offers one of them again. Each machine's
# person answers for their own disk.
CS_IMPORT_DECLINED_FILE=".cs/local/worktree-imports-declined"

# The file in a base's machine-local .cs/local that names each directory cs
# measured for the offer (_offer_import_roots) and does not offer, so a later
# create does not measure it again. One directory a line, as its kind, its
# path from the base and, for all kinds but hinted, the path from the base of
# what keeps it out, with a tab between them:
#   hinted      cs named it where nobody could answer: not measured or named
#               again there, and measured and asked about at a terminal,
#               where a yes or a no removes the line
#   start       the commit a feature starts from does not hold that
#               .gitignore, or that name, as the base does
#   repository  that .git of a nested repository lies in it
#   link        that link in it leads out of the base
#   unreadable  du cannot read that directory in it
# A line counts only while what it names still keeps the directory out
# (_import_offer_still_out), so a directory is measured again, and offered,
# once that is gone. A directory under the size limit is in no line: only du
# can tell that it grew. Nor is one whose path, or what keeps it out, holds a
# tab or a newline, which no line can carry, nor one cs can name no single
# entry for (a "!" exception, a file git tracks): each is measured at every
# create.
CS_IMPORT_NOT_OFFERED_FILE=".cs/local/worktree-imports-not-offered"

# Whether a feature that starts at the commit <start> would ignore <path>
# under <base_dir> as the base does. Git ignores a path by the .gitignore
# files of the directories above it, by .git/info/exclude and by the user's
# own excludes file; a feature shares the last two with its base, and what a
# directory git ignores whole holds is copied with it. So the answer is the
# base's when <start> holds each .gitignore above <path>, from the base's top
# down to the directory that holds it, exactly as the base's checkout has it
# (a regular file both sides, the base's as it lies being what a checkout
# of <start> would write, line ends and filters applied, or absent
# both sides), holds a directory or nothing at each name on the way, and
# holds nothing at <path>. That is sufficient, never necessary: a .gitignore
# that differs by a line that does not bear on <path> reads as one that
# differs. Returns 0 when it would; 3, printing the path from <base_dir> of
# the first name that differs, when it may not; 1, printing why, when git
# cannot say. What git says on stderr goes through <err_file> (_run_apart).
# Runs command-substituted: never warns or exits.
_import_offer_start_matches() {  # base_dir start path err_file
    local base="$1" start="$2" path="$3" rest="$3" dir="" file held said sha now status missing="" entry index above mode
    if ! said=$(git -C "$base" rev-parse -q --verify "$start^{commit}" 2>&1); then
        printf 'git could not read %s, where the feature would start, so no feature was created:\n%s\n' "$start" "$said"
        return 1
    fi
    # Each name is asked of git as "<start>:<name>", which git reads letter
    # for letter: a pathspec would take a name that starts with ":" for
    # magic. dir is each directory above <path> in turn, the base's top
    # first, as "" or with its "/".
    while :; do
        file="$dir.gitignore"
        held=""
        if [ -z "$missing" ]; then
            if ! _run_apart "$4" held said _git_names "$base" ls-tree -z "$start:${dir%/}" -- .gitignore; then
                printf 'git could not read what %s holds in %s, so no feature was created:\n%s\n' \
                    "$start" "$(_printable_name "${dir:-the top of the repository}")" "$said"
                return 1
            fi
        fi
        case "$held" in
            ""|"100644 blob "*|"100755 blob "*) ;;
            *)
                printf '%s' "$file"
                return 3
                ;;
        esac
        sha=${held%%$'\t'*}
        sha=${sha##* }
        mode=${held%% *}
        if [ -L "$base/$file" ] || { [ -e "$base/$file" ] && [ ! -f "$base/$file" ]; }; then
            printf '%s' "$file"
            return 3
        elif [ -f "$base/$file" ]; then
            if [ -z "$sha" ]; then
                printf '%s' "$file"
                return 3
            fi
            # git says whether the file is the one <start> holds, line ends
            # and filters being its to judge: the base's index holds
            # <start>'s blob for the name, and git finds the file unchanged
            # from it, reading the file where the index's record of it is
            # out of date, whatever diff.autoRefreshIndex says.
            if ! _run_apart "$4" held said _git_names "$base" --literal-pathspecs ls-files -v -s -z -- "$file"; then
                printf 'git could not read what the index of %s holds for %s, so no feature was created:\n%s\n' \
                    "$(_printable_name "$base")" "$(_printable_name "$file")" "$said"
                return 1
            fi
            # held is "<tag> <mode> <blob> <stage><TAB><name>", one line for
            # each entry of the name.
            entry=${held%%$'\t'*}
            if [ -n "$held" ] && [ "$held" != "${held%$'\n'*}" ]; then
                printf '%s' "$file"
                return 3
            elif [ -n "$held" ] && [ "${entry#? * }" != "$sha 0" ]; then
                # An entry added with intent only holds no blob yet, and
                # git diff-files lists it as a file to add: that one is
                # compared as a file the index does not hold.
                if ! _run_apart "$4" held said _git_names "$base" --literal-pathspecs diff-files --diff-filter=A --name-only -z -- "$file"; then
                    printf 'git could not read what the index of %s holds for %s, so no feature was created:\n%s\n' \
                        "$(_printable_name "$base")" "$(_printable_name "$file")" "$said"
                    return 1
                fi
                if [ -z "$held" ]; then
                    printf '%s' "$file"
                    return 3
                fi
                held=""
            fi
            # git does not look at a file the index does not hold, or one it
            # is told to skip or to assume unchanged: that one is compared
            # through an index apart that holds <start>'s blob alone, whole
            # in its one file: a split one would leave its shared part in
            # the base's git folder.
            index=""
            status=0
            if [ -n "$held" ] && [ "${entry%% *}" = H ]; then
                GIT_OPTIONAL_LOCKS=0 git -C "$base" --literal-pathspecs -c diff.autoRefreshIndex=true diff --quiet --no-ext-diff -- "$file" 2> "$4" || status=$?
            elif ! index=$(mktemp -d "${TMPDIR:-/tmp}/cs-offer-index.XXXXXX" 2> "$4"); then
                status=2
            else
                if GIT_INDEX_FILE="$index/index" git -C "$base" -c core.splitIndex=false update-index --add --cacheinfo "$mode,$sha,$file" 2> "$4"; then
                    GIT_INDEX_FILE="$index/index" GIT_OPTIONAL_LOCKS=0 git -C "$base" --literal-pathspecs -c core.splitIndex=false -c diff.autoRefreshIndex=true diff --quiet --no-ext-diff -- "$file" 2> "$4" || status=$?
                else
                    status=2
                fi
                rm -f -- "$index/index" "$index/index.lock" 2>> "$4" && rmdir -- "$index" 2>> "$4" || status=2
            fi
            if [ "$status" = 1 ]; then
                printf '%s' "$file"
                return 3
            elif [ "$status" != 0 ]; then
                printf 'git could not compare %s with the one %s holds, so no feature was created:\n%s\n' \
                    "$(_printable_name "$base/$file")" "$start" "$(cat -- "$4")"
                return 1
            fi
        elif [ -n "$sha" ]; then
            printf '%s' "$file"
            return 3
        fi
        [ "$rest" != "${rest#*/}" ] || break
        above=$dir
        now=${rest%%/*}
        dir="$dir$now/"
        rest=${rest#*/}
        [ -z "$missing" ] || continue
        # What <start> holds at the next directory: nothing, so no
        # .gitignore under it either, a directory, or something else.
        # Its entry in the directory above says which, by its mode: a
        # submodule's commit is not the base's repository's to read.
        if ! _run_apart "$4" held said _git_names "$base" --literal-pathspecs ls-tree -z "$start:${above%/}" -- "$now"; then
            printf 'git could not read what %s holds at %s, so no feature was created:\n%s\n' \
                "$start" "$(_printable_name "$dir")" "$said"
            return 1
        fi
        case "$held" in
            "") missing=1 ;;
            "040000 tree "*) ;;
            *)
                printf '%s' "${dir%/}"
                return 3
                ;;
        esac
    done
    if [ -z "$missing" ] && git -C "$base" rev-parse -q --verify "$start:$path" > /dev/null 2> "$4"; then
        printf '%s' "$path"
        return 3
    fi
}

# Whether a kind, a path and what keeps the path out can be one line of
# CS_IMPORT_NOT_OFFERED_FILE.
_import_offer_recordable() {  # path witness
    case "$1$2" in
        *$'\t'*|*$'\n'*) return 1 ;;
        *) return 0 ;;
    esac
}

# Whether what a line of CS_IMPORT_NOT_OFFERED_FILE names (<kind>, <path>,
# <witness>) still keeps <path> under <base_dir> from the offer at a feature
# that starts at <start>. Returns 0 when it does, so the directory needs no
# measuring; 1 when it may not, and for a line cs cannot read as one of its
# own, so the directory is measured and checked in full; 2, printing why,
# when git cannot say. Each answer of 0 is certain: a hinted directory stays
# out wherever nobody can answer (its caller sorts one as any other when
# someone can), the start check is the one the offer runs
# (_import_offer_start_matches), a .git that still lies under the directory
# with no link on the way is a nested repository's, the link is judged again
# by the check that named it (_CS_IMPORT_LINKS_PERL, run on that one link),
# and a directory its owner cannot read or enter still stops du. Runs
# command-substituted: never warns or exits.
_import_offer_still_out() {  # base_dir kind path witness start err_file
    local base="$1" path="$3" witness="$4" status=0 said
    case "$2" in
        hinted) return 0 ;;
        start)
            said=$(_import_offer_start_matches "$base" "$5" "$path" "$6") || status=$?
            case "$status" in
                0) return 1 ;;
                3) return 0 ;;
                *)
                    printf '%s\n' "$said"
                    return 2
                    ;;
            esac
            ;;
        repository|link|unreadable) ;;
        *) return 1 ;;
    esac
    case "/$witness/" in */../*|*/./*|*//*) return 1 ;; esac
    case "$witness" in
        "$path") ;;
        "$path"/*) ! _path_goes_through_a_link "$base" "${witness%/*}" || return 1 ;;
        *) return 1 ;;
    esac
    case "$2" in
        repository)
            [ "${witness##*/}" = .git ] || return 1
            if [ -e "$base/$witness" ] || [ -L "$base/$witness" ]; then
                return 0
            fi
            return 1
            ;;
        link)
            # A link that is gone is no answer of perl's: File::Find would
            # warn about the missing path.
            [ -L "$base/$witness" ] || return 1
            perl -e "$_CS_IMPORT_LINKS_PERL" "$base" "$base/$witness" > /dev/null 2> "$6" || status=$?
            case "$status" in
                1|3) return 0 ;;
                *) return 1 ;;
            esac
            ;;
        unreadable)
            ! _path_goes_through_a_link "$base" "$witness" || return 1
            if [ -d "$base/$witness" ] && { [ ! -r "$base/$witness" ] || [ ! -x "$base/$witness" ]; }; then
                return 0
            fi
            return 1
            ;;
    esac
}

# Sorts the directories git ignores whole under <base_dir> for the offer at a
# feature that starts at the commit <start>. Prints, one a line with a tab
# between the parts, "offer <KiB> <path>" for each worth offering as an
# import root, and "record <kind> <path> [<witness>]", a line of
# CS_IMPORT_NOT_OFFERED_FILE, for each it does not offer and can say what
# keeps out. One is worth offering when the line "/<path>/" names it as a
# root (_worktree_import_line), du -sk counts at least
# CS_IMPORT_OFFER_MIN_KIB in it, it is none of .cs, .claude and .git and
# lies in none, it is no regenerable directory and lies under none
# (CS_REGENERABLE_DIRS: a build or an install writes it again, or it holds
# absolute paths), <declined>, one path a line, does not name it, and a
# feature that starts at <start> would ignore it as the base does
# (_import_offer_start_matches). A directory a line of <recorded>, the
# content of CS_IMPORT_NOT_OFFERED_FILE, still keeps out
# (_import_offer_still_out) is not measured, and its line is printed again,
# but that a hinted line keeps none out when <person> says someone can
# answer;
# a line that no longer holds is dropped, and its directory sorted as any
# other. Every check by name comes before du's, so a base whose directories
# are all declined or recorded is not measured, and the root checks, which
# walk the directory as du does, and the start check come after it, for the
# ones big enough. A name that cannot be one line of .worktreeinclude (a
# backslash, a newline, a glob character) is not offered. A directory du
# cannot measure is not offered, and why goes to stderr, as does why the
# start keeps one out; a recorded directory is silent. Prints why alone, and
# fails, when git cannot list or check the directories. What git, du, find
# and perl say on stderr goes through <err_file> (_run_apart), and what
# keeps a directory from being a root through <witness_file>
# (_worktree_import_line). Runs command-substituted: never exits.
_import_offer_candidates() {  # base_dir declined err_file start recorded witness_file person
    local base="$1" listing ignored said path kib status from kind rpath witness kept out="" nl=$'\n' tab=$'\t'
    if ! _run_apart "$3" listing said _git_names "$base" ls-files -z --others --ignored --exclude-standard --directory; then
        printf 'git could not list the directories it ignores in %s, so no feature was created:\n%s\n' "$base" "$said"
        return 1
    fi
    # git lists a directory that holds nothing but what it ignores beside
    # the directories it ignores; check-ignore keeps the latter.
    if ! listing=$(printf '%s\n' "$listing" \
            | env LC_ALL=C awk '/\/$/ && index($0, "\\") == 0 && $0 !~ /[*?[]/ && $0 !~ /(^|\/)\.(cs|claude|git)\//' \
            | _regenerable_filter other); then
        printf 'cs could not sort the directories git ignores in %s, so no feature was created\n' "$base"
        return 1
    fi
    [ -n "$listing" ] || return 0
    status=0
    # Each name goes in after "./", which check-ignore prints back, so git
    # reads none that starts with ":" as pathspec magic.
    ignored=$(printf '%s\n' "$listing" | sed 's|^|./|' | tr '\n' '\0' | git -C "$base" check-ignore -z --stdin 2> "$3" | tr '\0' '\n' | sed 's|^\./||') || status=$?
    if [ "$status" != 0 ] && [ "$status" != 1 ]; then
        printf 'git could not say which directories it ignores in %s, so no feature was created:\n%s\n' "$base" "$(cat -- "$3")"
        return 1
    fi
    while IFS= read -r path; do
        path=${path%/}
        [ -n "$path" ] || continue
        case "$nl$2$nl" in *"$nl$path$nl"*) continue ;; esac
        kept=""
        while IFS=$tab read -r kind rpath witness; do
            [ "$rpath" = "$path" ] || continue
            # A hint is no decline: with a person to ask, the directory is
            # sorted as any other, and its line stays for a create without
            # one, until an answer settles it.
            if [ "$kind" = hinted ] && [ -n "$7" ]; then
                out="${out}record$tab$kind$tab$path$nl"
                continue
            fi
            status=0
            said=$(_import_offer_still_out "$base" "$kind" "$path" "$witness" "$4" "$3") || status=$?
            case "$status" in
                0)
                    out="${out}record$tab$kind$tab$path${witness:+$tab$witness}$nl"
                    kept=1
                    break
                    ;;
                1) ;;
                *)
                    printf '%s\n' "$said"
                    return 1
                    ;;
            esac
        done <<< "$5"
        [ -z "$kept" ] || continue
        if ! _run_apart "$3" kib said du -sk "$base/$path" || [ -z "${kib%%[!0-9]*}" ]; then
            printf 'cs could not measure %s, so it does not offer to clone it into features:\n%s\n' \
                "$(_printable_name "$base/$path")" "$said" >&2
            # The first directory under it that its owner cannot read or
            # enter, when that is what stopped du. A find that fails names
            # none, and the directory is measured again at the next create.
            witness=$(find "$base/$path" -type d ! -perm -500 -print -quit 2> /dev/null) || witness=""
            witness=${witness#"$base/"}
            if [ -n "$witness" ] && _import_offer_recordable "$path" "$witness" \
                    && _import_offer_still_out "$base" unreadable "$path" "$witness" "$4" "$3"; then
                out="${out}record${tab}unreadable$tab$path$tab$witness$nl"
            fi
            continue
        fi
        kib=${kib%%[!0-9]*}
        [ "$kib" -ge "$CS_IMPORT_OFFER_MIN_KIB" ] || continue
        : > "$6"
        status=0
        said=$(_worktree_import_line "$base" "/$path/" "$3" "the line cs would add to $base/.worktreeinclude" "$6") || status=$?
        case "$status" in
            0) ;;
            2) continue ;;
            3|4)
                witness=$(cat -- "$6")
                kind="repository"
                [ "$status" = 3 ] || kind="link"
                if [ -n "$witness" ] && _import_offer_recordable "$path" "$witness" \
                        && _import_offer_still_out "$base" "$kind" "$path" "$witness" "$4" "$3"; then
                    out="${out}record$tab$kind$tab$path$tab$witness$nl"
                fi
                continue
                ;;
            *)
                printf '%s\n' "$said"
                return 1
                ;;
        esac
        # A feature's checkout ignores a directory only by what the commit it
        # starts from holds, so one that commit would not ignore as the
        # base does could not be cloned there (_worktree_clone_roots).
        # Asked only of a directory about to be offered.
        status=0
        said=$(_import_offer_start_matches "$base" "$4" "$path" "$3") || status=$?
        case "$status" in
            0) out="${out}offer$tab$kib$tab$path$nl" ;;
            3)
                case "$4" in
                    refs/heads/*) from="the branch ${4#refs/heads/}" ;;
                    *) from="the base's last commit" ;;
                esac
                printf 'cs does not offer to clone %s into features yet: the feature would start from %s, which does not hold %s as the base has it, so its checkout may not ignore the directory. cs offers the directory at a new feature once the two match.\n' \
                    "$(_printable_name "$path/")" "$from" "$(_printable_name "$said")" >&2
                ! _import_offer_recordable "$path" "$said" || out="${out}record${tab}start$tab$path$tab$said$nl"
                ;;
            *)
                printf '%s\n' "$said"
                return 1
                ;;
        esac
    done <<< "$ignored"
    printf '%s' "$out"
}

# Makes <now> the content of <base_dir>'s CS_IMPORT_NOT_OFFERED_FILE, which
# holds <was>: writes nothing when they are one, and deletes the file when
# <now> names no directory. Refuses the feature when a link is on the file's
# path, when git tracks a file in that .cs/local, or when the write fails.
# Runs as a bare statement in the main shell.
_import_not_offered_write() {  # base_dir was now
    local base="$1" file="$1/$CS_IMPORT_NOT_OFFERED_FILE" said
    [ "$3" != "$2" ] || return 0
    if _path_goes_through_a_link "$base" "$CS_IMPORT_NOT_OFFERED_FILE"; then
        error "cs records the directories it measured and does not offer to clone into features in $file, and a link is on that path, so no feature was created. Replace the link with a directory or a file, then create the feature again."
    fi
    # .cs/local is the machine's own, which git must not carry to another.
    ! said=$(cs_tracked_files_notice "$base/.cs/local" "$base") || error "$said"
    if [ -n "$3" ]; then
        said=$( { mkdir -p -- "${file%/*}" && printf '%s\n' "$3" > "$file"; } 2>&1 ) \
            || error "cs could not record in $file the directories it does not offer to clone into features, so no feature was created:
$said"
    else
        said=$(rm -f -- "$file" 2>&1) \
            || error "cs could not delete $file, which names no directory any more, so no feature was created:
$said"
    fi
}

# At a new feature of <base_dir> that has no .worktreeinclude, offers once
# to clone into each new feature every directory worth it
# (_import_offer_candidates). A base that has the file, or a link that leads
# to one, is the user's to write, and is offered nothing; a link there that
# leads to no file refuses the feature before anything is measured or asked.
# The feature <task> starts from its branch cs/<task> when the base has one,
# else from the base's HEAD. On a terminal a person watches
# (cs_interactive, and no <unattended> mark from a window cs opened), asks
# one question naming each directory, its size and the line it adds: y
# writes those lines to a new .worktreeinclude, so this create and every
# later one clone them as import roots, and any other answer records them in
# CS_IMPORT_DECLINED_FILE. Input that ends records nothing, and so does an
# empty line after the update offer asked (UPDATE_OFFER_ASKED), which shows
# the question again: the offer reads one key, and the Enter after it is no
# answer here. Elsewhere it asks nothing and writes no .worktreeinclude, and
# names on stderr each directory, its size and the line to add, once: it
# records each as hinted in CS_IMPORT_NOT_OFFERED_FILE, so no later create
# without a person measures or names it again, and the next one at a
# terminal measures it and asks. That file also takes each directory
# measured and not offered, which no create measures again while its line
# holds. Runs in the main shell before the
# create, which runs command-substituted, so the question reaches the
# terminal and a refusal stops cs: it refuses the feature when it cannot
# list the directories, write the file through no link, or record the
# answer or what it measured, through no link and in no .cs/local that
# holds a file git tracks. cs never commits or adds the file.
# What a yes to the offer wrote to the base's .worktreeinclude in this run,
# less its last newline; empty when no yes wrote the file.
_CS_IMPORT_OFFER_WROTE=""

# Leaves the base as it was before a yes to the offer, for a create that
# failed after it: removes the .worktreeinclude the yes wrote, which was not
# there before (_offer_import_roots asks only of a base without one), and
# says so on stderr in one line. A file that is no longer what the yes wrote,
# or is a link now, is left, and cs says that instead. The records the
# answer settled stay as they are: no line of them keeps the next create
# from asking. <create_status> is the failed create's own: at
# _CS_WORKTREE_HALF_MADE part of what it made is still there
# (_create_worktree_exit), so the file is left too, and cs says so rather
# than that no feature was created.
_import_offer_take_back() {  # base_dir create_status
    local file="$1/.worktreeinclude" now said
    [ -n "$_CS_IMPORT_OFFER_WROTE" ] || return 0
    if [ "$2" = "$_CS_WORKTREE_HALF_MADE" ]; then
        warn "cs leaves $file, which it wrote at your yes, as part of the half-made feature is still there; remove the file too, or the next new feature gets the directories it names." >&2
        return 0
    fi
    if [ -L "$file" ] || [ ! -f "$file" ] || ! now=$(cat -- "$file" 2> /dev/null) || [ "$now" != "$_CS_IMPORT_OFFER_WROTE" ]; then
        warn "$file is not as cs wrote it at your yes, so cs leaves it as it is, though no feature was created." >&2
        return 0
    fi
    if ! said=$(rm -f -- "$file" 2>&1); then
        warn "cs could not remove $file, which it wrote at your yes, though no feature was created; remove it, or the next new feature gets the directories it names:
$said" >&2
        return 0
    fi
    info "cs removed $file, which it wrote at your yes, as no feature was created. cs asks again at the next new feature; where the refusal above says to remove a line, answer n there." >&2
}

_offer_import_roots() {  # base_dir unattended task
    local base="$1" record="$1/$CS_IMPORT_DECLINED_FILE" declined="" err candidates entry answer said i start=HEAD
    local not_offered_file="$1/$CS_IMPORT_NOT_OFFERED_FILE" not_offered="" kept="" settled="" witness_file person="" nl=$'\n' tab=$'\t'
    local keys="[y/N]" verb=copy capability="" question
    local -a paths=() sizes=() lines=()
    [ -d "$base/.git" ] && [ ! -L "$base/.git" ] || return 0
    # A link to a file is the list the user wrote, read as one. A link that
    # leads to no file is no list, and a yes would write through it.
    if [ -L "$base/.worktreeinclude" ] && [ ! -e "$base/.worktreeinclude" ]; then
        error "$base/.worktreeinclude is a link that leads to no file, and cs writes no file through a link, so no feature was created. Replace the link with a file, or remove it, then create the feature again."
    fi
    [ ! -e "$base/.worktreeinclude" ] || return 0
    if [ -f "$record" ]; then
        declined=$(cat -- "$record") \
            || error "cs could not read $record, which lists the directories you declined to clone into features, so no feature was created"
    fi
    if [ -f "$not_offered_file" ]; then
        not_offered=$(cat -- "$not_offered_file") \
            || error "cs could not read $not_offered_file, which lists the directories it measured and does not offer to clone into features, so no feature was created"
    fi
    err=$(mktemp "${TMPDIR:-/tmp}/cs-stderr.XXXXXX" 2>&1) \
        || error "Could not make a file to hold what git and du say while cs looks for directories to clone into features, so no feature was created:
$err"
    if ! witness_file=$(mktemp "${TMPDIR:-/tmp}/cs-import-witness.XXXXXX" 2>&1); then
        rm -f "$err"
        error "Could not make a file to hold what keeps a directory from being cloned into features, so no feature was created:
$witness_file"
    fi
    if git -C "$base" rev-parse -q --verify "refs/heads/cs/$3^{commit}" >/dev/null 2>&1; then
        start="refs/heads/cs/$3"
    fi
    if cs_interactive && [ -z "$2" ]; then
        person=1
    fi
    if ! candidates=$(_import_offer_candidates "$base" "$declined" "$err" "$start" "$not_offered" "$witness_file" "$person"); then
        rm -f "$err" "$witness_file"
        error "$candidates"
    fi
    rm -f "$err" "$witness_file"
    while IFS= read -r entry; do
        case "$entry" in
            "") ;;
            "offer$tab"*)
                entry=${entry#"offer$tab"}
                sizes+=("${entry%%"$tab"*}")
                paths+=("${entry#*"$tab"}")
                lines+=("/${entry#*"$tab"}/")
                ;;
            "record$tab"*) kept="$kept${entry#"record$tab"}$nl" ;;
            *) error "cs read '$entry' where it sorts the directories to clone into features, and knows offer and record, so no feature was created" ;;
        esac
    done <<< "$candidates"
    if [ -z "$person" ] && [ "${#paths[@]}" != 0 ]; then
        for entry in "${paths[@]}"; do
            ! _import_offer_recordable "$entry" "" || kept="${kept}hinted$tab$entry$nl"
        done
    fi
    kept=${kept%"$nl"}
    # Written before the question and before the create, so no refusal that
    # follows loses what was measured.
    _import_not_offered_write "$base" "$not_offered" "$kept"
    [ "${#paths[@]}" != 0 ] || return 0
    if [ -z "$person" ]; then
        for i in "${!paths[@]}"; do
            info "$(_printable_name "${paths[i]}/") is $(_kib_human "${sizes[i]}") and git ignores it, so this feature starts without it. To clone it into each new feature, add the line $(_printable_name "${lines[i]}") to $base/.worktreeinclude." >&2
        done
        return 0
    fi
    # A volume cs cannot read reads as one that copies.
    if capability=$(_clone_capability "$base" "$SESSIONS_ROOT") && [ "$capability" = clone ]; then
        verb=clone
    fi
    printf '\n'
    for i in "${!paths[@]}"; do
        printf '    %s is %s and git ignores it: the line %s in .worktreeinclude would %s it into each new feature.\n' \
            "$(_printable_name "${paths[i]}/")" "$(_kib_human "${sizes[i]}")" "$(_printable_name "${lines[i]}")" "$verb"
    done
    case "$capability" in
        "copy "*) printf '    cs cannot clone them here, since %s, so each new feature would get a full copy.\n' "${capability#copy }" ;;
        *) ;;
    esac
    if [ "${#lines[@]}" = 1 ]; then
        question="Add this line to $base/.worktreeinclude?"
    else
        question="Add these ${#lines[@]} lines to $base/.worktreeinclude?"
    fi
    [ -z "$UPDATE_OFFER_ASKED" ] || keys="[y/n]"
    while :; do
        printf '    %s  %b%s%b %b›%b ' "$question" "$DIM" "$keys" "$NC" "$GOLD" "$NC"
        if ! read -r answer; then
            printf '\n    No answer, so cs records nothing and asks again at the next new feature.\n'
            return 0
        fi
        if [ -n "$answer" ] || [ -z "$UPDATE_OFFER_ASKED" ]; then
            break
        fi
    done
    # An answer settles each directory asked about: its hinted line, which
    # kept it quiet where nobody could answer, goes before the answer is
    # written, so a refusal of that write leaves no answer half recorded.
    while IFS= read -r entry; do
        for i in "${!paths[@]}"; do
            [ "$entry" != "hinted$tab${paths[i]}" ] || continue 2
        done
        settled="$settled$entry$nl"
    done <<< "$kept"
    settled=${settled%"$nl"}
    if [[ "$answer" =~ ^[Yy]$ ]]; then
        if [ -L "$base/.worktreeinclude" ]; then
            error "$base/.worktreeinclude is a link, and cs writes no file through a link, so no feature was created. Replace the link with a file, or remove it, then create the feature again."
        fi
        _import_not_offered_write "$base" "$kept" "$settled"
        # set -C: the write fails rather than replace a file or follow a
        # link that appeared since the check.
        _CS_IMPORT_OFFER_WROTE=$(printf '%s\n' "# cs added the lines below when you agreed to clone each directory into every new feature" "${lines[@]}")
        said=$( { set -C; printf '%s\n' "$_CS_IMPORT_OFFER_WROTE" > "$base/.worktreeinclude"; } 2>&1 ) || {
            _CS_IMPORT_OFFER_WROTE=""
            error "cs could not write $base/.worktreeinclude, so no feature was created:
$said"
        }
        if [ "${#lines[@]}" = 1 ]; then
            info "Added 1 line to $base/.worktreeinclude, so this feature and each new one get that directory. cs does not commit the file; commit it if you want it kept."
        else
            info "Added ${#lines[@]} lines to $base/.worktreeinclude, so this feature and each new one get those directories. cs does not commit the file; commit it if you want it kept."
        fi
        return 0
    fi
    if _path_goes_through_a_link "$base" "$CS_IMPORT_DECLINED_FILE"; then
        error "cs records the directories you decline to clone into features in $record, and a link is on that path, so no feature was created. Replace the link with a directory or a file, then create the feature again."
    fi
    # .cs/local is the machine's own, which git must not carry to another.
    ! said=$(cs_tracked_files_notice "$base/.cs/local" "$base") || error "$said"
    _import_not_offered_write "$base" "$kept" "$settled"
    said=$( { mkdir -p -- "${record%/*}" && printf '%s\n' "${paths[@]}" >> "$record"; } 2>&1 ) \
        || error "cs could not record your answer in $record, so no feature was created:
$said"
    info "cs will not offer these directories again; $record lists the ones you declined."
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

# find prints each source once for collision checks and a second time
# for flag candidates. Even an unflagged name can be ambiguous.
_CS_IMPORT_FLAG_INDEX_PERL="$_CS_IMPORT_KEY_PERL"'
use strict;
sub index_flags {
    my ($from,$candidate)=@_;
    local $/="\0";
    my %seen;
    while (<$from>) {
        chomp;
        my $key=key($_);
        if (exists $seen{$key}) {
            die "ambiguous import names: $seen{$key} and $_\n" if $seen{$key} ne $_;
            $candidate->{$key}=$_;
        } else {
            $seen{$key}=$_;
        }
    }
}
'

# macOS cp -p can lock a file before writing its ACL. With -N, restore
# only owner flags after the copy, children before parents. As with the
# contents cp reads, we accept that a concurrent source edit can change a
# lock between the capability check, copy and replay: this is no snapshot.
_worktree_import_flags() {  # base, worktree, relative import root (default .)
    perl -MFcntl=:DEFAULT,:mode -e "$_CS_IMPORT_FLAG_INDEX_PERL"'
        use strict;
        my ($base,$wt,$root)=@ARGV;
        my $flags="uchg,uappnd,hidden,nodump,opaque";
        my %allowed=map { $_=>1 } split /,/, $flags;

        # A physical walk alone cannot protect a previously listed name
        # from a parent becoming a link. Pin each directory before looking
        # up the next component. Only the leaf ever reaches stat or chflags.
        sub descend {
            my ($start,@parts)=@_;
            chdir $start or die "cannot enter import directory: $!\n";
            for my $part (@parts) {
                die "invalid import component\n" if $part eq "..";
                sysopen(my $dir,$part,O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or do {
                    return 0 if $!{ENOENT} || $!{ENOTDIR} || $!{ELOOP};
                    die "cannot open $part: $!\n";
                };
                return 0 unless -d $dir;
                chdir $dir or die "cannot enter $part: $!\n";
            }
            return 1;
        }
        open my $cwd,"<","." or die "$!\n";
        my @roots;
        for my $top ($base,$wt) {
            descend($cwd,$top,split m{/},$root) or exit 0;
            open my $dir,"<","." or die "$!\n";
            push @roots,$dir;
        }
        my ($src,$dst)=@roots;

        chdir $src or die "$!\n";
        open my $from,"-|","/usr/bin/find","-P",".","-print0","-flags","+$flags","-print0" or die "$!\n";
        my %candidate;
        index_flags($from,\%candidate);
        close $from or die "cannot list source flags\n";
        chdir $dst or die "$!\n";
        open my $copy,"-|","/usr/bin/find","-P",".","-depth","-print0" or die "$!\n";
        local $/="\0";
        while (<$copy>) {
            chomp;
            my $source=$candidate{key($_)};
            next unless defined $source;
            my @src_parts=split m{/},$source;
            my $src_leaf="./".pop(@src_parts);
            next unless descend($src,@src_parts);
            my @s=lstat $src_leaf;
            next if !@s && $!{ENOENT};
            die "cannot inspect $source: $!\n" unless @s;
            # BSD stat defaults to lstat. Symbolic additions leave managed
            # bits on the copy alone, including any filesystem compression.
            open my $stat,"-|","/usr/bin/stat","-f","%Sf",$src_leaf or die "$!\n";
            my $word=<$stat>;
            close $stat or die "cannot read flags on $source\n";
            my $keep=join ",",grep { $allowed{$_} } split /[,\n]/,$word;
            next unless length $keep;
            my @parts=split m{/};
            my $leaf="./".pop(@parts);
            next unless descend($dst,@parts);
            my @d=lstat $leaf;
            next if !@d && $!{ENOENT};
            die "cannot inspect copy of $_: $!\n" unless @d;
            next unless S_IFMT($d[2])==S_IFMT($s[2]);
            system("/usr/bin/chflags","-h",$keep,$leaf)==0 or die "cannot restore flags on $_\n";
        }
        close $copy or die "cannot list copied entries\n";
    ' "$1" "$2" "${3:-.}"
}

# Clones each root listed in <roots> from <base_dir> into <wt_dir> with one
# tree copy per root: cp -c -R -p with BSD's cp, cp -a --reflink=always with
# GNU's; with capability "copy <why>", cp -R -p or cp -a. Each copy keeps
# links as links, empty directories, modes and times; BSD's cp makes the two
# names of a hard link two files. Prints why, and fails, on the first root
# that cannot be placed: one the feature's checkout does not ignore (a
# reused branch with another .gitignore), one whose path there is or goes
# through a link, one the checkout already has, or a copy that fails, with
# cp's own words. Never warns and goes on. What git says on stderr goes
# through <err_file> (_run_apart). Runs command-substituted: never warns or
# exits.
_worktree_clone_roots() {  # base_dir wt_dir roots capability err_file
    local base="$1" wt="$2" root dest said status open
    local -a copy
    if _cp_is_gnu; then
        copy=(cp -a)
        [ "$4" != clone ] || copy+=(--reflink=always)
    else
        copy=(cp -R -p)
        [ "$4" != "$_CS_IMPORT_LOCKED_COPY" ] || copy+=(-N)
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
        said=$(git -C "$wt" check-ignore -q -- "./$root/" 2>&1) || status=$?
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
        if [ "$4" = "$_CS_IMPORT_LOCKED_COPY" ] && ! said=$(_worktree_import_flags "$base" "$wt" "$root" 2>&1); then
            printf 'Could not restore file flags on %s in the feature, so no feature was created:\n%s\n' \
                "$(_printable_name "$root/")" "$said"
            return 1
        fi
        # The feature's .gitignore can ignore the directory's entries and
        # still leave one of them out (a "!" line), which check-ignore of
        # the directory does not see.
        if ! _run_apart "$5" open said _git_names "$wt" ls-files -z --others --exclude-standard -- ":(literal)$root/"; then
            printf 'git could not list the files it does not ignore in the copy of %s, so no feature was created:\n%s\n' \
                "$(_printable_name "$root/")" "$said"
            return 1
        fi
        if [ -n "$open" ]; then
            printf "git does not ignore %s in the feature's checkout, whose .gitignore differs, so git add -A in the feature would commit it; no feature was created. Ignore it on the feature's branch, or remove the line %s from .worktreeinclude, then create the feature again.\n" \
                "$(_printable_name "$(printf '%b' "${open%%$'\n'*}")")" "$(_printable_name "$root/")"
            return 1
        fi
    done < "$3"
}

# Clears the user flags uchg and uappnd from each entry under the roots
# listed in <roots> in <wt_dir> that has one, a link's own flags and never
# those of what it leads to, then gives the owner write access to every
# directory under them that lacks it (a locked directory refuses that
# change until it is unlocked), all of which the copy kept from the base:
# git worktree remove cannot delete what such a directory holds or such an
# entry, and fails having deleted part of the worktree.
# Only those entries change, so the status of no other file under a root
# does (_worktree_import_unchanged); a file it unlocks reads as changed and
# is compared. Flags are cleared where a find reads them (BSD's, -flags);
# elsewhere there are none to clear. Fails when a root is no directory path
# inside <wt_dir> (_worktree_import_root_inside), leaving the roots after it
# as they were, or when find, chmod or chflags does.
_worktree_import_writable() {  # wt_dir roots
    local root finder=""
    if command -v chflags > /dev/null 2>&1; then
        for finder in find /usr/bin/find ""; do
            [ -n "$finder" ] || break
            "$finder" /dev/null -prune -flags -uchg > /dev/null 2>&1 && break
        done
    fi
    while IFS= read -r -d '' root; do
        _worktree_import_root_inside "$1" "$root" || return 1
        [ -d "$1/$root" ] && [ ! -L "$1/$root" ] || continue
        [ -z "$finder" ] \
            || "$finder" "$1/$root" \( -flags -uchg -o -flags -uappnd \) -exec chflags -h nouchg,nouappnd {} + || return 1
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

# Each path given one per line on stdin (_names_as_lines), after "unchanged "
# when it lies under one of the import roots <record> names for <wt_dir>
# (checked, _worktree_import_record_check) and is no file the feature
# changed since the copy, else after "other " (_CS_IMPORT_FILES_PERL). The
# retire compares only the others with the base: an unchanged one is the
# copy's, the base's at the feature's creation, and goes with the worktree
# unread, even where the base has since changed or deleted its own copy.
# Fails when the files under the roots cannot be listed.
_worktree_import_unchanged() {  # wt_dir record
    perl -e "$_CS_IMPORT_FILES_PERL" classify "$1" "$2/roots" "$2/files"
}
