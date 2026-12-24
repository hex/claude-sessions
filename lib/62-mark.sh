# ABOUTME: cs -mark: writes the two marks the hooks and the cs mod act on once a skill has run.
# ABOUTME: pending-handoff names the handoff the next /clear loads; wrapped, the conversation a /wrap finished in.

# The file mark <kind> lives in. The handoff's lies beside the session's
# private files, so in the vault of an encrypted session; the wrap's is
# always in .cs/local, where the mod reads it.
_mark_file() {  # kind
    local dir="$CLAUDE_SESSION_META_DIR/local"
    [ "$1" = handoff ] || { printf '%s\n' "$dir/wrapped"; return; }
    dir=$(cs_private_dir "$CLAUDE_SESSION_META_DIR") ||
        error "cs -mark handoff: .cs/private is locked; mount the session's vault, then retry"
    printf '%s\n' "$dir/pending-handoff"
}

# Refuses a mark its readers must not act on. They run outside a group's
# sandbox and take a marker's text for a file name, so a handoff is a
# regular file of the session's own store that no /clear has used, under a
# name with no blank, as the Stop hook drops blanks from what it reads. A
# finished wrap names the conversation the session's state names.
_mark_check() {  # kind, value
    local store now
    case "$#:${1:-}" in
        2:handoff)
            case "$2" in
                *[[:space:]]*) false ;;
                *) _cs_is_plain_name "$2" ;;
            esac || error "cs -mark handoff: '$(_cs_plain_name "$2" 160)' is not a plain file name"
            store=$(cs_handoff_dir "$CLAUDE_SESSION_META_DIR") ||
                error "cs -mark handoff: .cs/private is locked; mount the session's vault, then retry"
            [ ! -L "$store" ] ||
                error "cs -mark handoff: .cs/${store#"$CLAUDE_SESSION_META_DIR"/} is a link; cs arms only a handoff in the session's own folder"
            [ -f "$store/$2" ] && [ ! -L "$store/$2" ] ||
                error "cs -mark handoff: $2 is no file in .cs/${store#"$CLAUDE_SESSION_META_DIR"/}"
            _handoff_is_unconsumed "$store/$2" || error "cs -mark handoff: $2 is not an unconsumed handoff" ;;
        2:wrapped)
            [[ "$2" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] ||
                error "cs -mark wrapped: '$(_cs_plain_name "$2" 160)' is not a conversation id"
            now=$(_read_local_state "$CLAUDE_SESSION_META_DIR/local/state" claude_session_id)
            [ "$now" = "$2" ] || error "cs -mark wrapped: $2 is not this session's conversation, ${now:-none}" ;;
        *) error "Usage: cs -mark handoff <file name> | wrapped <conversation id>" ;;
    esac
}

_mark_said() {  # kind, value
    if [ "$1" = handoff ]; then echo "armed: $2"; else echo "wrapped: $2"; fi
}

run_mark() {  # kind, value
    local file
    # A claude no cs launch started has no session in its environment; the
    # skills run this from the session root.
    [ -n "${CLAUDE_SESSION_META_DIR:-}" ] || local CLAUDE_SESSION_META_DIR="$PWD/.cs"
    cmd_vet_session "${CLAUDE_SESSION_META_DIR%/.cs}"
    _mark_check "$@"
    if [ -n "${_GROUP_SUBMIT:-}" ]; then _group_submit mark "$1" "$2"; return; fi
    file=$(_mark_file "$1") || exit 1
    cs_mkdir_inside "${file%/*}" && cs_write_atomic "$file" printf '%s\n' "$2" ||
        error "cs -mark $1: could not write .cs/${file#"$CLAUDE_SESSION_META_DIR"/}"
    _mark_said "$1" "$2"
}

# A group's request whose runner stopped before the receipt. The mark may
# have been written, used by a /clear and taken away since, so this only
# reads whether it stands.
_mark_replay() {  # kind, value
    local file
    file=$(_mark_file "$1") || exit 1
    [ -f "$file" ] && [ "$(cat "$file")" = "$2" ] ||
        error "cs -mark $1 $(_cs_plain_name "$2" 160) was interrupted before the mark was written, or the mark is gone since; run it again"
    _mark_said "$1" "$2"
}
