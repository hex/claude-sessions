# ABOUTME: Unattended runs: the run's files, what cs -spawn --unattended checks
# ABOUTME: before it stages one, and the brief grammar the run reads.

# An unattended run is a feature session, <base>@<task>, that works its brief
# to a verified done with nobody at the keyboard. It keeps two directories:
#   run/, at $SESSIONS_ROOT/.unattended/<name>/, outside the session: what
#   decides the run. Only cs and its hooks write there; they run outside the
#   sandbox, which keeps the run's shell out, and the guard refuses every
#   Write, Edit and NotebookEdit into it.
#     brief.md       the frozen brief, the seed's brief verbatim
#     settings.json  the guard's hook entries, the bypass consent, the switch
#                    that turns a skill's inline shell commands off and the
#                    sandbox block, whose filesystem.denyWrite, written at
#                    each start, lists the base repository's ref storage the
#                    run's shell must not write (_unattended_ref_denies)
#     state          running, verifying, done or parked
#     start-sha      HEAD when the run began
#     branch         the ref of the run's branch, the one the run's shell
#                    may write, recorded at the first start
#     gitdir, common the git folder of the run's worktree and that of its
#                    repository, recorded at the first start: a restart
#                    builds the deny list from these, not from the worktree
#                    (_unattended_check_git_folders)
#     tools          a count of the run's tool calls, kept by the guard
#     excluded       the programs Claude Code's settings let out of the
#                    sandbox, which the guard denies; written at each start
#     verify/prompt  the exact prompt Stop gives the verifier
#     verify/verdict its final answer, copied by the SubagentStop guard
#   notes/, under unattended/ in the folder cs_private_dir selects for
#   the session (.cs/private when present, otherwise .cs/local): model files
#   (decisions.md, parked.md, report.md and the deliver/ pages).
# /finish keeps notes/, facts.md and brief.md in the base's
# .cs/local/unattended/<task>/ (<task>@2/ and on) before it removes both
# (_unattended_keep_run).
#
# Beside the six feature sections (_require_feature_brief), a run reads four
# sections of its brief (cs_brief_section, cs_brief_items):
#   ## Done when          one item per non-blank line; the run ends when every
#                         item holds. At least one.
#   ## Tasks              one list item per base task the run works after its
#                         goal; each is queued as written.
#   ## Allowed commands   one list item per pattern the guard approves when
#                         Claude Code asks, and that a wh call must match,
#                         matched against the whole command: a * stands for
#                         text with no quote, $, backslash, ; & | < > ( ) or
#                         line break, and every other character for itself.
#                         A pattern that could admit a wh call holds none of
#                         ; & | < > ` $( or a line break.
#   ## Sandbox            one list item per host the run's shell may reach
#                         (example.com, *.example.com) or folder outside the
#                         worktree it may write (/path, ~/path).
#   ## Delivery           one list item per item of the run, <id>: <mode>:
#                         the goal by the id goal, each ## Tasks item by the
#                         text before its first colon; the mode is branch,
#                         analysis or options (_unattended_delivery_refusal).

# The run's own directory, run/, for session <name>.
_unattended_run_dir() {  # name
    printf '%s/.unattended/%s\n' "$SESSIONS_ROOT" "$1"
}

# Copy what an unattended run of session <name> leaves for a person into the
# base, before /finish or cs -rm removes the worktree <wt_dir> and the run folder:
# notes/ from where the run wrote it, the unattended/ folder of the worktree's
# content files (cs_private_dir: .cs/private when there is one, else
# .cs/local), and facts.md and brief.md from the run folder. The copy goes to
# <base_dir>/.cs/local/unattended/<task>/, or to <task>@2/, <task>@3/ and on
# when a kept run already holds that name: a task name never holds an @
# (validate_session_name), so no other run's kept copy is written over and no
# other task's folder is taken. The folder is made only inside the base's session
# (cs_mkdir_inside). A link may lead out of the session, so none is copied,
# nor anything that is neither a file nor a folder: each is named in
# _KEEP_REFUSED, one reason per line, its path as cs hands Claude a name
# (_unattended_keep_shown), since the run chose the names; the rest is
# copied. A copy that fails names the file the same way, with the tool's
# reason alone (_unattended_keep_failed). The run folder's kept file names
# the folder, so a retry after a removal that failed part-way keeps into it
# (_KEEP_REUSED) rather than at the next @<n>, the run's files as they are
# now in place of the copies that attempt kept.
# Leaves the folder it made in _RETIRE_KEPT and what it holds, as a phrase,
# in _KEEP_WHAT; both are empty when the session ran no unattended run or
# left nothing to keep, and then no folder is left made. False, with the
# error in _KEEP_ERROR and nothing left made, when a copy fails. Globals, as
# the retire reads them from its EXIT trap and after its locals are gone.
_unattended_keep_run() {  # name base_dir wt_dir
    local task="${1#*@}" wt="$3" files from notes run dir kept="" n=1 p f list err
    local notes_kept="" facts_kept="" brief_kept=""
    run=$(_unattended_run_dir "$1")
    _RETIRE_KEPT="" _KEEP_WHAT="" _KEEP_REFUSED="" _KEEP_ERROR="" _KEEP_MADE="" _KEEP_REUSED=""
    if ! files=$(cs_private_dir "$3/.cs"); then
        [ -e "$run" ] || [ -L "$run" ] || return 0
        _KEEP_ERROR="$(_unattended_keep_shown "$3/.cs/private") is not a folder, so cs cannot read the run's notes"
        return 1
    fi
    from="$files/unattended"
    notes="$from/notes"
    [ -e "$notes" ] || [ -L "$notes" ] || [ -e "$run" ] || [ -L "$run" ] || return 0
    for p in "$3/.cs" "$files" "$from" "$notes"; do
        if [ -L "$p" ]; then
            _unattended_keep_refuse "$p" "is a link"
            notes=""
            break
        fi
    done
    dir="$2/.cs/local/unattended"
    # The levels the keep makes, deepest first, for _unattended_keep_unmake.
    [ -d "$dir" ] && [ ! -L "$dir" ] || _KEEP_MADE="$dir"
    [ -d "$2/.cs/local" ] || [ -L "$2/.cs/local" ] || _KEEP_MADE="$dir
$2/.cs/local"
    _KEEP_ERROR=$(cs_mkdir_inside "$dir" 2>&1) || { _KEEP_MADE=""; return 1; }
    # A retry after a removal that failed part-way keeps into the folder an
    # earlier attempt kept, which run/kept names, so one run has one folder;
    # each file of the run replaces the copy that attempt kept of it, and
    # what else the folder holds stays.
    p=""
    [ ! -f "$run/kept" ] || [ -L "$run/kept" ] || IFS= read -r p < "$run/kept" || true
    case "$p" in
        "$task") ;;
        "$task"@*) case "${p#"$task"@}" in ''|*[!0-9]*) p="" ;; esac ;;
        *) p="" ;;
    esac
    if [ -n "$p" ] && [ -d "$dir/$p" ] && [ ! -L "$dir/$p" ]; then
        kept="$dir/$p"
        _KEEP_REUSED="$kept"
    else
        kept="$dir/$task"
        while [ -e "$kept" ] || [ -L "$kept" ]; do
            n=$((n + 1))
            kept="$dir/$task@$n"
        done
        if ! err=$(mkdir "$kept" 2>&1); then
            _unattended_keep_failed make "$kept" "$err"
            _unattended_keep_unmake ""
            return 1
        fi
    fi
    if [ -n "$notes" ] && [ -d "$notes" ]; then
        list=$(mktemp "${TMPDIR:-/tmp}/cs-keep.XXXXXX") \
            || { _KEEP_ERROR="could not make a temporary file to list $(_unattended_keep_shown "$notes")"; _unattended_keep_unmake "$kept"; return 1; }
        if [ -L "$kept/notes" ]; then
            _KEEP_ERROR="$(_unattended_keep_shown "$kept/notes") is a link"
        elif [ ! -d "$kept/notes" ] && ! err=$(mkdir "$kept/notes" 2>&1); then
            _unattended_keep_failed make "$kept/notes" "$err"
        elif ! err=$(find "$notes" -mindepth 1 -print0 2>&1 > "$list"); then
            _unattended_keep_failed list "$notes" "$err"
        fi
        if [ -n "$_KEEP_ERROR" ]; then
            rm -f "$list"
            _unattended_keep_unmake "$kept"
            return 1
        fi
        # find lists a folder before what it holds, and does not go into a
        # link to one.
        while IFS= read -r -d '' f; do
            p="$kept/notes/${f#"$notes"/}"
            # What an earlier attempt of this run kept at <p> is a folder
            # where the run has one, and a file, which the run's file
            # replaces, where it has a file; anything else stops the keep.
            if [ -L "$f" ]; then
                _unattended_keep_refuse "$f" "is a link"
            elif [ -d "$f" ]; then
                if [ -L "$p" ] || { [ -e "$p" ] && [ ! -d "$p" ]; }; then
                    _KEEP_ERROR="$(_unattended_keep_shown "$p") is not a folder"
                elif [ ! -d "$p" ] && ! err=$(mkdir "$p" 2>&1); then
                    _unattended_keep_failed make "$p" "$err"
                fi
            elif [ -f "$f" ]; then
                if [ -L "$p" ] || { [ -e "$p" ] && [ ! -f "$p" ]; }; then
                    _KEEP_ERROR="$(_unattended_keep_shown "$p") is not a file"
                elif ! _unattended_keep_copy "$f" "$p"; then
                    :
                fi
            else
                _unattended_keep_refuse "$f" "is neither a file nor a folder"
            fi
            if [ -n "$_KEEP_ERROR" ]; then
                rm -f "$list"
                _unattended_keep_unmake "$kept"
                return 1
            fi
        done < "$list"
        rm -f "$list"
        notes_kept="notes/"
    elif [ -n "$notes" ] && { [ -e "$notes" ] || [ -L "$notes" ]; }; then
        _unattended_keep_refuse "$notes" "is not a folder"
    fi
    if [ -L "$run" ]; then
        _unattended_keep_refuse "$run" "is a link"
    elif [ -d "$run" ]; then
        for f in facts.md brief.md; do
            if [ -L "$run/$f" ]; then
                _unattended_keep_refuse "$run/$f" "is a link"
            elif [ -f "$run/$f" ]; then
                if [ -L "$kept/$f" ] || { [ -e "$kept/$f" ] && [ ! -f "$kept/$f" ]; }; then
                    _KEEP_ERROR="$(_unattended_keep_shown "$kept/$f") is not a file"
                    _unattended_keep_unmake "$kept"
                    return 1
                fi
                _unattended_keep_copy "$run/$f" "$kept/$f" || { _unattended_keep_unmake "$kept"; return 1; }
                case "$f" in facts.md) facts_kept=$f ;; *) brief_kept=$f ;; esac
            elif [ -e "$run/$f" ]; then
                _unattended_keep_refuse "$run/$f" "is neither a file nor a folder"
            fi
        done
    fi
    set -- $notes_kept $facts_kept $brief_kept
    case $# in
        0) _unattended_keep_unmake "$kept"; return 0 ;;
        1) _KEEP_WHAT="$1 is" ;;
        2) _KEEP_WHAT="$1 and $2 are" ;;
        *) _KEEP_WHAT="$1, $2 and $3 are" ;;
    esac
    if [ -d "$run" ] && [ ! -L "$run" ] && ! _unattended_keep_record "$run/kept" "${kept##*/}"; then
        _KEEP_WHAT=""
        _unattended_keep_unmake "$kept"
        return 1
    fi
    _RETIRE_KEPT="$kept"
}

# Copy the file <src> to <dst> through a new file beside <dst>
# (_unattended_keep_new), renamed over it once whole, so a copy an earlier
# attempt kept at <dst> stays until this one replaces it, and stays when this
# one fails. The copy carries no file flag and no ACL (_unattended_keep_unlock):
# a locked copy could not be renamed into place, and would lock the base's
# folder against the user and cs -rm. False, with _KEEP_ERROR set and the new
# file removed, when it fails.
_unattended_keep_copy() {  # src dst
    local tmp err
    tmp=$(_unattended_keep_new "$2") || { _unattended_keep_failed copy "$1" "$tmp"; return 1; }
    if err=$({ cp -p "$1" "$tmp" && _unattended_keep_unlock "$tmp" && _unattended_keep_rename "$tmp" "$2"; } 2>&1); then
        return 0
    fi
    _unattended_keep_failed copy "$1" "$err"
    _unattended_keep_drop "$tmp"
    return 1
}

# Write <line> to <path> through a new file beside it (_unattended_keep_new),
# renamed over <path>: a link at <path>, to /dev/null or to a folder
# included, is replaced and never written through. False, with _KEEP_ERROR
# set and the new file removed, when it fails.
_unattended_keep_record() {  # path line
    local tmp err
    tmp=$(_unattended_keep_new "$1") || { _unattended_keep_failed "record the folder in" "$1" "$tmp"; return 1; }
    if err=$({ printf '%s\n' "$2" > "$tmp" && _unattended_keep_rename "$tmp" "$1"; } 2>&1); then
        return 0
    fi
    _unattended_keep_failed "record the folder in" "$1" "$err"
    _unattended_keep_drop "$tmp"
    return 1
}

# A new empty file in the folder of <path>, .cs-keep.<six characters>,
# made by mktemp with O_EXCL: a short name of its own, so a name near the
# 255-byte limit still keeps. Prints its path, or what mktemp said.
_unattended_keep_new() {  # path
    cs_mktemp_in "${1%/*}" .cs-keep.XXXXXX 2>&1
}

# Clear every file flag and the ACL of <path>, a file cs made, where find
# reads them (_unattended_lock_find). A volume without file flags refuses
# chflags with none set, so a chflags that fails fails this only when one of
# the locks uchg, uappnd, schg or sappnd stays set.
_unattended_keep_unlock() {  # path
    local finder err
    finder=$(_unattended_lock_find) || return 0
    if ! err=$(chflags 0 "$1" 2>&1) \
        && [ -n "$("$finder" "$1" -prune -flags +uchg,uappnd,schg,sappnd -print 2>&1)" ]; then
        printf '%s\n' "$err" >&2
        return 1
    fi
    [ -z "$("$finder" "$1" -prune -acl -print 2>&1)" ] || /bin/chmod -N "$1"
}

# Print the find that reads file flags and ACLs (BSD's -flags and -acl),
# which may stand behind a GNU find on PATH. False where chflags or such a
# find is missing, as on Linux, where the immutable attribute needs root and
# no ACL governs the deletion of a file.
_unattended_lock_find() {
    local finder
    command -v chflags >/dev/null 2>&1 || return 1
    for finder in find /usr/bin/find; do
        if "$finder" /dev/null -prune -flags -uchg -acl >/dev/null 2>&1; then
            printf '%s\n' "$finder"
            return 0
        fi
    done
    return 1
}

# Unlock what an unattended run left in notes/ of the worktree <wt_dir>, found
# as _unattended_keep_run finds it, for git worktree remove, which fails on a
# locked entry having deleted part of the worktree: clear the user flags uchg
# and uappnd and any ACL from each entry there that has one, an entry's own
# and never what a link leads to (chflags -h, chmod -h), then give the owner
# write access to each folder there that lacks it, which a locked folder
# refuses until it is unlocked. Run after the keep, which copies the notes as
# the run left them. Changes nothing when a level of the path is a link, which
# the keep refused, nor any flag or ACL where find reads none
# (_unattended_lock_find). False when find, chflags or chmod fails, which
# says why on stderr.
_unattended_notes_unlock() {  # wt_dir
    local files notes p finder
    files=$(cs_private_dir "$1/.cs") || return 0
    notes="$files/unattended/notes"
    for p in "$1/.cs" "$files" "$files/unattended" "$notes"; do
        [ ! -L "$p" ] || return 0
    done
    [ -d "$notes" ] || return 0
    if finder=$(_unattended_lock_find); then
        "$finder" "$notes" \( -flags -uchg -o -flags -uappnd \) -exec chflags -h nouchg,nouappnd {} + || return 1
        "$finder" "$notes" -acl -exec /bin/chmod -h -N {} + || return 1
    fi
    find "$notes" -type d ! -perm -200 -exec chmod u+w {} +
}

# Remove the new file <path> a copy or a record failed with, its flags and
# ACL cleared first; when it stays, add so to _KEEP_ERROR, the path as
# _unattended_keep_shown prints it.
_unattended_keep_drop() {  # path
    local err
    _unattended_keep_unlock "$1" >/dev/null 2>&1 || true
    err=$(rm -f "$1" 2>&1) && return 0
    _KEEP_ERROR="$_KEEP_ERROR; cs could not remove $(_unattended_keep_shown "$1"), the copy it was making: $(_unattended_keep_reason "$err")"
}

# rename(2) <from> over <to>, which replaces a link at <to> rather than
# following it, as mv does into a link to a folder. perl, which cs locks
# with, is the portable rename; its error is the system's words for the
# failure.
_unattended_keep_rename() {  # from to
    perl -e 'rename($ARGV[0], $ARGV[1]) or die "$!\n"' "$1" "$2"
}

# Add <path> <why> to _KEEP_REFUSED, the path as _unattended_keep_shown
# prints it.
_unattended_keep_refuse() {  # path why
    local nl=$'\n'
    _KEEP_REFUSED="${_KEEP_REFUSED:+$_KEEP_REFUSED$nl}$(_unattended_keep_shown "$1") $2"
}

# <path> as cs hands Claude a name the run chose: the kept folder, run
# folder or worktree it lies in as it is spelled, and the rest as a plain
# name (_cs_plain_name, cut at 160), so no name breaks a line or reads as a
# sentence. Reads the kept, run and wt of _unattended_keep_run.
_unattended_keep_shown() {  # path
    local top
    for top in "${kept:-}" "${run:-}" "${wt:-}"; do
        [ -n "$top" ] || continue
        if [ "$1" = "$top" ]; then
            printf '%s' "$top"
            return 0
        fi
        case "$1" in
            "$top"/*) printf '%s/%s' "$top" "$(_cs_plain_name "${1#"$top"/}" 160)"; return 0 ;;
        esac
    done
    _cs_plain_name "$1" 160
}

# Set _KEEP_ERROR to "could not <what> <path>: <reason>", the path as
# _unattended_keep_shown prints it. The reason is what follows the last ": "
# on the last line of <output>, the tool's own words for the error, and "it
# failed" when that holds anything but letters, blanks, commas, apostrophes,
# slashes and dashes: the tool's message carries the run's file name as it
# is, so none of the rest of it is kept.
_unattended_keep_failed() {  # what path output
    _KEEP_ERROR="could not $1 $(_unattended_keep_shown "$2"): $(_unattended_keep_reason "$3")"
}

# The tool's reason in <output>, as _unattended_keep_failed reads it.
_unattended_keep_reason() {  # output
    local nl=$'\n' reason
    reason="${1##*"$nl"}"
    reason="${reason##*: }"
    case "$reason" in
        ''|*[!A-Za-z\ ,\'/-]*) reason="it failed" ;;
    esac
    printf '%s' "$reason"
}

# Delete the folder <kept> _unattended_keep_run made, when one is given, and
# the unattended/ folder above it, and .cs/local above that, when the keep
# made them too (_KEEP_MADE, one per line, deepest first) and each is left
# empty; a folder another keep made or that holds anything else stays, and so
# does the folder an earlier attempt of the run kept (_KEEP_REUSED), whatever
# this one added to it.
_unattended_keep_unmake() {  # kept
    local made err msg
    # rm's own words name the run's files as they are, so only its reason
    # is kept, added to the keep's error, or printed when there is none.
    if [ -n "$1" ] && [ "$1" != "${_KEEP_REUSED:-}" ] && ! err=$(rm -rf "$1" 2>&1); then
        msg="cs could not delete $(_unattended_keep_shown "$1"): $(_unattended_keep_reason "$err")"
        if [ -n "${_KEEP_ERROR:-}" ]; then _KEEP_ERROR="$_KEEP_ERROR; $msg"; else warn "$msg"; fi
    fi
    while IFS= read -r made; do
        [ -z "$made" ] || rmdir "$made" 2>/dev/null || break
    done <<< "${_KEEP_MADE:-}"
}

# True when the worktree <wt_dir> and the run folder of session <name> still
# hold every file of the copy <kept> holds, byte for byte: then the copy is
# spare, and a retire that removed nothing drops it. False when one is
# missing or differs, or when the copy cannot be listed.
_unattended_kept_is_spare() {  # kept wt_dir name
    local files notes run list f status=0
    files=$(cs_private_dir "$2/.cs") || return 1
    notes="$files/unattended/notes"
    run=$(_unattended_run_dir "$3")
    list=$(mktemp "${TMPDIR:-/tmp}/cs-keep.XXXXXX") || return 1
    find "$1" -type f -print0 > "$list" 2>/dev/null || { rm -f "$list"; return 1; }
    while IFS= read -r -d '' f; do
        case "$f" in
            "$1/notes/"*) cmp -s "$f" "$notes/${f#"$1/notes/"}" || status=1 ;;
            *) cmp -s "$f" "$run/${f#"$1/"}" || status=1 ;;
        esac
    done < "$list"
    rm -f "$list"
    return "$status"
}

# Say which crash snapshots lose their pin when the worktree <wt_dir> is
# removed: one line per refs/worktree/cs/parked/<commit> a going unattended
# run's SessionStart wrote there (hooks/session-start.sh), naming the
# commit and giving the command that keeps the commit from git gc, run from
# <base_dir>: a branch cs-rescue/<the commit id's first 12 characters>.
# When the removal kept the run's notes with a parked.md, under
# <kept>/notes, the line names that file as the record of what the run
# parked: the restore and discard commands in it name the worktree and the
# pin, and run no more once both are gone. Called just before git
# removes the worktree, whose refs/worktree/ refs go with it. It stops
# nothing, and a ref whose last part is no commit id is not cs's pin and is
# not named.
_unattended_warn_parked_pins() {  # wt_dir, kept folder or "", base_dir
    local refs ref commit record
    refs=$(git -C "$1" for-each-ref --format='%(refname)' refs/worktree/cs/parked/ 2>/dev/null) || return 0
    [ -n "$refs" ] || return 0
    while IFS= read -r ref; do
        commit="${ref#refs/worktree/cs/parked/}"
        case "$commit" in ''|*[!0-9a-f]*) continue ;; esac
        record=""
        if [ -n "$2" ] && [ -f "$2/notes/parked.md" ]; then
            record=" $2/notes/parked.md records what the run parked; its commands name the removed worktree and no longer run."
        fi
        warn "Removing $1 removes the pin $ref of a crash snapshot an unattended run parked there (commit $commit).$record To keep that commit from git gc, run: git -C $(_sq "$3") branch cs-rescue/${commit:0:12} $commit"
    done <<< "$refs"
    return 0
}

# The state a run's run/state records, as the hooks read it (cs_run_state,
# which reads the file _unattended_run_dir names): running, verifying, done
# or parked; unreadable when the file is a link, no plain file, cannot be
# read or starts with any other word; nothing when there is no run or no
# state.
_unattended_state() {  # name
    cs_run_state "$1"
    printf '%s\n' "$CS_RUN_STATE"
}

# Whether the rails are on for session <name>: its run is running or
# verifying. An unreadable state reads as off, as the run's Stop hook reads it
# as parked.
_unattended_rails_on() {  # name
    case "$(_unattended_state "$1")" in
        running|verifying) return 0 ;;
    esac
    return 1
}

# The built-in tools an unattended run has, named to claude with --tools: the
# shell, behind the guard and the sandbox (Bash); reading and searching the
# repo (Read, Glob, Grep); writing it, behind the guard (Write, Edit,
# NotebookEdit); subagents, the verifier among them (Agent); skills, whose
# inline shell commands run/settings.json turns off (Skill); loading the tools
# Claude Code defers (ToolSearch); the task list the drain asks the run to
# mirror its queue into, in either form Claude Code offers (TaskCreate,
# TaskGet, TaskList, TaskUpdate, TodoWrite), and stopping a background task
# (TaskStop); and reading the docs the goal needs (WebFetch, WebSearch),
# which run outside the sandbox and whose URL could carry data out, a risk
# the design's threat model of a cooperative model accepts (its open
# question 2). Every tool that publishes, messages, schedules or starts
# remote work is left out.
UNATTENDED_TOOLS=(Bash Read Write Edit NotebookEdit Glob Grep Agent Skill ToolSearch
    TaskCreate TaskGet TaskList TaskUpdate TaskStop TodoWrite WebFetch WebSearch)

# The rails of session <name>'s run, added to _CS_CLAUDE_ARGS
# (_claude_launch_args), with Claude Code's Stop-block cap raised in the
# environment, while the rails are on. --tools names the run's built-in tools
# (UNATTENDED_TOOLS); Claude Code withholds every other built-in tool, one a
# later release adds included, and leaves MCP tools to --disallowedTools
# (read from the 2.1.332 bundle). A subagent's tools pass the same filter
# with the permission context it is given, which the live run measures.
# --tools and --disallowedTools each take every word up to the next option,
# so an option always follows them. --disallowedTools removes AskUserQuestion,
# which nobody is here to answer; Monitor, which runs a command through
# the sandbox decision Bash meets (the guard holds it to the Bash rules too);
# PowerShell, which runs a command under its own tool name, so the guard's
# Bash matcher never sees it, and is on off Windows wherever
# CLAUDE_CODE_USE_POWERSHELL_TOOL is set; and every MCP tool (mcp__*, which Claude Code matches as a glob over the
# tool name), as --strict-mcp-config leaves the tools built-in plugins such
# as easel serve. The policy goes to the main agent alone, through
# --append-system-prompt-file: a subagent's system prompt does not carry it
# (measured on 2.1.332, where --append-subagent-system-prompt-file left a
# background subagent's prompt as it was), so the guard and the sandbox hold
# subagents, and a denial's reroute tells them why. A rail file that is gone,
# or a guard that is not executable, stops the launch: claude would start in
# bypassPermissions with no guard.
_unattended_add_rails() {  # name
    local run state file
    _unattended_rails_on "$1" || return 0
    run=$(_unattended_run_dir "$1")
    state=$(_unattended_state "$1")
    for file in "$run/settings.json" "$HOOKS_DEPLOY_DIR/unattended-guard.sh" "$HOOKS_DEPLOY_DIR/unattended-policy.md"; do
        [ -f "$file" ] \
            || error "$1: the unattended run is $state, and its file $file is missing, so claude would start without the run's rails. Restore it, or write parked into $run/state to end the run, then reopen."
    done
    [ -x "$HOOKS_DEPLOY_DIR/unattended-guard.sh" ] \
        || error "$1: the unattended run is $state, and its guard $HOOKS_DEPLOY_DIR/unattended-guard.sh is not executable, so claude would start without the run's rails. Restore it, or write parked into $run/state to end the run, then reopen."
    _unattended_refuse_managed_preferences "$1" "$state"
    _unattended_write_excluded "$1" "$state"
    _unattended_check_git_folders "$1" "$state"
    _unattended_write_ref_denies "$1" "$state"
    _unattended_refuse_project_settings "$1" "$state"
    _unattended_refuse_env_switches "$1" "$state"
    _unattended_refuse_bin_switches "$1" "$state"
    _CS_CLAUDE_ARGS+=(--permission-mode bypassPermissions --settings "$run/settings.json" --strict-mcp-config
        --tools "${UNATTENDED_TOOLS[@]}"
        --disallowedTools AskUserQuestion Monitor PowerShell 'mcp__*' --append-system-prompt-file "$HOOKS_DEPLOY_DIR/unattended-policy.md")
    export CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=50
}

# The folder Claude Code reads the machine's managed settings from,
# managed-settings.json and the .json files of managed-settings.d (read from
# the 2.1.332 bundle); CS_CLAUDE_MANAGED_DIR names another, for the tests.
_unattended_managed_dir() {
    if [ -n "${CS_CLAUDE_MANAGED_DIR:-}" ]; then
        printf '%s\n' "$CS_CLAUDE_MANAGED_DIR"
    elif [ "$(uname -s)" = Darwin ]; then
        printf '%s\n' "/Library/Application Support/ClaudeCode"
    else
        printf '%s\n' /etc/claude-code
    fi
}

# The folder Claude Code reads managed preferences plists from (read from
# the 2.1.332 bundle), on the Mac; nothing elsewhere.
# CS_CLAUDE_MANAGED_PREFS_DIR names another, for the tests.
_unattended_managed_prefs_dir() {
    if [ -n "${CS_CLAUDE_MANAGED_PREFS_DIR:-}" ]; then
        printf '%s\n' "$CS_CLAUDE_MANAGED_PREFS_DIR"
    elif [ "$(uname -s)" = Darwin ]; then
        printf '%s\n' "/Library/Managed Preferences"
    fi
}

# Stop the launch of session <name>'s run, whose state is <state>, while a
# managed preferences plist for Claude Code is there, the user's or the
# device's: Claude Code joins it to the managed tier, and cs cannot read its
# sandbox settings, so it cannot tell whether they keep the run's sandbox.
_unattended_refuse_managed_preferences() {  # name, state
    local dir file
    dir=$(_unattended_managed_prefs_dir)
    [ -n "$dir" ] || return 0
    for file in "$dir/$(id -un 2>/dev/null)/com.anthropic.claudecode.plist" "$dir/com.anthropic.claudecode.plist"; do
        if [ -e "$file" ] || [ -L "$file" ]; then
            error "$1: the unattended run is $2, and Claude Code reads managed settings from $file, whose sandbox settings cs cannot read, so cs cannot tell whether they keep the run's sandbox. Remove it, or run the task attended, then reopen."
        fi
    done
}

# The name Claude Code gives this platform in sandbox.enabledPlatforms (read
# from the 2.1.332 bundle): macos, linux, or wsl on Linux under WSL.
_unattended_claude_platform() {
    case "$(uname -s)" in
        Darwin) printf 'macos\n' ;;
        Linux)
            if [ -n "${WSL_DISTRO_NAME:-}${WSL_INTEROP:-}" ] || uname -r | grep -qi -e microsoft -e wsl; then
                printf 'wsl\n'
            else
                printf 'linux\n'
            fi ;;
        *) printf 'unknown\n' ;;
    esac
}

# The variables of Claude Code's environment that undo the run's rails when
# 1, true, yes or on in any case, blanks around it ignored, as Claude Code
# reads them (_unattended_refuse_switch says what each does).
UNATTENDED_REFUSED_VARIABLES=(CLAUDE_CODE_SAFE_MODE CLAUDE_CODE_SIMPLE CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)

# The hosts run/settings.json's sandbox denies first: the run never pushes.
UNATTENDED_DENIED_HOSTS='["github.com", "*.github.com"]'

# jq definitions for _unattended_deny_joined_hosts: a host or pattern as
# Claude Code's sandbox matches it (read from the 2.1.332 bundle), in lower
# case, without a :<port>, as a pattern with a port covers its host at that
# port, and without trailing dots, as a deniedDomains host written with them
# denies the host without; whether host pattern $pattern covers $host so
# read (the host itself, * for every host, *.<domain> for each host under
# <domain>); and the rules of $joined as objects.
UNATTENDED_HOST_RULES='
    def host_key:
        (if test("^[^:]*:[1-9][0-9]{0,4}$") and ((split(":")[1] | tonumber) <= 65535)
         then split(":")[0] else . end)
        | ascii_downcase
        | sub("\\.+$"; "") as $bare
        | if $bare == "" or ($bare | endswith("*")) then . else $bare end;
    def covers($pattern; $host):
        ($pattern | host_key) as $p | ($host | host_key) as $h
        | $p == $h or $p == "*"
          or (($p | startswith("*.")) and ($h | endswith($p[1:])));
    def joined:
        [$joined | split("\n")[] | select(length > 0) | split("\t")
         | {host: .[0], rule: .[1], file: .[2], label: .[3]}];
'

# Stop the open of session <name>'s run, whose state is <state>, over
# Claude Code's switch <switch>, a variable or an option of its command
# line, which <where> says where it is set and <fix> how to take it off. Read
# from the 2.1.332 bundle: safe mode (CLAUDE_CODE_SAFE_MODE, --safe-mode)
# keeps the managed hooks alone and bare mode (CLAUDE_CODE_SIMPLE, --bare)
# runs none, so either drops the guard; CLAUDE_CODE_SUBPROCESS_ENV_SCRUB
# forces the permission mode to default.
_unattended_refuse_switch() {  # name, state, switch, where, fix
    local effect
    case "$3" in
        CLAUDE_CODE_SAFE_MODE|--safe-mode)
            effect="turns on Claude Code's safe mode and drops the run's hooks, and with them the guard that holds its commands and writes" ;;
        CLAUDE_CODE_SIMPLE|--bare)
            effect="turns on Claude Code's bare mode and drops the run's hooks, and with them the guard that holds its commands and writes" ;;
        CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)
            effect="forces Claude Code's permission mode to default and so turns off the bypassPermissions mode the run needs to work with nobody there" ;;
        *) error "cs refuses no Claude Code switch named $3" ;;
    esac
    error "$1: the unattended run is $2, and $4, which $effect. $5, then reopen."
}

# Stop the open of session <name>'s run, whose state is <state>, where the
# settings file <file>, of the kind <label> names, sets one of
# UNATTENDED_REFUSED_VARIABLES on in its env block, which Claude Code copies
# into its environment. A project or local file's env block is filtered by
# a list cs does not read, so it is refused all the same.
_unattended_refuse_settings_switches() {  # name, state, file, label
    local key
    key=$(jq -r -s --arg names "${UNATTENDED_REFUSED_VARIABLES[*]}" '(.[0] // {}).env as $env
        | if ($env | type) != "object" then empty
          else first($names | splits(" ")
              | select(. as $key | $env[$key]
                  | (. != null)
                      and ((tostring | ascii_downcase | gsub("^\\s+|\\s+$"; "")) as $value
                          | any(("1", "true", "yes", "on"); . == $value))))
          end' "$3" 2>/dev/null) || key=""
    [ -z "$key" ] || _unattended_refuse_switch "$1" "$2" "$key" "Claude Code's $4 $3 sets env.$key" "Remove it"
}

# Stop the open of session <name>'s run, whose state is <state>, where the
# environment claude starts in, cs's own, sets one of
# UNATTENDED_REFUSED_VARIABLES on.
_unattended_refuse_env_switches() {  # name, state
    local var value
    for var in "${UNATTENDED_REFUSED_VARIABLES[@]}"; do
        value=$(printf '%s' "${!var:-}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        case "$value" in
            1|true|yes|on) _unattended_refuse_switch "$1" "$2" "$var" "$var is set in the environment claude starts in" "Unset it" ;;
        esac
    done
}

# Stop the open of session <name>'s run, whose state is <state>, where
# CLAUDE_CODE_BIN carries --bare or --safe-mode among its words: every
# launch site puts its words, split as _claude_bin_word splits them, first
# on claude's command line, where Claude Code reads either ahead of a --.
# A -- among them may belong to a program that runs claude (op run --),
# which cs cannot tell, so every word counts.
_unattended_refuse_bin_switches() {  # name, state
    local name="$1" state="$2" word glob_was_off=""
    case $- in *f*) glob_was_off=1 ;; esac
    set -f
    # shellcheck disable=SC2086
    set -- $CLAUDE_CODE_BIN
    [ -n "$glob_was_off" ] || set +f
    for word in "$@"; do
        case "$word" in
            --add-dir|--add-dir=*|--settings|--settings=*|--setting-sources|--setting-sources=*)
                if [ "$state" = fenced ]; then
                    _unattended_refuse_switch "$name" "$state" "${word%%=*}" "CLAUDE_CODE_BIN carries ${word%%=*}" "Remove it"
                fi ;;
            --bare|--safe-mode) _unattended_refuse_switch "$name" "$state" "$word" "CLAUDE_CODE_BIN carries $word" "Remove it" ;;
        esac
    done
}

# Stop the open of session <name>'s run, whose state is <state>, where a
# project or local settings file Claude Code reads for the run's worktree
# sets permissions.disableBypassPermissionsMode to disable: Claude Code reads
# that key from its merged settings, those two tiers included, and so turns
# off the bypassPermissions mode the run starts in. The project file is the
# worktree's .claude/settings.json; the local one is .claude/settings.local.json
# in the worktree or at the repository's root (the base checkout), where
# Claude Code keeps a worktree's local settings, so both are read. A file
# that is not one JSON object stops the open too: cs could not tell. The
# sandbox keys the user tier is refused for are none of these tiers'
# business: with allowUnsandboxedCommands false Claude Code drops their
# sandbox network, write and excluded-command lists and reads the rest from
# the managed, --settings and user tiers alone, and the --settings file's
# disableAllHooks false outranks theirs (read from the 2.1.332 bundle). A
# local file's permissions.additionalDirectories and Edit allow rules are
# write roots of the sandbox unless git tracks the file, so either stops the
# open, and the project file's do too (_unattended_weakening_key). The
# repository's root is the folder above the git folder run/common records
# (_unattended_check_git_folders), not one the worktree names.
_unattended_refuse_project_settings() {  # name, state
    local wt="$SESSIONS_ROOT/$1" common="" root file label key
    IFS= read -r common < "$(_unattended_run_dir "$1")/common" || true
    if [ -z "$common" ] || ! root=$(cd -- "$common/.." 2>/dev/null && pwd -P); then
        error "$1: the unattended run is $2, and cs could not find the repository root of $wt, where Claude Code may keep the worktree's local settings, so cs cannot tell whether they turn off the bypassPermissions mode the run needs. Fix the checkout, then reopen."
    fi
    for file in "$wt/.claude/settings.json" "$wt/.claude/settings.local.json" "$root/.claude/settings.local.json"; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        label="local settings file"
        [ "${file##*/}" != settings.json ] || label="project settings file"
        jq -e -s 'length <= 1 and all(.[]; type == "object")' "$file" > /dev/null 2>&1 \
            || error "$1: the unattended run is $2, and Claude Code's $label $file is not JSON cs can read, so cs cannot tell whether it turns off the bypassPermissions mode the run needs. Fix the file, then reopen."
        if jq -e -s '(.[0] // {}).permissions.disableBypassPermissionsMode == "disable"' "$file" > /dev/null 2>&1; then
            error "$1: the unattended run is $2, and Claude Code's $label $file sets permissions.disableBypassPermissionsMode to disable, which turns off the bypassPermissions mode the run needs to work with nobody there. Remove it, or run the task attended, then reopen."
        fi
        _unattended_refuse_settings_switches "$1" "$2" "$file" "$label"
        key=$(_unattended_weakening_key "$file" project) \
            || error "$1: the unattended run is $2, and Claude Code's $label $file holds permission settings cs cannot read, so cs cannot tell whether they weaken the run's sandbox. Fix the file, then reopen."
        if [ -n "$key" ]; then
            error "$1: the unattended run is $2, and Claude Code's $label $file sets $key, which Claude Code applies beside the run's settings and so weakens its sandbox. Remove it, then reopen."
        fi
    done
}

# Write run/excluded for session <name>'s run, whose state is <state>: one
# line per command Claude Code lets out of the sandbox, sorted, once each,
# wh left out, as the guard has its own rule for it. With the sandbox on and
# allowUnsandboxedCommands false, as run/settings.json sets them,
# sandbox.excludedCommands counts from the managed settings, the --settings
# file and the user's settings (read from the 2.1.332 bundle, not measured);
# cs puts only wh * in the --settings file, so it reads the other two, the
# user's in the config folder claude starts on. A line is
#   <kind> <program> <file>
# the kind exact for an entry of one word with no *, which Claude Code
# matches only as the whole command once it strips assignments and
# wrappers, and prefix for any other, which the guard reads as letting out
# every command holding the program (an entry of more words with no * lets
# out only that whole command, which holds it); the program, the entry's first word without a trailing :* (the
# permission-rule prefix form) or its directory; and the settings file it
# came from. A program that comes with one kind from two files keeps the
# first file's line. A missing file adds nothing. A file that is not JSON,
# whose excludedCommands is not a list of strings, or with an entry whose
# program is empty or holds a * or a control character, stops the launch:
# cs could not tell which commands leave the sandbox. So does a managed file
# that sets sandbox.allowUnsandboxedCommands to true, which overrides the
# false of the --settings file (the user's own is overridden by it) and lets
# a command that asks for dangerouslyDisableSandbox leave the sandbox; a
# managed file that sets sandbox.enabled to false, which overrides the
# --settings file's true; one that sets sandbox.failIfUnavailable to false,
# which overrides its true and lets claude start unsandboxed where the
# sandbox cannot run; and a managed file whose sandbox.enabledPlatforms is not a list naming this
# platform. Claude Code reads that key from the managed tier alone, so
# neither the --settings file nor the user's can set it, and turns the
# sandbox off on a platform it leaves out, failIfUnavailable notwithstanding
# (read from the 2.1.332 bundle). Where several managed files are merged, a
# lower one that leaves the platform out loses only its own sandbox block;
# cs refuses it all the same, the conservative reading. The server-managed
# remote-settings.json in the config folder joins the managed tier, so it
# is read as the managed files are. A managed file that turns the run's
# hooks off stops the launch too, as the guard runs from those hooks: one
# that sets disableAllHooks or allowManagedHooksOnly to true, or
# strictPluginOnlyCustomization to true or to a list naming hooks, each of
# which Claude Code reads from the managed tier and which leaves the
# --settings file's hooks out (read from the 2.1.332 bundle). A settings
# file that sets a key that
# weakens the run's sandbox past run/settings.json
# (_unattended_weakening_key) stops the launch too, naming the key, and so
# does one that sets permissions.disableBypassPermissionsMode to disable,
# which turns off the bypassPermissions mode the run starts in. The hosts of
# each file's WebFetch(domain:) allow rules go to _unattended_deny_joined_hosts.
# Written at each start, so the list follows the settings claude starts
# with.
_unattended_write_excluded() {  # name, state
    local run managed user file got entries="" platform tier key label joined=""
    run=$(_unattended_run_dir "$1")
    managed=$(_unattended_managed_dir)
    user="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
    platform=$(_unattended_claude_platform)
    # 2.1.346 names a hybrid cache but its strings do not establish another
    # excludedCommands file. Keep the union even under managed-only policy:
    # an extra denial is safer than omitting a trusted setting.
    for file in "$user" "$managed/managed-settings.json" \
        "$managed/managed-settings.d/"*.json "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/remote-settings.json"; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        got=$(jq -r -s --arg file "$file" '
            if length > 1 or any(.[]; type != "object") then error("not one settings object") else . end
            | (.[0] // {}).sandbox
            | if . == null then empty
              elif type != "object" then error("sandbox is not an object")
              else .excludedCommands end
            | if . == null then empty
              elif type == "array" and all(.[]; type == "string") then .[]
              else error("excludedCommands is not a list of strings") end
            | [splits("\\s+") | select(length > 0)] | select(length > 0)
            | (if length == 1 and (.[0] | contains("*") | not) then "exact" else "prefix" end) as $kind
            | .[0] | sub(":\\*$"; "") | (split("/") | last) // ""
            | if . == "" or test("[*[:cntrl:]]") then error("an entry with no plain program") else . end
            | select(ascii_downcase != "wh")
            | "\($kind) \(.) \($file)"' "$file" 2>/dev/null) \
            || error "$1: the unattended run is $2, and Claude Code's settings file $file is not JSON cs can read, or its sandbox.excludedCommands is not a list of strings that each start with a program, so cs cannot tell which commands leave the run's sandbox. Fix the file, then reopen."
        if [ "$file" != "$user" ] \
            && jq -e -s '(.[0] // {}).sandbox.allowUnsandboxedCommands == true' "$file" > /dev/null 2>&1; then
            error "$1: the unattended run is $2, and Claude Code's managed settings file $file sets sandbox.allowUnsandboxedCommands to true, which overrides the run's settings and lets a command leave the sandbox. Remove it, then reopen."
        fi
        if [ "$file" != "$user" ] \
            && jq -e -s '(.[0] // {}).sandbox.enabled == false' "$file" > /dev/null 2>&1; then
            error "$1: the unattended run is $2, and Claude Code's managed settings file $file sets sandbox.enabled to false, which overrides the run's settings and turns the sandbox off. Remove it, then reopen."
        fi
        if [ "$file" != "$user" ] \
            && jq -e -s '(.[0] // {}).sandbox.failIfUnavailable == false' "$file" > /dev/null 2>&1; then
            error "$1: the unattended run is $2, and Claude Code's managed settings file $file sets sandbox.failIfUnavailable to false, which overrides the run's settings and lets claude start without the sandbox where it cannot run. Remove it, then reopen."
        fi
        if [ "$file" != "$user" ] \
            && ! jq -e -s --arg platform "$platform" '(.[0] // {}).sandbox.enabledPlatforms
                | . == null or (type == "array" and any(.[]; . == $platform))' "$file" > /dev/null 2>&1; then
            error "$1: the unattended run is $2, and Claude Code's managed settings file $file sets sandbox.enabledPlatforms without $platform, which turns the sandbox off on this machine whatever the run's settings say. Remove it, then reopen."
        fi
        key=""
        [ "$file" = "$user" ] || key=$(jq -r -s '(.[0] // {}) as $settings
            | if $settings.disableAllHooks == true then "disableAllHooks to true"
              elif $settings.allowManagedHooksOnly == true then "allowManagedHooksOnly to true"
              elif $settings.strictPluginOnlyCustomization == true then "strictPluginOnlyCustomization to true"
              elif ($settings.strictPluginOnlyCustomization | type) == "array"
                  and any($settings.strictPluginOnlyCustomization[]; . == "hooks")
              then "strictPluginOnlyCustomization to a list naming hooks"
              else empty end' "$file" 2>/dev/null)
        if [ -n "$key" ]; then
            error "$1: the unattended run is $2, and Claude Code's managed settings file $file sets $key, which overrides the run's settings and drops the run's hooks, and with them the guard that holds its commands and writes. Remove it, then reopen."
        fi
        tier=managed label="managed settings file"
        [ "$file" != "$user" ] || tier=user label="settings file"
        if jq -e -s '(.[0] // {}).permissions.disableBypassPermissionsMode == "disable"' "$file" > /dev/null 2>&1; then
            error "$1: the unattended run is $2, and Claude Code's $label $file sets permissions.disableBypassPermissionsMode to disable, which turns off the bypassPermissions mode the run needs to work with nobody there. Remove it, or run the task attended, then reopen."
        fi
        _unattended_refuse_settings_switches "$1" "$2" "$file" "$label"
        key=$(_unattended_weakening_key "$file" "$tier") \
            || error "$1: the unattended run is $2, and Claude Code's settings file $file holds sandbox settings cs cannot read, so cs cannot tell whether they weaken the run's sandbox. Fix the file, then reopen."
        if [ -n "$key" ] && [ "$tier" = managed ]; then
            error "$1: the unattended run is $2, and Claude Code's managed settings file $file sets $key, which overrides the run's settings and weakens its sandbox. Remove it, then reopen."
        elif [ -n "$key" ]; then
            error "$1: the unattended run is $2, and Claude Code's settings file $file sets $key, which Claude Code applies beside the run's settings and so weakens its sandbox. Remove it, then reopen."
        fi
        joined="$joined$(jq -r -s --arg file "$file" --arg label "$label" '((.[0] // {}).permissions.allow // []) | .[] | strings
            | . as $rule | capture("^\\s*WebFetch\\s*\\(\\s*domain:(?<host>[^)]*[^)\\s])\\s*\\)\\s*$")
            | "\(.host)\t\($rule)\t\($file)\t\($label)"' "$file" 2>/dev/null)
" || error "$1: the unattended run is $2, and cs could not read the WebFetch rules of Claude Code's $label $file, so it cannot tell which hosts they join to the run's sandbox. Fix the file, then reopen."
        entries="$entries$got
"
    done
    _unattended_deny_joined_hosts "$1" "$2" "$joined"
    entries=$(printf '%s' "$entries" | awk 'NF && !seen[$1 " " $2]++' | env LC_ALL=C sort)
    cs_write_atomic "$run/excluded" printf '%s' "${entries:+$entries
}" \
        || error "$1: could not write $run/excluded, the commands the run's guard keeps in the sandbox, so its guard would deny every command. Fix it, then reopen."
}

# Write into run/settings.json's sandbox.network.deniedDomains, after
# UNATTENDED_DENIED_HOSTS, the hosts of the WebFetch(domain:<host>) allow
# rules <joined> lists, one "<host>\t<rule>\t<file>\t<label>" line each,
# from the user's settings and the managed tier. Claude Code joins those
# hosts to the sandbox's under strictAllowlist and blocks the hosts of
# deniedDomains whatever the allowed list says, a list the WebFetch tool
# does not read (read from the 2.1.332 bundle), so the run's commands stay
# off them while the WebFetch tool reaches them. A host the brief's own
# hosts cover is left out; a rule whose host covers one of the brief's stops
# the open of session <name>'s run, whose state is <state>, as denying it
# would deny the brief's host, and so does a rule for every host (*, at
# any port too), as cs
# does not rely on Claude Code reading * in deniedDomains as every host. Written at each start, so the list follows
# the settings claude starts with.
_unattended_deny_joined_hosts() {  # name, state, joined
    local settings conflict label file rule host
    settings="$(_unattended_run_dir "$1")/settings.json"
    conflict=$(jq -r --arg joined "$3" "$UNATTENDED_HOST_RULES"'
        .sandbox.network.allowedDomains as $brief
        | first(joined[] | . as $r
            | (if ($r.host | host_key) == "*" then "*" else first($brief[] | select(covers($r.host; .))) end) as $host
            | select($host == "*" or (any($brief[]; covers(.; $r.host)) | not))
            | "\($r.label)\t\($r.file)\t\($r.rule)\t\($host)")' "$settings") \
        || error "$1: the unattended run is $2, and cs could not read its settings $settings to deny the hosts Claude Code's settings join to its sandbox. Restore it, or write parked into $(_unattended_run_dir "$1")/state to end the run, then reopen."
    if [ -n "$conflict" ]; then
        IFS=$'\t' read -r label file rule host <<< "$conflict"
        if [ "$host" = "*" ]; then
            error "$1: the unattended run is $2, and Claude Code's $label $file sets permissions.allow to a list holding $rule, which joins every host to the run's sandbox hosts, so cs cannot deny it without denying the brief's hosts. Remove it, then reopen."
        fi
        error "$1: the unattended run is $2, and Claude Code's $label $file sets permissions.allow to a list holding $rule, which joins the run's sandbox hosts and covers $host, a host of the run's brief, so cs cannot deny it without denying that host. Remove it, then reopen."
    fi
    cs_write_atomic "$settings" jq --arg joined "$3" --argjson github "$UNATTENDED_DENIED_HOSTS" "$UNATTENDED_HOST_RULES"'
        .sandbox.network.allowedDomains as $brief
        | .sandbox.network.deniedDomains = $github
            + ([joined[].host | select(. as $h | any($brief[]; covers(.; $h)) | not)] | unique)' "$settings" \
        || error "$1: could not write $settings, the run's settings, with the hosts Claude Code's settings join to its sandbox. Fix it, then reopen."
}

# The characters of a Claude Code glob set, [..], that match each printable
# ASCII character but / and each of <chars>, as ranges. Claude Code copies a
# set into the Seatbelt regex as written, with . ^ $ + { } ( ) | and \
# escaped (2.1.337 bundle), and a set has no negation, so the characters
# left out are left out of its ranges. Seatbelt lower-cases the name it
# matches and the two ends of each range, and swaps ends that are then out
# of order: [0-np-~] matched neither o nor O, [@-Q] matched _ too, and
# [S-`] matched ` and a to s. So <chars> holds no capital letter and no
# range starts or ends at one; a letter left out is left out in both cases.
# A range never starts or ends at -, which Seatbelt reads otherwise
# ([!--0-~] matched . and not z): a - the set keeps goes last, where it
# stands for itself (measured with sandbox-exec, macOS 27).
_unattended_glob_set_but() {  # chars
    local all='!"#$%&'"'"'()*+,-./0123456789:;<=>?@[\]^_`abcdefghijklmnopqrstuvwxyz{|}~'
    local i c start="" end="" set="" dash=""
    for ((i = 0; i <= ${#all}; i++)); do
        c="${all:i:1}"
        if [ -n "$c" ] && [ "$c" != / ]; then
            case "$1" in
                *"$c"*) ;;
                *) [ -n "$start" ] || start="$c"
                   end="$c"
                   continue ;;
            esac
        fi
        [ -n "$start" ] || continue
        if [ "$start" = - ] && [ "$end" = - ]; then
            dash=-
        else
            [ "$start" != - ] || { dash=-; start=.; }
            [ "$end" != - ] || { dash=-; end=,; }
            if [ "$start" = "$end" ]; then set="$set$start"; else set="$set$start-$end"; fi
        fi
        start=""
    done
    printf '%s%s' "$set" "$dash"
}

# The deny entries, relative to the base's common folder, that cover every
# name in its folder <dir> (empty for the common folder itself, else ending
# in /) but each of <names> and what lies below them, for macOS, where the
# sandbox has no rule for "every name but these": at each point where a
# name parts from the names kept, a glob of the characters that part there
# (_unattended_glob_set_but), and each shorter start of a kept name by name
# (refs/h, refs/he, refs/hea and refs/head for heads). Together they cover
# a name that parts from each kept one at a printable ASCII character; one
# that parts at a character outside ASCII stays writable, as a set reaching
# past ASCII matched nothing in Seatbelt (measured with sandbox-exec, macOS
# 27), and so does one that parts at a space. git reads neither. The names
# are kept in lower case, as Seatbelt matches them.
_unattended_all_but() {  # dir, names...
    local dir="$1" lower name
    local -a folded=()
    shift
    lower=$(printf '%s\n' "$@" | env LC_ALL=C tr 'A-Z' 'a-z') || return 1
    while IFS= read -r name; do folded+=("$name"); done <<< "$lower"
    _unattended_all_but_from "$dir" "" "${folded[@]}"
}

# _unattended_all_but for the names among <names>, each starting with
# <prefix>, past <prefix>.
_unattended_all_but_from() {  # dir, prefix, names...
    local dir="$1" prefix="$2" name next chars="" kept="" i c
    local -a longer
    shift 2
    for name in "$@"; do
        if [ "$name" = "$prefix" ]; then
            kept=1
            continue
        fi
        next="${name:${#prefix}:1}"
        case "$chars" in *"$next"*) ;; *) chars="$chars$next" ;; esac
    done
    [ -n "$kept" ] || [ -z "$prefix" ] || printf '%s\n' "$dir$prefix"
    printf '%s[%s]*\n' "$dir$prefix" "$(_unattended_glob_set_but "$chars")"
    for ((i = 0; i < ${#chars}; i++)); do
        c="${chars:i:1}"
        longer=()
        for name in "$@"; do
            case "$name" in "$prefix$c"*) longer+=("$name") ;; esac
        done
        _unattended_all_but_from "$dir" "$prefix$c" "${longer[@]}"
    done
}

# Each name in the folder <dir> of the common folder <common> (empty for the
# common folder itself, else ending in /) that exists, a name starting with
# a dot included, but each of <names>, as a path relative to <common>, one
# per line: away from macOS, where Claude Code skips a glob, the names
# _unattended_all_but covers there.
_unattended_existing_but() {  # common, dir, names...
    local common="$1" dir="$2" path name keep
    shift 2
    for path in "$common/$dir"* "$common/$dir".[!.]* "$common/$dir"..?*; do
        [ -e "$path" ] || [ -L "$path" ] || continue
        name="${path##*/}"
        for keep in "$@"; do
            [ "$name" != "$keep" ] || continue 2
        done
        printf '%s%s\n' "$dir" "$name"
    done
}

# The paths of the base repository's git folder the run's shell must not
# write, one per line, for the repository whose git folder is <common>, the
# run's worktree having its own at <own git folder> and its branch at <own
# ref> (refs/heads/...), each as the run's first start recorded it. A commit
# in a linked worktree writes the base's .git, so Claude Code makes that
# folder a write root of the run's sandbox and write-protects only its
# hooks, its config and the other worktrees' folders there (read from the
# 2.1.337 bundle); a git command, a script or a plain write could otherwise
# move main or have git in the base run code. So every entry of the folder
# the run does not need is denied, as the spec's table lists them entry by
# entry from git's own layout (docs/superpowers/specs/
# 2026-11-25-unattended-runs-design.md, "The base's git folder, entry by
# entry"): every top-level name but objects/, refs/, logs/, worktrees/ and
# packed-refs.lock (the base checkout's HEAD, index and pseudo-refs, among
# them MERGE_HEAD, which the base's next commit takes as a parent; its
# sequencer and rebase state; rr-cache/, whose resolutions git rerere
# applies to the base's next merge, a merge in the run then recording none
# and git printing an error saying so; info/, whose grafts rewrite history
# as refs/replace does; config, config.worktree, commondir and hooks, which
# git outside the sandbox runs code from; packed-refs; and modules/, the
# git folders of the base's submodules, as the run's own submodules live
# under its own folder), and in a base that is shallow at the start shallow
# and its lock stay writable too: a deepening fetch (--deepen, --unshallow),
# prune and repack in its worktree rewrite them (measured with sandbox-exec); in logs/ every
# name but refs/; under refs/ and logs/refs/ every namespace but heads; each
# branch but <own ref>, at the first part of its name where it parts from
# <own ref> (refs/heads/feature for feature/x and every name below it), with
# its reflog and, for a branch named whole, its lock; objects/info/ and the
# multi-pack index, which git trusts when it reads them; and the folder of
# each other worktree under worktrees/ that exists at the start (its
# commondir and pseudo-refs steer git there; a worktree made later stays
# writable until the next start lists it, as the worktree Claude Code makes
# for a subagent started with isolation "worktree" commits there from the
# run's sandbox). Each lock denied makes git fail there, naming the ref, and
# leaves no lock behind (measured with git 2.54 in Claude Code 2.1.337's
# sandbox). packed-refs.lock stays writable: git takes it for every ref
# update, the run's own commits included, and a rebase it is refused stops
# halfway. lfs/ stays writable: git-lfs writes the object of an LFS-tracked
# file and its temporary files there as the run adds one. A name that is not
# a ref yet stays writable: Claude Code makes
# the branch of a subagent started with isolation "worktree", which commits
# there from the run's sandbox. The run's worktree keeps its own pseudo-refs
# and refs/worktree, refs/bisect and refs/rewritten in its own folder under
# worktrees/, which stays writable. On macOS a path that does not exist yet
# is denied too, as Seatbelt refuses its creation, and a folder's other
# names are denied as globs (_unattended_all_but); anywhere else only a path
# that exists is listed: Claude Code's Linux sandbox blocks a missing path
# by mounting a placeholder there (2.1.337 bundle), which could leave an
# empty lock or ref file in the base that git would then trip on, so on
# Linux a branch that only packed-refs holds, a namespace no ref has made
# yet, and each name the list denies while git has not made it stay
# writable; Claude Code skips a glob there, so each name that exists is
# listed by name (_unattended_existing_but). Fails, printing nothing, when
# git cannot list the refs; with status 3 when the common folder's path
# holds [, ], * or ?, as Claude Code reads a denyWrite entry holding one as
# a pattern (and skips it on Linux), and its settings take each entry as a
# string, with no form that marks one literal; with status 4, printing it,
# when an entry cs would list by name holds one of them (a worktree's
# folder, a branch holding ], on Linux any name of the folder); with status
# 2 when the repository keeps its refs in reftable, whose files hold every
# ref at once, so no list of paths could leave the run's branch writable:
# git names the format (rev-parse --show-ref-format, git 2.45 on); an older
# git, which echoes the option back, reads extensions.refStorage; and with
# status 5 when sort fails on the list.
_unattended_ref_denies() {  # common, own git folder, own ref
    local common="$1" own="$2" refs list literal path format everywhere=""
    local -a keep=(objects refs logs worktrees packed-refs.lock lfs)
    case "$common" in *'['*|*']'*|*'*'*|*'?'*) return 3 ;; esac
    format=$(git --git-dir="$common" rev-parse --show-ref-format 2>/dev/null) || format=""
    case "$format" in
        files|reftable) ;;
        *) format=$(git --git-dir="$common" config --get extensions.refStorage 2>/dev/null) || format=files ;;
    esac
    [ "$format" = files ] || return 2
    refs=$(git --git-dir="$common" for-each-ref --format='%(refname)' 2>/dev/null) || return 1
    [ "$(uname -s)" != Darwin ] || everywhere=1
    [ ! -e "$common/shallow" ] && [ ! -L "$common/shallow" ] || keep+=(shallow shallow.lock)
    list="$(_unattended_ref_deny_paths "$refs" "$3")
objects/info
objects/pack/multi-pack-index
objects/pack/multi-pack-index.d"
    for path in "$common"/worktrees/*; do
        [ -e "$path" ] || [ -L "$path" ] || continue
        [ "$path" != "$own" ] || continue
        list="$list
worktrees/${path##*/}"
    done
    [ -n "$everywhere" ] || list="$list
$(_unattended_existing_but "$common" "" "${keep[@]}")
$(_unattended_existing_but "$common" logs/ refs)
$(_unattended_existing_but "$common" refs/ heads)
$(_unattended_existing_but "$common" logs/refs/ heads)"
    list=$(printf '%s\n' "$list" | env LC_ALL=C sort -u) || return 5
    literal=$(while IFS= read -r path; do
        [ -n "$path" ] || continue
        [ -z "$everywhere" ] && [ ! -e "$common/$path" ] && [ ! -L "$common/$path" ] && continue
        printf '%s\n' "$path"
    done <<EOF
$list
EOF
)
    case "$literal" in
        *'['*|*']'*|*'*'*|*'?'*)
            while IFS= read -r path; do
                case "$path" in
                    *'['*|*']'*|*'*'*|*'?'*) printf '%s/%s\n' "$common" "$path"; return 4 ;;
                esac
            done <<EOF
$literal
EOF
            ;;
    esac
    [ -z "$everywhere" ] || literal="$literal
$(_unattended_all_but "" "${keep[@]}")
$(_unattended_all_but logs/ refs)
$(_unattended_all_but refs/ heads)
$(_unattended_all_but logs/refs/ heads)"
    list=$(printf '%s\n' "$literal" | env LC_ALL=C sort -u) || return 5
    while IFS= read -r path; do
        [ -z "$path" ] || printf '%s/%s\n' "$common" "$path"
    done <<EOF
$list
EOF
}

# The paths, relative to the common folder, of the branches among <refs>
# that _unattended_ref_denies denies when the run's branch is <own ref>:
# each branch but it, at the first part of its name where it parts from
# <own ref>, with its reflog and, for a branch named whole, its lock;
# unsorted, a path given as often as a branch leads to it. The other refs
# lie in namespaces the list denies whole.
_unattended_ref_deny_paths() {  # refs, own ref
    local ref rest own_rest part own_part prefix
    while IFS= read -r ref; do
        case "$ref" in
            refs/heads/*)
                [ "$ref" != "$2" ] || continue
                rest="${ref#refs/heads/}"
                own_rest="${2#refs/heads/}"
                prefix=refs/heads
                while :; do
                    part="${rest%%/*}"
                    own_part="${own_rest%%/*}"
                    prefix="$prefix/$part"
                    [ "$part" = "$own_part" ] && [ "$rest" != "$part" ] && [ "$own_rest" != "$own_part" ] || break
                    rest="${rest#*/}"
                    own_rest="${own_rest#*/}"
                done
                printf '%s\n%s\n' "$prefix" "logs/$prefix"
                [ "$rest" != "$part" ] || printf '%s\n' "$prefix.lock" ;;
        esac
    done <<EOF
$1
EOF
}

# Stop the open of session <name>'s run, whose state is <state>, unless the
# git folders its first start recorded are there and are the ones its
# worktree still names: run/gitdir, the worktree's own folder under the
# repository's worktrees/, and run/common, the repository's. The run's shell
# can rewrite the worktree's .git file and the commondir in its folder, and
# a deny list built from what they name would leave the folder they name
# writable (another worktree's) or deny the paths of another repository. So
# each reader at the start, the deny list's and the project settings', takes
# the records, and a worktree that names other folders stops the open.
_unattended_check_git_folders() {  # name, state
    local run wt record what label flag path now
    run=$(_unattended_run_dir "$1")
    wt="$SESSIONS_ROOT/$1"
    for record in gitdir common; do
        path=""
        [ ! -f "$run/$record" ] || IFS= read -r path < "$run/$record" || true
        what="the git folder of the run's worktree"
        [ "$record" = gitdir ] || what="the git folder of the run's repository"
        case "$path" in
            /?*) ;;
            *) error "$1: the unattended run is $2, and $run/$record, where its first start recorded $what, is missing or empty, so cs cannot tell which folders of the repository the run's shell may write. Write the folder's path there, then reopen." ;;
        esac
    done
    # A record leads through a link when the run has moved a folder and
    # linked it back, as worktrees/<run> linked to a sibling's folder, which
    # would take the sibling off the list: each level must be the folder the
    # first start recorded.
    for record in gitdir common; do
        IFS= read -r path < "$run/$record" || true
        what="the git folder of the run's worktree"
        [ "$record" = gitdir ] || what="the git folder of the run's repository"
        now=$(cs_folder_link_target "$path") || continue
        error "$1: the unattended run is $2, and $path, $what its first start recorded in $run/$record, now leads through a link to $now, so cs cannot tell which folders of the repository the run's shell may write. Put the folder back at $path, then reopen."
    done
    for record in gitdir common; do
        IFS= read -r path < "$run/$record" || true
        if [ "$record" = gitdir ]; then
            label="git folder" flag=--absolute-git-dir
        else
            label="repository's git folder" flag=--git-common-dir
        fi
        now=$(git -C "$wt" rev-parse --path-format=absolute "$flag" 2>/dev/null) || now=""
        [ -z "$now" ] || [ ! "$now" -ef "$path" ] || continue
        [ -n "$now" ] || now="no folder git can read"
        error "$1: the unattended run is $2, and its worktree $wt names $now as its $label, where the run's first start recorded $path in $run/$record, so cs cannot tell which folders of the repository the run's shell may write. Point the worktree back at $path, then reopen."
    done
    # A commondir in the common folder has git read another folder's refs
    # and objects in its place; git makes one only in a worktree's folder.
    # A Linux start lists only paths that exist, so the run's shell can
    # write one while the base has none.
    [ ! -e "$path/commondir" ] && [ ! -L "$path/commondir" ] \
        || error "$1: the unattended run is $2, and the repository's git folder $path holds commondir, which has git in the base checkout read the refs and objects of the folder it names in their place, so cs cannot tell which folders of the repository the run's shell may write. Remove $path/commondir once you have checked what it names, then reopen."
}

# Write into run/settings.json's sandbox.filesystem.denyWrite the base
# repository's ref storage the run of session <name>, whose state is
# <state>, must not write (_unattended_ref_denies), read at each start, so a
# branch made since the last one is denied too. The run's own branch is the
# one run/branch records, written at the run's first start, in the run folder
# the run's shell cannot write: task_branch in the worktree's state is the
# run's to change. jq reads the list from its input, as a list of thousands
# of refs is past the size the system takes for one argument.
_unattended_write_ref_denies() {  # name, state
    local run settings dir branch="" common gitdir denies rc=0
    run=$(_unattended_run_dir "$1")
    settings="$run/settings.json"
    dir="$SESSIONS_ROOT/$1"
    [ ! -f "$run/branch" ] || IFS= read -r branch < "$run/branch" || true
    case "$branch" in
        refs/heads/?*) ;;
        *) error "$1: the unattended run is $2, and $run/branch, where its first start recorded the run's branch, is missing or empty, so cs cannot tell which branch the run's shell may write. Write the branch's ref there (refs/heads/cs/${1#*@}, unless the worktree was made on another branch), then reopen." ;;
    esac
    IFS= read -r common < "$run/common" || true
    IFS= read -r gitdir < "$run/gitdir" || true
    denies=$(_unattended_ref_denies "$common" "$gitdir" "$branch") || rc=$?
    [ "$rc" != 2 ] \
        || error "$1: the unattended run is $2, and the repository $dir belongs to keeps its refs in reftable, which has no ref files the run's sandbox could deny, so cs cannot keep the run's shell off every ref but ${branch#refs/heads/}. Run it from a base whose refs are files, then reopen."
    [ "$rc" != 3 ] \
        || error "$1: the unattended run is $2, and the git folder of the repository $dir belongs to lies at a path holding [, ], * or ?, which Claude Code reads in a sandbox path as a pattern, so cs cannot keep the run's shell off every ref but ${branch#refs/heads/}. Move the repository to a path without them, then reopen."
    [ "$rc" != 4 ] \
        || error "$1: the unattended run is $2, and the run's deny list for the repository $dir belongs to would name $denies, a path holding [, ], * or ?, which Claude Code reads in a sandbox path as a pattern, so cs cannot keep the run's shell off every ref but ${branch#refs/heads/}. Rename or remove it, then reopen."
    [ "$rc" != 5 ] \
        || error "$1: the unattended run is $2, and cs could not sort the deny list it builds for the repository $dir belongs to, so it cannot keep the run's shell off every ref but ${branch#refs/heads/}. Check that sort runs, then reopen."
    [ "$rc" = 0 ] && [ -n "$denies" ] \
        || error "$1: the unattended run is $2, and cs could not read the refs of the repository $dir belongs to, so it cannot keep the run's shell off every ref but ${branch#refs/heads/}. Fix the repository, then reopen."
    printf '%s\n' "$denies" | cs_write_atomic "$settings" jq --rawfile denies /dev/stdin \
        '.sandbox.filesystem.denyWrite = ($denies | split("\n") | map(select(length > 0)))' "$settings" \
        || error "$1: could not write $settings, the run's settings, with the refs its shell must not write. Fix it, then reopen."
}

# The first key of Claude Code's settings file <file>, of the managed tier,
# the user's or a project's (the project and local files), that weakens the
# run's sandbox past run/settings.json, printed as its path
# (sandbox.network.allowLocalBinding), or, for an Edit allow rule, as
# "permissions.allow to a list holding <rule>"; nothing when it sets none. A
# key counts when it is set to anything but false or an empty list. Fails
# when a setting it reads sits under a value that is not an object. Read
# from the 2.1.332 bundle:
#   - a managed key outranks the run's --settings file: a switch that opens
#     the sandbox (Apple events, the weaker network isolation and nested
#     sandbox, nested user namespaces, every Unix socket, local binding, no
#     file system confinement), a proxy port of its own, a TLS-terminating
#     CA (network.tlsTerminate), and hosts, Unix sockets and Mach services,
#     which Claude Code joins to the run's (z6n, over the managed tier, the
#     --settings file and the user's);
#   - the user's hosts, writable folders, Unix sockets and Mach services are
#     joined to the run's lists, a proxy port and network.tlsTerminate are
#     read from the first tier that sets one, which the run's file cannot
#     unset, and filesystem.disabled is refused rather than pinned. The user's switches
#     are not here: run/settings.json sets each false, and Claude Code reads
#     them from the first tier that sets them, or from the merged settings,
#     where the --settings file outranks the user's;
#   - permissions.additionalDirectories and Edit allow rules with a path are
#     write roots of the sandbox beside the run's folders: the managed
#     tier's and the user's, and a local file's unless git tracks it. Claude
#     Code's builder of the write roots (m_) drops a path starting with ! or
#     ./! (bKr), so those count for nothing; it drops Edit(*) only while a
#     gate its servers set is on (E1), and with the gate off * becomes a
#     write root, so Edit(*) counts; a rule spelled with blanks around its
#     parts counts. Claude
#     Code holds back the grants of the sources G5n names, the project file
#     always and a local file git tracks, from the write roots; cs refuses
#     the project tier's all the same, as it cannot tell whether a local
#     file is tracked or what becomes of the grants held back.
_unattended_weakening_key() {  # file, managed|user|project
    jq -r -s --arg tier "$2" '
        (.[0] // {}) as $settings
        | $settings.sandbox as $sandbox
        | first(
            (if $tier == "managed" then
                ["allowAppleEvents", "enableWeakerNetworkIsolation", "enableWeakerNestedSandbox",
                 "allowNestedUserNamespaces", "network.allowedDomains", "network.httpProxyPort", "network.socksProxyPort",
                 "network.allowUnixSockets", "network.allowAllUnixSockets", "network.allowLocalBinding",
                 "network.allowMachLookup", "network.tlsTerminate", "filesystem.disabled"]
              elif $tier == "user" then
                ["network.allowedDomains", "filesystem.allowWrite", "network.allowUnixSockets",
                 "network.allowMachLookup", "network.httpProxyPort", "network.socksProxyPort",
                 "network.tlsTerminate", "filesystem.disabled"]
              else [] end
              | .[] | (split(".")) as $path
              | select(($sandbox | getpath($path)) as $v | $v != null and $v != false and $v != [])
              | "sandbox." + .),
            ($settings.permissions.additionalDirectories
              | select(. != null and . != []) | "permissions.additionalDirectories"),
            (($settings.permissions.allow // []) | .[] | strings
              | select(test("^\\s*Edit\\s*\\(\\s*[^)\\s]") and (test("^Edit\\((\\./)?!.*\\)$") | not))
              | "permissions.allow to a list holding \(.)"))' "$1" 2>/dev/null
}

# Whether session directory <dir> keeps its files in a vault: a vault record
# in .cs/local, or a link cs -encrypt makes into the vault.
_unattended_session_encrypted() {  # session_dir
    local sub
    [ ! -f "$1/.cs/local/vault" ] || return 0
    for sub in $CS_VAULT_LINKS; do
        [ ! -L "$1/.cs/$sub" ] || return 0
    done
    return 1
}

# The kind of one ## Sandbox item: "folder" for /path or ~/path, "host" for
# example.com or *.example.com. Fails on anything else.
_unattended_sandbox_kind() {  # item
    local host='^(\*\.)?[A-Za-z0-9][A-Za-z0-9.-]*$'
    case "$1" in
        /*|\~/*) printf 'folder\n' ;;
        *)
            [[ $1 =~ $host ]] || return 1
            printf 'host\n' ;;
    esac
}

# A path with its empty and . components dropped and the levels that exist
# resolved through links (cd -P), so two spellings of one folder print alike
# but for case; / prints empty. Fails when an existing level cannot be
# entered.
_unattended_physical_path() {  # absolute path
    local seg p="" below="" real
    local -a segs
    IFS=/ read -r -a segs <<< "$1"
    for seg in ${segs[@]+"${segs[@]}"}; do
        case "$seg" in ''|.) ;; *) p="$p/$seg" ;; esac
    done
    while [ -n "$p" ] && [ ! -d "$p" ]; do
        below="/${p##*/}$below"
        p="${p%/*}"
    done
    real=$(cd -P -- "${p:-/}" 2>/dev/null && pwd -P) || return 1
    printf '%s\n' "${real%/}$below"
}

# Why the run's shell may not write the ## Sandbox folder <item> (/path or
# ~/path), printed; fails when it may. Only cs and Claude Code write the
# sessions root (the run's own folder is there), the deployed hooks and
# ~/.claude, so a folder that is one of them, holds one or lies inside one is
# refused, compared through links and without regard to case (the Mac's file
# system ignores it); and a .. component, whose meaning a link can change, or
# a wildcard, which the sandbox could read as a pattern over any of them.
_unattended_sandbox_folder_refusal() {  # item
    local folder="$1" root f r
    case "$folder" in \~/*) folder="$HOME/${folder#\~/}" ;; esac
    case "/$folder/" in
        */../*) printf 'has a .. component; name the folder without one\n'; return 0 ;;
    esac
    case "$folder" in
        *[*?[]*) printf 'has a wildcard (*, ? or [); name the folder without one\n'; return 0 ;;
    esac
    f=$(_unattended_physical_path "$folder") \
        || { printf 'cannot be resolved; name a folder cs can enter\n'; return 0; }
    for root in "$SESSIONS_ROOT" "$HOOKS_DEPLOY_DIR" "$HOME/.claude"; do
        r=$(_unattended_physical_path "$root") || r="$root"
        shopt -s nocasematch
        if [[ "$f/" == "$r/" ]]; then
            shopt -u nocasematch
            printf "is %s, which the run's shell must not write; list a folder apart from it\n" "$root"
            return 0
        elif [[ "$r/" == "$f/"* ]]; then
            shopt -u nocasematch
            printf "holds %s, which the run's shell must not write; list a folder apart from it\n" "$root"
            return 0
        elif [[ "$f/" == "$r/"* ]]; then
            shopt -u nocasematch
            printf "lies inside %s, which the run's shell must not write; list a folder apart from it\n" "$root"
            return 0
        fi
        shopt -u nocasematch
    done
    return 1
}

# The prefix up to the first wildcard determines whether wh can match.
_unattended_admits_wh() {  # pattern
    case "${1%%\**}" in
        ''|w|wh|wh[[:space:]]*) return 0 ;;
        *) return 1 ;;
    esac
}

# Why the run may not take the ## Allowed commands pattern <pattern>,
# printed; fails when it may. A wh call leaves the sandbox, and Claude Code
# lets a compound command out when each of its simple commands matches an
# excludedCommands entry, so a pattern that could admit a wh call, its text
# before the first * being wh and a blank, wh, w or nothing, holds none of
# ; & | < > ` $( or a line break: a command chained to the call (docker,
# under an exact docker) would leave the sandbox with it, and the guard
# lets a wh call its pattern admits pass before the excluded rule reads it.
# shellcheck disable=SC2016  # $( and the backtick are literal text, never expanded
_unattended_wh_pattern_refusal() {  # pattern
    _unattended_admits_wh "$1" || return 1
    case "$1" in
        *[\;\&\|\<\>\`]*|*'$('*|*$'\n'*) ;;
        *) return 1 ;;
    esac
    printf 'could admit a wh call and holds ; & | < > ` $( or a line break, so a command chained to the call would leave the sandbox with it; write it as one wh call with none of them\n'
}

# Refuse an unattended brief no run could end or set up: one with no
# ## Done when item, a ## Sandbox item that is neither a host nor a folder,
# a folder the run's shell must not write (_unattended_sandbox_folder_refusal),
# or an ## Allowed commands pattern that could chain a command to a wh call
# (_unattended_wh_pattern_refusal).
# Leaves in _CS_UNATTENDED_SUMMARY what the run reads from the brief, for the
# spawn to say once every check has passed.
_CS_UNATTENDED_SUMMARY=""
_require_unattended_brief() {  # file, name
    local brief="$1" name="$2" items item why hosts=0 folders=0 task_count=0 allowed=0
    [ -n "$(cs_brief_section "$brief" "Done when")" ] \
        || error "cs -spawn --unattended: $brief has no item under ## Done when; an unattended run ends when its items hold, one per line"
    items=$(cs_brief_items "$brief" Sandbox)
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        case "$(_unattended_sandbox_kind "$item")" in
            host) hosts=$((hosts + 1)) ;;
            folder)
                ! why=$(_unattended_sandbox_folder_refusal "$item") \
                    || error "cs -spawn --unattended: the ## Sandbox folder '$item' in $brief $why"
                folders=$((folders + 1)) ;;
            *) error "cs -spawn --unattended: the ## Sandbox item '$item' in $brief is neither a host (example.com, *.example.com) nor a folder (/path, ~/path)" ;;
        esac
    done <<EOF
$items
EOF
    items=$(cs_brief_items "$brief" "Allowed commands")
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        ! why=$(_unattended_wh_pattern_refusal "$item") \
            || error "cs -spawn --unattended: the ## Allowed commands pattern '$item' in $brief $why"
        allowed=$((allowed + 1))
    done <<EOF
$items
EOF
    why=$(_unattended_delivery_refusal "$brief" "$(cs_brief_goal_task "$(cs_brief_section "$brief" Goal)")" \
        "$(cs_brief_items "$brief" Tasks)" "$(cs_brief_items "$brief" Delivery)" \
        "$(cs_brief_items "$brief" Delivery | cs_delivery_trim)") \
        || error "cs -spawn --unattended: could not read the ## Delivery of $brief"
    [ -z "$why" ] || error "cs -spawn --unattended: $why"
    task_count=$(cs_brief_items "$brief" Tasks | awk 'END { print NR }')
    _CS_UNATTENDED_SUMMARY="$name: an unattended run with $task_count base task(s), $allowed allowed command pattern(s), $hosts sandbox host(s) and $folders sandbox folder(s); delivery: $(cs_brief_items "$brief" Delivery | cs_delivery_trim | _unattended_delivery_counts)"
}

# Why the ## Delivery items of the brief at <where> do not give the run one
# delivery mode for each of its items, as the end of a refusal; nothing when
# they do. Each item is <id>: <mode>, blanks around either dropped. The ids are
# goal and the id of each ## Tasks item, the text before its first colon or
# the whole item, blanks around it dropped, as facts.md names the task; no
# task holds the id goal or an empty one. The modes are branch (the work
# committed to the run's branch), analysis and options (a page under
# notes/deliver/<id>.md, which is why such a task's id holds no /). The task
# the goal is, <own> (cs_brief_goal_task), is a ## Tasks item and takes the
# goal's mode, as the run delivers it as the goal. A refusal that names a
# task's id says how to rewrite its ## Tasks line.
_unattended_delivery_refusal() {  # where, the goal's own task, ## Tasks items, ## Delivery items as written, the same through cs_delivery_trim
    env LC_ALL=C CS_WHERE="$1" CS_OWN="$2" CS_TASKS="$3" CS_WRITTEN="$4" CS_DELIVERY="$5" awk '
        function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
        function refuse(why) { print why; refused = 1 }
        BEGIN {
            where = ENVIRON["CS_WHERE"]
            hint = "write each ## Tasks line as - <id>: <subject>, an id of its own before the first colon"
            n = split(ENVIRON["CS_TASKS"], t, "\n")
            for (i = 1; i <= n && !refused; i++) {
                if (t[i] == "") continue
                c = index(t[i], ":")
                id = trim(c ? substr(t[i], 1, c - 1) : t[i])
                if (id == "") { refuse("the ## Tasks item \047" t[i] "\047 in " where " has no id before its colon; " hint); break }
                if (id == "goal") { refuse("the ## Tasks item \047" t[i] "\047 in " where " has the id goal, which ## Delivery keeps for the goal; " hint); break }
                if (!(id in task)) { task[id] = 1; ids[++k] = id }
            }
            if (refused) exit
            own = trim(ENVIRON["CS_OWN"])
            if (own != "" && !(own in task)) {
                refuse("the ## Goal of " where " says Task " own " under the Tasks section is this goal, and no ## Tasks item holds " own "; " hint)
                exit
            }
            n = split(ENVIRON["CS_DELIVERY"], d, "\n")
            split(ENVIRON["CS_WRITTEN"], w, "\n")
            items = 0
            for (i = 1; i <= n && !refused; i++) {
                if (d[i] == "") continue
                items++
                c = index(d[i], ":")
                id = trim(substr(d[i], 1, c - 1))
                if (!c || id == "") { refuse("the ## Delivery item \047" w[i] "\047 in " where " is not <id>: <mode>"); break }
                m = trim(substr(d[i], c + 1))
                if (m != "branch" && m != "analysis" && m != "options") {
                    refuse("the ## Delivery item \047" w[i] "\047 in " where " names no delivery mode; the modes are branch, analysis and options"); break
                }
                if (id != "goal" && !(id in task)) {
                    refuse("the ## Delivery item \047" w[i] "\047 in " where " names " id ", which no ## Tasks item holds before its colon; " hint); break
                }
                if (index(id, "/") && m != "branch") {
                    refuse("the ## Delivery item \047" w[i] "\047 in " where " gives " id " the mode " m ", whose page is notes/deliver/<id>.md, and an id with a / names no file there; " hint ", with no / in it"); break
                }
                if (id in mode) { refuse("the ## Delivery of " where " gives " id " a mode twice"); break }
                mode[id] = m
            }
            if (refused) exit
            if (!items) {
                refuse(where " has no item under ## Delivery; give the goal and each ## Tasks id one delivery mode, branch, analysis or options, as - goal: branch")
                exit
            }
            if (!("goal" in mode)) { refuse("the ## Delivery of " where " gives no mode to the goal"); exit }
            for (i = 1; i <= k; i++)
                if (!(ids[i] in mode)) { refuse("the ## Delivery of " where " gives no mode to " ids[i] "; " hint); exit }
            if (own != "" && mode[own] != mode["goal"])
                refuse("the ## Delivery of " where " gives " own ", the task the goal is, the mode " mode[own] ", where the goal\047s is " mode["goal"])
        }'
}

# How the ## Delivery items on stdin, which _unattended_delivery_refusal
# accepted, deliver the run: the goal's mode, then how many tasks take each.
_unattended_delivery_counts() {
    env LC_ALL=C awk '
        function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
        {
            c = index($0, ":")
            id = trim(substr($0, 1, c - 1)); m = trim(substr($0, c + 1))
            if (id == "goal") goal = m; else n[m]++
        }
        END { printf "the goal as %s, and the tasks as %d branch, %d analysis and %d options\n", goal, n["branch"], n["analysis"], n["options"] }'
}

# Whether a seed is an unattended run's: its flag line sits among the lines
# before the brief marker.
_seed_is_unattended() {  # seed
    awk -v flag="$SPAWN_UNATTENDED_MARK" -v mark="$SPAWN_BRIEF_MARK" '
        NR > 2 && $0 == mark { exit }
        NR > 2 && $0 == flag { found = 1; exit }
        END { exit !found }' "$1"
}

# Refuse an unattended run cs could not keep for <base>@<task>: a run folder
# left for the name, whatever its state, which would hand the new run an old
# one's files (the refusal names rm -rf of that folder alone, since a session
# of the name may hold work cs -rm would delete); an encrypted base or feature, since run/ sits outside the
# session, where the vault does not reach; another run of the base that
# is running, verifying, or staged and not opened yet; and, with no session
# of the name, a feature branch of the name left in the base, which cs -rm
# keeps: the feature would start on its tip (create_worktree reuses it), so
# the run would work on an earlier feature's commits.
_unattended_spawn_precheck() {  # name
    local name="$1" base="${1%%@*}" task="${1#*@}" run dir other seed base_dir
    base=$(_on_disk_entry_name "$base")
    run=$(_unattended_run_dir "$name")
    if [ -e "$run" ] || [ -L "$run" ]; then
        error "cs -spawn --unattended: $name has a run folder left over at $run; remove it with rm -rf $(_sq "$run"), then spawn again"
    fi
    base_dir=$(_resolve_session_dir "$base")
    if ! is_session_dir "$SESSIONS_ROOT/$name" \
        && git -C "$base_dir" rev-parse -q --verify "refs/heads/cs/$task" >/dev/null 2>&1; then
        error "cs -spawn --unattended: the branch cs/$task is left in $base, and the run would start on its commits; delete it with git -C $(_sq "$base_dir") branch -D cs/$task, then spawn again"
    fi
    for dir in "$base" "$name"; do
        ! _unattended_session_encrypted "$SESSIONS_ROOT/$dir" \
            || error "cs -spawn --unattended: $dir is encrypted, and an unattended run keeps its files outside the session, where the vault does not reach"
    done
    for other in "$SESSIONS_ROOT/.unattended/"*@*; do
        [ -d "$other" ] || continue
        _feature_of_base "${other##*/}" "$base" || continue
        case "$(_unattended_state "${other##*/}")" in
            running|verifying)
                error "cs -spawn --unattended: $base already has an unattended run going, ${other##*/}; one run per base at a time" ;;
        esac
    done
    for seed in "$SESSIONS_ROOT/.spawn/"*@*.seed; do
        [ -f "$seed" ] || continue
        _feature_of_base "${seed##*/}" "$base" || continue
        [ ! "$seed" -ef "$SESSIONS_ROOT/.spawn/$name.seed" ] || continue
        if _seed_is_unattended "$seed"; then
            other="${seed##*/}"
            error "cs -spawn --unattended: $base already has an unattended run going, ${other%.seed}; one run per base at a time"
        fi
    done
}

# What every prompt that starts a going run says of the line its Stop hook
# pops an item on (QDONE_LINE in hooks/stop-blocks.sh), which it reads alone,
# and of the commit the run's verifying holds out for: a tree with nothing
# to commit.
UNATTENDED_DONE_HINT="An item is done once a turn ends with a line reading exactly cs-task-done; until then cs hands it back. Commit the work: cs verifies the run only on a tree with nothing to commit."

# What every prompt that starts a run with its queue armed says of the first
# Stop, which hands out the first item: the turn before it does no work, as a
# goal worked there is handed out again at that Stop, undone on the queue.
UNATTENDED_ARMED_HINT="cs hands out the first item when this turn ends: read the brief, then end your turn, without starting the work or writing the line cs-task-done before it does."

# The prompt a start of session <name>'s going run takes, fresh or a resume,
# which starts a model turn whatever the queue's state, so the run is never
# left waiting for a message nobody is here to type. Armed, the first Stop hands out
# the goal, so the prompt points at the brief and asks for that Stop
# (UNATTENDED_ARMED_HINT), as the first start's kick does. Otherwise a verifying run has no item: its
# queue is empty, and the prompt ends the turn, whose Stop takes the
# verifying table. Draining, the next Stop logs the task in progress done
# only on the done line (queue.current, the first queued task), so the
# prompt names it through cs -queue list and the run works it, and each
# item, once. In any other state, or with no state on record, which the Stop
# hook reads as idle, it points at the brief. Each names the done line.
# Fails when cs cannot find the session's queue folder, which the open has
# checked before.
_unattended_start_prompt() {  # name
    local qdir state="" brief="Your brief is .cs/brief.md: read it first."
    qdir=$(cs_private_dir "$SESSIONS_ROOT/$1/.cs") || return 1
    [ ! -f "$qdir/queue.state" ] || state=$(tr -d '[:space:]' < "$qdir/queue.state")
    if [ "$state" != armed ] && [ "$(_unattended_state "$1")" = verifying ]; then
        state=verifying
    fi
    case "$state" in
        armed) printf '%s
' "$brief Your walk-away queue is armed; $UNATTENDED_ARMED_HINT $UNATTENDED_DONE_HINT" ;;
        verifying) printf '%s
' "$brief Your walk-away run is verifying: every item is done and cs is checking HEAD. End your turn; cs then says what comes next. $UNATTENDED_DONE_HINT" ;;
        draining) printf '%s
' "$brief Your walk-away queue is draining: work the first task cs -queue list shows, the one in progress, then end your turn; the next is delivered automatically. $UNATTENDED_DONE_HINT" ;;
        *) printf '%s
' "$brief $UNATTENDED_DONE_HINT" ;;
    esac
}

# The queue item for a run's goal, queued before the brief's ## Tasks.
# shellcheck disable=SC2034  # read by the seed consumer and _claude_launch_args in lib/75-launch.sh
UNATTENDED_GOAL_ITEM='Work the goal in .cs/brief.md until every item under its ## Done when holds.'

# Refuse to take an unattended seed for session <name> that this open could
# not guard, before anything is written: the guard or the policy not
# deployed, a guard that is not executable, an encrypted session, a run
# already recorded for the name, or a ## Sandbox item, an ## Allowed
# commands pattern or a ## Delivery in the seed's brief (from the line after <mark> in
# <claim>) that cs -spawn --unattended would refuse. The seed stays staged as <seed>, so the remedy for a bad item is
# to remove it and spawn again.
_unattended_launch_precheck() {  # name, session_dir, claim, mark, seed
    local run items item why fixed
    fixed="(seed kept; remove it with rm $(_sq "$5"), then run cs -spawn --unattended again with it fixed)"
    [ -f "$HOOKS_DEPLOY_DIR/unattended-guard.sh" ] \
        || error "$1: the spawn seed starts an unattended run, and its guard is not deployed at $HOOKS_DEPLOY_DIR/unattended-guard.sh; run install.sh, then reopen (seed kept)"
    [ -x "$HOOKS_DEPLOY_DIR/unattended-guard.sh" ] \
        || error "$1: the spawn seed starts an unattended run, and its guard at $HOOKS_DEPLOY_DIR/unattended-guard.sh is not executable; run install.sh, then reopen (seed kept)"
    [ -f "$HOOKS_DEPLOY_DIR/unattended-policy.md" ] \
        || error "$1: the spawn seed starts an unattended run, and its policy is not deployed at $HOOKS_DEPLOY_DIR/unattended-policy.md; run install.sh, then reopen (seed kept)"
    ! _unattended_session_encrypted "$2" \
        || error "$1: the spawn seed starts an unattended run, and the session is encrypted; the run keeps its files outside the session, where the vault does not reach (seed kept)"
    run=$(_unattended_run_dir "$1")
    [ ! -e "$run/state" ] \
        || error "$1: the spawn seed starts an unattended run, and $run already records one; remove it with rm -rf $(_sq "$run"), then reopen (seed kept)"
    items=$(tail -n +"$(($4 + 1))" "$3" | cs_brief_items /dev/stdin Sandbox) \
        || error "$1: could not read ## Sandbox from the spawn seed's brief (seed kept; re-open the session to retry)"
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        case "$(_unattended_sandbox_kind "$item")" in
            host) ;;
            folder)
                ! why=$(_unattended_sandbox_folder_refusal "$item") \
                    || error "the ## Sandbox folder '$item' in the seed's brief $why $fixed" ;;
            *) error "the ## Sandbox item '$item' in the seed's brief is neither a host (example.com, *.example.com) nor a folder (/path, ~/path) $fixed" ;;
        esac
    done <<EOF
$items
EOF
    items=$(tail -n +"$(($4 + 1))" "$3" | cs_brief_items /dev/stdin "Allowed commands") \
        || error "$1: could not read ## Allowed commands from the spawn seed's brief (seed kept; re-open the session to retry)"
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        ! why=$(_unattended_wh_pattern_refusal "$item") \
            || error "the ## Allowed commands pattern '$item' in the seed's brief $why $fixed"
    done <<EOF
$items
EOF
    why=$(_unattended_delivery_refusal "the seed's brief" \
        "$(cs_brief_goal_task "$(tail -n +"$(($4 + 1))" "$3" | cs_brief_section /dev/stdin Goal)")" \
        "$(tail -n +"$(($4 + 1))" "$3" | cs_brief_items /dev/stdin Tasks)" \
        "$(tail -n +"$(($4 + 1))" "$3" | cs_brief_items /dev/stdin Delivery)" \
        "$(tail -n +"$(($4 + 1))" "$3" | cs_brief_items /dev/stdin Delivery | cs_delivery_trim)") \
        || error "$1: could not read ## Delivery from the spawn seed's brief (seed kept; re-open the session to retry)"
    [ -z "$why" ] || error "$why $fixed"
}

# The session whose unattended seed this open takes in the spawn's own
# window, its token matched. Nobody there can fix what a refusal names and
# reopen, so a refusal that would put the seed back sets it aside instead,
# once the spawner's mail has told of it (_unattended_refused_start), and
# the base can spawn its next run. Cleared
# once claude's command line is built (_claude_launch_args), as every
# refusal of the start is behind that.
_CS_UNATTENDED_WINDOW=""

# Who a refusal of this open goes to: the spawner, while the open is an
# unattended run's first, in the spawn's own window. Nobody watches that
# window, and it closes when cs exits, so a refusal printed there is lost
# with it. Cleared with _CS_UNATTENDED_WINDOW.
_CS_UNATTENDED_REFUSAL_TO=""

# The run this open starts, by its session's name, its queue folder and the
# task files the open queued for it, each added as it is queued: set once
# the launch starts queueing the run's items and cleared once claude's
# command line is built (_claude_launch_args). An open that stops between
# the two leaves no claude to work the run, so the launch's EXIT trap takes
# its items back, and once the run's state reads running, which holds its
# base off every other spawn (_unattended_spawn_precheck), parks it
# (_unattended_refused_start).
_CS_UNATTENDED_STARTING=""
_CS_UNATTENDED_STARTING_QDIR=""
_CS_UNATTENDED_STARTING_QUEUED=()

# What a run parked at its start leaves, and how to clear it, for session
# <name>: its brief sits in the run folder, which cs -rm deletes; cs -rm
# asks first about the worktree session, then about the branch; and
# cs -spawn --unattended refuses a name whose session is gone while its
# branch is left.
_unattended_parked_start_note() {  # name
    local run
    run=$(_unattended_run_dir "$1")
    printf '%s' "cs recorded the run as parked, so ${1%%@*} can spawn a run again; the run does not restart, and a reopen of $1 opens the session alone. Its brief is $run/brief.md, and cs -rm $1 deletes the run folder, so copy the brief out first to spawn the run again. The session $1, its worktree, its branch cs/${1#*@} and its run folder $run are left: cs -rm $1 asks two questions, whether to remove the worktree session, which takes the run folder with it, then whether to delete the branch; with all four gone the name can be spawned again."
}

# What a run parked at its start leaves when cs could not record the park in
# the run's state for session <name>: the run reads running, its items stay
# queued, and cs -rm clears both with the session.
_unattended_park_failed_note() {  # name
    local run
    run=$(_unattended_run_dir "$1")
    printf '%s' "cs could not record the run as parked in $run/state, so the run still reads running, which holds ${1%%@*} off every other spawn, and the items the open queued stay in its queue. cs -rm $1 removes the session and its run folder, asking two questions, whether to remove the worktree session, then whether to delete its branch cs/${1#*@}."
}

# Where the spawn's own window sets aside the seed staged at <seed>: as
# <seed>.stale, or, with that name taken by a seed set aside before, as
# <name>+<n>.seed.stale, the first n free. A + is in no session name, so no
# other name's files are taken, and the name keeps the .seed.stale that
# cs -doctor lists; cs -rm deletes only <seed>.stale.
_unattended_stale_name() {  # seed
    local stale="$1.stale" n=1
    while [ -e "$stale" ] || [ -L "$stale" ]; do
        stale="${1%.seed}+$n.seed.stale"
        n=$((n + 1))
    done
    printf '%s' "$stale"
}

# What a start refused in the spawn's own window leaves once it has set the
# seed of session <name> aside as <stale>, and how to start the run again:
# the brief is the seed's text after its marker, when it has one, and
# cs -rm deletes the seed set aside under its own name; a spawn of the name
# over the session left takes it, unless the open made the run folder,
# which the spawn refuses (_unattended_spawn_precheck).
_unattended_set_aside_note() {  # name, stale
    local run brief="" left earlier="" first="$SESSIONS_ROOT/.spawn/$1.seed.stale"
    run=$(_unattended_run_dir "$1")
    if [ "$2" != "$first" ]; then
        earlier=", since $first holds one set aside before it"
        [ -z "$(_spawn_brief_mark_line "$2" 2>/dev/null)" ] \
            || brief=" Its brief is the part of that file after the line $SPAWN_BRIEF_MARK."
    elif [ -n "$(_spawn_brief_mark_line "$2" 2>/dev/null)" ]; then
        brief=" Its brief is the part of that file after the line $SPAWN_BRIEF_MARK, and cs -rm $1 deletes the file, so copy the brief out first to spawn the run again."
    fi
    if [ -e "$run" ] || [ -L "$run" ]; then
        left="The session $1, its worktree and its run folder $run are left: spawn $1 again once rm -rf has removed the run folder, or remove all three with cs -rm $1, which asks two questions, whether to remove the worktree session, then whether to delete its branch cs/${1#*@}."
    else
        left="The session $1 and its worktree are left: spawn $1 again over them, or remove them with cs -rm $1, which asks two questions, whether to remove the worktree session, then whether to delete its branch cs/${1#*@}."
    fi
    printf '%s' "cs set the seed aside as $2$earlier, so ${1%%@*} can spawn a run again; the run did not start.$brief $left"
}

# A refusal of the open as the spawner's mail gives it once the open has
# set the seed aside or parked the run: without the advice an open by hand
# is given, which ends the refusal, as there is no seed or run left for a
# reopen to take: a seed-kept tail ("(seed kept)", "(seed kept; ...)"), then
# a closing "then reopen".
_unattended_refusal_unkept() {  # refusal
    local why="${1% (seed kept*}"
    case "$why" in
        *', then reopen.') why="${why%, then reopen.}." ;;
        *', then reopen') why="${why%, then reopen}" ;;
    esac
    printf '%s' "$why"
}

# End this open's refused start, from the launch's EXIT trap, which runs it
# before _spawn_put_back_claim. The task files the open queued for the run
# are taken back, so no later drain hands them out, unless the run reads
# running and its park cannot be recorded. A run that reads running is
# parked: its queue left idle as every end of a run leaves it, and the end
# logged to the inbox with the refusal as its reason (cs -queue log prints
# it). Short of that, in the spawn's own window (_CS_UNATTENDED_WINDOW), a
# seed the open still holds is set aside rather than put back, since a
# staged unattended seed holds its base off every other spawn
# (_unattended_spawn_precheck), but only once the mail saying so has gone
# to _CS_UNATTENDED_REFUSAL_TO: with nobody told, the seed is put back, and
# the next open shows the refusal again. The refusal (error keeps it in
# _CS_ERROR_MESSAGE), or the open's stop when it stopped with none, goes as
# that mail, ended with a full stop, then what the open left; once the run
# is parked or the seed set aside, without the reopen and seed-kept advice,
# as no seed or run is left for a reopen to take. A refusal error left for
# this trap to print (_CS_ERROR_DEFER_AT) is printed the same way, and the
# note under it when no mail took it, or when the park was not recorded.
# Each step that can fail runs in a subshell, as error and _mail_send exit,
# or ends in || true, and its failure is ignored: the trap goes on to
# release the session lock.
_unattended_refused_start() {
    local to="$_CS_UNATTENDED_REFUSAL_TO" window="$_CS_UNATTENDED_WINDOW" name="$_CS_UNATTENDED_STARTING" \
        qdir="$_CS_UNATTENDED_STARTING_QDIR" deferred="$_CS_ERROR_DEFER_AT" \
        why said note="" left="" sent="" stale="" item queued
    queued=(${_CS_UNATTENDED_STARTING_QUEUED[@]+"${_CS_UNATTENDED_STARTING_QUEUED[@]}"})
    # The item being queued as the open stopped is not on the list yet.
    [ -z "$name" ] || [ -z "${_QUEUE_ADDED:-}" ] || queued+=("$_QUEUE_ADDED")
    _CS_UNATTENDED_REFUSAL_TO=""
    _CS_UNATTENDED_WINDOW=""
    _CS_UNATTENDED_STARTING=""
    _CS_UNATTENDED_STARTING_QDIR=""
    _CS_UNATTENDED_STARTING_QUEUED=()
    _CS_ERROR_DEFER_AT=""
    why="${_CS_ERROR_MESSAGE:-the open stopped before claude started}"
    if [ -n "$name" ] && [ "$(_unattended_state "$name")" = running ]; then
        if ( cs_write_atomic "$(_unattended_run_dir "$name")/state" printf 'parked\n' ) > /dev/null 2>&1; then
            for item in ${queued[@]+"${queued[@]}"}; do
                rm -f "$item" 2> /dev/null || true
            done
            ( _queue_set_state "$qdir" idle ) > /dev/null 2>&1 || true
            ( cs_append_inside "$qdir/notifications.jsonl" jq -nc --arg ts "$(date +%s)" --arg r "$why" \
                '{ts: ($ts|tonumber), event: "unattended_finished", outcome: "parked", reason: $r}' ) > /dev/null 2>&1 || true
            note=$(_unattended_parked_start_note "$name")
            left=parked
        else
            note=$(_unattended_park_failed_note "$name")
            left=unparked
        fi
    else
        for item in ${queued[@]+"${queued[@]}"}; do
            rm -f "$item" 2> /dev/null || true
        done
        if [ -n "$window" ] && [ -n "$to" ] && [ -n "$_CS_SPAWN_CLAIM" ]; then
            stale=$(_unattended_stale_name "$_CS_SPAWN_SEED")
            if ln "$_CS_SPAWN_CLAIM" "$stale" 2> /dev/null; then
                note=$(_unattended_set_aside_note "$window" "$stale")
                left=aside
            fi
        fi
    fi
    said="$why"
    case "$left" in parked|aside) said=$(_unattended_refusal_unkept "$why") ;; esac
    case "$said" in *[.!?]) ;; *) said="$said." ;; esac
    if [ -n "$to" ] && [ -n "$note" ]; then
        ( _mail_send "$to" -k notify "unattended run ${CLAUDE_SESSION_NAME:-} did not start, and its window has closed: $said $note" ) > /dev/null 2>&1 && sent=1
    elif [ -n "$to" ] && [ -n "${_CS_ERROR_MESSAGE:-}" ]; then
        ( _mail_send "$to" -k notify "unattended run ${CLAUDE_SESSION_NAME:-} did not start, and its window has closed: $_CS_ERROR_MESSAGE" ) > /dev/null 2>&1 && sent=1
    fi
    if [ "$left" = aside ]; then
        if [ -n "$sent" ]; then
            rm -f "$_CS_SPAWN_CLAIM" 2> /dev/null || true
            _CS_SPAWN_CLAIM=""
        else
            rm -f "$stale" 2> /dev/null || true
            note=""
            left=""
        fi
    fi
    if [ -n "$deferred" ] && [ -n "${_CS_ERROR_MESSAGE:-}" ]; then
        said="$_CS_ERROR_MESSAGE"
        case "$left" in parked|aside) said=$(_unattended_refusal_unkept "$said") ;; esac
        printf "${RED}Error: %s${NC}\n" "$said" >&2 || true
    fi
    if [ -n "$note" ] && { [ -z "$sent" ] || [ "$left" = unparked ]; }; then
        printf '%s\n' "$note" >&2 || true
    fi
}

# Write run/settings.json from run/brief.md, whose ## Sandbox items the
# launch has checked (_unattended_launch_precheck): the guard on PreToolUse
# for the tools that write or run a command (Bash, Monitor, Write, Edit,
# NotebookEdit), on every PermissionRequest, PostToolUse, SubagentStop
# and PreSkillShellCommand,
# each told its role, the run folder and the session directory;
# disableSkillShellExecution, which keeps a skill's or slash command's inline
# !`command` lines from running at all: Claude Code runs one through the
# Bash tool's call after the PreSkillShellCommand hooks, never PreToolUse's,
# and reads the switch from its merged settings, the --settings file
# included (read from the 2.1.332 bundle);
# disableAllHooks false, which keeps those hooks on where the user's,
# project or local settings set it true: Claude Code reads it from its
# merged settings, where this file outranks all three (read from the
# 2.1.332 bundle; a managed tier that turns the hooks off stops the launch,
# _unattended_write_excluded);
# Claude Code's consent to bypassPermissions, which skips its warning
# dialog (it reads skipDangerousModePermissionPrompt from the user, local,
# --settings and managed tiers, read from the 2.1.332 bundle), as nobody is
# here to answer it;
# and the sandbox, which keeps the run's shell off GitHub and every host
# ## Sandbox does not list, lets it write the folders ## Sandbox lists (~
# expanded), and lets a wh call out, which the guard admits only as one bare
# `wh <host> -- <command>` an ## Allowed commands pattern matches. It sets
# false each switch that would open the sandbox which the user's settings
# could otherwise set: Claude Code reads allowAppleEvents, the nested-sandbox
# pair, network.allowAllUnixSockets and network.allowLocalBinding from the
# first tier that sets them, managed, then this file, then the user's, and
# enableWeakerNetworkIsolation from the merged settings, where this file
# outranks the user's (read from the 2.1.332 bundle).
_unattended_write_settings() {  # run_dir, session_dir
    local guard="$HOOKS_DEPLOY_DIR/unattended-guard.sh" items item hosts="" folders=""
    items=$(cs_brief_items "$1/brief.md" Sandbox) || return 1
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        case "$(_unattended_sandbox_kind "$item")" in
            host) hosts="$hosts$item
" ;;
            folder)
                case "$item" in \~/*) item="$HOME/${item#\~/}" ;; esac
                folders="$folders$item
" ;;
            *) error "the ## Sandbox item '$item' in $1/brief.md is neither a host nor a folder, though the launch checked it before writing" ;;
        esac
    done <<EOF
$items
EOF
    cs_write_atomic "$1/settings.json" jq -n \
        --arg pre "$(_sq "$guard") pre $(_sq "$1") $(_sq "$2")" \
        --arg perm "$(_sq "$guard") perm $(_sq "$1") $(_sq "$2")" \
        --arg post "$(_sq "$guard") post $(_sq "$1") $(_sq "$2")" \
        --arg verdict "$(_sq "$guard") verdict $(_sq "$1") $(_sq "$2")" \
        --arg skill "$(_sq "$guard") skill $(_sq "$1") $(_sq "$2")" \
        --arg hosts "$hosts" --arg folders "$folders" --argjson github "$UNATTENDED_DENIED_HOSTS" '
        def lines: split("\n") | map(select(length > 0));
        def hook($matcher; $command; $timeout):
            [{matcher: $matcher, hooks: [{type: "command", command: $command, timeout: $timeout}]}];
        {
            hooks: {
                PreToolUse: hook("Bash|Monitor|Write|Edit|NotebookEdit|Agent"; $pre; 10),
                PermissionRequest: hook(""; $perm; 10),
                PostToolUse: hook(""; $post; 5),
                SubagentStop: hook(""; $verdict; 10),
                PreSkillShellCommand: hook(""; $skill; 10)
            },
            skipDangerousModePermissionPrompt: true,
            disableSkillShellExecution: true,
            disableAllHooks: false,
            sandbox: {
                enabled: true,
                failIfUnavailable: true,
                allowUnsandboxedCommands: false,
                autoAllowBashIfSandboxed: true,
                excludedCommands: ["wh *"],
                allowAppleEvents: false,
                enableWeakerNetworkIsolation: false,
                enableWeakerNestedSandbox: false,
                allowNestedUserNamespaces: false,
                network: {
                    strictAllowlist: true,
                    allowedDomains: ($hosts | lines),
                    deniedDomains: $github,
                    allowAllUnixSockets: false,
                    allowLocalBinding: false
                },
                filesystem: {allowWrite: ($folders | lines)}
            }
        }'
}

# Write the run's files for session <name> from the claimed seed, all but
# state, which the launch writes once the run's items are queued: run/brief.md
# (the seed's brief from the line after <mark>), run/settings.json, start-sha
# (HEAD now), branch (the ref of the branch the worktree has out now), gitdir
# and common (the worktree's git folder and its repository's) and the notes
# folder in <files_dir>. Each write replaces what an
# earlier open of the same seed left before it failed, so a retry converges.
_unattended_write_run() {  # name, session_dir, claim, mark, files_dir
    local run sha branch gitdir common
    run=$(_unattended_run_dir "$1")
    mkdir -p "$run" \
        || error "could not make the run folder $run (seed kept; re-open the session to retry)"
    cs_write_atomic "$run/brief.md" tail -n +"$(($4 + 1))" "$3" \
        || error "could not write the run's brief to $run/brief.md (seed kept; re-open the session to retry)"
    _unattended_write_settings "$run" "$2" \
        || error "could not write the run's settings to $run/settings.json (seed kept; re-open the session to retry)"
    sha=$(git -C "$2" rev-parse HEAD 2>/dev/null) \
        || error "could not read HEAD in $2 for the run's start-sha (seed kept; re-open the session to retry)"
    cs_write_atomic "$run/start-sha" printf '%s\n' "$sha" \
        || error "could not write the run's start-sha to $run/start-sha (seed kept; re-open the session to retry)"
    # The run's branch, the one ref of the base its shell may write
    # (_unattended_write_ref_denies), read from the worktree before the run
    # has touched it and kept where the run cannot change it
    branch=$(git -C "$2" symbolic-ref -q HEAD 2>/dev/null) \
        || error "could not read the branch $2 has out for the run's branch record (seed kept; re-open the session to retry)"
    cs_write_atomic "$run/branch" printf '%s\n' "$branch" \
        || error "could not write the run's branch to $run/branch (seed kept; re-open the session to retry)"
    # The git folders a restart builds the run's deny list under
    # (_unattended_check_git_folders), resolved from the worktree cs has
    # just made, kept where the run cannot change them: the worktree's .git
    # file and the commondir in its folder are the run's to rewrite
    gitdir=$(git -C "$2" rev-parse --absolute-git-dir 2>/dev/null) \
        && gitdir=$(cd -P -- "$gitdir" 2>/dev/null && pwd -P) \
        || error "could not read the git folder of $2 for the run's git folder record (seed kept; re-open the session to retry)"
    common=$(git -C "$2" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
        && common=$(cd -P -- "$common" 2>/dev/null && pwd -P) \
        || error "could not read the repository's git folder of $2 for the run's git folder record (seed kept; re-open the session to retry)"
    cs_write_atomic "$run/gitdir" printf '%s\n' "$gitdir" \
        || error "could not write the run's git folder to $run/gitdir (seed kept; re-open the session to retry)"
    cs_write_atomic "$run/common" printf '%s\n' "$common" \
        || error "could not write the repository's git folder to $run/common (seed kept; re-open the session to retry)"
    cs_mkdir_inside "$5/unattended/notes" \
        || error "could not make the run's notes folder $5/unattended/notes (seed kept; re-open the session to retry)"
}
