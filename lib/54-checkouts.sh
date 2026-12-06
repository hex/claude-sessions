# ABOUTME: The checkout a session's folder lies in, and who writes there: a job's claim
# ABOUTME: on it, or a running session in it. Asked before cs hands a session work.

# Captured functions here print and return codes and never warn or exit; the
# caller does. Printed records separate fields with \037 and never hold an
# empty field.

# The checkout <folder> lies in: git's toplevel when it is in a repository,
# else <folder>, resolved with cd -P (fails, never falls back to the path as
# given). Prints "<dev>-<ino>\037<physical toplevel>". stat is tried as
# -c '%d-%i' first, then -f '%d-%i', by behaviour. Git runs with no
# GIT_DIR, GIT_WORK_TREE or GIT_COMMON_DIR, so the folder alone decides.
cs_checkout_key() {  # folder -> rc 0 printed; 1 folder missing or unreadable; 2 stat gave no key
    local folder top key
    folder=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
    if top=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$folder" && git rev-parse --show-toplevel) 2>/dev/null ) \
        && [ -n "$top" ]; then
        top=$(cd -P -- "$top" 2>/dev/null && pwd -P) || return 1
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

# Who writes in <folder>'s checkout: a running session whose folder lies in
# that checkout (cs_session_running), other than <except>, the caller.
# Candidates are the sessions-root entries whose physical folder lies under
# the toplevel by string, each confirmed by cs_checkout_key, so a feature
# worktree inside its base's folder is not the base's writer; ps runs once.
# Prints "session \037 <name>". A folder that does not exist yet (a new
# session) has no writer; one whose checkout or ps cannot be read is rc 2.
cs_checkout_writer() {  # folder, [except session] -> rc 0 writer; 1 none; 2 cannot tell
    local folder="$1" except="${2:-}" rec top ps_out entry name phys
    [ -e "$folder" ] || [ -L "$folder" ] || return 1
    rec=$(cs_checkout_key "$folder") || return 2
    top="${rec#*$'\037'}"
    ps_out=$("${CS_PS_BIN:-ps}" -Ao args= 2>/dev/null) || return 2
    for entry in "$SESSIONS_ROOT"/* "$SESSIONS_ROOT"/.[!.]* "$SESSIONS_ROOT"/..?*; do
        [ -e "$entry" ] || continue
        is_session_dir "$entry" || continue
        name="${entry##*/}"
        [ "$name" != "$except" ] || continue
        phys=$(cd -P -- "$entry" 2>/dev/null && pwd -P) || continue
        case "$phys/" in
            "$top"/*) ;;
            *) continue ;;
        esac
        [ "$(cs_checkout_key "$phys")" = "$rec" ] || continue
        cs_session_running "$name" "$ps_out" || continue
        printf 'session\037%s\n' "$name"
        return 0
    done
    return 1
}
