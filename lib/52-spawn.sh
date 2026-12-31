# ABOUTME: Backs 'cs -spawn': open a session in the cs-owned tmux session,
# ABOUTME: optionally staging tasks the launch path arms on open.

# Every tmux call goes through this wrapper; tests point CS_TMUX_BIN at a fake.
_tmux() {
    "${CS_TMUX_BIN:-tmux}" "$@"
}

# Single-quote encode one word for a shell command line handed to tmux.
_sq() {  # text
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# Absolute path of the running cs binary (the tmux server's PATH may lack
# ~/.local/bin, so the window command must not rely on lookup).
_cs_self() {
    case "$0" in
        */*) printf '%s/%s' "$(cd -- "$(dirname "$0")" && pwd)" "$(basename "$0")";;
        *)   command -v -- "$0" 2>/dev/null || printf '%s' "$0";;
    esac
}

# The line in a seed that ends its task lines: every line after it is the
# spawn's brief, verbatim. The brief rides inside the seed so the pair is
# published, consumed and set aside as one file. cs -spawn refuses a task
# equal to it.
SPAWN_BRIEF_MARK='--- cs-spawn-brief ---'

# The line that makes a seed an unattended run's (lib/52-unattended.sh): the
# last line before the brief marker. cs -spawn refuses a task equal to it, and
# the launch reads it as the flag, never as a task.
SPAWN_UNATTENDED_MARK='--- cs-spawn-unattended ---'

# The line number of a seed's brief marker; nothing when the seed carries no
# brief. Lines 1 and 2 are the token and the spawner, never the marker.
_spawn_brief_mark_line() {  # seed
    awk -v m="$SPAWN_BRIEF_MARK" 'NR > 2 && $0 == m { print NR; exit }' "$1"
}

# The suffixes of what cs -spawn stages under $SESSIONS_ROOT/.spawn/ for a
# session name, and of what the launch sets aside when the seed ages out, one
# per line. Nothing stages or reads a .brief.md name; a session's removal still
# deletes one found there. Twin of SPAWN_STAGING_SUFFIXES in
# tui/src/session.rs; the two lists change together.
_spawn_staging_suffixes() {
    printf '%s\n' .seed .seed.stale .brief.md .brief.md.stale
}

# An open reads a seed only after renaming it to a name of its own,
# .<name>.seed.claim.<pid>, so a seed cs -spawn publishes while the open asks
# is never the one it reads, sets aside or deletes. The launch's EXIT trap
# (which INT and TERM reach through their exit) calls _spawn_put_back_claim,
# so an open that stops before it consumed the seed leaves it staged again
# under <name>.seed.
_CS_SPAWN_CLAIM=""
_CS_SPAWN_SEED=""

# Put a claimed seed back under its staged name. ln refuses a name a newer
# spawn published meanwhile; the claimed seed is then set aside as .stale.
_spawn_put_back_claim() {
    local claim="$_CS_SPAWN_CLAIM" seed="$_CS_SPAWN_SEED"
    _CS_SPAWN_CLAIM=""
    [ -n "$claim" ] && [ -e "$claim" ] || return 0
    if ln "$claim" "$seed" 2>/dev/null; then
        rm -f "$claim"
    elif mv "$claim" "$seed.stale" 2>/dev/null; then
        warn "A newer spawn seed is staged: $seed; the one this open read is set aside: $seed.stale"
    else
        warn "Spawn seed could not be put back: $claim"
    fi
    return 0
}

# Stop an open that cannot finish taking a seed, with <why>, after taking
# back the task files it queued from it, so the seed put back is the only copy
# of its tasks. A take-back that fails names every file left, for the person
# to remove before a retry queues them again.
_spawn_take_back_queued() {  # why, queued task files...
    local why="$1" f stuck=()
    shift
    for f in "$@"; do
        rm -f "$f" 2>/dev/null && [ ! -e "$f" ] || stuck+=("$f")
    done
    if [ "${#stuck[@]}" -gt 0 ]; then
        error "$why, and ${#stuck[@]} task(s) this open queued before it could not be taken back: ${stuck[*]}. Remove them before re-opening the session, or the retry queues them again (seed kept)"
    fi
    error "$why (seed kept; the $# task(s) this open queued before it were taken back)"
}

# Delete any staged or stale seed and brief for a name, and the folder of the
# unattended run spawned under it (_unattended_run_dir). Called when the
# session is deleted: a leftover seed would block re-spawning the name and arm
# a future same-name session with dead tasks and a dead brief, and a leftover
# run folder makes cs -spawn --unattended refuse the name.
_spawn_discard_seeds() {  # name
    local suffix staged run
    for suffix in $(_spawn_staging_suffixes); do
        rm -f "$SESSIONS_ROOT/.spawn/$1$suffix"
    done
    # The staging file cs -spawn leaves when killed before it published:
    # mktemp's .<name>.seed.XXXXXX. Exactly six characters follow, so a
    # session named <name>.seed never has its own staging file matched. And
    # the claim an open killed outright leaves: .<name>.seed.claim.<pid>, a
    # digit first, so a session named <name>.seed.claim never has its own
    # claim matched. Twin of the staging match in tui/src/session.rs.
    for staged in "$SESSIONS_ROOT/.spawn/.$1.seed."?????? \
                  "$SESSIONS_ROOT/.spawn/.$1.seed.claim."[0-9]*; do
        [ -e "$staged" ] || continue
        rm -f "$staged"
    done
    # Only a plain name reaches the rm -rf: an empty name, . or .. would name
    # .unattended itself or the sessions root. Twin of the run-folder removal
    # in tui/src/session.rs.
    case "$1" in
        ''|.|..|*/*) return 0 ;;
    esac
    run=$(_unattended_run_dir "$1")
    [ -e "$run" ] || [ -L "$run" ] || return 0
    rm -rf "$run" || warn "Could not remove the unattended run folder $run; cs -doctor lists it until it is deleted"
}

# True when the tmux session named 'cs' carries cs's ownership stamp. Only
# meaningful once has-session has confirmed exact 'cs' exists: the plain '-t cs'
# target is required because tmux 3.6a rejects '=' anchors on the options
# commands. Shared by _spawn_precheck (errors on a foreign session) and the
# doctor's spawn check (warns), so the @cs_managed contract lives in one place.
_cs_tmux_managed() {
    [ "$(_tmux show-option -t cs -v @cs_managed 2>/dev/null || true)" = "1" ]
}

# True when two paths name one directory entry: the device and inode of
# each path itself (lstat, a link not followed) are equal. stat is tried as
# -c first, then -f, by behaviour.
_spawn_same_entry() {  # path, path
    local a b
    a=$(stat -c '%d-%i' -- "$1" 2>/dev/null) || a=""
    _cs_checkout_key_ok "$a" || a=$(stat -f '%d-%i' -- "$1" 2>/dev/null) || a=""
    b=$(stat -c '%d-%i' -- "$2" 2>/dev/null) || b=""
    _cs_checkout_key_ok "$b" || b=$(stat -f '%d-%i' -- "$2" 2>/dev/null) || b=""
    _cs_checkout_key_ok "$a" && [ "$a" = "$b" ]
}

# The first session running in <name>'s checkout (cs_checkout_sessions)
# that is none of <members>, names one per line, printed. A member is
# matched by its name or as the same sessions-root entry (_spawn_same_entry),
# so another entry that is a link to a member's folder is no member. rc 1
# when every session running there is a member; rc 2 when cs cannot list
# them.
_spawn_nonmember_writer() {  # name, members
    local sessions s m
    sessions=$(cs_checkout_sessions "$SESSIONS_ROOT/$1") || return 2
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        while IFS= read -r m; do
            if [ "$s" = "$m" ] || _spawn_same_entry "$SESSIONS_ROOT/$s" "$SESSIONS_ROOT/$m"; then
                continue 2
            fi
        done <<< "$2"
        printf '%s\n' "$s"
        return 0
    done <<< "$sessions"
    return 1
}

# 32 hex digits from 16 random bytes: a spawn's token. rc 1 when fewer
# came.
_spawn_new_token() {
    local token
    token=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')
    [ "${#token}" -eq 32 ] || return 1
    printf '%s\n' "$token"
}

# The token run_spawn uses instead of drawing one, set only by a caller in
# this process (job-send); never taken from the environment.
_SPAWN_GIVEN_TOKEN=""

# Removes the seed staged for <name> when its line 1 is <token>: the seed of
# that spawn, not yet read by an open (which renames it first). Nothing when
# there is none or it is another spawn's. rc 1 when it cannot be removed.
_spawn_take_back_seed() {  # name, token
    local seed="$SESSIONS_ROOT/.spawn/$1.seed" first=""
    [ -f "$seed" ] && [ ! -L "$seed" ] || return 0
    { IFS= read -r first || [ -n "$first" ]; } < "$seed" || return 0
    [ "$first" = "$2" ] || return 0
    rm -f -- "$seed"
}

# True when <group> is a base session whose roster names <member> and whose
# consent file holds the member's yes to being spawned with a job.
_spawn_job_consented() {  # group, member
    local members m
    case "$1" in
        '' | *@* | */* | . | ..) return 1 ;;
    esac
    is_session_dir "$SESSIONS_ROOT/$1" || return 1
    members=$(_group_members "$SESSIONS_ROOT/$1") || return 1
    while IFS= read -r m; do
        [ "$m" != "$2" ] || { _group_consents "$1" "$2"; return; }
    done <<< "$members"
    return 1
}

# A job's spawn needs the job's claim on <name>'s checkout, which job-send
# publishes: the window takes that claim, and with none it could not.
_spawn_refuse_unclaimed_job() {  # name, group/id
    error "cs -spawn --job: job $2 holds no claim on $1's checkout; send it with cs -group job-send ${2#*/} inside ${2%%/*}"
}

# Pre-window checks that must pass BEFORE the seed is written, so a refused
# spawn never leaves a pending seed behind. Who writes in <name>'s checkout
# is cs_checkout_writer's answer: a session running there, seen by its lock
# or by ps, refuses the spawn, and so does a job's claim there, but the
# claim of <job> (<group>/<id>, the job a cs -spawn --job carries) that no
# session has taken yet.
# The window to open is named <window>, the session name unless given, and
# <asker> names the cs command that wants it (cs -spawn unless given).
# <members>, names one per line, are the sessions that may run in the
# checkout. cs <group> --panes gives the group's roster, as a subfolder
# member does run there, and the panes loop names each one already open; cs
# <name> --remote gives <name> itself, when only its codex is open. The
# session that refuses is then the first other one running there
# (_spawn_nonmember_writer), and with none there is no writer.
_spawn_precheck() {  # name, [window], [asker], [job], [members]
    local name="$1" window="${2:-$1}" asker="${3:-cs -spawn}" job="${4:-}" members="${5:-}"
    command -v "${CS_TMUX_BIN:-tmux}" >/dev/null 2>&1 || error "$asker needs tmux"
    local writer rc=0 kind="" f1="" f2="" f3="" f4=""
    writer=$(cs_checkout_writer "$SESSIONS_ROOT/$name") || rc=$?
    if [ "$rc" = 0 ] && _claim_select "$writer" fenced >/dev/null; then
        if [ -n "$job" ] && [ "${_JOB_FENCED:-}" = yes ] \
            && _claim_select "$writer" fenced "${job%/*}" "${job#*/}" >/dev/null; then
            writer=$(_claim_select "$writer" fenced "${job%/*}" "${job#*/}")
        else
            _claim_refuse_fenced "$name" "$writer"
        fi
    fi
    # The sixth field, a claim's folder, is read into _ so f4 is the taker.
    [ -z "$writer" ] || IFS=$'\037' read -r kind f1 f2 f3 f4 _ <<< "$writer"
    # cs_checkout_writer names only the first session running there, which
    # may be a member, so with <members> given every session running in the
    # checkout is read.
    if [ -n "$members" ] && [ "$rc:$kind" = 0:session ]; then
        rc=0
        f1=$(_spawn_nonmember_writer "$name" "$members") || rc=$?
        case "$rc" in
            1) kind="" ;;
            2) kind="ps" ;;
        esac
    fi
    case "$rc:$kind" in
        0:session)
            # The same sessions-root entry, typed in another letter case on a
            # volume that ignores case, is the target itself, a link or not;
            # another entry that is a link to the running session's folder is
            # named by the session that runs.
            if [ "$f1" = "$name" ] || _spawn_same_entry "$SESSIONS_ROOT/$f1" "$SESSIONS_ROOT/$name"; then
                error "Session $name is already live"
            fi
            error "Session $f1 is live in $name's checkout"
            ;;
        0:claim | 0:fenced)
            if [ -z "$job" ] || [ "$f1/$f2" != "$job" ]; then
                error "Session $name's checkout is held by job $f1/$f2; it takes no other spawn until that job is closed (/job list in $f1)"
            fi
            [ "$f4" = - ] || error "job $job is already taken by session $f4; it takes no second spawn"
            # The job's own claim stands in front of the session check, so
            # it is asked here: a running member takes its job by mail.
            ! cs_session_running "$name" || error "Session $name is already live"
            ;;
        1:*)
            [ -z "$job" ] || _spawn_refuse_unclaimed_job "$name" "$job"
            ;;
        3:stale)
            [ -z "$job" ] || _spawn_refuse_unclaimed_job "$name" "$job"
            warn "The claim of job $f1/$f2 on $name's checkout is stale ($f4); $(_claim_stale_recovery "$f3")"
            ;;
        2:broken)
            error "cs could not tell who writes in $SESSIONS_ROOT/$name: $(_claim_walk_problem "$f1" claim)"
            ;;
        2:ps)
            error "cs could not list processes with ps, so it cannot tell who writes in $SESSIONS_ROOT/$name"
            ;;
        *)
            error "cs could not tell who writes in $SESSIONS_ROOT/$name"
            ;;
    esac
    if _tmux has-session -t =cs 2>/dev/null; then
        _cs_tmux_managed || error "A tmux session named 'cs' exists but was not created by cs; close or rename it"
        # Best-effort tidiness check only. cs_checkout_writer above is the real
        # guard against double-launching a session; tmux automatic-rename can
        # rename a window out from under this name match, and the only cost of a
        # miss is a duplicate window name in the cs session, never a second live
        # launch. Do not add locking here for that benign case.
        if _tmux list-windows -t =cs -F '#{window_name}' 2>/dev/null | grep -Fxq "$window"; then
            error "A window named $window already exists in tmux session cs"
        fi
    fi
}

# How to reach the cs tmux session. tmux attach refuses to nest, so a caller
# already inside tmux is told to switch-client instead.
_spawn_attach_hint() {
    local program=tmux action=attach
    [ -z "${CS_TMUX_BIN:-}" ] || program=$(_sq "$CS_TMUX_BIN")
    [ -z "${TMUX:-}" ] || action=switch-client
    printf '%s %s -t cs' "$program" "$action"
}

_spawn_window() {  # name, token, optional published seed token
    local name="$1" token="$2" cmd
    # The token proves to the launch that this window is the spawn's own, so
    # only it consumes the seed unasked (see the seed consumer in
    # lib/75-launch.sh). It is correlation, not a secret: anyone who can read
    # the seed can read it, and `ps` shows it for as long as the launch runs.
    # `env` rather than a VAR=value prefix, which tmux's default-shell need
    # not understand.
    cmd="env $(_sq "CS_SPAWN_TOKEN=$token") $(_sq "$(_cs_self)") $(_sq "$name")"
    _group_step begun window
    _cs_tmux_window "$name" "$cmd" "${3:-}"
    _group_step "done" window "$_CS_TMUX_WID"
    info "spawned $name in tmux session cs (window $_CS_TMUX_WID). Attach: $(_spawn_attach_hint)"
}

# Open a window named <window> running <cmd> in the cs-owned tmux session, and
# leave its id in _CS_TMUX_WID. A global rather than printed: the options call
# below would print into a capture, and error would end only the capture.
# Nobody sits at a window cs opens, so <cmd> runs with CS_UNATTENDED=1: the
# launch there does not offer a pending update (offer_update_at_launch) or
# ask before creating a new session (_confirm_new_session), either question
# holding it at that window for good.
_CS_TMUX_WID=""
_cs_tmux_window() {  # window, cmd, optional published seed token
    _cs_tmux_new_window "$1" "env CS_UNATTENDED=1 $2" "${3:-}"
}

# Open a window named <window> running <cmd> as it is given in the cs-owned
# tmux session, and leave its id in _CS_TMUX_WID, as _cs_tmux_window does. A
# group's window (cs <group> --panes) opens its first pane through it, since
# the group's own open there is one a person sits at.
_cs_tmux_new_window() {  # window, cmd, optional published seed token
    local rc
    # Try to create the cs session outright: tmux rejects a duplicate -s name,
    # so "already exists" and "a concurrent spawner just created it" collapse
    # into the same fallthrough to new-window.
    if _CS_TMUX_WID=$(_tmux new-session -d -s cs -n "$1" -P -F '#{window_id}' "$2" 2>/dev/null); then
        # Plain target: tmux 3.6a rejects '=' anchors on the options commands;
        # exact 'cs' was just created by new-session, so this cannot misfire.
        _tmux set-option -t cs @cs_managed 1
        return 0
    else
        rc=$?
        # A signalled new-session may already have created its window.
        if [ -n "${_GROUP_STEPS:-}" ] && [ "$rc" -ge 128 ]; then
            _group_tmux_failure window "tmux new-session failed for $1" "$rc"
        fi
    fi
    _CS_TMUX_WID=$(_tmux new-window -t =cs -n "$1" -P -F '#{window_id}' "$2") || {
        rc=$?
        # Retire our seed before publishing a retryable failure. A signalled
        # tmux may have opened a window that still needs the seed.
        if [ "$rc" -lt 128 ] && [ -n "${3:-}" ]; then
            _spawn_take_back_seed "$1" "$3" || error "cannot take back the spawn seed for $1"
        fi
        _group_tmux_failure window "tmux new-window failed for $1" "$rc"
    }
}

# The sections a feature's brief carries, the feature skill's shape: the
# session that reads it has nothing else of the conversation that wrote it.
FEATURE_BRIEF_SECTIONS="Goal
Done when
Constraints
Context
Review
Report back"

# The section headings a brief carries, one per line, as Markdown reads
# them: a heading is `## ` and the title on a line of its own, with a CR, a
# byte-order mark on the first line, and trailing blanks ignored, and a
# line inside a ``` or ~~~ fence is text, not a heading. Bytes, whatever the
# locale: under a UTF-8 locale awk reads the mark as characters and the
# byte comparison below misses it.
_brief_sections() {  # file
    env LC_ALL=C awk '
        NR == 1 { sub(/^\xef\xbb\xbf/, "") }
        { sub(/\r$/, ""); sub(/[ \t]+$/, "") }
        /^(```|~~~)/ { fence = !fence; next }
        fence { next }
        /^## / { print substr($0, 4) }
    ' "$1"
}

# Refuse a feature brief that lacks a section, naming the first missing one.
_require_feature_brief() {  # file
    local section present
    present=$(_brief_sections "$1")
    while IFS= read -r section; do
        grep -q -x -F -- "$section" <<< "$present" \
            || error "cs -spawn --brief: $1 has no '## $section' section; a feature brief carries ## Goal, ## Done when, ## Constraints, ## Context, ## Review and ## Report back, each on its own line"
    done <<EOF
$FEATURE_BRIEF_SECTIONS
EOF
}

# Keep the preview and digest together even if another writer replaces the
# draft. The final dot preserves trailing newlines through command substitution.
# Reject NUL because a shell variable cannot carry it.
_spawn_approval() {  # brief, quoted arguments
    local bytes digest records patterns openings kind item hidden shown="" opens=""
    bytes=$(perl -e '
        while (1) {
            my $n = read STDIN, my $chunk, 65536;
            exit 1 unless defined $n;
            last unless $n;
            exit 1 if index($chunk, "\0") >= 0;
            print $chunk or exit 1;
        }
        print ".";
    ' < "$1") || error "cs -spawn: cannot read $1 as a text brief"
    bytes=${bytes%.}
    digest=$(printf '%s' "$bytes" | _cs_sha256_file) || error "cs -spawn: cannot compute the brief digest"
    records=$(printf '%s' "$bytes" | cs_brief_done_items /dev/stdin 1800) || error "cs -spawn: cannot read ## Done when"
    patterns=$(printf '%s' "$bytes" | cs_brief_items /dev/stdin "Allowed commands") || error "cs -spawn: cannot read ## Allowed commands"
    openings=$(printf '%s' "$bytes" | cs_brief_items /dev/stdin Sandbox) || error "cs -spawn: cannot read ## Sandbox"
    while IFS=$'\037' read -r kind _ item; do
        [ "$kind" = command ] || continue
        shown="${shown}Done when: $item
"
    done <<< "$records"
    while IFS= read -r item; do
        [ -n "$item" ] && _unattended_admits_wh "$item" || continue
        shown="${shown}Allowed commands: $item
"
    done <<< "$patterns"
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        kind=$(_unattended_sandbox_kind "$item") || error "cs -spawn: $1 changed while cs read it; run cs -spawn again"
        opens="$opens$kind: $item
"
    done <<< "$openings"
    if [ -n "$shown$opens" ]; then
        # The user approves what this list shows. A control character, a mark
        # that turns the reading order, one with no width or a blank that is
        # no space would show another item than the run gets. A joiner or
        # a variation selector stands only behind a character that is not
        # ASCII, as Persian and emoji write it. -C0: PERL_UNICODE would hand
        # this characters where it reads bytes.
        hidden=$(printf '%s' "$shown$opens" | perl -C0 -MEncode -0777 -ne '
            my $text = eval { decode("UTF-8", $_, Encode::FB_CROAK) };
            print "bytes that are not UTF-8" unless defined $text;
            printf "U+%04X", ord $1 if defined $text && $text =~ /
                (?! [\n\t\x20] | (?<=[^\x00-\x7F]) [\x{200C}\x{200D}\x{FE00}-\x{FE0F}] )
                ( [\p{Cc}\p{Cf}\p{Zs}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}\x{2800}] )/x;
        ') || error "cs -spawn: cannot check the items of the brief"
        [ -z "$hidden" ] ||
            error "cs -spawn: an item of the brief holds $hidden, which the list the user approves would not show; remove it"
    fi
    if [ -n "$shown" ]; then
        printf 'Outside the sandbox:\n%s' "$shown" >&2
    else
        echo "This brief starts nothing outside the sandbox." >&2
    fi
    [ -z "$opens" ] || printf 'The sandbox opens:\n%s' "$opens" >&2
    _request_error "$_GROUP_NAME" "an unattended spawn needs your approval; type: !cs -spawn$2 --brief-digest $digest"
}

run_spawn() {
    local name="" brief="" unattended="" job="" quoted="" digest=""
    local usage='Usage: cs -spawn <name> [--brief <file> [--unattended]] [--task "..."] ...'
    local tasks
    tasks=()
    while [ $# -gt 0 ]; do
        if [ -n "${_GROUP_SUBMIT:-}" ]; then
            case "$1" in
                --brief-digest) ;;
                --brief|--task|--job) printf -v quoted '%s %q %q' "$quoted" "$1" "${2:-}" ;;
                *) printf -v quoted '%s %q' "$quoted" "$1" ;;
            esac
        fi
        case "$1" in
            --task)
                [ $# -ge 2 ] || error "--task needs a value"
                shift
                local t
                t="$(_trim "$1")"
                [ -n "$t" ] || error "cs -spawn --task needs a non-empty task"
                _queue_require_single_line "$t"
                [ "$t" != "$SPAWN_BRIEF_MARK" ] \
                    || error "cs -spawn --task: '$SPAWN_BRIEF_MARK' marks where a seed's brief starts and cannot be a task"
                [ "$t" != "$SPAWN_UNATTENDED_MARK" ] \
                    || error "cs -spawn --task: '$SPAWN_UNATTENDED_MARK' marks a seed's unattended brief and cannot be a task"
                tasks+=("$t");;
            --brief)
                [ $# -ge 2 ] || error "--brief needs a file"
                shift
                [ -z "$brief" ] || error "cs -spawn takes one --brief"
                [ -f "$1" ] && [ -r "$1" ] || error "cs -spawn --brief: cannot read $1"
                [ -s "$1" ] || error "cs -spawn --brief: $1 is empty"
                brief="$1";;
            --brief-digest)
                [ "$#" -ge 2 ] || error "--brief-digest needs a value"
                [ -z "$digest" ] || error "cs -spawn takes one --brief-digest"
                shift
                [[ "$1" =~ ^[0-9a-f]{64}$ ]] || error "--brief-digest needs 64 lowercase hexadecimal digits"
                digest="$1";;
            --unattended) unattended=1;;
            --job)
                [ $# -ge 2 ] || error "--job needs a job id"
                shift
                [ -z "$job" ] || error "cs -spawn takes one --job"
                job="$1";;
            -*) error "Unknown option: $1. $usage";;
            *)
                [ -z "$name" ] || error "cs -spawn takes exactly one session name"
                name="$1";;
        esac
        shift
    done
    [ -n "$name" ] || error "$usage"
    if [ -n "$digest" ] && { [ -z "$unattended" ] || [ -z "$brief" ]; }; then
        error "--brief-digest requires --unattended and --brief"
    fi
    if [ -n "${_GROUP_SUBMIT:-}" ] && [ -n "$unattended" ] && [ -z "$brief" ]; then
        _request_error "$_GROUP_NAME" "an unattended spawn needs your approval; type: !cs -spawn$quoted"
        return 1
    fi
    if [ -n "${_GROUP_SUBMIT:-}" ] && [ -n "$job" ]; then
        _request_error "$_GROUP_NAME" "cs -spawn --job is job-send's own step; send the job with cs -group job-send $job"
        return 1
    fi
    # A job (lib/54-groups.sh) is a group's work for a base session on its
    # roster, carried by the job's brief; its id rides on line 2 of the seed.
    if [ -n "$job" ]; then
        _job_id_ok "$job" || error "cs -spawn --job: $job is not a job id"
        [ -z "$unattended" ] || error "cs -spawn --job: a job is no unattended run; drop --unattended"
        ! cs_split_worktree_name "$name" \
            || error "cs -spawn --job: $name is a feature; a job goes to a base session on the group's roster"
        [ -n "$brief" ] || error "cs -spawn --job needs --brief <file>, the job's brief"
    fi
    # An unattended run is a feature of its base, works its brief, and takes
    # its tasks from the brief's ## Tasks alone.
    if [ -n "$unattended" ]; then
        cs_split_worktree_name "$name" || error "cs -spawn --unattended needs a feature name, <base>@<task>: $name"
        [ -n "$brief" ] || error "cs -spawn --unattended needs --brief <file>"
        [ "${#tasks[@]}" -eq 0 ] || error "cs -spawn --unattended takes its tasks from the brief's ## Tasks; drop --task"
    fi
    if cs_split_worktree_name "$name"; then
        [ -z "$brief" ] || _require_feature_brief "$brief"
    else
        validate_session_name "$name"
    fi
    name=$(_on_disk_session_name "$name")
    if [ -n "$unattended" ]; then
        _require_unattended_brief "$brief" "$name"
        if [ -n "${_GROUP_SUBMIT:-}" ]; then
            _spawn_approval "$brief" "$quoted"
            return 1
        fi
        _unattended_spawn_precheck "$name"
    elif [ -n "${_GROUP_SUBMIT:-}" ]; then
        _group_submit spawn "$brief" "$name" ${tasks[@]+"${tasks[@]}"}
        return
    fi
    # The spawner is whatever the environment says. It becomes the worker's
    # report-back address and goes into its kick prompt, so it must be a
    # session name; an empty one means "no spawner" (no report-back wiring).
    local spawner="${CLAUDE_SESSION_NAME:-}"
    if [ -n "$spawner" ] && ! cs_split_worktree_name "$spawner"; then
        # validate_session_name exits on a bad name; a subshell turns that
        # into a status so the error can name where the name came from.
        ( validate_session_name "$spawner" ) >/dev/null 2>&1 \
            || error "cs -spawn: CLAUDE_SESSION_NAME is not a session name: $spawner"
    fi
    [ -z "$spawner" ] || spawner=$(_on_disk_session_name "$spawner")
    # The spawn's own window runs a seed's tasks and brief unasked, so a seed
    # for a session that already exists is work handed to that session's
    # user. Another session's work goes through task mail they accept; a
    # terminal outside any session, and the base briefing one of its own
    # features, are that user. A feature is not its base's user, nor a
    # sibling's. A group's job reaches a member of its roster that said yes,
    # at /group add, to being spawned with one (_group_consents), and only
    # while the job is open (_job_check_takeable).
    local refusal="session $spawner cannot hand work to the existing session $name; send it as task mail for $name's user to accept: cs -msg $name --kind task \"<task>\""
    if [ -n "$job" ]; then
        [ -n "$spawner" ] || error "cs -spawn --job runs inside the group's own session; CLAUDE_SESSION_NAME is not set"
        _spawn_job_consented "$spawner" "$name" || error "$refusal"
        _job_check_takeable "$spawner" "$job" "$name" spawn "$_SPAWN_GIVEN_TOKEN"
    elif [ -n "$spawner" ] && { [ "${#tasks[@]}" -gt 0 ] || [ -n "$brief" ]; } \
        && is_session_dir "$SESSIONS_ROOT/$name" \
        && ! { [ "$name" != "${name%%@*}" ] && _feature_of_base "$name" "$spawner"; }; then
        error "$refusal"
    fi
    _spawn_precheck "$name" "$name" "cs -spawn" "${job:+$spawner/$job}"
    # One token per spawn, for the window command and the seed alike. The
    # launch consumes the seed unasked only when the two match. A group's
    # job-send draws it first (_SPAWN_GIVEN_TOKEN), as its sent file records
    # it before the spawn.
    local token="$_SPAWN_GIVEN_TOKEN" published=""
    if [ -z "$token" ]; then
        token=$(_spawn_new_token) || error "cs -spawn: could not read 16 random bytes from /dev/urandom"
    fi
    # A brief is staged with a seed even when there are no tasks: the seed
    # carries the spawner, which the brief's report-back line needs.
    if [ "${#tasks[@]}" -gt 0 ] || [ -n "$brief" ]; then
        local sdir="$SESSIONS_ROOT/.spawn" seed staged
        seed="$sdir/$name.seed"
        [ ! -f "$seed" ] || error "A pending spawn for $name exists: $seed"
        mkdir -p "$sdir" || error "cs -spawn: cannot create $sdir"
        # The whole spawn is one file: the token, the spawner, one task per
        # line, then the brief marker and the brief verbatim. It is written
        # under a name of its own and published with ln, which refuses an
        # existing name, so two spawns of one name cannot both publish and a
        # seed never pairs with another run's brief. A run killed before ln
        # leaves only its own dot-named temp, which no launch reads. Each step
        # is an AND list, which errexit does not judge, so every abort is
        # explicit.
        staged=$(cs_mktemp_in "$sdir" ".$name.seed.XXXXXX") \
            || error "cs -spawn: cannot stage the seed in $sdir"
        # One printf for the lines before the brief, so one status covers
        # them: a brace group reports only its LAST command. An empty array is
        # unbound under bash 3.2's set -u; the guard expands to nothing then.
        local _payload _t _tab=$'\t'
        _payload="$token
$spawner${job:+$_tab$job}
"
        for _t in ${tasks[@]+"${tasks[@]}"}; do _payload="$_payload$_t
"; done
        [ -z "$unattended" ] || _payload="$_payload$SPAWN_UNATTENDED_MARK
"
        [ -z "$brief" ] || _payload="$_payload$SPAWN_BRIEF_MARK
"
        { printf '%s' "$_payload" && { [ -z "$brief" ] || cat -- "$brief"; }; } > "$staged" \
            || { rm -f "$staged" 2>/dev/null || :; error "cs -spawn: cannot stage the seed in $sdir"; }
        if [ -n "$digest" ]; then
            # An unattended seed has no task lines. Its token, spawner and
            # two markers occupy four lines. Hash the bytes ln will publish.
            local staged_digest
            if ! staged_digest=$(tail -n +5 "$staged" | _cs_sha256_file); then
                rm -f "$staged" || error "cs -spawn: cannot remove $staged"
                error "cs -spawn: cannot compute the staged brief digest"
            fi
            if [ "$staged_digest" != "$digest" ]; then
                rm -f "$staged" || error "cs -spawn: cannot remove $staged"
                error "cs -spawn: the brief changed after the approval line was printed. Run cs -spawn again in the group to print a new line."
            fi
        fi
        if ! ln "$staged" "$seed" 2>/dev/null; then
            rm -f "$staged" 2>/dev/null || :
            [ ! -e "$seed" ] || error "A pending spawn for $name exists: $seed"
            error "cs -spawn: cannot publish the seed in $sdir (ln failed; the filesystem may not support hard links)"
        fi
        published=$token
        rm -f "$staged" || warn "cs -spawn: could not remove the staging file $staged"
    fi
    [ -z "$unattended" ] || info "$_CS_UNATTENDED_SUMMARY"
    _spawn_window "$name" "$token" "$published"
}
