#!/usr/bin/env bash
# ABOUTME: Tests for the installer's offer to bind the rotate/wrap keys in Claude Code's keybindings.json.
# ABOUTME: Isolates HOME to a tmpdir per install; kept apart from test_install.sh so neither outgrows run_all's suite time limit.

# Each test runs a whole install, so run_all.sh weighs this suite as
# test_install.sh does when it splits shards and orders its queue.
# run_all-weight: 2

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"

INSTALL_SH="$SCRIPT_DIR/../install.sh"
# The installer's rotate/wrap keys question, as an expect -re pattern.
_ROTATE_WRAP_ASK_RE='Ctrl\+X R.*\[y/n\]'
# The installer's offer to add the cs -shell-init line, as an expect -re pattern.
_SHELL_INIT_ASK_RE='Add them to .*\[y/n\]'
# The installer's offer to install ripgrep, which asks only on a host with no
# rg on PATH, as an expect -re pattern.
_RIPGREP_ASK_RE='Install ripgrep\? \[y/N\]'

# Override teardown: also reset HOME if a test set it.
teardown() {
    if [[ -n "$TEST_TMPDIR" ]] && [[ -d "$TEST_TMPDIR" ]]; then
        rm -rf "$TEST_TMPDIR"
    fi
    unset CS_SESSIONS_ROOT CLAUDE_CODE_BIN CS_TRANSCRIPTS_DIR XDG_CONFIG_HOME
}

# ============================================================================
# Rotate/wrap keys: the installer offers, once per machine, to bind Ctrl+X R
# to /rotate, Ctrl+X W to /wrap, and Ctrl+X 1 / Ctrl+X 2 to the cs band's
# keys in Claude Code's keybindings.json, and replaces the Option+1 / Option+2
# bindings an older cs wrote.
# ============================================================================

# cs's blocks, as `jq -c` prints them: the two command keys in the Chat
# context, where Claude Code wants command bindings, and the two band
# chords in Global, where the cs mod reads them.
_OK_CHAT_BLOCK='{"context":"Chat","bindings":{"ctrl+x r":"command:rotate","ctrl+x w":"command:wrap"}}'
_OK_GLOBAL_BLOCK='{"context":"Global","bindings":{"ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}'
_OK_CS_BLOCKS="$_OK_CHAT_BLOCK,$_OK_GLOBAL_BLOCK"

_need_expect() {
    require_tool expect
}

# Run install.sh on a pty, declining the status line so the rotate/wrap keys
# question is the only one that decides what reaches keybindings.json, and
# answering that question with the given key. Extra VAR=value arguments go to
# the installer's environment. The transcript lands in $TEST_TMPDIR/<label>.out;
# returns the installer's exit status.
_install_answering_rotate_wrap_keys() {  # label, home, answer, [VAR=value...]
    local label="$1" home="$2" ans="$3"; shift 3
    local exp="$TEST_TMPDIR/$label.exp"
    cat > "$exp" <<EXPECT
set timeout 120
log_file -noappend $TEST_TMPDIR/$label.out
spawn env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME=$home $* bash $INSTALL_SH
expect {
    -re {status line.*\[Y/n\]} { send "n"; exp_continue }
    -re {$_ROTATE_WRAP_ASK_RE} { send "$ans"; exp_continue }
    -re {$_SHELL_INIT_ASK_RE} { send "n"; exp_continue }
    -re {$_RIPGREP_ASK_RE} { send "n"; exp_continue }
    eof
}
catch wait result
exit [lindex \$result 3]
EXPECT
    expect -f "$exp" >/dev/null 2>&1
}

# 1. No keybindings.json: a yes creates it holding exactly cs's two blocks,
# Chat before Global, and the answer is recorded for the next install.
test_rotate_wrap_keys_yes_creates_the_file_with_only_cs_blocks() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-create" staged="$TEST_TMPDIR/path-ok-create"
    mkdir -p "$home"
    # With no rg on PATH the ripgrep offer comes last, so the arm that answers
    # it is seen to fire.
    _stage_ripgrep_offer_path "$staged" || return 1
    PATH="$staged/pm:$staged/bin" _install_answering_rotate_wrap_keys ok-create "$home" y \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_file_exists "$home/.config/cs/ripgrep-declined" "the ripgrep offer showed and took the no" || return 1
    assert_eq "{\"bindings\":[$_OK_CS_BLOCKS]}" "$(jq -c . "$home/.claude/keybindings.json" 2>&1)" \
        "a new keybindings.json holds exactly cs's blocks" || return 1
    assert_eq "yes" "$(cat "$home/.config/cs/option-keys" 2>&1)" "the yes is recorded" || return 1
}

# 2. The user's existing Chat block takes the two command keys and their
# existing Global block the two chords, each beside the user's own; every
# other key is kept, and no second block of either context appears.
test_rotate_wrap_keys_merge_into_the_existing_blocks() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-merge"
    mkdir -p "$home/.claude"
    printf '%s\n' '{"$schema":"https://example.com/kb.json","bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos"}}]}' \
        > "$home/.claude/keybindings.json"
    _install_answering_rotate_wrap_keys ok-merge "$home" y \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq '{"$schema":"https://example.com/kb.json","bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor","ctrl+x r":"command:rotate","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        "$(jq -c . "$home/.claude/keybindings.json" 2>&1)" \
        "the command keys join the user's Chat block, the chords their Global block, and nothing else changes" || return 1
}

# 3. A key the user already binds, in any context, is never overwritten: it is
# left as it is and named in a warning, and the other keys are still added.
test_rotate_wrap_keys_never_overwrite_a_user_binding() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-conflict"
    mkdir -p "$home/.claude"
    printf '%s\n' '{"bindings":[{"context":"Chat","bindings":{"ctrl+x r":"chat:submit"}}]}' \
        > "$home/.claude/keybindings.json"
    _install_answering_rotate_wrap_keys ok-conflict "$home" y \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"ctrl+x r":"chat:submit","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        "$(jq -c . "$home/.claude/keybindings.json" 2>&1)" \
        "ctrl+x r keeps the user's action and the other keys are added" || return 1
    grep -q 'ctrl+x r.*chat:submit' "$TEST_TMPDIR/ok-conflict.out" \
        || { echo "  FAIL: no warning naming ctrl+x r and its current action"; return 1; }
}

# 4. A file cs cannot read as {"bindings":[...]} is refused and left byte for
# byte as it was, with no temp file beside it, and the message names it.
test_rotate_wrap_keys_refuse_an_unparseable_file() {
    _need_expect || return $?
    local body i=0
    for body in '{"bindings": [' '{"bindings":{"alt+3":"command:x"}}'; do
        i=$((i + 1))
        local home="$TEST_TMPDIR/home-ok-bad$i" kb
        kb="$home/.claude/keybindings.json"
        mkdir -p "$home/.claude"
        printf '%s\n' "$body" > "$kb"
        cp "$kb" "$TEST_TMPDIR/bad$i.orig"
        _install_answering_rotate_wrap_keys "ok-bad$i" "$home" y \
            || { echo "  FAIL: install.sh exited non-zero on case $i"; return 1; }
        cmp -s "$TEST_TMPDIR/bad$i.orig" "$kb" \
            || { echo "  FAIL: case $i: the file was changed"; return 1; }
        grep -qF "$kb" "$TEST_TMPDIR/ok-bad$i.out" \
            || { echo "  FAIL: case $i: the refusal does not name $kb"; return 1; }
        assert_eq "$kb" "$(find "$home/.claude" -maxdepth 1 -name '*keybindings*')" \
            "case $i: no temp file is left beside it" || return 1
    done
}

# 5. A no leaves the file alone and is remembered: the next install, on a
# terminal too, does not ask again.
test_rotate_wrap_keys_decline_is_remembered() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-no" kb
    kb="$home/.claude/keybindings.json"
    mkdir -p "$home/.claude"
    printf '%s\n' '{"bindings":[{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos"}}]}' > "$kb"
    cp "$kb" "$TEST_TMPDIR/no.orig"
    _install_answering_rotate_wrap_keys ok-no1 "$home" n \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    cmp -s "$TEST_TMPDIR/no.orig" "$kb" || { echo "  FAIL: a no changed the file"; return 1; }
    assert_eq "no" "$(cat "$home/.config/cs/option-keys" 2>&1)" "the no is recorded" || return 1
    grep -q 'Ctrl+X R.*\[y/n\]' "$TEST_TMPDIR/ok-no1.out" \
        || { echo "  FAIL: the first install never asked"; return 1; }
    _install_answering_rotate_wrap_keys ok-no2 "$home" y \
        || { echo "  FAIL: the second install exited non-zero"; return 1; }
    if grep -q 'Ctrl+X R.*\[y/n\]' "$TEST_TMPDIR/ok-no2.out"; then
        echo "  FAIL: the second install asked again"; return 1
    fi
    cmp -s "$TEST_TMPDIR/no.orig" "$kb" || { echo "  FAIL: the second install changed the file"; return 1; }
}

# 6. With no terminal there is no one to ask: nothing is written, nothing is
# recorded, and one line says how to be asked.
test_rotate_wrap_keys_non_interactive_writes_nothing_and_says_how() {
    local home="$TEST_TMPDIR/home-ok-pipe"
    mkdir -p "$home"
    env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" bash "$INSTALL_SH" \
        < /dev/null > "$TEST_TMPDIR/ok-pipe.out" 2>&1 \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_file_not_exists "$home/.claude/keybindings.json" "no keybindings.json without a terminal" || return 1
    assert_file_not_exists "$home/.config/cs/option-keys" "no answer recorded without a terminal" || return 1
    assert_eq "1" "$(grep -c 'Ctrl+X R' "$TEST_TMPDIR/ok-pipe.out")" "exactly one line mentions Ctrl+X R" || return 1
    # The whole line: the installer's notes sit in the three-space gutter
    # behind a dot, like every other line it prints.
    grep -qxF '   · Rotate/wrap keys: not bound. To bind Ctrl+X R to /rotate, Ctrl+X W to /wrap and Ctrl+X 1/2 to the cs band, run cs -update in a terminal.' \
        "$TEST_TMPDIR/ok-pipe.out" || { echo "  FAIL: the hint line is missing, reworded or out of the gutter"; return 1; }
}

# 7. Installing again after a yes, with or without a terminal, changes nothing.
test_rotate_wrap_keys_reinstall_after_yes_is_idempotent() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-again" kb
    kb="$home/.claude/keybindings.json"
    mkdir -p "$home/.claude"
    printf '%s\n' '{"bindings":[{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos"}}]}' > "$kb"
    _install_answering_rotate_wrap_keys ok-again1 "$home" y \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    cp "$kb" "$TEST_TMPDIR/again.after1"
    _install_answering_rotate_wrap_keys ok-again2 "$home" y \
        || { echo "  FAIL: the second install exited non-zero"; return 1; }
    env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" bash "$INSTALL_SH" < /dev/null > /dev/null 2>&1 \
        || { echo "  FAIL: the third install exited non-zero"; return 1; }
    cmp -s "$TEST_TMPDIR/again.after1" "$kb" || { echo "  FAIL: a re-install changed the file"; return 1; }
    assert_eq "{\"bindings\":[{\"context\":\"Global\",\"bindings\":{\"ctrl+t\":\"app:toggleTodos\",\"ctrl+x 1\":\"strip:jump1\",\"ctrl+x 2\":\"strip:jump2\"}},$_OK_CHAT_BLOCK]}" \
        "$(jq -c . "$kb" 2>&1)" "one block per context, each key once" || return 1
}

# A keybindings.json that is not a regular file, here a link to a FIFO, is
# never read on a recorded yes: install names it as it names one of a shape
# cs cannot read, leaves it as it was, and finishes.
test_rotate_wrap_keys_leave_a_keybindings_json_that_is_not_a_regular_file_unread() {
    local home="$TEST_TMPDIR/home-fifo-keys" kb rc=0 out
    kb="$home/.claude/keybindings.json"
    mkdir -p "$home/.claude" "$home/.config/cs" "$home/fifos"
    printf 'yes\n' > "$home/.config/cs/option-keys"
    mkfifo "$home/fifos/keys"
    ln -s "$home/fifos/keys" "$kb"
    _run_bounded 60 env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" bash "$INSTALL_SH" < /dev/null \
        > "$TEST_TMPDIR/fifo-keys.out" 2>&1 || rc=$?
    out=$(cat "$TEST_TMPDIR/fifo-keys.out")
    assert_eq "0" "$rc" "install exit status (142: still running after 60 s)" || { echo "$out"; return 1; }
    assert_output_contains "$out" "Rotate/wrap keys: $(_bre_literal "$kb") is not JSON with a \"bindings\" array; left as it is\. Fix it, then run cs -update\.$" \
        "the keybindings.json link is named" || { echo "$out"; return 1; }
    [ -L "$kb" ] && [ -p "$home/fifos/keys" ] || { echo "  FAIL: the link and its fifo are not left as they were"; return 1; }
}

# 8. Uninstall takes back only keys that still hold cs's values, the chords and
# an older cs's Option+1 / Option+2 alike, keeps every user binding (an
# unbinding null included), and deletes a file it leaves holding nothing.
test_rotate_wrap_keys_uninstall_removes_only_cs_values() {
    local home="$TEST_TMPDIR/home-ok-un" kb
    kb="$home/.claude/keybindings.json"
    mkdir -p "$home/.claude" "$home/.config/cs"
    printf 'yes\n' > "$home/.config/cs/option-keys"
    printf '%s\n' '{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos","ctrl+x":null,"ctrl+x r":"command:rotate","ctrl+x w":"command:other","alt+1":"command:rotate","alt+2":"chat:submit"}}]}' > "$kb"
    printf 'y\n' | env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" "$CS_BIN" -uninstall > /dev/null 2>&1 \
        || { echo "  FAIL: cs -uninstall exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos","ctrl+x":null,"ctrl+x w":"command:other","alt+2":"chat:submit"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "only ctrl+x r and alt+1, which held cs's values, are removed" || return 1

    local home2="$TEST_TMPDIR/home-ok-un2"
    mkdir -p "$home2/.claude"
    printf '%s\n' "{\"bindings\":[$_OK_CS_BLOCKS]}" > "$home2/.claude/keybindings.json"
    printf 'y\n' | env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home2" "$CS_BIN" -uninstall > /dev/null 2>&1 \
        || { echo "  FAIL: cs -uninstall exited non-zero"; return 1; }
    assert_file_not_exists "$home2/.claude/keybindings.json" "a file left with no bindings is deleted" || return 1
}

# Uninstall drops any block it leaves empty, a Chat block holding only cs's
# command keys included, and keeps a Chat block that still holds the user's
# own key beside them.
test_rotate_wrap_keys_uninstall_drops_only_the_blocks_it_empties() {
    local home="$TEST_TMPDIR/home-ok-un-chat" kb
    kb="$home/.claude/keybindings.json"
    mkdir -p "$home/.claude" "$home/.config/cs"
    printf 'yes\n' > "$home/.config/cs/option-keys"
    printf '%s\n' "{\"bindings\":[$_OK_CHAT_BLOCK,{\"context\":\"Global\",\"bindings\":{\"ctrl+t\":\"app:toggleTodos\",\"ctrl+x 1\":\"strip:jump1\",\"ctrl+x 2\":\"strip:jump2\"}}]}" > "$kb"
    printf 'y\n' | env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" "$CS_BIN" -uninstall > /dev/null 2>&1 \
        || { echo "  FAIL: cs -uninstall exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "the emptied Chat block goes, the Global block keeps the user's key" || return 1

    local home2="$TEST_TMPDIR/home-ok-un-chat2" kb2
    kb2="$home2/.claude/keybindings.json"
    mkdir -p "$home2/.claude" "$home2/.config/cs"
    printf 'yes\n' > "$home2/.config/cs/option-keys"
    printf '%s\n' "{\"bindings\":[{\"context\":\"Chat\",\"bindings\":{\"ctrl+e\":\"chat:externalEditor\",\"ctrl+x r\":\"command:rotate\",\"ctrl+x w\":\"command:wrap\"}},$_OK_GLOBAL_BLOCK]}" > "$kb2"
    printf 'y\n' | env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home2" "$CS_BIN" -uninstall > /dev/null 2>&1 \
        || { echo "  FAIL: cs -uninstall exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}}]}' \
        "$(jq -c . "$kb2" 2>&1)" "the Chat block keeps the user's key, the emptied Global block goes" || return 1
}

# 9. CLAUDE_CONFIG_DIR moves Claude Code's config, keybindings.json included.
test_rotate_wrap_keys_follow_claude_config_dir() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-cfg" cfg="$TEST_TMPDIR/claude-cfg"
    mkdir -p "$home" "$cfg"
    _install_answering_rotate_wrap_keys ok-cfg "$home" y "CLAUDE_CONFIG_DIR=$cfg" \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[$_OK_CS_BLOCKS]}" "$(jq -c . "$cfg/keybindings.json" 2>&1)" \
        "the file is written in CLAUDE_CONFIG_DIR" || return 1
    assert_file_not_exists "$home/.claude/keybindings.json" "nothing is written under ~/.claude" || return 1
}

# 10. A symlinked keybindings.json (a dotfiles manager's) is written through:
# the link stays a link, and its target takes the keys and keeps its mode.
test_rotate_wrap_keys_write_through_a_symlink() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-link" target="$TEST_TMPDIR/dotfiles/keybindings.json"
    mkdir -p "$home/.claude" "$(dirname "$target")"
    printf '%s\n' '{"bindings":[{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos"}}]}' > "$target"
    chmod 600 "$target"
    ln -s "$target" "$home/.claude/keybindings.json"
    _install_answering_rotate_wrap_keys ok-link "$home" y \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    [ -L "$home/.claude/keybindings.json" ] || { echo "  FAIL: the link was replaced by a file"; return 1; }
    assert_eq "{\"bindings\":[{\"context\":\"Global\",\"bindings\":{\"ctrl+t\":\"app:toggleTodos\",\"ctrl+x 1\":\"strip:jump1\",\"ctrl+x 2\":\"strip:jump2\"}},$_OK_CHAT_BLOCK]}" \
        "$(jq -c . "$target" 2>&1)" "the link's target takes the keys" || return 1
    assert_eq "600" "$(_file_mode "$target")" "the target keeps its mode" || return 1
}

# 11. Inside an encrypted session CLAUDE_CONFIG_DIR is the session's
# .cs/claude-config, which every other session cannot see. The keys go to the
# shell's config dir that cs recorded in CLAUDE_SECURESTORAGE_CONFIG_DIR:
# empty selects ~/.claude, a path selects that dir.
test_rotate_wrap_keys_skip_an_encrypted_sessions_config_dir() {
    _need_expect || return $?
    local home="$TEST_TMPDIR/home-ok-enc" sess="$TEST_TMPDIR/enc-sess/.cs/claude-config"
    local cfg="$TEST_TMPDIR/claude-cfg-enc"
    mkdir -p "$home" "$sess" "$cfg"
    _install_answering_rotate_wrap_keys ok-enc "$home" y \
        "CLAUDE_CONFIG_DIR=$sess" "CLAUDE_SECURESTORAGE_CONFIG_DIR=" \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[$_OK_CS_BLOCKS]}" "$(jq -c . "$home/.claude/keybindings.json" 2>&1)" \
        "an empty recorded dir writes ~/.claude/keybindings.json" || return 1
    assert_file_not_exists "$sess/keybindings.json" "nothing is written in the session's config dir" || return 1

    rm -f "$home/.config/cs/option-keys"
    _install_answering_rotate_wrap_keys ok-enc2 "$home" y \
        "CLAUDE_CONFIG_DIR=$sess" "CLAUDE_SECURESTORAGE_CONFIG_DIR=$cfg" \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[$_OK_CS_BLOCKS]}" "$(jq -c . "$cfg/keybindings.json" 2>&1)" \
        "a recorded dir takes the keys" || return 1
    assert_file_not_exists "$sess/keybindings.json" "still nothing in the session's config dir" || return 1
}

# Runs the installer with a recorded yes and no terminal over a given
# keybindings.json; the transcript lands in $TEST_TMPDIR/<label>.out.
_install_with_recorded_yes() {  # label, home, keybindings-json
    mkdir -p "$2/.claude" "$2/.config/cs"
    printf 'yes\n' > "$2/.config/cs/option-keys"
    printf '%s\n' "$3" > "$2/.claude/keybindings.json"
    env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$2" bash "$INSTALL_SH" \
        < /dev/null > "$TEST_TMPDIR/$1.out" 2>&1
}

# 12. A machine an older cs bound Option+1 / Option+2 on: its recorded yes is
# honoured without a terminal, cs's alt+1 and alt+2 make way for the chords,
# and every other binding stays. The one line says what was replaced.
test_rotate_wrap_keys_replace_cs_option_keys() {
    local home="$TEST_TMPDIR/home-ok-mig" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-mig "$home" '{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos","alt+1":"command:rotate","alt+2":"command:wrap"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor","ctrl+x r":"command:rotate","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "alt+1 and alt+2 are gone and the chords are bound" || return 1
    grep -qxF "   · Rotate/wrap keys: bound ctrl+x r, ctrl+x w, ctrl+x 1, ctrl+x 2 in $kb (replacing cs's alt+1, alt+2)" \
        "$TEST_TMPDIR/ok-mig.out" || { echo "  FAIL: the replacement line is missing or reworded"; return 1; }
}

# 13. Only cs's own values are taken back: an alt+1 the user binds to anything
# else stays, while cs's alt+2 goes.
test_rotate_wrap_keys_migration_keeps_a_users_alt_key() {
    local home="$TEST_TMPDIR/home-ok-mig2" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-mig2 "$home" '{"bindings":[{"context":"Global","bindings":{"alt+1":"chat:submit","alt+2":"command:wrap"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[{\"context\":\"Global\",\"bindings\":{\"alt+1\":\"chat:submit\",\"ctrl+x 1\":\"strip:jump1\",\"ctrl+x 2\":\"strip:jump2\"}},$_OK_CHAT_BLOCK]}" \
        "$(jq -c . "$kb" 2>&1)" "the user's alt+1 stays, cs's alt+2 goes" || return 1
}

# 14. Claude Code waits for a chord's second key once its first is pressed, so
# binding ctrl+x r would silence a user's own bare ctrl+x. That counts as a
# conflict for every chord: the file is left as it is, one warning names the
# chords and the ctrl+x, and cs's Option+1 / Option+2 stay, as the only rotate
# and wrap keys there are. A file that already holds cs's chords beside the
# bare ctrl+x gets the same one warning.
test_rotate_wrap_keys_never_shadow_a_users_ctrl_x() {
    local home kb doc label
    for label in ok-prefix ok-prefix-bound; do
        home="$TEST_TMPDIR/home-$label"
        kb="$home/.claude/keybindings.json"
        case "$label" in
            ok-prefix) doc='{"bindings":[{"context":"Chat","bindings":{"ctrl+x":"chat:externalEditor"}},{"context":"Global","bindings":{"alt+1":"command:rotate","alt+2":"command:wrap"}}]}' ;;
            ok-prefix-bound) doc="{\"bindings\":[{\"context\":\"Chat\",\"bindings\":{\"ctrl+x\":\"chat:externalEditor\",\"ctrl+x r\":\"command:rotate\",\"ctrl+x w\":\"command:wrap\"}},$_OK_GLOBAL_BLOCK]}" ;;
        esac
        _install_with_recorded_yes "$label" "$home" "$doc" \
            || { echo "  FAIL: install.sh exited non-zero ($label)"; return 1; }
        printf '%s\n' "$doc" | cmp -s - "$kb" || { echo "  FAIL: the file was changed ($label)"; return 1; }
        grep -qF "Rotate/wrap keys: ctrl+x r, ctrl+x w, ctrl+x 1, ctrl+x 2 would shadow ctrl+x, which is bound to chat:externalEditor in $kb; left as they are." \
            "$TEST_TMPDIR/$label.out" || { echo "  FAIL: no warning naming the chords and the ctrl+x they would shadow ($label)"; return 1; }
        assert_eq "1" "$(grep -c 'would shadow' "$TEST_TMPDIR/$label.out")" "one shadow warning for the file ($label)" || return 1
    done
}

# 15. Chords already bound beside cs's alt+1 / alt+2: the install only takes
# the alt keys back, and says so.
test_rotate_wrap_keys_take_back_option_keys_beside_bound_chords() {
    local home="$TEST_TMPDIR/home-ok-left" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-left "$home" "{\"bindings\":[$_OK_CHAT_BLOCK,{\"context\":\"Global\",\"bindings\":{\"ctrl+x 1\":\"strip:jump1\",\"ctrl+x 2\":\"strip:jump2\",\"alt+1\":\"command:rotate\",\"alt+2\":\"command:wrap\"}}]}" \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[$_OK_CS_BLOCKS]}" \
        "$(jq -c . "$kb" 2>&1)" "only the chords are left" || return 1
    grep -qxF "   · Rotate/wrap keys: removed cs's alt+1, alt+2 from $kb" "$TEST_TMPDIR/ok-left.out" \
        || { echo "  FAIL: the removal line is missing or reworded"; return 1; }
}

# 16. One chord taken by the user: the free chords are bound and cs's alt+1 /
# alt+2 stay, so /rotate keeps a key.
test_rotate_wrap_keys_one_conflict_keeps_option_keys() {
    local home="$TEST_TMPDIR/home-ok-half" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-half "$home" '{"bindings":[{"context":"Chat","bindings":{"ctrl+x r":"chat:submit"}},{"context":"Global","bindings":{"alt+1":"command:rotate","alt+2":"command:wrap"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"ctrl+x r":"chat:submit","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"alt+1":"command:rotate","alt+2":"command:wrap","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "the free chords are added and the alt keys stay" || return 1
}

# 17. Keys are read the way Claude Code reads them: case, the control /
# option / opt spellings and spacing do not matter, and a null on ctrl+x
# binds nothing, so it is no conflict.
test_rotate_wrap_keys_read_keys_as_claude_code_does() {
    local home="$TEST_TMPDIR/home-ok-spell1" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-spell1 "$home" '{"bindings":[{"context":"Chat","bindings":{"Control+X":"chat:externalEditor"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero (Control+X)"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"Control+X":"chat:externalEditor"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "a bare Control+X is a conflict" || return 1

    home="$TEST_TMPDIR/home-ok-spell2"; kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-spell2 "$home" '{"bindings":[{"context":"Chat","bindings":{"Ctrl+X  R":"command:rotate"}},{"context":"Global","bindings":{"Option+1":"command:rotate","OPT+2":"command:wrap"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero (Option+1)"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"Ctrl+X  R":"command:rotate","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "Option+1 / OPT+2 are taken back and Ctrl+X  R counts as bound" || return 1

    home="$TEST_TMPDIR/home-ok-spell3"; kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-spell3 "$home" '{"bindings":[{"context":"Global","bindings":{"ctrl+x":null}}]}' \
        || { echo "  FAIL: install.sh exited non-zero (null)"; return 1; }
    assert_eq "{\"bindings\":[{\"context\":\"Global\",\"bindings\":{\"ctrl+x\":null,\"ctrl+x 1\":\"strip:jump1\",\"ctrl+x 2\":\"strip:jump2\"}},$_OK_CHAT_BLOCK]}" \
        "$(jq -c . "$kb" 2>&1)" "a null ctrl+x leaves every chord free" || return 1
}

# 18. Option+1 / Option+2 stand in for Ctrl+X R and Ctrl+X W only: a band
# chord the user binds elsewhere leaves /rotate and /wrap their chords, so
# cs's dead Option keys still go, and the other keys are bound.
test_rotate_wrap_keys_band_chord_conflict_still_retires_option_keys() {
    local home="$TEST_TMPDIR/home-ok-band" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-band "$home" '{"bindings":[{"context":"Global","bindings":{"ctrl+x 1":"app:redraw","alt+1":"command:rotate","alt+2":"command:wrap"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[{\"context\":\"Global\",\"bindings\":{\"ctrl+x 1\":\"app:redraw\",\"ctrl+x 2\":\"strip:jump2\"}},$_OK_CHAT_BLOCK]}" \
        "$(jq -c . "$kb" 2>&1)" "the user's ctrl+x 1 stays, the alt keys go, the free chords are bound" || return 1
    grep -qxF "   · Rotate/wrap keys: bound ctrl+x r, ctrl+x w, ctrl+x 2 in $kb (replacing cs's alt+1, alt+2)" \
        "$TEST_TMPDIR/ok-band.out" || { echo "  FAIL: the replacement line is missing or reworded"; return 1; }
}

# 19. A file an earlier cs wrote, every key in one Global block: Claude Code
# wants command bindings in the Chat context, so an install moves the two
# command keys into the user's Chat block, leaves the two chords and every
# user key where they are, and says what moved.
test_rotate_wrap_keys_move_command_keys_to_the_chat_context() {
    local home="$TEST_TMPDIR/home-ok-move" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-move "$home" '{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos","ctrl+x r":"command:rotate","ctrl+x w":"command:wrap","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"ctrl+e":"chat:externalEditor","ctrl+x r":"command:rotate","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"ctrl+t":"app:toggleTodos","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "the command keys move to the Chat block; the chords and the user's keys stay" || return 1
    grep -qxF "   · Rotate/wrap keys: moved ctrl+x r, ctrl+x w to the Chat context in $kb" \
        "$TEST_TMPDIR/ok-move.out" || { echo "  FAIL: the move line is missing or reworded"; return 1; }
}

# 20. The install after the move finds every key in its context and leaves the
# file byte for byte as the move wrote it.
test_rotate_wrap_keys_move_is_idempotent() {
    local home="$TEST_TMPDIR/home-ok-move2" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-move2a "$home" '{"bindings":[{"context":"Global","bindings":{"ctrl+x r":"command:rotate","ctrl+x w":"command:wrap","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[$_OK_GLOBAL_BLOCK,$_OK_CHAT_BLOCK]}" "$(jq -c . "$kb" 2>&1)" \
        "the command keys get a Chat block of their own" || return 1
    cp "$kb" "$TEST_TMPDIR/move.after1"
    env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" bash "$INSTALL_SH" < /dev/null > "$TEST_TMPDIR/ok-move2b.out" 2>&1 \
        || { echo "  FAIL: the second install exited non-zero"; return 1; }
    cmp -s "$TEST_TMPDIR/move.after1" "$kb" || { echo "  FAIL: the second install changed the file"; return 1; }
    if grep -q 'Rotate/wrap keys' "$TEST_TMPDIR/ok-move2b.out"; then
        echo "  FAIL: the second install reported the keys again"; return 1
    fi
}

# 21. A command key in the Global block whose Chat binding is the user's own
# is a conflict, not a move: the file is left as it is and the warning names
# the user's action.
test_rotate_wrap_keys_misplaced_key_the_user_also_binds_stays_a_conflict() {
    local home="$TEST_TMPDIR/home-ok-move-conflict" kb doc
    kb="$home/.claude/keybindings.json"
    doc='{"bindings":[{"context":"Chat","bindings":{"ctrl+x r":"chat:submit","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"ctrl+x r":"command:rotate","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}'
    _install_with_recorded_yes ok-move-conflict "$home" "$doc" \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    printf '%s\n' "$doc" | cmp -s - "$kb" || { echo "  FAIL: the file was changed"; return 1; }
    grep -qF "Rotate/wrap keys: ctrl+x r is already bound to chat:submit in $kb; left as it is." \
        "$TEST_TMPDIR/ok-move-conflict.out" || { echo "  FAIL: the conflict warning is missing or reworded"; return 1; }
    if grep -q 'Rotate/wrap keys: .* to the .* context' "$TEST_TMPDIR/ok-move-conflict.out"; then
        echo "  FAIL: a key in conflict was reported as moved"; return 1
    fi
}

# 22. A command key the Chat block already holds under another spelling and
# the Global block holds too: the Global copy goes, the Chat block keeps its
# one spelling and takes only the key it lacks, and the second install
# changes nothing.
test_rotate_wrap_keys_move_never_doubles_a_key_its_context_holds() {
    local home="$TEST_TMPDIR/home-ok-move-spelt" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-move-spelt "$home" '{"bindings":[{"context":"Chat","bindings":{"Ctrl+X R":"command:rotate"}},{"context":"Global","bindings":{"ctrl+x r":"command:rotate","ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq '{"bindings":[{"context":"Chat","bindings":{"Ctrl+X R":"command:rotate","ctrl+x w":"command:wrap"}},{"context":"Global","bindings":{"ctrl+x 1":"strip:jump1","ctrl+x 2":"strip:jump2"}}]}' \
        "$(jq -c . "$kb" 2>&1)" "the Chat block keeps Ctrl+X R once and gains only ctrl+x w; the Global copy goes" || return 1
    grep -qxF "   · Rotate/wrap keys: bound ctrl+x w and moved ctrl+x r to the Chat context in $kb" \
        "$TEST_TMPDIR/ok-move-spelt.out" || { echo "  FAIL: the move line is missing or reworded"; return 1; }
    cp "$kb" "$TEST_TMPDIR/move-spelt.after1"
    env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" bash "$INSTALL_SH" < /dev/null > "$TEST_TMPDIR/ok-move-spelt2.out" 2>&1 \
        || { echo "  FAIL: the second install exited non-zero"; return 1; }
    cmp -s "$TEST_TMPDIR/move-spelt.after1" "$kb" || { echo "  FAIL: the second install changed the file"; return 1; }
}

# 23. A command key held by a later Chat block and by the Global block: the
# Global copy goes (and its block with it, emptied), the key is not added to
# the first Chat block too, the free keys land in the first Chat block and a
# Global block of their own, and the second install changes nothing.
test_rotate_wrap_keys_move_never_doubles_a_key_a_later_block_holds() {
    local home="$TEST_TMPDIR/home-ok-move-later" kb
    kb="$home/.claude/keybindings.json"
    _install_with_recorded_yes ok-move-later "$home" '{"bindings":[{"context":"Chat","bindings":{"ctrl+s":"submit"}},{"context":"Chat","bindings":{"ctrl+x r":"command:rotate"}},{"context":"Global","bindings":{"ctrl+x r":"command:rotate"}}]}' \
        || { echo "  FAIL: install.sh exited non-zero"; return 1; }
    assert_eq "{\"bindings\":[{\"context\":\"Chat\",\"bindings\":{\"ctrl+s\":\"submit\",\"ctrl+x w\":\"command:wrap\"}},{\"context\":\"Chat\",\"bindings\":{\"ctrl+x r\":\"command:rotate\"}},$_OK_GLOBAL_BLOCK]}" \
        "$(jq -c . "$kb" 2>&1)" "ctrl+x r stays in the later Chat block only; the Global block it emptied goes" || return 1
    cp "$kb" "$TEST_TMPDIR/move-later.after1"
    env -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$home" bash "$INSTALL_SH" < /dev/null > "$TEST_TMPDIR/ok-move-later2.out" 2>&1 \
        || { echo "  FAIL: the second install exited non-zero"; return 1; }
    cmp -s "$TEST_TMPDIR/move-later.after1" "$kb" || { echo "  FAIL: the second install changed the file"; return 1; }
}

run_test test_rotate_wrap_keys_yes_creates_the_file_with_only_cs_blocks
run_test test_rotate_wrap_keys_merge_into_the_existing_blocks
run_test test_rotate_wrap_keys_never_overwrite_a_user_binding
run_test test_rotate_wrap_keys_refuse_an_unparseable_file
run_test test_rotate_wrap_keys_decline_is_remembered
run_test test_rotate_wrap_keys_non_interactive_writes_nothing_and_says_how
run_test test_rotate_wrap_keys_reinstall_after_yes_is_idempotent
run_test test_rotate_wrap_keys_leave_a_keybindings_json_that_is_not_a_regular_file_unread
run_test test_rotate_wrap_keys_uninstall_removes_only_cs_values
run_test test_rotate_wrap_keys_uninstall_drops_only_the_blocks_it_empties
run_test test_rotate_wrap_keys_follow_claude_config_dir
run_test test_rotate_wrap_keys_write_through_a_symlink
run_test test_rotate_wrap_keys_skip_an_encrypted_sessions_config_dir
run_test test_rotate_wrap_keys_replace_cs_option_keys
run_test test_rotate_wrap_keys_migration_keeps_a_users_alt_key
run_test test_rotate_wrap_keys_never_shadow_a_users_ctrl_x
run_test test_rotate_wrap_keys_take_back_option_keys_beside_bound_chords
run_test test_rotate_wrap_keys_one_conflict_keeps_option_keys
run_test test_rotate_wrap_keys_read_keys_as_claude_code_does
run_test test_rotate_wrap_keys_band_chord_conflict_still_retires_option_keys
run_test test_rotate_wrap_keys_move_command_keys_to_the_chat_context
run_test test_rotate_wrap_keys_move_is_idempotent
run_test test_rotate_wrap_keys_misplaced_key_the_user_also_binds_stays_a_conflict
run_test test_rotate_wrap_keys_move_never_doubles_a_key_its_context_holds
run_test test_rotate_wrap_keys_move_never_doubles_a_key_a_later_block_holds
report_results
