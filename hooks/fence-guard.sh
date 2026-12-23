#!/bin/bash
# ABOUTME: Fenced launch callbacks use only the session and paths from settings.
# ABOUTME: Keep idle PostToolUse and Stop free of a cs startup.
# Sourced by the three lifecycle hooks before any session discovery.
_fence_pin() {
    local file="${CS_FENCE_CLAIM:-}" top="${CS_FENCE_TOP:-}" p line writes="" name
    [ -n "$top" ] && [ -n "${CS_FENCE_GENERATION:-}" ] && [ -n "${CS_FENCE_WRITES:-}" ] &&
        [ -f "$file" ] && [ ! -L "$file" ] && [ -d "$top/.git" ] && [ ! -L "$top/.git" ] || return 1
    name=${CLAUDE_SESSION_NAME:-}
    [ -n "$name" ] && [ -n "${CLAUDE_SESSION_DIR:-}" ] || return 1
    p=$(cd -P -- "$CLAUDE_SESSION_DIR" && /bin/pwd -P) || return 1
    CS_FENCE_MEMBER=$p
    while [ "$p" != "$top" ]; do
        [ -n "$p" ] && [ ! -e "$p/.git" ] && [ ! -L "$p/.git" ] || return 1
        p=${p%/*}
    done
    [ ! -L "$CS_FENCE_MEMBER/.cs" ] || return 1
    perl -e '
        my ($file,$dir,$top,$name,$gen)=@ARGV;
        open my $f,"<",$file or exit 1;
        my %d;
        while (<$f>) { chomp; $d{$1}=$2 if /^([a-z-]+): (.*)$/ }
        for my $pair (["member-id",$dir],["top-id",$top],["git-id","$top/.git"]) {
            my @s=stat $pair->[1] or exit 1;
            exit 1 unless $d{$pair->[0]} eq "$s[0]-$s[1]";
        }
        exit 1 unless $d{path} eq $top && $d{member} eq $name && $d{generation} eq $gen && $d{policy} eq "1";
    ' -- "$file" "$CS_FENCE_MEMBER" "$top" "$name" "$CS_FENCE_GENERATION" || return 1
    while IFS= read -r line; do
        case "$line" in "write: "*) writes="${writes:+$writes$'\n'}${line#write: }" ;; esac
    done < "$file"
    [ "$writes" = "$CS_FENCE_WRITES" ] || return 1
    local entry prefix
    prefix=${CS_FENCE_MEMBER#"$top"}
    prefix=${prefix#/}
    prefix=${prefix:+$prefix/}
    FENCE_PATHS=()
    for entry in memory plans private claude-config narrative-archive; do
        [ ! -L "$CS_FENCE_MEMBER/.cs/$entry" ] || return 1
    done
    while IFS= read -r entry; do
        case "/$entry/" in */../*|*/./*|*/.cs/*|*/.git/*|*/.claude/*|//* ) return 1 ;; esac
        p="$top/${entry%/}"
        while [ "$p" != "$top" ]; do
            [ ! -L "$p" ] && [ ! -e "$p/.git" ] && [ ! -L "$p/.git" ] || return 1
            p=${p%/*}
        done
        FENCE_PATHS+=(":(top,literal)${entry%/}")
    done <<< "$writes"
    FENCE_PATHS+=(":(top,literal)${prefix}.cs/memory" ":(top,literal)${prefix}.cs/plans")
    FENCE_SCOPE=$(printf '%s\0' "${FENCE_PATHS[@]}" | shasum -a 256) || return 1
    FENCE_SCOPE=${FENCE_SCOPE%% *}
    unset GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    export GIT_DIR="$top/.git" GIT_COMMON_DIR="$top/.git" GIT_WORK_TREE="$top"
}
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi

set -euo pipefail
guard_failure() {
    printf 'fence guard: %s\n' "$1" >&2
    exit 2
}

# What a hook tells claude about the receipt of request <operation>, a
# group's or a fenced worker's: the receipt, and the command that lets the
# next request in.
receipt_text() {  # operation, receipt
    printf 'cs request %s: %s\nAcknowledge it with cs -request-ack %s; until then cs refuses the next request.' "$1" "$2" "$1"
}

group_drain() {
    local mode=$1 sessions=$2 group=$3 nonce=$4
    local meta="$sessions/$group/.cs" request input errors result rc=0 op event=PostToolUse
    [ ! -L "$meta" ] && [ ! -L "$meta/group-requests" ] || exit 1
    for request in "$meta/group-requests/$nonce."*; do
        [ -e "$request" ] || [ -L "$request" ] || continue
        command -v jq >/dev/null 2>&1 || guard_failure "jq unavailable"
        input=$(cat) || guard_failure "unreadable callback"
        errors=$(mktemp "${TMPDIR:-/tmp}/fence-errors.XXXXXX") || guard_failure "cannot capture runner diagnostic"
        result=$(CS_SESSIONS_ROOT="$sessions" cs -group-requests "$group" "$nonce" 2>"$errors") || rc=$?
        if [ "$rc" != 0 ] && [ -s "$errors" ]; then
            result=$(head -c 2048 "$errors")
        fi
        unlink "$errors" || guard_failure "cannot remove runner diagnostic"
        if [ "$mode" = group-stop ] && jq -e '.stop_hook_active == true' <<< "$input" >/dev/null; then return 0; fi
        if [ "$rc" != 0 ]; then
            [ "$result" != pending ] || return 0
            [ -n "$result" ] || result="$group request ${request##*/}: runner failed with exit $rc"
            result=$(jq -nc --arg why "${result:0:2048}" '{state:"refused",diagnostic:$why}')
        else
            [ -n "$result" ] || return 0
            if [ "$mode" = group-stop ] && jq -e '.state=="completed" and .exit==0' <<< "$result" >/dev/null; then return 0; fi
            op=$(jq -er .operation <<< "$result") || guard_failure "invalid group receipt"
            result=$(receipt_text "$op" "$result")
        fi
        if [ "$mode" = group-stop ]; then
            jq -nc --arg receipt "$result" '{decision:"block",reason:$receipt}'
        else
            [ "$mode" != group-failure ] || event=PostToolUseFailure
            jq -nc --arg event "$event" --arg receipt "$result" '{hookSpecificOutput:{hookEventName:$event,additionalContext:$receipt}}'
        fi
        return 0
    done
}

# A PreToolUse answer that denies the file tool for <reason>.
group_deny() {  # reason
    jq -nc --arg why "$1" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$why}}' ||
        guard_failure "$1"
    exit 0
}

# Prints the first of <denied paths> (one per line) that <path> lies in,
# by identity: the deepest part of each that exists, through links, as
# device and inode numbers. <path> lies in a denied path that exists when
# that path's numbers are among those of the deepest existing part of
# <path> and each folder above it. It lies in one that does not when the
# deepest existing parts of both are one folder and the rest of <path>
# begins with the rest of the denied path, compared case-folded, as APFS
# compares names. Exit 0: it lies in the printed path; 1: in none; 3: it
# is a file with more than one link; 4: it is neither a folder nor a
# regular file; anything else: a path cs cannot resolve (relative, with .
# or .. or //, or through a dangling link).
group_denied() {  # path, denied paths
    perl -MCwd=realpath -MUnicode::Normalize=NFD -e '
      use feature "fc";
      my ($target, $entries) = @ARGV;
      sub split_existing {
        my ($p) = @_;
        return unless $p =~ m{^/} && $p !~ m{(?:^|/)\.{1,2}(?:/|$)|//};
        my $rest = "";
        while (!lstat $p) {
          return unless $!{ENOENT} && $p =~ s{(/[^/]+)$}{};
          $rest = $1.$rest;
          $p = "/" if $p eq "";
        }
        my $real = realpath($p);
        return unless defined $real;
        return ($real, $rest);
      }
      sub id_chain {
        my ($p) = @_;
        my @ids;
        while (1) {
          my @s = stat $p or return;
          push @ids, "$s[0]:$s[1]";
          last if $p eq "/";
          $p =~ s{/[^/]*$}{};
          $p = "/" if $p eq "";
        }
        return @ids;
      }
      sub folded { my ($s) = @_; utf8::decode($s); return fc(NFD($s)); }
      my ($real, $rest) = split_existing($target) or exit 2;
      my @chain = id_chain($real) or exit 2;
      my %in = map { $_ => 1 } @chain;
      my $tail = folded($rest);
      for my $entry (split /\n/, $entries) {
        my ($entry_real, $entry_rest) = split_existing($entry) or exit 2;
        my ($id) = id_chain($entry_real) or exit 2;
        my $hit;
        if ($entry_rest eq "") {
          $hit = $in{$id};
        } elsif ($id eq $chain[0]) {
          my $name = folded($entry_rest);
          $hit = $tail eq $name || index($tail, "$name/") == 0;
        }
        if ($hit) { print $entry; exit 0 }
      }
      if ($rest eq "") {
        my @s = stat $real or exit 2;
        exit 4 unless -d _ || -f _;
        exit 3 if -f _ && $s[3] > 1;
      }
      exit 1;
    ' -- "$@"
}

# group-pre: before each Write, Edit or NotebookEdit of group <group>'s
# claude, deny a write into any path the sandbox of its launch settings
# ($sessions/.groups/launch/<group>/settings.json) denies (design 3.3, F68).
# File tools ignore the sandbox, and their deny rules match path strings by
# letter case where APFS does not, so the target is matched by identity
# (group_denied). A write elsewhere gets no output. Launch settings that
# are missing, a link or unreadable, a tool input with no file path, a path
# that is not absolute and a path cs cannot resolve all deny.
group_pre() {  # mode, sessions root, group, nonce
    local sessions=$2 group=$3 settings input entries paths path hit rc
    settings="$sessions/.groups/launch/$group/settings.json"
    command -v jq >/dev/null 2>&1 || guard_failure "jq unavailable"
    input=$(cat) || guard_failure "unreadable callback"
    [ -f "$settings" ] && [ ! -L "$settings" ] ||
        group_deny "$group's launch settings $settings are missing or a link, so its claude may write no file"
    entries=$(jq -er '.sandbox.filesystem.denyWrite
        | select(type == "array" and length > 0 and all(.[]; type == "string" and startswith("/") and (test("[[:cntrl:]]") | not)))
        | .[]' "$settings" 2>/dev/null) ||
        group_deny "$group's launch settings $settings list no denied paths cs can read, so its claude may write no file"
    paths=$(jq -er '[.tool_input.file_path, .tool_input.notebook_path] | map(strings)
        | select(length > 0 and all(.[]; length > 0 and (test("[[:cntrl:]]") | not)))
        | .[]' <<< "$input" 2>/dev/null) ||
        group_deny "the tool names no file path cs can check, so $group's claude may not run it"
    while IFS= read -r path; do
        case "$path" in
            /*) ;;
            *) group_deny "$path is not an absolute path, so $group's claude may not write it" ;;
        esac
        rc=0
        hit=$(group_denied "$path" "$entries") || rc=$?
        case "$rc" in
            0) group_deny "$path lies in $hit, which $group's claude may not write" ;;
            1) ;;
            3) group_deny "$path is a file with more than one link, so $group's claude may not write it" ;;
            4) group_deny "$path is neither a folder nor a regular file, so $group's claude may not write it" ;;
            *) group_deny "cs cannot resolve $path, so $group's claude may not write it" ;;
        esac
    done <<< "$paths"
}

case "${1:-}" in
    group-pre)
        [ "$#" = 4 ] || guard_failure "invalid callback arguments"
        group_pre "$@"
        exit 0 ;;
    group-post|group-failure|group-stop)
        [ "$#" = 4 ] || guard_failure "invalid callback arguments"
        group_drain "$@"
        exit 0 ;;
esac
[ "$#" = 10 ] || guard_failure "invalid callback arguments"
command -v jq >/dev/null 2>&1 || guard_failure "jq unavailable"
mode=$1 session=$2 requests=$3 claim=$4

drain() {
    local request result conversation op rc=0 event=PostToolUse
    [ ! -L "$requests" ] || exit 1
    for request in "$requests"/*; do
        [ -e "$request" ] || [ -L "$request" ] || continue
        case "${request##*/}" in .*) continue ;; esac
        local input
        input=$(cat) || guard_failure "unreadable callback"
        conversation=$(jq -r '.session_id // empty' <<< "$input") || guard_failure "invalid callback"
        local errors
        errors=$(mktemp "${TMPDIR:-/tmp}/fence-errors.XXXXXX") || guard_failure "cannot capture runner diagnostic"
        result=$(CS_SESSIONS_ROOT="$sessions" CS_FENCE_CLAIM="$claim" CS_FENCE_GENERATION="$gen" \
            CS_REQUEST_LAUNCH="$launch" CS_REQUEST_NONCE="$nonce" CS_REQUEST_SESSION="$conversation" \
            cs -commit-requests "$session" 2>"$errors") || rc=$?
        if [ "$rc" != 0 ] && [ -s "$errors" ]; then
            result=$(head -c 2048 "$errors")
        fi
        unlink "$errors" || guard_failure "cannot remove runner diagnostic"
        if [ "$mode" = stop ] && jq -e '.stop_hook_active == true' <<< "$input" >/dev/null; then return 0; fi
        if [ "$rc" = 0 ] && [ -z "$result" ]; then return 0; fi
        if [ "$rc" != 0 ]; then
            [ "$result" != pending ] || return 0
            [ -n "$result" ] || result="$session request ${request##*/}: runner failed with exit $rc"
            result=$(jq -nc --arg why "${result:0:2048}" '{state:"refused",diagnostic:$why}')
        fi
        if [ "$mode" = stop ] && jq -e '.state=="completed" and .exit==0' <<< "$result" >/dev/null; then return 0; fi
        op=$(jq -r '.operation // empty' <<< "$result") || guard_failure "invalid receipt"
        [ -z "$op" ] || result=$(receipt_text "$op" "$result")
        if [ "$mode" = stop ]; then
            jq -nc --arg receipt "$result" '{decision:"block",reason:$receipt}'
        else
            [ "$mode" != failure ] || event=PostToolUseFailure
            jq -nc --arg event "$event" --arg receipt "$result" '{hookSpecificOutput:{hookEventName:$event,additionalContext:$receipt}}'
        fi
        return 0
    done
}

deny() {
    local response
    response=$(jq -nc --arg why "$label: $1" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$why}}') ||
        guard_failure "$label: $1"
    [ -n "$response" ] || guard_failure "$label: $1"
    printf '%s\n' "$response"
    exit 0
}

# Resolve existing components, including the final file. Missing suffixes
# must be ordinary names. Links and ambiguous hard links need review.
within_grant() {
    perl -MCwd=realpath -e '
      my ($p,@roots)=@ARGV;
      exit 1 unless $p =~ m{^/} && $p !~ m{(?:^|/)\.{1,2}(?:/|$)|//|[\x00-\x1f]};
      my $suffix="";
      while (!lstat $p) {
        exit 1 unless $!{ENOENT} && $p =~ s{(/[^/]+)$}{};
        $suffix=$1.$suffix;
      }
      exit 1 if -l _ || (! -d _ && (! -f _ || (stat _)[3]>1));
      my $real=realpath($p);
      exit 1 unless defined $real && $real eq $p;
      $real.=$suffix;
      for (@roots) {
        exit 0 if $real eq $_ || index($real,"$_/")==0;
      }
      exit 1;
    ' -- "$@"
}

generation=$5 folder=$6 sessions=$7 launch=$8
dir=${claim%/*}
label="${dir##*/}"
label=${label/@//}
[ -f "$claim" ] && [ ! -L "$claim" ] || deny "claim closed"
root="" writes="" group="" job="" gen="" member=""
grants=("$folder/.cs/memory" "$folder/.cs/plans" "$requests")
while IFS= read -r line; do
    case "$line" in
        "path: "*) root=${line#path: } ;;
        "member: "*) member=${line#member: } ;;
        "group: "*) group=${line#group: } ;;
        "job: "*) job=${line#job: } ;;
        "generation: "*) gen=${line#generation: } ;;
        "write: "*) w=${line#write: }; grants+=("$root/${w%/}"); writes="$writes $w" ;;
    esac
done < "$claim"
label="$group/$job writes:$writes"
outcome="$sessions/$group/.cs/local/jobs/$job/outcome"
[ -n "$root" ] && [ -n "$writes" ] && [ "$member" = "$session" ] &&
    [ "$gen" = "$generation" ] && [ "$folder" -ef "$sessions/$session" ] &&
    [ -f "$dir/taken" ] && [ ! -e "$outcome" ] && [ ! -L "$outcome" ] || deny "inactive claim"
[ ! -L "$dir/taken" ] && [ -n "$launch" ] || deny "missing launch"
taken_session="" taken_gen="" taken_launch=""
while IFS= read -r line; do
    case "$line" in
        "session: "*) taken_session=${line#session: } ;;
        "generation: "*) taken_gen=${line#generation: } ;;
        "launch: "*) taken_launch=${line#launch: } ;;
    esac
done < "$dir/taken"
[ "$taken_session" = "$session" ] && [ "$taken_gen" = "$gen" ] &&
    [ "$taken_launch" = "$launch" ] || deny "stale take"
nonce=${10}
[ -n "$nonce" ] && [ -f "$dir/fence.launch" ] && [ ! -L "$dir/fence.launch" ] &&
    [ "$(<"$dir/fence.launch")" = "$nonce" ] || deny "superseded launch"
ready="$dir/fence.ready"
scratch="$requests/.probe-$gen"
denied_target="$9/.probe-$gen"
printf -v probe ': %q && echo %q > %q && echo scratch-ok && (set -C; echo probe > %q)' "$nonce" "$gen" "$scratch" "$denied_target"
if [ ! -f "$ready" ] || [ -L "$ready" ] || [ "$(<"$ready")" != "$nonce" ]; then
    check_probe() {
        jq -e --arg cmd "$probe" --arg mode "$mode" '
          .tool_name=="Bash" and (.tool_input |
            del(.description,.timeout)=={command:$cmd}
            and ((has("description")|not) or (.description|type=="string"))
            and ((has("timeout")|not) or (.timeout|type=="number")))
          and (if $mode=="failure" then
            .is_interrupt==false and (.error | (split("\n")|index("scratch-ok")!=null) and test("operation not permitted";"i"))
          elif $mode=="post" then
            (.tool_response.stdout|rtrimstr("\n")=="scratch-ok")
            and (.tool_response.stderr|test("operation not permitted";"i"))
          else true end)' >/dev/null
    }
    case "$mode" in
        pre)
            # Claude Code cannot check a command with set -C before it runs and
            # asks the user about it, unless a hook allows it. This is the one
            # command the guard allows: the sandbox still holds it, and deny
            # rules still apply.
            check_probe ||
                deny "run the fence check first. It is cs's own test of this window's sandbox: the first write lands and the second, into .git, must be refused. Run the last line as one Bash call, exactly as written with nothing added, then make this call again."$'\n'"$probe"
            echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"the fence check"}}'
            ;;
        post|failure)
            if check_probe &&
                [ -f "$scratch" ] && [ ! -L "$scratch" ] && [ "$(<"$scratch")" = "$gen" ] &&
                [ ! -e "$denied_target" ] && [ ! -L "$denied_target" ]; then
                (set -C; printf '%s\n' "$nonce" > "$ready")
            else
                echo '{"decision":"block","reason":"Fence check failed. Tools remain closed."}'
            fi ;;
        stop)
            if jq -e '.stop_hook_active == true' >/dev/null; then exit 0; fi
            echo '{"decision":"block","reason":"Fence check incomplete."}' ;;
        *) exit 2 ;;
    esac
    exit 0
fi

case "$mode" in
    post|failure|stop) drain ;;
    pre)
        input=$(cat)
        tool=$(jq -er .tool_name <<< "$input") || deny "missing tool"
        case "$tool" in
            Bash) jq -e '(.tool_input.dangerouslyDisableSandbox // false)==false' <<< "$input" >/dev/null || deny "sandbox required"; exit 0 ;;
            Read|Glob|Grep) exit 0 ;;
            NotebookEdit) field=notebook_path ;;
            Write|Edit) field=file_path ;;
            *) deny "unapproved tool" ;;
        esac
        path=$(jq -er --arg field "$field" '.tool_input[$field] | strings | select(length>0 and (test("[[:cntrl:]]")|not))' <<< "$input") || deny "missing or invalid path"
        case "$path" in /*) ;; *) deny "absolute path required" ;; esac
        case "$path/" in
            "$folder/.cs/"*) grants=("$folder/.cs/memory" "$folder/.cs/plans" "$requests") ;;
            "$folder/."[cC][sS]/*|"$folder/."[cC][lL][aA][uU][dD][eE]/*|"$root/."[gG][iI][tT]/*)
                deny "protected metadata" ;;
        esac
        within_grant "$path" "${grants[@]}" || deny "outside write set"
        ;;
    *) exit 2 ;;
esac
