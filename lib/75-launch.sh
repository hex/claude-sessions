# ABOUTME: launch_claude_code: the resume/name/color-aware claude exec path.
# ABOUTME: The final step of opening any session.

# The parent: UUID in a handoff's YAML frontmatter, the conversation that wrote
# it. Prints nothing when the frontmatter names none.
_handoff_parent() {  # handoff_file
    awk '
        NR==1 { if ($0 != "---") exit; next }
        $0 == "---" { exit }
        /^parent:[[:space:]]*/ {
            sub(/^parent:[[:space:]]*/, "")
            gsub(/[[:space:]\r]+$/, "")
            print; exit
        }
    ' "$1" 2>/dev/null
}

# True when the handoff's parent: UUID appears in this checkout's session log,
# meaning this machine ran the conversation that wrote it. The log is
# machine-local by design, so a co-worker's handoff — and this user's own from a
# second machine — both read as absent. This is provenance for the offer to
# show, not a filter: the pick deliberately still offers a handoff from
# elsewhere, because continuing one on another machine is a working flow.
_handoff_is_local() {  # handoff_file, session_dir
    local log parent
    log="$(cs_private_dir "$2/.cs")/session.log" || return 1
    [ -f "$log" ] || return 1
    parent=$(_handoff_parent "$1")
    [ -n "$parent" ] || return 1
    # Anchored to the line session-start.sh writes, not a bare substring: this
    # file can hold the `BASH:` command lines the retired bash-logger hook
    # appended, so an unanchored match reads a logged `claude --resume <uuid>`
    # as proof this checkout ran that conversation and drops the one warning
    # shown before r.
    grep -Fq "Session started" "$log" 2>/dev/null \
        && grep -E -q "Session started \(.*ID: $parent\)" "$log" 2>/dev/null
}

# The last context usage stamped in this session, 0-100, or nothing.
# cs-statusline keys the stamp by SESSION NAME, not by conversation, so it is
# the newest render from any conversation opened here — usually the one being
# resumed, but not when a second conversation (a teammate, or one opened
# outside cs) rendered more recently. The card words it that way rather than
# claiming more than the file knows. Silent on every unusable shape: the stamp
# only exists where the status line is installed, so the readout is a bonus and
# never a reason to fail a launch. 10# because a stamp like 08 is a hard
# arithmetic error read as octal.
# The forcing ships on, so a machine that has never been told gets one notice
# at launch and never again. Marker under the config dir, beside the status
# line's caps answer; an unwritable config dir prints the notice every launch
# rather than aborting the launch, which is the harmless half of the trade.
_rotate_force_notice_file() {
    local dir
    dir=$(_cs_config_dir) || return 1
    echo "$dir/rotate-force-notice"
}

_rotate_force_notice() {
    local f
    # The mod that forces is a function-hooks plugin: without the loader flag
    # (withheld by CS_NO_FUNCTION_HOOKS, or 0 from the shell) nothing rotates,
    # so there is nothing to announce and the marker must stay unspent.
    case "${CLAUDE_CODE_ENABLE_FUNCTION_HOOKS:-}" in ''|0) return 0 ;; esac
    [ "${CS_ROTATE_DISABLE:-}" != 1 ] || return 0
    # No folder for cs's records leaves f empty: the notice prints at every
    # launch, as it does when the folder cannot be written.
    if ! f=$(_rotate_force_notice_file); then f=""; fi
    [ -z "$f" ] || [ ! -f "$f" ] || return 0
    printf '%s\n' "cs now rotates a conversation on its own once it ends a turn past its forced mark, the last point that leaves room for a handoff before compaction: it writes a handoff, then counts down 20 seconds to the /clear (press Ctrl+X 1 to go now, type anything to stop it)."
    printf '%s\n' "To turn that off, export CS_ROTATE_DISABLE=1. Said once per machine."
    [ -n "$f" ] || return 0
    mkdir -p "$(dirname "$f")" 2>/dev/null && { printf '%s\n' "notified" > "$f"; } 2>/dev/null || true
}

_resume_context_pct() {  # session_dir
    local f="$1/.cs/local/context-pct" v=""
    [ -f "$f" ] || return 0
    v=$(tr -d '[:space:]' < "$f" 2>/dev/null || true)
    case "$v" in ''|*[!0-9]*) return 0 ;; esac
    # Assignment, not (( )): the latter returns 1 on a zero value, which under
    # set -e would end the launch on a legitimately empty context window.
    v=$((10#$v))
    [ "$v" -le 100 ] || return 0
    printf '%s' "$v"
}

# The bound conversation's token verdict sets the default. For older
# readings or a different conversation, use the gauge's 40/60 fallback.
# CS_ROTATE_DISABLE=1 turns rotation off, and with it the warning: the ask
# keeps its resume default.
_resume_context_heat() {  # pct, session dir, bound conversation id
    local warn=40 crit=60 verdict _c _hu _ro _fo _win sid marks="$2/.cs/local/context-marks"
    if [ "${CS_ROTATE_DISABLE:-}" = 1 ]; then
        echo none
        return
    fi
    if [ -n "$3" ] && [ -f "$marks" ] && read -r verdict _c _hu _ro _fo _win sid 2>/dev/null < "$marks" &&
        [ "$sid" = "$3" ]; then
        case "$verdict" in
            rotate|forced) echo crit; return ;;
            heads-up) echo warn; return ;;
            ok|off) echo none; return ;;
        esac
    fi
    if [ -z "$1" ]; then
        echo none
    elif [ "$1" -ge "$crit" ]; then
        echo crit
    elif [ "$1" -ge "$warn" ]; then
        echo warn
    else
        echo none
    fi
}

# Drop a rotation marker the user declined to consume. Armed by the rotate
# skill for a /clear, or by an earlier r, it must not outlive the answer: left
# in place it would be consumed by an unrelated /clear hours later, injecting a
# handoff the user already passed on. Announced, because a silent removal turns
# the /clear route into a no-op the user cannot explain.
#
# Pass the handoff that is still pending AFTER this answer, empty when none is.
# Only then does pointing at r hold: an orphaned marker names a spent handoff,
# the r fallthrough is reached precisely because no handoff was offered, and d
# retires the one it had. Offering r in those cases sends the user back for
# something that no longer exists.
_disarm_rotation_marker() {  # session_dir [surviving_handoff]
    local marker
    marker="$(cs_private_dir "$1/.cs")/pending-handoff" || return 0
    [ -f "$marker" ] || return 0
    rm -f "$marker" 2>/dev/null || true
    # An explicit if: `[ ... ] && return 0` as the last command returns 1 when
    # the test fails, which set -e reads as this function failing.
    if [ -z "${2:-}" ]; then
        printf "${DIM}Rotation marker disarmed.${NC}\n"
        return 0
    fi
    printf "${DIM}Rotation marker disarmed; the handoff stays pending — answer r, or re-run the rotate skill.${NC}\n"
}

# A session whose .cs/claude-config exists keeps Claude Code's whole config
# dir there (transcripts, prompt history, .claude.json and its backups), so an
# encrypted session's conversation never lands in ~/.claude. The login stays
# the one the shell would use: CLAUDE_SECURESTORAGE_CONFIG_DIR names the
# keychain entry independently of the config dir, and empty selects the
# default entry. A value inherited from a parent launch into such a session is
# recognisable by its path. That launch kept the shell's own config dir in
# CLAUDE_SECURESTORAGE_CONFIG_DIR (empty for ~/.claude), so CLAUDE_CONFIG_DIR
# goes back to that dir: a session without the link opens on the shell's own
# config, where _claude_project_dir looked for its conversations before this
# export ran, and an encrypted one shares from it. A shell that exported its own
# CLAUDE_SECURESTORAGE_CONFIG_DIR handed the parent launch that value instead,
# so the nested launch opens on it: one variable cannot carry both.
_export_session_claude_config() {  # session_dir
    local config="$1/.cs/claude-config" shell_config
    case "${CLAUDE_CONFIG_DIR:-}" in
        */.cs/claude-config)
            shell_config="${CLAUDE_SECURESTORAGE_CONFIG_DIR:-}"
            unset CLAUDE_CONFIG_DIR CLAUDE_SECURESTORAGE_CONFIG_DIR
            [ -z "$shell_config" ] || export CLAUDE_CONFIG_DIR="$shell_config"
            ;;
    esac
    [ -e "$config" ] || return 0
    _link_shared_claude_config "$config" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    # Claude Code keeps .claude.json beside the config dir by default, inside it
    # when CLAUDE_CONFIG_DIR is set.
    _seed_session_claude_json "$config" "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
    export CLAUDE_SECURESTORAGE_CONFIG_DIR="${CLAUDE_SECURESTORAGE_CONFIG_DIR-${CLAUDE_CONFIG_DIR-}}"
    export CLAUDE_CONFIG_DIR="$config"
}

# The session's config dir shares the shell's settings, instructions and
# extensions by symlink, so hooks, skills and plugins behave as they do
# anywhere else. Only these names are shared: everything else Claude Code
# writes (projects/, history.jsonl, backups/, todos/) is born in the session's
# config dir and stays behind the vault. An entry already there is the
# session's own and is left alone.
_link_shared_claude_config() {  # session_config_dir, shell_config_dir
    local name
    for name in settings.json settings.local.json CLAUDE.md AGENTS.md rules skills \
        commands agents hooks plugins output-styles keybindings.json vale; do
        [ -e "$2/$name" ] || continue
        [ -e "$1/$name" ] || [ -L "$1/$name" ] && continue
        ln -s "$2/$name" "$1/$name" || error "could not link $1/$name to $2/$name."
    done
}

# The session's .claude.json starts once as a copy of the shell's, so the
# login's onboarding and preferences carry over, with every project's record
# dropped: each keeps that project's last prompt in plaintext. From then on it
# is the session's own. jq exits 0 on an empty file and prints nothing, so -e
# is what turns an empty or unreadable source into a refusal.
_seed_session_claude_json() {  # session_config_dir, shell_claude_json
    local dest="$1/.claude.json" tmp
    [ -e "$dest" ] || [ -L "$dest" ] && return 0
    [ -e "$2" ] || return 0
    tmp=$(cs_mktemp_in "$1" .claude.json.XXXXXX) || error "could not create a temporary file in $1."
    if ! jq -e '.projects = {}' "$2" > "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        error "$2 is not a JSON object cs can copy into $1; fix it, then reopen."
    fi
    mv "$tmp" "$dest" || { rm -f "$tmp"; error "could not write $dest."; }
}

# One row of the pending-handoff answers: the key, a padded label, and a dim
# consequence column, in the already-open menu's layout.
_resume_menu_row() {  # key color label consequence
    printf '    %b%b%s%b  %b%-16s%b%b%s%b\n' \
        "$BOLD" "$2" "$1" "$NC" "$WHITE" "$3" "$NC" "$DIM" "$4" "$NC"
}

# Why job <group>/<id>, which a spawn seed names, is over, on stdout: it is
# closed (its outcome named), or its group is no session. rc 1, printing
# nothing, while the job is open, for a spawner that is no session name,
# and for a job its group, still a session, has no record of (one the
# group never made, or a record removed by hand): the take refuses each
# (captured).
_launch_seed_job_over() {  # group, id
    local jobdir="$SESSIONS_ROOT/$1/.cs/local/jobs/$2"
    case "$1" in
        '' | *@* | */* | . | ..) return 1 ;;
    esac
    ( validate_session_name "$1" ) > /dev/null 2>&1 || return 1
    if ! is_session_dir "$SESSIONS_ROOT/$1"; then
        printf '%s is no session\n' "$1"
        return 0
    fi
    _job_closed "$jobdir" || return 1
    printf 'it is closed as %s\n' "$(_job_outcome_of "$jobdir")"
}

# Who took job <group>/<id>, which the seed with line 1 <token> names for
# <session>, when the claim on the checkout of <session dir> names that job
# and holds a take, on stdout:
#   own                  this session took it by the spawn route and the seed
#                        is the one the group's job-send staged last (its
#                        token is the last spawn's in the job's sent): an
#                        open that took the job with this seed and stopped
#                        before the seed was spent
#   <route> \037 <session>   another route took it (mail, self)
# rc 1, printing nothing, for everything else: no claim, another job's, a
# claim nobody took, and a spawn-route take this seed cannot show as its
# own, which _claim_take then refuses or makes (captured).
_launch_seed_job_taken() {  # group, id, session, session dir, token
    local rec rc=0 g j taker cdir route
    rec=$(cs_checkout_claims "$4") || rc=$?
    [ "$rc" = 0 ] || return 1
    rec=$(_claim_select "$rec" live "$1" "$2") || return 1
    IFS=$'\037' read -r _ g j _ taker cdir <<< "$rec"
    [ "$g" = "$1" ] && [ "$j" = "$2" ] && [ "$taker" != - ] || return 1
    route=$(_claim_taken_field "$cdir" route)
    case "$route" in
        spawn)
            [ "$taker" = "$3" ] || [ "$SESSIONS_ROOT/$taker" -ef "$SESSIONS_ROOT/$3" ] || return 1
            [ -n "$5" ] && [ "$5" = "$(_job_last_spawn_token "$SESSIONS_ROOT/$1/.cs/local/jobs/$2")" ] || return 1
            printf 'own\n'
            ;;
        mail | self) printf '%s\037%s\n' "$route" "$taker" ;;
        *) return 1 ;;
    esac
}

# True when the seed staged for <session> is the one this open's window was
# spawned with (<token>, the window's CS_SPAWN_TOKEN, is its line 1), names
# job <group>/<id> on line 2, and is not past the hour after which the seed
# block sets a seed aside: the open of the job's own spawned window, which
# takes the job in the seed block.
_launch_seed_is_the_jobs_own() {  # session, group, id, token
    local seed="$SESSIONS_ROOT/.spawn/$1.seed" first="" second="" now
    [ -n "$4" ] && [ -f "$seed" ] && [ ! -L "$seed" ] || return 1
    { IFS= read -r first && IFS= read -r second; } < "$seed" || return 1
    [ "$first" = "$4" ] && [ "$second" = "$2"$'\t'"$3" ] || return 1
    now=$(date +%s)
    [ "$(( now - $(_epoch_mtime "$seed") ))" -le 3600 ] || return 1
}

# The job, <group>/<id>, whose hold on the checkout the person at the
# terminal said yes to opening over, at the gate's first call. A shell
# variable, never exported: it is this open's answer alone.
_CS_GATE_YES=""
# The fenced job, <group>/<id>, whose own spawned window this open is, and
# the generation of its reservation (_launch_fenced_seed). _CS_FENCED_REF is
# that reservation, and after the gate's second call the live fenced take of
# the session being opened, which _claude_launch_args binds each claude to.
_CS_FENCED_OPEN=""
_CS_FENCED_REF=""
_CS_FENCED_GENERATION=""

_launch_fenced_seed() {  # session, records, token
    local kind group job member taker dir generation
    while IFS=$'\037' read -r kind group job member taker dir; do
        [ "$kind" = fenced ] && [ "$member" = "$1" ] || continue
        _launch_seed_is_the_jobs_own "$1" "$group" "$job" "$3" || continue
        generation=$(_job_spawn_generation "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" "$3") || continue
        [ "$generation" = "$(_claim_generation "$dir")" ] || continue
        _CS_FENCED_REF=$(_claim_ref_of "$dir") || return 1
        _CS_FENCED_GENERATION="$generation"
        _CS_FENCED_OPEN="$group/$job"
        return 0
    done <<< "$2"
    return 1
}

# Settles one open of a folder that holds a live fenced take, whose claim
# folder is <claim dir>. It returns for the recorded taker, by name, once the
# fence policy admits it: that open's claude carries the take's fence
# (_fence_launch_args). Any other claude there would start without it, or
# beside other settings, so the open is refused: another name for the folder;
# claude remote-control, which builds no claude command line; and a taker
# that is also a group or has an unattended run going, as either adds
# settings of its own (_claude_launch_args). cs -group add and cs -spawn
# keep a member from being either, but nothing holds that until here.
_launch_fenced_taker() {  # session_name, session_dir, claim dir, [remote mode]
    local ref job taker also=""
    ref=$(_claim_ref_of "$3") || error "invalid claim folder: $3"
    job="${ref#*/fenced/}"
    job="${job%@*}/${job#*@}"
    taker=$(_claim_taken_field "$3" session)
    if [ "$taker" != "$1" ]; then
        [ ! "$SESSIONS_ROOT/$taker" -ef "$2" ] || error "fenced job $job is taken by $taker; open it with: cs $taker"
        error "fenced job $job is taken by $taker, which no longer names this folder; $1 cannot start"
    fi
    [ -z "${4:-}" ] || error "fenced job $job is taken by $1, and claude remote-control starts without its fence; open it with: cs $1"
    if _group_members "$SESSIONS_ROOT/$1" > /dev/null; then
        also="is a group with a roster of its own"
    elif _unattended_rails_on "$1"; then
        also="has an unattended run going"
    fi
    [ -z "$also" ] || error "fenced job $job is taken by $1, which $also, so its claude would get settings beside the fence; $1 cannot start"
    # The gate has checked the ref the spawned window's seed names already.
    [ "$ref" = "$_CS_FENCED_REF" ] || _fence_check "$1" "$2" "$ref"
}

# Every open of <session> but its own spawned job window's asks here whether
# a job's claim holds the checkout its folder lies in (architecture 5.6),
# at two calls.
# The first (<first> set), before the open writes anything in the session's
# folder, refuses or asks, so an open that is refused leaves the checkout
# and its .cs/ as they were: an open nobody sits at and one with no
# terminal are refused, and a terminal is asked. It lets through the
# session that took the claim's job, and the job's own spawned window
# (_launch_seed_is_the_jobs_own), which takes it in the seed block. A yes
# is kept in _CS_GATE_YES and records nothing yet.
# The second, after the seed block and before claude starts: the claim a
# session took for its own job (the spawned window, a hand open that took
# the job's seed, or the member reopened while its job runs) passes in
# silence, and its snapshot, head and branch are written now if they are
# not yet (_claim_snapshot): nothing between here and claude's start writes
# outside .cs/, which cs_checkout_status leaves out. Any other open of a
# held checkout is recorded in the claim's shared, on the yes the first
# call got; a claim that came to hold the checkout since that call is
# asked about here.
# A live fenced take on the folder is settled first, at both calls, for
# every open there (_launch_fenced_taker). The first call finds it among the
# checkout's claims. The second finds it by the taker's token, as the folder
# may since have become a Git root of its own, whose claims do not hold it;
# it leaves the take in _CS_FENCED_REF, so no claude this open starts goes
# without the fence. Any other session of a fenced checkout is refused
# (_claim_refuse_fenced).
_launch_checkout_gate() {  # session_name, session_dir, unattended, [first, spawn token, remote mode]
    local name="$1" dir="$2" unattended="${3:-}" first="${4:-}" token="${5:-}" remote="${6:-}"
    local rec rc=0 kind group job member taker cdir ref why top held answer=""
    if [ -z "$first" ]; then
        local fenced_job
        if [ -n "${_CS_FENCED_REF:-}" ]; then
            _fence_check "$name" "$dir" "$_CS_FENCED_REF"
        fi
        fenced_job=$(_claim_fenced_job_of "$name") || {
            [ "$?" != 1 ] || exit 1
            error "cannot verify the fenced take of $name; it cannot start"
        }
        if [ -n "$fenced_job" ]; then
            cdir=$(_claim_naming_job "${fenced_job%/*}" "${fenced_job#*/}") \
                || error "cannot verify the fenced take of $name; it cannot start"
            _launch_fenced_taker "$name" "$dir" "$cdir" "$remote"
            _CS_FENCED_REF=$(_claim_ref_of "$cdir") && top=$(_claim_checkout "$cdir") \
                || error "cannot verify the fenced take of $name; it cannot start"
            _claim_snapshot "$_CS_FENCED_REF" "$top"
            return 0
        fi
    fi
    # The session lock already advertises this opener at the final gate.
    # Serialize its read with any publisher that scanned before that lock
    # appeared. A publisher creating the root later sees our session lock.
    local mutex=""
    if [ -z "$first" ] && _claim_listable "$SESSIONS_ROOT/.checkouts"; then
        mutex="$SESSIONS_ROOT/.checkouts/.mutex.lock"
        _cs_lock "$mutex" 10 || error "cannot verify the claims on $name's checkout while $mutex is unavailable"
    fi
    rec=$(_claim_guard_git; cs_checkout_claims "$dir") || rc=$?
    _cs_unlock "$mutex"
    case "$rc" in
        0)
            if [ -n "$first" ] && [ -n "$token" ] && _launch_fenced_seed "$name" "$rec" "$token"; then
                _fence_check "$name" "$dir" "$_CS_FENCED_REF"
                return 0
            fi
            while IFS=$'\037' read -r kind group job member taker cdir; do
                if [ -n "$first" ] && [ "$kind" = fenced ] && [ "$taker" != - ] \
                    && [ "$SESSIONS_ROOT/$taker" -ef "$dir" ] \
                    && ! _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$job"; then
                    _launch_fenced_taker "$name" "$dir" "$cdir"
                    return 0
                fi
                if [ "$kind" = fenced ] && [ "$taker" = "$name" ]; then
                    ref=$(_claim_ref_of "$cdir") || error "invalid claim folder: $cdir"
                    _fence_check "$name" "$dir" "$ref"
                fi
            done <<< "$rec"
            _claim_refuse_fenced "$name" "$rec"
            rec=$(_claim_select "$rec" claim) || return 0
            IFS=$'\037' read -r _ group job member taker cdir <<< "$rec"
            ref=$(_claim_ref_of "$cdir") || error "invalid claim folder: $cdir"
            ;;
        1) return 0 ;;
        3)
            # A stale claim holds nothing (ruling 13): named once, at the
            # second call, and the open goes on; cs removes no claim.
            [ -z "$first" ] || return 0
            while IFS=$'\037' read -r _ group job cdir why; do
                warn "The claim of job $group/$job on $name's checkout is stale ($why); $(_claim_stale_recovery "$cdir")"
            done <<< "$rec"
            return 0
            ;;
        *)
            rec=$(_claim_select "$rec" broken) \
                || error "cs could not tell whether a job holds $name's checkout: cs cannot read the checkout of $dir"
            error "cs could not tell whether a job holds $name's checkout: $(_claim_walk_problem "${rec#broken$'\037'}" claim)"
            ;;
    esac
    if [ "$taker" != - ] && { [ "$taker" = "$name" ] || [ "$SESSIONS_ROOT/$taker" -ef "$SESSIONS_ROOT/$name" ]; }; then
        [ -z "$first" ] || return 0
        top=$(cs_checkout_key "$dir") || error "cs cannot read the checkout of $dir, so it cannot write the job's snapshot"
        _claim_snapshot "$ref" "${top#*$'\037'}"
        return 0
    fi
    if [ -n "$first" ] && [ "$taker" = - ] && _launch_seed_is_the_jobs_own "$name" "$group" "$job" "$token"; then
        return 0
    fi
    # Any other open asks the user, as one writer at a time is the rule
    # the claim keeps (ruling 5). Nobody sits at an unattended open, and
    # the answer is a keypress on a terminal, never redirected stdin.
    held="$name's checkout is held by job $group/$job ($member)"
    if [ -n "$first" ] || [ "$_CS_GATE_YES" != "$group/$job" ]; then
        [ -z "$unattended" ] || error "$held; an open nobody sits at asks no question, so cs does not open it"
        [ -t 0 ] || error "$held; open it on a terminal to be asked whether to open it anyway"
        printf '%s. Open it anyway? [y/N] ' "$held"
        IFS= read -rsn1 answer || answer=""
        echo
        case "$answer" in
            y | Y) ;;
            *) error "$held; not opened" ;;
        esac
    fi
    if [ -n "$first" ]; then
        _CS_GATE_YES="$group/$job"
        return 0
    fi
    _claim_mark_shared "$ref" "$name" \
        || error "$held, and cs cannot record in $cdir/shared that $name shares it; not opened"
}

# True when the other agent has the session open as this open begins. The
# session was prepared for that one, and a conversation is at work in it: such
# an open runs no pre-open command, moves no conversation and migrates nothing.
_open_beside() {  # meta_dir, set for a --codex open
    local other=codex
    [ -z "$2" ] || other=claude
    [ -n "$(cs_seat_pid "$1" "$other")" ]
}

# Empties the log of the files each agent claimed (cs_edit_claim) at an open
# that finds the other agent gone and none of those files changed: no line of
# it can refuse an edit then. When git cannot tell, the log stays.
_drop_settled_edits() {  # session_dir, set for a --codex open
    local log="$1/.cs/local/edits" path paths=() changed
    [ -s "$log" ] && ! _open_beside "$1/.cs" "$2" || return 0
    while IFS= read -r path; do
        paths+=("$path")
    done <<< "$(awk '{ sub(/^[^\t]*\t[^\t]*\t/, "") } !seen[$0]++' "$log")"
    changed=$(git -C "$1" --no-optional-locks --literal-pathspecs status --porcelain --untracked-files=normal -- "${paths[@]}" 2>/dev/null) || return 0
    [ -n "$changed" ] || rm -f "$log"
}

launch_claude_code() {
    local session_name="$1"
    local session_dir="$2"
    local is_new="$3"
    local force="${4:-}"
    # What claude is told the session is called, and what ps shows for a
    # running one (cs_claude_name).
    local claude_name
    claude_name=$(cs_claude_name "$session_name")
    local merge_feature="${5:-}"
    # Set for `cs <name> --remote`: the permission mode the server passes to
    # the sessions it starts. Empty for every other open.
    local remote_mode="${6:-}"
    local resume_flag="${7:-}"
    # Set when the open runs where nobody sits (CS_UNATTENDED, which every
    # window cs opens carries): the checkout gate asks no question there.
    local launch_unattended="${8:-}"
    # Set for `cs <name> --codex`: codex runs in claude's place.
    local codex="${9:-}"

    # The spawn token (see the seed consumer below) proves THIS window to
    # THIS session only. Taken into a plain variable and dropped from the
    # environment here, before the lock: its collision menu re-execs cs for
    # a feature of the session, and an exported token would ride along and
    # prove the redirected launch to a seed staged for that feature (Codex
    # round 2, audit H2).
    local _spawn_token="${CS_SPAWN_TOKEN:-}"
    unset CS_SPAWN_TOKEN
    # A tmux window can carry the environment of the group whose claude
    # started the server. Only _group_launch_args names a group's launch, so
    # scripts can read the name as "this claude's shell is sandboxed".
    unset CS_GROUP_LAUNCH

    # claude remote-control builds no claude command line, so a group's
    # members (_group_attach_args) would not be attached.
    if [ -n "$remote_mode" ] && _group_members "$session_dir" > /dev/null; then
        error "$session_name is a group: claude remote-control attaches none of its members' folders, so cs does not serve it with --remote. Open it with: cs $session_name"
    fi

    # Acquire session lock before anything else
    acquire_session_lock "$session_dir/.cs" "$force" "$session_name" "${remote_mode:+remote}" "$resume_flag" "$codex"
    # A force chosen at the collision menu is equivalent to --force for the
    # rest of the launch.
    [ "${CS_COLLISION_FORCE:-}" = "1" ] && force="true"
    # The traps read the path from a global when they fire, never from text
    # spliced into them: a " or $( in the sessions root would be run as code.
    # Global, not local: the EXIT trap fires after this function has returned.
    _CS_LOCK_META_DIR="$session_dir/.cs"
    # Each step of the EXIT trap runs whatever the one before it did: a
    # step that fails under errexit (a write to a terminal hung up under
    # cs) would otherwise end the trap, leaving a run unparked and the
    # session locked.
    trap 'reset_tab_title || true; _unattended_refused_start || true; _spawn_put_back_claim || true; release_session_lock "$_CS_LOCK_META_DIR" || true; _codex_close_requests || true; _detach_opened_vault' EXIT
    # An INT that lands while cs_tmux_title_window holds the title lock makes
    # release_session_lock skip (one _cs_lock at a time); the lock left names
    # a dead pid and the next open reclaims it. Decided; do not re-fix.
    trap 'reset_tab_title; release_session_lock "$_CS_LOCK_META_DIR"; exit 130' INT TERM

    _drop_settled_edits "$session_dir" "$codex"

    # Opening an archived session revives it. Placed after lock acquisition so
    # a cancelled collision menu leaves the marker in place; the removal is
    # left uncommitted, like every cs edit to session content.
    if [ -f "$session_dir/.cs/archived" ]; then
        rm -f "$session_dir/.cs/archived"
        notice .cs/archived "removed, so the session is active again"
    fi

    # Read the session's recorded UUID (allocated by create_session_structure
    # on new sessions or bound by migrate_session Phase 8 to a transcript on
    # disk). Used for both the CS_CLAUDE_SESSION_ID env export below and for
    # the spawn args at exec time. Empty on an existing session that has never
    # had a conversation, such as the first open after cs -adopt; the launch
    # below starts one and records it. Both recorded values reach claude's
    # argv, so each is checked here: a value that is not a UUID names no
    # conversation and counts as empty, a colour claude would reject passes no
    # colour. Neither is dropped without a line saying so.
    local claude_session_id claude_session_color
    claude_session_id=$(_read_local_state "$session_dir/.cs/local/state" claude_session_id)
    if [ -n "$claude_session_id" ] && ! _is_uuid "$claude_session_id"; then
        warn "ignoring claude_session_id in .cs/local/state: not a UUID, so it names no conversation"
        claude_session_id=""
    fi
    # No recorded conversation does not mean no conversation: a feature
    # worktree's open runs no migrate_session, so Phase 8 never looked, and a
    # dropped non-UUID leaves the slot empty with the transcript still on disk.
    # Look once at the folder's transcripts before calling the session unbound,
    # so a real conversation is offered rather than abandoned.
    # A --codex open binds none: it starts no claude, and the claude beside it
    # records its own.
    if [ -z "$claude_session_id" ] && [ "$is_new" = "false" ] && [ -z "$codex" ]; then
        local _found
        _found=$(_discover_session_uuid_in "$(_claude_project_dir "$session_dir")")
        if _is_uuid "$_found"; then
            _set_local_state "$session_dir/.cs/local/state" claude_session_id "$_found"
            notice .cs/local/state "bound claude_session_id to $_found"
            claude_session_id="$_found"
        fi
    fi
    claude_session_color=$(_read_local_state "$session_dir/.cs/local/state" claude_session_color)
    if [ -n "$claude_session_color" ] && ! _is_session_color "$claude_session_color"; then
        warn "ignoring claude_session_color in .cs/local/state: not one of claude's colours"
        claude_session_color=""
    fi

    # Build the trailing positional prompt arg that applies the session's
    # color at launch. Claude has no --color CLI flag (verified through
    # 2.1.162); the slash command as a positional prompt is the only
    # mechanism. Slash commands at launch produce no transcript entry —
    # confirmed by grep against this session's own jsonl after a /color
    # invocation — so re-applying every launch is free.
    local color_arg=""
    [ -n "$claude_session_color" ] && color_arg="/color $claude_session_color"

    # Live-duplicate guard: refuse to spawn a second claude process for the
    # same session UUID, or a second codex for the session. Mostly catches
    # "I opened this in two tabs" accidents.
    # --force overrides. Tests stub `ps` via CS_PS_BIN to inject canned output;
    # production runs the real `ps`. Best-effort — ps failures fall through.
    #
    # Skip when is_new=true: the UUID was just allocated by
    # create_session_structure milliseconds ago, so no other process can
    # be holding it. Spares the ps fork on fresh-spawn. An unbound session
    # has no UUID to match, so only the --name half runs for it.
    if [ "$force" != "true" ] && [ "$is_new" != "true" ]; then
        local _seat=claude _seat_uuid="$claude_session_id"
        [ -z "$codex" ] || { _seat=codex; _seat_uuid=""; }
        if _cs_session_process_running "$session_name" "$_seat_uuid" "$_seat"; then
            error "Session $session_name is live elsewhere${_seat_uuid:+ (UUID $_seat_uuid)}. Use --force to override."
        fi
    fi

    # Set environment variables
    export CLAUDE_SESSION_NAME="$session_name"
    export CLAUDE_SESSION_DIR="$session_dir"
    export CLAUDE_SESSION_META_DIR="$session_dir/.cs"
    # A pane claude opens itself (an agent-team teammate) is started by the
    # tmux server, which hands it the server's session environment, not the
    # lead's: the truecolor override cs exported for claude never reaches it,
    # so the teammate's status line renders in the muted 256-colour fallback,
    # and neither does the sessions root, which the teammate's hooks need to
    # recognise this session when they walk in from its directory (a session
    # under a non-default root would decline). Publish both into the tmux
    # session this launch runs in, so panes split from it inherit them.
    # Best-effort: a pane cs did not launch is the documented fallback, not a
    # failure.
    if [ -n "${TMUX:-}" ]; then
        _tmux set-environment CLAUDE_CODE_TMUX_TRUECOLOR "$CLAUDE_CODE_TMUX_TRUECOLOR" 2>/dev/null || true
        _tmux set-environment CS_SESSIONS_ROOT "$SESSIONS_ROOT" 2>/dev/null || true
    fi
    _iterm_tab_through_tmux
    # An adopted session's name lives only in the symlink pointing here, which a
    # hook walking up from the directory never sees. Record it on open, so
    # sessions adopted before cs wrote the key get it too. Only for those: an
    # ordinary session IS its directory, and a recorded name there would go
    # stale the moment the directory was renamed — outranking a basename that
    # is still right.
    if [ -L "$SESSIONS_ROOT/$session_name" ]; then
        _set_local_state "$session_dir/.cs/local/state" session_name "$session_name"
    fi
    # Prompt rewriting rides Claude Code's external-editor round-trip: ctrl+g
    # writes the composer buffer to a temp file, runs $EDITOR on it, and replaces
    # the composer with whatever comes back. Capture the real editor first so the
    # shim can hand it every file that is NOT a composer buffer.
    if [ "${CS_REWRITE_DISABLE:-}" != "1" ] && [ -x "$HOOKS_DEPLOY_DIR/prompt-rewriter.sh" ]; then
        export CS_REAL_EDITOR="${CS_REAL_EDITOR:-${VISUAL:-${EDITOR:-vi}}}"
        export EDITOR="$HOOKS_DEPLOY_DIR/prompt-rewriter.sh"
        export VISUAL="$EDITOR"
    fi
    # A feature worktree keeps its own task list, keyed like its conversation
    # to the full `base@task` name: the base's list is the base's work, and a
    # feature opening on it would show and edit tasks that are not its own.
    # Secrets still key to the base (cs_base, worktree local state only).
    local cs_base
    cs_base=$(_read_local_state "$session_dir/.cs/local/state" cs_base)
    [ -z "$cs_base" ] || cs_base=$(_on_disk_entry_name "$cs_base")
    export CLAUDE_CODE_TASK_LIST_ID="$session_name"
    # Claude Code 2.1.233+ withholds the Task tools on Opus 4.8, Sonnet 5 and
    # Fable 5 unless the session opts in. The rotation wake, the walk-away
    # drain and the rotate skill all address the native task list, so a cs
    # launch opts in; CS_NO_TASK_TOOLS=1 hands the choice back to Claude Code.
    if [ -z "${CS_NO_TASK_TOOLS:-}" ]; then
        export CLAUDE_CODE_ENABLE_TODO_TOOLS=1
    fi
    # Claude Code loads function-hooks plugins only behind this early-access
    # flag, and the rotate mod the installer deploys is one. A cs launch turns
    # them on for the session, keeping a value the shell already set (0 keeps
    # them off). CS_NO_FUNCTION_HOOKS=1 leaves the session without the flag
    # even when the shell carried one, as a nested launch inherits it.
    if [ -n "${CS_NO_FUNCTION_HOOKS:-}" ]; then
        unset CLAUDE_CODE_ENABLE_FUNCTION_HOOKS
    else
        export CLAUDE_CODE_ENABLE_FUNCTION_HOOKS="${CLAUDE_CODE_ENABLE_FUNCTION_HOOKS:-1}"
    fi
    # The secrets identity is this session's alone: a base launched from a
    # shell inside a feature, or from one a cs -secrets arm started, would
    # otherwise hand its claude that session's target (CS_SECRETS_SESSION) or
    # caller (CS_SECRETS_CALLER), and cs-secrets reads both ahead of
    # CLAUDE_SESSION_NAME.
    if [ -n "$cs_base" ]; then
        export CS_SECRETS_SESSION="$cs_base"
    else
        unset CS_SECRETS_SESSION
    fi
    unset CS_SECRETS_CALLER
    # Export both names defensively: Claude Code's auto-memory resolver reads
    # CLAUDE_COWORK_MEMORY_PATH_OVERRIDE; the older CLAUDE_CODE_AUTO_MEMORY_PATH
    # is kept in case other Claude Code versions honor it instead.
    local memory_path="$session_dir/.cs/memory"
    export CLAUDE_CODE_AUTO_MEMORY_PATH="$memory_path"
    export CLAUDE_COWORK_MEMORY_PATH_OVERRIDE="$memory_path"
    _export_session_claude_config "$session_dir"
    # Expose the recorded session UUID to hooks. Hooks can use this to
    # reverse-look-up which cs session they're firing inside without having
    # to depend on $CLAUDE_CODE_SESSION_ID (set by Claude Code itself, but
    # only in-session) or walk the filesystem.
    if [ -n "$claude_session_id" ]; then
        export CS_CLAUDE_SESSION_ID="$claude_session_id"
    fi
    # The pid this shell hands to claude. Every exec arm below replaces this
    # process image, so the launched claude keeps this pid, and Claude Code
    # stamps CLAUDE_PID with the pid of whichever claude fires a hook. Equality
    # of the two is one test for "this conversation is the one cs launched" —
    # the session's single claude_session_id slot is its to rebind, and no
    # other claude's. Identity has to be the process, not the environment:
    # children inherit every exported variable, so a teammate or a headless
    # `claude -p` carries this value while owning a different pid.
    export CS_LEAD_PID=$$
    # The other test is the lead's claim on this launch, which its SessionStart
    # writes to .cs/local/lead-pid (cs_lead_claim): the resume arm runs claude
    # as this shell's child, and a CLAUDE_CODE_BIN that forks claude puts it
    # further below. A claim a previous launch left is keyed by that launch's
    # pid, which this one may have drawn again, so it goes before claude starts.
    # After the lock: a launch that met a live session and stopped at the
    # collision menu never gets here, so it leaves the live lead's claim.
    # A link there is removed, not followed. A directory may hold what
    # someone put there, so it is not removed: the open stops and names it.
    # CS_LEAD_CLAIM tells the hooks this launch clears the file and takes the
    # claim; under a launch without it they know the lead by the pid alone.
    # A --codex launch has no lead and takes no claim (_run_codex), and the one
    # in the file can be that of the claude beside it, so it is left alone.
    if [ -z "$codex" ]; then
        local claim_file="$session_dir/.cs/local/lead-pid"
        if [ -d "$claim_file" ] && [ ! -L "$claim_file" ]; then
            error "$claim_file is a directory, where cs keeps the lead's claim on its launch; remove it and open the session again"
        fi
        rm -f "$claim_file"
    fi
    export CS_LEAD_CLAIM=1

    # Where this cs is, for the mods: `$.process.run` takes no shell and the
    # claude process's PATH is not this shell's. Set on every launch, so a
    # value inherited from a parent launch is always replaced by this one's.
    local self_bin
    self_bin="$(cd -- "$(dirname "$0")" && pwd -P)/$(basename "$0")"
    export CS_BIN="$self_bin"

    # The cs-update mod draws the pending release's notes and runs the update
    # from inside the session. It gets the launch's verdict, never its own:
    # the version check_update_notify found newer than this cs. Absent when
    # nothing is pending, so the mod is silent by absence rather than by a
    # value it has to read; cleared first, since a nested launch inherits its
    # parent's verdict. A version declined at the launch's question is named
    # beside it, so the mod says it is there instead of opening its pane.
    unset CS_UPDATE_AVAILABLE CS_UPDATE_DECLINED
    if [ -n "$UPDATE_AVAILABLE" ]; then
        export CS_UPDATE_AVAILABLE="$UPDATE_AVAILABLE"
        [ -z "$UPDATE_DECLINED_PENDING" ] || export CS_UPDATE_DECLINED="$UPDATE_AVAILABLE"
    fi

    # The session is open and every export above is in place: `--remote`
    # serves it through claude remote-control instead of starting claude.
    # A staged spawn seed stays staged for an interactive open, since the
    # server takes no prompt to kick it with, and one line says so. A live
    # fenced take is not served (_launch_fenced_taker).
    if [ -n "$remote_mode" ]; then
        [ ! -f "$SESSIONS_ROOT/.spawn/$session_name.seed" ] \
            || warn "A spawn seed is staged for $session_name; it stays staged for the next cs $session_name, since claude remote-control takes no prompt to start it with."
        _launch_checkout_gate "$session_name" "$session_dir" "$launch_unattended" "" "" "$remote_mode"
        _serve_remote "$session_name" "$session_dir" "$remote_mode"
    fi

    # --codex runs codex in claude's place, under the lock, the traps and the
    # exports above. A staged spawn seed stays staged for a claude, as above.
    if [ -n "$codex" ]; then
        [ ! -f "$SESSIONS_ROOT/.spawn/$session_name.seed" ] \
            || warn "A spawn seed is staged for $session_name; it stays staged for the next cs $session_name, since its tasks are for Claude Code."
        # Again under the lock: a run or a fenced take can have begun, or a
        # group been made, while the update question or the pre-open command
        # held up the open.
        _codex_refuse "$session_name" "$session_dir" "" "" ""
        _launch_checkout_gate "$session_name" "$session_dir" "$launch_unattended"
        _run_codex "$session_name" "$session_dir" "$resume_flag"
    fi

    # Spawn seed: tasks and a brief staged by cs -spawn for this session.
    # Consumed here, after the already-running guard and before any exec arm,
    # so a window that died before launching self-heals on the session's next
    # open. A stale seed (>1h) is set aside with its brief, never silently
    # armed days later.
    #
    # Consent (audit H2): a seed is a file in .spawn/, and anything that can
    # write there could arm the next open of this name with its own tasks and
    # a kick that says "begin". Line 1 of the seed is a token the spawn's own
    # tmux window carries in CS_SPAWN_TOKEN; only that window consumes unasked.
    # Every other open (by hand, a script, a window that died and was reopened
    # elsewhere) is shown the seed as data and asked. The token was taken out
    # of the environment before the lock (above), so claude, a collision
    # redirect and any nested launch never carry it.
    local spawn_kick=""
    local _seed="$SESSIONS_ROOT/.spawn/$session_name.seed" _claim
    if [ -f "$_seed" ]; then
        local _now _age
        _now=$(date +%s)
        _age=$(( _now - $(_epoch_mtime "$_seed") ))
        if [ "$_age" -gt 3600 ]; then
            mv "$_seed" "$_seed.stale" 2>/dev/null || true
            warn "Stale spawn seed set aside: $_seed.stale (re-run cs -spawn if still wanted)"
        else
            # Read the seed once: line 1 the token, line 2 the spawner, then
            # one task per line up to the brief marker, if the seed has one;
            # the brief is the rest of the file and is never read as tasks.
            # Whitespace-only lines are skipped, not merely empty ones:
            # _queue_add trims and then errors on an empty body, which under
            # errexit would abort the whole session launch over a stray space
            # in a hand-edited seed.
            local _seed_token="" _spawner="" _line _lineno=0 _n=0 _mark _unattended=0 _seed_job="" _seed_has_job=""
            local _tasks
            _tasks=()
            # Everything below reads the seed under a name this open owns
            # (_spawn_put_back_claim in lib/52-spawn.sh): a seed published in
            # .spawn while the consent ask waits is not the one shown, and the
            # tasks, the brief, a decline and the delete all belong to the
            # seed that was shown. The traps put it back if the open stops.
            _claim="$SESSIONS_ROOT/.spawn/.$session_name.seed.claim.$$"
            mv "$_seed" "$_claim" \
                || error "Spawn seed could not be read: $_seed (seed kept; re-open the session to retry)"
            _CS_SPAWN_SEED="$_seed"
            _CS_SPAWN_CLAIM="$_claim"
            _mark=$(_spawn_brief_mark_line "$_claim") \
                || error "Spawn seed could not be read: $_seed (seed kept; re-open the session to retry)"
            while IFS= read -r _line || [ -n "$_line" ]; do
                _lineno=$((_lineno + 1))
                [ "$_lineno" != "$_mark" ] || break
                case "$_lineno" in
                    1) _seed_token="$_line"; continue ;;
                    2)
                        # <spawner>, or <spawner><TAB><job id> from cs
                        # -spawn --job: split here, so every later use of
                        # the spawner reads the bare name.
                        _spawner="${_line%%$'\t'*}"
                        if [ "$_spawner" != "$_line" ]; then
                            _seed_has_job=1
                            _seed_job="${_line#*$'\t'}"
                        fi
                        continue ;;
                esac
                # The flag marks an unattended run's seed and is never a task.
                if [ "$_line" = "$SPAWN_UNATTENDED_MARK" ]; then
                    _unattended=1
                    continue
                fi
                case "$_line" in *[![:space:]]*) : ;; *) continue ;; esac
                _tasks+=("$_line")
                _n=$((_n + 1))
            done < "$_claim"
            if [ -n "$_seed_has_job" ] && ! _job_id_ok "$_seed_job"; then
                error "Spawn seed $_seed names a job that is no job id: $(_cs_plain_name "$_seed_job" 80) (seed kept; remove it with rm $(_sq "$_seed"), then re-open the session)"
            fi
            # Never empty-equals-empty: a seed with no token line (older cs,
            # or hand-written) is foreign to every open.
            local _consume=1
            if [ -n "$_spawn_token" ] && [ "$_spawn_token" = "$_seed_token" ]; then
                :
            else
                _consume=0
                # Shown as data: control characters stripped, so a crafted
                # seed cannot draw over the question it is answering.
                local _shown_spawner _shown
                _shown_spawner=$(printf '%s' "$_spawner" | tr -d '[:cntrl:]')
                echo
                printf "${GOLD}A spawn seed is staged for this session:${NC} %s\n" "$_seed"
                printf '    spawner: %s\n' "${_shown_spawner:-(none)}"
                if [ -n "$_mark" ]; then
                    printf '    brief:   inline, %s bytes (becomes .cs/brief.md)\n' \
                        "$(tail -n +"$((_mark + 1))" "$_claim" | wc -c | tr -d ' ')"
                fi
                if [ "$_unattended" = 1 ]; then
                    printf '%s\n' "    run:     unattended: claude starts in bypassPermissions behind the run's guard and sandbox, and works the brief's goal and tasks"
                fi
                # An unattended run queues its goal, then its brief's
                # ## Tasks, which the seed carries only in the brief.
                local _shown_tasks=(${_tasks[@]+"${_tasks[@]}"})
                if [ "$_unattended" = 1 ] && [ -n "$_mark" ]; then
                    _shown_tasks=("$UNATTENDED_GOAL_ITEM")
                    while IFS= read -r _line; do
                        [ -z "$_line" ] || _shown_tasks+=("$_line")
                    done <<EOF
$(tail -n +"$((_mark + 1))" "$_claim" | cs_brief_items /dev/stdin Tasks)
EOF
                fi
                if [ "${#_shown_tasks[@]}" -gt 0 ]; then
                    printf '    tasks (queued and armed; the walk-away drain runs them unattended):\n'
                    local _i=0
                    for _line in "${_shown_tasks[@]}"; do
                        _i=$((_i + 1))
                        _shown=$(printf '%s' "$_line" | tr -d '[:cntrl:]')
                        printf '      %d. %s\n' "$_i" "$_shown"
                    done
                fi
                # The answer is a keypress on a terminal, never redirected
                # stdin: `cs name <<< ""` hands read a newline, which is the
                # empty answer the default arm took (Codex round 1), and a
                # script could type y as easily. With no terminal the seed
                # stays staged for an attended open and this launch goes on
                # without it. On a terminal: Enter or y takes the seed, n or
                # Escape sets the seed and brief aside like a stale pair so
                # the next open does not ask again, any other key asks
                # again, and EOF leaves it staged.
                if [ ! -t 0 ]; then
                    _spawn_put_back_claim
                    warn "Spawn seed left staged: $_seed (open $session_name in a terminal to answer, or remove it)"
                else
                    local _answer
                    while :; do
                        printf "${DIM}This open is not the spawn's own window.${NC} Take the seed? [Y/n] "
                        if ! IFS= read -rsn1 _answer; then
                            echo
                            _spawn_put_back_claim
                            warn "Spawn seed left staged: $_seed (open $session_name in a terminal to answer, or remove it)"
                            break
                        fi
                        echo
                        case "$_answer" in
                            ''|[yY]) _consume=1; break ;;
                            $'\e'|[nN])
                                _CS_SPAWN_CLAIM=""
                                mv "$_claim" "$_seed.stale" 2>/dev/null || true
                                warn "Spawn seed declined and set aside: $_seed.stale (re-run cs -spawn if still wanted)"
                                break ;;
                        esac
                    done
                fi
            fi
        fi
        # A job's seed whose job is over (closed, or its group no session)
        # has nothing left to take: it is dropped with one line, and the
        # open goes on with no brief (architecture 9.16).
        local _over _seed_taken=""
        if [ "${_consume:-0}" = 1 ] && [ -n "$_seed_has_job" ] && _over=$(_launch_seed_job_over "$_spawner" "$_seed_job"); then
            _CS_SPAWN_CLAIM=""
            rm -f "$_claim"
            _consume=0
            warn "Spawn seed for job $_spawner/$_seed_job dropped: $_over; $session_name opens without its brief"
        fi
        # So has one whose job another route took (the member's user
        # accepted its mail first): the take stands, and a seed kept would
        # refuse every later open that takes it.
        if [ "${_consume:-0}" = 1 ] && [ -n "$_seed_has_job" ] \
            && _seed_taken=$(_launch_seed_job_taken "$_spawner" "$_seed_job" "$session_name" "$session_dir" "$_seed_token") \
            && [ "$_seed_taken" != own ]; then
            _CS_SPAWN_CLAIM=""
            rm -f "$_claim"
            _consume=0
            warn "Spawn seed for job $_spawner/$_seed_job dropped: it is taken by ${_seed_taken%%$'\037'*}, by session ${_seed_taken#*$'\037'}; $session_name opens without its brief"
        fi
        if [ "${_consume:-0}" = 1 ]; then
            local _has_brief=0 _qdir
            # The spawner becomes the worker's report-back address, in
            # spawned-by and in the kick's `cs -msg <spawner>`, so a seed
            # being taken has it held to the session-name rules cs -spawn
            # holds it to, in a subshell since both rules exit on a bad name.
            # A seed that breaks them is refused before anything is written
            # or queued, and the trap puts it back. A seed left staged or
            # declined above is not taken, so nothing is asked of it.
            # The spawn's own window has nobody at it and closes when the
            # open stops, so from here a refusal of an unattended run's open
            # there goes to the spawner as mail once the spawner is known to
            # be a session, and sets the seed aside rather than keep it once
            # that mail has gone out (_unattended_refused_start), which also
            # prints the refusal.
            if [ "$_unattended" = 1 ] && [ -n "$_spawn_token" ] && [ "$_spawn_token" = "$_seed_token" ]; then
                _CS_UNATTENDED_WINDOW="$session_name"
                _CS_ERROR_DEFER_AT=$BASH_SUBSHELL
            fi
            if [ -n "$_spawner" ] \
                && ! ( cs_split_worktree_name "$_spawner" || validate_session_name "$_spawner" ) >/dev/null 2>&1; then
                error "Spawn seed $_seed names a spawner that is not a session name: $(_cs_plain_name "$_spawner" 80) (seed kept; remove it or re-run cs -spawn, then re-open the session)"
            fi
            [ -z "$_CS_UNATTENDED_WINDOW" ] || _CS_UNATTENDED_REFUSAL_TO="$_spawner"
            # An unattended run works its brief behind rails this open must
            # be able to set up, checked before anything is written.
            if [ "$_unattended" = 1 ]; then
                [ -n "$_mark" ] \
                    || error "Spawn seed $_seed starts an unattended run but carries no brief (seed kept; remove it with rm $(_sq "$_seed"), then run cs -spawn --unattended again)"
                _unattended_launch_precheck "$session_name" "$session_dir" "$_claim" "$_mark" "$_seed"
            fi
            # A job's seed takes the job before anything is written: the
            # job must be open and this member's (_job_check_takeable), and
            # taken is created once (_claim_take), so a second route to the
            # same job is refused. A refusal stops the open; the trap puts
            # the seed back. An open that took the job with this seed and
            # stopped before the seed was spent holds the take already
            # (_launch_seed_job_taken), and goes on under it.
            if [ -n "$_seed_has_job" ]; then
                local _take_rec
                ( _job_check_takeable "$_spawner" "$_seed_job" "$session_name" launch "$_seed_token" ) \
                    || error "Spawn seed $_seed: job $_spawner/$_seed_job cannot be taken here (seed kept)"
                if [ -n "$_CS_FENCED_OPEN" ]; then
                    [ "$_CS_FENCED_OPEN" = "$_spawner/$_seed_job" ] && [ "$_spawn_token" = "$_seed_token" ] \
                        || error "fenced seed changed; job not taken"
                    [ "$force" != true ] || error "a forced open cannot take fenced job $_CS_FENCED_OPEN"
                    _fence_check "$session_name" "$session_dir" "$_CS_FENCED_REF"
                    if [ "$_seed_taken" != own ]; then
                        _claim_take "$_CS_FENCED_REF" "$_spawner" "$_seed_job" spawn "$session_name" "$_CS_FENCED_GENERATION" "$_seed_token" \
                            || {
                                _claim_check_incomplete "$session_name"
                                error "Spawn seed $_seed: this open does not take job $_spawner/$_seed_job (seed kept)"
                            }
                    fi
                elif [ "$_seed_taken" != own ]; then
                    _take_rec=$(cs_checkout_key "$session_dir") \
                        || error "Spawn seed $_seed: cs cannot read the checkout of $session_dir, so job $_spawner/$_seed_job is not taken (seed kept)"
                    ( _claim_take "${_take_rec%%$'\037'*}" "$_spawner" "$_seed_job" spawn "$session_name" ) \
                        || error "Spawn seed $_seed: this open does not take job $_spawner/$_seed_job (seed kept)"
                fi
            fi
            # The brief is written in before any task is queued, and a write
            # that fails stops the launch with the seed still staged, so the
            # next open retries. Consuming the seed regardless would start the
            # session without the brief it was opened for. errexit does not
            # see a failed left operand, so the abort is explicit.
            if [ -n "$_mark" ]; then
                # A link in the brief's place would turn the write into one
                # over whatever it names; a directory would take the file.
                [ ! -L "$session_dir/.cs/brief.md" ] \
                    || error "Spawn brief could not be delivered: $session_dir/.cs/brief.md is a link (seed kept; remove it and re-open the session to retry)"
                [ ! -d "$session_dir/.cs/brief.md" ] \
                    || error "Spawn brief could not be delivered: $session_dir/.cs/brief.md is a directory (seed kept; remove it and re-open the session to retry)"
                cs_write_atomic "$session_dir/.cs/brief.md" tail -n +"$((_mark + 1))" "$_claim" \
                    || error "Spawn brief could not be delivered to $session_dir/.cs/brief.md (seed kept; re-open the session to retry)"
                _has_brief=1
            fi
            # The queue is a cs content file: behind .cs/private in an
            # encrypted session, where the drain reads it. spawned-by is an
            # id and stays in .cs/local (docs/session-layout.md).
            _qdir=$(cs_private_dir "$session_dir/.cs") \
                || error "$session_name: .cs/private dangles after the open checked it (vault unmounted mid-launch?). Mount it, then reopen. (seed kept)"
            # Every write that can fail runs before the first task is queued:
            # a failure stops the open with the seed staged again, and that
            # seed is then the only copy of its tasks, so the retry queues
            # each one once.
            if [ -n "$_spawner" ] && { [ "$_n" -gt 0 ] || [ "$_has_brief" = 1 ]; }; then
                printf '%s\n' "$_spawner" > "$session_dir/.cs/local/spawned-by" 2>/dev/null \
                    || error "could not record the spawner in $session_dir/.cs/local/spawned-by (seed kept; fix it and re-open the session to retry)"
            fi
            # An unattended run's files are written before its items are
            # queued, and its items are the goal, then the brief's ## Tasks.
            if [ "$_unattended" = 1 ]; then
                _unattended_write_run "$session_name" "$session_dir" "$_claim" "$_mark" "$_qdir"
                local _items
                _items=$(cs_brief_items "$(_unattended_run_dir "$session_name")/brief.md" Tasks) \
                    || error "could not read ## Tasks from the run's brief (seed kept; re-open the session to retry)"
                _tasks=("$UNATTENDED_GOAL_ITEM")
                while IFS= read -r _line; do
                    [ -z "$_line" ] || _tasks+=("$_line")
                done <<EOF
$_items
EOF
                _n=${#_tasks[@]}
            fi
            # From here until claude starts, an open that stops takes back the
            # run's items and, once the run's state reads running, parks it
            # (_unattended_refused_start), its refusal printed by that trap.
            if [ "$_unattended" = 1 ]; then
                _CS_UNATTENDED_STARTING="$session_name"
                _CS_UNATTENDED_STARTING_QDIR="$_qdir"
                _CS_ERROR_DEFER_AT=$BASH_SUBSHELL
                _QUEUE_ADDED=""
            fi
            # A task that cannot be queued takes back the ones this open queued
            # before it (_spawn_take_back_queued).
            local _queued=()
            for _line in ${_tasks[@]+"${_tasks[@]}"}; do
                if _queue_write_task "$_qdir" "$_line"; then
                    _queued+=("$_QUEUE_ADDED")
                    [ "$_unattended" != 1 ] || _CS_UNATTENDED_STARTING_QUEUED+=("$_QUEUE_ADDED")
                    continue
                fi
                _spawn_take_back_queued "could not write the task into $_qdir/queue; it is not queued" ${_queued[@]+"${_queued[@]}"}
            done
            # The run's state is written last: the rails go on with it, so a
            # start never carries the rails of a run whose items are not all
            # queued.
            if [ "$_unattended" = 1 ] \
                && ! cs_write_atomic "$(_unattended_run_dir "$session_name")/state" printf 'running\n'; then
                _spawn_take_back_queued "could not record the run's state in $(_unattended_run_dir "$session_name")/state; the run did not start" ${_queued[@]+"${_queued[@]}"}
            fi
            # Once its tasks are queued the seed is spent: only the claimed
            # seed is deleted (one published since stays staged for its own
            # open), and a failure from here on cannot put it back to be
            # queued a second time.
            _CS_SPAWN_CLAIM=""
            rm -f "$_claim"
            # An unattended run's open that stops here parks the run and
            # takes its items back, so arming them by hand would drain them
            # with no rails: its refusal offers no command.
            if [ "$_n" -gt 0 ] && ! _queue_set_state "$_qdir" armed; then
                [ "$_unattended" != 1 ] \
                    || error "the run's $_n item(s) are queued but its queue could not be armed, so the run cannot start"
                error "the seed's $_n task(s) are queued but the queue could not be armed; arm it with: cs $session_name -queue start"
            fi
            if [ "$_n" -gt 0 ] || [ "$_has_brief" = 1 ]; then
                local _work=""
                [ "$_has_brief" = 1 ] && _work="Your brief is .cs/brief.md: read it first."
                if [ "$_n" -gt 0 ] && [ "$_unattended" = 1 ]; then
                    _work="${_work:+$_work }Your walk-away queue is armed with $_n task(s); $UNATTENDED_ARMED_HINT"
                elif [ "$_n" -gt 0 ]; then
                    _work="${_work:+$_work }Your walk-away queue is armed with $_n task(s); begin."
                else
                    _work="$_work Then begin."
                fi
                # An unattended run mails its own outcome (the run's Stop
                # hook), so its kick asks for no reply, and names the line
                # its items are done on.
                if [ "$_unattended" = 1 ]; then
                    spawn_kick="$_work $UNATTENDED_DONE_HINT"
                elif [ -n "$_spawner" ]; then
                    spawn_kick="Spawned by $_spawner. $_work Send results with: cs -msg $_spawner -k result \"...\""
                else
                    spawn_kick="$_work"
                fi
            fi
        fi
    fi
    _launch_checkout_gate "$session_name" "$session_dir" "$launch_unattended"
    # A fenced worker's commits and results are requests, which the guard's
    # receipts (receipt_text in hooks/fence-guard.sh) answer: its first prompt
    # says in the same words what comes between one and the next.
    if [ -n "$spawn_kick" ] && [ -n "$_CS_FENCED_REF" ]; then
        spawn_kick="${spawn_kick%.}. cs answers each commit or result with a receipt. Acknowledge it with cs -request-ack <operation>; until then cs refuses the next request."
    fi

    # Arming the ritual is an explicit action the user took seconds ago, so it
    # outranks a spawn seed staged earlier. The queue is already armed by this
    # point, so nothing is lost — but the drain is the Stop hook, which fires
    # at the first turn end, so do not promise it runs after the merge.
    local merge_kick=""
    [ -n "$merge_feature" ] && merge_kick="/finish $merge_feature"
    if [ -n "$merge_kick" ] && [ -n "$spawn_kick" ]; then
        warn "A walk-away queue is armed here; it will begin at the first turn end."
    fi
    # The kick prompt takes claude's single positional-prompt slot, displacing
    # the /color re-apply for this one launch (color returns next open).
    local launch_prompt="${merge_kick:-${spawn_kick:-$color_arg}}"

    # Status indicator. An existing session with no recorded conversation starts
    # its first one below, so it is new, not resuming.
    local status_icon status_text
    if [ "$is_new" = "true" ] || [ -z "$claude_session_id" ]; then
        status_icon="+"
        status_text="new"
    else
        status_icon="↻"
        status_text="resuming"
    fi
    # The last context reading in this session and where it sits against the
    # status line's thresholds, read once for the card's context row and the
    # resume ask. Only a conversation to resume has a figure to describe, and
    # only one that has replied: the status line stamps the reading per
    # session once a conversation replies, so a conversation left before its
    # first reply has said nothing, and the stamp beside it is the one its
    # predecessor left. Claude Code writes the transcript with the first
    # prompt, before any reply, so what counts is an assistant record in it.
    local ctx_pct="" ctx_heat=none _transcript
    if [ "$status_text" = "resuming" ] \
        && _transcript=$(_conversation_transcript "$session_dir" "$claude_session_id") \
        && grep -q -m1 '"type":"assistant"' "$_transcript" 2>/dev/null; then
        ctx_pct=$(_resume_context_pct "$session_dir")
        ctx_heat=$(_resume_context_heat "$ctx_pct" "$session_dir" "$claude_session_id")
    fi

    # Count secrets for this session
    local secret_count=0
    if command -v cs-secrets >/dev/null 2>&1; then
        secret_count=$(cs-secrets list 2>/dev/null | grep -c "^  - " 2>/dev/null) || secret_count=0
        # Ensure it's a valid integer
        [[ "$secret_count" =~ ^[0-9]+$ ]] || secret_count=0
    fi

    # Display banner with gradient bar (rust → amber)
    # Gradient colors for left bar
    local BAR1='\033[38;2;230;74;25m▌'    # rust #e64a19
    local BAR2='\033[38;2;245;124;0m▌'    # dark orange #f57c00
    local BAR3='\033[38;2;255;152;0m▌'    # orange #ff9800
    local BAR4='\033[38;2;255;179;0m▌'    # amber #ffb300

    # One bar per row, and the card can reach five: version, session, path,
    # secrets-and-context, update. The last colour repeats rather than the index
    # running off the end — under `set -u` that is an unbound-variable abort of
    # the whole launch, not a missing bar.
    local BAR5='\033[38;2;255;193;7m▌'    # amber-light #ffc107
    local BAR6='\033[38;2;255;202;40m▌'   # amber-lighter #ffca28
    local bar_idx=0
    local bars=("$BAR1" "$BAR2" "$BAR3" "$BAR4" "$BAR5" "$BAR6")

    echo ""
    echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${ORANGE}cs${NC} ${GREEN}$VERSION${NC}"; ((++bar_idx))
    echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${WHITE}${BOLD}$session_name${NC} ${COMMENT}($status_icon $status_text)${NC} ${DIM}${ICON_HOST} $(hostname -s)${NC}"; ((++bar_idx))
    echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${GOLD}$session_dir${NC}"; ((++bar_idx))
    # Secrets and context are one short fact each, so they share a row rather
    # than costing the card two. Built as segments and emitted once: either can
    # be absent (no secrets stored; a new session, which has no conversation for
    # a context figure to describe), and the row appears whenever at least one
    # is present.
    local _seg_secrets="" _seg_ctx=""
    if [ "$secret_count" -gt 0 ]; then
        local secret_word="secret"
        [ "$secret_count" -gt 1 ] && secret_word="secrets"
        _seg_secrets="${COMMENT}${ICON_LOCK}${NC} ${YELLOW}$secret_count${NC} ${COMMENT}$secret_word${NC}"
    fi
    if [ -n "$ctx_pct" ]; then
        # The figure in the status line's crit red: bold in the crit ink from
        # warn, and from crit the bar's inverted capsule, bold white on the
        # crit red with a space each side. The spaces belong to the fill, so a
        # card without colour reads the same at every level.
        local _ctx_fig="" _pad=""
        [ -z "$NC" ] || _pad=" "
        case "$ctx_heat" in
            none) _ctx_fig="${YELLOW}${ctx_pct}%${NC}" ;;
            warn) _ctx_fig="${BOLD}${CRIT}${ctx_pct}%${NC}" ;;
            crit) _ctx_fig="${BOLD}${CRIT_FILL}${_pad}${ctx_pct}%${_pad}${NC}" ;;
            *) error "context heat '$ctx_heat' is not none, warn or crit" ;;
        esac
        _seg_ctx="${COMMENT}${ICON_CTX}${NC} ${_ctx_fig} ${COMMENT}context used${NC}"
    fi
    if [ -n "$_seg_secrets" ] || [ -n "$_seg_ctx" ]; then
        local _row="$_seg_secrets"
        # Literal glyph, not an escape: /bin/bash 3.2 (the floor) prints
        # `\u00b7` from echo -e as six characters, and every other middle dot
        # in cs is a literal for the same reason.
        if [ -n "$_seg_secrets" ] && [ -n "$_seg_ctx" ]; then
            _row="${_row}  ${DIM}·${NC}  ${_seg_ctx}"
        else
            _row="${_row}${_seg_ctx}"
        fi
        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${_row}"; ((++bar_idx))
    fi

    if [ -n "$UPDATE_AVAILABLE" ]; then
        # The update block continues the card's bar stack rather than starting
        # its own column: same bar, same one-space gutter, so it reads as the
        # last fact about this session and not as a separate widget.
        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${BOLD}${YELLOW}${ICON_UP}${NC} ${BOLD}${GREEN}$UPDATE_AVAILABLE${NC} ${BOLD}${COMMENT}available${NC} ${BOLD}${DIM}(you have $VERSION — run${NC} ${BOLD}${GOLD}cs -update${NC}${BOLD}${DIM})${NC}"; ((++bar_idx))
        local notes_cache="$HOME/.cache/cs/update-notes-$UPDATE_AVAILABLE"
        # The cs-update mod draws these same notes in full inside the session
        # once function hooks are on, so printing them here too would be a
        # second copy of the same list. This card is the fallback for when
        # the mod is withheld: mirrors the export above (CS_NO_FUNCTION_HOOKS
        # set, or the flag pinned to 0) — it runs after that block, so the
        # exported value already carries both cases. KEEP IN SYNC with
        # _rotate_force_notice's identical check.
        local _mod_withheld=""
        case "${CLAUDE_CODE_ENABLE_FUNCTION_HOOKS:-}" in ''|0) _mod_withheld=1 ;; esac
        if [ -n "$_mod_withheld" ] && [ -s "$notes_cache" ]; then
            local card_w nver nsum indent wrap_w line first
            card_w=$(tput cols 2>/dev/null) || card_w=80
            case "$card_w" in ''|*[!0-9]*) card_w=80 ;; esac
            # "▌ " + the note's own 3-space indent, and a right margin so the
            # text never touches the edge. Wrapped on word boundaries with
            # `fold -s` instead of cut mid-word: a summary that stops at "that
            # re" reads as a rendering bug, and the cache holds full sentences.
            indent="     "
            wrap_w=$((card_w - ${#indent} - 2))
            [ "$wrap_w" -ge 24 ] || wrap_w=24
            # A bare bar between the "available" line and the notes: they are a
            # different kind of thing (what changed, versus what to run), and
            # run together they read as one wrapped paragraph.
            echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC}"
            while IFS=$'\t' read -r nver nsum; do
                [ -n "$nsum" ] || continue
                first=1
                # Continuation lines align under the summary, not under the
                # version, so a wrapped note reads as one paragraph.
                while IFS= read -r line; do
                    if [ -n "$first" ] && [ "$nver" != "+" ]; then
                        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${DIM}  ${NC}${GREEN}${nver}${NC} ${COMMENT}${line}${NC}"
                        first=""
                    else
                        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${indent}${COMMENT}${line}${NC}"
                    fi
                done <<EOF
$(printf '%s\n' "$nsum" | fold -s -w "$wrap_w")
EOF
            done < "$notes_cache"
            ((++bar_idx))
        fi
    fi
    # One notice per machine that the forcing is on, after the card so it reads
    # as news about cs rather than a fact about this session.
    _rotate_force_notice

    echo ""

    # Title the terminal tab; the session colour stays inside the terminal
    # (band rule, status line, pill), never on the tab.
    set_tab_title "cs: $session_name" "$session_name"

    cd -- "$session_dir"

    # For existing sessions, ask if user wants to continue previous conversation.
    # The answer sets the id to resume; it goes to claude as one quoted argument.
    # An existing session with no recorded conversation has nothing to resume:
    # the first open after cs -adopt, or records whose machine-local state did
    # not travel. It takes the fresh answer without asking, unless a rotation
    # handoff is pending: that is the user's call, so the offer is made with
    # the rows that apply.
    local resume_id=""
    if [ "$is_new" = "false" ]; then
        # cs records only the conversation it launched, so one started any other
        # way on this folder — a `/desktop` handoff, a claude opened on the
        # directory — leaves the recorded uuid naming an older conversation.
        # That uuid still resolves, so `--resume` SUCCEEDS and the quick-failure
        # fallback below never fires: the launch would continue a superseded
        # prefix with nothing said. Name the newer one rather than switching to
        # it, which would hand the session to whatever was last opened here.
        if [ -n "$claude_session_id" ]; then
            local _proj _newest
            _proj=$(_claude_project_dir "$session_dir")
            # Only when the recorded conversation is real. A recorded uuid with
            # no transcript is the orphan case migrate_session already repairs,
            # and reporting the repair target as a rival would be nonsense.
            if [ -f "$_proj/$claude_session_id.jsonl" ]; then
                _newest=$(_discover_session_uuid_in "$_proj")
                # "Newer" is a claim about the clock, so check it rather than
                # infer it from "discovery returned something else". Discovery
                # skips teammates and headless runs, so when the recorded slot
                # is itself a teammate's — the state this gate exists to stop — what comes
                # back is genuinely OLDER, and announcing it as newer would be
                # a lie built on a correct skip.
                if [ -n "$_newest" ] && [ "$_newest" != "$claude_session_id" ] \
                    && [ "$_proj/$_newest.jsonl" -nt "$_proj/$claude_session_id.jsonl" ]; then
                    printf "${DIM}A newer conversation was opened here outside cs:${NC} %s\n" "$_newest"
                    printf "${DIM}Resuming the recorded one instead. To continue the newer:${NC} claude --resume %s\n" "$_newest"
                fi
            fi
        fi

        # Deliberate rotation: an unconsumed handoff written by the rotate
        # skill adds a third answer. Lexicographically last basename wins
        # (the YYYY-MM-DD- prefix makes that the newest date).
        # An encrypted session keeps its handoffs and the marker in its vault;
        # the open has already refused a locked one.
        local pending_handoff="" _hf _handoff_dir _marker_dir
        _handoff_dir=$(cs_handoff_dir "$session_dir/.cs") \
            || error "$session_name: .cs/private dangles after the open checked it (vault unmounted mid-launch?). Mount it, then reopen."
        _marker_dir=$(cs_private_dir "$session_dir/.cs") \
            || error "$session_name: .cs/private dangles after the open checked it (vault unmounted mid-launch?). Mount it, then reopen."
        # .cs/handoffs/ is tracked, so a clone chooses the file names. Only a
        # plain one is offered: the name printed, armed and handed to Claude
        # is then the file itself. Any other is passed over, and one line says
        # so without naming it: it says which directory, and that the file may
        # be a clone's, so renaming it is not adopting it blind.
        local _skipped=""
        for _hf in "$_handoff_dir"/*.md; do
            [ -f "$_hf" ] || continue
            _handoff_is_unconsumed "$_hf" || continue
            _cs_is_plain_name "${_hf##*/}" || { _skipped=1; continue; }
            pending_handoff="$_hf"
        done
        [ -z "$_skipped" ] \
            || printf "${DIM}Skipped a rotation handoff in %s/ whose file name is not plain (only letters, digits and ._@-, at most 160 characters); check who wrote it before renaming it.${NC}\n" \
                "${_handoff_dir#"$session_dir/"}"
        # .cs/handoffs/ is shared and nothing ever deletes a handoff, so a file
        # belonging to another checkout keeps status: unconsumed indefinitely —
        # the rotate skill will not supersede one whose parent is absent from
        # this machine's session.log, and correctly so. Sorting last, it would
        # shadow the handoff this machine armed and r would rotate into someone
        # else's plan. An armed marker is an explicit choice, so it outranks the
        # scan; a marker naming a spent or absent file is stale and the scan
        # still answers. The marker names a basename, never a path: a separator
        # would resolve outside the handoff store. It names a plain one, as
        # the scan offers, or nothing.
        local _marker="$_marker_dir/pending-handoff" _armed
        if [ -f "$_marker" ]; then
            _armed=$(cat "$_marker" 2>/dev/null | tr -d '[:space:]' || true)
            case "$_armed" in */*|*\\*) _armed="" ;; esac
            _cs_is_plain_name "$_armed" || _armed=""
            if [ -n "$_armed" ] && [ -f "$_handoff_dir/$_armed" ] \
                && _handoff_is_unconsumed "$_handoff_dir/$_armed"; then
                pending_handoff="$_handoff_dir/$_armed"
            fi
        fi
        # A spawned launch is unattended: take the default (resume) instead
        # of parking the tmux window on an interactive ask, whatever the
        # context reading: the fresh default at crit is the attended ask's.
        # --resume gives the same answer for a launcher that cannot press a
        # key. Unbound, the default is fresh, and a pending handoff waits for
        # an attended open.
        if [ -n "$spawn_kick" ] || [ -n "$resume_flag" ]; then
            response=""
            [ -n "$claude_session_id" ] || response="n"
        elif [ -z "$claude_session_id" ] && [ -z "$pending_handoff" ]; then
            response="n"
        else
            # From the status line's crit threshold the ask defaults to a
            # fresh conversation: one line above it says so, and the default
            # mark moves off resume. That conversation picks up a pending
            # handoff, r, only when the bound conversation wrote it, its
            # parent, and no merge is armed: otherwise it is n and the handoff
            # waits. One from another checkout, or an older one an earlier
            # conversation here wrote, is the user's to choose: armed by a key
            # they did not mean for it, SessionStart would mark it consumed.
            # And r displaces the merge -finish armed for this launch, which
            # only a typed r may do; n keeps it. From the warn threshold up
            # to crit, a line in the same ink gives the reading and points at
            # n, and the ask, its default and every key keep their meaning.
            # The status line stamps the figure per session, not per
            # conversation, so the line calls it the last reading in this
            # session and claims no more.
            local _resume_default=' · default' _handoff_default='' _fresh_default='' _ask_keys='[Y/n]'
            local _crit_default=n _crit_start='a fresh conversation'
            if [ "$ctx_heat" = crit ]; then
                _resume_default=''
                _ask_keys="[y/${BOLD}N${NC}]"
                if [ -n "$pending_handoff" ] && [ -z "$merge_kick" ] \
                    && [ "$(_handoff_parent "$pending_handoff")" = "$claude_session_id" ]; then
                    _crit_default=r
                    _crit_start='a fresh conversation from the handoff'
                    _handoff_default=' · default'
                else
                    _fresh_default=' · default'
                fi
                printf "${BOLD}${CRIT}%s${NC}\n" "${ICON_CTX} The last context reading in this session was ${ctx_pct}%, so ${_crit_start} is the default. Press y to resume."
            elif [ "$ctx_heat" = warn ]; then
                printf "${BOLD}${CRIT}%s${NC}\n" "${ICON_CTX} The last context reading in this session was ${ctx_pct}%. Press n for a fresh conversation."
            fi
            if [ -n "$pending_handoff" ]; then
                # Answering blind is the hazard this label exists for: r arms
                # the marker with this basename, and the next SessionStart flips
                # that file to consumed under this machine's UUID — on a
                # colleague's live rotation, that is their artifact being taken.
                local _origin=""
                _handoff_is_local "$pending_handoff" "$session_dir" \
                    || _origin=" ${DIM}(from another checkout)${NC}"
                # .cs/handoffs/ is tracked, so a clone chooses the file name:
                # it is printed as a plain name.
                printf "${DIM}Rotation handoff pending:${NC} %s%b\n" "$(_cs_plain_name "$(basename "$pending_handoff")" 160)" "$_origin"
                # One answer per row, key first, laid out like the already-open
                # menu; the keys stay the letters the one-line ask used.
                echo
                if [ -n "$claude_session_id" ]; then
                    _resume_menu_row y "$GREEN" 'resume' "continue the previous conversation$_resume_default"
                    _resume_menu_row r "$GOLD" 'from handoff' "fresh conversation that picks up the handoff$_handoff_default"
                    _resume_menu_row n "$COMMENT" 'fresh' "fresh conversation; the handoff waits for later$_fresh_default"
                    _resume_menu_row d "$ORANGE" 'discard' 'retire the handoff, then resume'
                else
                    _resume_menu_row r "$GOLD" 'from handoff' 'fresh conversation that picks up the handoff'
                    _resume_menu_row n "$COMMENT" 'fresh' 'fresh conversation; the handoff waits for later · default'
                    _resume_menu_row d "$ORANGE" 'discard' 'retire the handoff, then start fresh'
                fi
                echo
                printf '    %b›%b ' "$GOLD" "$NC"
            else
                printf "${DIM}Continue previous conversation?${NC} ${_ask_keys} "
            fi
            # Single keypress, no Enter needed (mirrors the collision menu).
            # ESC or EOF (piped close) cancels the launch; Enter takes the
            # default: resume via the case's *) arm below, or at crit a fresh
            # conversation, via the r arm for a handoff the bound conversation
            # wrote with no merge armed, and the n arm otherwise.
            IFS= read -rsn1 response || { echo; exit 130; }
            echo
            case "$response" in $'\e') exit 130 ;; esac
            # At crit only y resumes, and n starts fresh as it always does.
            # Enter and any key not offered take the crit default, disarm
            # included on the n arm; r and d keep their meaning while a
            # handoff is offered.
            if [ "$ctx_heat" = crit ]; then
                case "$response" in
                    [yYnN]) ;;
                    [rRdD]) [ -n "$pending_handoff" ] || response=$_crit_default ;;
                    *) response=$_crit_default ;;
                esac
            fi
        fi
        case "$response" in
            [nN]|[nN][oO])
                _disarm_rotation_marker "$session_dir" "$pending_handoff"
                resume_id=""
                ;;
            [rR])
                if [ -n "$pending_handoff" ]; then
                    mkdir -p "$_marker_dir"
                    printf '%s\n' "$(basename "$pending_handoff")" > "$_marker_dir/pending-handoff"
                    echo ""
                    # r is the user explicitly choosing the rotation handoff
                    # over resuming; a merge armed moments earlier must not
                    # silently override the choice they just made.
                    if [ -n "$merge_kick" ]; then
                        warn "Rotation handoff takes this launch; re-run: cs $session_name -finish $merge_feature"
                    fi
                    _exec_fresh_rebind "$session_name" "$session_dir" handoff "$(basename "$pending_handoff")" "$spawn_kick" ""
                fi
                # r without a pending handoff was never offered. At crit the
                # ask has already turned it into n, so it reaches here only
                # below crit, where the default is resume, disarm included.
                _disarm_rotation_marker "$session_dir"
                resume_id="$claude_session_id"
                ;;
            [dD])
                # Nothing survives d: it retires the handoff it was offered, and
                # an orphaned marker had none to begin with.
                _disarm_rotation_marker "$session_dir"
                if [ -n "$pending_handoff" ]; then
                    # Flip only the first status line (the frontmatter's); a
                    # body quoting the contract line flush-left stays intact.
                    cs_write_atomic "$pending_handoff" awk '
                        !flipped && $0 == "status: unconsumed" {
                            print "status: discarded"
                            flipped = 1
                            next
                        }
                        { print }
                    ' "$pending_handoff" 2>/dev/null || true
                    printf "${DIM}Handoff discarded:${NC} %s\n" "$(_cs_plain_name "$(basename "$pending_handoff")" 160)"
                fi
                # d without a pending handoff was never offered. As with r, it
                # reaches here only below crit, where the default is resume.
                resume_id="$claude_session_id"
                ;;
            *)
                # y, and below crit Enter or any key not offered. Also the
                # unattended spawn path and --resume, which resume without
                # asking.
                _disarm_rotation_marker "$session_dir" "$pending_handoff"
                # --resume <uuid>, never --continue: the uuid names the exact
                # conversation, while --continue means "most recent" and may
                # resolve to a sibling Claude session the user ran in a
                # different terminal between cs launches. Empty on an unbound
                # session, which the fresh path below starts.
                resume_id="$claude_session_id"
                ;;
        esac
        echo ""
    fi

    if [ -n "$resume_id" ]; then
        # tmux names a pane after the leader of its foreground process group,
        # and iTerm2 takes the tab's icon from that name, so claude replaces
        # cs when the resume is sure to land. exec keeps the pid: the session
        # lock names claude, as on a fresh launch.
        if _resume_lands_in_place "$session_dir" "$resume_id"; then
            # Unquoted on purpose here and below: CLAUDE_CODE_BIN may carry
            # flags after the command, and _claude_bin_word checks that word.
            _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name" --resume "$resume_id"
            # shellcheck disable=SC2086
            exec $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}"
        fi
        # Otherwise claude decides whether the conversation resumes, and cs
        # stays to start a fresh one if it cannot and to detach a vault.
        # CS_LEAD_PID is this shell's pid and claude is its child here, so the
        # hooks know the lead by the claim its SessionStart writes (cs_is_lead).
        local rc=0
        _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name" --resume "$resume_id"
        # SECONDS says how long claude lived, for the quick-failure check
        # below, so it starts after cs has built the command line.
        SECONDS=0
        # shellcheck disable=SC2086
        $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}" || rc=$?
        # A claude can end because its session was removed under it
        # (cs -rm --force while it ran). The fresh start below would write
        # .cs/local/state again with mkdir -p and launch a claude in a
        # directory that is gone, so cs leaves with claude's status. This
        # open made .cs moments ago; with it gone there is no session here.
        [ -d "$session_dir/.cs" ] || exit $rc
        if [ $rc -ne 0 ] && [ $SECONDS -lt 3 ]; then
            # Quick failure suggests no conversation to continue. Rebind so
            # the fresh transcript claude is about to create is tracked by
            # cs (otherwise the recorded claude_session_id keeps pointing at
            # a transcript that doesn't resolve, and the next launch repeats
            # the same failure).
            echo -e "${DIM}No previous conversation found. Starting fresh...${NC}"
            echo ""
            _exec_fresh_rebind "$session_name" "$session_dir" resume-failed "" "$spawn_kick" "$merge_kick"
        fi
        exit $rc
    else
        # Fresh-spawn path. Three sub-cases:
        #   - is_new=true: pass --session-id <pre-allocated-uuid> so claude
        #     adopts the UUID create_session_structure wrote into README.
        #   - is_new=false (user said N to resume, or the session has no
        #     recorded conversation): rebind to a fresh UUID and pass
        #     --session-id <new> so cs stays bound to the new conversation.
        #     Without rebind, next launch resumes the OLD conversation while
        #     the fresh one becomes orphaned.
        #   - is_new=true with no claude_session_id (create_session_structure
        #     always writes one; handled defensively): naked exec.
        if [ "$is_new" = "true" ] && [ -n "$claude_session_id" ]; then
            _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name" --session-id "$claude_session_id"
            # shellcheck disable=SC2086
            exec $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}"
        elif [ "$is_new" = "false" ]; then
            _exec_fresh_rebind "$session_name" "$session_dir" declined-resume "" "$spawn_kick" "$merge_kick"
        else
            _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name"
            # shellcheck disable=SC2086
            exec $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}"
        fi
    fi
}

# Refuses to start the claude of an unattended run or of a fenced job in
# session <name> while a codex has it open, since codex has neither the rails
# nor the fence. A --codex open takes its seat first and then looks for the run
# and the fence (_codex_refuse), and this looks for the seat once both are on
# record, so of two opens at the same moment one sees the other. Called
# directly, so the error ends cs.
_refuse_rails_beside_codex() {  # name
    local pid what
    if _unattended_rails_on "$1"; then
        what="an unattended run's"
    elif [ -n "${_CS_FENCED_REF:-}" ]; then
        what="a fenced job's"
    else
        return 0
    fi
    pid=$(cs_seat_pid "$SESSIONS_ROOT/$1/.cs" codex)
    [ -z "$pid" ] || error "Codex has $1 open (PID $pid) and would work beside $what claude without its limits. Close Codex there, then open $1 again."
}

# claude's arguments for one start, in _CS_CLAUDE_ARGS: the rails of the
# session's unattended run while it is going (_unattended_add_rails), then a
# group's member folders (_group_attach_args), then the fence of the
# session's fenced take (_fence_launch_args), which refuses to start beside
# either, as the gate does (_launch_fenced_taker), then the site's own
# arguments, then the launch prompt when there is one, in claude's one
# positional slot. A claude with a fence always gets one, which has it run
# the fence check first (_fence_prompt). Every site that starts claude builds
# its command line here, so none can start a going run without its rails. A
# start of a going run, fresh or a resume, whose launch prompt is none, or only
# the /color re-apply, which runs no model turn, takes the run's prompt for its queue
# (_unattended_start_prompt) in its place, so the run works on with nobody
# there to type; the color is applied again at the first start once the
# run has ended. Claude Code may switch a fresh start in bypassPermissions
# to auto mode, and skips that switch when the start has a prompt or
# resumes (read from the 2.1.332 bundle). Once the command line is built, a
# refusal is no longer the run's start: claude starts next, so a run that
# open recorded running is going, and nobody is mailed or parked for a later
# refusal (_unattended_refused_start).
_CS_CLAUDE_ARGS=()
_claude_launch_args() {  # session_name, launch_prompt, site arguments...
    local name="$1" prompt="$2"
    shift 2
    _CS_CLAUDE_ARGS=()
    _refuse_rails_beside_codex "$name"
    _unattended_add_rails "$name"
    _group_attach_args "$name"
    _fence_launch_args "$name" "${_CS_FENCED_REF:-}" || error "cannot prepare fenced settings for $name"
    _CS_CLAUDE_ARGS+=("$@")
    [ -z "$_CS_FENCE_CHECK" ] || prompt=$(_fence_prompt "$prompt")
    case "$prompt" in
        ''|'/color '*)
            if _unattended_rails_on "$name" \
                && { ! prompt=$(_unattended_start_prompt "$name") || [ -z "$prompt" ]; }; then
                error "$name: cs could not read the unattended run's queue in $SESSIONS_ROOT/$name/.cs, so it cannot give the start the prompt that sets the run working. Fix it, then reopen."
            fi
            ;;
    esac
    [ -z "$prompt" ] || _CS_CLAUDE_ARGS+=("$prompt")
    _CS_UNATTENDED_REFUSAL_TO=""
    _CS_UNATTENDED_WINDOW=""
    _CS_UNATTENDED_STARTING=""
    _CS_UNATTENDED_STARTING_QDIR=""
    _CS_UNATTENDED_STARTING_QUEUED=()
    _CS_ERROR_DEFER_AT=""
}

# A resume may run in place of cs when it is sure to land and cs has nothing
# to do after it: claude runs on the default config dir (no CLAUDE_CONFIG_DIR
# set at all, even empty), so its transcripts sit where cs looks, the
# transcript holds a whole
# top-level user record (a torn line, or a user message nested inside
# another record, does not count), and no vault waits on cs to detach it
# when claude ends without its hooks. Without jq the resume stays a child.
_resume_lands_in_place() {  # session_dir, conversation id
    local file
    [ -f "$1/.cs/local/vault" ] && return 1
    [ -z "${CLAUDE_CONFIG_DIR+set}" ] || return 1
    file=$(_conversation_transcript "$1" "$2") || return 1
    command -v jq >/dev/null 2>&1 || return 1
    jq -n -R -e 'first(inputs | fromjson? | objects | select(.type == "user")) | true' \
        "$file" >/dev/null 2>&1
}

# The transcript `claude --resume <id>` reads for a session's conversation:
# the one in the session's project dir, else, once `claude --worktree` has
# exited, the one it moved into the parent repo's (_relocated_worktree_transcript).
# The launch card, the resume and migrate's Phase 8 binding all ask this, so
# they agree on whether the conversation exists. Prints the path; fails when
# there is none.
_conversation_transcript() {  # session_dir, conversation id
    local file
    file="$(_claude_project_dir "$1")/$2.jsonl"
    if [ -f "$file" ]; then
        printf '%s\n' "$file"
        return 0
    fi
    _relocated_worktree_transcript "$1" "$2"
}

# The transcript of a session's conversation once `claude --worktree` has
# exited: Claude Code moves it into the parent repo's project dir, and
# `claude --resume <id>` run from the worktree still finds it there (measured
# on 2.1.289). That dir also holds the parent's own conversations, so the file
# counts only when it began in this worktree, by the record and first-prompt
# checks of _discover_worktree_uuid_in, applied to that one file: the worktree
# can hold older conversations than its newest, and the parent's other files
# are never read. Discovery's bystander test is not applied: the id is the
# session's already, and that test reads the first prompt's whole line, so a
# prompt that only names the teammate frame would unbind it. The base dir is
# the session's own, which is where the claude cs launches for this session
# reads. Prints the path; fails when the session is no linked worktree or the
# conversation did not begin in it.
_relocated_worktree_transcript() {  # session_dir, conversation id
    local git_dir common parent proj
    git_dir=$(_git_path_abs "$1" --git-dir) || return 1
    common=$(_git_path_abs "$1" --git-common-dir) || return 1
    [ "$git_dir" -ef "$common" ] && return 1
    parent=$(cd -- "$common/.." 2>/dev/null && pwd -P) || return 1
    proj="$(dirname "$(_claude_project_dir "$1")")/$(_claude_encode_path "$parent")"
    [ -f "$proj/$2.jsonl" ] || return 1
    _is_worktree_started_transcript "$proj/$2.jsonl" "$(_worktree_json_path "$1")" || return 1
    printf '%s\n' "$proj/$2.jsonl"
}

# Follow a chain of symlinks to the file at its end, portably (BSD readlink
# has no -f before macOS 12.3). Prints the final path.
_resolve_symlink_file() {  # path
    local path="$1" target
    while [ -L "$path" ]; do
        target=$(readlink "$path") || break
        case "$target" in
            /*) path="$target" ;;
            *)  path="$(dirname "$path")/$target" ;;
        esac
    done
    printf '%s\n' "$path"
}

# Give a claude launched inside tmux under iTerm2 the tab it gets when iTerm2
# runs it directly: the progress loader along the top of the tab and the
# Claude icon beside its title. Neither reaches the tab on its own through tmux.
#
# Loader: Claude Code sends its progress escape (OSC 9;4, wrapped for tmux
# passthrough) only when TERM_PROGRAM names iTerm.app at 3.6.6 or later, and
# tmux replaces TERM_PROGRAM with its own name. iTerm2's real name and version
# are still in LC_TERMINAL and LC_TERMINAL_VERSION, so claude gets those.
# Claude Code also reads iTerm.app in TERM_PROGRAM with a TERM that is not
# screen* or tmux* as tmux -CC; that holds only when the attached client is in
# control mode, so in plain tmux with such a TERM claude keeps tmux's name.
#
# Icon: iTerm2 picks a tab's icon from the job's process name, and under tmux
# that name is the one tmux reports, the basename of the executable file. The
# native installer runs versions/<version> through a symlink, so the name is
# the version number. A hard link named claude to the same file carries the
# right name. It lives in a directory per version and goes when the installer
# removes that version; a launch that cannot make it runs claude as before.
# The command word of CLAUDE_CODE_BIN is linked only when it resolves to a
# versions/<version> file, the native installer's layout; the words after it
# stay as given. Any other binary or install is run as given.
_iterm_tab_through_tmux() {
    [ -n "${TMUX:-}" ] && [ "${LC_TERMINAL:-}" = iTerm2 ] && [ -z "${CS_NO_ITERM2:-}" ] || return 0

    if [ "${TERM_PROGRAM:-}" != iTerm.app ] && [ -n "${LC_TERMINAL_VERSION:-}" ]; then
        local control_mode
        control_mode=$(_tmux display-message -p '#{client_control_mode}' 2>/dev/null) || control_mode=""
        case "$control_mode:${TERM:-}" in
            1:*|*:screen*|*:tmux*)
                export TERM_PROGRAM=iTerm.app
                export TERM_PROGRAM_VERSION="$LC_TERMINAL_VERSION"
                ;;
        esac
    fi

    local word rest found real link version
    word=$(_claude_bin_word)
    [ -n "$word" ] || return 0
    rest="${CLAUDE_CODE_BIN#*"$word"}"
    found=$(command -v "$word" 2>/dev/null) || return 0
    real=$(_resolve_symlink_file "$found")
    # Only the native installer's versions/<version> file is self-contained;
    # an npm cli.js loads files beside it, which a hard link elsewhere loses.
    # The file must sit directly in a versions directory and be named by a
    # dotted version number alone.
    version="${real##*/}"
    [ "${real%/*}" != "$real" ] && [ "$(basename "${real%/*}")" = versions ] || return 0
    case "$version" in
        *[!0-9.]*|.*|*.|*..*) return 0 ;;
        *.*.*) ;;
        *) return 0 ;;
    esac
    # Every launch site expands CLAUDE_CODE_BIN unquoted, since a user value
    # may carry arguments, so a path with whitespace would split there.
    local links="$HOME/.local/share/cs/claude"
    case "$links" in *[[:space:]]*) return 0 ;; esac
    # One directory per version: a launch that resolved this version runs it
    # even if another launch links a newer one before this one execs.
    link="$links/$version/claude"
    if ! [ "$link" -ef "$real" ]; then
        mkdir -p "$(dirname "$link")" 2>/dev/null || return 0
        # Link beside the target name and rename over it, so a concurrent
        # launch never finds the name missing.
        ln -f "$real" "$link.$$" 2>/dev/null || return 0
        mv -f "$link.$$" "$link" 2>/dev/null || { rm -f "$link.$$"; return 0; }
    fi
    # A launch marks the directory it picked; another launch may still be
    # waiting to exec that link, at the resume prompt for one.
    touch "$(dirname "$link")" 2>/dev/null || true
    # A link keeps its file's data alive after the installer removes the
    # version; drop those nobody has picked for a day. A claude still running
    # from one keeps its copy. Two launches can prune the same directory, so
    # a removal that finds it gone is not an error.
    # Do not re-fix: a prune can still race a launch that picks the same
    # directory between find and rm, but only if the installer removes that
    # version's file in the same moment. It removes only versions that are
    # no longer current, and a launch only picks the current one (Codex
    # review round 3, accepted 2026-10-05).
    local old
    while IFS= read -r old; do
        [ -e "$(dirname "$real")/$(basename "$old")" ] && continue
        { rm -f "$old/claude"; rmdir "$old"; } 2>/dev/null || true
    done < <(find "$links" -mindepth 1 -maxdepth 1 -type d -mtime +1 2>/dev/null)
    CLAUDE_CODE_BIN="$link$rest"
}

# Run secrets subcommand
