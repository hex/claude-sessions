# ABOUTME: Cross-session search, the session listing table, and session removal.
# ABOUTME: Backs 'cs -search', 'cs -list', and 'cs -rm'.

search_sessions() {
    local query="" include_archived="" arg
    for arg in "$@"; do
        case "$arg" in
            --include-archived) include_archived="true" ;;
            *) [ -n "$query" ] || query="$arg" ;;
        esac
    done

    if [ -z "$query" ]; then
        error "Usage: cs -search <query> [--include-archived]"
    fi

    # grep exits 2 when the pattern will not compile and 1 on a clean no-match.
    # The per-file calls below map every non-zero status to `continue`, so an
    # uncompilable pattern made every file miss and the run finished by printing
    # "No results" — a false negative presented as an authoritative answer. The
    # pattern is invariant across files, so probe it once, with the same grep and
    # the same flags the loops use. Probed before the SESSIONS_ROOT check so a
    # typo is not reported as an empty machine.
    local probe_status=0
    grep -in -- "$query" /dev/null >/dev/null 2>&1 || probe_status=$?
    if [ "$probe_status" -gt 1 ]; then
        error "Invalid search pattern '$query': grep cannot compile it"
    fi

    if [ ! -d "$SESSIONS_ROOT" ]; then
        info "No sessions found"
        return 0
    fi

    local found=0
    local search_files=".cs/README.md"
    local -a search_globs=(".cs/memory/*.md" ".cs/narrative-archive/*/*.md" ".cs/private/narrative-archive/*/*.md")

    # Hidden entries too: a session named before leading dots were refused
    # (.work) is still a session to search.
    for session_dir in "$SESSIONS_ROOT"/*/ "$SESSIONS_ROOT"/.[!.]*/ "$SESSIONS_ROOT"/..?*/; do
        [ -d "$session_dir" ] || continue
        if [ -z "$include_archived" ] && _session_is_archived "$session_dir"; then
            continue
        fi
        local session_name
        session_name=$(basename "$session_dir")

        # Resolve symlinks for adopted sessions
        local real_dir
        real_dir=$(cd -- "$session_dir" 2>/dev/null && pwd -P) || continue

        # Search fixed files
        for relpath in $search_files; do
            local filepath="$real_dir/$relpath"
            [ -f "$filepath" ] || continue
            local matches
            matches=$(grep -in -- "$query" "$filepath" 2>/dev/null) || continue
            while IFS= read -r line; do
                # %s for the matched line: `echo -e` ate escapes in file content,
                # so a line containing \c truncated the result there and dropped
                # everything after it. The line is what the session's repo
                # says, so its control bytes are deleted.
                printf "${GOLD}%s${NC}: ${DIM}%s${NC}: %s\n" "$session_name" "$relpath" "$(printf '%s' "$line" | _scrub_controls)"
                found=$((found + 1))
            done <<< "$matches"
        done

        # Search glob patterns (memory files and rotated narrative chunks).
        # search_globs is an array, not a space-joined string split with an
        # unquoted `for glob in $search_globs`: that split is also subject to
        # pathname expansion, so a pattern like .cs/memory/*.md would expand
        # against the caller's cwd (matching real files there) before it ever
        # reached $real_dir, silently searching the wrong session.
        local glob
        for glob in "${search_globs[@]}"; do
            for filepath in "$real_dir"/$glob; do
                [ -f "$filepath" ] || continue
                # .cs/memory and the narrative archive are tracked, so a clone
                # chooses the file name: it is printed as a plain name.
                local relpath
                relpath=$(_cs_plain_name "${filepath#"$real_dir"/}" 160)
                local matches
                matches=$(grep -in -- "$query" "$filepath" 2>/dev/null) || continue
                while IFS= read -r line; do
                    # %s for the matched line: `echo -e` ate escapes in file content,
                    # so a line containing \c truncated the result there and dropped
                    # everything after it. The line is what the session's repo
                    # says, so its control bytes are deleted.
                    printf "${GOLD}%s${NC}: ${DIM}%s${NC}: %s\n" "$session_name" "$relpath" "$(printf '%s' "$line" | _scrub_controls)"
                    found=$((found + 1))
                done <<< "$matches"
            done
        done
    done

    if [ "$found" -eq 0 ]; then
        info "No results for '$query'"
    fi
}

# Validate typed names before command substitution, which strips final
# newlines. A new feature inherits the base's spelling. An existing feature
# keeps its own entry, even if an older cs wrote Alpha@task under base alpha.
_on_disk_session_name() {  # name
    local name="$1"
    case "$name" in
        *@*) name="$(_on_disk_entry_name "${name%%@*}")@${name#*@}" ;;
    esac
    _on_disk_entry_name "$name"
}

# Let the filesystem decide whether this spelling exists. An exact listing
# always wins (Alpha and alpha can coexist). Pass the name literally to awk
# and compare strings even for numeric names such as 01 and 1.
_on_disk_entry_name() {  # name
    local found=""
    if [ -e "$SESSIONS_ROOT/$1" ] || [ -L "$SESSIONS_ROOT/$1" ]; then
        found=$(ls -1A "$SESSIONS_ROOT" | env LC_ALL=C CS_ENTRY_NAME="$1" awk '
            BEGIN { name = ENVIRON["CS_ENTRY_NAME"] }
            ($0 "") == (name "") { exact = 1 }
            found == "" && tolower($0) == tolower(name) { found = $0 }
            END { if (!exact) print found }')
    fi
    printf '%s\n' "${found:-$1}"
}

# Compare a legacy feature or run record with a resolved base. Distinct
# adopted links to the same checkout still have separate session names.
_feature_of_base() {  # feature, base
    local prefix="${1%%@*}"
    [ "$prefix" = "$2" ] || {
        [ "$SESSIONS_ROOT/$prefix" -ef "$SESSIONS_ROOT/$2" ] &&
            [ "$(_on_disk_entry_name "$prefix")" = "$2" ]
    }
}

# The one name of the session the sessions-root entry <name> leads to: the
# entry that is that folder itself, no link, and the same folder (-ef), as
# the root lists it, so the name typed in another letter case or a link to
# the folder gives the folder's own name. <name> itself when no entry leads
# anywhere under that name. rc 1, printing nothing, when only links lead to
# the folder (it lies outside the root, or deeper in it): it has no entry of
# its own, so no one name.
_session_entry_name() {  # name
    local want="$SESSIONS_ROOT/$1" e real="" linked=""
    [ -e "$want" ] || { printf '%s\n' "$1"; return 0; }
    for e in "$SESSIONS_ROOT"/*; do
        [ "$e" -ef "$want" ] || continue
        if [ -L "$e" ]; then
            linked=1
        else
            real="$real${e##*/}"$'\n'
        fi
    done
    if [ -z "$real" ]; then
        [ -z "$linked" ] || return 1
        printf '%s\n' "$1"
        return 0
    fi
    printf '%s' "$real" | env LC_ALL=C sort | sed -n 1p
}

# The name a claim or a job records for the session <name>: its folder's one
# name (_session_entry_name), or, for a folder only links reach, as a member
# cs -adopt made has, the link's own entry as the root lists it.
_session_recorded_name() {  # name
    _session_entry_name "$1" || _on_disk_session_name "$1"
}

# Why the session <name> cannot be a group: only links lead to its folder
# (_session_entry_name rc 1), so it has no one name a claim could record.
# One line, naming the folder.
_session_link_only_why() {  # name
    local phys
    phys=$(cd -P -- "$SESSIONS_ROOT/$1" 2>/dev/null && pwd -P) || phys="$SESSIONS_ROOT/$1"
    printf '%s is a link to %s, a folder with no entry of its own under %s; a group must be a session under the sessions root\n' "$1" "$phys" "$SESSIONS_ROOT"
}

# Up to three existing sessions whose names are close to <name>, one per
# line, closest first. A name is close when it is at most one edit from a
# <name> under five characters, or two from a longer one (inserting,
# deleting or changing one character is one edit; letter case is ignored),
# or when one of the two names starts with the other and the shorter has
# three characters or more. Names the same number of edits
# away go in name order. The candidates are the sessions cs -list walks,
# archived ones included; a feature session (<base>@<task>) is not one.
_closest_session_names() {  # name
    [ -d "$SESSIONS_ROOT" ] || return 0
    local dir tab
    tab=$(printf '\t')
    while IFS= read -r -d '' dir; do
        is_session_dir "$dir" || continue
        printf '%s\n' "${dir##*/}"
    done < <(find "$SESSIONS_ROOT" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -print0) \
        | awk -v typed="$1" '
            function edits(a, b,    la, lb, i, j, cost, d) {
                la = length(a); lb = length(b)
                for (j = 0; j <= lb; j++) prev[j] = j
                for (i = 1; i <= la; i++) {
                    cur[0] = i
                    for (j = 1; j <= lb; j++) {
                        cost = (substr(a, i, 1) == substr(b, j, 1)) ? 0 : 1
                        d = prev[j] + 1
                        if (cur[j - 1] + 1 < d) d = cur[j - 1] + 1
                        if (prev[j - 1] + cost < d) d = prev[j - 1] + cost
                        cur[j] = d
                    }
                    for (j = 0; j <= lb; j++) prev[j] = cur[j]
                }
                return prev[lb]
            }
            BEGIN { t = tolower(typed); lt = length(t); allowed = (lt < 5) ? 1 : 2 }
            !/^[A-Za-z0-9._-]+$/ { next }
            {
                n = tolower($0); ln = length(n)
                shorter = (lt < ln) ? lt : ln
                starts = shorter >= 3 && (substr(n, 1, lt) == t || substr(t, 1, ln) == n)
                d = edits(t, n)
                if (d <= allowed || starts) printf "%d\t%s\n", d, $0
            }' \
        | env LC_ALL=C sort -t "$tab" -k1,1n -k2,2 \
        | awk -F '\t' 'NR <= 3 { print $2 }'
}

# Before `cs <name>` creates a session, asks the person at the terminal
# whether they meant to, after listing the closest existing names, so a
# mistyped name does not become a session. Asks nobody else: a script and
# a pipe create as they always have, and so do a window cs opened for -spawn
# or --remote (_cs_tmux_window marks one) and a name the picker asked about
# already, for which main sets <no_question>. The answer is a
# line, y, Y or an empty line creating. On a launch the update offer asked
# (UPDATE_OFFER_ASKED), an empty line is no answer and the question shows
# again: the offer reads one key, and the Enter a person presses after that
# key must not answer this one. Any other answer, or input that ends, exits 0
# having created nothing.
_confirm_new_session() {  # name, no_question
    cs_interactive && [ -z "$2" ] || return 0
    local close n answer=""
    close=$(_closest_session_names "$1")
    printf '\n  %b%s%b  No session named %b%s%b\n\n' \
        "$ORANGE" "$ICON_LOGO" "$NC" "$BOLD$WHITE" "$1" "$NC" >&2
    if [ -n "$close" ]; then
        printf '    %bclosest existing sessions%b\n' "$DIM" "$NC" >&2
        while IFS= read -r n; do
            printf '    %b%s%b\n' "$WHITE" "$n" "$NC" >&2
        done <<< "$close"
        echo >&2
    fi
    local keys="[Y/n]"
    [ -z "$UPDATE_OFFER_ASKED" ] || keys="[y/n]"
    while :; do
        [ ! -t 0 ] || printf '    Create %b%s%b?  %b%s%b %b›%b ' \
            "$BOLD$WHITE" "$1" "$NC" "$DIM" "$keys" "$NC" "$GOLD" "$NC" >&2
        read -r answer || { answer=""; break; }
        if [ -z "$answer" ] && [ -z "$UPDATE_OFFER_ASKED" ]; then
            answer=y
        fi
        [ -z "$answer" ] || break
    done
    if [[ ! "$answer" =~ ^[Yy]$ ]]; then
        printf "    %bSession '%s' was not created.%b\n" "$DIM" "$1" "$NC" >&2
        exit 0
    fi
}

# The name cs knows a directory by, or non-zero when the directory is not a
# session cs can open. Backs `cs .` opening the session you are standing in.
#
# Detects on .cs/ alone, where is_session_dir also accepts a root CLAUDE.md:
# listing a stray directory is a cosmetic error, launching one is not.
_session_name_for_dir() {  # dir
    local dir root rest
    [ -d "$1/.cs" ] || return 1
    dir=$(cd -- "$1" 2>/dev/null && pwd -P) || return 1
    root=$(cd -- "${SESSIONS_ROOT:-}" 2>/dev/null && pwd -P) || return 1

    # Both sides resolved before comparing: a sessions root reached through a
    # symlinked parent (macOS /var -> /private/var) never prefix-matches a
    # resolved directory otherwise. Same lesson as _session_root_is_cs_owned.
    case "$dir" in
        "$root"/*)
            rest="${dir#"$root"/}"
            case "$rest" in
                */*) return 1 ;;  # inside a session, not the session itself
                *) printf '%s\n' "$rest"; return 0 ;;
            esac
            ;;
    esac

    # An adopted session lives at the user's own project path and is linked into
    # the root under its cs name — which is the name the lock, the secrets
    # namespace and Claude Code's --name all key on, so it is the answer here.
    local link
    for link in "${SESSIONS_ROOT:-}"/*; do
        [ -L "$link" ] || continue
        [ "$(cd -- "$link" 2>/dev/null && pwd -P)" = "$dir" ] || continue
        printf '%s\n' "${link##*/}"
        return 0
    done
    return 1
}

# Print every session name, one per line, as completion candidates. Symlinks
# count: `cs -adopt` links repos that live elsewhere on disk into SESSIONS_ROOT,
# and the marker tests resolve through the link. Kept free of git and keychain
# lookups so a TAB press stays fast.
complete_sessions() {
    [ -d "$SESSIONS_ROOT" ] || return 0

    local dir
    while IFS= read -r -d '' dir; do
        is_session_dir "$dir" || continue
        printf '%s\n' "${dir##*/}"
    done < <(find "$SESSIONS_ROOT" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -print0 | sort -z)
}

# Emit completion candidates for a given subject. Shell completion scripts call
# this instead of reimplementing enumeration in zsh glob and bash find dialects.
cmd_complete() {
    case "${1:-}" in
        sessions) complete_sessions ;;
        *) error "Unknown completion subject: ${1:-<none>}" ;;
    esac
}

# The picker binary, or non-zero when none is installed. Every caller asks
# through here — the collision menu offers its row only when this answers, so
# the menu can never name a picker that run_tui would then fail to find.
_tui_bin() {
    local bin
    bin="$(command -v cs-tui 2>/dev/null || true)"
    if [ -z "$bin" ]; then
        # Not on PATH (cs may be run by explicit path with its own dir off
        # PATH, which the installer permits): probe the sibling next to this
        # script.
        local _self_dir
        _self_dir="$(dirname "$0")"
        if [ -x "$_self_dir/cs-tui" ]; then bin="$_self_dir/cs-tui"; fi
    fi
    [ -n "$bin" ] && [ -x "$bin" ] || return 1
    printf '%s\n' "$bin"
}

# The interactive session manager. The picker prints its choice on stdout — the
# session name, optionally followed by flags — and cs re-enters itself with it,
# so every launch takes the same path an explicit `cs <name>` does. Returns
# non-zero when no picker binary is installed, leaving the caller to say so.
run_tui() {
    local tui_bin
    tui_bin="$(_tui_bin)" || return 1

    # Detect the terminal theme while cs still owns the tty so the picker gets
    # a light/dark palette; reused by the session we launch next.
    _export_term_theme
    local tui_output
    tui_output=$(CS_TERM_THEME="${CS_TERM_THEME:-}" CS_VERSION="$VERSION" CS_BIN="$0" "$tui_bin") || exit $?
    # The picker asks its own question before it names a new session, so
    # the cs it hands the choice to carries _CS_CREATE_CONFIRMED, which main
    # reads once: that cs does not ask again before creating it.
    if [ -n "$tui_output" ]; then
        local selected="${tui_output%%$'\n'*}"
        if [ "$tui_output" != "$selected" ]; then
            local tui_flags="${tui_output#*$'\n'}"
            _CS_CREATE_CONFIRMED=1 exec "$0" "$selected" $tui_flags
        else
            _CS_CREATE_CONFIRMED=1 exec "$0" "$selected"
        fi
    fi
    exit 0
}

# List all sessions
list_sessions() {
    local tag_filter="" archived_only=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --tag)
                shift
                [ -n "${1:-}" ] || error "Usage: cs -list [--archived] [--tag <tag>]"
                # Stored tags are always lowercase (cs -tag add lowercases on
                # write); lowercase the filter too so it matches regardless
                # of case, mirroring the TUI's parse_tag_query.
                tag_filter=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
                shift
                ;;
            --archived)
                archived_only="true"
                shift
                ;;
            *) error "Unknown list option: $1. Usage: cs -list [--archived] [--tag <tag>]" ;;
        esac
    done

    if command -v cs-tui >/dev/null 2>&1; then
        info "Hint: run bare 'cs' for the interactive session manager"
    fi

    if [ ! -d "$SESSIONS_ROOT" ]; then
        info "No sessions found"
        return 0
    fi

    local sessions=()
    local hidden_archived=0
    while IFS= read -r -d '' dir; do
        is_session_dir "$dir" || continue
        if [ -n "$tag_filter" ]; then
            _tags_read "$dir/.cs/README.md" | grep -Fqx "$tag_filter" || continue
        fi
        if [ -n "$archived_only" ]; then
            _session_is_archived "$dir" || continue
        elif _session_is_archived "$dir"; then
            hidden_archived=$((hidden_archived + 1))
            continue
        fi
        sessions+=("${dir##*/}")
    done < <(find "$SESSIONS_ROOT" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -print0 | sort -z)

    if [ ${#sessions[@]} -eq 0 ]; then
        info "No sessions found"
        _list_archived_trailer "$hidden_archived"
        return 0
    fi

    # Dump the keychain once and count every session's entries in one awk
    # pass, as lines of '<session><TAB><count>' between newlines; the display
    # loop looks a session up with a builtin match. No associative array —
    # bash 3.2 lacks `local -A`.
    local secret_counts=""
    if command -v cs-secrets >/dev/null 2>&1; then
        secret_counts=$(security dump-keychain 2>/dev/null \
            | grep -o '"svce"<blob>="cs:[^"]*"' \
            | awk '{ s = $0; sub(/^"svce"<blob>="cs:/, "", s); sub(/:.*$/, "", s); n[s]++ }
                   END { for (s in n) printf "%s\t%d\n", s, n[s] }' || true)
        secret_counts=$'\n'"$secret_counts"$'\n'
    fi

    # Each session's log, found once. Their mtimes come from one stat for all
    # of them rather than one per session; log_mtimes[i] is the i-th session's.
    local log_files=() logged=() log_mtimes=() mtime i=0 j=0 log_file
    for session in "${sessions[@]}"; do
        log_file="$SESSIONS_ROOT/$session/.cs/private/session.log"
        # An encrypted session keeps its log behind .cs/private; every other
        # one in .cs/local. Fall back to older locations for unmigrated sessions
        [ ! -f "$log_file" ] && log_file="$SESSIONS_ROOT/$session/.cs/local/session.log"
        [ ! -f "$log_file" ] && log_file="$SESSIONS_ROOT/$session/.cs/logs/session.log"
        [ ! -f "$log_file" ] && log_file="$SESSIONS_ROOT/$session/logs/session.log"
        log_files[i]=""
        if [ -f "$log_file" ]; then
            log_files[i]="$log_file"
            logged+=("$i")
        fi
        i=$((i + 1))
    done
    if [ ${#logged[@]} -gt 0 ]; then
        local logged_files=()
        for i in "${logged[@]}"; do logged_files+=("${log_files[i]}"); done
        j=0
        while IFS= read -r mtime; do
            log_mtimes[${logged[j]}]="$mtime"
            j=$((j + 1))
        done < <(get_files_mtimes "${logged_files[@]}")
    fi

    # Find max session name length for column alignment
    local max_len=7  # minimum "SESSION" header length
    for session in "${sessions[@]}"; do
        if [ ${#session} -gt $max_len ]; then
            max_len=${#session}
        fi
    done

    # Print header
    printf "${RUST}%-${max_len}s  %-16s  %s${NC}\n" "SESSION" "CREATED" "MODIFIED"
    printf "${COMMENT}%-${max_len}s  %-16s  %s${NC}\n" "$(printf '%*s' "$max_len" '' | tr ' ' '-')" "----------------" "----------------"

    # Print sessions
    i=0
    for session in "${sessions[@]}"; do
        local created="-"
        local modified="-"

        # Tested again here: a log can go after the pass above found it.
        log_file="${log_files[i]}"
        if [ -n "$log_file" ] && [ -f "$log_file" ]; then
            # Parse created timestamp using bash builtins (avoids forking head|grep|cut)
            local line started=""
            local lines_read=0
            while IFS= read -r line && [ $lines_read -lt 4 ]; do
                lines_read=$((lines_read + 1))
                if [[ "$line" == Started:* ]]; then
                    started="${line#Started: }"
                    break
                fi
            done < "$log_file"
            if [ -z "$started" ]; then
                # Parse timestamp from "YYYY-MM-DD HH:MM:SS - Session started" format
                IFS= read -r line < "$log_file" || true
                if [[ "$line" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}) ]]; then
                    started="${BASH_REMATCH[1]}"
                fi
            fi
            if [ -n "$started" ]; then
                # Trim to YYYY-MM-DD HH:MM
                created="${started%:*}"
            fi
            modified="${log_mtimes[i]:--}"
        fi
        i=$((i + 1))

        # This session's count from the one-time tally. The match takes the
        # whole name between a newline and the tab, so 'foo' does not take
        # 'foobar's entries.
        local secret_count=0 rest
        case "$secret_counts" in
            *$'\n'"$session"$'\t'*)
                rest="${secret_counts#*$'\n'"$session"$'\t'}"
                secret_count="${rest%%$'\n'*}"
                ;;
        esac

        # Build secret indicator (accounts for display width in padding)
        local secret_indicator=""
        local indicator_len=0
        if [ "$secret_count" -gt 0 ]; then
            secret_indicator=" (${ICON_LOCK} ${secret_count})"
            indicator_len=${#secret_indicator}
        fi

        # Calculate padding (max_len - session length - indicator length)
        local pad_len=$((max_len - ${#session} - indicator_len))
        [ $pad_len -lt 0 ] && pad_len=0
        local padding
        printf -v padding '%*s' "$pad_len" ''

        # Print with proper alignment
        if [ "$secret_count" -gt 0 ]; then
            printf "${GOLD}%s${NC}${COMMENT}%s${NC}%s  ${COMMENT}%-16s  %s${NC}\n" "$session" "$secret_indicator" "$padding" "$created" "$modified"
        else
            printf "${GOLD}%s${NC}%s  ${COMMENT}%-16s  %s${NC}\n" "$session" "$padding" "$created" "$modified"
        fi
    done

    _list_archived_trailer "$hidden_archived"
}

# Remove a session
# Remove each named session in turn; every deletion keeps its own confirm.
# All names are validated before anything is deleted: an empty name would
# resolve to the sessions root itself and rm -rf every session.
remove_session() {
    local force="" delete_files="" arg _name
    local names
    names=()
    for arg in "$@"; do
        case "$arg" in
            --force|-f) force="true" ;;
            --delete-files) delete_files="true" ;;
            -*) error "Unknown remove option: $arg. Usage: cs -remove <session-name>... [--force [--delete-files]]" ;;
            *)
                [ -n "$arg" ] || error "Usage: cs -remove <session-name>... [--force] (empty session name)"
                case "$arg" in
                    .|..|*/*|*$'\n'*) error "Invalid session name: $arg" ;;
                esac
                cs_refuse_claude_name "$arg"
                names+=("$(_on_disk_session_name "$arg")") ;;
        esac
    done
    [ "${#names[@]}" -ge 1 ] || error "Usage: cs -remove <session-name>... [--force]"
    # Set by _remove_one_session when a session went but its age state did
    # not: the other names still go, and the run ends non-zero.
    local age_state_left=""
    # Set by it, with the same outcome, when a session went but a group's
    # member list still holds its name (_group_forget_member).
    local consent_left=""
    # Before any name goes: a live session of another conversation's user,
    # or a base with a live feature when the caller is not that base, stops
    # the whole run, so none of the names before it is removed either. So
    # does a session a `cs <name> --remote` server serves, --force or not, as
    # it refuses an open: the server and the sessions it starts run in it.
    for _name in "${names[@]}"; do
        _refuse_live_other_session "$_name" "$SESSIONS_ROOT/$_name/.cs" remove
        _refuse_base_with_live_feature "$_name" remove
        _remote_refuse_live "$_name" "$SESSIONS_ROOT/$_name/.cs" ""
        _refuse_unreadable_lock "$_name"
        _refuse_claimed_member "$_name"
        _refuse_unresolved_operation "$_name"
        _refuse_live_session_inside "$_name"
        if [ -z "$force" ]; then
            _refuse_group_with_open_jobs "$_name"
            _settle_group_held_jobs "$_name" refuse
        else
            _settle_group_held_jobs "$_name" check
        fi
    done
    for _name in "${names[@]}"; do
        _remove_one_session "$_name" "$force" "$delete_files"
    done
    [ -z "$age_state_left" ] && [ -z "$consent_left" ] || return 1
}

# Refuses cs -rm of session <name>, --force or not, while cs cannot read one
# of its locks: --force takes a session cs says is live, not one cs knows nothing of.
# Called directly. Twin of unreadable_lock_refusal in tui/src/session.rs.
_refuse_unreadable_lock() {  # name
    local unread
    ! unread=$(_unreadable_session_lock "$SESSIONS_ROOT/$1/.cs") \
        || error "cs -rm: cs cannot read $unread, so it cannot tell whether session $1 is live; nothing was removed. Make that file readable, or delete it if $1 is closed, then remove $1"
}

# Refuses cs -rm of session <name> without --force while claude or codex has
# it open. Called directly, before the question and again after the answer: an
# agent can open the session while the question waits.
_refuse_live_without_force() {  # name, force
    local who
    [ -z "$2" ] || return 0
    who=$(cs_live_seats "$SESSIONS_ROOT/$1/.cs")
    [ -z "$who" ] || error "Session '$1' is live ($who); use --force to remove anyway"
}

# The first session whose folder lies inside session <name>'s
# (_cs_entry_inside) and that is live, by its lock or its remote-control
# server, as "<pid> <session>", or whose lock cs cannot read, as
# "unread <session>"; nothing when there is none. A removal of <name>'s folder
# would take that one's along, though the user named only <name>.
_live_session_inside() {  # name
    local entry pid
    for entry in "$SESSIONS_ROOT"/*; do
        _cs_entry_inside "$entry" "$SESSIONS_ROOT/$1" || continue
        pid=$(live_lock_pid "$entry/.cs")
        [ -n "$pid" ] || pid=$(_remote_server_pid "$entry/.cs" "${entry##*/}") || pid=""
        [ -n "$pid" ] || ! _unreadable_session_lock "$entry/.cs" > /dev/null || pid=unread
        [ -z "$pid" ] || { printf '%s %s\n' "$pid" "${entry##*/}"; return 0; }
    done
}

# Refuses cs -rm of session <name>, --force or not, over a session inside it
# that is live, or whose lock cs cannot read. Called directly. Twin of
# live_inside_refusal in tui/src/session.rs.
_refuse_live_session_inside() {  # name
    local inside who
    inside=$(_live_session_inside "$1")
    case "$inside" in
        '') return 0 ;;
        'unread '*) error "cs -rm: cs cannot read $(_unreadable_session_lock "$SESSIONS_ROOT/${inside#* }/.cs"), so it cannot tell whether session ${inside#* } is live, and its folder lies inside $1; make that file readable, or delete it if ${inside#* } is closed, then remove $1" ;;
    esac
    # A remote-control server without a lock has a pid and no seat.
    who=$(cs_live_seats "$SESSIONS_ROOT/${inside#* }/.cs")
    error "cs -rm: session ${inside#* } is live (${who:-pid ${inside%% *}}) and its folder lies inside $1; close ${inside#* }, then remove $1"
}

# Refuses cs -rm of session <name>, --force or not, while a live claim names
# as a job's member (_claims_naming, architecture 5.8) that session, or one
# whose folder lies inside the folder that goes (_cs_entry_inside): the job
# holds its checkout until the group closes it. So does a claim whose group
# lies inside, which holds nothing once its group is no session, and an open
# unattended job, which has no claim. Names the first such job
# and its claim folder. A job of <name> itself whose member lies inside does
# not refuse here: _refuse_group_with_open_jobs, _group_abandon_jobs and
# _settle_group_held_jobs settle those. Called directly. Twin of
# claimed_member_refusal in tui/src/session.rs.
_refuse_claimed_member() {  # name
    local dir="$SESSIONS_ROOT/$1" named rc=0 group job member claim party inside held=""
    [ -e "$dir" ] || return 0
    # Unattended jobs reserve no checkout. Check their open records too.
    local owner record
    for owner in "$SESSIONS_ROOT"/*; do
        [ -d "$owner/.cs/local/jobs" ] || continue
        group="${owner##*/}"
        for record in "$owner/.cs/local/jobs"/*; do
            [ -d "$record" ] && ! _job_closed "$record" || continue
            job="${record##*/}"
            _job_record "$owner" "$job" && [ "$_JOB_ROUTE" = unattended ] || continue
            [ ! "$SESSIONS_ROOT/$_JOB_MEMBER" -ef "$dir" ] \
                || error "cs -rm: unattended job $group/$job is open for $1; close it with /job close $job in $group, then remove $1"
            [ -z "$held" ] && [ ! "$owner" -ef "$dir" ] || continue
            if _cs_entry_inside "$SESSIONS_ROOT/$_JOB_MEMBER" "$dir"; then
                inside="$_JOB_MEMBER"
            elif _cs_entry_inside "$owner" "$dir"; then
                inside="$group"
            else
                continue
            fi
            held="cs -rm: unattended job $group/$job is open for $_JOB_MEMBER, and the folder of $inside lies inside $1; close it with /job close $job in $group, then remove $1"
        done
    done
    named=$(_claims_naming member "$dir") || rc=$?
    [ "$rc" = 0 ] \
        || error "cs -rm: cs cannot read the claims ($named), so it cannot tell whether a job holds $1's checkout; nothing was removed"
    if [ -n "$named" ]; then
        IFS=$'\037' read -r group job _ named <<< "$named"
        error "cs -rm: job $group/$job holds $1's checkout (claim $named); close it with /job close $job in $group, then remove $1"
    fi
    [ -z "$held" ] || error "$held"
    # A link goes alone, so no claim but one on the entry itself, a claim cs
    # cannot read included, keeps it.
    [ ! -L "$dir" ] || return 0
    for party in member group; do
        named=$(_claims_naming "$party" "$dir" _cs_entry_inside) || rc=$?
        [ "$rc" = 0 ] \
            || error "cs -rm: cs cannot read the claims ($named), so it cannot tell whether a job of a session inside $1 holds a checkout; nothing was removed"
        while IFS=$'\037' read -r group job member claim; do
            [ -n "$group" ] && [ ! "$SESSIONS_ROOT/$group" -ef "$dir" ] || continue
            inside="$member"
            [ "$party" = member ] || inside="$group"
            error "cs -rm: job $group/$job holds $member's checkout (claim $claim), and the folder of $inside lies inside $1; close it with /job close $job in $group, then remove $1"
        done <<< "$named"
    done
}

# Takes the claims' mutex, .checkouts/.mutex.lock, which _claim_publish
# holds while it places a claim, then refuses as _refuse_claimed_member,
# _refuse_unresolved_operation and _settle_group_held_jobs do. The caller
# removes session <name> holding it and lets it go with
# _cs_unlock "$SESSIONS_ROOT/.checkouts/.mutex.lock", so no claim lands
# between this check and the removal. Called directly.
_remove_hold_claims() {  # name
    local root rc=0 why
    root=$(_claims_root) \
        || error "cs -rm: $SESSIONS_ROOT/.checkouts is not a folder cs can make or use, so cs cannot tell whether a job holds $1's checkout; $1 stays"
    _cs_lock "$root/.mutex.lock" 10 || rc=$?
    case "$rc" in
        0) ;;
        1) error "cs -rm: another cs holds $root/.mutex.lock; $1 stays, try again" ;;
        *)
            why=$(_cs_lock_open_error "$root/.mutex.lock")
            error "cs -rm: cs cannot take $root/.mutex.lock${why:+ ($why)}; $1 stays"
            ;;
    esac
    _refuse_claimed_member "$1"
    _refuse_unresolved_operation "$1"
    _settle_group_held_jobs "$1" refuse
}

# Top-level entries of a session root that cs did not put there, one name
# per line as _names_as_lines writes them (nothing when there are none). cs
# owns .cs/, .claude/, the session git files and the two CLAUDE files;
# .DS_Store is Finder's. notes.md, changes.md, discoveries.md, logs/ and
# artifacts/ are where legacy cs layouts kept session files at the root. A
# third-party cache (.omc, .claude-crawl) is not cs's to delete silently, so
# it still counts. Fails without perl, as _names_as_lines does.
_session_foreign_entries() {  # session_dir
    local dir="$1" entry name
    for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        name="${entry##*/}"
        case "$name" in
            .cs|.claude|.git|.gitignore|.gitattributes|CLAUDE.md|CLAUDE.local.md|.DS_Store) continue ;;
            notes.md|changes.md|discoveries.md|logs|artifacts) continue ;;
        esac
        printf '%s\0' "$name"
    done | _names_as_lines
}

# The names _session_foreign_entries prints, as one comma-separated line,
# each as a message prints it (_printable_name).
_session_foreign_line() {  # foreign_entries
    local line name out=""
    while IFS= read -r line; do
        printf -v name '%b' "$line"
        out="${out:+$out, }$name"
    done <<< "$1"
    _printable_name "$out"
}

# The confirm's listing of the names _session_foreign_entries prints, one
# per line indented four spaces as _untracked_listing_format prints a file,
# at most 20, then how many are not shown.
_session_foreign_listing() {  # foreign_entries
    local line listing nl=$'\n'
    listing=$(while IFS= read -r line; do printf '1\t%s\n' "$line"; done <<< "$1" \
        | _untracked_listing_format 20) || return 1
    printf '%s' "${listing#*"$nl"}"
}

# The first mount point at or under a directory, from the mount table text on
# stdin (empty when there is none). macOS lists "<dev> on <path> (<opts>)",
# Linux "<dev> on <path> type <fs> (<opts>)", and neither escapes its fields:
# a source may hold " on " and a path " on ", " type " or " (". So each line
# is read the Linux way (cut at its last " type ") and then the macOS way, and
# in each every absolute path that follows an " on " is a candidate. Each cut
# keeps the space after "on", so a source ending in " on", whose " on" shares
# that space with the separator, still leaves the separator to find. Each
# candidate's ancestors are compared with -ef, which sees through letter case
# and symlinks where a string prefix would not.
_mount_under() {  # dir
    local dir="$1" line body text mnt p
    while IFS= read -r line; do
        body="${line% (*}"
        for text in "${body% type *}" "$body"; do
            while :; do
                case "$text" in
                    *" on "*) text="${text#* on}" ;;
                    *) break ;;
                esac
                case "$text" in " /"*) mnt="${text# }" ;; *) continue ;; esac
                p="$mnt"
                while [ -n "$p" ]; do
                    if [ "$p" -ef "$dir" ]; then
                        printf '%s' "$mnt"
                        return 0
                    fi
                    p="${p%/*}"
                done
            done
        done
    done
    return 0
}

# The first volume mounted at or under a directory, from the live mount
# table; empty when there is none. rm -rf and git worktree remove recurse into
# a mount, so every path that deletes a directory asks this first. Fails when
# `mount` does, so the caller refuses instead of guessing.
_volume_mounted_under() {  # dir
    local table
    table=$(mount) || return 1
    _mount_under "$1" <<< "$table"
}

# Paths in a worktree session that git does not track (untracked or
# ignored), one per line (_names_as_lines); git worktree remove --force
# deletes them with no copy on the branch. The set retire reads: the
# worktree's own untracked and ignored files and every file inside a
# submodule, without cs's own bookkeeping (_without_cs_bookkeeping), so a
# CLAUDE.local.md of the user's own and, in tracked mode, an untracked file
# under .cs are listed. Given the base, an ignored file the base holds byte
# for byte at the same path (_mark_base_held) is left out, as the retire
# leaves it out of the trash, and so is a file under an import root the
# feature has not changed since the copy (_worktree_import_unchanged, from
# the base's record of the feature), which is never compared; one under a
# regenerable directory is listed without that comparison, as the retire
# does not trash it either. Fails when git cannot list them, and with 3 when
# cs cannot tell which files under the import roots the feature changed.
# The caller checks the base's record first (_worktree_import_record_check).
_worktree_untracked_paths() {  # worktree_dir [base_dir]
    local listing more regenerable record name="${1##*/}"
    listing=$(_worktree_others "$1") || return 1
    more=$(_worktree_others "$1" --ignored) || return 1
    if [ -n "$more" ] && [ -n "${2:-}" ]; then
        regenerable=$(printf '%s\n' "$more" | _regenerable_filter regenerable) || return 1
        more=$(printf '%s\n' "$more" | _regenerable_filter other) || return 1
        record=$(_worktree_import_record "$2" "${name#*@}")
        if [ -n "$more" ] && [ -d "$record" ]; then
            more=$(printf '%s\n' "$more" | _worktree_import_unchanged "$1" "$record" | env LC_ALL=C sed -n 's/^other //p') || return 3
        fi
        [ -z "$more" ] || more=$(printf '%s\n' "$more" | _mark_base_held "$1" "$2" | env LC_ALL=C sed -n 's/^other //p') || return 1
        [ -z "$regenerable" ] || more="$regenerable${more:+$'\n'$more}"
    fi
    [ -z "$more" ] || listing="${listing:+$listing$'\n'}$more"
    more=$(_submodule_others "$1" "") || return 1
    [ -z "$more" ] || more=$(printf '%s\n' "$more" | _without_cs_bookkeeping "$1") || return 1
    [ -z "$more" ] || listing="${listing:+$listing$'\n'}$more"
    [ -z "$listing" ] || printf '%s\n' "$listing"
}

# Describe the current checkout without opening its exclude file. A Git
# failure changes the notice only: it never prevents unlinking a session.
_subfolder_removal_report() {
    local dir="$1" name="$2" ancestor prefix file git_dir common rules
    [ "$(_read_local_state "$dir/.cs/local/state" git_bookkeeping)" = exclude ] || return 0
    dir=$(cd -P -- "$dir" && pwd -P && printf x) || return 1
    dir="${dir%?x}"
    ancestor="$dir"
    while [ ! -e "$ancestor/.git" ] && [ ! -L "$ancestor/.git" ]; do
        [ -x "$ancestor" ] || return 1
        if [ "$ancestor" = / ]; then
            printf 'Git exclude rules were not checked because no repository contains %s.\n' "$name"
            return 0
        fi
        ancestor=${ancestor%/*}
        [ -n "$ancestor" ] || ancestor=/
    done
    prefix=$(_cs_git_at "$dir" rev-parse --show-prefix) || return 1
    case "$prefix" in *$'\n'*) return 1 ;; esac
    file=$(_subfolder_exclude_file "$dir") || return 1
    if [ -z "$prefix" ]; then
        git_dir=$(_cs_git_at "$dir" rev-parse --git-dir) || return 1
        common=$(_cs_git_at "$dir" rev-parse --git-common-dir) || return 1
        case "$git_dir" in /*) ;; *) git_dir="$dir/$git_dir" ;; esac
        case "$common" in /*) ;; *) common="$dir/$common" ;; esac
        if [ "$git_dir" -ef "$common" ]; then
            printf 'Git exclude rules were not checked because %s is now its own repository.\n' "$name"
        fi
        return 0
    fi
    rules=$(_subfolder_rules "${prefix%/}") || return 1
    printf 'If you delete %s, also delete these lines from %s:\n%s\n' "$dir" "$file" "$rules"
}

_remove_one_session() {
    local session_name="$1"
    local force="${2:-}"
    local delete_files="${3:-}"
    [ -n "$session_name" ] || error "Refusing to remove an empty session name"

    local session_dir="$SESSIONS_ROOT/$session_name"

    if [ ! -d "$session_dir" ] && [ ! -L "$session_dir" ]; then
        error "Session not found: $session_name"
    fi

    _refuse_live_without_force "$session_name" "$force"

    # An encrypted session mounts its vault inside the session directory by
    # convention, and rm -rf recurses into a mount: removing the session would
    # delete what the vault holds. A link that resolves into this directory
    # means the vault is mounted here, so refuse, --force or not. An adopted
    # session loses only its link below, so it is exempt.
    if [ ! -L "$session_dir" ]; then
        local sub link real_dir real_target
        real_dir=$(cd -- "$session_dir" && pwd -P)
        for sub in $CS_VAULT_LINKS; do
            link="$session_dir/.cs/$sub"
            [ -L "$link" ] || continue
            real_target=$(cd -- "$link" 2>/dev/null && pwd -P) || continue
            case "$real_target" in
                "$real_dir"/*)
                    error "Session '$session_name' has encrypted storage mounted inside it: .cs/$sub points at $(_cs_plain_name "$(readlink "$link")" 160). Removing the session would delete what the vault holds; unmount it, then retry." ;;
            esac
        done
        # A cs -encrypt that stopped partway leaves its volume mounted with no
        # link yet, so the links above cannot see it; the mount table can.
        local mounted
        mounted=$(_volume_mounted_under "$session_dir") \
            || error "cs -rm could not read the mount table, so it cannot tell whether a volume is mounted inside '$session_name'; refusing to remove it."
        [ -z "$mounted" ] \
            || error "Session '$session_name' has a volume mounted inside it at $mounted. Removing the session would delete what the volume holds; unmount it, then retry."
    fi

    # Every confirmation below reads from stdin; a script piping input through
    # a non-tty without --force used to hit a `read` that failed silently and
    # exited 1 with no explanation. Refuse loudly, before any mutation, unless
    # --force stands in for the confirmation or a human is actually there to answer.
    if [ -z "$force" ] && ! cs_interactive; then
        error "cs -rm needs a terminal to confirm removing '$session_name'; use --force to skip confirmation"
    fi

    # Worktree sessions: unregister from git, not just delete the directory.
    case "$session_name" in
        *@*)
            local wt_base_name="${session_name%%@*}"
            local wt_base_dir
            wt_base_dir=$(_resolve_session_dir "$wt_base_name")
            if [ -d "$wt_base_dir" ] && [ -f "$session_dir/.git" ]; then
                local wt_branch
                wt_branch=$(_read_local_state "$session_dir/.cs/local/state" task_branch)
                local untracked untracked_listing="" nl=$'\n'
                local import_record bad_record
                import_record=$(_worktree_import_record "$wt_base_dir" "${session_name#*@}")
                if [ -d "$import_record" ] && ! bad_record=$(_worktree_import_record_check "$import_record" "$session_dir"); then
                    error "$bad_record, so nothing was removed. Delete $import_record to have cs -rm compare every ignored file of the feature with the base, then run it again."
                fi
                local listed=0
                untracked=$(_worktree_untracked_paths "$session_dir" "$wt_base_dir") || listed=$?
                [ "$listed" != 3 ] \
                    || error "cs could not tell which files under the import roots of $session_dir the feature changed since the copy, so nothing was removed."
                [ "$listed" = 0 ] \
                    || error "git could not list the files in $session_dir; refusing to remove what it cannot list"
                if [ -n "$untracked" ]; then
                    untracked_listing=$(_untracked_listing "$session_dir" "$untracked") \
                        || error "cs could not count the files git does not track in $session_dir; refusing to remove what it cannot list"
                fi
                if [ -n "$untracked" ] && [ -n "$force" ] && [ -z "$delete_files" ]; then
                    local untracked_count="${untracked_listing%%"$nl"*}" them=them
                    [ "$untracked_count" != "1 file" ] || them=it
                    error "Worktree session '$session_name' holds $untracked_count git does not track:
${untracked_listing#*"$nl"}
Add --delete-files to remove $them with --force"
                fi
                local confirm
                if [ -n "$force" ]; then
                    confirm="y"
                else
                    [ -z "$untracked" ] || printf '%bAlso deletes %s git does not track:%b\n%s\n' "$YELLOW" \
                        "${untracked_listing%%"$nl"*}" "$NC" "${untracked_listing#*"$nl"}" >&2
                    confirm=n
                    ! cs_confirm "Remove worktree session '$session_name'? Uncommitted work in it is discarded." || confirm=y
                fi
                if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
                    info "Cancelled"
                    return 0
                fi
                _refuse_live_without_force "$session_name" "$force"
                # A claim placed on the worktree while the confirm waited
                # refuses before anything changes. The check holds the
                # claims' mutex through the removal; what runs under it
                # starts no git that reads the index, so no fsmonitor
                # daemon can keep the mutex.
                _remove_hold_claims "$session_name"
                # Before anything goes, as /finish keeps them: the notes an
                # unattended run left, and its facts.md and brief.md, which
                # _spawn_discard_seeds deletes with the run folder below.
                _unattended_keep_run "$session_name" "$wt_base_dir" "$session_dir" \
                    || error "cs could not keep the unattended run's files, so nothing was removed: $_KEEP_ERROR. Fix that, then run cs -rm $session_name again."
                # The copy kept the base's directory modes: a directory under
                # a root the owner cannot write would stop the removal
                # partway. The record's roots were checked above.
                if [ -d "$import_record" ]; then
                    _worktree_import_writable "$session_dir" "$import_record/roots" \
                        || error "Could not give the owner write access to the directories under the roots $import_record names, which removing the worktree needs; nothing was removed"
                fi
                _unattended_notes_unlock "$session_dir" \
                    || warn "cs could not unlock what the unattended run left in $session_dir, so git worktree remove may fail"
                _unattended_warn_parked_pins "$session_dir" "${_RETIRE_KEPT:-}" "$wt_base_dir"
                # git runs with descriptor 9 closed, so no child it leaves
                # running (an fsmonitor daemon) keeps the claims' mutex.
                if ! git -C "$wt_base_dir" worktree remove --force "$session_dir" 9>&-; then
                    # Spare only while a checkout is left for a later cs -rm.
                    ! _worktree_is_checkout "$session_dir" || _retire_settle_kept "$session_dir" "$session_name"
                    error "git worktree remove failed for $session_dir$(_retire_kept_note)"
                fi
                _cs_unlock "$SESSIONS_ROOT/.checkouts/.mutex.lock"
                [ ! -d "$import_record" ] || rm -rf -- "$import_record" \
                    || warn "Could not delete $import_record, the record of the directories cs copied into the removed feature; delete it by hand"
                if [ -n "$wt_branch" ] \
                    && git -C "$wt_base_dir" rev-parse -q --verify "refs/heads/$wt_branch" >/dev/null 2>&1; then
                    if [ -n "$force" ]; then
                        confirm="n"
                    else
                        confirm=n
                        ! cs_confirm "Delete branch $wt_branch too?" || confirm=y
                    fi
                    if [[ "$confirm" =~ ^[Yy]$ ]]; then
                        git -C "$wt_base_dir" branch -D "$wt_branch" 2>/dev/null || true
                    fi
                fi
                _spawn_discard_seeds "$session_name"
                _retire_print_kept
                info "Removed worktree session: $session_name"
                return 0
            fi
            ;;
    esac

    # A cs-created root is also the user's workspace: rm -rf takes whatever
    # they put beside cs's own files (an encrypted image, a checkout). Name
    # those in the confirm, and make --force ask for them by name.
    local foreign=""
    if [ ! -L "$session_dir" ]; then
        foreign=$(_session_foreign_entries "$session_dir") \
            || error "cs could not list the files in $session_dir; refusing to remove what it cannot list"
    fi
    if [ -n "$foreign" ] && [ -n "$force" ] && [ -z "$delete_files" ]; then
        local foreign_line
        foreign_line=$(_session_foreign_line "$foreign") \
            || error "cs could not list the files in $session_dir; refusing to remove what it cannot list"
        error "Session '$session_name' holds files cs did not create: $foreign_line. Add --delete-files to remove them with --force"
    fi

    # Confirm deletion
    local confirm
    if [ -n "$force" ]; then
        confirm="y"
    elif [ -L "$session_dir" ]; then
        local target
        target="$(_resolve_symlink_dir "$session_dir")"
        confirm=n
        ! cs_confirm "Remove adopted session '$session_name'? (removes symlink only, project at $target is preserved)" || confirm=y
    else
        # cs_confirm shows its question only on a terminal; the list must
        # reach the user even when the answer is piped in.
        if [ -n "$foreign" ]; then
            local foreign_listing
            foreign_listing=$(_session_foreign_listing "$foreign") \
                || error "cs could not list the files in $session_dir; refusing to remove what it cannot list"
            printf '%bAlso deletes files cs did not create:%b\n%s\n' "$YELLOW" "$NC" "$foreign_listing" >&2
        fi
        confirm=n
        ! cs_confirm "Remove session '$session_name'?" || confirm=y
    fi
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        info "Cancelled"
        return 0
    fi
    _refuse_live_without_force "$session_name" "$force"

    # A group goes with its jobs closed, each as abandoned, and their claims
    # released: --force does both; without it, a job made while the confirm
    # waited still refuses. The jobs with no outcome come first either way,
    # so the claim of one closed meanwhile is still seen. Its consent file
    # goes once the session has. A claim placed on the session, or for a job
    # of it, while the confirm waited refuses, as one before it did; that
    # check holds the claims' mutex through the removal. A member is no
    # group, so no job of its own closes before it.
    local group_gone="" group_rc=0
    group_gone=$(_group_removed_by "$session_name") || group_rc=$?
    if [ -n "$force" ]; then
        _group_abandon_jobs "$session_name"
        _settle_group_held_jobs "$session_name" release
    else
        _refuse_group_with_open_jobs "$session_name"
    fi

    local drop_age_state=""
    _remove_hold_claims "$session_name"
    if [ -L "$session_dir" ]; then
        local exclude_note="" preserved=" (project directory preserved)"
        if [ ! -e "$session_dir" ] && perl -e 'exit((!stat($ARGV[0]) && $!{ENOENT}) ? 0 : 1)' -- "$session_dir"; then
            preserved=""
            exclude_note="Git exclude rules were not checked because the folder for $session_name is gone."
        else
            exclude_note=$(_subfolder_removal_report "$session_dir" "$session_name" 2>/dev/null) ||
                exclude_note="Git exclude rules were not listed because cs cannot read the checkout for $session_name."
        fi
        rm "$session_dir"
        _cs_unlock "$SESSIONS_ROOT/.checkouts/.mutex.lock"
        info "Removed session link: $session_name$preserved"
        [ -z "$exclude_note" ] || info "$exclude_note"
    else
        rm -rf "$session_dir"
        _cs_unlock "$SESSIONS_ROOT/.checkouts/.mutex.lock"
        info "Removed session: $session_name"
        # Gated on the name, not the branch taken: a base@task whose base is
        # gone falls through to the rm -rf above, and a feature session uses
        # its base's secrets (CS_SECRETS_SESSION), so the state is the base's.
        # A dotted name (a hand-made session older than the dot refusal) is
        # skipped as the picker's age_state_dir skips it.
        case "$session_name" in
            *@*|.*) ;;
            *) drop_age_state="true" ;;
        esac
    fi
    [ "$group_rc" != 0 ] || _group_forget "$group_gone"
    # The entry's name leaves the root, a link's as a folder's, so no group
    # keeps a member's yes under it for a later session of that name.
    _group_forget_member "$session_name" || consent_left="true"
    _spawn_discard_seeds "$session_name"
    if [ -n "$drop_age_state" ]; then
        _drop_session_age_state "$session_name" || age_state_left="true"
    fi
}

# Remove the age state cs-secrets keeps for a base session outside the
# session directory: ~/.cs-secrets/sessions/<name>/ (recipient pins and
# digests). Twin of age_state_dir in bin/cs-secrets and age_state_dir in
# tui/src/app.rs; the three change together. Prints one line naming the path
# when there was something to remove, nothing otherwise. A name that is not a
# single plain path component is refused before it becomes a path, so "" can
# never resolve to the sessions directory itself. Keychain and encrypted
# stored secrets are not touched. cs-secrets refuses an age command for a
# session the sessions root does not have, so only an `age add` or an export
# that passed that check before the removal can recreate this directory after
# it: their lock (.age.lock) lives inside it. That window is accepted (Alex
# 2026-10-11); a lock shared with the removal was weighed and declined, do not
# add one.
_drop_session_age_state() {  # name
    local name="$1" dir
    case "$name" in
        ''|.*|*/*|*@*)
            warn "Refusing to remove age state for an invalid base session name: '$name'"
            return 1 ;;
    esac
    dir="$HOME/.cs-secrets/sessions/$name"
    # Each parent must be a real directory cs can search: through a link the
    # rm -rf would land on a same-name directory elsewhere, and an unsearchable
    # parent makes a present state read as absent.
    local parent linked=false
    for parent in "$HOME/.cs-secrets" "$HOME/.cs-secrets/sessions"; do
        [ -L "$parent" ] && linked=true
        [ -e "$parent" ] || return 0
        if [ ! -d "$parent" ] || [ ! -x "$parent" ]; then
            warn "Could not check age state: $dir"
            return 1
        fi
    done
    if [ "$linked" = true ]; then
        # Reading through the link is harmless once every parent is known to
        # be searchable; only a state that is there is named as left behind.
        [ -e "$dir" ] || [ -L "$dir" ] || return 0
        warn "Left age state behind a linked ~/.cs-secrets: $dir"
        return 1
    fi
    [ -e "$dir" ] || [ -L "$dir" ] || return 0
    rm -rf "$dir" || { warn "Could not remove age state: $dir"; return 1; }
    info "Removed age state: $dir"
}

# Compact duration string from seconds: 45s, 12m, 3h, 2d. Arg: secs.
_humanize_secs() {  # secs
    local s="$1"
    case "$s" in ''|*[!0-9]*) echo "0s"; return 0;; esac
    if   [ "$s" -lt 60 ];    then echo "${s}s"
    elif [ "$s" -lt 3600 ];  then echo "$(( s / 60 ))m"
    elif [ "$s" -lt 86400 ]; then echo "$(( s / 3600 ))h"
    else echo "$(( s / 86400 ))d"
    fi
}

# List cs sessions whose process is currently alive on THIS machine.
cmd_live() {
    if [ ! -d "$SESSIONS_ROOT" ]; then
        echo "No other live cs sessions."
        return 0
    fi
    local now current others=0
    now="$(date +%s)"
    current="${CLAUDE_SESSION_NAME:-}"

    local dir name meta actor up agent status states spid
    states="$(agent_states)"
    while IFS= read -r -d '' dir; do
        is_session_dir "$dir" || continue
        meta="$dir/.cs"
        session_display_live "$meta" "$now" || continue
        name="$(basename "$dir")"
        actor="$(session_actor_slug "$dir")"
        up="$(_humanize_secs "$(session_uptime_secs "$meta" "$now")")"
        agent="$(agent_state_of "$states" "$name")"
        if [ "$name" = "$current" ]; then
            status="(this session)"
        else
            others=$(( others + 1 ))
            status="$(session_status "$dir")"
        fi
        # A session cs <name> --remote serves: the server is no conversation
        # Claude Code advertises, so the agent column says remote and the
        # status leads with the server's pid.
        if spid="$(_remote_server_pid "$meta" "$name")"; then
            agent="remote"
            status="remote-control PID $spid${status:+ · $status}"
        fi
        # The agent column stays padded when Claude Code advertises nothing, so
        # the objective still lines up on a host that keeps no session records.
        printf "${GREEN}●${NC} ${GOLD}%-18s${NC} ${COMMENT}%-10s %-5s %-7s${NC} %s\n" \
            "$name" "$actor" "$up" "$agent" "$status"
    done < <(find "$SESSIONS_ROOT" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -print0 | sort -z)

    if [ "$others" -eq 0 ]; then
        echo "No other live cs sessions."
    fi
}
