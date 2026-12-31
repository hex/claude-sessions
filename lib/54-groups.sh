# ABOUTME: Linked groups: a base session's roster of member sessions, whose folders its claude
# ABOUTME: is given with --add-dir, and the consent each member gave to be spawned by it.

# Captured functions here print and return codes and never warn or exit; the
# caller does.

# The group's own name and folder, from the environment of the session the
# hidden verb runs in: a base session. Sets _GROUP_NAME and _GROUP_DIR. The
# name is its folder's one name (_session_entry_name), whatever spelling or
# link the session was opened as, so a claim, a take or a consent file never
# records a name the group's claims are not found by. A session whose folder
# only links reach has no one name, and is refused; with "jobs" (a verb that
# lists or closes jobs) the refusal also says how to finish an open job
# (_group_link_only_why_open).
_group_require_current() {  # [jobs]
    local name="${CLAUDE_SESSION_NAME:-}" one
    [ -n "$name" ] || error "cs -group runs inside the group's own session; CLAUDE_SESSION_NAME is not set"
    case "$name" in
        *@*) error "cs -group: $name is a feature; a group is a base session" ;;
    esac
    ( validate_session_name "$name" ) > /dev/null 2>&1 \
        || error "cs -group: CLAUDE_SESSION_NAME is not a session name: $name"
    is_session_dir "$SESSIONS_ROOT/$name" || error "cs -group: $name is not a session"
    if ! one=$(_session_entry_name "$name"); then
        [ "${1:-}" != jobs ] || error "cs -group: $(_group_link_only_why_open "$name")"
        error "cs -group: $(_session_link_only_why "$name")"
    fi
    _GROUP_NAME="$one"
    _GROUP_DIR="$SESSIONS_ROOT/$one"
}

# Why the session <name> cannot be a group, as _session_link_only_why says,
# and, when the folder its link leads to holds an open job (a job file and
# no outcome), how to finish that job: put the folder back under the
# sessions root, then close the job. One line (captured).
_group_link_only_why_open() {  # name
    local why phys d open="" n=0
    why=$(_session_link_only_why "$1")
    if phys=$(cd -P -- "$SESSIONS_ROOT/$1" 2> /dev/null && pwd -P); then
        for d in "$phys/.cs/local/jobs"/*; do
            [ -f "$d/job" ] && ! _job_closed "$d" && _job_id_ok "${d##*/}" || continue
            open="${open:+$open, }${d##*/}"
            n=$((n + 1))
        done
    fi
    case "$n" in
        0) printf '%s\n' "$why" ;;
        1) printf '%s; job %s is open: to finish it, put the folder back under the sessions root, then close the job\n' "$why" "$open" ;;
        *) printf '%s; jobs %s are open: to finish them, put the folder back under the sessions root, then close the jobs\n' "$why" "$open" ;;
    esac
}

# cs -group add <member> --consent yes|no
# cs -group rm <member>
# cs -group list --porcelain   "<member>\037<yes|no>\037<attached, or not attached: why>\037<busy|waiting|idle|running|closed>"
# cs -group job-new --member <m> --mode write|read (--write <path>)... [--self] [--fenced] --brief <file>
#                              stdout: the job's id
# cs -group jobs --porcelain   "<id>\037<member>\037<state>\037<last route or ->\037<outcome or ->"
# cs -group job-send <id>
# cs -group job-close <id> --as done|failed|abandoned
# cs -group open <member>      splits a pane for <member> off the group's pane
# cs -group control <member> yes|no   the member's user gives the group control, or takes it back
# cs -group task <member> "<task>"     queues a task in the queue of a member that gave control
# Hidden: the user-only /group skill and the /job skill run it inside the
# group's session.
run_group() {
    local verb="${1:-}"
    [ $# -gt 0 ] && shift
    case "$verb" in
        add) _group_require_current; _group_add "$@" ;;
        rm) _group_require_current; _group_rm "$@" ;;
        list) _group_require_current; _group_list "$@" ;;
        job-new) _group_require_current; _job_new "$@" ;;
        job-send) _group_require_current; _job_send "$@" ;;
        jobs) _group_require_current jobs; _job_list "$@" ;;
        job-close) _group_require_current jobs; _job_close_verb "$@" ;;
        reconcile) _group_require_current; _group_reconcile "$@" ;;
        open) _group_require_current; _group_open_pane "$@" ;;
        control) _group_require_current; _group_control "$@" ;;
        task) _group_require_current; _group_task "$@" ;;
        *) error "Usage: cs -group add <member> --consent yes|no | rm <member> | list --porcelain | job-new ... | job-send <id> | jobs --porcelain | job-close <id> --as done|failed|abandoned | open <member> | control <member> yes|no | task <member> \"<task>\"" ;;
    esac
}

# The member names of the group whose folder is <group dir>, one per line, as
# its roster holds them. rc 1 when it has no roster or the roster is empty.
_group_members() {  # group dir
    local roster="$1/.cs/local/group/members" line any=""
    [ -f "$roster" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        printf '%s\n' "$line"
        any=1
    done < "$roster"
    [ -n "$any" ]
}

# The member lists at the sessions root: each folder .groups/<list> holds
# one file a group, .groups/<list>/<group>, naming a member a line whose
# user said yes to that group by name: spawn consent (consent), unattended
# consent (consent-unattended) and control. _group_listed reads them,
# _group_forget takes a removed group's files and _group_forget_member a
# removed member's lines. The picker's delete names the same folders
# (GROUP_MEMBER_LISTS in tui/src/session.rs).
_GROUP_MEMBER_LISTS=(consent consent-unattended control)

# True when the member list <list> of <group> names <member>.
_group_listed() {  # list, group, member
    local file="$SESSIONS_ROOT/.groups/$1/$2" line
    [ -f "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ "$line" != "$3" ] || return 0
    done < "$file"
    return 1
}

# True when the consent file of <group> names <member>: the member's user
# said yes, at /group add, to the group spawning it with a job.
_group_consents() {  # group, member
    _group_listed "consent${3:-}" "$1" "$2"
}

# True when <path> is valid UTF-8: jq reads --arg as UTF-8 and writes
# each byte that is not as U+FFFD, so a deny rule it wrote for such a path
# would name another one. rc 1 when it is not; rc 2 when jq fails.
_group_utf8_ok() {  # path
    local out
    out=$(jq -rn --arg path "$1" '$path') || return 2
    [ "$out" = "$1" ]
}

# The folder a member's claude is given: the physical folder its
# sessions-root entry leads to (cd -P). rc 1 prints why it cannot be given:
# its name, a folder that is gone, no session there, a locked vault, a path
# Claude Code would read as a pattern ([, ], *, ?) or that holds a line
# break, or one that is not valid UTF-8 (_group_utf8_ok).
_group_member_folder() {  # member
    local m="$1" dir phys sub rc=0
    case "$m" in
        *@* | */* | . | ..) printf 'its name is not a base session name\n'; return 1 ;;
    esac
    ( validate_session_name "$m" ) > /dev/null 2>&1 \
        || { printf 'its name is not a base session name\n'; return 1; }
    dir="$SESSIONS_ROOT/$m"
    [ -e "$dir" ] || { printf 'its folder is gone\n'; return 1; }
    is_session_dir "$dir" || { printf 'it is not a session\n'; return 1; }
    if _unattended_session_encrypted "$dir"; then
        for sub in $CS_VAULT_LINKS; do
            if [ -L "$dir/.cs/$sub" ] && [ ! -e "$dir/.cs/$sub" ]; then
                printf 'its vault is locked\n'
                return 1
            fi
        done
    fi
    phys=$(cd -P -- "$dir" 2>/dev/null && pwd -P && printf x) || { printf 'cs cannot read its folder\n'; return 1; }
    phys="${phys%?x}"
    case "$phys" in
        *[][*?]* | *$'\n'*) printf 'its path holds [, ], *, ? or a line break\n'; return 1 ;;
    esac
    _group_utf8_ok "$phys" || rc=$?
    case "$rc" in
        0) ;;
        1) printf 'its path is not valid UTF-8\n'; return 1 ;;
        *) printf 'cs cannot run jq to check its path\n'; return 1 ;;
    esac
    printf '%s\n' "$phys"
}

# Called by _claude_launch_args for every start: a base session with a roster
# gets one --add-dir=<folder> token per member it can attach, appended to
# _CS_CLAUDE_ARGS after the rails and before the site's arguments, each
# folder in the = form so the prompt after the options is never read as one
# more folder. Then --settings and the group's deny.json, written whole at
# this start (_group_deny_json), as two tokens; on macOS the group's launch
# settings take deny.json's place (_group_launch_args). Its rules cover each
# attached member's physical folder and, when the sessions root spells the
# member's path another way ($SESSIONS_ROOT/<member> through a link), that
# spelling too, after the physical one. A spelling holding [, ], *, ? or a
# line break gets no rule, as a rule would read it as a pattern, and nor
# does one that is not valid UTF-8 (_group_utf8_ok); member names hold
# neither, so only the root can, and one line says so. A member
# left out is named on one line and gets no rule. Each line is printed once
# per process (the resume that fails starts claude a second time).
# Anything else attaches nothing.
_GROUP_ATTACH_NAMED=""
_group_attach_args() {  # session name
    local name="$1" members m out folders="" deny spelled unruled="" not_utf8="" utf8_rc
    case "$name" in
        *@*) return 0 ;;
    esac
    members=$(_group_members "$SESSIONS_ROOT/$name") || return 0
    while IFS= read -r m; do
        if out=$(_group_member_folder "$m"); then
            _CS_CLAUDE_ARGS+=("--add-dir=$out")
            folders="$folders$out"$'\n'
            spelled="$SESSIONS_ROOT/$m"
            if [ "$spelled" != "$out" ]; then
                case "$spelled" in
                    *[][*?]* | *$'\n'*) unruled=1 ;;
                    *)
                        utf8_rc=0
                        _group_utf8_ok "$spelled" || utf8_rc=$?
                        case "$utf8_rc" in
                            0) folders="$folders$spelled"$'\n' ;;
                            1) not_utf8=1 ;;
                            *) error "$name: cs cannot run jq to check the sessions root's spelling $spelled of member $m, so it cannot write its claude's deny rules. Fix jq, then reopen." ;;
                        esac
                        ;;
                esac
            fi
        elif [ -z "$_GROUP_ATTACH_NAMED" ]; then
            warn "$name: member $m is not attached: $out. Remove it with /group remove $m, or fix it and reopen."
        fi
    done <<< "$members"
    if [ -n "$unruled" ] && [ -z "$_GROUP_ATTACH_NAMED" ]; then
        warn "$name: the sessions root $SESSIONS_ROOT holds [, ], *, ? or a line break, so its claude is denied its members' .cs folders by their physical paths only. Reach the sessions root by a path without them."
    fi
    if [ -n "$not_utf8" ] && [ -z "$_GROUP_ATTACH_NAMED" ]; then
        warn "$name: the sessions root $SESSIONS_ROOT is not valid UTF-8, so its claude is denied its members' .cs folders by their physical paths only. Reach the sessions root by a path that is."
    fi
    if [ "$(_fence_platform)" = darwin ]; then
        _group_launch_args "$name" "$folders"
    else
        deny="$SESSIONS_ROOT/$name/.cs/local/group/deny.json"
        cs_write_atomic "$deny" _group_deny_json "$folders" \
            || error "$name: cs cannot write $deny, so its claude would start free to write in its members' .cs folders. Fix it, then reopen."
        _CS_CLAUDE_ARGS+=(--settings "$deny")
    fi
    _GROUP_ATTACH_NAMED=1
}

# The physical folder git rev-parse <option> names for member folder
# <folder>, printed with a "." after it so a line break that ends the path
# survives the caller's $( ). CDPATH goes too: git names a plain
# checkout's common folder as the relative .git, which cd would look up
# in CDPATH first and print.
_group_git_folder() (  # member folder, rev-parse option
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR CDPATH
    local p
    cd -- "$1" && p=$(git rev-parse "$2" && echo .) || exit 1
    p=${p%.}
    cd -P -- "${p%$'\n'}" && p=$(pwd -P && echo .) || exit 1
    p=${p%.}
    printf '%s.' "${p%$'\n'}"
) 2>/dev/null

# On macOS a group's claude starts sandboxed under the launch settings cs
# writes whole at each start in $SESSIONS_ROOT/.groups/launch/<group>/
# (design 3.3): settings.json (_group_launch_json), and beside it launch, a
# fresh nonce the claude gets as CS_GROUP_LAUNCH and the runner and the
# guard's group modes match each request against. --settings and the file
# follow the members as two tokens. <folders> are the member folders
# _group_attach_args collected, one per line; the .git of each one's
# checkout is denied once however many members share it, and a folder git
# names no checkout for has none, unless a .git at or above it says git
# could not read one, which exits. The start exits
# when the fence guard the hooks run is missing, when the sessions root,
# the group's folder, a cache folder or a member's git folder holds [, ],
# *, ? or a line break or
# is not valid UTF-8, which the sandbox would read as a pattern or mangle,
# when a settings tier its claude would load is refused
# (_group_launch_admission), and when cs cannot write either file.
_group_launch_args() {  # session name, member folders
    local name="$1" folders="$2" guard root folder cache p f top gits="" opt d dir nonce rules
    guard="$HOOKS_DEPLOY_DIR/fence-guard.sh"
    [ -x "$guard" ] && [ ! -L "$guard" ] ||
        error "$name: cs cannot find its fence guard $guard, so its claude would start without the hook that keeps its file tools out of the group's records. Reinstall cs, then reopen."
    root=$(cd -P -- "$SESSIONS_ROOT" && pwd -P) && folder=$(cd -P -- "$SESSIONS_ROOT/$name" && pwd -P) ||
        error "$name: cs cannot resolve the sessions root $SESSIONS_ROOT or the group's folder, so it cannot write its claude's launch settings. Fix it, then reopen."
    cache=$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null) && [ -n "$cache" ] ||
        error "$name: cs cannot read the per-user cache folder (getconf DARWIN_USER_CACHE_DIR), so it cannot write its claude's launch settings. Fix it, then reopen."
    cache=${cache%/}
    for p in "$SESSIONS_ROOT" "$root" "$folder" "$cache" "$HOME/Library/Caches"; do
        case "$p" in
            *[][*?]* | *$'\n'*) error "$name: $p holds [, ], *, ? or a line break, which its claude's sandbox would read as a pattern. Reach it by a path without them, then reopen." ;;
        esac
        _group_utf8_ok "$p" ||
            error "$name: cs cannot write its claude's launch settings, as $p is not valid UTF-8 or jq cannot check it. Reach it by a path that is, or fix jq, then reopen."
    done
    rules=$(_group_launch_admission "$name" "$folder" "$folder"$'\n'"$HOME/Library/Caches"$'\n'"$cache") ||
        error "${rules:-$name: cs cannot read the settings tiers its claude would load, so it cannot write its launch settings. Fix them, then reopen.}"
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if ! top=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$f" && git rev-parse --show-toplevel) 2>/dev/null ) || [ -z "$top" ]; then
            p=$(cd -P -- "$f" && pwd -P) ||
                error "$name: cs cannot resolve member folder $f, so it cannot write its claude's launch settings. Fix it, then reopen."
            while [ -n "$p" ]; do
                [ ! -e "$p/.git" ] && [ ! -L "$p/.git" ] ||
                    error "$name: git cannot name the checkout of member folder $f, though $p/.git exists, so cs cannot deny its claude that .git. Run git rev-parse --show-toplevel there to see why, fix it, then reopen."
                p=${p%/*}
            done
            continue
        fi
        top=$(cd -P -- "$top" && pwd -P) ||
            error "$name: cs cannot resolve the checkout $top of member folder $f, so it cannot deny its claude that checkout's .git. Fix it, then reopen."
        gits="$gits$top/.git"$'\n'
        # A linked worktree's .git, or a submodule's, is a file naming its
        # git folder elsewhere, so that folder and the common one a worktree
        # shares are denied too, each read on its own so a line break in one
        # cannot split it, and refused as the sessions root is.
        for opt in --absolute-git-dir --git-common-dir; do
            d=$(_group_git_folder "$f" "$opt") ||
                error "$name: git cannot name the git folder of member folder $f, so cs cannot deny its claude that folder. Run git rev-parse --absolute-git-dir --git-common-dir there to see why, fix it, then reopen."
            d=${d%.}
            case "$d" in
                *[][*?]* | *$'\n'*) error "$name: the git folder $d of member folder $f holds [, ], *, ? or a line break, which its claude's sandbox would read as a pattern. Move it to a path without them, then reopen." ;;
            esac
            _group_utf8_ok "$d" ||
                error "$name: cs cannot write its claude's launch settings, as the git folder $d of member folder $f is not valid UTF-8 or jq cannot check it. Move it to a path that is, or fix jq, then reopen."
            [ "$d" = "$top/.git" ] || gits="$gits$d"$'\n'
        done
    done <<< "$folders"
    dir="$SESSIONS_ROOT/.groups"
    for p in "$dir" "$dir/launch" "$dir/launch/$name"; do
        [ -d "$p" ] || [ -L "$p" ] || mkdir -m 700 "$p" 2>/dev/null || [ -d "$p" ] ||
            error "$name: cs cannot create $p, so it cannot write its claude's launch settings. Fix it, then reopen."
        _claim_listable "$p" ||
            error "$name: $p is a link or a folder cs cannot read, so it cannot write its claude's launch settings. Fix it, then reopen."
    done
    dir="$dir/launch/$name"
    [ ! -L "$dir/settings.json" ] && [ ! -L "$dir/launch" ] ||
        error "$name: $dir/settings.json or $dir/launch is a link, so cs cannot write its claude's launch settings. Remove it, then reopen."
    nonce=$(_claim_new_generation) && [ -n "$nonce" ] ||
        error "$name: cs cannot make a launch nonce from /dev/urandom, so it cannot start its claude. Fix it, then reopen."
    cs_write_atomic "$dir/settings.json" _group_launch_json "$name" "$folder" "$root" "$guard" "$nonce" "$folders" "$gits" "$cache" "$rules" ||
        error "$name: cs cannot write $dir/settings.json, so its claude would start outside its sandbox. Fix it, then reopen."
    cs_write_atomic "$dir/launch" printf '%s\n' "$nonce" ||
        error "$name: cs cannot write $dir/launch, so no request of its claude would match its launch. Fix it, then reopen."
    export CS_GROUP_LAUNCH="$nonce"
    _CS_CLAUDE_ARGS+=(--settings "$dir/settings.json")
}

# The Bash deny rules of group <name>'s launch settings, one per line, once
# a fenced start's tier reader (_fence_tier, in coordinator mode) admits
# each settings tier its claude would load, the managed ones, the user's and
# the two in the group's own .claude, with <roots> (M3). A command a tier's
# sandbox.excludedCommands lists would run outside the sandbox, so it gets
# Bash(<command>) and, unless it ends in *, Bash(<command> *) (Q2(b)), and
# each tier that lists any is named on one line on stderr, once per
# process. A tier the reader refuses prints its line on stdout instead, and
# the call returns 1.
_group_launch_admission() (  # name, physical folder, roots
    local rules=""
    _group_launch_tier() {  # session, file, tier, physical folder, roots
        local entries e named=""
        _fence_tier "$@" coordinator || exit 1
        [ -e "$2" ] || return 0
        entries=$(jq -r '.sandbox.excludedCommands // [] | .[]' "$2") || { echo "$1: cannot verify $2"; exit 1; }
        [ -n "$entries" ] || return 0
        while IFS= read -r e; do
            rules="${rules}Bash($e)"$'\n'
            case "$e" in
                *'*') ;;
                *) rules="${rules}Bash($e *)"$'\n' ;;
            esac
            named="${named:+$named, }$e"
        done <<< "$entries"
        [ -n "$_GROUP_ATTACH_NAMED" ] ||
            warn "$1: sandbox.excludedCommands in $2 would run outside the sandbox, so $1's claude is denied them: $named" >&2
    }
    _fence_managed_and_user_tiers _group_launch_tier "$1" "$2" "$3" || exit 1
    _group_launch_tier "$1" "$2/.claude/settings.json" project "$2" "$3"
    _group_launch_tier "$1" "$2/.claude/settings.local.json" project "$2" "$3"
    printf '%s' "$rules"
)

# The launch settings of group <name> (design 3.3), for
# _group_launch_args. The sandbox denies writes, in this order and each
# once, to each member checkout's .git (<gits>), to each member folder's
# .cs in each spelling of <folders>, to the sessions root's .checkouts,
# .groups and .spawn, to the group's .cs/local/group and .cs/local/jobs, to
# its protected set (_fence_protected) and to its whole .cs/local; it allows
# writes to ~/Library/Caches and the per-user <cache> folder only, and sets
# no network key. The deny rules are Edit rules alone, as Claude Code never
# matches a Write or NotebookEdit one: two per denied path (the path and
# its subtree), _group_deny_json's on each member's .cs in its other letter
# cases, the group's .cs/local spelled through the sessions root, and the
# Bash rules of <bash rules> (_group_launch_admission), one per line. The
# hooks run the fence guard's group modes with the sessions root, the group
# and the nonce: group-pre before each file tool, which denies a write
# into a denied path in any letter case, then group-post and group-failure
# after each Bash call and group-stop at each stop, which drain the group's
# requests.
_group_launch_json() {  # name, physical folder, physical sessions root, guard, nonce, member folders, member .git paths, cache folder, bash rules
    local rules
    rules=$(_group_deny_json "$6") || return 1
    jq -n --arg folder "$2" --arg root "$3" --arg guard "$(_sq "$4")" \
        --arg args "$(_sq "$SESSIONS_ROOT") $(_sq "$1") $(_sq "$5")" \
        --arg folders "$6" --arg gits "$7" --arg cache "$8" --arg bash "$9" --arg home "$HOME" \
        --arg own "$(_fence_protected "$2")" --arg spelled "$SESSIONS_ROOT/$1/.cs/local" \
        --argjson rules "$rules" '
      def lines: split("\n") | map(select(length > 0));
      def once: reduce .[] as $x ([]; if any(.[]; . == $x) then . else . + [$x] end);
      def hook($matcher; $mode; $timeout):
        [{matcher: $matcher, hooks: [{type: "command", timeout: $timeout, command: ($guard+" group-"+$mode+" "+$args)}]}];
      (($gits | lines) + ($folders | lines | map(.+"/.cs"))
       + [$root+"/.checkouts", $root+"/.groups", $root+"/.spawn", $folder+"/.cs/local/group", $folder+"/.cs/local/jobs"]
       + ($own | lines) + [$folder+"/.cs/local"] | once) as $paths |
      {sandbox: {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false,
                 filesystem: {allowWrite: [$home+"/Library/Caches", $cache], denyWrite: $paths}},
       permissions: {deny: ([$paths[] | "Edit(/"+.+")", "Edit(/"+.+"/**)"] + $rules.permissions.deny
                            + ["Edit(/"+$spelled+"/**)"] + ($bash | lines) | once)},
       hooks: {PreToolUse: hook("Edit|Write|NotebookEdit"; "pre"; 10), PostToolUse: hook("Bash"; "post"; 60),
               PostToolUseFailure: hook("Bash"; "failure"; 60), Stop: hook(""; "stop"; 60)}}'
}

# The settings a group's claude starts with (architecture 7.10, design 3.3,
# step 0): for each member folder of <folders>, one per line, an Edit deny
# rule per letter case of .cs (.cs, .cS, .Cs, .CS), on that folder's .cs/**.
# Claude Code 2.1.352 never matches a Write or NotebookEdit deny rule (it
# says so at each start), and its Edit rules refused Write too (A1), so the
# file holds no rule for either. Each folder is absolute, so "/" before
# it makes the //abs form, which Claude Code roots at /; a single leading /
# roots a rule at the settings file's folder. The folders hold no [, ], *, ?
# or line break, which a rule would read as a pattern, and each is valid
# UTF-8, which jq would rewrite (_group_member_folder for a physical folder,
# _group_attach_args for the sessions root's spelling).
_group_deny_json() {  # folders
    jq -n --arg folders "$1" '
        {permissions: {deny: [
            $folders | split("\n")[] | select(length > 0) as $x
            | (".cs", ".cS", ".Cs", ".CS") as $spell
            | "Edit(/\($x)/\($spell)/**)"
        ]}}'
}

# <file>'s lines, then <line> when it is not among them.
_group_lines_with() {  # file, line
    local l
    if [ -f "$1" ]; then
        while IFS= read -r l || [ -n "$l" ]; do
            [ -z "$l" ] || [ "$l" = "$2" ] || printf '%s\n' "$l"
        done < "$1"
    fi
    printf '%s\n' "$2"
}

# <file>'s lines but <line>.
_group_lines_without() {  # file, line
    local l
    [ -f "$1" ] || return 0
    while IFS= read -r l || [ -n "$l" ]; do
        [ -z "$l" ] || [ "$l" = "$2" ] || printf '%s\n' "$l"
    done < "$1"
}

# Writes <file> whole as <file>'s lines with <line> added (add) or taken out
# (rm); a file left with no line is removed.
_group_rewrite() {  # add|rm, file, line
    local tmp
    if [ "$1" = add ]; then
        cs_write_atomic "$2" _group_lines_with "$2" "$3"
        return
    fi
    [ -f "$2" ] || return 0
    tmp=$(_group_lines_without "$2" "$3") || return 1
    if [ -z "$tmp" ]; then
        rm -f -- "$2"
    else
        cs_write_atomic "$2" _group_lines_without "$2" "$3"
    fi
}

# True when <member> is on the roster of the current group.
_group_has_member() {  # member
    local members m
    members=$(_group_members "$_GROUP_DIR") || return 1
    while IFS= read -r m; do
        [ "$m" != "$1" ] || return 0
    done <<< "$members"
    return 1
}

# The roster entry of the current group that is session <name>'s folder
# (-ef), printed; rc 1 when there is none. A link to a member's folder, or
# the member typed in another letter case, is that member.
_group_member_as() {  # name
    local members r
    members=$(_group_members "$_GROUP_DIR") || return 1
    while IFS= read -r r; do
        if [ "$r" = "$1" ] || [ "$SESSIONS_ROOT/$r" -ef "$SESSIONS_ROOT/$1" ]; then
            printf '%s\n' "$r"
            return 0
        fi
    done <<< "$members"
    return 1
}

# The name of a group whose roster names the session whose folder is
# <dir> (-ef, so a member typed in another letter case or a link to its
# folder counts), the first in name order; rc 1 when no group does.
_group_holding() {  # session dir
    local entry r members
    for entry in "$SESSIONS_ROOT"/* "$SESSIONS_ROOT"/.[!.]* "$SESSIONS_ROOT"/..?*; do
        [ -f "$entry/.cs/local/group/members" ] || continue
        members=$(_group_members "$entry") || continue
        while IFS= read -r r; do
            if [ "$SESSIONS_ROOT/$r" -ef "$1" ]; then
                printf '%s\n' "${entry##*/}"
                return 0
            fi
        done <<< "$members"
    done
    return 1
}

# Called with the roster locked. Compare the encoded names even before
# either transcript directory exists, and catch links once both exist.
_group_member_conflict() {
    local dir="$SESSIONS_ROOT/$1" phys top key project folded members other candidate name
    phys=$(cd -P -- "$dir" && pwd -P && printf x) || { printf 'has no readable folder.'; return 1; }
    phys="${phys%?x}"
    case "$phys" in
        *$'\n'*) printf 'has a line break in its folder path.'; return 1 ;;
    esac
    # Plain sessions inside a sessions root in a repository intentionally
    # key by folder. Only adopted subfolders need the repository's key.
    if [ "$(_read_local_state "$dir/.cs/local/state" git_bookkeeping)" = exclude ]; then
        if top=$(_cs_git_at "$phys" rev-parse --show-toplevel 2>/dev/null) && [ ! "$top" -ef "$phys" ]; then
            key=$(cs_checkout_key "$phys") || { printf 'has no readable checkout key.'; return 1; }
            if [ ! "${key#*$'\037'}" -ef "$top" ]; then
                printf 'uses a different checkout key because the sessions root is inside the repository.'
                return 1
            fi
        fi
    fi
    members=$(_group_members "$_GROUP_DIR") || return 0
    project=$(_claude_project_dir "$phys")
    folded=$(_cs_fold "${project##*/}") || { printf 'has no readable transcript name.'; return 1; }
    while IFS= read -r other; do
        [ -d "$SESSIONS_ROOT/$other" ] || continue
        candidate=$(_claude_project_dir "$SESSIONS_ROOT/$other")
        name=$(_cs_fold "${candidate##*/}") || { printf 'cannot compare transcripts with %s.' "$other"; return 1; }
        if [ "$folded" = "$name" ] || [ "$project" -ef "$candidate" ]; then
            printf 'shares a transcript folder with %s.' "$other"
            return 1
        fi
    done <<< "$members"
    return 0
}

# Adds a member by the name its sessions-root entry has on disk, refusing a
# feature, a name that is no session, a group, an encrypted session and the
# group itself, and a session already on the roster; the last two are told
# by the folders (-ef), never by how the name is spelled. A group is no
# member of another group: the add is refused in a session a roster names,
# and in an encrypted session (design F15).
_group_add() {  # member --consent yes|no [--unattended yes|no]
    local unattended=no run_file="$SESSIONS_ROOT/.groups/consent-unattended/$_GROUP_NAME" action=rm
    local m="${1:-}" consent="" roster consent_file lock same as="" lock_rc=0 lock_why
    [ $# -gt 0 ] && shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --unattended)
                case "${2:-}" in
                    yes|no) unattended="$2"; shift 2 ;;
                    *) error "Usage: cs -group add <member> --consent yes|no [--unattended yes|no]" ;;
                esac ;;
            --consent)
                [ $# -ge 2 ] || error "Usage: cs -group add <member> --consent yes|no"
                consent="$2"
                shift 2
                ;;
            *) error "Usage: cs -group add <member> --consent yes|no" ;;
        esac
    done
    [ -n "$m" ] || error "Usage: cs -group add <member> --consent yes|no"
    case "$consent" in
        yes | no) ;;
        *) error "Usage: cs -group add <member> --consent yes|no" ;;
    esac
    if [ -n "${_GROUP_SUBMIT:-}" ]; then
        [ "$unattended" = no ] || { _request_error "$_GROUP_NAME" "add needs your approval; type: !cs -group add $m --consent $consent --unattended yes"; return 1; }
        [ "$consent" = no ] || { _request_error "$_GROUP_NAME" "add needs your approval; type: !cs -group add $m --consent yes"; return 1; }
        _group_submit add "$m" "$consent"
        return
    fi
    ! _unattended_session_encrypted "$_GROUP_DIR" \
        || error "cs -group add: $_GROUP_NAME is encrypted; an encrypted session is no group, as its jobs' briefs would be kept in plaintext"
    if same=$(_group_holding "$_GROUP_DIR"); then
        error "cs -group add: $_GROUP_NAME is a member of the group $same; a member is not a group"
    fi
    case "$m" in
        *@*) error "cs -group add: $m is a feature; a member is a base session" ;;
    esac
    ( validate_session_name "$m" ) > /dev/null 2>&1 \
        || error "cs -group add: $m is not a session name"
    m=$(_on_disk_session_name "$m")
    [ ! "$SESSIONS_ROOT/$m" -ef "$_GROUP_DIR" ] || error "cs -group add: $m is this group itself"
    is_session_dir "$SESSIONS_ROOT/$m" || error "cs -group add: $m is not a session"
    ! _group_members "$SESSIONS_ROOT/$m" > /dev/null \
        || error "cs -group add: $m is a group (it has members of its own); a member is not a group"
    ! _unattended_session_encrypted "$SESSIONS_ROOT/$m" \
        || error "cs -group add: $m is encrypted; a group takes no encrypted session as a member"
    roster="$_GROUP_DIR/.cs/local/group/members"
    consent_file="$SESSIONS_ROOT/.groups/consent/$_GROUP_NAME"
    cs_mkdir_inside "$_GROUP_DIR/.cs/local/group" || error "cs -group add: cannot make $_GROUP_DIR/.cs/local/group"
    mkdir -p -- "$SESSIONS_ROOT/.groups/consent" || error "cs -group add: cannot make $SESSIONS_ROOT/.groups/consent"
    lock="$_GROUP_DIR/.cs/local/group/roster.lock"
    _cs_lock "$lock" 10 || lock_rc=$?
    case "$lock_rc" in
        0) ;;
        1) error "cs -group add: another cs -group holds $lock; try again" ;;
        *)
            lock_why=$(_cs_lock_open_error "$lock")
            error "cs -group add: cs cannot take $lock${lock_why:+ ($lock_why)}; $m is not added to $_GROUP_NAME"
            ;;
    esac
    if same=$(_group_member_as "$m"); then
        _cs_unlock "$lock"
        [ "$same" = "$m" ] || as=", as $same"
        error "cs -group add: $m is already a member of $_GROUP_NAME$as; to change its consent, remove it with /group remove $same and add it again"
    fi
    local conflict
    if ! conflict=$(_group_member_conflict "$m"); then
        _cs_unlock "$lock"
        error "cs -group add: $m $conflict"
    fi
    if [ "$unattended" = yes ]; then
        mkdir -p -- "${run_file%/*}" || { _cs_unlock "$lock"; error "cs -group add: cannot make ${run_file%/*}"; }
        action=add
    fi
    _group_rewrite "$action" "$run_file" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $run_file"; }
    # An add starts with no control (_group_control), whatever line a missed delete left.
    _group_rewrite rm "$SESSIONS_ROOT/.groups/control/$_GROUP_NAME" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $SESSIONS_ROOT/.groups/control/$_GROUP_NAME"; }
    if [ "$consent" = yes ]; then
        _group_rewrite add "$consent_file" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $consent_file"; }
    else
        _group_rewrite rm "$consent_file" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $consent_file"; }
    fi
    _group_rewrite add "$roster" "$m" || { _cs_unlock "$lock"; error "cs -group add: cannot write $roster"; }
    _cs_unlock "$lock"
    _group_added "$m" "$consent"
}

_group_added() {
    info "$_GROUP_NAME: added $1 (consent to be spawned with a job: $2). It is attached at $_GROUP_NAME's next start."
}

# True when the job whose folder is <job dir> is closed: its outcome is a
# file, as job-close writes it. Anything else there (a folder, a link to
# none) leaves the job open, to every reader alike.
_job_closed() {  # job dir
    [ -f "$1/outcome" ]
}

# The jobs of the group whose folder is <group dir> that have a record and
# no outcome, one "<id>\037<member>" line each, in name order.
_group_open_jobs() {  # group dir
    local d
    for d in "$1/.cs/local/jobs"/*; do
        [ -d "$d" ] && ! _job_closed "$d" || continue
        _job_record "$1" "${d##*/}" || continue
        printf '%s\037%s\n' "${d##*/}" "$_JOB_MEMBER"
    done
}

# The group that cs -rm takes with the sessions-root entry <name>: prints
# the folder's one name (_session_entry_name), which its jobs' claims and
# its consent file use. rc 1 when <name> is a link to a folder another
# entry is: that entry, and the group, stay. rc 2 when only links reach the
# folder, so it has no one name.
_group_removed_by() {  # name
    local one
    one=$(_session_entry_name "$1") || return 2
    [ "$one" = "$(_on_disk_session_name "$1")" ] || return 1
    printf '%s\n' "$one"
}

# Refuses cs -rm of the entry <name> while the group it takes has jobs with
# no outcome (architecture 5.8), naming each; cs -rm --force closes them
# instead (_group_abandon_jobs). Called directly.
_refuse_group_with_open_jobs() {  # name
    local jobs line group rc=0 listed=""
    jobs=$(_group_open_jobs "$SESSIONS_ROOT/$1")
    [ -n "$jobs" ] || return 0
    group=$(_group_removed_by "$1") || rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        *) error "cs -rm: $(_group_link_only_why_open "$1")" ;;
    esac
    while IFS= read -r line; do
        listed="${listed:+$listed, }$group/${line%%$'\037'*} (${line#*$'\037'})"
    done <<< "$jobs"
    error "cs -rm: $1 has jobs with no outcome: $listed; close each with /job close <id> in $1, or add --force to close each as abandoned"
}

# Closes as abandoned each job with no outcome of the group cs -rm --force
# takes with the entry <name> (_job_close, which releases its claim), before
# the group goes. Called directly: a close that fails stops the removal.
_group_abandon_jobs() {  # name
    local jobs line group rc=0
    jobs=$(_group_open_jobs "$SESSIONS_ROOT/$1")
    [ -n "$jobs" ] || return 0
    group=$(_group_removed_by "$1") || rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        *) error "cs -rm: $(_group_link_only_why_open "$1")" ;;
    esac
    while IFS= read -r line; do
        local id="${line%%$'\037'*}" pointer
        if _job_record "$SESSIONS_ROOT/$group" "$id" && [ "$_JOB_ROUTE" = unattended ]; then
            pointer="$SESSIONS_ROOT/$_JOB_MEMBER@$_JOB_TASK/.cs/local/spawned-by"
            if [ -f "$pointer" ] && [ ! -L "$pointer" ] && [ "$(cat "$pointer")" = "$group" ]; then
                cs_write_atomic "$pointer" printf '%s\n' "$_JOB_MEMBER" || error "cs -rm: cannot redirect $pointer"
            fi
        fi
        _job_close "$group" "$id" abandoned
    done <<< "$jobs"
}

# The jobs of the group whose folder is <group dir> that a live claim names
# (_claims_naming), one "<group>\037<id>\037<member>" line each, as the claim
# spells them, in the order of their ids. Beside the jobs with no outcome,
# that is a fenced job closed while its member's claude ran, a close killed
# before its release, and a job whose record cs cannot read. The claims are
# read only when the group has a job folder. rc 2, printing what cs cannot
# read, as _claims_naming.
_group_held_jobs() {  # group dir
    local d claims group id member jobs=""
    for d in "$1/.cs/local/jobs"/*; do
        [ ! -d "$d" ] || jobs=yes
    done
    [ -n "$jobs" ] || return 0
    claims=$(_claims_naming group "$1") || { printf '%s\n' "$claims"; return 2; }
    while IFS=$'\037' read -r group id member _; do
        [ -z "$id" ] || printf '%s\037%s\037%s\n' "$group" "$id" "$member"
    done <<< "$claims" | env LC_ALL=C sort -u
}

# Settles the claims that name jobs of the group cs -rm takes with the entry
# <name> (_group_held_jobs), its jobs with no outcome aside, which
# _refuse_group_with_open_jobs and _group_abandon_jobs settle first: once the
# group is no session, such a claim holds nothing, while its member's claude
# may still write under it. Claims or a job record cs cannot read refuse the
# removal in every mode, and "check" looks for nothing else, so cs -rm
# --force refuses over them before it closes a job. "refuse" names each job
# that holds a checkout; "release" finishes the release of each
# (_job_close). Called directly: a release that is refused stops the removal.
# The picker's delete, which offers no force, refuses the same
# (unreleased_jobs_refusal in tui/src/session.rs).
_settle_group_held_jobs() {  # name, check|refuse|release
    local held group id member record rc=0 removed=0 listed=""
    held=$(_group_held_jobs "$SESSIONS_ROOT/$1") || rc=$?
    [ "$rc" != 0 ] || [ -n "$held" ] || return 0
    _group_removed_by "$1" > /dev/null || removed=$?
    [ "$removed" != 1 ] || return 0
    [ "$rc" = 0 ] \
        || error "cs -rm: cs cannot read the claims ($held), so it cannot tell whether a job of $1 still holds a checkout; nothing was removed; repair that claim by hand, or delete it once no job uses it, then remove $1"
    while IFS=$'\037' read -r group id member; do
        record="$SESSIONS_ROOT/$1/.cs/local/jobs/$id"
        _job_record "$SESSIONS_ROOT/$1" "$id" \
            || error "cs -rm: job $group/$id ($member) still holds a checkout, and cs cannot read its record $record/job; nothing was removed; repair that record and close the job, or remove $record by hand once no claude works for it"
        listed="${listed:+$listed, }$group/$id ($member)"
    done <<< "$held"
    [ "$2" != check ] || return 0
    [ "$removed" = 0 ] \
        || error "cs -rm: $(_session_link_only_why "$1"); its jobs still hold a checkout: $listed; put the folder back under the sessions root, then close each again with /job close <id>"
    [ "$2" = release ] \
        || error "cs -rm: $1 has jobs that still hold a checkout: $listed; end each member's session, then close each again with /job close <id> in $1, or add --force"
    while IFS=$'\037' read -r group id member; do
        _job_close "$group" "$id" abandoned
    done <<< "$held"
}

# Removes the member lists of group <group> once cs -rm removed it, so a
# session given its name later is spawned by no member's word and given no
# member's control, and its launch folder, so that session's claude starts
# under no settings or nonce written for this one.
_group_forget() {  # group
    local list
    [ -n "$1" ] || error "cs -rm: _group_forget was given no group name"
    for list in "${_GROUP_MEMBER_LISTS[@]}"; do
        rm -f -- "$SESSIONS_ROOT/.groups/$list/$1" \
            || error "cs -rm removed $1, but not its member list $SESSIONS_ROOT/.groups/$list/$1; delete it by hand"
    done
    rm -rf -- "$SESSIONS_ROOT/.groups/launch/$1" \
        || error "cs -rm removed $1, but not its launch folder $SESSIONS_ROOT/.groups/launch/$1; delete it by hand"
}

# Takes the line <name> out of every group's member lists once cs -rm
# removed the session <name>, a folder or a link, so a session given the
# name later is spawned by no group on that word nor given its control:
# it walks every folder _GROUP_MEMBER_LISTS names. Each roster keeps the name, and shows the member as not attached. Only a
# file that holds the line is rewritten, under its group's roster.lock,
# which /group add and /group remove hold to write it (no lock when the
# group has no folder for one). Called directly, with no lock held: each
# folder or file cs cannot read, and each file it cannot lock or rewrite,
# is named on a line of its own, and rc is 1 when there was one.
_group_forget_member() {  # name
    local list dir file found lock lock_rc why rc=0 but="cs -rm removed $1, but"
    for list in "${_GROUP_MEMBER_LISTS[@]}"; do
        dir="$SESSIONS_ROOT/.groups/$list"
        [ -e "$dir" ] || continue
        if [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
            warn "$but cs cannot list $dir, whose files may hold $1's consent; delete the line $1 from each by hand"
            rc=1
            continue
        fi
        for file in "$dir"/*; do
            [ -f "$file" ] || continue
            found=0
            env LC_ALL=C grep -Fxq -- "$1" "$file" 2> /dev/null || found=$?
            case "$found" in
                0) ;;
                1) continue ;;
                *)
                    warn "$but cs cannot read $file, which may hold $1's consent; delete the line $1 from it by hand"
                    rc=1
                    continue
                    ;;
            esac
            lock="$SESSIONS_ROOT/${file##*/}/.cs/local/group/roster.lock"
            lock_rc=0
            [ ! -d "${lock%/*}" ] || _cs_lock "$lock" 10 || lock_rc=$?
            case "$lock_rc" in
                0) ;;
                1)
                    warn "$but another cs -group holds $lock, so $file still holds $1's consent; delete the line $1 from it by hand"
                    rc=1
                    continue
                    ;;
                *)
                    why=$(_cs_lock_open_error "$lock")
                    warn "$but cs cannot take $lock${why:+ ($why)}, so $file still holds $1's consent; delete the line $1 from it by hand"
                    rc=1
                    continue
                    ;;
            esac
            if ! _group_rewrite rm "$file" "$1"; then
                warn "$but cs cannot rewrite $file, so it still holds $1's consent; delete the line $1 from it by hand"
                rc=1
            fi
            _cs_unlock "$lock"
        done
    done
    return "$rc"
}

# The id of a job of the current group for <member> with no outcome, the
# first in name order; rc 1 when there is none.
_group_open_job_for() {  # member
    local jobs line
    jobs=$(_group_open_jobs "$_GROUP_DIR")
    while IFS= read -r line; do
        [ -n "$line" ] && [ "${line#*$'\037'}" = "$1" ] || continue
        printf '%s\n' "${line%%$'\037'*}"
        return 0
    done <<< "$jobs"
    return 1
}

_group_rm() {  # member
    local m="${1:-}" roster consent_file lock open lock_rc=0 lock_why
    [ $# -eq 1 ] && [ -n "$m" ] || error "Usage: cs -group rm <member>"
    if [ -n "${_GROUP_SUBMIT:-}" ]; then _group_submit rm "$m"; return; fi
    roster="$_GROUP_DIR/.cs/local/group/members"
    consent_file="$SESSIONS_ROOT/.groups/consent/$_GROUP_NAME"
    lock="$_GROUP_DIR/.cs/local/group/roster.lock"
    [ -d "$_GROUP_DIR/.cs/local/group" ] || error "cs -group rm: $m is not a member of $_GROUP_NAME"
    _cs_lock "$lock" 10 || lock_rc=$?
    case "$lock_rc" in
        0) ;;
        1) error "cs -group rm: another cs -group holds $lock; try again" ;;
        *)
            lock_why=$(_cs_lock_open_error "$lock")
            error "cs -group rm: cs cannot take $lock${lock_why:+ ($lock_why)}; $m stays a member of $_GROUP_NAME"
            ;;
    esac
    if ! _group_has_member "$m"; then
        _cs_unlock "$lock"
        error "cs -group rm: $m is not a member of $_GROUP_NAME"
    fi
    if open=$(_group_open_job_for "$m"); then
        _cs_unlock "$lock"
        error "cs -group rm: job $_GROUP_NAME/$open for $m is open; close it with /job close $open first"
    fi
    local run_file="$SESSIONS_ROOT/.groups/consent-unattended/$_GROUP_NAME"
    _group_rewrite rm "$run_file" "$m" || { _cs_unlock "$lock"; error "cs -group rm: cannot write $run_file"; }
    _group_rewrite rm "$SESSIONS_ROOT/.groups/control/$_GROUP_NAME" "$m" || { _cs_unlock "$lock"; error "cs -group rm: cannot write $SESSIONS_ROOT/.groups/control/$_GROUP_NAME"; }
    _group_rewrite rm "$roster" "$m" || { _cs_unlock "$lock"; error "cs -group rm: cannot write $roster"; }
    _group_rewrite rm "$consent_file" "$m" || { _cs_unlock "$lock"; error "cs -group rm: cannot write $consent_file"; }
    _cs_unlock "$lock"
    _group_removed "$m"
}

_group_removed() {
    info "$_GROUP_NAME: removed $1. A claude of $_GROUP_NAME that runs keeps its folder until its next start."
}

# The live state of member <member>, one word. A Claude Code session record
# for the name its claude is given (cs_claude_name), in <states> as
# agent_states prints them, decides first: busy, waiting or idle as the record
# says, running for any other status. Without one, running when
# cs_session_running, given <ps output>, finds the session running; else
# closed.
_group_member_state() {  # member, states, ps output
    local state
    state=$(agent_state_of "$2" "$(cs_claude_name "$1")")
    case "$state" in
        busy | waiting | idle) printf '%s\n' "$state" ;;
        ?*) printf 'running\n' ;;
        *)
            if cs_session_running "$1" "$3"; then
                printf 'running\n'
            else
                printf 'closed\n'
            fi
            ;;
    esac
}

# The session records and the machine-wide ps scan are read once for the
# whole roster, not once per member.
_group_list() {  # --porcelain
    local members m consent out states ps_out
    [ $# -eq 1 ] && [ "$1" = --porcelain ] || error "Usage: cs -group list --porcelain"
    if [ -n "${_GROUP_SUBMIT:-}" ]; then _group_submit list; return; fi
    members=$(_group_members "$_GROUP_DIR") || return 0
    states=$(agent_states)
    ps_out=$("${CS_PS_BIN:-ps}" -wwAo args= 2>/dev/null || true)
    while IFS= read -r m; do
        consent=no
        ! _group_consents "$_GROUP_NAME" "$m" || consent=yes
        if out=$(_group_member_folder "$m"); then
            out=attached
        else
            out="not attached: $out"
        fi
        printf '%s\037%s\037%s\037%s\n' "$m" "$consent" "$out" "$(_group_member_state "$m" "$states" "$ps_out")"
    done <<< "$members"
}

# True when <id> has a job id's shape: [A-Za-z0-9._-], 1 to 40 characters,
# not . or .. (a folder name under jobs/).
_job_id_ok() {  # id
    case "$1" in
        '' | . | .. | *[!A-Za-z0-9._-]*) return 1 ;;
    esac
    [ "${#1}" -le 40 ]
}

# The one reader of a job record, <group dir>/.cs/local/jobs/<id>/job. Sets
# _JOB_MEMBER, _JOB_MODE, _JOB_SELF, _JOB_CREATED and _JOB_WRITES (an array,
# empty for a read job). rc 1 when the record is missing or a line it must
# hold is missing or malformed. Called directly; prints nothing.
_job_record() {  # group dir, id
    local file="$1/.cs/local/jobs/$2/job" line
    _JOB_MEMBER="" _JOB_MODE="" _JOB_SELF="" _JOB_CREATED="" _JOB_FENCED=no _JOB_ROUTE="" _JOB_TASK=""
    _JOB_WRITES=()
    _job_id_ok "$2" && [ -f "$file" ] && [ ! -L "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "member: "?*) _JOB_MEMBER="${line#member: }" ;;
            "mode: "?*) _JOB_MODE="${line#mode: }" ;;
            "route: "*) _JOB_ROUTE="${line#route: }" ;;
            "task: "*) _JOB_TASK="${line#task: }" ;;
            "fenced: yes") _JOB_FENCED=yes ;;
            "self: "?*) _JOB_SELF="${line#self: }" ;;
            "write: "?*) _JOB_WRITES+=("${line#write: }") ;;
            "created: "?*) _JOB_CREATED="${line#created: }" ;;
        esac
    done < "$file"
    [ -n "$_JOB_MEMBER" ] && [ -n "$_JOB_CREATED" ] || return 1
    if [ -n "$_JOB_ROUTE$_JOB_TASK" ]; then
        [ "$_JOB_ROUTE/$_JOB_MODE/$_JOB_SELF/$_JOB_FENCED" = unattended/read/no/no ] &&
            _feature_name_ok "$_JOB_TASK" && _feature_name_ok "$_JOB_MEMBER" || return 1
    fi
    case "$_JOB_MODE/$_JOB_SELF" in
        write/yes | write/no) [ ${#_JOB_WRITES[@]} -gt 0 ] ;;
        read/yes | read/no) [ ${#_JOB_WRITES[@]} -eq 0 ] ;;
        *) return 1 ;;
    esac
}

# Why <path> cannot be a write-set path, on stdout; nothing, rc 0, when it
# can: relative, no line break, no . or .. or empty component (one trailing
# slash marks a folder), so it is spelled as git lists paths and
# _commit_paths_in_set can match it, and no component that is .cs in any
# letter case. "." alone is the whole checkout.
_job_write_path_why() {  # path
    case "$1" in
        .) return 0 ;;
        '') printf 'an empty path is no write-set path\n'; return 1 ;;
        *$'\n'*) printf 'a write-set path holds no line break\n'; return 1 ;;
        /* | .. | ../* | */.. | */../*) printf '%s leaves the member'"'"'s checkout; a write-set path is relative, with no .. component\n' "$1"; return 1 ;;
    esac
    case "/${1%/}/" in
        */./* | *//*) printf '%s has a . or an empty component; write a write-set path from the checkout'"'"'s top without one (the whole checkout is .)\n' "$1"; return 1 ;;
        */.[cC][sS]/*) printf '%s lies under .cs, the session'"'"'s own records, which a job never commits\n' "$1"; return 1 ;;
    esac
}

# The state of job <id> of the group in <group dir>, derived, never stored:
# closed when its outcome is a file (_job_closed); taken when the claim that names this job
# holds taken; sent when sent has a line; else new. rc 1 when the job record
# is broken; rc 2, printing the path cs cannot read, when the claims cannot
# be read, as the state is then unknown.
_job_state() {  # group dir, id
    local dir="$1/.cs/local/jobs/$2" claim rc=0
    ! _job_closed "$dir" || { printf 'closed\n'; return 0; }
    _job_record "$1" "$2" || return 1
    if [ "$_JOB_ROUTE" = unattended ]; then
        cs_run_state "$_JOB_MEMBER@$_JOB_TASK"
        if [ -n "$CS_RUN_STATE" ]; then printf 'taken\n'
        elif [ -s "$dir/sent" ]; then printf 'sent\n'
        else printf 'new\n'; fi
        return
    fi
    claim=$(_claim_naming_job "${1##*/}" "$2") || rc=$?
    if [ "$rc" = 2 ]; then
        printf '%s\n' "$claim"
        return 2
    fi
    if [ "$rc" = 0 ] && _job_claims_taken "$claim"; then
        printf 'taken\n'
    elif [ -s "$dir/sent" ]; then
        printf 'sent\n'
    else
        printf 'new\n'
    fi
}

# True when one of the claim folders <claims> lists, one per line, holds
# taken.
_job_claims_taken() {  # claim folders
    local d
    while IFS= read -r d; do
        [ -z "$d" ] || ! _claim_has "$d" taken || return 0
    done <<< "$1"
    return 1
}

# The outcome line of the job in <job dir>'s outcome file, "?" when it has
# none.
_job_outcome_of() {  # job dir
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "outcome: "?*) printf '%s\n' "${line#outcome: }"; return 0 ;;
        esac
    done < "$1/outcome"
    printf '?\n'
}

# The route of a job's last send: the second field of the last line of sent,
# "self" for a coordinator edit job, "-" for none.
_job_last_route() {  # group dir, id
    local line="" last=""
    if [ "$_JOB_SELF" = yes ]; then
        printf 'self\n'
        return 0
    fi
    if [ -f "$1/.cs/local/jobs/$2/sent" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            [ -z "$line" ] || last="$line"
        done < "$1/.cs/local/jobs/$2/sent"
    fi
    last="${last#*$'\t'}"
    last="${last%%$'\t'*}"
    printf '%s\n' "${last:--}"
}

# The rows are printed once every job's state is known, so a refusal
# prints none.
_job_list() {  # --porcelain
    local d id state route outcome rc rows=""
    [ $# -eq 1 ] && [ "$1" = --porcelain ] || error "Usage: cs -group jobs --porcelain"
    for d in "$_GROUP_DIR/.cs/local/jobs"/*; do
        [ -d "$d" ] || continue
        id="${d##*/}"
        if ! _job_record "$_GROUP_DIR" "$id"; then
            rows="$rows$(printf '%s\037-\037broken\037-\037-' "$id")"$'\n'
            continue
        fi
        rc=0
        state=$(_job_state "$_GROUP_DIR" "$id") || rc=$?
        case "$rc" in
            0) ;;
            2) error "cs -group jobs: cs cannot read the claims, as $(_claim_walk_problem "$state") cannot be read, so the state of job $id is unknown" ;;
            *) state=broken ;;
        esac
        route=$(_job_last_route "$_GROUP_DIR" "$id")
        outcome=-
        ! _job_closed "$d" || outcome=$(_job_outcome_of "$d")
        rows="$rows$(printf '%s\037%s\037%s\037%s\037%s' "$id" "$_JOB_MEMBER" "$state" "$route" "$outcome")"$'\n'
    done
    printf '%s' "$rows"
}

# The job file's text for a new job.
_job_text() {  # member, mode, self, created, fenced, route, task, write-set path...
    local w
    printf 'member: %s\nmode: %s\nself: %s\n' "$1" "$2" "$3"
    local created="$4"
    if [ "$5" = yes ]; then printf 'fenced: yes\n'; fi
    if [ "$6" = unattended ]; then printf 'route: unattended\ntask: %s\n' "$7"; fi
    shift 7
    for w in "$@"; do
        printf 'write: %s\n' "$w"
    done
    printf 'created: %s\n' "$created"
}

_job_new() {
    local route="" task="" explicit_mode=no has_task=no _JOB_SHARED_WITH=""
    local fenced=no member="" mode="" self=no brief="" folder why top rel id jobdir now w rec key lock lock_rc=0 lock_why
    local -a writes=()
    local usage="Usage: cs -group job-new --member <m> --mode write|read (--write <path>)... [--self] [--fenced] --brief <file>"
    while [ $# -gt 0 ]; do
        case "$1" in
            --unattended) route=unattended; shift ;;
            --member | --mode | --write | --brief | --task)
                [ $# -ge 2 ] || error "$usage"
                case "$1" in
                    --member) member="$2" ;;
                    --mode) mode="$2"; explicit_mode=yes ;;
                    --task) task="$2"; has_task=yes ;;
                    --write) writes+=("$2") ;;
                    --brief) brief="$2" ;;
                esac
                shift 2
                ;;
            --fenced) fenced=yes; shift ;;
            --self) self=yes; shift ;;
            *) error "$usage" ;;
        esac
    done
    if [ "$route" = unattended ]; then
        usage="Usage: cs -group job-new --unattended --member <m> --task <t> --brief <file>"
        [ "$explicit_mode/$self/$fenced/${#writes[@]}" = no/no/no/0 ] && [ -n "$task" ] || error "$usage"
        mode="read"
        cs_split_worktree_name "$member@$task"
        [ "$(uname -s)" = Darwin ] || error "cs -group job-new: unattended jobs require macOS (platform $(uname -s))"
        [ -f "$brief" ] && [ -r "$brief" ] || error "cs -group job-new: cannot read the brief $brief"
        _require_unattended_brief "$brief" "$member@$task"
    elif [ "$has_task" = yes ]; then
        error "$usage"
    fi
    [ -n "$member" ] && [ -n "$brief" ] || error "$usage"
    case "$mode" in
        write | read) ;;
        *) error "$usage" ;;
    esac
    if [ -n "${_GROUP_SUBMIT:-}" ]; then
        [ -f "$brief" ] && [ -r "$brief" ] || error "cs -group job-new: cannot read the brief $brief"
        [ "$mode" != read ] || [ ${#writes[@]} = 0 ] || error "cs -group job-new: a read job has no write set; drop --write"
        for w in ${writes[@]+"${writes[@]}"}; do
            why=$(_job_write_path_why "$w") || error "cs -group job-new: $why"
        done
        if [ "$route" = unattended ]; then
            _group_submit job-new-unattended "$task" "$brief" "$member" read no no
            return
        fi
        _group_submit job-new "$brief" "$member" "$mode" "$self" "$fenced" ${writes[@]+"${writes[@]}"}
        return
    fi
    _group_has_member "$member" || error "cs -group job-new: $member is not a member of $_GROUP_NAME"
    folder=$(_group_member_folder "$member") || error "cs -group job-new: $member cannot take a job: $folder"
    [ -f "$brief" ] && [ -r "$brief" ] || error "cs -group job-new: cannot read the brief $brief"
    if [ "$route" = unattended ]; then
        top=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; git -C "$folder" rev-parse --show-toplevel 2>/dev/null) &&
            [ "$folder" -ef "$top" ] || error "cs -group job-new: $member is a subfolder member; an unattended job needs a whole-repository member"
    fi
    if [ "$mode" = read ]; then
        [ ${#writes[@]} -eq 0 ] || error "cs -group job-new: a read job has no write set; drop --write"
    else
        for w in ${writes[@]+"${writes[@]}"}; do
            why=$(_job_write_path_why "$w") || error "cs -group job-new: $why"
        done
        top=$( (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$folder" && git rev-parse --show-toplevel) 2>/dev/null ) \
            && [ -n "$top" ] && top=$(cd -P -- "$top" 2>/dev/null && pwd -P) \
            || error "cs -group job-new: $member is not in a git checkout; a write job needs one"
        ( unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR; cd -- "$top" && git rev-parse --verify -q HEAD ) > /dev/null 2>&1 \
            || error "cs -group job-new: $member's checkout $top has no commit yet; a write job needs one"
        if [ ${#writes[@]} -eq 0 ]; then
            if [ "$folder" -ef "$top" ]; then
                writes=(.)
            else
                rel="${folder#"$top"/}"
                [ "$rel" != "$folder" ] \
                    || error "cs -group job-new: cs cannot tell where $member's folder lies in its checkout $top; name the write set with --write"
                writes=("$rel/")
            fi
        fi
        # The helper never sees a path cs_checkout_status drops (a sessions
        # root inside the checkout puts cs's records in it), so it could
        # never commit one, nor one that reaches such a record through a
        # link or by another letter case, as git lists neither.
        for w in "${writes[@]}"; do
            ! _cs_path_in_root_record "$top" "$w" \
                || error "cs -group job-new: $w lies in a record cs keeps under the sessions root ($SESSIONS_ROOT), which a job never commits"
        done
    fi
    if [ "$fenced" = yes ]; then
        [ "$mode" = write ] || error "cs -group job-new: a fenced job needs write mode"
        for w in "${writes[@]}"; do
            [ "$w" != . ] || error "cs -group job-new: a fenced job cannot reserve the whole checkout (.)"
        done
        [ "$(_fence_platform)" = darwin ] || error "cs -group job-new: fenced jobs require working sandbox-exec on macOS (platform $(uname -s))"
        [ "$self" = no ] || error "cs -group job-new: fenced self jobs need a dedicated launch and are disabled"
        rec=$(cs_checkout_key "$folder") || error "cannot identify the checkout of $member"
        key="${rec%%$'\037'*}"
        _claim_fenced_repo "$key" "$top" "$member" || exit 1
        rec=$(cs_checkout_claims "$folder") || { [ "$?" != 2 ] || error "cannot read claims on $top$(_claim_fenced_detail "$rec")"; }
        _claim_check_sessions "$top" "$_GROUP_NAME" "$rec"
    fi
    if [ "$self" = yes ]; then
        _job_refuse_writer "$member" "$folder"
    fi

    now=$(date +%s)
    id="${_GROUP_GIVEN_JOB:-$now-$$-$RANDOM}"
    _job_id_ok "$id" || error "cs -group job-new: cs made a job id of the wrong shape: $id"
    if [ "$fenced" = yes ]; then
        # What would refuse the job's claude refuses the job here, while
        # there is nothing to undo.
        why=$(_fence_policy "$member" "$folder" "$key/fenced/$_GROUP_NAME@$id" "$top" "$(printf '%s\n' "${writes[@]}")") \
            || error "$why"
    fi
    jobdir="$_GROUP_DIR/.cs/local/jobs/$id"
    # The roster lock, held from the membership check to the job record, as
    # cs -group rm holds it from its open-job check to the roster: a removal
    # either sees this job and refuses, or goes first and this check refuses.
    lock="$_GROUP_DIR/.cs/local/group/roster.lock"
    _cs_lock "$lock" 10 || lock_rc=$?
    case "$lock_rc" in
        0) ;;
        1) error "cs -group job-new: another cs -group holds $lock; try again" ;;
        *)
            lock_why=$(_cs_lock_open_error "$lock")
            error "cs -group job-new: cs cannot take $lock${lock_why:+ ($lock_why)}; no job made"
            ;;
    esac
    if ! _group_has_member "$member"; then
        _cs_unlock "$lock"
        error "cs -group job-new: $member is not a member of $_GROUP_NAME"
    fi
    if ! cs_mkdir_inside "$jobdir"; then
        _cs_unlock "$lock"
        error "cs -group job-new: cannot make $jobdir"
    fi
    if ! ( set -C; _job_text "$member" "$mode" "$self" "$now" "$fenced" "$route" "$task" ${writes[@]+"${writes[@]}"} > "$jobdir/job" ) 2>/dev/null; then
        _cs_unlock "$lock"
        error "cs -group job-new: $jobdir/job exists or cannot be written; no job made"
    fi
    _cs_unlock "$lock"
    if ! cs_write_atomic "$jobdir/brief.md" cat -- "$brief"; then
        _job_unmake "$jobdir"
        error "cs -group job-new: cannot write $jobdir/brief.md; no job made"
    fi
    if [ "$self" = yes ]; then
        rec=$(cs_checkout_key "$folder") || { _job_unmake "$jobdir"; error "cs -group job-new: cs cannot read the checkout of $folder; no job made"; }
        key="${rec%%$'\037'*}"
        top="${rec#*$'\037'}"
        if ! ( _claim_publish "$key" "$top" "$_GROUP_NAME" "$id" "$member" ); then
            _job_unmake "$jobdir"
            error "cs -group job-new: no job made"
        fi
        if ! ( _job_check_takeable "$_GROUP_NAME" "$id" "$member" \
               && _claim_take "$key" "$_GROUP_NAME" "$id" self "$_GROUP_NAME" \
               && _claim_snapshot "$key" "$top" ); then
            ( _claim_release "$key" "$_GROUP_NAME" "$id" ) || true
            _job_unmake "$jobdir"
            error "cs -group job-new: no job made"
        fi
        # A job beside the member's own session (_job_refuse_writer) marks
        # its claim shared, so the helper wants --accept-shared and the close
        # is done-unverified. The notice goes to stderr: stdout is the id.
        if [ -n "$_JOB_SHARED_WITH" ]; then
            if ! _claim_mark_shared "$key" "$_JOB_SHARED_WITH"; then
                ( _claim_release "$key" "$_GROUP_NAME" "$id" ) || true
                _job_unmake "$jobdir"
                error "cs -group job-new: cs cannot record in $(_claim_dir "$key")/shared that $member shares its checkout; no job made"
            fi
            printf '%s\n' "job $id shares $member's checkout with $member's open session: commits need --accept-shared and the job closes as done-unverified. Tell $member which paths the job writes: cs -msg $member -k text \"...\"" >&2
        fi
    fi
    printf '%s\n' "$id"
}

# Record the generation before staging the seed. A token from an older
# publication cannot take a later reservation of the same job.
_job_spawn_generation() {  # job dir, token
    local route generation token last=""
    [ -n "$2" ] && [ -f "$1/sent" ] || return 1
    while IFS=$'\t' read -r _ route generation token; do
        [ "$route" = spawn ] || continue
        last=""
        if [ "$token" = "$2" ]; then last="$generation"; fi
    done < "$1/sent"
    [ -n "$last" ] || return 1
    printf '%s\n' "$last"
}

_job_publish_fenced() (  # key, top, group, id, member, writes...
    # The subshell EXIT trap must outlive the function locals on Bash 3.2.
    _job_grants_file=$(mktemp "${TMPDIR:-/tmp}/cs-grants.XXXXXX") || error "cannot stage writes for $3/$4"
    trap 'rm -f -- "${_job_grants_file:?}"' EXIT
    printf '%s\0' "${@:6}" > "$_job_grants_file" || error "cannot stage writes for $3/$4"
    _claim_publish "$1" "$2" "$3" "$4" "$5" --fenced "$_job_grants_file"
)

# Sends job <id> to its member (architecture 4.6). The member's checkout
# with no writer, or held only by this job's claim with no session running
# behind it, and the member's yes to being spawned with a job: spawn.
# Otherwise mail (_job_send_mail). A spawn publishes the job's claim,
# records the attempt in sent with the token it drew for the spawn, then
# runs cs -spawn --job in the group's own name with that token; a spawn
# that fails releases the claim this call published while nobody has taken
# it, and its line in sent stays, as the attempt it was. A job taken or
# closed is refused. A send again of a job nobody has taken first takes back the seed
# its last spawn staged that no open has read (matched by the token in
# sent), a failed spawn's included, then sends again; a claim the job
# already holds stays.
_job_send() {  # id
    local id="${1:-}" jobdir state rc=0 folder writer wrc=0 spawn="" held="" rec key top token
    [ $# -eq 1 ] && _job_id_ok "$id" || error "Usage: cs -group job-send <id>"
    if [ -n "${_GROUP_SUBMIT:-}${_GROUP_STEPS:-}" ] && _job_record "$_GROUP_DIR" "$id" && [ "$_JOB_ROUTE" = unattended ]; then
        _request_error "$_GROUP_NAME" "job-send needs your approval; type: !cs -group job-send $id"
        return 1
    fi
    if [ -n "${_GROUP_SUBMIT:-}" ]; then _group_submit job-send "$id"; return; fi
    _job_record "$_GROUP_DIR" "$id" || error "cs -group job-send: $_GROUP_NAME has no job $id"
    jobdir="$_GROUP_DIR/.cs/local/jobs/$id"
    state=$(_job_state "$_GROUP_DIR" "$id") || rc=$?
    case "$rc" in
        0) ;;
        2) error "cs -group job-send: cs cannot read the claims, as $(_claim_walk_problem "$state" walk), so the state of job $id is unknown" ;;
        *) error "cs -group job-send: the record of job $id is broken" ;;
    esac
    case "$state" in
        closed) error "cs -group job-send: job $_GROUP_NAME/$id is closed" ;;
        taken) error "cs -group job-send: job $_GROUP_NAME/$id is taken; a job is sent until one session takes it" ;;
    esac
    _group_has_member "$_JOB_MEMBER" || error "cs -group job-send: $_JOB_MEMBER is not a member of $_GROUP_NAME"
    folder=$(_group_member_folder "$_JOB_MEMBER") || error "cs -group job-send: $_JOB_MEMBER cannot take a job: $folder"
    if [ "$_JOB_ROUTE" = unattended ]; then
        _job_run_send "$id" "$jobdir" "$folder"
        return
    fi
    if [ "$_JOB_FENCED" = yes ]; then
        _claim_check_incomplete "$_JOB_MEMBER"
    fi
    # Codex takes no mail and has no fence, and a claude spawned beside it would
    # be refused, so a member open in Codex alone gets no job.
    cs_claude_running "$_JOB_MEMBER" || ! cs_session_running "$_JOB_MEMBER" \
        || error "cs -group job-send: $_JOB_MEMBER is open in Codex alone, which takes no job. Open it in Claude Code beside it (cs $_JOB_MEMBER), or close Codex there; job $id is not sent"
    _job_send_take_back_seed "$jobdir" "$_JOB_MEMBER"
    writer=$(cs_checkout_writer "$folder" "$_GROUP_NAME") || wrc=$?
    local generation="" dir route=spawn
    if [ "$_JOB_FENCED" = yes ]; then
        local sessions session
        [ "$wrc" != 2 ] || error "cs -group job-send: cs could not tell who writes in $folder$(_claim_fenced_detail "$writer"); job $id is not sent"
        sessions=$(cs_checkout_sessions "$folder") || error "cannot list running sessions in $folder"
        while IFS= read -r session; do
            [ -n "$session" ] && [ "$SESSIONS_ROOT/$session" -ef "$folder" ] || continue
            _job_send_mail "$jobdir" "$id"
            return 0
        done <<< "$sessions"
        _group_consents "$_GROUP_NAME" "$_JOB_MEMBER" || error "cs -group job-send: $_JOB_MEMBER has not consented to spawn for fenced job $_GROUP_NAME/$id. In $_GROUP_NAME, close all open jobs for $_JOB_MEMBER, including this one (cs -group job-close $id), then cs -group rm $_JOB_MEMBER. Run cs -group add $_JOB_MEMBER --consent yes and recreate this job with cs -group job-new."
        if _claim_select "$writer" fenced "$_GROUP_NAME" "$id" >/dev/null; then held=1; fi
        spawn=1
    else
        [ "$wrc" != 0 ] || _claim_refuse_fenced "$_JOB_MEMBER" "$writer"
        case "$wrc:$writer" in
            1:* | 3:*) spawn=1 ;;
            0:claim$'\037'"$_GROUP_NAME"$'\037'"$id"$'\037'*)
                # The job's own claim stands in front of the session check in
                # cs_checkout_writer: a member that runs behind it gets mail.
                held=1
                cs_claude_running "$_JOB_MEMBER" || spawn=1
                ;;
            0:*) ;;
            *) error "cs -group job-send: cs could not tell who writes in $folder$(_claim_fenced_detail "$writer"); job $id is not sent" ;;
        esac
    fi
    _group_consents "$_GROUP_NAME" "$_JOB_MEMBER" || spawn=""
    if [ -z "$spawn" ]; then
        _job_send_mail "$jobdir" "$id"
        return 0
    fi
    rec=$(cs_checkout_key "$folder") || error "cs -group job-send: cs cannot read the checkout of $folder; job $id is not sent"
    key="${rec%%$'\037'*}"
    top="${rec#*$'\037'}"
    if [ "$_JOB_FENCED" = yes ]; then
        if [ -z "$held" ]; then
            _job_publish_fenced "$key" "$top" "$_GROUP_NAME" "$id" "$_JOB_MEMBER" "${_JOB_WRITES[@]}" \
                || error "cs -group job-send: job $id is not sent"
        fi
        key="$key/fenced/$_GROUP_NAME@$id"
        dir=$(_claim_dir "$key") && generation=$(_claim_generation "$dir") \
            || error "cannot verify the fenced reservation for $_GROUP_NAME/$id"
        route="$route"$'\t'"$generation"
    else
        ( _claim_publish "$key" "$top" "$_GROUP_NAME" "$id" "$_JOB_MEMBER" ) \
            || error "cs -group job-send: job $id is not sent"
    fi
    if ! token=$(_spawn_new_token); then
        _job_send_unpublish "$held" "$folder" "$key" "$id" "$generation"
        error "cs -group job-send: cs could not read 16 random bytes from /dev/urandom; job $id is not sent"
    fi
    # The attempt and its token are in sent before anything is staged, so
    # a send again finds the seed of a spawn that stopped anywhere after.
    if ! cs_append_inside "$jobdir/sent" printf '%s\t%s\t%s\n' "$(date +%s)" "$route" "$token"; then
        _job_send_unpublish "$held" "$folder" "$key" "$id" "$generation"
        error "cs -group job-send: cs cannot write $jobdir/sent; job $id is not sent"
    fi
    ( _SPAWN_GIVEN_TOKEN="$token"
           export CLAUDE_SESSION_NAME="$_GROUP_NAME"
           run_spawn "$_JOB_MEMBER" --job "$id" --brief "$jobdir/brief.md" ) || {
        rc=$?
        if [ -n "${_GROUP_STEPS:-}" ] && [ "$rc" -ge 128 ]; then exit "$rc"; fi
        _job_send_unpublish "$held" "$folder" "$key" "$id" "$generation"
        error "cs -group job-send: the spawn of $_JOB_MEMBER failed; job $id is not taken, and job-send $id sends it again"
    }
    info "$_GROUP_NAME: job $id sent to $_JOB_MEMBER by spawn."
    _job_send_address "$_JOB_MEMBER"
}

# Mails job <id> to its member as the group's task mail carrying the job
# (_MAIL_JOB_ID), its one line naming the brief, the helper and the report
# (architecture 4.3, 5.7), from the group's own folder name, and records
# the mail's id in sent. The member's user accepts it (cs -queue accept),
# which takes the job. A send that fails exits in _mail_send, before sent.
_job_send_mail() {  # job dir, id
    local body
    if [ "$_JOB_FENCED" = yes ]; then
        body="Fenced job $_GROUP_NAME/$2: close and reopen $_JOB_MEMBER to take it. Ask $_GROUP_NAME to resend after you close $_JOB_MEMBER."
    else
        body="Job $_GROUP_NAME/$2: read the brief at $1/brief.md, change only its write set, commit only with cs -commit-paths --job $_GROUP_NAME/$2, then report with cs -msg $_GROUP_NAME -k result \"$2: <what landed>\""
    fi
    _MAIL_SENT_ID=""
    _MAIL_JOB_ID="$2"
    _group_step begun mail
    CLAUDE_SESSION_NAME="$_GROUP_NAME" _mail_send "$_JOB_MEMBER" --kind task "$body"
    _group_step "done" mail "$_MAIL_SENT_ID"
    _MAIL_JOB_ID=""
    [ -n "$_MAIL_SENT_ID" ] || error "cs -group job-send: the mail to $_JOB_MEMBER named no id; job $2 is not sent"
    cs_append_inside "$1/sent" printf '%s\t%s\t%s\n' "$(date +%s)" mail "$_MAIL_SENT_ID" \
        || error "cs -group job-send: the mail $_MAIL_SENT_ID went to $_JOB_MEMBER, but cs cannot write $1/sent, so the job still shows as new"
    _job_send_address "$_JOB_MEMBER"
}

# Print the name Claude Code uses for the member so the group can point it at the mail.
_job_send_address() {  # member
    info "$1's address for SendMessage: $(cs_claude_name "$1")"
}

# The token of the last spawn attempt the sent file of the job in <job dir>
# records: line 1 of the seed that spawn staged. Nothing when sent records
# no spawn. The one reader of a spawn's token (captured).
_job_last_spawn_token() {  # job dir
    local line last=""
    [ -f "$1/sent" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            *$'\t'spawn$'\t'?*) last="${line##*$'\t'}" ;;
        esac
    done < "$1/sent"
    [ -z "$last" ] || printf '%s\n' "$last"
}

# Takes back the seed the last spawn of the job in <job dir> staged for
# <member>, matched by the token its last spawn line in sent records, when
# no open has read it yet (_spawn_take_back_seed).
_job_send_take_back_seed() {  # job dir, member
    local last
    last=$(_job_last_spawn_token "$1")
    [ -n "$last" ] || return 0
    _spawn_take_back_seed "$2" "$last" \
        || error "cs -group job-send: cannot remove the seed job-send staged for $2 before; job not sent again"
}

# Releases the claim of job <id> on the checkout <key> that job-send
# published for a send that failed, unless the job held it before the call
# (<held>) or a session took it meanwhile. A release that fails is said.
_job_send_unpublish() {  # held, folder, key, id
    local rec rc=0
    [ -z "$1" ] || return 0
    if [ -n "${5:-}" ]; then
        ( _claim_release "$3" "$_GROUP_NAME" "$4" "$5" ) \
            || printf '%s\n' "cs -group job-send: fenced reservation for $_GROUP_NAME/$4 stays" >&2
        return 0
    fi
    rec=$(cs_checkout_claims "$2") || rc=$?
    [ "$rc" = 0 ] || return 0
    rec=$(_claim_select "$rec" claim "$_GROUP_NAME" "$4") || return 0
    case "$rec" in
        claim$'\037'"$_GROUP_NAME"$'\037'"$4"$'\037'*$'\037'-$'\037'*) ;;
        *) return 0 ;;
    esac
    ( _claim_release "$3" "$_GROUP_NAME" "$4" ) \
        || printf '%s\n' "cs -group job-send: the claim job $_GROUP_NAME/$4 published on $2 stays; close the job to release it" >&2
}

# Removes what job-new made in <job dir>, by name, when it cannot finish.
_job_unmake() {  # job dir
    rm -f -- "$1/job" "$1/brief.md"
    rmdir -- "$1" 2>/dev/null || true
}

# A coordinator edit job (--self) needs nobody else writing in the member's
# checkout: a job's claim, or any running session there but the group's own,
# the member's own included. Errors naming the writer. A stale claim is let
# through here: _claim_publish refuses it with the line that says how to
# remove it (ruling 13), as it does a stale claim under another key. The
# member's own session is let through when the member gave the group
# control (_group_controls) and every session running there is the member
# or the group (-ef): cs_checkout_writer names only the first, so the whole
# list comes from cs_checkout_sessions. The job then shares the checkout
# with the member, and _JOB_SHARED_WITH, a local of _job_new, names it.
_job_refuse_writer() {  # member, folder
    local rec rc=0 sessions name other="" member_runs=""
    rec=$(cs_checkout_writer "$2" "$_GROUP_NAME") || rc=$?
    [ "$rc" != 0 ] || _claim_refuse_fenced "$1" "$rec"
    case "$rc" in
        1) ;;
        0)
            case "$rec" in
                claim$'\037'*)
                    rec="${rec#claim$'\037'}"
                    error "cs -group job-new: $1's checkout is held by job ${rec%%$'\037'*}/$(printf '%s' "$rec" | cut -d $'\037' -f 2); a coordinator edit job waits until that job is closed"
                    ;;
                session$'\037'*)
                    sessions=$(cs_checkout_sessions "$2") \
                        || error "cs -group job-new: cs could not list processes with ps, so it cannot tell who writes in $2"
                    while IFS= read -r name; do
                        [ -n "$name" ] || continue
                        if [ "$SESSIONS_ROOT/$name" -ef "$SESSIONS_ROOT/$1" ]; then
                            member_runs=yes
                        elif [ ! "$SESSIONS_ROOT/$name" -ef "$_GROUP_DIR" ]; then
                            other="$name"
                            break
                        fi
                    done <<< "$sessions"
                    [ -z "$other" ] || error "cs -group job-new: session $other runs in $1's checkout; a coordinator edit job needs it closed first"
                    # Nobody runs there any more: the job holds the checkout alone.
                    [ -n "$member_runs" ] || return 0
                    _group_controls "$_GROUP_NAME" "$1" \
                        || error "cs -group job-new: session $1 runs in $1's checkout; a coordinator edit job needs it closed first, or $1's control (type: !cs -group control $1 yes)"
                    _JOB_SHARED_WITH="$1"
                    ;;
                *) error "cs -group job-new: cs could not tell who writes in $2" ;;
            esac
            ;;
        3) ;;
        *)
            case "$rec" in
                broken$'\037'*) error "cs -group job-new: cs could not tell who writes in $2: $(_claim_walk_problem "${rec#broken$'\037'}" claim)" ;;
                ps$'\037'*) error "cs -group job-new: cs could not list processes with ps, so it cannot tell who writes in $2" ;;
            esac
            error "cs -group job-new: cs could not tell who writes in $2"
            ;;
    esac
}

# Errors unless <group> is a base session whose roster names <member>, its
# job <id> exists and names <member>, and the job has no outcome: the job a
# seed, a mail or a coordinator take names is real and open.
_job_check_takeable() {  # group, id, member
    local gdir="$SESSIONS_ROOT/$1" members m found=""
    case "$1" in
        '' | *@* | */* | . | ..) error "job $1/$2: $1 is not a group" ;;
    esac
    is_session_dir "$gdir" || error "job $1/$2: $1 is not a session"
    members=$(_group_members "$gdir") || error "job $1/$2: $1 has no members"
    while IFS= read -r m; do
        [ "$m" != "$3" ] || found=1
    done <<< "$members"
    [ -n "$found" ] || error "job $1/$2: $3 is not a member of $1"
    _job_record "$gdir" "$2" || error "job $1/$2: $1 has no such job"
    [ "$_JOB_MEMBER" = "$3" ] || error "job $1/$2 is for $_JOB_MEMBER, not $3"
    ! _job_closed "$gdir/.cs/local/jobs/$2" || error "job $1/$2 is closed"
    if [ "$_JOB_FENCED" = yes ]; then
        [ "${4:-}" != mail ] || return 3
        if [ "${4:-}" = launch ]; then
            [ "${_CS_FENCED_OPEN:-}" = "$1/$2" ] || error "fenced job $1/$2 has no matching reservation"
        else
            [ "${4:-}" = spawn ] || error "fenced job $1/$2 needs a fresh launch"
        fi
        _job_spawn_generation "$gdir/.cs/local/jobs/$2" "${5:-}" >/dev/null \
            || error "fenced job $1/$2 needs its own spawn window"
    fi
}

_job_close_verb() {  # <id> --as done|failed|abandoned
    local id="${1:-}" asked=""
    local usage="Usage: cs -group job-close <id> --as done|failed|abandoned"
    [ $# -eq 3 ] && [ "$2" = --as ] || error "$usage"
    asked="$3"
    case "$asked" in
        done | failed | abandoned) ;;
        *) error "$usage" ;;
    esac
    if [ -n "${_GROUP_SUBMIT:-}" ]; then
        _job_id_ok "$id" || error "cs -group job-close: $_GROUP_NAME has no job $id"
        _group_submit job-close "$id" "$asked"
        return
    fi
    _job_id_ok "$id" && _job_record "$_GROUP_DIR" "$id" \
        || error "cs -group job-close: $_GROUP_NAME has no job $id"
    _job_close "$_GROUP_NAME" "$id" "$asked"
}

_job_close_pending() {  # operation, group, id, claim folder
    local pending="$1" group="$2" id="$3" dir="$4"
    if [ -n "$pending" ]; then
        local token="$SESSIONS_ROOT/.checkouts/.takers/$_JOB_MEMBER" checkout
        checkout=$(sed -n 's/^path: //p' "$pending/claim")
        printf 'Fenced operation %s remains unresolved. Before the next take on %s, review HEAD in %s and run cs -commit-paths --job %s/%s --accept-head.\n' \
            "${pending##*/}" "$_JOB_MEMBER" "$checkout" "$group" "$id" >&2
        if [ -z "$dir" ] && [ -f "$token" ] && [ ! -L "$token" ] \
            && _claim_token_record "$(sed -n 3p "$pending/intent")" "$(sed -n 4p "$pending/intent")" \
                "$(sed -n 's/^member-id: //p' "$pending/claim")" | cmp -s - "$token"; then
            rm -f -- "$token" || error "cannot retire $token"
        fi
    fi
}

# Releases each claim folder <claims> lists, one per line, as the claims of
# job <group>/<id>, closed as <outcome>; errors at the first that stays, so
# the next close of the job releases the rest.
_job_close_release_all() {  # group, id, outcome, claims
    local d ref last seed
    if [ "$3" = abandoned ] && [ "$_JOB_FENCED" = yes ]; then
        seed="$SESSIONS_ROOT/.spawn/$_JOB_MEMBER.seed"
        last=$(_job_last_spawn_token "$SESSIONS_ROOT/$1/.cs/local/jobs/$2")
        if [ -n "$last" ] && [ -f "$seed" ] && [ ! -L "$seed" ] \
            && [ "$(sed -n 2p "$seed")" = "$1"$'\t'"$2" ]; then
            _spawn_take_back_seed "$_JOB_MEMBER" "$last" 2>/dev/null \
                || warn "Cannot remove $seed for $1/$2. Restore write access to its directory. Only if the seed still matches the abandoned job and its last spawn token, run rm -- $(printf '%q' "$seed")" >&2
        fi
    fi
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        ref=$(_claim_ref_of "$d") || error "invalid claim folder: $d"
        ( _claim_release "$ref" "$1" "$2" "${5:-}" ) \
            || error "job $1/$2 is closed as $3, but its claim on $_JOB_MEMBER's checkout stays; run cs -group job-close $2 again to release it"
    done <<< "$4"
}

# What stands at the helper's lock file <lock>, which _cs_lock could not
# take, read without making anything there but the lock file itself:
#   rc 0  nothing, and no file can be made there (the OS's words printed):
#         no cs -commit-paths call can hold it either
#   1     a regular file cs opens: a call holds it
#   2     something that is no regular file
#   3     a file cs cannot open (the OS's words printed): a call that
#         opened it earlier may hold it
#   4     a link, which cs follows nowhere, wherever it leads
#   5     nothing, and cs made the file now, as _cs_lock does: it cannot
#         tell why the lock was not taken
# The file is made with set -C, which makes nothing when the name exists.
_job_close_lock_state() {  # lock file
    local err
    [ ! -L "$1" ] || return 4
    if [ -e "$1" ]; then
        [ -f "$1" ] || return 2
        err=$( { : 8<>"$1"; } 2>&1 ) && return 1
        printf '%s\n' "${err##*: }"
        return 3
    fi
    err=$( { set -C; : > "$1"; } 2>&1 ) && return 5
    printf '%s\n' "${err##*: }"
    return 0
}

# Closes job <id> of <group> as <asked>, design 4.4's rules: reads the
# claim's facts and git, read only; writes outcome.dirty (the paths that
# changed after the snapshot, NUL-ended, when there are any), then outcome;
# then releases the claim. A close that dies between the two leaves an
# outcome and a claim, and the next close of that job finishes the release.
# done needs the job taken and, for a write job, a commit; a path in the
# write set that changed after the snapshot and is neither committed nor
# left refuses it, as does any changed path for a read job. done becomes
# done-unverified, with the reason, when a commit is not reachable from HEAD
# or changes a path outside the write set, when the helper left paths
# differing from their commit, when a helper call exited 5 (it could not put
# back where the work started) or left its mark with no word of how it ended
# (it was killed, or cs could not write its end), or when the checkout was
# shared. The claims
# are the ones that name the job (_claim_naming_job), wherever the member's
# folder now leads; the facts come from the one whose path still keys to
# its folder, and every one is released. When the checkout it names is
# gone or was made again, the close reads no status and refuses done. Runs in a subshell, so its
# scratch folder's trap stays its own; called directly.
_job_close() (  # group, id, asked outcome
    local group="$1" id="$2" asked="$3" gdir="$SESSIONS_ROOT/$1" jobdir dir="" rc=0 top="" ctop gone="" lock=""
    local outcome reasons="" sha p line n=0 shown why claims="" d nclaims=0
    jobdir="$gdir/.cs/local/jobs/$id"
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    _claim_guard_git
    trap '_cs_unlock "${_CS_LOCK_HELD:-}"' EXIT
    _job_record "$gdir" "$id" || error "cs -group job-close: $group has no job $id"
    if [ "$_JOB_ROUTE" = unattended ]; then
        _job_run_close "$group" "$id" "$jobdir" "$asked"
        return
    fi
    # Serialize discovery with reservation. If there is no claim yet,
    # keep the mutex through outcome so no publisher can miss the close.
    local publication_lock="" generation="" ref="" peers fact pending=""
    local -a peer_writes=()
    if [ "$_JOB_FENCED" = yes ]; then
        publication_lock=$(_claims_root) || error "cannot read claims for $group/$id"
        publication_lock="$publication_lock/.mutex.lock"
        _cs_lock "$publication_lock" 10 || error "cannot lock $publication_lock to close $group/$id"
    fi
    claims=$(_claim_naming_job "$group" "$id") || rc=$?
    case "$rc" in
        0) ;;
        1) claims="" ;;
        *) error "cs -group job-close: cs cannot read the claims, as $(_claim_walk_problem "$claims" walk); job $group/$id stays open" ;;
    esac
    # The facts come from the claim whose path still keys to its folder,
    # else the first; every claim naming the job is released.
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        nclaims=$((nclaims + 1))
        [ -n "$dir" ] || dir="$d"
        if [ "$dir" != "$d" ] && ! _claim_checkout "$dir" > /dev/null && _claim_checkout "$d" > /dev/null; then
            dir="$d"
        fi
    done <<< "$claims"
    if [ -n "$dir" ] && [ -n "$publication_lock" ]; then
        [ "$nclaims" = 1 ] && generation=$(_claim_generation "$dir") \
            && ref=$(_claim_ref_of "$dir") && [ "${ref#*/}" = "fenced/$group@$id" ] \
            || error "cannot identify one fenced generation for $group/$id"
        _cs_unlock "$publication_lock"
        publication_lock=""
    fi
    # A cs -commit-paths call holds the checkout's helper lock until its
    # commit is recorded; the close holds it from before it reads the
    # claim's facts until outcome is written, then lets it go, so the
    # release in a subshell can take the claims' mutex. A checkout that is
    # gone, or no git checkout, has no helper call to wait for.
    # Only a lock file that is not there and cannot be made is one no
    # helper call holds either, as the helper takes the same file: the
    # close goes on without it. One cs cannot open may be held.
    if [ -n "$dir" ] && ctop=$(_claim_checkout "$dir") && lock=$(_commit_paths_lock_of "$ctop"); then
        if ! _cs_lock "$lock" 10; then
            rc=0
            why=$(_job_close_lock_state "$lock") || rc=$?
            case "$rc" in
                0)
                    printf '%s\n' "cs -group job-close: cs cannot make $lock ($why), so no cs -commit-paths call holds it; the close goes on without it" >&2
                    lock=""
                    ;;
                1) error "cs -group job-close: a cs -commit-paths call holds $lock in $_JOB_MEMBER's checkout; job $group/$id stays open, try again once it ends" ;;
                2) error "cs -group job-close: $lock in $_JOB_MEMBER's checkout is no regular file, so cs cannot tell whether a cs -commit-paths call holds it; job $group/$id stays open" ;;
                3) error "cs -group job-close: cs cannot open $lock in $_JOB_MEMBER's checkout ($why), so it cannot tell whether a cs -commit-paths call holds it; job $group/$id stays open" ;;
                4) error "cs -group job-close: $lock in $_JOB_MEMBER's checkout is a link, not the helper's lock file, and cs follows no link there; job $group/$id stays open" ;;
                *) error "cs -group job-close: cs could not take $lock in $_JOB_MEMBER's checkout; job $group/$id stays open, try again" ;;
            esac
            rc=0
        fi
    else
        lock=""
    fi
    if [ "$_JOB_FENCED" = yes ] && [ -z "$lock" ] && [ "$asked" != "done" ]; then
        pending=$(_claim_park_operation "$group" "$id" "$_JOB_MEMBER" "$ref" "$generation") || exit 1
    fi
    if [ -n "$generation" ]; then
        # No replay without the same lock used by the helper, even if the
        # checkout disappeared and an ordinary close could proceed.
        local no_lock=""
        [ -n "$lock" ] || no_lock=yes
        [ -n "$pending" ] || _claim_resume_operation "${ref%%/*}" "" "$no_lock" "" "$asked" "$dir"
        [ "$(_claim_generation "$dir")" = "$generation" ] && grep -Fxq "generation: $generation" "$dir/claim" \
            || error "reservation changed while closing $group/$id"
        if _job_closed "$jobdir"; then
            grep -Fxq "generation: $generation" "$jobdir/outcome" || error "outcome does not name this generation of $group/$id"
        fi
    fi
    if _job_closed "$jobdir"; then
        outcome=$(_job_outcome_of "$jobdir")
        _job_close_pending "$pending" "$group" "$id" "$dir"
        [ -n "$dir" ] || [ -n "$pending" ] || error "cs -group job-close: job $group/$id is closed already, as ${outcome:-?}"
        _cs_unlock "$lock"
        _job_close_release_all "$group" "$id" "${outcome:-?}" "$claims" "$generation"
        info "$group: job $id was closed as ${outcome:-?}; cs released its claim on $_JOB_MEMBER's checkout now."
        [ "$nclaims" -le 1 ] || info "$group: cs released the $nclaims claims that named job $id."
        return 0
    fi

    # _commit_paths_minus, shared with cs -commit-paths, makes its sorted
    # lists in _commit_paths_scratch.
    _commit_paths_scratch=$(mktemp -d "${TMPDIR:-/tmp}/cs-job-close.XXXXXX") || error "cannot make a scratch folder"
    trap '_cs_unlock "${_CS_LOCK_HELD:-}"; rm -rf -- "$_commit_paths_scratch"' EXIT
    local tmp="$_commit_paths_scratch"
    : > "$tmp/new"
    : > "$tmp/commits"
    : > "$tmp/left"
    if [ -n "$generation" ]; then
        for fact in taken snapshot commits left differs unrestored; do
            if [ -e "$dir/$fact" ] || [ -L "$dir/$fact" ]; then
                _claim_has "$dir" "$fact" || error "cannot verify $dir/$fact"
            fi
        done
        if _claim_has "$dir" taken; then
            [ "$(_claim_taken_field "$dir" generation)" = "$generation" ] && _claim_has "$dir" snapshot \
                || error "cannot verify the take of $group/$id"
            _claim_paths_fact "$dir" left > "$tmp/left" || error "cannot read $dir/left"
            if [ -n "$lock" ]; then
                printf '%s\0' "${_JOB_WRITES[@]}" > "$tmp/grants"
                _claim_matches_take "$dir" "$generation" "$group" "$id" "$_JOB_MEMBER" "$ctop" "$tmp/grants" \
                    || error "cannot verify the reservation of $group/$id"
                peers=$(_claim_peer_writes "$ref") || error "cannot verify peer reservations for $group/$id"
                while IFS= read -r line; do
                    [ -z "$line" ] || peer_writes+=("$line")
                done <<< "$peers"
            fi
        fi
    fi
    rc=0
    if [ -n "$dir" ] && _claim_has "$dir" taken && _claim_has "$dir" snapshot; then
        _claim_commits "$dir" > "$tmp/commits" \
            || error "cs -group job-close: cs cannot read $dir/commits; job $group/$id stays open"
        ctop=$(_claim_checkout "$dir") || rc=$?
        case "$rc" in
            0) ;;
            1) gone="$ctop" ;;
            *) error "cs -group job-close: the claim in $dir names no checkout; job $group/$id stays open" ;;
        esac
    fi
    # A missing .git can leave the directory key intact without any
    # checkout to inspect. The unresolved receipt guards the next take.
    if [ -z "$pending" ] && [ -n "$dir" ] && [ -z "$gone" ] && _claim_has "$dir" taken && _claim_has "$dir" snapshot; then
        top=$(cd -- "$ctop" && git rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ] \
            || error "cs -group job-close: cs cannot read git in $ctop; job $group/$id stays open"
        cs_checkout_status "$top" "$tmp/now" \
            || error "cs -group job-close: git status failed in $top; job $group/$id stays open"
        _commit_paths_paths < "$tmp/now" > "$tmp/now.paths"
        if [ "${#peer_writes[@]}" -gt 0 ]; then
            while IFS= read -r -d '' p; do
                _commit_paths_in_set "$p" "${peer_writes[@]}" || printf '%s\0' "$p" || exit 1
            done < "$tmp/now.paths" > "$tmp/nonpeer"
            mv "$tmp/nonpeer" "$tmp/now.paths" || error "cannot filter peer changes"
        fi
        _claim_paths_fact "$dir" snapshot > "$tmp/snapshot" \
            || error "cs -group job-close: cs cannot read the snapshot in $dir; job $group/$id stays open"
        _commit_paths_paths < "$tmp/snapshot" > "$tmp/snap.paths"
        _claim_paths_fact "$dir" left > "$tmp/left" \
            || error "cs -group job-close: cs cannot read the left paths in $dir; job $group/$id stays open"
        cat -- "$tmp/snap.paths" "$tmp/left" > "$tmp/accounted" \
            && _commit_paths_minus "$tmp/now.paths" "$tmp/accounted" > "$tmp/new" \
            || error "cs -group job-close: cs cannot compare the checkout with the job's snapshot; job $group/$id stays open"
    fi
    : > "$tmp/shared"
    : > "$tmp/differs"
    : > "$tmp/unrestored"
    if [ -n "$dir" ]; then
        _claim_shared "$dir" > "$tmp/shared" \
            || error "cs -group job-close: cs cannot read $dir/shared; job $group/$id stays open"
        _claim_unrestored "$dir" > "$tmp/unrestored" \
            || error "cs -group job-close: cs cannot read $dir/unrestored; job $group/$id stays open"
        _claim_paths_fact "$dir" differs > "$tmp/differs" \
            || error "cs -group job-close: cs cannot read $dir/differs; job $group/$id stays open"
    fi
    : > "$tmp/blocking"
    : > "$tmp/outside"
    while IFS= read -r -d '' p; do
        if [ "$_JOB_MODE" = read ] || _commit_paths_in_set "$p" "${_JOB_WRITES[@]}"; then
            printf '%s\0' "$p" >> "$tmp/blocking"
        else
            printf '%s\0' "$p" >> "$tmp/outside"
        fi
    done < "$tmp/new"

    outcome="$asked"
    if [ "$asked" = "done" ]; then
        [ -z "$gone" ] \
            || error "job $group/$id cannot close as done: the checkout its claim names, $gone, is gone; close it as failed or abandoned"
        [ -n "$top" ] \
            || error "job $group/$id was never taken, so nothing shows it done; close it as failed or abandoned"
        if [ "$_JOB_MODE" = write ] && [ ! -s "$tmp/commits" ]; then
            error "job $group/$id has no commit, so nothing shows it done; close it as failed or abandoned"
        fi
        if [ -s "$tmp/blocking" ]; then
            if [ "$_JOB_MODE" = read ]; then
                printf '%s\n' "cs -group job-close: these paths changed after read job $group/$id started:" >&2
            else
                printf '%s\n' "cs -group job-close: these paths in job $group/$id's write set changed after it started and are neither committed nor left:" >&2
            fi
            while IFS= read -r -d '' p; do
                printf '  %s\n' "$p" >&2
            done < "$tmp/blocking"
            if [ "$_JOB_MODE" = read ]; then
                error "job $group/$id cannot close as done, as a read job changes nothing; undo those changes, or close it as failed or abandoned"
            fi
            error "job $group/$id cannot close as done; commit those paths, or close it as failed or abandoned"
        fi
        while IFS= read -r sha; do
            if ! (cd -- "$top" && git merge-base --is-ancestor "$sha" HEAD) 2>/dev/null; then
                reasons="${reasons}reason: commit $sha is not reachable from HEAD"$'\n'
                continue
            fi
            (cd -- "$top" && git diff-tree -r --root -m --no-renames --no-commit-id --name-only -z "$sha") > "$tmp/in_commit" \
                || error "cs -group job-close: git cannot list what commit $sha holds; job $group/$id stays open"
            while IFS= read -r -d '' p; do
                if ! _commit_paths_in_set "$p" "${_JOB_WRITES[@]}"; then
                    reasons="${reasons}reason: commit $sha changes paths outside the write set"$'\n'
                    break
                fi
            done < "$tmp/in_commit"
        done < "$tmp/commits"
        if [ -s "$tmp/differs" ]; then
            n=$(tr -cd '\000' < "$tmp/differs" | wc -c | tr -d ' ')
            shown="paths"
            [ "$n" != 1 ] || shown="path"
            reasons="${reasons}reason: cs -commit-paths named $n $shown a hook left differing from the job's commits"$'\n'
        fi
        while IFS= read -r line; do
            reasons="${reasons}reason: the checkout was shared with session ${line% *} at ${line##* }"$'\n'
        done < "$tmp/shared"
        while IFS= read -r line; do
            case "$line" in
                *" ? "*)
                    reasons="${reasons}reason: the cs -commit-paths call at ${line%% *} (pid ${line##* }) did not record how it ended (it was killed, or cs could not write its end), so cs cannot tell what it committed or whether it put back where the work started"$'\n'
                    continue
                    ;;
                *" ! "*)
                    reasons="${reasons}reason: the cs -commit-paths call at ${line%% *} committed ${line##* }, but cs could not prove what it holds or leaves (exit 4)"$'\n'
                    continue
                    ;;
            esac
            if [ "${line##* }" = - ]; then
                reasons="${reasons}reason: the cs -commit-paths call at ${line%% *} could not put back where the work started (exit 5), and named no commit of its own"$'\n'
            else
                reasons="${reasons}reason: the cs -commit-paths call at ${line%% *} could not put back where the work started (exit 5); the commit it made is ${line##* }"$'\n'
            fi
        done < "$tmp/unrestored"
        [ -z "$reasons" ] || outcome=done-unverified
    fi

    {
        printf 'outcome: %s\n' "$outcome"
        if [ -n "$generation" ]; then printf 'generation: %s\n' "$generation"; fi
        printf '%s' "$reasons"
        while IFS= read -r sha; do
            printf 'commit: %s\n' "$sha"
        done < "$tmp/commits"
        while IFS= read -r line; do
            printf 'shared: %s\n' "$line"
        done < "$tmp/shared"
    } > "$tmp/outcome"
    if [ -n "$generation" ]; then
        [ "$(_claim_generation "$dir")" = "$generation" ] || error "reservation changed while closing $group/$id"
        for fact in left differs unrestored; do
            cs_write_atomic "$jobdir/outcome.$fact" cat "$tmp/$fact" || error "cannot preserve $fact for $group/$id"
        done
    fi
    if [ -s "$tmp/new" ]; then
        cs_write_atomic "$jobdir/outcome.dirty" cat -- "$tmp/new" \
            || error "cs -group job-close: cannot write $jobdir/outcome.dirty; job $group/$id stays open"
    fi
    cs_write_atomic "$jobdir/outcome" cat -- "$tmp/outcome" \
        || error "cs -group job-close: cannot write $jobdir/outcome; job $group/$id stays open and holds its claim"
    _job_close_pending "$pending" "$group" "$id" "$dir"
    _cs_unlock "$lock"
    _cs_unlock "$publication_lock"
    _job_close_release_all "$group" "$id" "$outcome" "$claims" "$generation"
    info "$group: job $id closed as $outcome."
    [ "$nclaims" -le 1 ] || info "$group: cs released the $nclaims claims that named job $id."
    if [ -s "$tmp/outside" ]; then
        printf '%s\n' "These paths outside the job's write set changed while it ran; outcome.dirty keeps them:"
        while IFS= read -r -d '' p; do
            printf '  %s\n' "$p"
        done < "$tmp/outside"
    fi
)

# Read only the header written by _run_facts. A kept folder may be from
# another use of this task name, so match its starting commit as well.
_job_run_facts() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    awk -v name="$2" -v start="$3" '
        NR==1 && $0 != "# Unattended run " name {exit 1}
        NR==3 {result=$0}
        NR==7 {
            if (start != "" && $0 !~ (" Commits since " start ":$")) exit 1
            if (result ~ /^Outcome: (done|parked), /) print result
            exit
        }' "$1"
}

_job_run_close() {  # group, id, jobdir, requested outcome
    local name="$_JOB_MEMBER@$_JOB_TASK" result="$4" reason="" facts="" start kept copy
    _cs_lock "$3/run.lock" 10 || error "cannot lock $1/$2"
    ! _job_closed "$3" || error "cs -group job-close: job $1/$2 is closed already, as $(_job_outcome_of "$3")"
    if [ "$result" = "done" ]; then
        cs_run_state "$name"
        case "$CS_RUN_STATE" in
            running|verifying)
                ! cs_session_running "$name" || error "cs -group job-close: $name is still running" ;;
            done) ;;
            parked)
                facts=$(_job_run_facts "$SESSIONS_ROOT/.unattended/$name/facts.md" "$name" "") || facts=""
                [[ "$facts" = "Outcome: parked, "* ]] || error "cs -group job-close: no matching run for $1/$2" ;;
            *)
                if [ -s "$3/sent" ] && [ ! -d "$SESSIONS_ROOT/.unattended/$name" ]; then
                    start=$(awk -F '\t' '$2=="unattended" {s=$3} END {print s}' "$3/sent")
                    kept="$SESSIONS_ROOT/$_JOB_MEMBER/.cs/local/unattended/$_JOB_TASK"
                    if [[ "$start" =~ ^[0-9a-f]+$ ]]; then
                        for copy in "$kept" "$kept"@[0-9]*; do
                            facts=$(_job_run_facts "$copy/facts.md" "$name" "$start") || continue
                            [ -z "$facts" ] || break
                        done
                    fi
                fi
                [ -n "$facts" ] || error "cs -group job-close: no matching run for $1/$2" ;;
        esac
        if [[ "$facts" = "Outcome: parked, "* ]]; then
            result=failed
            reason="reason: ${facts#Outcome: parked, }"
            reason="${reason%.}"$'\n'
        else
            result=done-unverified
            reason="reason: work on cs/$_JOB_TASK until /finish"$'\n'
        fi
    fi
    cs_write_atomic "$3/outcome" printf 'outcome: %s\n%s' "$result" "$reason" ||
        error "cs -group job-close: cannot write $3/outcome; job $1/$2 stays open"
    _cs_unlock "$3/run.lock"
    info "$1: job $2 closed as $result."
}

_job_run_send() (  # id, jobdir, member folder
    local name="$_JOB_MEMBER@$_JOB_TASK" start top
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    export CLAUDE_SESSION_NAME="$_GROUP_NAME"
    _group_consents "$_GROUP_NAME" "$_JOB_MEMBER" -unattended ||
        error "cs -group job-send: $_JOB_MEMBER has not consented to unattended runs for $_GROUP_NAME"
    [ "$(uname -s)" = Darwin ] || error "cs -group job-send: unattended jobs require macOS (platform $(uname -s))"
    _cs_lock "$2/run.lock" 10 || error "cannot lock $_GROUP_NAME/$1"
    trap '_cs_unlock "${_CS_LOCK_HELD:-}"' EXIT
    ! _job_closed "$2" || error "cs -group job-send: job $_GROUP_NAME/$1 is closed"
    [ ! -s "$2/sent" ] || error "cs -group job-send: job $_GROUP_NAME/$1 was already sent"
    top=$(git -C "$3" rev-parse --show-toplevel 2>/dev/null) && [ "$top" -ef "$3" ] &&
        start=$(git -C "$3" rev-parse --verify HEAD 2>/dev/null) ||
        error "cs -group job-send: $_JOB_MEMBER needs a whole repository with a commit"
    git -C "$3" diff --quiet "$start" -- && git -C "$3" diff --cached --quiet "$start" -- ||
        error "cs -group job-send: $_JOB_MEMBER has uncommitted tracked changes; an unattended run starts from a clean base"
    ( run_spawn "$name" --unattended --brief "$2/brief.md" ) || exit 1
    cs_write_atomic "$2/sent" printf '%s\tunattended\t%s\n' "$(date +%s)" "$start" ||
        error "cs -group job-send: spawned $name but cannot write $2/sent"
    _mail_send "$_JOB_MEMBER" --kind notify "Job $_GROUP_NAME/$1 started an unattended run in $name."
)
