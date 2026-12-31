# ABOUTME: A group's tmux window: cs <group> --panes, or CS_GROUP_PANES=all, opens the group in one
# ABOUTME: window of the cs tmux session, its own pane first, then a pane for each member not open;
# ABOUTME: cs -group open <member> splits one more member pane off the group's pane.

# The start of the command a pane of a group's window runs: env with the
# sessions root and, when set, the claude this cs runs, around a sh that runs
# env with <marker>, then this cs by its absolute path. A pane whose open
# succeeds closes with it. When the open fails, a member's pane (marker
# CS_UNATTENDED=1) prints the status and starts a shell in the member's
# folder, where the split started it; the group's pane keeps the failure on
# screen until Enter, as --remote's window does. tmux starts a pane with the
# tmux server's environment, not this shell's, so the root and the claude
# are named here, outside the sh, where that shell has them too; the marker
# stays inside, so a cs typed in the shell asks as any open does.
_group_pane_prefix() {  # marker (NAME=value)
    local cmd wrapper
    if [ "$1" = CS_UNATTENDED=1 ]; then
        wrapper='"$@" || { s=$?; printf "\ncs exited with status %s. Opening a shell in the member folder.\n" "$s"; exec "${SHELL:-/bin/sh}" -i; }'
    else
        wrapper='"$@" || { s=$?; printf "\ncs exited with status %s. Press Enter to close this pane.\n" "$s"; read -r _; exit "$s"; }'
    fi
    cmd="env $(_sq "CS_SESSIONS_ROOT=$SESSIONS_ROOT")"
    [ -z "${CLAUDE_CODE_BIN:-}" ] || cmd="$cmd $(_sq "CLAUDE_CODE_BIN=$CLAUDE_CODE_BIN")"
    printf '%s sh -c %s cs-pane env %s %s' "$cmd" "$(_sq "$wrapper")" "$1" "$(_sq "$(_cs_self)")"
}

# The command a member's pane runs: cs <member> --resume with CS_UNATTENDED=1,
# so the open asks nothing (no update offer, no new-session question, a
# checkout a job holds refused rather than asked about) and resumes the
# member's conversation, or starts one when it has none. A pane carries no
# spawn token, so it never starts a fenced job: only the job's own spawn
# window does. A member that took one opens here with the same fence.
_group_member_pane_command() {  # member
    printf '%s %s --resume' "$(_group_pane_prefix CS_UNATTENDED=1)" "$(_sq "$1")"
}

# A detached window can still have room in its other panes when the
# target has become too short. Redistribute that space and try once more,
# except inside a request after a split tmux died on (a signal): that split
# may already have made its pane.
_group_split_member() {  # target, folder, member
    local target="$1" reason rc
    set -- -d -t "$1" -c "$2" "$(_group_member_pane_command "$3")"
    reason=$(_tmux split-window "$@" < /dev/null 2>&1) && return 0
    rc=$?
    if { [ -z "${_GROUP_STEPS:-}" ] || [ "$rc" -lt 128 ]; } &&
        [[ "$reason" == *"no space for "*pane* ]] && _tmux select-layout -t "$target" tiled < /dev/null > /dev/null; then
        reason=$(_tmux split-window "$@" < /dev/null 2>&1) && return 0
        rc=$?
    fi
    printf 'tmux split-window failed%s' "${reason:+: $reason}"
    return "$rc"
}

# Whether this open of <name> builds a group's window: --panes (on) says yes
# and refuses a session that is no group, --no-panes (off) says no, and with
# neither CS_GROUP_PANES does, all for yes and none (its default) for no. A
# session that is no group (a feature, or one with no members) opens as
# always under the setting.
_group_opens_panes() {  # name, flag (on, off or empty)
    local name="$1"
    case "$2" in
        off) return 1 ;;
        on)
            case "$name" in
                *@*) error "cs $name --panes: $name is a feature; a group is a base session" ;;
            esac
            is_session_dir "$SESSIONS_ROOT/$name" || error "No such session: $name"
            _group_members "$SESSIONS_ROOT/$name" > /dev/null \
                || error "cs $name --panes: $name has no members; add one with /group add <member> in $name"
            return 0
            ;;
    esac
    case "$name" in *@*) return 1 ;; esac
    _group_members "$SESSIONS_ROOT/$name" > /dev/null || return 1
    case "${CS_GROUP_PANES:-none}" in
        all) return 0 ;;
        none) return 1 ;;
        *) error "CS_GROUP_PANES is all or none; got $CS_GROUP_PANES" ;;
    esac
}

# Opens <group> in a new window of the cs tmux session, and starts no claude
# here. The refusals a pane would show and then lose are made first, on the
# caller's terminal: a group that is live (a second window would meet its
# lock in a pane nobody watches), then _spawn_precheck's. The precheck is
# given the roster, so a member that runs in the group's checkout, as a
# subfolder member does, refuses nothing there and gets its one line below
# as any member already open does. The window's first
# pane runs cs <group> again with CS_PANES_WINDOW=1, which opens the group
# there instead of building another window; a person sits at it, so it asks
# as any open does. Each member that is not open gets a pane split off it,
# in roster order, started in the member's folder, so a failed open leaves a
# shell where the member lives; a member already open gets one line and no
# pane, and a split tmux refuses costs that member alone. One tiled layout
# follows the splits; a split refused for want of room is tried once more
# after tiling (_group_split_member). Inside tmux the window is then
# selected. cs never sends keys to a pane.
_group_open_window() {  # group
    local group="$1" pid members m folder wid reason
    pid=$(cs_seat_pid "$SESSIONS_ROOT/$group/.cs" claude)
    [ -z "$pid" ] \
        || error "Session $group is live (PID $pid); cs $group --panes opens only a group that is not live. Close it first."
    members=$(_group_members "$SESSIONS_ROOT/$group") \
        || error "cs $group --panes: $group has no members; add one with /group add <member> in $group"
    _spawn_precheck "$group" "panes:$group" "cs $group --panes" "" "$members"
    _cs_tmux_new_window "panes:$group" "$(_group_pane_prefix CS_PANES_WINDOW=1) $(_sq "$group")"
    wid="$_CS_TMUX_WID"
    # The roster is read on fd 3, so nothing the loop runs can read it away.
    while IFS= read -r m <&3; do
        if cs_claude_running "$m"; then
            warn "$m is already open; no pane for it"
            continue
        fi
        if ! folder=$(_group_member_folder "$m"); then
            warn "cs: no pane for $m: $folder"
            continue
        fi
        reason=$(_group_split_member "$wid" "$folder" "$m") || warn "cs: no pane for $m: $reason"
    done 3<<< "$members"
    _tmux select-layout -t "$wid" tiled < /dev/null \
        || warn "cs: tmux could not tile window $wid; its panes keep the sizes they were split at"
    if [ -n "${TMUX:-}" ]; then
        _tmux select-window -t "$wid" < /dev/null || warn "cs: tmux could not select window $wid"
    fi
    info "$group opens in tmux session cs (window $wid). Attach: $(_spawn_attach_hint)"
}

# cs -group open <member>, which /group open runs in the group's claude:
# splits one pane for <member> off the group's own pane, the one whose
# @cs_session option (set on its pane by every cs launch inside tmux) is the
# group's name, with the command a member's pane of cs <group> --panes runs,
# started in the member's folder, then tiles that pane's window. Refuses a
# name that is not on the roster, a member already open, and a group with no
# pane in tmux; a member cs cannot attach and a split tmux refuses are
# refused by name too.
_group_open_pane() {  # member
    local m="${1:-}" members line found="" pane="" id name folder reason
    [ $# -eq 1 ] && [ -n "$m" ] || error "Usage: cs -group open <member>"
    if [ -n "${_GROUP_SUBMIT:-}" ]; then _group_submit open "$m"; return; fi
    members=$(_group_members "$_GROUP_DIR") || members=""
    while IFS= read -r line; do
        [ "$line" != "$m" ] || found=1
    done <<< "$members"
    [ -n "$found" ] || error "cs -group open: $m is not a member of $_GROUP_NAME"
    ! cs_claude_running "$m" || error "$m is already open; no pane for it"
    command -v "${CS_TMUX_BIN:-tmux}" > /dev/null 2>&1 || error "cs -group open needs tmux"
    while IFS=' ' read -r id name; do
        if [ "$name" = "$_GROUP_NAME" ]; then
            pane="$id"
            break
        fi
    done <<< "$(_tmux list-panes -a -F '#{pane_id} #{@cs_session}' < /dev/null 2> /dev/null || true)"
    [ -n "$pane" ] \
        || error "cs -group open: $_GROUP_NAME has no pane in tmux; open the group with cs $_GROUP_NAME --panes"
    folder=$(_group_member_folder "$m") || error "cs -group open: no pane for $m: $folder"
    _group_step begun pane
    reason=$(_group_split_member "$pane" "$folder" "$m") || _group_tmux_failure pane "cs -group open: no pane for $m: $reason" "$?"
    _group_step "done" pane
    _tmux select-layout -t "$pane" tiled < /dev/null \
        || warn "cs -group open: tmux could not tile the window of pane $pane; its panes keep the sizes they were split at"
    info "$m opens in a pane beside $_GROUP_NAME"
}
