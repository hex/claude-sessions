#!/usr/bin/env bash
# ABOUTME: Runs one command with a disposable HOME and a pinned clone of cs.
# ABOUTME: Rejects shadowed cs and blocks python3 unless a stub is supplied.
set -euo pipefail

usage='Usage: tests/probe.sh --clone <path> [--stub-dir <dir>] -- <command ...>'
fail() { echo "probe: $1" >&2; exit 2; }
clone=""
stub=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --help) echo "$usage"; exit 0 ;;
        --clone|--stub-dir)
            [ -n "${2:-}" ] || fail "$1 needs a directory"
            case "$2" in -*|*:*) fail "invalid directory $2" ;; esac
            [ -d "$2" ] || fail "not a directory: $2"
            dir=$(cd "$2" && pwd)
            if [ "$1" = --clone ]; then clone=$dir; else stub=$dir; fi
            shift 2 ;;
        --) shift; break ;;
        *) fail "unknown argument $1" ;;
    esac
done
[ -n "$clone" ] && [ "$#" -gt 0 ] || fail "$usage"

# env treats a leading assignment as another setting, not a command.
case "$1" in *=*) fail "expected a command, got $1" ;; esac
home=$(mktemp -d "${TMPDIR:-/tmp}/cs-probe.XXXXXX")
trap 'rm -rf "$home"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$home/sessions" "$home/guard"
cat > "$home/guard/python3" <<'GUARD'
#!/bin/sh
echo 'probe: /usr/bin/python3 is not allowed; put a python3 in --stub-dir' >&2
exit 127
GUARD
chmod +x "$home/guard/python3"

path="${stub:+$stub:}$home/guard:$clone/bin"
for dir in /usr/bin /bin /usr/sbin /sbin /opt/homebrew/bin; do
    if [ -f "$dir/cs" ] && [ -x "$dir/cs" ]; then continue; fi
    path="$path:$dir"
done
cs=$(PATH="$path" command -v cs || true)
[ "$cs" = "$clone/bin/cs" ] || fail "cs resolves to ${cs:-nothing}, expected $clone/bin/cs"
settings=(HOME="$home" CS_SESSIONS_ROOT="$home/sessions" CS_BIN="$cs" PATH="$path")
if [ "${LANG+x}" ]; then settings+=("LANG=$LANG"); fi
if [ "${TMPDIR+x}" ]; then settings+=("TMPDIR=$TMPDIR"); fi
/usr/bin/env -i "${settings[@]}" "$@"
