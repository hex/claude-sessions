# ABOUTME: The checkout a session's folder lies in, and who writes there: a job's claim
# ABOUTME: on it, or a running session in it. Asked before cs hands a session work.

# Captured functions here print and return codes and never warn or exit; the
# caller does. Printed records separate fields with \037 and never hold an
# empty field.

# Decode explicitly: the caller's locale may be C even on a UTF-8 volume.
_cs_fold() {
    perl -Mfeature=fc,unicode_strings -MUnicode::Normalize=NFD -MEncode=decode,encode,FB_CROAK -e '
        print encode("UTF-8", fc(NFD(decode("UTF-8", $ARGV[0], FB_CROAK))));
    ' -- "$1"
}

# The checkout <folder> lies in: git's toplevel when it is in a repository,
# else <folder>, resolved with cd -P (fails, never falls back to the path as
# given). A folder that lies inside the sessions root, under a toplevel at
# or above that root (the root lies inside some repository), keys by itself:
# plain sessions under such a root do not share one. A session linked to a
# folder outside the root keys by its toplevel. Prints
# "<dev>-<ino>\037<physical toplevel>". stat is tried as -c '%d-%i' first,
# then -f '%d-%i', by behaviour. Git runs with no GIT_DIR, GIT_WORK_TREE or
# GIT_COMMON_DIR, so the folder alone decides.
cs_checkout_key() {  # folder -> rc 0 printed; 1 folder missing or unreadable; 2 stat gave no key
    local folder top key root
    folder=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
    if top=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$folder" && git rev-parse --show-toplevel) 2>/dev/null ) \
        && [ -n "$top" ]; then
        top=$(cd -P -- "$top" 2>/dev/null && pwd -P) || return 1
        if root=$(cd -P -- "$SESSIONS_ROOT" 2>/dev/null && pwd -P) \
            && _cs_lies_within "$root" "$top" && _cs_lies_within "$folder" "$root"; then
            top="$folder"
        fi
    else
        top="$folder"
    fi
    key=$(stat -c '%d-%i' "$top" 2>/dev/null) || key=""
    _cs_checkout_key_ok "$key" || key=$(stat -f '%d-%i' "$top" 2>/dev/null) || key=""
    _cs_checkout_key_ok "$key" || return 2
    printf '%s\037%s\n' "$key" "$top"
}

# True when <key> is two decimal numbers joined by one dash.
_cs_checkout_key_ok() {  # key
    case "$1" in
        '' | *[!0-9-]* | -* | *- | *-*-*) return 1 ;;
        *-*) return 0 ;;
    esac
    return 1
}

# git status of <toplevel> into <file>: --porcelain=v1 -z -uall --no-renames,
# NUL-ended "XY path" records, every record with a path component that is
# .cs in any letter case dropped (a session's records, at any depth), and
# every record in an entry right under the sessions root that cs keeps there
# (_cs_root_record: the claims and their facts, the consent files, ...),
# which a sessions root inside the checkout puts in its status.
# Written by redirection, never held in a variable, so a NUL or a newline in
# a name survives. THE place .cs/ leaves
# the job machinery. git reads the toplevel alone (no GIT_DIR, GIT_WORK_TREE,
# GIT_COMMON_DIR or GIT_INDEX_FILE) and takes no optional lock, so a status
# never rewrites the index.
cs_checkout_status() {  # toplevel, out file -> rc 0 written; 1 git failed (file removed)
    local gtop
    # git prints paths from its own toplevel, which lies above <toplevel>
    # when a claim keys a session folder under a root inside a repository.
    if ! gtop=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
                  cd -- "$1" && git rev-parse --show-toplevel) 2>/dev/null ) || [ -z "$gtop" ]; then
        rm -f -- "$2"
        return 1
    fi
    if ! (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
          cd -- "$1" && git --no-optional-locks status --porcelain=v1 -z -uall --no-renames) \
        | _cs_status_drop_own "$gtop" > "$2"; then
        rm -f -- "$2"
        return 1
    fi
}

# The entries cs itself keeps right under the sessions root, by name: the
# claims, the consent files, spawn seeds, unattended runs, the status line's
# usage cache, the voice corpus and the sessions index; and the folders
# /finish sets aside, by the prefix of their names, each
# <prefix><worktree>.<pid> (lib/30-worktree.sh). The one list of them:
# cs_checkout_status drops these and nothing else under the root, so a
# user's own files there (a root that is a repository's top: .gitignore,
# .github/, .env, .landing-page/, .retire-notes.md) stay changed paths.
# tests/test_checkouts.sh fails when cs's code writes an entry they lack.
_CS_ROOT_RECORDS='.checkouts .groups .spawn .unattended .usage .voice index.md'
_CS_ROOT_ASIDES='.landing- .retire-'

# True when <name> is an entry of _CS_ROOT_RECORDS, or a prefix of
# _CS_ROOT_ASIDES followed by a worktree name, a dot and a pid (digits).
_cs_root_record() {  # name
    local rest e pid
    rest="$_CS_ROOT_RECORDS "
    while [ -n "$rest" ]; do
        e="${rest%% *}"
        rest="${rest#* }"
        [ "$1" != "$e" ] || return 0
    done
    rest="$_CS_ROOT_ASIDES "
    while [ -n "$rest" ]; do
        e="${rest%% *}"
        rest="${rest#* }"
        case "$1" in
            "$e"?*.?*) ;;
            *) continue ;;
        esac
        pid="${1##*.}"
        case "$pid" in
            '' | *[!0-9]*) ;;
            *) return 0 ;;
        esac
    done
    return 1
}

# True when cs_checkout_status drops <path>, relative to git's toplevel
# <toplevel>: a path in one of cs's own records (_cs_status_drop_own).
_cs_status_drops() {  # git toplevel, path
    local kept
    kept=$(printf '?? %s\0' "$2" | _cs_status_drop_own "$1" | tr -d '\000' | wc -c | tr -d ' ')
    [ "$kept" = 0 ]
}

# True when the write-set path <path>, relative to git's toplevel
# <toplevel>, lies in a record cs keeps under the sessions root:
# cs_checkout_status drops it (_cs_status_drops), or, told by identity, the
# path up to one of its components is -ef an entry of the root that is one
# of cs's (_cs_root_record): its name in another letter case on a volume
# that ignores case, or a path through a link to it. Only an entry that
# exists can be told by identity. The path's last component, unless the
# path ends in / (a folder), is compared only when it is no link: a link
# there is a file of the checkout's own, which git commits as a link.
_cs_path_in_root_record() {  # git toplevel, path
    local e prefix records="" rest c p="$1" folder=""
    ! _cs_status_drops "$1" "$2" || return 0
    for e in $_CS_ROOT_RECORDS; do
        [ ! -e "$SESSIONS_ROOT/$e" ] || records="$records$SESSIONS_ROOT/$e"$'\n'
    done
    for prefix in $_CS_ROOT_ASIDES; do
        for e in "$SESSIONS_ROOT/$prefix"*; do
            [ -e "$e" ] && _cs_root_record "${e##*/}" || continue
            records="$records$e"$'\n'
        done
    done
    [ -n "$records" ] || return 1
    rest="${2%/}"
    [ "$rest" = "$2" ] || folder=1
    [ "$rest" != . ] || return 1
    while [ -n "$rest" ]; do
        c="${rest%%/*}"
        case "$rest" in
            */*) rest="${rest#*/}" ;;
            *) rest="" ;;
        esac
        p="$p/$c"
        [ -n "$rest" ] || [ -n "$folder" ] || [ ! -L "$p" ] || return 1
        while IFS= read -r e; do
            [ -z "$e" ] || [ ! "$p" -ef "$e" ] || return 0
        done <<< "$records"
    done
    return 1
}

# The NUL-ended status records of stdin, whose paths run from git's
# <toplevel>, but those of cs's own files: a path with a .cs component in any
# letter case, and a path whose component right under the sessions root is
# one of cs's (_cs_root_record), told by identity: the folder the path names up to
# that component is -ef the sessions root. Only the component as many
# folders down as the root lies below <toplevel> can be one, so each path is
# read that deep, and a folder found -ef the root is remembered by its
# spelling.
_cs_status_drop_own() {  # toplevel
    local rec rest seen depth="" d n=0 i root_seen="" root_known=""
    if d=$(cd -P -- "$SESSIONS_ROOT" 2>/dev/null && pwd -P); then
        while :; do
            if [ "$d" -ef "$1" ]; then
                depth=$n
                break
            fi
            case "$d" in
                / | '') break ;;
            esac
            d="${d%/*}"
            [ -n "$d" ] || d=/
            n=$((n + 1))
        done
    fi
    while IFS= read -r -d '' rec; do
        case "/${rec:3}/" in
            */.[cC][sS]/*) continue ;;
        esac
        if [ -n "$depth" ]; then
            rest="${rec:3}"
            seen=""
            i=0
            while [ "$i" -lt "$depth" ]; do
                case "$rest" in
                    */*) ;;
                    *) break ;;
                esac
                seen="$seen/${rest%%/*}"
                rest="${rest#*/}"
                i=$((i + 1))
            done
            if [ "$i" = "$depth" ] && _cs_root_record "${rest%%/*}"; then
                if [ -n "$root_known" ] && [ "$seen" = "$root_seen" ]; then
                    continue
                fi
                if [ "$1$seen" -ef "$SESSIONS_ROOT" ]; then
                    root_seen="$seen"
                    root_known=1
                    continue
                fi
            fi
        fi
        printf '%s\0' "$rec"
    done
}

# A ref names a claim relative to .checkouts. The shared head folder
# itself is never a ref. Isolate validate_session_name's fatal diagnostic.
_claim_ref_ok() {
    local key="${1%%/*}" leaf
    _cs_checkout_key_ok "$key" || return 1
    [ "$1" != "$key" ] || return 0
    case "$1" in
        "$key"/fenced/*@*) leaf="${1#*/fenced/}" ;;
        *) return 1 ;;
    esac
    _job_id_ok "${leaf#*@}" && (validate_session_name "${leaf%%@*}") >/dev/null 2>&1
}

_claim_dir() {
    _claim_ref_ok "$1" || error "invalid claim reference: $1"
    printf '%s/.checkouts/%s\n' "$SESSIONS_ROOT" "$1"
}

_claim_ref_of() {
    local ref="${1#"$SESSIONS_ROOT/.checkouts/"}"
    [ "$ref" != "$1" ] && _claim_ref_ok "$ref" || return 1
    printf '%s\n' "$ref"
}

_claim_key_of() {
    _claim_ref_ok "$1" || return 1
    printf '%s\n' "${1%%/*}"
}

_claim_head_dir() {
    local dir
    dir=$(_claim_dir "$1") || return 1
    case "$1" in
        */*) dir="${dir%/*}" ;;
    esac
    printf '%s\n' "$dir"
}

_claim_listable() {
    [ ! -L "$1" ] && [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ]
}

# A fenced parent is a container, never a claim. Keep the path in
# machine-readable results and explain the distinction in diagnostics.
_claim_fenced_parent() {
    local relative="${1#"$SESSIONS_ROOT/.checkouts/"}"
    [ "$relative" != "$1" ] && [ "${relative#*/}" = fenced ] && _cs_checkout_key_ok "${relative%%/*}"
}

_claim_walk_problem() {  # path, [path annotation, claim record, or walk failure]
    if _claim_fenced_parent "$1"; then
        case "${2:-path}" in
            path) printf '%s (not a folder cs can list)\n' "$1" ;;
            *) printf '%s is not a folder cs can list\n' "$1" ;;
        esac
        return
    fi
    case "${2:-path}" in
        claim) printf 'the claim in %s is unreadable or lacks a line\n' "$1" ;;
        walk) printf '%s cannot be read\n' "$1" ;;
        path) printf '%s\n' "$1" ;;
    esac
}

# Add detail to a generic refusal only when a broken record names the container.
_claim_fenced_detail() {
    local rec dir
    rec=$(_claim_select "$1" broken) || return 0
    dir="${rec#broken$'\037'}"
    if _claim_fenced_parent "$dir"; then
        printf ': %s' "$(_claim_walk_problem "$dir" claim)"
    fi
}

# Both walks visit the key itself, then every possible holder in byte
# order. Only regular shared history files and their stages are exempt.
# Include an unreadable parent as a broken entry without descending into it.
_claim_candidates() {
    local d fenced="$1/fenced"
    printf '%s\n' "$1"
    _claim_listable "$1" || return 0
    [ -e "$fenced" ] || [ -L "$fenced" ] || return 0
    if ! _claim_listable "$fenced"; then
        printf '%s\n' "$fenced"
        return 0
    fi
    for d in "$fenced"/* "$fenced"/.[!.]* "$fenced"/..?*; do
        [ -e "$d" ] || [ -L "$d" ] || continue
        case "${d##*/}" in
            head | branch | state | .cs-tmp.head.?????? | .cs-tmp.branch.?????? | .cs-tmp.state.??????)
                if [ -f "$d" ] && [ ! -L "$d" ]; then continue; fi
                ;;
            *$'\n'* | *$'\037'*)
                # A bad name must not inject a line or field into the walk.
                printf '%s/%q\n' "$fenced" "${d##*/}"
                continue
                ;;
        esac
        printf '%s\n' "$d"
    done | env LC_ALL=C sort -u
}

# One line per claim, fields separated by \037:
#   claim|fenced group job member taker-or-dash dir
#   stale group job dir why
#   broken dir
# Keep every record even when one is broken. A missing key directory
# means no claims, but an unreadable one may hide a writer.
cs_checkout_claims() {  # folder -> 0 live, 1 none, 3 only stale, 2 broken or no key
    local rec dir f candidates rc live="" stale="" broken=""
    rec=$(cs_checkout_key "$1") || return 2
    dir="$SESSIONS_ROOT/.checkouts/${rec%%$'\037'*}"
    for f in "$SESSIONS_ROOT/.checkouts" "$dir"; do
        [ -e "$f" ] || [ -L "$f" ] || return 1
        if ! _claim_listable "$f"; then
            printf 'broken\037%s\n' "$f"
            return 2
        fi
    done
    candidates=$(_claim_candidates "$dir") || return 2
    while IFS= read -r f; do
        rc=0
        rec=$(_claim_read "$f") || rc=$?
        case "$rc" in
            0) live="$live$rec"$'\n' ;;
            1) ;;
            3) stale="$stale$rec"$'\n' ;;
            *) broken="$broken$rec"$'\n' ;;
        esac
    done <<< "$candidates"
    printf '%s' "$live$stale$broken"
    [ -z "$broken" ] || return 2
    [ -z "$live" ] || return 0
    [ -z "$stale" ] || return 3
    return 1
}

# Select a single record by kind and, when supplied, exact job identity.
# Only a live-job lookup accepts both live kinds.
_claim_select() {  # records, kind|live, [group, job]
    local line kind group job rest
    while IFS= read -r line; do
        IFS=$'\037' read -r kind group job rest <<< "$line"
        case "$2:$kind" in
            live:claim | live:fenced) ;;
            *) [ "$kind" = "$2" ] || continue ;;
        esac
        [ "$#" = 2 ] || { [ "$group" = "$3" ] && [ "$job" = "$4" ]; } || continue
        printf '%s\n' "$line"
        return 0
    done <<< "$1"
    return 1
}

# True when <file> holds a NUL byte. bash 5 drops a NUL from a line it
# reads and bash 3.2 ends the line there, so such a claim names no member
# cs can tell; its readers count it as broken.
_claim_holds_nul() {  # file
    [ "$(env LC_ALL=C tr -cd '\000' 2>/dev/null < "$1" | wc -c | tr -d ' ')" != 0 ]
}

# The claim in claim folder <dir>, as cs_checkout_claims prints it: claim, fenced,
# stale (ruling 13) or broken record (one holding a NUL byte included). rc 0
# claim; 1 none, nothing printed; 3 stale; 2 broken.
_claim_read() {  # claim dir
    local dir="$1" line group="" job="" member="" path="" taker="-" kind=claim
    if ! _claim_listable "$dir" || ! _claim_ref_of "$dir" >/dev/null; then
        printf 'broken\037%s\n' "$dir"
        return 2
    fi
    [ -e "$dir/claim" ] || [ -L "$dir/claim" ] || return 1
    if [ -L "$dir/claim" ] || [ ! -f "$dir/claim" ] || [ ! -r "$dir/claim" ] || _claim_holds_nul "$dir/claim"; then
        printf 'broken\037%s\n' "$dir"
        return 2
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "group: "*) [ -n "$group" ] || group="${line#group: }" ;;
            "job: "*) [ -n "$job" ] || job="${line#job: }" ;;
            "member: "*) [ -n "$member" ] || member="${line#member: }" ;;
            "path: "*) [ -n "$path" ] || path="${line#path: }" ;;
        esac
    done < "$dir/claim"
    if _claim_has "$dir" taken; then
        taker=$(_claim_taken_field "$dir" session)
        [ -n "$taker" ] || taker="-"
    fi
    if ! _cs_claim_field_ok "$group" || ! _cs_claim_field_ok "$member" \
        || ! _cs_claim_field_ok "$taker" || [ -z "$path" ] \
        || [ "${#job}" -gt 40 ]; then
        printf 'broken\037%s\n' "$dir"
        return 2
    fi
    case "$job" in
        '' | . | .. | *[!A-Za-z0-9._-]*)
            printf 'broken\037%s\n' "$dir"
            return 2
            ;;
    esac
    case "$dir" in
        "$SESSIONS_ROOT/.checkouts/"*/fenced/*)
            kind=fenced
            if [ "$dir" != "${dir%/*}/$group@$job" ]; then
                printf 'broken\037%s\n' "$dir"
                return 2
            fi
            ;;
    esac
    if ! is_session_dir "$SESSIONS_ROOT/$group"; then
        printf 'stale\037%s\037%s\037%s\037%s\n' "$group" "$job" "$dir" "$group is not a session"
        return 3
    fi
    if [ ! -d "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" ]; then
        printf 'stale\037%s\037%s\037%s\037%s\n' "$group" "$job" "$dir" "its job folder is gone"
        return 3
    fi
    printf '%s\037%s\037%s\037%s\037%s\037%s\n' "$kind" "$group" "$job" "$member" "$taker" "$dir"
}

# True when a session name read from a claim can stand in a path and in a
# record: not empty, no slash, not . or .., no \037.
_cs_claim_field_ok() {  # value
    case "$1" in
        '' | . | .. | */* | *$'\037'*) return 1 ;;
    esac
    return 0
}

# True when <path> is <ancestor> or lies inside it, decided by identity: a
# folder at or above <path> is the same folder as <ancestor> (-ef), never a
# string compare, so a path typed in another letter case still counts.
# Both are absolute.
_cs_lies_within() {  # path, ancestor
    local d="$1"
    while :; do
        [ ! "$d" -ef "$2" ] || return 0
        case "$d" in
            / | '') return 1 ;;
        esac
        d="${d%/*}"
        [ -n "$d" ] || d=/
    done
}

# True when the session at the sessions-root entry <entry> is another than
# the one at <dir>, with its folder inside that one's: the physical folder
# <entry> leads to, so an entry that links into <dir> counts. False when
# <dir> is a link, whose removal or rename takes no folder with it. Twin of
# entry_inside in tui/src/session.rs.
_cs_entry_inside() {  # entry, dir
    local phys
    [ ! "$1" -ef "$2" ] && [ ! -L "$2" ] || return 1
    phys=$(cd -P -- "$1" 2> /dev/null && pwd -P) || return 1
    _cs_lies_within "$phys" "$2"
}

# True when the sessions-root entries <entry> and <dir> are one folder.
_cs_same_entry() {  # entry, dir
    [ "$1" -ef "$2" ]
}

# A fenced reservation among <records> stops the route before it stages work.
# The job's own spawn and the open of its taker pass before they ask here.
_claim_refuse_fenced() {  # member, records
    local row group job
    row=$(_claim_select "$2" fenced) || return 0
    IFS=$'\037' read -r _ group job _ <<< "$row"
    error "$1's checkout is reserved by fenced job $group/$job"
}

# Inventory independent of claims, including sessions hidden behind a writer.
cs_checkout_sessions() {  # folder -> names, or rc 2 when unknown
    local folder="$1" rec key top ps_out entry name phys
    rec=$(cs_checkout_key "$folder") || return 2
    key="${rec%%$'\037'*}"
    top="${rec#*$'\037'}"
    if ! ps_out=$("${CS_PS_BIN:-ps}" -wwAo args= 2>/dev/null); then
        return 2
    fi
    for entry in "$SESSIONS_ROOT"/* "$SESSIONS_ROOT"/.[!.]* "$SESSIONS_ROOT"/..?*; do
        [ -e "$entry" ] || continue
        is_session_dir "$entry" || continue
        name="${entry##*/}"
        phys=$(cd -P -- "$entry" 2>/dev/null && pwd -P) || continue
        _cs_lies_within "$phys" "$top" || continue
        rec=$(cs_checkout_key "$phys") || continue
        [ "${rec%%$'\037'*}" = "$key" ] || continue
        cs_session_running "$name" "$ps_out" || continue
        printf '%s\n' "$name"
    done
    return 0
}

# Two NUL-terminated sets relative to the same physical top. Compare
# stat identities (the same device/inode test as -ef) until a missing
# component requires conservative Unicode comparison. Never follow links
# out of a grant. A hard-linked leaf can also alias a different parent.
_writesets_overlap() {  # top, left, right -> 0 pair, 1 disjoint, 2 unknown
    local rc=0
    perl -Mstrict -Mfeature=fc,unicode_strings -MUnicode::Normalize=NFD -MEncode=decode,FB_CROAK -e '
        $SIG{__DIE__} = sub { exit 2 };
        my $top = shift;
        sub entries {
            open my $fh, "<:raw", shift or die;
            local $/ = "\0";
            my @list;
            while (defined(my $name = <$fh>)) {
                chomp $name or die;
                die if $name =~ m{^/|//};
                my ($path, @parts) = ($top);
                for my $part (split m{/}, $name) {
                    die if $part eq "." || $part eq ".." || !length $part;
                    $path .= "/$part";
                    my @st = lstat $path;
                    die if @st ? -l _ : !$!{ENOENT};
                    my $id = @st ? "$st[0]:$st[1]" : "";
                    push @parts, [$id, fc(NFD(decode("UTF-8", $part, FB_CROAK)))];
                }
                die unless @parts;
                push @list, [$name, \@parts];
            }
            close $fh or die;
            return @list;
        }
        my @a = entries(shift);
        my @b = entries(shift);
        for my $a (@a) {
            PAIR: for my $b (@b) {
                my ($x, $y) = ($a->[1], $b->[1]);
                unless ($x->[-1][0] ne "" && $x->[-1][0] eq $y->[-1][0]) {
                    for (my $i = 0; $i < @$x && $i < @$y; ++$i) {
                        my $k = ($x->[$i][0] && $y->[$i][0]) ? 0 : 1;
                        next PAIR if $x->[$i][$k] ne $y->[$i][$k];
                    }
                }
                print "$a->[0]\037$b->[0]\n";
                exit 0;
            }
        }
        exit 1;
    ' -- "$1" "$2" "$3" 2>/dev/null || rc=$?
    [ "$rc" -le 1 ] || return 2
    return "$rc"
}

# Check the actual member key as well as Git discovery: a sessions root
# inside a larger repository can make these disagree.
_claim_fenced_repo() (  # key, top, member
    local rec actual format rc=0
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    rec=$(cs_checkout_key "$SESSIONS_ROOT/$3") || error "cannot identify the checkout of $3"
    actual=$(git -C "$2" rev-parse --show-toplevel 2>/dev/null) || actual=""
    [ "${rec%%$'\037'*}" = "$1" ] && [ "${rec#*$'\037'}" -ef "$2" ] && [ "$actual" -ef "$2" ] \
        || error "fenced jobs require the checkout key to name Git's toplevel ($2)"
    [ -d "$2/.git" ] && [ ! -L "$2/.git" ] || error "fenced jobs require a plain repository, not a linked worktree ($2)"
    format=$(git -C "$2" config --get extensions.refStorage 2>/dev/null) || rc=$?
    [ "$rc" = 1 ] || { [ "$rc" = 0 ] && [ "$format" = files ]; } \
        || error "fenced jobs require file-based refs, not reftable ($2)"
)

_claim_check_sessions() {  # top, group, claim records
    local sessions name kind group job member taker dir allowed
    sessions=$(cs_checkout_sessions "$1") || error "cannot list running sessions in $1"
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        [ ! "$SESSIONS_ROOT/$name" -ef "$SESSIONS_ROOT/$2" ] || continue
        allowed=""
        while IFS=$'\037' read -r kind group job member taker dir; do
            [ "$kind" = fenced ] && [ "$taker" != - ] || continue
            [ "$SESSIONS_ROOT/$name" -ef "$SESSIONS_ROOT/$taker" ] || continue
            _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" || allowed=yes
        done <<< "$3"
        [ -n "$allowed" ] || error "session $name runs in $1; close it before reserving a fenced job"
    done <<< "$sessions"
}

# Who writes in <folder>'s checkout: the live claims, else a
# running session whose folder lies in that checkout (cs_session_running),
# other than <except>, the caller.
# Candidates are the sessions-root entries whose physical folder lies in the
# toplevel (_cs_lies_within, by identity), each confirmed by cs_checkout_key,
# so a feature worktree inside its base's folder is not the base's writer;
# ps runs once.
# Prints the claim record, or "session \037 <name>", or only the stale
# record, or with rc 2 the broken record, or "ps \037 <ps command>" when ps
# could not list processes. A folder that does not exist yet (a new session)
# has no writer; one whose checkout or ps cannot be read is rc 2.
cs_checkout_writer() {  # folder, [except session] -> rc 0 writer; 1 none; 3 none, stale claim printed; 2 cannot tell
    local folder="$1" except="${2:-}" rec sessions name claim claim_rc=0 stale=""
    [ -e "$folder" ] || [ -L "$folder" ] || return 1
    claim=$(cs_checkout_claims "$folder") || claim_rc=$?
    case "$claim_rc" in
        0)
            while IFS= read -r rec; do
                case "$rec" in
                    claim$'\037'* | fenced$'\037'*) printf '%s\n' "$rec" ;;
                esac
            done <<< "$claim"
            return 0
            ;;
        1) ;;
        3) stale=$(_claim_select "$claim" stale) ;;
        *) _claim_select "$claim" broken || :; return 2 ;;
    esac
    if ! sessions=$(cs_checkout_sessions "$folder"); then
        printf 'ps\037%s\n' "${CS_PS_BIN:-ps}"
        return 2
    fi
    while IFS= read -r name; do
        [ -n "$name" ] && [ "$name" != "$except" ] || continue
        printf 'session\037%s\n' "$name"
        return 0
    done <<< "$sessions"
    if [ -n "$stale" ]; then
        printf '%s\n' "$stale"
        return 3
    fi
    return 1
}

# The claim folder of <folder>'s checkout, printed, when its claim names job
# <group>/<id>. rc 1 when there is no claim or it names another job (a stale
# one included); rc 2 when cs cannot read it.
_claim_of_job() {  # folder, group, id
    local rec rc=0
    rec=$(cs_checkout_claims "$1") || rc=$?
    case "$rc" in
        0) ;;
        1 | 3) return 1 ;;
        *) return 2 ;;
    esac
    rec=$(_claim_select "$rec" live "$2" "$3") || return 1
    printf '%s\n' "${rec##*$'\037'}"
}

# The entries under .checkouts that can hold a claim, one per line, in name
# order: checkout keys and their fenced claim folders. An entry
# under any other name (a claim folder copied by hand to <key>.bak) holds no
# claim any reader sees. The one list of them, which _claim_naming_job and
# _claim_publish's -ef pass both read. rc 2, printing only what it cannot
# read, when cs cannot read the claims: .checkouts is a link or no folder,
# or one cs cannot list; such an entry is a link, no folder or one cs cannot
# list; or its claim file is not a regular file cs can read. Every entry is
# read before it answers, so one it cannot read decides wherever it sorts.
_claim_folders() {
    local root="$SESSIONS_ROOT/.checkouts" keydir candidates d c out=""
    [ -e "$root" ] || [ -L "$root" ] || return 0
    if [ -L "$root" ] || [ ! -d "$root" ] || [ ! -r "$root" ] || [ ! -x "$root" ]; then
        printf '%s\n' "$root"
        return 2
    fi
    for keydir in "$root"/*; do
        [ -e "$keydir" ] || [ -L "$keydir" ] || continue
        _cs_checkout_key_ok "${keydir##*/}" || continue
        candidates=$(_claim_candidates "$keydir") || return 2
        while IFS= read -r d; do
            if ! _claim_listable "$d" || ! _claim_ref_of "$d" >/dev/null; then
                printf '%s\n' "$d"
                return 2
            fi
            c="$d/claim"
            if { [ -e "$c" ] || [ -L "$c" ]; } && { [ -L "$c" ] || [ ! -f "$c" ] || [ ! -r "$c" ]; }; then
                printf '%s\n' "$c"
                return 2
            fi
            out="$out$d"$'\n'
        done <<< "$candidates"
    done
    printf '%s' "$out"
}

# The claim folders whose claims name job <group>/<id>, one per line, in
# name order (_claim_folders), whatever checkout each lies on: a member
# folder deleted, or deleted and made again, no longer leads to them. One is
# the rule; more come from a claim folder copied by hand. rc 1 when no claim
# names the job; rc 2, printing what it cannot read, when cs cannot read the
# claims (_claim_folders).
_claim_naming_job() {  # group, id
    local folders d c found=""
    folders=$(_claim_folders) || { printf '%s\n' "$folders"; return 2; }
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        c="$d/claim"
        [ -e "$c" ] || continue
        if [ "$(_claim_names "$c")" = "$1"$'\037'"$2" ]; then
            found="$found$d"$'\n'
        fi
    done <<< "$folders"
    [ -n "$found" ] || return 1
    printf '%s' "$found"
}

# The live claims whose member, or whose group, is the session whose folder
# is <dir>, one "<group>\037<job>\037<member>\037<claim dir>" line each, in
# name order (_claim_folders). The claim names that session when the
# sessions-root entry it names is the same folder (-ef), so a name typed in
# another letter case or a link to the folder counts. <test>, a function
# given that entry and <dir>, asks something else in its place
# (_cs_entry_inside: the session's folder lies inside <dir>). A stale claim
# (ruling 13) holds nothing and is left out. rc 2, printing what it cannot
# read, when cs cannot read the claims, when a claim holds a NUL byte, or
# when a claim it cannot read names no member (group) or this one.
_claims_naming() {  # member|group, session dir, [test]
    local folders d rec rc line group job member name found="" names="${3:-_cs_same_entry}"
    folders=$(_claim_folders) || { _claim_walk_problem "$folders"; return 2; }
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        rc=0
        rec=$(_claim_read "$d") || rc=$?
        case "$rc" in
            0)
                rec="${rec#*$'\037'}"
                group="${rec%%$'\037'*}"
                rec="${rec#*$'\037'}"
                job="${rec%%$'\037'*}"
                rec="${rec#*$'\037'}"
                member="${rec%%$'\037'*}"
                name="$member"
                [ "$1" = member ] || name="$group"
                ! "$names" "$SESSIONS_ROOT/$name" "$2" || found="$found$group"$'\037'"$job"$'\037'"$member"$'\037'"$d"$'\n'
                ;;
            1 | 3) ;;
            *)
                if _claim_holds_nul "$d/claim"; then
                    printf '%s\n' "$d"
                    return 2
                fi
                name=""
                while IFS= read -r line || [ -n "$line" ]; do
                    case "$line" in
                        "$1: "?*) name="${line#"$1: "}"; break ;;
                    esac
                done < "$d/claim"
                if [ -z "$name" ] || ! _cs_claim_field_ok "$name" || "$names" "$SESSIONS_ROOT/$name" "$2"; then
                    printf '%s\n' "$d"
                    return 2
                fi
                ;;
        esac
    done <<< "$folders"
    printf '%s' "$found"
}

# The checkout the claim in claim folder <dir> holds, as its path line
# names it, printed whenever the claim names one. rc 0 when that path still
# keys to <dir>; rc 1 when the checkout is gone, or was deleted and made
# again (another device and inode); rc 2, printing nothing, when the claim
# names no path.
_claim_checkout() {  # claim dir
    local line path="" rec ref key
    ref=$(_claim_ref_of "$1") || return 2
    key=$(_claim_key_of "$ref") || return 2
    [ -f "$1/claim" ] && [ ! -L "$1/claim" ] || return 2
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "path: "?*) path="${line#path: }"; break ;;
        esac
    done < "$1/claim"
    [ -n "$path" ] || return 2
    printf '%s\n' "$path"
    rec=$(cs_checkout_key "$path") || return 1
    [ "${rec%%$'\037'*}" = "$key" ]
}

# True when claim folder <dir> holds the fact file <name> (taken, snapshot,
# head, branch, commits, left, differs, shared, unrestored) as a regular file.
_claim_has() {  # claim dir, fact
    [ -f "$1/$2" ] && [ ! -L "$1/$2" ]
}

# The value of the "<field>: " line (route, session or at) of claim folder
# <dir>'s taken file; nothing when it has none. The one reader of taken.
_claim_taken_field() {  # claim dir, field
    local line
    _claim_has "$1" taken || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "$2: "?*) printf '%s\n' "${line#"$2: "}"; return 0 ;;
        esac
    done < "$1/taken"
}

# The commits claim folder <dir> records for its job, one sha per line, in
# the order they were made. The one reader of commits.
_claim_commits() {  # claim dir
    local sha
    _claim_has "$1" commits || return 0
    while IFS= read -r sha || [ -n "$sha" ]; do
        [ -z "$sha" ] || printf '%s\n' "$sha"
    done < "$1/commits"
}

# The bytes of claim folder <dir>'s fact file <fact>: snapshot (the NUL-ended
# records cs_checkout_status wrote), left or differs (NUL-ended paths).
# Nothing when the claim holds no such file; rc 1 when it cannot be read.
# The one reader of those three.
_claim_paths_fact() {  # claim dir, snapshot|left|differs
    case "$2" in
        snapshot | left | differs) ;;
        *) return 1 ;;
    esac
    _claim_has "$1" "$2" || return 0
    cat -- "$1/$2"
}

# The line claim folder <dir>'s head (a sha) or branch (refs/heads/<name>,
# or HEAD when detached) holds. rc 1, printing nothing, when the file is
# missing, unreadable or empty. The one reader of head and branch.
_claim_line_fact() {  # claim dir, head|branch
    local line=""
    case "$2" in
        head | branch) ;;
        *) return 1 ;;
    esac
    _claim_has "$1" "$2" || return 1
    { IFS= read -r line || [ -n "$line" ]; } < "$1/$2" || return 1
    printf '%s
' "$line"
}

# Records, in the claim <key>, that <session> was let into the checkout
# while the job holds it: one line, <session> <epoch>, which the helper
# refuses a job's commit over unless --accept-shared and the job's close
# names (architecture 4.1, ruling 5). rc 1 when it cannot be written.
_claim_mark_shared() {  # ref, session
    local dir
    dir=$(_claim_dir "$1") || return 1
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    cs_append_inside "$dir/shared" printf '%s %s\n' "$2" "$(date +%s)"
}

# The lines of claim folder <dir>'s shared file, "<session> <epoch>" each, in
# the order the launch gate appended them; nothing when it has none. rc 1
# when it cannot be read. The one reader of shared.
_claim_shared() {  # claim dir
    local line
    _claim_has "$1" shared || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        [ -z "$line" ] || printf '%s
' "$line"
    done < "$1/shared"
}

# The fact files a claim folder can hold beside claim, each removed by name.
_CLAIM_FACTS=".generation taken snapshot head branch commits left differs shared unrestored"

# Keep legacy claim bytes stable. The sidecar precedes the claim link,
# so a reader never treats a staged generation alone as a reservation.
_claim_generation() {  # claim dir
    local value
    [ -f "$1/claim" ] && [ ! -L "$1/claim" ] || return 1
    [ -f "$1/.generation" ] && [ ! -L "$1/.generation" ] || return 1
    value=$(cat "$1/.generation") || return 1
    case "$value" in *[!0-9a-f]*) return 1 ;; esac
    [ "${#value}" = 32 ] || return 1
    printf '%s\n' "$value"
}

_claim_new_generation() {
    perl -e 'open my $f, "<", "/dev/urandom" or die;
        read($f, my $bytes, 16) == 16 or die;
        print unpack("H*", $bytes), "\n"'
}

# The group and job a claim file names, as "<group>\037<job>"; rc 1 when it
# names none.
_claim_names() {  # claim file
    local line g="" j=""
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "group: "?*) [ -n "$g" ] || g="${line#group: }" ;;
            "job: "?*) [ -n "$j" ] || j="${line#job: }" ;;
        esac
    done < "$1"
    [ -n "$g" ] && [ -n "$j" ] || return 1
    printf '%s\037%s\n' "$g" "$j"
}

# The folder that holds every claim, made when missing, printed. rc 1, with
# nothing printed, when it is a link or no folder, or cannot be made.
_claims_root() {
    local root="$SESSIONS_ROOT/.checkouts"
    if [ -L "$root" ] || { [ -e "$root" ] && [ ! -d "$root" ]; }; then
        return 1
    fi
    mkdir -p -- "$root" 2>/dev/null || return 1
    printf '%s\n' "$root"
}

# Refuses a job on the checkout <toplevel> over the stale claim the stale
# record <rec> names (ruling 13): one line naming the stale job, why it is
# stale, and the rm -r that removes its claim folder. cs removes nothing:
# a claim whose group only looks gone (a folder away for a moment) may
# still hold an open job's commits.
_claim_refuse_stale() {  # toplevel, stale record
    local rec="${2#stale$'\037'}" group job dir why
    group="${rec%%$'\037'*}"
    rec="${rec#*$'\037'}"
    job="${rec%%$'\037'*}"
    rec="${rec#*$'\037'}"
    dir="${rec%%$'\037'*}"
    why="${rec#*$'\037'}"
    error "the claim of job $group/$job on $1 is stale ($why), and cs removes no claim, so it takes no job until that claim is gone; $(_claim_stale_recovery "$dir")"
}

_claim_identity() {
    perl -e 'my @s = stat shift or exit 1; print "$s[0]-$s[1]\n"' -- "$1"
}

# Reconstruct the immutable fields from the actual directories when
# admitting a peer. A moved member or replaced Git folder needs review.
_claim_descriptor() {  # top, group, id, member, generation, NUL writes
    local mid gid tid w
    mid=$(_claim_identity "$SESSIONS_ROOT/$4") && gid=$(_claim_identity "$1/.git") \
        && tid=$(_claim_identity "$1") || return 1
    printf 'group: %s\njob: %s\nmember: %s\npath: %s\ngeneration: %s\npolicy: 1\nmember-id: %s\ntop-id: %s\ngit-id: %s\n' \
        "$2" "$3" "$4" "$1" "$5" "$mid" "$tid" "$gid" || return 1
    while IFS= read -r -d '' w; do
        printf 'write: %s\n' "$w" || return 1
    done < "$6"
}

_claim_writes() {  # ref -> one write per line, rc 2 when unknown
    local dir line found=""
    dir=$(_claim_dir "$1") || return 2
    [ -f "$dir/claim" ] && [ ! -L "$dir/claim" ] || return 2
    while IFS= read -r line; do
        case "$line" in
            "write: "?*) printf '%s\n' "${line#write: }"; found=yes ;;
        esac
    done < "$dir/claim"
    [ -n "$found" ] || return 2
}

# Freeze the other reservations once under the commit lock. Reuse the
# admission check so a changed identity or aliased grant cannot hide a path.
_claim_peer_writes() (  # fenced ref -> lines, or 2 for uncertain reservations
    local dir top records kind group job member taker peer tmp writes w
    dir=$(_claim_dir "$1") && top=$(_claim_checkout "$dir") \
        && records=$(cs_checkout_claims "$top") && writes=$(_claim_writes "$1") || return 2
    local stale
    if stale=$(_claim_select "$records" stale); then
        IFS=$'\037' read -r kind group job peer w <<< "$stale"
        printf 'Stale reservation for %s/%s (%s). After confirming all writers stopped, remove it with: rm -r %q%s\n' \
            "$group" "$job" "$w" "$peer" "$(_claim_stale_token_cleanup "$peer")" >&2
        return 2
    fi
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cs-peers.XXXXXX") || return 2
    _claim_peer_scratch="$tmp"
    trap 'rm -rf -- "${_claim_peer_scratch:?}"' EXIT
    while IFS= read -r w; do printf '%s\0' "$w" || return 2; done > "$tmp/writes" <<< "$writes"
    while IFS=$'\037' read -r kind group job member taker peer; do
        [ "$kind" = fenced ] || return 2
        [ "$peer" != "$dir" ] || continue
        ( _claim_check_peer "$top" "$peer" "$group" "$job" "$member" "$tmp" ) || return 2
        tr '\000' '\n' < "$tmp/peer" || return 2
    done <<< "$records"
)

_claim_check_peer() {  # top, peer dir, group, job, member, scratch
    local ref generation writes w pair rc=0
    ref=$(_claim_ref_of "$2") && generation=$(_claim_generation "$2") \
        && writes=$(_claim_writes "$ref") || error "cannot verify fenced job $3/$4"
    while IFS= read -r w; do
        printf '%s\0' "$w" || error "cannot stage peer writes"
    done > "$6/peer" <<< "$writes"
    _claim_descriptor "$1" "$3" "$4" "$5" "$generation" "$6/peer" > "$6/check" \
        && cmp -s "$6/check" "$2/claim" || error "cannot verify fenced job $3/$4"
    pair=$(_writesets_overlap "$1" "$6/writes" "$6/peer") || rc=$?
    case "$rc" in
        0) error "${pair%%$'\037'*} overlaps ${pair#*$'\037'} reserved by fenced job $3/$4" ;;
        1) ;;
        *) error "cannot compare writes with fenced job $3/$4" ;;
    esac
}

# No dirty-path approval is available during reservation. Git reports
# both sides of renames separately. Preserve path boundaries throughout.
_claim_clean_grants() {  # top, scratch
    local entry pair rc=0
    cs_checkout_status "$1" "$2/status" || error "cannot check for dirty paths in $1"
    while IFS= read -r -d '' entry; do
        printf '%s\0' "${entry:3}" || error "cannot record dirty paths in $1"
    done < "$2/status" > "$2/dirty"
    pair=$(_writesets_overlap "$1" "$2/writes" "$2/dirty") || rc=$?
    case "$rc" in
        0) error "${pair#*$'\037'} is already dirty in ${pair%%$'\037'*}; no fenced claim published" ;;
        1) ;;
        *) error "cannot compare dirty paths in $1" ;;
    esac
}

# A grant above another session also contains its automatically writable
# metadata. Group-wide outside grants are not supported in this unit.
_claim_metadata_grants() {  # top, scratch, member
    local entry phys rel pair rc=0
    for entry in "$SESSIONS_ROOT"/*; do
        is_session_dir "$entry" || continue
        [ ! "$entry" -ef "$SESSIONS_ROOT/$3" ] || continue
        # Physical paths can retain the spelling of a link target. Walk
        # back to the checkout by identity, keeping only the suffix.
        phys=$(cd -P -- "$entry" && printf '%s.' "$PWD") || error "cannot resolve $entry"
        phys=${phys%.}
        rel=.cs
        while [ "$phys" != / ] && [ ! "$phys" -ef "$1" ]; do
            rel="${phys##*/}/$rel"
            phys=${phys%/*}
            [ -n "$phys" ] || phys=/
        done
        [ "$phys" -ef "$1" ] || continue
        printf '%s\0' "$rel" || error "cannot record session metadata"
    done > "$2/metadata"
    pair=$(_writesets_overlap "$1" "$2/writes" "$2/metadata") || rc=$?
    case "$rc" in
        0) error "${pair%%$'\037'*} includes session metadata at ${pair#*$'\037'}" ;;
        1) ;;
        *) error "cannot compare session metadata in $1" ;;
    esac
}

# Check for abandoned takes and invalid entries before shared cleanup.
_claim_check_layout() {  # fenced parent, [sweep]
    local entry rc=0
    _claim_listable "$1" || return 0
    for entry in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        if [ ! -L "$entry" ]; then
            [ -d "$entry" ] || continue
            if _claim_listable "$entry"; then
                if [ -e "$entry/claim" ] || [ -L "$entry/claim" ]; then
                    _claim_ref_of "$entry" >/dev/null && continue
                elif [ ! -e "$entry/taken" ] && [ ! -L "$entry/taken" ]; then
                    continue
                fi
            fi
        fi
        [ "${2:-}" = sweep ] || error "cannot classify reservation in $entry"
        warn "Warning: cannot classify reservation in $entry" >&2
        rc=1
    done
    return "$rc"
}

# Called with the claims mutex held. Freeze the supplied list before
# comparing it and publish exactly those bytes in the last link.
_claim_reserve() (  # key, top, group, job, member, entries, records
    local dir tmp w why kind group job member taker peer generation stage
    dir=$(_claim_dir "$1/fenced/$3@$4") || exit 1
    validate_session_name "$5"
    _claim_fenced_repo "$1" "$2" "$5" || exit 1
    [ -d "$SESSIONS_ROOT/$3/.cs/local/jobs/$4" ] && ! _job_closed "$SESSIONS_ROOT/$3/.cs/local/jobs/$4" \
        || error "job $3/$4 is missing or closed"
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cs-reserve.XXXXXX") || error "cannot stage fenced writes"
    # Bash 3.2 unwinds locals before EXIT on a nested error. Keep the
    # cleanup path in this subshell until the trap runs.
    _claim_reserve_scratch="$tmp"
    trap 'rm -rf -- "${_claim_reserve_scratch:?}"' EXIT
    [ -f "$6" ] && [ ! -L "$6" ] && cat "$6" > "$tmp/writes" && [ -s "$tmp/writes" ] \
        || error "cannot read fenced writes for $3/$4"
    while IFS= read -r -d '' w; do
        [ "$w" != . ] || error "a fenced job cannot reserve the whole checkout (.)"
        why=$(_job_write_path_why "$w") || error "$why"
        case "/$w/" in
            */.[gG][iI][tT]/* | *$'\037'* | *$'\r'* | *'['* | *']'* | *'?'* | *'*'*) error "cannot reserve fenced path $w" ;;
        esac
        ! _cs_path_in_root_record "$2" "$w" || error "cannot reserve session records at $w"
    done < "$tmp/writes"
    : > "$tmp/empty"
    if _writesets_overlap "$2" "$tmp/writes" "$tmp/empty" >/dev/null || [ "$?" != 1 ]; then
        error "cannot resolve fenced writes for $3/$4"
    fi
    while IFS=$'\037' read -r kind group job member taker peer; do
        case "$kind" in
            "") continue ;;
            fenced)
                [ "$peer" != "$dir" ] || error "fenced job $3/$4 is already reserved"
                _claim_check_peer "$2" "$peer" "$group" "$job" "$member" "$tmp"
                [ ! "$SESSIONS_ROOT/$member" -ef "$SESSIONS_ROOT/$5" ] \
                    || error "fenced job $group/$job already reserves $5's session records"
                ;;
            *) error "$2 is held by job $group/$job; it takes no other job until that one is closed" ;;
        esac
    done <<< "$7"
    _claim_check_sessions "$2" "$3" "$7"
    _claim_clean_grants "$2" "$tmp"
    _claim_metadata_grants "$2" "$tmp" "$5"
    mkdir -p -- "$dir" && _claim_listable "$dir" || error "cannot make $dir"
    [ ! -e "$dir/taken" ] && [ ! -L "$dir/taken" ] || error "cannot verify previous writers in $dir"
    [ ! -L "$dir/.generation" ] || error "cannot verify $dir/.generation"
    generation=$(_claim_new_generation) || error "cannot generate a claim identity"
    cs_write_atomic "$dir/.generation" printf '%s\n' "$generation" || error "cannot write $dir/.generation"
    stage=$(cs_mktemp_in "$dir" .claim.XXXXXX) || error "cannot stage a claim in $dir"
    if ! _claim_descriptor "$2" "$3" "$4" "$5" "$generation" "$tmp/writes" > "$stage" \
        || ! ln -- "$stage" "$dir/claim" 2>/dev/null; then
        rm -f -- "$stage"
        error "cannot publish the claim of job $3/$4 in $dir"
    fi
    rm -f -- "$stage"
)


_claim_publish_problem() {  # path, checkout, local|walk
    if _claim_fenced_parent "$1"; then
        error "$(_claim_walk_problem "$1" claim); no claim published"
    fi
    case "$1" in
        "$SESSIONS_ROOT/.checkouts/"*/fenced/*)
            _claim_ref_of "$1" >/dev/null || error "cannot classify reservation in $1"
            ;;
    esac
    if [ "$3" = walk ]; then
        error "cs cannot read the claims, as $1 cannot be read, so it cannot tell whether one holds $2; it publishes no claim"
    fi
    error "cs cannot read the claim on $2: the claim in $1 is unreadable or lacks a line"
}

# Install only in a dedicated subshell. Bash 3.2 saves fd 9 on a higher
# descriptor while running the command builtin and Git can inherit that
# copy. Executing the resolved binary applies the close directly at exec.
_claim_guard_git() {
    _claim_git_bin=$(type -P git) || return 0
    git() { "$_claim_git_bin" "$@" 9>&-; }
}

# Publishes job <group>/<job>'s claim on the checkout <key>, whose physical
# toplevel is <toplevel>, for <member>. Passes when the claim there names
# this same job; refuses any other live claim there, and another claim
# (_claim_folders) whose path is -ef <toplevel> (a remounted device gives one checkout a second
# key). A stale claim there or under another key is refused too
# (_claim_refuse_stale), and stays. Holds
# .checkouts/.mutex.lock; removes fact files a claim left behind by name;
# the claim is staged, then published with ln, which refuses an existing
# name. Called directly; each refusal is an error.
_claim_publish() (  # key, toplevel, group, job, member, [--fenced NUL-file]
    local fenced="" records stale
    if [ "$#" != 5 ]; then
        [ "$#" = 7 ] && [ "$6" = --fenced ] || error "invalid claim publication"
        fenced=yes
    fi
    local key="$1" top="$2" root dir lock rec group job rc=0 c line path names stage f foreign folders lock_rc=0
    _cs_checkout_key_ok "$key" || error "cs: $key is not a checkout key"
    case "$top" in
        /*) ;;
        *) error "cs: the checkout $top is not an absolute path" ;;
    esac
    case "$top" in
        *$'\n'*) error "the checkout $top holds a line break; cs records no claim on it" ;;
    esac
    root=$(_claims_root) || error "$SESSIONS_ROOT/.checkouts is not a folder cs can make or use; cs takes no claim through it"
    lock="$root/.mutex.lock"
    _cs_lock "$lock" 10 || lock_rc=$?
    case "$lock_rc" in
        0) ;;
        1) error "another cs holds $lock; try again" ;;
        *)
            rec=$(_cs_lock_open_error "$lock")
            error "cs cannot take $lock${rec:+ ($rec)}; it publishes no claim"
            ;;
    esac
    trap '_cs_unlock "${_CS_LOCK_HELD:-}"' EXIT
    _claim_guard_git
    dir="$root/$key"
    rec=$(cs_checkout_claims "$top") || rc=$?
    records="$rec"
    if [ "$rc" = 0 ] && [ -n "$fenced" ]; then
        if stale=$(_claim_select "$rec" stale); then _claim_refuse_stale "$top" "$stale"; fi
        rc=1
    fi
    case "$rc" in
        0)
            if _claim_select "$rec" claim "$3" "$4" >/dev/null; then
                _cs_unlock "$lock"
                return 0
            fi
            IFS=$'\037' read -r _ group job _ <<< "$rec"
            error "$top is held by job $group/$job; it takes no other job until that one is closed"
            ;;
        1) ;;
        3) _claim_refuse_stale "$top" "${rec%%$'\n'*}" ;;
        *)
            rec=$(_claim_select "$rec" broken) || rec=""
            case "$rec" in
                broken$'\037'*) _claim_publish_problem "${rec#broken$'\037'}" "$top" local ;;
            esac
            error "cs cannot read the claim on $top"
            ;;
    esac
    _claim_check_layout "$dir/fenced"
    folders=$(_claim_folders) || _claim_publish_problem "$folders" "$top" walk
    while IFS= read -r c; do
        [ -n "$c" ] || continue
        case "$c" in "$dir"/fenced/*) continue ;; esac
        c="$c/claim"
        [ -e "$c" ] || continue
        [ "$c" != "$dir/claim" ] || continue
        path=""
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                "path: "?*) path="${line#path: }"; break ;;
            esac
        done < "$c"
        if [ -n "$path" ] && [ "$path" -ef "$top" ]; then
            rc=0
            rec=$(_claim_read "${c%/claim}") || rc=$?
            [ "$rc" != 3 ] || _claim_refuse_stale "$top" "$rec"
            names=$(_claim_names "$c") || names="?"
            error "$top is held by job ${names%%$'\037'*}/${names#*$'\037'} under another key ($c); it takes no other job until that one is closed"
        fi
    done <<< "$folders"
    if [ -n "$fenced" ]; then
        _claim_reserve "$1" "$2" "$3" "$4" "$5" "$7" "$records" || exit 1
        _cs_unlock "$lock"
        return 0
    fi
    mkdir -p -- "$dir" || error "cannot make $dir"
    for f in $_CLAIM_FACTS; do
        rm -f -- "${dir:?}/$f" || error "cannot remove the leftover $dir/$f"
    done
    foreign=$(_claim_tidy "$dir") || error "cannot remove a file cs staged in $dir; no claim published"
    if [ -n "$foreign" ]; then
        case "$foreign" in
            *", "*) foreign="$foreign, files" ;;
            *) foreign="$foreign, a file" ;;
        esac
        printf '%s\n' "cs publishes the claim of job $3/$4 in $dir, which holds $foreign cs did not write" >&2
    fi
    cs_write_atomic "$dir/.generation" _claim_new_generation || error "cannot write $dir/.generation"
    stage=$(cs_mktemp_in "$dir" .claim.XXXXXX) || error "cannot stage a claim in $dir"
    if ! printf 'group: %s\njob: %s\nmember: %s\npath: %s\n' "$3" "$4" "$5" "$top" > "$stage" \
        || ! ln -- "$stage" "$dir/claim" 2>/dev/null; then
        rm -f -- "$stage"
        error "cannot publish the claim of job $3/$4 in $dir"
    fi
    rm -f -- "$stage"
    _cs_unlock "$lock"
)

_claim_check_job() {  # validated ref, group, job
    case "$1" in
        */*) [ "${1#*/fenced/}" = "$2@$3" ] || error "claim $1 does not name job $2/$3" ;;
    esac
}

# Find takes from the claim tree, independently of checkout discovery.
_claims_of_taker() {  # session, [diagnose] -> refs or rc 2
    local folders dir rec rc kind group job member taker ref results=""
    folders=$(_claim_folders) || {
        [ -z "${2:-}" ] || _claim_walk_problem "$folders" walk >&2
        return 2
    }
    while IFS= read -r dir; do
        [ -n "$dir" ] || continue
        rc=0
        rec=$(_claim_read "$dir") || rc=$?
        case "$rc" in
            1 | 3) continue ;;
            0) ;;
            *)
                [ -z "${2:-}" ] || _claim_walk_problem "$dir" claim >&2
                return 2
                ;;
        esac
        IFS=$'\037' read -r kind group job member taker _ <<< "$rec"
        [ "$taker" != - ] && { [ "$taker" = "$1" ] || [ "$SESSIONS_ROOT/$taker" -ef "$SESSIONS_ROOT/$1" ]; } || continue
        _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" && continue
        ref=$(_claim_ref_of "$dir") || return 2
        results="$results$ref"$'\n'
    done <<< "$folders"
    printf '%s' "$results"
}

# A taken session may have moved. Resolve its claim without Git.
_claim_fenced_job_of() {  # session -> group/id, empty when free, 1 incomplete, 2 unknown
    local tokens="$SESSIONS_ROOT/.checkouts/.takers" token refs ref found=""
    local name identity="" generation dir recorded token_id direct rc
    local -a unresolved=()
    # A token uses the name at take time. Another name for that folder
    # requires the same claim check even when Git sees a different root.
    [ -e "$tokens" ] || [ -L "$tokens" ] || return 0
    _claim_listable "$tokens" || {
        printf 'Cannot list taker tokens in %s.\n' "$tokens" >&2
        printf 'Check the owner and permissions of %s and make it a directory cs can list again.\n' "$tokens" >&2
        return 2
    }
    for token in "$tokens"/* "$tokens"/.[!.]* "$tokens"/..?*; do
        [ -e "$token" ] || [ -L "$token" ] || continue
        name="${token##*/}"
        ( validate_session_name "$name" ) >/dev/null 2>&1 || continue
        direct=""
        if [ "$name" = "$1" ] || [ "$SESSIONS_ROOT/$name" -ef "$SESSIONS_ROOT/$1" ]; then
            direct=yes
        fi
        rc=0
        _claim_token_read "$token" || rc=$?
        if [ "$rc" != 0 ]; then
            # A recognizable token with a damaged identity cannot exclude
            # anyone. Stray files matter only under the opening name.
            if [ -n "$direct" ]; then found="$1"; break; fi
            if [ "$rc" = 2 ]; then unresolved+=("$token"); fi
            continue
        fi
        dir="$SESSIONS_ROOT/.checkouts/$ref"
        if _claim_listable "$dir" && _claim_has "$dir" claim \
            && recorded=$(sed -n 's/^member-id: //p' "$dir/claim" 2>/dev/null) \
            && _cs_checkout_key_ok "$recorded"; then
            if [ -n "$direct" ]; then found="$1"; break; fi
        else
            recorded=""
        fi
        if [ -z "$identity" ]; then
            identity=$(_claim_identity "$SESSIONS_ROOT/$1") || {
                printf 'Cannot check session folder %s.\n' "$SESSIONS_ROOT/$1" >&2
                return 2
            }
        fi
        # The token alone can rule out a different folder. Only the
        # descriptor of this generation can identify a live job.
        [ "$identity" = "${recorded:-$token_id}" ] || continue
        if [ -n "$recorded" ] && [ "$(_claim_generation "$dir")" = "$generation" ] \
            && grep -Fxq "generation: $generation" "$dir/claim"; then
            found="$name"
            break
        fi
        unresolved+=("$token")
    done
    if [ -z "$found" ]; then
        [ "${#unresolved[@]}" -gt 0 ] || return 0
        for token in "${unresolved[@]}"; do
            _claim_token_detail "$token"
        done
        return 2
    fi
    _claim_check_incomplete "${token##*/}"
    refs=$(_claims_of_taker "$found" diagnose) || return 2
    while IFS= read -r ref; do
        case "$ref" in
            */fenced/*)
                ref="${ref#*/fenced/}"
                printf '%s/%s\n' "${ref%@*}" "${ref#*@}"
                return 0
                ;;
        esac
    done <<< "$refs"
    _claim_token_detail "$token" open
    return 2
}

# A single session may be linked from different checkouts over time.
# Exclusive creation, independent of either checkout lock, chooses one.
_claim_token_record() {  # ref, generation, member-id
    printf '%s\037%s\037%s\n' "$1" "$2" "$3"
}

_claim_reserve_taker() {  # session, ref, generation, member-id
    local tokens="$SESSIONS_ROOT/.checkouts/.takers" prior
    mkdir -p -- "$tokens" && _claim_listable "$tokens" || error "cannot use $tokens"
    if ! ( set -C; _claim_token_record "$2" "$3" "$4" > "$tokens/$1" ) 2>/dev/null; then
        # A seed launch checks again after failure, including failures
        # after token creation. Let that caller give the advice once.
        _claim_check_incomplete "$1" "${_CS_FENCED_OPEN:-}"
        prior=$(_claims_of_taker "$1" diagnose) || error "cannot verify the existing taker token for $1; it stays"
        case "$prior" in
            */fenced/*)
                prior="${prior%%$'\n'*}"
                prior="${prior#*/fenced/}"
                error "session $1 already holds fenced job ${prior%@*}/${prior#*@}"
                ;;
        esac
        _claim_token_detail "$tokens/$1"
        error "cannot verify the existing taker token for $1; it stays"
    fi
}

# Under the commit lock, count taken jobs, never mere reservations.
# A previous run's head is not evidence that a sibling is live.
_claim_first_take() {  # top -> 0 first, 1 live peer, 2 unknown
    local records kind group job member taker dir first=0
    records=$(cs_checkout_claims "$1") || return 2
    while IFS=$'\037' read -r kind group job member taker dir; do
        [ "$kind" = fenced ] || return 2
        [ -e "$dir/taken" ] || [ -L "$dir/taken" ] || continue
        _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" && continue
        [ "$taker" != - ] && [ "$(_claim_taken_field "$dir" generation)" = "$(_claim_generation "$dir")" ] || return 2
        first=1
    done <<< "$records"
    return "$first"
}

# Recheck the immutable reservation and its take under the commit lock.
_claim_matches_take() {  # dir, generation, group, job, member, top, NUL grants
    [ "$(_claim_generation "$1")" = "$2" ] &&
        [ "$(_claim_taken_field "$1" generation)" = "$2" ] &&
        [ "$(_claim_taken_field "$1" session)" = "$5" ] &&
        # Both callers supply grants in private scratch. Finish writing before
        # cmp can stop at an early mismatch and break the descriptor pipe.
        _claim_descriptor "$6" "$3" "$4" "$5" "$2" "$7" > "$7.descriptor" &&
        cmp -s "$7.descriptor" "$1/claim"
}

# Sibling of checkout keys, outside both claim walks and release sweeps.
# The commit lock, never the claims mutex, serializes active and replay.
_claim_operation_store() {  # checkout key
    local root="$SESSIONS_ROOT/.checkouts" d
    _cs_checkout_key_ok "$1" && _claim_listable "$root" || return 1
    for d in "$root/.operations" "$root/.operations/$1"; do
        [ -d "$d" ] || mkdir -m 700 -- "$d" 2>/dev/null || [ -d "$d" ] || return 1
        _claim_listable "$d" || return 1
    done
    printf '%s\n' "$d"
}

# Hash fixed names, including absence. Binary path lists never pass through
# shell variables. The completion seals the full replacement images.
_claim_operation_digest() {
    perl -MDigest::SHA -e '
        my $root = shift;
        my $sha = Digest::SHA->new(256);
        for my $name (@ARGV) {
            my $path = "$root/$name";
            die if -l $path;
            if (!-e $path) { $sha->add("$name -\n"); next }
            die unless -f $path;
            open my $f, "<", $path or die;
            $sha->add("$name ", Digest::SHA->new(256)->addfile($f)->hexdigest, "\n");
            close $f or die;
        }
        print $sha->hexdigest, "\n" or die;
    ' -- "$1" intent claim index named expected before snapshot left_new grants message \
        result commits left differs unrestored branch head state
}

_claim_completion_record() {  # operation folder
    local ref generation digest
    ref=$(sed -n 3p "$1/intent") && generation=$(sed -n 4p "$1/intent") \
        && digest=$(_claim_operation_digest "$1") || return 1
    ref="${ref#*/fenced/}"
    cat "$1/result" && printf '%s\n%s/%s %s\n%s\n' "${1##*/}" "${ref%@*}" "${ref#*@}" "$generation" "$digest"
}

_claim_apply_completion() {  # store, operation ID
    local op="$1/$2" ref generation dir f dest
    _claim_listable "$op" && _claim_has "$op" completion && _claim_has "$op" intent \
        && _claim_has "$op" result && _claim_has "$op" state || return 1
    _claim_completion_record "$op" | cmp -s - "$op/completion" || return 1
    ref=$(sed -n 3p "$op/intent") && generation=$(sed -n 4p "$op/intent") || return 1
    case "$ref" in "${1##*/}"/fenced/*) ;; *) return 1 ;; esac
    dir=$(_claim_dir "$ref") && _claim_listable "$dir" && _claim_has "$dir" claim \
        && cmp -s "$op/claim" "$dir/claim" && [ -n "$generation" ] \
        && [ "$(_claim_generation "$dir")" = "$generation" ] \
        && [ "$(_claim_taken_field "$dir" generation)" = "$generation" ] || return 1
    for f in commits left differs unrestored branch head state; do
        case "$f" in
            branch | head | state) dest="${dir%/*}/$f" ;;
            *) dest="$dir/$f" ;;
        esac
        [ ! -L "$dest" ] || return 1
        if _claim_has "$op" "$f"; then
            [ ! -e "$dest" ] || [ -f "$dest" ] || return 1
            cmp -s "$op/$f" "$dest" || cs_write_atomic "$dest" cat "$op/$f" || return 1
        elif [ "$f" = unrestored ]; then
            rm -f -- "$dest" || return 1
        fi
    done
    if [ -f "$op/request-id" ] || [ -f "$op/reviewer" ]; then
        _request_project "$1" "$2" || return 1
    fi
    printf '%s\n' "$2" | cmp -s - "$1/active" && rm -f -- "$1/active"
}

# The advice for the fenced operation in <operation folder>, which cs cannot
# settle by itself: review HEAD in its checkout, then --accept-head as its
# job. The one builder of that sentence, for the refusal below and for
# cs -checkouts. rc 1, printing nothing, when the folder names no fenced job.
_claim_uncertain_advice() {  # operation folder, [no lock]
    local ref checkout owner reason id="${1##*/}"
    _claim_has "$1" intent && _claim_has "$1" claim \
        && ref=$(sed -n 3p "$1/intent") && _claim_ref_ok "$ref" \
        && [ "$ref" != "${ref#*/fenced/}" ] \
        && checkout=$(sed -n 's/^path: //p' "$1/claim") && [ -n "$checkout" ] \
        || return 1
    owner="${ref#*/fenced/}"
    reason="fenced operation $id is uncertain in checkout $checkout"
    [ -z "${2:-}" ] || reason="cannot lock checkout $checkout for fenced operation $id"
    printf '%s; review HEAD there before using cs -commit-paths --job %s/%s --accept-head\n' "$reason" "${owner%@*}" "${owner#*@}"
}

# A take or close can encounter another job's operation. Use the frozen
# intent and claim so the advice still identifies the original checkout.
_claim_operation_refusal() {  # operation folder, [no lock]
    local advice
    advice=$(_claim_uncertain_advice "$@") || error "invalid fenced operation in $1"
    error "$advice"
}

_claim_active_operation() {  # checkout key -> operation folder, empty if idle
    local store id root="$SESSIONS_ROOT/.checkouts/.operations"
    [ -e "$root" ] || [ -L "$root" ] || return 0
    if _claim_listable "$root" && [ ! -e "$root/$1" ] && [ ! -L "$root/$1" ]; then return 0; fi
    store=$(_claim_operation_store "$1") || error "cannot read fenced operations for $1"
    [ -e "$store/active" ] || [ -L "$store/active" ] || return 0
    _claim_has "$store" active && IFS= read -r id < "$store/active" \
        && [[ "$id" =~ ^[0-9a-f]{32}$ ]] && printf '%s\n' "$id" | cmp -s - "$store/active" \
        && _claim_listable "$store/$id" || error "invalid fenced operation in $store/active"
    printf '%s\n' "$store/$id"
}

# Close can lose the claim itself. Bind the release to the frozen claim
# and the exact token, never to the member name alone.
_claim_park_operation() {  # group, job, member, [claim ref], [generation]
    local ref generation op token_id token="$SESSIONS_ROOT/.checkouts/.takers/$3"
    _claim_token_read "$token" || return 0
    [ "${ref#*/}" = "fenced/$1@$2" ] || return 0
    [ -z "$4" ] || { [ "$ref" = "$4" ] && [ "$generation" = "$5" ]; } || return 0
    op=$(_claim_active_operation "${ref%%/*}") || exit 1
    [ -n "$op" ] || return 0
    _claim_has "$op" intent && _claim_has "$op" claim \
        && [ "$(sed -n 3p "$op/intent")" = "$ref" ] \
        && [ "$(sed -n 4p "$op/intent")" = "$generation" ] \
        && grep -Fxq "member: $3" "$op/claim" && grep -Fxq "generation: $generation" "$op/claim" \
        && grep -Fxq "member-id: $token_id" "$op/claim" \
        || return 0
    cs_write_atomic "$op/unresolved" printf '%s\n' "$3" || error "cannot retain unresolved operation $op"
    printf '%s\n' "$op"
}

# A replacement checkout has a different key. Check unresolved closes
# across keys before admitting that member to another launch.
_claim_member_pending() {  # member -> active parked operation
    local root="$SESSIONS_ROOT/.checkouts/.operations" store op
    [ -e "$root" ] || [ -L "$root" ] || return 0
    _claim_listable "$root" || error "cannot list $root"
    for store in "$root"/*; do
        _cs_checkout_key_ok "${store##*/}" || continue
        op=$(_claim_active_operation "${store##*/}") || exit 1
        [ -n "$op" ] && _claim_has "$op" unresolved || continue
        if grep -Fxq "member: $1" "$op/claim"; then
            printf '%s\n' "$op"
            return 0
        fi
    done
}

# Called with the checkout commit lock held. Replay complete images even
# when the new caller belongs to a different generation or another job.
_claim_resume_operation() {  # checkout key, accept head, no lock, history, close outcome, claim folder
    local op store id claim="${6:-}"
    if [ -e "$SESSIONS_ROOT/.checkouts/.operations/$1/recovering" ]; then
        local closing="" owner=""
        [ -z "${3:-}" ] || error "interrupted recovery in checkout $1 requires review"
        # Only job-close supplies an outcome. A claim alone cannot cancel.
        if [ -n "$claim" ] && [ -n "${_CS_LOCK_HELD:-}" ]; then
            case "${5:-}" in abandoned|failed) closing="$5"; owner="$claim" ;; esac
        fi
        store=$(_claim_operation_store "$1") || error "cannot read recovery store for $1"
        id=$(cat "$store/recovering") && [[ "$id" =~ ^[a-zA-Z0-9_-]+\.[1-9][0-9]*$ ]] ||
            error "invalid recovery in checkout $1"
        op="$store/requests/$id"
        if ! _request_replay_recovery "$store" "$closing" "$owner"; then
            if [ -n "${2:-}" ] && [ -n "${4:-}" ] && [ -z "${_request_current:-}" ] &&
                [ ! -e "$store/active" ] && [ ! -L "$store/active" ] &&
                [ -n "$claim" ] && _request_reviewable_restore "$op" && _request_owns_restore "$op" "$claim"; then
                _commit_paths_restore="$op"
                return 0
            fi
            if _claim_has "$op" request && jq -e '.verb=="discard"' "$op/request" >/dev/null; then
                error "cannot settle interrupted discard $id in checkout $1"
            fi
            _request_restore_advice "$op"
            error "interrupted recovery in checkout $1 requires review"
        elif [ -n "${2:-}" ] && [ -n "${4:-}" ] && [ -z "${_request_current:-}" ] &&
            [ -n "$claim" ] && _claim_has "$op" receipt && [ "$(_claim_taken_field "$claim" launch)" = "${id%.*}" ]; then
            _commit_paths_settled="$id"
        fi
    fi
    op=$(_claim_active_operation "$1") || exit 1
    [ -n "$op" ] || return 0
    store="${op%/*}"
    id="${op##*/}"
    [ -z "${3:-}" ] || _claim_operation_refusal "$store/$id" no-lock
    if _claim_has "$op" request-id; then
        _request_bind_active "$op" || error "cannot bind fenced operation $id"
    fi
    if _claim_has "$op" unresolved || { [ ! -e "$op/completion" ] && [ ! -L "$op/completion" ]; }; then
        [ -n "${2:-}" ] || _claim_operation_refusal "$store/$id"
        # Leave active intact until a validated replacement intent is ready.
        _commit_paths_reviewed="$id"
        return 0
    fi
    _claim_apply_completion "$store" "$id" && return 0
    # Keep the existing publisher diagnostic when its facts still cannot
    # be written. Neither this refusal nor --accept-head bypasses replay.
    if [ -n "${4:-}" ] && [ -z "${2:-}" ] && _claim_history_blocked "$4"; then
        _commit_paths_refuse_blocked "$(sed -n 4p "$4/state")"
    fi
    error "cannot repair fenced operation $id"
}

# A blocked publication belongs to the checkout, even after its last
# reservation retires. Only a reviewed commit may replace that state.
_claim_history_blocked() {
    local line
    _claim_has "$1" state || return 1
    line=$(sed -n 4p "$1/state") || return 0
    [ -n "$line" ]
}

_claim_verify_history() {  # parent, head, branch
    local head branch
    head=$(_claim_line_fact "$1" head) && branch=$(_claim_line_fact "$1" branch) \
        && _claim_has "$1" state && [ "$(sed -n 1p "$1/state")" = "$branch" ] \
        && [ "$(sed -n 2p "$1/state")" = "$head" ] || error "cannot verify fenced history in $1"
    [ "$2" = "$head" ] && [ "$3" = "$branch" ] \
        || error "HEAD moved since cs last left the checkout at $head ($branch)"
}

_claim_take_fenced() (  # ref, group, id, route, session, generation, [launch]
    local dir top lock generation rec kind group job member taker parent head branch stage
    local jobdir="$SESSIONS_ROOT/$2/.cs/local/jobs/$3"
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    _claim_guard_git
    dir=$(_claim_dir "$1") || exit 1
    top=$(_claim_checkout "$dir") && [ -d "$top/.git" ] && [ ! -L "$top/.git" ] \
        || error "cannot identify the commit lock for $2/$3"
    lock="$top/.git/cs-commit-paths.lock"
    _cs_lock "$lock" 10 || error "cannot lock $lock to take $2/$3"
    trap '_cs_unlock "${_CS_LOCK_HELD:-}"' EXIT
    local pending
    pending=$(_claim_member_pending "$5") || exit 1
    [ -z "$pending" ] || _claim_operation_refusal "$pending"
    _claim_resume_operation "${1%%/*}" "" "" "" "" "$dir"
    generation=$(_claim_generation "$dir") || error "cannot verify the generation of $2/$3"
    [ "$generation" = "${6:-}" ] && grep -Fxq "generation: $generation" "$dir/claim" \
        || error "fenced reservation for $2/$3 changed; job not taken"
    ! _job_closed "$jobdir" || error "job $2/$3 is closed"
    [ "$4" = spawn ] || error "fenced job $2/$3 needs a fresh launch; it cannot be accepted in process"
    [ "${force:-}" != true ] && [ "${CS_COLLISION_FORCE:-}" != 1 ] \
        || error "a forced open cannot take fenced job $2/$3"
    rec=$(_claim_read "$dir") || error "job $2/$3 has no live claim in $dir"
    IFS=$'\037' read -r kind group job member taker _ <<< "$rec"
    [ "$kind" = fenced ] && [ "$group" = "$2" ] && [ "$job" = "$3" ] && [ "$member" = "$5" ] \
        || error "the fenced claim of $2/$3 is not for $5"
    validate_session_name "$member"
    if [ -e "$dir/taken" ] || [ -L "$dir/taken" ]; then
        error "job $2/$3 is already taken (route $(_claim_taken_field "$dir" route), by session $taker)"
    fi
    _claim_fenced_repo "${1%%/*}" "$top" "$member" || exit 1
    local member_id
    member_id=$(_claim_identity "$SESSIONS_ROOT/$member") \
        && [ "$(_claim_checkout "$dir")" -ef "$top" ] \
        && grep -Fxq "member-id: $member_id" "$dir/claim" \
        && grep -Fxq "git-id: $(_claim_identity "$top/.git")" "$dir/claim" \
        || error "checkout identity changed for $2/$3"
    parent="${dir%/*}"
    head=$(git -C "$top" rev-parse --verify HEAD) || error "cannot read HEAD in $top"
    branch=$(git -C "$top" symbolic-ref -q HEAD) || branch=HEAD
    local first=0
    _claim_first_take "$top" || first=$?
    case "$first" in
        0) ;;
        1) _claim_verify_history "$parent" "$head" "$branch" ;;
        *) error "cannot verify fenced peers for $2/$3" ;;
    esac
    # No take exists and we hold the commit lock for this generation.
    # A cancelled predecessor may have missed its mutex cleanup.
    rm -f -- "$dir/snapshot" || error "cannot retire the previous snapshot in $dir"
    _claim_reserve_taker "$member" "$1" "$generation" "$member_id"
    _claim_snapshot "$1" "$top" || exit 1
    if [ "$first" = 0 ] && ! _claim_history_blocked "$parent"; then
        cs_write_atomic "$parent/state" printf '%s\n%s\n%s\n' "$branch" "$head" "$generation" \
            && _claim_record_head "$1" "$head" "$branch" || error "cannot initialize fenced history for $2/$3"
    fi
    stage=$(cs_mktemp_in "$dir" .cs-tmp.taken.XXXXXX) || error "cannot stage $dir/taken"
    if ! printf 'route: %s\nsession: %s\nat: %s\ngeneration: %s\nlaunch: %s\n' \
        "$4" "$member" "$(date +%s)" "$generation" "${7:-$generation}" > "$stage" \
        || ! ln -- "$stage" "$dir/taken"; then
        rm -f -- "$stage"
        error "cannot publish $dir/taken"
    fi
    rm -f -- "$stage"
    _cs_unlock "$lock"
)

# The take of job <group>/<job> on checkout <ref>: taken, created with set -C,
# so a second take fails on it. Refuses when the claim there names another
# job, and names the take already there. Called directly.
_claim_take() {  # ref, group, job, route, session
    local dir names
    dir=$(_claim_dir "$1") || return 1
    _claim_check_job "$1" "$2" "$3"
    names=$(_claim_names "$dir/claim") || error "job $2/$3 has no claim on $dir to take"
    [ "$names" = "$2"$'\037'"$3" ] \
        || error "the claim in $dir is job ${names%%$'\037'*}/${names#*$'\037'}, not $2/$3"
    case "$1" in
        */*) _claim_take_fenced "$@"; return $? ;;
    esac
    if ! ( set -C; printf 'route: %s\nsession: %s\nat: %s\n' "$4" "$5" "$(date +%s)" > "$dir/taken" ) 2>/dev/null; then
        if _claim_has "$dir" taken; then
            error "job $2/$3 is already taken (route $(_claim_taken_field "$dir" route), by session $(_claim_taken_field "$dir" session))"
        fi
        error "cannot write $dir/taken"
    fi
}

# Writes claim <ref>'s head, <sha>, and branch, <ref> (refs/heads/
# <name>, or HEAD when detached), each whole. The one writer of both:
# _claim_snapshot at the take, and cs -commit-paths --job, which moves them
# to each commit of the job that stands, holding the helper's lock. rc 1
# when a write fails; the caller says so.
_claim_record_head() {  # ref, sha, branch
    local dir
    dir=$(_claim_head_dir "$1") || return 1
    cs_write_atomic "$dir/branch" printf '%s\n' "$3" && cs_write_atomic "$dir/head" printf '%s\n' "$2"
}

# The checkout's state at the first moment the job's taker runs: head, the
# commit HEAD names, and branch, the ref HEAD names (HEAD when detached)
# (_claim_record_head), and snapshot, cs_checkout_status's records.
# snapshot is made last, by ln, so once it exists so do the other two.
# Nothing when snapshot exists. Called directly.
_claim_snapshot() {  # ref, toplevel
    local dir top="$2" stage head branch
    dir=$(_claim_dir "$1") || return 1
    ! _claim_has "$dir" snapshot || return 0
    if [ "$1" = "${1%%/*}" ]; then
        head=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$top" && git rev-parse --verify -q HEAD) 2>/dev/null ) \
            && [ -n "$head" ] || error "cs cannot read the commit HEAD names in $top"
        branch=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$top" && git symbolic-ref -q HEAD) 2>/dev/null ) || branch=HEAD
        _claim_record_head "$1" "$head" "$branch" || error "cannot write $dir/head and $dir/branch"
    fi
    stage=$(cs_mktemp_in "$dir" .snapshot.XXXXXX) || error "cannot stage a snapshot in $dir"
    if ! cs_checkout_status "$top" "$stage"; then
        rm -f -- "$stage"
        error "git status failed in $top; no snapshot taken"
    fi
    if ! ln -- "$stage" "$dir/snapshot" 2>/dev/null && ! _claim_has "$dir" snapshot; then
        rm -f -- "$stage"
        error "cannot write $dir/snapshot"
    fi
    rm -f -- "$stage"
}

# Appends <sha>, a commit cs -commit-paths made for the job, to commits. The
# caller holds the helper's lock.
_claim_add_commit() {  # ref, sha
    local dir
    dir=$(_claim_dir "$1") || return 1
    cs_append_inside "$dir/commits" printf '%s\n' "$2"
}

# The one writer of unrestored, whose lines name cs -commit-paths calls of
# the job that cs cannot say put back where the work started, in the order
# they began: "<epoch> ? <pid>", the mark a call writes before it changes
# anything, which stays when the call never says how it ended (it was
# killed, or cs could not write its end); "<epoch> <sha>", a call that
# exited 5, naming the commit it made (- when cs cannot name one); and
# "<epoch> ! <sha>", a call that exited 4 because git could not run its
# proof, naming the commit that stands. <op>:
#   begin <epoch> <pid>          appends the call's mark (rc 1, unrestored
#                                as it was, when it is no regular file, when
#                                the reader cannot read it, or when the
#                                reader does not then find the mark, which
#                                is taken back)
#   exit5 <epoch> <pid> <sha|->  rewrites the mark as the call's exit-5 line
#   unproven <epoch> <pid> <sha> rewrites the mark as the call's unproven line
#   drop <epoch> <pid>           takes the mark back; removes unrestored
#                                when no line is left
# A rewrite writes the file whole. rc 1 when a write fails, the file then as
# it was. The caller holds the helper's lock.
_claim_set_unrestored() {  # ref, begin|exit5|unproven|drop, epoch, pid, [sha or -]
    local dir mark="$3 ? $4" rest before
    dir=$(_claim_dir "$1") || return 1
    case "$2" in
        begin)
            # Written only to a regular file there, or a new one, that the
            # one reader reads, and read back through it, so the mark is one
            # the close sees; a mark it does not find is taken back, so a
            # refused call leaves no line the close would name.
            if [ -e "$dir/unrestored" ] || [ -L "$dir/unrestored" ]; then
                _claim_has "$dir" unrestored || return 1
            fi
            before=$(_claim_unrestored "$dir") || return 1
            cs_append_inside "$dir/unrestored" printf '%s\n' "$mark" || return 1
            if rest=$(_claim_unrestored "$dir"); then
                case $'\n'"$rest"$'\n' in
                    *$'\n'"$mark"$'\n'*) return 0 ;;
                esac
            fi
            if [ -n "$before" ]; then
                cs_write_atomic "$dir/unrestored" printf '%s\n' "$before" && return 1
            else
                rm -f -- "$dir/unrestored" && return 1
            fi
            printf '%s\n' "cs could not take back the mark it wrote in $dir/unrestored, so the job's close names this call, which commits nothing" >&2
            return 1
            ;;
        exit5)
            rest=$(_claim_unrestored_rewrite "$dir" "$mark" "$3 $5") || return 1
            cs_write_atomic "$dir/unrestored" printf '%s\n' "$rest"
            ;;
        unproven)
            rest=$(_claim_unrestored_rewrite "$dir" "$mark" "$3 ! $5") || return 1
            cs_write_atomic "$dir/unrestored" printf '%s\n' "$rest"
            ;;
        drop)
            rest=$(_claim_unrestored_rewrite "$dir" "$mark" "") || return 1
            if [ -n "$rest" ]; then
                cs_write_atomic "$dir/unrestored" printf '%s\n' "$rest"
            else
                rm -f -- "$dir/unrestored"
            fi
            ;;
        *) return 1 ;;
    esac
}

# The lines of claim folder <dir>'s unrestored, its line <mark> replaced by
# <line> (left out when <line> is empty; added last when <mark> is not
# there). rc 1 when it cannot be read.
_claim_unrestored_rewrite() {  # claim dir, mark, line or ""
    local lines l found=""
    lines=$(_claim_unrestored "$1") || return 1
    while IFS= read -r l; do
        [ -n "$l" ] || continue
        if [ "$l" != "$2" ]; then
            printf '%s\n' "$l"
        elif [ -z "$found" ]; then
            found=1
            [ -z "$3" ] || printf '%s\n' "$3"
        fi
    done <<< "$lines"
    [ -n "$found" ] || [ -z "$3" ] || printf '%s\n' "$3"
}

# The lines of claim folder <dir>'s unrestored file (_claim_set_unrestored),
# "<epoch> ? <pid>", "<epoch> <sha or ->" or "<epoch> ! <sha>" each, in
# the order the calls began; nothing when it has none. rc 1 when it cannot be read. The one
# reader of unrestored.
_claim_unrestored() {  # claim dir
    local line
    _claim_has "$1" unrestored || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        [ -z "$line" ] || printf '%s\n' "$line"
    done < "$1/unrestored"
}

# Appends the NUL-ended paths of <file>, which cs -commit-paths was told the
# caller leaves uncommitted, to left. The caller holds the helper's lock.
_claim_add_left() {  # ref, file
    local dir
    dir=$(_claim_dir "$1") || return 1
    cs_append_inside "$dir/left" cat -- "$2"
}

# Writes differs whole: the NUL-ended paths of <file>, sorted, each once (the
# paths a cs -commit-paths exit 4 or 5 named); with no file, empties a
# differs there is. The caller holds the helper's lock.
_claim_set_differs() {  # ref, [file]
    local dir f
    dir=$(_claim_dir "$1") || return 1
    f="$dir/differs"
    if [ $# -lt 2 ]; then
        [ ! -e "$f" ] || cs_write_atomic "$f" true
        return
    fi
    cs_write_atomic "$f" env LC_ALL=C sort -z -u -- "$2"
}

# Removes from claim folder <dir> the stage files cs's writers leave when
# they are killed: .claim.XXXXXX (_claim_publish), .snapshot.XXXXXX
# (_claim_snapshot) and .cs-tmp.<fact>.XXXXXX (cs_write_atomic of a fact
# file). Prints the names of the entries left that are neither claim, nor a
# fact file, nor such a stage file, joined with ", ": files cs did not
# write. rc 1 when a stage file cannot be removed. The caller holds
# .checkouts/.mutex.lock.
_claim_tidy() {  # claim dir
    local e name f foreign=""
    for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ -e "$e" ] || [ -L "$e" ] || continue
        name="${e##*/}"
        case "$name" in
            claim) continue ;;
            fence.launch | .cs-tmp.fence.launch.?????? | fence.ready | fence.json | .cs-tmp.fence.json.?????? | .cs-tmp.requested.??????)
                case "$1" in
                    */fenced/*)
                        [ "$name" = fence.json ] || [ "$name" = fence.launch ] || [ "$name" = fence.ready ] || rm -f -- "$e" || return 1
                        continue
                        ;;
                esac
                ;;
            fenced) if [ -d "$e" ] && [ ! -L "$e" ]; then continue; fi ;;
            .claim.?????? | .snapshot.??????)
                rm -f -- "$e" || return 1
                continue
                ;;
            .cs-tmp.*.??????)
                f="${name#.cs-tmp.}"
                f="${f%.??????}"
                case " $_CLAIM_FACTS " in
                    *" $f "*)
                        rm -f -- "$e" || return 1
                        continue
                        ;;
                esac
                ;;
        esac
        case " $_CLAIM_FACTS " in
            *" $name "*) continue ;;
        esac
        foreign="${foreign:+$foreign, }$name"
    done
    [ -z "$foreign" ] || printf '%s\n' "$foreign"
}

# Only an exact ref and generation may retire a session token. This
# also covers a failed snapshot, where taken never became visible.
_claim_matching_token() {  # dir, generation, [release]
    local ref member token member_id
    ref=$(_claim_ref_of "$1") || return 1
    member=$(sed -n 's/^member: //p' "$1/claim") || return 1
    ( validate_session_name "$member" ) >/dev/null 2>&1 || return 1
    member_id=$(sed -n 's/^member-id: //p' "$1/claim") && _cs_checkout_key_ok "$member_id" || return 1
    token="$SESSIONS_ROOT/.checkouts/.takers/$member"
    if ! _claim_listable "${token%/*}"; then
        if [ "${3:-}" = release ] && _claim_has "$1" taken \
            && { [ -e "${token%/*}" ] || [ -L "${token%/*}" ]; }; then
            warn "Warning: cannot check $token. Only after confirming all writers stopped and the token still names $ref generation $2 member-id $member_id, remove the unchanged token with: rm -- $(printf '%q' "$token")" >&2
        fi
        return 0
    fi
    if [ -f "$token" ] && [ ! -L "$token" ] \
        && _claim_token_record "$ref" "$2" "$member_id" | cmp -s - "$token"; then
        printf '%s\n' "$token"
    fi
}

_claim_drop_taker() {
    local token
    token=$(_claim_matching_token "$1" "$2" release) || return 1
    [ -z "$token" ] || rm -f -- "$token"
}

_claim_stale_recovery() {  # stale claim dir
    local suffix
    case "$1" in
        */fenced/*)
            suffix=$(_claim_stale_token_cleanup "$1")
            printf 'after confirming all writers stopped, remove the stale claim%s with: rm -r %q%s' "${suffix:+ and token}" "$1" "$suffix"
            ;;
        *) printf 'remove it with: rm -r %s' "$(_sq "$1")" ;;
    esac
}

_claim_stale_token_cleanup() {  # stale claim dir -> suffix for manual recovery
    local generation token
    case "$1" in */fenced/*) ;; *) return 0 ;; esac
    generation=$(_claim_generation "$1") && grep -Fxq "generation: $generation" "$1/claim" || return 0
    token=$(_claim_matching_token "$1" "$generation") || return 0
    [ -z "$token" ] || printf ' && rm -- %q' "$token"
}

# A send must not replace the seed while an earlier attempt owns the token.
_claim_check_incomplete() {  # member, [launch that reports failure itself]
    local token="$SESSIONS_ROOT/.checkouts/.takers/$1" ref generation dir token_id
    _claim_listable "${token%/*}" || return 0
    _claim_token_read "$token" || {
        [ "$?" = 2 ] || return 0
        # The seed launcher reports a failed take after restoring the seed.
        [ -z "${2:-}" ] || exit 1
        _claim_token_detail "$token" open
        exit 1
    }
    local owner="${ref#*/fenced/}"
    dir="$SESSIONS_ROOT/.checkouts/$ref"
    [ ! -e "$dir/taken" ] && [ ! -L "$dir/taken" ] && [ -n "$generation" ] \
        && [ "$(_claim_generation "$dir")" = "$generation" ] \
        && [ "$(_claim_matching_token "$dir" "$generation")" = "$token" ] || return 0
    [ -z "${2:-}" ] || exit 1
    if [ ! -d "$SESSIONS_ROOT/${owner%@*}/.cs/local/jobs/${owner#*@}" ]; then
        error "fenced take of ${owner%@*}/${owner#*@} is stale (its job folder is gone); $(_claim_stale_recovery "$dir")"
    fi
    error "$(_claim_incomplete_advice "${owner%@*}" "${owner#*@}")"
}

# What to do about job <group>/<job>'s fenced take that never finished: the
# one builder of that sentence, for the refusal above and for cs -checkouts.
_claim_incomplete_advice() {  # group, job
    printf 'fenced take of %s/%s is incomplete. Do not retry or re-send. If the attempt has stopped and the job is not taken, run cs -group job-close %s --as abandoned in %s. This closes the job. Create it again with cs -group job-new.\n' \
        "$1" "$2" "$2" "$1"
}

# What to do about the claim a closed job <group>/<job> still holds: the one
# builder of that sentence, for _claim_token_detail and for cs -checkouts.
_claim_closed_advice() {  # group, job
    printf 'Job %s/%s is closed. Run cs -group job-close %s again in %s to release its claim.\n' "$1" "$2" "$2" "$1"
}

# Return 2 for a recognizable token without reliable identity evidence.
_claim_token_read() {  # token path -> caller's ref, generation, token_id
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    IFS=$'\037' read -r ref generation token_id < "$1" || [ -n "$generation" ] || return 1
    case "$ref" in */fenced/*) ;; *) return 1 ;; esac
    _claim_ref_ok "$ref" && [[ "$generation" =~ ^[0-9a-f]{32}$ ]] || return 1
    _cs_checkout_key_ok "$token_id" && _claim_token_record "$ref" "$generation" "$token_id" | cmp -s - "$1" || return 2
}

_claim_token_detail() {  # token path, diagnostics only
    local ref generation dir cleanup token_id
    if ! _claim_token_read "$1"; then
        printf 'Cannot read a valid taker token at %s.' "$1" >&2
        if [ "${2:-}" = open ]; then
            printf ' Only after confirming all writers stopped and the token is invalid, remove it with: rm -- %q' "$1" >&2
        fi
        printf '\n' >&2
        return 0
    fi
    dir="$SESSIONS_ROOT/.checkouts/$ref"
    if [ -e "$dir" ] && ! _claim_listable "$dir"; then
        printf 'Cannot check claim folder %s for taker token %s.\n' "$dir" "$1" >&2
        return 0
    fi
    local owner="${ref#*/fenced/}"
    if _job_closed "$SESSIONS_ROOT/${owner%@*}/.cs/local/jobs/${owner#*@}" \
        && [ "$(_claim_generation "$dir")" = "$generation" ] \
        && [ "$(_claim_taken_field "$dir" generation)" = "$generation" ] \
        && [ "$(_claim_matching_token "$dir" "$generation")" = "$1" ]; then
        _claim_closed_advice "${owner%@*}" "${owner#*@}" >&2
        return 0
    fi
    printf 'Taker token %s points to %s (generation %s, member-id %s).\n' "$1" "$dir" "$generation" "$token_id" >&2
    local rc=0
    _claim_read "$dir" >/dev/null || rc=$?
    if [ "$rc" = 3 ] && [ "$(_claim_generation "$dir")" = "$generation" ] \
        && [ "$(_claim_matching_token "$dir" "$generation")" = "$1" ]; then
        cleanup=$(_claim_stale_token_cleanup "$dir")
        [ -z "$cleanup" ] || printf 'After confirming all writers stopped, remove the stale claim and token with: rm -r %q%s\n' "$dir" "$cleanup" >&2
    elif [ "$(_claim_generation "$dir")" = "$generation" ] \
        || { [ -f "$dir/claim" ] && [ ! -L "$dir/claim" ] && grep -Fxq "generation: $generation" "$dir/claim" 2>/dev/null; }; then
        return 0
    elif [ -e "$dir/claim" ] || [ -L "$dir/claim" ]; then
        printf 'Only after confirming all writers stopped and the token no longer owns this claim, remove the unchanged token with: rm -- %q\n' "$1" >&2
    else
        printf 'Only after verifying the claim is gone and all writers stopped, remove the unchanged token with: rm -- %q\n' "$1" >&2
    fi
}

# A take requires positive evidence that every writer has stopped: its job
# is closed, it is of this generation, and the session that took it does not
# run (cs_session_running), as that session's claude started with the job's
# write grant. A take that names no session, or a process list cs cannot
# read, is no such evidence.
_claim_require_stopped() {  # dir, group, id
    local taker ps_out
    [ -e "$1/taken" ] || [ -L "$1/taken" ] || return 0
    taker=$(_claim_taken_field "$1" session)
    _job_closed "$SESSIONS_ROOT/$2/.cs/local/jobs/$3" \
        && [ "$(_claim_taken_field "$1" generation)" = "$(_claim_generation "$1")" ] \
        && [ -n "$taker" ] && ps_out=$("${CS_PS_BIN:-ps}" -wwAo args= 2>/dev/null) \
        || error "cannot confirm that all writers of $2/$3 stopped; its reservation stays"
    ! cs_session_running "$taker" "$ps_out" \
        || error "session $taker still runs with the fence of $2/$3; its reservation stays until that session is closed"
}

# A failed send must first exclude a concurrent take. Cancel the observed
# generation under the plain repository's commit lock. A new publication
# can win before cleanup, so the caller rechecks under the other lock.
_claim_cancel() (  # dir, group, id, generation
    local top lock
    top=$(_claim_checkout "$1") && [ -d "$top/.git" ] && [ ! -L "$top/.git" ] \
        || error "cannot identify the commit lock for $2/$3"
    lock="$top/.git/cs-commit-paths.lock"
    _cs_lock "$lock" 10 || error "cannot lock $lock to cancel $2/$3"
    [ "$(_claim_generation "$1")" = "$4" ] || exit 0
    _claim_require_stopped "$1" "$2" "$3"
    if ! _job_closed "$SESSIONS_ROOT/$2/.cs/local/jobs/$3"; then
        _claim_drop_taker "$1" "$4" || error "cannot retire the token for $2/$3"
        rm -f -- "$1/claim" || error "cannot cancel $2/$3"
    fi
    _cs_unlock "$lock"
)

# Only sweep abandoned, untaken folders and known stage files. A live
# sibling or an uncertain take keeps the checkout's shared history.
_claim_sweep_fenced() {  # fenced parent
    local d f occupied=""
    _claim_listable "$1" || return 0
    # An unknown sibling protects shared history but cannot undo release.
    _claim_check_layout "$1" sweep || occupied=yes
    for d in "$1"/*@*; do
        [ -e "$d" ] || [ -L "$d" ] || continue
        if ! _claim_listable "$d" || ! _claim_ref_of "$d" >/dev/null \
            || [ -e "$d/claim" ] || [ -L "$d/claim" ] || [ -e "$d/taken" ] || [ -L "$d/taken" ]; then
            occupied=yes
            continue
        fi
        for f in $_CLAIM_FACTS fence.json fence.ready fence.launch requested; do
            rm -f -- "${d:?}/$f" || return 1
        done
        _claim_tidy "$d" >/dev/null || return 1
        rmdir -- "$d" 2>/dev/null || :
    done
    [ -z "$occupied" ] || return 0
    _claim_history_blocked "$1" && return 0
    rm -f -- "$1/state" "$1"/.cs-tmp.state.?????? "$1/head" "$1/branch" "$1"/.cs-tmp.head.?????? "$1"/.cs-tmp.branch.?????? || return 1
    rmdir -- "$1" 2>/dev/null || :
    rmdir -- "${1%/*}" 2>/dev/null || :
}

_claim_release_fenced() (  # dir, group, job, mutex, [expected generation]
    local generation="" jobdir="$SESSIONS_ROOT/$2/.cs/local/jobs/$3" parent="${1%/*}" closed=""
    [ ! -L "${parent%/*}" ] && [ ! -L "$parent" ] && [ ! -L "$1" ] || error "cannot release through a link in $1"
    if [ -e "$1/claim" ] || [ -L "$1/claim" ]; then
        generation=$(_claim_generation "$1") || error "cannot verify the generation in $1"
        [ "${5:-$generation}" = "$generation" ] || exit 0
        [ "$(_claim_names "$1/claim")" = "$2"$'\037'"$3" ] && grep -Fxq "generation: $generation" "$1/claim" \
            || error "cannot verify the claim of $2/$3 in $1"
        if _job_closed "$jobdir"; then
            closed=yes
        else
            _claim_cancel "$1" "$2" "$3" "$generation" || exit 1
        fi
    fi
    _cs_lock "$4" 10 || error "cannot lock $4 to release $2/$3"
    trap '_cs_unlock "${_CS_LOCK_HELD:-}"' EXIT
    if [ -e "$1/claim" ] || [ -L "$1/claim" ]; then
        [ -n "$generation" ] && [ "$(_claim_generation "$1")" = "$generation" ] || exit 0
        _job_closed "$jobdir" || error "job $2/$3 is still open; its reservation stays"
        _claim_require_stopped "$1" "$2" "$3"
        _claim_drop_taker "$1" "$generation" || error "cannot retire the token for $2/$3"
        local f
        for f in $_CLAIM_FACTS fence.json fence.ready fence.launch requested; do
            [ "$f" != .generation ] || continue
            rm -f -- "${1:?}/$f" || error "cannot remove $1/$f"
        done
        rm -f -- "$1/claim" || error "cannot remove $1/claim"
    elif [ -n "$closed" ] && ! _job_closed "$jobdir"; then
        error "cannot verify the outcome of $2/$3"
    fi
    _claim_sweep_fenced "$parent" || error "cannot clean up fenced claims in $parent"
    _cs_unlock "$4"
)

# Removes job <group>/<job>'s claim on checkout <ref>: each fact file by
# name, then claim, then the stage files a killed writer left, then the
# folder. A folder that holds a file cs did not write stays: the claim is
# released all the same, and stderr names the file. Refuses a claim naming
# another job; passes when there is none. Holds .checkouts/.mutex.lock.
# Called directly.
_claim_release() (  # ref, group, job
    local root dir lock names f foreign lock_rc=0
    root=$(_claims_root) || error "$SESSIONS_ROOT/.checkouts is not a folder cs can make or use; the claim of job $2/$3 stays"
    dir=$(_claim_dir "$1") || return 1
    _claim_check_job "$1" "$2" "$3"
    lock="$root/.mutex.lock"
    case "$1" in
        */*) _claim_release_fenced "$dir" "$2" "$3" "$lock" "${4:-}"; return $? ;;
    esac
    _cs_lock "$lock" 10 || lock_rc=$?
    case "$lock_rc" in
        0) ;;
        1) error "another cs holds $lock; try again" ;;
        *)
            names=$(_cs_lock_open_error "$lock")
            error "cs cannot take $lock${names:+ ($names)}; the claim of job $2/$3 stays"
            ;;
    esac
    trap '_cs_unlock "${_CS_LOCK_HELD:-}"' EXIT
    if [ -e "$dir/claim" ] || [ -L "$dir/claim" ]; then
        names=$(_claim_names "$dir/claim") || error "cs cannot read the claim in $dir; it releases nothing"
        [ "$names" = "$2"$'\037'"$3" ] \
            || error "the claim in $dir is job ${names%%$'\037'*}/${names#*$'\037'}, not $2/$3; it stays"
        for f in $_CLAIM_FACTS; do
            rm -f -- "${dir:?}/$f" || error "cannot remove $dir/$f; the claim of job $2/$3 stays"
        done
        rm -f -- "$dir/claim" || error "cannot remove $dir/claim"
    fi
    if [ -d "$dir" ]; then
        foreign=$(_claim_tidy "$dir") || error "cannot remove a file cs staged in $dir; the claim of job $2/$3 is released"
        if [ -n "$foreign" ]; then
            printf '%s\n' "cs released the claim of job $2/$3; $dir stays, as it holds $foreign, which cs did not write" >&2
        elif [ ! -d "$dir/fenced" ]; then
            rmdir -- "$dir" || error "cannot remove $dir; the claim of job $2/$3 is released"
        fi
    fi
    _cs_unlock "$lock"
)
