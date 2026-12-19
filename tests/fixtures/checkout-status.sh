#!/usr/bin/env bash
# ABOUTME: Builds the cs -checkouts fixture under <root> with cs's own writers: group studio,
# ABOUTME: an abandoned fenced take on game, an unresolved operation on art, a pending request, a group operation.
#
# Usage: checkout-status.sh <root> <cs>
#   <root> is an empty sessions root, <cs> the cs whose -group job-close parks
#   the operation. The caller supplies a scratch HOME. The script exits 1,
#   naming what went wrong, unless the close printed the unresolved sentence
#   lib/54-groups.sh's _job_close_pending prints, so the fixture proves it
#   reaches the parked state before any reader looks at it.
#
# What it leaves:
#   studio  a session with two fenced write jobs: paint (member game, write
#           paint/) and sound (member art, write sound/)
#   game    a session that is its own git repository. Job paint holds a
#           fenced reservation on it and game's taker token, and was never
#           taken: an abandoned launch
#   art     a session that is its own git repository. Its operation store
#           holds an active operation that names job sound and is marked
#           unresolved, and that operation's bound journal entry <L1>.1.
#           Job sound is closed as abandoned and its claim and token are gone
#   <L2>.1  a journal entry in art's store with a request and no intent, for
#           a launch no claim holds
#   .groups/requests/studio/<nonce>.1  a group operation with an intent and
#           no receipt
set -euo pipefail

[ "$#" = 2 ] || { printf 'Usage: %s <root> <cs>\n' "${0##*/}" >&2; exit 2; }
lib="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../lib" && pwd -P)"
root=$(cd -P -- "$1" && pwd -P)
cs=$2

# The close runs a real cs: it must read this root alone, as no session and
# no group launch, and find no repository above the root once art's .git is
# set aside.
unset CLAUDE_SESSION_NAME CLAUDE_SESSION_DIR CLAUDE_SESSION_META_DIR CS_GROUP_LAUNCH \
    CS_FENCE_CLAIM CS_SPAWN_TOKEN GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export CS_SESSIONS_ROOT="$root" GIT_CEILING_DIRECTORIES="$root" CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1
export CS_TRANSCRIPTS_DIR="$HOME/claude-projects"
mkdir -p "$CS_TRANSCRIPTS_DIR"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/checkout-status.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
# A ps whose machine-wide scan lists no process, as tests/test_lib.sh's
# stub does: no session counts as running in a checkout.
cat > "$scratch/ps" <<'PSSTUB'
#!/bin/sh
for _arg in "$@"; do
    case "$_arg" in
        -*A*o|-Ao|args=) exec true ;;
    esac
done
exec /bin/ps "$@"
PSSTUB
chmod +x "$scratch/ps"
export CS_PS_BIN="$scratch/ps"

SESSIONS_ROOT="$root"
# shellcheck source=../../lib/02-shared.sh
source "$lib/02-shared.sh"
# shellcheck source=../../lib/25-deps.sh
source "$lib/25-deps.sh"
# shellcheck source=../../lib/54-groups.sh
source "$lib/54-groups.sh"
# shellcheck source=../../lib/54-checkouts.sh
source "$lib/54-checkouts.sh"
# shellcheck source=../../lib/54-requests.sh
source "$lib/54-requests.sh"
error() { printf 'checkout-status fixture: %s\n' "$1" >&2; exit 1; }
warn() { printf '%s\n' "$1" >&2; }
cs_session_running() { return 1; }

_session() {  # name
    mkdir -p "$root/$1/.cs/memory" "$root/$1/.cs/local"
    printf '# Session: %s\n' "$1" > "$root/$1/.cs/README.md"
    printf '# Session\n' > "$root/$1/CLAUDE.md"
}

_session_with_git() {  # name
    _session "$1"
    printf '.cs/local/\n*.lock\n' > "$root/$1/.gitignore"
    git -C "$root/$1" init -q
    git -C "$root/$1" add -A
    git -C "$root/$1" -c user.name=cs-test -c user.email=cs-test@example.com commit -q -m init
}

# A fenced reservation of job studio/<job> on <member>'s checkout and the
# member's taker token, as a spawn makes them before the take. Prints the
# claim's ref.
_reserve() {  # job, member, write
    local rec key top ref generation member_id
    rec=$(cs_checkout_key "$root/$2") || error "cannot key $2"
    key="${rec%%$'\037'*}"
    top="${rec#*$'\037'}"
    printf '%s\0' "$3" > "$scratch/$1.grant"
    ( _claim_publish "$key" "$top" studio "$1" "$2" --fenced "$scratch/$1.grant" ) || exit 1
    ref="$key/fenced/studio@$1"
    generation=$(_claim_generation "$root/.checkouts/$ref") || error "no generation for $ref"
    member_id=$(sed -n 's/^member-id: //p' "$root/.checkouts/$ref/claim")
    ( _claim_reserve_taker "$2" "$ref" "$generation" "$member_id" ) || exit 1
    printf '%s\n' "$ref"
}

mkdir -p "$root"
_session studio
_session_with_git game
_session_with_git art
created=2026-12-19T10:00:00Z
mkdir -p "$root/studio/.cs/local/jobs/paint" "$root/studio/.cs/local/jobs/sound"
_job_text game write no "$created" yes "" "" paint/ > "$root/studio/.cs/local/jobs/paint/job"
_job_text art write no "$created" yes "" "" sound/ > "$root/studio/.cs/local/jobs/sound/job"

# 2. The abandoned launch on game: a reservation and a token, no take.
_reserve paint game paint/ > /dev/null

# 3. An interrupted commit of job sound on art, staged as
# _commit_paths_intent writes it, with its bound journal entry.
ref=$(_reserve sound art sound/)
art_top=$(sed -n 's/^path: //p' "$root/.checkouts/$ref/claim")
generation=$(_claim_generation "$root/.checkouts/$ref")
store=$(_claim_operation_store "${ref%%/*}") || error "cannot make the operation store for $ref"
l1=$(_claim_new_generation)
l2=$(_claim_new_generation)
op=$(_claim_new_generation)
mkdir -m 700 -- "$store/$op" "$store/requests" "$store/requests/$l1.1" "$store/requests/$l2.1"
printf '{"action":"commit"}\n' > "$store/requests/$l1.1/request"
printf '{"action":"commit"}\n' > "$store/requests/$l2.1/request"
parent=$(git -C "$art_top" rev-parse HEAD)
cp "$root/.checkouts/$ref/claim" "$store/$op/claim"
printf '%s.1\n' "$l1" > "$store/$op/request-id"
printf 'sound' > "$store/$op/message"
printf '%s\n%s\n%s\n%s\n' "$(git -C "$art_top" symbolic-ref HEAD)" "$parent" "$ref" "$generation" > "$store/$op/intent"
printf 'reviewed: -\n' >> "$store/$op/intent"
cs_write_atomic "$store/active" printf '%s\n' "$op" || error "cannot write $store/active"
_request_bind_active "$store/$op" || error "cannot bind $l1.1 to operation $op"

# The close finds no git in art, so it takes no commit lock and parks the
# operation it cannot settle, then releases the claim and the token.
mv -- "$art_top/.git" "$scratch/art.git"
rc=0
said=$(CLAUDE_SESSION_NAME=studio CLAUDE_SESSION_DIR="$root/studio" CLAUDE_SESSION_META_DIR="$root/studio/.cs" \
    "$cs" -group job-close sound --as abandoned 2>&1 > /dev/null) || rc=$?
mv -- "$scratch/art.git" "$art_top/.git"
expected="Fenced operation $op remains unresolved. Before the next take on art, review HEAD in $art_top and run cs -commit-paths --job studio/sound --accept-head."
if [ "$rc" != 0 ] || [ "$said" != "$expected" ]; then
    printf 'checkout-status fixture: the close of studio/sound (exit %s) did not park operation %s; it printed:\n%s\n' "$rc" "$op" "$said" >&2
    exit 1
fi

# 5. A group operation the runner began and never finished.
mkdir -p "$root/.groups/requests"
mkdir -m 700 -- "$root/.groups/requests/studio"
gid="$(_claim_new_generation).1"
mkdir -m 700 -- "$root/.groups/requests/studio/$gid"
_request_begin "$root/.groups/requests/studio/$gid" msg || error "cannot begin group operation $gid"
