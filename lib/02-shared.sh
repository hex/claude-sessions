# ABOUTME: Actor identity, narrative budget, private-dir, transcript-folder, tmux window-title, atomic file rewrite, state-file
# ABOUTME: lock, session-lock reading, remote-control server check and settings.json rewrite code that cs AND its hooks run. build.sh folds this into bin/cs and copies it to hooks/cs-shared.sh.

# Normalize an arbitrary identity string to a filesystem-safe slug.
_slugify() {
    printf '%s' "$1" \
        | tr '[:upper:]' '[:lower:]' \
        | sed 's/[^a-z0-9][^a-z0-9]*/-/g; s/^-//; s/-*$//'
}

# The raw identity driving a session, before slugging. Args: the session root
# (where git config is read) and its meta dir (where the pinned identity lives);
# either may be empty. Precedence: $CS_ACTOR > <meta>/local/identity > git
# user.email > git user.name > "unknown". if/elif/else, not three independent
# tests: a pinned identity file ends the search by EXISTING, so a blank pin
# resolves to "unknown" rather than falling through to git.
cs_actor_raw() {  # session_dir, meta_dir
    local sdir="${1:-}" meta="${2:-}" raw=""
    if [ -n "${CS_ACTOR:-}" ]; then
        raw="$CS_ACTOR"
    elif [ -n "$meta" ] && [ -f "$meta/local/identity" ]; then
        IFS= read -r raw < "$meta/local/identity" || true
    else
        local gitdir="${sdir:-.}"
        raw=$(git -C "$gitdir" config user.email 2>/dev/null || true)
        [ -z "$raw" ] && raw=$(git -C "$gitdir" config user.name 2>/dev/null || true)
    fi
    [ -z "$raw" ] && raw="unknown"
    printf '%s\n' "$raw"
}

# Resolve the current actor as a slug. With a session_dir arg, resolve the
# pinned identity and git config from that dir (callers may run before
# CLAUDE_SESSION_META_DIR is exported). Without, use env + cwd.
cs_actor_slug() {
    local sdir="${1:-}" meta=""
    if [ -n "$sdir" ]; then
        meta="$sdir/.cs"
    else
        meta="${CLAUDE_SESSION_META_DIR:-}"
    fi
    _slugify "$(cs_actor_raw "$sdir" "$meta")"
}

# 128 KiB budget, 64 KiB tail. Every resume reads the whole live narrative,
# and the live file runs from the tail up to the budget between rotations, so
# the pair sets what each resume costs: about 96 KiB on average, near 42k
# tokens (a 171 KB narrative measured about 75k). The busiest session writes
# about 39 KB a day, so the tail holds a day and a half of it and a week or
# more of a quieter session. The Read tool refuses a file over 256 KiB and the
# resume reads the narrative in one call; the budget leaves that much room for
# appends made while the over-budget warning is on screen. The 2:1 ratio keeps rotation infrequent: a
# full tail's worth must accumulate again before the next one.
CS_NARRATIVE_MAX_DEFAULT=131072
CS_NARRATIVE_KEEP_DEFAULT=65536

# A positive integer override, else the default. Empty, non-numeric and zero
# in any spelling (0, 00) all fall back: a zero budget would rotate on every
# run. The zero check runs on the number, not the text, and the number is
# decimal: a leading zero would reach the callers' arithmetic as an octal
# literal, and `08` aborts it. Sixteen digits or more fall back too: bash
# arithmetic wraps past 64 bits, and a wrapped budget is a silent wrong one.
_narrative_budget() {  # value, default
    local n
    case "${1:-}" in ''|*[!0-9]*|????????????????*) echo "$2"; return;; esac
    n=$((10#$1))
    if [ "$n" -gt 0 ]; then echo "$n"; else echo "$2"; fi
}

# The four names under .cs/ that an encrypted session links into its vault;
# see docs/session-layout.md "Encrypted sessions".
# shellcheck disable=SC2034  # read by cs and by the hooks that source this file
CS_VAULT_LINKS="memory plans claude-config private"

# The directory holding a session's cs content files (command log, mail,
# traces). An encrypted session links .cs/private into its vault; any other
# keeps them in .cs/local. Fails, printing nothing, when .cs/private is a link
# whose vault is locked: a writer drops its line rather than write it anywhere
# else in plaintext. Fails the same way for a hook whose session resolved with
# files git tracks in that directory (CS_TRACKED_FILES_META, set by
# cs_resolve_session): nothing git delivered there is read as a queue, mail or
# a rotation, and nothing is added beside it. That answer is one hook run's:
# a value of either name that came in with the environment is dropped here,
# where cs and every hook that reads these files load this file.
unset CS_TRACKED_FILES_META CS_TRACKED_FILES_NOTICE
cs_private_dir() {  # meta_dir
    [ "${CS_TRACKED_FILES_META:-}" != "$1" ] || return 1
    if [ -L "$1/private" ] || [ -e "$1/private" ]; then
        [ -d "$1/private" ] || return 1
        printf '%s\n' "$1/private"
    else
        printf '%s\n' "$1/local"
    fi
}

# True when a walk-away run owns the turn loop: the queue in files_dir (the
# session's private files, as cs_private_dir names them) holds a task and
# queue.state reads armed or draining. An empty queue never runs, whatever
# queue.state records, and an absent state reads idle. Whether the one asking
# is the lead, the only one the drain serves, and whether the queue may be
# written are the caller's to check.
cs_queue_runs() {  # files_dir
    local task state
    for task in "$1"/queue/*; do
        [ -f "$task" ] || continue
        [ -f "$1/queue.state" ] || return 1
        state=$(tr -d '[:space:]' 2>/dev/null < "$1/queue.state") || return 1
        case $state in armed|draining) return 0 ;; esac
        return 1
    done
    return 1
}

# The machine-local directory a hook writes in, .cs/local (an encrypted session
# keeps it beside the vault, not in it). Fails, as cs_private_dir does, for the
# session whose control files git tracks (CS_TRACKED_FILES_META): a hook adds,
# changes and removes nothing a pull delivered or a commit would carry. That
# holds while only vault content is tracked too: the rule is the session's,
# not one directory's.
cs_local_dir() {  # meta_dir
    [ "${CS_TRACKED_FILES_META:-}" != "$1" ] || return 1
    printf '%s\n' "$1/local"
}

_claude_encode_path() {
    local p="$1"
    p="${p//[^A-Za-z0-9]/-}"
    printf '%s' "$p"
}

# Return the path to claude's per-cwd transcript directory. Symlinks in the
# input are resolved via `pwd -P` so the encoding matches claude's own —
# macOS mktemp returns /var/folders/... which is a symlink to
# /private/var/folders/... and claude realpaths cwd before encoding.
# A session with .cs/claude-config runs Claude Code on that config dir, so its
# transcripts live in the dir's projects/. A dangling link (vault locked) still
# names that base: the shared one never holds the session's conversations.
# Otherwise CS_TRANSCRIPTS_DIR overrides the base for tests (also used by
# doctor), then Claude Code's own config dir holds them: CLAUDE_CONFIG_DIR's
# projects/, else ~/.claude/projects. A CLAUDE_CONFIG_DIR naming some
# session's .cs/claude-config was inherited from a claude running in that
# session and says nothing about this one, so the shell's own config dir,
# which the launch keeps in CLAUDE_SECURESTORAGE_CONFIG_DIR (empty for
# ~/.claude), stands in, as it does for the keybindings (_cs_keybindings_file)
# and for the claude the launch starts (_export_session_claude_config), so a
# lookup before that export and one after it read the same dir.
# The Stop hook (stop-notices.sh) reads it too: it refreshes the session's
# conversation index only for a transcript in this folder, the one
# cs -session-history-dirs names.
_claude_project_dir() {
    local cwd="$1" config="${CLAUDE_CONFIG_DIR:-}"
    case "$config" in
        */.cs/claude-config) config="${CLAUDE_SECURESTORAGE_CONFIG_DIR:-}" ;;
    esac
    local resolved base="${CS_TRANSCRIPTS_DIR:-${config:-$HOME/.claude}/projects}"
    resolved=$( (cd -- "$cwd" 2>/dev/null && pwd -P) || printf '%s' "$cwd" )
    if [ -e "$cwd/.cs/claude-config" ] || [ -L "$cwd/.cs/claude-config" ]; then
        base="$cwd/.cs/claude-config/projects"
    fi
    printf '%s/%s\n' "$base" "$(_claude_encode_path "$resolved")"
}

# git, asked about <dir> and the repository that directory sits in, whatever
# the environment says. GIT_DIR and GIT_WORK_TREE name another repository,
# GIT_INDEX_FILE another index (git hands one to every commit hook),
# GIT_COMMON_DIR and GIT_OBJECT_DIRECTORY another store, and
# GIT_CEILING_DIRECTORIES can keep git from finding the repository at all, and
# the four *_PATHSPECS settings change how a pathspec matches (a literal one
# reads ":(icase,literal)..." as a file name). A refusal that asked git under
# any of them would find nothing tracked and let the open, or a hook, go on.
# GIT_CONFIG_COUNT (with its KEY_n/VALUE_n pairs) and GIT_CONFIG_PARAMETERS
# hand git configuration, and a bad value makes every call fail. git speaks
# in the C locale here so a caller can tell "not a repository" from a failure.
# The repository's core.fsmonitor names a command git runs on every ls-files;
# an empty value turns it off, on every git version, so no question asked
# here runs a program the repository's config names.
# Every check that decides whether cs trusts a session's files asks through
# here.
_cs_git_at() {  # dir, git arguments...
    local dir="$1"
    shift
    # Retirement also calls this for settings and vault checks. Preserve
    # its caller locale even when Git launches a hook.
    set -- git -c core.fsmonitor= -C "$dir" "$@"
    case ${_retire_git_locale[0]:-} in
        LC_ALL=*) set -- "${_retire_git_locale[0]}" "$@" ;;
        -u) set -- -u LC_ALL "$@" ;;
        *) set -- -u LANGUAGE LC_ALL=C "$@" ;;
    esac
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY \
        -u GIT_CEILING_DIRECTORIES -u GIT_LITERAL_PATHSPECS -u GIT_GLOB_PATHSPECS \
        -u GIT_NOGLOB_PATHSPECS -u GIT_ICASE_PATHSPECS -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS "$@"
}

# On a Mac, /usr/bin/git is a stub that asks which Xcode is selected and starts
# that Xcode's git, about 15 ms more per call than running it directly. A
# process that makes several git calls (the session-start and autosave hooks,
# a session's launch) calls this once, before its first git call: it asks
# xcrun for the selected git and makes `git` run that for the rest of the
# process, its subshells included. Asked on every run, never saved, so an
# Xcode updated or switched under a running session is followed. git stays the
# one on PATH when that is not /usr/bin/git (a git the person or a test put
# first), when xcrun does not answer, and when its answer is not an executable
# file. Calls through env, exec, xargs or timeout keep PATH's git. One
# difference stays, accepted: the stub hands the programs git starts (hooks,
# filters, aliases) SDKROOT, CPATH, LIBRARY_PATH and MANPATH, and the git run
# directly hands them none.
_cs_use_direct_git() {
    [ "$(command -v git)" = /usr/bin/git ] || return 0
    local found
    found=$(xcrun -f git 2>/dev/null) || return 0
    { [ -n "$found" ] && [ -f "$found" ] && [ -x "$found" ] && [ "$found" != /usr/bin/git ]; } || return 0
    _CS_GIT="$found"
    git() { "$_CS_GIT" "$@"; }
}

# Called only inside the retire subshell. Like _cs_git_at, launch Git
# through env so the shell handling paths never switches back and forth.
_cs_use_retire_git() {
    git() { env "${_retire_git_locale[@]}" git "$@"; }
}

# The directory git's own search would take for the repository by its HEAD,
# looking up from <dir>; fails when the search ends without one. git, asked
# about a directory, takes the nearest directory at or above it that holds a
# .git, or one that itself holds HEAD (beside objects/ and refs/, or a
# commondir naming them), and runs the commands its config names. A clone can
# commit that layout anywhere, with git add -f where its .gitignore hides the
# path, and a committed link can lead into one outside the session (another
# directory a clone made), so it is looked for before git is asked anything.
# The walk is git's: each directory from <dir> up to / is asked, by the
# filesystem and never by how its path is spelled, whether it holds .git (the
# search ends there, finding nothing) or HEAD (found). Any HEAD counts, a dangling
# link too: git accepts a link into refs/ whether or not it leads anywhere. A
# session root without .git is asked like any other directory. Such a root
# is outside the threat a clone or pull brings, so the hooks and verbs that
# ask git at a session root do not walk from it first. A link out of
# the session, a vault mounted elsewhere among them, is walked from where it
# leads up to its first .git or / like any other directory.
# The directory found is printed relative to <session_dir> when it lies below
# it, the session matched by identity (-ef), so a link that spells the
# session's name in another case (pwd -P keeps the case a link spells) still
# names it inside; otherwise its whole path is printed.
_cs_head_on_git_walk() {  # physical dir, session_dir
    local d="$1" up dotgit head
    while :; do
        dotgit=$d/.git
        head=$d/HEAD
        [ ! -e "$dotgit" ] || return 1
        if [ -e "$head" ] || [ -L "$head" ]; then
            break
        fi
        [ -n "$d" ] || return 1
        _cs_parent_path "$d" d || return 1
    done
    local parent
    _cs_parent_path "$d" parent || return 1
    if up=$(_cs_spelling_of_ancestor "$parent" "$2"); then
        up=$up/
        _cs_drop_prefix "$d" "$up" d || return 1
        printf '%s\n' "$d"
    else
        printf '%s\n' "${d:-/}"
    fi
}

# The leading part of the absolute path <dir> that is the directory
# <ancestor>, compared by identity (-ef) and printed as <dir> spells it: <dir>
# itself or one of the directories above it. Fails when none is.
_cs_spelling_of_ancestor() {  # dir, ancestor
    local d="$1"
    while [ -n "$d" ]; do
        if [ "$d" -ef "$2" ]; then
            printf '%s\n' "$d"
            return 0
        fi
        _cs_parent_path "$d" d || return 1
    done
    return 1
}

# What git said on stderr when the same call through _cs_git_at failed, its
# answer discarded. A git that could not be run at all is named in place of
# env's wording: missing (exit 127), or found but not runnable (exit 126).
_cs_git_error_at() {  # dir, git arguments...
    local why rc=0
    why=$(_cs_git_at "$@" 2>&1 >/dev/null) || rc=$?
    case "$rc" in
        127) printf 'git is not installed or not on PATH\n' ;;
        126) printf 'git was found on PATH but could not be run\n' ;;
        *) printf '%s\n' "$why" ;;
    esac
}

# True when git's error output says it found no repository at all, the one
# failure that answers "nothing tracked". The line is looked for anywhere in
# the output: GIT_TRACE and trace2 settings, from the environment or from
# configuration, print their own lines first.
_cs_git_not_a_repo() {  # git's error output
    local line
    while IFS= read -r line; do
        case "$line" in "fatal: not a git repository"*) return 0 ;; esac
    done <<<"$1"
    return 1
}

# git's own complaint, cut to printable characters: its first "fatal:" or
# "error:" line, so trace lines printed before it are passed over, else its
# first line.
_cs_git_complaint() {  # git's error output
    local line why=${1%%$'\n'*}
    while IFS= read -r line; do
        case "$line" in "fatal: "* | "error: "*) why=$line; break ;; esac
    done <<<"$1"
    why=$(printf '%s' "$why" | env LC_ALL=C tr -c '[:print:]' '?' | cut -c1-200) || why=""
    printf '%s\n' "${why:-git failed}"
}

# Says that git could not answer whether it tracks a file in <dir>, in git's
# own words.
_cs_git_cannot_answer() {  # dir, git's error output
    printf 'cs could not ask git whether it tracks a file in .cs/%s: %s\n' "${1##*/}" "$(_cs_git_complaint "$2")"
}

# <name> with every byte but A-Z, a-z, 0-9, ".", "_", "/", "@" and "-"
# replaced by "_", cut to its first <longest> characters when that is given.
# A name a repository chose (a file it tracks, a directory it commits) is
# printed through here, so it never reaches the terminal, or Claude, raw: no
# escape, control byte or newline survives. tr works on bytes in the C locale,
# so each byte of a multibyte character is replaced on its own.
_cs_plain_name() {  # name, [longest]
    if [ -n "${2:-}" ]; then
        printf '%s' "$1" | env LC_ALL=C tr -c 'A-Za-z0-9._/@-' '_' | cut -c1-"$2"
    else
        printf '%s' "$1" | env LC_ALL=C tr -c 'A-Za-z0-9._/@-' '_'
    fi
}

# True when <name> is not empty, holds no "/", and _cs_plain_name, cut at
# 160, leaves it as it is. A name cs offers the user to act on, or hands
# Claude to read, must be one, so the name printed is the file itself, and it
# is one file name: it cannot reach outside the directory it is looked up in.
_cs_is_plain_name() {  # name
    case "$1" in ''|*/*) return 1 ;; esac
    [ "$(_cs_plain_name "$1" 160)" = "$1" ]
}

# Strip C0 control characters (keeping tab and newline) and DEL from stdin, so
# text another session wrote cannot smuggle an escape sequence into this
# session's terminal. cs is multi-session by design — presence, queued tasks and
# mail all cross a session boundary — and the reader does not trust the writer.
# Text a cloned session's repo carries (a file cs -search matches, a recipient
# file age list previews) is cleaned the same way.
# C0 and DEL only: 8-bit C1 (0x80-0x9F, where 0x9B is CSI) is deliberately out
# of scope, because a UTF-8 terminal does not decode raw C1 bytes as controls.
# The C locale reaches tr as an argument of env, never as an assignment the
# shell makes for itself: every caller pipes into this function, so it runs in
# a forked copy of the shell, and a bash linked against libintl (Homebrew's)
# can crash when it changes its own locale there.
_scrub_controls() {
    env LC_ALL=C tr -d '\000-\010\013-\037\177'
}

# Prints the line that says git tracks <tracked> and how to stop: untrack
# <sub>, a path relative to <top>, and commit, both in <top>. The repository
# chose both names and the user is asked to paste the command, so each path is
# quoted for the shell and taken literally by git (a directory named "*" would
# otherwise untrack every file), a path starting with "~" or "=" is spelled
# from the current directory (bash 3.2 leaves the tilde bare, and zsh reads
# =git as git's own path), and so is a repository starting with "-", which
# git -C takes as a path but a reader takes for an option, the commit runs in the
# same repository wherever the command is pasted, and the file name and the
# commit message keep only characters a plain path has. The name also shows in
# the Stop hook's message, a systemMessage, which Claude Code shows the user and
# leaves out of what it sends the model.
cs_untrack_notice() {  # tracked, top, sub
    local shown said top="$2" sub="$3"
    shown=$(_cs_plain_name "$1" 160) || return 1
    said=$(_cs_plain_name "$sub") || return 1
    case "$top" in '~'* | '='* | '-'*) top="./$top" ;; esac
    case "$sub" in '~'* | '='*) sub="./$sub" ;; esac
    printf "%s is tracked in git (per-actor state must stay local). Fix with: git -C %q --literal-pathspecs rm -r --cached -- %q && git -C %q commit -m 'stop tracking %s'\n" \
        "$shown" "$top" "$sub" "$top" "$said"
}

# Says which file git tracks in <dir> and how to stop tracking it; fails,
# printing nothing, when git tracks none there. A git that fails for any
# reason but "not a git repository" has not said that: the function then
# prints why and succeeds, so every caller refuses. Asked of the directory itself,
# in whichever repository lists it, so a link to a tracked directory is seen
# through; asked from the repository's top with a case-insensitive pattern, so
# a case variant of the name (.cs/LOCAL, which a case-insensitive volume puts
# in .cs/local) is seen too. A directory in no repository, a vault mounted from
# elsewhere, has nothing tracked. A directory that is gone can still hold files
# the index lists (the next checkout brings them back), so it is asked of the
# nearest directory that exists, with the missing part added to the pattern; a
# link that leads nowhere (a locked vault) holds nothing git lists.
# <session_dir> is the session as its caller names it, printed in place of the
# repository's own path when the two are one directory. A directory that holds
# the session's own files is named, with no command: untracking it would
# untrack the project, whatever case the link spells the session's name in. A
# directory laid out like a repository where git's own search from the one
# asked about would find it, inside the session or out of it, is named before
# git is asked anything. One inside the session is named relative to it, with
# the HEAD to delete; one outside it is named by its whole path with no delete
# advice, since it can be the user's own repository (a session inside a bare
# repository or a checkout's .git, or a bare repository that is the session
# directory itself, which counts as outside).
cs_tracked_files_notice() {  # dir, session_dir
    local real top prefix tracked status why failed meta sub rest n layout here="$1" missing=""
    while [ ! -e "$here" ] && [ ! -L "$here" ]; do
        case "$here" in */?*) ;; *) return 1 ;; esac
        missing="/${here##*/}$missing"
        here=${here%/*}
    done
    # The x keeps a trailing newline in a name that $( ) drops; -- keeps a
    # name starting with "-" from reading as cd's option, a cd that fails
    # into "nothing tracked".
    real=$(cd -P -- "$here" 2>/dev/null && pwd -P && printf x) || return 1
    real=${real%$'\n'x}
    if layout=$(_cs_head_on_git_walk "$real" "$2"); then
        # A whole path is printed uncut, so it still names the directory.
        case "$layout" in
            /*)
                layout=$(_cs_plain_name "$layout") || return 1
                printf '%s holds HEAD, so git takes it for a repository and would run commands its config names. Run cs -rm to remove the session.\n' \
                    "$layout"
                ;;
            *)
                layout=$(_cs_plain_name "$layout" 160) || return 1
                printf '%s holds HEAD, so git takes it for a repository and would run commands its config names (cs state must be a plain directory inside the session). Delete %s/HEAD, or cs -rm the session.\n' \
                    "$layout" "$layout"
                ;;
        esac
        return 0
    fi
    # The repository's top and the directory's place in it, one line each from
    # one git: two newlines in all, unless a name holds one, and then each is
    # asked on its own.
    if ! top=$(_cs_git_at "$real" rev-parse --show-toplevel --show-prefix 2>/dev/null && printf x); then
        why=$(_cs_git_error_at "$real" rev-parse --show-toplevel --show-prefix)
        ! _cs_git_not_a_repo "$why" || return 1
        _cs_git_cannot_answer "$1" "$why"
        return 0
    fi
    case "$top" in
        *$'\n'*$'\n'*$'\n'*)
            failed=""
            top=$(_cs_git_at "$real" rev-parse --show-toplevel 2>/dev/null && printf x) || failed=--show-toplevel
            [ -n "$failed" ] || prefix=$(_cs_git_at "$real" rev-parse --show-prefix 2>/dev/null && printf x) \
                || failed=--show-prefix
            if [ -n "$failed" ]; then
                why=$(_cs_git_error_at "$real" rev-parse "$failed")
                _cs_git_cannot_answer "$1" "$why"
                return 0
            fi
            top=${top%$'\n'x}
            prefix=${prefix%$'\n'x}
            ;;
        *)
            prefix=${top#*$'\n'}
            prefix=${prefix%$'\n'x}
            top=${top%%$'\n'*}
            ;;
    esac
    [ -z "$missing" ] || prefix="$prefix${missing#/}/"
    real="$real$missing"
    # :(icase): a case-insensitive checkout (macOS by default) puts a
    # committed .cs/LOCAL/pre-open at .cs/local/pre-open on disk, where a
    # case-sensitive pathspec would never see it.
    # The reader stops at the first entry, so git may die of SIGPIPE behind a
    # found one; its status counts only when nothing was found.
    tracked=$(_cs_git_at "$top" ls-files -z -- ":(icase,literal)${prefix:-.}" 2>/dev/null \
        | { IFS= read -r -d '' first || exit 0; printf '%sx' "$first"; }
        printf '/%s' "${PIPESTATUS[0]}") || return 1
    status=${tracked##*/}
    tracked=${tracked%/*}
    tracked=${tracked%x}
    if [ -z "$tracked" ]; then
        [ "$status" != 0 ] || return 1
        why=$(_cs_git_error_at "$top" ls-files -z -- ":(icase,literal)${prefix:-.}")
        _cs_git_cannot_answer "$1" "$why"
        return 0
    fi
    meta=$(cd -P -- "$2/.cs" 2>/dev/null && pwd -P && printf x) && meta=${meta%$'\n'x}
    if _cs_spelling_of_ancestor "$meta" "$real" >/dev/null; then
        printf "%s leads to a directory that holds this session's own files, where git tracks %s (per-actor state must stay local). Make %s a directory of its own.\n" \
            ".cs/${1##*/}" "$(_cs_plain_name "$tracked" 160)" ".cs/${1##*/}"
        return 0
    fi
    # The path to untrack, spelled as the index has it: a case variant is
    # removed under its own name.
    n=0 rest=$prefix
    while [ -n "$rest" ]; do n=$((n + 1)); rest=${rest#*/}; done
    sub="" rest=$tracked
    while [ "$n" -gt 0 ]; do
        sub="$sub${sub:+/}${rest%%/*}"
        rest=${rest#*/}
        n=$((n - 1))
    done
    [ ! "$top" -ef "$2" ] || top="$2"
    cs_untrack_notice "$tracked" "$top" "${sub:-.}"
}

# The same, for the directories that hold a session's cs content files:
# .cs/private once that name exists, and .cs/local always (the hooks read the
# rotation kick and the session's ids there either way).
cs_files_tracked_notice() {  # meta_dir, session_dir
    if [ -L "$1/private" ] || [ -e "$1/private" ]; then
        cs_tracked_files_notice "$1/private" "$2" && return 0
    fi
    cs_tracked_files_notice "$1/local" "$2"
}

# Says what an unusable .cs/private is, for an error message: the vault it
# points at, as a plain name (a clone can commit the link), or that it is not
# a directory at all.
cs_private_state() {  # meta_dir
    if [ -L "$1/private" ]; then
        printf 'points at %s\n' "$(_cs_plain_name "$(readlink "$1/private")" 160)"
    else
        printf 'is not a directory\n'
    fi
}

# The rotation handoff store: .cs/private/handoffs in an encrypted session,
# .cs/handoffs in every other. Fails, like cs_private_dir, while .cs/private
# dangles: a locked vault has no handoffs to offer or consume.
cs_handoff_dir() {  # meta_dir
    if [ -L "$1/private" ] || [ -e "$1/private" ]; then
        [ -d "$1/private" ] || return 1
        printf '%s\n' "$1/private/handoffs"
    else
        printf '%s\n' "$1/handoffs"
    fi
}

# True when a handoff file's YAML frontmatter (line 1 "---" through the next
# "---") carries status: unconsumed. Scoped to the frontmatter so a body that
# quotes the contract line flush-left, as the rotate skill's own doc does,
# cannot match. The launch path, the SessionStart hook and the Stop hook's
# drain all ask it of the handoff the pending-handoff marker names.
_handoff_is_unconsumed() {  # handoff_file
    awk '
        NR==1 {
            if ($0 != "---") { rc=1; closed=1; exit }
            next
        }
        !closed && $0 == "---" { rc = (matched ? 0 : 1); closed=1; exit }
        !closed && $0 == "status: unconsumed" { matched=1 }
        END { if (!closed) rc=1; exit rc }
    ' "$1" 2>/dev/null
}

# Names a tmux window after every cs session running in its panes: "cs: a | b",
# in pane order, each name once. Under iTerm's tmux integration the window name
# is the tab's title, and one window holds every pane of a tab, so a single
# session writing its own name took the tab from the other. Each pane records
# its session in the pane option @cs_session; an empty name releases the pane.
# A named window is locked against Claude Code's own titles, as the launch
# locks it: a /clear releases the window and claims it back, and the claim must
# lock it again. With no cs session left it names itself again. Every tmux call
# is best-effort: a title must never fail a launch or a hook. The claim, the
# read of every claim and the rename run under the window's lock, since panes
# claim at the same moment (a layout restore, two /clears) and a rename written
# from a read before another pane's claim would drop that pane's name.
cs_tmux_title_window() {  # pane, session name ("" releases the pane)
    local pane="$1" name="$2" names lock
    [ -n "$pane" ] || return 0
    lock=$(_cs_tmux_title_lock_path "$pane")
    [ -z "$lock" ] || _cs_lock "$lock" || lock=""
    if [ -n "$name" ]; then
        tmux set-option -p -t "$pane" @cs_session "$name" 2>/dev/null || true
    else
        tmux set-option -p -u -t "$pane" @cs_session 2>/dev/null || true
    fi
    names=$(tmux list-panes -t "$pane" -F '#{@cs_session}' 2>/dev/null \
        | awk 'NF && !seen[$0]++ { out = out (out == "" ? "" : " | ") $0 } END { print out }') || names=""
    if [ -n "$names" ]; then
        tmux rename-window -t "$pane" "cs: $names" 2>/dev/null || true
        tmux set-window-option -t "$pane" allow-rename off 2>/dev/null || true
        tmux set-window-option -t "$pane" allow-set-title off 2>/dev/null || true
    else
        tmux set-window-option -t "$pane" automatic-rename on 2>/dev/null || true
        tmux set-window-option -t "$pane" allow-rename on 2>/dev/null || true
        tmux set-window-option -t "$pane" allow-set-title on 2>/dev/null || true
    fi
    _cs_unlock "$lock"
    _cs_iterm_tab_title "$pane"
}

# Under iTerm's tmux integration the tab shows a title iTerm keeps for itself:
# tmux window renames never reach it, and only iTerm's Python API sets it.
# Hands the window to cs-iterm-tab.py in the background, after the lock is
# released, since the helper takes about a second and reads the claims itself
# when it runs. Its output is discarded and nothing waits on it, so a machine
# without iTerm's API or the iterm2 python module goes without the tab title
# and nothing else.
_cs_iterm_tab_title() {  # pane
    local helper window
    [ "${LC_TERMINAL:-}" = iTerm2 ] && [ -z "${CS_NO_ITERM2:-}" ] || return 0
    helper="${CS_HOOKS_DIR:-$HOME/.claude/hooks/cs}/cs-iterm-tab.py"
    [ -f "$helper" ] && command -v python3 >/dev/null 2>&1 || return 0
    window=$(tmux display-message -p -t "$1" '#{window_id}' 2>/dev/null) || return 0
    ( python3 "$helper" "$window" </dev/null >/dev/null 2>&1 & )
}

# Prints the lock file of a pane's window, one per tmux server and window
# under $TMPDIR, which cs_tmux_title_window takes through _cs_lock in its own
# process. A call is a few tmux round trips (385 ms measured on a loaded
# machine, so six panes queue for two seconds), and past the wait the title
# is written without the lock, as a title must never stall a hook. Prints
# nothing when tmux cannot name the window.
_cs_tmux_title_lock_path() {  # pane
    local key
    key=$(tmux display-message -p -t "$1" '#{socket_path}#{window_id}' 2>/dev/null) || key=""
    [ -n "$key" ] || return 0
    printf '%s\n' "${TMPDIR:-/tmp}/cs-title-$(printf '%s' "$key" | tr -c 'A-Za-z0-9@_.-' '_').mutex.lock"
}

# The one lock cs and its hooks take wherever two processes may write the
# same thing at once (a window title, the state file, settings.json): flock(2)
# on a lock file. The kernel ties the lock to the open file and drops it when
# the last descriptor on that file closes, so a holder that dies, however it
# dies, has released it, and no process ever judges another one dead. Bash
# 3.2 has no flock, so bash opens the file on fd 9 and a short perl process
# locks the descriptor it inherits; the lock stays with bash's descriptor
# once perl exits. That shape sets the contract:
# - fd 9 is the lock's, so a process holds one lock at a time. A second take
#   while one is held is refused: opening fd 9 again would drop the first.
# - A lock taken inside $(...) or ( ) belongs to that subshell and is gone
#   when it exits, so the process that does the work takes the lock.
# - A child started while holding inherits fd 9. Release unlocks the open
#   file itself before closing fd 9, so a child still running cannot keep the
#   lock past the release; a holder killed outright keeps it until every
#   child that inherited fd 9 has exited.
# - The path must be a regular file, or absent, when it is created. A
#   directory, symlink, fifo or anything else is refused at once with a line
#   on stderr, and a link is never followed: bash opens the file itself (a
#   descriptor perl opened would close when perl exits), so a link is refused
#   before the open, and perl then checks that the path names the very
#   regular file fd 9 has open. Only a link swapped in between those two
#   steps, by a live process of the same user, is followed, and the lock is
#   then refused.
# - The file is never removed, but by cs -uninstall, which removes
#   ~/.claude/settings.json.mutex.lock while it holds it: a removed lock file
#   lets the next taker lock a fresh file while a waiter locks the removed one.
#   A taker that finds the path gone after it opened the file, or naming
#   another file once it holds the lock, lets it go and takes the lock on the
#   file the path names, trying three times in all.
# - A directory that is missing, or cannot take a new file, refuses at once.
# - A live holder is waited for, but for no more than the seconds the second
#   argument names, five when it is absent (zero tries once and waits for no
#   one): past that the caller goes ahead without the lock or gives up, as it
#   chooses, since a launch or a hook must never stall on a lock a stray
#   process holds.
# - Without perl nothing is locked, and a line on stderr says so.
# Returns 0 holding the lock; 1 when a live holder kept it past the wait;
# 2 when cs cannot lock it at all. A line on stderr gives the reason for a
# lock that is no regular file, a missing perl, or a lock this process
# already holds; a lock file that cannot be opened, a perl that fails, and
# a path that kept naming another file return 2 with nothing printed.
_cs_lock() {  # lock file, [seconds to wait for a live holder]
    local lock="$1" wait="${2:-5}" rc
    if [ -n "${_CS_LOCK_HELD:-}" ]; then
        echo "cs: cannot lock $lock: this process already holds $_CS_LOCK_HELD" >&2
        return 2
    fi
    if ! command -v perl >/dev/null 2>&1; then
        echo "cs: cannot lock $lock: perl not found" >&2
        return 2
    fi
    for _ in 1 2 3; do
        if [ -L "$lock" ] || { [ -e "$lock" ] && [ ! -f "$lock" ]; }; then
            echo "cs: cannot lock $lock: not a regular file" >&2
            return 2
        fi
        { exec 9<>"$lock"; } 2>/dev/null || return 2
        rc=0
        perl -e "$_CS_LOCK_PERL" "$wait" "$lock" || rc=$?
        case "$rc" in
            0)
                _CS_LOCK_HELD="$lock"
                _CS_LOCK_SUBSHELL=$BASH_SUBSHELL
                return 0
                ;;
            1)
                exec 9<&-
                return 1
                ;;
            2)
                exec 9<&-
                echo "cs: cannot lock $lock: not a regular file" >&2
                return 2
                ;;
            3) exec 9<&- ;;
            *)
                exec 9<&-
                return 2
                ;;
        esac
    done
    return 2
}

# _cs_lock's perl, run on the lock file with bash's fd 9 open on it. Exits 0
# holding the lock; 1 after the seconds $ARGV[0] names of a live holder; 2 when the path
# ($ARGV[1], last so a test can tell this perl by its argument) is
# not the regular file fd 9 has open (a link, or another type); 3 when the
# path names another regular file than fd 9 has, or nothing at all, so the
# caller opens the path again; 4 when it cannot use fd 9. The seconds are read from the clock, not
# counted in polls: a starved CPU wakes each 50 ms poll late, and a hundred
# late polls would wait twice as long as promised. The clock is the
# monotonic one, so a wall-clock step during the wait (NTP, a manual date
# change) neither ends it early nor stretches it.
_CS_LOCK_PERL='
use Fcntl qw(:flock);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
sub now { return clock_gettime(CLOCK_MONOTONIC); }
open(my $fd, "+<&=", 9) or exit 4;
my @held = stat($fd);
exit 2 unless @held && -f _;
sub path_names_held {
    my @path = lstat($ARGV[1]);
    return @path && -f _ && $path[0] == $held[0] && $path[1] == $held[1];
}
my @path = lstat($ARGV[1]);
exit 3 if !@path && $!{ENOENT};
exit 2 unless @path && -f _;
exit 3 unless path_names_held();
my $deadline = now() + $ARGV[0];
while (1) {
    if (flock($fd, LOCK_EX | LOCK_NB)) {
        exit 0 if path_names_held();
        flock($fd, LOCK_UN);
        exit 3;
    }
    my $left = $deadline - now();
    exit 1 if $left <= 0;
    select(undef, undef, undef, $left < 0.05 ? $left : 0.05);
}
'

# Release the lock this process holds on <lock file>. Any other path, an
# empty one, or a lock the parent took, seen from a subshell, is left alone.
_cs_unlock() {  # lock file ("" when none was held)
    [ -n "$1" ] && [ "$1" = "${_CS_LOCK_HELD:-}" ] && [ "${_CS_LOCK_SUBSHELL:-}" = "$BASH_SUBSHELL" ] || return 0
    perl -e 'use Fcntl qw(:flock); open(my $fd, "+<&=", 9) or exit 1; flock($fd, LOCK_UN) or exit 1' \
        || echo "cs: could not unlock $1; closing it instead" >&2
    exec 9<&-
    _CS_LOCK_HELD=""
}

# The OS's words for why lock file <lock>, which _cs_lock could not take
# and printed no reason for, cannot be opened or made: nothing for a link
# or a path that is no regular file, about which _cs_lock says why itself,
# nor for one that opens. Makes nothing but the lock file itself.
_cs_lock_open_error() {  # lock file
    local err
    if [ -L "$1" ]; then
        return 0
    elif [ -e "$1" ]; then
        [ -f "$1" ] || return 0
        err=$( { : 8<>"$1"; } 2>&1 ) && return 0
    else
        err=$( { set -C; : > "$1"; } 2>&1 ) && return 0
    fi
    printf '%s\n' "${err##*: }"
}

# The seats of a session. One claude and one codex can have a session open at
# the same time, each holding a lock file of its own:
#   claude  .cs/session.lock       cs <name>, and cs <name> --remote
#   codex   .cs/local/codex.lock   cs <name> --codex
# Either file holds one pid, read by cs_seat_pid's rule, and is taken and let
# go under .cs/session.mutex.lock (lib/15-lock.sh). Outside the helpers here
# and in lib/15-lock.sh nothing reads a lock file by its path: a reader that
# asks whether anyone works in a session calls live_lock_pid, and one that
# asks about one agent names its seat to cs_seat_pid.

# Print the lock file of a seat. Exit 1, with a line on stderr, for a seat
# that does not exist.
cs_seat_file() {  # meta_dir, claude|codex
    case "$2" in
        claude) printf '%s\n' "$1/session.lock" ;;
        codex) printf '%s\n' "$1/local/codex.lock" ;;
        *) echo "cs_seat_file: no such seat: $2" >&2; return 1 ;;
    esac
}

# Print the text a seat's lock file holds, whatever it is (empty if none).
read_lock_pid() {  # meta_dir, claude|codex
    local f
    f=$(cs_seat_file "$1" "$2") || return 1
    [ -f "$f" ] || return 0
    cat "$f" 2>/dev/null || true
}

# Whether $1, a string of decimal digits with no leading zero, is a pid this
# machine can have: 1 to 2147483647, a pid_t. A larger number is not one kill
# can ask about: bash's builtin and macOS's /bin/kill refuse it, and procps
# kill on Linux truncates it to a pid_t and answers for whatever process that
# is. cs_seat_pid and doctor's integrate-lock check decide the range here;
# seat_pid in bin/cs-secrets, which cannot source this file, keeps the same
# two clauses.
_cs_pid_in_range() {  # digits
    [ -n "$1" ] && [ "${#1}" -le 10 ] && [ "$1" -le 2147483647 ]
}

# Print the pid a seat's lock names when that process is running on this
# machine; print nothing otherwise. The rule: the lock's text, surrounding
# whitespace removed, is a decimal number from 1 to 2147483647 (a pid_t;
# leading zeros allowed) and kill -0 reaches it. "0" and "-1" name process
# groups, not a process, and a larger number wraps on Linux. Every reader of
# a session lock in cs and in its hooks decides "running" here. Twin of
# seat_pid in bin/cs-secrets, which cannot source this file; the two keep
# this rule together. Exit 0 whether or not the seat is held, 1 for a seat
# that does not exist.
cs_seat_pid() {  # meta_dir, claude|codex
    local text pid
    text="$(read_lock_pid "$1" "$2")" || return 1
    text="${text#"${text%%[![:space:]]*}"}"
    text="${text%"${text##*[![:space:]]}"}"
    case "$text" in
        ''|*[!0-9]*) return 0 ;;
    esac
    pid="${text#"${text%%[!0]*}"}"
    _cs_pid_in_range "$pid" || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    echo "$pid"
}

# Print the pid of the process that has the session open, in EITHER seat:
# the claude's when one is there, else the codex's; nothing when both seats
# are empty. This is the question of everything that would remove, move or
# take over a session. A reader that acts on one agent's lock, or that leaves
# out its own, asks cs_seat_pid for each seat instead: this answer hides a
# codex behind a claude. Exit 0.
live_lock_pid() {  # meta_dir
    local seat pid
    for seat in claude codex; do
        pid=$(cs_seat_pid "$1" "$seat")
        [ -n "$pid" ] || continue
        echo "$pid"
        return 0
    done
}

# Say who has a session open, for a refusal that has a person close it:
#   pid N                     claude alone
#   Codex pid N               codex alone
#   Claude pid N, Codex pid M both
# and nothing when both seats are empty. <word> takes the place of "pid" in a
# message that spells it PID. Twin of live_seats in bin/cs-secrets. Exit 0.
cs_live_seats() {  # meta_dir, [word]
    local word="${2:-pid}" claude codex
    claude=$(cs_seat_pid "$1" claude)
    codex=$(cs_seat_pid "$1" codex)
    if [ -n "$claude" ] && [ -n "$codex" ]; then
        echo "Claude $word $claude, Codex $word $codex"
    elif [ -n "$codex" ]; then
        echo "Codex $word $codex"
    elif [ -n "$claude" ]; then
        echo "$word $claude"
    fi
}

# True when a session has a lock file, whoever it names. Starts no process, so
# a listing of many sessions asks this before live_lock_pid.
cs_has_lock_file() {  # meta_dir
    [ -f "$1/session.lock" ] || [ -f "$1/local/codex.lock" ]
}

# What the agent in <seat> has yet to hear about the other seat. <seat> is the
# hearer's own. Sets two variables in the calling shell and prints nothing, so
# it is called directly, never in $(...):
#   CS_SEAT_NEWS      the text for the agent, empty when there is nothing to say
#   CS_SEAT_NEWS_PID  the live pid in the other seat it was made for, 0 for none
# What the agent heard last is .cs/local/seat-told.<seat>, one line:
#   <conversation id> <pid of the other seat, or 0>
# A missing file, and one that names another conversation, read as 0:
#   heard   now          text
#   0       nobody       none
#   0       a pid        the other has joined
#   a pid   the same     none
#   a pid   another pid  the other has joined (it closed and opened again)
#   a pid   nobody       the other has left
# The hook gives the text to its agent first and then calls cs_seat_news_told
# with CS_SEAT_NEWS_PID, so a hook that is killed says it twice, never not at
# all. Exit 0; 1 for a seat that does not exist, with both variables empty.
# shellcheck disable=SC2034  # both are read by the hooks that call it
cs_seat_news() {  # meta_dir, claude|codex, conversation id
    local other told="" heard=0 name
    CS_SEAT_NEWS="" CS_SEAT_NEWS_PID=""
    case "$2" in
        claude) other=codex name=Codex ;;
        codex) other=claude name="Claude Code" ;;
        *) echo "cs_seat_news: no such seat: $2" >&2; return 1 ;;
    esac
    CS_SEAT_NEWS_PID=$(cs_seat_pid "$1" "$other")
    CS_SEAT_NEWS_PID=${CS_SEAT_NEWS_PID:-0}
    if [ -f "$1/local/seat-told.$2" ]; then
        { IFS= read -r told < "$1/local/seat-told.$2"; } 2>/dev/null || true
        [ "${told% *}" != "$3" ] || heard=${told##* }
    fi
    [ "$heard" != "$CS_SEAT_NEWS_PID" ] || return 0
    if [ "$CS_SEAT_NEWS_PID" = 0 ]; then
        CS_SEAT_NEWS="$name has closed this session. What it changed and did not commit is still in the folder."
        return 0
    fi
    CS_SEAT_NEWS="$name has this session open beside you, in the same folder."
    case "$2" in
        claude) CS_SEAT_NEWS="$CS_SEAT_NEWS Send it work with cs -msg --codex \"<text>\", or cs -msg --codex - with the text on stdin; its answer comes back to you as mail." ;;
        codex) CS_SEAT_NEWS="$CS_SEAT_NEWS A prompt whose last line starts with [cs request is work it sent you: your last message of that turn goes back to it by itself." ;;
    esac
    CS_SEAT_NEWS="$CS_SEAT_NEWS A file one of you changed and has not committed is refused to the other, so commit your own files by path: git commit -- <files>."
}

# Record what the agent in <seat> has just heard: the pid cs_seat_news left in
# CS_SEAT_NEWS_PID. Exit 0 when it is recorded, else 1, and the agent hears it
# again at its next prompt. Nothing is written while git tracks the session's
# control files (cs_local_dir).
cs_seat_news_told() {  # meta_dir, claude|codex, conversation id, pid or 0
    local dir
    dir=$(cs_local_dir "$1") || return 1
    cs_write_atomic "$dir/seat-told.$2" printf '%s %s\n' "$3" "$4"
}

# Claim files for <seat> before it edits them, or say which of them the agent
# in the other seat has changed and not committed. Both agents' hooks call it
# before an edit, with every path of that edit, each absolute. It reads and
# writes .cs/local/edits, one line per claim, only ever appended to:
#   <seat> TAB <HEAD's blob of the path, or -> TAB <absolute path>
# The last line of a path names its owner. A path is the other's when that
# line is the other seat's, HEAD still holds the blob it names, git status
# shows the path changed, and the other seat is live.
# Exit status and output:
#   0  every path is claimed for <seat>, or needs no claim; nothing is printed
#   1  at least one path is the other's; the reason is on stdout, for the
#      agent to read, and nothing is claimed for any path of the call
#   2  it could not tell (git failed, the log cannot be written, a path that
#      is not absolute or holds a line break); nothing is printed on stdout.
#      The hook lets the edit through
# So a hook refuses an edit on status 1 with text, and on nothing else.
# A path under the session's .cs/ and one in no git repository need no claim.
# A path is recorded by the folder git resolves it to, so a link to a folder
# or to the file, a relative spelling joined to the folder it is relative to,
# and the letter case a folder was typed in reach the same line; the letter
# case of the file's own name is taken as given. Whether a path lies under .cs/ is asked of that folder too, so ".."
# and a link lead no file past the guard. Not seen: files a shell command
# changes, and files git ignores, which no commit could free. A path with
# changes nobody claimed goes to the seat that claims it. Between a claim and
# the write it was made for (a permission question can stand between them) the
# path has no change to protect, and the other agent can claim it.
cs_edit_claim() {  # meta_dir, claude|codex, absolute path...
    local dir other
    case "$2" in
        claude) other=codex ;;
        codex) other=claude ;;
        *) echo "cs_edit_claim: no such seat: $2" >&2; return 2 ;;
    esac
    dir=$(cs_local_dir "$1") && [ -d "$dir" ] || return 2
    # Alone, nobody else reads or writes a claim, and the lock costs a fork
    # or two on every edit.
    if [ -n "$(cs_seat_pid "$1" "$other")" ]; then
        _cs_with_state_lock "$dir/edits" _cs_edit_claim_paths "$dir/edits" "$other" "$@"
    else
        _cs_edit_claim_paths "$dir/edits" "" "$@"
    fi
}

# cs_edit_claim's work, under the lock when the other seat is live.
_cs_edit_claim_paths() {  # log, other seat when it is live, meta_dir, seat, path...
    local log="$1" other="$2" meta="$3" seat="$4" path folder rest left part links where up blob last name theirs="" tab=$'\t' nl=$'\n'
    local claims=()
    shift 4
    for path in "$@"; do
        case "$path" in *"$nl"*) return 2 ;; /*) ;; *) return 2 ;; esac
        # The path from its root on, a name at a time: folder is what exists,
        # which the kernel leads through links and "..", and rest what does not
        # exist below it, where ".." takes back the name before it. A link that
        # leads to a file is followed to that file, which is what the edit
        # changes; links that lead in a circle end at the 40th.
        folder="" rest="" left="${path#/}/" links=0
        while [ -n "$left" ]; do
            part=${left%%/*} left=${left#*/}
            case "$part" in
                ''|.) ;;
                ..) if [ -n "$rest" ]; then rest=${rest%/*}; else folder="$folder/.."; fi ;;
                *)
                    if [ -n "$rest" ]; then
                        rest="$rest/$part"
                    elif [ -d "$folder/$part" ]; then
                        folder="$folder/$part"
                    elif [ -L "$folder/$part" ] && [ "$links" -lt 40 ]; then
                        links=$((links + 1))
                        # The slash keeps a line break at the target's end,
                        # which the substitution would drop.
                        part=$(readlink "$folder/$part" && echo /) || return 2
                        part=${part%"$nl/"}
                        case "$part" in
                            *"$nl"*) return 2 ;;
                            /*) folder="" left="${part#/}/$left" ;;
                            *) left="$part/$left" ;;
                        esac
                    else
                        rest="/$part"
                    fi
                    ;;
            esac
        done
        folder=${folder:-/} rest=${rest#/}
        # A folder is no file to edit.
        [ -n "$rest" ] || continue
        where=$(_cs_git_at "$folder" rev-parse --show-toplevel --show-prefix 2>/dev/null) || continue
        path="${where%%"$nl"*}/"
        case "$where" in *"$nl"*) path="$path${where#*"$nl"}" ;; esac
        # A link can lead into a folder with a line break in its name.
        case "$path" in *"$nl"*) return 2 ;; esac
        up=${path%/}
        while [ -n "$up" ] && ! [ "$up" -ef "$meta" ]; do up=${up%/*}; done
        [ -z "$up" ] || continue
        path="$path$rest"
        blob=$(_cs_git_at "$folder" rev-parse -q --verify "HEAD:./$rest" 2>/dev/null) || blob=-
        last=""
        if [ -f "$log" ]; then
            last=$(CS_EDIT_PATH="$path" env LC_ALL=C awk '
                BEGIN { path = ENVIRON["CS_EDIT_PATH"] }
                { a = index($0, "\t"); b = a + index(substr($0, a + 1), "\t") }
                a && b > a && substr($0, b + 1) == path { last = substr($0, 1, b - 1) }
                END { print last }' "$log") || return 2
        fi
        if [ -n "$other" ] && [ "$last" = "$other$tab$blob" ]; then
            where=$(_cs_git_at "$folder" --no-optional-locks --literal-pathspecs status --porcelain --untracked-files=normal -- "./$rest" 2>/dev/null) || return 2
            [ -z "$where" ] || { theirs="$theirs$nl  $path"; continue; }
        fi
        [ "$last" = "$seat$tab$blob" ] || claims+=("$seat$tab$blob$tab$path")
    done
    if [ -n "$theirs" ]; then
        case "$other" in codex) name=Codex ;; *) name="Claude Code" ;; esac
        printf '%s has changed and not committed:%s\n' "$name" "$theirs"
        printf 'Until %s commits them they are not yours to edit, and nothing of this edit was made. Work on something else, or ' "$name"
        case "$other" in
            codex) printf '%s\n' 'ask Codex to commit them (cs -msg --codex "<text>"), or ask the user.' ;;
            *) printf '%s\n' 'say in your answer that you need them.' ;;
        esac
        return 1
    fi
    [ "${#claims[@]}" -gt 0 ] || return 0
    cs_append_inside "$log" printf '%s\n' "${claims[@]}" 2>/dev/null || return 2
}

# The requests Claude sent this session's Codex and has no answer to yet. Each
# is .cs/local/codex-requests/<id>.json, one JSON object:
#   id            the id of the mail that carried it (digits and dashes), as in
#                 the file name, and as Codex reads it: the queued text ends
#                 with a line that starts "[cs request <id>]"
#   thread        that mail's thread, which the answer joins
#   conversation  the Codex conversation it was queued in
#   turn          the turn working on it, null until that conversation takes it
#   owner         the pid of the cs whose codex runs that turn, null until then
#   closed        true once Claude was told that Codex closed before taking it
# cs -msg --codex writes a record; cs -msg --codex-answer removes it.

# Print the id of each request of <conversation>, a line each, oldest first:
# those bound to <turn>, or every one of the conversation when no turn is
# given. For Codex's hook: at Stop with the turn that ended, at SessionEnd
# without one. Exit 0, also with nothing to print.
cs_codex_requests_of() {  # meta_dir, conversation id, [turn id]
    local dir file
    dir=$(cs_local_dir "$1") || return 0
    for file in "$dir"/codex-requests/*.json; do
        [ -f "$file" ] && [ ! -L "$file" ] || continue
        # The name is the id: what the document says of itself is not used, so
        # nothing in it can name another file.
        jq -e --arg conversation "$2" --arg turn "${3:-}" \
            '.conversation == $conversation and ($turn == "" or .turn == $turn)' "$file" > /dev/null 2>&1 || continue
        file=${file##*/} file=${file%.json}
        case "$file" in *[!0-9-]*) continue ;; esac
        printf '%s\n' "$file"
    done
}

# Bind the requests a prompt carries to the turn that begins with it. For
# Codex's hook, at every prompt: each request of <conversation> that no turn
# has taken, and whose "[cs request <id>]" stands in <prompt>, gets <turn>.
# Prints the id of each request of the conversation that an EARLIER turn took
# and never answered, a line each: that turn was interrupted, and the hook
# answers it with cs -msg --codex-answer <id> --interrupted, which leaves a
# request to another codex that still runs the turn. An id is looked up in the
# prompt, never read out of it. The turn's codex is the one under CS_LEAD_PID.
# Exit 0; 1 without a conversation or a turn, or when a record could not be
# written.
cs_codex_requests_bind() {  # meta_dir, conversation id, turn id, prompt
    local dir
    [ -n "$2" ] && [ -n "$3" ] || return 1
    dir=$(cs_local_dir "$1") || return 0
    # Most prompts find no request, and the lock costs a fork or two.
    [ -n "$(cs_codex_requests_of "$1" "$2")" ] || return 0
    _cs_with_state_lock "$dir/codex-requests" _cs_codex_requests_take "$dir/codex-requests" "$@"
}

# cs_codex_requests_bind's work, under the lock that cs -msg --codex-answer
# ends a request with: that one marks a request closed by writing it back.
_cs_codex_requests_take() {  # requests folder, meta_dir, conversation id, turn id, prompt
    local id file turn rc=0
    for id in $(cs_codex_requests_of "$2" "$3"); do
        file="$1/$id.json"
        turn=$(jq -r '.turn // ""' "$file" 2>/dev/null) || { rc=1; continue; }
        case "$turn" in
            "$4") ;;
            '')
                case "$5" in *"[cs request $id]"*) ;; *) continue ;; esac
                cs_write_atomic "$file" jq -c --arg turn "$4" --arg owner "${CS_LEAD_PID:-}" '.turn = $turn | .owner = $owner' "$file" || rc=1
                ;;
            *) printf '%s\n' "$id" ;;
        esac
    done
    return "$rc"
}

# The name claude is given for session <name>: the same, with a '+' for the
# '@' of a feature session. Claude Code's SendMessage refuses any address
# with an '@' in it (its old teammate syntax), so a peer could never message
# a `base@feature` conversation; ListAgents shows the '+' form and a message
# to it lands. Only what claude shows and what reads claude's argv back
# (the live-duplicate guard, _remote_server_pid) use this form; the session
# directory, CLAUDE_SESSION_NAME, cs -msg and every cs surface keep the '@'.
# '+' is outside the characters either half of a session name may hold, so
# the mapped name of a feature session never reads as a plain session's.
# What reads argv back matches the '@' spelling too: a claude or a server
# launched before cs mapped the name still runs under it. Verified on Claude
# Code 2.1.316: a '+' name is listed by ListAgents, receives a SendMessage
# and resumes by name.
cs_claude_name() {  # session_name
    printf '%s\n' "${1//@/+}"
}

# The pid of the remote-control server serving session <name>, from its
# .cs/local/remote.pid, when that pid runs `remote-control --name <name>`
# (the name claude is given, cs_claude_name).
# Fails otherwise. A server whose release never ran (its process group
# killed with SIGKILL, a crash, a restart) leaves the file behind, and its pid
# can later belong to any program, so a running pid alone proves nothing; the
# argv is matched as the live-duplicate guard in launch_claude_code matches
# --name, padded so demo does not match demo-2. ps is called directly, not
# through CS_PS_BIN: that seam blanks the machine-wide scan in tests, and this
# asks about one pid. cs's opens, cs -rm, cs -live, cs -doctor and the
# SessionEnd hook all decide "served" here.
_remote_server_pid() {  # meta_dir, session_name
    local f="$1/local/remote.pid" pid="" args name
    name=$(cs_claude_name "$2")
    [ -f "$f" ] || return 1
    IFS= read -r pid < "$f" 2>/dev/null || true
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    args=$(ps -ww -o args= -p "$pid" 2>/dev/null) || return 1
    case " $args " in
        *" remote-control --name $name "*|*" remote-control --name $2 "*) printf '%s' "$pid" ;;
        *) return 1 ;;
    esac
}

# Octal permission bits of a file, as chmod takes them (644), read through a
# symlink so a linked destination reports its target's mode, not the link's
# 755. GNU stat is tried first: BSD stat rejects -c with no output, while GNU
# stat given -f reads it as "file system" and prints something, so the order
# matters and OSTYPE is no guide (Homebrew's gnubin puts GNU stat on a Mac).
_cs_file_mode() {  # path
    stat -L -c %a "$1" 2>/dev/null || stat -L -f %Lp "$1"
}

# Replace a file with a command's stdout, atomically: the output goes to a
# uniquely named temp file in the same directory, which is renamed over the
# destination only once the command has succeeded. The temp file's name starts
# with .cs-tmp., the prefix a session's .gitignore names, so one left by a
# killed writer never reaches an autosave snapshot. A symlinked destination is
# followed to its target, so a shared or linked file is rewritten in place and
# the link survives; inside a session (CLAUDE_SESSION_DIR) a destination under
# it whose links lead out of it is refused instead (_cs_write_leaves_session),
# since a clone can commit `.cs/README.md -> ~/.zshrc`. The destination keeps the
# permission bits it had, and a new file gets the umask's; the temp file takes
# them BEFORE the rename, so a shared directory never sees a 0600 window. A
# failed command, chmod or rename leaves the destination as it was, the temp
# file removed, and returns the failing status. Callers that want a message
# add it: hooks source this file, and `error` is cs's alone.
# Usage: cs_write_atomic <dest> <command> [args...]
# Bash trims paths byte-exactly in C, POSIX and UTF-8. In other locales
# (notably SJIS and GBK) it can insert escape bytes. Give only the child
# utility a byte locale: changing locale in a forked bash can crash libintl.
_cs_can_use_path_builtins() {
    case ${LC_ALL:-${LC_CTYPE:-${LANG:-C}}} in
        C|POSIX|[Uu][Tt][Ff]-8|[Uu][Tt][Ff]8|*.[Uu][Tt][Ff]-8|*.[Uu][Tt][Ff]8) return 0 ;;
        *) return 1 ;;
    esac
}

# NUL delimiters on the child path preserve trailing newlines.
_cs_split_first() {  # text delimiter left_var right_var
    if _cs_can_use_path_builtins; then
        printf -v "$3" '%s' "${1%%"$2"*}"
        printf -v "$4" '%s' "${1#*"$2"}"
    else
        { IFS= read -r -d '' "$3" && IFS= read -r -d '' "$4"; } < <(
            env LC_ALL=C perl -e '
                my ($s,$sep)=@ARGV;
                my $i=index($s,$sep);
                print join("\0", $i<0 ? ($s,$s) : (substr($s,0,$i),substr($s,$i+length $sep))), "\0";
            ' -- "$1" "$2"
        )
    fi
}

_cs_next_component() {  # path head_var tail_var
    case "$1" in */*) _cs_split_first "$1" / "$2" "$3" ;; *) return 1 ;; esac
}

_cs_parent_path() {  # path out_var
    if _cs_can_use_path_builtins; then
        printf -v "$2" '%s' "${1%/*}"
    else
        IFS= read -r -d '' "$2" < <(env LC_ALL=C perl -e '
            $ARGV[0] =~ s{/[^/]*\z}{};
            print $ARGV[0], "\0";
        ' -- "$1")
    fi
}

_cs_drop_prefix() {  # path prefix out_var
    if _cs_can_use_path_builtins; then
        printf -v "$3" '%s' "${1#"$2"}"
    else
        IFS= read -r -d '' "$3" < <(env LC_ALL=C perl -e '
            print (index($ARGV[0],$ARGV[1])==0 ? substr($ARGV[0],length $ARGV[1]) : $ARGV[0]);
            print "\0";
        ' -- "$1" "$2")
    fi
}

# Avoid starting dirname and basename on each write in C, POSIX and UTF-8.
_cs_path_dir() {  # path
    if ! _cs_can_use_path_builtins; then
        env LC_ALL=C dirname -- "$1"
        return
    fi
    local p="$1"
    while [ "$p" != "${p%/}" ] && [ -n "${p%/}" ]; do p=${p%/}; done
    case "$p" in
        /*/*|[!/]*/*) ;;
        /*) printf '/\n'; return ;;
        *) printf '.\n'; return ;;
    esac
    p=${p%/*}
    while [ "$p" != "${p%/}" ]; do p=${p%/}; done
    printf '%s\n' "${p:-/}"
}
_cs_path_base() {  # path
    if ! _cs_can_use_path_builtins; then
        env LC_ALL=C basename -- "$1"
        return
    fi
    local p="$1"
    while [ "$p" != "${p%/}" ] && [ -n "${p%/}" ]; do p=${p%/}; done
    case "$p" in
        /) printf '/\n'; return ;;
    esac
    printf '%s\n' "${p##*/}"
}

# Where a write to a path lands: its symlinks followed, 16 hops as
# cs_write_atomic follows them, and its directory resolved physically, so a
# linked parent counts too. Fails when that directory does not exist, and
# with status 2 when the path is still a link after 16 hops: the kernel
# follows more, so where such a write lands is unknown here. Fails with
# status 3 when a name in the path, in a link's target or in the directory it
# resolves to ends in a newline: $(...) strips a trailing one, here and in the
# caller, so the path read would not be the one the kernel follows, and a
# decoy beside it would pass. Each command takes the path after --, so a
# relative name starting with a dash is a name, not an option.
_cs_write_target() {  # path
    local dest="$1" link dir hops=0 nl=$'\n'
    case "$dest" in *"$nl"/*|*"$nl") return 3 ;; esac
    while [ -L "$dest" ] && [ "$hops" -lt 16 ]; do
        # -n and the x keep a trailing newline that $(...) would strip
        # (macOS readlink adds none of its own to a target ending in one).
        link=$(readlink -n -- "$dest" && printf x) || return 1
        link=${link%x}
        case "$link" in
            /*) dest="$link" ;;
            *) dest=$(_cs_path_dir "$dest")/$link ;;
        esac
        case "$dest" in *"$nl"/*|*"$nl") return 3 ;; esac
        hops=$((hops + 1))
    done
    [ ! -L "$dest" ] || return 2
    # A directory that exists resolves whole, its last component included:
    # appending a final ".." to its resolved parent would read as inside.
    if [ -d "$dest" ]; then
        dir=$(cd -P -- "$dest" 2>/dev/null && pwd -P && printf x) || return 1
        dir=${dir%"$nl"x}
        case "$dir" in *"$nl") return 3 ;; esac
        printf '%s\n' "$dir"
        return
    fi
    # cd -P walks each component as the filesystem does: a logical cd would
    # collapse `link/..` to the link's own parent, not the target's. The x
    # keeps a directory's trailing newline; the name after it keeps it from
    # the caller's $(...).
    dir=$(cd -P -- "$(_cs_path_dir "$dest")" 2>/dev/null && pwd -P && printf x) || return 1
    dir=${dir%"$nl"x}
    printf '%s/%s\n' "${dir%/}" "$(_cs_path_base "$dest")"
}

# True when .cs at <root> is a submodule or nested repository, whose files
# the session's index never lists (Codex r2 #4). The gitlink outlives a
# removed .cs/.git, so the index is checked as well; the pathspec also lists
# entries below .cs, so only a gitlink whose whole path is .cs counts. A git
# that fails here, outside a repository among other reasons, lists nothing and
# reads as "not nested"; both callers go on to ask cs_tracked_files_notice,
# which refuses on any failure but that one.
_cs_nested_cs() {  # root
    [ -e "$1/.cs/.git" ] && return 0
    _cs_git_at "$1" ls-files -s -- ':(icase).cs' 2>/dev/null \
        | awk -F'\t' '{ split($1, m, " "); if (m[1] == "160000" && tolower($2) == ".cs") hit = 1 } END { exit !hit }' 2>/dev/null
}

# True when the session at <root> has a vault the user set up by hand: a
# .cs/local/pre-open the open would run. A clone can commit one or link one
# in, so it counts only as a real file under a real .cs/local, untracked (the
# same rules cs_assert_local_untracked enforces at open; a standalone command
# like cs <name> -queue never ran that check). Fails with status 2, printing
# git's error ("cs could not ask git ..."), when git cannot answer whether it
# tracks the pre-open: that is no vault either, so no link out of the session
# is let through, and a caller can say why.
_cs_hand_made_vault() {  # root
    local pre="$1/.cs/local/pre-open" notice
    [ -f "$pre" ] && [ ! -L "$pre" ] && [ ! -L "$1/.cs" ] && [ ! -L "$1/.cs/local" ] || return 1
    ! _cs_nested_cs "$1" || return 1
    notice=$(cs_tracked_files_notice "$1/.cs/local" "$1") || return 0
    case "$notice" in
        "cs could not ask git"*) printf '%s\n' "$notice"; return 2 ;;
    esac
    return 1
}

# True when a path lies in the session at <root> by its spelling (as typed,
# or under the root's physical path, the spelling an adopted session is
# written by) but a write to it lands outside the root; prints where it lands,
# as a plain name cut at 160 characters, or one of two phrases when that
# cannot be named.
# A vault set up by hand mounts anywhere, from .cs/local/pre-open, so while
# one exists the four vault links, and a .cs/narrative-archive link (which
# cs -narrative rotate uses as it is), may lead out. That covers an encrypted
# session, whose .cs/claude-config links settings, skills and the rest to the
# shell's own config: cs -encrypt writes the pre-open. A clone cannot ship a
# pre-open (cs_assert_local_untracked refuses one tracked or linked in), but
# it can commit the vault's layout, so the layout alone earns nothing. When
# git cannot answer whether the vault is hand made, a write through one of
# those links that lands outside prints git's error ("cs could not ask git
# ...") in place of where it lands: still a write that leaves the session.
_cs_write_leaves_session() {  # root, path
    local root="$1" root_p real sub vault=0 why="" via=""
    # A root spelled exactly - is OLDPWD to cd even after --; cs never exports
    # a session dir spelled so, so that spelling is accepted, not re-fixed.
    root_p=$(cd -- "$root" 2>/dev/null && pwd -P) || return 1
    case "$2" in
        "$root"/*|"$root_p"/*) ;;
        *) return 1 ;;
    esac
    why=$(_cs_hand_made_vault "$root") || vault=$?
    if [ "$vault" != 1 ]; then
        for sub in $CS_VAULT_LINKS narrative-archive; do
            [ -L "$root/.cs/$sub" ] || continue
            case "$2" in
                "$root/.cs/$sub"|"$root/.cs/$sub"/*|"$root_p/.cs/$sub"|"$root_p/.cs/$sub"/*)
                    [ "$vault" != 0 ] || return 1
                    via=1 ;;
            esac
        done
    fi
    # An unresolvable directory fails the write at mktemp, writing nothing.
    real=$(_cs_write_target "$2") || {
        case $? in
            2) real="a chain of more than 16 links" ;;
            3) real="a name ending in a newline" ;;
            *) return 1 ;;
        esac
    }
    case $real/ in
        "$root_p"/*) return 1 ;;
    esac
    if [ -n "$via" ]; then
        printf '%s\n' "$why"
        return 0
    fi
    # A clone chooses where a committed link leads, so a resolved path, which
    # always starts with "/", is printed as a plain name; the two phrases
    # above are cs's own and are printed as written.
    case "$real" in /*) real=$(_cs_plain_name "$real" 160) ;; esac
    printf '%s\n' "$real"
}

# The session a path lies in, by its spelling: the nearest directory above it
# that holds a .cs, never climbing to the sessions root or past it. A
# directory inside a .cs is never the session. Nor is one reached through a
# link inside a session further up (an adopted session's entry in the
# sessions root aside): a link a clone commits (.cs/private -> ../../other,
# backup -> elsewhere) would make a .cs it reaches the session the write is
# checked against, so the session the link sits in is the one checked. Found from
# the path rather than from CLAUDE_SESSION_DIR, so a write into another session
# (cs-secrets --session) or one made with the variable unset is checked against
# the session it lands in. Fails for a path in no session.
_cs_session_root_of() {  # path
    local d stop root="" linked="" parent meta
    stop=${CS_SESSIONS_ROOT:-${HOME:-/nonexistent}/.claude-sessions}
    case "$1" in /*) d=$1 ;; *) d=$PWD/$1 ;; esac
    _cs_parent_path "$d" d || return 1
    while [ -n "$d" ] && [ "$d" != "$stop" ]; do
        meta=$d/.cs
        case $d/ in
            */.cs/*) ;;
            *) if [ -d "$meta" ] && { [ -z "$root" ] || [ -n "$linked" ]; }; then
                   root="$d" linked=""
               fi ;;
        esac
        _cs_parent_path "$d" parent || return 1
        if [ -L "$d" ] && [ "$parent" != "$stop" ]; then
            linked=1
        fi
        d=$parent
    done
    [ -n "$root" ] || return 1
    printf '%s\n' "$root"
}

# The three writers below name a link out of the session on stderr whatever
# the caller wants. A hook sets CS_WRITE_QUIET=1 so that a write failing for any
# other reason (a read-only directory, a full disk) shows only in the status:
# hooks fail quietly, and their stderr reaches the user's terminal.

# The check the writers share: true, with the refusal on stderr, when a write
# to <path> would leave the session it lies in. A relative path is taken from
# the current directory, its links kept, so its spelling still says which
# session it is in. <probe> is the part of the path that exists, when that is
# less than all of it. Every write is checked afresh: a file that passed once
# can be swapped for a link before the next write.
_cs_refuses_write() {  # writer, path, [probe]
    local p="$2" e="${3:-$2}" root out
    case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
    case "$e" in /*) ;; *) e="$PWD/$e" ;; esac
    root=$(_cs_session_root_of "$p") || return 1
    out=$(_cs_write_leaves_session "$root" "$e") || return 1
    # Below the session, the path can hold names a clone chose, so that part,
    # and the part of it that does not exist yet, print as plain names; the
    # session's own path prints as it is spelled.
    case "$out" in
        "cs could not ask git"*) echo "$1: $root/$(_cs_plain_name "${p#"$root"/}" 160) not written: $out" >&2 ;;
        *) echo "$1: $root/$(_cs_plain_name "${p#"$root"/}" 160) leads to $out$(_cs_plain_name "${p#"$e"}" 160), outside the session $root" >&2 ;;
    esac
}

# Append a command's output to a file, unless a link takes the file out of the
# session it lies in; then name the link on stderr and append nothing.
cs_append_inside() {  # file, command [args...]
    local file="$1"; shift
    ! _cs_refuses_write cs_append_inside "$file" || return 1
    if [ -n "${CS_WRITE_QUIET:-}" ]; then
        { "$@" >> "$file"; } 2>/dev/null
    else
        "$@" >> "$file"
    fi
}

# Whether cs_mkdir_inside refuses to make <dir> from <nearest>, the nearest
# level of it that exists, by spelling alone: <nearest> must be a .cs or lie
# inside one, and the levels to make must not hold a .cs. A writer that plans
# its directories before it makes them (the retire's record fuse) asks the
# same question.
_cs_mkdir_spelling_refused() {  # dir, nearest existing level
    local suffix
    case $2/ in
        */.cs/*) ;;
        *) return 0 ;;
    esac
    _cs_drop_prefix "$1" "$2" suffix || return 0
    case $suffix/ in
        */.cs/*) return 0 ;;
    esac
    return 1
}

# Make a directory and its missing levels inside a .cs that exists, unless a
# link takes it out of the session it lies in. cs makes a session's .cs when it
# creates, adopts or migrates the session; a writer that finds it gone is
# running for a session removed under it, so the levels to make must lie below
# an existing .cs and must not themselves hold a .cs, judged by spelling as the
# session is; a directory that already exists makes nothing and gets only the
# Take directory $1 as a mutex, or fail with status 1 while another holder
# has it. A bare mkdir is not a claim: Ubuntu 26.04's uutils mkdir exits 0
# when a racing mkdirat returns EEXIST, so two takers can both read success
# (measured 2026-11-02, four racers, one real create). The claim file inside
# settles that race in bash's own O_EXCL open: exactly one writer creates
# it, and a taker whose mkdir reported success but whose claim is refused
# leaves the directory to the one that holds it. Release with
# cs_release_dir_lock, or remove the directory whole.
cs_take_dir_lock() {  # dir
    mkdir "$1" 2>/dev/null || return 1
    ( set -C; : > "$1/.claim" ) 2>/dev/null || return 1
}

cs_release_dir_lock() {  # dir
    rm -f "$1/.claim" 2>/dev/null
    rmdir "$1" 2>/dev/null
}

# link check. The levels to make do not exist yet, so the nearest one that does
# is what gets resolved: a link there carries every level made below it. Each
# level is then made on its own, never with mkdir -p: a session removed after
# the checks leaves the next level without its parent, so the mkdir fails and
# nothing is built again from the path. A level another writer made first
# counts as made.
cs_mkdir_inside() {  # dir
    local dir="$1" e rest part err
    case "$dir" in /*) ;; *) dir="$PWD/$dir" ;; esac
    e="$dir"
    while [ -n "$e" ] && [ ! -e "$e" ] && [ ! -L "$e" ]; do
        _cs_parent_path "$e" e || return 1
    done
    if [ "$e" != "$dir" ] && _cs_mkdir_spelling_refused "$dir" "$e"; then
        e=""
    fi
    if [ -z "$e" ]; then
        [ -n "${CS_WRITE_QUIET:-}" ] || echo "cs_mkdir_inside: $dir is not inside an existing .cs" >&2
        return 1
    fi
    if _cs_refuses_write cs_mkdir_inside "$dir" "$e"; then
        return 1
    fi
    if [ "$e" = "$dir" ]; then
        [ ! -d "$dir" ] || return 0
        [ -n "${CS_WRITE_QUIET:-}" ] || echo "cs_mkdir_inside: $dir is not a directory" >&2
        return 1
    fi
    _cs_drop_prefix "$dir" "$e" rest || return 1
    while [ -n "$rest" ]; do
        _cs_drop_prefix "$rest" / rest || return 1
        if ! _cs_next_component "$rest" part rest; then part="$rest"; rest=""; fi
        [ -n "$part" ] || continue
        e=$e/$part
        if [ -n "${CS_WRITE_QUIET:-}" ]; then
            mkdir "$e" 2>/dev/null || [ -d "$e" ] || return 1
        else
            err=$(mkdir "$e" 2>&1) || [ -d "$e" ] || { printf '%s\n' "$err" >&2; return 1; }
        fi
    done
}

# The key the two Stop hooks (stop-blocks.sh, stop-notices.sh) agree
# on for one Stop: the cksum of the Stop input, a dot, and the byte size of the
# transcript the input names. The input alone repeats across turns (session_id,
# transcript_path and last_assistant_message can all be the same on two Stops),
# and the transcript holds the turn's assistant message before Stop fires and
# takes what the hooks return only after they exit, so its size differs per
# Stop and both hooks, reading at their start, read one size. A transcript the
# input does not name, or that cannot be read, leaves the cksum alone as the
# key, and two such Stops on one input share it. The caller hands in the path
# from its one read of the input. Each hook carries a copy of
# this function for a partial install without this library, and
# tests/test_hooks.sh holds the three to one text.
cs_stop_key() {  # stop input, the transcript path it names
    local c t="$2" s=""
    c=$(printf '%s' "$1" | cksum)
    c=${c%% *}
    if [ -n "$t" ] && [ -f "$t" ] && [ -r "$t" ]; then s=$(wc -c < "$t" 2>/dev/null) || s=""; s=${s//[[:space:]]/}; fi
    case "$s" in ''|*[!0-9]*) printf '%s' "$c" ;; *) printf '%s.%s' "$c" "$s" ;; esac
}

# Makes a new file from <template>, a name ending in XXXXXX, in <dir> and
# prints its path. mktemp is handed the name alone, from inside the
# directory: uutils mktemp refuses a template that is not UTF-8, and the
# folder a session or project sits in need not be. A directory cs cannot
# enter goes to mktemp whole, so the refusal is mktemp's own and names it.
cs_mktemp_in() {  # dir, template
    local made
    if [ -d "$1" ] && [ -x "$1" ]; then
        made=$(CDPATH='' cd -- "$1" && mktemp "$2") || return 1
        printf '%s/%s\n' "${1%/}" "$made"
    else
        mktemp "$1/$2"
    fi
}

cs_write_atomic() {  # dest, command [args...]
    local dest="$1"; shift
    (
        local dir tmp mode link hops=0
        ! _cs_refuses_write cs_write_atomic "$dest" || exit 1
        [ -z "${CS_WRITE_QUIET:-}" ] || exec 2>/dev/null
        # readlink and mv below take dest without --: a relative dest
        # starting with a dash fails at them and writes nothing, so that
        # spelling is accepted, not re-fixed.
        while [ -L "$dest" ] && [ "$hops" -lt 16 ]; do
            link=$(readlink -n "$dest" && printf x) || exit 1
            link=${link%x}
            case "$link" in
                /*) dest="$link" ;;
                *) dest=$(_cs_path_dir "$dest")/$link ;;
            esac
            hops=$((hops + 1))
        done
        if [ -d "$dest" ]; then
            echo "cs_write_atomic: $dest is a directory" >&2
            exit 1
        fi
        dir=$(_cs_path_dir "$dest")
        tmp=.cs-tmp.$(_cs_path_base "$dest").XXXXXX || exit 1
        tmp=$(cs_mktemp_in "$dir" "$tmp") || exit 1
        trap 'rm -f "$tmp"' EXIT
        "$@" > "$tmp" || exit $?
        if [ -f "$dest" ]; then
            mode=$(_cs_file_mode "$dest") || exit 1
        else
            mode=$(printf '%o' $((0666 & ~0$(umask))))
        fi
        chmod "$mode" "$tmp" && mv -f "$tmp" "$dest"
    )
}

# The machine-local state file (.cs/local/state) is rewritten whole from its
# old contents, by cs and by the SessionStart hook, so two writers can lose an
# update unless they take turns: they run their change under _cs_lock on
# <file>.mutex.lock beside the file. The vault holder list takes turns
# through it too. Once the lock's wait runs out the change runs without it,
# as a launch or a hook must not stall on it. The lock is taken and let go in
# this function's own process, never in a $(...), which would let go of it
# as the $(...) exits. Returns the command's status.
_cs_with_state_lock() {  # file, command [args...]
    local lock="$1.mutex.lock" rc=0
    shift
    _cs_lock "$lock" || lock=""
    "$@" || rc=$?
    _cs_unlock "$lock"
    return "$rc"
}

# The state file's new contents: every line but the key's, then the key's new
# line when a value is given. Three args set, two unset. A failed read or
# write fails the render, so cs_write_atomic leaves the old file in place
# instead of replacing it with a partial one.
_cs_local_state_render() {  # state, key [, value]
    if [ -f "$1" ]; then
        awk -v key="$2" 'index($0, key ":") != 1' "$1" || return 1
    fi
    if [ $# -ge 3 ]; then
        printf '%s: %s\n' "$2" "$3" || return 1
    fi
}

# Write 'key: value' into a machine-local state file, replacing any existing
# line for that key, under the state lock. Returns non-zero when the write
# failed; the file is then as it was.
cs_local_state_set() {  # state, key, value
    _cs_with_state_lock "$1" cs_write_atomic "$1" _cs_local_state_render "$1" "$2" "$3"
}

# Remove a key's line from a machine-local state file, under the state lock.
# A missing file is a no-op.
cs_local_state_unset() {  # state, key
    [ -f "$1" ] || return 0
    _cs_with_state_lock "$1" cs_write_atomic "$1" _cs_local_state_render "$1" "$2"
}

# .cs/local/vault-holders lists the pids whose life keeps an encrypted
# session's vault mounted, one per line. An add appends; a drop rewrites the
# list without one pid. Both take the lock beside the file, so a drop never
# renames its copy over a line another opener added meanwhile.
cs_vault_holder_add() {  # holders, pid
    _cs_with_state_lock "$1" _cs_append_line "$1" "$2"
}

# Append one line to a file. Its error message is dropped, its status kept.
_cs_append_line() {  # file, line
    { printf '%s\n' "$2" >> "$1"; } 2>/dev/null
}

# A missing list is a no-op. Other lines stay as they are.
cs_vault_holder_drop() {  # holders, pid
    [ -f "$1" ] || return 0
    _cs_with_state_lock "$1" cs_write_atomic "$1" awk -v pid="$2" '$0 != pid' "$1"
}

# Claude Code's settings.json holds the user's permissions, env, MCP servers
# and other tools' hooks. Whether cs can read it: a missing or zero-byte file
# can (cs creates it), anything else jq cannot parse cannot, and is never
# replaced. Returns 1 with "<file> is not valid JSON; left it unchanged and
# wrote no <file>.cs-bak.<stamp> backup: <jq's reason>" in CS_SETTINGS_ERROR
# when it cannot. Something there that is not a regular file (a FIFO, a
# device, a directory, or a link to one) is never opened, since reading a
# FIFO waits for a writer and a device may never end, and returns 1 with
# "<file> is not a regular file, so cs did not read it; left it unchanged".
# That test comes first: -s is false for a FIFO or a device, as for a
# missing file, so the size alone would pass one as a file cs creates.
# Claude Code reads the file as one object, and every cs filter indexes it as
# one, so valid JSON of another type returns 1 with "<file> holds a JSON
# <type>, not an object; left it unchanged".
# shellcheck disable=SC2034  # CS_SETTINGS_ERROR is read by the callers in cs and install.sh
cs_settings_check() {  # file
    local reason
    CS_SETTINGS_ERROR=""
    if [ -e "$1" ] && [ ! -f "$1" ]; then
        CS_SETTINGS_ERROR="$1 is not a regular file, so cs did not read it; left it unchanged"
        return 1
    fi
    [ -s "$1" ] || return 0
    if reason=$(jq -e . 2>&1 >/dev/null < "$1"); then
        reason=$(jq -r 'type' < "$1")
        case "$reason" in
            object) return 0 ;;
            *$'\n'*) CS_SETTINGS_ERROR="$1 holds more than one JSON value, not one object; left it unchanged" ;;
            *) CS_SETTINGS_ERROR="$1 holds a JSON $reason, not an object; left it unchanged" ;;
        esac
        return 1
    fi
    reason="${reason%%$'\n'*}"
    reason="${reason#jq: }"
    [ -n "$reason" ] || reason="jq found no JSON value in it, or only null or false"
    CS_SETTINGS_ERROR="$1 is not valid JSON; left it unchanged and wrote no $1.cs-bak.<stamp> backup: $reason"
    return 1
}

# Rewrite a Claude Code settings file through a command that reads its JSON on
# stdin and prints the new JSON, usually jq and a filter. Claude Code, a second
# install and cs's own verbs all rewrite the file whole, so the read, the
# command and the write happen under one _cs_lock on <file>.mutex.lock beside it, and
# a cs writer waiting on it never loses its change or another's; nothing that
# waits on a person may run inside it. Claude Code takes no such lock: against
# it the guard is that the read and the write are only the command's run time
# apart. A missing or zero-byte file reads as {}; a file cs_settings_check
# refuses, or a command whose output is not JSON, leaves the file as it was.
# When the content changes, the file as it was is first copied beside it as
# <file>.cs-bak.<UTC stamp> (.1, .2 ... numbered past the highest taken for
# that stamp, so a name pruning freed is never reused), mode
# kept, then replaced through cs_write_atomic; unchanged content writes
# nothing, so no backup either. Every changing write keeps one, and then the
# five newest backups are kept and older ones removed. Returns 0 written or
# unchanged, 1 refused with the reason in CS_SETTINGS_ERROR and the file
# untouched.
cs_settings_update() {  # file, command [args...]
    local file="$1" lock="$1.mutex.lock" rc=0
    shift
    CS_SETTINGS_ERROR=""
    if ! _cs_lock "$lock"; then
        CS_SETTINGS_ERROR="could not take the lock $lock; $file left unchanged"
        return 1
    fi
    _cs_settings_rewrite "$file" "$@" || rc=$?
    _cs_unlock "$lock"
    return "$rc"
}

# cs_settings_update's work, run while it holds the lock.
# shellcheck disable=SC2034  # CS_SETTINGS_ERROR is read by the callers in cs and install.sh
_cs_settings_rewrite() {  # file, command [args...]
    local file="$1" current="{}" updated stamp backup="" n=0 taken="" f k
    shift
    cs_settings_check "$file" || return 1
    if [ -s "$file" ]; then
        current=$(cat "$file") || {
            CS_SETTINGS_ERROR="could not read $file; left it unchanged"
            return 1
        }
    fi
    if ! updated=$(printf '%s\n' "$current" | "$@") \
        || ! printf '%s\n' "$updated" | jq -e . >/dev/null 2>&1; then
        CS_SETTINGS_ERROR="could not update $file: the change did not produce JSON; left it unchanged"
        return 1
    fi
    [ "$updated" != "$current" ] || return 0
    if [ -e "$file" ]; then
        stamp=$(date -u +%Y%m%dT%H%M%SZ)
        backup="$file.cs-bak.$stamp"
        # The next number is one past the highest this stamp has: pruning
        # removes the lowest, so filling a freed name would make the newest
        # backup sort oldest and be pruned at once.
        for f in "$backup" "$backup".*; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            taken=yes
            k="${f#"$backup"}"
            k="${k#.}"
            case "$k" in
                ''|*[!0-9]*) ;;
                *) [ $((10#$k)) -gt "$n" ] && n=$((10#$k)) ;;
            esac
        done
        if [ -n "$taken" ]; then
            n=$((n + 1))
            backup="$file.cs-bak.$stamp.$n"
            while [ -e "$backup" ] || [ -L "$backup" ]; do
                n=$((n + 1))
                backup="$file.cs-bak.$stamp.$n"
            done
        fi
        cp -p "$file" "$backup" 2>/dev/null || {
            CS_SETTINGS_ERROR="could not back up $file to $backup; left it unchanged"
            return 1
        }
    fi
    cs_write_atomic "$file" printf '%s\n' "$updated" || {
        CS_SETTINGS_ERROR="could not write $file; left it unchanged"
        return 1
    }
    _cs_prune_settings_backups "$file" "$backup"
}

# Keeps five of file $1's backups, <file>.cs-bak.<UTC stamp> with an
# optional .<n>, and removes the rest: backup $2, the one this write just
# took, when given, and the newest of the others by stamp and then by n.
# $2 is kept by name, not by order, as a clock set back stamps it older than
# backups already there. A file beside it under any other name, or a link,
# is not a backup cs wrote and is left alone. A backup rm cannot remove
# stays, with rm's own message.
_cs_prune_settings_backups() {  # file, [backup just written]
    local f suffix n keep=5
    [ -z "${2:-}" ] || keep=4
    for f in "$1".cs-bak.*; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        [ "$f" != "${2:-}" ] || continue
        suffix="${f#"$1".cs-bak.}"
        case "$suffix" in
            [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z)
                printf '%s 0 %s\n' "$suffix" "$suffix" ;;
            [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z.*)
                n="${suffix#*Z.}"
                case "$n" in
                    ''|*[!0-9]*) ;;
                    *) printf '%s %s %s\n' "${suffix%%Z.*}Z" "$n" "$suffix" ;;
                esac
                ;;
        esac
    done | sort -k1,1 -k2,2n | awk -v keep="$keep" '{ name[NR] = $3 } END { for (i = 1; i <= NR - keep; i++) print name[i] }' \
        | while IFS= read -r suffix; do
            rm -f -- "$1.cs-bak.$suffix" || true
        done
}

# The lines of one `## <title>` section of a brief, its heading left out, up
# to the next `## ` heading: read as cs -spawn reads a brief's headings
# (_brief_sections), so a CR, a byte-order mark on the first line and trailing
# blanks are dropped, and a `## ` line inside a ``` or ~~~ fence is text.
# Blank lines are dropped. Nothing when the brief has no such section. Here
# rather than beside _brief_sections because the unattended run's guard reads
# its brief's ## Allowed commands too.
cs_brief_section() {  # file, title
    env LC_ALL=C awk -v want="$2" '
        NR == 1 { sub(/^\xef\xbb\xbf/, "") }
        { sub(/\r$/, ""); sub(/[ \t]+$/, "") }
        /^(```|~~~)/ { fence = !fence }
        !fence && /^## / { on = (substr($0, 4) == want); next }
        on && $0 != "" { print }
    ' "$1"
}

# The list items of one section of a brief (cs_brief_section), one per line:
# each line that starts with -, * or + and a blank, without that marker and
# without one pair of backticks around the whole item. Any other line of the
# section is prose, not an item.
cs_brief_items() {  # file, title
    cs_brief_section "$1" "$2" | env LC_ALL=C awk '
        /^[-*+][ \t]+/ {
            sub(/^[-*+][ \t]+/, "")
            if ($0 ~ /^`[^`]*`$/) $0 = substr($0, 2, length($0) - 2)
            if ($0 != "") print
        }'
}

# The run's ## Done when items, one per line, the fields split by the unit
# separator, which unlike a tab is not IFS whitespace, so an empty field
# survives a read: "command", the item's timeout in seconds and the command;
# or "statement", nothing and the statement. Each line of the section is an
# item, past the blanks that indent it, one list marker of any kind (-, * or
# +, or a number with . or )) and a task box after it ([ ], [x]); an item that is one command in one
# pair of backticks is a command, which cs runs outside the sandbox, and
# anything else a statement the verifier reads the repo for. Markers of any
# kind count, as a command read as a statement is one cs never runs. A command whose program is gtimeout or timeout,
# by name or by path, with a duration (90, 90s, 10m, 2h, 1d) past its
# options, at its start or after a wh call's wh [host] --, sets its own
# timeout only for a positive duration. Zero disables the inner timeout,
# so the check runner and the round deadline use the same fallback of
# CS_UNATTENDED_CHECK_TIMEOUT seconds, 30 minutes by default.
cs_brief_done_items() {  # file, default timeout
    cs_brief_section "$1" "Done when" | env LC_ALL=C awk -v dflt="$2" '
        { sub(/^[ \t]+/, ""); sub(/^([-*+]|[0-9]+[.)])[ \t]+/, ""); sub(/^\[[ xX]\][ \t]+/, "") }
        $0 == "" { next }
        /^`[^`]+`$/ {
            cmd = substr($0, 2, length($0) - 2)
            secs = dflt
            prog = cmd
            sub(/^wh[ \t]+([^ \t-][^ \t]*[ \t]+)?--[ \t]+/, "", prog)
            n = split(prog, w, /[ \t]+/)
            p = w[1]
            sub(/.*\//, "", p)
            if (p == "timeout" || p == "gtimeout") {
                i = 2
                while (i <= n && w[i] ~ /^-/) {
                    if (w[i] == "-k" || w[i] == "-s" || w[i] == "--kill-after" || w[i] == "--signal") i++
                    i++
                }
                if (i < n && w[i] ~ /^[0-9]+[smhd]?$/ && w[i] + 0 > 0) {
                    unit = substr(w[i], length(w[i]))
                    secs = w[i] + 0
                    if (unit == "m") secs *= 60
                    else if (unit == "h") secs *= 3600
                    else if (unit == "d") secs *= 86400
                }
            }
            print "command\037" secs "\037" cmd
            next
        }
        { print "statement\037\037" $0 }'
}

# The ## Delivery items on stdin, as cs_brief_items prints them, each read
# as <id>: <mode> with the blanks of any kind around the id and the mode
# dropped, and an item with no colon trimmed as it stands: one line out for
# each line in. cs -spawn --unattended and the run's Stop hook read the
# section through this one rule, so an item the spawn accepts is the one
# the hook hands out.
cs_delivery_trim() {
    env LC_ALL=C awk '
        function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
        {
            c = index($0, ":")
            if (c) print trim(substr($0, 1, c - 1)) ": " trim(substr($0, c + 1))
            else print trim($0)
        }'
}

# The id of the ## Tasks item that the ## Goal text <goal> says the goal is,
# in the sentence the /unattended skill writes, "Task <id> under the Tasks
# section is this goal", read with the line breaks and blanks in it as one
# blank each; nothing when the text holds no such sentence. Here, beside the
# brief readers, as cs -spawn --unattended and the run's Stop hook read it
# alike.
cs_brief_goal_task() {  # ## Goal section text
    printf '%s\n' "$1" | env LC_ALL=C awk '
        { text = text " " $0 }
        END {
            gsub(/[[:space:]]+/, " ", text)
            e = index(text, " under the Tasks section is this goal")
            if (!e) exit
            head = substr(text, 1, e - 1)
            at = 0
            while ((p = index(substr(head, at + 1), "Task ")) > 0) at += p
            if (at) print substr(head, at + 5)
        }'
}

# Where the folder <path> leads when a level of its path is a link. <path> is
# a folder's path as cd -P and pwd -P print it, as cs records the git folders
# of an unattended run at its first start (run/gitdir, run/common); a link
# put at any level of it since makes pwd -P print another path, the one
# printed. Fails, printing nothing, when the path leads through no link or
# names no folder. Each level is asked of the filesystem, never compared with
# -ef, which follows a link to the folder it leads to.
cs_folder_link_target() {  # folder
    local real
    real=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
    [ "$real" != "$1" ] || return 1
    printf '%s' "$real"
}

# The folder the commondir in the git folder <gitdir> of an unattended run's
# worktree names, or "no folder" when it names none, unless that is
# <common>, the repository's git folder the run's first start recorded.
# Fails when it names <common>, and when <gitdir> is <common>, the run's
# worktree being the repository's own checkout.
cs_commondir_stray() {  # gitdir, common
    local named=""
    [ "$1" != "$2" ] || return 1
    { IFS= read -r named < "$1/commondir"; } 2>/dev/null || true
    case "$named" in
        '') printf 'no folder'; return 0 ;;
        /*) ;;
        *) named="$1/$named" ;;
    esac
    [ "$(cd -P -- "$named" 2>/dev/null && pwd -P)" != "$2" ] || return 1
    printf '%s' "$named"
}

# The git folders the first start of the unattended run whose run folder is
# <run dir> recorded, run/gitdir then run/common, one per line: git in the
# run's worktree outside its sandbox reads these as GIT_DIR and
# GIT_COMMON_DIR, never the ones the worktree's .git file and the commondir
# in its folder name, which the run's shell can rewrite (a config there
# naming an fsmonitor or filter program would have git run it). Fails,
# printing nothing, when a record is missing, names no folder or leads
# through a link (cs_folder_link_target), when the repository's git folder
# holds a commondir, and when the commondir in the run's git folder names
# another folder (cs_commondir_stray): git reads the refs where that
# commondir points whatever GIT_COMMON_DIR says (the files ref backend, git
# 2.54).
cs_run_git_folders() {  # run dir
    local record path gitdir="" common=""
    for record in gitdir common; do
        path=""
        [ ! -f "$1/$record" ] || IFS= read -r path < "$1/$record" || true
        case "$path" in /?*) ;; *) return 1 ;; esac
        { [ -d "$path" ] && ! cs_folder_link_target "$path" > /dev/null; } || return 1
        if [ "$record" = gitdir ]; then gitdir=$path; else common=$path; fi
    done
    { [ ! -e "$common/commondir" ] && [ ! -L "$common/commondir" ]; } || return 1
    ! cs_commondir_stray "$gitdir" "$common" > /dev/null || return 1
    printf '%s\n%s\n' "$gitdir" "$common"
}

# The state of session <name>'s unattended run, in CS_RUN_STATE: running,
# verifying, done or parked as the first word of its run/state records it,
# at .unattended/<name>/ under the sessions root; unreadable when the file is
# there but is a link (a dangling one too), no plain file, cannot be read or
# starts with anything else; empty with no name or no file. The file outlives
# the run, so a run that ended reads done or parked. Read with the read
# builtin alone, no fork: scope-prompt.sh asks on every prompt and
# stop-blocks.sh on every Stop of every session. Returns 0 whatever it finds.
# shellcheck disable=SC2034  # CS_RUN_STATE is read by the hooks that call it
cs_run_state() {  # session name
    local f line=""
    CS_RUN_STATE=""
    [ -n "${1:-}" ] || return 0
    f="${CS_SESSIONS_ROOT:-${HOME:-/nonexistent}/.claude-sessions}/.unattended/$1/state"
    { [ -e "$f" ] || [ -L "$f" ]; } || return 0
    CS_RUN_STATE=unreadable
    if [ -f "$f" ] && [ ! -L "$f" ] \
        && { IFS= read -r line < "$f" || [ -n "$line" ]; } 2>/dev/null; then
        case "${line%%[[:space:]]*}" in
            running|verifying|done|parked) CS_RUN_STATE="${line%%[[:space:]]*}" ;;
        esac
    fi
    return 0
}

# True when a directory is a cs session. A .cs/ directory marks the current
# layout; a root CLAUDE.md marks a pre-.cs/ session that has not been migrated.
# SESSIONS_ROOT also holds unrelated directories (editor config, an empty
# worktrees holder) that carry neither.
is_session_dir() {
    [ -d "$1/.cs" ] || [ -f "$1/CLAUDE.md" ]
}

# Bash can retain the case typed in a link on APFS. Use git's on-disk
# spelling for pathspecs. NixOS and Guix may supply pwd only on PATH.
_autosave_pwd() {
    if [ -x /bin/pwd ]; then
        PHYSICAL_PWD=/bin/pwd
    else
        PHYSICAL_PWD=$(type -P pwd) || return 1
    fi
}

# A case-only rename can leave Git using an older spelling. Resolve each
# source independently. Two spellings in one source are ambiguous.
_autosave_member_paths() {  # physical top, member, base or snapshot
    local top="$1" folder="$2" tree="$3" source candidate found alias=""
    printf '%s\n' "$folder"
    for source in index tree; do
        [ "$source" = index ] || [ -n "$tree" ] || continue
        found=$(
            set -o pipefail
            if [ "$source" = index ]; then
                git -C "$top" ls-files -z
            else
                git -C "$top" ls-tree -rz --name-only "$tree"
            fi | perl -0ne '
                BEGIN { $depth = 1 + ($ARGV[0] =~ tr{/}{/}); shift }
                chomp;
                my @parts = split m{/}, $_, $depth + 1;
                next if @parts < $depth;
                my $path = join "/", @parts[0 .. $depth-1];
                next if $seen{$path}++;
                unless (stat $path) {
                    next if $!{ENOENT} || $!{ENOTDIR};
                    exit 1;
                }
                print "$path\0";
            ' -- "$folder" | (
                match=""
                while IFS= read -r -d '' candidate; do
                    [ "$candidate" -ef "$folder" ] || continue
                    [[ -z "$match" && "$candidate" != *$'\n'* ]] || exit 1
                    match=$candidate
                done
                printf '%s' "$match"
            )
        ) || return 1
        if [ -n "$found" ] && [ "$found" != "$folder" ] && [ "$found" != "$alias" ]; then
            printf '%s\n' "$found"
            alias=$found
        fi
    done
}

# Called in a command substitution from the physical repository root.
# Bash tests hide errno. Check the listing and lookups in one batch so an
# inaccessible session cannot silently become ordinary parent content.
_autosave_nested_sessions() {  # top, sessions root, base or snapshot
    local top="$1" root="$2" entry ancestor folder listing name
    _autosave_pwd || return 1
    listing=$(perl -e '
        my $root = shift;
        opendir my $dh, $root or exit 1;
        while (1) {
            $! = 0;
            my $name = readdir $dh;
            if (!defined $name) { exit($! ? 1 : 0) }
            next if $name eq "." || $name eq "..";
            my $path = "$root/$name";
            unless (stat $path) {
                next if $!{ENOENT} || $!{ENOTDIR};
                exit 1;
            }
            next unless -d _;
            my $session = 0;
            for my $p ("$path/.cs", "$path/CLAUDE.md") {
                if (stat $p) {
                    $session ||= ($p eq "$path/.cs" ? -d _ : -f _);
                } else {
                    exit 1 unless $!{ENOENT} || $!{ENOTDIR};
                }
            }
            next unless $session;
            $name =~ s/%/%25/g;
            $name =~ s/\n/%0A/g;
            print "$name\n";
        }
    ' -- "$root") || return 1
    unset CDPATH
    [ -r "$root" ] && [ -x "$root" ] || return 1
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        name=${name//%0A/$'\n'}
        entry="$root/${name//%25/%}"
        is_session_dir "$entry" || return 1
        cd -P -- "$entry" || return 1
        ancestor=$PWD
        while [ "$ancestor" != / ]; do
            ancestor=${ancestor%/*}
            if [ "${ancestor:-/}" -ef "$top" ]; then
                folder=$("$PHYSICAL_PWD" -P && printf x) || return 1
                folder=${folder%?x}
                folder=${folder#"${top%/}/"}
                # A line is one member. Never split one name into two scopes.
                [[ "$folder" != /* && "$folder" != *$'\n'* ]] || return 1
                (cd -P -- "$top" && _autosave_member_paths "$top" "$folder" "$3") || return 1
                break
            fi
            [ -n "$ancestor" ] || break
        done
        cd -P -- "$top" || return 1
    done <<< "$listing"
    [ -r "$root" ] && [ -x "$root" ]
}

# Overlay checkout can unlink a file to make room for a directory.
# Inspect every scoped snapshot path, even those unchanged since HEAD.
_autosave_restore_paths_ok() (  # session, snapshot, pathspecs
    set -o pipefail
    cd -- "$1" || exit 1
    local snapshot="$2" empty
    shift 2
    empty=$(git hash-object -t tree --stdin </dev/null) || exit 1
    # The raw diff from an empty tree pairs each mode header with one
    # NUL-delimited path. A gitlink normally has a directory on disk.
    git diff --relative --no-renames --raw -z "$empty" "$snapshot" -- "$@" |
        perl -0ne '
            my ($mode) = /^:000000 ([0-7]{6}) / or exit 1;
            my $path = <STDIN>;
            defined $path && chomp($path) or exit 1;
            next if $mode eq "160000";
            if (lstat $path) { exit 1 if -d _ }
            elsif (!$!{ENOENT}) { exit 1 }
            while ($path =~ s{/[^/]+$}{}s) {
                if (lstat $path) { exit 1 unless -d _ }
                elsif (!$!{ENOENT}) { exit 1 }
            }
        '
)

# Recheck the same set when the printed command runs. A renamed link can
# change walk order, and two links may denote one member. Vault mounts can
# be offline when the session reopens, so only member names participate.
_autosave_members_match() {  # physical top, sessions root, recorded folders, snapshot
    local now expected
    now=$(_autosave_nested_sessions "$1" "$2" "$4") || return 1
    now=$(printf '%s\n' "$now" | env LC_ALL=C sort -u) || return 1
    expected=$(printf '%s\n' "$3" | env LC_ALL=C sort -u) || return 1
    [ "$now" = "$expected" ]
}
