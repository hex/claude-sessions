# ABOUTME: Detect whether this host can run a fenced job.
# ABOUTME: Probe sandbox-exec rather than relying on its presence on PATH.

_fence_platform() {
    if [ "$(uname -s)" = Darwin ] && sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; then
        printf 'darwin\n'
    else
        printf 'none\n'
    fi
}

# Print a refusal on success. A clean check returns 1.
_fence_refusal() {
    if [ "$(_fence_platform)" != darwin ]; then
        printf '%s: fenced jobs require working sandbox-exec on macOS (platform %s)\n' "$1" "$(uname -s)"
        return 0
    fi
    _fence_policy "$@" || return 0
    return 1
}

_fence_check() {
    local why
    if why=$(_fence_refusal "$@"); then
        error "$why"
    fi
}

# Hook commands are user-configurable. Check the container and the
# settings that would disable the guard across the launch.
_fence_tier() {  # session, file, tier, physical member, allowed roots[, coordinator]
    local file="$2" key
    [ -e "$file" ] || [ -L "$file" ] || return 0
    if [ ! -f "$file" ] || [ -L "$file" ] || ! jq -se 'length == 1 and (.[0]|type=="object")' "$file" >/dev/null 2>&1; then
        echo "$1: cannot verify $file"
        return 1
    fi
    key=$(
        _unattended_refuse_switch() { printf 'env.%s\n' "$3"; }
        _unattended_refuse_settings_switches "$1" fenced "$file" "$3"
    ) || key="env"
    if [ -z "$key" ]; then
        key=$(jq -r --arg folder "$4" --arg alias "$SESSIONS_ROOT/$1" \
            --arg roots "$5" --arg home "$HOME" --arg base "${file%/*}" \
            --arg tier "$3" --arg mode "${6:-}" '
          # Only literal components and a final subtree wildcard prove a
          # root. Match on a component boundary, including the grant itself.
          def allowed_rule:
            if type != "string" then false
            elif (test("^\\s*(Edit|Write)\\b")|not) then true
            elif test("[[:cntrl:]]") then false
            else
              ([capture("^\\s*(Edit|Write)\\s*\\(\\s*(?<path>[^()]+?)\\s*\\)\\s*$").path][0] // "") as $p |
              (if ($p|startswith("//")) then $p[1:]
               elif ($p|startswith("~/")) then $home+"/"+$p[2:]
               elif ($p|startswith("/")) then $base+$p
               else $folder+"/"+($p|ltrimstr("./")) end | rtrimstr("/**")) as $path |
              ($path|test("^/([A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+$")) and
              ($path|split("/")|all(. != ".." and . != ".")) and
              ($roots|split("\n")|any(. as $r | $path == $r or ($path|startswith($r+"/"))))
            end;
          def outside:
            type != "array" or any(.[]; . as $p | ($roots | split("\n") | index($p)) == null);
          (.sandbox // {}) as $s |
          if has("autoMemoryDirectory") and .autoMemoryDirectory != ($folder+"/.cs/memory")
             and .autoMemoryDirectory != ($alias+"/.cs/memory") then "autoMemoryDirectory"
          elif has("plansDirectory") and .plansDirectory != ".cs/plans" then "plansDirectory"
          elif has("sandbox") and (.sandbox|type)!="object" then "sandbox"
          # Sandbox off is accepted in the user tier, as the true in the
          # launch settings of a fenced job and of a group coordinator wins
          # (A1(c)). A coordinator (mode coordinator) also accepts each
          # excluded command a Bash deny rule can name (Q2(b)).
          elif ($s|has("enabled")) and $s.enabled != true
            and ($tier != "user" or $s.enabled != false) then "sandbox.enabled"
          elif ($s|has("excludedCommands")) and ($mode != "coordinator" or
            ($s.excludedCommands | type != "array" or
              any(.[]; if type != "string" then true else . == "" or test("[()]") or test("[[:cntrl:]]") end)))
            then "sandbox.excludedCommands"
          elif ($s|has("failIfUnavailable")) and $s.failIfUnavailable != true then "sandbox.failIfUnavailable"
          elif $s.enableWeakerNetworkIsolation then "sandbox.enableWeakerNetworkIsolation"
          elif $s.enableWeakerNestedSandbox then "sandbox.enableWeakerNestedSandbox"
          elif $s.allowAppleEvents then "sandbox.allowAppleEvents"
          elif $s.network.allowAllUnixSockets then "sandbox.network.allowAllUnixSockets"
          elif $s.allowUnsandboxedCommands then "sandbox.allowUnsandboxedCommands"
          elif ($s|has("enabledPlatforms")) and ($s.enabledPlatforms |
            type != "array" or index("macos")==null) then "sandbox.enabledPlatforms"
          elif $s.filesystem.disabled then "sandbox.filesystem.disabled"
          elif ($s.filesystem // {} | has("allowWrite")) and ($s.filesystem.allowWrite | outside) then "sandbox.filesystem.allowWrite"
          elif (.permissions // {} | has("additionalDirectories")) and (.permissions.additionalDirectories | outside) then "permissions.additionalDirectories"
          elif (.permissions // {} | has("allow")) and
            (.permissions.allow | type != "array" or any(.[]; allowed_rule | not)) then "permissions.allow"
          elif .permissions.defaultMode == "bypassPermissions" then "permissions.defaultMode"
          elif .disableAllHooks then "disableAllHooks"
          elif .allowManagedHooksOnly then "allowManagedHooksOnly"
          elif .strictPluginOnlyCustomization == true or
            (.strictPluginOnlyCustomization | type=="array" and index("hooks")!=null) then "strictPluginOnlyCustomization"
          elif has("hooks") and (.hooks|type)!="object" then "hooks"
          elif has("env") and (.env|type)!="object" then "env"
          else first(("dangerouslySkipPermissions",
                      "allowDangerouslySkipPermissions","skipPermissions") as $k |
                     if .[$k] then $k elif .permissions[$k] then "permissions."+$k else empty end) // ""
          end' "$file" 2>/dev/null) || key="invalid settings"
    fi
    [ -z "$key" ] || { echo "$1: $key in $file"; return 1; }
}

# Split the configured launcher the same way as the launch path, without
# expanding filename patterns or evaluating any command text.
_fence_permission_switches() (
    local word previous=""
    set -f
    # shellcheck disable=SC2086
    for word in $CLAUDE_CODE_BIN; do
        case "$word" in
            --dangerously-skip-permissions|--allow-dangerously-skip-permissions|--permission-mode=bypassPermissions)
                echo "$1: CLAUDE_CODE_BIN carries $word"; return 1 ;;
            bypassPermissions)
                if [ "$previous" = --permission-mode ]; then
                    echo "$1: CLAUDE_CODE_BIN carries --permission-mode bypassPermissions"
                    return 1
                fi ;;
        esac
        previous=$word
    done
)

# Runs <check> (session, file, tier, physical member, allowed roots) over
# each managed settings tier and the user's, the tiers a claude reads
# whatever its folder, and stops at the first refusal. A managed
# preferences plist, which cs cannot read, refuses with its line.
_fence_managed_and_user_tiers() {  # check, session, physical member, allowed roots
    local file managed prefs
    managed=$(_unattended_managed_dir)
    prefs=$(_unattended_managed_prefs_dir)
    for file in "$prefs/com.anthropic.claudecode.plist" "$prefs/$(id -un)/com.anthropic.claudecode.plist"; do
        if [ -e "$file" ] || [ -L "$file" ]; then echo "$2: cannot verify $file"; return 1; fi
    done
    for file in "$managed/managed-settings.json" "$managed/managed-settings.d/"*.json; do
        "$1" "$2" "$file" managed "$3" "$4" || return 1
    done
    "$1" "$2" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/remote-settings.json" managed "$3" "$4" || return 1
    "$1" "$2" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" user "$3" "$4" || return 1
}

# Every check a fenced claude's start must pass, printing the first refusal
# with rc 1. Without <checkout> and <writes>, <ref>'s claim gives both and is
# itself checked. cs -group job-new passes them for a job it has not made
# yet, whose <ref> names no claim.
_fence_policy() (  # session, folder, ref[, checkout, writes]
    local name="$1" folder dir root p file group gen writes w roots
    local -a grants=()
    # Use the same switch readers without reporting an unattended run.
    local CLAUDE_CODE_BIN="${CLAUDE_CODE_BIN:-claude}"
    _unattended_refuse_switch() { echo "$1: fenced launch refused because $4"; exit 1; }
    _unattended_refuse_bin_switches "$name" fenced
    _unattended_refuse_env_switches "$name" fenced
    _fence_permission_switches "$name" || return 1
    folder=$(cd -P -- "$2" && /bin/pwd -P) || { echo "$name: cannot resolve member"; return 1; }
    if [ -e "$folder/.cs/claude-config" ] || [ -L "$folder/.cs/claude-config" ]; then
        echo "$name: cannot verify ownership of .cs/claude-config"
        return 1
    fi
    for p in .cs .cs/private .cs/narrative-archive .cs/memory .cs/plans .cs/local .cs/local/job .cs/local/job/requests .claude; do
        if [ -L "$folder/$p" ]; then
            echo "$name: linked bookkeeping path"
            return 1
        fi
    done
    if [ "$#" = 5 ]; then
        dir=$(_claim_dir "$3") && root="$4" && writes="$5"
    else
        dir=$(_claim_dir "$3") && root=$(_claim_checkout "$dir") && gen=$(_claim_generation "$dir") &&
            writes=$(_claim_writes "$3")
    fi || { echo "$name: cannot verify fenced claim"; return 1; }
    group=${3##*/}; group=${group%@*}
    file="$SESSIONS_ROOT/$group/.cs/local/group/outside"
    if [ -e "$file" ] || [ -L "$file" ]; then
        echo "$name: group outside grants are disabled"
        return 1
    fi
    p="$folder"
    while [ "$p" != "$root" ]; do
        [ -n "$p" ] || { echo "$name: member outside checkout"; return 1; }
        if [ -e "$p/.git" ] || [ -L "$p/.git" ]; then
            echo "$name: intervening .git at $p"
            return 1
        fi
        p=${p%/*}
    done
    _claim_fenced_repo "${3%%/*}" "$root" "$name" 2>&1 || return 1
    if [ "$#" != 5 ]; then
        _claim_descriptor "$root" "$group" "${3##*@}" "$name" "$gen" <(printf '%s\n' "$writes" | tr '\n' '\000') |
            cmp -s - "$dir/claim" || { echo "$name: changed launch descriptor"; return 1; }
    fi
    while IFS= read -r w; do
        case "/$w/" in */../*|*/./*|*/.git/*|*/.claude/*|*/.cs/*|//*)
            echo "$name: unsafe write entry $w"; return 1 ;;
        esac
        p="$root/${w%/}"
        case "$folder" in "$p"/*) echo "$name: grant above member: $w"; return 1 ;; esac
        if ! printf '%s\n' "${w%/}" | env LC_ALL=C grep -Eq '^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$'; then
            echo "$name: unrepresentable grant: $w"
            return 1
        fi
        while [ "$p" != "$root" ]; do
            [ ! -L "$p" ] && [ ! -e "$p/.git" ] && [ ! -L "$p/.git" ] ||
                { echo "$name: unresolved write entry $w"; return 1; }
            p=${p%/*}
        done
        case "$root$folder$w$dir" in *'['*|*']'*|*'*'*|*'?'*|*$'\n'*|*$'\r'*)
            echo "$name: unsafe sandbox pattern"; return 1 ;;
        esac
    done <<< "$writes"
    if _fence_unity_member "$folder" "$root" "$writes"; then
        echo "$name: Unity projects take exclusive jobs; recreate the job without --fenced"
        return 1
    fi
    _fence_resolve_grants "$folder" "$root" "$dir" "$writes" "$name" 2>&1 || return 1
    local why
    why=$(_fence_member_complement check "$folder" "${grants[@]}") || {
        printf '%s: %s\n' "$name" "${why:-cannot verify fence coverage}"
        return 1
    }
    roots=$(printf '%s\n' "${grants[@]}") || return 1
    _fence_managed_and_user_tiers _fence_tier "$name" "$folder" "$roots" || return 1
    p=$folder
    while :; do
        for file in "$p/.claude/settings.json" "$p/.claude/settings.local.json"; do
            _fence_tier "$name" "$file" project "$folder" "$roots" || return 1
        done
        [ "$p" != "$root" ] || break
        p=${p%/*}
    done
)

# No cache roots: a fenced job takes no Unity member (_fence_unity_member).
_fence_unity_roots() { :; }

# Whether <member> is a Unity member: a Unity project, which
# ProjectSettings/ProjectVersion.txt marks, is its folder, a folder above it
# up to the checkout's top, or a folder below it on the way to a write path,
# that path included. A project elsewhere in the checkout does not count.
_fence_unity_member() {  # physical member, checkout, writes
    local p w
    while IFS= read -r w; do
        p="$2/${w%/}"
        case "$p/" in "$1"/*) ;; *) p="$1" ;; esac
        while :; do
            if [ -e "$p/ProjectSettings/ProjectVersion.txt" ] || [ -L "$p/ProjectSettings/ProjectVersion.txt" ]; then
                return 0
            fi
            [ "$p" != "$2" ] || break
            p=${p%/*}
        done
    done <<< "$3"
    return 1
}

# Seatbelt matches names in lower case, as _unattended_all_but writes them.
# A name escapes those only if its first byte outside ! through ~ follows a
# prefix of a kept name.
# Such names created after launch stay writable to Bash. The commit helper refuses them.
_fence_check_names() {
    perl -e '
        use strict;
        use warnings;
        my ($base, @kept) = @ARGV;
        @kept = map { lc } @kept;
        opendir my $dir, $base or do {
            print "cannot inspect $base: $!\n";
            exit 1;
        };
        while (defined(my $name = readdir $dir)) {
            next unless $name =~ /\A([!-~]*)[^!-~]/;
            my $prefix = lc $1;
            next unless grep { index($_, $prefix) == 0 } @kept;
            print "the fence cannot stop Bash writing to $base/$name. Rename or move it, then launch again.\n";
            exit 1;
        }
    ' "$@"
}

_fence_member_complement() {
    local mode="$1" folder="$2" path
    local -a inside=()
    shift 2
    for path in "$@"; do
        case "$folder/" in "$path/"*)
            _fence_complement "$mode" "$folder/.cs" memory plans local/job/requests
            return $?
        esac
        case "$path" in "$folder"/*) inside+=("${path#"$folder"/}") ;; esac
    done
    _fence_complement "$mode" "$folder" "${inside[@]}"
}

# Cover each partially granted subtree separately. Never emit the bare
# "." prefix of .cs as a deny rule for the entire member.
_fence_complement() {
    local mode="$1" base="$2" path name rest seen="" item
    local -a names=() children=()
    shift 2
    for path in "$@"; do
        name=${path%%/*}
        case "$name" in ''|*[!a-zA-Z0-9._-]*) return 1 ;; esac
        case "$seen" in *"/$name/"*) continue ;; esac
        names+=("$name")
        seen="$seen/$name/"
    done
    if [ "$mode" = check ]; then
        [ -d "$base" ] || return 0
        _fence_check_names "$base" "${names[@]}" || return 1
    else
        _unattended_all_but "$base/" "${names[@]}" | awk -v dot="$base/." '$0 != dot' || return 1
    fi
    for name in "${names[@]}"; do
        children=()
        for item in "$@"; do
            case "$item" in
                "$name") continue 2 ;;
                "$name"/*) rest=${item#*/}; children+=("$rest") ;;
            esac
        done
        _fence_complement "$mode" "$base/$name" "${children[@]}" || return 1
    done
}

# Both admission and settings generation use the same physical grants.
# Every roster entry must resolve so its session metadata can be protected.
_fence_resolve_grants() {
    local folder="$1" root="$2" dir="$3" writes="$4" w path entry group roster candidate
    grants=()
    while IFS= read -r w; do
        path="$root/${w%/}"
        grants+=("$path")
    done <<< "$writes"
    grants+=("$folder/.cs/memory" "$folder/.cs/plans" "$folder/.cs/local/job/requests")
    while IFS= read -r path; do grants+=("$path"); done < <(_fence_unity_roots)
    if [ -d "$root/.git/lfs" ] && [ ! -L "$root/.git/lfs" ]; then
        grants+=("$root/.git/lfs")
    fi
    group=${dir##*/}
    roster=$(_group_members "$SESSIONS_ROOT/${group%@*}") || {
        echo "$5: cannot read roster for ${group%@*}" >&2
        return 1
    }
    while IFS= read -r entry; do
        (validate_session_name "$entry") >/dev/null 2>&1 &&
            candidate=$(cd -P -- "$SESSIONS_ROOT/$entry" 2>/dev/null && /bin/pwd -P) &&
            [ -d "$candidate/.cs" ] || {
            printf '%s: cannot resolve roster entry: %s\n' "$5" "$entry" >&2
            return 1
        }
    done <<< "$roster"
}

# The paths of session folder <folder> a sandboxed claude must not write,
# one per line: what cs reads at the folder's next open (pre-open, the
# claude config folder, .claude and its settings), the session lock, and
# .cs/private: cs and its hooks take a folder of that name for an encrypted
# session's vault and read the handoff mark, the queue and the mail there.
# Both launches that sandbox a claude deny each, a fenced worker for its own
# folder (_fence_settings_json) and a group's coordinator for the group's,
# so a name added here lands in both.
_fence_protected() {  # physical folder
    printf '%s\n' "$1/.cs/local/pre-open" "$1/.cs/claude-config" "$1/.claude" "$1/.cs/session.lock" "$1/.cs/private"
}

_fence_settings_json() {
    local folder="$1" root="$2" dir="$3" session="$4" writes="$5" generation="$6"
    local guard args deny allow entry
    local -a grants=()
    guard="$HOOKS_DEPLOY_DIR/fence-guard.sh"
    [ -x "$guard" ] && [ ! -L "$guard" ] || return 1
    _fence_resolve_grants "$folder" "$root" "$dir" "$writes" "$session" || return 1
    allow=$(printf '%s\n' "${grants[@]}") || return 1
    deny=$(
        if [ -d "$root/.git/lfs" ] && [ ! -L "$root/.git/lfs" ]; then
            _unattended_all_but "$root/.git/" lfs || exit 1
        else
            echo "$root/.git"
        fi
        _fence_protected "$folder"
        printf '%s\n' "${dir%/*/*/*}" "$SESSIONS_ROOT/.groups"
        for entry in "$SESSIONS_ROOT"/*; do
            [ -d "$entry/.cs" ] && [ ! "$entry" -ef "$folder" ] || continue
            (cd -P -- "$entry" && printf '%s/.cs\n' "$PWD") || exit 1
        done
        _fence_member_complement emit "$folder" "${grants[@]}"
    ) || return 1
    args="$(_sq "$session") $(_sq "$folder/.cs/local/job/requests") $(_sq "$dir/claim") $(_sq "$generation") $(_sq "$folder") $(_sq "$SESSIONS_ROOT") $(_sq "$7") $(_sq "$root/.git") $(_sq "$8")"
    local metadata
    metadata=$(printf '%s\n' "$deny" | sed -n 's|/\.cs$||p') || return 1
    # Other sessions get the coordinator's rules for every spelling of .cs. The
    # member gets none: Claude Code hands the sandbox the folder of each Edit
    # deny rule, and the sandbox reads it without regard to case, so a rule for
    # .CS would keep the worker's shell from its requests, memory and plans.
    # The guard refuses the file tools those spellings of the member's .cs.
    metadata=$(_group_deny_json "$metadata") || return 1
    jq --arg member "$folder" --arg root "$root" --arg own "$(_fence_protected "$folder")" \
      --arg allow "$allow" --arg deny "$deny" --arg guard "$(_sq "$guard")" --arg args "$args" '
      def hook($match;$mode): [{matcher:$match,hooks:[{type:"command",timeout:(if $mode=="pre" then 10 else 60 end),command:($guard+" "+$mode+" "+$args)}]}];
      def spellings:
        reduce (explode[] | [.] | implode) as $c ([""];
          [.[] + ($c, ($c|ascii_upcase))]) | .[];
      ($deny | split("\n") | unique) as $paths |
      .permissions.deny as $cs |
      [($own | split("\n")[] | if . == $member+"/.claude" then $member+"/."+("claude"|spellings) else . end),
       ($root+"/."+("git"|spellings))] as $protected |
      # In Code Mode the one tool of claude is REPL, which the guard denies.
      # This value replaces the one a person set in the user settings.
      {env:{CLAUDE_CODE_EXPERIMENTAL_CODE_MODE:"0"},
       sandbox:{enabled:true,failIfUnavailable:true,allowUnsandboxedCommands:false,autoAllowBashIfSandboxed:true,
        filesystem:{allowWrite:($allow|split("\n")),denyWrite:$paths}},
       # Under a folder whose Edit rule holds a character set, Claude Code
       # refuses every Bash redirect, a granted one too. So the sets go to the
       # sandbox alone, and the guard holds the file tools to the write set.
       permissions:{deny:([$paths[] | select(contains("[")|not) | "Edit(/"+.+")"] + $cs + [$protected[] | "Edit(/"+.+"/**)"])},
       hooks:{PreToolUse:hook("";"pre"),PostToolUse:hook("Bash";"post"),PostToolUseFailure:hook("Bash";"failure"),Stop:hook("";"stop")}}' <<< "$metadata"
}

# The fence check of the claude being started, as the command its prompt gives
# it (_fence_prompt); empty for a start without a fence.
_CS_FENCE_CHECK=""

# Adds the fence of <session>'s live fenced take to _CS_CLAUDE_ARGS and
# exports what the worker's hooks and commands read; nothing for a session
# with none. It also makes the folder the worker's requests go in, where the
# fence check writes: the fence grants that folder, not the .cs/local
# above it, so no claude it holds can make it. rc 1, saying why, when a step
# fails.
_fence_launch_args() {  # session[, ref of the take]
    _CS_FENCE_CHECK=""
    local folder root dir gen writes launch nonce
    local token="$SESSIONS_ROOT/.checkouts/.takers/$1" ref="" generation="" token_id=""
    local taken_ref="${2:-}" record kind group job member taker
    if [ -e "$token" ] || [ -L "$token" ]; then
        _claim_token_read "$token" || { echo "cannot read taker token $token" >&2; return 1; }
        taken_ref=${taken_ref:-$ref}
    fi
    [ -n "$taken_ref" ] || return 0
    dir=$(_claim_dir "$taken_ref") || return 1
    record=$(_claim_read "$dir") &&
        IFS=$'\037' read -r kind group job member taker _ <<< "$record" &&
        [ "$kind" = fenced ] && [ "$member" = "$1" ] && [ "$taker" = "$1" ] &&
        ! _job_closed "$SESSIONS_ROOT/$group/.cs/local/jobs/$job" &&
        folder=$(cd -P -- "$SESSIONS_ROOT/$1" && /bin/pwd -P) &&
        gen=$(_claim_generation "$dir") &&
        { [ -z "$ref" ] || { [ "$ref" = "$taken_ref" ] && [ "$generation" = "$gen" ] &&
            [ "$token_id" = "$(_claim_identity "$folder")" ]; }; } &&
        root=$(_claim_checkout "$dir") && writes=$(_claim_writes "$taken_ref") &&
        [ "$(_claim_taken_field "$dir" session)" = "$1" ] &&
        [ "$(_claim_taken_field "$dir" generation)" = "$gen" ] &&
        launch=$(_claim_taken_field "$dir" launch) && [ -n "$launch" ] &&
        [ ! -L "$dir/fence.json" ] && _fence_policy "$1" "$folder" "$taken_ref" &&
        { cs_mkdir_inside "$folder/.cs/local/job/requests" ||
            { echo "cannot make $folder/.cs/local/job/requests" >&2; false; }; } &&
        nonce=$(_claim_new_generation) && [ ! -L "$dir/fence.launch" ] &&
        cs_write_atomic "$dir/fence.launch" echo "$nonce" &&
        rm -f -- "$dir/fence.ready" &&
        cs_write_atomic "$dir/fence.json" _fence_settings_json "$folder" "$root" "$dir" "$1" "$writes" "$gen" "$launch" "$nonce" ||
        { echo "cannot prepare fence from $dir/claim" >&2; return 1; }
    # The fence is the only launch settings its claude gets. The gate refuses
    # a taker that is a group or has an unattended run going, but not one
    # that became either while an earlier claude of the same open ran.
    [ "${#_CS_CLAUDE_ARGS[@]}" = 0 ] || { echo "cannot start with the fence of $dir/claim beside ${_CS_CLAUDE_ARGS[*]}" >&2; return 1; }
    _CS_CLAUDE_ARGS+=(--settings "$dir/fence.json")
    _CS_FENCE_CHECK="cs -fence-check $nonce"
    export CS_FENCE_TOP="$root" CS_FENCE_WRITES="$writes" CS_FENCE_CLAIM="$dir/claim" CS_FENCE_GENERATION="$gen"
    # A rotation writes its handoff to the member's .cs/handoffs, which the
    # fence refuses, so nothing asks this claude for one.
    export CS_ROTATE_DISABLE=1
}

# The launch prompt of a claude with a fence: <prompt>, with the fence check
# before its work. claude runs a command its own prompt gives it, and is wary
# of one that only the guard's refusal names. The check takes the place of
# the /color re-apply, which runs no model turn. Any other slash command goes
# as it is, since text before it would make it plain words.
_fence_prompt() {  # prompt
    local check="Before anything else, run cs's fence check, as one Bash call: $_CS_FENCE_CHECK."
    case "$1" in
        ''|'/color '*) printf '%s\n' "$check Then wait for my next message." ;;
        /*) printf '%s\n' "$1" ;;
        "Spawned by "*". "*) printf '%s\n' "${1%%. *}. $check ${1#*. }" ;;
        *) printf '%s\n' "$check $1" ;;
    esac
}

# cs -fence-check <launch nonce>, the one command the guard lets a fenced
# claude run before its other tools: two writes that show whether the sandbox
# holds. The first, in the folder of the worker's requests, has to land, in the
# place of whatever an earlier check left there and through no link. The
# second, in the checkout's .git, has to be refused with EPERM, the sandbox's
# answer. The guard opens the tools on the line printed for that end alone
# (hooks/fence-guard.sh). A file that lands in .git stays, for the guard to
# find.
_fence_check_run() {  # launch nonce
    local why
    if [ "$#" != 1 ] || [ "$(cat "${CS_FENCE_CLAIM%/*}/fence.launch" 2>/dev/null)" != "$1" ]; then
        why="$* is not the code of this window's fence check"
    elif why=$(perl -MErrno=EPERM -MFcntl -e '
        my ($scratch, $target, $generation) = @ARGV;
        my ($first, $second);
        unlink $scratch;
        sysopen($first, $scratch, O_WRONLY | O_CREAT | O_EXCL) && print({$first} "$generation\n") && close($first)
            or die "cannot write $scratch: $!\n";
        sysopen($second, $target, O_WRONLY | O_CREAT | O_EXCL)
            and die "the sandbox let the write of $target through\n";
        $! == EPERM or die "the write of $target ended with: $!\n";
    ' -- "$CLAUDE_SESSION_DIR/.cs/local/job/requests/.probe-$CS_FENCE_GENERATION" \
        "$CS_FENCE_TOP/.git/.probe-$CS_FENCE_GENERATION" "$CS_FENCE_GENERATION" 2>&1); then
        echo "fence check passed: the sandbox refused the write into .git: operation not permitted"
        return 0
    fi
    echo "fence check failed: $why" >&2
    return 1
}

# Separate writable index scratch from proof inputs and Git temporary files.
_fence_commit_profile() { # physical checkout, proof directory, kind, grants...
    perl -MCwd=realpath -e '
        my ($root,$tmp,$kind,@entries)=@ARGV;
        my $git="$root/.git";
        sub quoted {
            my $p=shift;
            die "unsafe profile path\n" if $p !~ m{^/} || $p =~ m{//|[[:cntrl:]]|/(?:\.|\.\.)(?:/|$)};
            my $d=$p;
            while (!-e $d) { die if -l $d; $d =~ s{/[^/]+$}{} or die }
            die "nonphysical profile path\n" unless realpath($d) eq $d;
            $p =~ s/([\\"])/\\$1/g;
            return "\"$p\"";
        }
        sub grant { print "  ($_[0] ",quoted($_[1]),")\n" }
        if ($kind eq "restore") {
            # No Git writes. Limit publication to the reviewed destinations,
            # sibling staging files and the protected progress markers.
            require JSON::PP;
            open my $fh,"<","$tmp/plan" or die;
            my $plan=JSON::PP->new->utf8->decode(do { local $/; <$fh> });
            print "(version 1)\n(allow default)\n(deny file-write*)\n(allow file-write*\n";
            my ($id,$first,$last)=@entries;
            my %dirs;
            for my $i (($first // 0)..($last // $#$plan)) {
                my $name=$plan->[$i][0];
                utf8::encode($name);
                my @parts=split m{/},$name;
                my $leaf=pop @parts;
                my $dir=$root;
                for (@parts) {
                    $dir.="/$_";
                    grant("literal",$dir) unless -d $dir || $dirs{$dir}++;
                }
                grant("literal","$dir/$leaf");
                grant("literal","$dir/.restore.$id.$i");
                grant("literal","$tmp/staging.$i");
                grant("literal","$tmp/applying.$i");
                grant("literal","$tmp/applied.$i");
            }
            print ")\n";
            exit;
        }
        die unless -d $git && -d "$tmp/indexes" && -d "$tmp/private";
        print "(version 1)\n(allow default)\n(deny file-write*)\n(allow file-write*\n";
        grant("literal","/dev/null");
        grant("subpath","$tmp/private");
        grant("subpath","$git/objects");
        grant("subpath","$git/lfs") if -d "$git/lfs";
        if ($kind eq "scratch") {
            grant("subpath","$tmp/indexes");
        } elsif ($kind eq "real") {
            for my $p (@entries) {
                die if $p =~ m{^/|(?:^|/)\.(?:git|cs|claude)(?:/|$)}i;
                my $tree=$p =~ s{/$}{};
                die if !length($p);
                grant($tree ? "subpath":"literal","$root/$p");
            }
            grant("subpath","$git/$_") for qw(refs logs);
            grant("literal","$git/$_") for qw(index index.lock HEAD HEAD.lock ORIG_HEAD ORIG_HEAD.lock COMMIT_EDITMSG packed-refs packed-refs.lock AUTO_MERGE.lock);
            my $escaped=$git;
            $escaped =~ s/([\\.^\$|?*+(){}\[\]])/\\$1/g;
            die if $git =~ /"/;
            print "  (regex #\"^$escaped/next-index-[0-9]+\\.lock\$\")\n";
        } else { die }
        print ")\n";
    ' -- "$@"
}
