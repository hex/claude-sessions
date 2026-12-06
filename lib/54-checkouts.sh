# ABOUTME: The checkout a session's folder lies in, and who writes there: a job's claim
# ABOUTME: on it, or a running session in it. Asked before cs hands a session work.

# Captured functions here print and return codes and never warn or exit; the
# caller does. Printed records separate fields with \037 and never hold an
# empty field.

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
# NUL-ended "XY path" records, every record whose path's first component is
# .cs in any letter case dropped. Written by redirection, never held in a
# variable, so a NUL or a newline in a name survives. THE place .cs/ leaves
# the job machinery. git reads the toplevel alone (no GIT_DIR, GIT_WORK_TREE,
# GIT_COMMON_DIR or GIT_INDEX_FILE) and takes no optional lock, so a status
# never rewrites the index.
cs_checkout_status() {  # toplevel, out file -> rc 0 written; 1 git failed (file removed)
    if ! (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
          cd -- "$1" && git --no-optional-locks status --porcelain=v1 -z -uall --no-renames) \
        | _cs_status_drop_cs > "$2"; then
        rm -f -- "$2"
        return 1
    fi
}

# The NUL-ended status records of stdin, but those under .cs/ in any letter case.
_cs_status_drop_cs() {
    local rec first
    while IFS= read -r -d '' rec; do
        first="${rec:3}"
        first="${first%%/*}"
        case "$first" in
            .[cC][sS]) continue ;;
        esac
        printf '%s\0' "$rec"
    done
}

# The claim on <folder>'s checkout, read from
# $SESSIONS_ROOT/.checkouts/<key>/claim. Prints one record:
#   claim \037 <group> \037 <job> \037 <member> \037 <taker session or -> \037 <claim dir>
#   stale \037 <group> \037 <job> \037 <claim dir> \037 <why>   (ruling 13: group no session, or job folder gone)
#   broken \037 <claim dir>                                    (claim unreadable, or a key line missing)
# The taker is the session line of the claim folder's taken file. A
# .checkouts or claim folder that is a link, not a folder, or one cs cannot
# list is broken, naming that folder: it may hold a claim cs cannot see.
cs_checkout_claim() {  # folder -> rc 0 claim; 1 none, nothing printed; 3 stale; 2 broken, or no key
    local rec dir f line group="" job="" member="" path="" taker="-"
    rec=$(cs_checkout_key "$1") || return 2
    dir="$SESSIONS_ROOT/.checkouts/${rec%%$'\037'*}"
    for f in "$SESSIONS_ROOT/.checkouts" "$dir"; do
        [ -e "$f" ] || [ -L "$f" ] || return 1
        if [ -L "$f" ] || [ ! -d "$f" ] || [ ! -r "$f" ] || [ ! -x "$f" ]; then
            printf 'broken\037%s\n' "$f"
            return 2
        fi
    done
    [ -e "$dir/claim" ] || [ -L "$dir/claim" ] || return 1
    if [ -L "$dir/claim" ] || [ ! -f "$dir/claim" ] || [ ! -r "$dir/claim" ]; then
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
    if [ -f "$dir/taken" ] && [ ! -L "$dir/taken" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                "session: "?*) taker="${line#session: }"; break ;;
            esac
        done < "$dir/taken"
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
    if ! is_session_dir "$SESSIONS_ROOT/$group"; then
        printf 'stale\037%s\037%s\037%s\037%s\n' "$group" "$job" "$dir" "$group is not a session"
        return 3
    fi
    if [ ! -d "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" ]; then
        printf 'stale\037%s\037%s\037%s\037%s\n' "$group" "$job" "$dir" "its job folder is gone"
        return 3
    fi
    printf 'claim\037%s\037%s\037%s\037%s\037%s\n' "$group" "$job" "$member" "$taker" "$dir"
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

# Who writes in <folder>'s checkout: the claim (cs_checkout_claim); else a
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
    local folder="$1" except="${2:-}" rec key top ps_out entry name phys claim claim_rc=0 stale=""
    [ -e "$folder" ] || [ -L "$folder" ] || return 1
    rec=$(cs_checkout_key "$folder") || return 2
    key="${rec%%$'\037'*}"
    top="${rec#*$'\037'}"
    claim=$(cs_checkout_claim "$folder") || claim_rc=$?
    case "$claim_rc" in
        0) printf '%s\n' "$claim"; return 0 ;;
        1) ;;
        3) stale="$claim" ;;
        *) [ -z "$claim" ] || printf '%s\n' "$claim"; return 2 ;;
    esac
    if ! ps_out=$("${CS_PS_BIN:-ps}" -Ao args= 2>/dev/null); then
        printf 'ps\037%s\n' "${CS_PS_BIN:-ps}"
        return 2
    fi
    for entry in "$SESSIONS_ROOT"/* "$SESSIONS_ROOT"/.[!.]* "$SESSIONS_ROOT"/..?*; do
        [ -e "$entry" ] || continue
        is_session_dir "$entry" || continue
        name="${entry##*/}"
        [ "$name" != "$except" ] || continue
        phys=$(cd -P -- "$entry" 2>/dev/null && pwd -P) || continue
        _cs_lies_within "$phys" "$top" || continue
        rec=$(cs_checkout_key "$phys") || continue
        [ "${rec%%$'\037'*}" = "$key" ] || continue
        cs_session_running "$name" "$ps_out" || continue
        printf 'session\037%s\n' "$name"
        return 0
    done
    if [ -n "$stale" ]; then
        printf '%s\n' "$stale"
        return 3
    fi
    return 1
}
