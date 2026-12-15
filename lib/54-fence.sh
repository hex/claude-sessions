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

_fence_tier() {
    local file="$2" key
    [ -e "$file" ] || [ -L "$file" ] || return 0
    if [ ! -f "$file" ] || [ -L "$file" ] || ! jq -se 'length == 1 and (.[0]|type=="object")' "$file" >/dev/null 2>&1; then
        echo "$1: cannot verify $file"
        return 1
    fi
    key=$(_unattended_weakening_key "$file" "$3") || key=invalid
    if [ -z "$key" ]; then
        key=$(jq -r 'if (.sandbox // {} | has("excludedCommands")) then "sandbox.excludedCommands"
          elif has("sandbox") then "sandbox"
          elif has("hooks") then "hooks"
          elif has("disableAllHooks") or has("allowManagedHooksOnly") or has("allowedHttpHookUrls")
            or has("env") or has("permissions") or has("enabledPlugins") then "unverified policy"
          else "" end' "$file") || key=invalid
    fi
    [ -z "$key" ] || { echo "$1: $key in $file"; return 1; }
}

_fence_policy() (
    local name="$1" folder dir root p file managed prefs group gen writes w
    folder=$(cd -P -- "$2" && /bin/pwd -P) || { echo "$name: cannot resolve member"; return 1; }
    if [ -e "$folder/.cs/claude-config" ] || [ -L "$folder/.cs/claude-config" ]; then
        echo "$name: cannot verify ownership of .cs/claude-config"
        return 1
    fi
    dir=$(_claim_dir "$3") && root=$(_claim_checkout "$dir") && gen=$(_claim_generation "$dir") &&
        writes=$(_claim_writes "$3") || { echo "$name: cannot verify fenced claim"; return 1; }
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
    _claim_descriptor "$root" "$group" "${3##*@}" "$name" "$gen" <(printf '%s\n' "$writes" | tr '\n' '\000') |
        cmp -s - "$dir/claim" || { echo "$name: changed launch descriptor"; return 1; }
    while IFS= read -r w; do
        case "/$w/" in */../*|*/./*|*/.git/*|*/.claude/*|*/.cs/*|//*)
            echo "$name: unsafe write entry $w"; return 1 ;;
        esac
        p="$root/${w%/}"
        while [ "$p" != "$root" ]; do
            [ ! -L "$p" ] && [ ! -e "$p/.git" ] && [ ! -L "$p/.git" ] ||
                { echo "$name: unresolved write entry $w"; return 1; }
            p=${p%/*}
        done
        case "$root$folder$w$dir" in *'['*|*']'*|*'*'*|*'?'*|*$'\n'*|*$'\r'*)
            echo "$name: unsafe sandbox pattern"; return 1 ;;
        esac
    done <<< "$writes"
    managed=$(_unattended_managed_dir)
    prefs=$(_unattended_managed_prefs_dir)
    for file in "$prefs/com.anthropic.claudecode.plist" "$prefs/$(id -un)/com.anthropic.claudecode.plist"; do
        if [ -e "$file" ] || [ -L "$file" ]; then echo "$name: cannot verify $file"; return 1; fi
    done
    for file in "$managed/managed-settings.json" "$managed/managed-settings.d/"*.json; do
        _fence_tier "$name" "$file" managed || return 1
    done
    _fence_tier "$name" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" user || return 1
    p=$folder
    while :; do
        for file in "$p/.claude/settings.json" "$p/.claude/settings.local.json"; do
            _fence_tier "$name" "$file" project || return 1
        done
        [ "$p" != "$root" ] || break
        p=${p%/*}
    done
)
